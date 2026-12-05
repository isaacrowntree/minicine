package com.isaacrowntree.minicine

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import android.os.Handler
import android.os.Looper
import android.view.Surface
import dev.jdtech.mpv.MPVLib
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import minicine.Item
import minicine.Kind
import minicine.Library
import minicine.Remote
import minicine.Platform
import minicine.Probe
import minicine.Track
import minicine.TrackChoice
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

// Playback is mpv itself (libmpv), the same player as every other Minicine: MKV, HEVC, 10-bit, HDR and styled
// subtitles play, and audio/subtitle tracks have the same numbers as on the Mac.

private abstract class Events : MPVLib.EventObserver {
    override fun eventProperty(property: String) {}
    override fun eventProperty(property: String, value: Long) {}
    override fun eventProperty(property: String, value: Double) {}
    override fun eventProperty(property: String, value: Boolean) {}
    override fun eventProperty(property: String, value: String) {}
    override fun event(eventId: Int) {}
    override fun eventEndFile(reason: Int, error: Int) {}
}

class AndroidPlatform(private val context: Context) : Platform {
    /** Reads a video's length, picture and tracks with a windowless mpv (for files copied in by hand). */
    @Synchronized override fun probe(file: File): Probe? {
        val mpv = runCatching { MPVLib.create(context) }.getOrNull() ?: return null
        try {
            for ((k, v) in listOf("vo" to "null", "ao" to "null", "pause" to "yes", "aid" to "no", "sid" to "no", "hwdec" to "no", "config" to "no", "audio-display" to "no"))
                mpv.setOptionString(k, v)
            mpv.init()
            val done = CountDownLatch(1)
            var loaded = false
            mpv.addObserver(object : Events() {
                override fun event(eventId: Int) {
                    if (eventId == MPVLib.MpvEvent.MPV_EVENT_FILE_LOADED) { loaded = true; done.countDown() }
                    if (eventId == MPVLib.MpvEvent.MPV_EVENT_END_FILE || eventId == MPVLib.MpvEvent.MPV_EVENT_SHUTDOWN) done.countDown()
                }
            })
            mpv.command(arrayOf("loadfile", file.path))
            done.await(12, TimeUnit.SECONDS)
            if (!loaded) return null
            // Bit depth and HDR are known once the first frame is decoded: wait briefly for it.
            var pix: String? = null
            for (i in 0 until 15) { pix = mpv.getPropertyString("video-params/pixelformat"); if (pix != null) break; Thread.sleep(100) }
            val list = Json.parseToJsonElement(mpv.getPropertyString("track-list") ?: return null).jsonArray.map { it as JsonObject }
            fun JsonObject.s(k: String) = this[k]?.jsonPrimitive?.contentOrNull ?: ""
            fun JsonObject.i(k: String) = this[k]?.jsonPrimitive?.intOrNull ?: 0
            fun JsonObject.b(k: String) = this[k]?.jsonPrimitive?.booleanOrNull ?: false
            val v = list.firstOrNull { it.s("type") == "video" && !it.b("albumart") && !it.b("image") } ?: return null
            val tracks = listOf("audio", "sub").flatMap { type ->
                list.filter { it.s("type") == type }.mapIndexed { n, t ->
                    Track(type, t["id"]?.jsonPrimitive?.intOrNull ?: (n + 1), t.s("lang"), t.s("title").trim(), t.s("codec"), t.i("demux-channel-count"), t.b("default"), t.b("forced"))
                }
            }
            val audio = tracks.filter { it.type == "audio" }
            val gamma = mpv.getPropertyString("video-params/gamma") ?: ""
            return Probe(mpv.getPropertyDouble("duration") ?: 0.0, v.i("demux-w"), v.i("demux-h"), v.s("codec"),
                if (pix?.contains("12") == true) 12 else if (pix?.contains("10") == true) 10 else 8,
                if (v["dolby-vision-profile"] != null) "DV" else if (gamma == "pq") "HDR10" else if (gamma == "hlg") "HLG" else "",
                audio.maxOfOrNull { it.channels } ?: 0, audio.map { it.lang }.filter { it.isNotEmpty() }.distinct(), tracks.size - audio.size, tracks)
        } catch (e: Exception) {
            return null
        } finally {
            runCatching { mpv.destroy() }
        }
    }

