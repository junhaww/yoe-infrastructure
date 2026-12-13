#!/usr/bin/env bash
# apply 직후 한 번 실행: 측정·시나리오 스크립트가 쓸 접속 파일을 만들고 모든 노드 접속을 확인한다.
set -Eeuo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
TF="${TF:-terraform}"
mkdir -p "$REPO/ops"
(cd "$REPO/terraform" && $TF output -raw ssh_config > "$REPO/ops/ssh_config" && $TF output -raw lab_env > "$REPO/ops/lab.env")
chmod 600 "$REPO/ops/ssh_config"
. "$REPO/ops/lab.env"
for h in $APP_NODES $DATA_NODES mon; do
  printf '%-7s ' "$h"
  ssh -F "$REPO/ops/ssh_config" -o BatchMode=yes "$h" 'echo "$(hostname) provision=$(cat /var/lib/yoe/provision.status 2>/dev/null)"' || echo "접속 실패"
done
echo
echo "서비스   : https://$SERVICE_IP   (자체 서명 인증서: 브라우저 경고에서 '계속')"
echo "Grafana  : http://$ADMIN_IP:3000  (admin / grafana_admin_password)"
echo "Prometheus: $PROM_URL"
curl -sk -m 5 "https://$SERVICE_IP/api/products" | head -c 200; echo
