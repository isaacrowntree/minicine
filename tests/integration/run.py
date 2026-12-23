#!/usr/bin/env python3
"""Minicine's integration tests: the player, Play on TV (go2tv) and moving videos between devices, written once for
macOS, Windows, Linux, the iPhone app and the Android app.

Drives a Minicine through its test driver (PROTOCOL.md) against generated test videos (tests/make-fixtures.sh) and a fake
DLNA TV (tests/fake-tv/fake_tv.py). Standard library only.

  python3 tests/integration/run.py                      # this platform's Minicine; player and TV tests
  python3 tests/integration/run.py --only cast          # just Play on TV (or: --only player)
  python3 tests/integration/run.py --minicine "dotnet core/Minicine.Cli/bin/Release/net10.0/minicine-cli.dll --driver"
  python3 tests/integration/run.py --minicine ios           # the iPhone app in the booted Simulator (ios/build.sh sim first)
  python3 tests/integration/run.py --minicine android       # the Android app on the running emulator (android/build.sh first)

The phone apps run the same player tests, then pass videos to and from a Mac Minicine in both directions. They work in
a scratch library inside the app (PROTOCOL.md), which is removed afterwards.

On macOS the player tests open IINA (muted, windowed) for about half a minute. Nothing here touches the real
library, settings, player socket or a real TV: the driver runs in a scratch MINICINE_DATA and casts only to the fake TV.
Needs ffmpeg (fixtures), and go2tv for the TV tests (skipped, and reported, without it).
"""
import argparse, json, os, queue, shlex, shutil, socket, subprocess, sys, tempfile, threading, time, urllib.parse, urllib.request

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
IS_MAC, IS_WIN = sys.platform == "darwin", os.name == "nt"


# ---------- the driver ----------

class HostFiles:
    """The files of a Minicine that runs on this computer (the iPhone Simulator included)."""
    def read(self, p): return open(p, "rb").read()
    def write(self, p, data): open(p, "wb").write(data)
    def exists(self, p): return os.path.exists(p)
    def size(self, p): return os.path.getsize(p)
    def mtime(self, p): return os.path.getmtime(p)


class Minicine:
    fs = HostFiles()
    link = None         # set when the two Minicines can't find each other by themselves (the Android emulator)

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


class Remote(Minicine):
    """A phone app's driver: the same JSON lines, over a local TCP port."""
    def __init__(self, port, fs=None, link=None):
        end = time.time() + 60
        while True:
            try:
                self.s = socket.create_connection(("127.0.0.1", port), timeout=2)
                self.s.settimeout(None)
                self.f = self.s.makefile("rw", encoding="utf-8", newline="\n")
                self.n = 0
                self.replies = None
                self.fs, self.link = fs or HostFiles(), link
                if self._ask("hello", 5).get("ok"):
                    return
            except (OSError, AssertionError, ValueError):
                pass
            if time.time() > end:
                raise AssertionError("the phone app's test driver never answered. Is a debug build installed?")
            time.sleep(0.5)

    def _ask(self, cmd, timeout, **kw):
        self.n += 1
        self.s.settimeout(timeout)
        try:
            self.f.write(json.dumps({"id": self.n, "cmd": cmd, **kw}) + "\n")
            self.f.flush()
            while True:
                line = self.f.readline()
                if not line:
                    raise AssertionError(f"the app closed the connection during {cmd}")
                r = json.loads(line)
                if r.get("id") == self.n:
                    return r
        except socket.timeout:
            raise AssertionError(f"no reply to {cmd} in {timeout}s")

    def __call__(self, cmd, timeout=150, **kw):
        return self._ask(cmd, timeout, **kw)

    def close(self):
        try:
            self("quit", timeout=10)
            self.s.close()
        except Exception:
            pass


def sh(*cmd, check=True, **kw):
    r = subprocess.run(list(cmd), capture_output=True, **kw)
    if check and r.returncode:
        raise AssertionError(f"{' '.join(cmd[:4])}… failed: {r.stderr.decode(errors='replace').strip() or r.stdout.decode(errors='replace').strip()}")
    return r.stdout


