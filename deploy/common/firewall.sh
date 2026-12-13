#!/usr/bin/env bash
# 호스트 방화벽(ufw). VR 방화벽 뒤에 한 겹 더 두는 심층 방어다.
#   인바운드: 역할별로 필요한 포트만, 필요한 출발지에서만 연다.
#   아웃바운드: STRICT_EGRESS=true 일 때 허용 목록 방식(기본 거부)으로 바꾼다 (S4 개선).
# 컨테이너는 network_mode: host 로 띄우므로 이 규칙이 그대로 적용된다.
set -Eeuo pipefail
ROLE="${1:?role}"
set -a; . /etc/yoe/node.env; set +a

IFS=',' read -r -a ADMIN <<< "$ADMIN_CIDRS"
IFS=',' read -r -a APPS <<< "$APP_IPS"
IFS=',' read -r -a DATAS <<< "$DATA_IPS"

ufw --force reset >/dev/null
ufw default deny incoming >/dev/null
ufw logging low >/dev/null

allow_in() { # port proto from...
  local port=$1 proto=$2; shift 2
  for src in "$@"; do ufw allow in proto "$proto" from "$src" to any port "$port" >/dev/null; done
}

# 관리 SSH: VPN 대역(포트포워딩은 출발지 주소를 유지한다)과 내부망
allow_in 22 tcp "${ADMIN[@]}" "$NETWORK_CIDR"
# node_exporter: 모니터링 노드만
allow_in 9100 tcp "$MON_IP"

case "$ROLE" in
  app)
    # VR 로드 밸런서(TLS 통과)는 내부망 주소로 들어온다
    allow_in 8443 tcp "$NETWORK_CIDR"
    ;;
  data)
    allow_in 5432 tcp "${APPS[@]}" "${DATAS[@]}" "$MON_IP"
    allow_in 6379 tcp "${APPS[@]}" "$MON_IP"
    allow_in 9187 tcp "$MON_IP"
    allow_in 9121 tcp "$MON_IP"
    ;;
  mon)
    # VR 포트포워딩으로 들어온다. 출발지가 VPN 주소 그대로인지 VR 주소로 바뀌는지에 상관없이 열리도록 내부망도 허용
    allow_in 3000 tcp "${ADMIN[@]}" "$NETWORK_CIDR"
    allow_in 9090 tcp "${ADMIN[@]}" "$NETWORK_CIDR"
    allow_in 9093 tcp "${ADMIN[@]}" "$NETWORK_CIDR"
    # 모의 PG: 앱 서버만
    allow_in 9400 tcp "${APPS[@]}"
    # S3: 접근 기록 중앙 수집 (rsyslog TCP)
    [ "${COMPLIANCE:-false}" = "true" ] && allow_in 6514 tcp "$NETWORK_CIDR"
    ;;
esac

if [ "${STRICT_EGRESS:-false}" = "true" ]; then
  ufw default deny outgoing >/dev/null
  allow_out() { # port proto to...
    local port=$1 proto=$2; shift 2
    for dst in "$@"; do ufw allow out proto "$proto" to "$dst" port "$port" >/dev/null; done
  }
  # 공통: 이름 해석, 패키지/이미지 저장소, 시간 동기화
  allow_out 53 udp any; allow_out 53 tcp any
  allow_out 80 tcp any; allow_out 443 tcp any
  allow_out 123 udp any
  allow_out 67 udp any   # DHCP 갱신 (막으면 임대가 끝날 때 IP 를 잃는다)
  case "$ROLE" in
    app)
      allow_out 5432 tcp "${DATAS[@]}"
      allow_out 6379 tcp "$DATA1_IP"
      allow_out 9400 tcp "$MON_IP"
      ;;
    data)
      allow_out 5432 tcp "${DATAS[@]}"
      ;;
    mon)
      # 수집 대상 포트만 (내부망 전체를 열지 않는다)
      for p in 22 8443 9100 9121 9187 5432 6379; do allow_out "$p" tcp "$NETWORK_CIDR"; done
      ;;
  esac
  [ "${COMPLIANCE:-false}" = "true" ] && allow_out 6514 tcp "$MON_IP"
  # 허용되지 않은 아웃바운드 시도는 [UFW BLOCK] 로그(logging low)로 남고 egress-watch 가 센다
else
  ufw default allow outgoing >/dev/null
fi

ufw --force enable >/dev/null
ufw status verbose | head -n 5
