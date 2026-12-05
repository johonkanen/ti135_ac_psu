# Drives a headless Edge over the DevTools protocol: opens a page, runs steps of JavaScript, saves a screenshot.
#   browser_page.py url out.png "js1" wait1 "js2" wait2 ...   (each js evaluated, its value printed, then the wait in s)
import socket, os, base64, json, sys, time, subprocess, urllib.request, struct, tempfile, shutil
EDGE = r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"
url, png, steps = sys.argv[1], sys.argv[2], sys.argv[3:]
profile = tempfile.mkdtemp(prefix="cdp_")
edge = subprocess.Popen([EDGE, "--headless=new", "--remote-debugging-port=9333", f"--user-data-dir={profile}",
                         "--window-size=1500,1000", "--no-first-run", "about:blank"],
                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    for _ in range(50):
        try:
            targets = json.load(urllib.request.urlopen("http://127.0.0.1:9333/json")); break
        except Exception: time.sleep(0.2)
    page = next(t for t in targets if t["type"] == "page")
    path = page["webSocketDebuggerUrl"].split("9333", 1)[1]
    s = socket.create_connection(("127.0.0.1", 9333))
    k = base64.b64encode(os.urandom(16)).decode()
    s.sendall(f"GET {path} HTTP/1.1\r\nHost: 127.0.0.1:9333\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {k}\r\nSec-WebSocket-Version: 13\r\n\r\n".encode())
    buf = b""
    while b"\r\n\r\n" not in buf: buf += s.recv(1)
    def read(n):
        d = b""
        while len(d) < n: d += s.recv(n - len(d))
        return d
    def recv():
        data = b""
        while True:
            h = read(2); n = h[1] & 0x7f
            if n == 126: n = struct.unpack(">H", read(2))[0]
            elif n == 127: n = struct.unpack(">Q", read(8))[0]
            data += read(n)
            if h[0] & 0x80: return data
    ident = 0
    def call(method, **params):
        global ident
        ident += 1
        p = json.dumps({"id": ident, "method": method, "params": params}).encode(); m = os.urandom(4)
        n = len(p); head = bytes([0x81]) + (bytes([0x80 | n]) if n < 126 else bytes([0x80 | 126]) + struct.pack(">H", n))
        s.sendall(head + m + bytes(c ^ m[i % 4] for i, c in enumerate(p)))
        while True:
            r = json.loads(recv())
            if r.get("id") == ident: return r.get("result", r)
    call("Runtime.enable"); call("Page.enable"); call("Page.navigate", url=url); time.sleep(3)
    for js, wait in zip(steps[0::2], steps[1::2]):
        r = call("Runtime.evaluate", expression=js, returnByValue=True, awaitPromise=True)
        print(">", js[:70].replace("\n", " "), "=>", json.dumps(r.get("result", {}).get("value", r.get("exceptionDetails", {}).get("text")))[:900])
        time.sleep(float(wait))
    shot = call("Page.captureScreenshot", format="png")
    open(png, "wb").write(base64.b64decode(shot["data"]))
finally:
    edge.terminate(); time.sleep(1); shutil.rmtree(profile, ignore_errors=True)