    override fun thumbnail(file: File, atSeconds: Double, out: File): Boolean = runCatching {
        val r = MediaMetadataRetriever()
        try {
            r.setDataSource(file.path)
            val frame = r.getFrameAtTime((atSeconds * 1_000_000).toLong(), MediaMetadataRetriever.OPTION_CLOSEST_SYNC) ?: return false
            val w = minOf(1280, frame.width)
            val scaled = Bitmap.createScaledBitmap(frame, w, maxOf(1, frame.height * w / frame.width), true)
            out.outputStream().use { scaled.compress(Bitmap.CompressFormat.JPEG, 85, it) }
        } finally { r.release() }
    }.getOrDefault(false)

    override fun isImage(data: ByteArray): Boolean {
        val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(data, 0, data.size, o)
        return data.size > 1000 && o.outWidth > 0
    }
}

data class PlayerState(
    val item: Item? = null, val position: Double = 0.0, val duration: Double = 0.0, val paused: Boolean = false,
    val loading: Boolean = false, val failed: Boolean = false, val aid: Int? = null, val sid: Int? = null, val upNext: Item? = null,
)

/** What's playing. One mpv for the life of a viewing; closed when the player screen closes. */
class Player(private val context: Context, private val lib: Library, private val remote: Remote) {
    val state = MutableStateFlow(PlayerState())
    private val main = Handler(Looper.getMainLooper())
    private var mpv: MPVLib? = null
    private var surface: Surface? = null
    private var finishedId: String? = null
    private var lastSaved = 0.0

    fun play(it: Item, fromStart: Boolean = false) {
        lib.markPlayed(it)
        val m = mpv ?: start() ?: run { lib.note("Couldn’t start the player"); return }
        if (state.value.item != null) save(true)
        val at = if (fromStart || it.progress >= 0.92) 0.0 else it.resume
        finishedId = null
        lastSaved = at
        state.value = PlayerState(item = it, position = at, duration = it.probe.duration, loading = true)
        m.setPropertyString("start", if (at > 1) "%.2f".format(at) else "none")
        m.setPropertyBoolean("pause", false)
        // A video on the computer plays from an address on this phone that reads it from there.
        val source = if (it.away == null) it.file.path else remote.address(it) ?: run { state.update { s -> s.copy(loading = false, failed = true) }; return }
        remote.playing = it.away != null
        m.command(arrayOf("loadfile", source, "replace"))
    }

    private fun start(): MPVLib? {
        val m = runCatching { MPVLib.create(context) }.getOrNull() ?: return null
        for ((k, v) in listOf("vo" to "gpu", "gpu-context" to "android", "opengl-es" to "yes", "hwdec" to "mediacodec,mediacodec-copy",
            "ao" to "audiotrack,opensles", "keep-open" to "yes", "config" to "no", "force-window" to "no", "audio-display" to "no",
            "sub-scale-with-window" to "yes", "subs-fallback" to "yes",
            // For a video played from a computer: a modest read-ahead (a phone's memory), and pick the stream back
            // up if the connection blips.
            "demuxer-max-bytes" to "64MiB", "demuxer-max-back-bytes" to "24MiB",
            "stream-lavf-o" to "reconnect=1,reconnect_streamed=1,reconnect_delay_max=4")) m.setOptionString(k, v)
        m.init()
        m.addObserver(object : Events() {
            override fun eventProperty(property: String, value: Double) { main.post { number(property, value) } }
            override fun eventProperty(property: String, value: Boolean) { main.post { flag(property, value) } }
            override fun eventProperty(property: String, value: String) { main.post { text(property, value) } }
            override fun eventProperty(property: String) { main.post { text(property, "no") } }
            override fun event(eventId: Int) { if (eventId == MPVLib.MpvEvent.MPV_EVENT_FILE_LOADED) main.post { loaded() } }
            override fun eventEndFile(reason: Int, error: Int) { main.post { ended(reason) } }
        })
        m.observeProperty("time-pos", MPVLib.MpvFormat.MPV_FORMAT_DOUBLE)
        m.observeProperty("duration", MPVLib.MpvFormat.MPV_FORMAT_DOUBLE)
        m.observeProperty("pause", MPVLib.MpvFormat.MPV_FORMAT_FLAG)
        m.observeProperty("eof-reached", MPVLib.MpvFormat.MPV_FORMAT_FLAG)
        m.observeProperty("aid", MPVLib.MpvFormat.MPV_FORMAT_STRING)
        m.observeProperty("sid", MPVLib.MpvFormat.MPV_FORMAT_STRING)
        mpv = m
        surface?.let { attach(it) }
        return m
    }

