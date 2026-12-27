# Kyverno reads the services' signatures from ECR before a pod may start (gitops/platform/kyverno).
# Read only, and only our repositories. prod only: QA and dev don't run Kyverno.

data "aws_iam_policy_document" "kyverno_ecr" {
  statement {
    sid       = "Login"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"] # this action can't be limited to a repository
  }
  statement {
    sid = "ReadImagesAndSignatures"
    actions = [
      "ecr:BatchGetImage", # also covers listing an image's signatures
      "ecr:GetDownloadUrlForLayer",
      "ecr:BatchCheckLayerAvailability",
    ]
    resources = ["arn:aws:ecr:${local.arn_prefix}:repository/uber-lite/*"]
  }
}

module "kyverno_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "2.9.0"
  count   = var.env == "prod" ? 1 : 0

  name                    = "${local.name}-kyverno"
  use_name_prefix         = false
  policy_name_prefix      = "${local.name}-"
  attach_custom_policy    = true
  source_policy_documents = [data.aws_iam_policy_document.kyverno_ecr.json]

  # Two ServiceAccounts: the admission controller checks new pods, the reports controller the ones that already run
  associations = {
    for sa in ["kyverno-admission-controller", "kyverno-reports-controller"] : sa => {
      cluster_name    = module.eks.cluster_name
      namespace       = "kyverno"
      service_account = sa
    }
  }
}
