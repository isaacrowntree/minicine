package minicine

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder

/** The bits only the phone itself can do. */
interface Platform {
    /** Length, picture and tracks of a video that didn't arrive from another Minicine (null: can't be read yet). */
    fun probe(file: File): Probe?
    /** Saves a frame from the video as a JPEG. */
    fun thumbnail(file: File, atSeconds: Double, out: File): Boolean
    /** Whether a downloaded file really is a picture. */
    fun isImage(data: ByteArray): Boolean = data.size > 1000
}

data class Snapshot(val items: List<Item> = emptyList(), val remote: List<Item> = emptyList(), val titles: List<Title> = emptyList(), val loaded: Boolean = false, val scanning: Boolean = false)

/**
 * The library is one folder (the app's own): what other Minicines send, plus anything copied in. Ids and cache keys
 * are paths relative to it. Mirrors ios/Sources/Library.swift.
 */
class Library(val root: File, private val data: File, private val platform: Platform, private val online: Boolean = true) : TransferHost {
    @Serializable private class Cache(val probes: MutableMap<String, Probe> = mutableMapOf(), val meta: MutableMap<String, Meta?> = mutableMapOf())
    @Serializable private class State(
        val played: MutableMap<String, Double> = mutableMapOf(), val watched: MutableMap<String, Double> = mutableMapOf(),
        val resume: MutableMap<String, Double> = mutableMapOf(), val rulesByPattern: MutableMap<String, TrackRule> = mutableMapOf(),
        val rulesByShow: MutableMap<String, TrackRule> = mutableMapOf(),
    )

    val snapshot = MutableStateFlow(Snapshot())
    val toast = MutableStateFlow<String?>(null)
    override val artDir = File(data, "art")
    private val thumbsDir = File(data, "thumbs")
    private val cacheFile = File(data, "library-cache.json")
    private val stateFile = File(data, "state.json")
    private val cache: Cache
    private val state: State
    private val scanLock = Any()
    private var lastSave = 0L
    /** The video files the last scan found (what `rebuild` draws from, whoever calls it). */
    private var files: List<File> = emptyList()
    // Videos on a paired computer that's nearby: shown with the rest, played from there (Remote.kt).
    private var remote: List<Item> = emptyList()
    private var remoteMeta: Map<String, Meta> = emptyMap()
    private var remotePattern: Map<String, TrackRule> = emptyMap()
    private var remoteShow: Map<String, TrackRule> = emptyMap()
    /** Told where a remote video got to (item, resume, watched, final). */
    var remoteHook: ((Item, Double?, Boolean?, Boolean) -> Unit)? = null

    init {
        root.mkdirs(); artDir.mkdirs(); thumbsDir.mkdirs()
        cache = runCatching { json.decodeFromString(Cache.serializer(), cacheFile.readText()) }.getOrNull() ?: Cache()
        state = runCatching { json.decodeFromString(State.serializer(), stateFile.readText()) }.getOrNull() ?: State()
    }

    override val items get() = snapshot.value.items
    override val titles get() = snapshot.value.titles
    override val receiveRoot get() = root
    val usedSpace get() = items.sumOf { it.size }

    private fun rel(f: File) = f.relativeTo(root).invariantSeparatorsPath
    private fun key(f: File) = "${rel(f)}|${f.length()}|${f.lastModified() / 1000}"
    private fun idFor(f: File) = md5(rel(f)).take(16)

    // MARK: Scanning

    /** Reads the folder. Blocks; call off the main thread. */
    override fun scan() {
        readFolder()
        enrich()
    }

    private val enriching = java.util.concurrent.atomic.AtomicBoolean(false)
    @Volatile private var enrichAgain = false

    /** Artwork from the internet and frames from the videos. Never holds up a scan (so never a transfer): one run at a time, and a scan that lands meanwhile gets another pass. */
    private fun enrich() {
        if (!enriching.compareAndSet(false, true)) { enrichAgain = true; return }
        try {
            do { enrichAgain = false; if (online) fetchMeta(); makeThumbs() } while (enrichAgain)
        } finally { enriching.set(false) }
        if (enrichAgain) enrich()
    }

