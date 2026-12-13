# S3 규제: 금융 서비스로 확장하면서 규제 요건이 생긴다

## 상황 설정
YoE 가 자체 간편결제(적립금 충전·결제)를 붙이면서 전자금융 수준의 통제를 요구받는다. 과제 안내의 가상 요건을 쓴다.

| 가상 요건 | 현실 근거 (참고) |
|---|---|
| 접근 기록 12개월 보존 | 개인정보의 안전성 확보조치 기준 제8조: 개인정보처리시스템 접속기록 1년 이상 (일부 2년 이상) |
| 저장·전송 구간 암호화 | 같은 기준의 암호화 조치 (전송 구간, 고유식별정보·비밀번호 저장) |
| 운영·개발 접근 분리 | 접근 권한 최소화, 권한 부여 기록 |
| 변경 승인 기록 | 전자금융감독규정의 변경 관리 |
| RTO 4시간 · RPO 15분 | 업무 연속성 계획 |

## 대응 목표
점검 항목 19개 모두 충족. 미충족 항목은 Terraform 변경 한 번(`compliance_hardening = true`)과 운영 절차(`tools/apply.sh`)로 채운다.

## 재현과 측정
```bash
scenarios/s3-regulation/check.sh before
# 개선: ssh-keygen -t ed25519 -f ~/.ssh/yoe_dev_ed25519 -C yoe-dev
#       tfvars: compliance_hardening = true, dev_ssh_public_key = "<위 공개키>"
#       tools/policy-check.sh → tools/apply.sh   (이 apply 자체가 첫 변경 승인 기록이 된다)
scenarios/s3-regulation/check.sh after
```
결과: `runs/<시각>-before|after/checklist.md` (항목별 충족 여부와 근거)

## 개선 전 예상 (설계상 이미 갖춘 것과 없는 것)
| 요건 | 이미 갖춤 | 없음 → 개선 |
|---|---|---|
| 접근 기록 12개월 | DB 개인정보 처리 기록(access_log, 추가만 가능) | 노드 로그는 각 VM 에 흩어지고 약 4주 뒤 회전 → **mon 중앙 수집 + 400일 보존 + 해시 목록 append-only** |
| 저장·전송 암호화 | HTTPS, DB TLS, 개인정보 필드 AES-GCM, 카드번호 미저장 | 백업 파일 평문 → **백업 AES-256 암호화** |
| 운영·개발 분리 | DB 계정 분리(앱·감시·복제, 앱은 소유자 아님) | 모든 사람이 ubuntu(sudo) 한 계정 → **dev 계정(로그 열람만), AllowUsers, sudo 명령 기록** |
| 변경 승인 기록 | Git + CI | apply 기록 없음 → **tools/apply.sh (승인자·사유·plan 해시)** |
| RTO 4h · RPO 15m | 5분 백업, 동기 복제, 재구축 실측 | — |

## 조치와 설계 변경
```diff
# terraform.tfvars
- compliance_hardening = false
- dev_ssh_public_key   = ""
+ compliance_hardening = true
+ dev_ssh_public_key   = "ssh-ed25519 AAAA... yoe-dev"
```
노드 6대의 구성(`terraform_data.provision`)만 다시 실행된다. VM 은 교체하지 않는다.

## 전후 비교
| 요건 | before | after |
|---|---|---|
| 접근 기록 12개월 (5항목) | ⟦⟧/5 | ⟦⟧/5 |
| 저장·전송 암호화 (5항목) | ⟦⟧/5 | ⟦⟧/5 |
| 운영·개발 분리 (4항목) | ⟦⟧/4 | ⟦⟧/4 |
| 변경 승인 기록 (2항목) | ⟦⟧/2 | ⟦⟧/2 |
| RTO·RPO (3항목) | ⟦⟧/3 | ⟦⟧/3 |
| **합계** | ⟦⟧/19 | ⟦⟧/19 |

## 포스트모템 (초안)
- **요약**: 규제 요건 점검에서 ⟦⟧개 항목이 미충족이었다. 서비스 데이터 보호(암호화, DB 권한)는 처음부터 설계에 있었지만, **사람과 운영 기록**(누가 접속했고 무엇을 바꿨는지)이 비어 있었다.
- **근본 원인**: 보안을 '시스템 설정'으로만 보고 '운영 행위의 증적'을 요구사항에 넣지 않았다.
- **재발 방지**: 점검 스크립트를 정기 실행(CI 또는 주간)해 회귀를 잡는다. 남은 과제: 접근 기록을 다른 저장소(오프사이트)에도 복제, 개인정보 키 교체(재암호화) 절차, 인증서를 사설 CA 로.
