package com.phonemod.hop

import android.content.Context
import android.util.Base64
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.IOException
import java.math.BigInteger
import java.nio.ByteBuffer
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPublicKeySpec
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** What the phone learned from the Mac's QR code. See ../PROTOCOL.md. */
data class Pairing(val key: ByteArray, val service: String, val host: String, val port: Int, val macName: String) {
    companion object {
        private const val PREFS = "hop_pairing"

        fun parse(qr: String): Pairing? {
            val p = qr.split("|")
            if (p.size < 6 || p[0] != "hop1") return null
            val key = runCatching { Base64.decode(p[1], Base64.DEFAULT) }.getOrNull() ?: return null
            if (key.size != 32) return null
            return Pairing(key, p[2], p[3], p[4].toIntOrNull() ?: 47900, p.drop(5).joinToString("|"))
        }

        fun load(ctx: Context): Pairing? {
            val sp = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val key = sp.getString("key", null) ?: return null
            return Pairing(
                Base64.decode(key, Base64.DEFAULT), sp.getString("service", "")!!,
                sp.getString("host", "")!!, sp.getInt("port", 47900), sp.getString("mac", "Mac")!!,
            )
        }
    }

    fun save(ctx: Context) {
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString("key", Base64.encodeToString(key, Base64.NO_WRAP))
            .putString("service", service).putString("host", host).putInt("port", port).putString("mac", macName)
            .apply()
    }

    fun withAddress(ctx: Context, newHost: String, newPort: Int): Pairing =
        copy(host = newHost, port = newPort).also { it.save(ctx) }

    /** Short fingerprint of the pairing key, so per-pairing flags reset by themselves when the phone re-pairs. */
    private fun keyId(): String =
        Base64.encodeToString(MessageDigest.getInstance("SHA-256").digest(key).copyOf(8), Base64.NO_WRAP)

    /**
     * Once the Mac has connected with forward secrecy (v2), the older handshake is refused for this pairing, so
     * nobody on the network can strip the key exchange out of the handshake to force v1.
     */
    fun requiresV2(ctx: Context) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString("v2", null) == keyId()
    fun markV2(ctx: Context) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString("v2", keyId()).apply()
}

/** AES-256-GCM with a per-connection key and strictly increasing nonces in each direction. */
class SessionCrypto private constructor(sessionKey: ByteArray) {
    private val key = SecretKeySpec(sessionKey, "AES")
    private var sendCounter = 0L
    private var recvCounter = 0L

    companion object {
        const val PHONE = 1
        const val MAC = 2

        private fun derive(pairingKey: ByteArray, label: String, vararg parts: ByteArray): ByteArray {
            val hmac = Mac.getInstance("HmacSHA256")
            hmac.init(SecretKeySpec(pairingKey, "HmacSHA256"))
            hmac.update(label.toByteArray())
            parts.forEach { hmac.update(it) }
            return hmac.doFinal()
        }

        /** v1: only for a Mac that hasn't been updated yet (no forward secrecy). */
        fun v1(pairingKey: ByteArray, phoneRandom: ByteArray, macRandom: ByteArray) =
            SessionCrypto(derive(pairingKey, "hop-v1", phoneRandom, macRandom))

        /**
         * v2 (forward secrecy): also mixes in a one-off P-256 key exchange, whose private keys are thrown away after
         * the handshake. A pairing key stolen later can't decrypt sessions recorded earlier.
         */
        fun v2(pairingKey: ByteArray, phoneRandom: ByteArray, macRandom: ByteArray,
               phoneEphemeral: ByteArray, macEphemeral: ByteArray, sharedSecret: ByteArray) =
            SessionCrypto(derive(pairingKey, "hop-v2", phoneRandom, macRandom, phoneEphemeral, macEphemeral, sharedSecret))
    }

    private fun nonce(prefix: Int, counter: Long): ByteArray =
        ByteBuffer.allocate(12).putInt(prefix).putLong(counter).array()

    fun seal(plain: ByteArray): ByteArray {
        val n = nonce(PHONE, sendCounter++)
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE, key, GCMParameterSpec(128, n))
        return n + c.doFinal(plain)
    }

    fun open(frame: ByteArray): ByteArray {
        if (frame.size < 28) throw IOException("short frame")
        val n = frame.copyOfRange(0, 12)
        if (!n.contentEquals(nonce(MAC, recvCounter))) throw IOException("unexpected nonce")
        recvCounter++
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, n))
        return c.doFinal(frame, 12, frame.size - 12)
    }
}

/**
 * A one-off P-256 key pair for one connection's key exchange. Public keys travel as 65-byte uncompressed points
 * (04 || X || Y), the same as CryptoKit's x963Representation on the Mac.
 */
class Ephemeral {
    private val pair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
    private val params = (pair.public as ECPublicKey).params
    val publicBytes: ByteArray = (pair.public as ECPublicKey).w.let { byteArrayOf(4) + fixed(it.affineX) + fixed(it.affineY) }

    /** The 32-byte shared secret (the X coordinate), the same bytes CryptoKit's SharedSecret holds. */
    fun agree(peer: ByteArray): ByteArray {
        val pub = KeyFactory.getInstance("EC").generatePublic(ECPublicKeySpec(decode(peer), params))
        return KeyAgreement.getInstance("ECDH").run {
            init(pair.private)
            doPhase(pub, true)
            generateSecret()
        }
    }

    private companion object {
        val P = BigInteger("ffffffff00000001000000000000000000000000ffffffffffffffffffffffff", 16)
        val B = BigInteger("5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b", 16)

        fun fixed(v: BigInteger): ByteArray {
            val b = v.toByteArray()
            return when {
                b.size == 32 -> b
                b.size > 32 -> b.copyOfRange(b.size - 32, b.size) // drop the sign byte
                else -> ByteArray(32 - b.size) + b
            }
        }

        /** Refuses anything that isn't a point on P-256 (y² = x³ − 3x + b mod p), so a bad peer can't leak our key. */
        fun decode(bytes: ByteArray): ECPoint {
            if (bytes.size != 65 || bytes[0].toInt() != 4) throw IOException("bad public key")
            val x = BigInteger(1, bytes.copyOfRange(1, 33))
            val y = BigInteger(1, bytes.copyOfRange(33, 65))
            if (x >= P || y >= P) throw IOException("bad public key")
            val right = x.pow(3).subtract(x.multiply(BigInteger.valueOf(3))).add(B).mod(P)
            if (y.multiply(y).mod(P) != right) throw IOException("public key not on the curve")
            return ECPoint(x, y)
        }
    }
}

object Frames {
    private const val MAX = 1 shl 20

    fun read(input: DataInputStream): ByteArray {
        val len = input.readInt()
        if (len <= 0 || len > MAX) throw IOException("bad frame length $len")
        return ByteArray(len).also { input.readFully(it) }
    }

    fun write(out: DataOutputStream, payload: ByteArray) {
        out.writeInt(payload.size)
        out.write(payload)
        out.flush()
    }
}
