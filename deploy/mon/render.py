#!/usr/bin/env python3
"""node.env 의 IP 목록으로 prometheus.yml 을 만든다."""
import os
import shutil
from pathlib import Path

here = Path(__file__).parent
apps = [ip for ip in os.environ["APP_IPS"].split(",") if ip]
datas = [ip for ip in os.environ["DATA_IPS"].split(",") if ip]
d1, mon = os.environ["DATA1_IP"], os.environ["MON_IP"]


def targets(ips, port):
    return "[" + ", ".join(f"'{ip}:{port}'" for ip in ips) + "]"


tmpl = (here / "prometheus" / "prometheus.yml.tmpl").read_text(encoding="utf-8")
out = (
    tmpl.replace("@NODE_TARGETS@", targets(apps + datas + [mon], 9100))
    .replace("@APP_TARGETS@", targets(apps, 8443))
    .replace("@PG_TARGETS@", targets(datas, 9187))
    .replace("@CACHE_TARGETS@", targets([d1], 9121))
    .replace("@HEALTH_TARGETS@", "[" + ", ".join(f"'https://{ip}:8443/healthz'" for ip in apps) + "]")
)
(here / "rendered").mkdir(exist_ok=True)
dst = here / "rendered" / "prometheus.yml"
# 재배포 중 /opt/yoe/deploy 를 교체하는 사이 컨테이너가 재시작되면, Docker 가 없어진 bind 원본 자리에
# 빈 디렉터리를 만든다. 그대로면 쓰기가 IsADirectoryError 로 실패하므로 지우고 다시 쓴다.
if dst.is_dir():
    shutil.rmtree(dst)
dst.write_text(out, encoding="utf-8")
print("[mon] rendered prometheus.yml for", len(apps), "app nodes")
