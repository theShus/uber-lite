# Read by other layers through terraform_remote_state:
#   eks    -> role_arns  (Pod Identity associations)
#   argocd -> buckets    (GitOps bridge: root values cluster.logsBucket / cluster.tracesBucket -> chart values)
output "buckets" {
  description = "store => bucket name"
  value       = { for k, b in aws_s3_bucket.this : k => b.id }
}

output "role_arns" {
  description = "store => IAM role ARN"
  value       = { for k, r in aws_iam_role.this : k => r.arn }
}
