// Reel: a poster-wall browser for local video folders. Playback is handed to IINA (mpv),
// which handles 10-bit / HEVC / HDR / Dolby Vision / MKV natively.
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readdirSync, statSync, watch } from "node:fs";
import { homedir } from "node:os";
import { basename, dirname, extname, join } from "node:path";

const HOME = homedir();
const PORT = Number(process.env.REEL_PORT ?? 7477);
const ROOTS = (process.env.REEL_DIRS ?? `${HOME}/Downloads`).split(":").filter((d) => existsSync(d));
const DATA = join(HOME, "Library/Application Support/Reel");
const THUMBS = join(DATA, "thumbs");
const ART = join(DATA, "art");
const CACHE_FILE = join(DATA, "cache.json");
const STATE_FILE = join(DATA, "state.json");
const IINA_CLI = "/Applications/IINA.app/Contents/MacOS/iina-cli";
const WATCH_LATER = join(HOME, "Library/Application Support/com.colliderli.iina/watch_later");
const VIDEO_EXT = new Set([".mkv", ".mp4", ".m4v", ".mov", ".avi", ".webm", ".ts", ".m2ts", ".wmv", ".flv"]);
const SKIP_DIRS = /\.(rtfd|app|photoslibrary|fcpbundle|imovielibrary|tvlibrary|bundle)$|^(node_modules|\.git|\.Trash)$/i;
const MIN_SECONDS = 30;
const PUBLIC = join(import.meta.dir, "public");

for (const d of [DATA, THUMBS, ART]) mkdirSync(d, { recursive: true });

// ---------- types ----------
type Probe = {
  duration: number; width: number; height: number; codec: string; bitDepth: number;
  hdr: "" | "HDR10" | "HLG" | "DV"; channels: number; audioLangs: string[]; subs: number;
};
type Parsed = { title: string; year?: number; season?: number; episode?: number; kind: "movie" | "episode" | "video" };
type Item = Parsed & Probe & {
  id: string; path: string; file: string; size: number; mtime: number;
  resume: number; progress: number; lastPlayed?: number; showKey?: string;
};
type Meta = { poster?: string; backdrop?: string; overview?: string; rating?: number; tmdbTitle?: string; year?: number; genres?: string[] };

// ---------- persistence ----------
const cache: { probes: Record<string, Probe>; meta: Record<string, Meta | null> } =
  existsSync(CACHE_FILE) ? await Bun.file(CACHE_FILE).json() : { probes: {}, meta: {} };
const state: { played: Record<string, number> } = existsSync(STATE_FILE) ? await Bun.file(STATE_FILE).json() : { played: {} };
let saveTimer: Timer | undefined;
const save = () => {
  clearTimeout(saveTimer);
  saveTimer = setTimeout(() => {
    Bun.write(CACHE_FILE, JSON.stringify(cache));
    Bun.write(STATE_FILE, JSON.stringify(state));
  }, 500);
};

const md5 = (s: string) => createHash("md5").update(s).digest("hex");
const idFor = (path: string) => md5(path).slice(0, 16);

// ---------- filename parsing ----------
const QUALITY = /\b(2160p|1080p|720p|576p|480p|4k|uhd|web[- ]?dl|webrip|web|bluray|blu-ray|bdrip|brrip|hdtv|dvdrip|remux|x264|x265|h264|h265|hevc|avc|10bit|8bit|hdr10\+?|hdr|dv|dolby|atmos|ddp?5\.1|aac|dts|truehd|proper|repack|extended|unrated|imax|amzn|nf|dsnp|hmax|atvp|multi|dual[- ]audio)\b/i;

