package nlb
import rego.v1

good_tags(env) := {"ManagedBy": "devotica-terraform", "Module": "terraform-aws-nlb", "Environment": env, "Project": "p", "Owner": "o", "CostCenter": "c"}

# Replaces each top-level key of base that extra names. object.union alone merges
# nested objects, so {"tags": <tags without CostCenter>} would keep CostCenter and a
# missing-tag case could never be built.
override(base, extra) := object.union(object.remove(base, object.keys(extra)), extra)

good_nlb(env) := {
	"internal": true,
	"load_balancer_type": "network",
	"enable_deletion_protection": true,
	"enable_cross_zone_load_balancing": false,
	"access_logs": [{"bucket": "log-archive", "enabled": true}],
	"tags": good_tags(env),
}

nlb(env, overrides) := {
	"address": "module.nlb.aws_lb.this", "type": "aws_lb", "mode": "managed",
	"change": {"after": override(good_nlb(env), overrides)},
}

target_group(overrides) := {
	"address": "module.nlb.aws_lb_target_group.this[\"app\"]", "type": "aws_lb_target_group", "mode": "managed",
	"change": {"after": override({"tags": good_tags("prod")}, overrides)},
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

# A resource change whose `unknown` (change.after_unknown) marks attributes known
# only at apply. Unknown attributes are absent from change.after, as in real plan JSON.
nlb_unknown(after, unknown) := {
	"address": "module.nlb.aws_lb.this", "type": "aws_lb", "mode": "managed",
	"change": {"after": after, "after_unknown": unknown},
}

tg_unknown(after, unknown) := {
	"address": "module.nlb.aws_lb_target_group.this[\"app\"]", "type": "aws_lb_target_group", "mode": "managed",
	"change": {"after": after, "after_unknown": unknown},
}

# Rule 3 — null tags and tags only known at apply
test_null_tags_map_denied if {
	count([m | some m in deny; contains(m, "aws_lb_target_group.this[\"app\"] missing tag")]) == 6 with input as {"resource_changes": [nlb("prod", {}), target_group({"tags": null}), alarm]}
}

test_null_tag_value_denied if {
	"module.nlb.aws_lb_target_group.this[\"app\"] missing tag Owner" in deny with input as {"resource_changes": [nlb("prod", {}), target_group({"tags": object.union(good_tags("prod"), {"Owner": null})}), alarm]}
}

test_tags_attribute_absent_denied if {
	count([m | some m in deny; contains(m, "aws_lb_target_group.this[\"app\"] missing tag")]) == 6 with input as {"resource_changes": [nlb("prod", {}), tg_unknown({}, {}), alarm]}
}

test_module_tag_unknown_allowed if {
	tags := object.remove(good_tags("prod"), ["Environment"])
	count([m | some m in deny; contains(m, "missing tag")]) == 0 with input as {"resource_changes": [nlb("prod", {}), tg_unknown({"tags": tags}, {"tags": {"Environment": true}}), alarm]}
}

test_caller_tag_unknown_still_denied if {
	tags := object.remove(good_tags("prod"), ["CostCenter"])
	"module.nlb.aws_lb_target_group.this[\"app\"] missing tag CostCenter" in deny with input as {"resource_changes": [nlb("prod", {}), tg_unknown({"tags": tags}, {"tags": {"CostCenter": true}}), alarm]}
}

test_tags_map_unknown_denies_caller_tags_only if {
	msgs := {m | some m in deny; contains(m, "aws_lb_target_group.this[\"app\"] missing tag")} with input as {"resource_changes": [nlb("prod", {}), tg_unknown({}, {"tags": true}), alarm]}
	msgs == {
		"module.nlb.aws_lb_target_group.this[\"app\"] missing tag Project",
		"module.nlb.aws_lb_target_group.this[\"app\"] missing tag Owner",
		"module.nlb.aws_lb_target_group.this[\"app\"] missing tag CostCenter",
	}
}

# String booleans — AWS provider 6.x can write flags as strings in plan JSON
test_string_booleans_compliant if {
	after := override(good_nlb("prod"), {"internal": "true", "enable_deletion_protection": "true", "enable_cross_zone_load_balancing": "false", "access_logs": [{"bucket": "log-archive", "enabled": "true"}]})
	count(deny) == 0 with input as {"resource_changes": [nlb_unknown(after, {}), alarm]}
	count(warn) == 0 with input as {"resource_changes": [nlb_unknown(after, {}), alarm]}
}

test_string_false_internal_denied if {
	"module.nlb.aws_lb.this: NLB must not be internet-facing" in deny with input as {"resource_changes": [nlb("prod", {"internal": "false"}), alarm]}
}

test_string_false_access_logs_denied if {
	"module.nlb.aws_lb.this: access logs must be enabled" in deny with input as {"resource_changes": [nlb("prod", {"access_logs": [{"bucket": "log-archive", "enabled": "false"}]}), alarm]}
}

test_string_false_deletion_protection_denied if {
	"module.nlb.aws_lb.this: deletion_protection must be true in prod" in deny with input as {"resource_changes": [nlb("prod", {"enable_deletion_protection": "false"}), alarm]}
}

test_string_true_cross_zone_warns if {
	"module.nlb.aws_lb.this: cross-zone load balancing is enabled — cross-AZ data transfer charges apply" in warn with input as {"resource_changes": [nlb("prod", {"enable_cross_zone_load_balancing": "true"}), alarm]}
}

# Values known only at apply (plan JSON: absent from after, true in after_unknown)
test_internal_unknown_allowed if {
	count(deny) == 0 with input as {"resource_changes": [nlb_unknown(object.remove(good_nlb("prod"), ["internal"]), {"internal": true}), alarm]}
}

test_internal_absent_not_unknown_denied if {
	"module.nlb.aws_lb.this: NLB must be internal (internal = true)" in deny with input as {"resource_changes": [nlb_unknown(object.remove(good_nlb("prod"), ["internal"]), {}), alarm]}
}

test_access_logs_enabled_unknown_allowed if {
	after := override(good_nlb("prod"), {"access_logs": [{"bucket": "log-archive"}]})
	count(deny) == 0 with input as {"resource_changes": [nlb_unknown(after, {"access_logs": [{"enabled": true}]}), alarm]}
}

test_access_logs_block_unknown_allowed if {
	count(deny) == 0 with input as {"resource_changes": [nlb_unknown(object.remove(good_nlb("prod"), ["access_logs"]), {"access_logs": true}), alarm]}
}

test_deletion_protection_unknown_allowed if {
	count(deny) == 0 with input as {"resource_changes": [nlb_unknown(object.remove(good_nlb("prod"), ["enable_deletion_protection"]), {"enable_deletion_protection": true}), alarm]}
}

test_ssl_policy_unknown_allowed if {
	listener := {"address": "module.nlb.aws_lb_listener.this[\"tls-443\"]", "type": "aws_lb_listener", "mode": "managed", "change": {"after": {"protocol": "TLS"}, "after_unknown": {"ssl_policy": true}}}
	count(deny) == 0 with input as {"resource_changes": [nlb("prod", {}), listener, alarm]}
}

test_cross_zone_unknown_warns if {
	"module.nlb.aws_lb.this: cross-zone load balancing is enabled — cross-AZ data transfer charges apply" in warn with input as {"resource_changes": [nlb_unknown(object.remove(good_nlb("prod"), ["enable_cross_zone_load_balancing"]), {"enable_cross_zone_load_balancing": true}), alarm]}
}
