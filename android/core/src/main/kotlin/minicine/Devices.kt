package minicine

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.serialization.Serializable
import java.io.File
import java.io.RandomAccessFile
import java.net.ServerSocket
import java.net.Socket
import java.util.UUID
import java.util.concurrent.Executors

/** What the transfer code needs from the library. */
interface TransferHost {
    val items: List<Item>
    val titles: List<Title>
    val receiveRoot: File?
    val artDir: File
    fun record(item: Item): Record
    fun meta(item: Item): Meta?
    fun thumbFile(video: File): File
    /** A received file is in place (or was already here): take its details, resume point and artwork data. */
    fun ingest(r: Record, meta: Meta?, file: File, fresh: Boolean)
    fun removeMoved(items: List<Item>)
    fun note(s: String)
    fun scan()
}

/** How devices find each other (Android: NsdManager; tests: dns-sd). */
interface Discovery {
    fun start(id: String, port: Int, found: (Map<String, Endpoint>) -> Unit)
    fun stop()
}

enum class JobState { RUNNING, FINISHED, FAILED }

data class Job(
    val id: String, val title: String, val peer: String, val incoming: Boolean, val move: Boolean,
    val total: Long = 0, val done: Long = 0, val rate: Double = 0.0, val state: JobState = JobState.RUNNING,
    val notes: List<String> = emptyList(), val error: String? = null,
) {
    val fraction get() = if (total > 0) minOf(1.0, done.toDouble() / total) else 0.0
    val summary: String
        get() {
            val verb = if (incoming) (if (move) "Moving from" else "Copying from") else if (move) "Moving to" else "Copying to"
            return when (state) {
                JobState.RUNNING -> "$verb $peer · ${bytesText(done)} of ${bytesText(total)}" +
                    if (rate > 0 && total > done) " · ${formatDuration(maxOf(60.0, (total - done) / rate))} left" else ""
                JobState.FINISHED -> notes.firstOrNull() ?: if (incoming) "Now on this device" else "Now on $peer"
                JobState.FAILED -> error ?: "The connection dropped."
            }
        }
}

/** "Copy or Move?", with the size and the room on the receiving device. */
data class TransferRequest(val title: String, val size: Long, val peer: Peer, val items: List<Item>? = null, val remoteIds: List<String>? = null) {
    val incoming get() = items == null
    val heading get() = if (incoming) "Bring “$title” to this phone?" else "Send “$title” to ${peer.name}?"
    fun fits(room: Long?) = room == null || room > size + 200_000_000
    fun message(room: Long?): String {
        val target = if (incoming) "this phone" else peer.name
        val source = if (incoming) peer.name else "this phone"
        val tail = "Move takes it off $source once it has arrived safely. Where you left off goes with it."
        if (room == null) return "It’s ${bytesText(size)}. $tail"
        if (!fits(room)) return "It’s ${bytesText(size)}, but $target only has ${bytesText(room)} free."
        return "It’s ${bytesText(size)}; $target has ${bytesText(room)} free. $tail"
    }
}

data class DevicesState(
    val peers: List<Peer> = emptyList(), val nearby: Set<String> = emptySet(), val pairingCode: String? = null,
    val jobs: List<Job> = emptyList(), val free: Map<String, Long> = emptyMap(), val request: TransferRequest? = null,
) {
    val busy get() = jobs.any { it.state == JobState.RUNNING }
}

