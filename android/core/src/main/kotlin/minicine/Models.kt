package minicine

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File
import java.security.MessageDigest

// Field names here are the wire and file format shared with the Mac and iPhone apps (Models.swift): don't rename.

val json = Json { ignoreUnknownKeys = true; explicitNulls = false; encodeDefaults = false }

@Serializable
data class Probe(
    val duration: Double, val width: Int, val height: Int, val codec: String, val bitDepth: Int,
    val hdr: String,                  // "", "HDR10", "HLG", "DV"
    val channels: Int, val audioLangs: List<String>, val subs: Int, val tracks: List<Track>? = null,
)

/** One audio or subtitle stream. `n` is its 1-based position among streams of its type (mpv's aid / sid). */
@Serializable
data class Track(
    val type: String,                 // "audio" | "sub"
    val n: Int, val lang: String, val title: String, val codec: String, val channels: Int,
    val isDefault: Boolean, val forced: Boolean,
) {
    val language: String
        get() = if (lang.isEmpty() || lang.lowercase() == "und") (if (type == "audio") "Original audio" else "Unlabelled")
        else langNames[lang.lowercase()] ?: lang.uppercase()
    val isJapanese get() = lang.lowercase() in setOf("jpn", "ja", "jp") || title.lowercase().contains("japanese")
    val isEnglish get() = lang.lowercase() in setOf("eng", "en") || title.lowercase().contains("english")
    val label: String
        get() {
            val parts = mutableListOf(language)
            val codecName = mapOf("aac" to "AAC", "ac3" to "Dolby Digital", "eac3" to "Dolby Digital+", "truehd" to "TrueHD", "dts" to "DTS",
                "flac" to "FLAC", "opus" to "Opus", "ass" to "ASS", "subrip" to "SRT", "hdmv_pgs_subtitle" to "PGS", "mov_text" to "Text")[codec] ?: codec.uppercase()
            if (type == "audio") parts += "$codecName ${if (channels >= 8) "7.1" else if (channels >= 6) "5.1" else if (channels == 1) "mono" else "stereo"}"
            else parts += codecName
            if (title.isNotEmpty() && title.lowercase() != language.lowercase()) parts.add(1, "“$title”")
            if (forced) parts += "forced"
            if (isDefault) parts += "default"
            return parts.joinToString(" · ")
        }

    companion object {
        val langNames = mapOf("jpn" to "Japanese", "ja" to "Japanese", "eng" to "English", "en" to "English", "spa" to "Spanish", "es" to "Spanish",
            "fre" to "French", "fra" to "French", "ger" to "German", "deu" to "German", "ita" to "Italian", "por" to "Portuguese",
            "kor" to "Korean", "chi" to "Chinese", "zho" to "Chinese", "hin" to "Hindi", "tam" to "Tamil", "tel" to "Telugu",
            "rus" to "Russian", "ara" to "Arabic")
    }
}

enum class Kind { MOVIE, EPISODE, VIDEO }

data class Parsed(val title: String, val year: Int? = null, val season: Int? = null, val episode: Int? = null, val kind: Kind)

@Serializable
data class EpisodeMeta(
    val season: Int, val episode: Int, val name: String, val overview: String? = null, val still: String? = null,
    val aired: String? = null, val rating: Double? = null,
)

@Serializable
data class Meta(
    val poster: String? = null, val backdrop: String? = null, val logo: String? = null, val imdbID: String? = null,
    val overview: String? = null, val rating: Double? = null, val tmdbTitle: String? = null, val year: Int? = null,
    val genres: List<String>? = null, val cast: List<String>? = null, val director: List<String>? = null, val writer: List<String>? = null,
    val country: String? = null, val awards: String? = null, val status: String? = null, val runtime: String? = null,
    val released: String? = null, val episodes: List<EpisodeMeta>? = null, val trailers: List<String>? = null, val version: Int? = null,
) {
    fun episode(season: Int?, number: Int?) = episodes?.firstOrNull { it.season == (season ?: 1) && it.episode == number }
}

