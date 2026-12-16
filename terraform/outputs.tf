output "region" {
  value = var.region
}

output "cluster_name" {
  value = module.eks.cluster_name
}

output "kubeconfig_command" {
  value = "aws eks update-kubeconfig --region ${var.region} --name ${module.eks.cluster_name}"
}

output "vpc_id" {
  description = "Vai no values do aws-load-balancer-controller (k8s/argocd/platform)."
  value       = module.vpc.vpc_id
}

output "eso_role_arn" {
  description = "Anotação eks.amazonaws.com/role-arn da ServiceAccount hello-api-secrets-reader."
  value       = aws_iam_role.eso.arn
}

output "lb_controller_role_arn" {
  description = "Anotação eks.amazonaws.com/role-arn da SA do aws-load-balancer-controller."
  value       = module.lb_controller_irsa.arn
}

output "ecr_repository_url" {
  value = aws_ecr_repository.app.repository_url
}

output "target_group_name" {
  description = "Usado no TargetGroupBinding."
  value       = aws_lb_target_group.app.name
}

output "secret_names" {
  value = [
    aws_secretsmanager_secret.db_credentials.name,
    aws_secretsmanager_secret.api_key.name,
  ]
}

output "hello_url" {
  description = "Teste: curl <hello_url>"
  value       = "${aws_apigatewayv2_api.this.api_endpoint}/hello"
}
