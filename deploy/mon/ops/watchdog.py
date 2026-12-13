#!/usr/bin/env python3
"""PostgreSQL 감시기 (모니터링 노드). DB 3대 (primary 1 + 동기 standby 후보 2).

2초마다 각 노드에 opsmon 계정(TLS)으로 접속해 역할·WAL 위치·동기 standby 수를 확인한다.
- primary 가 FAIL_THRESHOLD 번 연속 보이지 않고 standby 가 살아 있으면:
    AUTO_FAILOVER=true  → WAL 위치가 가장 앞선 standby 를 pg_promote() 로 승격하고,
                           남은 standby 의 primary_conninfo 를 새 primary 로 바꿔 동기 복제를 되살린다
    AUTO_FAILOVER=false → 경보와 로그만 남긴다 (사람이 scenarios/s1-node-failure/manual-promote.sh 실행)
- 모든 판단과 조치를 /var/log/yoe/failover.jsonl 에 시각과 함께 남긴다 (타임라인 근거).

한계: 감시기가 1대라 감시기와 DB 사이만 끊긴 부분 분리를 장애로 오판할 수 있다.
      실제 운영에서는 합의 기반(Patroni + etcd 등)으로 판단한다. REPORT 의 대안 비교 참고.
"""
import json
import os
import re
import time
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Lock, Thread

import psycopg
from psycopg import sql as pgsql

NAMES = os.environ["DATA_NODES"].split(",")
IPS = os.environ["DATA_IPS"].split(",")
NODES = dict(zip(NAMES, IPS))
PASSWORD = os.environ["DB_MONITOR_PASSWORD"]
AUTO = os.environ.get("AUTO_FAILOVER", "false").lower() == "true"
INTERVAL = float(os.environ.get("WATCHDOG_INTERVAL", "2"))
FAIL_THRESHOLD = int(os.environ.get("WATCHDOG_FAIL_THRESHOLD", "3"))
LOG = os.environ.get("WATCHDOG_LOG", "/var/log/yoe/failover.jsonl")

state = {
    "up": {n: 0 for n in NODES}, "primary": {n: 0 for n in NODES}, "lsn": {n: 0 for n in NODES},
    "upstream": {n: "" for n in NODES}, "primary_count": 0, "standby_count": 0, "sync_standbys": 0,
    "missing_checks": 0, "failovers": 0, "repoints": 0, "lag_bytes": 0, "last_check": 0.0,
}
lock = Lock()


def now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")


def record(event: str, **kw) -> None:
    line = json.dumps({"ts": now(), "event": event, "auto": AUTO, **kw}, ensure_ascii=False)
    print(line, flush=True)
    with open(LOG, "a", encoding="utf-8") as f:
        f.write(line + "\n")


def lsn_to_int(lsn):
    if not lsn:
        return 0
    hi, lo = lsn.split("/")
    return (int(hi, 16) << 32) + int(lo, 16)


def connect(ip, timeout=1, autocommit=False):
    return psycopg.connect(
        host=ip, port=5432, dbname="postgres", user="opsmon", password=PASSWORD, sslmode="require",
        connect_timeout=timeout, options="-c statement_timeout=2000", application_name="yoe-watchdog",
        autocommit=autocommit,
    )


def probe(ip):
    """{'standby': bool, 'lsn': int, 'sync': int, 'upstream': ip} 또는 None"""
    try:
        with connect(ip) as conn:
            standby, lsn = conn.execute(
                "select pg_is_in_recovery(), case when pg_is_in_recovery() "
                "then pg_last_wal_replay_lsn()::text else pg_current_wal_lsn()::text end"
            ).fetchone()
            info = {"standby": bool(standby), "lsn": lsn_to_int(lsn), "sync": 0, "upstream": ""}
            if standby:
                ci = conn.execute("show primary_conninfo").fetchone()[0]
                m = re.search(r"host=([0-9.]+)", ci)
                info["upstream"] = m.group(1) if m else ""
            else:
                info["sync"] = conn.execute(
                    "select count(*) from pg_stat_replication where sync_state in ('sync','quorum')"
                ).fetchone()[0]
            return info
    except Exception:  # noqa: BLE001 - 접속 실패는 모두 '응답 없음'
        return None


def promote(name) -> bool:
    try:
        with connect(NODES[name], timeout=2, autocommit=True) as conn:
            return bool(conn.execute("select pg_promote(true, 30)").fetchone()[0])
    except Exception as exc:  # noqa: BLE001
        record("promote_error", node=name, error=str(exc)[:200])
        return False


def repoint(name, new_primary_ip) -> bool:
    """standby 의 upstream 을 새 primary 로 바꾼다 (primary_conninfo 는 reload 로 반영, PG13+)."""
    try:
        with connect(NODES[name], timeout=2, autocommit=True) as conn:
            ci = conn.execute("show primary_conninfo").fetchone()[0]
            new_ci = re.sub(r"host=[0-9.]+", f"host={new_primary_ip}", ci)
            conn.execute(pgsql.SQL("alter system set primary_conninfo = {}").format(pgsql.Literal(new_ci)))
            conn.execute("select pg_reload_conf()")
            return True
    except Exception as exc:  # noqa: BLE001
        record("repoint_error", node=name, error=str(exc)[:200])
        return False


