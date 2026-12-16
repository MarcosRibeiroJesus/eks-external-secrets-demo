# Role que o GitHub Actions assume por OIDC (sem access key) para dar push no ECR.
# Só é criada quando github_repository é preenchido, por exemplo:
#   terraform apply -var 'github_repository=minha-org/eks-external-secrets-demo'

variable "github_repository" {
  description = "owner/repo do GitHub que roda o CI. Vazio = não cria a role."
  type        = string
  default     = ""
}

variable "github_oidc_sub_prefix" {
  description = <<-EOT
    Prefixo do claim "sub" do token OIDC. Repositórios com subject imutável usam
    "repo:<owner>@<owner_id>/<repo>@<repo_id>". Veja com:
      gh api repos/<owner>/<repo>/actions/oidc/customization/sub  (campo sub_claim_prefix)
    Vazio = formato antigo "repo:<owner>/<repo>".
  EOT
  type        = string
  default     = ""
}

variable "create_github_oidc_provider" {
  description = "false se a conta já tiver o provider token.actions.githubusercontent.com."
  type        = bool
  default     = true
}

locals {
  github_ci_enabled = var.github_repository != ""
  github_sub_prefix = var.github_oidc_sub_prefix != "" ? var.github_oidc_sub_prefix : "repo:${var.github_repository}"
}

resource "aws_iam_openid_connect_provider" "github" {
  count          = local.github_ci_enabled && var.create_github_oidc_provider ? 1 : 0
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_caller_identity" "current" {}

data "aws_iam_policy_document" "github_trust" {
  count = local.github_ci_enabled ? 1 : 0

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:oidc-provider/token.actions.githubusercontent.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["${local.github_sub_prefix}:ref:refs/heads/main"]
    }
  }
}

resource "aws_iam_role" "github_ci" {
  count              = local.github_ci_enabled ? 1 : 0
  name               = "${var.project}-github-ci"
  assume_role_policy = data.aws_iam_policy_document.github_trust[0].json
  depends_on         = [aws_iam_openid_connect_provider.github]
}

data "aws_iam_policy_document" "github_ci_ecr" {
  statement {
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:CompleteLayerUpload",
      "ecr:InitiateLayerUpload",
      "ecr:PutImage",
      "ecr:UploadLayerPart",
    ]
    resources = [aws_ecr_repository.app.arn]
  }
}

resource "aws_iam_role_policy" "github_ci_ecr" {
  count  = local.github_ci_enabled ? 1 : 0
  name   = "push-${var.project}-ecr"
  role   = aws_iam_role.github_ci[0].id
  policy = data.aws_iam_policy_document.github_ci_ecr.json
}

output "github_ci_role_arn" {
  description = "Vai no secret AWS_CI_ROLE_ARN do repositório."
  value       = local.github_ci_enabled ? aws_iam_role.github_ci[0].arn : null
}
