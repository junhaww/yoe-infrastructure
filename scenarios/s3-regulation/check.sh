#!/usr/bin/env bash
# S3 규제: 가상 금융 규제 요건 충족 여부를 실제 환경에서 자동 점검한다.
#   요건: 접근 기록 12개월 보존 · 저장/전송 암호화 · 운영/개발 접근 분리 · 변경 승인 기록 · RTO 4h / RPO 15m
#   사용법: scenarios/s3-regulation/check.sh before   (compliance_hardening = false 상태)
#           scenarios/s3-regulation/check.sh after    (compliance_hardening = true 로 apply 한 뒤)
#   결과: scenarios/s3-regulation/runs/<UTC>-<label>/checklist.md
set -Eeuo pipefail
. "$(dirname "$0")/../lib/common.sh"
LABEL="${1:?before|after}"
HERE="$REPO/scenarios/s3-regulation"
new_run "$HERE" "$LABEL"
MD="$RUN_DIR/checklist.md"
PASS=0; FAIL=0
P=$(db_primary)

row() { # <요건> <점검> <ok:0/1> <근거>
  if [ "$3" = 1 ]; then PASS=$((PASS + 1)); r="✅ 충족"; else FAIL=$((FAIL + 1)); r="❌ 미충족"; fi
  printf '| %s | %s | %s | %s |\n' "$1" "$2" "$r" "${4//|//}" >> "$MD"
  printf '%-8s %-40s %s\n' "$r" "$2" "$4"
}
q() { pg_admin "$P" <<< "$1" 2>/dev/null | head -n1; }

{
  echo "# S3 규제 요건 점검 ($LABEL, $(now_utc))"; echo
  echo "| 요건 | 점검 항목 | 결과 | 근거 |"; echo "|---|---|---|---|"
} > "$MD"
mark system check_start "label=$LABEL primary=$P"

# --- 1. 접근 기록 12개월 보존 -------------------------------------------------
hosts=$(rsh mon "sudo find /srv/audit -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l" || echo 0)
row "접근 기록 12개월" "모든 노드의 접근 기록이 중앙(mon)에 모임" "$([ "$hosts" -ge 6 ] && echo 1 || echo 0)" "수집된 호스트 ${hosts}/6"
recent=$(rsh mon "sudo find /srv/audit -name '*.log' -mmin -30 2>/dev/null | wc -l" || echo 0)
row "접근 기록 12개월" "최근 30분 안에 기록이 들어옴" "$([ "$recent" -ge 1 ] && echo 1 || echo 0)" "최근 갱신 파일 ${recent}개"
keep=$(rsh mon "sudo awk '/rotate/{print \$2}' /etc/logrotate.d/yoe-audit 2>/dev/null" || echo 0); keep=${keep:-0}
row "접근 기록 12개월" "보존 기간 365일 이상 (logrotate)" "$([ "$keep" -ge 365 ] && echo 1 || echo 0)" "rotate=${keep}일 (기본 auth.log 는 주 단위 4회 = 약 4주)"
manifest=$(rsh mon "sudo lsattr /srv/audit/MANIFEST.sha256 2>/dev/null | cut -c1-20" || echo "")
row "접근 기록 12개월" "보관 기록 위변조 방지 (해시 목록 append-only)" "$([[ "$manifest" == *a* ]] && echo 1 || echo 0)" "lsattr=${manifest:-없음}"
al_rows=$(q "select count(*) from access_log where at > now() - interval '1 day';"); al_del=$(q "select has_table_privilege('yoe','access_log','DELETE');")
row "접근 기록 12개월" "DB 개인정보 처리 기록 (앱은 추가만 가능)" "$([ "${al_rows:-0}" -ge 1 ] && [ "$al_del" = f ] && echo 1 || echo 0)" "최근 1일 ${al_rows}행, 앱 DELETE 권한=${al_del}"

# --- 2. 저장·전송 암호화 ------------------------------------------------------
# curl 은 실패해도 -w 로 000 을 출력한다. '|| echo 000' 을 붙이면 Git Bash 의 exit 23(정상 응답) 때 "200000" 이 된다.
https=$(curl -sk -o /dev/null -w '%{http_code}' -m 5 "https://$SERVICE_IP/healthz" || true); https=${https:-000}
http=$(curl -s -o /dev/null -w '%{http_code}' -m 5 "http://$SERVICE_IP/healthz" || true); http=${http:-000}
row "저장·전송 암호화" "사용자↔서비스 HTTPS 만 (평문 80 닫힘)" "$([ "$https" = 200 ] && [ "$http" = 000 ] && echo 1 || echo 0)" "https=$https http=$http"
plain=$(q "select count(*) from pg_stat_ssl s join pg_stat_activity a using (pid) where a.client_addr is not null and a.client_addr <> '127.0.0.1' and not s.ssl;")
total=$(q "select count(*) from pg_stat_activity where client_addr is not null and client_addr <> '127.0.0.1';")
row "저장·전송 암호화" "앱·복제·감시 → DB 접속 모두 TLS" "$([ "${plain:-1}" = 0 ] && [ "${total:-0}" -ge 1 ] && echo 1 || echo 0)" "원격 접속 ${total}개 중 평문 ${plain}개"
leak=$(q "select count(*) from users where position(convert_to('테스트고객','UTF8') in name_enc) > 0 or position(convert_to('010-','UTF8') in phone_enc) > 0;")
row "저장·전송 암호화" "개인정보 필드 암호화 저장 (평문 흔적 없음)" "$([ "${leak:-1}" = 0 ] && echo 1 || echo 0)" "평문이 보이는 회원 ${leak}명 (AES-256-GCM)"
card=$(q "select count(*) from information_schema.columns where table_schema='public' and column_name ilike '%card%';")
row "저장·전송 암호화" "카드번호 저장 안 함" "$([ "${card:-1}" = 0 ] && echo 1 || echo 0)" "card 관련 컬럼 ${card}개 (PG 토큰만 전달)"
enc=$(rsh mon "sudo ls -1t /srv/backups 2>/dev/null | grep -m1 -E '\\.dump(\\.enc)?\$'" || echo "")
row "저장·전송 암호화" "백업 파일 암호화" "$([[ "$enc" == *.enc ]] && echo 1 || echo 0)" "최신 백업 ${enc:-없음}"