def loop() -> None:
    manual_notified = False
    prev_roles: dict = {}
    record("watchdog_start", nodes=NODES, interval=INTERVAL, threshold=FAIL_THRESHOLD)
    while True:
        res = {n: probe(ip) for n, ip in NODES.items()}
        roles = {n: (None if r is None else ("standby" if r["standby"] else "primary")) for n, r in res.items()}
        primaries = [n for n, r in roles.items() if r == "primary"]
        standbys = [n for n, r in roles.items() if r == "standby"]
        sync = res[primaries[0]]["sync"] if len(primaries) == 1 else 0

        if roles != prev_roles:
            record("roles_changed", roles=roles, sync_standbys=sync)
            prev_roles = roles

        with lock:
            for n, r in res.items():
                state["up"][n] = 0 if r is None else 1
                state["primary"][n] = 1 if roles[n] == "primary" else 0
                state["lsn"][n] = 0 if r is None else r["lsn"]
                state["upstream"][n] = "" if r is None else r["upstream"]
            state["primary_count"], state["standby_count"], state["sync_standbys"] = len(primaries), len(standbys), sync
            state["lag_bytes"] = (max(0, state["lsn"][primaries[0]] - min(state["lsn"][s] for s in standbys))
                                  if len(primaries) == 1 and standbys else 0)
            state["last_check"] = time.time()
            state["missing_checks"] = 0 if primaries else state["missing_checks"] + 1
            missing = state["missing_checks"]

        if len(primaries) > 1:
            record("split_brain", primaries=primaries)

        # 새 primary 가 정해졌는데 다른 primary 를 따르는 standby 가 있으면 재지정 (자동 모드)
        if AUTO and len(primaries) == 1:
            pip = NODES[primaries[0]]
            for s in standbys:
                if res[s]["upstream"] and res[s]["upstream"] != pip:
                    record("repoint_start", node=s, old_upstream=res[s]["upstream"], new_upstream=pip)
                    if repoint(s, pip):
                        with lock:
                            state["repoints"] += 1
                        record("repoint_done", node=s, upstream=pip)

        if primaries:
            manual_notified = False
        elif missing >= FAIL_THRESHOLD and standbys:
            if AUTO:
                best = max(standbys, key=lambda n: state["lsn"][n])
                record("failover_start", candidate=best, missing_checks=missing,
                       lsn={s: state["lsn"][s] for s in standbys})
                if promote(best):
                    with lock:
                        state["failovers"] += 1
                    record("failover_done", promoted=best)
                    for s in standbys:
                        if s != best and repoint(s, NODES[best]):
                            with lock:
                                state["repoints"] += 1
                            record("repoint_done", node=s, upstream=NODES[best])
                else:
                    record("failover_failed", candidate=best)
            elif not manual_notified:
                record("manual_action_required", candidates=standbys, missing_checks=missing)
                manual_notified = True
        time.sleep(INTERVAL)


class Metrics(BaseHTTPRequestHandler):
    def do_GET(self):  # noqa: N802
        with lock:
            s = json.loads(json.dumps(state))
        lines = ["# TYPE yoe_pg_up gauge", "# TYPE yoe_pg_is_primary gauge"]
        for n in NODES:
            lines.append(f'yoe_pg_up{{node="{n}"}} {s["up"][n]}')
            lines.append(f'yoe_pg_is_primary{{node="{n}"}} {s["primary"][n]}')
        lines += [
            "# TYPE yoe_pg_primary_count gauge", f"yoe_pg_primary_count {s['primary_count']}",
            "# TYPE yoe_pg_standby_count gauge", f"yoe_pg_standby_count {s['standby_count']}",
            "# TYPE yoe_pg_sync_standby_count gauge", f"yoe_pg_sync_standby_count {s['sync_standbys']}",
            "# TYPE yoe_pg_replay_lag_bytes gauge", f"yoe_pg_replay_lag_bytes {s['lag_bytes']}",
            "# TYPE yoe_pg_primary_missing_checks gauge", f"yoe_pg_primary_missing_checks {s['missing_checks']}",
            "# TYPE yoe_failover_total counter", f"yoe_failover_total {s['failovers']}",
            "# TYPE yoe_standby_repoint_total counter", f"yoe_standby_repoint_total {s['repoints']}",
            "# TYPE yoe_watchdog_auto_failover gauge", f"yoe_watchdog_auto_failover {1 if AUTO else 0}",
            "# TYPE yoe_watchdog_last_check_timestamp_seconds gauge",
            f"yoe_watchdog_last_check_timestamp_seconds {s['last_check']:.3f}",
        ]
        body = ("\n".join(lines) + "\n").encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; version=0.0.4")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        return


if __name__ == "__main__":
    Thread(target=loop, daemon=True).start()
    ThreadingHTTPServer(("127.0.0.1", 9101), Metrics).serve_forever()
