# Laboratório local (kind): sync travado do ExternalSecret

Reproduz, sem AWS e sem custo, o problema de produção: a pipeline atualiza o ExternalSecret no Git,
o Argo CD fica **OutOfSync** e não aplica a mudança, mesmo com `automated`, `prune` e `selfHeal`.

Ambiente da execução (16/12/2026): kind v0.33 (Kubernetes 1.37), Argo CD v3.6.7, ESO **0.9.20**
(chart oficial), `SecretStore` com o provider `fake` no lugar do Secrets Manager.
Os manifests seguem o padrão de produção: `v1beta1`, `refreshInterval: 30m`, `creationPolicy: Owner`,
`IgnoreExtraneous`, `template` e **sem** `conversionStrategy`/`decodingStrategy`/`metadataPolicy`.

## Subir

```bash
kind create cluster --config labs/kind/kind-config.yaml
kubectl create namespace argocd
kubectl apply -n argocd --server-side -f https://raw.githubusercontent.com/argoproj/argo-cd/v3.6.7/manifests/install.yaml
helm repo add external-secrets https://charts.external-secrets.io
helm install external-secrets external-secrets/external-secrets --version 0.9.20 \
  -n external-secrets --create-namespace --set installCRDs=true --wait
kubectl apply -f labs/kind/argocd-app.yaml     # aponte repoURL/targetRevision para o seu fork
```

Para simular uma falha de apply, derrube o webhook de validação do ESO
(`failurePolicy: Fail`, então todo apply de ExternalSecret é recusado enquanto ele estiver fora):

```bash
kubectl -n external-secrets scale deploy external-secrets-webhook --replicas=0   # derruba
kubectl -n external-secrets scale deploy external-secrets-webhook --replicas=1   # volta
```

Apagar tudo: `kind delete cluster --name eso-lab`.

## Resultados

| # | Cenário | O que aconteceu |
|---|---|---|
| 0 | Linha de base | Synced/Healthy. O API server preenche `conversionStrategy: Default`, `decodingStrategy: None`, `metadataPolicy: None` e `mergePolicy: Replace` no objeto vivo. Com nada mudando, **não** aparecem no diff do Argo CD 3.6. |
| 7 | Pipeline muda uma `key` e cria um ExternalSecret novo com o webhook fora por ~2,5 min | Operação `Running`, app OutOfSync. O diff do recurso alterado mostra os campos padrão junto com a `key` (o bloco inteiro do `remoteRef` aparece); o recurso novo aparece só com `key`/`secretKey`, igual à produção. Webhook de volta → o Argo CD aplicou sozinho na 5ª tentativa. |
| 8 | Mesma mudança com o webhook fora por **5 min** | Depois de 5 tentativas (~5 min) a operação ficou `Failed`. Com o webhook de volta, **continuou OutOfSync** (observado por 4 min). Log: `Skipping auto-sync: failed previous sync attempt to [7b53a4d] and will not retry`. |
| 8b | Sync manual de **só dois** ExternalSecrets | Funcionou e, como a última operação passou a ser bem-sucedida, o sync automático voltou a rodar e aplicou o novo também. |
| 8c | Correção: `retry: {limit: -1, refresh: true}` e a mesma queda de 5 min | A operação seguiu em `Running`; ~2,5 min depois de o webhook voltar, ficou **Synced** sozinha. |
| 9 | Application filha **dentro da mesma app**, com `sync-wave: "-3"` | Linha de base Synced. A filha não gera diff na mãe enquanto a definição dela no Git não muda. |
| 9a | A pipeline quebra a filha (imagem inexistente) e muda uma `key` do ExternalSecret, no mesmo commit | Filha `Degraded`, mas a mãe **aplicou o ExternalSecret normalmente**: sem configuração extra, o Argo CD não avalia a saúde de uma `Application`. |
| 9b | Igual ao 9a, com o **health check de `Application`** ligado no `argocd-cm` (trecho da documentação, comum em app-of-apps) | A mãe ficou presa na wave `-3`: `waiting for healthy state of argoproj.io/Application/eso-lab-child`. O ExternalSecret da wave 1 **nunca foi aplicado**. A filha voltou a `Healthy` → a mãe concluiu em 1 min (havia `retry`). |
| 9c | Igual ao 9b, **sem `retry`** na mãe (padrão de produção) | Depois das 5 tentativas implícitas (~6 min) a mãe ficou `Failed`. A filha foi corrigida **sem commit** (causa externa resolvida) e ficou `Healthy`, mas a mãe continuou OutOfSync por 5 min, com `will not retry`, até um sync manual. |

## O que isso explica

1. **Sem `retry` no `syncPolicy`, o Argo CD não fica sem tentar: ele usa um retry implícito de 5**
   (`RetryStrategy{Limit: 5}` no `appcontroller.go`, presente desde a 2.8, com backoff padrão).
   Se a causa da falha durar mais que isso, ele **desiste daquela revisão** e só tenta de novo com um
   commit novo ou um sync manual. `selfHeal` não muda isso.
2. **Um recurso que falha derruba a operação inteira.** Os outros recursos da mesma wave podem nem ser
   aplicados. Por isso o ExternalSecret novo não chegou ao cluster.
3. **Sync-wave não ajuda, e pode piorar:** a falha não é de ordem; é a revisão marcada como já tentada.
   No cenário 9, a wave `-3` coloca a Application filha **antes** do ExternalSecret. Com o health check de
   `Application` ligado, qualquer filha que não fique Healthy segura a mãe inteira, e o ExternalSecret
   nem chega a ser aplicado.
4. **Os campos padrão no diff** só aparecem aqui quando há outra mudança real no mesmo bloco. Se em
   produção eles aparecem em recursos que não mudaram, é diff do lado do cliente de uma versão mais antiga
   do Argo CD: declare os três campos no template ou use `ServerSideDiff=true`.

## Como confirmar em produção

```bash
kubectl -n argocd get application <app> -o jsonpath='{.status.operationState.phase} retry={.status.operationState.retryCount}{"\n"}{.status.conditions}{"\n"}'
kubectl -n argocd logs statefulset/argocd-application-controller | grep '<app>' | grep 'will not retry'
```

```bash
# Há health check de Application? (cenário 9)
kubectl -n argocd get cm argocd-cm -o jsonpath='{.data.resource\.customizations\.health\.argoproj\.io_Application}'
# A mensagem da operação cita uma Application filha?
kubectl -n argocd get application <app> -o jsonpath='{.status.operationState.message}'
```

`Failed` + `SyncError: Failed last sync attempt to [...]` + `will not retry` = este cenário.
Se a mensagem anterior era `waiting for healthy state of argoproj.io/Application/<filha>`, a causa é a filha
(cenário 9): veja por que ela não está Healthy.

**Correções do cenário 9**, da mais simples para a mais estrutural:
1. `retry` com `limit: -1` na mãe, para ela continuar tentando enquanto a filha se recupera.
2. Tirar a filha da frente: wave **maior** que a dos ExternalSecrets, ou a filha em outra Application.
3. Se a mãe não precisa esperar a filha, não usar o health check de `Application`.
A mensagem do `SyncError` diz qual recurso falhou e por quê (webhook, validação, RBAC).