    private fun readFolder() = synchronized(scanLock) {
        snapshot.value = snapshot.value.copy(scanning = true)
        val files = walk(root)
        for (f in files) if (synchronized(this) { cache.probes[key(f)] } == null) platform.probe(f)?.let { p -> synchronized(this) { cache.probes[key(f)] = p } }
        synchronized(this) { this.files = files }
        rebuild()
        saveCache()
        snapshot.value = snapshot.value.copy(loaded = true, scanning = false)
    }

    private fun rebuild() = synchronized(this) {
        val playable = files.mapNotNull { f -> cache.probes[key(f)]?.takeIf { it.duration >= MIN_SECONDS }?.let { f to it } }
        val names = Parser.parseAll(playable.map { it.first to it.second.duration }, root)
        val out = playable.zip(names).map { (fp, parsed0) ->
            val (f, p) = fp
            var parsed = parsed0
            // No year and short: a clip, not a film.
            if (parsed.kind == Kind.MOVIE && parsed.year == null && p.duration < 40 * 60) parsed = parsed.copy(kind = Kind.VIDEO)
            val id = idFor(f)
            Item(id, f, rel(f), parsed.title, parsed.year, parsed.season, parsed.episode, parsed.kind, p, f.length(), f.lastModified(),
                state.resume[id] ?: 0.0, state.played[id]?.toLong(), state.watched[id] != null)
        }
        // A video that's also on this phone is shown once, as the copy here.
        val here = out.map { "${it.file.name}|${it.size}" }.toSet()
        val all = out + remote.filter { "${it.file.name}|${it.size}" !in here }
        snapshot.value = snapshot.value.copy(items = out, remote = remote, titles = group(all) { cache.meta[it.metaKey] ?: remoteMeta[it.metaKey] })
    }

    fun setRemote(list: List<Item>, metas: Map<String, Meta>, pattern: Map<String, TrackRule>, show: Map<String, TrackRule>) = synchronized(this) {
        remote = list; remoteMeta = metas; remotePattern = pattern; remoteShow = show
        rebuild()
    }

    /** Pictures for remote titles have arrived: draw them. */
    fun artArrived() { artVersion.value += 1 }
    /** Goes up when pictures arrive from a computer, so screens that looked one up draw again. */
    val artVersion = MutableStateFlow(0)

    fun item(id: String): Item? = snapshot.value.let { s -> s.items.firstOrNull { it.id == id } ?: s.remote.firstOrNull { it.id == id } }

    private fun editRemote(id: String, f: (Item) -> Item) { remote = remote.map { if (it.id == id) f(it) else it } }

    private fun fetchMeta() {
        val seen = mutableSetOf<String>()
        for (it in items) {
            if (it.kind == Kind.VIDEO || !seen.add(it.metaKey)) continue
            val had = synchronized(this) { cache.meta.containsKey(it.metaKey) to cache.meta[it.metaKey] }
            if (had.first && (had.second == null || (had.second?.version ?: 0) >= META_VERSION)) continue
            val m = try { Cinemeta.lookup(it.title, it.year, it.kind == Kind.EPISODE, md5(it.metaKey).take(12), artDir, platform, have(items, it.showKey)) } catch (e: Exception) { continue }
            synchronized(this) { cache.meta[it.metaKey] = m }
            saveCache()
            rebuild()
        }
    }

    /** A frame for anything with no official picture (so it has a face here, and on a device it's sent to). */
    private fun makeThumbs() {
        for (it in items) {
            val m = meta(it)
            if (m?.backdrop != null && (it.kind != Kind.EPISODE || m.episode(it.season, it.episode)?.still != null)) continue
            val out = thumbFile(it.file)
            if (!out.exists()) platform.thumbnail(it.file, maxOf(5.0, it.probe.duration * if (it.kind == Kind.EPISODE) 0.3 else 0.18), out)
        }
    }

    // MARK: Watching

    fun markPlayed(item: Item) = synchronized(this) {
        if (item.away != null) editRemote(item.id) { it.copy(lastPlayed = System.currentTimeMillis()) }
        else { state.played[item.id] = System.currentTimeMillis().toDouble(); saveState() }
        rebuild()
    }

    fun episodeAfter(item: Item): Item? {
        val show = titles.firstOrNull { it.id == "show:${item.showKey}" } ?: return null
        val i = show.episodes.indexOfFirst { it.id == item.id }
        return if (i >= 0) show.episodes.getOrNull(i + 1) else null
    }

