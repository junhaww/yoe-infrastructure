# 실행 요약: 20261213T122732Z-before

## 타임라인 (T+ 는 장애 주입 기준 초)

| 시각 (UTC) | T+ (s) | 주체 | 사건 | 내용 |
|---|---|---|---|---|
| 12:27:32.931 | -13.5 | system | precheck | mode=before target=app-2 strict_egress=false |
| 12:27:42.264 | -4.2 | system | leak_commit_check | gitleaks exit=1 |
| 12:27:45.244 | -1.2 | system | sink_ready | mon:4444 (simulated attacker server, records size/time only) |
| 12:27:46.446 | +0.0 | system | inject | start beacon on app-2 -> 172.29.9.31:4444 every 5s |
| 12:27:47.553 | +1.1 | system | external_port_check | github.com:22 from app-2 => open |
| 12:27:49.109 | +2.7 | attacker | exfil:first_received | 122 bytes |
| 12:28:01.614 | +15.2 | auto | alert:firing:UnexpectedEgress | 172.29.9.12 에서 허용 목록 밖 목적지 172.29.9.31:4444 로 통신 |
| 12:28:01.995 | +15.5 | auto | detected:UnexpectedEgress | Prometheus ALERTS |
| 12:28:02.066 | +15.6 | human | ack_alert | operator acknowledged UnexpectedEgress |
| 12:28:07.531 | +21.1 | human | evidence_collected | ss, process list, journal, ufw status |
| 12:28:08.285 | +21.8 | human | contain_done | stopped beacon unit, host egress deny 172.29.9.31:4444 |
| 12:28:09.110 | +22.7 | attacker | exfil:last_received | total 5 sends |
| 12:28:13.384 | +26.9 | system | cleanup_done | sim units removed, temporary ufw rules removed |

## 핵심 수치

| 지표 | 값 |
|---|---|
| 탐지까지 (주입 → 첫 경보/감시기 인지) | 15.2 s |
| 격리(차단) 조치까지 | 21.8 s |
| 외부(모의)로 나간 유출 전송 횟수 | 5 회 |
