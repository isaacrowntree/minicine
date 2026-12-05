package com.isaacrowntree.minicine

import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.updateTransition
import kotlinx.coroutines.launch
import androidx.activity.compose.PredictiveBackHandler
import android.content.pm.ActivityInfo
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Bundle
import android.util.LruCache
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.animation.*
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import minicine.*
import java.io.File

val Bg = Color(0xFF0B0B0D)
val Panel = Color(0xFF16161A)
val Accent = Color(0xFFE8B44C)
val Dim = Color(0xFF9A9AA3)

class MainActivity : ComponentActivity() {
    private val app get() = application as MinicineApp

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            MaterialTheme(colorScheme = darkColorScheme(primary = Accent, onPrimary = Color.Black, background = Bg, surface = Bg,
                surfaceVariant = Panel, surfaceContainer = Panel, surfaceContainerHigh = Panel, secondaryContainer = Color(0xFF3A3220), onSecondaryContainer = Accent)) {
                Root(app, intent?.getStringExtra("open"))
            }
        }
        debugHooks()
    }

    /** Emulator testing (debug builds only): `--es pair <code> --es addr <host:port>` pairs, `--es play <title>` plays. */
    private fun debugHooks() {
        if (!BuildConfig.DEBUG) return
        val code = intent?.getStringExtra("pair")
        val addr = intent?.getStringExtra("addr")?.split(":")
        val play = intent?.getStringExtra("play")?.lowercase()
        val fetch = intent?.getStringExtra("fetch")?.lowercase()
        app.io.execute {
            if (code != null) runCatching { app.devices.join(code, addr?.let { Endpoint(it[0], it[1].toInt()) }) }.onFailure { app.library.note(it.message ?: "Pairing failed") }
            if (fetch != null) app.devices.state.value.peers.lastOrNull()?.let { p ->
                runCatching { app.devices.library(p).filter { fetch == "all" || it.title.lowercase().contains(fetch) }.forEach { t -> app.devices.fetch(t.ids, t.title, p, false) } }
            }
            if (play != null) {
                while (!app.library.snapshot.value.loaded) Thread.sleep(200)
                app.library.titles.firstOrNull { it.title.lowercase().contains(play) }?.let { t -> runOnUiThread { app.player.play(t.item) } }
            }
        }
    }

    override fun onResume() {
        super.onResume()
        if (app.driver != null) return      // under test: the listening port must stay put
        app.io.execute { app.devices.restart(); app.library.scan() }     // pick up files copied in, and find devices again
    }

    override fun onStop() {
        super.onStop()
        app.player.pause()
    }
}

@Composable
fun ProgressLine(value: Double, modifier: Modifier = Modifier) {
    Box(modifier.fillMaxWidth().height(3.dp).background(Color.White.copy(alpha = 0.25f))) {
        Box(Modifier.fillMaxWidth(value.toFloat().coerceIn(0f, 1f)).fillMaxHeight().background(Accent))
    }
}

// MARK: - Root

