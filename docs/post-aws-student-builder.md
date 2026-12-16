# Secrets do AWS Secrets Manager no EKS com External Secrets e Argo CD: o que aprendi quebrando de propósito

*Nível: intermediário. Tempo de leitura: ~12 min.*

Se você já subiu um pod no Kubernetes, provavelmente já se perguntou: **onde eu guardo a senha do banco?**
Colocar no YAML não dá, porque o YAML vai para o Git. Colocar num `Secret` criado à mão também não, porque aí
o cluster deixa de ser reproduzível. E se você usa **GitOps** com Argo CD, a regra é clara: o que está no
cluster tem que vir do Git.

Neste post eu mostro como resolvi isso numa POC na AWS com **EKS + AWS Secrets Manager + External Secrets
Operator (ESO) + Argo CD + KEDA**. Mais importante: mostro **cinco formas de quebrar** essa integração, que
reproduzi de propósito, porque é assim que ela quebra em produção.

Todo o código, em Terraform e YAML, está no repositório que acompanha este post.

## O que você precisa saber antes

- Kubernetes básico: Pod, Deployment, Service, Secret, namespace.
- O que é um operador ou CRD, mesmo que só por alto.
- Terraform básico: `init`, `plan`, `apply`, `destroy`.
- IAM: role, policy e "assumir uma role".

> ⚠️ **Custo:** o EKS **não** está no free tier. Com tudo ligado, a POC custa **~US$ 0,30 por hora**.
> O meu ciclo completo, com ~3 horas ligado, saiu por **~US$ 1**. Crie um **AWS Budget** com alerta antes de
> começar e rode `terraform destroy` no fim do dia.

## A ideia em uma frase

> O Git guarda **onde** está a secret. A AWS guarda **o valor**. O ESO busca o valor e cria o `Secret` do
> Kubernetes.

```
Git ──► Argo CD ──► ExternalSecret (só o "endereço" da secret)
                         │
                         ▼
AWS Secrets Manager ◄── ESO (assume uma role IAM via IRSA)
                         │
                         ▼
                 Secret do Kubernetes ──► env vars do pod
```

O resto da arquitetura é o caminho da requisição: **API Gateway → VPC Link → NLB interno → pods**, com o
**AWS Load Balancer Controller** registrando os IPs dos pods no Target Group, e o **KEDA** escalando o
Deployment por CPU e por horário comercial.

![Visão geral da arquitetura: GitHub, Argo CD, API Gateway, NLB, EKS e pods](architecture-overview.svg)

## As três peças mínimas do ESO

### 1. Uma identidade AWS para o ESO (IRSA)

O ESO precisa de permissão para ler a secret. Em vez de access key, use **IRSA**: uma ServiceAccount do
Kubernetes anotada com o ARN de uma role IAM. A role só confia nessa ServiceAccount (via OIDC do EKS) e só
pode ler **as duas secrets** da aplicação: `secretsmanager:GetSecretValue` e `DescribeSecret`, nada além.

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: hello-api-secrets-reader
  namespace: hello-api
  annotations:
    eks.amazonaws.com/role-arn: arn:aws:iam::<AWS_ACCOUNT_ID>:role/hello-api-external-secrets
```

### 2. O `SecretStore`: "como chegar na AWS"

```yaml
apiVersion: external-secrets.io/v1
kind: SecretStore
metadata:
  name: aws-secrets-manager
spec:
  provider:
    aws:
      service: SecretsManager      # obrigatório
      region: us-east-1            # obrigatório
      auth:
        jwt:
          serviceAccountRef:
            name: hello-api-secrets-reader
```

### 3. O `ExternalSecret`: "o que buscar e onde colocar"

```yaml
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: hello-api-secrets
spec:
  refreshInterval: 1m              # de quanto em quanto tempo consulta a AWS
  secretStoreRef:
    name: aws-secrets-manager      # obrigatório
  target:
    name: hello-api-secrets        # nome do Secret que o ESO vai criar
    creationPolicy: Owner          # o ESO é dono do Secret
  data:
    - secretKey: DB_PASSWORD       # obrigatório: chave dentro do Secret
      remoteRef:
        key: hello-api/db-credentials   # obrigatório: NOME da secret na AWS (não o ARN)
        property: password              # campo do JSON
