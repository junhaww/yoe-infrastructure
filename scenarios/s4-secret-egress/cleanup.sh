#!/usr/bin/env bash
# S4 모의 구성 정리: 임시 유닛, 임시 방화벽 규칙, 모의 파일 삭제
set -Eeuo pipefail
. "$(dirname "$0")/../lib/common.sh"
MON_IP=$(rsh mon "sudo grep ^MON_IP /etc/yoe/node.env | cut -d= -f2")
for h in $APP_NODES; do
  rsh "$h" "sudo systemctl stop yoe-sim-exfil 2>/dev/null; sudo ufw delete deny out to $MON_IP port 4444 proto tcp >/dev/null 2>&1; sudo rm -rf /opt/yoe-sim" || true
done
T_IPS=$(rsh mon "sudo grep ^APP_IPS /etc/yoe/node.env | cut -d= -f2" | tr ',' ' ')
rsh mon "sudo systemctl stop yoe-sim-sink 2>/dev/null; for ip in $T_IPS; do sudo ufw delete allow in proto tcp from \$ip to any port 4444 >/dev/null 2>&1; done; sudo rm -rf /opt/yoe-sim" || true
echo "[cleanup] done"
