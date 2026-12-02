# NLB subnets: used to enforce one subnet per AZ, VPC membership and private-only
# placement at plan time.
#
# Keyed by list position, not subnet ID: IDs are unknown at plan time when the
# subnets are created in the same stack, and for_each keys must be known. When the
# IDs are unknown the read is deferred to apply, so offline plans still work.
data "aws_subnet" "this" {
  for_each = { for i, id in var.subnet_ids : tostring(i) => id }
  id       = each.value
}
