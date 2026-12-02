# Contract tests — the module's public output interface. PrivateLink and service
# stacks depend on these names and shapes; renaming one is a breaking change and
# needs a major version bump. Mock provider only: no AWS calls.

mock_provider "aws" {
  source = "./tests/mocks"
}

variables {
  name                      = "nlb-test"
  vpc_id                    = "vpc-0123456789abcdef0"
  subnet_ids                = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
  access_logs_bucket        = "devotica-log-archive-ap-south-1"
  cross_zone_load_balancing = "off"
  listeners                 = { tcp-8080 = { port = 8080, protocol = "TCP", target_group_key = "app" } }
  target_groups             = { app = { port = 8080, protocol = "TCP", target_type = "ip" } }
  alarm_sns_topic_arn       = "arn:aws:sns:ap-south-1:123456789012:network-alerts"
  tags                      = { Project = "payments", Owner = "platform", CostCenter = "PLATFORM" }
}

override_data {
  target = data.aws_subnet.this["0"]
  values = { vpc_id = "vpc-0123456789abcdef0", availability_zone = "ap-south-1a", map_public_ip_on_launch = false }
}
override_data {
  target = data.aws_subnet.this["1"]
  values = { vpc_id = "vpc-0123456789abcdef0", availability_zone = "ap-south-1b", map_public_ip_on_launch = false }
}

run "output_contract" {
  command = apply # Mock provider only: no AWS API calls.

  assert {
    condition     = startswith(output.nlb_arn, "arn:aws:elasticloadbalancing:") && output.nlb_arn_suffix == "net/nlb-test/0123456789abcdef"
    error_message = "nlb_arn and nlb_arn_suffix must be strings from the load balancer."
  }
  assert {
    condition     = endswith(output.nlb_dns_name, ".elb.ap-south-1.amazonaws.com") && output.nlb_zone_id == "ZVDDRBQ08TROA" && output.nlb_name == "nlb-test"
    error_message = "DNS name, zone ID and name must be exposed."
  }
  assert {
    condition     = output.security_group_id == "sg-0123456789abcdef0"
    error_message = "security_group_id must be the module security group."
  }
  assert {
    condition     = keys(output.target_group_arns) == ["app"] && keys(output.target_group_arn_suffixes) == ["app"] && keys(output.target_group_names) == ["app"]
    error_message = "Target group maps must be keyed by target group key."
  }
  assert {
    condition     = keys(output.listener_arns) == ["tcp-8080"]
    error_message = "listener_arns must be keyed by listener key."
  }
  assert {
    condition     = toset(keys(output.alarm_arns)) == toset(["unhealthy-hosts-app", "target-resets", "port-allocation-errors"])
    error_message = "alarm_arns must be keyed by alarm."
  }
}
