# Evaluate against `terraform show -json` plan output:
#   conftest test plan.json --policy policies --namespace nlb
package nlb
import rego.v1

required_tags := {"ManagedBy", "Module", "Environment", "Project", "Owner", "CostCenter"}

resources := [rc | some rc in input.resource_changes; rc.mode == "managed"; rc.change.after != null]

nlbs := [rc | some rc in resources; rc.type == "aws_lb"]

environment(rc) := object.get(object.get(rc.change.after, "tags", {}), "Environment", "")

regulated_environments := {"prod", "staging"}

# Tags the module sets itself (locals.common_tags). Environment comes from
# var.environment, which is validated. Project, Owner and CostCenter come from the
# caller's var.tags and nothing enforces them.
module_tags := {"ManagedBy", "Module", "Environment"}

# A value only known at apply is left out of change.after and marked true in
# change.after_unknown. A missing or null attribute that is NOT marked unknown is
# genuinely unset.
unknown(rc, attr) if object.get(object.get(rc.change, "after_unknown", {}), attr, false) == true

# Any unknown tag value makes the whole tags map unknown in plan JSON; a single tag
# can also be marked unknown on its own.
tag_unknown(rc, _) if unknown(rc, "tags")

tag_unknown(rc, tag) if {
	tags_unknown := object.get(object.get(rc.change, "after_unknown", {}), "tags", {})
	is_object(tags_unknown)
	object.get(tags_unknown, tag, false) == true
}

# A tag counts as set only when it is a non-empty string. A null tags map or a null
# tag value is not set (object.get on a null map is undefined, so the old
# `== ""` comparison never fired for those).
tag_set(after, tag) if {
	value := object.get(object.get(after, "tags", {}), tag, null)
	is_string(value)
	value != ""
}

# AWS provider 6.x can report boolean flags as strings in plan JSON. Accept both forms.
flag_true(after, attr) if object.get(after, attr, null) in {true, "true"}

flag_false(after, attr) if object.get(after, attr, null) in {false, "false"}

# 1. NLB must be internal. The module hardcodes internal = true, so a value only
#    known at apply is not denied.
deny contains sprintf("%s: NLB must be internal (internal = true)", [rc.address]) if {
	some rc in nlbs
	not flag_true(rc.change.after, "internal")
	not unknown(rc, "internal")
}

# 2. Access logs must be enabled. The module hardcodes enabled = true, so an
#    access_logs block (or its enabled flag) only known at apply is not denied.
deny contains sprintf("%s: access logs must be enabled", [rc.address]) if {
	some rc in nlbs
	not unknown(rc, "access_logs")
	logs := object.get(rc.change.after, "access_logs", [])
	count([l | some i, l in logs; access_log_enabled(rc, i, l)]) == 0
}

access_log_enabled(_, _, l) if flag_true(l, "enabled")

access_log_enabled(rc, i, _) if {
	logs_unknown := object.get(object.get(rc.change, "after_unknown", {}), "access_logs", [])
	is_array(logs_unknown)
	object.get(object.get(logs_unknown, i, {}), "enabled", false) == true
}

# 3. Required tags. A module-set tag that is only known at apply counts as set; a
#    caller tag (Project, Owner, CostCenter) only known at apply is still denied,
#    because nothing enforces it.
deny contains sprintf("%s missing tag %s", [rc.address, key]) if {
	some rc in resources
	rc.type in {"aws_lb", "aws_lb_target_group", "aws_security_group"}
	some key in required_tags
	not tag_set(rc.change.after, key)
	not module_tag_unknown(rc, key)
}

module_tag_unknown(rc, key) if {
	key in module_tags
	tag_unknown(rc, key)
}

# 4. Deletion protection in regulated environments. A precondition in main.tf
#    enforces it at apply, so a value only known at apply is not denied.
deny contains sprintf("%s: deletion_protection must be true in %s", [rc.address, environment(rc)]) if {
	some rc in nlbs
	environment(rc) in regulated_environments
	not flag_true(rc.change.after, "enable_deletion_protection")
	not unknown(rc, "enable_deletion_protection")
}

# 5. No internet-facing NLB (internal false or "false"; internal is hardcoded
#    true, so an unknown value never matches).
deny contains sprintf("%s: NLB must not be internet-facing", [rc.address]) if {
	some rc in nlbs
	rc.change.after.load_balancer_type == "network"
	flag_false(rc.change.after, "internal")
}

# 6. TLS listeners must use a strong policy. The listeners variable validation
#    requires an ELBSecurityPolicy-TLS13-* policy, so an ssl_policy only known at
#    apply is not denied.
deny contains sprintf("%s: TLS listener must use TLS 1.2+ policy", [rc.address]) if {
	some rc in resources
	rc.type == "aws_lb_listener"
	rc.change.after.protocol == "TLS"
	not startswith(object.get(rc.change.after, "ssl_policy", ""), "ELBSecurityPolicy-TLS13")
	not unknown(rc, "ssl_policy")
}

# 7. Warn if no alarms in prod
warn contains sprintf("%s: no CloudWatch alarms in prod — confirm monitoring coverage", [rc.address]) if {
	some rc in nlbs
	environment(rc) == "prod"
	count([a | some a in resources; a.type == "aws_cloudwatch_metric_alarm"]) == 0
}

# 8. Warn if cross-zone is on (cost impact): true or "true". A value only known
#    at apply also warns, because nothing keeps it off.
warn contains sprintf("%s: cross-zone load balancing is enabled — cross-AZ data transfer charges apply", [rc.address]) if {
	some rc in nlbs
	cross_zone_possible(rc)
}

cross_zone_possible(rc) if flag_true(rc.change.after, "enable_cross_zone_load_balancing")

cross_zone_possible(rc) if unknown(rc, "enable_cross_zone_load_balancing")
