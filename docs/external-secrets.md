# External Secrets + Argo CD + EKS: como funciona e por que fica OutOfSync

## 1. A ideia em uma frase

O Git guarda **onde** a secret está e **como** buscá-la, nunca o valor.
O Argo CD aplica esse "pedido" no cluster. O External Secrets Operator (ESO) busca o valor
na AWS e cria um `Secret` comum do Kubernetes, que o pod consome.

```
 Git (k8s/apps/hello-api)                       AWS
 ┌────────────────────────┐                     ┌──────────────────────────────┐
 │ ServiceAccount (IRSA)  │                     │ Secrets Manager              │
 │ SecretStore            │                     │  hello-api/db-credentials    │
 │ ExternalSecret         │                     │  hello-api/api-key           │
 └──────────┬─────────────┘                     └──────────────▲───────────────┘
            │ (1) Argo CD aplica                               │ (3) GetSecretValue
            ▼                                                  │     com a role IRSA
 ┌──────────────────────────── EKS ─────────────────────────────┼──────────────┐
 │  ExternalSecret ──(2) ESO controller reconcilia─────────────┘               │
 │        │                                                                    │
 │        └──(4) cria/atualiza──► Secret "hello-api-secrets" (dono: ESO)       │
 │                                        │                                    │
 │                                        └──(5) envFrom──► Pod hello-api      │
 └─────────────────────────────────────────────────────────────────────────────┘
```

São **três laços independentes**. Quase todo "não sincroniza" é confundir um com o outro:

| Laço | Quem faz | De → Para | Quando roda |
|---|---|---|---|
| A | Argo CD | Git → objeto `ExternalSecret` no cluster | commit novo (polling ~3 min ou webhook) |
| B | ESO | Secrets Manager → `Secret` do Kubernetes | a cada `refreshInterval`, ou quando o `ExternalSecret` muda |
| C | Kubernetes | `Secret` → variáveis de ambiente do pod | **só quando o pod (re)inicia** |

O Argo CD **não** lê a AWS e **não** gerencia o `Secret` final. Ele só cuida do laço A.

## 2. Os objetos e os parâmetros obrigatórios

### 2.1 ServiceAccount com IRSA ([serviceaccounts.yaml](../k8s/apps/hello-api/serviceaccounts.yaml))

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: hello-api-secrets-reader
  annotations:
    eks.amazonaws.com/role-arn: arn:aws:iam::<conta>:role/hello-api-external-secrets
```

A role ([terraform/iam.tf](../terraform/iam.tf)) tem uma trust policy que só aceita o token
`system:serviceaccount:hello-api:hello-api-secrets-reader`. A policy só libera
`GetSecretValue`/`DescribeSecret` nas duas secrets deste projeto.

### 2.2 SecretStore ([secretstore.yaml](../k8s/apps/hello-api/secretstore.yaml))

"Onde estão as secrets e como autenticar."

| Campo | Obrigatório? | Valor |
|---|---|---|
| `apiVersion` | sim | `external-secrets.io/v1`. No ESO 2.x o `v1beta1` **não é servido**. |
| `spec.provider.aws.service` | **sim** | `SecretsManager`, `ParameterStore` ou `CertificateManager` |
| `spec.provider.aws.region` | **sim** | `us-east-1` |
| `spec.provider.aws.auth.jwt.serviceAccountRef.name` | não\* | SA com a anotação IRSA |

\* Sem `auth`, o ESO usa a identidade do **próprio pod do controller** (IRSA ou Pod Identity
do controller). Funciona, mas qualquer namespace que use esse store herda o mesmo acesso.
Com `serviceAccountRef`, cada namespace usa a própria role.

`SecretStore` é namespaced. `ClusterSecretStore` é igual, mas serve o cluster todo; nesse caso
`serviceAccountRef` também precisa de `namespace`.

### 2.3 ExternalSecret ([externalsecret.yaml](../k8s/apps/hello-api/externalsecret.yaml))

"O que buscar e qual `Secret` criar."

| Campo | Obrigatório? | Default | Comentário |
|---|---|---|---|
| `spec.secretStoreRef.name` | **sim** | — | nome do SecretStore |
| `spec.secretStoreRef.kind` | não | `SecretStore` | ou `ClusterSecretStore` |
| `spec.data[].secretKey` | **sim** | — | chave dentro do `Secret` do Kubernetes |
| `spec.data[].remoteRef.key` | **sim** | — | **nome** da secret na AWS (não o ARN com sufixo) |
| `spec.data[].remoteRef.property` | não | — | campo do JSON. Sem ele, vem o valor inteiro. |
| `spec.target.name` | não | `metadata.name` | nome do `Secret` gerado |
| `spec.target.creationPolicy` | não | `Owner` | `Owner`: o ESO é dono e o `Secret` é apagado junto |
| `spec.target.deletionPolicy` | não | `Retain` | o que fazer se a secret sumir na AWS |
| `spec.refreshInterval` | não | `1h` | **`0` desliga a atualização** |
| `spec.refreshPolicy` | não | — | `Periodic`, `CreatedOnce` ou `OnChange` |

`spec.dataFrom` é a alternativa a `data`: `extract` traz todas as chaves de um JSON de uma vez,
e `find` busca várias secrets por nome ou tag. Em vez de `GetSecretValue`, precisa de `ListSecrets`.

### 2.4 Como conferir que está funcionando

```bash
kubectl -n hello-api get secretstore,externalsecret
# NAME                                     STATUS   READY
# secretstore/aws-secrets-manager          Valid    True
# externalsecret/hello-api-secrets         SecretSynced   True

