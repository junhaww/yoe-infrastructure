#!/usr/bin/env bash
# S3 개선: 모든 노드의 접근 기록(SSH 로그인, sudo, DB 접속, 앱 접근 로그)을 mon 에 모은다.
#   - 수신: rsyslog TCP 6514 (내부망만, ufw)
#   - 저장: /srv/audit/<host>/<program>.log, 매일 회전, 400일 보존 (1년 이상 요건)
#   - 위변조 탐지: 회전된 파일의 SHA-256 을 manifest 에 추가 기록 (append-only 속성 chattr +a)
# COMPLIANCE=false 면 수신 설정을 지운다 (개선 전 상태 재현)
set -Eeuo pipefail
set -a; . /etc/yoe/node.env; set +a
CONF=/etc/rsyslog.d/10-yoe-audit-server.conf
if [ "${COMPLIANCE:-false}" != "true" ]; then
  rm -f "$CONF" /etc/logrotate.d/yoe-audit
  systemctl restart rsyslog
  exit 0
fi
install -d -m 750 -o syslog -g adm /srv/audit
# Ubuntu 의 rsyslogd AppArmor 프로필은 /var/log 밖 쓰기를 막는다 (mkdir DENIED → 기록을 버림).
# 수집 디렉터리만 허용하는 로컬 규칙을 더하고 프로필을 다시 읽는다.
AA_LOCAL=/etc/apparmor.d/local/usr.sbin.rsyslogd
if [ -f /etc/apparmor.d/usr.sbin.rsyslogd ]; then
  grep -q '^/srv/audit/' "$AA_LOCAL" 2>/dev/null || printf '/srv/audit/ rw,\n/srv/audit/** rwk,\n' >> "$AA_LOCAL"
  apparmor_parser -r /etc/apparmor.d/usr.sbin.rsyslogd
fi
cat > "$CONF" <<'CONFEOF'
module(load="imtcp")
template(name="YoeAuditFile" type="string" string="/srv/audit/%HOSTNAME%/%PROGRAMNAME%.log")
ruleset(name="yoe_remote") {
  action(type="omfile" dynaFile="YoeAuditFile" dirCreateMode="0750" fileCreateMode="0640" dirOwner="syslog" fileOwner="syslog" fileGroup="adm")
}
input(type="imtcp" port="6514" ruleset="yoe_remote")
CONFEOF
cat > /etc/logrotate.d/yoe-audit <<'ROT'
/srv/audit/*/*.log {
  daily
  rotate 400
  dateext
  compress
  delaycompress
  missingok
  notifempty
  sharedscripts
  postrotate
    find /srv/audit -name '*.gz' -newer /srv/audit/MANIFEST.sha256 -exec sha256sum {} + >> /srv/audit/MANIFEST.sha256 2>/dev/null || true
    systemctl kill -s HUP rsyslog.service
  endscript
}
ROT
touch /srv/audit/MANIFEST.sha256
chattr +a /srv/audit/MANIFEST.sha256 2>/dev/null || true
systemctl restart rsyslog
