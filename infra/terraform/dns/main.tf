# The public aws.uberlite.xyz zone. Cloudflare (uberlite.xyz) delegates to its name servers with NS records,
# so recreating it would change them and break the delegation: hence prevent_destroy.
# Only Let's Encrypt's TXT records live here. The internal names are in the private zone with the same name (network/dns.tf).
resource "aws_route53_zone" "public" {
  name    = "aws.uberlite.xyz"
  comment = "uber-lite: public side of the internal names (Let's Encrypt DNS-01)"

  lifecycle { prevent_destroy = true }
}

# The old zone, from before the move to uberlite.xyz: created by hand in 03.2, imported in 05.5. The code on main still uses it.
# Remove it after S18, when the new domain has been proven on a real cluster.
resource "aws_route53_zone" "aws" {
  name    = "aws.shus.world"
  comment = "test domain for dev ops prep"

  lifecycle { prevent_destroy = true }
}

output "zone_id" { value = aws_route53_zone.public.zone_id }
output "name_servers" { value = aws_route53_zone.public.name_servers } # these four go into Cloudflare as NS records for "aws"
