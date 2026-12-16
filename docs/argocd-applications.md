# As Applications do Argo CD: o que cada uma faz

No Argo CD aparecem 8 Applications, em três grupos:

| Grupo | Applications |
|---|---|
| Orquestração | `root` |
| A aplicação | `hello-api` |
| Plataforma (o que a hello-api usa) | `external-secrets`, `keda`, `metrics-server`, `aws-load-balancer-controller`, `cert-manager` |
| Laboratório | `eso-lab` |

Todas são declaradas em YAML no Git, em [`k8s/argocd/`](../k8s/argocd). Só a `root` foi aplicada à mão
(pelo [`scripts/bootstrap.sh`](../scripts/bootstrap.sh)). As outras são criadas por ela.

## `root`: app-of-apps

| | |
|---|---|
| Arquivo | [`k8s/argocd/root-app.yaml`](../k8s/argocd/root-app.yaml) |
| Lê do Git | `k8s/argocd/platform/` |
| Roda pods? | Não |
| Gerencia | As outras 7 Applications, o AppProject `hello-api` e o Service `argocd-server-public` (NLB com os IPs fixos do Argo CD) |

Na interface, ao abrir a `root`, as outras Applications aparecem como filhas. Para adicionar um componente,
crie um YAML em `k8s/argocd/platform/` e faça push. Foi assim que o cert-manager, o metrics-server e o eso-lab entraram.

A ordem de criação vem da anotação `argocd.argoproj.io/sync-wave`: o AppProject é criado primeiro (-20),
depois o cert-manager (-15), depois a plataforma (-10), a hello-api (10) e o eso-lab (20).

## `hello-api`: a aplicação

| | |
|---|---|
| Arquivo | [`k8s/argocd/platform/hello-api.yaml`](../k8s/argocd/platform/hello-api.yaml) |
| Lê do Git | `k8s/apps/hello-api/` (kustomize) |
| Namespace | `hello-api` |
| Project | `hello-api` (só pode usar este repositório e este namespace) |

O que ela gerencia (declarado no Git):

| Recurso | Papel |
|---|---|
| `Deployment/hello-api` | Os pods do Spring Boot (`GET /hello`). Sem `replicas`: quem decide é o KEDA. |
| `Service/hello-api` | ClusterIP 80 → 8080 dos pods |
| `TargetGroupBinding/hello-api` | Liga o Service ao Target Group `hello-api-tg` do NLB criado pelo Terraform |
| `SecretStore/aws-secrets-manager` | Onde estão as secrets (Secrets Manager, us-east-1) e como autenticar (IRSA) |
| `ExternalSecret/hello-api-secrets` | Quais secrets buscar e qual Secret criar |
| `ServiceAccount/hello-api-secrets-reader` | Identidade com a role IAM de leitura das secrets. Só o ESO usa. |
| `ServiceAccount/hello-api` | Identidade do pod, sem permissão na AWS |
| `ScaledObject/hello-api` | Regras de escala do KEDA (CPU 60% e horário comercial) |
| `PodDisruptionBudget/hello-api` | Mantém ao menos 1 pod durante manutenção dos nodes |

O que aparece na árvore, mas **não** está no Git (criado por controllers, com `ownerReference`):

| Recurso | Quem cria |
|---|---|
| `Secret/hello-api-secrets` | ESO, a partir do ExternalSecret |
| `HorizontalPodAutoscaler/keda-hpa-hello-api` | KEDA, a partir do ScaledObject |
| `ReplicaSet` / `Pod` | Kubernetes, a partir do Deployment |

Proteções contra OutOfSync: `ServerSideDiff=true`, `ServerSideApply=true`, `ignoreDifferences` em `/spec/replicas`
e `retry` para o primeiro sync.

## Plataforma

| Application | Chart Helm (repositório e versão) | Namespace | Pods | Para que serve nesta POC | Sem ela… |
|---|---|---|---|---|---|
| `external-secrets` | `external-secrets` 2.15.0, charts.external-secrets.io | `external-secrets` | `external-secrets` (controller), `-webhook`, `-cert-controller` | Lê `ExternalSecret`, busca na AWS e cria o Secret. O webhook valida os manifests (recusou o `secretKey` duplicado do cenário 3). O cert-controller mantém o certificado do webhook. | O pod sobe sem `DB_USERNAME`, `DB_PASSWORD`, `API_KEY` |
| `keda` | `keda` 2.21.1, kedacore.github.io/charts | `keda` | `keda-operator`, `-metrics-apiserver`, `-admission-webhooks` | Lê `ScaledObject` e cria/ajusta o HPA. O metrics-apiserver expõe métricas externas (cron, filas etc.) para o HPA. | Réplicas fixas |
| `metrics-server` | `metrics-server` 3.14.0, kubernetes-sigs.github.io/metrics-server | `kube-system` | `metrics-server` | Coleta CPU e memória dos pods via kubelet (API `metrics.k8s.io`). O gatilho de CPU do KEDA depende dela. | HPA com `cpu: <unknown>` |
| `aws-load-balancer-controller` | `aws-load-balancer-controller` 3.8.0, aws.github.io/eks-charts | `kube-system` | 2 réplicas | Registra os IPs dos pods no Target Group do NLB do API Gateway (`TargetGroupBinding`). Criou o NLB público do Argo CD a partir do Service `argocd-server-public`. Usa IRSA (`hello-api-aws-lb-controller`). | O API Gateway não alcança os pods |
| `cert-manager` | `cert-manager` v1.21.3, charts.jetstack.io | `cert-manager` | `cert-manager`, `-cainjector`, `-webhook` | Emite o certificado do webhook do LB Controller. O cainjector coloca o `caBundle` nos webhooks. | Erro `x509` ao criar `TargetGroupBinding` |

Dependências entre elas:

```
cert-manager ──certificado──► aws-load-balancer-controller ──registra pods──► NLB ◄── API Gateway
metrics-server ──CPU──► keda ──HPA──► Deployment hello-api
external-secrets ──Secret──► pods hello-api
```

Todas usam `ServerSideApply=true` (CRDs grandes) e `ignoreDifferences` no `caBundle` dos webhooks,
que é escrito depois do sync por controllers do cluster.

## `eso-lab`: laboratório

| | |
|---|---|
| Arquivo | [`k8s/argocd/platform/eso-lab.yaml`](../k8s/argocd/platform/eso-lab.yaml) |
| Lê do Git | `k8s/labs/eso-outofsync/` |
| Roda pods? | Não. Só um `ExternalSecret` e o Secret gerado. |

Configurada de propósito **sem** as proteções da hello-api (sem ServerSideDiff e sem ServerSideApply, com
`selfHeal` e `prune`), como em muitos ambientes de produção. Cada cenário de OutOfSync foi um commit nessa pasta.
Os resultados estão em [external-secrets.md, seção 4](external-secrets.md#4-laboratório-reproduções-feitas-nesta-poc).
Pode ser removida quando não for mais necessária: apague o YAML e faça push.

## Como ler um card na interface

- **Sync** (`Synced` / `OutOfSync`): o cluster está igual ao Git?
- **Health** (`Healthy` / `Progressing` / `Degraded`): os recursos estão funcionando?
- Os dois podem divergir. No laboratório, `OutOfSync` + `Healthy` significava "a mudança nova falhou, a versão antiga continua rodando".
- Ao ver `OutOfSync`, abra a Application e leia **Last Sync**, no topo. Ali aparece a mensagem de erro do último sync.
