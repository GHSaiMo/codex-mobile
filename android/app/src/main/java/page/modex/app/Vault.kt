package page.modex.app

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** One authenticated, atomic record. No credentials in saved state, intents or backups. */
class Vault(context: Context) {
    private val store = AtomicFile(File(context.noBackupFilesDir, "profiles.v1"))
    private val alias = context.packageName + ".hosts.v1"

    private fun key(create: Boolean): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(alias, null) as? SecretKey)?.let {
            return it
        }
        if (!create) fail(Fault.STORE)
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(
                    alias,
                    KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
                )
                .setKeySize(256)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build()
        )
        return generator.generateKey()
    }

    @Synchronized
    fun read(): Hosts =
        try {
            if (!store.baseFile.exists()) Hosts()
            else {
                val bytes = store.readFully()
                val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                cipher.init(Cipher.DECRYPT_MODE, key(false), GCMParameterSpec(128, bytes, 0, 12))
                Hosts.decode(cipher.doFinal(bytes, 12, bytes.size - 12).decodeToString())
            }
        } catch (_: Exception) {
            fail(Fault.STORE)
        }

    @Synchronized
    fun replace(before: Hosts, next: Hosts) {
        try {
            if (read().encode() != before.encode()) fail(Fault.STORE)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, key(true))
            val bytes = cipher.iv + cipher.doFinal(next.encode().encodeToByteArray())
            val out = store.startWrite()
            try {
                out.write(bytes)
                store.finishWrite(out)
            } catch (e: Exception) {
                store.failWrite(out)
                throw e
            }
        } catch (_: Exception) {
            fail(Fault.STORE)
        }
    }
}
