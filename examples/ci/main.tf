# Devotica terraform-aws-nlb — CI Example
# All security-sensitive settings are enforced by the module and cannot be changed.
# Review each variable description before changing values for your environment.
#
# Offline plan fixture for the shared conftest job and policy.yml. NOT a deployment
# example. Placeholder credentials, and a stand-in VPC and subnets planned here, so
# the module's subnet lookups are deferred and `terraform plan` makes no AWS calls.

provider "aws" {
  region                      = "ap-south-1"
  access_key                  = "not-a-real-aws-key"
  secret_key                  = "not-a-real-aws-secret"
  skip_credentials_validation = true
  skip_metadata_api_check     = true
  skip_requesting_account_id  = true
}

locals {
  azs = ["ap-south-1a", "ap-south-1b", "ap-south-1c"]

  # The tags the central policy pack requires (terraform-policies v1,
  # 01_mandatory_tags.rego) on the stand-in VPC and subnets.
  fixture_tags = {
    Environment = "prod"
    Project     = "network-foundation"
    Owner       = "platform@example.com"
    CostCenter  = "PLATFORM"
    ManagedBy   = "terraform"
    Repo        = "https://github.com/devotica-labs/terraform-aws-nlb"
  }
}

resource "aws_vpc" "this" {
  cidr_block = "10.0.0.0/16"
  tags       = merge(local.fixture_tags, { Name = "ci-nlb-vpc" })
}

resource "aws_subnet" "private" {
  for_each          = toset(local.azs)
  vpc_id            = aws_vpc.this.id
  availability_zone = each.value
  cidr_block        = cidrsubnet("10.0.0.0/16", 8, index(local.azs, each.value))
  tags              = merge(local.fixture_tags, { Name = "ci-nlb-${each.value}" })
}

module "nlb" {
  source = "../.."

  name        = "ci-nlb"
  environment = "prod"
  vpc_id      = aws_vpc.this.id
  subnet_ids  = [for az in local.azs : aws_subnet.private[az].id]

  cross_zone_load_balancing = "off"
  access_logs_bucket        = "example-network-archive"

  listeners = {
    tls-443 = {
      port             = 443
      protocol         = "TLS"
      certificate_arn  = "arn:aws:acm:ap-south-1:111122223333:certificate/11111111-1111-1111-1111-111111111111"
      target_group_key = "app"
    }
  }

  target_groups = {
    app = { port = 8443, protocol = "TCP", target_type = "ip" }
  }

  alarm_sns_topic_arn = "arn:aws:sns:ap-south-1:111122223333:example-network-alerts"

  tags = {
    Project    = "network-foundation"
    Owner      = "platform@devotica.com"
    CostCenter = "PLATFORM"
    Repo       = "https://github.com/devotica-labs/terraform-aws-nlb"
  }
}
