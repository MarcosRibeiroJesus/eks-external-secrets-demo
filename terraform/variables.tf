variable "project" {
  description = "Prefixo usado no nome dos recursos."
  type        = string
  default     = "hello-api"
}

variable "region" {
  type    = string
  default = "us-east-1"
}

variable "vpc_cidr" {
  type    = string
  default = "10.42.0.0/16"
}

variable "kubernetes_version" {
  description = <<-EOT
    Versão do Kubernetes do EKS. Use uma versão em STANDARD_SUPPORT:
      aws eks describe-cluster-versions --region us-east-1 \
        --query "clusterVersions[].[clusterVersion,status,endOfStandardSupportDate]" --output text
    Versão em EXTENDED_SUPPORT custa US$ 0,60/h pelo cluster, em vez de US$ 0,10/h.
  EOT
  type        = string
  default     = "1.37" # suporte padrão até 30/11/2027
}

variable "node_instance_types" {
  type    = list(string)
  default = ["t3.medium"]
}

variable "app_namespace" {
  description = "Namespace do app no EKS. Precisa bater com k8s/apps/hello-api."
  type        = string
  default     = "hello-api"
}

variable "eso_service_account" {
  description = "ServiceAccount que o SecretStore usa (auth.jwt.serviceAccountRef) para assumir a role via IRSA."
  type        = string
  default     = "hello-api-secrets-reader"
}

variable "app_port" {
  description = "Porta do container Spring Boot."
  type        = number
  default     = 8080
}

variable "secret_recovery_window_days" {
  description = "0 apaga a secret na hora no destroy (bom para laboratório); 7 a 30 para produção."
  type        = number
  default     = 0
}
