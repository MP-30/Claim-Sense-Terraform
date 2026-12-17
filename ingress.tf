locals {
  portal_cidr = var.public_portal ? "0.0.0.0/0" : var.allowed_cidr
}

resource "aws_security_group" "portal" {
  name_prefix = "${var.app_name}-https-"
  vpc_id      = local.vpc_id
  dynamic "ingress" {
    for_each = local.portal_cidr == null ? [] : [local.portal_cidr]
    content {
      protocol    = "tcp"
      from_port   = 443
      to_port     = 443
      cidr_blocks = [ingress.value]
    }
  }
}

resource "aws_vpc_security_group_egress_rule" "portal" {
  security_group_id            = aws_security_group.portal.id
  referenced_security_group_id = aws_security_group.app.id
  from_port                    = 8501
  to_port                      = 8501
  ip_protocol                  = "tcp"
}

resource "aws_lb" "portal" {
  load_balancer_type = "application"
  security_groups    = [aws_security_group.portal.id]
  subnets            = local.public_subnet_ids
  idle_timeout       = 360
}

resource "aws_lb_target_group" "portal" {
  vpc_id      = local.vpc_id
  protocol    = "HTTP"
  port        = 8501
  target_type = "ip"
  health_check {
    path = "/_stcore/health"
  }
}

resource "aws_lb_listener" "portal" {
  load_balancer_arn = aws_lb.portal.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.certificate_arn

  lifecycle {
    precondition {
      condition     = alltrue([for value in [var.certificate_arn, var.portal_hostname, local.portal_cidr] : value != null && value != ""])
      error_message = "Supply an issued ACM certificate and portal hostname, then choose public_portal or an allowed IPv4 CIDR before creating the HTTPS listener."
    }
  }
  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.portal.arn
  }
}

resource "aws_route53_record" "portal" {
  count   = var.hosted_zone_id == null ? 0 : 1
  zone_id = var.hosted_zone_id
  name    = var.portal_hostname
  type    = "A"
  alias {
    name                   = aws_lb.portal.dns_name
    zone_id                = aws_lb.portal.zone_id
    evaluate_target_health = true
  }
}

moved {
  from = aws_route53_record.portal
  to   = aws_route53_record.portal[0]
}

output "portal_url" {
  value = var.portal_hostname == null ? null : "https://${trimsuffix(var.portal_hostname, ".")}"
}

output "portal_dns_target" {
  description = "ALB hostname for the portal CNAME when DNS is managed externally."
  value       = aws_lb.portal.dns_name
}
