# ---------------------------------------------------------------------------
# Caminho da requisição:
#
# cliente -> API Gateway HTTP API (público, sem autenticação)
#         -> VPC Link -> NLB interno :80
#         -> Target Group (tipo ip, porta 8080)
#         -> IPs dos pods hello-api
#
# O Terraform cria o NLB e o Target Group, que ficam com nomes fixos.
# No Kubernetes, um TargetGroupBinding (YAML) liga o Service ao Target Group
# pelo nome. Assim o Terraform não depende de um LB criado pelo cluster.
# ---------------------------------------------------------------------------

resource "aws_security_group" "vpc_link" {
  name        = "${var.project}-apigw-vpclink"
  description = "ENIs do VPC Link do API Gateway"
  vpc_id      = module.vpc.vpc_id
}

resource "aws_vpc_security_group_egress_rule" "vpc_link_to_nlb" {
  security_group_id            = aws_security_group.vpc_link.id
  referenced_security_group_id = aws_security_group.nlb.id
  from_port                    = 80
  to_port                      = 80
  ip_protocol                  = "tcp"
}

resource "aws_security_group" "nlb" {
  name        = "${var.project}-nlb"
  description = "NLB interno na frente dos pods"
  vpc_id      = module.vpc.vpc_id
}

resource "aws_vpc_security_group_ingress_rule" "nlb_from_vpc_link" {
  security_group_id            = aws_security_group.nlb.id
  referenced_security_group_id = aws_security_group.vpc_link.id
  from_port                    = 80
  to_port                      = 80
  ip_protocol                  = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "nlb_to_pods" {
  security_group_id            = aws_security_group.nlb.id
  referenced_security_group_id = module.eks.node_security_group_id
  from_port                    = var.app_port
  to_port                      = var.app_port
  ip_protocol                  = "tcp"
}

resource "aws_lb" "app" {
  name               = "${var.project}-nlb"
  internal           = true
  load_balancer_type = "network"
  subnets            = module.vpc.private_subnets
  security_groups    = [aws_security_group.nlb.id]
}

resource "aws_lb_target_group" "app" {
  name        = "${var.project}-tg" # referenciado por nome no TargetGroupBinding
  port        = var.app_port
  protocol    = "TCP"
  target_type = "ip"
  vpc_id      = module.vpc.vpc_id

  deregistration_delay = 15

  health_check {
    protocol            = "HTTP"
    path                = "/actuator/health/readiness"
    port                = "traffic-port"
    healthy_threshold   = 2
    unhealthy_threshold = 2
    interval            = 10
  }
}

resource "aws_lb_listener" "app" {
  load_balancer_arn = aws_lb.app.arn
  port              = 80
  protocol          = "TCP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

resource "aws_apigatewayv2_vpc_link" "this" {
  name               = var.project
  subnet_ids         = module.vpc.private_subnets
  security_group_ids = [aws_security_group.vpc_link.id]
}

resource "aws_apigatewayv2_api" "this" {
  name          = var.project
  protocol_type = "HTTP"
  description   = "Entrada pública (sem autenticação) para o hello-api no EKS"
}

resource "aws_apigatewayv2_integration" "nlb" {
  api_id             = aws_apigatewayv2_api.this.id
  integration_type   = "HTTP_PROXY"
  integration_method = "ANY"
  integration_uri    = aws_lb_listener.app.arn
  connection_type    = "VPC_LINK"
  connection_id      = aws_apigatewayv2_vpc_link.this.id
}

resource "aws_apigatewayv2_route" "hello" {
  api_id             = aws_apigatewayv2_api.this.id
  route_key          = "GET /hello"
  target             = "integrations/${aws_apigatewayv2_integration.nlb.id}"
  authorization_type = "NONE"
}

resource "aws_cloudwatch_log_group" "apigw" {
  name              = "/aws/apigateway/${var.project}"
  retention_in_days = 7
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.this.id
  name        = "$default"
  auto_deploy = true

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.apigw.arn
    format = jsonencode({
      requestId         = "$context.requestId"
      routeKey          = "$context.routeKey"
      status            = "$context.status"
      integrationStatus = "$context.integrationStatus"
      integrationError  = "$context.integrationErrorMessage"
      responseLatency   = "$context.responseLatency"
    })
  }
}
