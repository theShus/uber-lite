# VALUE: qa.tfvars or prod.tfvars (in Git), picked by make up ENV=...
variable "env" {
  description = "qa or prod string, descibing which env we are using"
  type        = string
  validation {
    condition     = contains(["qa", "prod"], var.env)
    error_message = "env var must be qa or prod"
  }
}

variable "region" {
  type    = string
  default = "eu-central-1"
}

# VALUE: eks/terraform.tfvars on the hub (gitignored), written by tools/aws/write-eks-tfvars.sh on every make up
variable "state_bucket" { # we set this directly in the input se we dont keep the bucket in the code
  description = "name / ARN of the s3 bucket that hold network state, so we know from what bucket to pull the output data for priv subnets"
  type        = string
}

variable "kubernetes_version" {
  description = "k8s version for the EKS input var"
  type        = string
  default     = "1.36"
}

# VALUE: the same file and script: today's home IP
variable "public_access_cidrs" {
  description = "who may reach public api endpoints: my home IP as a /32"
  type        = list(string)
}

# VALUE: qa.tfvars / prod.tfvars win over these defaults (node_capacity_type and node_count too)
variable "node_instance_types" {
  type    = list(string)
  default = ["t4g.medium"]
}

variable "node_capacity_type" {
  description = "ON_DEMAND or SPOT"
  type        = string
  default     = "ON_DEMAND"
}

# my user ARN will go here through tfvars so i can manage the cluster
# VALUE: the same file and script: whoever is logged in to AWS
variable "cluster_admins" {
  description = "name => IAM principal ARN; each gets cluster-admin through an access entry"
  type        = map(string)
}

# this is so we can have a diff number of Nodes for QA(2) and prod (3)
variable "node_count" {
  description = "Nodes in the system node group. prod: 3, one per AZ, so each Kafka broker has a node in its volume's AZ (20.5)."
  type        = number
  default     = 2
  validation {
    condition     = var.node_count >= 2
    error_message = "node_count must be at least 2."
  }
}
