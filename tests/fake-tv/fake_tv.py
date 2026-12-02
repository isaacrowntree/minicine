"""A fake DLNA TV (UPnP MediaRenderer) for testing Reel's Play on TV without a real television.

Answers SSDP M-SEARCH (direct or multicast) on UDP 1900, serves a device description and the AVTransport /
RenderingControl / ConnectionManager services on HTTP 8200, and logs every command as one JSON line.
On Play it actually downloads the start of the media (and any subtitles) it was given, to prove they stream.
Env: HOST_IP = the address to advertise (the Docker host's LAN address when go2tv runs on the host).
"""
import json, os, re, socket, threading, time, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOST = os.environ.get("HOST_IP", "127.0.0.1")
PORT = 8200
DESC = f"http://{HOST}:{PORT}/description.xml"
state = {"uri": "", "meta": "", "transport": "NO_MEDIA_PRESENT", "started": 0.0, "paused_at": None, "volume": 30}

def log(**kw):
    print(json.dumps({"t": round(time.time(), 3), **kw}), flush=True)

def service(kind, n=1):
    return (f"<service><serviceType>urn:schemas-upnp-org:service:{kind}:{n}</serviceType>"
            f"<serviceId>urn:upnp-org:serviceId:{kind}</serviceId><SCPDURL>/{kind}.xml</SCPDURL>"
            f"<controlURL>/{kind}/control</controlURL><eventSubURL>/{kind}/event</eventSubURL></service>")

DEVICE = f"""<?xml version="1.0"?><root xmlns="urn:schemas-upnp-org:device-1-0"><specVersion><major>1</major><minor>0</minor></specVersion>
<device><deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType><friendlyName>Fake TV (Docker)</friendlyName>
<manufacturer>Reel tests</manufacturer><modelName>FakeTV</modelName><UDN>uuid:7e1b0c5e-reel-fake-tv-000000000001</UDN>
<serviceList>{service("AVTransport")}{service("RenderingControl")}{service("ConnectionManager")}</serviceList></device></root>"""

SCPD = """<?xml version="1.0"?><scpd xmlns="urn:schemas-upnp-org:service-1-0"><specVersion><major>1</major><minor>0</minor></specVersion><actionList/><serviceStateTable/></scpd>"""

def clock(sec):
    sec = max(0, int(sec)); return f"{sec//3600}:{sec%3600//60:02d}:{sec%60:02d}"

def position():
    if not state["started"]: return 0
    end = state["paused_at"] or time.time()
    return end - state["started"]

def probe(url, what):
    # Prove the stream works: fetch its first MB like a TV would.
    try:
        req = urllib.request.Request(url, headers={"Range": "bytes=0-1048575", "User-Agent": "FakeTV DLNADOC/1.50"})
        with urllib.request.urlopen(req, timeout=15) as r:
            body = r.read()
            log(event="fetch", what=what, status=r.status, type=r.headers.get("Content-Type"), bytes=len(body),
                head=body[:48].decode("utf-8", "replace") if what == "subtitles" else None)
    except Exception as e:
        log(event="fetch", what=what, error=str(e))

