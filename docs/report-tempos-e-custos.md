# Relatório de tempos e custos da POC

Ciclo completo em 15/12/2026, uma conta AWS de laboratório, `us-east-1`. Horários em BRT (UTC-3).
Fontes: logs do Terraform (`Creation/Destruction complete after …`), CloudTrail (horário exato de cada
chamada de API), GitHub Actions e medições feitas durante a POC.

## 1. Resumo

| Item | Valor |
|---|---|
| Recursos AWS criados pelo Terraform | 89 (mais 1 NLB e 2 SGs criados pelo LB Controller, de dentro do cluster) |
| Primeira secret criada | 17:32:53 |
| Primeiro `GET /hello` com HTTP 200 pelo API Gateway | 18:17:29, **38 min** depois do início do apply principal (17:39:08) |
| Destroy completo | 20:24:32 → 20:39:29, **~15 min** |
| Tempo de vida do cluster EKS | 17:39:44 → 20:34:12, **2h54m** |
| Custo estimado total | **~US$ 0,90 a 1,10** (detalhe na seção 4) |
| Sobrou na conta | Só a chave KMS do EKS em `PendingDeletion` até 14/01/2027, que **não é cobrada** |

## 2. Linha do tempo

| Horário | Duração | Etapa | Observação |
|---|---|---|---|
| 17:32:53 | ~1 s | `terraform apply -target` das 2 secrets | `CreateSecret` + `PutSecretValue` no CloudTrail |
| 17:39:08 → 17:47:01 | 7m53s | Apply principal (rede, API Gateway, NLB, ECR, IAM, KMS, início do EKS) | Caiu por **falha de DNS local** esperando o EKS. O cluster continuou sendo criado na AWS. |
| 17:39:44 → ~17:58 | **~18 min** | Criação do cluster EKS (`CreateCluster` → `ACTIVE`) | A etapa mais lenta da criação. O apply 1 marcou o cluster como *tainted*; foi resolvido com `terraform untaint`. |
| 17:49:58 | — | Push manual da imagem `0.1.0` no ECR | |
| 17:51:51 | 13 s | CI disparado pelo 1º push: **falhou** | O secret `AWS_CI_ROLE_ARN` ainda não existia |
| 17:58:21 → 18:01:23 | 3m02s | Apply 2: add-ons, OIDC, IRSA, node group | Node group pronto em 1m49s (instâncias às 17:59:47) |
| ~18:02 → 18:17 | ~15 min | Bootstrap do Argo CD + sync da plataforma | Inclui o erro `x509` do webhook do LB Controller e a correção com cert-manager |
| 18:17:29 | — | **Primeiro HTTP 200** pelo API Gateway | |
| ~18:20 | ~1 min | metrics-server instalado; HPA passa a ler CPU | |
| 18:19:03 | 8 s | Rotação da `api-key`: AWS → Secret do Kubernetes (ESO) | Pod só viu o valor novo após `rollout restart` |
| 18:50:39 | ~1 s | Role do GitHub Actions + provider OIDC | |
| 18:51:07 | 1m19s | CI, 1ª execução: **falhou** | Trust policy esperava o `sub` antigo; o repo usa subject imutável |
| 18:53:32 → 18:55:37 | **2m05s** | CI, 2ª execução: sucesso | Build + testes + push: 1m49s. Commit da tag: 2s. |
| 18:55:37 → ~19:01 | **346 s** | Commit da tag → nova versão no ar | Polling de ~3 min do Argo CD (sem webhook) |
| 19:03:30 → 19:07 | **187 s** | Elastic IPs + NLB público do Argo CD → primeiro `200` | +61 s para ligar o cross-zone e o 2º IP responder |
| 19:24 → 20:24 | ~60 min | Laboratório de OutOfSync (5 cenários) | Cada cenário: commit → efeito em 30 s a 2 min |
| 20:24:32 | ~50 s | NLB do Argo CD removido (Service apagado, LB Controller limpou) | Feito **antes** do destroy para não deixar órfão |
| 20:25:07 → 20:39:29 | **14m22s** | `terraform destroy` (89 recursos) | Node group 8m10s + cluster 5m46s = 14 min do total |

