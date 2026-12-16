# Arquitetura completa

> IDs, IPs (`203.0.113.x`) e o ID da conta foram trocados por valores ilustrativos.

Base para o desenho no draw.io: abra [`architecture.drawio`](architecture.drawio) direto no
[app.diagrams.net](https://app.diagrams.net) (File > Open from > Device). Ele já tem todas as peças
abaixo, posicionadas e conectadas, com os fluxos numerados.

## 1. Visão geral

![Visão geral abstrata](architecture-overview.svg)

A mesma arquitetura com todas as peças:

```mermaid
flowchart LR
  user([Cliente / curl])
  dev([Dev / Operador])

  subgraph GH[GitHub]
    repo[(Repo GitHub<br/>eks-external-secrets-demo)]
    gha[GitHub Actions<br/>ci.yaml]
    ghoidc[OIDC token.actions<br/>.githubusercontent.com]
  end

  subgraph HELM[Repositórios Helm públicos]
    h1[charts.external-secrets.io]
    h2[kedacore.github.io/charts]
    h3[aws.github.io/eks-charts]
    h4[charts.jetstack.io]
    h5[kubernetes-sigs.github.io/metrics-server]
  end

  subgraph AWS[AWS us-east-1 · conta <AWS_ACCOUNT_ID>]
    apigw[API Gateway HTTP API<br/>GET /hello · sem auth]
    sm[(Secrets Manager<br/>hello-api/db-credentials<br/>hello-api/api-key)]
    ecr[(ECR hello-api<br/>tags imutáveis)]
    iam[IAM roles<br/>IRSA + GitHub OIDC]
    cw[CloudWatch Logs<br/>API GW + EKS]

    subgraph VPC[VPC 10.42.0.0/16]
      igw[Internet Gateway]
      subgraph PUB[Subnets públicas 1a/1b]
        nat[NAT Gateway<br/>203.0.113.10]
        nlbpub[NLB público Argo CD<br/>EIP 203.0.113.21 / 203.0.113.22]
      end
      subgraph PRIV[Subnets privadas 1a/1b]
        vpclink[VPC Link<br/>ENIs]
        nlbint[NLB interno<br/>hello-api-nlb :80]
        subgraph EKS[EKS 1.37 · 2× t3.medium]
          argocd[Argo CD]
          eso[External Secrets]
          keda[KEDA]
          ms[metrics-server]
          lbc[AWS LB Controller]
          cm[cert-manager]
          app[Pods hello-api :8080]
        end
      end
    end
  end

  user -->|HTTPS| apigw --> vpclink --> nlbint -->|TG ip:8080| app
  dev -->|HTTPS · só seu IP| nlbpub --> argocd
  dev -->|git push| repo --> gha
  gha -->|OIDC| ghoidc -.-> iam
  gha -->|docker push| ecr
  gha -->|commit da tag| repo
  argocd -->|SSH deploy key| repo
  argocd -->|helm template| HELM
  argocd -->|aplica| app
  eso -->|IRSA · GetSecretValue| sm
  eso -->|cria Secret| app
  ms --> keda -->|HPA| app
  lbc -->|registra IPs| nlbint
  lbc -->|cria| nlbpub
  cm -->|certificado webhook| lbc
  app -->|pull imagem via NAT| ecr
  EKS -->|saída internet| nat --> igw
```

## 2. Inventário: todas as peças

### 2.1 Fora da AWS

| Peça | Detalhe | Papel |
|---|---|---|
| **Repositório GitHub** | `<seu-usuario>/eks-external-secrets-demo`, branch `main` | Fonte da verdade: Terraform, YAMLs, código, CI |
| **GitHub Actions** | `.github/workflows/ci.yaml`, dispara em push em `app/**` | Build → testes → push no ECR → commit da nova tag no kustomization |
| **OIDC do GitHub** | `token.actions.githubusercontent.com`, subject imutável `repo:<owner>@<owner_id>/<repo>@<repo_id>:ref:refs/heads/main` | O CI assume a role AWS sem access key |
| **Deploy key** (só em repo privado) | `argocd-readonly`, SSH ed25519, **somente leitura** | Na POC original o repositório era privado e o Argo CD o lia por SSH. Repositório público: HTTPS sem credencial. A chave privada fica só no Secret `repo-eks-external-secrets-demo` do namespace `argocd`. |
| **Repositórios Helm** | external-secrets 2.15.0, keda 2.21.1, aws-load-balancer-controller 3.8.0, cert-manager v1.21.3, metrics-server 3.14.0 | O Argo CD baixa e renderiza (`helm template`) os charts da plataforma. **Não** existe `helm install`: o Argo CD aplica o resultado. |
| **Manifesto do Argo CD** | `raw.githubusercontent.com/argoproj/argo-cd/v3.6.7/manifests/install.yaml` | Instalação inicial do próprio Argo CD (bootstrap) |

### 2.2 Rede (Terraform: `network.tf`)

| Peça | Valor | Papel |
|---|---|---|
| **VPC** | `vpc-0123456789abcdef0`, `10.42.0.0/16` | Rede isolada da POC |
| **Subnets privadas** | `10.42.0.0/20` (us-east-1a), `10.42.16.0/20` (us-east-1b). Tag `kubernetes.io/role/internal-elb=1` | Nodes, pods (VPC CNI: pod recebe IP da subnet), NLB interno, VPC Link |
| **Subnets públicas** | `10.42.48.0/24` (1a), `10.42.49.0/24` (1b). Tag `kubernetes.io/role/elb=1` | NAT Gateway e NLB público do Argo CD |
| **Internet Gateway** | 1 | Saída e entrada de internet das subnets públicas |
| **NAT Gateway** | 1 (`single_nat_gateway`), em 1a, IP público `203.0.113.10` | Saída de internet das subnets privadas: pull de imagens (ECR, Docker Hub, quay), APIs AWS (STS, Secrets Manager), charts Helm, GitHub |
| **Route tables** | pública: `0.0.0.0/0 → IGW`; privada: `0.0.0.0/0 → NAT` | |

### 2.3 Entrada pública da aplicação (Terraform: `api_gateway.tf`)

| Peça | Valor | Papel |
|---|---|---|
| **API Gateway HTTP API** | `abc123xyz`, `https://abc123xyz.execute-api.us-east-1.amazonaws.com` | Entrada pública. Rota `GET /hello`, `authorization_type = NONE`, stage `$default` com auto-deploy. TLS gerenciado pela AWS. |
| **Integração** | `HTTP_PROXY`, `connection_type = VPC_LINK`, aponta para o listener do NLB | Repassa a requisição sem transformar |
| **VPC Link** | ENIs nas subnets privadas, SG `hello-api-apigw-vpclink` | Ponte entre o API Gateway (fora da VPC) e o NLB interno |
| **NLB interno** | `hello-api-nlb`, listener TCP :80, SG `hello-api-nlb` | Criado pelo **Terraform** (nome fixo) |
| **Target Group** | `hello-api-tg`, tipo `ip`, TCP :8080, health check `HTTP /actuator/health/readiness` | Contém os **IPs dos pods**, registrados pelo LB Controller via `TargetGroupBinding` |
| **Security groups** | VPC Link → NLB :80; NLB → node SG :8080 | Caminho mínimo de rede |
| **CloudWatch Logs** | `/aws/apigateway/hello-api`, 7 dias | Access log com `status`, `integrationStatus`, `integrationError` |

### 2.4 Acesso ao Argo CD

| Peça | Valor | Papel |
|---|---|---|
| **Elastic IPs** | `203.0.113.21`, `203.0.113.22` (Terraform: `argocd_access.tf`) | IP fixo, um por AZ |
| **NLB público** | `k8s-argocd-argocdse-…elb.us-east-1.amazonaws.com`, criado pelo **LB Controller** a partir do Service `argocd-server-public` (YAML), cross-zone ligado | Entrada da UI e do CLI. TCP 443 repassado direto ao `argocd-server`. |
| **Liberação** | `loadBalancerSourceRanges` = IP do operador (`/32`) | Só esse IP passa no SG do NLB |
| **Certificado** | autoassinado, do próprio `argocd-server` (TLS termina no pod) | Sem domínio não há certificado válido: navegador avisa, CLI usa `--insecure` |

### 2.5 EKS (Terraform: `eks.tf`)

| Peça | Valor | Papel |
|---|---|---|
| **Control plane** | `hello-api`, Kubernetes 1.37 (variável `kubernetes_version`; a primeira execução usou 1.34), endpoint público | Gerenciado pela AWS |
| **Access Entry** | criador do cluster (`user/devops`) como cluster-admin | Acesso do `kubectl` |
| **Node group** | 2× `t3.medium` AL2023 (1a e 1b), min 2 / max 4 | Onde os pods rodam |
| **Add-ons EKS** | `vpc-cni`, `kube-proxy`, `coredns`, `eks-pod-identity-agent` | Rede de pods, Services, DNS |
| **OIDC provider do cluster** | `oidc.eks.us-east-1.amazonaws.com/id/EC8FE6…` | Base do IRSA: a AWS confia nos tokens de ServiceAccount do cluster |
| **Service CIDR** | `172.20.0.0/16` | IPs dos Services (ClusterIP) |
| **CloudWatch Logs** | log group do control plane | Auditoria do EKS |

### 2.6 Workloads no cluster

| Namespace | Peça | Gerenciado por |
|---|---|---|
| `argocd` | `argocd-server` (UI/API/gRPC), `argocd-repo-server` (clona Git, roda `helm template`/`kustomize`), `argocd-application-controller` (diff e sync), `argocd-applicationset-controller`, `argocd-dex-server` (SSO, não usado), `argocd-redis` (cache), `argocd-notifications-controller` | bootstrap (`kubectl apply`) |
| `argocd` | Service `argocd-server-public` (NLB público), Secret `repo-eks-external-secrets-demo` (deploy key) | Argo CD (`root`) / bootstrap |
| `hello-api` | Deployment `hello-api` (2-6 pods, Spring Boot 4 + Kotlin, Java 21), Service, TargetGroupBinding, SecretStore, ExternalSecret, ScaledObject, PDB, 2 ServiceAccounts | Argo CD (`hello-api`) |
| `hello-api` | Secret `hello-api-secrets`, HPA `keda-hpa-hello-api` | ESO / KEDA (com `ownerReference`) |
| `external-secrets` | controller, webhook, cert-controller | Argo CD (`external-secrets`) |
| `keda` | operator, metrics-apiserver, admission-webhooks | Argo CD (`keda`) |
| `cert-manager` | controller, cainjector, webhook. Emite `Certificate` do webhook do LB Controller (`aws-load-balancer-serving-cert`) | Argo CD (`cert-manager`) |
| `kube-system` | aws-load-balancer-controller (2), metrics-server, coredns, kube-proxy, aws-node (VPC CNI), eks-pod-identity-agent | Argo CD / add-ons EKS |

Detalhe de cada Application: [argocd-applications.md](argocd-applications.md).

### 2.7 Segurança e identidade (Terraform: `iam.tf`, `github_ci.tf`, `secrets.tf`, `ecr.tf`)

| Peça | Quem usa | Confia em | Pode |
|---|---|---|---|
| Role `hello-api-external-secrets` | ESO, **via** SA `hello-api/hello-api-secrets-reader` | OIDC do cluster, `sub = system:serviceaccount:hello-api:hello-api-secrets-reader` | `GetSecretValue`, `DescribeSecret` nas 2 secrets |
| Role `hello-api-aws-lb-controller` | SA `kube-system/aws-load-balancer-controller` | OIDC do cluster | Gerenciar ELB, Target Groups, SGs |
| Role `hello-api-github-ci` | GitHub Actions | OIDC do GitHub, só `main` deste repositório (subject imutável) | Push no ECR `hello-api` |
| Role do node group | kubelet | EC2 | Pull do ECR, CNI, registro do node |
| Secret `hello-api/db-credentials` | ESO | — | JSON `{username, password}` |
| Secret `hello-api/api-key` | ESO | — | Texto |
| ECR `hello-api` | CI (push), nodes (pull) | — | Tags `IMMUTABLE`, scan on push, mantém 20 imagens |

### 2.8 Certificados: quem emite e onde termina o TLS

| Onde | Certificado | Emitido por | Observação |
|---|---|---|---|
| Cliente → API Gateway | `*.execute-api.us-east-1.amazonaws.com` | AWS | Público e válido |
| API Gateway → NLB → pod | — | — | HTTP sem TLS, dentro da VPC |
| Operador → Argo CD | autoassinado | `argocd-server` | TLS termina no pod (NLB só repassa TCP) |
| Argo CD → GitHub | SSH (host key do GitHub) | GitHub | `known_hosts` embutido no Argo CD |
| API server → webhook do LB Controller | CA própria | **cert-manager** + cainjector | Antes: `genCA` do Helm, que quebrou (x509) |
| API server → webhook do ESO | CA própria | `external-secrets-cert-controller` | Rotaciona sozinho |
| API server → webhooks/APIService do KEDA | CA própria | KEDA (gera e rotaciona) | |
| API server → webhook do cert-manager | CA própria | cert-manager (`cert-manager-webhook`) | |

Todos os `caBundle` escritos por controllers estão em `ignoreDifferences` nas Applications, senão elas ficam OutOfSync.

## 3. Fluxos

### F1: requisição do cliente

1. `curl https://abc123xyz.execute-api.us-east-1.amazonaws.com/hello`, TLS terminado na AWS.
2. O API Gateway casa a rota `GET /hello`, sem autenticação, e usa a integração `HTTP_PROXY`.
3. O VPC Link leva a requisição para dentro da VPC, até o listener :80 do NLB interno.
4. O NLB escolhe um target saudável do `hello-api-tg`: o IP de um pod, porta 8080.
5. O pod responde com JSON (versão, nome do pod, situação das secrets com impressão digital SHA-256).

### F2: secret da AWS até o pod

1. O Argo CD aplica `SecretStore` e `ExternalSecret` (do Git).
2. O controller do ESO pede ao Kubernetes um token da SA `hello-api-secrets-reader` (TokenRequest).
3. Com o token, chama `sts:AssumeRoleWithWebIdentity` (via NAT) e recebe credenciais temporárias da role `hello-api-external-secrets`.
4. Chama `secretsmanager:GetSecretValue` nas 2 secrets e lê o campo `property` do JSON.
5. Cria ou atualiza o Secret `hello-api-secrets` (dono: o ExternalSecret). Repete a cada `refreshInterval` (1 min).
6. O pod recebe as chaves como variáveis de ambiente (`envFrom`) **ao iniciar**. Valor novo só chega com restart.

### F3: deploy (CI/CD + GitOps)

1. `git push` em `app/**` dispara o GitHub Actions.
2. O job pega um token OIDC do GitHub e assume `hello-api-github-ci`.
3. `docker build`, com os testes rodando dentro do Dockerfile, e push de `hello-api:<data>-<sha>` no ECR.
4. `kustomize edit set image` e commit `release(hello-api): <tag>` em `main`. A pipeline **não** acessa o cluster.
5. O Argo CD (polling ~3 min, deploy key SSH) vê o commit, renderiza o kustomize e aplica o Deployment.
6. Os nodes puxam a imagem do ECR (via NAT) e o rolling update troca os pods. O `TargetGroupBinding` atualiza os IPs no NLB.

### F4: plataforma via Helm

1. A `root` cria as Applications de `k8s/argocd/platform/`.
2. Para cada chart, o `argocd-repo-server` baixa do repositório Helm (via NAT) e roda `helm template` com os `valuesObject`.
3. O controller aplica o resultado (`ServerSideApply`), em ordem de `sync-wave`.

### F5: escala

1. O metrics-server coleta CPU e memória dos pods.
2. O KEDA avalia os gatilhos do `ScaledObject`: CPU > 60% do request (250m) ou horário comercial (seg-sex, 8h-19h BRT → 3 réplicas).
3. O KEDA ajusta o HPA `keda-hpa-hello-api` (2 a 6 réplicas), e o HPA altera as réplicas do Deployment.
4. Pods novos entram no Target Group automaticamente.

### F6: acesso ao Argo CD

1. O operador acessa `https://203.0.113.21`.
2. O SG do NLB público só aceita o IP liberado.
3. O NLB (cross-zone) repassa TCP 443 ao `argocd-server` :8080, que termina o TLS (autoassinado).

## 4. Sugestão para o desenho no draw.io

- **Containers (de fora para dentro):** AWS Cloud → Region us-east-1 → VPC → AZ 1a e AZ 1b → subnets públicas e privadas → EKS cluster → namespaces.
- **Fora da VPC, dentro da AWS:** API Gateway, Secrets Manager, ECR, IAM, CloudWatch.
- **Fora da AWS:** GitHub (repositório, Actions, OIDC), repositórios Helm, usuário e operador.
- **Cores das setas por fluxo** (já aplicadas no `.drawio`): F1 requisição (azul), F2 secrets (vermelho),
  F3 deploy (verde), F4 Helm (roxo), F5 escala (laranja), F6 acesso Argo (cinza).
- Ícones oficiais: no draw.io, *More Shapes* → marque **AWS 2025/AWS 4** e **Kubernetes**, depois troque as caixas pelos ícones.