```

Os parâmetros **obrigatórios** são poucos: `secretStoreRef.name`, `data[].secretKey` e `data[].remoteRef.key`
(e, no SecretStore, `service` e `region`). Todo o resto tem valor padrão.

Duas pegadinhas logo de cara:

- **`apiVersion`:** use `external-secrets.io/v1`. O `v1beta1` deixou de ser servido no ESO 2.x. Muito tutorial
  antigo ainda usa `v1beta1`.
- **`remoteRef.key`:** é o **nome** da secret (`hello-api/api-key`), sem o sufixo aleatório que aparece no
  ARN (`...:secret:hello-api/api-key-AbC123`).

## Os três "laços" que você precisa enxergar

Quando alguém diz "a secret não atualizou", a primeira pergunta é: **qual laço?**

| Laço | Quem faz | Quando acontece |
|---|---|---|
| **Git → cluster** | Argo CD | A cada ~3 min (polling) ou na hora, com webhook |
| **AWS → `Secret` do Kubernetes** | ESO | A cada `refreshInterval` |
| **`Secret` → processo no pod** | Você | Variáveis de ambiente **só** mudam quando o pod reinicia |

Na POC eu medi: rotacionei a `api-key` na AWS e o `Secret` do Kubernetes mudou em **8 segundos**. Mas a
aplicação continuou com o valor antigo até eu rodar `kubectl rollout restart`. Isso não é bug: é o terceiro
laço. Para automatizar, você pode montar a secret como **volume** em vez de env var, ou usar um controlador
como o [Reloader](https://github.com/stakater/Reloader).

> Dica: a aplicação da POC devolve um *fingerprint* (8 caracteres do SHA-256) de cada secret. Assim dá para
> ver se a rotação chegou ao pod **sem expor o valor**.

## O laboratório: cinco formas de quebrar

O cenário que motivou tudo isso veio de produção: *"a pipeline atualiza o ExternalSecret no Git, mas ele não
muda no cluster e o Argo CD fica OutOfSync"*. Criei uma Application de laboratório, sem as proteções da
aplicação principal, e simulei cada mudança da pipeline como um commit.

| # | O que a pipeline mudou | O que aconteceu | Lição |
|---|---|---|---|
| 1 | Usou `apiVersion: external-secrets.io/v1beta1` | Argo CD `OutOfSync`, sync falhando com `failed to discover server resources for group version external-secrets.io/v1beta1`. O ExternalSecret antigo continuou no cluster. | Confira a `apiVersion` contra a versão do ESO instalada |
| 2 | Commitou também o `Secret` gerado | Argo CD mostrou `Synced`, mas o conteúdo não era o do Git: **falso positivo** | Nunca versione o `Secret` que o ESO cria |
| 3 | Dois itens com o mesmo `secretKey` | O webhook do ESO **rejeitou** o objeto; Argo CD `OutOfSync` | O ESO valida o objeto antes de aceitar |
| 4 | `refreshInterval: "0"` | Commit aplicado, Argo CD `Synced`, mas a rotação na AWS **nunca chegou** ao `Secret` | `0` desliga a atualização |
| 5 | Tracking por **label** + `creationPolicy: Orphan` | O Argo CD **apagou** o `Secret` 4 vezes em 4 minutos, e o ESO o recriou a cada minuto | O ESO copia labels do ExternalSecret para o Secret |

O detalhe mais traiçoeiro está nos cenários 1 e 3: **o Health continua `Healthy` e o ESO continua dizendo
`SecretSynced`**, porque a versão antiga do objeto segue funcionando. Olhando só os cards verdes, parece que está
tudo bem. A causa só aparece na **mensagem do último sync** (`argocd app get <app>` ou *Last Sync* na interface).

E o cenário 5 é sutil. O ESO copia labels e anotações do ExternalSecret para o Secret que ele cria, inclusive o
rastreamento do Argo CD. Com tracking por **anotação** (padrão do Argo CD 3.x), isso é inofensivo. Com tracking
por **label** (padrão do 2.x) e um Secret **sem dono** (`Orphan`), o Argo CD acha que aquele Secret é dele,
não encontra no Git e o apaga em loop.

Uma hipótese que **caiu**: eu esperava ver o famoso "diff fantasma", com o Argo CD reclamando de campos padrão
que o ESO acrescenta. No ESO 2.15 isso **não acontece**. Era um problema de versões antigas. Testar antes de
acreditar valeu a pena.

## "Mas o SRE pediu para colocar sync-wave -3..."

O `argocd.argoproj.io/sync-wave` só muda a **ordem** em que os recursos são aplicados **dentro de um sync**.
Nenhum dos cinco cenários acima é problema de ordem. Se o sync falha por `apiVersion` errada ou por webhook,
ele falha em qualquer wave. E um wave negativo no ExternalSecret pode até **piorar**: o Argo CD espera ele ficar
saudável antes de seguir, então um ExternalSecret com erro trava o resto do sync.

Sync-wave faz sentido para garantir que o `SecretStore` exista antes do `ExternalSecret`, e o `ExternalSecret`
antes do `Deployment`. Para "não sincroniza", procure a causa no diff e na mensagem do sync.

## Checklist de diagnóstico

```bash
argocd app get <app>                  # revisão + mensagem do último sync
argocd app diff <app>                 # o que difere do Git
kubectl get externalsecret <nome> -o yaml   # status.conditions, refreshTime, generation
kubectl get secret <nome> -o yaml     # ownerReferences: quem é o dono?
```

1. A revisão que o Argo CD mostra é o commit da pipeline? Se não, o CI escreveu em outro branch ou caminho.
2. A mensagem do sync cita `v1beta1` ou `admission webhook ... denied`? Cenários 1 e 3.
3. O `Secret` está no Git? Cenário 2.
4. `refreshInterval` é `0`? Cenário 4.
5. Qual é o tracking do Argo CD, e o Secret tem `ownerReferences`? Cenário 5.

Para **prevenir**, coloque um `kubectl apply --dry-run=server` na pipeline, contra um cluster com a mesma
versão do ESO, **antes** do commit. Esse passo pega os cenários 1 e 3.

## Tempos e custos reais

| Etapa | Tempo |
|---|---|
| Criar o cluster EKS | ~18 min (a etapa mais lenta) |
| Do `terraform apply` ao primeiro `HTTP 200` | 38 min |
| Pipeline de CI (build + testes + push no ECR) | 2 min |
| Commit da nova tag até a versão no ar (polling do Argo CD) | ~6 min |
| `terraform destroy` completo | 14 min (8 só para drenar os nodes) |
| **Custo total** (~3 h ligado) | **~US$ 1** |

Um cuidado no destroy: o NLB público do Argo CD foi criado **de dentro do cluster**, pelo LB Controller, e não
pelo Terraform. Apague o Service dele **antes** do `terraform destroy`. Se não, ele fica órfão e cobrando.

## Como reproduzir

```bash
cd terraform && terraform init && terraform apply && cd ..
./scripts/configure.sh            # preenche conta, VPC, IPs e repo nos YAMLs
git add k8s && git commit -m "configura conta" && git push
./scripts/bootstrap.sh            # instala o Argo CD; ele instala todo o resto
curl "$(terraform -chdir=terraform output -raw hello_url)"
```

O README tem o passo a passo completo, e a pasta `docs/` tem a arquitetura detalhada (com diagrama para o
draw.io), o papel de cada Application do Argo CD e o relatório de tempos e custos.

## Para continuar estudando

- **EKS Pod Identity**, a alternativa mais nova ao IRSA para dar identidade AWS a pods.
- **`ClusterSecretStore`** para compartilhar a configuração entre namespaces, e quando **não** usar.
- **`PushSecret`**, o caminho inverso: do Kubernetes para a AWS.
- **Webhook do GitHub no Argo CD**, para o sync ser imediato em vez de esperar o polling.
- **Rotação automática** do Secrets Manager com Lambda, combinada com o Reloader.

A maior lição desta POC: **não confie nos cards verdes**. `Synced` e `Healthy` respondem a perguntas
diferentes, e nenhuma delas é "o valor certo chegou no meu processo?". Para essa, você precisa olhar os três laços.

Bons estudos! 🚀
