"""A fake DLNA TV (UPnP MediaRenderer) for testing Minicine's Play on TV without a real television.

Behaves like the LG webOS TV Minicine was tested against: answers SSDP (direct or multicast), serves a device description
and the AVTransport / RenderingControl / ConnectionManager services, and on Play fetches the media (and subtitles) the
way a TV does, reports TRANSITIONING, then PLAYING with a position that advances in real time, honours Pause / Seek /
Stop, and stops by itself at the end. Every command and fetch is logged as one JSON line (stdout and GET /_log).

Tests steer it over HTTP (POST JSON to /_config):
  {"start_delay": 3}       seconds between Play and PLAYING (the "allow this device?" prompt, loading)
  {"reject": true}         refuse the next file: CurrentTransportStatus ERROR_OCCURRED, then STOPPED
  {"blank_times": true}    empty RelTime / TrackDuration until it plays (some TVs do this while loading)
  {"refuse_seeks": 2}      answer the next 2 Seeks with UPnP error 501 (LG does while paused or loading)
  {"silent": true}         stop answering AVTransport (switched off / left the network)
  POST /_remote_stop       someone pressed Stop on the TV's remote
  POST /_reset             back to defaults, log cleared

Pure standard library, so it runs as-is on macOS, Windows and Linux (`python3 fake_tv.py`), or in Docker (run.sh).
Env: HOST_IP (address to advertise; default 127.0.0.1), HTTP_PORT (8200), SSDP_PORT (1900; 0 = no SSDP listener,
for when something else owns 1900: Minicine can still be pointed at the description URL).
"""
import html, json, os, re, socket, threading, time, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOST = os.environ.get("HOST_IP", "127.0.0.1")
PORT = int(os.environ.get("HTTP_PORT", "8200"))
SSDP_PORT = int(os.environ.get("SSDP_PORT", "1900"))
DESC = f"http://{HOST}:{PORT}/description.xml"
UDN = "uuid:7e1b0c5e-minicine-fake-tv-000000000001"
lock = threading.RLock()
events = []
config = {}
state = {}


def reset():
    with lock:
        events.clear()
        config.clear()
        config.update(start_delay=1.0, reject=False, silent=False, blank_times=False, refuse_seeks=0)
        state.clear()
        state.update(uri="", meta="", subtitles=[], transport="NO_MEDIA_PRESENT", status="OK", duration=0.0,
                     base=0.0, since=None, play_at=None, volume=30, generation=0)


def log(**kw):
    e = {"t": round(time.time(), 3), **kw}
    with lock:
        events.append(e)
    print(json.dumps(e), flush=True)


def clock(sec):
    sec = max(0, int(sec))
    return f"{sec // 3600}:{sec % 3600 // 60:02d}:{sec % 60:02d}"


def seconds(s):
    p = s.split(".")[0].split(":")
    try:
        return int(p[0]) * 3600 + int(p[1]) * 60 + float(p[2]) if len(p) == 3 else 0.0
    except ValueError:
        return 0.0


def position():
    """Where playback is now; PLAYING advances in real time and stops at the end."""
    with lock:
        pos = state["base"] + (time.time() - state["since"] if state["transport"] == "PLAYING" and state["since"] else 0)
        if state["duration"] and pos >= state["duration"] and state["transport"] == "PLAYING":
            state.update(transport="STOPPED", base=0.0, since=None)
            log(event="ended")
            return 0.0
        return min(pos, state["duration"] or pos)


def fetch(url, what, gen):
    """Fetch like a TV: the first MB of the media (proves it streams and the type), all of a subtitle file."""
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "FakeTV DLNADOC/1.50", **({"Range": "bytes=0-1048575"} if what == "media" else {})})
        with urllib.request.urlopen(req, timeout=15) as r:
            body = r.read()
            log(event="fetch", what=what, status=r.status, type=r.headers.get("Content-Type"), bytes=len(body),
                text=body.decode("utf-8", "replace")[:400] if what == "subtitles" else None)
            return True
    except Exception as e:
        log(event="fetch", what=what, error=str(e))
        return False