class Simulator:
    """Minicine for iPhone in the booted iOS Simulator. Its files are on this Mac, and it shares the Mac's network."""
    APP = "com.isaacrowntree.minicine"
    platform = "ios"

    def __init__(self):
        built = os.path.join(ROOT, "ios", "build", "dd", "Build", "Products", "Debug-iphonesimulator", "Minicine.app")
        if os.path.isdir(built):
            sh("xcrun", "simctl", "install", "booted", built)
        try:
            box = sh("xcrun", "simctl", "get_app_container", "booted", self.APP, "data").decode().strip()
        except AssertionError:
            raise SystemExit("Minicine isn't installed in the booted Simulator. Run ios/build.sh sim first.")
        self.scratch = os.path.join(box, "tmp", "minicine-driver")

    def start(self, fixtures=None):
        self.stop()
        videos = os.path.join(self.scratch, "videos")
        if fixtures:
            shutil.copytree(fixtures, videos)       # keeps each file's date, as the tests expect
        else:
            os.makedirs(videos)
        port = free_port()
        sh("xcrun", "simctl", "launch", "booted", self.APP, env={**os.environ, "SIMCTL_CHILD_MINICINE_DRIVER": str(port)})
        return Remote(port)

    def stop(self):
        sh("xcrun", "simctl", "terminate", "booted", self.APP, check=False)
        shutil.rmtree(self.scratch, ignore_errors=True)


class AdbFiles:
    def __init__(self, adb): self.adb = adb
    def _sh(self, script): return sh(*self.adb, "shell", script, check=False).decode().strip()
    def read(self, p): return sh(*self.adb, "exec-out", "cat " + shlex.quote(p))
    def exists(self, p): return self._sh(f"[ -e {shlex.quote(p)} ] && echo yes") == "yes"
    def size(self, p): return int(self._sh(f"stat -c %s {shlex.quote(p)}"))
    def mtime(self, p): return int(self._sh(f"stat -c %Y {shlex.quote(p)}"))
    def write(self, p, data):
        with tempfile.NamedTemporaryFile(delete=False) as t:
            t.write(data)
        sh(*self.adb, "push", t.name, p)
        os.unlink(t.name)


