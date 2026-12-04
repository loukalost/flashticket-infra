# Réseau FlashTicket du jour 1 : 3 segments (public, applicatif, données) x 2 zones.
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = true
  tags                 = { Name = var.prefix }
}

# 10.0.1-2.x public, 10.0.11-12.x applicatif, 10.0.21-22.x données
resource "aws_subnet" "public" {
  count             = length(var.zones)
  vpc_id            = aws_vpc.main.id
  availability_zone = var.zones[count.index]
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, count.index + 1)
  tags              = { Name = "public-${count.index}", segment = "public" }
}

resource "aws_subnet" "app" {
  count             = length(var.zones)
  vpc_id            = aws_vpc.main.id
  availability_zone = var.zones[count.index]
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, count.index + 11)
  tags              = { Name = "app-${count.index}", segment = "app" }
}

resource "aws_subnet" "data" {
  count             = length(var.zones)
  vpc_id            = aws_vpc.main.id
  availability_zone = var.zones[count.index]
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, count.index + 21)
  tags              = { Name = "data-${count.index}", segment = "data" }
}

# Descriptions sans apostrophe ni accent : AWS les refuse
resource "aws_security_group" "public" {
  name_prefix = "ft-public-"
  vpc_id      = aws_vpc.main.id
  description = "Entree Internet en HTTPS uniquement"
}

resource "aws_security_group" "app" {
  name_prefix = "ft-app-"
  vpc_id      = aws_vpc.main.id
  description = "Applicatif : accepte uniquement le segment public"
}

resource "aws_security_group" "data" {
  name_prefix = "ft-data-"
  vpc_id      = aws_vpc.main.id
  description = "Donnees : accepte uniquement le segment applicatif"
}

resource "aws_vpc_security_group_ingress_rule" "public_https" {
  security_group_id = aws_security_group.public.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_ingress_rule" "app_from_public" {
  security_group_id            = aws_security_group.app.id
  referenced_security_group_id = aws_security_group.public.id
  ip_protocol                  = "tcp"
  from_port                    = var.app_port
  to_port                      = var.app_port
  lifecycle {
    # LocalStack renvoie « compte/sg-… » au lieu de « sg-… » : fausse dérive permanente
    ignore_changes = [referenced_security_group_id]
  }
}

resource "aws_vpc_security_group_ingress_rule" "data_from_app" {
  security_group_id            = aws_security_group.data.id
  referenced_security_group_id = aws_security_group.app.id
  ip_protocol                  = "tcp"
  from_port                    = var.data_port
  to_port                      = var.data_port
  lifecycle {
    # LocalStack renvoie « compte/sg-… » au lieu de « sg-… » : fausse dérive permanente
    ignore_changes = [referenced_security_group_id]
  }
}
