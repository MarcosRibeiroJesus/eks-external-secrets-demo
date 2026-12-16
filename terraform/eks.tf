module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 21.0"

  name               = var.project
  kubernetes_version = var.kubernetes_version

  # Endpoint público para conseguir rodar kubectl/argocd da sua máquina.
  endpoint_public_access = true

  # Quem roda o terraform vira cluster-admin (Access Entry).
  enable_cluster_creator_admin_permissions = true

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets

  addons = {
    coredns    = {}
    kube-proxy = {}
    vpc-cni = {
      before_compute = true
    }
    eks-pod-identity-agent = {
      before_compute = true
    }
  }

  eks_managed_node_groups = {
    default = {
      ami_type       = "AL2023_x86_64_STANDARD"
      instance_types = var.node_instance_types
      min_size       = 2
      max_size       = 4
      desired_size   = 2
    }
  }
}

# O NLB (target type "ip") manda tráfego direto para o IP do pod.
# O pod usa o security group do node, então liberamos a porta do app vinda do NLB.
resource "aws_vpc_security_group_ingress_rule" "nodes_from_nlb" {
  security_group_id            = module.eks.node_security_group_id
  referenced_security_group_id = aws_security_group.nlb.id
  from_port                    = var.app_port
  to_port                      = var.app_port
  ip_protocol                  = "tcp"
  description                  = "NLB do API Gateway para os pods hello-api"
}
