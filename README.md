# YoE · 소규모 의류 브랜드 자사몰 인프라

인프라 설계 및 구축 최종 과제 (2026-2) · 32235033 황준하

작은 의류 브랜드의 자사몰을, **중복 결제와 확정 결제 데이터의 손실 및 변조를 방지하도록**(1순위 가용성)
그리고 **고객 개인정보를 보호하도록**(2순위 보안·규제) Solid Cloud(CloudStack) 위에 Terraform 으로 만들고,
부하·장애·보안 사고·규제 요건을 재현해 수치로 검증했다.

YoE는 소규모 의류 브랜드의 자체 판매 채널을 가정한 서비스로, 상품 조회부터 주문·모의 결제 및 주문 내역 조회까지 지원한다. 실제 PG 연동과 배송은 범위 밖이다.

![아키텍처](docs/img/architecture.svg)

## 주요 수치
| 항목 | 목표 | 실측 |
|---|---|---|
| 확정 결제 손실 (DB primary 장애 중) | 0건 | **0건** (S1 2회 3,367건 · 부하 4회 45,579건 중) |
| 중복 결제 | 0건 | **0건** (DB 48,946 = PG 승인 48,946) |
| DB 장애 → 결제 재개 (자동 승격) | 1분 이내 | **21 s** (수동 승격 236 s) |
| 결제 API 성공률 (24h) | 99.9% | 89.1% (S1 장애 훈련 2회 포함 — REPORT 4.4) |
| 운영자 실수 RPO / RTO | 5분 / 15분 | **18.1 s / 6.8 s** (암호화 백업) |
| 전체 재구축 (destroy → apply → 응답) | 4시간 이내 | **5.2 분** (314 s) |
| 규제 점검 (S3) | 19/19 | 11 → **19** |
| 유출 전송 (S4, 개선 후) | 0회 | **0회** (개선 전 5회) |
| 월 비용 (AWS 환산) | — | ≈ $150 (LCU 및 추가 트래픽 제외, 주문당 ≈ $0.075) |

## 구성
| 노드 | 사양 | 역할 |
|---|---|---|
| 가상 라우터 | 플랫폼 | LB 443 (HAProxy, TLS 통과, 헬스체크), 방화벽(VPN 대역만), 포트포워딩, Egress |
| app-1, app-2 | Small | FastAPI 쇼핑몰 API (주문·결제·대사, TLS) |
| data-1~3 | Small | PostgreSQL 16 동기 복제 (ANY 1 of 2), TLS, 결제 원장 append-only + 해시 체인. data-1 에 Valkey |
| mon | Small | Prometheus·Alertmanager·Grafana, DB 감시기(자동 승격·재지정), 5분 백업, 모의 PG, 접근 기록 수집 |

## 실행 방법
순서와 캡처 목록: **[구축·검증 가이드](docs/GUIDE.md)** · 요구사항: [설계 명세](docs/SPEC.md) · 보고서: [PDF](docs/REPORT.pdf) / [Markdown](docs/REPORT.md)
```bash
cp terraform/terraform.tfvars.example terraform/terraform.tfvars   # 값 입력 (Git 제외)
cd terraform && terraform init && terraform test && cd ..          # 자격증명 없이 설계 검증
tools/policy-check.sh && tools/apply.sh                            # 정책 검사 → 승인 기록 → 배포 (VPN)
tools/setup-ops.sh                                                 # 접속 확인
```
- 측정: `measure/load-test.sh`, `measure/verify-payments.sh`, `measure/backup-restore-drill.sh`, `measure/rebuild-time.sh`, `measure/slo-report.sh`
- 시나리오: `scenarios/s1-node-failure/run.sh before|after`, `scenarios/s3-regulation/check.sh before|after`, `scenarios/s4-secret-egress/run.sh before|after`

## 저장소 구조
```
├─ README.md · ai-log.md · THIRD_PARTY.md
├─ docs/        SPEC.md(요구사항), GUIDE.md(실행), REPORT.md/.pdf, img/
├─ terraform/   *.tf, tests/(mock 테스트), policy/(Conftest), terraform.tfvars.example
├─ deploy/      노드 역할별 구성 (common, app, data, mon)
├─ app/         쇼핑몰 API (FastAPI) + 화면 + Dockerfile
├─ tests/k6/    구매 흐름 부하 테스트
├─ measure/     측정·검증 스크립트
├─ scenarios/   S1 · S3 · S4 재현·대응 스크립트와 실행 기록
├─ tools/       정책 검사, 승인 기록 apply, 접속 설정, 제출 zip, 보고서 빌드
├─ evidence/    증빙
└─ .github/workflows/iac-ci.yml
```

## 테스트 계정
`user0001@yoe.test` ~ `user0300@yoe.test`, 비밀번호 `yoe-test-1234` (테스트 데이터, 실사용자 없음). 결제 카드 토큰 `tok_test_ok`(승인) / `tok_test_decline`(거절).

## 보안 메모
tfvars, tfstate, 키, `ops/` 접속 파일은 `.gitignore` 대상이다. 시연 영상과 일부 접속 정보가 보이는 캡처는 공개본에서 제외했다. 제출 zip 은 `tools/make-submission.sh` 가 금지 파일 검사와 gitleaks 를 통과해야 만들어진다.

## 공개 저장소
[GitHub 저장소](https://github.com/junhaww/yoe-infrastructure).


공개본의 CloudStack API 주소, 영역, VPN·내부 주소 및 리소스 UUID는 예시 값이다. 실행 전에 로컬 terraform.tfvars에서 api_url, zone_name, admin_cidrs, service_cidrs와 인증 정보를 본인 환경에 맞게 설정한다. 보고서와 증빙의 일부 화면에서 접속 정보를 가렸다. 원본 파일을 기준으로 만든 검증 해시는 공개본과 다를 수 있다.
