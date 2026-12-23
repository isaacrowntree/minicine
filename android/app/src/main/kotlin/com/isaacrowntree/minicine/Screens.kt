package com.isaacrowntree.minicine

import android.content.pm.ActivityInfo
import android.view.SurfaceHolder
import android.view.SurfaceView
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.compose.animation.*
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.pulltorefresh.PullToRefreshDefaults
import androidx.compose.material3.pulltorefresh.rememberPullToRefreshState
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import kotlinx.coroutines.delay
import minicine.*

private val Danger = Color(0xFFFF6B60)
private fun left(i: Item) = formatDuration(maxOf(60.0, i.probe.duration - i.resume)) + " left"

// MARK: - Library

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HomeScreen(app: MinicineApp, snap: Snapshot, dev: DevicesState, open: (Title) -> Unit, showDevices: () -> Unit) {
    app.library.artVersion.collectAsState().value     // pictures that arrive later are drawn
    val lib = app.library
    if (!snap.loaded) { HomeSkeleton(); return }
    if (snap.titles.isEmpty()) { EmptyLibrary(dev, showDevices); return }
    // What's on, in the order you'd reach for it: the banner, what you were watching, then the shelves.
    val going = snap.titles.filter { it.item.inProgress || (it.type == TitleType.SHOW && it.played != null && !it.episodes.all { e -> e.watched }) }.sortedByDescending { it.played ?: 0 }
    val withArt = snap.titles.filter { it.type != TitleType.VIDEO && lib.wideArt(it.item, it.meta) != null }
    val featured = (going.filter { it in withArt }.take(2) + withArt.filter { it !in going }.sortedByDescending { it.added }).take(5)
    // Genres worth a shelf of their own: the ones several titles share.
    val need = if (snap.titles.size >= 14) 4 else 3
    val genres = snap.titles.filter { it.type != TitleType.VIDEO }.flatMap { t -> (t.meta?.genres ?: emptyList()).take(3).map { it to t } }.groupBy({ it.first }, { it.second })
        .filter { it.value.size >= need }.entries.sortedWith(compareByDescending<Map.Entry<String, List<Title>>> { it.value.size }.thenBy { it.key }).take(4)
    val shelves = listOf("Shows" to snap.titles.filter { it.type == TitleType.SHOW }, "Films" to snap.titles.filter { it.type == TitleType.MOVIE }) +
        genres.map { it.key to it.value } + listOf("Other videos" to snap.titles.filter { it.type == TitleType.VIDEO })
    // Pull down to read the folder (and your computer's library) again.
    var refreshing by remember { mutableStateOf(false) }
    val pull = rememberPullToRefreshState()
    PullToRefreshBox(refreshing, {
        refreshing = true
        app.io.execute { runCatching { lib.scan(); app.remote.refreshAll() }; refreshing = false }
    }, state = pull, indicator = {
        PullToRefreshDefaults.Indicator(pull, refreshing, Modifier.align(Alignment.TopCenter).statusBarsPadding(), containerColor = Panel, color = Accent)
    }) {
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(26.dp)) {
            if (featured.isNotEmpty()) item(key = "hero") { Hero(app, featured) { app.nav.origin = "hero"; open(it) } } else item { Spacer(Modifier.statusBarsPadding().height(40.dp)) }
            if (going.isNotEmpty()) item(key = "going") { Shelf("Continue Watching", 0) { items(going, key = { it.id }) { t -> WideCard(app, t, Modifier.width(240.dp).pressable { app.nav.origin = "going"; open(t) }, "going") } } }
            shelves.filter { it.second.isNotEmpty() }.forEachIndexed { i, (name, list) ->
                item(key = name) {
                    Shelf(name, i + 1) {
                        items(list.sortedByDescending { it.added }, key = { it.id }) { t ->
                            val go = { app.nav.origin = name; open(t) }
                            if (t.type == TitleType.VIDEO) WideCard(app, t, Modifier.width(240.dp).pressable(onClick = go), name) else PosterCard(app, t, Modifier.width(118.dp).pressable(onClick = go), name)
                        }
                    }
                }
            }
        }
        Row(Modifier.statusBarsPadding().padding(start = 18.dp, end = 6.dp, top = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("MINICINE", color = Accent, fontWeight = FontWeight.Black, fontSize = 20.sp, letterSpacing = 3.5.sp, modifier = Modifier.weight(1f))
            if (snap.scanning) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp, color = Color.White.copy(alpha = 0.7f))
            IconButton({ app.nav.searching = true }, Modifier.padding(start = 8.dp).clip(CircleShape).background(Color.Black.copy(alpha = 0.35f))) { Icon(Icons.Default.Search, "Search", tint = Color.White) }
        }
    }
}

@Composable
private fun Shelf(name: String, index: Int, content: androidx.compose.foundation.lazy.LazyListScope.() -> Unit) {
    Column(Modifier.reveal("shelf-$name", index), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Text(name, fontSize = 20.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(horizontal = 16.dp))
        LazyRow(contentPadding = PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), content = content)
    }
}

