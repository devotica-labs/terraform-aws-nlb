# terraform-aws-nlb
#
# Creates an internal Network Load Balancer (Layer 4 — TCP/UDP/TLS).
#
# Primary use cases:
#   1. PrivateLink endpoint services (NLB is mandatory as the backend)
#   2. Internal TCP/TLS services (databases, Kafka, gRPC)
#
# Not an Application Load Balancer — no HTTP routing, no path rules, no WAF.
# Always internal (private). Never internet-facing.
#
# Hardcoded baseline (not variables): internal scheme, access logging enabled, a
# module-owned security group, TLS 1.2+ policies on TLS listeners, and deletion
# protection in prod and staging.

################################################################################
# Security group
################################################################################

# No ingress rules: callers grant access with aws_vpc_security_group_ingress_rule
# resources on the security_group_id output. Egress is open so the NLB can reach
# targets and run health checks on any port; target security groups should allow
# this group as the source.
resource "aws_security_group" "nlb" {
  name        = "${var.name}-nlb-sg"
  description = "NLB security group — ${var.name}. Add ingress rules via aws_vpc_security_group_ingress_rule on the security_group_id output."
  vpc_id      = var.vpc_id

  egress {
    description = "NLB to targets and health checks"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.common_tags, { Name = "${var.name}-nlb-sg" })

  lifecycle {
    create_before_destroy = true
  }
}

################################################################################
# Load balancer
################################################################################

resource "aws_lb" "this" {
  name               = var.name
  internal           = true
  load_balancer_type = "network"
  security_groups    = local.all_security_group_ids
  subnets            = var.subnet_ids
  ip_address_type    = var.ip_address_type

  enable_deletion_protection       = var.deletion_protection
  enable_cross_zone_load_balancing = var.cross_zone_load_balancing == "on"

  enforce_security_group_inbound_rules_on_private_link_traffic = var.enforce_security_group_inbound_rules_on_private_link_traffic

  # Always on. NLB access logs cover TLS listeners only; TCP/UDP connections are
  # recorded by VPC flow logs instead.
  access_logs {
    bucket  = var.access_logs_bucket
    prefix  = var.access_logs_prefix == "" ? var.name : var.access_logs_prefix
    enabled = true
  }

  tags = merge(local.common_tags, { Name = var.name })

  lifecycle {
    precondition {
      condition     = length(local.invalid_listener_tg_refs) == 0
      error_message = "These listeners reference target groups not declared in var.target_groups: ${join(", ", local.invalid_listener_tg_refs)}"
    }
    precondition {
      condition     = length(local.invalid_target_tg_refs) == 0
      error_message = "These static targets reference target groups not declared in var.target_groups: ${join(", ", local.invalid_target_tg_refs)}"
    }
    precondition {
      condition     = length(local.listener_protocol_mismatches) == 0
      error_message = "These listeners forward to a target group with an incompatible protocol: ${join(", ", local.listener_protocol_mismatches)}"
    }
    precondition {
      condition     = !local.regulated || var.deletion_protection
      error_message = "deletion_protection must be true in prod and staging. Set environment = sandbox or dev to disable it."
    }
    precondition {
      condition     = alltrue([for s in values(data.aws_subnet.this) : s.vpc_id == var.vpc_id])
      error_message = "All subnet_ids must belong to vpc_id."
    }
    precondition {
      condition     = length(distinct([for s in values(data.aws_subnet.this) : s.availability_zone])) == length(var.subnet_ids)
      error_message = "Each subnet_id must be in a different Availability Zone."
    }
    precondition {
      condition     = alltrue([for s in values(data.aws_subnet.this) : !s.map_public_ip_on_launch])
      error_message = "All subnets must be private (map_public_ip_on_launch = false). NLB is always internal."
    }
  }
}

################################################################################
# Target groups
################################################################################

resource "aws_lb_target_group" "this" {
  for_each = var.target_groups

  name        = local.target_group_names[each.key]
  port        = each.value.port
  protocol    = each.value.protocol
  vpc_id      = var.vpc_id
  target_type = each.value.target_type

  deregistration_delay   = each.value.deregistration_delay
  preserve_client_ip     = each.value.preserve_client_ip == null ? null : tostring(each.value.preserve_client_ip)
  proxy_protocol_v2      = each.value.proxy_protocol_v2
  connection_termination = each.value.connection_termination_on_deregistration

  stickiness {
    enabled = each.value.stickiness_enabled
    type    = each.value.stickiness_type
  }

  health_check {
    enabled             = each.value.health_check_enabled
    port                = each.value.health_check_port
    protocol            = each.value.health_check_protocol
    interval            = each.value.health_check_interval
    healthy_threshold   = each.value.health_check_healthy_threshold
    unhealthy_threshold = each.value.health_check_unhealthy_threshold
    # Path and matcher are only valid for HTTP/HTTPS health checks.
    path    = each.value.health_check_protocol == "TCP" ? null : coalesce(each.value.health_check_path, "/")
    matcher = each.value.health_check_protocol == "TCP" ? null : coalesce(each.value.health_check_matcher, "200-399")
  }

  tags = merge(local.common_tags, { Name = "${var.name}-${each.key}" })

  # The name changes whenever a replacement is forced, so the new group can be
  # created and the listener moved to it before the old group is deleted.
  lifecycle {
    create_before_destroy = true
  }
}

################################################################################
# Listeners
################################################################################

resource "aws_lb_listener" "this" {
  for_each = var.listeners

  load_balancer_arn = aws_lb.this.arn
  port              = each.value.port
  protocol          = each.value.protocol
  ssl_policy        = each.value.protocol == "TLS" ? each.value.ssl_policy : null
  certificate_arn   = each.value.protocol == "TLS" ? each.value.certificate_arn : null
  alpn_policy       = each.value.protocol == "TLS" ? each.value.alpn_policy : null

  default_action {
    type             = "forward"
    target_group_arn = lookup(local.target_group_arns, each.value.target_group_key, null)
  }

  tags = merge(local.common_tags, { Name = "${var.name}-${each.key}" })
}

################################################################################
# Static targets (dynamic targets are registered from service stacks)
################################################################################

resource "aws_lb_target_group_attachment" "this" {
  for_each = var.targets

  target_group_arn  = lookup(local.target_group_arns, each.value.target_group_key, null)
  target_id         = each.value.target_id
  port              = each.value.port
  availability_zone = each.value.availability_zone
}