/** A video on another device: that device, and its id for the video. */
data class Away(val peer: String, val id: String)

data class Item(
    val id: String, val file: File, val rel: String, val title: String, val year: Int?, val season: Int?, val episode: Int?,
    val kind: Kind, val probe: Probe, val size: Long, val added: Long, val resume: Double, val lastPlayed: Long?, val watched: Boolean,
    /** Set for a video that lives on a paired computer and plays from there (`file` is where it would be here). */
    val away: Away? = null,
) {
    val audioTracks get() = probe.tracks?.filter { it.type == "audio" } ?: emptyList()
    val subTracks get() = probe.tracks?.filter { it.type == "sub" } ?: emptyList()
    /** Same signature = same track layout (typically the same release group / series). */
    val trackSignature get() = md5((probe.tracks ?: emptyList()).joinToString("\n") { "${it.type}:${it.lang.lowercase()}|${it.title.lowercase()}|${it.forced}" })
    val showKey get() = if (kind == Kind.EPISODE) normalize(title) else null
    val metaKey get() = if (kind == Kind.EPISODE) "tv:$showKey" else "movie:${title.lowercase()}|${year ?: ""}"
    val progress get() = if (probe.duration > 0) minOf(1.0, resume / probe.duration) else 0.0
    val inProgress get() = progress > 0.02 && progress < 0.92
    val res: String
        get() {
            val w = probe.width; val h = probe.height
            return if (w >= 3200 || h >= 2000) "4K" else if (w >= 1800 || h >= 1000) "HD" else if (w >= 1200) "720p" else "SD"
        }
    val badges: List<String>
        get() = buildList {
            add(res)
            if (probe.hdr.isNotEmpty()) add(if (probe.hdr == "DV") "DOLBY VISION" else probe.hdr)
            if (probe.bitDepth >= 10) add("${probe.bitDepth}-BIT")
            if (probe.channels >= 6) add(if (probe.channels == 8) "7.1" else "5.1")
        }
    val epLabel get() = "S${season ?: 1} · E${episode ?: 0}"

    companion object {
        private val nonAlnum = Regex("[^a-z0-9]+")
        fun normalize(s: String) = nonAlnum.replace(s.lowercase(), " ").trim()
    }
}

enum class TitleType { MOVIE, SHOW, VIDEO }

/** What the library shows as one tile: a film, a clip, or a show grouping its episodes. */
data class Title(
    val id: String, val type: TitleType, val title: String, val episodes: List<Item>, val item: Item, val meta: Meta?,
    val added: Long, val played: Long?,
) {
    val displayTitle get() = meta?.tmdbTitle ?: title
    val displayYear get() = meta?.year ?: item.year
    val files get() = if (type == TitleType.SHOW) episodes else listOf(item)
    /** What's really on this phone, and whether none of it is. */
    val here get() = files.filter { it.away == null }
    val away get() = here.isEmpty()
    val playLabel
        get() = if (item.inProgress) (if (type == TitleType.SHOW) "Resume ${item.epLabel}" else "Resume")
        else if (type == TitleType.SHOW) "Play ${item.epLabel}" else "Play"
}

fun formatDuration(sec: Double): String {
    val h = sec.toInt() / 3600
    val m = Math.round((sec % 3600) / 60)
    return if (h > 0) "${h}h ${m}m" else "${m}m"
}

fun md5(s: String) = MessageDigest.getInstance("MD5").digest(s.toByteArray()).joinToString("") { "%02x".format(it) }

fun bytesText(n: Long): String = when {
    n >= 1_000_000_000 -> "%.1f GB".format(n / 1e9).replace(".0 GB", " GB")
    n >= 1_000_000 -> "%.0f MB".format(n / 1e6)
    n >= 1_000 -> "%.0f KB".format(n / 1e3)
    else -> "$n bytes"
}

// MARK: Filename parsing (mirrors Parser in Models.swift)