def start_playing(gen):
    """After Play: fetch the media, wait out the start delay (a prompt, loading), then PLAYING or an error."""
    with lock:
        uri, subs, delay, reject = state["uri"], list(state["subtitles"]), config["start_delay"], config["reject"]
    ok = fetch(uri, "media", gen)
    for s in subs:
        fetch(s, "subtitles", gen)
    time.sleep(delay)
    with lock:
        if state["generation"] != gen or state["transport"] != "TRANSITIONING":
            return
        if reject or not ok:
            state.update(transport="STOPPED", status="ERROR_OCCURRED")
            log(event="error", reason="rejected" if reject else "media fetch failed")
            return
        state.update(transport="PLAYING", since=time.time())
        log(event="playing", position=state["base"])


def soap(action, body):
    return (f'<?xml version="1.0"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
            f's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body>'
            f'<u:{action}Response xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">{body}</u:{action}Response>'
            f'</s:Body></s:Envelope>')


def service(kind):
    return (f"<service><serviceType>urn:schemas-upnp-org:service:{kind}:1</serviceType>"
            f"<serviceId>urn:upnp-org:serviceId:{kind}</serviceId><SCPDURL>/{kind}.xml</SCPDURL>"
            f"<controlURL>/{kind}/control</controlURL><eventSubURL>/{kind}/event</eventSubURL></service>")


