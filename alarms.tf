# NLB alarms.
#
# - UnHealthyHostCount is published per target group (LoadBalancer + TargetGroup).
# - TCP_Target_Reset_Count and PortAllocationErrorCount are published per load
#   balancer, not per target group, so they get one alarm each.
#
# There is no ActiveFlowCount "limit" alarm: NLB has no fixed per-load-balancer flow
# limit. PortAllocationErrorCount is the real capacity signal — it counts connections
# that failed because the NLB ran out of source ports towards a target (relevant when
# client IP preservation is off, including all PrivateLink traffic).

resource "aws_cloudwatch_metric_alarm" "unhealthy_host_count" {
  for_each = local.alarms_enabled ? var.target_groups : {}

  alarm_name          = "${var.name}-${each.key}-unhealthy-hosts"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "UnHealthyHostCount"
  namespace           = "AWS/NetworkELB"
  period              = 60
  statistic           = "Maximum"
  threshold           = 0
  alarm_description   = "NLB ${var.name} target group ${each.key} has unhealthy targets. Check target health in the AWS console."
  alarm_actions       = [var.alarm_sns_topic_arn]
  ok_actions          = [var.alarm_sns_topic_arn]
  treat_missing_data  = "notBreaching"

  dimensions = {
    LoadBalancer = aws_lb.this.arn_suffix
    TargetGroup  = aws_lb_target_group.this[each.key].arn_suffix
  }

  tags = local.common_tags
}

resource "aws_cloudwatch_metric_alarm" "target_reset_count" {
  count = local.alarms_enabled ? 1 : 0

  alarm_name          = "${var.name}-target-resets"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "TCP_Target_Reset_Count"
  namespace           = "AWS/NetworkELB"
  period              = 300
  statistic           = "Sum"
  threshold           = 100
  alarm_description   = "NLB ${var.name} targets are sending excessive TCP resets. Indicates unhealthy targets or mismatched connection settings (idle timeouts, proxy protocol)."
  alarm_actions       = [var.alarm_sns_topic_arn]
  ok_actions          = [var.alarm_sns_topic_arn]
  treat_missing_data  = "notBreaching"

  dimensions = {
    LoadBalancer = aws_lb.this.arn_suffix
  }

  tags = local.common_tags
}

resource "aws_cloudwatch_metric_alarm" "port_allocation_errors" {
  count = local.alarms_enabled ? 1 : 0

  alarm_name          = "${var.name}-port-allocation-errors"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "PortAllocationErrorCount"
  namespace           = "AWS/NetworkELB"
  period              = 300
  statistic           = "Sum"
  threshold           = 0
  alarm_description   = "NLB ${var.name} could not allocate source ports towards a target. Add targets, spread connections, or review connection pooling."
  alarm_actions       = [var.alarm_sns_topic_arn]
  ok_actions          = [var.alarm_sns_topic_arn]
  treat_missing_data  = "notBreaching"

  dimensions = {
    LoadBalancer = aws_lb.this.arn_suffix
  }

  tags = local.common_tags
}
