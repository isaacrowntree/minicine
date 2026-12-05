package minicine

import kotlinx.serialization.Serializable
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.DataInputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.security.SecureRandom
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

// The device-to-device protocol, exactly as the Mac and iPhone apps speak it. The description is at the top of
// macos/Sources/Minicine/Transfer.swift; tests/integration/android_interop.py checks this code against the Mac app.

object Wire {
    const val SERVICE = "_minicine._tcp"
    const val VERSION = 1
    const val CHUNK = 1 shl 20
    const val MAX_FRAME = (1 shl 20) + 4096
    private const val ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"   // Crockford base 32: no I, L, O or U
    private val rng = SecureRandom()

    fun random(n: Int) = ByteArray(n).also { rng.nextBytes(it) }

    /** A pairing code: 80 random bits as 16 letters and digits. */
    fun newCode(): String {
        val out = StringBuilder()
        var acc = 0; var bits = 0
        for (b in random(10)) {
            acc = ((acc shl 8) or (b.toInt() and 255)) and 0xFFFFF; bits += 8
            while (bits >= 5) { bits -= 5; out.append(ALPHABET[(acc shr bits) and 31]) }
        }
        return out.toString()
    }

    fun pretty(code: String) = code.chunked(4).joinToString("-")

    /** What someone typed or scanned, back to the bare code (null if it can't be one). */
    fun normalize(typed: String): String? {
        var s = typed.uppercase()
        val i = s.indexOf("MINICINE-PAIR:")
        if (i >= 0) s = s.substring(i + "MINICINE-PAIR:".length)
        s = s.filter { it.isLetterOrDigit() }.map { if (it == 'O') '0' else if (it == 'I' || it == 'L') '1' else it }.joinToString("")
        return if (s.length == 16 && s.all { it in ALPHABET }) s else null
    }

    fun pairKey(code: String) = derive(code.toByteArray(), "minicine pair v1".toByteArray(), "minicine v1 pair")

    /** HKDF-SHA256 with a 32-byte output (one block). */
    fun derive(key: ByteArray, salt: ByteArray, info: String) = derive(key, salt, info.toByteArray())

    fun derive(key: ByteArray, salt: ByteArray, info: ByteArray): ByteArray {
        fun hmac(k: ByteArray, d: ByteArray) = Mac.getInstance("HmacSHA256").run { init(SecretKeySpec(k, "HmacSHA256")); doFinal(d) }
        return hmac(hmac(salt, key), info + 1)
    }

    /** A file or folder name from another device, or null if it could reach outside the folder it's meant for. */
    fun safe(name: String?): String? =
        if (name.isNullOrEmpty() || name.startsWith(".") || name.contains('/') || name.contains('\\') || name.contains('\u0000') || name.length >= 250) null else name

    fun b64(b: ByteArray): String = Base64.getEncoder().encodeToString(b)
    fun unb64(s: String): ByteArray = Base64.getDecoder().decode(s)
}

@Serializable data class Peer(val id: String, val name: String, val platform: String, val key: String /* base64 */)

/** One video and everything that travels with it, so it arrives looking and resuming the same. */
@Serializable
data class Record(
    val id: String, val folder: String? = null, val name: String, val size: Long, val mtime: Double, val probe: Probe,
    val resume: Double, val watched: Boolean, val played: Double? = null, val metaKey: String, val signature: String,
    val showKey: String? = null, val patternRule: TrackRule? = null, val showRule: TrackRule? = null, val aux: List<String>,
)

@Serializable data class RemoteEpisode(val id: String, val label: String, val name: String? = null, val size: Long, val watched: Boolean)

@Serializable
data class RemoteTitle(
    val id: String, val type: String, val title: String, val year: Int? = null, val size: Long, val ids: List<String>,
    val episodes: List<RemoteEpisode>? = null, val art: String? = null, val watched: Boolean, val progress: Double,
)

