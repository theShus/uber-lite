# Terraform layers

One folder = one state = one lifecycle. Layers are split by **how long their resources live**, not by topic:
what is created and destroyed together shares a state.

## The layers

| Layer | State key | Lifecycle | Applied with | Holds |
|---|---|---|---|---|
| `bootstrap` | `bootstrap/` | once, forever (`prevent_destroy`) | by hand | the state bucket itself |
| `dns` | `dns/` | once, forever (`prevent_destroy`) | `make tf-apply-dns` | the public `aws.uberlite.xyz` zone Cloudflare delegates to (and the old `aws.shus.world`, until S18 has passed) |
| `ci` | `ci/` | once | `make tf-apply-ci` | GitHub OIDC provider, the image push role, ECR repositories |
| `guard` | `guard/` | once | `make tf-apply-guard` | nightly (23:00) Lambda that reports what is still running, SNS e-mail |
| `tunnel` | `tunnel/` | once (costs nothing) | `terraform apply` in the folder | Cloudflare tunnels, DNS records, Access apps |
| `monitoring` | `monitoring/` | once; **outlives the cluster** | `make tf-apply-monitoring` | S3 buckets + IAM roles for Loki and Tempo (prod) |
| `network` | `network/` | every session | `make up` / `make down` | VPC, subnets, NAT gateway, private DNS zone, S3 gateway endpoint |
| `data` | `data/<env>/` | every session | `make up` / `make down` | RDS, the services' secrets |
| `eks` | `eks/<env>/` | every session | `make up` / `make down` | the cluster, node group, Pod Identity roles and associations |
| `argocd` | `argocd/` | every session (prod) | `make up` / `make down` | Argo CD + the root apps: the Terraform → GitOps bridge |

`make tf-plan-<layer>` / `make tf-apply-<layer>` work for every single-state layer. `eks` and `data` have one state
per environment: only `make up/down ENV=…` (or `eks-up`, `data-up`) handle them.

## Who reads whom (terraform_remote_state)

| Reader | Reads | For |
|---|---|---|
| `data` | `network` | subnets |
| `eks` | `network`, `dns`, `monitoring` (prod) | subnets; the zone for cert-manager/external-dns; role ARNs for the Loki/Tempo associations |
| `argocd` | `network`, `dns`, `ci`, `data`, `monitoring` | VPC ID, public zone ID, image registry, RDS secret ARN, Loki bucket name → root values `cluster.*` |

A reader fails if the state it reads doesn't exist. So the once-layers must be applied before the first `make up`.

## Rebuild from zero (new account, or after deleting everything)

1. `bootstrap` (local state first, then migrated to the bucket it creates)
2. `dns`, `ci`, `guard`, `tunnel`, `monitoring`: any order, each `make tf-plan-<layer>`, read the plan, `make tf-apply-<layer>`
3. `make up ENV=prod`, then `make up ENV=qa` when a lab needs QA

`make up ENV=prod` refuses to start without the monitoring state (safety check 3 in the Makefile).

## Every session

- `make up ENV=prod` / `make down ENV=prod`. The once-layers are not touched.
- `make down` destroys the Pod Identity associations with the cluster; the Loki/Tempo buckets and roles stay.
  Logs and traces from earlier sessions are still in S3 (S3 lifecycle: 31 days for Loki, 8 for Tempo).
- Every plan inside `make up` goes through `tools/aws/tf-apply-safe.sh`: it refuses any delete or replace.
  A plan run by hand on `eks` needs `-var-file=<env>.tfvars`, or the node group falls back to the defaults and is replaced.
