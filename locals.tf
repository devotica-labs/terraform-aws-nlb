locals {
  # Module-owned tags merged last — cannot be overridden by var.tags.
  common_tags = merge(var.tags, {
    ManagedBy   = "devotica-terraform"
    Module      = "terraform-aws-nlb"
    Environment = var.environment
  })

  regulated      = contains(["prod", "staging"], var.environment)
  alarms_enabled = var.alarm_sns_topic_arn != null

  # All security group IDs: the module-created one plus any extras.
  all_security_group_ids = concat(
    [aws_security_group.nlb.id],
    var.additional_security_group_ids
  )

  # Target group names: <name>-<key> trimmed to 25 characters, plus a 6-character hash
  # of the attributes that force replacement. A replacement therefore gets a new name,
  # so create_before_destroy can build it while the listener still uses the old one.
  target_group_names = {
    for k, tg in var.target_groups :
    k => "${trimsuffix(substr("${var.name}-${k}", 0, 25), "-")}-${substr(md5("${tg.port}|${tg.protocol}|${tg.target_type}|${var.vpc_id}"), 0, 6)}"
  }

  # Map of target_group_key to ARN for use in listeners and attachments.
  target_group_arns = {
    for k, tg in aws_lb_target_group.this : k => tg.arn
  }

  # Validate that every listener references a declared target group.
  invalid_listener_tg_refs = [
    for k, l in var.listeners :
    "${k} -> ${l.target_group_key}"
    if !contains(keys(var.target_groups), l.target_group_key)
  ]

  # Validate that every static target references a declared target group.
  invalid_target_tg_refs = [
    for k, t in var.targets :
    "${k} -> ${t.target_group_key}"
    if !contains(keys(var.target_groups), t.target_group_key)
  ]

  # Reject listener/target-group protocol pairs that can never work (e.g. a TLS
  # listener forwarding to a UDP group). Deliberately lenient where AWS allows TCP_UDP.
  listener_protocol_mismatches = [
    for k, l in var.listeners : k
    if contains(keys(var.target_groups), l.target_group_key) && !contains(
      lookup({ TCP = ["TCP", "TCP_UDP"], TLS = ["TCP", "TLS"], UDP = ["UDP", "TCP_UDP"], TCP_UDP = ["TCP_UDP"] }, l.protocol, []),
      var.target_groups[l.target_group_key].protocol
    )
  ]
}