    fun setResume(id: String, t: Double, final: Boolean = false) {
        // The computer is told outside this library's lock (it takes its own).
        val away = synchronized(this) { remote.firstOrNull { it.id == id }?.also { editRemote(id) { r -> r.copy(resume = t) }; rebuild() } }
        if (away != null) remoteHook?.invoke(away, t, null, final) else setLocalResume(id, t, final)
    }

    private fun setLocalResume(id: String, t: Double, final: Boolean) = synchronized(this) {
        if (t > 1) state.resume[id] = t else state.resume.remove(id)
        if (final || System.currentTimeMillis() - lastSave > 10_000) saveState()
        rebuild()
    }

    fun setWatched(list: List<Item>, on: Boolean) {
        synchronized(this) {
            for (it in list) {
                if (it.away != null) editRemote(it.id) { r -> r.copy(watched = on) }
                else if (on) state.watched[it.id] = System.currentTimeMillis().toDouble() else state.watched.remove(it.id)
            }
            saveState(); rebuild()
        }
        for (it in list) if (it.away != null) remoteHook?.invoke(it, null, on, true)
    }

    /** Deletes the files, and a release folder once it holds no other video. Blocks. */
    fun delete(list: List<Item>) {
        for (it in list.filter { i -> i.away == null }) {
            it.file.delete()
            thumbFile(it.file).delete()
            synchronized(this) { state.resume.remove(it.id) }
            val parent = it.file.parentFile ?: continue
            if (parent.canonicalFile == root.canonicalFile) continue
            if (parent.listFiles()?.none { f -> f.extension.lowercase() in videoExt || f.extension == "minicinepart" } == true) parent.deleteRecursively()
        }
        synchronized(this) { saveState() }
        scan()
    }

    // MARK: Audio / subtitle choice (same rules as every other Minicine)

    fun trackChoice(item: Item) = synchronized(this) { 
        TrackPicker.choose(item, state.rulesByPattern[item.trackSignature] ?: remotePattern[item.trackSignature],
            item.showKey?.let { state.rulesByShow[it] ?: remoteShow[it] })
    }

    fun setTrackRule(item: Item, audio: Track?, sub: Track?, subOff: Boolean) = synchronized(this) {
        val rule = TrackRule(audio?.let(::TrackRef), if (subOff) null else sub?.let(::TrackRef), subOff)
        state.rulesByPattern[item.trackSignature] = rule
        item.showKey?.let { state.rulesByShow[it] = rule }
        saveState()
    }

    // MARK: Pictures

    fun poster(meta: Meta?) = meta?.poster?.let { File(artDir, it) }?.takeIf { it.exists() }
    fun logo(meta: Meta?) = meta?.logo?.let { File(artDir, it) }?.takeIf { it.exists() }
    fun wideArt(item: Item, meta: Meta?) = meta?.backdrop?.let { File(artDir, it) }?.takeIf { it.exists() } ?: thumbFile(item.file).takeIf { it.exists() }
    fun episodeArt(item: Item, meta: Meta?) = meta?.episode(item.season, item.episode)?.still?.let { File(artDir, Engine.stillName(it)) }?.takeIf { it.exists() }
        ?: thumbFile(item.file).takeIf { it.exists() } ?: wideArt(item, meta)

    // MARK: Persistence

    private fun saveCache() = synchronized(this) { runCatching { cacheFile.writeText(json.encodeToString(Cache.serializer(), cache)) } }
    private fun saveState() { lastSave = System.currentTimeMillis(); runCatching { stateFile.writeText(json.encodeToString(State.serializer(), state)) } }

    // MARK: Moving videos between devices

    override fun meta(item: Item): Meta? = synchronized(this) { cache.meta[item.metaKey] }
    override fun thumbFile(video: File) = File(thumbsDir, "${idFor(video)}-w1920.jpg")

