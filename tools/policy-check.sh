#!/usr/bin/env bash
# apply 전에 plan 을 정책으로 검사한다 (Policy as Code). 결과는 evidence/policy/ 에 남는다.
#   사용법: tools/policy-check.sh [terraform plan 추가 인자...]
set -Eeuo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
TF="${TF:-terraform}"
OUT="$REPO/evidence/policy"; mkdir -p "$OUT"
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
cd "$REPO/terraform"
$TF plan -input=false -out tf.plan "$@" > "$OUT/plan-$STAMP.txt"
$TF show -json tf.plan > plan.json
rc=0
if command -v conftest >/dev/null 2>&1; then
  conftest test plan.json -p policy --all-namespaces | tee "$OUT/conftest-$STAMP.txt" || rc=$?
else
  MSYS_NO_PATHCONV=1 docker run --rm -v "$(pwd -W 2>/dev/null || pwd)":/project openpolicyagent/conftest:v0.56.0 \
    test plan.json -p policy --all-namespaces | tee "$OUT/conftest-$STAMP.txt" || rc=$?
fi
grep -E "^Plan:|No changes" "$OUT/plan-$STAMP.txt" || true
rm -f plan.json   # plan JSON 에는 민감 값이 들어갈 수 있어 남기지 않는다
[ "$rc" -eq 0 ] && echo "정책 통과: 위 plan 을 검토한 뒤  tools/apply.sh  (승인 기록을 남기고 apply)" || echo "정책 위반 (exit $rc): apply 하지 않는다"
exit "$rc"
