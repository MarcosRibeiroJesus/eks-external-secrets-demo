# POC: Spring Boot (Kotlin) no EKS com External Secrets, KEDA e Argo CD

`GET /hello` público, sem autenticação, via API Gateway. A aplicação lê duas secrets do
AWS Secrets Manager entregues pelo External Secrets Operator (ESO).

**Documentação:**

| Documento | Conteúdo |
|---|---|
| [docs/external-secrets.md](docs/external-secrets.md) | O ESO, os parâmetros obrigatórios, as causas de "ExternalSecret não sincroniza / Argo CD OutOfSync", o laboratório com 5 cenários reproduzidos e o papel do sync-wave |
| [docs/argocd-applications.md](docs/argocd-applications.md) | O que cada Application do Argo CD faz |
| [docs/architecture.md](docs/architecture.md) | Todas as peças (rede, NLB, API Gateway, NAT, certificados, IAM, GitHub, Helm), fluxos numerados e diagrama Mermaid |
| [docs/architecture.drawio](docs/architecture.drawio) | Mesmo diagrama para abrir no draw.io. Regere com `python scripts/gen-architecture-drawio.py`. |
| [labs/kind/README.md](labs/kind/README.md) | Laboratório local (kind, sem custo): sync do ExternalSecret travado após falha, retry implícito de 5 e a correção |
| [docs/report-tempos-e-custos.md](docs/report-tempos-e-custos.md) | Linha do tempo, tempo de criação e destroy de cada recurso, custo estimado e o que sobrou após o destroy |
| [docs/post-aws-student-builder.md](docs/post-aws-student-builder.md) | Post (nível intermediário) explicando a POC e as lições |

> **Custo:** subir tudo custa ~US$ 0,30 por hora (EKS, 2 nodes, NAT, NLBs). Destrua ao terminar (seção "Destruir").
>
> **Versão do EKS:** antes do `terraform apply`, confira se `kubernetes_version` (padrão `1.37`) está em
> `STANDARD_SUPPORT` com `aws eks describe-cluster-versions`. Uma versão em extended support custa
> **US$ 0,60/h só pelo cluster** (6× o normal). Foi o que encareceu a primeira execução desta POC, feita em 1.34.
>
> **Placeholders:** os YAMLs de `k8s/` trazem `<AWS_ACCOUNT_ID>`, `<VPC_ID>`, `<EIP_ALLOCATION_IDS>`, `<SEU_IP>` e
> `<GITHUB_REPO>`. O `scripts/configure.sh` preenche com os valores da sua conta e do seu fork. Nos docs,
> IPs `203.0.113.x` e IDs como `abc123xyz` são ilustrativos.

## Arquitetura

![Visão geral: GitHub, Argo CD, API Gateway, NLB, EKS e pods](docs/architecture-overview.svg)

Detalhado, com todas as peças: [docs/architecture.md](docs/architecture.md).

```
curl ─► API Gateway (HTTP API, GET /hello, sem auth)
          └─► VPC Link ─► NLB interno :80 ─► Target Group (ip:8080)
                                                └─► pods hello-api  (TargetGroupBinding)
                                                      ▲ envFrom Secret "hello-api-secrets"
Secrets Manager ──(IRSA)──► External Secrets ─────────┘
Git ──► Argo CD ──► ESO, KEDA, AWS LB Controller, hello-api
KEDA ──► HPA do hello-api (CPU + horário comercial)
```

## Estrutura

| Pasta | Conteúdo | Ferramenta |
|---|---|---|
| `terraform/` | VPC, EKS, Secrets Manager, IAM (IRSA), ECR, NLB, API Gateway, role do CI | Terraform |
| `k8s/argocd/` | Argo CD: app-of-apps, AppProject, Applications de ESO/KEDA/LB Controller/hello-api | YAML |
| `k8s/apps/hello-api/` | SecretStore, ExternalSecret, Deployment, Service, TargetGroupBinding, ScaledObject, PDB | YAML (kustomize) |
| `app/` | Spring Boot 4 + Kotlin, Java 21, Dockerfile | Gradle |
| `.github/workflows/ci.yaml` | build → ECR → commit da tag → Argo CD sincroniza | GitHub Actions |
| `scripts/configure.sh` | preenche os placeholders de `k8s/` com os valores da sua conta | bash |
| `scripts/bootstrap.sh` | instala o Argo CD e aplica o app-of-apps | bash |