## 3. Tempo de criação e destroy por grupo

| Grupo | Recursos | Criação mais lenta | Destroy mais lento |
|---|---|---|---|
| Rede (VPC, subnets, NAT, IGW, rotas) | 19 | 1m26s · `vpc.aws_nat_gateway.this[0]` | 1m12s · `vpc.aws_nat_gateway.this[0]` |
| Entrada: API Gateway, VPC Link, NLB, SGs, logs | 15 | 2m45s · `aws_lb.app` | 28s · `aws_lb.app` |
| EKS: control plane, add-ons, IAM, KMS, SGs | 30 | **~18 min** · `eks.aws_eks_cluster.this[0]` (CloudTrail) | 5m46s · `eks.aws_eks_cluster.this[0]` |
| EKS: node group (2× t3.medium) | 7 | 1m49s · `node_group.aws_eks_node_group.this[0]` | 8m10s · `node_group.aws_eks_node_group.this[0]` |
| Secrets Manager | 6 | ~1s · secrets (CloudTrail) | 0s · `aws_secretsmanager_secret_version.api_key` |
| IAM (IRSA, CI) | 8 | 1s · `module.lb_controller_irsa.aws_iam_policy.this[0]` | 1s · `module.lb_controller_irsa.aws_iam_policy.this[0]` |
| ECR | 2 | 1s · `aws_ecr_repository.app` | 1s · `aws_ecr_repository.app` |
| Elastic IPs do Argo CD | 2 | ~1s · `aws_eip.argocd` (CloudTrail) | 1s · `aws_eip.argocd[0]` |
| **Total** | **89** | | |

Observações:
- **Cluster EKS:** a criação não tem tempo no log do Terraform (o apply 1 caiu antes). Pelo CloudTrail e pelo
  `aws eks wait`, foram **~18 min**. É normalmente o item mais lento de qualquer ambiente EKS.
- **Secrets e Elastic IPs:** foram criados em applies cujo log não foi salvo. O CloudTrail mostra ~1 s.
- **Node group:** cria em ~2 min, mas o destroy leva ~8 min. A AWS drena os pods e encerra as instâncias
  pelo Auto Scaling (`TerminateInstances` às 20:31:40, 6 min depois do `DeleteNodegroup`).
- **NLB:** demorou mais para criar (2m45s) que para apagar (28s). O VPC Link também (2m09s na criação).

## 4. Custo

O Cost Explorer ainda **não** mostra a POC: consultado às 20:4x, mostrava US$ 0,0016 no dia, de outros serviços.
Ele atualiza em até 24 h. O valor abaixo é uma **estimativa**: preço on-demand de tabela em `us-east-1`
multiplicado pelo tempo de vida real (CloudTrail). Confira amanhã em *Billing → Cost Explorer*, filtrando por 15/12/2026.

