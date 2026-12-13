# 정책 단위 테스트: 일부러 규칙을 어긴 입력이 실제로 걸러지는지 확인한다 (conftest verify)
package main

import rego.v1

inst(addr, role, tags_extra, expunge) := {
	"address": addr, "type": "cloudstack_instance", "change": {"actions": ["create"], "after": {
		"expunge": expunge,
		"tags": object.union({"project": "yoe", "role": role, "owner": "32235033"}, tags_extra),
	}},
}

fw(cidrs) := {"address": "cloudstack_firewall.admin", "type": "cloudstack_firewall", "change": {
	"actions": ["create"],
	"after": {"rule": [{"cidr_list": cidrs, "protocol": "tcp", "ports": ["2201"]}]},
}}

egress(proto, ports) := {"address": "cloudstack_egress_firewall.main", "type": "cloudstack_egress_firewall", "change": {
	"actions": ["create"],
	"after": {"rule": [{"cidr_list": ["172.29.9.0/24"], "protocol": proto, "ports": ports}]},
}}

good := {"resource_changes": [
	inst("cloudstack_instance.node[\"app-1\"]", "app", {}, true),
	inst("cloudstack_instance.node[\"app-2\"]", "app", {}, true),
	inst("cloudstack_instance.node[\"data-1\"]", "data", {}, true),
	fw(["192.0.2.0/24"]),
	egress("tcp", ["80", "443"]),
]}

test_good_plan_passes if {
	count(deny) == 0 with input as good
	# R7 이 deny 로 올라가 warn 규칙이 더 없다 (S4 재발 방지)
}

test_r1_open_to_world_denied if {
	bad := {"resource_changes": array.concat(good.resource_changes, [fw(["0.0.0.0/0"])])}
	some m in deny with input as bad
	startswith(m, "[R1]")
}

test_r2_missing_tag_denied if {
	i := {"address": "x", "type": "cloudstack_instance", "change": {"actions": ["create"], "after": {"expunge": true, "tags": {"project": "yoe", "role": "app"}}}}
	bad := {"resource_changes": array.concat(good.resource_changes, [i])}
	some m in deny with input as bad
	startswith(m, "[R2]")
}

test_r3_too_many_instances_denied if {
	many := [inst(sprintf("i%d", [n]), "app", {}, true) | some n in numbers.range(1, 7)]
	some m in deny with input as {"resource_changes": many}
	startswith(m, "[R3]")
}

test_r4_single_app_denied if {
	one := {"resource_changes": [inst("a", "app", {}, true), inst("d", "data", {}, true)]}
	some m in deny with input as one
	startswith(m, "[R4]")
}

test_r5_no_expunge_denied if {
	bad := {"resource_changes": array.concat(good.resource_changes, [inst("y", "data", {}, false)])}
	some m in deny with input as bad
	startswith(m, "[R5]")
}

test_r6_egress_all_denied if {
	bad := {"resource_changes": array.concat(good.resource_changes, [egress("all", [])])}
	some m in deny with input as bad
	startswith(m, "[R6]")
}

test_r7_wide_egress_flagged if {
	bad := {"resource_changes": array.concat(good.resource_changes, [egress("tcp", ["1-65535"])])}
	some m in deny with input as bad   # S4 재발 방지로 warn → deny
	startswith(m, "[R7]")
}

test_deleted_resources_ignored if {
	gone := {"address": "z", "type": "cloudstack_firewall", "change": {"actions": ["delete"], "after": null}}
	count(deny) == 0 with input as {"resource_changes": array.concat(good.resource_changes, [gone])}
}
