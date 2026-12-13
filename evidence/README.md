# 증빙 (evidence)

스크립트가 자동으로 만드는 폴더와 본인이 캡처할 파일 목록이다. **캡처에서 공용 IP, 키, 계정 정보는 가린다.**

## 자동 생성
| 폴더 | 만드는 스크립트 | 리포트 절 |
|---|---|---|
| `static-analysis/` | (개발 중 생성) 조치 전/후, `v2-*` 가 최종 | 3.3 |
| `changes/` | `tools/apply.sh` 변경 승인 기록 | 3.3, 5.6 |
| (각 부하·S1 실행 폴더 안) | `measure/verify-payments.sh` 결제 정확성 판정 (`load-test.sh`, S1 `run.sh` 가 자동 호출) | 4.1 |
| `policy/` | `tools/policy-check.sh` | 3.3 |
| `rebuild/<시각>/` | `measure/rebuild-time.sh` | 3.2 |
| `load/<시각>-<label>/` | `measure/load-test.sh` | 4.2 |
| `backup-drill/<시각>/` | `measure/backup-restore-drill.sh` | 4.3 |
| `slo/` | `measure/slo-report.sh` | 4.4 |
| `../scenarios/*/runs/` | 시나리오 `run.sh` | 5 |

## 캡처 목록 (제출본에 있는 것)
캡처의 공인 IP 는 `admin_ip`·`<service_ip>` 로 가렸다. 사설 IP(172.29.9.x)는 격리 네트워크 안 주소라 그대로 두었다.
터미널 캡처(01·02·22·32·33·40·41)는 같은 폴더의 원본 출력(`static-analysis/`, `policy/`, `scenarios/*/runs/`)을 화면으로 옮긴 것이다.

| 파일 | 내용 | 보고서 |
|---|---|---|
| 01-terraform-test.png | `terraform test` 8 passed | 그림 5 (3.3) |
| 02-trivy.png | Trivy config 실패 0건 | 그림 6 (3.3) |
| 05-shop.png | 로그인 → 장바구니 → 주문 → 결제 완료 | 그림 7 (3.4) |
| 06-grafana.png · 07-prom-targets.png | YoE Overview 정상 상태, 수집 대상 전부 UP | 3.4 |
| 10-L1.png · 11-L2.png · 12-L3.png | 부하 회차별 Grafana | 3.2 |
| 22-s1-plan.png | `auto_failover` 변경 plan (mon 만 재구성) | 5.3 |
| 32-s4-policy-deny.png | R7 deny — 넓은 Egress 로 되돌리는 plan 거부 | 4.3 |
| 33-s4-blocked.png | S4 개선 후 외부 연결 차단 | 4.3 |
| 40-s3-before.png · 41-s3-after.png | S3 점검 11/19 → 19/19 | 5.6 |

Apply 완료 화면과 콘솔 인스턴스 목록은 캡처 대신 원본 로그로 남겼다: `rebuild/20261213T114126Z/apply.log`(Apply complete), `state-after.txt`(자원 목록), `changes/`(apply 9회 승인 기록).

## 시연 영상 (`videos/`)
| 파일 | 내용 |
|---|---|
| s1-before-*.mp4 · s1-after-*.mp4 | S1 수동 승격 / 자동 승격 — Grafana + 대응 터미널, Alertmanager |
| s4-before-*.mp4 · s4-after-*.mp4 | S4 탐지·격리 / Egress 차단 — Grafana + 대응 터미널, Alertmanager |
