################################################################################
# GROUP A — Required variables (no default; Terraform prompts if unset)
################################################################################

variable "name" {
  type        = string
  description = <<-EOT
    Base name for the NLB and all associated resources.
    Must be lowercase alphanumeric and hyphens only. Maximum 32 characters.
    AWS uses this as the NLB name directly.

    [Devotica recommendation: include the environment and purpose, e.g. "payments-api-prod"]
  EOT
  validation {
    condition     = can(regex("^[a-z0-9-]{1,32}$", var.name)) && !startswith(var.name, "-") && !endswith(var.name, "-") && !startswith(var.name, "internal-")
    error_message = "name must be 1-32 lowercase alphanumeric characters and hyphens, not starting or ending with a hyphen, and not starting with \"internal-\"."
  }
}

variable "vpc_id" {
  type        = string
  description = <<-EOT
    ID of the VPC where the NLB will be deployed.
    All subnets must belong to this VPC (checked at plan time).

    [Devotica recommendation: deploy in the same VPC as the target service]
  EOT
  validation {
    condition     = can(regex("^vpc-[0-9a-f]{8,17}$", var.vpc_id))
    error_message = "vpc_id must be a valid VPC ID starting with vpc-."
  }
}

variable "subnet_ids" {
  type        = list(string)
  description = <<-EOT
    List of private subnet IDs for NLB nodes. One subnet per Availability Zone.
    NLB deploys one node per subnet.

    Rules (checked at plan time):
    - Subnets must be private (no auto-assign public IP)
    - One subnet per AZ (AWS rejects two subnets in the same AZ)
    - All subnets in vpc_id
    For PrivateLink, enable the NLB in every AZ your consumers use, or turn
    cross-zone load balancing on.

    Options:
      2 subnets — Minimum HA. One AZ failure removes half the capacity.
      3 subnets — [Devotica recommendation for production]
                  Loses one AZ without full outage.

    RBI IT Framework: Critical services must have no single point of failure.
  EOT
  validation {
    condition     = length(var.subnet_ids) >= 2 && length(distinct(var.subnet_ids)) == length(var.subnet_ids)
    error_message = "At least 2 unique subnet IDs are required, one per AZ."
  }
}

variable "access_logs_bucket" {
  type        = string
  description = <<-EOT
    Name of the S3 bucket for NLB access logs. Required — access logs cannot be disabled.

    IMPORTANT: NLB access logs are only generated for TLS listeners and contain only
    TLS requests. A TCP/UDP-only NLB writes no access logs — rely on VPC flow logs
    for those connections.

    The bucket must:
    - Be in the same region as the NLB
    - Have a bucket policy allowing delivery.logs.amazonaws.com to write under the
      prefix (scoped with aws:SourceAccount and aws:SourceArn). NLBs use log delivery,
      not the regional ELB account used by ALBs.
    - Use SSE-S3 or SSE-KMS with a customer-managed key whose policy allows
      delivery.logs.amazonaws.com (the AWS-managed aws/s3 key is not supported).

    [Devotica recommendation: use the central log-archive account bucket]
    PCI-DSS 10.2.1: Network access logs required for in-scope systems.
    PCI-DSS 10.5.1: Log retention minimum 12 months — set on the bucket lifecycle.
    Cost: NLB access logs are delivered at no charge; S3 storage costs apply.
  EOT
  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.access_logs_bucket))
    error_message = "access_logs_bucket must be a valid S3 bucket name."
  }
}

variable "cross_zone_load_balancing" {
  type        = string
  description = <<-EOT
    Whether the NLB distributes traffic across targets in all AZs (cross-zone)
    or only to targets in the same AZ as the NLB node that received the connection.

    Options:
      "off" — Default AWS behaviour. Traffic stays in the AZ it arrives in.
              No cross-AZ data transfer charges.
              Use when targets are evenly distributed across AZs.
              [Devotica recommendation for most deployments]

      "on"  — Traffic distributed across all healthy targets in all AZs.
              Eliminates AZ imbalance when target counts differ per AZ, and lets
              PrivateLink consumers in an AZ without healthy targets still connect.
              Adds cross-AZ data transfer charges (~$0.01/GB in each direction).

    Client IP preservation is a target group setting (preserve_client_ip), not part
    of this choice.

    [Devotica recommendation: "off" unless AZ imbalance is observed in production]
    Cost: "on" adds cross-AZ data transfer charges. With 3 AZs and even distribution,
          approximately 2/3 of traffic crosses AZs.
  EOT
  validation {
    condition     = contains(["off", "on"], var.cross_zone_load_balancing)
    error_message = "cross_zone_load_balancing must be off or on."
  }
}

################################################################################
# GROUP B — Listener and target group configuration
################################################################################

