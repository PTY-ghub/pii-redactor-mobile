package io.piiredactor.mobile

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import org.json.JSONObject
import java.io.File
import java.security.KeyStore
import java.security.SecureRandom
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

private const val KEYSTORE_PROVIDER = "AndroidKeyStore"
private const val KEK_ALIAS = "pii_vault_kek_v1"
private const val VAULT_FILENAME = "vault.enc"
private const val GCM_TAG_BITS = 128
private const val GCM_TAG_BYTES = 16
private const val GCM_IV_BYTES = 12
private const val DEK_BYTES = 32

/**
 * Pure JDK/Kotlin `.piivault` v1 cross-platform backup codec (no Android framework imports)
 * so JVM unit tests can verify KAT vectors directly without Robolectric.
 *
 * Schema:
 * {
 *   "format": "piivault",
 *   "schema_version": 1,
 *   "kdf": "PBKDF2-HMAC-SHA256",
 *   "iterations": 600000,
 *   "salt_b64": "<Base64(16B random salt)>",
 *   "iv_b64": "<Base64(12B random IV)>",
 *   "ciphertext_b64": "<Base64(ciphertext || 16B GCM tag)>"
 * }
 */
object PiiVaultBackupCodec {
    const val FORMAT = "piivault"
    const val SCHEMA_VERSION = 1
    const val KDF_NAME = "PBKDF2-HMAC-SHA256"
    const val KDF_ITERATIONS = 600_000
    const val SALT_BYTES = 16
    const val IV_BYTES = 12
    const val KEY_BITS = 256
    private val AAD_BYTES = "piivault:v1".toByteArray(Charsets.UTF_8)

    private val secureRandom = SecureRandom()

