package nlb
import rego.v1

good_tags(env) := {"ManagedBy": "devotica-terraform", "Module": "terraform-aws-nlb", "Environment": env, "Project": "p", "Owner": "o", "CostCenter": "c"}

nlb(env, overrides) := {
	"address": "module.nlb.aws_lb.this", "type": "aws_lb", "mode": "managed",
	"change": {"after": object.union({
		"internal": true,
		"load_balancer_type": "network",
		"enable_deletion_protection": true,
		"enable_cross_zone_load_balancing": false,
		"access_logs": [{"bucket": "log-archive", "enabled": true}],
		"tags": good_tags(env),
	}, overrides)},
}

target_group(overrides) := {
	"address": "module.nlb.aws_lb_target_group.this[\"app\"]", "type": "aws_lb_target_group", "mode": "managed",
	"change": {"after": object.union({"tags": good_tags("prod")}, overrides)},
}

tls_listener(policy) := {
	"address": "module.nlb.aws_lb_listener.this[\"tls-443\"]", "type": "aws_lb_listener", "mode": "managed",
	"change": {"after": {"protocol": "TLS", "ssl_policy": policy}},
}

alarm := {"address": "module.nlb.aws_cloudwatch_metric_alarm.target_reset_count[0]", "type": "aws_cloudwatch_metric_alarm", "mode": "managed", "change": {"after": {}}}

compliant := {"resource_changes": [nlb("prod", {}), target_group({}), tls_listener("ELBSecurityPolicy-TLS13-1-2-2021-06"), alarm]}

test_compliant_prod_plan_passes if {
	count(deny) == 0 with input as compliant
	count(warn) == 0 with input as compliant
}

# Rule 1
test_internet_facing_denied_as_not_internal if {
	"module.nlb.aws_lb.this: NLB must be internal (internal = true)" in deny with input as {"resource_changes": [nlb("prod", {"internal": false}), alarm]}
}

# Rule 2
test_access_logs_disabled_denied if {
	"module.nlb.aws_lb.this: access logs must be enabled" in deny with input as {"resource_changes": [nlb("prod", {"access_logs": [{"bucket": "log-archive", "enabled": false}]}), alarm]}
}

test_access_logs_missing_denied if {
	"module.nlb.aws_lb.this: access logs must be enabled" in deny with input as {"resource_changes": [nlb("prod", {"access_logs": []}), alarm]}
}

# Rule 3
test_missing_tag_on_target_group_denied if {
	"module.nlb.aws_lb_target_group.this[\"app\"] missing tag CostCenter" in deny with input as {"resource_changes": [nlb("prod", {}), target_group({"tags": object.remove(good_tags("prod"), ["CostCenter"])}), alarm]}
}

# Rule 4
test_deletion_protection_off_in_prod_denied if {
	"module.nlb.aws_lb.this: deletion_protection must be true in prod" in deny with input as {"resource_changes": [nlb("prod", {"enable_deletion_protection": false}), alarm]}
}

test_deletion_protection_off_in_sandbox_allowed if {
	count(deny) == 0 with input as {"resource_changes": [nlb("sandbox", {"enable_deletion_protection": false})]}
}

# Rule 5
test_internet_facing_denied if {
	"module.nlb.aws_lb.this: NLB must not be internet-facing" in deny with input as {"resource_changes": [nlb("prod", {"internal": false}), alarm]}
}

# Rule 6
test_weak_tls_policy_denied if {
	"module.nlb.aws_lb_listener.this[\"tls-443\"]: TLS listener must use TLS 1.2+ policy" in deny with input as {"resource_changes": [nlb("prod", {}), tls_listener("ELBSecurityPolicy-2016-08"), alarm]}
}

# Rule 7
test_prod_without_alarms_warns if {
	"module.nlb.aws_lb.this: no CloudWatch alarms in prod — confirm monitoring coverage" in warn with input as {"resource_changes": [nlb("prod", {})]}
}

# Rule 8
test_cross_zone_on_warns if {
	"module.nlb.aws_lb.this: cross-zone load balancing is enabled — cross-AZ data transfer charges apply" in warn with input as {"resource_changes": [nlb("prod", {"enable_cross_zone_load_balancing": true}), alarm]}
}