## Subindo do zero

```bash
# 1. Infra AWS
cd terraform
terraform init
terraform apply                     # ~20 min. Opcional: -var 'github_repository=org/repo'
cd ..

# 2. Imagem inicial (depois disso, quem publica é o CI)
ECR=$(terraform -chdir=terraform output -raw ecr_repository_url)
aws ecr get-login-password --region us-east-1 | docker login --username AWS --password-stdin "${ECR%%/*}"
docker build --build-arg APP_VERSION=0.1.0 -t "$ECR:0.1.0" app/
docker push "$ECR:0.1.0"

# 3. Placeholders de k8s/ com os valores da SUA conta e do SEU fork (o Argo CD lê o Git)
./scripts/configure.sh
git add k8s && git commit -m "configura conta" && git push

# 4. Argo CD + plataforma + app
./scripts/bootstrap.sh

# 5. Teste
curl -s "$(terraform -chdir=terraform output -raw hello_url)" | jq
```

Resposta esperada:

```json
{
  "message": "Hello from EKS!",
  "version": "0.1.0",
  "pod": "hello-api-7c9f...",
  "secrets": {
    "dbUsername": "app_user",
    "dbPasswordLoaded": true,
    "dbPasswordFingerprint": "1a2b3c4d",
    "apiKeyLoaded": true,
    "apiKeyFingerprint": "9f8e7d6c"
  }
}
```

Os `fingerprint` são os 8 primeiros caracteres do SHA-256 do valor. Use-os para ver se uma rotação
chegou ao pod sem expor a secret.

## Acesso ao Argo CD (IP fixo, sem domínio)

```bash
terraform -chdir=terraform output argocd_urls     # https://203.0.113.21 , https://203.0.113.22
argocd login 203.0.113.21 --username admin --insecure
```

- NLB público com Elastic IP ([argocd-server-public.yaml](k8s/argocd/platform/argocd-server-public.yaml)),
  liberado só para os IPs em `loadBalancerSourceRanges`. Se o seu IP mudar, edite esse campo e faça push.
- O certificado é autoassinado (não existe certificado válido para IP sem domínio): o navegador avisa e o CLI usa `--insecure`.
- Troque a senha inicial do `admin` (`argocd account update-password`) e apague o `argocd-initial-admin-secret`
  antes de expor o NLB. Guarde a senha fora do Git.

## Experimentos para entender o ESO

```bash
# Rotacionar a API key na AWS e acompanhar os três laços (AWS → Secret → pod)
aws secretsmanager put-secret-value --secret-id hello-api/api-key --secret-string "nova-$(date +%s)"
kubectl -n hello-api get externalsecret hello-api-secrets -w        # refreshTime muda em até 1 min
kubectl -n hello-api rollout restart deploy/hello-api               # o pod só vê o valor novo ao reiniciar
curl -s "$(terraform -chdir=terraform output -raw hello_url)" | jq .secrets.apiKeyFingerprint

# Reproduzir o OutOfSync: tire o ServerSideDiff e os defaults explícitos, faça push e rode
argocd app diff hello-api
```

## Destruir

```bash
kubectl -n argocd delete application root   # remove apps (finalizers limpam os recursos)
terraform -chdir=terraform destroy
```

Custo aproximado ligado: ~US$ 0,30/h (EKS, 2× t3.medium, NAT, NLB).
Apague antes o Service `argocd-server-public` (`kubectl -n argocd delete svc argocd-server-public`):
o NLB dele foi criado pelo LB Controller, não pelo Terraform.

## CI (opcional)

1. `cp terraform/terraform.tfvars.example terraform/terraform.tfvars`, preencha e rode `terraform apply`.
2. `gh secret set AWS_CI_ROLE_ARN --body "$(terraform -chdir=terraform output -raw github_ci_role_arn)"`.

Sem o secret, o workflow termina sem erro e não faz build.

## Fork privado

Troque os `repoURL` (e o `sourceRepos` do `project.yaml`) para `git@github.com:<owner>/<repo>.git`, crie uma deploy key
**somente leitura** (`ssh-keygen` + `gh repo deploy-key add`) e rode o bootstrap com
`ARGOCD_DEPLOY_KEY=~/.ssh/<chave> ./scripts/bootstrap.sh`.