DEVICE = f"""<?xml version="1.0"?><root xmlns="urn:schemas-upnp-org:device-1-0"><specVersion><major>1</major><minor>0</minor></specVersion>
<device><deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType><friendlyName>Fake TV</friendlyName>
<manufacturer>Minicine tests</manufacturer><modelName>FakeTV</modelName><UDN>{UDN}</UDN>
<serviceList>{service("AVTransport")}{service("RenderingControl")}{service("ConnectionManager")}</serviceList></device></root>"""
SCPD = """<?xml version="1.0"?><scpd xmlns="urn:schemas-upnp-org:service-1-0"><specVersion><major>1</major><minor>0</minor></specVersion><actionList/><serviceStateTable/></scpd>"""


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send(self, code, body="", ctype="text/xml; charset=utf-8", extra=None):
        b = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(b)))
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(b)

    def do_GET(self):
        if self.path == "/description.xml":
            log(event="describe")
            return self.send(200, DEVICE)
        if self.path == "/_log":
            with lock:
                return self.send(200, json.dumps(events), "application/json")
        if self.path == "/_state":
            with lock:
                s = {**state, "position": position()}
            return self.send(200, json.dumps(s, default=str), "application/json")
        if self.path.endswith(".xml"):
            return self.send(200, SCPD)
        self.send(404)

    def do_SUBSCRIBE(self):
        self.send(200, extra={"SID": "uuid:fake-sub", "TIMEOUT": "Second-1800"})

    def do_UNSUBSCRIBE(self):
        self.send(200)

    def do_POST(self):
        data = self.rfile.read(int(self.headers.get("Content-Length", 0) or 0)).decode("utf-8", "replace")
        if self.path == "/_config":
            with lock:
                config.update(json.loads(data or "{}"))
            log(event="config", **json.loads(data or "{}"))
            return self.send(200, "{}", "application/json")
        if self.path == "/_reset":
            reset()
            return self.send(200, "{}", "application/json")
        if self.path == "/_remote_stop":
            with lock:
                state.update(transport="STOPPED", base=0.0, since=None)
            log(event="remote_stop")
            return self.send(200, "{}", "application/json")
        with lock:
            silent = config["silent"]
        if silent:
            # Switched off: drop the connection without answering.
            self.close_connection = True
            return
        action = (self.headers.get("SOAPACTION", "").strip('"').split("#") + [""])[1]

        def arg(name):
            m = re.search(rf"<{name}[^>]*>(.*?)</{name}>", data, re.S)
            return m.group(1) if m else ""

        out = ""
        with lock:
            if action == "SetAVTransportURI":
                meta = html.unescape(arg("CurrentURIMetaData"))
                subs = re.findall(r'(?:CaptionInfo[^>]*>|subtitleFileUri=")([^<"]+)', meta)
                dur = re.search(r'duration="([0-9:.]+)"', meta)
                state.update(uri=html.unescape(arg("CurrentURI")), meta=meta, subtitles=subs, transport="STOPPED", status="OK",
                             duration=seconds(dur.group(1)) if dur else 0.0, base=0.0, since=None, generation=state["generation"] + 1)
                log(event="set_uri", uri=state["uri"], subtitles=subs, duration=state["duration"],
                    title=re.findall(r"<dc:title>(.*?)</dc:title>", meta))
            elif action == "Play":
                if state["transport"] == "PAUSED_PLAYBACK":
                    state.update(transport="PLAYING", since=time.time())
                    log(event="resume", position=state["base"])
                elif state["transport"] != "PLAYING":
                    state.update(transport="TRANSITIONING", status="OK")
                    log(event="play")
                    threading.Thread(target=start_playing, args=(state["generation"],), daemon=True).start()
            elif action == "Pause":
                if state["transport"] == "PLAYING":
                    state.update(base=position(), since=None, transport="PAUSED_PLAYBACK")
                log(event="pause", position=state["base"])
            elif action == "Stop":
                state.update(transport="STOPPED", base=0.0, since=None)
                log(event="stop")
            elif action == "Seek" and config["refuse_seeks"] > 0:
                config["refuse_seeks"] -= 1
                log(event="seek_refused")
                self.send(500, "<s:Envelope><s:Body><s:Fault><errorCode>501</errorCode></s:Fault></s:Body></s:Envelope>")
                return
            elif action == "Seek":
                target = seconds(arg("Target"))
                state.update(base=target, since=time.time() if state["transport"] == "PLAYING" else None)
                log(event="seek", target=target)
            elif action == "GetTransportInfo":
                position()  # may end playback
                out = (f"<CurrentTransportState>{state['transport']}</CurrentTransportState>"
                       f"<CurrentTransportStatus>{state['status']}</CurrentTransportStatus><CurrentSpeed>1</CurrentSpeed>")
            elif action == "GetPositionInfo":
                p = position()
                blank = config["blank_times"] and state["transport"] != "PLAYING"
                now, total = ("", "") if blank else (clock(p), clock(state["duration"]))
                out = (f"<Track>1</Track><TrackDuration>{total}</TrackDuration><TrackURI>{html.escape(state['uri'])}</TrackURI>"
                       f"<RelTime>{now}</RelTime><AbsTime>{now}</AbsTime>")
            elif action == "GetMediaInfo":
                out = f"<CurrentURI>{html.escape(state['uri'])}</CurrentURI>"
            elif action == "GetVolume":
                out = f"<CurrentVolume>{state['volume']}</CurrentVolume>"
            elif action == "GetMute":
                out = "<CurrentMute>0</CurrentMute>"
            elif action == "GetProtocolInfo":
                out = "<Source></Source><Sink>http-get:*:video/x-matroska:*,http-get:*:video/mp4:*,http-get:*:*:*</Sink>"
            else:
                log(event="other", action=action)
        self.send(200, soap(action, out))


def ssdp():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("0.0.0.0", SSDP_PORT))
    try:
        s.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, socket.inet_aton("239.255.255.250") + socket.inet_aton("0.0.0.0"))
    except OSError:
        pass
    while True:
        data, addr = s.recvfrom(4096)
        if b"M-SEARCH" in data and (b"MediaRenderer" in data or b"ssdp:all" in data):
            s.sendto((f"HTTP/1.1 200 OK\r\nCACHE-CONTROL: max-age=1800\r\nEXT:\r\nLOCATION: {DESC}\r\nSERVER: FakeTV/1.0 UPnP/1.0\r\n"
                      f"ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\nUSN: {UDN}::urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n").encode(), addr)


if __name__ == "__main__":
    reset()
    if SSDP_PORT:
        threading.Thread(target=ssdp, daemon=True).start()
    log(event="ready", description=DESC, ssdp_port=SSDP_PORT)
    ThreadingHTTPServer(("0.0.0.0", PORT), H).serve_forever()
