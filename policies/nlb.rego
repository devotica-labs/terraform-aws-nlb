# Evaluate against `terraform show -json` plan output:
#   conftest test plan.json --policy policies --namespace nlb
package nlb
import rego.v1

required_tags := {"ManagedBy", "Module", "Environment", "Project", "Owner", "CostCenter"}

resources := [rc | some rc in input.resource_changes; rc.mode == "managed"; rc.change.after != null]

nlbs := [rc | some rc in resources; rc.type == "aws_lb"]

environment(rc) := object.get(object.get(rc.change.after, "tags", {}), "Environment", "")

regulated_environments := {"prod", "staging"}

# 1. NLB must be internal
deny contains sprintf("%s: NLB must be internal (internal = true)", [rc.address]) if {
	some rc in nlbs
	rc.change.after.internal != true
}

# 2. Access logs must be enabled
deny contains sprintf("%s: access logs must be enabled", [rc.address]) if {
	some rc in nlbs
	logs := object.get(rc.change.after, "access_logs", [])
	count([l | some l in logs; l.enabled == true]) == 0
}

# 3. Required tags
deny contains sprintf("%s missing tag %s", [rc.address, key]) if {
	some rc in resources
	rc.type in {"aws_lb", "aws_lb_target_group", "aws_security_group"}
	some key in required_tags
	object.get(object.get(rc.change.after, "tags", {}), key, "") == ""
}

# 4. Deletion protection in regulated environments
deny contains sprintf("%s: deletion_protection must be true in %s", [rc.address, environment(rc)]) if {
	some rc in nlbs
	environment(rc) in regulated_environments
	rc.change.after.enable_deletion_protection != true
}

# 5. No internet-facing NLB
deny contains sprintf("%s: NLB must not be internet-facing", [rc.address]) if {
	some rc in nlbs
	rc.change.after.load_balancer_type == "network"
	rc.change.after.internal == false
}

# 6. TLS listeners must use a strong policy
deny contains sprintf("%s: TLS listener must use TLS 1.2+ policy", [rc.address]) if {
	some rc in resources
	rc.type == "aws_lb_listener"
	rc.change.after.protocol == "TLS"
	not startswith(object.get(rc.change.after, "ssl_policy", ""), "ELBSecurityPolicy-TLS13")
}

# 7. Warn if no alarms in prod
warn contains sprintf("%s: no CloudWatch alarms in prod — confirm monitoring coverage", [rc.address]) if {
	some rc in nlbs
	environment(rc) == "prod"
	count([a | some a in resources; a.type == "aws_cloudwatch_metric_alarm"]) == 0
}

# 8. Warn if cross-zone is on (cost impact)
warn contains sprintf("%s: cross-zone load balancing is enabled — cross-AZ data transfer charges apply", [rc.address]) if {
	some rc in nlbs
	rc.change.after.enable_cross_zone_load_balancing == true
}
