#!/usr/bin/env bash
# Instala o Argo CD no EKS e entrega o resto para ele (app-of-apps).
# Rode da raiz do repositório depois do "terraform apply":
#   ./scripts/bootstrap.sh
set -euo pipefail

ARGOCD_VERSION="v3.6.7"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TF="$ROOT/terraform"

region="$(terraform -chdir="$TF" output -raw region)"
cluster="$(terraform -chdir="$TF" output -raw cluster_name)"

echo ">> kubeconfig para $cluster ($region)"
aws eks update-kubeconfig --region "$region" --name "$cluster"

if grep -rqE "<(AWS_ACCOUNT_ID|VPC_ID|EIP_ALLOCATION_IDS|SEU_IP|GITHUB_REPO)>" "$ROOT/k8s"; then
  echo "!! Há placeholders em k8s/. Rode ./scripts/configure.sh, faça commit e push, e rode de novo." >&2
  exit 1
fi

REPO_URL="$(awk '/repoURL:/ {print $2; exit}' "$ROOT/k8s/argocd/root-app.yaml")"
# Repositório público (https://...): o Argo CD lê sem credencial.
# Fork privado: troque os repoURL para git@github.com:<owner>/<repo>.git e exporte
# ARGOCD_DEPLOY_KEY com o caminho da chave privada de uma deploy key SOMENTE LEITURA.
DEPLOY_KEY="${ARGOCD_DEPLOY_KEY:-}"

echo ">> Instalando Argo CD $ARGOCD_VERSION (manifesto oficial)"
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -n argocd --server-side --force-conflicts \
  -f "https://raw.githubusercontent.com/argoproj/argo-cd/${ARGOCD_VERSION}/manifests/install.yaml"
kubectl -n argocd rollout status deploy/argocd-server --timeout=5m
kubectl -n argocd rollout status deploy/argocd-repo-server --timeout=5m

if [ -n "$DEPLOY_KEY" ]; then
  echo ">> Credencial do repositório (Secret com a label argocd.argoproj.io/secret-type=repository)"
  kubectl -n argocd create secret generic repo-eks-external-secrets-demo \
    --from-literal=type=git \
    --from-literal=url="$REPO_URL" \
    --from-file=sshPrivateKey="$DEPLOY_KEY" \
    --dry-run=client -o yaml | kubectl apply -f -
  kubectl -n argocd label secret repo-eks-external-secrets-demo argocd.argoproj.io/secret-type=repository --overwrite
else
  echo ">> Sem ARGOCD_DEPLOY_KEY: repositório público, sem credencial"
fi

echo ">> App-of-apps"
kubectl apply -n argocd -f "$ROOT/k8s/argocd/root-app.yaml"

echo
echo "Senha do admin do Argo CD:"
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
echo "UI: kubectl -n argocd port-forward svc/argocd-server 8443:443  ->  https://localhost:8443"
echo "Teste: curl $(terraform -chdir="$TF" output -raw hello_url)"
