#!/usr/bin/env python3
"""Checks that the Android app's protocol code (android/core, plain Kotlin) and the Mac app understand each other.

Starts a Mac Minicine under its test driver and the Kotlin harness (android/core …/Harness.kt) as the "phone", on this
computer: they pair with a code, then videos go both ways, started from each side, as copies and as moves.
Needs a Mac, Java 17 and the Android project's Gradle wrapper.  python3 tests/integration/android_interop.py
"""
import os, shutil, subprocess, sys, tempfile, threading, queue, time
sys.path.insert(0, os.path.dirname(__file__))
import run
from run import ROOT, until

def main():
    fixtures = os.path.join(ROOT, "tests", ".fixtures")
    subprocess.run(["bash", os.path.join(ROOT, "tests", "make-fixtures.sh"), fixtures], check=True, stdout=subprocess.DEVNULL)
    subprocess.run(["./gradlew", "-q", ":core:classes"], cwd=os.path.join(ROOT, "android"), check=True)
    data, phone = tempfile.mkdtemp(prefix="minicine-mac-"), tempfile.mkdtemp(prefix="minicine-phone-")
    env = {**os.environ, "MINICINE_DATA": data, "MINICINE_DIRS": fixtures, "MINICINE_WATCH_LATER": os.path.join(data, "wl"), "MINICINE_CONTROL": os.path.join(data, "c.sock")}
    mac = run.Minicine(run.default_minicine(), env)
    h = None
    failed = 0
    def check(name, ok, detail=""):
        nonlocal failed
        print(("PASS  " if ok else "FAIL  ") + name + ("" if ok else f"\n      {detail}"))
        failed += 0 if ok else 1
    try:
        items = {os.path.basename(i["path"]): i for i in mac("library")["items"]}
        film, anime = "English Film (1994) 1080p.mkv", "[GroupA] Dub Default Show - 01.mkv"
        mac("set-resume", path=items[film]["path"], seconds=12.0)
        code = mac("pair-start")["code"]
        port = until(lambda: mac("devices")["port"], 10, "the Mac never started listening")
        h = subprocess.Popen(["./gradlew", "-q", ":core:interop", f"-PinteropArgs={port} {code} {phone}"], cwd=os.path.join(ROOT, "android"),
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)
        lines = queue.Queue()
        import re
        clean = lambda l: re.sub(r"\x1b\][^\x07\x1b]*(\x07|\x1b\\\\)?", "", l).strip()      # Gradle's terminal progress codes
        threading.Thread(target=lambda: [lines.put(clean(l)) for l in h.stdout if clean(l)], daemon=True).start()
        def ask(cmd=None, timeout=90):
            if cmd:
                h.stdin.write(cmd + "\n"); h.stdin.flush()
            return lines.get(timeout=timeout)
        hello = ask()
        check("the Kotlin code pairs with the Mac using its code", hello.startswith("paired "), hello)
        me = hello.split()[1]
        check("the Mac records the pairing", [p["id"] for p in mac("devices")["peers"]] == [me], mac("devices")["peers"])

        listing = ask("list")
        check("the phone can list the Mac's library", "movie:" in listing and "free=" in listing and "free=null" not in listing, listing)
        film_ids = next(t for t in listing.split(" free=")[0].split("|") if t.startswith("movie:") and str(os.path.getsize(items[film]["path"])) in t).split(":")[3]
        r = ask(f"fetch\t{film_ids}\tcopy")
        got = {l.split(":")[0]: l.split(":") for l in ask("items").split("|") if l}
        ok = r.startswith("FINISHED") and film in got and float(got[film][2]) == 12.0 and got[film][4] == "English Film"
        check("the phone fetches a film from the Mac: identical, with where you left off", ok and
              open(os.path.join(phone, "videos", film), "rb").read() == open(items[film]["path"], "rb").read(), f"{r} {got}")

        until(lambda: mac("devices")["peers"][0]["nearby"], 20, "the Mac never saw the phone nearby")
        assert mac("send", paths=[items[anime]["path"]], peer=me, move=True)["ok"]
        def macjob():
            j = mac("devices")["jobs"]
            return j[-1] if j and j[-1]["state"] != "running" else None
        j = until(macjob, 60, "the Mac's transfer never finished")
        got = {l.split(":")[0]: l.split(":") for l in ask("items").split("|") if l}
        check("the Mac moves an episode to the phone, which picks the same tracks (Japanese + full English)",
              j["state"] == "finished" and anime in got and got[anime][5] == "2/2" and not os.path.exists(items[anime]["path"]), f"{j} {got}")

        r = ask(f"send\t{anime}\tmove")
        back = until(lambda: os.path.exists(items[anime]["path"]), 20, "the episode never came back to the Mac")
        check("the phone moves it back to the Mac", r.startswith("FINISHED") and back and anime not in ask("items"), r)

        part = os.path.join(phone, "videos", f".Korean Film (2024) 2160p.mp4.{os.path.getsize(items['Korean Film (2024) 2160p.mp4']['path'])}-{int(os.path.getmtime(items['Korean Film (2024) 2160p.mp4']['path']))}.minicinepart")
        src = open(items["Korean Film (2024) 2160p.mp4"]["path"], "rb").read()
        open(part, "wb").write(src[:len(src) // 3])
        assert mac("send", paths=[items["Korean Film (2024) 2160p.mp4"]["path"]], peer=me, move=False)["ok"]
        time.sleep(0.3)
        until(macjob, 60, "the Mac's transfer never finished")
        f = os.path.join(phone, "videos", "Korean Film (2024) 2160p.mp4")
        check("an interrupted transfer to the phone carries on from the bytes already there", os.path.exists(f) and open(f, "rb").read() == src and not os.path.exists(part))
        h.stdin.write("quit\n")
    finally:
        mac.close()
        if h:
            try: h.stdin.close(); h.wait(10)
            except Exception: h.kill()
        subprocess.run(["pkill", "-f", "dns-sd -R .* _minicine._tcp"], capture_output=True)
        shutil.rmtree(data, ignore_errors=True); shutil.rmtree(phone, ignore_errors=True)
    print(f"\n{'all passed' if not failed else str(failed) + ' failed'}")
    sys.exit(1 if failed else 0)

if __name__ == "__main__":
    main()