/** The banner: a few titles to swipe through, each with its backdrop, logo and a Play button. */
@Composable
private fun Hero(app: MinicineApp, titles: List<Title>, open: (Title) -> Unit) {
    app.library.artVersion.collectAsState().value     // pictures that arrive later are drawn
    val lib = app.library
    val pager = rememberPagerState { titles.size }
    val haptic = LocalHapticFeedback.current
    Box(Modifier.fillMaxWidth().height(540.dp)) {
        HorizontalPager(pager, Modifier.fillMaxSize(), key = { titles[it].id }) { page ->
            val t = titles[page]
            val it = t.item
            Box(Modifier.fillMaxSize().clickable(remember { androidx.compose.foundation.interaction.MutableInteractionSource() }, null) { open(t) }) {
                FileImage(lib.wideArt(it, t.meta), Modifier.fillMaxSize().flight("art:${t.id}:hero"), 1600)
                Box(Modifier.fillMaxSize().background(Brush.verticalGradient(0f to Color.Black.copy(alpha = 0.4f), 0.22f to Color.Transparent, 0.45f to Color.Transparent, 0.82f to Bg.copy(alpha = 0.85f), 1f to Bg)))
                Column(Modifier.align(Alignment.BottomCenter).padding(horizontal = 24.dp).padding(bottom = 30.dp).reveal("hero-${t.id}"), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    val logo = lib.logo(t.meta)
                    if (logo != null) FileImage(logo, Modifier.size(250.dp, 92.dp), 800, logo = true)
                    else Text(t.displayTitle, fontSize = 32.sp, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center, lineHeight = 36.sp)
                    Text((listOfNotNull(t.displayYear?.toString(), t.meta?.rating?.let { "★ %.1f".format(it) }) + (t.meta?.genres ?: emptyList()).take(2)).joinToString("  ·  "),
                        color = Color.White.copy(alpha = 0.8f), fontSize = 13.sp, fontWeight = FontWeight.Medium)
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        Row(Modifier.height(46.dp).clip(CircleShape).background(Color.White).pressable { haptic.performHapticFeedback(HapticFeedbackType.LongPress); app.player.play(it) }.padding(horizontal = 22.dp),
                            verticalAlignment = Alignment.CenterVertically) {
                            Icon(Icons.Default.PlayArrow, null, tint = Color.Black); Spacer(Modifier.width(4.dp))
                            Text(t.playLabel, color = Color.Black, fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
                        }
                        Row(Modifier.height(46.dp).clip(CircleShape).background(Color.White.copy(alpha = 0.16f)).pressable { open(t) }.padding(horizontal = 18.dp), verticalAlignment = Alignment.CenterVertically) {
                            Icon(Icons.Default.Info, null, Modifier.size(20.dp), tint = Color.White); Spacer(Modifier.width(6.dp))
                            Text("Details", fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
                        }
                    }
                    if (it.inProgress) {
                        ProgressLine(it.progress, Modifier.width(190.dp).clip(CircleShape))
                        Text(left(it), color = Dim, fontSize = 11.sp)
                    }
                }
            }
        }
        if (titles.size > 1) Row(Modifier.align(Alignment.BottomCenter).padding(bottom = 6.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            repeat(titles.size) { i ->
                val w by animateDpAsState(if (pager.currentPage == i) 16.dp else 6.dp, spring(dampingRatio = 0.8f), label = "dot")
                Box(Modifier.size(w, 6.dp).clip(CircleShape).background(Color.White.copy(alpha = if (pager.currentPage == i) 0.95f else 0.3f)))
            }
        }
    }
}

/** Placeholders in the shape of the library, while it's read for the first time. */
@Composable
private fun HomeSkeleton() {
    val brush = shimmer()
    Column(verticalArrangement = Arrangement.spacedBy(28.dp)) {
        Box(Modifier.fillMaxWidth().height(420.dp).background(brush))
        repeat(2) {
            Column(Modifier.padding(start = 16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Box(Modifier.size(120.dp, 20.dp).clip(RoundedCornerShape(5.dp)).background(brush))
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) { repeat(4) { Box(Modifier.size(118.dp, 177.dp).clip(RoundedCornerShape(10.dp)).background(brush)) } }
            }
        }
    }
}

@Composable
private fun EmptyLibrary(dev: DevicesState, showDevices: () -> Unit) {
    Column(Modifier.fillMaxSize().statusBarsPadding().padding(horizontal = 32.dp).padding(top = 120.dp).reveal("empty"), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Text("MINICINE", color = Accent, fontWeight = FontWeight.Black, fontSize = 26.sp, letterSpacing = 4.sp)
        Text("Nothing to watch yet", fontSize = 22.sp, fontWeight = FontWeight.SemiBold)
        Text(if (dev.peers.isEmpty()) "Pair this phone with Minicine on your computer, then send films and shows across. They play here with no internet."
             else "On your computer, right-click a film or show in Minicine and choose Send. Or open Devices here and bring one over.", color = Dim, textAlign = TextAlign.Center)
        Button(showDevices) { Text(if (dev.peers.isEmpty()) "Pair with a Computer" else "Open Devices") }
        Text("You can also copy videos over USB into Android/data/com.isaacrowntree.minicine/files.", color = Dim, fontSize = 13.sp, textAlign = TextAlign.Center)
    }
}

/** Everything, filtered as you type. */
@Composable
fun SearchScreen(app: MinicineApp, snap: Snapshot, open: (Title) -> Unit, back: () -> Unit) {
    var query by remember { mutableStateOf("") }
    val focus = remember { FocusRequester() }
    val q = query.trim()
    val shown = snap.titles.filter { q.isEmpty() || it.displayTitle.contains(q, true) || it.title.contains(q, true) }.sortedBy { it.displayTitle.lowercase() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    Column(Modifier.fillMaxSize().statusBarsPadding()) {
        Row(Modifier.padding(start = 4.dp, end = 16.dp, top = 6.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(back) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") }
            TextField(query, { query = it }, Modifier.weight(1f).focusRequester(focus), placeholder = { Text("Films and shows", color = Dim) }, singleLine = true, shape = CircleShape,
                leadingIcon = { Icon(Icons.Default.Search, null, tint = Dim) },
                trailingIcon = { if (query.isNotEmpty()) IconButton({ query = "" }) { Icon(Icons.Default.Close, "Clear", tint = Dim) } },
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                colors = TextFieldDefaults.colors(focusedContainerColor = Panel, unfocusedContainerColor = Panel, focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent))
        }
        if (shown.isEmpty()) Text("Nothing called “$q” here.", color = Dim, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth().padding(top = 80.dp))
        LazyVerticalGrid(GridCells.Adaptive(104.dp), contentPadding = PaddingValues(16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            items(shown, key = { it.id }) { t -> PosterCard(app, t, Modifier.animateItem().pressable { app.nav.origin = "search"; open(t) }, "search") }
        }
    }
}

private val CardShape = RoundedCornerShape(10.dp)
private fun Modifier.card() = shadow(8.dp, CardShape).clip(CardShape).border(1.dp, Color.White.copy(alpha = 0.08f), CardShape)

@Composable
fun PosterCard(app: MinicineApp, t: Title, modifier: Modifier, from: String = "") {
    app.library.artVersion.collectAsState().value     // pictures that arrive later are drawn
    Column(modifier.shelfEdge(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Box(Modifier.fillMaxWidth().aspectRatio(2f / 3f).flight("art:${t.id}:$from", CardShape).card()) {
            FileImage(app.library.poster(t.meta) ?: app.library.wideArt(t.item, t.meta), Modifier.fillMaxSize(), 500, t.displayTitle)
            if (t.files.all { it.watched }) Icon(Icons.Default.CheckCircle, "Watched", Modifier.align(Alignment.TopEnd).padding(5.dp).size(18.dp), tint = Color.White)
            if (t.away) AwayMark(Modifier.align(Alignment.TopStart))
            if (t.item.inProgress) ProgressLine(t.item.progress, Modifier.align(Alignment.BottomStart))
        }
        Text(t.displayTitle, fontSize = 13.sp, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text(if (t.type == TitleType.SHOW) "${t.episodes.size} episode${if (t.episodes.size == 1) "" else "s"}" else t.displayYear?.toString() ?: " ", color = Dim, fontSize = 11.sp)
    }
}

@Composable
fun WideCard(app: MinicineApp, t: Title, modifier: Modifier, from: String = "") {
    app.library.artVersion.collectAsState().value     // pictures that arrive later are drawn
    Column(modifier.shelfEdge(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Box(Modifier.fillMaxWidth().aspectRatio(16f / 9f).flight("art:${t.id}:$from", CardShape).card()) {
            FileImage(app.library.wideArt(t.item, t.meta), Modifier.fillMaxSize(), 800, t.displayTitle)
            if (t.item.away != null) AwayMark(Modifier.align(Alignment.TopStart))
            if (t.item.inProgress) {
                Icon(Icons.Default.PlayArrow, null, Modifier.align(Alignment.Center).size(40.dp).clip(CircleShape).background(Color.Black.copy(alpha = 0.45f)).padding(6.dp), tint = Color.White)
                ProgressLine(t.item.progress, Modifier.align(Alignment.BottomStart))
            }
        }
        Text(t.displayTitle, fontSize = 13.sp, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text(listOfNotNull(if (t.type == TitleType.SHOW) t.item.epLabel else null, if (t.item.inProgress) left(t.item) else if (t.type != TitleType.SHOW) formatDuration(t.item.probe.duration) else null).joinToString(" · "),
            color = Dim, fontSize = 11.sp)
    }
}

/** On a card: this one is on your computer, and plays from there. */
@Composable
fun AwayMark(modifier: Modifier) {
    // A small laptop: a screen and the base under it.
    androidx.compose.foundation.Canvas(modifier.padding(5.dp).size(20.dp).clip(CircleShape).background(Color.Black.copy(alpha = 0.55f)).padding(4.5.dp).semantics { contentDescription = "On your computer" }) {
        val w = size.width; val h = size.height
        drawRoundRect(Color.White, androidx.compose.ui.geometry.Offset(w * 0.14f, h * 0.16f), androidx.compose.ui.geometry.Size(w * 0.72f, h * 0.5f),
            androidx.compose.ui.geometry.CornerRadius(w * 0.06f), style = androidx.compose.ui.graphics.drawscope.Stroke(w * 0.11f))
        drawRoundRect(Color.White, androidx.compose.ui.geometry.Offset(0f, h * 0.76f), androidx.compose.ui.geometry.Size(w, h * 0.11f), androidx.compose.ui.geometry.CornerRadius(w * 0.05f))
    }
}

// MARK: - A title's page

@Composable
fun DetailScreen(app: MinicineApp, t: Title, dev: DevicesState, back: () -> Unit) {
    app.library.artVersion.collectAsState().value     // pictures that arrive later are drawn
    val lib = app.library
    val it = t.item
    val art = lib.wideArt(it, t.meta)
    val scroll = rememberScrollState()
    val haptic = LocalHapticFeedback.current
    var deleting by remember { mutableStateOf<List<Item>?>(null) }
    var expanded by remember { mutableStateOf(false) }
    val seasons = remember(t.episodes) { t.episodes.map { e -> e.season ?: 1 }.distinct().sortedBy { Library.seasonOrder(it) } }
    var season by remember(t.id) { mutableStateOf<Int?>(null) }
    val tint by animateColorAsState(ambientColor(art) ?: Color.Transparent, tween(600), label = "ambient")
    // The artwork's own colour, fading into the app's black.
    Box(Modifier.fillMaxSize().background(Bg).background(Brush.verticalGradient(listOf(tint.copy(alpha = tint.alpha * 0.75f), Color.Transparent), endY = 1700f))) {
        Column(Modifier.fillMaxSize().verticalScroll(scroll)) {
            Box(Modifier.fillMaxWidth().height(300.dp)) {
                // The picture drifts a little slower than the page, and fades out at its foot.
                FileImage(art, Modifier.fillMaxSize().flight("art:${t.id}:${app.nav.origin}").graphicsLayer { translationY = scroll.value * 0.35f; compositingStrategy = CompositingStrategy.Offscreen }
                    .drawWithContent { drawContent(); drawRect(Brush.verticalGradient(0.55f to Color.Black, 1f to Color.Transparent), blendMode = BlendMode.DstIn) }, 1600, if (art == null) t.displayTitle else "", glow = true)
                val logo = lib.logo(t.meta)
                if (logo != null) FileImage(logo, Modifier.align(Alignment.BottomStart).padding(horizontal = 16.dp).size(230.dp, 84.dp), 800, logo = true, align = Alignment.BottomStart)
                else if (art != null) Text(t.displayTitle, fontSize = 30.sp, fontWeight = FontWeight.Bold, lineHeight = 34.sp, modifier = Modifier.align(Alignment.BottomStart).padding(horizontal = 16.dp))
            }
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
                Row(Modifier.reveal("d-facts-${t.id}", 0), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    val grey = Color.White.copy(alpha = 0.75f)
                    t.displayYear?.let { y -> Text("$y", color = grey, fontSize = 14.sp) }
                    t.meta?.rating?.let { r -> Icon(Icons.Default.Star, null, Modifier.size(15.dp), tint = Accent); Text("%.1f".format(r), color = Accent, fontSize = 14.sp) }
                    Text(if (t.type != TitleType.SHOW) formatDuration(it.probe.duration) else if (seasons.size > 1) "${seasons.size} seasons" else "${t.episodes.size} episode${if (t.episodes.size == 1) "" else "s"}", color = grey, fontSize = 14.sp)
                    for (b in it.badges.take(3)) Text(b, Modifier.border(1.dp, Color.White.copy(alpha = 0.35f), RoundedCornerShape(4.dp)).padding(horizontal = 6.dp, vertical = 1.dp), color = grey, fontSize = 10.sp, fontWeight = FontWeight.Bold)
                }
                Column(Modifier.reveal("d-play-${t.id}", 1), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                    Row(Modifier.fillMaxWidth().height(50.dp).clip(RoundedCornerShape(14.dp)).background(Accent).pressable(0.98f) { haptic.performHapticFeedback(HapticFeedbackType.LongPress); app.player.play(it) },
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.Center) {
                        Icon(Icons.Default.PlayArrow, null, tint = Color.Black); Spacer(Modifier.width(6.dp)); Text(t.playLabel, color = Color.Black, fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
                    }
                    if (it.inProgress) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        ProgressLine(it.progress, Modifier.weight(1f).clip(CircleShape))
                        Text(left(it), color = Dim, fontSize = 12.sp)
                    }
                    Row {
                        val all = t.files.all { f -> f.watched }
                        if (it.inProgress) Action("Start Over", Icons.Default.Refresh) { app.player.play(it, fromStart = true) }
                        Action(if (all) "Watched" else "Mark Watched", if (all) Icons.Default.CheckCircle else Icons.Default.Check, if (all) Accent else Color.White) { lib.setWatched(t.files, !all) }
                        if (t.here.size < t.files.size) Action("Keep", Icons.Default.KeyboardArrowDown) { app.remote.keep(t.files, t.displayTitle) }
                        if (dev.peers.isNotEmpty() && t.here.isNotEmpty()) {
                            var menu by remember { mutableStateOf(false) }
                            Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                                ActionBody("Send", Icons.AutoMirrored.Filled.Send, Color.White, Modifier) { if (dev.peers.size == 1 && dev.peers[0].id in dev.nearby) app.devices.askSending(t.here, t.displayTitle, dev.peers[0]) else menu = true }
                                DropdownMenu(menu, { menu = false }, containerColor = Panel) {
                                    for (p in dev.peers) DropdownMenuItem({ Text(if (p.id in dev.nearby) "Send to ${p.name}…" else "${p.name} (not nearby)") },
                                        { menu = false; app.devices.askSending(t.here, t.displayTitle, p) }, enabled = p.id in dev.nearby)
                                }
                            }
                        }
                        if (t.here.isNotEmpty()) Action("Delete", Icons.Default.Delete) { deleting = t.here }
                    }
                }
                Column(Modifier.reveal("d-about-${t.id}", 2).animateContentSize(spring(dampingRatio = 0.9f)), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    t.meta?.overview?.let { o ->
                        Text(o, fontSize = 15.sp, lineHeight = 21.sp, color = Color.White.copy(alpha = 0.88f), maxLines = if (expanded) Int.MAX_VALUE else 4, overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.clickable(remember { androidx.compose.foundation.interaction.MutableInteractionSource() }, null) { expanded = !expanded })
                    }
                    t.meta?.genres?.takeIf { g -> g.isNotEmpty() }?.let { g -> Text(g.take(4).joinToString(" · "), color = Dim, fontSize = 12.sp, fontWeight = FontWeight.Medium) }
                    t.meta?.cast?.takeIf { c -> c.isNotEmpty() }?.let { c -> Credit("Starring", c.take(4).joinToString(", ")) }
                    t.meta?.director?.takeIf { d -> d.isNotEmpty() }?.let { d -> Credit(if (t.type == TitleType.SHOW) "Created by" else "Directed by", d.take(2).joinToString(", ")) }
                }
                Box(Modifier.reveal("d-tracks-${t.id}", 3)) { TrackSummary(app, it) }
                if (t.type == TitleType.SHOW) Column(Modifier.reveal("d-eps-${t.id}", 4), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                    val current = season ?: it.season ?: seasons.firstOrNull() ?: 1
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("Episodes", fontSize = 20.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                        if (seasons.size > 1) Box {
                            var menu by remember { mutableStateOf(false) }
                            Row(Modifier.clip(CircleShape).background(Color.White.copy(alpha = 0.1f)).clickable { menu = true }.padding(start = 14.dp, end = 8.dp, top = 6.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                                Text(if (current == 0) "Specials" else "Season $current", fontSize = 14.sp, fontWeight = FontWeight.Medium); Icon(Icons.Default.KeyboardArrowDown, null, Modifier.size(20.dp))
                            }
                            DropdownMenu(menu, { menu = false }, containerColor = Panel) { for (s in seasons) DropdownMenuItem({ Text(if (s == 0) "Specials" else "Season $s") }, { menu = false; season = s }) }
                        }
                    }
                    for (e in t.episodes.filter { e -> (e.season ?: 1) == current }) EpisodeRow(app, t, e, dev) { deleting = listOf(e) }
                }
                Text(if (t.type == TitleType.SHOW) "${t.episodes.size} files · ${bytesText(t.files.sumOf { f -> f.size })}"
                     else "${it.probe.width}×${it.probe.height} · ${it.probe.codec.uppercase()} · ${bytesText(it.size)}", color = Dim, fontSize = 11.sp)
            }
        }
        IconButton(back, Modifier.statusBarsPadding().padding(8.dp).clip(CircleShape).background(Color.Black.copy(alpha = 0.45f))) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") }
    }
    deleting?.let { list ->
        AlertDialog(onDismissRequest = { deleting = null }, containerColor = Panel,
            title = { Text(if (list.size == t.here.size) "Delete “${t.displayTitle}”?" else "Delete ${list[0].epLabel}?") },
            text = { Text("${bytesText(list.sumOf { f -> f.size })}. There’s no Trash on a phone: it’s gone for good.") },
            confirmButton = { TextButton({ deleting = null; if (list.size == t.here.size && t.here.size == t.files.size) back(); app.io.execute { lib.delete(list) } }) { Text("Delete", color = Danger) } },
            dismissButton = { TextButton({ deleting = null }) { Text("Cancel", color = Dim) } })
    }
}

@Composable
private fun RowScope.Action(name: String, icon: ImageVector, tint: Color = Color.White, run: () -> Unit) = ActionBody(name, icon, tint, Modifier.weight(1f), run)

@Composable
private fun ActionBody(name: String, icon: ImageVector, tint: Color, modifier: Modifier, run: () -> Unit) {
    val haptic = LocalHapticFeedback.current
    Column(modifier.pressable(0.92f) { haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove); run() }.padding(vertical = 4.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(5.dp)) {
        Icon(icon, null, Modifier.size(24.dp), tint = tint)
        Text(name, color = Dim, fontSize = 11.sp)
    }
}

@Composable
private fun Credit(role: String, names: String) = Row { Text("$role  ", color = Dim, fontSize = 12.sp); Text(names, color = Color.White.copy(alpha = 0.85f), fontSize = 12.sp, maxLines = 2, overflow = TextOverflow.Ellipsis) }

@Composable
fun EpisodeRow(app: MinicineApp, t: Title, e: Item, dev: DevicesState, delete: () -> Unit) {
    app.library.artVersion.collectAsState().value     // pictures that arrive later are drawn
    var menu by remember { mutableStateOf(false) }
    val m = t.meta?.episode(e.season, e.episode)
    Row(Modifier.fillMaxWidth().pressable(0.98f) { app.player.play(e) }, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Box(Modifier.size(132.dp, 74.dp).clip(RoundedCornerShape(8.dp))) {
            FileImage(app.library.episodeArt(e, t.meta) ?: app.library.wideArt(e, t.meta), Modifier.fillMaxSize(), 500)
            if (e.id == t.item.id) Icon(Icons.Default.PlayArrow, null, Modifier.align(Alignment.Center).size(30.dp).clip(CircleShape).background(Color.Black.copy(alpha = 0.5f)).padding(5.dp), tint = Color.White)
            if (e.watched) Icon(Icons.Default.CheckCircle, "Watched", Modifier.align(Alignment.TopEnd).padding(4.dp).size(16.dp), tint = Color.White)
            if (e.away != null && t.here.isNotEmpty()) AwayMark(Modifier.align(Alignment.TopStart))
            if (e.inProgress) ProgressLine(e.progress, Modifier.align(Alignment.BottomStart))
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text("${e.episode ?: 0}. " + (m?.name?.ifEmpty { null } ?: "Episode ${e.episode ?: 0}"), fontSize = 14.sp, fontWeight = FontWeight.Medium, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text("${formatDuration(e.probe.duration)} · ${bytesText(e.size)}", color = Dim, fontSize = 12.sp)
            m?.overview?.takeIf { it.isNotEmpty() }?.let { Text(it, color = Color.White.copy(alpha = 0.6f), fontSize = 12.sp, lineHeight = 16.sp, maxLines = 2, overflow = TextOverflow.Ellipsis) }
        }
        Box {
            IconButton({ menu = true }, Modifier.size(36.dp)) { Icon(Icons.Default.MoreVert, "More", tint = Dim) }
            DropdownMenu(menu, { menu = false }, containerColor = Panel) {
                DropdownMenuItem({ Text("Play from the Start") }, { menu = false; app.player.play(e, fromStart = true) })
                DropdownMenuItem({ Text(if (e.watched) "Mark as Unwatched" else "Mark as Watched") }, { menu = false; app.library.setWatched(listOf(e), !e.watched) })
                if (e.away != null) DropdownMenuItem({ Text("Keep on This Phone…") }, { menu = false; app.remote.keep(listOf(e), "${t.displayTitle} ${e.epLabel}") })
                else {
                    for (p in dev.peers) DropdownMenuItem({ Text(if (p.id in dev.nearby) "Send to ${p.name}…" else "Send to ${p.name} (not nearby)") },
                        { menu = false; app.devices.askSending(listOf(e), "${t.displayTitle} ${e.epLabel}", p) }, enabled = p.id in dev.nearby)
                    DropdownMenuItem({ Text("Delete…", color = Danger) }, { menu = false; delete() })
                }
            }
        }
    }
}

// MARK: - Player

/** Full-screen playback. Tap to show or hide the controls, double-tap a side to skip, drag sideways to move through the video. */
@Composable
fun PlayerScreen(app: MinicineApp, s: PlayerState, snap: Snapshot) {
    val p = app.player
    val activity = LocalContext.current as ComponentActivity
    val haptic = LocalHapticFeedback.current
    var controls by remember { mutableStateOf(true) }
    var scrub by remember { mutableStateOf<Double?>(null) }
    var dragFrom by remember { mutableStateOf<Double?>(null) }
    var wake by remember { mutableIntStateOf(0) }
    var skipped by remember { mutableStateOf<Pair<Boolean, Int>?>(null) }
    val item = s.item
    val show = remember(item?.id, snap.titles) { item?.let { i -> snap.titles.firstOrNull { t -> t.files.any { it.id == i.id } } } }
    fun skip(forward: Boolean) { haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove); p.seekBy(if (forward) 10.0 else -10.0); skipped = forward to (skipped?.second ?: 0) + 1; wake++ }
    BackHandler { p.close() }
    DisposableEffect(Unit) {
        val insets = WindowInsetsControllerCompat(activity.window, activity.window.decorView)
        activity.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        insets.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        insets.hide(WindowInsetsCompat.Type.systemBars())
        onDispose {
            activity.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
            insets.show(WindowInsetsCompat.Type.systemBars())
        }
    }
    LaunchedEffect(wake, s.paused) { if (controls && !s.paused) { delay(3500); if (scrub == null) controls = false } }
    LaunchedEffect(skipped) { if (skipped != null) { delay(600); skipped = null } }
    Box(Modifier.fillMaxSize().background(Color.Black)) {
        AndroidView({ ctx ->
            SurfaceView(ctx).apply {
                holder.addCallback(object : SurfaceHolder.Callback {
                    override fun surfaceCreated(h: SurfaceHolder) = p.attach(h.surface)
                    override fun surfaceChanged(h: SurfaceHolder, format: Int, width: Int, height: Int) = p.resized(width, height)
                    override fun surfaceDestroyed(h: SurfaceHolder) = p.detach()
                })
            }
        }, Modifier.fillMaxSize())
        Row(Modifier.fillMaxSize().pointerInput(s.duration) {
            // A drag across the whole screen moves 90 seconds: fine enough to find a line, quick enough to skip an intro.
            detectHorizontalDragGestures(
                onDragStart = { dragFrom = p.state.value.position; scrub = dragFrom },
                onDragEnd = { scrub?.let { p.seek(it) }; dragFrom = null; scrub = null; wake++ },
                onDragCancel = { dragFrom = null; scrub = null },
            ) { _, dx -> scrub = ((scrub ?: 0.0) + dx / size.width * 90).coerceIn(0.0, s.duration) }
        }) {
            for (forward in listOf(false, true)) Box(Modifier.weight(1f).fillMaxHeight().pointerInput(Unit) {
                detectTapGestures(onDoubleTap = { skip(forward) }, onTap = { controls = !controls; wake++ })
            })
        }
        AnimatedVisibility(skipped != null, Modifier.align(if (skipped?.first != false) Alignment.CenterEnd else Alignment.CenterStart).padding(horizontal = 90.dp),
            enter = fadeIn(tween(120)) + scaleIn(initialScale = 0.7f), exit = fadeOut(tween(250))) {
            Box(Modifier.size(76.dp).clip(CircleShape).background(Color.Black.copy(alpha = 0.5f)), contentAlignment = Alignment.Center) { SkipGlyph(skipped?.first != false, 44.dp) }
        }
        if (s.loading && !s.failed) CircularProgressIndicator(Modifier.align(Alignment.Center), color = Color.White)
        if (s.failed) Column(Modifier.align(Alignment.Center), horizontalAlignment = Alignment.CenterHorizontally) {
            Text("This video couldn’t be played.", fontWeight = FontWeight.SemiBold)
            TextButton({ p.close(saving = false) }) { Text("Close") }
        }
        val from = dragFrom
        val at = scrub
        if (from != null && at != null) Column(Modifier.align(Alignment.Center).clip(RoundedCornerShape(16.dp)).background(Color.Black.copy(alpha = 0.6f)).padding(horizontal = 22.dp, vertical = 12.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Text(clock(at), fontSize = 32.sp, fontWeight = FontWeight.SemiBold, fontFamily = FontFamily.Monospace)
            Text((if (at >= from) "+" else "−") + clock(Math.abs(at - from)), fontSize = 14.sp, color = Color.White.copy(alpha = 0.7f), fontFamily = FontFamily.Monospace)
        }
        AnimatedVisibility(controls && !s.failed && item != null && dragFrom == null, enter = fadeIn(tween(200)), exit = fadeOut(tween(220))) {
            if (item != null) Box(Modifier.fillMaxSize()) {
                Box(Modifier.fillMaxSize().background(Brush.verticalGradient(listOf(Color.Black.copy(alpha = 0.7f), Color.Transparent, Color.Transparent, Color.Black.copy(alpha = 0.8f)))))
                Row(Modifier.align(Alignment.TopStart).fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Glass({ p.close() }) { Icon(Icons.Default.KeyboardArrowDown, "Close", Modifier.size(28.dp)) }
                    Column(Modifier.weight(1f).padding(start = 4.dp)) {
                        Text(show?.displayTitle ?: item.title, fontWeight = FontWeight.SemiBold, fontSize = 16.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        if (item.kind == Kind.EPISODE) Text(listOfNotNull(item.epLabel, show?.meta?.episode(item.season, item.episode)?.name?.ifEmpty { null }).joinToString(" · "),
                            fontSize = 12.sp, color = Color.White.copy(alpha = 0.7f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    val r = app.library.trackChoice(item).resolved(item)
                    if (item.audioTracks.size > 1) TrackMenu("", item.audioTracks, s.aid, off = null, content = { open -> Pill("Audio", open) }) { t ->
                        p.choose(t, item.subTracks.firstOrNull { it.n == s.sid }, s.sid == null); wake++
                    }
                    if (item.subTracks.isNotEmpty()) TrackMenu("", item.subTracks, s.sid, off = s.sid == null, content = { open -> Pill("Subtitles", open) }) { t ->
                        p.choose(item.audioTracks.firstOrNull { it.n == s.aid } ?: r.first, t, t == null); wake++
                    }
                }
                Row(Modifier.align(Alignment.Center), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(44.dp)) {
                    Box(Modifier.size(60.dp).pressable(0.9f) { skip(false) }, contentAlignment = Alignment.Center) { SkipGlyph(false, 40.dp) }
                    Box(Modifier.size(84.dp).clip(CircleShape).background(Color.White.copy(alpha = 0.16f)).pressable(0.9f) { haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove); p.togglePause() }, contentAlignment = Alignment.Center) {
                        Crossfade(s.paused, label = "pause") { paused -> if (paused) Icon(Icons.Default.PlayArrow, "Play", Modifier.size(52.dp)) else Box(Modifier.size(52.dp), contentAlignment = Alignment.Center) { PauseGlyph(34.dp) } }
                    }
                    Box(Modifier.size(60.dp).pressable(0.9f) { skip(true) }, contentAlignment = Alignment.Center) { SkipGlyph(true, 40.dp) }
                }
                Row(Modifier.align(Alignment.BottomStart).fillMaxWidth().padding(horizontal = 24.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    val now = scrub ?: s.position
                    Text(clock(now), fontSize = 12.sp, fontFamily = FontFamily.Monospace)
                    Scrubber(now, s.duration, Modifier.weight(1f), { scrub = it; wake++ }) { scrub?.let { t -> p.seek(t) }; scrub = null; wake++ }
                    Text("-" + clock(maxOf(0.0, s.duration - now)), fontSize = 12.sp, fontFamily = FontFamily.Monospace)
                }
            }
        }
        // In the last seconds of an episode: the next one, ready to start.
        val next = s.upNext
        AnimatedVisibility(next != null && !controls, Modifier.align(Alignment.BottomEnd).padding(24.dp), enter = fadeIn() + slideInHorizontally { it / 2 }, exit = fadeOut()) {
            if (next != null) Row(Modifier.clip(RoundedCornerShape(14.dp)).background(Color(0xE61C1C20)).pressable { p.play(next) }.padding(8.dp).padding(end = 10.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Box(Modifier.size(112.dp, 63.dp).clip(RoundedCornerShape(8.dp))) {
                    FileImage(app.library.episodeArt(next, show?.meta) ?: app.library.wideArt(next, show?.meta), Modifier.fillMaxSize(), 400)
                    Icon(Icons.Default.PlayArrow, null, Modifier.align(Alignment.Center).size(30.dp).clip(CircleShape).background(Color.Black.copy(alpha = 0.5f)).padding(5.dp))
                }
                Column(Modifier.widthIn(max = 190.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text("Next episode in ${maxOf(0, Math.round(s.duration - s.position).toInt())}", fontSize = 12.sp, color = Color.White.copy(alpha = 0.7f))
                    Text(show?.meta?.episode(next.season, next.episode)?.name?.ifEmpty { null } ?: next.epLabel, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(next.epLabel, fontSize = 11.sp, color = Color.White.copy(alpha = 0.6f))
                }
            }
        }
    }
}

@Composable
private fun Glass(onClick: () -> Unit, content: @Composable () -> Unit) =
    Box(Modifier.size(44.dp).clip(CircleShape).background(Color.White.copy(alpha = 0.14f)).pressable(0.9f, onClick), contentAlignment = Alignment.Center) { content() }

@Composable
private fun Pill(label: String, onClick: () -> Unit) =
    Text(label, Modifier.clip(CircleShape).background(Color.White.copy(alpha = 0.14f)).clickable(onClick = onClick).padding(horizontal = 14.dp, vertical = 9.dp), fontSize = 13.sp, fontWeight = FontWeight.Medium)

/** The timeline: a thin line that thickens under the finger. */
@Composable
private fun Scrubber(position: Double, duration: Double, modifier: Modifier, moved: (Double) -> Unit, done: () -> Unit) {
    var held by remember { mutableStateOf(false) }
    val h by animateDpAsState(if (held) 8.dp else 4.dp, label = "track")
    val knob by animateDpAsState(if (held) 20.dp else 12.dp, label = "knob")
    BoxWithConstraints(modifier.height(34.dp).pointerInput(duration) {
        detectDragGestures(onDragStart = { held = true; moved((it.x / size.width).coerceIn(0f, 1f) * duration) }, onDragEnd = { held = false; done() }, onDragCancel = { held = false; done() }) { change, _ ->
            moved((change.position.x / size.width).coerceIn(0f, 1f) * duration)
        }
    }.pointerInput(duration) { detectTapGestures { moved((it.x / size.width).coerceIn(0f, 1f) * duration); done() } }, contentAlignment = Alignment.CenterStart) {
        val v = if (duration > 0) (position / duration).coerceIn(0.0, 1.0).toFloat() else 0f
        Box(Modifier.fillMaxWidth().height(h).clip(CircleShape).background(Color.White.copy(alpha = 0.28f)))
        Box(Modifier.fillMaxWidth(v).height(h).clip(CircleShape).background(Accent))
        Box(Modifier.offset(x = maxWidth * v - knob / 2).size(knob).shadow(3.dp, CircleShape).clip(CircleShape).background(Color.White))
    }
}

private fun clock(sec: Double): String {
    val t = Math.round(sec).toInt()
    return if (t >= 3600) "%d:%02d:%02d".format(t / 3600, t % 3600 / 60, t % 60) else "%d:%02d".format(t / 60, t % 60)
}
