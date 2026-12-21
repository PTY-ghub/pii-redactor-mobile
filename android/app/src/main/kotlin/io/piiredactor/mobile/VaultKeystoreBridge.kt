package io.piiredactor.mobile

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONObject
import java.io.File
import java.security.KeyStore
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

private const val KEYSTORE_PROVIDER = "AndroidKeyStore"
private const val KEK_ALIAS = "pii_vault_kek_v1"
private const val VAULT_FILENAME = "vault.enc"
private const val GCM_TAG_BITS = 128
private const val GCM_IV_BYTES = 12
private const val DEK_BYTES = 32

/**
 * Hardware-backed AES-256-GCM envelope encryption for noBackupFilesDir/vault.enc.
 * - KEK in AndroidKeyStore with setUserAuthenticationRequired(false) so biometric
 *   enrollment changes never invalidate the vault.
 * - Fresh 12-byte random dek_iv on EVERY write, atomic .tmp -> renameTo, DEK zeroed in memory.
 * - Fail-Closed: throws FlutterError("ERR_VAULT_DECRYPT_FAILED") if vault.enc exists and fails auth.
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
            val kekIv = Base64.decode(envelope.getString("kek_iv_b64"), Base64.NO_WRAP)
            val wrappedDek = Base64.decode(envelope.getString("wrapped_dek_b64"), Base64.NO_WRAP)
            val dekIv = Base64.decode(envelope.getString("dek_iv_b64"), Base64.NO_WRAP)
            val ciphertext = Base64.decode(envelope.getString("ciphertext_b64"), Base64.NO_WRAP)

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

            val envelope = JSONObject().apply {
                put("schema_version", 1)
                put("keystore_alias", KEK_ALIAS)
                put("kek_iv_b64", Base64.encodeToString(kekIv, Base64.NO_WRAP))
                put("wrapped_dek_b64", Base64.encodeToString(wrappedDek, Base64.NO_WRAP))
                put("dek_iv_b64", Base64.encodeToString(dekIv, Base64.NO_WRAP))
                put("ciphertext_b64", Base64.encodeToString(ciphertext, Base64.NO_WRAP))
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
}