variable "listeners" {
  type = map(object({
    port     = number
    protocol = string # TCP, TLS, UDP, TCP_UDP

    # TLS-specific (required when protocol = TLS)
    certificate_arn = optional(string)
    ssl_policy      = optional(string, "ELBSecurityPolicy-TLS13-1-2-2021-06")
    alpn_policy     = optional(string, "None")

    # Target group for this listener
    target_group_key = string # must match a key in var.target_groups
  }))
  description = <<-EOT
    Map of listener configurations keyed by a short descriptive name.

    protocol options:
      "TCP"     — Raw TCP forwarding. No TLS termination.
                  Use for: databases, Kafka, gRPC without TLS termination.
      "TLS"     — TLS termination at the NLB. Forwards to targets over the target
                  group's protocol. Requires certificate_arn. The only listener type
                  that produces NLB access logs.
      "UDP"     — UDP forwarding. Use for: DNS, NTP, syslog.
      "TCP_UDP" — Both TCP and UDP on the same port.

    ssl_policy options (TLS only — must be a TLS 1.2+ "ELBSecurityPolicy-TLS13-*" policy):
      "ELBSecurityPolicy-TLS13-1-2-2021-06" — TLS 1.2/1.3, strong ciphers.
                                               [Devotica recommendation]
      "ELBSecurityPolicy-TLS13-1-3-2021-06" — TLS 1.3 only. Most restrictive.
                                               Use only when all clients support TLS 1.3.

    alpn_policy (TLS only): None, HTTP1Only, HTTP2Only, HTTP2Optional, HTTP2Preferred.

    Example:
      listeners = {
        tcp-8080 = {
          port             = 8080
          protocol         = "TCP"
          target_group_key = "app-tcp"
        }
        tls-443 = {
          port             = 443
          protocol         = "TLS"
          certificate_arn  = "arn:aws:acm:ap-south-1:111122223333:certificate/..."
          target_group_key = "app-tls"
        }
      }

    [Devotica recommendation: use TLS termination at the NLB for PCI-DSS environments
     to enforce the ssl_policy centrally rather than per-target]
    PCI-DSS 4.2.1: Strong cryptography required for data in transit.
  EOT
  validation {
    condition     = length(var.listeners) > 0
    error_message = "Define at least one listener."
  }
  validation {
    condition = alltrue([
      for k, v in var.listeners : contains(["TCP", "TLS", "UDP", "TCP_UDP"], v.protocol)
    ])
    error_message = "Each listener protocol must be TCP, TLS, UDP, or TCP_UDP."
  }
  validation {
    condition = alltrue([
      for k, v in var.listeners :
      v.protocol != "TLS" || v.certificate_arn != null
    ])
    error_message = "certificate_arn is required for TLS listeners."
  }
  validation {
    condition = alltrue([
      for k, v in var.listeners :
      v.protocol != "TLS" || startswith(v.ssl_policy, "ELBSecurityPolicy-TLS13-")
    ])
    error_message = "TLS listeners must use a TLS 1.2+ ELBSecurityPolicy-TLS13-* ssl_policy."
  }
  validation {
    condition = alltrue([
      for k, v in var.listeners :
      v.port >= 1 && v.port <= 65535
    ])
    error_message = "Listener port must be between 1 and 65535."
  }
  validation {
    condition     = length(distinct([for v in values(var.listeners) : v.port])) == length(var.listeners)
    error_message = "Each listener must use a different port."
  }
}

