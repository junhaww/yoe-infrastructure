#!/usr/bin/env bash
# 부하 테스트 전 원복: 재고 = 초기 재고, 장바구니 비우기, 캐시 비우기.
# 주문·결제 원장은 지우지 않는다 (결제 원장은 추가만 가능한 기록이고, 테스트 주문도 그대로 남겨 검증에 쓴다).
set -Eeuo pipefail
. "$(dirname "$0")/../scenarios/lib/common.sh"

P=$(db_primary)
[ -n "$P" ] || { echo "primary 를 찾지 못했다" >&2; exit 1; }
pg_admin "$P" <<'SQL'
UPDATE variants SET stock = initial_stock;
DELETE FROM cart_items;
SQL
rsh data-1 "sudo bash -c 'set -a; . /etc/yoe/node.env; docker exec yoe-data-valkey-1 valkey-cli -a \"\$CACHE_PASSWORD\" --no-auth-warning FLUSHALL'" >/dev/null 2>&1 || \
  echo "[reset] 캐시 비우기 실패 (data-1 중단 상태일 수 있음)"
echo "[reset] done (primary=$P)"
