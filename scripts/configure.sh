#!/usr/bin/env bash
# Preenche os placeholders dos YAMLs com os valores da SUA conta e do SEU fork.
# Rode da raiz do repositório depois do "terraform apply" e antes do bootstrap.sh:
#   ./scripts/configure.sh
#   git add k8s && git commit -m "configura conta" && git push
#
# Por que commitar? O Argo CD lê o Git, não a sua máquina. Os valores precisam estar no repositório.
# Nenhum deles é segredo (ID da conta, ARNs de roles, IDs de VPC/EIP), mas se você não quiser
# publicá-los, use um fork privado (veja "Fork privado" no README).
#
# Placeholders: <AWS_ACCOUNT_ID> <VPC_ID> <EIP_ALLOCATION_IDS> <SEU_IP> <GITHUB_REPO>
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TF="$ROOT/terraform"

account_id="$(aws sts get-caller-identity --query Account --output text)"
vpc_id="$(terraform -chdir="$TF" output -raw vpc_id)"
eips="$(terraform -chdir="$TF" output -json argocd_eip_allocation_ids | tr -d '[]" \n')"
my_ip="${MY_IP:-$(curl -s --max-time 10 https://checkip.amazonaws.com)}"
# owner/repo a partir do remote "origin" (https ou ssh)
github_repo="${GITHUB_REPO:-$(git -C "$ROOT" remote get-url origin | sed -E 's#(git@github.com:|https://github.com/)##; s#\.git$##')}"

echo "conta=$account_id vpc=$vpc_id eips=$eips ip=$my_ip repo=$github_repo"

grep -rlE "<(AWS_ACCOUNT_ID|VPC_ID|EIP_ALLOCATION_IDS|SEU_IP|GITHUB_REPO)>" "$ROOT/k8s" | while read -r f; do
  sed -i \
    -e "s#<AWS_ACCOUNT_ID>#$account_id#g" \
    -e "s#<VPC_ID>#$vpc_id#g" \
    -e "s#<EIP_ALLOCATION_IDS>#$eips#g" \
    -e "s#<SEU_IP>#$my_ip#g" \
    -e "s#<GITHUB_REPO>#$github_repo#g" \
    "$f"
  echo "  preenchido: ${f#$ROOT/}"
done

echo
echo "Agora: git add k8s && git commit -m 'configura conta' && git push"