variable "target_groups" {
  type = map(object({
    port        = number
    protocol    = string # TCP, TLS, UDP, TCP_UDP
    target_type = string # instance, ip, alb

    # Health check
    health_check_enabled             = optional(bool, true)
    health_check_port                = optional(string, "traffic-port")
    health_check_protocol            = optional(string, "TCP")
    health_check_interval            = optional(number, 10)
    health_check_healthy_threshold   = optional(number, 3)
    health_check_unhealthy_threshold = optional(number, 3)
    health_check_path                = optional(string) # HTTP/HTTPS health checks only
    health_check_matcher             = optional(string) # HTTP/HTTPS health checks only

    # Connection
    deregistration_delay                     = optional(number, 300)
    preserve_client_ip                       = optional(bool) # null = AWS default per target type
    proxy_protocol_v2                        = optional(bool, false)
    stickiness_enabled                       = optional(bool, false)
    stickiness_type                          = optional(string, "source_ip")
    connection_termination_on_deregistration = optional(bool, false)
  }))
  description = <<-EOT
    Map of target group configurations keyed by a short descriptive name.
    Keys must match target_group_key values in var.listeners.

    target_type options:
      "instance" — EC2 instance IDs. Client IP preserved by default.
      "ip"       — Private IPv4 or IPv6 addresses. Works for EKS pods, cross-VPC
                   targets, and on-premises via Direct Connect.
                   [Devotica recommendation for EKS and PrivateLink]
      "alb"      — An Application Load Balancer as the target (the pattern for
                   PrivateLink to HTTP services). Requires protocol TCP and an
                   HTTP/HTTPS health check; proxy protocol is not supported.

    health_check_protocol: TCP (default), HTTP, HTTPS. HTTP/HTTPS checks detect
    application failures that a TCP connect cannot. health_check_path and
    health_check_matcher apply only to HTTP/HTTPS checks. For UDP target groups the
    health check is TCP/HTTP/HTTPS against health_check_port — make sure something
    listens there.

    proxy_protocol_v2: Sends client IP, port, and (for PrivateLink) the VPC endpoint
    ID to targets. Targets must understand proxy protocol v2.
    [Devotica recommendation: true for ip target groups behind PrivateLink]

    stickiness: source_ip only; not supported on TLS target groups.

    deregistration_delay: Seconds to wait before removing a deregistered target.
    Reduce to 30-60 seconds for fast-cycling workloads (EKS rolling updates).

    Changing port, protocol or target_type replaces the target group; the module
    creates the replacement first, so listeners switch over without failing.

    Example:
      target_groups = {
        app-tcp = {
          port              = 8080
          protocol          = "TCP"
          target_type       = "ip"
          proxy_protocol_v2 = true
        }
      }
  EOT
  validation {
    condition     = length(var.target_groups) > 0 && alltrue([for k in keys(var.target_groups) : can(regex("^[a-z0-9-]+$", k))])
    error_message = "Define at least one target group; keys must be lowercase alphanumeric and hyphens."
  }
  validation {
    condition = alltrue([
      for k, v in var.target_groups : contains(["TCP", "TLS", "UDP", "TCP_UDP"], v.protocol)
    ])
    error_message = "Each target group protocol must be TCP, TLS, UDP, or TCP_UDP."
  }
  validation {
    condition = alltrue([
      for k, v in var.target_groups : contains(["instance", "ip", "alb"], v.target_type)
    ])
    error_message = "Each target group target_type must be instance, ip, or alb."
  }
  validation {
    condition = alltrue([
      for k, v in var.target_groups : v.port >= 1 && v.port <= 65535
    ])
    error_message = "Target group port must be between 1 and 65535."
  }
  validation {
    condition = alltrue([
      for k, v in var.target_groups : contains(["TCP", "HTTP", "HTTPS"], v.health_check_protocol)
    ])
    error_message = "health_check_protocol must be TCP, HTTP or HTTPS."
  }
  validation {
    condition = alltrue([
      for k, v in var.target_groups :
      v.target_type != "alb" || (v.protocol == "TCP" && contains(["HTTP", "HTTPS"], v.health_check_protocol) && !v.proxy_protocol_v2)
    ])
    error_message = "alb target groups need protocol TCP, an HTTP or HTTPS health check, and proxy_protocol_v2 = false."
  }
  validation {
    condition = alltrue([
      for k, v in var.target_groups :
      v.stickiness_type == "source_ip" && (!v.stickiness_enabled || v.protocol != "TLS")
    ])
    error_message = "stickiness_type must be source_ip, and stickiness is not supported on TLS target groups."
  }
  validation {
    condition = alltrue([
      for k, v in var.target_groups :
      v.health_check_interval >= 5 && v.health_check_interval <= 300 &&
      v.health_check_healthy_threshold >= 2 && v.health_check_healthy_threshold <= 10 &&
      v.health_check_unhealthy_threshold >= 2 && v.health_check_unhealthy_threshold <= 10 &&
      v.deregistration_delay >= 0 && v.deregistration_delay <= 3600
    ])
    error_message = "Health check interval must be 5-300s, thresholds 2-10, deregistration_delay 0-3600s."
  }
}

variable "targets" {
  type = map(object({
    target_group_key  = string
    target_id         = string           # instance ID, IP address, or ALB ARN
    port              = optional(number) # override port for this target
    availability_zone = optional(string) # "all" for IP targets outside the VPC
  }))
  default     = {}
  description = <<-EOT
    Static targets to register in target groups. Keys are descriptive names.

    For dynamic targets (Auto Scaling groups, ECS, EKS), register targets
    outside this module using aws_lb_target_group_attachment in the service stack.
    Pass the target_group_arns output to the service stack.

    target_id:
      instance type: EC2 instance ID (i-xxxxxxxxxxxxxxxxx)
      ip type:       Private IPv4 address (10.x.x.x)
      alb type:      ALB ARN

    availability_zone: Set to "all" only for IP targets outside the NLB's VPC
    (cross-VPC or on-premises via Direct Connect). Leave null for targets in the VPC.

    [Devotica recommendation: register EKS and ECS targets dynamically from the
     service stack, not here. Use this only for static targets like on-premises IPs.]
  EOT
}

