#!/usr/bin/env bash
# 백업·복구 훈련: RPO 와 RTO 실측 (14주차 Part B 방식, 사고 유형은 '운영자 실수')
#
# 왜 이 사고인가: 동기 복제는 DROP 같은 논리적 실수도 standby 에 그대로 복제하므로 이중화로는 못 막는다.
#                 기댈 것은 백업뿐이다 → 백업 주기가 곧 최악의 RPO.
# 결제 원장(payments)은 TRUNCATE/DELETE 가 트리거로 막혀 있어, 실수의 대상은 보호 장치가 없는 테이블이다.
# 복원은 망가진 테이블만 한다 (부분 복원): 전체를 백업 시점으로 되돌리면 그 뒤의 정상 결제까지 잃기 때문이다.
#
#   B1  표지 행 3건 기록
#   B2  즉시 백업 1회 (mon) + PC 로 사본 가져오기 (3-2-1 의 오프사이트 사본, 암호화돼 있으면 그대로)
#   B3  백업 뒤 표지 행 2건 더 기록 (이 2건은 잃게 된다)
#   B4  T0: 사고 - 운영자가 drill_markers 테이블을 삭제
#   B5  PC 의 사본으로 drill_markers 만 복원 → 서비스 확인 → T1
#   B6  RPO = T0 - backup_utc, RTO = T1 - T0, 잃은 행 수
#   보너스: 같은 실수를 결제 원장에 하면 막히는지 확인 (TRUNCATE payments)
set -Eeuo pipefail
. "$(dirname "$0")/../scenarios/lib/common.sh"

OUT="$REPO/evidence/backup-drill/$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$OUT"; export TIMELINE="$OUT/timeline.csv"; echo "ts_utc,actor,event,detail" > "$TIMELINE"
LOCAL_BK="$REPO/ops/offsite-backups"; mkdir -p "$LOCAL_BK"

P=$(db_primary); [ -n "$P" ] || { echo "primary 없음" >&2; exit 1; }
count() { pg_admin "$P" <<< "select concat((select count(*) from drill_markers), ',', (select count(*) from payments));"; }
mark system start "primary=$P"

pg_admin "$P" <<< "insert into drill_markers(note) values ('before-1'),('before-2'),('before-3');"
mark system B1_markers_before "3 rows"

DUMP=$(rsh mon "sudo /opt/yoe/deploy/mon/backup/backup-loop.sh --once" | tail -n1)
[ -n "$DUMP" ] || { echo "백업 실패" >&2; exit 1; }
NAME=$(basename "$DUMP")
for ext in "" .sha256 .meta; do fetch_root_file mon "$DUMP$ext" "$LOCAL_BK/$NAME$ext"; done
(cd "$LOCAL_BK" && sha256sum -c "$NAME.sha256") | tee "$OUT/offsite-verify.txt"
cp "$LOCAL_BK/$NAME.meta" "$OUT/backup.meta"
BACKUP_UTC=$(sed -n 's/^backup_utc=//p' "$OUT/backup.meta")
ENCRYPTED=$(sed -n 's/^encrypted=//p' "$OUT/backup.meta")
mark system B2_backup_done "$NAME backup_utc=$BACKUP_UTC encrypted=$ENCRYPTED"

pg_admin "$P" <<< "insert into drill_markers(note) values ('after-1'),('after-2');"
mark system B3_markers_after "2 rows (will be lost)"
BEFORE=$(count)

echo "== 보너스: 결제 원장에 같은 실수를 하면?" | tee "$OUT/ledger-protection.txt"
pg_admin "$P" <<< "truncate payments;" >> "$OUT/ledger-protection.txt" 2>&1 || true
pg_admin "$P" <<< "delete from payments where id = (select min(id) from payments);" >> "$OUT/ledger-protection.txt" 2>&1 || true
cat "$OUT/ledger-protection.txt"

sleep 5
pg_admin "$P" <<< "drop table drill_markers;"
mark human B4_T0_incident "DROP TABLE drill_markers (operator error)"
T0="$LAST_MARK_TS"

# --- 복구: PC 의 오프사이트 사본 → (암호화면 mon 에서 복호화) → primary 에서 해당 테이블만 복원 --------
P=$(db_primary)
mark human B5_restore_start "source=offsite copy on PC, partial restore of drill_markers -> $P"
if [ "$ENCRYPTED" = "true" ]; then
  rsh mon "sudo bash -c 'set -a; . /etc/yoe/node.env; openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass env:BACKUP_PASSPHRASE'" \
    < "$LOCAL_BK/$NAME" | rsh "$P" "cat > /tmp/yoe-restore.dump"
else
  rsh "$P" "cat > /tmp/yoe-restore.dump" < "$LOCAL_BK/$NAME"
fi
rsh "$P" "sudo docker cp /tmp/yoe-restore.dump yoe-data-postgres-1:/tmp/r.dump && rm -f /tmp/yoe-restore.dump && \
  sudo docker exec yoe-data-postgres-1 bash -c 'pg_restore -l /tmp/r.dump | grep -E \" drill_markers( |_)\" > /tmp/r.list; \
  PGOPTIONS=\"-c synchronous_commit=on\" pg_restore -U postgres -d yoe -L /tmp/r.list /tmp/r.dump && rm -f /tmp/r.dump /tmp/r.list'"
pg_admin "$P" <<< "grant select, insert on drill_markers to yoe; grant usage on all sequences in schema public to yoe;"
AFTER=$(count)
# Git Bash 의 curl 은 -o /dev/null 에 쓰면서 exit 23 을 낼 수 있다 (상태 코드는 정상 출력). set -e 로 중단되지 않게 한다.
code=$(curl -sk -o /dev/null -w '%{http_code}' "$BASE_URL/api/products" || true)
T1=$(now_utc)
mark human B5_T1_service_verified "restored markers,payments=$AFTER products_http=$code"

py - "$BACKUP_UTC" "$T0" "$T1" "$BEFORE" "$AFTER" > "$OUT/result.md" <<'PY'
import sys
from datetime import datetime
b, t0, t1, before, after = sys.argv[1:6]
p = lambda s: datetime.fromisoformat(s.replace("Z", "+00:00"))
mb, pb = map(int, before.split(","))
ma, pa = map(int, after.split(","))
print("| 항목 | 값 |\n|---|---|")
print(f"| 마지막 백업 시각 (backup_utc) | {b} |")
print(f"| 사고 시각 T0 | {t0} |")
print(f"| 서비스 확인 시각 T1 | {t1} |")
print(f"| **RPO 실측** (T0 - 백업) | {(p(t0) - p(b)).total_seconds():.1f} s |")
print(f"| **RTO 실측** (T1 - T0) | {(p(t1) - p(t0)).total_seconds():.1f} s |")
print(f"| 표지 행 (사고 전 → 복원 후) | {mb} → {ma} (잃은 행 {mb - ma}) |")
print(f"| 결제 원장 행 (사고 전 → 복원 후, 부분 복원이라 그대로여야 함) | {pb} → {pa} |")
PY
cat "$OUT/result.md"
echo "결과: $OUT"
