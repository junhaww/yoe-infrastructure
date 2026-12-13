#!/usr/bin/env python3
"""[모의 공격자 수신 서버 - 과제용] mon 노드에서만 돈다. 받은 전송의 시각·크기만 기록한다(내용은 저장하지 않음)."""
import json
import socketserver
import sys
from datetime import datetime, timezone

LOG = "/var/log/yoe/sim-sink.jsonl"


class H(socketserver.BaseRequestHandler):
    def handle(self):
        while True:
            data = self.request.recv(65536)
            if not data:
                return
            rec = {"ts": datetime.now(timezone.utc).isoformat(timespec="milliseconds"),
                   "peer": self.client_address[0], "bytes": len(data)}
            with open(LOG, "a", encoding="utf-8") as f:
                f.write(json.dumps(rec) + "\n")


class S(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


if __name__ == "__main__":
    S(("0.0.0.0", int(sys.argv[1])), H).serve_forever()