################################################################################
# GROUP C — Optional security and operational settings
################################################################################

variable "environment" {
  type        = string
  default     = "prod"
  description = <<-EOT
    Deployment environment. Used in resource naming, tags, and OPA policy evaluation.

    Options:
      "prod"    — Production. Deletion protection enforced. [Devotica default]
      "staging" — Pre-production. Deletion protection enforced.
      "dev"     — Development. Deletion protection can be disabled.
      "sandbox" — Ephemeral. Deletion protection can be disabled.
  EOT
  validation {
    condition     = contains(["prod", "staging", "dev", "sandbox"], var.environment)
    error_message = "environment must be one of: prod, staging, dev, sandbox."
  }
}

variable "deletion_protection" {
  type        = bool
  default     = true
  description = <<-EOT
    Prevent the NLB from being deleted. Always enforced in prod and staging.
    Set to false (and apply) only in dev or sandbox before terraform destroy.

    [Devotica recommendation: true for all production deployments]
  EOT
}

variable "additional_security_group_ids" {
  type        = list(string)
  default     = []
  description = <<-EOT
    Additional security group IDs to attach to the NLB.
    The module creates one security group with no ingress rules.
    Callers add ingress rules to the module-created group using
    aws_vpc_security_group_ingress_rule resources on the security_group_id output.

    Use this input to attach additional pre-existing security groups.
    Maximum 5 security groups total (AWS limit).

    [Devotica recommendation: use the security_group_id output and add ingress rules
     from the caller — do not attach wide-open groups here]
  EOT
  validation {
    condition     = length(var.additional_security_group_ids) <= 4 && alltrue([for id in var.additional_security_group_ids : can(regex("^sg-[0-9a-f]{8,17}$", id))])
    error_message = "At most 4 additional security groups (the module creates 1, AWS limit is 5 total), each a valid sg- ID."
  }
}

variable "enforce_security_group_inbound_rules_on_private_link_traffic" {
  type        = string
  default     = "on"
  description = <<-EOT
    Whether the NLB security group's inbound rules also filter traffic that arrives
    through AWS PrivateLink (interface endpoints in consumer VPCs).

    Options:
      "on"  — Inbound rules apply to PrivateLink traffic. With the module's empty
              ingress, PrivateLink consumers are blocked until you add a rule.
              [Devotica recommendation when you can express the allowed sources]
      "off" — PrivateLink traffic bypasses the inbound rules; who may connect is
              controlled by the endpoint service's allowed principals and acceptance.
              Typical for endpoint services shared with many consumer accounts.

    [Devotica recommendation: "on" by default; "off" only for endpoint services whose
     access is governed by allowed principals and manual acceptance]
  EOT
  validation {
    condition     = contains(["on", "off"], var.enforce_security_group_inbound_rules_on_private_link_traffic)
    error_message = "enforce_security_group_inbound_rules_on_private_link_traffic must be on or off."
  }
}

variable "access_logs_prefix" {
  type        = string
  default     = ""
  description = "S3 key prefix for NLB access log objects. Leave empty to use the NLB name as prefix. Must not contain \"AWSLogs\"."
  validation {
    condition     = !strcontains(var.access_logs_prefix, "AWSLogs") && !startswith(var.access_logs_prefix, "/")
    error_message = "access_logs_prefix must not contain \"AWSLogs\" or start with \"/\"."
  }
}

variable "ip_address_type" {
  type        = string
  default     = "ipv4"
  description = <<-EOT
    IP address type for the NLB.

    Options:
      "ipv4"      — IPv4 only. [Devotica recommendation for most deployments]
      "dualstack" — IPv4 and IPv6. Use for dual-stack VPCs; subnets need IPv6 CIDRs.
  EOT
  validation {
    condition     = contains(["ipv4", "dualstack"], var.ip_address_type)
    error_message = "ip_address_type must be ipv4 or dualstack."
  }
}

variable "alarm_sns_topic_arn" {
  type        = string
  default     = null
  description = <<-EOT
    SNS topic ARN for CloudWatch alarm notifications.
    When set, the module creates alarms for:
    - UnHealthyHostCount per target group (any unhealthy target)
    - TCP_Target_Reset_Count on the NLB (unexpected TCP resets from targets)
    - PortAllocationErrorCount on the NLB (source-port exhaustion towards targets)

    [Devotica recommendation: always set for production]
    PCI-DSS 10.4.1.1: Automated mechanisms to review logs and security events.
    Cost: Standard CloudWatch alarm charges per alarm per month.
  EOT
}

variable "tags" {
  type        = map(string)
  default     = {}
  description = "Tags for all taggable resources. Supply Project, Owner, CostCenter and Repo. ManagedBy, Module and Environment are set by the module and cannot be overridden."
}