class Devices(private val data: File, private val host: TransferHost, private val discovery: Discovery, private val deviceName: String,
              private val platform: String = "android") {
    @Serializable private data class Saved(val id: String, val peers: List<Peer>)

    val state = MutableStateFlow(DevicesState())
    val id: String
    private val file = File(data, "devices.json")
    private val pool = Executors.newCachedThreadPool { r -> Thread(r, "minicine-transfer").apply { isDaemon = true } }
    private var server: ServerSocket? = null
    private var discovered: Map<String, Endpoint> = emptyMap()
    private val manual = mutableMapOf<String, Endpoint>()     // peers reached by address (tests, the emulator)
    private var looking = false
    private val cancels = mutableMapOf<String, () -> Unit>()
    @Volatile private var pairingStamp = 0L

    init {
        val saved = runCatching { json.decodeFromString(Saved.serializer(), file.readText()) }.getOrNull()
        id = saved?.id ?: Wire.random(6).joinToString("") { "%02x".format(it) }
        state.update { it.copy(peers = saved?.peers ?: emptyList()) }
    }

    private fun save() {
        data.mkdirs()
        file.writeText(json.encodeToString(Saved.serializer(), Saved(id, state.value.peers)))
        file.setReadable(false, false); file.setReadable(true, true)
        file.setWritable(false, false); file.setWritable(true, true)
    }

    private fun endpoint(peerId: String): Endpoint? = synchronized(this) { discovered[peerId] ?: manual[peerId] }

    /** Tells Minicine where a paired device is when it can't be found by itself (the emulator, in tests). */
    fun reach(peerId: String, e: Endpoint) { synchronized(this) { manual[peerId] = e }; publishNearby() }

    private fun publishNearby() = state.update { it.copy(nearby = synchronized(this) { discovered.keys + manual.keys }) }

    // MARK: Finding each other

    /** Starts or stops listening and looking, to match whether there's anyone to talk to. */
    @Synchronized fun apply() {
        val s = state.value
        val wanted = s.peers.isNotEmpty() || s.pairingCode != null || looking
        if (!wanted) { stop(); return }
        if (server != null) return
        val srv = ServerSocket(0)
        server = srv
        pool.execute {
            while (!srv.isClosed) {
                val sock = runCatching { srv.accept() }.getOrNull() ?: break
                pool.execute { serve(sock) }
            }
        }
        discovery.start(id, srv.localPort) { found ->
            synchronized(this) { discovered = found - id }
            publishNearby()
        }
    }

    @Synchronized fun stop() {
        runCatching { server?.close() }
        server = null
        discovery.stop()
        discovered = emptyMap()
        publishNearby()
    }

    /** The app came back to the front: listeners and discovery may have been dropped while it was away. */
    fun restart() { stop(); apply() }

    val port get() = server?.localPort

    // MARK: Pairing

    /** Shows a code for another device to scan or type. Valid for five minutes. */
    fun startPairing(): String {
        val code = Wire.newCode()
        val stamp = System.nanoTime()
        pairingStamp = stamp
        state.update { it.copy(pairingCode = code) }
        apply()
        pool.execute { Thread.sleep(300_000); if (pairingStamp == stamp) stopPairing() }
        return code
    }

    fun stopPairing() {
        pairingStamp = 0
        if (state.value.pairingCode == null) return
        state.update { it.copy(pairingCode = null) }
        apply()
    }

    /** Pairs with the nearby device showing this code (or the one at `direct`). Blocks; call off the main thread. */
    fun join(typed: String, direct: Endpoint? = null): Peer {
        val code = Wire.normalize(typed) ?: throw TransferException("That doesn’t look like a Minicine code. It’s 16 letters and digits.")
        val key = Wire.pairKey(code)
        looking = true
        apply()
        try {
            repeat(8) { attempt ->
                val candidates = listOfNotNull(direct) + synchronized(this) { discovered.values.toList() }
                for (e in candidates) {
                    val (ch, hello, salt, from) = runCatching { dial(e, "pair", key) }.getOrNull() ?: continue
                    runCatching { ch.send(Msg("bye")) }
                    ch.close()
                    val peer = Peer(from, hello.name ?: "Device", hello.platform ?: "mac", Wire.b64(Wire.derive(key, salt, "minicine v1 peer")))
                    if (e == direct) synchronized(this) { manual[from] = e }
                    add(peer)
                    hello.free?.let { f -> state.update { it.copy(free = it.free + (peer.id to f)) } }
                    return peer
                }
                if (attempt < 7) Thread.sleep(1000)
            }
        } finally {
            looking = false
            apply()
        }
        throw TransferException(if (state.value.nearby.isEmpty())
            "No device found nearby. Open Minicine on the other device, keep it on the pairing screen, and put both on the same Wi-Fi (this phone’s hotspot works)."
        else "No nearby device is showing that code. Check it and try again.")
    }

    /** `paired`: this device was showing the code, which stops working in the same moment the peer appears. */
    private fun add(p: Peer, paired: Boolean = false) {
        if (paired) pairingStamp = 0
        state.update { it.copy(peers = it.peers.filter { o -> o.id != p.id } + p, pairingCode = if (paired) null else it.pairingCode) }
        save(); apply(); publishNearby()
    }

    fun forget(p: Peer) {
        state.update { it.copy(peers = it.peers.filter { o -> o.id != p.id }) }
        save(); apply()
    }

    // MARK: Connecting

    private fun hello() = Msg("hello", name = deviceName, platform = platform, free = host.receiveRoot?.usableSpace)

    private data class Dialled(val ch: Channel, val hello: Msg, val salt: ByteArray, val from: String)

    private fun dial(e: Endpoint, mode: String, key: ByteArray): Dialled {
        val ch = Channel.open(e)
        try {
            val nonce = Wire.random(16)
            ch.sendPlain(Plain(Wire.VERSION, id, mode, Wire.b64(nonce)))
            val reply = ch.receivePlain()
            if (reply.v != Wire.VERSION) throw TransferException("The other device has a different version of Minicine. Update both.")
            val salt = nonce + Wire.unb64(reply.nonce)
            ch.secure(key, salt, client = true)
            ch.send(hello())
            return Dialled(ch, ch.expect("hello"), salt, reply.from)
        } catch (e: Exception) {
            ch.close(); throw e
        }
    }

    private fun connect(peer: Peer): Channel {
        val e = endpoint(peer.id) ?: throw TransferException("${peer.name} isn’t nearby. Open Minicine on it, and put both on the same Wi-Fi.")
        try {
            val d = dial(e, "peer", Wire.unb64(peer.key))
            noteHello(peer, d.hello)
            return d.ch
        } catch (e: TransferException) {
            throw e
        } catch (e: Exception) {
            throw TransferException("Couldn’t reach ${peer.name}. Open Minicine on it and keep it on screen.")
        }
    }

    private fun noteHello(peer: Peer, hello: Msg) {
        hello.free?.let { f -> state.update { it.copy(free = it.free + (peer.id to f)) } }
        val n = hello.name
        if (n != null && n != peer.name) { state.update { it.copy(peers = it.peers.map { o -> if (o.id == peer.id) o.copy(name = n) else o }) }; save() }
    }

    private fun serve(sock: Socket) {
        sock.tcpNoDelay = true
        sock.soTimeout = 60_000
        val ch = Channel(sock)
        try {
            val first = ch.receivePlain()
            if (first.v != Wire.VERSION) return
            val pairing = first.mode == "pair"
            val key = if (pairing) Wire.pairKey(state.value.pairingCode ?: return)
            else Wire.unb64(state.value.peers.firstOrNull { it.id == first.from }?.key ?: return)
            val nonce = Wire.random(16)
            ch.sendPlain(Plain(Wire.VERSION, id, first.mode, Wire.b64(nonce)))
            val salt = Wire.unb64(first.nonce) + nonce
            ch.secure(key, salt, client = false)
            val theirs = ch.expect("hello")       // only a device with the key gets this far
            ch.send(hello())
            val peer: Peer
            if (pairing) {
                peer = Peer(first.from, theirs.name ?: "Device", theirs.platform ?: "mac", Wire.b64(Wire.derive(key, salt, "minicine v1 peer")))
                add(peer, paired = true)
                host.note("Paired with ${peer.name}")
            } else {
                peer = state.value.peers.first { it.id == first.from }
            }
            noteHello(peer, theirs)
            val ask = ch.expect()
            when (ask.t) {
                "list" -> ch.send(Msg("list", free = host.receiveRoot?.usableSpace, titles = listing()))
                "send" -> run(begin(titleOf(ask.items ?: emptyList()), peer.name, incoming = true, move = ask.move ?: false) { ch.close() }) { job ->
                    Engine.receive(ch, ask, host, meter(job))
                }
                "fetch" -> {
                    val wanted = (ask.ids ?: emptyList()).toSet()
                    val list = host.items.filter { it.id in wanted }
                    if (list.isEmpty()) { ch.send(Msg("skip", reason = "gone")); return }
                    run(begin(titleOf(list), peer.name, incoming = false, move = ask.move ?: false) { ch.close() }) { job ->
                        Engine.send(ch, list, ask.move ?: false, host, peer.name, meter(job))
                    }
                }
            }
        } catch (_: Exception) {
        } finally {
            ch.close()
        }
    }

    // MARK: What the app calls (all of these return at once or block: none touch the UI thread's patience)

    /** The other device's library. Blocks. */
    fun library(peer: Peer): List<RemoteTitle> {
        val ch = connect(peer)
        try {
            ch.send(Msg("list"))
            val m = ch.expect("list")
            m.free?.let { f -> state.update { it.copy(free = it.free + (peer.id to f)) } }
            return m.titles ?: emptyList()
        } finally { ch.close() }
    }

    /** Connects to a paired device and asks it for one thing; the caller reads the answer and closes the channel. Blocks. */
    fun open(peer: Peer, ask: Msg): Channel {
        val ch = connect(peer)
        try { ch.send(ask) } catch (e: Exception) { ch.close(); throw e }
        return ch
    }

    /** Every video on the other device, with what's known about each (to show its library here and play from it). Blocks. */
    fun catalog(peer: Peer): Pair<List<Record>, Map<String, Meta>> {
        val ch = open(peer, Msg("catalog"))
        try {
            val items = mutableListOf<Record>()
            val metas = mutableMapOf<String, Meta>()
            while (true) {
                val m = ch.expect("catalog")
                items += m.items ?: emptyList()
                for ((k, v) in m.metas ?: emptyMap()) metas.putIfAbsent(k, v)
                if (m.more != true) break
            }
            runCatching { ch.send(Msg("bye")) }
            return items to metas
        } finally { ch.close() }
    }

    /** Fetches artwork files (`keys`: "art/<file>") and videos' frames (`ids`) from the other device. Blocks. */
    fun art(peer: Peer, keys: List<String>, ids: List<String>, save: (key: String, id: String?, bytes: ByteArray) -> Unit) {
        val ch = open(peer, Msg("art", ids = ids, aux = keys))
        try {
            while (true) {
                val head = ch.expect()
                if (head.t == "end") break
                val size = head.size ?: -1
                if (head.t != "aux" || head.key == null || size < 0 || size >= (64 shl 20)) throw TransferException("The other device sent something unexpected")
                val data = java.io.ByteArrayOutputStream()
                while (data.size() < size) {
                    val f = ch.receive() as? Channel.Frame.Bytes ?: throw TransferException("The other device sent something unexpected")
                    data.write(f.data)
                }
                if (data.size() > 0) save(head.key, head.id, data.toByteArray())
            }
            runCatching { ch.send(Msg("bye")) }
        } finally { ch.close() }
    }

    /** Tells the device a video was played from where it got to. Blocks. */
    fun mark(peer: Peer, id: String, resume: Double?, watched: Boolean?) {
        val ch = open(peer, Msg("mark", id = id, resume = resume, watched = watched))
        try { ch.expect("ok"); runCatching { ch.send(Msg("bye")) } } finally { ch.close() }
    }

    fun askSending(list: List<Item>, title: String, peer: Peer) {
        state.update { it.copy(request = TransferRequest(title, list.sumOf { i -> i.size }, peer, items = list)) }
        pool.execute { runCatching { connect(peer).apply { runCatching { send(Msg("bye")) }; close() } } }   // refreshes its free space
    }

    fun askFetching(ids: List<String>, title: String, size: Long, peer: Peer) =
        state.update { it.copy(request = TransferRequest(title, size, peer, remoteIds = ids)) }

    fun clearRequest() = state.update { it.copy(request = null) }

    fun room(r: TransferRequest): Long? = if (r.incoming) host.receiveRoot?.usableSpace else state.value.free[r.peer.id]

    fun start(r: TransferRequest, move: Boolean) {
        clearRequest()
        if (r.items != null) send(r.items, r.title, r.peer, move) else if (r.remoteIds != null) fetch(r.remoteIds, r.title, r.peer, move)
    }

    /** Copies or moves videos from here to a paired device. */
    fun send(list: List<Item>, title: String, peer: Peer, move: Boolean) {
        val job = begin(title, peer.name, incoming = false, move = move, cancel = null)
        pool.execute {
            run(job) {
                val ch = connect(peer)
                synchronized(cancels) { cancels[job.id] = { ch.close() } }
                try { Engine.send(ch, list, move, host, peer.name, meter(job)) } finally { ch.close() }
            }
        }
    }

    /** Copies or moves videos from a paired device to here. */
    fun fetch(ids: List<String>, title: String, peer: Peer, move: Boolean) {
        val job = begin(title, peer.name, incoming = true, move = move, cancel = null)
        pool.execute {
            run(job) {
                val ch = connect(peer)
                synchronized(cancels) { cancels[job.id] = { ch.close() } }
                try {
                    ch.send(Msg("fetch", move = move, ids = ids))
                    val m = ch.expect()
                    if (m.t != "send") throw TransferException("Those videos aren’t on ${peer.name} any more.")
                    Engine.receive(ch, m, host, meter(job))
                } finally { ch.close() }
            }
        }
    }

    fun dismiss(job: Job) {
        synchronized(cancels) { cancels.remove(job.id) }?.invoke()
        state.update { it.copy(jobs = it.jobs.filter { j -> j.id != job.id }) }
    }

    private fun begin(title: String, peer: String, incoming: Boolean, move: Boolean, cancel: (() -> Unit)?): Job {
        val job = Job(UUID.randomUUID().toString(), title, peer, incoming, move)
        if (cancel != null) synchronized(cancels) { cancels[job.id] = cancel }
        state.update { it.copy(jobs = it.jobs + job) }
        return job
    }

    private fun edit(id: String, f: (Job) -> Job) = state.update { it.copy(jobs = it.jobs.map { j -> if (j.id == id) f(j) else j }) }

    private fun meter(job: Job) = Meter { total, add, rate, note ->
        edit(job.id) { j -> j.copy(total = total ?: j.total, done = j.done + add, rate = rate ?: j.rate, notes = if (note != null) j.notes + note else j.notes) }
    }

    private fun run(job: Job, work: (Job) -> Unit) {
        try {
            work(job)
            edit(job.id) { it.copy(done = it.total, state = JobState.FINISHED) }
            val linger = if (state.value.jobs.firstOrNull { it.id == job.id }?.notes.isNullOrEmpty()) 5000L else 12000L
            pool.execute { Thread.sleep(linger); state.update { it.copy(jobs = it.jobs.filter { j -> j.id != job.id }) } }
        } catch (e: Exception) {
            val why = (e as? TransferException)?.message ?: "The connection dropped."
            edit(job.id) { it.copy(state = JobState.FAILED, error = if (it.done > 0) "$why Start it again to carry on from ${(it.fraction * 100).toInt()}%." else why) }
        } finally {
            synchronized(cancels) { cancels.remove(job.id) }
        }
    }

    private fun titleOf(records: List<Record>): String {
        val f = records.firstOrNull() ?: return "Videos"
        val name = Parser.parseName(f.name.substringBeforeLast('.')).title
        return if (records.size == 1) name else "$name and ${records.size - 1} more"
    }

    @JvmName("titleOfItems")
    private fun titleOf(list: List<Item>): String {
        val f = list.firstOrNull() ?: return "Videos"
        return if (list.size == 1) f.title else if (list.map { it.title }.toSet().size == 1) "${f.title} (${list.size} episodes)" else "${f.title} and ${list.size - 1} more"
    }

    // Only what's really on this device (the phone also shows what it can play from a computer).
    private fun listing(): List<RemoteTitle> = host.titles.filter { it.here.isNotEmpty() }.map { t ->
        RemoteTitle(t.id, t.type.name.lowercase(), t.displayTitle, t.displayYear, t.here.sumOf { it.size }, t.here.map { it.id },
            episodes = if (t.type == TitleType.SHOW) t.here.map { e -> RemoteEpisode(e.id, e.epLabel, t.meta?.episode(e.season, e.episode)?.name, e.size, e.watched) } else null,
            art = t.meta?.poster ?: t.meta?.backdrop, watched = t.here.all { it.watched }, progress = t.item.progress)
    }.sortedBy { it.title.lowercase() }
}

