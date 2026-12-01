terraform {
  required_version = ">= 1.11"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.59" }
  }
  backend "s3" {
    key          = "monitoring/terraform.tfstate" # one state: only prod runs Loki/Tempo. NEVER another layer's key.
    use_lockfile = true
  }
}

provider "aws" {
  region = var.region
  default_tags {
    # no ttl = session: this layer outlives the cluster on purpose
    tags = { project = "uber-lite", layer = "monitoring", env = "prod", owner = "luka", managed-by = "terraform" }
  }
}