kubectl -n hello-api describe externalsecret hello-api-secrets   # Events mostram erro de IAM, chave inexistente etc.
kubectl -n hello-api get secret hello-api-secrets -o jsonpath='{.data}' | jq 'keys'
```

## 3. O problema: o CI atualiza, mas o ExternalSecret não sincroniza e o Argo CD fica OutOfSync

### 3.1 Primeiro, separe os sintomas

```bash
# Laço A: o Argo CD viu o commit? Qual diferença ele enxerga?
argocd app get hello-api --refresh          # Sync Status, Health, Revision (é o SHA do commit do CI?)
argocd app diff hello-api                   # O QUE exatamente está diferente
argocd app get hello-api -o json | jq '.status.operationState | {phase, message}'   # último sync falhou?

# Laço B: o ESO buscou de novo?
kubectl -n hello-api get externalsecret hello-api-secrets \
  -o jsonpath='{.status.refreshTime}{"  "}{.status.conditions[*].reason}{"\n"}'

# Laço C: o pod tem o valor novo? (/hello mostra a impressão digital)
curl -s "$(terraform -chdir=terraform output -raw hello_url)" | jq .secrets
```

Leia o resultado assim:

- O `argocd app diff` mostra só campos que você **não escreveu** (`conversionStrategy`,
  `decodingStrategy`, `metadataPolicy`, `deletionPolicy`, `refreshInterval: 1h0m0s` em vez de `1h`...):
  é a **causa 1**.
- A revision do Argo CD **não** é o commit do CI: é a **causa 5**.
- `operationState.phase = Failed`: a **causa 2** ou a **causa 6**.
- O diff aponta um `Secret`, não o `ExternalSecret`: a **causa 3**.
- O Argo CD está `Synced`, mas o valor do pod é antigo: as **causas 4 e 7**. Isso não é problema do Argo CD.

### 3.2 Causas e correções

**Causa 1: "diff fantasma" de defaults (ESO antigo, `v1beta1`).**
Você aplica o `ExternalSecret` sem alguns campos. O API server preenche os defaults do CRD e o
Argo CD vê diferença entre o Git e o objeto vivo. Dentro de listas (`spec.data[]`), a lista inteira
é comparada, então um default em `remoteRef` deixa o app OutOfSync. Com `selfHeal`, o app entra em
loop de sync. Isso acontecia no ESO com `v1beta1`, cujo CRD tem `conversionStrategy: Default` dentro de
`remoteRef`.
**Testado nesta POC (ESO 2.15, `v1`): não acontece mais.** Com um ExternalSecret mínimo, o servidor
só preenche `target.creationPolicy` e `target.deletionPolicy`. Os dois estão num objeto, não numa lista,
e o diff do Argo CD não reclama. Se o seu ambiente produtivo roda ESO < 0.16 ou ainda usa `v1beta1`,
esta continua sendo uma causa provável.

Correção, em ordem de preferência:
1. Diff no servidor, que já considera os defaults (Argo CD ≥ 2.10):
   ```yaml
   metadata:
     annotations:
       argocd.argoproj.io/compare-options: ServerSideDiff=true
   spec:
     syncPolicy:
       syncOptions: [ServerSideApply=true]
   ```
   Para ligar em todos os apps: `controller.diff.server.side: "true"` no `argocd-cmd-params-cm`.
2. Escrever os defaults no YAML do Git, como em [externalsecret.yaml](../k8s/apps/hello-api/externalsecret.yaml).
3. Último recurso: `ignoreDifferences`.
   ```yaml
   ignoreDifferences:
     - group: external-secrets.io
       kind: ExternalSecret
       jqPathExpressions:
         - .spec.data[]?.remoteRef.conversionStrategy
         - .spec.data[]?.remoteRef.decodingStrategy
         - .spec.data[]?.remoteRef.metadataPolicy
         - .spec.target.deletionPolicy
   syncPolicy:
     syncOptions: [RespectIgnoreDifferences=true]
   ```
   Sem `RespectIgnoreDifferences=true`, o campo é ignorado no diff, mas o sync ainda o sobrescreve.

**Causa 2: `apiVersion` antigo depois de atualizar o ESO.**
No ESO 2.x, `external-secrets.io/v1beta1` não é servido (só com `crds.unsafeServeV1Beta1`, que
vai ser removido). Um manifesto com `v1beta1` faz o sync falhar com
`no matches for kind "ExternalSecret" in version ...` e o app fica OutOfSync. Correção: trocar
para `external-secrets.io/v1` no Git. Nos campos usados aqui, a estrutura é a mesma.

**Causa 3: o `Secret` gerado pelo ESO aparece como recurso do Argo CD.**
- Se o `Secret` também está no Git (ou num chart), o ESO e o Argo CD brigam pelo mesmo objeto.
  Correção: tire o `Secret` do Git, porque quem cria é o ESO (`creationPolicy: Owner`).
- Com rastreamento por **label** (padrão no Argo CD 2.x), o `Secret` pode herdar a label
  `app.kubernetes.io/instance` do `ExternalSecret`. O Argo CD passa a achar que é dele, mas não está
  no Git: aparece "requires pruning" e o app fica OutOfSync. Com `prune` ligado, ele pode até apagar
  o `Secret`. Correção: rastrear por anotação (padrão no Argo CD 3.x):
  ```yaml
  # ConfigMap argocd-cm
  data:
    application.resourceTrackingMethod: annotation
  ```

**Causa 4: o ESO não busca de novo.**
- `refreshInterval: 0` ou `refreshPolicy: CreatedOnce`: o valor é buscado uma vez e nunca mais.
- `refreshPolicy: OnChange`: só busca quando o `ExternalSecret` muda no Git. Rotacionar na AWS não dispara nada.
- Forçar agora: `kubectl -n hello-api annotate externalsecret hello-api-secrets force-sync=$(date +%s) --overwrite`.
  Fazer isso dentro do CI cria drift no Argo CD. Prefira um `refreshInterval` curto.

**Causa 5: o Argo CD não vê o commit do CI.**
- O CI fez commit em outro branch ou path (`targetRevision` e `path` da Application).
- Tag reaproveitada (`latest`, `1.0` mutável): o Git não muda, então não há nada para sincronizar.
  O ECR deste projeto usa tags `IMMUTABLE` para impedir isso.
- O Argo CD só faz polling a cada ~3 min (`timeout.reconciliation`). Configure o webhook do Git ou
  rode `argocd app get hello-api --hard-refresh`.
- O CI rodou `kubectl apply` direto no cluster em vez de commit no Git. O Argo CD trata isso como
  drift e, com `selfHeal`, desfaz a mudança.

**Causa 6: o sync falha no webhook do ESO ou por causa da ordem.**
- O webhook do ESO valida o `ExternalSecret`. Se o pod do webhook estiver fora, ou o campo for
  inválido, o sync falha. Veja `operationState.message`.
- Na primeira instalação, o CRD ainda não existe. Use `sync-wave` e `retry`
  (feito em [hello-api.yaml](../k8s/argocd/platform/hello-api.yaml)).
- O **app do ESO** fica OutOfSync porque o cert-controller injeta `caBundle` nos webhooks e CRDs.
  Isso deixa o app de plataforma sempre amarelo e esconde o problema real.
  Correção: `ignoreDifferences` em [external-secrets.yaml](../k8s/argocd/platform/external-secrets.yaml).
  O KEDA tem o mesmo problema no `APIService`.
- Charts que geram certificado com `genCA` no template (aws-load-balancer-controller sem
  cert-manager, por exemplo). O Argo CD roda `helm template`, que gera outra CA a cada render.
  O Secret de TLS e o `caBundle` do webhook podem vir de renders diferentes e o sync falha com
  `x509: certificate signed by unknown authority`. **Aconteceu nesta POC.** A correção foi
  instalar o cert-manager e usar `enableCertManager: true`
  ([cert-manager.yaml](../k8s/argocd/platform/cert-manager.yaml)).

**Causa 7: o `Secret` mudou, mas o pod não.**
Variáveis de ambiente (`envFrom`) são lidas quando o container sobe. O ESO atualiza o `Secret`,
mas o pod continua com o valor antigo até reiniciar. Opções:
- [Stakater Reloader](https://github.com/stakater/Reloader): anotação
  `reloader.stakater.com/auto: "true"` no Deployment, que faz rollout quando o `Secret` muda.
- Montar como volume. O kubelet atualiza o arquivo em ~1 min, mas o app precisa reler.
- `kubectl -n hello-api rollout restart deploy/hello-api`.

**Bônus (KEDA + Argo CD):** `spec.replicas` no Deployment faz o Argo CD brigar com o HPA criado pelo
KEDA. Tire `replicas` do Git ou ignore `/spec/replicas`.

### 3.3 Checklist para o ambiente de produção

1. `argocd app diff <app>`: quais campos aparecem?
2. `apiVersion` dos ExternalSecret/SecretStore = `external-secrets.io/v1`?
3. `ServerSideDiff=true` + `ServerSideApply=true` na Application?
4. O `Secret` gerado **não** está no Git? Tracking por **annotation**?
5. `refreshInterval` > 0 e `refreshPolicy` coerente?
6. O CI faz commit no branch/path que a Application observa, com tag nova?
7. O app do ESO/KEDA está OutOfSync por `caBundle`?
8. O pod reinicia quando o `Secret` muda?
9. `argocd app get <app>`: o **último sync** (`operationState`) falhou? Health `Healthy` e
   ESO `SecretSynced` **não** provam que a mudança chegou, porque o objeto antigo continua funcionando.

Script pronto: `./scripts/eso-diagnose.sh <app> <namespace> <externalsecret>`.

## 4. Laboratório: reproduções feitas nesta POC

Application `eso-lab` ([eso-lab.yaml](../k8s/argocd/platform/eso-lab.yaml)), **sem** ServerSideDiff nem
ServerSideApply e com `selfHeal`, como é comum em produção. Cada cenário foi um commit em
`k8s/labs/eso-outofsync`, simulando a pipeline. Ambiente: Argo CD 3.6.7, ESO 2.15.0, EKS 1.34.

| # | O que a pipeline mudou | Argo CD | ExternalSecret no cluster | Reproduz o sintoma? |
|---|---|---|---|---|
| 0 | ExternalSecret mínimo (só obrigatórios) | `Synced`, diff vazio | criado | — (prova que ESO 2.x não gera diff de defaults) |
| 1 | Nova chave, mas `apiVersion: external-secrets.io/v1beta1` | **OutOfSync**, sync em retry: `failed to discover server resources for group version external-secrets.io/v1beta1` | **não muda** (generation 1); Health `Healthy`, ESO `SecretSynced` | **Sim** |
| 2 | `Secret` gerado também versionado no Git (placeholder) | `Synced` (**falso**) | o ESO sobrescreve o valor e copia as anotações do ExternalSecret, inclusive `last-applied-configuration` e `tracking-id`, para o Secret | Não, e é pior: o erro fica escondido |
| 2b | `Secret` removido do Git (`prune: true`) | `Synced` | Secret **não** é apagado: o `tracking-id` copiado aponta para o ExternalSecret | — |
| 3 | `secretKey` duplicado (`DB_USERNAME` duas vezes) | **OutOfSync**, sync em retry: `admission webhook "validate.externalsecret.external-secrets.io" denied the request: duplicate secretKey found` | **não muda**; Health `Healthy`, ESO `SecretSynced` | **Sim** |
| 4 | `refreshInterval: "0"` (o webhook aceita) | `Synced` | rotação na AWS **não chega** ao Secret; o `hello-api` (refresh 1m) recebeu em 71 s | Sim, a metade "não sincroniza" |
| 5a | Tracking por **label** (`application.resourceTrackingMethod: label`) + `creationPolicy: Owner` | `Synced` | a label `app.kubernetes.io/instance` é copiada para o Secret, mas nada acontece: o Secret tem `ownerReference` e o Argo CD o trata como filho | Não. O `Owner` protege. |
| 5b | Tracking por **label** + `creationPolicy: Orphan` | alterna `OutOfSync` → `Synced` a cada minuto | **o Argo CD apaga o Secret** (`status: 'Pruned'` no log do controller, 4 vezes em 4 min) e o ESO recria a cada `refreshInterval`; o ESO segue dizendo `SecretSynced` | **Sim, e é o pior caso:** o Secret quase não existe |

Outras mudanças que o webhook ou o schema do ESO 2.15 recusam e que, vindas da pipeline, geram o mesmo
"OutOfSync com sync falhando" do cenário 3. Todas foram testadas com `kubectl apply --dry-run=server`:
- `data: []` sem `dataFrom` → `either data or dataFrom should be specified`
- `extract` e `find` no mesmo item de `dataFrom` → `extract, find, or generatorRef cannot be set at the same time`
- `creationPolicy: Merge` + `deletionPolicy: Delete` → `deletionPolicy=Delete must not be used when the controller doesn't own the secret`
- `secretKey` com espaço ou `/` → falha no schema (`should match '^[-._a-zA-Z0-9]+$'`)
- `template.engineVersion: v1` → `supported values: "v2"`