# --- 3. 운영·개발 접근 분리 ---------------------------------------------------
devok=0; devinfo=""
for h in $APP_NODES $DATA_NODES mon; do
  g=$(rsh "$h" "id -nG dev 2>/dev/null || echo none")
  devinfo="$devinfo $h:[${g}]"
  if [[ "$g" != none* ]] && [[ " $g " != *" sudo "* ]] && [[ " $g " != *" docker "* ]]; then devok=$((devok + 1)); fi
done
row "운영·개발 분리" "개발자 계정 dev: 로그 열람만 (sudo·docker 없음), 전 노드" "$([ "$devok" -ge 6 ] && echo 1 || echo 0)" "${devok}/6 노드"
allow=$(rsh app-1 "sudo sshd -T 2>/dev/null | awk '/^allowusers/{print \$2, \$3}'" || echo "")
row "운영·개발 분리" "SSH 허용 계정 명시 (ubuntu=운영, dev=개발)" "$([ -n "$allow" ] && echo 1 || echo 0)" "AllowUsers=${allow:-미설정}"
sudolog=$(rsh app-1 "sudo test -f /etc/sudoers.d/yoe-audit && echo yes || echo no")
row "운영·개발 분리" "운영자 sudo 명령 기록" "$([ "$sudolog" = yes ] && echo 1 || echo 0)" "sudoers 기록 설정=${sudolog}"
roles=$(q "select string_agg(rolname || ':' || rolsuper, ',') from pg_roles where rolname in ('yoe','opsmon','replicator');")
owner=$(q "select count(*) from pg_tables where schemaname='public' and tableowner='yoe';")
row "운영·개발 분리" "DB 계정 역할 분리 (앱·감시·복제 모두 비슈퍼유저, 앱은 테이블 소유자 아님)" "$([[ "$roles" != *":t"* ]] && [ "${owner:-1}" = 0 ] && echo 1 || echo 0)" "$roles / 앱 소유 테이블 ${owner}"

# --- 4. 변경 승인 기록 --------------------------------------------------------
nrec=$(find "$REPO/evidence/changes" -name '*.md' 2>/dev/null | wc -l)
last=$(find "$REPO/evidence/changes" -name '*.md' 2>/dev/null | sort | tail -n1)
row "변경 승인 기록" "apply 마다 승인자·사유·plan 해시 기록 (tools/apply.sh)" "$([ "$nrec" -ge 1 ] && echo 1 || echo 0)" "기록 ${nrec}건 ${last:+(최근 $(basename "$last"))}"
row "변경 승인 기록" "코드 변경 이력 (Git) + CI 점검" "$([ -d "$REPO/.git" ] && [ -f "$REPO/.github/workflows/iac-ci.yml" ] && echo 1 || echo 0)" "커밋 $(git -C "$REPO" rev-list --count HEAD 2>/dev/null || echo 0)개, iac-ci.yml"

# --- 5. RTO 4시간 · RPO 15분 --------------------------------------------------
interval=$(rsh mon "sudo grep ^BACKUP_INTERVAL_SECONDS /etc/yoe/node.env | cut -d= -f2"); interval=${interval:-99999}   # node.env 는 root 600
age=$(curl -s --get "$PROM_URL/api/v1/query" --data-urlencode 'query=time() - yoe_backup_last_success_timestamp_seconds' | \
      py -c 'import sys,json; r=json.load(sys.stdin)["data"]["result"]; print(int(float(r[0]["value"][1])) if r else 99999)')
row "RTO 4h · RPO 15m" "논리 사고 RPO ≤ 15분 (백업 주기, 마지막 백업 경과)" "$([ "$interval" -le 900 ] && [ "$age" -le 900 ] && echo 1 || echo 0)" "주기 ${interval}s, 경과 ${age}s"
row "RTO 4h · RPO 15m" "노드 장애 RPO = 0 (동기 복제 2대 중 1대 이상)" "$([ "$(db_counts | awk '{print $3}')" -ge 1 ] && echo 1 || echo 0)" "동기 standby $(db_counts | awk '{print $3}')대"
rb=$(find "$REPO/evidence/rebuild" -name summary.txt 2>/dev/null | sort | tail -n1)
rto=$( [ -n "$rb" ] && sed -n 's/^total_rebuild_seconds=\([0-9]*\).*/\1/p' "$rb" || echo "")   # 줄 끝 주석 제외
row "RTO 4h · RPO 15m" "전체 재구축 RTO ≤ 4시간 (destroy→apply 실측)" "$([ -n "$rto" ] && [ "$rto" -le 14400 ] && echo 1 || echo 0)" "${rto:-미측정}s"

echo >> "$MD"
echo "**합계: 충족 $PASS / $((PASS + FAIL))**" >> "$MD"
mark system check_done "pass=$PASS fail=$FAIL"
echo; echo "충족 $PASS / $((PASS + FAIL))  →  $MD"
