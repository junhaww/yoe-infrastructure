#!/usr/bin/env python3
"""비정상 아웃바운드 통신 감시 (S4 탐지용).

15초마다 systemd timer 로 실행되어 node_exporter textfile collector 형식으로 지표를 쓴다.
- yoe_egress_unexpected_connections{dst} : 허용 목록에 없는 목적지로 맺어진 TCP 연결 수
- yoe_egress_ufw_blocked_total            : ufw 가 막은 아웃바운드 시도 누적 수 (STRICT_EGRESS 일 때)
허용 목록은 역할별 정상 통신(설계서의 통신 매트릭스)과 같다.
"""
import ipaddress
import os
import re
import subprocess
import time

OUT = "/var/lib/prometheus/node-exporter/egress.prom"
STATE = "/var/lib/yoe/egress_blocked_total"
ROLE = os.environ.get("ROLE", "app")
NET = ipaddress.ip_network(os.environ.get("NETWORK_CIDR", "172.29.9.0/24"))

# 외부로 나가도 되는 포트
EXTERNAL_OK = {53, 80, 443, 123}
# 내부망에서 역할별로 나가도 되는 포트
INTERNAL_OK = {53, 6514} | {
    "app": {5432, 6379, 9400},
    "data": {5432},
    "mon": {22, 8443, 9100, 9121, 9187, 5432, 6379},
}.get(ROLE, set())  # 53 = 가상 라우터의 DNS, 6514 = 접근 기록 중앙 수집(S3)


def listening_ports() -> set:
    out = subprocess.run(["ss", "-Htln"], capture_output=True, text=True).stdout
    ports = set()
    for line in out.splitlines():
        parts = line.split()
        if len(parts) >= 4:
            ports.add(int(parts[3].rsplit(":", 1)[1]))
    return ports


def split_addr(a: str):
    host, port = a.rsplit(":", 1)
    return host.strip("[]"), int(port)


def unexpected() -> dict:
    local_listen = listening_ports()
    out = subprocess.run(["ss", "-Htn", "state", "established"], capture_output=True, text=True).stdout
    found: dict = {}
    for line in out.splitlines():
        parts = line.split()
        if len(parts) < 4:
            continue
        (lh, lp), (ph, pp) = split_addr(parts[2]), split_addr(parts[3])
        if lp in local_listen:  # 들어온 연결이다 (내 서비스 포트)
            continue
        try:
            peer = ipaddress.ip_address(ph)
        except ValueError:
            continue
        if peer.is_loopback:
            continue
        ok = (pp in INTERNAL_OK) if peer in NET else (pp in EXTERNAL_OK)
        if not ok:
            key = f"{ph}:{pp}"
            found[key] = found.get(key, 0) + 1
    return found


def ufw_blocked_out() -> int:
    """커널 로그에서 아웃바운드 차단 건수를 누적한다 (journalctl 커서로 중복 집계 방지)."""
    cursor_file = STATE + ".cursor"
    args = ["journalctl", "-k", "--no-pager", "-o", "cat", "--show-cursor"]
    if os.path.exists(cursor_file):
        args += ["--after-cursor", open(cursor_file).read().strip()]
    else:
        args += ["--since", "-1min"]
    out = subprocess.run(args, capture_output=True, text=True).stdout.splitlines()
    total = int(open(STATE).read()) if os.path.exists(STATE) else 0
    for line in out:
        if line.startswith("-- cursor:"):
            with open(cursor_file, "w") as f:
                f.write(line.split(":", 1)[1].strip())
        elif "[UFW BLOCK]" in line and re.search(r"\bOUT=\S+", line) and "IN= " in line:
            total += 1
    with open(STATE, "w") as f:
        f.write(str(total))
    return total


def main() -> None:
    conns = unexpected()
    blocked = ufw_blocked_out()
    lines = [
        "# HELP yoe_egress_unexpected_connections Outbound TCP connections to non-allowlisted destinations",
        "# TYPE yoe_egress_unexpected_connections gauge",
        f'yoe_egress_unexpected_connections{{dst="none"}} 0',
    ]
    lines += [f'yoe_egress_unexpected_connections{{dst="{k}"}} {v}' for k, v in sorted(conns.items())]
    lines += [
        "# HELP yoe_egress_ufw_blocked_total Outbound attempts blocked by host firewall",
        "# TYPE yoe_egress_ufw_blocked_total counter",
        f"yoe_egress_ufw_blocked_total {blocked}",
        "# HELP yoe_egress_watch_last_run_timestamp_seconds Last run",
        "# TYPE yoe_egress_watch_last_run_timestamp_seconds gauge",
        f"yoe_egress_watch_last_run_timestamp_seconds {time.time():.0f}",
    ]
    tmp = OUT + ".tmp"
    with open(tmp, "w") as f:
        f.write("\n".join(lines) + "\n")
    os.replace(tmp, OUT)


if __name__ == "__main__":
    main()