**O que fica de lição para o ambiente produtivo:**
1. Nos cenários 1 e 3, o Argo CD **mostra a causa** em `operationState.message`, mas a interface destaca
   "OutOfSync" e o Health continua verde. Olhe a mensagem do último sync, não só o status.
2. Valide os manifests **antes** do commit da pipeline, com o servidor de verdade:
   `kubectl apply --dry-run=server -f <manifests>` contra um cluster com a mesma versão do ESO. Esse passo pega os cenários 1 e 3.
3. **Tracking por label só quebra junto com Secret sem dono** (cenário 5). O ESO copia labels e anotações do
   ExternalSecret para o Secret. Com rastreamento por label (padrão do Argo CD 2.x), o Secret ganha a label
   `app.kubernetes.io/instance` da Application. Se ele tem `ownerReference` (`creationPolicy: Owner`), o Argo CD
   o trata como filho e nada acontece (5a). Se não tem (`Orphan`, `Merge`), o Argo CD o trata como recurso dele,
   fora do Git, e com `prune` o apaga a cada ciclo do ESO (5b).
   Correções, qualquer uma basta:
   - tracking por anotação: `application.resourceTrackingMethod: annotation` no `argocd-cm`, padrão do 3.x;
   - `creationPolicy: Owner`;
   - no ExternalSecret, `target.template.metadata.annotations: {argocd.argoproj.io/compare-options: IgnoreExtraneous}`
     e `argocd.argoproj.io/sync-options: Prune=false`, que o ESO aplica ao Secret (*não testado nesta POC*).

   Para conferir na produção: `argocd app get <app>` mostrando um `Secret` com `requiresPruning`, ou
   `kubectl logs` do `argocd-application-controller` com `status: 'Pruned'` para o Secret.

