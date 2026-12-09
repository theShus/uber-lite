# this module creates roles that karpenter will use to make our nodes
# we just give the names here

module "karpenter" {
  source  = "terraform-aws-modules/eks/aws//modules/karpenter"
  version = "21.29.0" # the same as the eks module

  cluster_name = module.eks.cluster_name

  # The controller: trusted by pods.eks.amazonaws.com, associated with kube-system/karpenter (the defaults)
  iam_role_name              = "${local.name}-karpenter"
  iam_role_use_name_prefix   = false
  iam_policy_name            = "${local.name}-karpenter"
  iam_policy_use_name_prefix = false

  # The nodes: an access entry of type EC2_LINUX lets them join; Karpenter makes the instance profile
  node_iam_role_name            = "${local.name}-karpenter-node"
  node_iam_role_use_name_prefix = false

  # this queue is how AWS tells our kerpenter that some node will be stopped or shut down.
  queue_name       = "${local.name}-karpenter"
  rule_name_prefix = "${local.name}-"
}
