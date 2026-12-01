# Long-lived storage for prod telemetry: one S3 bucket + one IAM role per store (Loki logs, Tempo traces).
# Lives OUTSIDE the eks layer on purpose: data must survive `make down`, so this layer is applied once
# (make tf-plan-monitoring / tf-apply-monitoring) and is not part of make up/down.
# The Pod Identity association (role <-> ServiceAccount) needs a live cluster, so it lives in eks/observability.tf.

data "aws_caller_identity" "me" {}

locals {
  name = "ul-prod"
  # store => days S3 keeps an object. Always 1 day LONGER than the app's own retention
  # (Loki compactor retention_period, Tempo compactor block_retention): the app deletes first and keeps its
  # index consistent; the lifecycle rule is only the safety net for anything the app missed.
  stores = {
    loki  = 31 # Loki retention_period: 720h (30d)
    tempo = 8  # Tempo block_retention: 168h (7d); traces are the biggest signal, keep them short
  }
}

# 1. Buckets: Loki chunks + TSDB index, Tempo trace blocks
resource "aws_s3_bucket" "this" {
  for_each = local.stores

  # Bucket names are global; the account ID makes it unique without committing it anywhere.
  bucket = "${local.name}-${each.key}-${data.aws_caller_identity.me.account_id}"
  # Telemetry, not state: `terraform destroy` may empty it. (The tfstate bucket uses prevent_destroy instead.)
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "this" {
  for_each = aws_s3_bucket.this

  bucket                  = each.value.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# SSE-S3 is the S3 default since 2023; written out so the intent is visible in review.
# trivy:ignore:AWS-0132:exp:2027-01-31 -- SSE-S3 (AES256) is enough for lab telemetry; a customer KMS key costs $1/month per key
resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  for_each = aws_s3_bucket.this

  bucket = each.value.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "this" {
  for_each = aws_s3_bucket.this

  bucket = each.value.id
  rule {
    id     = "expire-old-objects"
    status = "Enabled"
    filter {} # whole bucket
    expiration {
      days = local.stores[each.key]
    }
  }
}

# 2. Trust policy: only the EKS Pod Identity agent may assume these roles.
# No cluster here: WHICH cluster and ServiceAccount get the role is decided by the association in the eks layer.
data "aws_iam_policy_document" "assume" {
  statement {
    actions = ["sts:AssumeRole", "sts:TagSession"] # who can take up the role, in theis case we say "pods.eks.amazon.com" so EKS pods can.
    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }
  }
}

# 3. The roles
resource "aws_iam_role" "this" {
  for_each = local.stores

  name               = "${local.name}-${each.key}"
  assume_role_policy = data.aws_iam_policy_document.assume.json
}

# 4. S3 permissions: each role reaches ONLY its own bucket.
# Two statements because the actions apply to different resources: ListBucket to the bucket,
# object actions to the objects in it. One mixed statement works, but IAM silently ignores the wrong pairs.
data "aws_iam_policy_document" "s3" {
  for_each = aws_s3_bucket.this

  statement {
    sid       = "ListBucket"
    actions   = ["s3:ListBucket"]
    resources = [each.value.arn]
  }
  statement {
    sid       = "ReadWriteObjects"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${each.value.arn}/*"]
  }
}

resource "aws_iam_role_policy" "s3" {
  for_each = aws_iam_role.this

  name   = "${each.key}-s3-access"
  role   = each.value.id
  policy = data.aws_iam_policy_document.s3[each.key].json
}

# !!! 5. The Pod Identity association is NOT here: it needs a live cluster -> eks/observability.tf FOR LIFECYCLE OF MAKE DOWN
