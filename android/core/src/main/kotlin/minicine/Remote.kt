package minicine

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.serialization.Serializable
import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.URLEncoder

// Playing what's on your computer without copying it (mirrors ios/Sources/Streaming.swift). When a paired Mac is
// nearby with Minicine open, its videos join this library (`catalog`), and one plays by reading the original file from
// the Mac as it goes (`read`). mpv is given a web address on this phone; the proxy below answers it from the
// encrypted connection, so seeking works and nothing travels in the clear. Where you get to goes back (`mark`).

class Remote(private val lib: Library, private val devices: Devices, private val data: File) {
    @Serializable private class Catalog(val items: List<Record>, val metas: Map<String, Meta>)

    /** Whether a nearby computer's library is shown here, and the computers showing now. */
    val enabled = MutableStateFlow(!File(data, "remote-off").exists())
    val showing = MutableStateFlow<List<Peer>>(emptyList())
    private val catalogs = mutableMapOf<String, Catalog>()
    private val lastMark = mutableMapOf<String, Long>()
    private var near = emptySet<String>()
    private var lastRefresh = 0L
    private val fetchingArt = mutableSetOf<String>()
    /** Set while a remote video is playing: the catalogue isn't re-read under it. */
    @Volatile var playing = false

    private val server = ServerSocket(0, 50, InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1)))   // not getLoopbackAddress(): that is ::1 on Android
    /** Part of every address, so another app on the phone can't ask for your videos. */
    private val token = Wire.random(12).joinToString("") { "%02x".format(it) }

    init {
        lib.remoteHook = ::mark
        daemon("minicine-remote") {
            while (true) {
                runCatching {
                    val now = sources().map { it.id }.toSet()
                    if (now != near) {
                        val fresh = now - near
                        near = now
                        publish()
                        for (p in sources()) if (p.id in fresh) refresh(p)
                    } else if (now.isNotEmpty() && !playing && System.currentTimeMillis() - lastRefresh > 60_000) refreshAll()
                }
                Thread.sleep(2000)
            }
        }
        daemon("minicine-stream") {
            while (true) {
                val s = runCatching { server.accept() }.getOrNull() ?: break
                daemon("minicine-stream-conn") { runCatching { serve(s) }; runCatching { s.close() } }
            }
        }
    }

    private fun daemon(name: String, work: () -> Unit) = Thread(work, name).apply { isDaemon = true; start() }

    fun setEnabled(on: Boolean) {
        val f = File(data, "remote-off")
        if (on) f.delete() else { data.mkdirs(); f.writeText("") }
        enabled.value = on
        daemon("minicine-remote-toggle") { publish(); if (on) refreshAll() }
    }

    /** Paired computers that can be reached right now. */
    private fun sources(): List<Peer> {
        val s = devices.state.value
        return if (enabled.value) s.peers.filter { it.platform == "mac" && it.id in s.nearby } else emptyList()
    }

    /** Reads every nearby computer's library again. Blocks. */
    fun refreshAll() { lastRefresh = System.currentTimeMillis(); for (p in sources()) refresh(p) }

    private fun file(peer: String) = File(data, "remote-$peer.json")

    private fun refresh(peer: Peer) {
        lastRefresh = System.currentTimeMillis()
        val (items, metas) = runCatching { devices.catalog(peer) }.getOrNull() ?: return
        val c = Catalog(items, metas)
        synchronized(this) { catalogs[peer.id] = c }
        runCatching { data.mkdirs(); file(peer.id).writeText(json.encodeToString(Catalog.serializer(), c)) }
        publish()
        fetchArt(peer, items)
    }

    /** The file a remote video would be if it were here: names it the same way, and keys its frame. */
    private fun pretend(r: Record): File? {
        val name = Wire.safe(r.name) ?: return null
        return File(Wire.safe(r.folder)?.let { File(lib.root, it) } ?: lib.root, name)
    }

    /** Rebuilds what the library shows from the computers that are nearby. */
    private fun publish() = synchronized(this) {
        val items = mutableListOf<Item>()
        val metas = mutableMapOf<String, Meta>()
        val pattern = mutableMapOf<String, TrackRule>()
        val show = mutableMapOf<String, TrackRule>()
        val from = sources()
        for (p in from) {
            if (p.id !in catalogs) runCatching { json.decodeFromString(Catalog.serializer(), file(p.id).readText()) }.getOrNull()?.let { catalogs[p.id] = it }
            val c = catalogs[p.id] ?: continue
            for ((k, m) in c.metas) metas.putIfAbsent(k, m)
            // Named the way they would be if they were here, so they land in the same shows and find the same artwork.
            val here = c.items.mapNotNull { r -> pretend(r)?.let { r to it } }
            val names = Parser.parseAll(here.map { it.second to it.first.probe.duration }, lib.root)
            for ((rf, parsed0) in here.zip(names)) {
                val (r, f) = rf
                var parsed = parsed0
                if (parsed.kind == Kind.MOVIE && parsed.year == null && r.probe.duration < 40 * 60) parsed = parsed.copy(kind = Kind.VIDEO)
                items += Item("${p.id}:${r.id}", f, f.relativeTo(lib.root).invariantSeparatorsPath, parsed.title, parsed.year, parsed.season, parsed.episode,
                    parsed.kind, r.probe, r.size, (r.mtime * 1000).toLong(), r.resume, r.played?.toLong(), r.watched, Away(p.id, r.id))
                r.patternRule?.let { pattern[r.signature] = it }
                r.showRule?.let { rule -> r.showKey?.let { k -> show[k] = rule } }
            }
        }
        showing.value = from.filter { it.id in catalogs }
        lib.setRemote(items, metas, pattern, show)
    }

    /** Brings over the pictures this phone doesn't have yet: titles' artwork first, then episode stills and frames. */
    private fun fetchArt(peer: Peer, records: List<Record>) {
        synchronized(fetchingArt) { if (!fetchingArt.add(peer.id)) return }
        try {
            val keys = linkedSetOf<String>()
            val frames = mutableMapOf<String, File>()
            for (r in records) for (k in r.aux) {
                if (k == "thumb") pretend(r)?.let { lib.thumbFile(it) }?.takeIf { !it.exists() }?.let { frames[r.id] = it }
                else if (k.startsWith("art/")) Wire.safe(k.substring(4))?.takeIf { !File(lib.artDir, it).exists() }?.let { keys += k }
            }
            val ordered = keys.sortedBy { it.startsWith("art/still-") }
            val ids = frames.keys.toList()
            var at = 0
            while (at < ordered.size || at < ids.size) {
                val k = ordered.drop(at).take(24)
                val f = ids.drop(at).take(24)
                at += 24
                devices.art(peer, k, f) { key, id, bytes ->
                    val out = if (key == "thumb") frames[id] else Wire.safe(key.removePrefix("art/"))?.let { File(lib.artDir, it) }
                    if (out != null) { out.parentFile?.mkdirs(); val tmp = File(out.path + ".tmp"); tmp.writeBytes(bytes); tmp.renameTo(out) }
                }
                lib.artArrived()
            }
        } catch (_: Exception) {
        } finally {
            synchronized(fetchingArt) { fetchingArt.remove(peer.id) }
        }
    }

    /** Where the viewer got to, sent back to the computer the video is on (a few times a minute while playing). */
    private fun mark(item: Item, resume: Double?, watched: Boolean?, final: Boolean) {
        val a = item.away ?: return
        val peer = devices.state.value.peers.firstOrNull { it.id == a.peer } ?: return
        synchronized(this) {
            catalogs[a.peer]?.let { c ->
                catalogs[a.peer] = Catalog(c.items.map { r ->
                    if (r.id != a.id) r else r.copy(resume = resume ?: r.resume, watched = watched ?: r.watched,
                        played = if (resume != null) System.currentTimeMillis().toDouble() else r.played)
                }, c.metas)
            }
            val now = System.currentTimeMillis()
            if (watched == null && !final && now - (lastMark[item.id] ?: 0) < 10_000) return
            lastMark[item.id] = now
        }
        daemon("minicine-mark") { runCatching { devices.mark(peer, a.id, resume, watched) } }
    }

    /** "Keep on this phone": the copy or move question for videos that are still on the computer. */
    fun keep(items: List<Item>, title: String) {
        val first = items.firstOrNull { it.away != null }?.away ?: return
        val peer = devices.state.value.peers.firstOrNull { it.id == first.peer } ?: return
        val mine = items.filter { it.away?.peer == first.peer }
        devices.askFetching(mine.map { it.away!!.id }, title, mine.sumOf { it.size }, peer)
    }

    fun nameOf(item: Item) = item.away?.let { a -> devices.state.value.peers.firstOrNull { it.id == a.peer }?.name }

    // MARK: The address mpv plays from

    fun address(item: Item): String? {
        val a = item.away ?: return null
        return "http://127.0.0.1:${server.localPort}/$token/${a.peer}/${a.id}/${URLEncoder.encode(item.file.name, "UTF-8").replace("+", "%20")}"
    }

    private fun serve(s: Socket) {
        val input = s.getInputStream()
        val out = s.getOutputStream()
        val head = StringBuilder()
        while (!head.endsWith("\r\n\r\n")) {
            val b = input.read()
            if (b < 0 || head.length > 16_384) return
            head.append(b.toChar())
        }
        fun reply(status: String, headers: List<String> = listOf("Content-Length: 0")) {
            out.write(("HTTP/1.1 $status\r\n" + (headers + "Connection: close").joinToString("\r\n") + "\r\n\r\n").toByteArray())
            out.flush()
        }
        val lines = head.toString().split("\r\n")
        val first = lines[0].split(" ")
        if (first.size < 2 || first[0] !in setOf("GET", "HEAD")) return reply("405 Method Not Allowed")
        val parts = first[1].split("/").filter { it.isNotEmpty() }
        if (parts.size < 3 || parts[0] != token) return reply("403 Forbidden")
        var start = 0L
        var last: Long? = null
        var ranged = false
        lines.drop(1).firstOrNull { it.lowercase().startsWith("range:") }?.let { l ->
            val ab = l.substring(6).trim().removePrefix("bytes=").split("-")
            ab.getOrNull(0)?.toLongOrNull()?.let { start = it; ranged = true }
            last = ab.getOrNull(1)?.toLongOrNull()
        }
        val peer = devices.state.value.peers.firstOrNull { it.id == parts[1] } ?: return reply("502 Bad Gateway")
        val ch = runCatching { devices.open(peer, Msg("read", id = parts[2], offset = start)) }.getOrNull() ?: return reply("502 Bad Gateway")
        try {
            val f = runCatching { ch.expect() }.getOrNull()
            val size = f?.size
            if (f?.t != "file" || size == null) return reply("404 Not Found")
            if (start >= size && size > 0) return reply("416 Range Not Satisfiable", listOf("Content-Range: bytes */$size"))
            val end = minOf(last ?: (size - 1), size - 1)
            var left = maxOf(0, end - start + 1)
            reply(if (ranged) "206 Partial Content" else "200 OK",
                listOf("Content-Type: application/octet-stream", "Accept-Ranges: bytes", "Content-Length: $left") +
                    if (ranged) listOf("Content-Range: bytes $start-$end/$size") else emptyList())
            if (first[0] != "GET") return
            while (left > 0) {
                val d = (ch.receive() as? Channel.Frame.Bytes)?.data ?: return
                val n = minOf(d.size.toLong(), left).toInt()
                out.write(d, 0, n)      // fails when mpv has gone elsewhere (a seek, or it closed)
                left -= n
            }
            out.flush()
        } finally {
            ch.close()
        }
    }
}
