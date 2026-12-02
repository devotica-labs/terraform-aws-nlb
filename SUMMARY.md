# terraform-aws-nlb — Design Summary (v1.0.0)

This document explains what the module does, every design decision and why, what a client gets, and what still needs a live AWS run. It is written for a lead architect or technical reviewer.

---

## What the module does

It creates an internal AWS Network Load Balancer for two jobs: the mandatory NLB behind a PrivateLink endpoint service, and private TCP/TLS entry points for databases, Kafka and gRPC. It is deliberately not an Application Load Balancer — no HTTP routing, path rules or WAF.

## What the client gets

- An internal NLB with one node per private subnet (one per AZ), placement checked at plan time.
- TCP, TLS, UDP and TCP_UDP listeners; TLS terminated with a TLS 1.2+ policy and an ACM certificate.
- Target groups for instances, IPs or an internal ALB, with TCP or HTTP/HTTPS health checks and proxy protocol v2.
- Static target registration (on-premises, cross-VPC, ALB) and ARNs for dynamic registration from service stacks.
- A module-owned security group with no inbound rules, and control over whether it filters PrivateLink traffic.
- Access logging that cannot be disabled, alarms on the signals that matter, OPA policies, an offline CI fixture and a mock test suite.

---

## Design decisions

### Always internal
`internal = true` is hardcoded. There is no input that can make the NLB internet-facing, and the OPA policy denies one if it ever appears in a plan.

### Access logging always on — with an honest caveat
`access_logs.enabled = true` is hardcoded. AWS only writes NLB access logs for **TLS listeners**, and they contain only TLS requests; a TCP/UDP-only NLB writes nothing. The variable description, examples and README say so plainly, and point to VPC flow logs for TCP/UDP audit. The bucket guidance reflects how NLBs deliver logs: `delivery.logs.amazonaws.com` (not the regional ELB account used by ALBs) and SSE-S3 or a customer-managed KMS key (the `aws/s3` key is not supported).

### Deny-by-default security group, and PrivateLink
The module attaches its own security group with no inbound rules; callers add one `aws_vpc_security_group_ingress_rule` per client. The group defines no inline ingress, so those standalone rules are not fought over. NLB security groups also filter PrivateLink traffic by default, which would block every endpoint consumer behind an empty group, so `enforce_security_group_inbound_rules_on_private_link_traffic` is exposed (default `on`): set it to `off` when the endpoint service's allowed principals and acceptance govern access.

### TLS 1.2+ enforced at plan time
TLS listeners must use an `ELBSecurityPolicy-TLS13-*` policy; anything weaker fails variable validation, and the OPA policy checks the same in the plan.

### Cross-zone as a required, two-way choice
`cross_zone_load_balancing` is `off` or `on`, with cost guidance. The proposed third option (`on_with_client_ip_preservation`) was dropped: client IP preservation is a target group attribute (`preserve_client_ip`), not a cross-zone mode, and exposing it there would mislead.

### Target group names that survive replacement
Target group names are limited to 32 characters and must be unique, and changing a group's port, protocol or target type forces replacement while a listener still uses it. Names are `<name>-<key>` trimmed to 25 characters plus a 6-character hash of those immutable attributes, with `create_before_destroy`. A replacement gets a new name, is created first, the listener moves to it, and only then is the old group deleted. A plain truncated name could collide between keys and would fail on replacement.

### Plan-time guardrails
Subnets are looked up (keyed by position, so stacks that create subnets in the same plan still work) to enforce one subnet per AZ, membership of `vpc_id` and no public-IP auto-assignment. Other checks: listeners and static targets reference declared target groups; listener/target-group protocol pairs are compatible; `alb` target groups use TCP, an HTTP/HTTPS health check and no proxy protocol; stickiness is `source_ip` and not on TLS groups; health check and deregistration values are in AWS's ranges; deletion protection stays on in prod and staging.

### Alarms on real metrics
- `UnHealthyHostCount` per target group (LoadBalancer + TargetGroup dimensions).
- `TCP_Target_Reset_Count` per NLB. The requested `TargetResetCount` is not an NLB metric, and target resets are published per load balancer, not per target group.
- `PortAllocationErrorCount` per NLB instead of the requested `ActiveFlowCount > 800,000`. NLB has no fixed 1,000,000-flow limit, so that threshold would be arbitrary; port allocation errors are the real capacity failure (relevant whenever client IP preservation is off, including all PrivateLink traffic).

### Removed options that do not apply to an NLB
- `enable_waf_fail_open` — WAF cannot be associated with an NLB; the attribute is ALB-only.
- `ip_address_type = "dualstack-without-public-ipv4"` — only valid for internet-facing ALBs. The module accepts `ipv4` and `dualstack`.

### Offline-plannable
The only data source is the subnet lookup, which is deferred when subnet IDs are unknown. `examples/ci` plans a stand-in VPC and subnets with placeholder credentials, so the shared conftest job and the module policy gate run without AWS access.

---

## Verification

| Check | Result |
|---|---|
| `terraform validate` (module and all three examples) | Passed |
| `terraform test` (mock provider) | 29/29 passed: 28 unit runs (10 positive, 18 rejection) and 1 contract run |
| Offline plan of `examples/ci` | 11 resources, no AWS calls; internal, access logs on, deletion protection on, TLS 1.2+ policy, all required tags present |
| Provider schema | Confirmed `enforce_security_group_inbound_rules_on_private_link_traffic` exists and `preserve_client_ip` is a string |
| `conftest verify` (Rego tests) | Not run locally; runs in CI via `policy.yml` |

---

## What still needs a live AWS run

- Access log delivery for a TLS listener to the central bucket with its existing policy and KMS key (and confirmation that a TCP-only NLB writes none).
- PrivateLink end to end: endpoint service with this NLB, a consumer interface endpoint, both `enforce_security_group_inbound_rules_on_private_link_traffic` settings, and proxy protocol v2 headers at the target.
- Target group replacement (change a port) with a live listener, confirming `create_before_destroy` swaps without downtime.
- `alb` target type registration and HTTP health checks against an internal ALB.
- Static `ip` targets with `availability_zone = "all"` over Direct Connect.
- Alarm behaviour: unhealthy targets, induced TCP resets, and port allocation errors under load.
- `dualstack` with IPv6-enabled subnets.

---

## Open items

- **terraform-aws-privatelink-service** (the wrapper that pairs this NLB with `aws_vpc_endpoint_service`) does not exist yet.
- **LICENSE:** carries the portfolio's short Apache-2.0 header with a placeholder; replace it with the full text before publishing.
- **No integration test suite yet:** add one under `tests/integration/` so a plain `terraform test` never creates resources.

---

*Generated by Devotica automated module build — 2026-12-02*