def soap(action, body):
    return (f'<?xml version="1.0"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
            f's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body>'
            f'<u:{action}Response xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">{body}</u:{action}Response>'
            f'</s:Body></s:Envelope>')

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def send(self, code, body="", ctype="text/xml; charset=utf-8", extra=None):
        b = body.encode(); self.send_response(code); self.send_header("Content-Type", ctype); self.send_header("Content-Length", str(len(b)))
        for k, v in (extra or {}).items(): self.send_header(k, v)
        self.end_headers(); self.wfile.write(b)
    def do_GET(self):
        if self.path == "/description.xml": log(event="describe"); return self.send(200, DEVICE)
        if self.path.endswith(".xml"): return self.send(200, SCPD)
        self.send(404)
    def do_SUBSCRIBE(self):
        log(event="subscribe", path=self.path); self.send(200, extra={"SID": "uuid:fake-sub", "TIMEOUT": "Second-1800"})
    def do_UNSUBSCRIBE(self): self.send(200)
    def do_POST(self):
        data = self.rfile.read(int(self.headers.get("Content-Length", 0))).decode("utf-8", "replace")
        action = (self.headers.get("SOAPACTION", "").strip('"').split("#") + [""])[1]
        def arg(name):
            m = re.search(rf"<{name}[^>]*>(.*?)</{name}>", data, re.S); return m.group(1) if m else ""
        out = ""
        if action == "SetAVTransportURI":
            import html
            state.update(uri=html.unescape(arg("CurrentURI")), meta=html.unescape(arg("CurrentURIMetaData")), transport="STOPPED")
            subs = re.findall(r'(?:CaptionInfo[^>]*>|subtitleFileUri=")([^<"]+)', state["meta"])
            log(event="set_uri", uri=state["uri"], subtitles=subs, title=re.findall(r"<dc:title>(.*?)</dc:title>", state["meta"]))
        elif action == "Play":
            if state["paused_at"]: state["started"] += time.time() - state["paused_at"]; state["paused_at"] = None
            elif state["transport"] != "PLAYING": state["started"] = time.time()
            state["transport"] = "PLAYING"; log(event="play")
            threading.Thread(target=probe, args=(state["uri"], "media"), daemon=True).start()
            for s in re.findall(r'(?:CaptionInfo[^>]*>|subtitleFileUri=")([^<"]+)', state["meta"]):
                threading.Thread(target=probe, args=(s, "subtitles"), daemon=True).start()
        elif action == "Pause": state.update(paused_at=time.time(), transport="PAUSED_PLAYBACK"); log(event="pause")
        elif action == "Stop": state.update(transport="STOPPED", started=0.0, paused_at=None); log(event="stop")
        elif action == "Seek": log(event="seek", target=arg("Target"))
        elif action == "GetTransportInfo":
            out = f"<CurrentTransportState>{state['transport']}</CurrentTransportState><CurrentTransportStatus>OK</CurrentTransportStatus><CurrentSpeed>1</CurrentSpeed>"
        elif action == "GetPositionInfo":
            out = f"<Track>1</Track><TrackDuration>0:00:00</TrackDuration><TrackURI>{state['uri']}</TrackURI><RelTime>{clock(position())}</RelTime><AbsTime>{clock(position())}</AbsTime>"
        elif action == "GetMediaInfo": out = f"<CurrentURI>{state['uri']}</CurrentURI>"
        elif action == "GetVolume": out = f"<CurrentVolume>{state['volume']}</CurrentVolume>"
        elif action == "GetMute": out = "<CurrentMute>0</CurrentMute>"
        elif action == "GetProtocolInfo": out = "<Source></Source><Sink>http-get:*:video/x-matroska:*,http-get:*:video/mp4:*,http-get:*:*:*</Sink>"
        else: log(event="other", action=action)
        self.send(200, soap(action, out))

def ssdp():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("0.0.0.0", 1900))
    try:
        mreq = socket.inet_aton("239.255.255.250") + socket.inet_aton("0.0.0.0")
        s.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, mreq)
    except OSError: pass
    while True:
        data, addr = s.recvfrom(4096)
        if b"M-SEARCH" in data and (b"MediaRenderer" in data or b"ssdp:all" in data):
            log(event="m-search", src=addr[0])
            s.sendto((f"HTTP/1.1 200 OK\r\nCACHE-CONTROL: max-age=1800\r\nEXT:\r\nLOCATION: {DESC}\r\nSERVER: FakeTV/1.0 UPnP/1.0\r\n"
                      f"ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\nUSN: uuid:7e1b0c5e-reel-fake-tv-000000000001::urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n").encode(), addr)

threading.Thread(target=ssdp, daemon=True).start()
log(event="ready", description=DESC)
ThreadingHTTPServer(("0.0.0.0", PORT), H).serve_forever()