    override fun record(item: Item): Record = synchronized(this) {
        val parent = item.file.parentFile
        val inRoot = parent == null || parent.canonicalFile == root.canonicalFile
        Record(item.id, if (inRoot) null else parent!!.name, item.file.name, item.size, item.file.lastModified() / 1000.0, item.probe,
            state.resume[item.id] ?: 0.0, state.watched[item.id] != null, state.played[item.id], item.metaKey, item.trackSignature, item.showKey,
            state.rulesByPattern[item.trackSignature], item.showKey?.let { state.rulesByShow[it] }, Engine.auxKeys(item, cache.meta[item.metaKey], this))
    }

    override fun ingest(r: Record, meta: Meta?, file: File, fresh: Boolean): Unit = synchronized(this) {
        cache.probes[key(file)] = r.probe
        if (meta != null && (cache.meta[r.metaKey]?.version ?: 0) < (meta.version ?: 0)) cache.meta[r.metaKey] = meta
        val id = idFor(file)
        // An existing copy only takes the other device's place in the film if that one was watched more recently.
        if (fresh || (r.played ?: 0.0) > (state.played[id] ?: 0.0)) {
            r.played?.let { state.played[id] = it }
            if (r.watched) state.watched[id] = state.watched[id] ?: System.currentTimeMillis().toDouble() else state.watched.remove(id)
            if (r.resume > 1) state.resume[id] = r.resume else state.resume.remove(id)
        }
        r.patternRule?.let { if (r.signature !in state.rulesByPattern) state.rulesByPattern[r.signature] = it }
        r.showRule?.let { rule -> r.showKey?.let { k -> if (k !in state.rulesByShow) state.rulesByShow[k] = rule } }
        saveCache(); saveState()
    }

    override fun removeMoved(items: List<Item>) = delete(items)
    override fun note(s: String) { toast.value = s }

    companion object {
        val videoExt = setOf("mkv", "mp4", "m4v", "mov", "avi", "webm", "ts", "m2ts", "wmv", "flv")
        const val MIN_SECONDS = 30.0
        const val META_VERSION = 8

        /** Specials (season 0) come after the seasons, so a show starts at S1 E1. */
        fun seasonOrder(s: Int?) = if (s == 0) 1000 else s ?: 1

        /** For a show's lookup: the highest episode number you have in each season. */
        fun have(items: List<Item>, key: String?): Map<Int, Int> {
            if (key == null) return emptyMap()
            val out = mutableMapOf<Int, Int>()
            for (it in items) if (it.showKey == key) out[it.season ?: 1] = maxOf(out[it.season ?: 1] ?: 0, it.episode ?: 0)
            return out
        }

        fun walk(root: File): List<File> = root.walkTopDown().maxDepth(7)
            .onEnter { !it.name.startsWith(".") || it == root }
            .filter { it.isFile && !it.name.startsWith(".") && it.extension.lowercase() in videoExt && !Parser.sample.containsMatchIn(it.name) }
            .sortedBy { it.path }.toList()

        /** Tiles from files: a film or clip each, and one per show with its episodes in order. */
        fun group(items: List<Item>, meta: (Item) -> Meta?): List<Title> {
            val shows = linkedMapOf<String, MutableList<Item>>()
            val out = mutableListOf<Title>()
            for (it in items) {
                val key = it.showKey
                if (key != null) shows.getOrPut(key) { mutableListOf() } += it
                else out += Title(it.id, if (it.kind == Kind.MOVIE) TitleType.MOVIE else TitleType.VIDEO, it.title, emptyList(), it, meta(it), it.added, it.lastPlayed)
            }
            for ((key, list) in shows) {
                val eps = list.sortedWith(compareBy({ seasonOrder(it.season) }, { it.episode ?: 0 }))
                out += Title("show:$key", TitleType.SHOW, list[0].title, eps, nextEpisode(eps), meta(list[0]), eps.maxOf { it.added }, eps.mapNotNull { it.lastPlayed }.maxOrNull())
            }
            return out
        }

        fun nextEpisode(eps: List<Item>): Item {
            // Follow the episode played last: resume it if it's unfinished, else the next unwatched one after it. (Taking the
            // latest *unfinished* episode instead let an old one started by mistake win over the ones finished since.)
            eps.filter { it.lastPlayed != null }.maxByOrNull { it.lastPlayed!! }?.let { last ->
                if (last.inProgress) return last
                eps.drop(eps.indexOf(last) + 1).firstOrNull { !it.watched }?.let { return it }
            }
            val i = eps.indexOfLast { it.watched || it.lastPlayed != null }
            if (i >= 0) return eps.drop(i + 1).firstOrNull { !it.watched } ?: eps[i]
            return eps.firstOrNull { !it.watched } ?: eps[0]
        }
    }
}

