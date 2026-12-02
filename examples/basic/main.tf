# Devotica terraform-aws-nlb — Basic Example
# All security-sensitive settings are enforced by the module and cannot be changed.
# Review each variable description before changing values for your environment.
#
# Shows a simple TCP NLB for internal service access.
# Every ID below is illustrative — replace with your real values.

provider "aws" {
  region = "ap-south-1"
}

module "nlb" {
  source = "../.."

  name       = "payments-api-prod"
  vpc_id     = "vpc-0a1b2c3d4e5f60718"
  subnet_ids = ["subnet-0a1b2c3d4e5f60711", "subnet-0a1b2c3d4e5f60722", "subnet-0a1b2c3d4e5f60733"]

  cross_zone_load_balancing = "off"

  # Mandatory. Note: NLB access logs only record TLS listeners; this TCP-only NLB
  # writes none — VPC flow logs cover its connections.
  access_logs_bucket = "devotica-log-archive-ap-south-1"

  listeners = {
    tcp-8080 = {
      port             = 8080
      protocol         = "TCP"
      target_group_key = "app"
    }
  }

  target_groups = {
    app = {
      port        = 8080
      protocol    = "TCP"
      target_type = "ip"
    }
  }

  tags = {
    Project    = "payments"
    Owner      = "platform@devotica.com"
    CostCenter = "PLATFORM"
    Repo       = "payments-infra"
  }
}

# Grant access to the NLB from the application security group
resource "aws_vpc_security_group_ingress_rule" "app_to_nlb" {
  security_group_id            = module.nlb.security_group_id
  referenced_security_group_id = "sg-0a1b2c3d4e5f60799"
  ip_protocol                  = "tcp"
  from_port                    = 8080
  to_port                      = 8080
  description                  = "Application servers to NLB on port 8080"
}
