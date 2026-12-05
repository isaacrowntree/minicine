package com.isaacrowntree.minicine

import android.app.Application
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import minicine.Devices
import minicine.Discovery
import minicine.Endpoint
import minicine.Library
import minicine.Remote
import minicine.Wire
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

/** Where the app is: which tab, which title's page, whether search is up (so tests and links can steer it). */
class Nav {
    var tab by androidx.compose.runtime.mutableIntStateOf(0)
    var detail by androidx.compose.runtime.mutableStateOf<String?>(null)
    var searching by androidx.compose.runtime.mutableStateOf(false)
    /** Which card opened the title's page (a title sits on several shelves): its picture is the one that grows into the page. */
    var origin by androidx.compose.runtime.mutableStateOf("")
}

class MinicineApp : Application() {
    lateinit var library: Library
    lateinit var devices: Devices
    lateinit var remote: Remote
    lateinit var player: Player
    var driver: Driver? = null
    val nav = Nav()
    /** Slow work (reading the folder, deleting, talking to another device) never runs on the main thread. */
    val io = Executors.newCachedThreadPool()

    override fun onCreate() {
        super.onCreate()
        // The app's own folder: no storage permission needed, and reachable over USB (Android/data/…/files).
        var root = getExternalFilesDir(null) ?: File(filesDir, "videos")
        var data = File(filesDir, "minicine")
        // Tests (debug builds): a scratch library the test suite fills over adb, so the real one is never touched.
        val scratch = externalCacheDir?.let { File(it, "driver") }
        val port = if (BuildConfig.DEBUG) scratch?.let { File(it, "port") }?.takeIf { it.exists() }?.readText()?.trim()?.toIntOrNull() else null
        if (port != null && scratch != null) { root = File(scratch, "videos"); data = File(scratch, "data"); root.mkdirs() }
        library = Library(root, data, AndroidPlatform(this))
        val name = Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME) ?: Build.MODEL ?: "Android phone"
        // Under test the suite announces the phone itself (the emulator's own announcement leads nowhere).
        val discovery = if (port != null) object : Discovery { override fun start(id: String, port: Int, found: (Map<String, Endpoint>) -> Unit) {}; override fun stop() {} } else NsdDiscovery(this)
        devices = Devices(data, library, discovery, name)
        remote = Remote(library, devices, data)
        player = Player(this, library, remote)
        if (port != null) driver = Driver(this, port).also { it.start() }
        io.execute { devices.apply(); library.scan() }
    }
}

/** Finds other Minicines on the Wi-Fi network (or this phone's hotspot) with Android's own Bonjour. */
class NsdDiscovery(private val context: Context) : Discovery {
    private val nsd = context.getSystemService(NsdManager::class.java)
    private val main = Handler(Looper.getMainLooper())
    private val found = ConcurrentHashMap<String, Endpoint>()
    private var registration: NsdManager.RegistrationListener? = null
    private var browsing: NsdManager.DiscoveryListener? = null
    private var lock: WifiManager.MulticastLock? = null
    private var report: (Map<String, Endpoint>) -> Unit = {}

    override fun start(id: String, port: Int, found: (Map<String, Endpoint>) -> Unit) {
        report = found
        lock = context.applicationContext.getSystemService(WifiManager::class.java)?.createMulticastLock("minicine")?.apply { setReferenceCounted(false); acquire() }
        val info = NsdServiceInfo().apply { serviceName = id; serviceType = Wire.SERVICE; setPort(port) }
        registration = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(i: NsdServiceInfo) {}
            override fun onRegistrationFailed(i: NsdServiceInfo, code: Int) {}
            override fun onServiceUnregistered(i: NsdServiceInfo) {}
            override fun onUnregistrationFailed(i: NsdServiceInfo, code: Int) {}
        }.also { runCatching { nsd.registerService(info, NsdManager.PROTOCOL_DNS_SD, it) } }
        browsing = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(type: String) {}
            override fun onDiscoveryStopped(type: String) {}
            override fun onStartDiscoveryFailed(type: String, code: Int) {}
            override fun onStopDiscoveryFailed(type: String, code: Int) {}
            override fun onServiceFound(s: NsdServiceInfo) { if (s.serviceName != id) resolve(s, 0) }
            override fun onServiceLost(s: NsdServiceInfo) { this@NsdDiscovery.found.remove(s.serviceName); report(this@NsdDiscovery.found.toMap()) }
        }.also { runCatching { nsd.discoverServices(Wire.SERVICE, NsdManager.PROTOCOL_DNS_SD, it) } }
    }

    /** Android resolves one service at a time: a busy resolver means try again shortly. */
    @Suppress("DEPRECATION")
    private fun resolve(s: NsdServiceInfo, attempt: Int) {
        runCatching {
            nsd.resolveService(s, object : NsdManager.ResolveListener {
                override fun onResolveFailed(i: NsdServiceInfo, code: Int) {
                    if (attempt < 5 && browsing != null) main.postDelayed({ resolve(s, attempt + 1) }, 400L * (attempt + 1))
                }
                override fun onServiceResolved(i: NsdServiceInfo) {
                    val host = i.host?.hostAddress ?: return
                    found[i.serviceName] = Endpoint(host, i.port)
                    report(found.toMap())
                }
            })
        }
    }

    override fun stop() {
        registration?.let { runCatching { nsd.unregisterService(it) } }
        browsing?.let { runCatching { nsd.stopServiceDiscovery(it) } }
        registration = null; browsing = null
        lock?.let { runCatching { it.release() } }
        lock = null
        found.clear()
    }
}
