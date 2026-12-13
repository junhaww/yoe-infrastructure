#!/usr/bin/env bash
# 논리 백업 루프 (mon 호스트의 systemd 서비스 yoe-backup).
#   - BACKUP_INTERVAL_SECONDS 마다 pg_dump -Fc (TLS 접속, 읽기 전용 계정 opsmon)
#   - 대상: standby 우선 (primary 부하를 피한다), 없으면 primary
#   - COMPLIANCE=true (S3 개선) 이면 AES-256 으로 암호화한 파일만 남긴다 (*.dump.enc)
#   - 파일: /srv/backups/yoe-<UTC>.dump[.enc] + .sha256 + .meta (backup_utc = 스냅샷 시작 시각)
#   - 48시간 지난 백업은 지운다. 3번째 사본은 PC 로 가져간다 (measure/backup-pull.sh, 3-2-1 의 1)
#   - node_exporter textfile 로 마지막 성공 시각과 크기를 내보낸다
#   사용법: backup-loop.sh [--once]
set -uo pipefail
set -a; . /etc/yoe/node.env; set +a
export PGPASSWORD="$DB_MONITOR_PASSWORD" PGCONNECT_TIMEOUT=3 PGSSLMODE=require
INTERVAL="${BACKUP_INTERVAL_SECONDS:-300}"
DIR=/srv/backups
PROM=/var/lib/prometheus/node-exporter/backup.prom
ONCE=false
[ "${1:-}" = "--once" ] && ONCE=true

role_of() { psql -h "$1" -U opsmon -d postgres -tAX -c 'select pg_is_in_recovery()' 2>/dev/null; }

pick_source() {
  local standby="" primary="" ip
  IFS=',' read -r -a ips <<< "$DATA_IPS"
  for ip in "${ips[@]}"; do
    case "$(role_of "$ip")" in
      t) [ -z "$standby" ] && standby=$ip ;;
      f) [ -z "$primary" ] && primary=$ip ;;
    esac
  done
  echo "${standby:-$primary}"
}

metric() { awk -v k="$1" '$1==k {print $2}' "$PROM" 2>/dev/null; }
last_ok=$(metric yoe_backup_last_success_timestamp_seconds); last_ok=${last_ok:-0}
last_size=$(metric yoe_backup_last_size_bytes); last_size=${last_size:-0}
last_dur=$(metric yoe_backup_last_duration_seconds); last_dur=${last_dur:-0}
failures=$(metric yoe_backup_failures_total); failures=${failures:-0}

write_metrics() {
  cat > "$PROM.tmp" <<EOF
# TYPE yoe_backup_last_success_timestamp_seconds gauge
yoe_backup_last_success_timestamp_seconds $last_ok
# TYPE yoe_backup_last_size_bytes gauge
yoe_backup_last_size_bytes $last_size
# TYPE yoe_backup_last_duration_seconds gauge
yoe_backup_last_duration_seconds $last_dur
# TYPE yoe_backup_failures_total counter
yoe_backup_failures_total $failures
# TYPE yoe_backup_encrypted gauge
yoe_backup_encrypted $([ "${COMPLIANCE:-false}" = true ] && echo 1 || echo 0)
EOF
  mv "$PROM.tmp" "$PROM"
}

while true; do
  start=$(date +%s)
  stamp=$(date -u +%Y%m%dT%H%M%SZ)
  src=$(pick_source)
  out=""
  if [ -n "$src" ]; then
    snapshot_utc=$(date -u +%FT%T.%3NZ)
    if [ "${COMPLIANCE:-false}" = "true" ]; then
      out="$DIR/yoe-$stamp.dump.enc"
      pg_dump -h "$src" -U opsmon -d yoe -Fc | \
        openssl enc -aes-256-cbc -pbkdf2 -iter 200000 -salt -pass env:BACKUP_PASSPHRASE -out "$out.part"
      rc=$?
    else
      out="$DIR/yoe-$stamp.dump"
      pg_dump -h "$src" -U opsmon -d yoe -Fc -f "$out.part"
      rc=$?
    fi
    if [ "$rc" -eq 0 ]; then
      mv "$out.part" "$out"
      (cd "$DIR" && sha256sum "$(basename "$out")" > "$(basename "$out").sha256")
      counts=$(psql -h "$src" -U opsmon -d yoe -tAX -c \
        "select concat((select count(*) from payments), ',', (select count(*) from drill_markers), ',', (select count(*) from orders))" 2>/dev/null || echo "?,?,?")
      IFS=',' read -r n_pay n_mark n_ord <<< "$counts"
      printf 'backup_utc=%s\nsource=%s\nencrypted=%s\npayments=%s\ndrill_markers=%s\norders=%s\n' \
        "$snapshot_utc" "$src" "${COMPLIANCE:-false}" "$n_pay" "$n_mark" "$n_ord" > "$out.meta"
      chmod 640 "$out" "$out.sha256" "$out.meta"
      last_ok=$(date +%s); last_size=$(stat -c %s "$out"); last_dur=$(( last_ok - start ))
      echo "[backup] $snapshot_utc ok source=$src size=$last_size encrypted=${COMPLIANCE:-false}"
    else
      rm -f "$out.part"; failures=$((failures + 1)); out=""
      echo "[backup] $stamp FAILED source=$src" >&2
    fi
  else
    failures=$((failures + 1))
    echo "[backup] $stamp no database reachable" >&2
  fi
  write_metrics
  find "$DIR" -name 'yoe-*' -mmin +2880 -delete
  if $ONCE; then echo "$out"; [ -n "$out" ]; exit $?; fi
  wait_s=$(( INTERVAL - ( $(date +%s) - start ) ))
  sleep $(( wait_s > 5 ? wait_s : 5 ))
done
