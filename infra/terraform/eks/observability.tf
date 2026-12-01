# Pod Identity associations for the telemetry stores. The buckets and roles live in the monitoring layer
# (they outlive the cluster); the association needs a live cluster, so it is created and destroyed with it.
# prod only: QA runs no Loki/Tempo. Requires `make tf-apply-monitoring` once before `make up ENV=prod`.

data "terraform_remote_state" "monitoring" {
  count   = var.env == "prod" ? 1 : 0
  backend = "s3"
  config  = { bucket = var.state_bucket, key = "monitoring/terraform.tfstate", region = var.region }
}

locals {
  # store => namespace/ServiceAccount the chart creates (names fixed in the Loki and Tempo values)
  telemetry_service_accounts = var.env == "prod" ? { loki = "loki", tempo = "tempo" } : {}
}

resource "aws_eks_pod_identity_association" "telemetry" {
  for_each = local.telemetry_service_accounts

  cluster_name    = module.eks.cluster_name
  namespace       = "monitoring"
  service_account = each.value
  role_arn        = data.terraform_remote_state.monitoring[0].outputs.role_arns[each.key]
}
