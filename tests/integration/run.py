#!/usr/bin/env python3
"""Reel's integration tests: the player (IINA / mpv) and Play on TV (go2tv), written once for macOS, Windows and Linux.

Drives a Reel through its test driver (PROTOCOL.md) against generated test videos (tests/make-fixtures.sh) and a fake
DLNA TV (tests/fake-tv/fake_tv.py). Standard library only.

  python3 tests/integration/run.py                      # this platform's Reel; player and TV tests
  python3 tests/integration/run.py --only cast          # just Play on TV (or: --only player)
  python3 tests/integration/run.py --reel "dotnet core/Reel.Cli/bin/Release/net10.0/reel-cli.dll --driver"

On macOS the player tests open IINA (muted, windowed) for about half a minute. Nothing here touches the real
library, settings, player socket or a real TV: the driver runs in a scratch REEL_DATA and casts only to the fake TV.
Needs ffmpeg (fixtures), and go2tv for the TV tests (skipped, and reported, without it).
"""
import argparse, json, os, queue, shutil, socket, subprocess, sys, tempfile, threading, time, urllib.parse, urllib.request

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
IS_MAC, IS_WIN = sys.platform == "darwin", os.name == "nt"


# ---------- the driver ----------

class Reel:
    def __init__(self, cmd, env):
        self.p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                  env=env, text=True, encoding="utf-8", bufsize=1)
        self.replies = queue.Queue()
        self.err = []
        threading.Thread(target=self._read, daemon=True).start()
        threading.Thread(target=lambda: [self.err.append(l) for l in self.p.stderr], daemon=True).start()
        self.n = 0

    def _read(self):
        for line in self.p.stdout:
            line = line.strip()
            if line.startswith("{"):
                self.replies.put(json.loads(line))

    def __call__(self, cmd, timeout=150, **kw):
        self.n += 1
        self.p.stdin.write(json.dumps({"id": self.n, "cmd": cmd, **kw}) + "\n")
        self.p.stdin.flush()
        while True:
            try:
                r = self.replies.get(timeout=timeout)
            except queue.Empty:
                raise AssertionError(f"no reply to {cmd} in {timeout}s. Driver stderr: {''.join(self.err[-20:])}")
            if r.get("id") == self.n:
                return r

    def close(self):
        try:
            self("quit", timeout=10)
        except Exception:
            pass
        try:
            self.p.wait(10)
        except subprocess.TimeoutExpired:
            self.p.kill()