class Emulator:
    """Minicine for Android on the running emulator (or a phone on USB). Files go over adb. The emulator's network is
    private, so the suite tells each side where the other is (`link`): the Mac through a Bonjour record that leads to
    a forwarded port, the phone by the address the emulator has for this computer."""
    APP = "com.isaacrowntree.minicine"
    platform = "android"

    def __init__(self):
        exe = os.path.join(os.environ.get("ANDROID_HOME", os.path.expanduser("~/Library/Android/sdk")), "platform-tools", "adb")
        self.adb = [exe if os.path.exists(exe) else "adb"]
        apk = os.path.join(ROOT, "android", "app", "build", "outputs", "apk", "debug", "app-debug.apk")
        if os.path.exists(apk):
            sh(*self.adb, "install", "-r", apk)
        elif self.APP not in sh(*self.adb, "shell", "pm", "list", "packages", self.APP).decode():
            raise SystemExit("Minicine isn't installed on the Android device. Run android/build.sh install first.")
        self.fs = AdbFiles(self.adb)
        self.base = f"/storage/emulated/0/Android/data/{self.APP}/cache/driver"
        if not self.fs.exists(os.path.dirname(self.base)):      # the app makes its own folders the first time it opens
            sh(*self.adb, "shell", "am", "start", "-W", "-n", f"{self.APP}/.MainActivity")
            until(lambda: self.fs.exists(os.path.dirname(self.base)), 20, "the Android app never made its folders")
        self.port = self.advert = self.bridge = None

    def start(self, fixtures=None):
        self.stop()
        sh(*self.adb, "shell", f"mkdir -p {self.base}/videos")
        if fixtures:
            sh(*self.adb, "push", os.path.join(fixtures, "."), f"{self.base}/videos/")
        self.port = free_port()
        sh(*self.adb, "shell", f"echo {self.port} > {self.base}/port")
        sh(*self.adb, "forward", f"tcp:{self.port}", f"tcp:{self.port}")
        sh(*self.adb, "shell", "am", "start", "-n", f"{self.APP}/.MainActivity")
        return Remote(self.port, self.fs, self)

    def stop(self):
        sh(*self.adb, "shell", "am", "force-stop", self.APP, check=False)
        sh(*self.adb, "shell", f"rm -rf {self.base}", check=False)
        for p in (self.port, self.bridge):
            if p:
                sh(*self.adb, "forward", "--remove", f"tcp:{p}", check=False)
        if self.advert:
            self.advert.kill()
            self.relay.close()
        self.port = self.advert = self.bridge = None

    # --- telling the two where each other is ---

    def announce(self, phone):
        """Lets the Mac find the phone: its listening port forwarded here, and announced the way the phone would."""
        if self.advert:
            return
        d = until(lambda: (lambda d: d if d.get("port") else None)(phone("devices")), 10, "the phone isn't listening for other devices")
        self.bridge = free_port()
        sh(*self.adb, "forward", f"tcp:{self.bridge}", f"tcp:{d['port']}")
        # adb only forwards from this computer's loopback address, and Bonjour hands the Mac its network address:
        # a small relay listens there and passes the bytes on.
        relay = socket.socket(socket.AF_INET6)                  # IPv4 and IPv6: the Mac may try either first
        relay.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
        relay.bind(("::", 0))
        relay.listen(8)
        self.relay = relay

        def pipe(a, b):
            try:
                while True:
                    data = a.recv(1 << 16)
                    if not data:
                        break
                    b.sendall(data)
            except OSError:
                pass
            for x in (a, b):
                try:
                    x.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass

        def serve():
            while True:
                try:
                    c, _ = relay.accept()
                    up = socket.create_connection(("127.0.0.1", self.bridge))
                except OSError:
                    return
                threading.Thread(target=pipe, args=(c, up), daemon=True).start()
                threading.Thread(target=pipe, args=(up, c), daemon=True).start()
        threading.Thread(target=serve, daemon=True).start()
        self.advert = subprocess.Popen(["dns-sd", "-R", d["device"], "_minicine._tcp", "local", str(relay.getsockname()[1])],
                                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def address(self, mac):
        """Where the phone finds the Mac: 10.0.2.2 is the emulator's name for this computer."""
        port = until(lambda: mac("devices").get("port"), 10, "the Mac isn't listening for other devices")
        return f"10.0.2.2:{port}"


class FakeTV:
    def __init__(self, port):
        self.port = port
        self.base = f"http://127.0.0.1:{port}"
        env = {**os.environ, "HOST_IP": "127.0.0.1", "HTTP_PORT": str(port), "SSDP_PORT": str(port + 1)}
        self.p = subprocess.Popen([sys.executable, os.path.join(ROOT, "tests", "fake-tv", "fake_tv.py")], env=env,
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        until(lambda: self._get("/_state") is not None, 10, "fake TV didn't start")
        self.address = f"127.0.0.1:{port + 1}"          # what Minicine is given: SSDP asked directly on this port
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
    def __init__(self, minicine, fixtures, tv=None, command=None, env=None):
        self.r, self.fx, self.tv, self.command, self.env = minicine, fixtures, tv, command, env
        self.platform = minicine("hello")["platform"]
        self.items = {os.path.basename(i["path"]): i for i in minicine("library")["items"]}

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
        if self.platform == "macos" and display_asleep():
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

    @test("tv: asks again when the TV refuses to go to your place")
    def t_cast_resume_refused(self):
        self.need_tv()
        name = "Foreign Default Subs (2025) 1080p.mkv"
        assert self.r("set-resume", path=self.path(name), seconds=20.0)["ok"], "couldn't set a resume point"
        self.cast(name, refuse_seeks=2)
        self.wait_started()
        seeks = until(lambda: self.tv.events("seek"), 15, "gave up after a refusal")
        assert len(self.tv.events("seek_refused")) == 2 and abs(seeks[0]["target"] - 20) <= 1, f"{self.tv.log()}"
        self.r("cast-stop")
        until(lambda: not self.r("cast-status")["active"], 10, "cast still active")

    @test("tv: a TV that won't go to your place says so, and your place is kept")
    def t_cast_resume_never(self):
        self.need_tv()
        name = "English Film (1994) 1080p.mkv"
        assert self.r("set-resume", path=self.path(name), seconds=26.0)["ok"], "couldn't set a resume point"
        self.cast(name, refuse_seeks=99)
        self.wait_started()
        until(lambda: any("wouldn’t skip" in t for t in self.r("toasts")["toasts"]), 25, lambda: f"no message: {self.r('toasts')['toasts'][-3:]}")
        self.r("cast-stop")
        until(lambda: not self.r("cast-status")["active"], 10, "cast still active")
        kept = self.r("item", path=self.path(name))["item"]["resume"]
        assert kept == 26, f"your place became {kept}"

    @test("tv: remembers your place, and the next cast goes there")
    def t_cast_place(self):
        self.need_tv()
        name = "Foreign Default Subs (2025) 1080p.mkv"
        assert self.r("set-resume", path=self.path(name), seconds=0.0)["ok"], "couldn't clear the resume point"
        self.cast(name)
        self.wait_started()
        until(lambda: self.r("item", path=self.path(name))["item"]["resume"] >= 9, 25, lambda: f"not saved: {self.r('item', path=self.path(name))}")
        self.r("cast-stop")
        until(lambda: not self.r("cast-status")["active"], 10, "cast still active")
        place = self.r("item", path=self.path(name))["item"]["resume"]
        assert not self.tv.events("seek"), "went somewhere with no place saved"
        self.cast(name)
        self.wait_started()
        seeks = until(lambda: self.tv.events("seek"), 10, "didn't go back to the saved place")
        assert abs(seeks[0]["target"] - place) <= 1, f"saved {place}, went to {seeks[0]['target']}"
        self.r("cast-stop")
        until(lambda: not self.r("cast-status")["active"], 10, "cast still active")

    @test("tv: empty times while the TV loads are harmless")
    def t_cast_blank_times(self):
        # A TV that sent <RelTime></RelTime> while loading crashed the Mac app.
        self.cast("English Film (1994) 1080p.mkv", delay=6, blank_times=True)
        self.wait_started()
        until(lambda: self.r("cast-status")["position"] > 0, 10, lambda: f"no position: {self.r('cast-status')}")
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


# ---------- the local API, checked against its contract (api/openapi.json) ----------

SPEC = json.load(open(os.path.join(ROOT, "api", "openapi.json")))


def validate(value, schema, where="response"):
    """A small JSON Schema check (type, required, properties, items, enum, $ref): enough for this contract."""
    if "$ref" in schema:
        schema = SPEC["components"]["schemas"][schema["$ref"].split("/")[-1]]
    t = schema.get("type")
    ok = {"object": isinstance(value, dict), "array": isinstance(value, list), "string": isinstance(value, str),
          "boolean": isinstance(value, bool), "integer": isinstance(value, int) and not isinstance(value, bool),
          "number": isinstance(value, (int, float)) and not isinstance(value, bool)}.get(t, True)
    assert ok, f"{where}: expected {t}, got {value!r}"
    if "enum" in schema:
        assert value in schema["enum"], f"{where}: {value!r} isn't one of {schema['enum']}"
    if t == "object":
        for k in schema.get("required", []):
            assert k in value, f"{where}: missing {k}"
        for k, v in value.items():
            assert k in schema.get("properties", {}), f"{where}: {k} isn't in the contract"
            validate(v, schema["properties"][k], f"{where}.{k}")
    if t == "array":
        for i, v in enumerate(value):
            validate(v, schema["items"], f"{where}[{i}]")


def response_schema(method, path):
    r = SPEC["paths"][path][method.lower()]["responses"]["200"]
    if "$ref" in r:
        r = SPEC["components"]["responses"][r["$ref"].split("/")[-1]]
    return r["content"]["application/json"]["schema"]


class Command:
    """The `minicine` command: the Mac app binary itself, or minicine-cli (shipped as minicine.com on Windows)."""
    def __init__(self, cmd, env):
        self.cmd, self.env = cmd, env

    def __call__(self, *args):
        r = subprocess.run(self.cmd + list(args), env=self.env, capture_output=True, text=True, timeout=60)
        return r.returncode, (r.stdout + r.stderr).strip()

    def json(self, *args, path):
        """A command the contract covers, with --json: the reply must match its schema."""
        code, out = self(*args, "--json")
        try:
            body = json.loads(out)
        except ValueError:
            raise AssertionError(f"minicine {' '.join(args)}: not JSON (exit {code}): {out}")
        method = next(iter(SPEC["paths"][path]))
        validate(body, response_schema(method, path), f"minicine {' '.join(args)}")
        return code, body

    def raw(self, line):
        """Sends one raw line to the control socket (macOS/Linux) and returns the decoded reply."""
        import socket as so
        s = so.socket(so.AF_UNIX, so.SOCK_STREAM)
        s.settimeout(20)
        s.connect(self.env["MINICINE_CONTROL"])
        s.sendall(line)
        out = b""
        while not out.endswith(b"\n"):
            d = s.recv(65536)
            if not d:
                break
            out += d
        s.close()
        return json.loads(out)


class ApiSuite(Suite):
    minicine_cmd = None

    def need_api(self):
        if not ApiSuite.minicine_cmd:
            raise Skip("the minicine command didn't start")
        return ApiSuite.minicine_cmd

    @test("minicine command: help, off by default, then on when turned on")
    def t_api_on(self):
        cmd = Command(self.command, self.env)
        code, out = cmd("help")
        assert code == 0 and "minicine play" in out, f"help: {code} {out}"
        code, out = cmd("status")
        assert code == 3 and "isn’t running" in out, f"answered while off: {code} {out}"
        r = self.r("api", on=True)
        assert r["running"], f"didn't start: {r}"
        if not IS_WIN:
            mode = os.stat(self.env["MINICINE_CONTROL"]).st_mode & 0o777
            assert mode == 0o600, f"socket is {oct(mode)}, should be 0600 (only you)"
        ApiSuite.minicine_cmd = cmd

    @test("minicine command: status and library match the contract")
    def t_api_read(self):
        cmd = self.need_api()
        code, st = cmd.json("status", path="/api/status")
        assert code == 0 and st["version"] == SPEC["info"]["version"], st
        code, out = cmd("status")
        assert out == "Nothing is playing", out
        code, lib = cmd.json("library", path="/api/library")
        # Names can change once Cinemeta matches a test file to a real title, so check the shape, not names.
        kinds = {t["kind"] for t in lib["titles"]}
        assert len(lib["titles"]) >= 5 and {"movie", "show"} <= kinds, lib

    @test("minicine command: play, open, search, pause answer as the contract says")
    def t_api_actions(self):
        cmd = self.need_api()
        code, r = cmd.json("play", "no", "such", "film", "anywhere", path="/api/play")
        assert code == 1 and r["ok"] is False and "Nothing called" in r["message"], r
        code, r = cmd.json("open", "english", "film", path="/api/open")
        assert code == 0 and r["ok"] and r["title"]["kind"] == "movie", r
        code, out = cmd("search", "comedy")
        assert code == 0 and "comedy" in out, out
        code, out = cmd("pause")
        assert code == 1 and out == "Nothing is playing", out

    @test("minicine command: bad arguments and bad requests are refused")
    def t_api_guard(self):
        cmd = self.need_api()
        code, out = cmd("play", "--bogus")
        assert code == 2 and "Unknown option" in out, f"{code} {out}"
        code, out = cmd("status", "extra")
        assert code == 2, f"{code} {out}"
        if not IS_WIN:
            r = cmd.raw(b"{not json\n")
            assert r["status"] == 400 and r["body"]["ok"] is False, r
            r = cmd.raw(b'{"method":"GET","path":"/api/nope"}\n')
            assert r["status"] == 404, r
            r = cmd.raw(b'{"method":"GET","path":"/api/play"}\n')
            assert r["status"] == 405, r

    @test("minicine command: cast to the TV, see it in status, stop it")
    def t_api_cast(self):
        cmd = self.need_api()
        self.need_tv()
        self.r("tvs", addresses=[self.tv.address])
        self.tv.post("/_reset"); self.tv.post("/_config", {"start_delay": 1})
        code, tvs = cmd.json("tvs", path="/api/tvs")
        assert any(t["name"] == "Fake TV" for t in tvs["tvs"]), tvs
        code, r = cmd.json("cast", "english", "film", "--tv", "Fake TV", path="/api/cast")
        assert code == 0 and r["ok"], r
        until(lambda: (cmd.json("status", path="/api/status")[1].get("cast") or {}).get("state") == "PLAYING", 40,
              lambda: f"never playing: {cmd('status')}")
        code, out = cmd("status")
        assert out.startswith("On Fake TV: English Film"), out
        code, out = cmd("stop")
        assert code == 0 and out == "Stopped", out
        until(lambda: "cast" not in cmd.json("status", path="/api/status")[1], 15, "cast still in status")


class DevicesSuite(ApiSuite):
    """Two Minicines on this computer (each with its own scratch data and folder) pair and pass videos to each other."""
    other = None        # the second Minicine
    other_dir = None    # its (empty) library folder
    peer = None         # its device id, as the first Minicine knows it

    def need_pair(self):
        if not DevicesSuite.peer:
            raise Skip("the two Minicines didn't pair (see above)")

    def job(self, minicine, secs=60):
        """Waits for a Minicine's latest transfer to finish; returns it."""
        def done():
            jobs = minicine("devices")["jobs"]
            return jobs[-1] if jobs and jobs[-1]["state"] != "running" else None
        j = until(done, secs, lambda: f"transfer never finished: {minicine('devices')['jobs']}")
        assert j["state"] == "finished", j
        return j

    def pair(self, shower, joiner):
        """One shows a code, the other joins with it (a wrong code first). Returns the joiner's id as the shower knows it."""
        code = shower("pair-start")["code"]
        assert len(code) == 16, code
        how = {}
        if shower.link:                     # an Android emulator: the Mac has to be shown where it is
            shower.link.announce(shower)
            until(lambda: True if shower.link.advert.poll() is None else None, 2, "couldn't announce the phone")
            time.sleep(2)
        if joiner.link:
            how = {"addr": joiner.link.address(shower)}
        bad = joiner("pair-join", code="0000-0000-0000-0000", **how)
        assert not bad["ok"], bad
        assert not shower("devices")["peers"], "a wrong code paired"
        joined = joiner("pair-join", code=code.lower(), **how)
        assert joined["ok"], joined
        mine = until(lambda: shower("devices")["peers"], 10, "the first Minicine never saw the pairing")
        assert shower("devices")["code"] is None, "the code should stop working once used"
        if joiner.link:
            joiner.link.announce(joiner)
        if shower.link:
            assert shower("peer-address", peer=mine[0]["id"], addr=shower.link.address(joiner))["ok"]
        return mine[0]["id"]

    def theirs(self, name):
        return {os.path.basename(i["path"]): i for i in self.other("library")["items"]}.get(name)

    @test("devices: two Minicines pair with a code, and a wrong code is refused")
    def t_pair(self):
        if self.platform not in ("macos", "ios", "android"):
            raise Skip("moving videos between devices is in the Mac and phone apps so far")
        DevicesSuite.peer = self.pair(self.r, self.other)
        until(lambda: self.r("devices")["peers"][0]["nearby"] and self.other("devices")["peers"][0]["nearby"], 15, "paired Minicines never saw each other nearby")

    @test("devices: the phone plays a video that stays on the Mac, which keeps awake and learns where it got to")
    def t_stream(self):
        self.need_pair()
        phone, name = self.other, "[GroupA] Dub Default Show - 01.mkv"
        size = self.r.fs.size(self.path(name))
        def listed():
            return next((i for i in phone("remote")["items"] if urllib.parse.unquote(i["path"]).endswith("/" + name)), None)
        it = until(listed, 30, lambda: f"the Mac's video never showed on the phone: {phone('remote')}")
        assert it["remote"] and it["size"] == size and (it["audio"], it["sub"]) == (2, 2), it
        assert not self.theirs(name), "it should not have been copied"
        phone("play", path=it["path"], fromStart=True)
        def playing(after):
            s = phone("player")
            return s if s["active"] and s["path"] == it["path"] and s["aid"] == 2 and s["sid"] == 2 and s["position"] > after else None
        s = until(lambda: playing(1), 40, lambda: f"it never played from the Mac: {phone('player')}")
        assert s["duration"] > 25, s
        assert self.r("devices")["awake"], "the Mac should hold itself awake while a phone plays from it"
        phone("player-seek", to=14.0)
        until(lambda: playing(14), 20, lambda: f"seeking didn't carry on playing: {phone('player')}")
        phone("player-stop")
        def carried():
            r = self.r("item", path=self.path(name))["item"]["resume"]
            return r if 13 < r < 26 else None
        until(carried, 20, lambda: f"the Mac never learnt where the phone got to: {self.r('item', path=self.path(name))}")
        assert not self.theirs(name) and self.r.fs.size(self.path(name)) == size, "playing must not copy or change the file"

    @test("devices: a copy arrives identical, with where you left off")
    def t_copy(self):
        self.need_pair()
        name = "English Film (1994) 1080p.mkv"
        assert self.r("set-resume", path=self.path(name), seconds=12.0)["ok"]
        assert self.r("send", paths=[self.path(name)], peer=DevicesSuite.peer, move=False)["ok"]
        self.job(self.r)
        got = until(lambda: self.theirs(name), 20, "the copy never appeared in the other library")
        assert self.other.fs.read(got["path"]) == self.r.fs.read(self.path(name)), "the copy differs from the original"
        assert abs(got["resume"] - 12) < 0.01 and got["title"] == "English Film", got
        assert self.r.fs.exists(self.path(name)), "a copy must leave the original"

    @test("devices: an interrupted transfer carries on from the bytes already there")
    def t_resume_transfer(self):
        self.need_pair()
        name = "Foreign Default Subs (2025) 1080p.mkv"
        src = self.path(name)
        data = self.r.fs.read(src)
        part = os.path.join(DevicesSuite.other_dir, f".{name}.{len(data)}-{int(self.r.fs.mtime(src))}.minicinepart")
        self.other.fs.write(part, data[:len(data) // 2])
        assert self.r("send", paths=[src], peer=DevicesSuite.peer, move=False)["ok"]
        self.job(self.r)
        got = until(lambda: self.theirs(name), 20, "the file never appeared")
        assert self.other.fs.read(got["path"]) == data, "the resumed file differs"
        assert not self.other.fs.exists(part), "the partial file was left behind"

    @test("devices: a move takes the file off the sender once it has arrived")
    def t_move(self):
        self.need_pair()
        name = "[GroupA] Dub Default Show - 02.mkv"
        src = self.path(name)
        size = self.r.fs.size(src)
        assert self.r("send", paths=[src], peer=DevicesSuite.peer, move=True)["ok"]
        self.job(self.r)
        got = until(lambda: self.theirs(name), 20, "the file never appeared")
        assert self.other.fs.size(got["path"]) == size and (got["audio"], got["sub"]) == (2, 2), got
        until(lambda: not self.r.fs.exists(src), 10, "the original is still there after a move")

    @test("devices: the other library can be browsed, and a title brought back")
    def t_fetch(self):
        self.need_pair()
        name = "[GroupA] Dub Default Show - 02.mkv"
        lib = self.r("device-library", peer=DevicesSuite.peer)
        assert lib["ok"] and lib["free"] > 0, lib
        show = next(t for t in lib["titles"] if t["type"] == "show")
        assert self.r("fetch", ids=show["ids"], title=show["title"], peer=DevicesSuite.peer, move=True)["ok"]
        self.job(self.r)
        until(lambda: self.r.fs.exists(self.path(name)), 10, "the file never came back")
        until(lambda: not self.theirs(name), 20, "the other Minicine kept its copy after a move")


PLAYER = ["t_library", "t_play", "t_position", "t_pause", "t_next", "t_stop"]
CAST = ["t_tvs", "t_cast_plays", "t_cast_controls", "t_cast_stop", "t_cast_anime", "t_cast_resume",
        "t_cast_resume_refused", "t_cast_resume_never", "t_cast_place", "t_cast_blank_times", "t_cast_remote_stop", "t_cast_watched", "t_cast_reject", "t_cast_unreachable", "t_cast_twice"]
API = ["t_api_on", "t_api_read", "t_api_actions", "t_api_guard", "t_api_cast"]
DEVICES = ["t_pair", "t_copy", "t_resume_transfer", "t_move", "t_fetch"]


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


def default_minicine():
    if IS_MAC:
        exe = os.path.join(ROOT, "macos", ".build", "release", "Minicine")
        if not os.path.exists(exe):
            subprocess.run(["swift", "build", "-c", "release"], cwd=os.path.join(ROOT, "macos"), check=True)
        return [exe, "--driver"]
    dll = os.path.join(ROOT, "core", "Minicine.Cli", "bin", "Release", "net10.0", "minicine-cli.dll")
    subprocess.run(["dotnet", "build", os.path.join(ROOT, "core", "Minicine.Cli"), "-c", "Release", "-v", "q", "-nologo"], check=True)
    return ["dotnet", dll, "--driver"]


def run_tests(suite, names):
    failed = skipped = 0
    for n in names:
        f = getattr(suite, n)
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
    return failed, skipped


def phone_main(kind, only, fixtures):
    """The phone apps: the player tests on the phone, then videos passed between it and a Mac Minicine, each way round."""
    phone = Simulator() if kind == "ios" else Emulator()
    total = failed = skipped = 0
    mac = mac_data = app = None

    def a_mac(folder_has_videos):
        nonlocal mac, mac_data
        mac_data = os.path.realpath(tempfile.mkdtemp(prefix="minicine-it-mac-"))
        videos = os.path.join(mac_data, "videos")
        shutil.copytree(fixtures, videos) if folder_has_videos else os.makedirs(videos)
        env = {**os.environ, "MINICINE_DATA": mac_data, "MINICINE_DIRS": videos, "MINICINE_CONTROL": os.path.join(mac_data, "c.sock"),
               "MINICINE_WATCH_LATER": os.path.join(mac_data, "watch_later")}
        mac = Minicine(default_minicine(), env)
        mac("library")
        return videos

    def finish():
        nonlocal mac, app
        if app:
            app.close()
        if mac:
            mac.close()
            shutil.rmtree(mac_data, ignore_errors=True)
        mac = app = None

    def go(suite, names):
        nonlocal total, failed, skipped
        f, s = run_tests(suite, names)
        total, failed, skipped = total + len(names), failed + f, skipped + s

    try:
        app = phone.start(fixtures)
        hello = app("hello")
        print(f"Minicine on {hello['platform']}, player {hello['player']}\n")
        Suite.played = False
        suite = DevicesSuite(app, hello["root"])
        go(suite, ["t_library"] + (PLAYER[1:] if only in (None, "player") else []))
        if only in (None, "devices"):
            if not IS_MAC:
                raise SystemExit("the device tests pair the phone with Minicine for Mac, so they run on a Mac")
            print("\nThe phone sends to a Mac:")
            DevicesSuite.peer, DevicesSuite.other_dir = None, a_mac(False)
            DevicesSuite.other = mac
            go(suite, DEVICES)
            finish()
            print("\nA Mac sends to the phone:")
            app = phone.start()
            videos = a_mac(True)
            DevicesSuite.peer, DevicesSuite.other, DevicesSuite.other_dir = None, app, app("hello")["root"]
            go(DevicesSuite(mac, videos), DEVICES[:1] + ["t_stream"] + DEVICES[1:])
    finally:
        finish()
        phone.stop()
    print(f"\n{total - failed - skipped} passed, {failed} failed, {skipped} skipped ({kind})")
    sys.exit(1 if failed else 0)


def main():
    import urllib.parse  # noqa: F401  (used in tests)
    ap = argparse.ArgumentParser()
    ap.add_argument("--minicine", help="driver command (default: this platform's Minicine), or `ios` / `android` for the phone apps")
    ap.add_argument("--only", choices=["player", "cast", "api", "devices"])
    args = ap.parse_args()

    fixtures = os.path.join(ROOT, "tests", ".fixtures")
    print("Making test videos…")
    subprocess.run(["bash", os.path.join(ROOT, "tests", "make-fixtures.sh"), fixtures], check=True, stdout=subprocess.DEVNULL)
    if args.minicine in ("ios", "android"):
        if args.only in ("cast", "api"):
            raise SystemExit("the phone apps have no Play on TV and no minicine command")
        return phone_main(args.minicine, args.only, fixtures)
    data = tempfile.mkdtemp(prefix="minicine-it-")
    env = {**os.environ, "MINICINE_DATA": data, "MINICINE_DIRS": fixtures,
           "MINICINE_PLAYER_ARGS": "--mpv-mute=yes" if IS_MAC else "--vo=null --ao=null --force-window=no",
           "MINICINE_CONTROL": f"minicine-it-{os.getpid()}" if IS_WIN else os.path.join(data, "c.sock")}
    if IS_MAC:
        env["MINICINE_WATCH_LATER"] = os.path.join(data, "watch_later")
    cmd = args.minicine.split() if args.minicine else default_minicine()
    minicine = Minicine(cmd, env)
    hello = minicine("hello")
    assert hello["ok"], hello
    tv = FakeTV(free_port()) if hello.get("go2tv") and args.only != "player" else None
    print(f"Minicine on {hello['platform']}, player {hello['player']}, go2tv {hello.get('go2tv') or 'not installed'}\n")

    only = args.only
    names = ["t_library"] + (PLAYER[1:] if only in (None, "player") else []) + (CAST if only in (None, "cast") else []) + (API if only in (None, "api") else []) \
        + (DEVICES if only in (None, "devices") and hello["platform"] == "macos" else [])
    other = other_data = None
    failed = skipped = 0
    try:
        if "t_pair" in names:
            # A second Minicine with nothing in its library, for the first to pair with.
            other_data = tempfile.mkdtemp(prefix="minicine-it2-")
            DevicesSuite.other_dir = os.path.join(other_data, "videos")
            os.makedirs(DevicesSuite.other_dir)
            env2 = {**env, "MINICINE_DATA": other_data, "MINICINE_DIRS": DevicesSuite.other_dir, "MINICINE_CONTROL": os.path.join(other_data, "c.sock"),
                    "MINICINE_WATCH_LATER": os.path.join(other_data, "watch_later")}
            other = DevicesSuite.other = Minicine(cmd, env2)
            other("library")
        # The minicine command: the same program without --driver.
        s = DevicesSuite(minicine, fixtures, tv, [c for c in cmd if c != "--driver"], env)
        failed, skipped = run_tests(s, names)
    finally:
        minicine.close()
        if other:
            other.close()
            shutil.rmtree(other_data, ignore_errors=True)
        if tv:
            tv.close()
        shutil.rmtree(data, ignore_errors=True)
    print(f"\n{len(names) - failed - skipped} passed, {failed} failed, {skipped} skipped ({hello['platform']})")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    import urllib.parse
    main()