function clean(s: string) {
  return s
    .replace(/\[[^\]]*\]|\{[^}]*\}/g, " ")
    .replace(/\((?!(19|20)\d\d\))[^)]*\)/g, " ")
    .replace(/[._]+/g, " ")
    .replace(/\s+-\s*$/, "")
    .replace(/\s{2,}/g, " ")
    .trim()
    .replace(/[\s\-–:(\[]+$/, "")
    .trim();
}

function parseName(raw: string): Parsed {
  let s = raw.replace(/^(\[[^\]]*\]\s*)+/, "");             // leading [Group]
  if (!/\s/.test(s) || (s.match(/\./g)?.length ?? 0) > 2) s = s.replace(/[._]/g, " ");
  s = s.replace(/\s+/g, " ");

  let m = s.match(/^(.*?)[\s\-]*\bS(\d{1,2})[\s.]?E(\d{1,3})\b/i) ?? s.match(/^(.*?)[\s\-]*\b(\d{1,2})x(\d{2,3})\b/);
  if (m && m[1].trim()) return { title: clean(m[1]), season: +m[2], episode: +m[3], kind: "episode" };
  m = s.match(/^(.*?)\s+-\s+(?:E|Ep\.?\s?)?(\d{1,4})(?:v\d)?(?=\s|$|\[|\()/i);
  if (m && m[1].trim() && !/^(19|20)\d\d$/.test(m[2])) return { title: clean(m[1]), season: 1, episode: +m[2], kind: "episode" };
  m = s.match(/^(.*?)[\s(\[]+((?:19|20)\d\d)(?:[)\]\s]|$)/);
  if (m && m[1].trim()) return { title: clean(m[1]), year: +m[2], kind: "movie" };
  const q = s.search(QUALITY);
  if (q > 0) return { title: clean(s.slice(0, q)), kind: "movie" };
  return { title: clean(s) || raw, kind: "video" };
}

function parse(path: string): Parsed {
  const p = parseName(basename(path, extname(path)));
  if (p.kind !== "video") return p;
  // Weak filename: fall back to the parent folder if it looks like a release name.
  const parent = basename(dirname(path));
  if (!ROOTS.includes(dirname(path))) {
    const f = parseName(parent);
    if (f.kind === "movie") return f;
  }
  return p;
}

// ---------- probing ----------
async function run(cmd: string[], timeoutMs = 60_000) {
  const proc = Bun.spawn(cmd, { stdout: "pipe", stderr: "ignore" });
  const t = setTimeout(() => proc.kill(), timeoutMs);
  const out = await new Response(proc.stdout).text();
  await proc.exited;
  clearTimeout(t);
  return { out, code: proc.exitCode };
}

async function probe(path: string): Promise<Probe | null> {
  const { out } = await run(["ffprobe", "-v", "error", "-show_streams", "-show_format", "-of", "json", path]);
  try {
    const j = JSON.parse(out);
    const v = j.streams.find((s: any) => s.codec_type === "video" && !s.disposition?.attached_pic);
    if (!v) return null;
    const a = j.streams.filter((s: any) => s.codec_type === "audio");
    const dv = (v.side_data_list ?? []).some((d: any) => /dovi|dolby vision/i.test(d.side_data_type ?? "")) || /dvh|dvhe/i.test(v.codec_tag_string ?? "");
    const trc = v.color_transfer ?? "";
    const depth = Number(v.bits_per_raw_sample) || (/10|12/.test(v.pix_fmt ?? "") ? (/12/.test(v.pix_fmt) ? 12 : 10) : 8);
    return {
      duration: Number(j.format?.duration ?? v.duration ?? 0),
      width: v.width ?? 0, height: v.height ?? 0,
      codec: v.codec_name ?? "",
      bitDepth: depth,
      hdr: dv ? "DV" : trc === "smpte2084" ? "HDR10" : trc === "arib-std-b67" ? "HLG" : "",
      channels: Math.max(0, ...a.map((s: any) => s.channels ?? 0)),
      audioLangs: [...new Set(a.map((s: any) => s.tags?.language).filter(Boolean))] as string[],
      subs: j.streams.filter((s: any) => s.codec_type === "subtitle").length,
    };
  } catch {
    return null;
  }
}

// ---------- IINA resume points ----------
function resumeFor(path: string): number {
  const f = join(WATCH_LATER, md5(path).toUpperCase());
  if (!existsSync(f)) return 0;
  try {
    const m = require("node:fs").readFileSync(f, "utf8").match(/^start=([\d.]+)/m);
    return m ? Number(m[1]) : 0;
  } catch {
    return 0;
  }
}

// ---------- scanning ----------
function walk(dir: string, depth: number, out: string[]) {
  if (depth > 5) return;
  let entries;
  try { entries = readdirSync(dir, { withFileTypes: true }); } catch { return; }
  for (const e of entries) {
    if (e.name.startsWith(".")) continue;
    const p = join(dir, e.name);
    if (e.isDirectory()) { if (!SKIP_DIRS.test(e.name)) walk(p, depth + 1, out); }
    else if (VIDEO_EXT.has(extname(e.name).toLowerCase()) && !/\bsample\b/i.test(e.name)) out.push(p);
  }
}

let items: Item[] = [];
let scanning: Promise<void> | null = null;
let scanProgress = { done: 0, total: 0 };

async function scan() {
  const paths: string[] = [];
  for (const r of ROOTS) walk(r, 0, paths);
  scanProgress = { done: 0, total: paths.length };
  const next: Item[] = [];
  const queue = [...paths];
  await Promise.all(Array.from({ length: 4 }, async () => {
    for (let path = queue.shift(); path; path = queue.shift()) {
      const st = statSync(path, { throwIfNoEntry: false });
      scanProgress.done++;
      if (!st) continue;
      const key = `${path}|${st.size}|${st.mtimeMs}`;
      let pr = cache.probes[key];
      if (!pr) { const p = await probe(path); if (!p) continue; pr = cache.probes[key] = p; save(); }
      if (pr.duration < MIN_SECONDS) continue;
      const parsed = parse(path);
      // No year and short: a clip, not a film.
      if (parsed.kind === "movie" && !parsed.year && pr.duration < 40 * 60) parsed.kind = "video";
      const id = idFor(path);
      const resume = resumeFor(path);
      next.push({
        ...parsed, ...pr, id, path, file: basename(path), size: st.size, mtime: st.birthtimeMs || st.mtimeMs,
        resume, progress: pr.duration ? Math.min(1, resume / pr.duration) : 0,
        lastPlayed: state.played[id],
        showKey: parsed.kind === "episode" ? parsed.title.toLowerCase().replace(/[^a-z0-9]+/g, " ").trim() : undefined,
      });
    }
  }));
  items = next;
  // Fetch artwork in the background; the UI polls and picks it up.
  fetchAllMeta();
}

function ensureScan() {
  if (!scanning) scanning = scan().finally(() => { scanning = null; });
  return scanning;
}

// Rescan when files appear/disappear (debounced).
let watchTimer: Timer | undefined;
for (const r of ROOTS) {
  try {
    watch(r, { recursive: true }, (_e, f) => {
      if (f && !VIDEO_EXT.has(extname(String(f)).toLowerCase())) return;
      clearTimeout(watchTimer);
      watchTimer = setTimeout(ensureScan, 3000);
    });
  } catch {}
}

// ---------- thumbnails (mpv tone-maps HDR/DV correctly; ffmpeg alone washes it out) ----------
const thumbJobs = new Map<string, Promise<string | null>>();
let thumbActive = 0;
const thumbWaiters: (() => void)[] = [];
async function thumbnail(item: Item): Promise<string | null> {
  const out = join(THUMBS, `${item.id}.jpg`);
  if (existsSync(out)) return out;
  if (thumbJobs.has(item.id)) return thumbJobs.get(item.id)!;
  const job = (async () => {
    if (thumbActive >= 2) await new Promise<void>((r) => thumbWaiters.push(r));
    thumbActive++;
    try {
      const dir = join(THUMBS, `tmp-${item.id}`);
      mkdirSync(dir, { recursive: true });
      const at = Math.max(5, item.duration * (item.kind === "episode" ? 0.3 : 0.18));
      await run(["mpv", "--no-config", "--really-quiet", `--start=${at.toFixed(1)}`, "--frames=1", "--sid=no", "--aid=no",
        "--vo=image", "--vo-image-format=jpg", "--vo-image-jpeg-quality=85", `--vo-image-outdir=${dir}`,
        "--vf=scale=960:-2", item.path], 90_000);
      const f = join(dir, "00000001.jpg");
      if (existsSync(f)) { require("node:fs").renameSync(f, out); }
      else {
        // Fallback for files mpv won't grab (or truncated files whose real length is shorter
        // than the header claims): ffmpeg, then a frame near the start.
        for (const t of [at, 3]) {
          await run(["ffmpeg", "-v", "error", "-y", "-ss", t.toFixed(1), "-i", item.path, "-frames:v", "1", "-update", "1",
            "-vf", "scale=960:-2:out_range=full,format=yuvj420p", "-q:v", "3", out], 90_000);
          if (existsSync(out)) break;
        }
      }
      require("node:fs").rmSync(dir, { recursive: true, force: true });
      return existsSync(out) ? out : null;
    } finally {
      thumbActive--;
      thumbWaiters.shift()?.();
      thumbJobs.delete(item.id);
    }
  })();
  thumbJobs.set(item.id, job);
  return job;
}

// ---------- optional TMDB artwork ----------
let tmdbKey = process.env.TMDB_API_KEY ?? "";
if (!tmdbKey) {
  try {
    const r = await run(["/opt/homebrew/bin/doppler", "secrets", "get", "TMDB_API_KEY", "--plain",
      "--project", "personal", "--config", "prd"], 10_000);
    if (r.code === 0) tmdbKey = r.out.trim();
  } catch {}
}
const metaKey = (it: Item) => it.kind === "episode" ? `tv:${it.showKey}` : `movie:${it.title.toLowerCase()}|${it.year ?? ""}`;

async function tmdb(path: string, params: Record<string, string>) {
  const url = new URL(`https://api.themoviedb.org/3${path}`);
  for (const [k, v] of Object.entries(params)) url.searchParams.set(k, v);
  const headers: Record<string, string> = {};
  if (tmdbKey.length > 40) headers.Authorization = `Bearer ${tmdbKey}`; else url.searchParams.set("api_key", tmdbKey);
  const r = await fetch(url, { headers });
  if (!r.ok) throw new Error(`tmdb ${r.status}`);
  return r.json() as Promise<any>;
}

async function saveImage(path: string | null | undefined, size: string, name: string) {
  if (!path) return undefined;
  const f = join(ART, `${name}.jpg`);
  if (!existsSync(f)) {
    const r = await fetch(`https://image.tmdb.org/t/p/${size}${path}`);
    if (!r.ok) return undefined;
    await Bun.write(f, await r.arrayBuffer());
  }
  return `/art/${name}.jpg`;
}

let metaRunning = false;
async function fetchAllMeta() {
  if (!tmdbKey || metaRunning) return;
  metaRunning = true;
  try {
    const seen = new Set<string>();
    for (const it of items) {
      if (it.kind === "video") continue;
      const k = metaKey(it);
      if (seen.has(k) || k in cache.meta) continue;
      seen.add(k);
      try {
        const tv = it.kind === "episode";
        const params: Record<string, string> = { query: it.title };
        if (it.year) params[tv ? "first_air_date_year" : "year"] = String(it.year);
        const res = (await tmdb(tv ? "/search/tv" : "/search/movie", params)).results?.[0];
        if (!res) { cache.meta[k] = null; save(); continue; }
        const name = md5(k).slice(0, 12);
        const genres = (await tmdb(`/${tv ? "tv" : "movie"}/${res.id}`, {})).genres?.map((g: any) => g.name) ?? [];
        cache.meta[k] = {
          tmdbTitle: res.title ?? res.name,
          year: Number((res.release_date ?? res.first_air_date ?? "").slice(0, 4)) || undefined,
          overview: res.overview,
          rating: res.vote_average,
          genres,
          poster: await saveImage(res.poster_path, "w500", `${name}-p`),
          backdrop: await saveImage(res.backdrop_path, "w1280", `${name}-b`),
        };
        save();
      } catch (e) {
        console.error("tmdb", it.title, e);
      }
    }
  } finally {
    metaRunning = false;
  }
}

// ---------- API ----------
function libraryPayload() {
  return {
    scanning: !!scanning, progress: scanProgress, tmdb: !!tmdbKey, roots: ROOTS,
    items: items.map((it) => {
      const meta = cache.meta[metaKey(it)] ?? undefined;
      return {
        ...it, path: undefined, folder: dirname(it.path).replace(HOME, "~"),
        resume: resumeFor(it.path), lastPlayed: state.played[it.id], meta,
      };
    }).map((it) => ({ ...it, progress: it.duration ? Math.min(1, it.resume / it.duration) : 0 })),
  };
}

const byId = (id: string) => items.find((i) => i.id === id);

Bun.serve({
  port: PORT,
  hostname: "127.0.0.1",
  idleTimeout: 120,
  routes: {
    "/": () => new Response(Bun.file(join(PUBLIC, "index.html"))),
    "/api/library": async (req) => {
      const url = new URL(req.url);
      if (url.searchParams.has("refresh") || !items.length) {
        const p = ensureScan();
        if (!items.length) await p;
      }
      return Response.json(libraryPayload());
    },
    "/api/play/:id": {
      POST: async (req) => {
        const it = byId(req.params.id);
        if (!it) return new Response("not found", { status: 404 });
        const { fromStart } = await req.json().catch(() => ({}));
        const args = [IINA_CLI, "--no-stdin", "--mpv-fs=yes"];
        if (fromStart) args.push("--mpv-start=0");
        Bun.spawn([...args, it.path], { stdout: "ignore", stderr: "ignore" }).unref();
        state.played[it.id] = Date.now();
        save();
        return Response.json({ ok: true });
      },
    },
    "/api/reveal/:id": {
      POST: (req) => {
        const it = byId(req.params.id);
        if (!it) return new Response("not found", { status: 404 });
        Bun.spawn(["open", "-R", it.path]).unref();
        return Response.json({ ok: true });
      },
    },
    "/thumb/:id": async (req) => {
      const it = byId(req.params.id);
      if (!it) return new Response("not found", { status: 404 });
      const f = await thumbnail(it);
      return f ? new Response(Bun.file(f), { headers: { "Cache-Control": "max-age=86400" } }) : new Response("no thumb", { status: 404 });
    },
    "/art/:name": (req) => {
      const name = basename(req.params.name);
      const f = join(ART, name);
      return existsSync(f) ? new Response(Bun.file(f), { headers: { "Cache-Control": "max-age=604800" } }) : new Response("", { status: 404 });
    },
  },
  fetch: (req) => {
    const p = new URL(req.url).pathname;
    const f = join(PUBLIC, basename(p));
    return existsSync(f) ? new Response(Bun.file(f)) : new Response("not found", { status: 404 });
  },
});

console.log(`Reel on http://localhost:${PORT} — watching ${ROOTS.join(", ")}${tmdbKey ? " (TMDB artwork on)" : ""}`);
ensureScan();