/** Artwork and descriptions from Cinemeta (free, no key): only the title is sent. Mirrors LibraryCore.swift. */
object Cinemeta {
    private fun get(url: String): ByteArray {
        val c = URL(url).openConnection() as HttpURLConnection
        c.connectTimeout = 10_000; c.readTimeout = 20_000
        try {
            if (c.responseCode != 200) throw java.io.IOException("HTTP ${c.responseCode}")
            return c.inputStream.use { it.readBytes() }
        } finally { c.disconnect() }
    }

    private fun obj(url: String) = json.parseToJsonElement(String(get(url))).jsonObject
    private fun JsonObject.str(k: String) = (this[k] as? JsonPrimitive)?.contentOrNull
    private fun JsonObject.strings(k: String) = (this[k] as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull?.let(::htmlText) }
    private fun JsonObject.objects(k: String) = (this[k] as? JsonArray)?.mapNotNull { it as? JsonObject }
    private fun JsonObject.int(k: String) = (this[k] as? JsonPrimitive)?.let { it.intOrNull ?: it.contentOrNull?.toIntOrNull() }

    /** `have`: for a show, the highest episode number you have in each season. A search result whose episode list stops
     *  short of them (the OVA when you have the series, say) gives way to the next likely one. */
    fun lookup(title: String, year: Int?, series: Boolean, name: String, artDir: File, platform: Platform, have: Map<Int, Int> = emptyMap()): Meta? {
        val type = if (series) "series" else "movie"
        val q = URLEncoder.encode(title, "UTF-8").replace("+", "%20")
        val results = obj("https://v3-cinemeta.strem.io/catalog/$type/top/search=$q.json").objects("metas") ?: emptyList()
        val ranked = rankMatches(results.map { (it.str("name") ?: "") to it.str("releaseInfo")?.take(4)?.toIntOrNull() }, title, year, series)
        val needed = have.filterKeys { it > 0 }
        var foundId: String? = null
        var found: JsonObject? = null
        for ((n, i) in ranked.take(if (series && needed.isNotEmpty()) 3 else 1).withIndex()) {
            val cid = results[i].str("imdb_id") ?: results[i].str("id") ?: continue
            val dd = obj("https://v3-cinemeta.strem.io/meta/$type/$cid.json")["meta"] as? JsonObject ?: results[i]
            if (n == 0 || foundId == null) { foundId = cid; found = dd }
            if (needed.isEmpty() || covers(dd, needed)) { foundId = cid; found = dd; break }
        }
        val imdb = foundId ?: return null
        val d = found ?: return null
        fun text(k: String) = d.str(k)?.let(::htmlText)?.trim()?.ifEmpty { null }
        fun image(kind: String, file: String): String? {
            val dest = File(artDir, file)
            if (dest.exists()) return file
            val bytes = runCatching { get("https://images.metahub.space/$kind/$imdb/img") }.getOrNull() ?: return null
            if (!platform.isImage(bytes)) return null
            dest.writeBytes(bytes)
            return file
        }
        val episodes = if (series) d.objects("videos")?.mapNotNull { v ->
            val s = v.int("season") ?: return@mapNotNull null
            val e = v.int("episode") ?: v.int("number") ?: return@mapNotNull null
            if (s < 0) return@mapNotNull null
            EpisodeMeta(s, e, htmlText(v.str("name") ?: v.str("title") ?: "").trim(),
                (v.str("overview") ?: v.str("description"))?.let(::htmlText)?.trim()?.ifEmpty { null }, v.str("thumbnail"),
                v.str("firstAired") ?: v.str("released"), (v["rating"] as? JsonPrimitive)?.let { it.doubleOrNull ?: it.contentOrNull?.toDoubleOrNull() })
        } else null
        val trailers = (d.objects("trailers")?.mapNotNull { it.str("source") } ?: d.objects("trailerStreams")?.mapNotNull { it.str("ytId") })?.ifEmpty { null }
        val meta = Meta(
            imdbID = imdb, tmdbTitle = d.str("name")?.let(::htmlText), year = (d.str("releaseInfo") ?: d.str("year"))?.take(4)?.toIntOrNull(),
            overview = d.str("description")?.let(::htmlText), rating = d.str("imdbRating")?.toDoubleOrNull(),
            genres = d.strings("genres") ?: d.strings("genre"), cast = d.strings("cast"), director = d.strings("director"),
            writer = d.strings("writer")?.filter { it.isNotEmpty() }?.ifEmpty { null }, country = text("country"), awards = text("awards"),
            status = text("status"), runtime = text("runtime"), released = text("released"), episodes = episodes, trailers = trailers,
            version = Library.META_VERSION,
            backdrop = image("background/large", "$name-b.jpg"), poster = image("poster/medium", "$name-p.jpg"), logo = image("logo/medium", "$name-l.png"),
        )
        // The stills for a show's episodes, so its page works with no internet.
        return meta
    }