@Serializable
data class Msg(
    val t: String, val name: String? = null, val platform: String? = null, val free: Long? = null,
    val titles: List<RemoteTitle>? = null, val items: List<Record>? = null, val metas: Map<String, Meta>? = null,
    val move: Boolean? = null, val ids: List<String>? = null, val id: String? = null, val offset: Long? = null,
    val aux: List<String>? = null, val reason: String? = null, val key: String? = null, val size: Long? = null,
    val resume: Double? = null, val watched: Boolean? = null, val more: Boolean? = null,
)

@Serializable data class Plain(val v: Int, val from: String, val mode: String, val nonce: String /* base64 */)

class TransferException(message: String) : Exception(message)

data class Endpoint(val host: String, val port: Int)

/** Length-prefixed frames, AES-256-GCM once `secure` has been called. */
class Channel(private val socket: Socket) {
    sealed interface Frame { data class Message(val msg: Msg) : Frame; class Bytes(val data: ByteArray) : Frame }

    private val input = DataInputStream(BufferedInputStream(socket.getInputStream(), 1 shl 17))
    private val output = BufferedOutputStream(socket.getOutputStream(), 1 shl 17)
    private var sendKey: SecretKeySpec? = null
    private var recvKey: SecretKeySpec? = null
    private var sent = 0L
    private var received = 0L

    fun close() = runCatching { socket.close() }

    private fun readFrame(): ByteArray {
        val n = input.readInt()
        if (n < 0 || n > Wire.MAX_FRAME) throw TransferException("Bad data from the other device")
        return ByteArray(n).also { input.readFully(it) }
    }

    private fun writeFrame(vararg parts: ByteArray) {
        val n = parts.sumOf { it.size }
        output.write(byteArrayOf((n ushr 24).toByte(), (n ushr 16).toByte(), (n ushr 8).toByte(), n.toByte()))
        for (p in parts) output.write(p)
        output.flush()
    }

    fun sendPlain(p: Plain) = writeFrame(json.encodeToString(Plain.serializer(), p).toByteArray())
    fun receivePlain(): Plain = json.decodeFromString(Plain.serializer(), String(readFrame()))

    fun secure(key: ByteArray, salt: ByteArray, client: Boolean) {
        val c2s = SecretKeySpec(Wire.derive(key, salt, "minicine v1 c2s"), "AES")
        val s2c = SecretKeySpec(Wire.derive(key, salt, "minicine v1 s2c"), "AES")
        sendKey = if (client) c2s else s2c
        recvKey = if (client) s2c else c2s
    }

    private fun nonce(n: Long) = ByteArray(12).also { for (i in 0 until 8) it[11 - i] = (n ushr (8 * i)).toByte() }

    private fun seal(type: Byte, body: ByteArray, len: Int = body.size) {
        val key = sendKey ?: throw TransferException("Not connected")
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE, key, GCMParameterSpec(128, nonce(sent)))
        val head = c.update(byteArrayOf(type)) ?: ByteArray(0)
        val rest = c.doFinal(body, 0, len)
        sent++
        writeFrame(head, rest)
    }

    fun send(m: Msg) = seal(1, json.encodeToString(Msg.serializer(), m).toByteArray())
    fun send(data: ByteArray, len: Int = data.size) = seal(2, data, len)

    fun receive(): Frame {
        val key = recvKey ?: throw TransferException("Not connected")
        val f = readFrame()
        if (f.size <= 16) throw TransferException("Bad data from the other device")
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, nonce(received)))
        val plain = try { c.doFinal(f) } catch (e: Exception) { throw TransferException("The devices’ keys don’t match") }
        received++
        return if (plain[0] == 2.toByte()) Frame.Bytes(plain.copyOfRange(1, plain.size))
        else Frame.Message(json.decodeFromString(Msg.serializer(), String(plain, 1, plain.size - 1)))
    }

    fun expect(t: String? = null): Msg {
        val f = receive()
        if (f !is Frame.Message || (t != null && f.msg.t != t)) throw TransferException("The other device sent something unexpected")
        return f.msg
    }

    companion object {
        fun open(e: Endpoint): Channel {
            val s = Socket()
            s.tcpNoDelay = true
            s.keepAlive = true
            s.connect(InetSocketAddress(e.host, e.port), 10_000)
            s.soTimeout = 60_000
            return Channel(s)
        }
    }
}
