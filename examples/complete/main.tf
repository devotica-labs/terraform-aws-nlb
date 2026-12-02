# Devotica terraform-aws-nlb — Complete Example
# All security-sensitive settings are enforced by the module and cannot be changed.
# Review each variable description before changing values for your environment.
#
# TCP + TLS listeners, ip and alb target groups, a static on-premises target,
# cross-zone load balancing and alarms. Every ID and ARN is illustrative.

provider "aws" {
  region = "ap-south-1"
}

module "nlb" {
  source = "../.."

  name        = "payments-api-prod"
  environment = "prod"
  vpc_id      = "vpc-0a1b2c3d4e5f60718"
  subnet_ids  = ["subnet-0a1b2c3d4e5f60711", "subnet-0a1b2c3d4e5f60722", "subnet-0a1b2c3d4e5f60733"]

  # On because this NLB backs a PrivateLink endpoint service: consumers in any AZ
  # must reach a healthy target even if their AZ has none. Cost: inter-AZ data
  # transfer (~$0.01/GB each way) on roughly 2/3 of traffic with 3 AZs.
  cross_zone_load_balancing = "on"

  access_logs_bucket = "devotica-log-archive-ap-south-1"
  access_logs_prefix = "nlb/payments-api-prod"

  listeners = {
    # Raw TCP for the internal gRPC service (TLS handled end to end by the app).
    tcp-9090 = {
      port             = 9090
      protocol         = "TCP"
      target_group_key = "grpc"
    }
    # TLS terminated at the NLB with a TLS 1.2+ policy; this listener's requests
    # appear in the access logs.
    tls-443 = {
      port             = 443
      protocol         = "TLS"
      certificate_arn  = "arn:aws:acm:ap-south-1:111122223333:certificate/0a1b2c3d-1111-2222-3333-444455556666"
      ssl_policy       = "ELBSecurityPolicy-TLS13-1-2-2021-06"
      target_group_key = "web-alb"
    }
    # Legacy settlement host reached over Direct Connect.
    tcp-1521 = {
      port             = 1521
      protocol         = "TCP"
      target_group_key = "settlement-db"
    }
  }

  target_groups = {
    # EKS pods registered by the service stack; proxy protocol carries client details.
    grpc = {
      port                 = 9090
      protocol             = "TCP"
      target_type          = "ip"
      proxy_protocol_v2    = true
      deregistration_delay = 30
    }
    # An internal ALB behind the NLB — the pattern for PrivateLink to HTTP services.
    web-alb = {
      port                  = 80
      protocol              = "TCP"
      target_type           = "alb"
      health_check_protocol = "HTTP"
      health_check_path     = "/healthz"
    }
    # On-premises Oracle host, registered statically below.
    settlement-db = {
      port        = 1521
      protocol    = "TCP"
      target_type = "ip"
    }
  }

  targets = {
    internal-alb = {
      target_group_key = "web-alb"
      target_id        = "arn:aws:elasticloadbalancing:ap-south-1:111122223333:loadbalancer/app/payments-web/0123456789abcdef"
      port             = 80
    }
    settlement-db-1 = {
      target_group_key  = "settlement-db"
      target_id         = "192.168.40.15"
      availability_zone = "all" # outside the VPC (Direct Connect)
    }
  }

  alarm_sns_topic_arn = "arn:aws:sns:ap-south-1:111122223333:network-alerts"

  tags = {
    Project    = "payments"
    Owner      = "platform@devotica.com"
    CostCenter = "PLATFORM"
    Repo       = "payments-infra"
  }
}

# Client access: one ingress rule per listener port, from the consumer security group.
resource "aws_vpc_security_group_ingress_rule" "grpc" {
  security_group_id            = module.nlb.security_group_id
  referenced_security_group_id = "sg-0a1b2c3d4e5f60799"
  ip_protocol                  = "tcp"
  from_port                    = 9090
  to_port                      = 9090
  description                  = "Payments clients to NLB gRPC (TCP 9090)"
}

resource "aws_vpc_security_group_ingress_rule" "tls" {
  security_group_id            = module.nlb.security_group_id
  referenced_security_group_id = "sg-0a1b2c3d4e5f60799"
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  description                  = "Payments clients to NLB TLS (TCP 443)"
}

resource "aws_vpc_security_group_ingress_rule" "settlement" {
  security_group_id            = module.nlb.security_group_id
  referenced_security_group_id = "sg-0a1b2c3d4e5f60788"
  ip_protocol                  = "tcp"
  from_port                    = 1521
  to_port                      = 1521
  description                  = "Settlement batch hosts to NLB (TCP 1521)"
}
