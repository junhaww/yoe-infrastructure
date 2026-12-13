#!/usr/bin/env python3
"""Alertmanager 웹훅 수신기. 경보의 발생·해소 시각을 JSON Lines 로 남긴다."""
import json
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOG = "/var/log/yoe/alerts.jsonl"
received = {"firing": 0, "resolved": 0}


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):  # noqa: N802
        length = int(self.headers.get("Content-Length", "0"))
        payload = json.loads(self.rfile.read(length) or b"{}")
        now = datetime.now(timezone.utc).isoformat(timespec="milliseconds")
        with open(LOG, "a", encoding="utf-8") as f:
            for a in payload.get("alerts", []):
                received[a.get("status", "firing")] = received.get(a.get("status", "firing"), 0) + 1
                line = {
                    "received_at": now, "status": a.get("status"),
                    "alertname": a.get("labels", {}).get("alertname"),
                    "severity": a.get("labels", {}).get("severity"),
                    "labels": a.get("labels", {}), "summary": a.get("annotations", {}).get("summary"),
                    "startsAt": a.get("startsAt"), "endsAt": a.get("endsAt"),
                }
                f.write(json.dumps(line, ensure_ascii=False) + "\n")
                print(json.dumps(line, ensure_ascii=False), flush=True)
        self.send_response(200)
        self.end_headers()

    def do_GET(self):  # noqa: N802 - /metrics
        body = "".join(
            f'yoe_alert_notifications_total{{status="{k}"}} {v}\n' for k, v in received.items()
        ).encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; version=0.0.4")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        return


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", 9095), Handler).serve_forever()
