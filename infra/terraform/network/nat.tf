# The way out for the private subnets: one NAT gateway for the whole VPC, in regional mode.
# It isn't placed in a subnet. AWS spreads it over the AZs that have workloads and gives it its own route table,
# with the route to the internet gateway already in it. So this VPC needs no public subnets at all.
# Billed per AZ it is active in.
resource "aws_nat_gateway" "this" {
  vpc_id            = aws_vpc.this.id
  availability_mode = "regional"
  tags              = { Name = "ul-${var.env}-nat" }

  depends_on = [aws_internet_gateway.this] # its traffic leaves through the IGW, but nothing here refers to it
}

resource "aws_route" "private_default" {
  for_each               = aws_route_table.private
  route_table_id         = each.value.id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.this.id
}
