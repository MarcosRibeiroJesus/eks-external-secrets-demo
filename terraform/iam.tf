# ---------------------------------------------------------------------------
# IRSA: como o ESO prova para a AWS que pode ler as secrets
#
# 1. O SecretStore aponta para a ServiceAccount "hello-api-secrets-reader"
#    (auth.jwt.serviceAccountRef).
# 2. O controller do ESO pede ao Kubernetes um token JWT dessa SA (TokenRequest).
# 3. Com esse token, chama sts:AssumeRoleWithWebIdentity na role abaixo.
# 4. A trust policy só aceita tokens do OIDC do cluster com
#    sub = system:serviceaccount:<namespace>:<sa>.
# 5. A role só pode ler as duas secrets deste projeto.
# ---------------------------------------------------------------------------

locals {
  oidc_issuer = replace(module.eks.cluster_oidc_issuer_url, "https://", "")
}

data "aws_iam_policy_document" "eso_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [module.eks.oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_issuer}:sub"
      values   = ["system:serviceaccount:${var.app_namespace}:${var.eso_service_account}"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_issuer}:aud"
      values   = ["sts.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "eso" {
  name               = "${var.project}-external-secrets"
  assume_role_policy = data.aws_iam_policy_document.eso_trust.json
}

data "aws_iam_policy_document" "eso_read_secrets" {
  statement {
    sid = "ReadOnlyTheseSecrets"
    actions = [
      "secretsmanager:GetSecretValue",
      "secretsmanager:DescribeSecret",
    ]
    resources = [
      aws_secretsmanager_secret.db_credentials.arn,
      aws_secretsmanager_secret.api_key.arn,
    ]
  }
}

resource "aws_iam_role_policy" "eso_read_secrets" {
  name   = "read-${var.project}-secrets"
  role   = aws_iam_role.eso.id
  policy = data.aws_iam_policy_document.eso_read_secrets.json
}

# ---------------------------------------------------------------------------
# IRSA do AWS Load Balancer Controller: registra os IPs dos pods no
# Target Group do NLB (via TargetGroupBinding).
# ---------------------------------------------------------------------------
module "lb_controller_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts"
  version = "~> 6.0"

  name                                   = "${var.project}-aws-lb-controller"
  use_name_prefix                        = false
  attach_load_balancer_controller_policy = true

  oidc_providers = {
    this = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["kube-system:aws-load-balancer-controller"]
    }
  }
}
