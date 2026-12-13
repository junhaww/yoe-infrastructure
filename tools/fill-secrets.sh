#!/usr/bin/env bash
set -euo pipefail
f="$(dirname "$0")/../terraform/terraform.tfvars"
[ -f "$f" ] || { echo "terraform.tfvars 없음"; exit 1; }
gen24() { openssl rand -base64 32 | tr -dc 'A-Za-z0-9' | head -c 24; }
setv() { # 키 이름, 값 — 값이 REPLACE_ME 로 시작할 때만 바꾼다
  local k="$1" v="$2"
  if grep -qE "^${k}[[:space:]]*=[[:space:]]*\"REPLACE_ME" "$f"; then
    sed -i -E "s|^(${k}[[:space:]]*=[[:space:]]*)\"REPLACE_ME[^\"]*\"|\1\"${v}\"|" "$f"; echo "채움: $k"
  else echo "건너뜀(이미 값 있음): $k"; fi
}
for k in console_password db_admin_password db_app_password db_replication_password \
         db_monitor_password cache_password grafana_admin_password pg_api_key backup_passphrase; do
  setv "$k" "$(gen24)"
done
setv pii_encryption_key "$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=')"
setv session_secret "$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c 40)"
ops="$(cat ~/.ssh/yoe_ed25519.pub)"; dev="$(cat ~/.ssh/yoe_dev_ed25519.pub)"
sed -i -E "s|^(ssh_public_key[[:space:]]*=[[:space:]]*)\"[^\"]*\"|\1\"${ops}\"|" "$f"; echo "채움: ssh_public_key"
sed -i -E "s|^(dev_ssh_public_key[[:space:]]*=[[:space:]]*)\"[^\"]*\"|\1\"${dev}\"|" "$f"; echo "채움: dev_ssh_public_key"
echo "남은 REPLACE_ME 개수: $(grep -c REPLACE_ME "$f" || true)"
