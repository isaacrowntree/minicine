package com.isaacrowntree.minicine

import android.os.Handler
import android.os.Looper
import kotlinx.serialization.json.*
import minicine.Endpoint
import minicine.Item
import minicine.JobState
import java.net.InetAddress
import java.net.ServerSocket
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * The integration-test driver (debug builds, only when the suite has left a port file in the scratch folder): the
 * same one-JSON-line-per-request protocol as `Minicine --driver` on the Mac (tests/integration/PROTOCOL.md), over a
 * local TCP port that the suite reaches with `adb forward`. So tests/integration/run.py is written once for every Minicine.
 */
class Driver(private val app: MinicineApp, private val port: Int) {
    private val main = Handler(Looper.getMainLooper())
    private val toasts = mutableListOf<String>()

    fun start() {
        Thread {
            val server = ServerSocket(port, 4, InetAddress.getLoopbackAddress())
            while (true) {
                val s = server.accept()
                Thread {
                    runCatching {
                        val out = s.getOutputStream()
                        s.getInputStream().bufferedReader().forEachLine { line ->
                            val req = runCatching { Json.parseToJsonElement(line).jsonObject }.getOrNull() ?: return@forEachLine
                            val reply = runCatching { handle(req) }.getOrElse { e -> buildJsonObject { put("ok", false); put("error", e.message ?: e.toString()) } }
                            out.write((JsonObject(reply + (req["id"]?.let { mapOf("id" to it) } ?: emptyMap())).toString() + "\n").toByteArray())
                            out.flush()
                        }
                    }
                    runCatching { s.close() }
                }.start()
            }
        }.start()
        Thread { var last: String? = null; while (true) { val t = app.library.toast.value; if (t != null && t != last) synchronized(toasts) { toasts.add(t) }; last = t; Thread.sleep(100) } }.start()
    }

    private fun <T> onMain(f: () -> T): T {
        var out: Result<T>? = null
        val done = CountDownLatch(1)
        main.post { out = runCatching(f); done.countDown() }
        done.await(20, TimeUnit.SECONDS)
        return out!!.getOrThrow()
    }

    private fun ok(more: JsonObjectBuilder.() -> Unit = {}) = buildJsonObject { put("ok", true); more() }
    private fun no(why: String) = buildJsonObject { put("ok", false); put("error", why) }