class FakeTV:
    def __init__(self, port):
        self.port = port
        self.base = f"http://127.0.0.1:{port}"
        env = {**os.environ, "HOST_IP": "127.0.0.1", "HTTP_PORT": str(port), "SSDP_PORT": str(port + 1)}
        self.p = subprocess.Popen([sys.executable, os.path.join(ROOT, "tests", "fake-tv", "fake_tv.py")], env=env,
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        until(lambda: self._get("/_state") is not None, 10, "fake TV didn't start")
        self.address = f"127.0.0.1:{port + 1}"          # what Reel is given: SSDP asked directly on this port
        self.location = f"{self.base}/description.xml"

    def _get(self, path):
        try:
            with urllib.request.urlopen(self.base + path, timeout=3) as r:
                return json.loads(r.read())
        except Exception:
            return None

    def post(self, path, body=None):
        req = urllib.request.Request(self.base + path, data=json.dumps(body or {}).encode(), method="POST")
        urllib.request.urlopen(req, timeout=3).read()

    def log(self):
        return self._get("/_log") or []

    def events(self, name):
        return [e for e in self.log() if e.get("event") == name]

    def state(self):
        return self._get("/_state") or {}

    def close(self):
        self.p.kill()


def until(f, secs, what):
    end = time.time() + secs
    last = None
    while time.time() < end:
        last = f()
        if last:
            return last
        time.sleep(0.25)
    raise AssertionError(what() if callable(what) else what)


def free_port():
    s = socket.socket(); s.bind(("127.0.0.1", 0)); p = s.getsockname()[1]; s.close()
    return p


# ---------- tests ----------

RESULTS = []


def test(name):
    def wrap(f):
        f.test_name = name
        return f
    return wrap


class Skip(Exception):
    pass


class Suite:
    def __init__(self, reel, fixtures, tv=None):
        self.r, self.fx, self.tv = reel, fixtures, tv
        self.items = {os.path.basename(i["path"]): i for i in reel("library")["items"]}

    def path(self, name):
        return os.path.join(self.fx, name)

    # --- library ---

    @test("library: every test video is found, with the expected track picks")
    def t_library(self):
        assert len(self.items) >= 10, f"found {len(self.items)} videos"
        dub = self.items["[GroupA] Dub Default Show - 01.mkv"]
        assert (dub["audio"], dub["sub"]) == (2, 2), f"anime dub-default: picked audio {dub['audio']}, subs {dub['sub']}"
        eng = self.items["English Film (1994) 1080p.mkv"]
        assert eng["sub"] is None, "English film should play without subtitles"

    # --- the player (IINA / mpv) ---

    played = False

    def need_player(self):
        if not self.played:
            raise Skip("the player didn't start (see above)")

    @test("player: plays with the chosen audio and subtitles set")
    def t_play(self):
        if display_asleep():
            raise Skip("the Mac's display is asleep, and IINA won't open files until it wakes")
        p = self.path("[GroupA] Dub Default Show - 01.mkv")
        self.r("play", path=p, fromStart=True)
        s = until(lambda: (lambda s: s if s["active"] and s["path"] == p and s["aid"] == 2 and s["sid"] == 2 else None)(self.r("player")),
                  30, f"player never showed the file with aid 2 / sid 2: {self.r('player')}")
        assert s["duration"] > 25, f"duration {s['duration']}"
        Suite.played = True

    @test("player: position advances while playing")
    def t_position(self):
        self.need_player()
        a = self.r("player")["position"]
        time.sleep(2.5)
        b = self.r("player")["position"]
        assert b > a + 1, f"{a} → {b}"

    @test("player: pause and play")
    def t_pause(self):
        self.need_player()
        self.r("player-pause")
        until(lambda: self.r("player")["paused"], 5, "didn't pause")
        self.r("player-pause")
        until(lambda: not self.r("player")["paused"], 5, "didn't resume")

    @test("player: the end marks it watched and starts the next episode")
    def t_next(self):
        self.need_player()
        p1, p2 = self.path("[GroupA] Dub Default Show - 01.mkv"), self.path("[GroupA] Dub Default Show - 02.mkv")
        self.r("player-seek", to=29.0)
        until(lambda: self.r("item", path=p1)["item"]["watched"], 20, "episode 1 never marked watched")
        until(lambda: self.r("player")["path"] == p2, 20, lambda: f"episode 2 didn't start: {self.r('player')}")

    @test("player: stop closes it")
    def t_stop(self):
        self.need_player()
        self.r("player-stop")
        until(lambda: not self.r("player")["active"], 10, "player still active")

    # --- Play on TV (go2tv) ---

    def need_tv(self):
        if not self.tv:
            raise Skip("go2tv isn't installed")

    def cast(self, name, delay=1.0, **cfg):
        self.tv.post("/_reset")
        self.tv.post("/_config", {"start_delay": delay, **cfg})
        assert self.r("cast", path=self.path(name), tv=self.tv.location)["ok"], "cast refused"

    def wait_started(self, secs=40):
        return until(lambda: (lambda s: s if s.get("phase") == "started" else None)(self.r("cast-status")), secs,
                     f"TV never started: {self.r('cast-status')} toasts={self.r('toasts')['toasts'][-3:]}")

    @test("tv: finds the TV at an added address")
    def t_tvs(self):
        self.need_tv()
        tvs = self.r("tvs", addresses=[self.tv.address])["tvs"]
        assert any(t["location"] == self.tv.location and t["name"] == "Fake TV" for t in tvs), f"TVs: {tvs}"

    @test("tv: says it's waiting until the TV starts, then plays and the position advances")
    def t_cast_plays(self):
        self.need_tv()
        self.cast("English Film (1994) 1080p.mkv", delay=4)
        until(lambda: "Waiting for the TV" in self.r("cast-status")["line"] or "loading" in self.r("cast-status")["line"],
              15, f"no waiting line: {self.r('cast-status')}")
        self.wait_started()
        fetched = self.tv.events("fetch")
        assert any(f.get("what") == "media" and f.get("status") in (200, 206) for f in fetched), f"TV couldn't fetch the video: {fetched}"
        a = self.r("cast-status")["position"]; time.sleep(4.5); b = self.r("cast-status")["position"]
        assert b > a, f"position {a} → {b}"
        assert "Playing" in self.r("cast-status")["line"]

    @test("tv: pause, play and skip reach the TV")
    def t_cast_controls(self):
        self.need_tv()
        self.r("cast-pause")
        until(lambda: self.r("cast-status")["state"] == "PAUSED_PLAYBACK", 10, lambda: f"not paused: {self.r('cast-status')}")
        self.r("cast-pause")
        until(lambda: self.r("cast-status")["state"] == "PLAYING", 10, lambda: f"not playing again: {self.r('cast-status')}")
        before = self.tv.state().get("position", 0)
        self.r("cast-skip", forward=False)
        until(lambda: self.tv.events("seek"), 10, "no seek reached the TV")
        assert self.tv.state().get("position", 99) < before + 1, "back 10 didn't go back"

    @test("tv: stop stops the TV and ends the cast")
    def t_cast_stop(self):
        self.need_tv()
        self.r("cast-stop")
        until(lambda: not self.r("cast-status")["active"], 10, "cast still active")
        until(lambda: self.tv.state().get("transport") in ("STOPPED", "NO_MEDIA_PRESENT"), 10, lambda: f"TV still {self.tv.state().get('transport')}")

    @test("tv: Japanese audio and plain-text English subtitles for anime")
    def t_cast_anime(self):
        self.need_tv()
        name = "[GroupA] Dub Default Show - 01.mkv"
        self.cast(name)
        self.wait_started()
        subs = [f for f in self.tv.events("fetch") if f.get("what") == "subtitles"]
        assert subs and subs[0].get("text"), f"TV got no subtitles: {self.tv.events('fetch')}"
        assert "subtitle" in subs[0]["text"] and "<font" not in subs[0]["text"], f"subtitles not plain text: {subs[0]['text']!r}"
        st = self.r("cast-status")
        uri = self.tv.events("set_uri")[0]["uri"]
        if st["note"]:
            # No clone possible on this file system: the bar must say how to get Japanese.
            assert "Japanese" in st["note"], st["note"]
            print(f"      (no clone here; the bar says: {st['note']})")
        else:
            # The TV was given a clone with Japanese as the default track, under the film's own name.
            assert urllib.parse.unquote(uri).endswith(name), f"TV was sent {uri}"
            print("      (cast from a clone with Japanese as the default)")
        self.r("cast-stop")
        until(lambda: not self.r("cast-status")["active"], 10, "cast still active")

    @test("tv: resumes where the player left off")
    def t_cast_resume(self):
        self.need_tv()
        name = "Foreign Default Subs (2025) 1080p.mkv"
        assert self.r("set-resume", path=self.path(name), seconds=12.0)["ok"], "couldn't set a resume point"
        self.cast(name)
        self.wait_started()
        seeks = until(lambda: self.tv.events("seek"), 10, "no resume seek reached the TV")
        assert abs(seeks[0]["target"] - 12) <= 1, f"resumed at {seeks[0]['target']}"
        self.r("cast-stop")
        until(lambda: not self.r("cast-status")["active"], 10, "cast still active")

    @test("tv: Stop on the TV's remote ends the cast")
    def t_cast_remote_stop(self):
        self.need_tv()
        self.cast("English Film (1994) 1080p.mkv")
        self.wait_started()
        self.tv.post("/_remote_stop")
        until(lambda: not self.r("cast-status")["active"], 15, lambda: f"cast still active: {self.r('cast-status')}")

    @test("tv: playing to the end marks it watched")
    def t_cast_watched(self):
        self.need_tv()
        name = "Korean Film (2024) 2160p.mp4"
        self.r("set-resume", path=self.path(name), seconds=24.0)   # resume near the end, then let it play out
        self.cast(name)
        self.wait_started()
        until(lambda: self.r("item", path=self.path(name))["item"]["watched"], 45, lambda: f"never marked watched: TV events {[(e['event'], e.get('target', e.get('position'))) for e in self.tv.log()]}; now {self.r('cast-status')}; TV state {self.tv.state()}")
        until(lambda: not self.r("cast-status")["active"], 20, "cast didn't end with the video")

    @test("tv: a file the TV refuses says so, and the cast ends")
    def t_cast_reject(self):
        self.need_tv()
        before = len(self.r("toasts")["toasts"])
        self.cast("English Film (1994) 1080p.mkv", reject=True)
        until(lambda: not self.r("cast-status")["active"], 30, lambda: f"cast still active: {self.r('cast-status')}")
        new = self.r("toasts")["toasts"][before:]
        assert any("couldn’t play" in t or "didn’t start" in t for t in new), f"no message: {new}"

    @test("tv: an unreachable TV says so")
    def t_cast_unreachable(self):
        self.need_tv()
        before = len(self.r("toasts")["toasts"])
        self.tv.post("/_reset")
        self.tv.post("/_config", {"silent": True})
        self.r("cast", path=self.path("English Film (1994) 1080p.mkv"), tv=self.tv.location)
        until(lambda: not self.r("cast-status")["active"], 40, lambda: f"cast still active: {self.r('cast-status')}")
        new = self.r("toasts")["toasts"][before:]
        assert any("didn’t start" in t or "Lost touch" in t for t in new), f"no message: {new}"
        self.tv.post("/_reset")

    @test("tv: a second cast replaces the first")
    def t_cast_twice(self):
        self.need_tv()
        self.cast("English Film (1994) 1080p.mkv")
        self.wait_started()
        self.tv.post("/_config", {"start_delay": 1})
        self.r("cast", path=self.path("Foreign Default Subs (2025) 1080p.mkv"), tv=self.tv.location)
        until(lambda: any("Foreign Default Subs" in urllib.parse.unquote(e["uri"]) for e in self.tv.events("set_uri")), 30,
              f"second video never reached the TV: {self.tv.events('set_uri')}")
        self.wait_started()
        self.r("cast-stop")
        until(lambda: not self.r("cast-status")["active"], 10, "cast still active")


PLAYER = ["t_library", "t_play", "t_position", "t_pause", "t_next", "t_stop"]
CAST = ["t_tvs", "t_cast_plays", "t_cast_controls", "t_cast_stop", "t_cast_anime", "t_cast_resume",
        "t_cast_remote_stop", "t_cast_watched", "t_cast_reject", "t_cast_unreachable", "t_cast_twice"]


def display_asleep():
    """IINA doesn't open files while the Mac's display sleeps (or before anyone logs in), so the player tests can't run."""
    if not IS_MAC:
        return False
    try:
        import ctypes
        cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
        cg.CGMainDisplayID.restype = ctypes.c_uint32
        cg.CGDisplayIsAsleep.argtypes = [ctypes.c_uint32]
        return bool(cg.CGDisplayIsAsleep(cg.CGMainDisplayID()))
    except Exception:
        return False


def default_reel():
    if IS_MAC:
        exe = os.path.join(ROOT, "macos", ".build", "release", "Reel")
        if not os.path.exists(exe):
            subprocess.run(["swift", "build", "-c", "release"], cwd=os.path.join(ROOT, "macos"), check=True)
        return [exe, "--driver"]
    dll = os.path.join(ROOT, "core", "Reel.Cli", "bin", "Release", "net10.0", "reel-cli.dll")
    subprocess.run(["dotnet", "build", os.path.join(ROOT, "core", "Reel.Cli"), "-c", "Release", "-v", "q", "-nologo"], check=True)
    return ["dotnet", dll, "--driver"]


def main():
    import urllib.parse  # noqa: F401  (used in tests)
    ap = argparse.ArgumentParser()
    ap.add_argument("--reel", help="driver command (default: this platform's Reel)")
    ap.add_argument("--only", choices=["player", "cast"])
    args = ap.parse_args()

    fixtures = os.path.join(ROOT, "tests", ".fixtures")
    print("Making test videos…")
    subprocess.run(["bash", os.path.join(ROOT, "tests", "make-fixtures.sh"), fixtures], check=True, stdout=subprocess.DEVNULL)
    data = tempfile.mkdtemp(prefix="reel-it-")
    env = {**os.environ, "REEL_DATA": data, "REEL_DIRS": fixtures,
           "REEL_PLAYER_ARGS": "--mpv-mute=yes" if IS_MAC else "--vo=null --ao=null --force-window=no"}
    if IS_MAC:
        env["REEL_WATCH_LATER"] = os.path.join(data, "watch_later")
    cmd = args.reel.split() if args.reel else default_reel()
    reel = Reel(cmd, env)
    hello = reel("hello")
    assert hello["ok"], hello
    tv = FakeTV(free_port()) if hello.get("go2tv") and args.only != "player" else None
    print(f"Reel on {hello['platform']}, player {hello['player']}, go2tv {hello.get('go2tv') or 'not installed'}\n")

    names = (PLAYER if args.only != "cast" else ["t_library"]) + (CAST if args.only != "player" else [])
    failed = skipped = 0
    try:
        s = Suite(reel, fixtures, tv)
        for n in names:
            f = getattr(s, n)
            t0 = time.time()
            try:
                f()
                print(f"PASS  {f.test_name}  ({time.time() - t0:.1f}s)")
            except Skip as e:
                skipped += 1
                print(f"SKIP  {f.test_name}: {e}")
            except Exception as e:
                failed += 1
                print(f"FAIL  {f.test_name}\n      {e}")
    finally:
        reel.close()
        if tv:
            tv.close()
        shutil.rmtree(data, ignore_errors=True)
    print(f"\n{len(names) - failed - skipped} passed, {failed} failed, {skipped} skipped ({hello['platform']})")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    import urllib.parse
    main()
