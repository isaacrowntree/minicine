package minicine

import kotlinx.serialization.Serializable

// Mirrors TrackPicker.swift: every Minicine must pick the same audio and subtitles for the same file.

/** A saved reference to a track: by position (same pattern) and by language/label (a show's other releases). */
@Serializable
data class TrackRef(val n: Int, val lang: String, val title: String, val forced: Boolean) {
    constructor(t: Track) : this(t.n, t.lang, t.title, t.forced)

    fun find(tracks: List<Track>, samePattern: Boolean): Track? {
        if (samePattern) return tracks.firstOrNull { it.n == n }
        val l = lang.lowercase(); val ti = title.lowercase()
        return tracks.firstOrNull { it.lang.lowercase() == l && it.title.lowercase() == ti && it.forced == forced }
            ?: if (l.isEmpty() || l == "und") null else tracks.firstOrNull { it.lang.lowercase() == l && it.forced == forced }
    }
}

@Serializable
data class TrackRule(val audio: TrackRef? = null, val sub: TrackRef? = null, val subOff: Boolean)

enum class TrackSource { PATTERN, SHOW, AUTO, UNSURE, FILE_DEFAULT }

data class TrackChoice(val audio: Track? = null, val sub: Track? = null, val subOff: Boolean = false, val source: TrackSource, val note: String) {
    /** The exact tracks to play. "File defaults" becomes the file's default audio and default subtitles (or none). */
    fun resolved(item: Item): Pair<Track?, Track?> {
        val a = audio ?: item.audioTracks.firstOrNull { it.isDefault } ?: item.audioTracks.firstOrNull()
        if (subOff) return a to null
        return a to (sub ?: if (source == TrackSource.FILE_DEFAULT) item.subTracks.firstOrNull { it.isDefault } else null)
    }
}

object TrackPicker {
    private val signsSongs = Regex("sign|song", RegexOption.IGNORE_CASE)
    private val sdh = Regex("""\b(sdh|cc)\b""", RegexOption.IGNORE_CASE)
    private val full = Regex("""\bfull\b|dialog""", RegexOption.IGNORE_CASE)
    private fun unlabelled(t: Track) = t.lang.isEmpty() || t.lang.lowercase() == "und"

    fun choose(item: Item, pattern: TrackRule?, show: TrackRule?): TrackChoice {
        val a = item.audioTracks; val s = item.subTracks
        if (pattern != null) {
            return TrackChoice(pattern.audio?.find(a, true), pattern.sub?.find(s, true), pattern.subOff, TrackSource.PATTERN, "Your choice for this track pattern")
        }
        if (show != null) {
            val au = show.audio?.find(a, false); val su = show.sub?.find(s, false)
            if ((show.audio == null || au != null) && (show.sub == null || show.subOff || su != null)) {
                return TrackChoice(au, su, show.subOff, TrackSource.SHOW, "Your choice for this show")
            }
        }
        val jp = a.firstOrNull { it.isJapanese }
        val anyUnlabelled = a.size > 1 && a.any { unlabelled(it) }
        val sub = bestEnglishFull(s)
        if (jp != null) {
            if (sub != null) return TrackChoice(jp, sub, source = TrackSource.AUTO, note = "Japanese audio, full English subtitles")
            if (s.isEmpty() || (s.none { it.isEnglish } && s.all { it.lang.isNotEmpty() && it.lang != "und" })) {
                return TrackChoice(jp, null, source = TrackSource.AUTO, note = "Japanese audio (no English subtitles in this file)")
            }
            return TrackChoice(jp, null, source = TrackSource.UNSURE,
                note = "Couldn’t tell which subtitles are the full English ones. Pick once and Minicine will remember this pattern.")
        }
        if (anyUnlabelled) {
            return TrackChoice(null, sub, source = TrackSource.UNSURE,
                note = "Audio tracks aren’t labelled with a language. Pick once and Minicine will remember this pattern.")
        }
        val audio = a.firstOrNull { it.isDefault } ?: a.firstOrNull()
        if (audio == null || audio.isEnglish || sub == null) return TrackChoice(source = TrackSource.FILE_DEFAULT, note = "")
        val lang = if (unlabelled(audio)) "Original" else audio.language
        return TrackChoice(null, sub, source = TrackSource.AUTO, note = "$lang audio, full English subtitles")
    }

    /** Full English dialogue subtitles: not forced, not signs & songs; "Full" / "Dialogue" preferred. */
    fun bestEnglishFull(s: List<Track>): Track? {
        val candidates = s.filter { it.isEnglish || (s.size == 1 && unlabelled(it)) }
        return candidates.mapIndexed { i, t ->
            var sc = 0
            if (t.forced || t.title.lowercase().contains("forced")) sc -= 100
            if (signsSongs.containsMatchIn(t.title)) sc -= 50
            if (full.containsMatchIn(t.title)) sc += 20
            if (sdh.containsMatchIn(t.title)) sc -= 3
            if (t.isDefault) sc += 1
            Triple(t, sc, i)
        }.filter { it.second > -50 }.sortedWith(compareByDescending<Triple<Track, Int, Int>> { it.second }.thenBy { it.third }).firstOrNull()?.first
    }
}
