package com.texzel.app

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.math.BigInteger
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.Signature
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPrivateKeySpec
import java.security.spec.ECPublicKeySpec
import java.security.spec.PKCS8EncodedKeySpec
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.KeyGenerator
import javax.crypto.spec.GCMParameterSpec

/**
 * The phone key for sealed audio (`texzel-fw/docs/sec10-protocol.md`, the viewer key Kv). One P-256 key pair, made on this phone.
 *
 * Android 12 and later (API 31): the pair lives in the Android key store, made for key agreement and signing, in the secure hardware where the
 * phone has it (StrongBox first, then the trusted environment). The private half never leaves the key store. Dart asks for two things only:
 * an ECDH secret with a public key it gives, and an ECDSA P-256 signature over SHA-256.
 *
 * Android 8 to 11: the key store can not do key agreement, so the pair is made in software and its private half is kept only as a ciphertext
 * under an AES key that lives in the key store. The AES key does not leave the key store.
 *
 * Methods (channel `com.texzel.app/phone_key`): `publicKey` (65 bytes or null), `create` (65 bytes), `ecdh` (32 bytes, the X coordinate),
 * `sign` (DER signature), `delete`.
 */
class PhoneKeyChannel(private val context: Context, messenger: BinaryMessenger) {
    companion object {
        private const val NAME = "com.texzel.app/phone_key"
        private const val ALIAS = "texzel.phone_key"
        private const val WRAP_ALIAS = "texzel.phone_key.wrap"
        private const val PREFS = "texzel_phone_key"
        private const val PREF_PRIVATE = "wrapped_private"
        private const val PREF_PUBLIC = "public"
        private const val KEYSTORE = "AndroidKeyStore"
    }

    private val hardware = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S
    private val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
    private val ks: KeyStore = KeyStore.getInstance(KEYSTORE).apply { load(null) }
    private val curve: ECParameterSpec by lazy {
        val p = AlgorithmParameters.getInstance("EC")
        p.init(ECGenParameterSpec("secp256r1"))
        p.getParameterSpec(ECParameterSpec::class.java)
    }

    init {
        MethodChannel(messenger, NAME).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "publicKey" -> result.success(publicKey())
                    "create" -> result.success(publicKey() ?: create())
                    "ecdh" -> result.success(ecdh(call.arguments as ByteArray))
                    "sign" -> result.success(sign(call.arguments as ByteArray))
                    "delete" -> {
                        delete()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("phone_key", e.message ?: e.javaClass.simpleName, null)
            }
        }
    }

    private fun point(w: ECPoint): ByteArray {
        fun fixed(v: BigInteger): ByteArray {
            val raw = v.toByteArray()
            val out = ByteArray(32)
            val n = minOf(raw.size, 32)
            System.arraycopy(raw, raw.size - n, out, 32 - n, n)
            return out
        }
        return byteArrayOf(4) + fixed(w.affineX) + fixed(w.affineY)
    }

    private fun publicOf(bytes: ByteArray): java.security.PublicKey {
        require(bytes.size == 65 && bytes[0].toInt() == 4) { "not an uncompressed point" }
        val x = BigInteger(1, bytes.copyOfRange(1, 33))
        val y = BigInteger(1, bytes.copyOfRange(33, 65))
        return KeyFactory.getInstance("EC").generatePublic(ECPublicKeySpec(ECPoint(x, y), curve))
    }

    private fun publicKey(): ByteArray? {
        if (hardware) {
            val cert = ks.getCertificate(ALIAS) ?: return null
            return point((cert.publicKey as ECPublicKey).w)
        }
        val text = prefs.getString(PREF_PUBLIC, null) ?: return null
        return Base64.decode(text, Base64.NO_WRAP)
    }

    private fun create(): ByteArray {
        if (hardware) {
            for (strongBox in listOf(true, false)) {
                try {
                    val spec = KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_SIGN or KeyProperties.PURPOSE_AGREE_KEY)
                        .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
                        .setDigests(KeyProperties.DIGEST_SHA256)
                        .setIsStrongBoxBacked(strongBox)
                        .build()
                    val gen = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, KEYSTORE)
                    gen.initialize(spec)
                    return point((gen.generateKeyPair().public as ECPublicKey).w)
                } catch (e: Exception) {
                    if (!strongBox) throw e
                }
            }
        }
        val gen = KeyPairGenerator.getInstance("EC")
        gen.initialize(ECGenParameterSpec("secp256r1"))
        val pair = gen.generateKeyPair()
        val pub = point((pair.public as ECPublicKey).w)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, wrapKey())
        val sealed = cipher.iv + cipher.doFinal(pair.private.encoded)
        prefs.edit()
            .putString(PREF_PRIVATE, Base64.encodeToString(sealed, Base64.NO_WRAP))
            .putString(PREF_PUBLIC, Base64.encodeToString(pub, Base64.NO_WRAP))
            .apply()
        return pub
    }

    private fun wrapKey(): javax.crypto.SecretKey {
        (ks.getKey(WRAP_ALIAS, null) as? javax.crypto.SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE)
        gen.init(
            KeyGenParameterSpec.Builder(WRAP_ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
        )
        return gen.generateKey()
    }

    private fun privateKey(): PrivateKey {
        if (hardware) return ks.getKey(ALIAS, null) as PrivateKey
        val sealed = Base64.decode(prefs.getString(PREF_PRIVATE, null) ?: error("no phone key"), Base64.NO_WRAP)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, wrapKey(), GCMParameterSpec(128, sealed.copyOfRange(0, 12)))
        val der = cipher.doFinal(sealed.copyOfRange(12, sealed.size))
        return KeyFactory.getInstance("EC").generatePrivate(PKCS8EncodedKeySpec(der))
    }

    private fun ecdh(peer: ByteArray): ByteArray {
        val agreement = KeyAgreement.getInstance("ECDH")
        agreement.init(privateKey())
        agreement.doPhase(publicOf(peer), true)
        return agreement.generateSecret()
    }

    private fun sign(message: ByteArray): ByteArray {
        val s = Signature.getInstance("SHA256withECDSA")
        s.initSign(privateKey())
        s.update(message)
        return s.sign()
    }

    private fun delete() {
        if (ks.containsAlias(ALIAS)) ks.deleteEntry(ALIAS)
        if (ks.containsAlias(WRAP_ALIAS)) ks.deleteEntry(WRAP_ALIAS)
        prefs.edit().clear().apply()
    }
}
