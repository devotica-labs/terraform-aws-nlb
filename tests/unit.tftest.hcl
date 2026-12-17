# Plan-only unit tests. Mock provider only: no AWS credentials or API calls.

mock_provider "aws" {
  source = "./tests/mocks"
}

variables {
  name                      = "nlb-test"
  environment               = "prod"
  vpc_id                    = "vpc-0123456789abcdef0"
  subnet_ids                = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1", "subnet-0123456789abcdef2"]
  access_logs_bucket        = "devotica-log-archive-ap-south-1"
  cross_zone_load_balancing = "off"

  listeners = {
    tcp-8080 = { port = 8080, protocol = "TCP", target_group_key = "app" }
    tls-443 = {
      port             = 443
      protocol         = "TLS"
      certificate_arn  = "arn:aws:acm:ap-south-1:111122223333:certificate/11111111-1111-1111-1111-111111111111"
      target_group_key = "app-tls"
    }
  }

  target_groups = {
    app     = { port = 8080, protocol = "TCP", target_type = "ip", proxy_protocol_v2 = true }
    app-tls = { port = 8443, protocol = "TCP", target_type = "ip", health_check_protocol = "HTTPS", health_check_path = "/healthz" }
  }

  tags = {
    Project    = "payments"
    Owner      = "platform"
    CostCenter = "PLATFORM"
    Repo       = "terraform-aws-nlb"
  }
}

override_data {
  target = data.aws_subnet.this["0"]
  values = { vpc_id = "vpc-0123456789abcdef0", availability_zone = "ap-south-1a", map_public_ip_on_launch = false }
}
override_data {
  target = data.aws_subnet.this["1"]
  values = { vpc_id = "vpc-0123456789abcdef0", availability_zone = "ap-south-1b", map_public_ip_on_launch = false }
}
override_data {
  target = data.aws_subnet.this["2"]
  values = { vpc_id = "vpc-0123456789abcdef0", availability_zone = "ap-south-1c", map_public_ip_on_launch = false }
}

run "secure_baseline" {
  command = plan
  assert {
    condition     = aws_lb.this.internal && aws_lb.this.load_balancer_type == "network"
    error_message = "The NLB must be internal."
  }
  assert {
    condition     = one(aws_lb.this.access_logs).enabled && one(aws_lb.this.access_logs).bucket == "devotica-log-archive-ap-south-1" && one(aws_lb.this.access_logs).prefix == "nlb-test"
    error_message = "Access logs must be enabled, to the given bucket, with the NLB name as default prefix."
  }
  assert {
    condition     = aws_lb.this.enable_deletion_protection
    error_message = "Deletion protection must be on by default."
  }
  assert {
    condition     = aws_lb.this.tags["ManagedBy"] == "devotica-terraform" && aws_lb.this.tags["Module"] == "terraform-aws-nlb" && aws_lb.this.tags["Environment"] == "prod"
    error_message = "Module tags must be applied."
  }
  assert {
    # Ingress is left unmanaged inline (callers add standalone ingress rules), so it is
    # not asserted here; the module defines no ingress rule resources.
    condition     = aws_security_group.nlb.vpc_id == var.vpc_id && aws_security_group.nlb.name == "nlb-test-nlb-sg" && length(aws_lb.this.security_groups) == 1
    error_message = "The module security group must exist in vpc_id and be attached to the NLB."
  }
  assert {
    condition     = aws_lb.this.enforce_security_group_inbound_rules_on_private_link_traffic == "on"
    error_message = "Security group rules must apply to PrivateLink traffic by default."
  }
  assert {
    condition     = aws_lb_target_group.this["app"].proxy_protocol_v2 && one(aws_lb_target_group.this["app"].health_check).protocol == "TCP"
    error_message = "The app target group must use proxy protocol v2 and a TCP health check."
  }
  assert {
    condition     = one(aws_lb_target_group.this["app-tls"].health_check).path == "/healthz" && one(aws_lb_target_group.this["app-tls"].health_check).matcher == "200-399"
    error_message = "HTTP/HTTPS health checks must carry a path and default matcher."
  }
}

run "cross_zone_off_by_default" {
  command = plan
  assert {
    condition     = aws_lb.this.enable_cross_zone_load_balancing == false
    error_message = "cross_zone_load_balancing = off must disable cross-zone."
  }
}

run "cross_zone_on" {
  command = plan
  variables {
    cross_zone_load_balancing = "on"
  }
  assert {
    condition     = aws_lb.this.enable_cross_zone_load_balancing == true
    error_message = "cross_zone_load_balancing = on must enable cross-zone."
  }
}