@OptIn(ExperimentalSharedTransitionApi::class)
@Composable
fun Root(app: MinicineApp, openAtStart: String?) {
    val lib = app.library
    val snap by lib.snapshot.collectAsState()
    val dev by app.devices.state.collectAsState()
    val playing by app.player.state.collectAsState()
    val toast by lib.toast.collectAsState()
    val nav = app.nav
    var tab by nav::tab
    var detail by nav::detail
    var remote by remember { mutableStateOf<Peer?>(null) }
    var pairing by remember { mutableStateOf(false) }
    val context = LocalContext.current

    LaunchedEffect(toast) { if (toast != null) { delay(2600); lib.toast.value = null } }
    LaunchedEffect(snap.loaded, openAtStart) {
        if (BuildConfig.DEBUG && openAtStart != null && snap.loaded) detail = snap.titles.firstOrNull { it.title.lowercase().contains(openAtStart.lowercase()) }?.id
    }
    // The screen stays on while something is playing or transferring.
    val keepOn = dev.busy || playing.item != null
    DisposableEffect(keepOn) {
        val w = (context as? ComponentActivity)?.window
        if (keepOn) w?.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) else w?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        onDispose {}
    }

    if (playing.item != null) {
        CompositionLocalProvider(LocalContentColor provides Color.White) { PlayerScreen(app, playing, snap) }
        return
    }

    val title = detail?.let { id -> snap.titles.firstOrNull { it.id == id } }
    LaunchedEffect(title == null, snap.loaded) { if (snap.loaded && title == null) detail = null }   // moved away or deleted
    fun screenOf(pairing: Boolean, title: String?, searching: Boolean, remote: Boolean) =
        when { pairing -> "pair"; title != null -> "title:$title"; searching -> "search"; remote -> "remote"; tab == 0 -> "home"; else -> "devices" }
    val screen = screenOf(pairing, title?.id, nav.searching, remote != null)
    // A back swipe previews itself: the screen shrinks a little under the finger, with rounded corners, then either
    // goes back (a title's page flying into the card it came from) or settles where it was.
    val change = updateTransition(screen, label = "screen")
    val swipe = remember { Animatable(0f) }
    var swipeEdge by remember { mutableIntStateOf(0) }
    val scope = rememberCoroutineScope()
    PredictiveBackHandler(enabled = title != null || remote != null || pairing || nav.searching) { events ->
        try {
            events.collect { swipeEdge = it.swipeEdge; swipe.snapTo(it.progress) }
            if (pairing) pairing = false else if (title != null) detail = null else if (nav.searching) nav.searching = false else remote = null
            scope.launch { swipe.animateTo(0f, spring(dampingRatio = 0.9f, stiffness = 300f)) }
        } catch (e: kotlinx.coroutines.CancellationException) {
            scope.launch { swipe.animateTo(0f, spring(dampingRatio = 0.8f, stiffness = 400f)) }
            throw e
        }
    }
    Scaffold(
        containerColor = Bg,
        bottomBar = {
            Column {
                Column(Modifier.padding(horizontal = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    toast?.let { Text(it, Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(Panel).padding(14.dp), fontSize = 14.sp) }
                    dev.jobs.forEach { TransferBar(it) { app.devices.dismiss(it) } }
                    Spacer(Modifier.height(if (toast != null || dev.jobs.isNotEmpty()) 8.dp else 0.dp))
                }
                AnimatedVisibility(title == null && remote == null && !pairing && !nav.searching, enter = expandVertically() + fadeIn(), exit = shrinkVertically() + fadeOut()) { NavigationBar(containerColor = Panel) {
                    NavigationBarItem(tab == 0, { tab = 0 }, { Icon(Icons.Default.Home, null) }, label = { Text("Library") })
                    NavigationBarItem(tab == 1, { tab = 1 }, {
                        BadgedBox({ dev.jobs.count { it.state == JobState.RUNNING }.let { n -> if (n > 0) Badge { Text("$n") } } }) { Icon(Icons.Default.Share, null) }
                    }, label = { Text("Devices") })
                } }
            }
        },
    ) { pad ->
        Box(Modifier.padding(bottom = pad.calculateBottomPadding()).graphicsLayer {
            val p = androidx.compose.animation.core.FastOutSlowInEasing.transform(swipe.value)
            scaleX = 1 - 0.1f * p; scaleY = scaleX
            translationX = (if (swipeEdge == androidx.activity.BackEventCompat.EDGE_LEFT) 1 else -1) * 8.dp.toPx() * p
            shape = RoundedCornerShape((28 * p).dp); clip = p > 0f
        }) {
            // A title's page grows out of the card that opened it (its picture travels; the rest fades). Other screens
            // swap with a short zoom and fade: forward grows in, back settles out.
            SharedTransitionLayout {
            change.AnimatedContent(transitionSpec = {
                val page = targetState.startsWith("title:") || initialState.startsWith("title:")
                val deeper = targetState.startsWith("title:") || (targetState != "home" && targetState != "devices" && !initialState.startsWith("title:"))
                if (page) fadeIn(tween(260)).togetherWith(fadeOut(tween(260)))
                else (fadeIn(tween(260)) + scaleIn(spring(dampingRatio = 0.9f, stiffness = 300f), initialScale = if (deeper) 0.94f else 1.04f))
                    .togetherWith(fadeOut(tween(160)) + scaleOut(tween(200), targetScale = if (deeper) 1.04f else 0.96f))
            }) { which ->
                CompositionLocalProvider(LocalShared provides this@SharedTransitionLayout, LocalScreen provides this) { when {
                    which == "pair" -> PairingScreen(app, dev) { pairing = false }
                    which.startsWith("title:") -> snap.titles.firstOrNull { "title:" + it.id == which }?.let { DetailScreen(app, it, dev) { detail = null } }
                    which == "search" -> SearchScreen(app, snap, { detail = it.id }) { nav.searching = false }
                    which == "remote" -> remote?.let { p -> RemoteLibraryScreen(app, p, dev) { remote = null } }
                    which == "home" -> HomeScreen(app, snap, dev, { detail = it.id }) { tab = 1 }
                    else -> DevicesScreen(app, snap, dev, { remote = it }) { pairing = true }
                } }
            }
            }
        }
    }
    dev.request?.let { r ->
        val room = app.devices.room(r)
        AlertDialog(
            onDismissRequest = { app.devices.clearRequest() },
            title = { Text(r.heading) }, text = { Text(r.message(room)) }, containerColor = Panel,
            confirmButton = {
                if (r.fits(room)) Row {
                    TextButton({ app.devices.start(r, move = false) }) { Text("Copy") }
                    TextButton({ app.devices.start(r, move = true) }) { Text("Move") }
                }
            },
            dismissButton = { TextButton({ app.devices.clearRequest() }) { Text("Cancel", color = Dim) } },
        )
    }
}

