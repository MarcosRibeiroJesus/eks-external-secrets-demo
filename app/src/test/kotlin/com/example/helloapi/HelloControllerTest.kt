package com.example.helloapi

import org.junit.jupiter.api.Test
import org.springframework.beans.factory.annotation.Autowired
import org.springframework.boot.test.context.SpringBootTest
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc
import org.springframework.test.web.servlet.MockMvc
import org.springframework.test.web.servlet.get

@SpringBootTest(
    properties = [
        "DB_USERNAME=app_user",
        "DB_PASSWORD=s3cr3t",
        "API_KEY=key-123",
    ],
)
@AutoConfigureMockMvc
class HelloControllerTest(@Autowired private val mockMvc: MockMvc) {

    @Test
    fun `hello reports secrets as loaded without leaking them`() {
        mockMvc.get("/hello").andExpect {
            status { isOk() }
            jsonPath("$.message") { value("Hello from EKS!") }
            jsonPath("$.secrets.dbUsername") { value("app_user") }
            jsonPath("$.secrets.dbPasswordLoaded") { value(true) }
            jsonPath("$.secrets.apiKeyLoaded") { value(true) }
            jsonPath("$.secrets.apiKeyFingerprint") { isString() }
            content { string(org.hamcrest.Matchers.not(org.hamcrest.Matchers.containsString("s3cr3t"))) }
        }
    }

    @Test
    fun `readiness probe is exposed`() {
        mockMvc.get("/actuator/health/readiness").andExpect {
            status { isOk() }
        }
    }
}
