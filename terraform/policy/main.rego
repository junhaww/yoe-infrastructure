# YoE 인프라 정책 (terraform plan JSON 대상)
#   terraform plan -out tf.plan && terraform show -json tf.plan > plan.json
#   conftest test plan.json -p policy/
package main

import rego.v1

changes := [rc |
	some rc in input.resource_changes
	not "delete" in rc.change.actions
]

instances := [rc | some rc in changes; rc.type == "cloudstack_instance"]

# 규칙 1. 인바운드 방화벽을 인터넷 전체(0.0.0.0/0)에 열지 않는다 (SSH, 대시보드, 서비스 모두)
deny contains msg if {
	some rc in changes
	rc.type == "cloudstack_firewall"
	some rule in rc.change.after.rule
	some cidr in rule.cidr_list
	cidr == "0.0.0.0/0"
	msg := sprintf("[R1] %s: 방화벽 규칙이 0.0.0.0/0 에 포트 %v 를 연다", [rc.address, rule.ports])
}

# 규칙 2. 모든 VM 에 필수 태그(project, role, owner)가 있어야 한다 (비용·소유자 추적)
required_tags := {"project", "role", "owner"}

deny contains msg if {
	some rc in instances
	tags := object.get(rc.change.after, "tags", {})
	missing := required_tags - {k | some k, _ in tags}
	count(missing) > 0
	msg := sprintf("[R2] %s: 필수 태그 누락 %v", [rc.address, missing])
}

# 규칙 3. VM 수 상한 (학생 쿼터 6 vCPU 를 넘는 계획을 apply 전에 막는다)
max_instances := 6

deny contains msg if {
	count(instances) > max_instances
	msg := sprintf("[R3] VM %d대 계획: 상한 %d대를 넘는다", [count(instances), max_instances])
}

# 규칙 4. API 서버는 2대 이상 (이중화 요구사항)
deny contains msg if {
	app := [rc | some rc in instances; rc.change.after.tags.role == "app"]
	count(app) < 2
	msg := sprintf("[R4] API 서버가 %d대: 이중화를 위해 2대 이상이어야 한다", [count(app)])
}

# 규칙 5. destroy 때 VM 을 휴지통에 남기지 않는다 (쿼터·비용 즉시 회수)
deny contains msg if {
	some rc in instances
	not rc.change.after.expunge
	msg := sprintf("[R5] %s: expunge = true 가 아니다", [rc.address])
}

# 규칙 6. Egress 에 protocol=all 규칙을 두지 않는다
deny contains msg if {
	some rc in changes
	rc.type == "cloudstack_egress_firewall"
	some rule in rc.change.after.rule
	lower(rule.protocol) == "all"
	msg := sprintf("[R6] %s: egress protocol=all 규칙 금지", [rc.address])
}