run "tls_listener_ssl_policy" {
  command = plan
  assert {
    condition     = aws_lb_listener.this["tls-443"].ssl_policy == "ELBSecurityPolicy-TLS13-1-2-2021-06" && aws_lb_listener.this["tls-443"].certificate_arn != null && aws_lb_listener.this["tls-443"].alpn_policy == "None"
    error_message = "TLS listeners must use the TLS 1.2+ policy and the certificate."
  }
  assert {
    # ssl_policy is computed by the provider for non-TLS listeners, so only the certificate is asserted.
    condition     = aws_lb_listener.this["tcp-8080"].certificate_arn == null && aws_lb_listener.this["tcp-8080"].protocol == "TCP"
    error_message = "Non-TLS listeners must not set TLS settings."
  }
}

run "target_group_per_key" {
  command = plan
  variables {
    name = "payments-api-production-mumbai"
    target_groups = {
      app                       = { port = 8080, protocol = "TCP", target_type = "ip" }
      app-tls                   = { port = 8443, protocol = "TCP", target_type = "ip" }
      very-long-target-group-ab = { port = 9000, protocol = "TCP", target_type = "instance" }
    }
  }
  assert {
    condition     = length(aws_lb_target_group.this) == length(var.target_groups)
    error_message = "One target group per key."
  }
  assert {
    condition     = alltrue([for tg in aws_lb_target_group.this : length(tg.name) <= 32 && !strcontains(tg.name, "--")])
    error_message = "Target group names must fit 32 characters without a double hyphen."
  }
  assert {
    condition     = length(distinct([for tg in aws_lb_target_group.this : tg.name])) == 3
    error_message = "Truncated names must stay unique."
  }
}

run "alarms_created_when_sns_set" {
  command = plan
  variables {
    alarm_sns_topic_arn = "arn:aws:sns:ap-south-1:111122223333:network-alerts"
  }
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.unhealthy_host_count) == 2 && length(aws_cloudwatch_metric_alarm.target_reset_count) == 1 && length(aws_cloudwatch_metric_alarm.port_allocation_errors) == 1
    error_message = "One unhealthy-host alarm per target group plus the NLB-level reset and port-allocation alarms."
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.target_reset_count[0].metric_name == "TCP_Target_Reset_Count" && aws_cloudwatch_metric_alarm.unhealthy_host_count["app"].namespace == "AWS/NetworkELB"
    error_message = "Alarms must use real AWS/NetworkELB metric names."
  }
  assert {
    condition     = toset(keys(output.alarm_arns)) == toset(["unhealthy-hosts-app", "unhealthy-hosts-app-tls", "target-resets", "port-allocation-errors"])
    error_message = "alarm_arns must have one key per alarm."
  }
}

run "alarms_absent_without_sns" {
  command = plan
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.unhealthy_host_count) + length(aws_cloudwatch_metric_alarm.target_reset_count) + length(aws_cloudwatch_metric_alarm.port_allocation_errors) == 0 && length(output.alarm_arns) == 0
    error_message = "No alarms without alarm_sns_topic_arn."
  }
}

run "module_tags_cannot_be_overridden" {
  command = plan
  variables {
    tags = { ManagedBy = "someone-else", Module = "x", Environment = "dev", Project = "payments" }
  }
  assert {
    condition     = aws_lb.this.tags["ManagedBy"] == "devotica-terraform" && aws_lb.this.tags["Module"] == "terraform-aws-nlb" && aws_lb.this.tags["Environment"] == "prod"
    error_message = "Caller tags must not override module tags."
  }
  assert {
    condition     = aws_lb_target_group.this["app"].tags["ManagedBy"] == "devotica-terraform" && aws_security_group.nlb.tags["Environment"] == "prod" && aws_lb.this.tags["Project"] == "payments"
    error_message = "Module tags must win on every resource while caller tags still apply."
  }
}

run "static_targets" {
  command = plan
  variables {
    targets = {
      onprem-db = { target_group_key = "app", target_id = "192.168.10.5", availability_zone = "all" }
    }
  }
  assert {
    condition     = aws_lb_target_group_attachment.this["onprem-db"].availability_zone == "all" && aws_lb_target_group_attachment.this["onprem-db"].target_id == "192.168.10.5"
    error_message = "Static targets must be registered as given."
  }
}

run "sandbox_can_disable_deletion_protection" {
  command = plan
  variables {
    environment         = "sandbox"
    deletion_protection = false
  }
  assert {
    condition     = !aws_lb.this.enable_deletion_protection
    error_message = "Sandbox teardown must be possible."
  }
}

# ---- negative tests --------------------------------------------------------

