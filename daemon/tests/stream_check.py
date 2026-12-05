# stream_check.py host divider seconds [stall]: run on the PC (natively, not through WSL's NAT); stall: the
# client stops reading for that many seconds after 2 s. A stall the ring holds must cost nothing; a longer one
# must end the stream (a reset) with every record received before it in place.
import socket, os, base64, json, sys, time
from array import array
H = sys.argv[1]; DIV = int(sys.argv[2]); SECONDS = float(sys.argv[3])
def ws_connect(port, path):
    s = socket.create_connection((H, port), timeout=10); s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 8 << 20)
    k = base64.b64encode(os.urandom(16)).decode()
    s.sendall(f"GET {path} HTTP/1.1\r\nHost: {H}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {k}\r\nSec-WebSocket-Version: 13\r\n\r\n".encode())
    buf = b''
    while b'\r\n\r\n' not in buf: buf += s.recv(1)
    return s
def send(s, obj):
    p = json.dumps(obj).encode(); m = os.urandom(4)
    s.sendall(bytes([0x81, 0x80 | len(p)]) + m + bytes(c ^ m[i % 4] for i, c in enumerate(p)))
c = ws_connect(80, '/ws'); send(c, {"type": "config", "config": {"divider": DIV, "sources": list(range(8))}}); time.sleep(0.5)
s = ws_connect(5004, '/'); s.settimeout(3); ended = ''
MESSAGE = 65520 * 16; FRAME = 10 + MESSAGE
STALL = float(sys.argv[4]) if len(sys.argv) > 4 else 0; stalled = False
data = bytearray(int(SECONDS * 130e6) + FRAME); view = memoryview(data); got = 0; t0 = time.time()
while time.time() - t0 < SECONDS and got < len(data) - (1 << 20):
    try:
        n = s.recv_into(view[got:got + (1 << 20)])
    except OSError as e:
        ended = f"the connection ended ({type(e).__name__})"; break
    if n == 0: ended = "the card closed the stream"; break
    got += n
    if STALL and not stalled and time.time() - t0 > 2:
        stalled = True; time.sleep(STALL)
elapsed = time.time() - t0
s.close()
if ended: time.sleep(1)
send(c, {"type": "config", "config": {"divider": 124}})
messages = got // FRAME
counter = array('h')
for m in range(messages):
    at = m * FRAME
    assert data[at] == 0x82 and data[at + 1] == 127 and int.from_bytes(data[at + 2:at + 10], 'big') == MESSAGE, f"frame header of message {m}"
    a = array('h'); a.frombytes(view[at + 10:at + FRAME]); counter.extend(a[7::8])
first = counter[0] & 0xffff
pattern = array('h', [((first + i + 0x8000) & 0xffff) - 0x8000 for i in range(65536)])
expected = (pattern * (len(counter) // 65536 + 1))[:len(counter)]
if counter == expected:
    print(f"{got / 1e6:.1f} MB in {elapsed:.2f} s ({got / elapsed / 1e6:.1f} MB/s): {messages} messages, {len(counter)} records, the counter continuous through all of them" + (f"; {ended}" if ended else ""))
else:
    bad = next(i for i in range(len(counter)) if counter[i] != expected[i])
    print(f"{got / 1e6:.1f} MB in {elapsed:.2f} s: the counter breaks at record {bad} (message {bad // 65520}, record {bad % 65520} of it): {list(counter[bad - 2:bad + 3])}")