/** Counts bytes and reports to the job a few times a second. */
class Meter(private val report: (total: Long?, add: Long, rate: Double?, note: String?) -> Unit) {
    private var pending = 0L
    private var last = 0L
    private var windowBytes = 0L
    private var windowStart = System.nanoTime()
    fun total(n: Long) = report(n, 0, null, null)
    fun note(s: String) = report(null, 0, null, s)
    fun add(n: Long, force: Boolean = false) {
        pending += n; windowBytes += n
        val now = System.nanoTime()
        if (!force && now - last < 250_000_000) return
        var rate: Double? = null
        if (now - windowStart > 1_500_000_000) { rate = windowBytes / ((now - windowStart) / 1e9); windowBytes = 0; windowStart = now }
        report(null, pending, rate, null)
        pending = 0; last = now
    }
}

object Engine {
    /** The artwork that should travel with a video: its title's art, its episode still, and its frame if one exists. */
    fun auxKeys(item: Item, meta: Meta?, host: TransferHost): List<String> {
        val keys = listOfNotNull(meta?.backdrop, meta?.poster, meta?.logo).toMutableList()
        meta?.episode(item.season, item.episode)?.still?.let { keys += stillName(it) }
        val out = keys.filter { File(host.artDir, it).exists() }.map { "art/$it" }.toMutableList()
        if (host.thumbFile(item.file).exists()) out += "thumb"
        return out
    }

