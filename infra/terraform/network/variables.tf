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

variable "nat_mode" {
  description = "How private subnets reach the internet: instance (fck-nat), gateway (one NAT GW per AZ), or none"
  type        = string
  default     = "instance" # fck-nat: labs; production uses one NAT gateway per AZ
  validation {
    condition     = contains(["instance", "gateway", "none"], var.nat_mode)
    error_message = "nat_mode must be instance, gateway or none."
  }
}
