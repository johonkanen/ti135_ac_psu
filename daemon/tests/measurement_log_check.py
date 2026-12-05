#!/usr/bin/env python3
"""The measurement log on the card (the FPGA's measurement_logger; psud's /measurements/log and the stream port's
/log): follows the log for some seconds on the stream's port and checks that

  - the records come without a gap: each message starts where the last ended, each record's number is its place in
    the log, and the FPGA dropped none;
  - the clocks rise, and each channel comes at a steady rate (the same in both halves of the run);
  - every scaler channel is there;
  - the values agree with /system's measurements (the log's mean over the last 0.1 s, in the pages' signs);
  - /measurements/log answers with the records and the numbers its headers say.

    measurement_log_check.py ADDRESS [SECONDS]

The log comes at tens of MB/s: run it with Windows' Python under WSL (WSL's NAT loses packets at that rate), as
stream_check.py. The records are kept as they come and looked at after the run.
"""
import base64
import http.client
import json
import os
import socket
import struct
import sys
import time


def get_json(host, path):
    connection = http.client.HTTPConnection(host, 80, timeout=10)
    connection.request("GET", path)
    answer = json.loads(connection.getresponse().read())
    connection.close()
    return answer


def ws_connect(host, port, path):
    s = socket.create_connection((host, port), timeout=10)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 8 << 20)
    key = base64.b64encode(os.urandom(16)).decode()
    s.sendall(f"GET {path} HTTP/1.1\r\nHost: {host}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
              f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n".encode())
    reply = b""
    while b"\r\n\r\n" not in reply:
        reply += s.recv(1)
    if b" 101 " not in reply.split(b"\r\n")[0]:
        raise RuntimeError(reply.decode(errors="replace"))
    return s


def frames(data):
    """the server's frames in data: (opcode, payload), as far as they are whole"""
    at = 0
    while at + 2 <= len(data):
        opcode, n = data[at] & 0x0f, data[at + 1] & 0x7f
        head = 2
        if n == 126:
            n, head = int.from_bytes(data[at + 2:at + 4], "big"), 4
        elif n == 127:
            n, head = int.from_bytes(data[at + 2:at + 10], "big"), 10
        if at + head + n > len(data):
            return
        yield opcode, memoryview(data)[at + head:at + head + n]
        at += head + n


def http_check(host):
    """one answer of /measurements/log: the records numbered as X-Log-First says, X-Log-Next after them"""
    connection = http.client.HTTPConnection(host, 80, timeout=10)
    connection.request("GET", "/measurements/log?from=0")
    response = connection.getresponse()
    body = response.read()
    first, following = int(response.getheader("X-Log-First")), int(response.getheader("X-Log-Next"))
    connection.close()
    numbered = all(struct.unpack_from("<I", body, 16 * i + 12)[0] >> 8 == (first + i) & 0xffffff
                   for i in range(len(body) // 16))
    ok = numbered and following == first + len(body) // 16 and len(body) > 0
    print(f"/measurements/log?from=0: {len(body) // 16} records from {first}, next {following}, "
          f"numbers {'right' if numbered else 'WRONG'}")
    return ok


def main():
    host = sys.argv[1]
    seconds = float(sys.argv[2]) if len(sys.argv) > 2 else 5.0

    status = get_json(host, "/measurements/log/status")
    if not status.get("ok"):
        print("no measurement log:", status)
        return 1
    channels = {c["channel"]: c for c in status["channels"]}
    clock_hz = status["clock_hz"]
    print(f"ring {status['ring_records']} records, {status['written']} written, {status['dropped']} dropped, "
          f"ready {status['ready']}")
    dropped_before = status["dropped"]
    ok = http_check(host)

    # the log followed from the newest record on
    s = ws_connect(host, 5004, f"/log?from={status['written']}")
    s.settimeout(3)
    data = bytearray(int(seconds * 60e6) + (4 << 20))
    view = memoryview(data)
    got = 0
    ended = ""
    started = time.monotonic()
    while time.monotonic() - started < seconds and got < len(data) - (1 << 20):
        try:
            n = s.recv_into(view[got:got + (1 << 20)])
        except OSError as e:
            ended = f"the connection ended ({type(e).__name__})"
            break
        if n == 0:
            ended = "the card closed it"
            break
        got += n
    fetched = time.monotonic() - started
    s.close()
    status = get_json(host, "/measurements/log/status")
    system = get_json(host, "/system")
    print(f"received {got / 1e6:.1f} MB in {fetched:.2f} s ({got / fetched / 1e6:.1f} MB/s){'; ' + ended if ended else ''}")

    counts = {}
    first_clock = last_clock = None
    gaps = misnumbered = backwards = messages = 0
    total = 0
    expected_first = None
    clocks_of = []
    closes = []
    for opcode, payload in frames(view[:got]):
        if opcode == 0x8:
            closes.append(bytes(payload[2:]).decode(errors="replace"))
            continue
        messages += 1
        first = int.from_bytes(payload[:8], "little")
        if expected_first is not None and first != expected_first:
            gaps += 1
            print(f"gap: expected record {expected_first}, the message starts at {first}")
        records = (len(payload) - 8) // 16
        for i in range(records):
            clocks, raw, last = struct.unpack_from("<QiI", payload, 8 + 16 * i)
            channel, number = last & 0xff, last >> 8
            if number != (first + i) & 0xffffff:
                misnumbered += 1
            if last_clock is not None and clocks < last_clock:
                backwards += 1
            if first_clock is None:
                first_clock = clocks
            last_clock = clocks
            counts[channel] = counts.get(channel, 0) + 1
            clocks_of.append((clocks, channel, raw))
        total += records
        expected_first = first + records
    if closes:
        print("closed by the card:", closes)
        ok = False

    elapsed = (last_clock - first_clock) / clock_hz if total > 1 else 0.0
    rate = total / elapsed if elapsed else 0
    print(f"{total} records in {elapsed:.2f} s of the log ({rate / 1e6:.3f} M records/s, {rate * 16 / 1e6:.1f} MB/s), "
          f"{messages} messages; gaps {gaps}, misnumbered {misnumbered}, clocks backwards {backwards}, "
          f"dropped by the FPGA {status['dropped'] - dropped_before}")
    if gaps or misnumbered or backwards or status["dropped"] != dropped_before or total == 0:
        ok = False

    middle = (first_clock + last_clock) // 2 if total else 0
    halves = [{}, {}]
    for clocks, channel, _ in clocks_of:
        half = halves[0 if clocks < middle else 1]
        half[channel] = half.get(channel, 0) + 1
    measured = {m["source"]: m["value"] for m in system["measurements"]}
    for channel in sorted(channels):
        c = channels[channel]
        n = counts.get(channel, 0)
        in_halves = [h.get(channel, 0) for h in halves]
        values = [raw / (1 << 20) for (t, ch, raw) in clocks_of[-2_000_000:]
                  if ch == channel and last_clock - t < 0.1 * clock_hz]
        mean = c["sign"] * sum(values) / len(values) if values else float("nan")
        expected = measured.get(c["source"], float("nan"))
        agrees = abs(mean - expected) <= 0.01 * abs(expected) + 0.5
        steady = n > 0 and abs(in_halves[0] - in_halves[1]) <= 0.01 * max(in_halves) + 2
        print(f"  channel {channel} {c['source']:16s} {n / elapsed if elapsed else 0:10.0f} /s "
              f"(halves {in_halves[0]}, {in_halves[1]})  log {mean:10.3f} {c['unit']}  /system {expected:10.3f}"
              f"{'' if agrees else '  DIFFERS'}{'' if steady else '  UNSTEADY'}")
        if not (agrees and steady):
            ok = False
    unknown = set(counts) - set(channels)
    if unknown:
        print("channels the scaler does not have:", sorted(unknown))
        ok = False
    print("ok" if ok else "FAILED")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
