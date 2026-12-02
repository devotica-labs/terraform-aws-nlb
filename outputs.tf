output "nlb_arn" {
  description = "ARN of the Network Load Balancer. Pass to aws_vpc_endpoint_service network_load_balancer_arns for PrivateLink."
  value       = aws_lb.this.arn
}

output "nlb_arn_suffix" {
  description = "ARN suffix of the NLB, used in CloudWatch metric dimensions."
  value       = aws_lb.this.arn_suffix
}

output "nlb_dns_name" {
  description = "DNS name of the NLB. Use this in Route 53 alias records for in-VPC clients."
  value       = aws_lb.this.dns_name
}

output "nlb_zone_id" {
  description = "Canonical hosted zone ID of the NLB. Use with aws_route53_record alias."
  value       = aws_lb.this.zone_id
}

output "nlb_name" {
  description = "Name of the NLB."
  value       = aws_lb.this.name
}

output "security_group_id" {
  description = "ID of the NLB security group created by this module. Attach aws_vpc_security_group_ingress_rule resources to it to grant client access on specific ports."
  value       = aws_security_group.nlb.id
}

output "target_group_arns" {
  description = "Map of target group key to ARN. Pass to service stacks for dynamic target registration (Auto Scaling, ECS, EKS)."
  value       = local.target_group_arns
}

output "target_group_arn_suffixes" {
  description = "Map of target group key to ARN suffix. Used in CloudWatch metric dimensions."
  value       = { for k, tg in aws_lb_target_group.this : k => tg.arn_suffix }
}

output "target_group_names" {
  description = "Map of target group key to the generated target group name (<name>-<key>, trimmed, plus a 6-character hash)."
  value       = local.target_group_names
}

output "listener_arns" {
  description = "Map of listener key to ARN."
  value       = { for k, l in aws_lb_listener.this : k => l.arn }
}

output "alarm_arns" {
  description = "Map of alarm name to ARN for all CloudWatch alarms. Empty map when alarm_sns_topic_arn is not set."
  value = merge(
    { for k, a in aws_cloudwatch_metric_alarm.unhealthy_host_count : "unhealthy-hosts-${k}" => a.arn },
    { for a in aws_cloudwatch_metric_alarm.target_reset_count : "target-resets" => a.arn },
    { for a in aws_cloudwatch_metric_alarm.port_allocation_errors : "port-allocation-errors" => a.arn },
  )
}
