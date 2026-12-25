# The internal zone: the same name as the public one (infra/terraform/dns), so the answer depends on where you ask from.
#   inside the VPC    this zone answers: api.aws.uberlite.xyz -> the internal NLB (ExternalDNS writes the records)
#   on the internet   the public zone answers, and it only holds Let's Encrypt's TXT records
resource "aws_route53_zone" "internal" {
  name          = var.internal_domain
  comment       = "internal names, answered only inside the VPC"
  force_destroy = true # ExternalDNS's records go away with the session

  vpc { vpc_id = aws_vpc.this.id } # this block is what makes the zone private
}
