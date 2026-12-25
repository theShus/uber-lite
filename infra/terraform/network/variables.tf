variable "region" {
  type    = string
  default = "eu-central-1"
}

variable "env" {
  type    = string
  default = "lab"
}

variable "vpc_cidr" {
  type    = string
  default = "10.0.0.0/16"
}

variable "azs" {
  type    = list(string)
  default = ["eu-central-1a", "eu-central-1b", "eu-central-1c"] # 3 zones for the HA
}

variable "internal_domain" {
  description = "Name of the private zone: the same as the public zone, on purpose (split-horizon)"
  type        = string
  default     = "aws.uberlite.xyz"
}