    /** Where a downloaded episode still is kept: the same name on every device. */
    fun stillName(remote: String) = "still-${md5(remote).take(16)}.jpg"

    private fun auxFile(key: String, video: File, host: TransferHost): File? {
        if (key == "thumb") return host.thumbFile(video)
        if (!key.startsWith("art/")) return null
        return File(host.artDir, Wire.safe(key.substring(4)) ?: return null)
    }

    fun send(ch: Channel, list: List<Item>, move: Boolean, host: TransferHost, peerName: String, meter: Meter) {
        val records = list.map { host.record(it) }
        val metas = mutableMapOf<String, Meta>()
        for ((it, r) in list.zip(records)) if (r.metaKey !in metas) host.meta(it)?.let { m -> metas[r.metaKey] = m }
        meter.total(records.sumOf { it.size })
        ch.send(Msg("send", items = records, metas = metas, move = move))
        val delivered = mutableListOf<Item>()
        val buf = ByteArray(Wire.CHUNK)
        for ((it, r) in list.zip(records)) {
            val m = ch.expect()
            if (m.t == "skip") {
                if (m.reason == "exists") delivered += it
                meter.add(r.size, force = true)
                continue
            }
            if (m.t != "want") throw TransferException("The other device sent something unexpected")
            for (key in m.aux ?: emptyList()) {
                val data = auxFile(key, it.file, host)?.takeIf { f -> f.exists() }?.readBytes() ?: ByteArray(0)
                ch.send(Msg("aux", key = key, size = data.size.toLong()))
                var at = 0
                while (at < data.size) { val n = minOf(Wire.CHUNK, data.size - at); ch.send(data.copyOfRange(at, at + n)); at += n }
            }
            val offset = (m.offset ?: 0).coerceIn(0, r.size)
            if (it.file.length() != r.size) throw TransferException("“${r.name}” changed or can’t be read.")
            RandomAccessFile(it.file, "r").use { f ->
                f.seek(offset)
                meter.add(offset, force = true)
                var left = r.size - offset
                while (left > 0) {
                    val n = f.read(buf, 0, minOf(buf.size.toLong(), left).toInt())
                    if (n <= 0) throw TransferException("“${r.name}” changed while it was being sent.")
                    ch.send(buf, n)
                    left -= n
                    meter.add(n.toLong())
                }
            }
            ch.send(Msg("end", id = r.id))
            ch.expect("ok")
            delivered += it
        }
        runCatching { ch.send(Msg("bye")) }
        val skipped = list.size - delivered.size
        if (delivered.isEmpty() && skipped > 0) throw TransferException("Not enough room on $peerName.")
        if (skipped > 0) meter.note("$skipped didn’t fit on $peerName")
        if (move && delivered.isNotEmpty()) host.removeMoved(delivered)
    }