    private fun handle(r: JsonObject): JsonObject {
        val lib = app.library
        val dev = app.devices
        fun str(k: String) = r[k]?.jsonPrimitive?.contentOrNull
        fun flag(k: String) = r[k]?.jsonPrimitive?.booleanOrNull ?: false
        fun where(i: Item) = i.away?.let { "minicine-remote://${it.peer}/${it.id}/${i.file.name}" } ?: i.file.path
        fun item(path: String? = str("path")) = lib.items.firstOrNull { it.file.path == path } ?: lib.snapshot.value.remote.firstOrNull { where(it) == path }
        fun json(i: Item) = buildJsonObject {
            val (a, s) = lib.trackChoice(i).resolved(i)
            put("path", where(i)); put("remote", i.away != null); put("size", i.size); put("title", i.title); put("kind", i.kind.name.lowercase()); put("resume", i.resume)
            put("watched", i.watched); put("played", i.lastPlayed != null); put("audio", a?.n); put("sub", s?.n)
        }
        fun peer() = dev.state.value.peers.firstOrNull { it.id == str("peer") }
        fun address(k: String = "addr") = str(k)?.split(":")?.let { Endpoint(it[0], it[1].toInt()) }
        return when (str("cmd")) {
            "hello" -> ok { put("platform", "android"); put("player", "mpv"); put("go2tv", JsonNull); put("root", lib.root.path) }
            "library" -> {
                val end = System.currentTimeMillis() + 120_000
                while (!lib.snapshot.value.loaded && System.currentTimeMillis() < end) Thread.sleep(100)
                ok { put("items", JsonArray(lib.items.sortedBy { it.file.path }.map(::json))) }
            }
            // What a nearby paired computer has, as this phone shows it (played from there, not copied).
            "remote" -> { app.remote.refreshAll(); ok { put("items", JsonArray(lib.snapshot.value.remote.sortedBy { where(it) }.map(::json))) } }
            "item" -> item()?.let { i -> ok { put("item", json(i)) } } ?: no("no such item")
            "set-resume" -> {
                val i = item() ?: return no("no such item")
                lib.setResume(i.id, r["seconds"]?.jsonPrimitive?.doubleOrNull ?: 0.0, true)
                ok()
            }
            "play" -> { val i = item() ?: return no("no such item"); onMain { app.player.play(i, flag("fromStart")) }; ok() }
            "player" -> app.player.state.value.let { s ->
                ok {
                    put("active", s.item != null); put("path", s.item?.let(::where)); put("position", s.position); put("duration", s.duration)
                    put("paused", s.paused); put("aid", s.aid); put("sid", s.sid)
                }
            }
            "player-pause" -> { onMain { app.player.togglePause() }; ok() }
            "player-seek" -> { onMain { app.player.seek(r["to"]?.jsonPrimitive?.doubleOrNull ?: 0.0) }; ok() }
            "player-stop", "quit" -> { onMain { app.player.close() }; ok() }
            // Which screen is up: `tab` (0 library, 1 devices), `path` (that video's title page), `search`.
            "show" -> {
                val t = item()?.let { i -> lib.titles.firstOrNull { t -> t.files.any { it.id == i.id } } }
                onMain {
                    app.nav.tab = r["tab"]?.jsonPrimitive?.intOrNull ?: 0
                    app.nav.searching = flag("search")
                    app.nav.detail = t?.id
                }
                ok()
            }
            // Where every thread of Minicine's own is (for finding what a stuck test is waiting on).
            "threads" -> ok {
                put("threads", JsonArray(Thread.getAllStackTraces().filter { (t, st) -> st.any { it.className.startsWith("minicine.") || it.className.startsWith("com.isaacrowntree") } }
                    .map { (t, st) -> JsonPrimitive(t.name + " [" + t.state + "]: " + st.take(14).joinToString(" < ") { it.className.substringAfterLast('.') + "." + it.methodName + ":" + it.lineNumber }) }))
            }
            "toasts" -> ok { put("toasts", JsonArray(synchronized(toasts) { toasts.map(::JsonPrimitive) })) }
            "devices" -> dev.state.value.let { s ->
                ok {
                    put("device", dev.id); put("code", s.pairingCode); put("port", dev.port)
                    put("peers", JsonArray(s.peers.map { p -> buildJsonObject { put("id", p.id); put("name", p.name); put("nearby", p.id in s.nearby) } }))
                    put("jobs", JsonArray(s.jobs.map { j ->
                        buildJsonObject {
                            put("title", j.title); put("incoming", j.incoming); put("move", j.move); put("done", j.done); put("total", j.total); put("line", j.summary)
                            put("state", when (j.state) { JobState.RUNNING -> "running"; JobState.FINISHED -> "finished"; JobState.FAILED -> "failed" })
                        }
                    }))
                }
            }
            "pair-start" -> ok { put("code", dev.startPairing()) }
            "pair-join" -> runCatching { dev.join(str("code") ?: "", address()) }.fold({ p -> ok { put("peer", p.id) } }, { e -> no(e.message ?: "failed") })
            // The emulator can't find the Mac by itself: the suite says where it is.
            "peer-address" -> { dev.reach(str("peer") ?: return no("no such device"), address() ?: return no("no address")); ok() }
            "device-library" -> {
                val p = peer() ?: return no("no such device")
                runCatching { dev.library(p) }.fold({ titles ->
                    ok {
                        put("free", dev.state.value.free[p.id])
                        put("titles", JsonArray(titles.map { t -> buildJsonObject { put("title", t.title); put("type", t.type); put("size", t.size); put("ids", JsonArray(t.ids.map(::JsonPrimitive))) } }))
                    }
                }, { e -> no(e.message ?: "failed") })
            }
            "send" -> {
                val p = peer() ?: return no("no such device")
                val list = r["paths"]?.jsonArray?.mapNotNull { item(it.jsonPrimitive.content) } ?: emptyList()
                if (list.isEmpty()) return no("no such item")
                dev.send(list, list[0].title, p, flag("move")); ok()
            }
            "fetch" -> {
                val p = peer() ?: return no("no such device")
                dev.fetch(r["ids"]?.jsonArray?.map { it.jsonPrimitive.content } ?: emptyList(), str("title") ?: "Videos", p, flag("move")); ok()
            }
            else -> no("unknown command")
        }
    }
}
