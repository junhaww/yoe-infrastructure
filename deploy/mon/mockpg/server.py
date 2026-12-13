#!/usr/bin/env python3
"""모의 PG (결제대행) 서버 — 과제용. 실제 카드·실제 돈은 다루지 않는다.

실제 PG 처럼 동작하는 점
- 가맹점 비밀 키(Bearer) 인증
- 멱등키(Idempotency-Key) 당 승인은 한 번만: 같은 키로 다시 부르면 처음 승인 결과를 그대로 돌려준다
- 승인 금액을 기록하고 조회 API 로 확인할 수 있다 (가맹점의 대사용)
장애 실험용 설정 (POST /admin/config)
- delay_ms     : 응답 지연
- fail_rate    : 거절 비율 (카드 한도 초과 등)
- timeout_rate : 승인은 처리하지만 응답을 늦게 보내 가맹점이 타임아웃되는 비율 → 가맹점은 대사로 확인해야 한다
카드 토큰: tok_test_ok(승인), tok_test_decline(항상 거절)
"""
import json
import os
import random
import sqlite3
import threading
import time
import uuid
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

API_KEY = os.environ["PG_API_KEY"]
DB_PATH = os.environ.get("MOCKPG_DB", "/data/mockpg.sqlite")
PORT = int(os.environ.get("MOCKPG_PORT", "9400"))
config = {"delay_ms": 0, "fail_rate": 0.0, "timeout_rate": 0.0, "slow_response_s": 8.0}
counters = {"approved": 0, "declined": 0, "replay": 0, "unauthorized": 0}
lock = threading.Lock()

db = sqlite3.connect(DB_PATH, check_same_thread=False, isolation_level=None)
db.execute("pragma journal_mode=wal")
db.execute("""create table if not exists charges (
    idem_key text primary key, order_id text, amount integer, status text, pg_tx_id text,
    reason text, created_at text, attempts integer default 1)""")


def now():
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")


def row_to_dict(r):
    keys = ["idem_key", "order_id", "amount", "status", "pg_tx_id", "reason", "created_at", "attempts"]
    return dict(zip(keys, r))


class H(BaseHTTPRequestHandler):
    def _send(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _auth(self):
        if self.headers.get("Authorization", "") != f"Bearer {API_KEY}":
            with lock:
                counters["unauthorized"] += 1
            self._send(401, {"error": "invalid merchant key"})
            return False
        return True

    def _body(self):
        n = int(self.headers.get("Content-Length", "0"))
        return json.loads(self.rfile.read(n) or b"{}")

    def do_POST(self):  # noqa: N802
        if self.path == "/admin/config":
            if not self._auth():
                return
            new = self._body()
            with lock:
                for k in config:
                    if k in new:
                        config[k] = float(new[k])
            self._send(200, config)
            return
        if self.path != "/v1/payments" or not self._auth():
            if self.path != "/v1/payments":
                self._send(404, {"error": "not found"})
            return
        req = self._body()
        key = self.headers.get("Idempotency-Key") or ""
        if not key or "amount" not in req:
            self._send(400, {"error": "Idempotency-Key and amount required"})
            return
        time.sleep(config["delay_ms"] / 1000)
        slow = False
        with lock:
            cur = db.execute("select * from charges where idem_key=?", (key,)).fetchone()
            if cur and cur[3] == "approved":
                counters["replay"] += 1
                db.execute("update charges set attempts = attempts + 1 where idem_key=?", (key,))
                res = {**row_to_dict(cur), "replay": True}
                code = 200
            else:
                declined = req.get("card_token") == "tok_test_decline" or random.random() < config["fail_rate"]
                status = "declined" if declined else "approved"
                tx = "pgtx_" + uuid.uuid4().hex[:20]
                reason = "card_declined" if declined else None
                if cur:
                    db.execute("update charges set amount=?, status=?, pg_tx_id=?, reason=?, created_at=?, "
                               "attempts=attempts+1 where idem_key=?", (req["amount"], status, tx, reason, now(), key))
                else:
                    db.execute("insert into charges values (?,?,?,?,?,?,?,1)",
                               (key, req.get("order_id"), req["amount"], status, tx, reason, now()))
                counters[status] += 1
                res = {"idem_key": key, "order_id": req.get("order_id"), "amount": req["amount"],
                       "status": status, "pg_tx_id": tx, "reason": reason, "replay": False}
                code = 200 if status == "approved" else 402
                slow = status == "approved" and random.random() < config["timeout_rate"]
        if slow:   # 승인은 이미 기록됐다. 응답만 늦어 가맹점은 결과를 모른다
            time.sleep(config["slow_response_s"])
        self._send(code, res)

    def do_GET(self):  # noqa: N802
        if self.path in ("/healthz", "/metrics"):
            with lock:
                n_orders, max_approved = db.execute(
                    "select count(*), coalesce(max(c),0) from (select order_id, count(*) c from charges "
                    "where status='approved' group by order_id)").fetchone()
                lines = [f'yoe_mockpg_requests_total{{result="{k}"}} {v}' for k, v in counters.items()]
                lines += [f"yoe_mockpg_approved_orders {n_orders}",
                          f"yoe_mockpg_max_approvals_per_order {max_approved}",
                          f"yoe_mockpg_delay_ms {config['delay_ms']}",
                          f"yoe_mockpg_fail_rate {config['fail_rate']}",
                          f"yoe_mockpg_timeout_rate {config['timeout_rate']}"]
            body = ("\n".join(lines) + "\n").encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; version=0.0.4")
            self.end_headers()
            self.wfile.write(body)
            return
        if not self._auth():
            return
        if self.path.startswith("/v1/payments/"):
            key = self.path.rsplit("/", 1)[1]
            with lock:
                cur = db.execute("select * from charges where idem_key=?", (key,)).fetchone()
            self._send(200, row_to_dict(cur)) if cur else self._send(404, {"error": "no such payment"})
        elif self.path == "/v1/ledger":
            with lock:
                rows = db.execute("select * from charges where status='approved' order by created_at").fetchall()
            self._send(200, {"approved": [row_to_dict(r) for r in rows]})
        else:
            self._send(404, {"error": "not found"})

    def log_message(self, *args):
        return


if __name__ == "__main__":
    print(f"mock PG listening on :{PORT}", flush=True)
    ThreadingHTTPServer(("0.0.0.0", PORT), H).serve_forever()