@Composable
fun TransferBar(job: Job, dismiss: () -> Unit) {
    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(Panel).padding(start = 14.dp, top = 10.dp, bottom = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(job.title, fontWeight = FontWeight.SemiBold, fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(job.summary, color = if (job.state == JobState.FAILED) Color(0xFFE8C04C) else Dim, fontSize = 12.sp, maxLines = 3)
            if (job.state == JobState.RUNNING) LinearProgressIndicator({ job.fraction.toFloat() }, Modifier.fillMaxWidth().padding(top = 3.dp), color = Accent, trackColor = Color.White.copy(alpha = 0.15f))
        }
        IconButton(dismiss) { Icon(Icons.Default.Close, if (job.state == JobState.RUNNING) "Stop" else "Dismiss", tint = Dim) }
    }
}

@Composable
fun SendButtons(app: MinicineApp, dev: DevicesState, items: List<Item>, title: String) {
    for (p in dev.peers) {
        val near = p.id in dev.nearby
        TextButton({ app.devices.askSending(items, title, p) }, enabled = near, contentPadding = PaddingValues(0.dp)) {
            Text(if (near) "Send to ${p.name}…" else "Send to ${p.name} (not nearby)")
        }
    }
}

/** What will play: the audio and subtitles Minicine picked (or you did). */
@Composable
fun TrackSummary(app: MinicineApp, item: Item) {
    if (item.audioTracks.isEmpty() || (item.audioTracks.size < 2 && item.subTracks.isEmpty())) return
    var tick by remember { mutableIntStateOf(0) }
    val c = remember(item.id, tick) { app.library.trackChoice(item) }
    val (a, s) = c.resolved(item)
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            TrackMenu(a?.language ?: "Audio", item.audioTracks, a?.n, off = null) { t -> app.library.setTrackRule(item, t, s, s == null); tick++ }
            if (item.subTracks.isNotEmpty()) TrackMenu(s?.language?.let { "Subtitles: $it" } ?: "Subtitles off", item.subTracks, s?.n, off = s == null) { t -> app.library.setTrackRule(item, a, t, t == null); tick++ }
        }
        if (c.note.isNotEmpty()) Text(c.note, color = Dim, fontSize = 12.sp)
    }
}

@Composable
fun TrackMenu(label: String, tracks: List<Track>, current: Int?, off: Boolean?, content: (@Composable (() -> Unit) -> Unit)? = null, pick: (Track?) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        if (content != null) content { open = true }
        else Text(label, Modifier.clip(CircleShape).background(Color.White.copy(alpha = 0.1f)).clickable { open = true }.padding(horizontal = 14.dp, vertical = 8.dp), fontSize = 13.sp, fontWeight = FontWeight.Medium)
        DropdownMenu(open, { open = false }, containerColor = Panel) {
            if (off != null) DropdownMenuItem({ Text((if (off) "✓ " else "") + "Off") }, { open = false; pick(null) })
            for (t in tracks) DropdownMenuItem({ Text((if (t.n == current) "✓ " else "") + t.label) }, { open = false; pick(t) })
        }
    }
}

// MARK: - Devices

