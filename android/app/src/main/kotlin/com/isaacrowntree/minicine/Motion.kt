package com.isaacrowntree.minicine

import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.animation.AnimatedVisibilityScope
import androidx.compose.animation.ExperimentalSharedTransitionApi
import androidx.compose.animation.SharedTransitionScope
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.LruCache
import androidx.compose.animation.core.*
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.runtime.snapshots.SnapshotStateMap
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.*
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import java.io.File

// The phone's share of Minicine's motion: things arrive once (never replayed when you come back), respond to a press,
// and take their colour from the artwork, as on the Mac.

private val shown = mutableSetOf<String>()

/** The scopes of the screen change in progress, so a card's picture can travel into the page it opens (and back). */
@OptIn(ExperimentalSharedTransitionApi::class)
val LocalShared = compositionLocalOf<SharedTransitionScope?> { null }
val LocalScreen = compositionLocalOf<AnimatedVisibilityScope?> { null }

/** A picture that flies between two screens: the same `key` on the card and on the page it opens. */
@OptIn(ExperimentalSharedTransitionApi::class)
@Composable
fun Modifier.flight(key: String, shape: Shape = RectangleShape): Modifier {
    val shared = LocalShared.current ?: return this
    val screen = LocalScreen.current ?: return this
    return with(shared) {
        this@flight.sharedBounds(rememberSharedContentState(key), screen,
            enter = fadeIn(tween(220)), exit = fadeOut(tween(220)),
            boundsTransform = { _, _ -> spring(dampingRatio = 0.86f, stiffness = 260f) },
            resizeMode = SharedTransitionScope.ResizeMode.RemeasureToBounds,
            clipInOverlayDuringTransition = OverlayClip(shape))
    }
}

/** Fades and rises into place the first time it appears; later appearances are instant. */
fun Modifier.reveal(id: String, index: Int = 0): Modifier = composed {
    val first = remember(id) { shown.add(id) }
    val a = remember(id) { Animatable(if (first) 0f else 1f) }
    LaunchedEffect(id) {
        if (first) { delay(minOf(index * 60L, 420L)); a.animateTo(1f, spring(dampingRatio = 0.85f, stiffness = 110f)) }
    }
    graphicsLayer { alpha = a.value; translationY = (1 - a.value) * 18.dp.toPx() }
}

/** A card in a shelf eases in from the edge of the row as it scrolls into view (the iPhone's `shelfEdge`). */
fun Modifier.shelfEdge(): Modifier = composed {
    var off by remember { mutableFloatStateOf(0f) }
    val screen = LocalConfiguration.current.screenWidthDp * LocalDensity.current.density
    onGloballyPositioned { c ->
        val x = c.positionInRoot().x; val w = c.size.width.toFloat()
        off = if (w <= 0f) 0f else maxOf(-x, x + w - screen, 0f).div(w).coerceIn(0f, 1f)
    }.graphicsLayer { alpha = 1 - 0.45f * off; scaleX = 1 - 0.07f * off; scaleY = scaleX }
}

/** A card or button that gives a little under the finger. */
fun Modifier.pressable(scale: Float = 0.96f, onClick: () -> Unit): Modifier = composed {
    val source = remember { MutableInteractionSource() }
    val pressed by source.collectIsPressedAsState()
    val s by animateFloatAsState(if (pressed) scale else 1f, spring(dampingRatio = 0.6f, stiffness = 500f), label = "press")
    graphicsLayer { scaleX = s; scaleY = s; alpha = if (pressed) 0.9f else 1f }.clickable(source, indication = null, onClick = onClick)
}

/** The moving highlight on placeholders while the library is first read. */
@Composable
fun shimmer(): Brush {
    val t by rememberInfiniteTransition(label = "shimmer").animateFloat(-1f, 2f, infiniteRepeatable(tween(1250, easing = LinearEasing)), label = "x")
    return Brush.linearGradient(listOf(Panel, Color(0xFF24242A), Panel), start = Offset(t * 900f, 0f), end = Offset(t * 900f + 500f, 200f))
}

// MARK: - Pictures

private class Picture(val bitmap: Bitmap, val darkLogo: Boolean)
private val pictures = object : LruCache<String, Picture>(64 * 1024 * 1024) { override fun sizeOf(key: String, value: Picture) = value.bitmap.byteCount }
private val ambient: SnapshotStateMap<String, Color> = mutableStateMapOf()

/** Whether the visible part of a picture is nearly black: a logo made for a white page, shown in white here instead. */
private fun isDark(b: Bitmap): Boolean {
    val s = Bitmap.createScaledBitmap(b, 64, 32, true)
    var solid = 0; var bright = 0
    for (y in 0 until 32) for (x in 0 until 64) {
        val c = s.getPixel(x, y)
        if (android.graphics.Color.alpha(c) < 128) continue
        solid++
        if ((0.2126 * android.graphics.Color.red(c) + 0.7152 * android.graphics.Color.green(c) + 0.0722 * android.graphics.Color.blue(c)) / 255 > 0.3) bright++
    }
    return solid > 20 && bright.toDouble() / solid < 0.02
}

