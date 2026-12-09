output "cluster_name" { value = module.eks.cluster_name }
output "cluster_version" { value = module.eks.cluster_version }
output "cluster_endpoint" { value = module.eks.cluster_endpoint }
output "node_security_group_id" { value = module.eks.node_security_group_id }
output "cluster_primary_security_group_id" { value = module.eks.cluster_primary_security_group_id }

output "kubeconfig_command" {
  value = "aws eks update-kubeconfig --name ${module.eks.cluster_name} --region ${var.region} --alias ${var.env}"
}


output "karpenter" {
  description = "The names the root chart derives from cluster.name (22.4), for checking"
  value = {
    queue_name     = module.karpenter.queue_name
    node_role_name = module.karpenter.node_iam_role_name
    controller_arn = module.karpenter.iam_role_arn
  }
}