@Composable
fun DevicesScreen(app: MinicineApp, snap: Snapshot, dev: DevicesState, open: (Peer) -> Unit, pair: () -> Unit) {
    Column(Modifier.fillMaxSize().statusBarsPadding().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text("Devices", fontSize = 28.sp, fontWeight = FontWeight.Bold)
        if (dev.peers.isEmpty()) Text("Pair this phone with Minicine on your computer to copy or move films and shows between them. It’s direct, over Wi-Fi, with no internet needed: " +
            "the two just have to be on the same network. On a plane, turn on this phone’s hotspot and join it from the computer.", color = Dim)
        for (p in dev.peers) {
            var menu by remember { mutableStateOf(false) }
            Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(Panel).clickable { open(p) }.padding(start = 16.dp, top = 6.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(p.name, fontWeight = FontWeight.Medium)
                    Text(if (p.id in dev.nearby) "Nearby · tap to see its library" else "Not nearby", color = if (p.id in dev.nearby) Color(0xFF5BD778) else Dim, fontSize = 12.sp)
                }
                Box {
                    IconButton({ menu = true }) { Icon(Icons.Default.KeyboardArrowDown, "More", tint = Dim) }
                    DropdownMenu(menu, { menu = false }, containerColor = Panel) { DropdownMenuItem({ Text("Forget This Device") }, { menu = false; app.devices.forget(p) }) }
                }
            }
        }
        OutlinedButton(pair) { Icon(Icons.Default.Add, null); Spacer(Modifier.width(6.dp)); Text("Pair a Device") }
        if (dev.peers.isNotEmpty()) Text("Keep Minicine open on both while something transfers. If it’s interrupted, start it again and it carries on from where it stopped. " +
            "With no Wi-Fi network around, turn on this phone’s hotspot and join it from the computer.", color = Dim, fontSize = 13.sp)
        if (dev.peers.any { it.platform == "mac" }) {
            val on by app.remote.enabled.collectAsState()
            val showing by app.remote.showing.collectAsState()
            Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(Panel).padding(horizontal = 16.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("Show my Mac’s library", Modifier.weight(1f), fontWeight = FontWeight.Medium)
                Switch(on, { app.remote.setEnabled(it) })
            }
            Text(if (showing.isEmpty()) "When your Mac is on the same network with Minicine open, everything on it appears in your library here and plays over Wi-Fi, without copying. Keep anything for later with Keep."
                else "Showing ${showing.joinToString(" and ") { it.name }}. It plays over Wi-Fi without copying, and your Mac stays awake while you watch.", color = Dim, fontSize = 13.sp)
        }
        Spacer(Modifier.height(8.dp))
        Text("This phone", fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
        Text("${snap.items.size} videos · ${bytesText(snap.items.sumOf { it.size })}\n${bytesText(app.library.root.usableSpace)} free", color = Dim)
    }
}

/** Scan (or type) the code the computer shows; or show one for another device. */
@Composable
fun PairingScreen(app: MinicineApp, dev: DevicesState, done: () -> Unit) {
    var typed by remember { mutableStateOf("") }
    var joining by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var showing by remember { mutableStateOf(false) }
    val known = remember { dev.peers.size }
    fun join(code: String) {
        if (joining) return
        joining = true; error = null
        app.io.execute {
            val r = runCatching { app.devices.join(code) }
            joining = false
            r.onFailure { error = it.message }
        }
    }
    val scanner = rememberLauncherForActivityResult(ScanContract()) { r -> r.contents?.let { if (Wire.normalize(it) != null) { typed = Wire.pretty(Wire.normalize(it)!!); join(it) } else error = "That isn’t a Minicine pairing code." } }
    LaunchedEffect(dev.peers.size) { if (dev.peers.size > known) done() }
    DisposableEffect(Unit) { onDispose { app.devices.stopPairing() } }
    Column(Modifier.fillMaxSize().statusBarsPadding().verticalScroll(rememberScrollState()).padding(20.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            IconButton(done) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") }
            Text("Pair a Device", fontSize = 20.sp, fontWeight = FontWeight.SemiBold)
        }
        val code = dev.pairingCode
        if (showing && code != null) {
            Text("On the other device, choose Pair and scan or type this code.", color = Dim, textAlign = TextAlign.Center)
            val qr = remember(code) {
                val m = QRCodeWriter().encode("minicine-pair:$code", BarcodeFormat.QR_CODE, 0, 0)
                Bitmap.createBitmap(m.width, m.height, Bitmap.Config.RGB_565).also { b -> for (x in 0 until m.width) for (y in 0 until m.height) b.setPixel(x, y, if (m[x, y]) android.graphics.Color.BLACK else android.graphics.Color.WHITE) }
            }
            Image(qr.asImageBitmap(), "Pairing code", Modifier.size(230.dp).clip(RoundedCornerShape(12.dp)), filterQuality = FilterQuality.None)
            Text(Wire.pretty(code), fontFamily = FontFamily.Monospace, fontSize = 20.sp, fontWeight = FontWeight.SemiBold)
        } else {
            Text("On your Mac, open Minicine → Settings → Your devices → Pair a Device. Then scan the code it shows. Both need to be on the same Wi-Fi (this phone’s hotspot counts).", color = Dim, textAlign = TextAlign.Center)
            Button({ scanner.launch(ScanOptions().setDesiredBarcodeFormats(ScanOptions.QR_CODE).setBeepEnabled(false).setOrientationLocked(true).setPrompt("Point at the code Minicine shows on your computer")) },
                Modifier.fillMaxWidth().height(50.dp), enabled = !joining) { Text("Scan the Code", fontWeight = FontWeight.SemiBold) }
            OutlinedTextField(typed, { typed = it }, Modifier.fillMaxWidth(), placeholder = { Text("Or type the code") }, singleLine = true,
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters, autoCorrectEnabled = false))
            OutlinedButton({ join(typed) }, Modifier.fillMaxWidth(), enabled = !joining && Wire.normalize(typed) != null) { Text(if (joining) "Looking for it…" else "Pair") }
        }
        error?.let { Text(it, color = Color(0xFFFF6B60), textAlign = TextAlign.Center) }
        TextButton({ showing = !showing; if (showing) app.devices.startPairing() else app.devices.stopPairing() }) { Text(if (showing) "Scan a Code Instead" else "Show a Code Instead") }
    }
}