    /** Downloads episode stills that aren't on disk yet. */
    fun fetchStills(urls: List<String>, artDir: File, platform: Platform) {
        for (u in urls) {
            val f = File(artDir, Engine.stillName(u))
            if (f.exists()) continue
            runCatching { get(u) }.getOrNull()?.takeIf { platform.isImage(it) }?.let { f.writeBytes(it) }
        }
    }

    /** Which search result (if any) is really this title. Mirrors Library.chooseMatch in LibraryCore.swift. */
    fun chooseMatch(results: List<Pair<String, Int?>>, title: String, year: Int?, series: Boolean): Int? =
        rankMatches(results, title, year, series).firstOrNull()

    /** Words that make a search result a different release of the same story: "Kiss x Sis OVA", "… The Movie". */
    private val otherRelease = setOf("ova", "ovas", "oav", "oad", "ona", "movie", "film", "special", "specials", "recap", "gekijouban")

    /** The search results that could be this title, likeliest first. Mirrors rankMatches in LibraryCore.swift. */
    fun rankMatches(results: List<Pair<String, Int?>>, title: String, year: Int?, series: Boolean): List<Int> {
        fun words(s: String) = Item.normalize(s).split(" ").filter { it.isNotEmpty() }.toSet()
        val want = words(title)
        val wantName = Item.normalize(title)
        fun similarity(i: Int): Double { val got = words(results[i].first); return want.intersect(got).size.toDouble() / maxOf(1, want.union(got).size) }
        var idx = results.indices.toList()
        if (year != null) idx = idx.filter { i -> results[i].second?.let { Math.abs(it - year) <= 1 } ?: false }
        else if (!series) idx = idx.filter { similarity(it) > 0.6 }
        fun score(i: Int): Double {
            val got = words(results[i].first)
            val mismatch = ((got - want) + (want - got)).intersect(otherRelease).size
            return (if (Item.normalize(results[i].first) == wantName) 2.0 else 0.0) - mismatch - 0.01 * i
        }
        return idx.sortedByDescending { score(it) }
    }

    /** Whether a show's Cinemeta entry has the episodes you have (season → highest episode number). */
    private fun covers(detail: JsonObject, have: Map<Int, Int>): Boolean {
        val top = mutableMapOf<Int, Int>()
        for (v in detail.objects("videos") ?: emptyList()) {
            val s = v.int("season") ?: continue
            val e = v.int("episode") ?: v.int("number") ?: continue
            top[s] = maxOf(top[s] ?: 0, e)
        }
        return have.all { (s, e) -> (top[s] ?: 0) >= e }
    }

    private val entity = Regex("&#(x?)([0-9a-fA-F]+);")

    /** Cinemeta text sometimes arrives HTML-escaped ("O&apos;Dea"). */
    fun htmlText(s: String): String {
        if (!s.contains('&')) return s
        var out = s
        for ((k, v) in listOf("&apos;" to "'", "&#39;" to "'", "&quot;" to "\"", "&lt;" to "<", "&gt;" to ">", "&nbsp;" to " ")) out = out.replace(k, v)
        out = entity.replace(out) { m -> m.groupValues[2].toIntOrNull(if (m.groupValues[1].isEmpty()) 10 else 16)?.let { String(Character.toChars(it)) } ?: m.value }
        return out.replace("&amp;", "&")
    }
}