### 4.1 E o `sync-wave`?

`argocd.argoproj.io/sync-wave` só muda **a ordem em que o Argo CD aplica os recursos dentro de um sync**.
Nenhum dos cenários acima é problema de ordem:

| Cenário | Onde falha | sync-wave ajuda? |
|---|---|---|
| 1 (`v1beta1`), 3 (webhook) | o apply é recusado | Não: falha em qualquer onda |
| 4 (`refreshInterval: 0`) | depois do sync | Não |
| 5b (label + Orphan) | o prune roda **no fim** do sync, depois de todas as ondas | Não |
| diff de defaults | na comparação | Não |

Quando ele ajuda: ExternalSecret aplicado antes do SecretStore ou do CRD, ou Deployment subindo antes do Secret
existir. Nesse caso, ExternalSecret numa onda anterior à do Deployment.

Quando ele **piora**:
- O Argo CD espera cada onda ficar `Healthy` antes da próxima, e tem health check embutido para
  `ExternalSecret`, que só fica `Healthy` com `SecretSynced`. Um ExternalSecret com erro na onda `-3` **trava o
  sync** (`waiting for healthy state of external-secrets.io/ExternalSecret/...`), e o Deployment não é aplicado.
- `-3` só no ExternalSecret, com o SecretStore na onda `0`: o ExternalSecret vai antes do próprio store.
- Ondas não atravessam Applications. Se o store ou o ESO está em outra Application, não há espera entre elas.
  Num app-of-apps, o Argo CD não espera a filha ficar saudável sem um health check customizado de `Application`.
- A anotação nova também é uma mudança no Git. Se o apply falha por outro motivo, o app continua `OutOfSync`.

Diagnóstico:
```bash
argocd app get <app> -o json | jq '.status.operationState | {phase, message,
  falhas: [.syncResult.resources[]? | select(.status!="Synced") | {kind,name,status,message}]}'
```
- `denied the request`, `v1beta1`, `no matches for kind` → erro de apply (cenários 1 e 3). Corrija o manifesto.
- `waiting for healthy state of ... ExternalSecret` → a onda está segurando. Veja `kubectl describe externalsecret`.
- `Succeeded`, mas o app continua `OutOfSync` → diff ou tracking. Rode `argocd app diff` e procure `requiresPruning`.
