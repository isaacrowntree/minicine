package minicine

import java.io.File

/**
 * Checks this code against the Mac app (tests/integration/android_interop.py runs it): pairs with a Mac Minicine at
 * 127.0.0.1:<port> using <code>, then obeys one command per line on stdin and answers each with one line.
 */
fun main(args: Array<String>) {
    val (port, code, dir) = args
    val root = File(dir, "videos")
    val noPhone = object : Platform {
        override fun probe(file: File): Probe? = null
        override fun thumbnail(file: File, atSeconds: Double, out: File) = false
    }
    val lib = Library(root, File(dir, "data"), noPhone, online = false)
    // The Mac finds this "phone" the way it finds a real one: a Bonjour service named after the device id.
    val bonjour = object : Discovery {
        var p: Process? = null
        override fun start(id: String, port: Int, found: (Map<String, Endpoint>) -> Unit) {
            p = ProcessBuilder("dns-sd", "-R", id, Wire.SERVICE, "local", port.toString()).redirectErrorStream(true).redirectOutput(ProcessBuilder.Redirect.DISCARD).start()
        }
        override fun stop() { p?.destroy(); p = null }
    }
    val devices = Devices(File(dir, "data"), lib, bonjour, "Test Android")
    Runtime.getRuntime().addShutdownHook(Thread { devices.stop() })
    lib.scan()
    val peer = devices.join(code, Endpoint("127.0.0.1", port.toInt()))
    println("paired ${devices.id} ${peer.id} ${peer.name}")
    fun waitJob(): String {
        while (true) {
            val j = devices.state.value.jobs.lastOrNull()
            if (j == null || j.state == JobState.RUNNING) { Thread.sleep(100); continue }
            devices.dismiss(j)
            return "${j.state} ${j.summary}"
        }
    }
    while (true) {
        val line = readlnOrNull() ?: break
        val parts = line.split("\t")
        val reply = try {
            when (parts[0]) {
                "list" -> devices.library(peer).joinToString("|") { "${it.type}:${it.title}:${it.size}:${it.ids.joinToString(",")}" } + " free=${devices.state.value.free[peer.id]}"
                "fetch" -> { devices.fetch(parts[1].split(","), "test", peer, parts[2] == "move"); waitJob() }
                "send" -> { devices.send(lib.items.filter { it.file.name == parts[1] }, "test", peer, parts[2] == "move"); waitJob() }
                "items" -> lib.items.joinToString("|") { "${it.file.name}:${it.size}:${it.resume}:${it.watched}:${it.title}:${lib.trackChoice(it).resolved(it).let { r -> "${r.first?.n}/${r.second?.n}" }}" }
                "quit" -> break
                else -> "?"
            }
        } catch (e: Exception) { "error ${e.message}" }
        println(reply)
    }
    devices.stop()
    System.exit(0)
}
