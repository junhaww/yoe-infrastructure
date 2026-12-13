#!/usr/bin/env bash
# S4 근절 단계: 앱 DB 계정(yoe) 비밀번호 교체.
#   1) DB 에서 비밀번호를 바꾼다 (기존 연결은 유지되므로 바로 끊기지 않는다)
#   2) 같은 값을 terraform.tfvars 의 db_app_password 에 넣고 terraform apply -parallelism=1 (앱 순차 재구성)
# 사용법: rotate-db-app-password.sh <새 비밀번호>   (값은 화면·로그에 출력하지 않는다)
set -Eeuo pipefail
. "$(dirname "$0")/../lib/common.sh"
NEW="${1:?new password}"
[[ "$NEW" =~ ^[A-Za-z0-9_-]{16,64}$ ]] || { echo "형식: 영문·숫자·_- 16~64자" >&2; exit 1; }
P=$(db_primary); [ -n "$P" ] || { echo "primary 없음" >&2; exit 1; }
printf "ALTER ROLE yoe PASSWORD '%s';\n" "$NEW" | \
  rsh "$P" "sudo docker exec -i yoe-data-postgres-1 psql -q -U postgres -d postgres -v ON_ERROR_STOP=1"
echo "[rotate] DB 비밀번호 변경 완료 ($(now_utc)). 이제 tfvars 를 같은 값으로 바꾸고 terraform apply -parallelism=1"
