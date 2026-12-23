package minicine

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull

class CoreTest {
    @Test fun names() {
        fun p(s: String) = Parser.parseName(s)
        assertEquals(Parsed("Show Name", season = 1, episode = 5, kind = Kind.EPISODE), p("Show.Name.S01E05.1080p.WEB.x265"))
        assertEquals(Parsed("Show Name", season = 1, episode = 5, kind = Kind.EPISODE), p("[Group] Show Name - 05 [1080p]"))
        assertEquals(Parsed("Dual Opus Show", season = 1, episode = 1, kind = Kind.EPISODE), p("[GroupB] Dual Opus Show - S01E01"))
        assertEquals(Parsed("English Film", year = 1994, kind = Kind.MOVIE), p("English Film (1994) 1080p"))
        assertEquals(Parsed("Blade Runner", year = 1982, kind = Kind.MOVIE), p("Blade.Runner.1982.2160p.UHD.BluRay.x265"))
        assertEquals(Parsed("The Show Of Things", season = 1, episode = 7, kind = Kind.EPISODE), p("[site.net].The.Show.Of.Things.EP07.[ENG.SUBS].[TAG]"))
        assertEquals(Kind.VIDEO, p("IMG_1234").kind)
        assertEquals(Parsed("Film Title", kind = Kind.MOVIE), p("Film Title 1080p WEB-DL"))
    }

    /** tests/names.txt: the same made-up files and readings the Mac and C# checks use. */
    @Test fun names_file() {
        val txt = generateSequence(File("").absoluteFile) { it.parentFile }.map { File(it, "tests/names.txt") }.first { it.exists() }
        val root = File("/library")
        val cases = txt.readLines().filter { it.isNotBlank() && !it.startsWith("#") }.map { it.split('\t') }
        val got = Parser.parseAll(cases.map { File(root, it[0]) to it[1].toDouble() * 60 }, root)
        val wrong = cases.zip(got).mapNotNull { (c, p0) ->
            val p = if (p0.kind == Kind.MOVIE && p0.year == null && c[1].toDouble() < 40) p0.copy(kind = Kind.VIDEO) else p0
            if (Parser.describe(p) != c[2]) "${c[0]}: expected ${c[2]}, got ${Parser.describe(p)}" else null
        }
        assertEquals(emptyList(), wrong)
    }

    @Test fun matches() {
        assertEquals(1, Cinemeta.chooseMatch(listOf("Sister Show OVA" to 2011, "Sister Show" to 2010), "Sister Show", null, true))
        assertEquals(0, Cinemeta.chooseMatch(listOf("Sister Show OVA" to 2011, "Sister Show" to 2010), "Sister Show OVA", null, true))
        assertEquals(0, Cinemeta.chooseMatch(listOf("Attack on Titan" to 2013), "Shingeki no Kyojin", null, true))
    }

    private fun track(type: String, n: Int, lang: String, title: String = "", default: Boolean = false, forced: Boolean = false) =
        Track(type, n, lang, title, if (type == "audio") "aac" else "subrip", 2, default, forced)

    private fun item(tracks: List<Track>) = Item("id", File("/x/a.mkv"), "a.mkv", "A", null, 1, 1, Kind.EPISODE,
        Probe(1500.0, 1920, 1080, "hevc", 10, "", 2, emptyList(), 0, tracks), 1, 0, 0.0, null, false)

    @Test fun animeDubDefault() {
        val it = item(listOf(track("audio", 1, "eng", default = true), track("audio", 2, "jpn"),
            track("sub", 1, "eng", "Forced", default = true, forced = true), track("sub", 2, "eng", "Full")))
        val r = TrackPicker.choose(it, null, null).resolved(it)
        assertEquals(2 to 2, r.first?.n to r.second?.n)
    }

    @Test fun englishPlaysAsIs() {
        val it = item(listOf(track("audio", 1, "eng", default = true), track("sub", 1, "eng")))
        val c = TrackPicker.choose(it, null, null)
        assertEquals(TrackSource.FILE_DEFAULT, c.source)
        assertNull(c.resolved(it).second)
    }

    @Test fun signatureMatchesSwift() {
        // md5("audio:jpn|main|false\nsub:eng|full|false"), as Item.trackSignature computes it on the Mac.
        val it = item(listOf(track("audio", 1, "JPN", "Main"), track("sub", 1, "eng", "Full")))
        assertEquals(md5("audio:jpn|main|false\nsub:eng|full|false"), it.trackSignature)
    }

    @Test fun codes() {
        val code = Wire.newCode()
        assertEquals(16, code.length)
        assertEquals(code, Wire.normalize("minicine-pair:" + Wire.pretty(code).lowercase()))
        assertNull(Wire.normalize("hello"))
        assertNull(Wire.safe("../x")); assertNull(Wire.safe(".hidden")); assertNotNull(Wire.safe("Film (1994).mkv"))
    }

    @Test fun hkdfVector() {
        // RFC 5869 test case 1, first 32 bytes.
        fun hex(s: String) = s.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
        val okm = hkdf(hex("0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b"), hex("000102030405060708090a0b0c"), hex("f0f1f2f3f4f5f6f7f8f9"))
        assertEquals("3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf", okm.joinToString("") { "%02x".format(it) })
    }

    private fun hkdf(ikm: ByteArray, salt: ByteArray, info: ByteArray) = Wire.derive(ikm, salt, info)
}