    fun attach(s: Surface) {
        surface = s
        val m = mpv ?: return
        m.attachSurface(s)
        m.setOptionString("force-window", "yes")
        m.setPropertyString("vo", "gpu")
    }

    /** mpv can't ask Android how big the surface is: without this the picture and subtitles are stretched. */
    fun resized(w: Int, h: Int) { mpv?.setPropertyString("android-surface-size", "${w}x$h") }

    fun detach() {
        surface = null
        val m = mpv ?: return
        m.setPropertyString("vo", "null")
        m.setOptionString("force-window", "no")
        m.detachSurface()
    }

    fun togglePause() { mpv?.setPropertyBoolean("pause", !state.value.paused) }
    fun pause() { mpv?.setPropertyBoolean("pause", true); save(true) }

    fun seek(to: Double) {
        val t = to.coerceIn(0.0, state.value.duration)
        state.update { it.copy(position = t) }
        mpv?.command(arrayOf("seek", "%.2f".format(t), "absolute"))
    }

    fun seekBy(s: Double) = seek(state.value.position + s)

    /** The viewer's own pick: plays it now and remembers it for every file with the same track layout. */
    fun choose(audio: Track?, sub: Track?, subOff: Boolean) {
        val it = state.value.item ?: return
        lib.setTrackRule(it, audio, sub, subOff)
        apply(lib.trackChoice(it), it)
    }

    private fun apply(c: TrackChoice, item: Item) {
        val (a, s) = c.resolved(item)
        mpv?.setPropertyString("aid", a?.n?.toString() ?: "auto")
        mpv?.setPropertyString("sid", s?.n?.toString() ?: "no")
    }

    private fun loaded() {
        state.update { it.copy(loading = false) }
        mpv?.setPropertyString("start", "none")
        state.value.item?.let { apply(lib.trackChoice(it), it) }
    }

    private fun ended(reason: Int) {
        if (reason == MPVLib.MpvEndFileReason.MPV_END_FILE_REASON_EOF) finished()
        else if (reason == MPVLib.MpvEndFileReason.MPV_END_FILE_REASON_ERROR && state.value.loading) state.update { it.copy(loading = false, failed = true) }
    }

    private fun number(name: String, v: Double) {
        val s = state.value
        val item = s.item ?: return
        if (name == "duration" && v > 0) state.update { it.copy(duration = v) }
        if (name != "time-pos" || s.loading) return
        val next = if (item.kind == Kind.EPISODE && s.duration > 0 && s.duration - v < 20) lib.episodeAfter(item) else null
        state.update { it.copy(position = v, upNext = next) }
        if (Math.abs(v - lastSaved) >= 5) save(false)
        if (s.duration > 0 && v / s.duration >= 0.92 && lib.item(item.id)?.watched == false) lib.setWatched(listOf(item), true)
    }

    private fun flag(name: String, v: Boolean) {
        if (name == "pause") state.update { it.copy(paused = v) }
        if (name == "eof-reached" && v) finished()
    }

    private fun text(name: String, v: String) {
        if (name == "aid") state.update { it.copy(aid = v.toIntOrNull()) }
        if (name == "sid") state.update { it.copy(sid = v.toIntOrNull()) }
    }

    private fun save(final: Boolean) {
        val s = state.value
        val item = s.item ?: return
        if (s.loading) return
        lastSaved = s.position
        lib.setResume(item.id, if (s.duration > 0 && s.position / s.duration >= 0.92) 0.0 else s.position, final)
    }

    private fun finished() {
        val cur = state.value.item ?: return
        if (finishedId == cur.id) return
        finishedId = cur.id
        lib.setWatched(listOf(cur), true)
        lib.setResume(cur.id, 0.0, true)
        val next = if (cur.kind == Kind.EPISODE) lib.episodeAfter(cur) else null
        if (next != null) play(lib.item(next.id) ?: next) else close(saving = false)
    }

    fun close(saving: Boolean = true) {
        remote.playing = false
        if (saving) save(true)
        val m = mpv
        mpv = null
        state.value = PlayerState()
        if (m != null) Thread { runCatching { m.destroy() } }.start()
    }
}
