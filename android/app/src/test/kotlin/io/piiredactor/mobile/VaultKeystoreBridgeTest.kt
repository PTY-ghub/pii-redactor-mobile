package io.piiredactor.mobile

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.util.Base64

class VaultKeystoreBridgeTest {
    companion object {
        // Shared cross-platform .piivault v1 KAT vector (Python/Android/iOS identical).
        private const val KAT_PASSPHRASE = "PiiVault!测试2026"
        private const val KAT_PLAIN =
            """{"schema_version":1,"custom_words":["张三","Acme Corp"],"allowlist":["示例公司"]}"""
        private const val KAT_SALT_B64 = "AAECAwQFBgcICQoLDA0ODw=="
        private const val KAT_IV_B64 = "EBESExQVFhcYGRob"
        private const val KAT_CT_B64 =
            "DusjF3fVWOrXezUPnF0//Yt/UWSqRSjEPsD1WAl4X0PIt7j1ZmxPAbO+qj+n7zAlc1Cvoq/waHyYKaKLf6BoxyZrJDoX6ExdD297tW4S/38mrMeKBuNbokPs2llGx4bfMbMoFGGeXg=="

        private fun katEnvelope(
            format: String = "piivault",
            schemaVersion: Int = 1,
            kdf: String = "PBKDF2-HMAC-SHA256",
            iterations: Int = 600_000,
            saltB64: String = KAT_SALT_B64,
            ivB64: String = KAT_IV_B64,
            ciphertextB64: String = KAT_CT_B64,
        ): String {
            return JSONObject().apply {
                put("format", format)
                put("schema_version", schemaVersion)
                put("kdf", kdf)
                put("iterations", iterations)
                put("salt_b64", saltB64)
                put("iv_b64", ivB64)
                put("ciphertext_b64", ciphertextB64)
            }.toString()
        }
    }

    private fun assertAuthFailed(block: () -> Unit) {
        try {
            block()
            fail("Expected FlutterError(ERR_VAULT_BACKUP_AUTH_FAILED)")
        } catch (e: FlutterError) {
            assertEquals("ERR_VAULT_BACKUP_AUTH_FAILED", e.code)
        }
    }

    @Test
    fun decryptsSharedCrossPlatformKatVector() {
        val decrypted = PiiVaultBackupCodec.open(katEnvelope(), KAT_PASSPHRASE)
        assertEquals(KAT_PLAIN, decrypted)
    }

    @Test
    fun sealsIdenticalCiphertextForFixedSaltAndIv() {
        val salt = Base64.getDecoder().decode(KAT_SALT_B64)
        val iv = Base64.getDecoder().decode(KAT_IV_B64)
        val sealed = PiiVaultBackupCodec.seal(
            plainJson = KAT_PLAIN,
            passphrase = KAT_PASSPHRASE,
            saltOverride = salt,
            ivOverride = iv,
        )
        val json = JSONObject(sealed)
        assertEquals("piivault", json.getString("format"))
        assertEquals(1, json.getInt("schema_version"))
        assertEquals("PBKDF2-HMAC-SHA256", json.getString("kdf"))
        assertEquals(600_000, json.getInt("iterations"))
        assertEquals(KAT_SALT_B64, json.getString("salt_b64"))
        assertEquals(KAT_IV_B64, json.getString("iv_b64"))
        assertEquals(KAT_CT_B64, json.getString("ciphertext_b64"))
    }

    @Test
    fun roundTripsRandomSaltAndIv() {
        val plain = """{"schema_version":1,"custom_words":["敏感词A"],"allowlist":["允许B"]}"""
        val sealed = PiiVaultBackupCodec.seal(plain, "StrongPass#2026")
        val json = JSONObject(sealed)
        assertEquals("piivault", json.getString("format"))
        assertEquals(1, json.getInt("schema_version"))
        assertEquals("PBKDF2-HMAC-SHA256", json.getString("kdf"))
        assertEquals(600_000, json.getInt("iterations"))
        assertEquals(16, Base64.getDecoder().decode(json.getString("salt_b64")).size)
        assertEquals(12, Base64.getDecoder().decode(json.getString("iv_b64")).size)
        assertTrue(Base64.getDecoder().decode(json.getString("ciphertext_b64")).size >= 16)

        val opened = PiiVaultBackupCodec.open(sealed, "StrongPass#2026")
        assertEquals(plain, opened)
    }

    @Test
    fun rejectsWrongPassphraseTamperedCiphertextAndInvalidMetadata() {
        // Wrong passphrase
        assertAuthFailed {
            PiiVaultBackupCodec.open(katEnvelope(), "WrongPassphrase!")
        }

        // Tampered ciphertext body (flip first byte)
        val ctBytes = Base64.getDecoder().decode(KAT_CT_B64)
        val tamperedBody = ctBytes.clone().apply { this[0] = (this[0].toInt() xor 0xFF).toByte() }
        assertAuthFailed {
            PiiVaultBackupCodec.open(
                katEnvelope(ciphertextB64 = Base64.getEncoder().encodeToString(tamperedBody)),
                KAT_PASSPHRASE,
            )
        }

        // Tampered GCM tag (flip last byte)
        val tamperedTag = ctBytes.clone().apply {
            this[lastIndex] = (this[lastIndex].toInt() xor 0x01).toByte()
        }
        assertAuthFailed {
            PiiVaultBackupCodec.open(
                katEnvelope(ciphertextB64 = Base64.getEncoder().encodeToString(tamperedTag)),
                KAT_PASSPHRASE,
            )
        }

        // Invalid iterations (too low & too high — rejected BEFORE KDF)
        assertAuthFailed {
            PiiVaultBackupCodec.open(katEnvelope(iterations = 1000), KAT_PASSPHRASE)
        }
        assertAuthFailed {
            PiiVaultBackupCodec.open(katEnvelope(iterations = 10_000_000), KAT_PASSPHRASE)
        }

        // Invalid format / kdf / schema_version / salt length / iv length
        assertAuthFailed {
            PiiVaultBackupCodec.open(katEnvelope(format = "other"), KAT_PASSPHRASE)
        }
        assertAuthFailed {
            PiiVaultBackupCodec.open(katEnvelope(kdf = "PBKDF2-HMAC-SHA1"), KAT_PASSPHRASE)
        }
        assertAuthFailed {
            PiiVaultBackupCodec.open(katEnvelope(schemaVersion = 2), KAT_PASSPHRASE)
        }
        assertAuthFailed {
            PiiVaultBackupCodec.open(
                katEnvelope(saltB64 = Base64.getEncoder().encodeToString(ByteArray(8))),
                KAT_PASSPHRASE,
            )
        }
        assertAuthFailed {
            PiiVaultBackupCodec.open(
                katEnvelope(ivB64 = Base64.getEncoder().encodeToString(ByteArray(16))),
                KAT_PASSPHRASE,
            )
        }
    }
}
