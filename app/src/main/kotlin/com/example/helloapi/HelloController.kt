package com.example.helloapi

import org.springframework.beans.factory.annotation.Value
import org.springframework.web.bind.annotation.GetMapping
import org.springframework.web.bind.annotation.RestController
import java.net.InetAddress
import java.security.MessageDigest
import java.time.Instant

/**
 * GET /hello, sem autenticação.
 *
 * Os valores chegam como variáveis de ambiente vindas do Secret
 * "hello-api-secrets", que o External Secrets cria a partir do Secrets Manager.
 * Nunca devolvemos o valor: só se foi carregado e uma impressão digital
 * (8 primeiros caracteres do SHA-256). Assim dá para ver se uma rotação
 * chegou ao pod sem vazar a secret.
 */
@RestController
class HelloController(
    @param:Value("\${DB_USERNAME:}") private val dbUsername: String,
    @param:Value("\${DB_PASSWORD:}") private val dbPassword: String,
    @param:Value("\${API_KEY:}") private val apiKey: String,
    @param:Value("\${APP_VERSION:dev}") private val appVersion: String,
) {

    @GetMapping("/hello")
    fun hello(): HelloResponse = HelloResponse(
        message = "Hello from EKS!",
        version = appVersion,
        pod = InetAddress.getLocalHost().hostName,
        timestamp = Instant.now().toString(),
        secrets = SecretsStatus(
            dbUsername = dbUsername.ifBlank { null },
            dbPasswordLoaded = dbPassword.isNotBlank(),
            dbPasswordFingerprint = fingerprint(dbPassword),
            apiKeyLoaded = apiKey.isNotBlank(),
            apiKeyFingerprint = fingerprint(apiKey),
        ),
    )

    private fun fingerprint(value: String): String? =
        value.takeIf { it.isNotBlank() }?.let {
            MessageDigest.getInstance("SHA-256")
                .digest(it.toByteArray())
                .joinToString("") { b -> "%02x".format(b) }
                .take(8)
        }
}

data class HelloResponse(
    val message: String,
    val version: String,
    val pod: String,
    val timestamp: String,
    val secrets: SecretsStatus,
)

data class SecretsStatus(
    val dbUsername: String?,
    val dbPasswordLoaded: Boolean,
    val dbPasswordFingerprint: String?,
    val apiKeyLoaded: Boolean,
    val apiKeyFingerprint: String?,
)
