# 규칙 7. Egress TCP 포트를 넓은 범위로 열지 않는다 (허용 목록 방식)
#
# 이력: 처음에는 warn 으로 두었다 (MVP 편의상 TCP 전체 포트 허용).
#       S4(시크릿 유출 의심) 포스트모템의 재발 방지책으로 deny 로 올린다.
#       → 넓은 Egress 를 다시 만드는 변경은 plan 단계에서 막힌다.
package main

import rego.v1

wide_port(p) if {
	contains(p, "-")
	parts := split(p, "-")
	to_number(parts[1]) - to_number(parts[0]) > 100
}

deny contains msg if {
	some rc in input.resource_changes
	rc.type == "cloudstack_egress_firewall"
	not "delete" in rc.change.actions
	some rule in rc.change.after.rule
	some p in object.get(rule, "ports", [])
	wide_port(p)
	msg := sprintf("[R7] %s: egress %s 포트 범위 %s 가 너무 넓다 (허용 목록으로 좁힐 것)", [rc.address, rule.protocol, p])
}