/** What's on a paired device, to copy or move here. */
@Composable
fun RemoteLibraryScreen(app: MinicineApp, peer: Peer, dev: DevicesState, back: () -> Unit) {
    var titles by remember { mutableStateOf<List<RemoteTitle>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var attempt by remember { mutableIntStateOf(0) }
    var expanded by remember { mutableStateOf(setOf<String>()) }
    LaunchedEffect(attempt) {
        error = null
        withContext(Dispatchers.IO) { runCatching { app.devices.library(peer) } }.onSuccess { titles = it }.onFailure { error = it.message }
    }
    LazyColumn(Modifier.fillMaxSize().statusBarsPadding(), contentPadding = PaddingValues(bottom = 24.dp)) {
        item {
            Row(Modifier.padding(4.dp), verticalAlignment = Alignment.CenterVertically) {
                IconButton(back) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") }
                Column {
                    Text(peer.name, fontSize = 20.sp, fontWeight = FontWeight.SemiBold)
                    Text("This phone has ${bytesText(app.library.root.usableSpace)} free", color = Dim, fontSize = 12.sp)
                }
            }
        }
        val list = titles
        if (error != null) item {
            Column(Modifier.padding(16.dp)) { Text(error!!, color = Dim); TextButton({ attempt++ }) { Text("Try Again") } }
        } else if (list == null) item { Box(Modifier.fillMaxWidth().padding(40.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator(color = Dim) } }
        else {
            if (list.isEmpty()) item { Text("Nothing in its library yet.", color = Dim, modifier = Modifier.padding(16.dp)) }
            for (t in list) {
                val eps = t.episodes?.takeIf { it.size > 1 }
                item(key = t.id) {
                    RemoteRow(t.title, listOfNotNull(eps?.let { "${it.size} episodes" } ?: t.year?.toString(), bytesText(t.size), if (t.watched) "Watched" else null).joinToString(" · "),
                        onClick = eps?.let { { expanded = if (t.id in expanded) expanded - t.id else expanded + t.id } }) { app.devices.askFetching(t.ids, t.title, t.size, peer) }
                }
                if (eps != null && t.id in expanded) items(eps, key = { t.id + it.id }) { e ->
                    RemoteRow(e.name?.let { "${e.label} · $it" } ?: e.label, listOfNotNull(bytesText(e.size), if (e.watched) "Watched" else null).joinToString(" · "), indent = true) {
                        app.devices.askFetching(listOf(e.id), "${t.title} ${e.label}", e.size, peer)
                    }
                }
            }
        }
    }
}

@Composable
fun RemoteRow(name: String, detail: String, indent: Boolean = false, onClick: (() -> Unit)? = null, get: () -> Unit) {
    Row(Modifier.fillMaxWidth().then(if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier).padding(start = if (indent) 32.dp else 16.dp, end = 12.dp, top = 8.dp, bottom = 8.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(name, maxLines = 2, overflow = TextOverflow.Ellipsis, fontSize = if (indent) 14.sp else 16.sp)
            Text(detail + if (onClick != null) " · tap for episodes" else "", color = Dim, fontSize = 12.sp)
        }
        OutlinedButton(get, contentPadding = PaddingValues(horizontal = 16.dp)) { Text("Get") }
    }
}
