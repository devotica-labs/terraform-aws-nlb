# Shared mock values for unit and contract tests. No AWS calls are made.

mock_data "aws_vpc" {
  defaults = { id = "vpc-0123456789abcdef0", cidr_block = "10.0.0.0/16" }
}

mock_data "aws_subnet" {
  defaults = { vpc_id = "vpc-0123456789abcdef0", availability_zone = "ap-south-1a", map_public_ip_on_launch = false }
}

mock_resource "aws_security_group" {
  defaults = { id = "sg-0123456789abcdef0", arn = "arn:aws:ec2:ap-south-1:123456789012:security-group/sg-0123456789abcdef0" }
}

mock_resource "aws_lb" {
  defaults = {
    arn        = "arn:aws:elasticloadbalancing:ap-south-1:123456789012:loadbalancer/net/nlb-test/0123456789abcdef"
    arn_suffix = "net/nlb-test/0123456789abcdef"
    dns_name   = "nlb-test-0123456789abcdef.elb.ap-south-1.amazonaws.com"
    zone_id    = "ZVDDRBQ08TROA"
  }
}

mock_resource "aws_lb_target_group" {
  defaults = {
    arn        = "arn:aws:elasticloadbalancing:ap-south-1:123456789012:targetgroup/nlb-test-app/0123456789abcdef"
    arn_suffix = "targetgroup/nlb-test-app/0123456789abcdef"
  }
}

mock_resource "aws_lb_listener" {
  defaults = { arn = "arn:aws:elasticloadbalancing:ap-south-1:123456789012:listener/net/nlb-test/0123456789abcdef/0123456789abcdef" }
}

mock_resource "aws_lb_target_group_attachment" {
  defaults = { id = "arn:aws:elasticloadbalancing:ap-south-1:123456789012:targetgroup/nlb-test-app/0123456789abcdef-10.0.1.10" }
}

mock_resource "aws_cloudwatch_metric_alarm" {
  defaults = { arn = "arn:aws:cloudwatch:ap-south-1:123456789012:alarm:nlb-test" }
}