    fun seal(
        plainJson: String,
        passphrase: String,
        saltOverride: ByteArray? = null,
        ivOverride: ByteArray? = null,
    ): String {
        if (passphrase.isEmpty()) {
            throw FlutterError("ERR_VAULT_BACKUP_AUTH_FAILED", "Passphrase is empty", null)
        }
        val salt = saltOverride ?: ByteArray(SALT_BYTES).also { secureRandom.nextBytes(it) }
        val iv = ivOverride ?: ByteArray(IV_BYTES).also { secureRandom.nextBytes(it) }
        if (salt.size != SALT_BYTES || iv.size != IV_BYTES) {
            throw FlutterError("ERR_VAULT_BACKUP_AUTH_FAILED", "Invalid salt/iv length", null)
        }

        var keyBytes: ByteArray? = null
        try {
            keyBytes = deriveKey(passphrase, salt, KDF_ITERATIONS)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply {
                init(Cipher.ENCRYPT_MODE, SecretKeySpec(keyBytes, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
                updateAAD(AAD_BYTES)
            }
            val ciphertextAndTag = cipher.doFinal(plainJson.toByteArray(Charsets.UTF_8))
            val enc = Base64.getEncoder()
            val envelope = JSONObject().apply {
                put("format", FORMAT)
                put("schema_version", SCHEMA_VERSION)
                put("kdf", KDF_NAME)
                put("iterations", KDF_ITERATIONS)
                put("salt_b64", enc.encodeToString(salt))
                put("iv_b64", enc.encodeToString(iv))
                put("ciphertext_b64", enc.encodeToString(ciphertextAndTag))
            }
            return envelope.toString()
        } catch (e: FlutterError) {
            throw e
        } catch (_: Throwable) {
            throw FlutterError("ERR_VAULT_BACKUP_AUTH_FAILED", "Vault backup sealing failed", null)
        } finally {
            keyBytes?.fill(0)
        }
    }

    fun open(envelopeJson: String, passphrase: String): String {
        if (passphrase.isEmpty()) {
            throw FlutterError("ERR_VAULT_BACKUP_AUTH_FAILED", "Passphrase is empty", null)
        }
        var keyBytes: ByteArray? = null
        try {
            val envelope = JSONObject(envelopeJson)
            if (envelope.optString("format", "") != FORMAT) {
                throw FlutterError("ERR_VAULT_BACKUP_AUTH_FAILED", "Invalid backup format", null)
            }
            if (!envelope.has("schema_version") || envelope.optInt("schema_version", -1) != SCHEMA_VERSION) {
                throw FlutterError("ERR_VAULT_BACKUP_AUTH_FAILED", "Unsupported schema version", null)
            }
            if (envelope.optString("kdf", "") != KDF_NAME) {
                throw FlutterError("ERR_VAULT_BACKUP_AUTH_FAILED", "Unsupported KDF", null)
            }
            if (!envelope.has("iterations") || envelope.optInt("iterations", -1) != KDF_ITERATIONS) {
                throw FlutterError("ERR_VAULT_BACKUP_AUTH_FAILED", "Invalid KDF iterations", null)
            }

            val saltB64 = envelope.optString("salt_b64", "")
            val ivB64 = envelope.optString("iv_b64", "")
            val ctB64 = envelope.optString("ciphertext_b64", "")
            if (saltB64.isEmpty() || ivB64.isEmpty() || ctB64.isEmpty()) {
                throw FlutterError("ERR_VAULT_BACKUP_AUTH_FAILED", "Missing backup fields", null)
            }

            val dec = Base64.getDecoder()
            val salt = dec.decode(saltB64)
            val iv = dec.decode(ivB64)
            val ciphertextAndTag = dec.decode(ctB64)
            if (salt.size != SALT_BYTES || iv.size != IV_BYTES || ciphertextAndTag.size < GCM_TAG_BYTES) {
                throw FlutterError("ERR_VAULT_BACKUP_AUTH_FAILED", "Invalid backup field lengths", null)
            }

            keyBytes = deriveKey(passphrase, salt, KDF_ITERATIONS)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply {
                init(Cipher.DECRYPT_MODE, SecretKeySpec(keyBytes, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
                updateAAD(AAD_BYTES)
            }
            val plainBytes = cipher.doFinal(ciphertextAndTag)
            return plainBytes.toString(Charsets.UTF_8)
        } catch (e: FlutterError) {
            throw e
        } catch (_: Throwable) {
            throw FlutterError("ERR_VAULT_BACKUP_AUTH_FAILED", "Vault backup authentication failed", null)
        } finally {
            keyBytes?.fill(0)
        }
    }

    private fun deriveKey(passphrase: String, salt: ByteArray, iterations: Int): ByteArray {
        val spec = PBEKeySpec(passphrase.toCharArray(), salt, iterations, KEY_BITS)
        return try {
            val factory = SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256")
            factory.generateSecret(spec).encoded
        } finally {
            spec.clearPassword()
        }
    }
}

/**
 * Hardware-backed AES-256-GCM envelope encryption for noBackupFilesDir/vault.enc,
 * plus cross-platform `.piivault` v1 passphrase-encrypted backup/restore.
 */
class VaultKeystoreBridge(private val context: Context) {
    private val secureRandom = SecureRandom()

    private fun vaultFile(): File = File(context.noBackupFilesDir, VAULT_FILENAME)

    private fun getOrCreateKek(): SecretKey {
        val ks = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
        (ks.getKey(KEK_ALIAS, null) as? SecretKey)?.let { return it }

        val keyGen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE_PROVIDER)
        val spec = KeyGenParameterSpec.Builder(
            KEK_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setUserAuthenticationRequired(false)
            .build()
        keyGen.init(spec)
        return keyGen.generateKey()
    }

    @Synchronized
    fun loadPlaintextJson(): String? {
        val file = vaultFile()
        if (!file.exists()) return null

        var dek: ByteArray? = null
        try {
            val envelope = JSONObject(file.readText(Charsets.UTF_8))
            if (envelope.optInt("schema_version", -1) != 1) {
                throw FlutterError("ERR_VAULT_DECRYPT_FAILED", "Unsupported schema", null)
            }
            val dec = Base64.getDecoder()
            val kekIv = dec.decode(envelope.getString("kek_iv_b64"))
            val wrappedDek = dec.decode(envelope.getString("wrapped_dek_b64"))
            val dekIv = dec.decode(envelope.getString("dek_iv_b64"))
            val ciphertext = dec.decode(envelope.getString("ciphertext_b64"))

            val kek = getOrCreateKek()
            val unwrapCipher = Cipher.getInstance("AES/GCM/NoPadding").apply {
                init(Cipher.DECRYPT_MODE, kek, GCMParameterSpec(GCM_TAG_BITS, kekIv))
            }
            dek = unwrapCipher.doFinal(wrappedDek)

            val dataCipher = Cipher.getInstance("AES/GCM/NoPadding").apply {
                init(Cipher.DECRYPT_MODE, SecretKeySpec(dek, "AES"), GCMParameterSpec(GCM_TAG_BITS, dekIv))
            }
            val plainBytes = dataCipher.doFinal(ciphertext)
            return plainBytes.toString(Charsets.UTF_8)
        } catch (e: FlutterError) {
            throw e
        } catch (_: Throwable) {
            throw FlutterError("ERR_VAULT_DECRYPT_FAILED", "Vault integrity check failed", null)
        } finally {
            dek?.fill(0)
        }
    }

    @Synchronized
    fun savePlaintextJson(plainJson: String) {
        val dek = ByteArray(DEK_BYTES)
        secureRandom.nextBytes(dek)
        try {
            val dekIv = ByteArray(GCM_IV_BYTES)
            secureRandom.nextBytes(dekIv)

            val dataCipher = Cipher.getInstance("AES/GCM/NoPadding").apply {
                init(Cipher.ENCRYPT_MODE, SecretKeySpec(dek, "AES"), GCMParameterSpec(GCM_TAG_BITS, dekIv))
            }
            val ciphertext = dataCipher.doFinal(plainJson.toByteArray(Charsets.UTF_8))

            val kek = getOrCreateKek()
            val wrapCipher = Cipher.getInstance("AES/GCM/NoPadding").apply {
                init(Cipher.ENCRYPT_MODE, kek)
            }
            val kekIv = wrapCipher.iv
            val wrappedDek = wrapCipher.doFinal(dek)

            val enc = Base64.getEncoder()
            val envelope = JSONObject().apply {
                put("schema_version", 1)
                put("keystore_alias", KEK_ALIAS)
                put("kek_iv_b64", enc.encodeToString(kekIv))
                put("wrapped_dek_b64", enc.encodeToString(wrappedDek))
                put("dek_iv_b64", enc.encodeToString(dekIv))
                put("ciphertext_b64", enc.encodeToString(ciphertext))
            }

            val target = vaultFile()
            target.parentFile?.mkdirs()
            val tmp = File(target.parentFile, "$VAULT_FILENAME.tmp")
            tmp.writeText(envelope.toString(), Charsets.UTF_8)
            if (target.exists()) target.delete()
            if (!tmp.renameTo(target)) {
                tmp.delete()
                throw FlutterError("ERR_EXPORT_WRITE_FAILED", "Vault atomic rename failed", null)
            }
        } finally {
            dek.fill(0)
        }
    }

    @Synchronized
    fun resetVault() {
        val file = vaultFile()
        if (file.exists()) file.delete()
    }

    fun sealVaultBackup(plainJson: String, passphrase: String): String {
        return PiiVaultBackupCodec.seal(plainJson, passphrase)
    }

    fun openVaultBackup(envelopeJson: String, passphrase: String): String {
        return PiiVaultBackupCodec.open(envelopeJson, passphrase)
    }
}