| Recurso | Quantidade | Ligado (CloudTrail) | Preço de tabela | Custo estimado |
|---|---|---|---|---|
| EKS control plane | 1 | 17:39:44 → 20:34:12 = 2,91 h | US$ 0,10/h | US$ 0,29 |
| EC2 t3.medium (nodes) | 2 | 17:59:47 → 20:31:40 = 2,53 h cada | US$ 0,0416/h | US$ 0,21 |
| NAT Gateway (hora) | 1 | 17:39:28 → 20:25:33 = 2,77 h | US$ 0,045/h | US$ 0,12 a 0,14\* |
| NAT Gateway (dados) | ~2-3 GB (imagens dos charts, app, AWS APIs) | | US$ 0,045/GB | ~US$ 0,10 a 0,15 |
| NLB interno (hello-api) | 1 | 17:39:24 → 20:25:24 = 2,77 h | US$ 0,0225/h + LCU | US$ 0,06 a 0,07\* |
| NLB público (Argo CD) | 1 | 19:04:04 → 20:24:32 = 1,34 h | US$ 0,0225/h + LCU | US$ 0,03 a 0,05\* |
| IPv4 público (NAT + 2 EIPs do Argo CD) | 3 | 2,79 h + 2 × 1,36 h = 5,5 IP-h | US$ 0,005/IP-h | US$ 0,03 |
| CloudWatch Logs (control plane EKS + API GW) | | ~3 h | US$ 0,50/GB ingerido | < US$ 0,10 |
| Secrets Manager | 2 | 17:32 → 20:25 = 2,9 h | US$ 0,40/secret-mês | < US$ 0,01 |
| KMS (chave do EKS) | 1 | 3 h, depois `PendingDeletion` (não cobrada) | US$ 1/mês | < US$ 0,01 |
| EBS dos nodes, ECR, API Gateway, chamadas de API | | | | < US$ 0,01 |
| **Total estimado** | | | | **~US$ 0,90 a 1,10** |

\* A AWS cobra hora parcial de NAT Gateway e de load balancer como hora cheia, por isso o intervalo.
Os preços vêm da tabela pública da AWS para `us-east-1`; podem ter mudado.

**Para referência, se a POC ficasse ligada:**

| Período | Custo aproximado |
|---|---|
| Por hora (tudo ligado) | ~US$ 0,30 a 0,35 |
| Por dia | ~US$ 7,50 a 8,50 |
| Por mês | ~US$ 220 a 250 |

Os maiores itens são o EKS (US$ 73/mês), os 2 nodes (US$ 61/mês) e o NAT Gateway (US$ 33/mês, mais o tráfego).

## 5. O que sobrou depois do destroy

Conferido com a AWS CLI após o destroy:

