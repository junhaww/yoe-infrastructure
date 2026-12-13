#!/usr/bin/env bash
# 변경 승인 기록을 남기고 apply 한다 (S3 '변경 승인 기록' 요건).
#   1) tools/policy-check.sh 가 만든 tf.plan 을 읽어 요약과 해시를 보여 준다
#   2) 승인자 이름과 변경 사유를 입력받는다 (빈 값이면 중단)
#   3) evidence/changes/<UTC>.md 에 기록한 뒤 terraform apply tf.plan
#   사용법: tools/policy-check.sh [-var ...] && tools/apply.sh [-parallelism=1]
set -Eeuo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
TF="${TF:-terraform}"
cd "$REPO/terraform"
[ -f tf.plan ] || { echo "tf.plan 이 없다. tools/policy-check.sh 를 먼저 실행한다." >&2; exit 1; }

PLAN_TXT=$($TF show -no-color tf.plan)
PLAN_SHA=$(printf '%s' "$PLAN_TXT" | sha256sum | cut -d' ' -f1)
SUMMARY=$(printf '%s\n' "$PLAN_TXT" | grep -E '^Plan:|No changes' | tail -n1)
CHANGES=$(printf '%s\n' "$PLAN_TXT" | grep -E '^  # .* (will be|must be)' | sed 's/^  # //' || true)
echo "== 변경 요약"; echo "$CHANGES"; echo "$SUMMARY"; echo "plan sha256: $PLAN_SHA"
read -r -p "승인자 이름: " APPROVER
read -r -p "변경 사유 (예: S1 개선 - 자동 페일오버 켬): " REASON
[ -n "$APPROVER" ] && [ -n "$REASON" ] || { echo "승인자와 사유가 있어야 apply 한다." >&2; exit 1; }

mkdir -p "$REPO/evidence/changes"
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
REC="$REPO/evidence/changes/$STAMP.md"
{
  echo "# 변경 기록 $STAMP"
  echo
  echo "| 항목 | 값 |"; echo "|---|---|"
  echo "| 승인자 | $APPROVER |"
  echo "| 승인 시각 (UTC) | $(date -u +%FT%TZ) |"
  echo "| 사유 | $REASON |"
  echo "| Git 커밋 | $(git -C "$REPO" rev-parse --short HEAD 2>/dev/null || echo n/a)$(git -C "$REPO" diff --quiet 2>/dev/null || echo ' (+ 커밋 안 된 변경)') |"
  echo "| plan 요약 | $SUMMARY |"
  echo "| plan sha256 | $PLAN_SHA |"
  echo
  echo "## 변경 자원"
  echo '```'; echo "$CHANGES"; echo '```'
} > "$REC"

start=$(date +%s)
rc=0
$TF apply -input=false "$@" tf.plan || rc=$?
{
  echo
  echo "## 결과"
  echo "- apply 종료 코드: $rc, 소요 $(( $(date +%s) - start ))초, 완료 $(date -u +%FT%TZ)"
} >> "$REC"
rm -f tf.plan
echo "변경 기록: $REC"
exit "$rc"
