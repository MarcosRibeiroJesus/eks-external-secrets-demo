# IPs fixos para acessar o Argo CD sem domínio.
#
# Um NLB internet-facing tem um IP por subnet pública (uma por AZ). Com Elastic IPs,
# esses IPs não mudam, nem se o Service for recriado.
# O NLB é criado pelo AWS Load Balancer Controller a partir do Service
# k8s/argocd/platform/argocd-server-public.yaml, que referencia estes EIPs.

resource "aws_eip" "argocd" {
  count  = length(module.vpc.public_subnets)
  domain = "vpc"

  tags = {
    Name = "${var.project}-argocd-${count.index}"
  }
}

output "argocd_eip_allocation_ids" {
  description = "Vai na anotação service.beta.kubernetes.io/aws-load-balancer-eip-allocations."
  value       = join(",", aws_eip.argocd[*].allocation_id)
}

output "argocd_urls" {
  description = "Acesso ao Argo CD (certificado autoassinado)."
  value       = [for ip in aws_eip.argocd[*].public_ip : "https://${ip}"]
}