| Verificação | Resultado |
|---|---|
| Clusters EKS, instâncias EC2, volumes EBS | nenhum |
| Load balancers, target groups | nenhum |
| Elastic IPs, NAT Gateways, ENIs soltas | nenhum |
| VPCs | nenhuma (a conta não tem VPC padrão) |
| API Gateway, VPC Links | nenhum |
| ECR, log groups `hello-api`, secrets (inclusive agendadas) | nenhum |
| Roles IAM `hello-api*`, OIDC providers | nenhum |
| Chave KMS `hello-api cluster encryption key` | `PendingDeletion` até 14/01/2027. Sem cobrança enquanto aguarda ([preço do KMS](https://aws.amazon.com/kms/pricing/)). |

Fora da AWS (sem custo): a deploy key `argocd-readonly` e o secret `AWS_CI_ROLE_ARN` foram removidos do GitHub
após o destroy. Arquivos locais (chave SSH, senha do Argo CD, contexto no kubeconfig) podem ser apagados.

**Atenção:** o CI vai falhar se alguém fizer push em `app/**`, porque não há mais secret nem role do GitHub Actions.
Para subir tudo de novo, siga "Subindo do zero" no README

## Apêndice: tempo de cada recurso Terraform


**Rede (VPC, subnets, NAT, IGW, rotas)**

| Recurso Terraform | Criação | Destroy |
|---|---|---|
| `vpc.aws_nat_gateway.this[0]` | 1m26s | 1m12s |
| `vpc.aws_vpc.this[0]` | 4s | 1s |
| `vpc.aws_subnet.private[1]` | 4s | 1s |
| `vpc.aws_eip.nat[0]` | 3s | 1s |
| `vpc.aws_route_table.private[0]` | 2s | 1s |
| `vpc.aws_default_network_acl.this[0]` | 3s | 0s |
| `vpc.aws_route.public_internet_gateway[0]` | 2s | 1s |
| `vpc.aws_internet_gateway.this[0]` | 1s | 1s |
| `vpc.aws_subnet.private[0]` | 1s | 1s |
| `vpc.aws_route_table.public[0]` | 1s | 1s |
| `vpc.aws_subnet.public[0]` | 1s | 1s |
| `vpc.aws_default_security_group.this[0]` | 2s | 0s |
| `vpc.aws_subnet.public[1]` | 1s | 1s |
| `vpc.aws_route_table_association.private[1]` | 1s | 1s |
| `vpc.aws_route_table_association.private[0]` | 1s | 1s |
| `vpc.aws_route.private_nat_gateway[0]` | 1s | 1s |
| `vpc.aws_default_route_table.default[0]` | 1s | 0s |
| `vpc.aws_route_table_association.public[0]` | 0s | 1s |
| `vpc.aws_route_table_association.public[1]` | 0s | 0s |

**Entrada: API Gateway, VPC Link, NLB, SGs, logs**

| Recurso Terraform | Criação | Destroy |
|---|---|---|
| `aws_lb.app` | 2m45s | 28s |
| `aws_apigatewayv2_vpc_link.this` | 2m09s | 8s |
| `aws_lb_target_group.app` | 2s | 1s |
| `aws_security_group.vpc_link` | 3s | 0s |
| `aws_security_group.nlb` | 2s | 1s |
| `aws_cloudwatch_log_group.apigw` | 1s | 1s |
| `aws_apigatewayv2_stage.default` | 2s | 0s |
| `aws_vpc_security_group_ingress_rule.nlb_from_vpc_link` | 1s | 1s |
| `aws_vpc_security_group_egress_rule.vpc_link_to_nlb` | 1s | 1s |
| `aws_vpc_security_group_egress_rule.nlb_to_pods` | 1s | 1s |
| `aws_apigatewayv2_route.hello` | 1s | 1s |
| `aws_apigatewayv2_api.this` | 1s | 0s |
| `aws_lb_listener.app` | 1s | 0s |
| `aws_vpc_security_group_ingress_rule.nodes_from_nlb` | 0s | 0s |
| `aws_apigatewayv2_integration.nlb` | 0s | 0s |

**EKS: control plane, add-ons, IAM, KMS, SGs**

| Recurso Terraform | Criação | Destroy |
|---|---|---|
| `eks.aws_eks_cluster.this[0]` | ~18 min (CloudTrail; apply caiu antes do fim) | 5m46s |
| `eks.time_sleep.this[0]` | 30s | 0s |
| `eks.aws_eks_addon.this["kube-proxy"]` | 26s | 2s |
| `eks.aws_eks_addon.before_compute["eks-pod-identity-agent"]` | 26s | 1s |
| `eks.module.kms.aws_kms_key.this[0]` | 24s | 0s |
| `eks.aws_eks_addon.this["coredns"]` | 16s | 4s |
| `eks.aws_eks_addon.before_compute["vpc-cni"]` | 16s | 2s |
| `eks.aws_security_group_rule.node["ingress_cluster_6443_webhook"]` | 4s | 6s |
| `eks.aws_security_group_rule.node["ingress_self_coredns_udp"]` | 5s | 5s |
| `eks.aws_security_group_rule.node["egress_all"]` | 5s | 4s |
| `eks.aws_security_group_rule.node["ingress_cluster_9443_webhook"]` | 5s | 4s |
| `eks.aws_security_group_rule.node["ingress_cluster_8443_webhook"]` | 5s | 3s |
| `eks.aws_security_group_rule.node["ingress_self_coredns_tcp"]` | 6s | 1s |
| `eks.aws_security_group_rule.node["ingress_nodes_ephemeral"]` | 2s | 4s |
| `eks.aws_security_group_rule.node["ingress_cluster_10251_webhook"]` | 3s | 3s |
| `eks.aws_security_group_rule.node["ingress_cluster_4443_webhook"]` | 1s | 4s |
| `eks.aws_security_group_rule.node["ingress_cluster_kubelet"]` | 3s | 2s |
| `eks.aws_security_group_rule.node["ingress_cluster_443"]` | 2s | 1s |
| `eks.aws_cloudwatch_log_group.this[0]` | 1s | 1s |
| `eks.aws_iam_role.this[0]` | 1s | 1s |
| `eks.aws_security_group.cluster[0]` | 2s | 0s |
| `eks.aws_security_group.node[0]` | 2s | 0s |
| `eks.aws_security_group_rule.cluster["ingress_nodes_443"]` | 1s | 1s |
| `eks.aws_eks_access_entry.this["cluster_creator"]` | 1s | 1s |
| `eks.aws_iam_role_policy_attachment.this["AmazonEKSClusterPolicy"]` | 1s | 0s |
| `eks.module.kms.aws_kms_alias.this["cluster"]` | 0s | 1s |
| `eks.aws_iam_policy.cluster_encryption[0]` | 1s | 0s |
| `eks.aws_iam_openid_connect_provider.oidc_provider[0]` | 1s | 0s |
| `eks.aws_eks_access_policy_association.this["cluster_creator_admin"]` | 1s | 0s |
| `eks.aws_iam_role_policy_attachment.cluster_encryption[0]` | 0s | 0s |

**EKS: node group (2× t3.medium)**

| Recurso Terraform | Criação | Destroy |
|---|---|---|
| `node_group.aws_eks_node_group.this[0]` | 1m49s | 8m10s |
| `node_group.aws_launch_template.this[0]` | 7s | 1s |
| `node_group.aws_iam_role.this[0]` | 1s | 1s |
| `node_group.aws_iam_role_policy_attachment.this["AmazonEKSWorkerNodePolicy"]` | 1s | 1s |
| `node_group.aws_iam_role_policy_attachment.this["AmazonEKS_CNI_Policy"]` | 1s | 1s |
| `node_group.aws_iam_role_policy_attachment.this["AmazonEC2ContainerRegistryReadOnly"]` | 1s | 1s |
| `node_group.module.user_data.null_resource.validate_cluster_service_cidr` | 0s | 0s |

**Secrets Manager**

| Recurso Terraform | Criação | Destroy |
|---|---|---|
| `aws_secretsmanager_secret_version.api_key` | não registrado | 0s |
| `aws_secretsmanager_secret_version.db_credentials` | não registrado | 0s |
| `random_password.api_key` | não registrado | 0s |
| `random_password.db` | não registrado | 0s |
| `aws_secretsmanager_secret.api_key` | não registrado | 0s |
| `aws_secretsmanager_secret.db_credentials` | não registrado | 0s |

**IAM (IRSA, CI)**

| Recurso Terraform | Criação | Destroy |
|---|---|---|
| `module.lb_controller_irsa.aws_iam_policy.this[0]` | 1s | 1s |
| `aws_iam_role.eso` | 1s | 0s |
| `module.lb_controller_irsa.aws_iam_role.this[0]` | 1s | 0s |
| `aws_iam_role.github_ci[0]` | não registrado | 1s |
| `module.lb_controller_irsa.aws_iam_role_policy_attachment.this[0]` | 0s | 0s |
| `aws_iam_role_policy.eso_read_secrets` | 0s | 0s |
| `aws_iam_role_policy.github_ci_ecr[0]` | não registrado | 0s |
| `aws_iam_openid_connect_provider.github[0]` | não registrado | 0s |

**ECR**

| Recurso Terraform | Criação | Destroy |
|---|---|---|
| `aws_ecr_repository.app` | 1s | 1s |
| `aws_ecr_lifecycle_policy.app` | 1s | 1s |

**Elastic IPs do Argo CD**

| Recurso Terraform | Criação | Destroy |
|---|---|---|
| `aws_eip.argocd[0]` | não registrado | 1s |
| `aws_eip.argocd[1]` | não registrado | 0s |