object Parser {
    private fun ci(p: String) = Regex(p, RegexOption.IGNORE_CASE)
    private val leadingGroups = Regex("""^(\[[^\]]*\]\s*)+""")
    private val dotsUnderscores = Regex("""[._]""")
    private val ws = Regex("""\s+""")
    private val sxe = ci("""^(.*?)[\s\-]*\bS(\d{1,2})[\s.]?E(\d{1,3})\b""")
    private val nxn = Regex("""^(.*?)[\s\-]*\b(\d{1,2})x(\d{2,3})\b""")
    private val dashEp = ci("""^(.*?)\s+-\s+(?:E|Ep\.?\s?)?(\d{1,4})(?:v\d)?(?=\s|$|\[|\()""")
    private val yearOnly = Regex("""^(19|20)\d\d$""")
    private val year = Regex("""^(.*?)[\s(\[]+((?:19|20)\d\d)(?:[)\]\s]|$)""")
    private val quality = ci("""\b(2160p|1080p|720p|576p|480p|4k|uhd|web[- ]?dl|webrip|web|bluray|blu-ray|bdrip|brrip|hdtv|dvdrip|remux|x264|x265|h264|h265|hevc|avc|10bit|8bit|hdr10\+?|hdr|dv|dolby|atmos|ddp?5\.1|aac|dts|truehd|proper|repack|extended|unrated|imax|amzn|nf|dsnp|hmax|atvp|multi|dual[- ]audio)\b""")
    val sample = ci("""\bsample\b""")
    private val brackets = Regex("""\[[^\]]*\]|\{[^}]*\}""")
    private val parens = Regex("""\((?!(19|20)\d\d\))[^)]*\)""")
    private val seps = Regex("""[._]+""")
    private val trailingDash = Regex("""\s+-\s*$""")
    private val multiSpace = Regex("""\s{2,}""")
    private val trailingJunk = Regex("""[\s\-–:(\[]+$""")

    fun clean(s: String): String {
        var out = brackets.replace(s, " ")
        out = parens.replace(out, " ")
        out = seps.replace(out, " ")
        out = trailingDash.replace(out, "")
        out = multiSpace.replace(out, " ").trim()
        return trailingJunk.replace(out, "").trim()
    }

    fun parseName(raw: String): Parsed {
        var s = leadingGroups.replace(raw, "")
        if (!s.contains(" ") || s.count { it == '.' } > 2) s = dotsUnderscores.replace(s, " ")
        s = ws.replace(s, " ")
        (sxe.find(s) ?: nxn.find(s))?.let { m ->
            if (m.groupValues[1].trim().isNotEmpty())
                return Parsed(clean(m.groupValues[1]), season = m.groupValues[2].toInt(), episode = m.groupValues[3].toInt(), kind = Kind.EPISODE)
        }
        dashEp.find(s)?.let { m ->
            if (m.groupValues[1].trim().isNotEmpty() && !yearOnly.matches(m.groupValues[2]))
                return Parsed(clean(m.groupValues[1]), season = 1, episode = m.groupValues[2].toInt(), kind = Kind.EPISODE)
        }
        year.find(s)?.let { m ->
            if (m.groupValues[1].trim().isNotEmpty()) return Parsed(clean(m.groupValues[1]), year = m.groupValues[2].toInt(), kind = Kind.MOVIE)
        }
        quality.find(s)?.let { q -> if (q.range.first > 0) return Parsed(clean(s.substring(0, q.range.first)), kind = Kind.MOVIE) }
        val c = clean(s)
        return Parsed(c.ifEmpty { raw }, kind = Kind.VIDEO)
    }

    /** Parses the file name; if that gives nothing useful, tries the release-named parent folder. */
    fun parse(file: File, root: File): Parsed {
        val p = parseName(file.nameWithoutExtension)
        if (p.kind != Kind.VIDEO) return p
        val parent = file.parentFile ?: return p
        if (parent.canonicalFile != root.canonicalFile) {
            val f = parseName(parent.name)
            if (f.kind == Kind.MOVIE) return f
        }
        return p
    }
}
