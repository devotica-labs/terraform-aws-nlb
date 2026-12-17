# terraform-aws-nlb

> Devotica · AWS Network Load Balancer · Enterprise Module

[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

A production-grade Terraform module for an internal AWS Network Load Balancer (Layer 4 — TCP, UDP, TLS). Built for two jobs: the mandatory NLB behind a PrivateLink endpoint service, and private TCP/TLS entry points for databases, Kafka and gRPC. Designed to be PCI-DSS and RBI-compliant out of the box — always internal, access logging always on, a deny-by-default security group and TLS 1.2+ on every TLS listener. Clients choose placement, listeners and targets; the security baseline is not negotiable.

This is not an Application Load Balancer: no HTTP routing, no path rules, no WAF.

---

## What this module does

- Creates an internal Network Load Balancer with one node in each of your private subnets (one per Availability Zone).
- Forwards TCP, UDP or TLS traffic on the ports you choose to target groups of instances, IP addresses or an internal Application Load Balancer.
- Terminates TLS at the load balancer with a TLS 1.2+ policy when you give it an ACM certificate.
- Creates a security group with no inbound rules, so nobody can connect until you add a rule for each client.
- Writes access logs to your central S3 archive (for TLS listeners — see the note below) and raises CloudWatch alarms for unhealthy targets, TCP resets and source-port exhaustion if you give it an SNS topic.
- Registers static targets such as on-premises hosts, and hands target group ARNs to your service stacks for dynamic registration.

---

## What you must decide (required inputs)

Some inputs have no default on purpose. They control placement, cost and what the load balancer forwards, and the right answer depends on your service, so the module makes you choose. If they are not set in a `.tfvars` file or the module block, Terraform prompts for them during `plan` and `apply`. Each variable's description lists the valid options, the trade-offs, any PCI-DSS or RBI requirement, and the Devotica recommendation in [brackets] — read it in the [Inputs](#inputs) table below before choosing.

| Variable | What it controls | Devotica recommendation |
|---|---|---|
| `name` | NLB name (max 32 characters) and prefix for everything else | Purpose plus environment, e.g. `payments-api-prod` |
| `vpc_id` | VPC the NLB lives in | The target service's VPC |
| `subnet_ids` | Private subnets, one per AZ (min 2) | Three subnets across three AZs |
| `access_logs_bucket` | S3 bucket for access logs | Central log-archive bucket (SSE-S3 or customer-managed KMS) |
| `cross_zone_load_balancing` | Whether traffic may cross AZs to reach targets | `"off"`; `"on"` for PrivateLink services or uneven targets (adds inter-AZ data charges) |
| `listeners` | The ports clients connect to. Each entry: port, protocol (`TCP`, `TLS`, `UDP`, `TCP_UDP`), the target group it forwards to, and for TLS a certificate | TLS termination at the NLB for PCI-scope services |
| `target_groups` | Where traffic goes. Each entry: port, protocol, target type (`instance`, `ip`, `alb`) and health check settings | `ip` targets; proxy protocol v2 behind PrivateLink; HTTP/HTTPS health checks where the service has one |

---

## What is always on (non-negotiable security baseline)

These settings are hardcoded and cannot be changed by passing variables.

| Setting | Value | Why |
|---|---|---|
| Scheme | `internal = true` | The NLB is never internet-facing |
| Placement | One private subnet per AZ, all in `vpc_id`, no public-IP auto-assignment | Checked at plan time |
| Access logs | Enabled, to `access_logs_bucket` | There is no switch to turn them off |
| Security group | Module-owned group with no inbound rules | Every client must be granted explicitly |
| TLS policy | TLS listeners must use an `ELBSecurityPolicy-TLS13-*` policy (TLS 1.2+) | Weak policies are rejected at plan time |
| Deletion protection | Forced on in `prod` and `staging` | Can be relaxed only in `dev`/`sandbox` for teardown |
| Module tags | `ManagedBy`, `Module`, `Environment` set last | Callers cannot override them |

> **Access logs cover TLS listeners only.** AWS writes NLB access logs only for TLS listeners, and they contain only TLS requests. A TCP- or UDP-only NLB writes no access logs even though logging is enabled. For those connections, the audit trail is the VPC's flow logs (for example from terraform-aws-inspection-vpc or your VPC module).

---

## Optional features

| Feature | Variable | Default | Cost note |
|---|---|---|---|
| CloudWatch alarms (unhealthy hosts per target group, TCP target resets, port allocation errors) | `alarm_sns_topic_arn` | off | Standard alarm charges |
| Static targets (on-premises, cross-VPC, an internal ALB) | `targets` | none | None |
| Extra security groups (up to 4) | `additional_security_group_ids` | none | None |
| Security group rules on PrivateLink traffic | `enforce_security_group_inbound_rules_on_private_link_traffic` | `on` | None |
| Access log key prefix | `access_logs_prefix` | NLB name | None |
| Dual-stack | `ip_address_type` | `ipv4` | None |
| Deletion protection (dev/sandbox only) | `deletion_protection` | `true` | None |

---

## Usage

### Minimal example (TCP)

```hcl
provider "aws" {
  region = "ap-south-1"
}

module "nlb" {
  source = "git::https://github.com/devotica-labs/terraform-aws-nlb.git?ref=v1.0.0"

  name                      = "orders-db-prod"
  vpc_id                    = "vpc-0a1b2c3d4e5f60718"
  subnet_ids                = ["subnet-0a1b2c3d4e5f60711", "subnet-0a1b2c3d4e5f60722", "subnet-0a1b2c3d4e5f60733"]
  cross_zone_load_balancing = "off"
  access_logs_bucket        = "devotica-log-archive-ap-south-1"

  listeners     = { tcp-5432 = { port = 5432, protocol = "TCP", target_group_key = "db" } }
  target_groups = { db = { port = 5432, protocol = "TCP", target_type = "ip" } }
}

resource "aws_vpc_security_group_ingress_rule" "app_to_db" {
  security_group_id            = module.nlb.security_group_id
  referenced_security_group_id = aws_security_group.app.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  description                  = "App servers to orders DB via NLB"
}
```

### Production example (TCP + TLS behind PrivateLink)

```hcl
module "nlb" {
  source      = "git::https://github.com/devotica-labs/terraform-aws-nlb.git?ref=v1.0.0"
  name        = "payments-api-prod"
  environment = "prod"

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnet_ids

  # Consumers can sit in any AZ; cross-zone keeps them served if their AZ has no healthy target.
  cross_zone_load_balancing = "on"
  access_logs_bucket        = "devotica-log-archive-ap-south-1"

  # Endpoint access is governed by the endpoint service's allowed principals and acceptance.
  enforce_security_group_inbound_rules_on_private_link_traffic = "off"

  listeners = {
    tls-443 = {
      port             = 443
      protocol         = "TLS"
      certificate_arn  = aws_acm_certificate.payments_api.arn
      target_group_key = "api"
    }
  }

  target_groups = {
    api = {
      port                  = 8443
      protocol              = "TCP"
      target_type           = "ip"
      proxy_protocol_v2     = true # targets learn the consumer's endpoint ID and source
      health_check_protocol = "HTTPS"
      health_check_path     = "/healthz"
      deregistration_delay  = 60
    }
  }

  alarm_sns_topic_arn = aws_sns_topic.platform_alerts.arn

  tags = {
    Project    = "payments"
    Owner      = "platform@devotica.com"
    CostCenter = "PLATFORM"
    Repo       = "payments-infra"
  }
}

resource "aws_vpc_endpoint_service" "payments_api" {
  network_load_balancer_arns = [module.nlb.nlb_arn]
  acceptance_required        = true
  allowed_principals         = ["arn:aws:iam::222233334444:root"]
}
```

More examples: [`basic`](examples/basic) (TCP), [`complete`](examples/complete) (TCP + TLS, ip and alb targets, a static on-premises target, alarms) and [`ci`](examples/ci) (offline plan fixture for policy checks — not for deployment).

---

## PrivateLink

An AWS PrivateLink endpoint service needs a Network Load Balancer behind it (`aws_vpc_endpoint_service.network_load_balancer_arns`). This module is designed to be that NLB; **terraform-aws-privatelink-service** will wrap this module and the endpoint service together (allowed principals, acceptance, private DNS).

Things to get right:

- **Security groups and PrivateLink.** With `enforce_security_group_inbound_rules_on_private_link_traffic = "on"` (default), the NLB's inbound rules also filter traffic from consumers' interface endpoints, and the module's empty group blocks all of it. Either add rules for the consumer traffic, or set the attribute to `"off"` and govern access through the endpoint service's allowed principals and manual acceptance.
- **Client identity.** Targets do not see a consumer's real IP through PrivateLink. Turn on `proxy_protocol_v2` on the target group to pass the source address and the consumer's VPC endpoint ID — the targets must parse proxy protocol.
- **AZ coverage.** Consumers can only use endpoint-service AZs where the NLB has a node. Deploy the NLB in every AZ your consumers use, and turn cross-zone on if any AZ may run without healthy targets.
- **Capacity signal.** PrivateLink traffic always uses NLB source ports towards targets; watch the `PortAllocationErrorCount` alarm and add targets if it fires.

---

## Before you deploy

- **Access log bucket:** same region as the NLB; bucket policy allowing `delivery.logs.amazonaws.com` to write under the prefix (scoped with `aws:SourceAccount` and `aws:SourceArn`); SSE-S3 or SSE-KMS with a customer-managed key whose policy allows `delivery.logs.amazonaws.com`. The AWS-managed `aws/s3` key is not supported.
- **Target security groups:** allow inbound from the NLB's `security_group_id` on the target and health check ports.
- **TLS certificates:** ACM certificates in the same region; the listener's certificate must cover the name clients connect to.
- **UDP health checks:** target groups with UDP use a TCP, HTTP or HTTPS health check against `health_check_port`; something must listen there.
- **Cost:** NLB hours, NLCUs (processed bytes, new and active flows), cross-zone data transfer when on, and S3 storage for logs.

---

## Compliance

| Standard | Requirement | How this module satisfies it |
|---|---|---|
| PCI-DSS 4.2.1 | Strong cryptography for data in transit | TLS listeners must use TLS 1.2+ (`ELBSecurityPolicy-TLS13-*`); weaker policies fail the plan |
| PCI-DSS 10.2.1 | Audit logs capture access to in-scope systems | Access logs always enabled (TLS listeners); VPC flow logs cover TCP/UDP |
| PCI-DSS 10.5.1 | Retain audit logs for 12 months | Retention is set by the central archive bucket's lifecycle |
| PCI-DSS 10.4.1.1 | Automated mechanisms review logs and security events | Alarms on unhealthy targets, TCP target resets and port allocation errors |
| RBI IT Framework | No single point of failure; controlled network access | Nodes in at least two AZs, one per AZ; internal-only; deny-by-default security group |

The OPA policies in [`policies/`](policies) run in this repository's CI against the offline `examples/ci` plan. To enforce them on a client deployment, run `conftest test --namespace nlb` with these policies against that deployment's `terraform show -json` output.

---

<!-- BEGIN_TF_DOCS -->
## Outputs

| Name | Description |
|------|-------------|
| <a name="output_alarm_arns"></a> [alarm\_arns](#output\_alarm\_arns) | Map of alarm name to ARN for all CloudWatch alarms. Empty map when alarm\_sns\_topic\_arn is not set. |
| <a name="output_listener_arns"></a> [listener\_arns](#output\_listener\_arns) | Map of listener key to ARN. |
| <a name="output_nlb_arn"></a> [nlb\_arn](#output\_nlb\_arn) | ARN of the Network Load Balancer. Pass to aws\_vpc\_endpoint\_service network\_load\_balancer\_arns for PrivateLink. |
| <a name="output_nlb_arn_suffix"></a> [nlb\_arn\_suffix](#output\_nlb\_arn\_suffix) | ARN suffix of the NLB, used in CloudWatch metric dimensions. |
| <a name="output_nlb_dns_name"></a> [nlb\_dns\_name](#output\_nlb\_dns\_name) | DNS name of the NLB. Use this in Route 53 alias records for in-VPC clients. |
| <a name="output_nlb_name"></a> [nlb\_name](#output\_nlb\_name) | Name of the NLB. |
| <a name="output_nlb_zone_id"></a> [nlb\_zone\_id](#output\_nlb\_zone\_id) | Canonical hosted zone ID of the NLB. Use with aws\_route53\_record alias. |
| <a name="output_security_group_id"></a> [security\_group\_id](#output\_security\_group\_id) | ID of the NLB security group created by this module. Attach aws\_vpc\_security\_group\_ingress\_rule resources to it to grant client access on specific ports. |
| <a name="output_target_group_arn_suffixes"></a> [target\_group\_arn\_suffixes](#output\_target\_group\_arn\_suffixes) | Map of target group key to ARN suffix. Used in CloudWatch metric dimensions. |
| <a name="output_target_group_arns"></a> [target\_group\_arns](#output\_target\_group\_arns) | Map of target group key to ARN. Pass to service stacks for dynamic target registration (Auto Scaling, ECS, EKS). |
| <a name="output_target_group_names"></a> [target\_group\_names](#output\_target\_group\_names) | Map of target group key to the generated target group name (<name>-<key>, trimmed, plus a 6-character hash). |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_access_logs_bucket"></a> [access\_logs\_bucket](#input\_access\_logs\_bucket) | Name of the S3 bucket for NLB access logs. Required — access logs cannot be disabled.<br/><br/>IMPORTANT: NLB access logs are only generated for TLS listeners and contain only<br/>TLS requests. A TCP/UDP-only NLB writes no access logs — rely on VPC flow logs<br/>for those connections.<br/><br/>The bucket must:<br/>- Be in the same region as the NLB<br/>- Have a bucket policy allowing delivery.logs.amazonaws.com to write under the<br/>  prefix (scoped with aws:SourceAccount and aws:SourceArn). NLBs use log delivery,<br/>  not the regional ELB account used by ALBs.<br/>- Use SSE-S3 or SSE-KMS with a customer-managed key whose policy allows<br/>  delivery.logs.amazonaws.com (the AWS-managed aws/s3 key is not supported).<br/><br/>[Devotica recommendation: use the central log-archive account bucket]<br/>PCI-DSS 10.2.1: Network access logs required for in-scope systems.<br/>PCI-DSS 10.5.1: Log retention minimum 12 months — set on the bucket lifecycle.<br/>Cost: NLB access logs are delivered at no charge; S3 storage costs apply. | `string` | n/a | yes |
| <a name="input_cross_zone_load_balancing"></a> [cross\_zone\_load\_balancing](#input\_cross\_zone\_load\_balancing) | Whether the NLB distributes traffic across targets in all AZs (cross-zone)<br/>or only to targets in the same AZ as the NLB node that received the connection.<br/><br/>Options:<br/>  "off" — Default AWS behaviour. Traffic stays in the AZ it arrives in.<br/>          No cross-AZ data transfer charges.<br/>          Use when targets are evenly distributed across AZs.<br/>          [Devotica recommendation for most deployments]<br/><br/>  "on"  — Traffic distributed across all healthy targets in all AZs.<br/>          Eliminates AZ imbalance when target counts differ per AZ, and lets<br/>          PrivateLink consumers in an AZ without healthy targets still connect.<br/>          Adds cross-AZ data transfer charges (~$0.01/GB in each direction).<br/><br/>Client IP preservation is a target group setting (preserve\_client\_ip), not part<br/>of this choice.<br/><br/>[Devotica recommendation: "off" unless AZ imbalance is observed in production]<br/>Cost: "on" adds cross-AZ data transfer charges. With 3 AZs and even distribution,<br/>      approximately 2/3 of traffic crosses AZs. | `string` | n/a | yes |
| <a name="input_listeners"></a> [listeners](#input\_listeners) | Map of listener configurations keyed by a short descriptive name.<br/><br/>protocol options:<br/>  "TCP"     — Raw TCP forwarding. No TLS termination.<br/>              Use for: databases, Kafka, gRPC without TLS termination.<br/>  "TLS"     — TLS termination at the NLB. Forwards to targets over the target<br/>              group's protocol. Requires certificate\_arn. The only listener type<br/>              that produces NLB access logs.<br/>  "UDP"     — UDP forwarding. Use for: DNS, NTP, syslog.<br/>  "TCP\_UDP" — Both TCP and UDP on the same port.<br/><br/>ssl\_policy options (TLS only — must be a TLS 1.2+ "ELBSecurityPolicy-TLS13-*" policy):<br/>  "ELBSecurityPolicy-TLS13-1-2-2021-06" — TLS 1.2/1.3, strong ciphers.<br/>                                           [Devotica recommendation]<br/>  "ELBSecurityPolicy-TLS13-1-3-2021-06" — TLS 1.3 only. Most restrictive.<br/>                                           Use only when all clients support TLS 1.3.<br/><br/>alpn\_policy (TLS only): None, HTTP1Only, HTTP2Only, HTTP2Optional, HTTP2Preferred.<br/><br/>Example:<br/>  listeners = {<br/>    tcp-8080 = {<br/>      port             = 8080<br/>      protocol         = "TCP"<br/>      target\_group\_key = "app-tcp"<br/>    }<br/>    tls-443 = {<br/>      port             = 443<br/>      protocol         = "TLS"<br/>      certificate\_arn  = "arn:aws:acm:ap-south-1:111122223333:certificate/..."<br/>      target\_group\_key = "app-tls"<br/>    }<br/>  }<br/><br/>[Devotica recommendation: use TLS termination at the NLB for PCI-DSS environments<br/> to enforce the ssl\_policy centrally rather than per-target]<br/>PCI-DSS 4.2.1: Strong cryptography required for data in transit. | <pre>map(object({<br/>    port     = number<br/>    protocol = string # TCP, TLS, UDP, TCP_UDP<br/><br/>    # TLS-specific (required when protocol = TLS)<br/>    certificate_arn = optional(string)<br/>    ssl_policy      = optional(string, "ELBSecurityPolicy-TLS13-1-2-2021-06")<br/>    alpn_policy     = optional(string, "None")<br/><br/>    # Target group for this listener<br/>    target_group_key = string # must match a key in var.target_groups<br/>  }))</pre> | n/a | yes |
| <a name="input_name"></a> [name](#input\_name) | Base name for the NLB and all associated resources.<br/>Must be lowercase alphanumeric and hyphens only. Maximum 32 characters.<br/>AWS uses this as the NLB name directly.<br/><br/>[Devotica recommendation: include the environment and purpose, e.g. "payments-api-prod"] | `string` | n/a | yes |
| <a name="input_subnet_ids"></a> [subnet\_ids](#input\_subnet\_ids) | List of private subnet IDs for NLB nodes. One subnet per Availability Zone.<br/>NLB deploys one node per subnet.<br/><br/>Rules (checked at plan time):<br/>- Subnets must be private (no auto-assign public IP)<br/>- One subnet per AZ (AWS rejects two subnets in the same AZ)<br/>- All subnets in vpc\_id<br/>For PrivateLink, enable the NLB in every AZ your consumers use, or turn<br/>cross-zone load balancing on.<br/><br/>Options:<br/>  2 subnets — Minimum HA. One AZ failure removes half the capacity.<br/>  3 subnets — [Devotica recommendation for production]<br/>              Loses one AZ without full outage.<br/><br/>RBI IT Framework: Critical services must have no single point of failure. | `list(string)` | n/a | yes |
| <a name="input_target_groups"></a> [target\_groups](#input\_target\_groups) | Map of target group configurations keyed by a short descriptive name.<br/>Keys must match target\_group\_key values in var.listeners.<br/><br/>target\_type options:<br/>  "instance" — EC2 instance IDs. Client IP preserved by default.<br/>  "ip"       — Private IPv4 or IPv6 addresses. Works for EKS pods, cross-VPC<br/>               targets, and on-premises via Direct Connect.<br/>               [Devotica recommendation for EKS and PrivateLink]<br/>  "alb"      — An Application Load Balancer as the target (the pattern for<br/>               PrivateLink to HTTP services). Requires protocol TCP and an<br/>               HTTP/HTTPS health check; proxy protocol is not supported.<br/><br/>health\_check\_protocol: TCP (default), HTTP, HTTPS. HTTP/HTTPS checks detect<br/>application failures that a TCP connect cannot. health\_check\_path and<br/>health\_check\_matcher apply only to HTTP/HTTPS checks. For UDP target groups the<br/>health check is TCP/HTTP/HTTPS against health\_check\_port — make sure something<br/>listens there.<br/><br/>proxy\_protocol\_v2: Sends client IP, port, and (for PrivateLink) the VPC endpoint<br/>ID to targets. Targets must understand proxy protocol v2.<br/>[Devotica recommendation: true for ip target groups behind PrivateLink]<br/><br/>stickiness: source\_ip only; not supported on TLS target groups.<br/><br/>deregistration\_delay: Seconds to wait before removing a deregistered target.<br/>Reduce to 30-60 seconds for fast-cycling workloads (EKS rolling updates).<br/><br/>Changing port, protocol or target\_type replaces the target group; the module<br/>creates the replacement first, so listeners switch over without failing.<br/><br/>Example:<br/>  target\_groups = {<br/>    app-tcp = {<br/>      port              = 8080<br/>      protocol          = "TCP"<br/>      target\_type       = "ip"<br/>      proxy\_protocol\_v2 = true<br/>    }<br/>  } | <pre>map(object({<br/>    port        = number<br/>    protocol    = string # TCP, TLS, UDP, TCP_UDP<br/>    target_type = string # instance, ip, alb<br/><br/>    # Health check<br/>    health_check_enabled             = optional(bool, true)<br/>    health_check_port                = optional(string, "traffic-port")<br/>    health_check_protocol            = optional(string, "TCP")<br/>    health_check_interval            = optional(number, 10)<br/>    health_check_healthy_threshold   = optional(number, 3)<br/>    health_check_unhealthy_threshold = optional(number, 3)<br/>    health_check_path                = optional(string) # HTTP/HTTPS health checks only<br/>    health_check_matcher             = optional(string) # HTTP/HTTPS health checks only<br/><br/>    # Connection<br/>    deregistration_delay                     = optional(number, 300)<br/>    preserve_client_ip                       = optional(bool) # null = AWS default per target type<br/>    proxy_protocol_v2                        = optional(bool, false)<br/>    stickiness_enabled                       = optional(bool, false)<br/>    stickiness_type                          = optional(string, "source_ip")<br/>    connection_termination_on_deregistration = optional(bool, false)<br/>  }))</pre> | n/a | yes |
| <a name="input_vpc_id"></a> [vpc\_id](#input\_vpc\_id) | ID of the VPC where the NLB will be deployed.<br/>All subnets must belong to this VPC (checked at plan time).<br/><br/>[Devotica recommendation: deploy in the same VPC as the target service] | `string` | n/a | yes |
| <a name="input_access_logs_prefix"></a> [access\_logs\_prefix](#input\_access\_logs\_prefix) | S3 key prefix for NLB access log objects. Leave empty to use the NLB name as prefix. Must not contain "AWSLogs". | `string` | `""` | no |
| <a name="input_additional_security_group_ids"></a> [additional\_security\_group\_ids](#input\_additional\_security\_group\_ids) | Additional security group IDs to attach to the NLB.<br/>The module creates one security group with no ingress rules.<br/>Callers add ingress rules to the module-created group using<br/>aws\_vpc\_security\_group\_ingress\_rule resources on the security\_group\_id output.<br/><br/>Use this input to attach additional pre-existing security groups.<br/>Maximum 5 security groups total (AWS limit).<br/><br/>[Devotica recommendation: use the security\_group\_id output and add ingress rules<br/> from the caller — do not attach wide-open groups here] | `list(string)` | `[]` | no |
| <a name="input_alarm_sns_topic_arn"></a> [alarm\_sns\_topic\_arn](#input\_alarm\_sns\_topic\_arn) | SNS topic ARN for CloudWatch alarm notifications.<br/>When set, the module creates alarms for:<br/>- UnHealthyHostCount per target group (any unhealthy target)<br/>- TCP\_Target\_Reset\_Count on the NLB (unexpected TCP resets from targets)<br/>- PortAllocationErrorCount on the NLB (source-port exhaustion towards targets)<br/><br/>[Devotica recommendation: always set for production]<br/>PCI-DSS 10.4.1.1: Automated mechanisms to review logs and security events.<br/>Cost: Standard CloudWatch alarm charges per alarm per month. | `string` | `null` | no |
| <a name="input_deletion_protection"></a> [deletion\_protection](#input\_deletion\_protection) | Prevent the NLB from being deleted. Always enforced in prod and staging.<br/>Set to false (and apply) only in dev or sandbox before terraform destroy.<br/><br/>[Devotica recommendation: true for all production deployments] | `bool` | `true` | no |
| <a name="input_enforce_security_group_inbound_rules_on_private_link_traffic"></a> [enforce\_security\_group\_inbound\_rules\_on\_private\_link\_traffic](#input\_enforce\_security\_group\_inbound\_rules\_on\_private\_link\_traffic) | Whether the NLB security group's inbound rules also filter traffic that arrives<br/>through AWS PrivateLink (interface endpoints in consumer VPCs).<br/><br/>Options:<br/>  "on"  — Inbound rules apply to PrivateLink traffic. With the module's empty<br/>          ingress, PrivateLink consumers are blocked until you add a rule.<br/>          [Devotica recommendation when you can express the allowed sources]<br/>  "off" — PrivateLink traffic bypasses the inbound rules; who may connect is<br/>          controlled by the endpoint service's allowed principals and acceptance.<br/>          Typical for endpoint services shared with many consumer accounts.<br/><br/>[Devotica recommendation: "on" by default; "off" only for endpoint services whose<br/> access is governed by allowed principals and manual acceptance] | `string` | `"on"` | no |
| <a name="input_environment"></a> [environment](#input\_environment) | Deployment environment. Used in resource naming, tags, and OPA policy evaluation.<br/><br/>Options:<br/>  "prod"    — Production. Deletion protection enforced. [Devotica default]<br/>  "staging" — Pre-production. Deletion protection enforced.<br/>  "dev"     — Development. Deletion protection can be disabled.<br/>  "sandbox" — Ephemeral. Deletion protection can be disabled. | `string` | `"prod"` | no |
| <a name="input_ip_address_type"></a> [ip\_address\_type](#input\_ip\_address\_type) | IP address type for the NLB.<br/><br/>Options:<br/>  "ipv4"      — IPv4 only. [Devotica recommendation for most deployments]<br/>  "dualstack" — IPv4 and IPv6. Use for dual-stack VPCs; subnets need IPv6 CIDRs. | `string` | `"ipv4"` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags for all taggable resources. Supply Project, Owner, CostCenter and Repo. ManagedBy, Module and Environment are set by the module and cannot be overridden. | `map(string)` | `{}` | no |
| <a name="input_targets"></a> [targets](#input\_targets) | Static targets to register in target groups. Keys are descriptive names.<br/><br/>For dynamic targets (Auto Scaling groups, ECS, EKS), register targets<br/>outside this module using aws\_lb\_target\_group\_attachment in the service stack.<br/>Pass the target\_group\_arns output to the service stack.<br/><br/>target\_id:<br/>  instance type: EC2 instance ID (i-xxxxxxxxxxxxxxxxx)<br/>  ip type:       Private IPv4 address (10.x.x.x)<br/>  alb type:      ALB ARN<br/><br/>availability\_zone: Set to "all" only for IP targets outside the NLB's VPC<br/>(cross-VPC or on-premises via Direct Connect). Leave null for targets in the VPC.<br/><br/>[Devotica recommendation: register EKS and ECS targets dynamically from the<br/> service stack, not here. Use this only for static targets like on-premises IPs.] | <pre>map(object({<br/>    target_group_key  = string<br/>    target_id         = string           # instance ID, IP address, or ALB ARN<br/>    port              = optional(number) # override port for this target<br/>    availability_zone = optional(string) # "all" for IP targets outside the VPC<br/>  }))</pre> | `{}` | no |
<!-- END_TF_DOCS -->

---

## Requirements

| Name | Version |
|------|---------|
| terraform | >= 1.11.0 |
| aws | >= 6.44, < 7.0 |

---

## Resources created

**Core**
- `aws_lb.this` — internal Network Load Balancer with access logging
- `aws_security_group.nlb` — module-owned group, no inbound rules, open egress to targets

**Listeners and targets**
- `aws_lb_listener.this` — one per key in `listeners`
- `aws_lb_target_group.this` — one per key in `target_groups` (`create_before_destroy`)
- `aws_lb_target_group_attachment.this` — one per key in `targets`

**Alarms** (when `alarm_sns_topic_arn` is set)
- `aws_cloudwatch_metric_alarm.unhealthy_host_count` — one per target group
- `aws_cloudwatch_metric_alarm.target_reset_count` — `TCP_Target_Reset_Count` for the NLB
- `aws_cloudwatch_metric_alarm.port_allocation_errors` — `PortAllocationErrorCount` for the NLB

---

## Upgrade guide

This is the first release (v1.0.0). Breaking changes in a future major version will be listed here with the steps each consumer needs to take.

---

## Support

This module is maintained by Devotica / V3 Consultancies. For issues or questions, open a GitHub issue or contact the platform team.
