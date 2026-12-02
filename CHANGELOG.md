# Changelog

## [1.0.0] - 2026-12-02

### Added
- Initial release of terraform-aws-nlb.
- Internal-only Network Load Balancer (internet-facing is hardcoded off).
- TCP, TLS, UDP and TCP_UDP listener support. TLS listeners must use a TLS 1.2+ `ELBSecurityPolicy-TLS13-*` policy.
- Three target types: instance, ip, alb (with plan-time checks for the alb pattern's protocol and health check).
- Static target registration via `var.targets`. Dynamic targets registered from service stacks using the `target_group_arns` output.
- Mandatory access logs to S3 (cannot be disabled). NLB access logs record TLS listeners only; TCP/UDP traffic is covered by VPC flow logs.
- Module-created security group with no ingress. Callers add ingress rules. `enforce_security_group_inbound_rules_on_private_link_traffic` (default `on`) controls whether those rules also filter PrivateLink traffic.
- Cross-zone load balancing as a required architectural choice (`off` / `on`) with cost guidance.
- Target group names that fit 32 characters and change on replacement, with `create_before_destroy`, so port/protocol changes do not fail on an in-use target group.
- Plan-time checks: one private subnet per AZ in `vpc_id`, listener/target-group references and protocol compatibility, deletion protection in prod/staging.
- CloudWatch alarms for unhealthy hosts (per target group), `TCP_Target_Reset_Count` and `PortAllocationErrorCount` (per NLB).
- OPA policies enforcing internal-only, access logs, deletion protection, and TLS policy.
- Three examples: basic (TCP), complete (TCP+TLS, all features), ci (offline fixture).
- Designed to be used as the backend for terraform-aws-privatelink-service.
