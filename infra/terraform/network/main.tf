locals {
  # One entry per tier: how many bits to add to the /16, and which block number the first AZ gets.
  tiers = {
    private = { newbits = 3, first = 1 } # /19s: 10.0.32.0, 10.0.64.0
    # AZ 1 (netnum = 1): 10.0.32.0/19 → 10.0.32.0 – 10.0.63.255
    # AZ 2 (netnum = 2): 10.0.64.0/19 → 10.0.64.0 – 10.0.95.255
    # AZ 3 (netnum = 3): 10.0.96.0/19 → 10.0.96.0 – 10.0.127.255
    data = { newbits = 8, first = 200 } # /24s: 10.0.200.0, 10.0.201.0, 10.0.202.0 (services allow 10.0.200.0/22)
  }

  # Flatten tiers × AZs into one map: "private-a" => { tier, az, cidr }
  subnets = merge([
    for tier, t in local.tiers : {
      for i, az in var.azs :
      "${tier}-${substr(az, -1, 1)}" => {
        tier = tier
        az   = az
        cidr = cidrsubnet(var.vpc_cidr, t.newbits, t.first + i)
      }
    }
  ]...)
}

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true # <-- this turns on the AWS VPC DNS resolver, our corde dns contacts this one for internet hostnames, it sits in the 2nd ip of ENI
  enable_dns_hostnames = true # <-- this turns on hosnames for our Nodes
  tags                 = { Name = "ul-${var.env}" }
}

resource "aws_subnet" "this" {
  for_each = local.subnets

  vpc_id            = aws_vpc.this.id
  cidr_block        = each.value.cidr
  availability_zone = each.value.az

  tags = merge(
    { Name = "ul-${var.env}-${each.key}", tier = each.value.tier },
    # Tags the AWS Load Balancer Controller uses to find subnets (topic 16):
    # internal-elb: the AWS Load Balancer Controller puts internal load balancers here. No subnet has the elb tag: nothing is public.
    # Karpenter's EC2NodeClass finds the nodes' subnets by this tag, one VPC serves QA and prod, so not a cluster name
    each.value.tier == "private" ? { "kubernetes.io/role/internal-elb" = "1", "karpenter.sh/discovery" = "uber-lite" } : {}
  )
}

# Only the NAT gateway uses it. No subnet has a route to it, so nothing in the VPC can be reached from outside.
resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "ul-${var.env}-igw" }
}