    fun receive(ch: Channel, ask: Msg, host: TransferHost, meter: Meter) {
        val records = ask.items ?: emptyList()
        val root = host.receiveRoot ?: throw TransferException("Minicine has nowhere to keep videos on this device.")
        meter.total(records.sumOf { it.size })
        var noRoom = 0
        for (r in records) {
            val name = Wire.safe(r.name)
            if (name == null || name.substringAfterLast('.', "").lowercase() !in Library.videoExt) { ch.send(Msg("skip", id = r.id, reason = "name")); continue }
            val dir = Wire.safe(r.folder)?.let { File(root, it) } ?: root
            var final = File(dir, name)
            if (final.exists()) {
                if (final.length() == r.size) {
                    host.ingest(r, ask.metas?.get(r.metaKey), final, fresh = false)
                    ch.send(Msg("skip", id = r.id, reason = "exists"))
                    meter.add(r.size, force = true)
                    continue
                }
                final = File(dir, "${name.substringBeforeLast('.')} (2).${name.substringAfterLast('.')}")
            }
            dir.mkdirs()
            val part = File(dir, ".$name.${r.size}-${r.mtime.toLong()}.minicinepart")
            var offset = if (part.exists()) part.length() else 0
            if (offset > r.size) { part.delete(); offset = 0 }
            if (dir.usableSpace < r.size - offset + 200_000_000) {
                noRoom++
                ch.send(Msg("skip", id = r.id, reason = "space"))
                meter.add(r.size, force = true)
                continue
            }
            val need = r.aux.mapNotNull { key -> auxFile(key, final, host)?.takeIf { !it.exists() }?.let { key to it } }
            ch.send(Msg("want", id = r.id, offset = offset, aux = need.map { it.first }))
            for ((key, file) in need) {
                val head = ch.expect("aux")
                val size = head.size ?: -1
                if (head.key != key || size < 0 || size >= (64 shl 20)) throw TransferException("The other device sent something unexpected")
                val data = java.io.ByteArrayOutputStream()
                while (data.size() < size) {
                    val f = ch.receive() as? Channel.Frame.Bytes ?: throw TransferException("The other device sent something unexpected")
                    data.write(f.data)
                }
                if (data.size() > 0) { file.parentFile?.mkdirs(); val tmp = File(file.path + ".tmp"); tmp.writeBytes(data.toByteArray()); tmp.renameTo(file) }
            }
            var got = offset
            RandomAccessFile(part, "rw").use { f ->
                f.setLength(offset)
                f.seek(offset)
                meter.add(offset, force = true)
                while (true) {
                    when (val fr = ch.receive()) {
                        is Channel.Frame.Bytes -> {
                            if (got + fr.data.size > r.size) throw TransferException("The other device sent too much")
                            f.write(fr.data)
                            got += fr.data.size
                            meter.add(fr.data.size.toLong())
                        }
                        is Channel.Frame.Message -> { if (fr.msg.t != "end") throw TransferException("The other device sent something unexpected"); break }
                    }
                }
                if (got != r.size) throw TransferException("“$name” arrived incomplete.")
                f.fd.sync()
            }
            part.setLastModified((r.mtime * 1000).toLong())
            if (!part.renameTo(final)) throw TransferException("Couldn’t save “$name”.")
            host.ingest(r, ask.metas?.get(r.metaKey), final, fresh = true)
            ch.send(Msg("ok", id = r.id))
        }
        runCatching { ch.expect("bye") }
        if (noRoom > 0) meter.note(if (noRoom == records.size) "Not enough room on this device" else "$noRoom didn’t fit on this device")
        host.scan()
        if (noRoom == records.size && records.isNotEmpty()) throw TransferException("Not enough room on this device.")
    }
}
