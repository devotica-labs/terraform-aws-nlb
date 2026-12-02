output "nlb_dns_name" {
  description = "NLB DNS name."
  value       = module.nlb.nlb_dns_name
}

output "security_group_id" {
  description = "NLB security group; add client ingress rules to it."
  value       = module.nlb.security_group_id
}

output "target_group_arns" {
  description = "Target group ARNs, for dynamic registration from service stacks."
  value       = module.nlb.target_group_arns
}