run "reject_uppercase_name" {
  command = plan
  variables {
    name = "Payments-API"
  }
  expect_failures = [var.name]
}

run "reject_underscore_name" {
  command = plan
  variables {
    name = "payments_api"
  }
  expect_failures = [var.name]
}

run "reject_long_name" {
  command = plan
  variables {
    name = "payments-api-production-mumbai-01"
  }
  expect_failures = [var.name]
}

run "reject_single_subnet" {
  command = plan
  variables {
    subnet_ids = ["subnet-0123456789abcdef0"]
  }
  expect_failures = [var.subnet_ids]
}

run "reject_tls_listener_without_certificate" {
  command = plan
  variables {
    listeners = { tls-443 = { port = 443, protocol = "TLS", target_group_key = "app" } }
  }
  expect_failures = [var.listeners]
}

run "reject_weak_ssl_policy" {
  command = plan
  variables {
    listeners = {
      tls-443 = {
        port             = 443
        protocol         = "TLS"
        certificate_arn  = "arn:aws:acm:ap-south-1:111122223333:certificate/11111111-1111-1111-1111-111111111111"
        ssl_policy       = "ELBSecurityPolicy-2016-08"
        target_group_key = "app"
      }
    }
  }
  expect_failures = [var.listeners]
}

run "reject_invalid_protocol" {
  command = plan
  variables {
    listeners = { http-80 = { port = 80, protocol = "HTTP", target_group_key = "app" } }
  }
  expect_failures = [var.listeners]
}

run "reject_invalid_target_type" {
  command = plan
  variables {
    target_groups = { app = { port = 8080, protocol = "TCP", target_type = "lambda" } }
  }
  expect_failures = [var.target_groups]
}

run "reject_alb_target_with_tcp_health_check" {
  command = plan
  variables {
    target_groups = { app = { port = 80, protocol = "TCP", target_type = "alb" } }
  }
  expect_failures = [var.target_groups]
}

run "reject_listener_unknown_target_group" {
  command = plan
  variables {
    listeners = { tcp-8080 = { port = 8080, protocol = "TCP", target_group_key = "missing" } }
  }
  expect_failures = [aws_lb.this]
}

run "reject_listener_protocol_mismatch" {
  command = plan
  variables {
    listeners     = { tls-443 = { port = 443, protocol = "TLS", certificate_arn = "arn:aws:acm:ap-south-1:111122223333:certificate/11111111-1111-1111-1111-111111111111", target_group_key = "dns" } }
    target_groups = { dns = { port = 53, protocol = "UDP", target_type = "ip", health_check_port = "8053" } }
  }
  expect_failures = [aws_lb.this]
}

run "reject_deletion_protection_off_in_prod" {
  command = plan
  variables {
    deletion_protection = false
  }
  expect_failures = [aws_lb.this]
}

run "reject_too_many_security_groups" {
  command = plan
  variables {
    additional_security_group_ids = ["sg-0aaaaaaaaaaaaaaa1", "sg-0aaaaaaaaaaaaaaa2", "sg-0aaaaaaaaaaaaaaa3", "sg-0aaaaaaaaaaaaaaa4", "sg-0aaaaaaaaaaaaaaa5"]
  }
  expect_failures = [var.additional_security_group_ids]
}

run "reject_invalid_cross_zone" {
  command = plan
  variables {
    cross_zone_load_balancing = "on_with_client_ip_preservation"
  }
  expect_failures = [var.cross_zone_load_balancing]
}

run "reject_subnets_in_same_az" {
  command = plan
  override_data {
    target = data.aws_subnet.this["1"]
    values = { vpc_id = "vpc-0123456789abcdef0", availability_zone = "ap-south-1a", map_public_ip_on_launch = false }
  }
  expect_failures = [aws_lb.this]
}

run "reject_public_subnet" {
  command = plan
  override_data {
    target = data.aws_subnet.this["2"]
    values = { vpc_id = "vpc-0123456789abcdef0", availability_zone = "ap-south-1c", map_public_ip_on_launch = true }
  }
  expect_failures = [aws_lb.this]
}

run "reject_subnet_outside_vpc" {
  command = plan
  override_data {
    target = data.aws_subnet.this["0"]
    values = { vpc_id = "vpc-0fffffffffffffff0", availability_zone = "ap-south-1a", map_public_ip_on_launch = false }
  }
  expect_failures = [aws_lb.this]
}

run "reject_stickiness_on_tls_target_group" {
  command = plan
  variables {
    target_groups = { app = { port = 8443, protocol = "TLS", target_type = "ip", stickiness_enabled = true } }
  }
  expect_failures = [var.target_groups]
}
