#!/usr/bin/env bash
# 결제 정확성 검증: 확정 결제 손실(RPO 0), 중복 결제 0, 금액 일치, 원장 해시 체인
#   사용법: measure/verify-payments.sh <결과 디렉터리> [k6 console 로그 ...]
#   부하 테스트와 S1 시나리오가 끝날 때 자동으로 부른다. 대사 작업이 정리하도록 30초 기다린 뒤 검사한다.
set -Eeuo pipefail
. "$(dirname "$0")/../scenarios/lib/common.sh"
OUT="${1:?out dir}"; shift
mkdir -p "$OUT"
sleep "${VERIFY_WAIT:-30}"

P=$(db_primary); [ -n "$P" ] || { echo "primary 없음" >&2; exit 1; }
# 결과가 수 MB 가 되면 'docker exec -i' 의 stdout 이 stdin 종료와 경합해 잘린다 → 컨테이너 안 파일로 쓴 뒤 따로 읽는다
rsh "$P" "sudo docker exec -i yoe-data-postgres-1 psql -q -tAX -U postgres -d yoe -o /tmp/db_state.json" <<'SQL'
select json_build_object(
  'orders',   (select coalesce(json_agg(json_build_object('id', id, 'status', status, 'total', total)), '[]') from orders),
  'approved', (select coalesce(json_agg(a), '[]') from (select order_id, max(amount) as amount, count(*) as n
                 from payments where status = 'approved' group by order_id) a),
  'chain',    (select row_to_json(v) from verify_payment_chain() v));
SQL
rsh "$P" "sudo docker exec yoe-data-postgres-1 sh -c 'cat /tmp/db_state.json && rm -f /tmp/db_state.json'" > "$OUT/db_state.json"
rsh mon "sudo bash -c 'set -a; . /etc/yoe/node.env; curl -s -m 10 -H \"Authorization: Bearer \$PG_API_KEY\" http://127.0.0.1:9400/v1/ledger'" > "$OUT/pg_ledger.json"

args=()
for c in "$@"; do args+=("$(rel "$c")"); done
py measure/verify_payments.py --db "$(rel "$OUT/db_state.json")" --ledger "$(rel "$OUT/pg_ledger.json")" \
  --out "$(rel "$OUT")" --console "${args[@]}"
gzip -f "$OUT/db_state.json" "$OUT/pg_ledger.json"
