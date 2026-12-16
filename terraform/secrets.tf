# ---------------------------------------------------------------------------
# As duas secrets que o External Secrets Operator (ESO) vai ler.
#
#  1) hello-api/db-credentials -> JSON {"username": "...", "password": "..."}
#     O ExternalSecret lê cada campo com remoteRef.property.
#  2) hello-api/api-key        -> texto simples
#     O ExternalSecret lê o valor inteiro (sem property).
#
# O Terraform só cria o valor inicial. ignore_changes deixa você rotacionar
# o valor pelo console/CLI sem que o próximo apply volte o valor antigo.
# Atenção: o valor inicial fica no state do Terraform. Proteja o state.
# ---------------------------------------------------------------------------

resource "random_password" "db" {
  length  = 32
  special = false
}

resource "random_password" "api_key" {
  length  = 40
  special = false
}

resource "aws_secretsmanager_secret" "db_credentials" {
  name                    = "${var.project}/db-credentials"
  description             = "Credenciais de banco (demo) consumidas via External Secrets"
  recovery_window_in_days = var.secret_recovery_window_days
}

resource "aws_secretsmanager_secret_version" "db_credentials" {
  secret_id = aws_secretsmanager_secret.db_credentials.id
  secret_string = jsonencode({
    username = "app_user"
    password = random_password.db.result
  })

  lifecycle {
    ignore_changes = [secret_string]
  }
}

resource "aws_secretsmanager_secret" "api_key" {
  name                    = "${var.project}/api-key"
  description             = "API key (demo) consumida via External Secrets"
  recovery_window_in_days = var.secret_recovery_window_days
}

resource "aws_secretsmanager_secret_version" "api_key" {
  secret_id     = aws_secretsmanager_secret.api_key.id
  secret_string = random_password.api_key.result

  lifecycle {
    ignore_changes = [secret_string]
  }
}