/** The colour a picture gives off: deep and a little richer than its plain average, so text stays readable on it. */
private fun glow(b: Bitmap): Color {
    val s = Bitmap.createScaledBitmap(b, 8, 8, true)
    var r = 0f; var g = 0f; var bl = 0f
    for (y in 0 until 8) for (x in 0 until 8) { val c = s.getPixel(x, y); r += android.graphics.Color.red(c); g += android.graphics.Color.green(c); bl += android.graphics.Color.blue(c) }
    val hsv = FloatArray(3)
    android.graphics.Color.RGBToHSV((r / 64).toInt(), (g / 64).toInt(), (bl / 64).toInt(), hsv)
    return Color.hsv(hsv[0], minOf(0.75f, hsv[1] * 1.35f), hsv[2].coerceIn(0.22f, 0.42f))
}

fun ambientColor(file: File?): Color? = file?.let { ambient[it.path] }

/** A picture from a file on the phone (fading in), or a plain tile with the title when there's none. */
@Composable
fun FileImage(file: File?, modifier: Modifier = Modifier, maxPixel: Int = 800, label: String = "", logo: Boolean = false, align: Alignment = Alignment.Center, glow: Boolean = false) {
    var pic by remember(file) { mutableStateOf(file?.let { pictures.get(it.path) }) }
    val had = remember(file) { pic != null }
    LaunchedEffect(file) {
        if (file != null && pic == null) pic = withContext(Dispatchers.IO) {
            runCatching {
                val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeFile(file.path, o)
                var sample = 1
                while (maxOf(o.outWidth, o.outHeight) / (sample * 2) >= maxPixel) sample *= 2
                BitmapFactory.decodeFile(file.path, BitmapFactory.Options().apply { inSampleSize = sample })?.let { Picture(it, logo && isDark(it)) }?.also { pictures.put(file.path, it) }
            }.getOrNull()
        }
        val p = pic
        if (glow && file != null && p != null && ambient[file.path] == null) ambient[file.path] = withContext(Dispatchers.Default) { glow(p.bitmap) }
    }
    val alpha by animateFloatAsState(if (pic != null) 1f else 0f, tween(if (had) 0 else 260), label = "fade")
    Box(modifier.background(if (logo) Color.Transparent else Panel), contentAlignment = if (logo) align else Alignment.Center) {
        val p = pic
        if (p != null) Image(p.bitmap.asImageBitmap(), null, Modifier.fillMaxSize().graphicsLayer { this.alpha = alpha }, contentScale = if (logo) ContentScale.Fit else ContentScale.Crop,
            alignment = if (logo) align else Alignment.Center, colorFilter = if (p.darkLogo) ColorFilter.tint(Color.White) else null)
        else if (label.isNotEmpty()) Text(label, color = Dim, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center, modifier = Modifier.padding(8.dp))
    }
}

// MARK: - The player's own glyphs (the icon set that ships with Compose has no pause or skip)

@Composable
fun PauseGlyph(size: Dp, color: Color = Color.White) = Canvas(Modifier.size(size)) {
    val w = this.size.width * 0.28f
    drawRoundRect(color, Offset(this.size.width * 0.16f, this.size.height * 0.1f), androidx.compose.ui.geometry.Size(w, this.size.height * 0.8f), androidx.compose.ui.geometry.CornerRadius(w * 0.2f))
    drawRoundRect(color, Offset(this.size.width * 0.56f, this.size.height * 0.1f), androidx.compose.ui.geometry.Size(w, this.size.height * 0.8f), androidx.compose.ui.geometry.CornerRadius(w * 0.2f))
}

/** A circular arrow around "10": back or forward ten seconds. */
@Composable
fun SkipGlyph(forward: Boolean, size: Dp, color: Color = Color.White) = Box(Modifier.size(size), contentAlignment = Alignment.Center) {
    Canvas(Modifier.fillMaxSize().graphicsLayer { scaleX = if (forward) 1f else -1f }) {
        val stroke = this.size.width * 0.075f
        val inset = stroke * 1.6f
        drawArc(color, -60f, 300f, false, Offset(inset, inset), androidx.compose.ui.geometry.Size(this.size.width - inset * 2, this.size.height - inset * 2), style = Stroke(stroke, cap = StrokeCap.Round))
        // the arrowhead, at the top, pointing the way time moves
        val r = (this.size.width - inset * 2) / 2
        val cx = this.size.width / 2 + r * 0.5f; val cy = this.size.height / 2 - r * 0.866f
        val a = this.size.width * 0.16f
        drawPath(Path().apply { moveTo(cx + a * 0.9f, cy + a * 0.1f); lineTo(cx - a * 0.5f, cy - a * 0.75f); lineTo(cx - a * 0.3f, cy + a * 0.85f); close() }, color)
    }
    Text("10", color = color, fontSize = (size.value * 0.3f).sp, fontWeight = FontWeight.Bold)
}
