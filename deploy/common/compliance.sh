#!/usr/bin/env bash
# S3 개선 (COMPLIANCE=true) 일 때만 켜지는 노드 공통 통제. false 면 되돌린다 (개선 전 상태 재현).
#   1) 운영·개발 접근 분리: 운영자 ubuntu(sudo, docker) / 개발자 dev(로그 열람만, sudo·docker·DB 접근 없음)
#   2) 운영자 행위 기록: sudo 실행 명령 로그
#   3) 접근 기록 전송: SSH·sudo·컨테이너(DB 접속, 앱 접근) 로그를 mon 의 수집 서버로 (rsyslog TCP 6514)
set -Eeuo pipefail
set -a; . /etc/yoe/node.env; set +a
FWD=/etc/rsyslog.d/90-yoe-forward.conf
SSHD=/etc/ssh/sshd_config.d/70-yoe-users.conf
SUDO=/etc/sudoers.d/yoe-audit

if [ "${COMPLIANCE:-false}" = "true" ]; then
  id dev >/dev/null 2>&1 || useradd --create-home --shell /bin/bash dev
  usermod -G systemd-journal,adm dev            # 로그 읽기만
  gpasswd -d dev sudo >/dev/null 2>&1 || true
  gpasswd -d dev docker >/dev/null 2>&1 || true
  install -d -m 700 -o dev -g dev /home/dev/.ssh
  # 공개키는 공백이 있어 env 파일에 base64 로 담겨 온다
  printf '%s' "$DEV_SSH_PUBLIC_KEY_B64" | base64 -d > /home/dev/.ssh/authorized_keys
  chown dev:dev /home/dev/.ssh/authorized_keys
  chmod 600 /home/dev/.ssh/authorized_keys
  printf 'AllowUsers ubuntu dev\n' > "$SSHD"
  printf 'Defaults logfile=/var/log/sudo.log\nDefaults log_input, log_output\n' > "$SUDO"
  chmod 440 "$SUDO"
  visudo -cf "$SUDO" >/dev/null

  if [ "$ROLE" = "mon" ]; then
    # mon 자신의 접근 기록은 바로 수집 디렉터리로 (수집 서버 설정은 mon/audit-server.sh)
    cat > "$FWD" <<'RSYS'
template(name="YoeAuditLocal" type="string" string="/srv/audit/%HOSTNAME%/%PROGRAMNAME%.log")
if ($syslogfacility-text == 'auth' or $syslogfacility-text == 'authpriv' or $programname startswith 'yoe-' or $programname == 'sudo') then {
  action(type="omfile" dynaFile="YoeAuditLocal" dirCreateMode="0750" fileCreateMode="0640")
}
RSYS
  else
    # 수집 서버가 멈추면 디스크 큐에 쌓았다가 다시 보낸다 (기록 유실 방지)
    cat > "$FWD" <<RSYS
if (\$syslogfacility-text == 'auth' or \$syslogfacility-text == 'authpriv' or \$programname startswith 'yoe-' or \$programname == 'sudo') then {
  action(type="omfwd" target="${MON_IP}" port="6514" protocol="tcp"
         queue.type="LinkedList" queue.filename="yoe_fwd" queue.saveOnShutdown="on" action.resumeRetryCount="-1")
}
RSYS
  fi
else
  rm -f "$FWD" "$SSHD" "$SUDO"
  if id dev >/dev/null 2>&1; then userdel -r dev >/dev/null 2>&1 || true; fi
fi
sshd -t
systemctl restart ssh
systemctl restart rsyslog
