#!/usr/bin/env python3
"""The measurement log on the card (psud's /measurements/log, the FPGA's measurement_logger): reads the log for
some seconds, as fast as psud gives it, and checks that

  - the records come without a gap: each answer starts where the last ended, each record's number is its place
    in the log, and the FPGA dropped none;
  - the clocks rise, and each channel comes at a steady rate (the same in both halves of the run);
  - every scaler channel is there;
  - the values agree with /system's measurements (the log's mean over the last 0.1 s, in the pages' signs).

    measurement_log_check.py ADDRESS [SECONDS]

The log comes at tens of MB/s: run it with Windows' Python under WSL (WSL's NAT loses packets at that rate), as
stream_check.py.
"""
import http.client
import json
import struct
import sys
import time


def get_json(connection, path):
    connection.request("GET", path)
    response = connection.getresponse()
    return json.loads(response.read())


def main():
    address = sys.argv[1]
    seconds = float(sys.argv[2]) if len(sys.argv) > 2 else 5.0
    host, _, port = address.partition(":")
    connection = http.client.HTTPConnection(host, int(port or 80), timeout=10)

    status = get_json(connection, "/measurements/log/status")
    if not status.get("ok"):
        print("no measurement log:", status)
        return 1
    channels = {c["channel"]: c for c in status["channels"]}
    clock_hz = status["clock_hz"]
    print(f"ring {status['ring_records']} records, {status['written']} written, {status['dropped']} dropped, "
          f"ready {status['ready']}")
    dropped_before = status["dropped"]

    # from the newest on
    next_record = status["written"]
    counts = {}
    first_clock = last_clock = None
    gaps = misnumbered = backwards = 0
    total = 0
    answers = 0
    halves = [{}, {}]
    recent = []          # (clocks, channel, value) of the last answers
    started = time.monotonic()
    while time.monotonic() - started < seconds:
        connection.request("GET", f"/measurements/log?from={next_record}")
        response = connection.getresponse()
        body = response.read()
        first = int(response.getheader("X-Log-First"))
        following = int(response.getheader("X-Log-Next"))
        if first != next_record:
            gaps += 1
            print(f"gap: asked for record {next_record}, the oldest held was {first}")
        answers += 1
        half = halves[0 if time.monotonic() - started < seconds / 2 else 1]
        for i in range(len(body) // 16):
            clocks, raw, last = struct.unpack_from("<QiI", body, 16 * i)
            channel, number = last & 0xff, last >> 8
            if number != (first + i) & 0xffffff:
                misnumbered += 1
            if last_clock is not None and clocks < last_clock:
                backwards += 1
            if first_clock is None:
                first_clock = clocks
            last_clock = clocks
            counts[channel] = counts.get(channel, 0) + 1
            half[channel] = half.get(channel, 0) + 1
            recent.append((clocks, channel, raw / (1 << 20)))
        total += len(body) // 16
        if len(recent) > 2_000_000:
            recent = recent[-1_000_000:]
        next_record = following
        if not body:
            time.sleep(0.002)
    elapsed = (last_clock - first_clock) / clock_hz if total > 1 else 0.0
    status = get_json(connection, "/measurements/log/status")
    system = get_json(connection, "/system")
    connection.close()

    ok = True
    rate = total / elapsed if elapsed else 0
    print(f"{total} records in {elapsed:.2f} s of the log ({rate / 1e6:.3f} M records/s, {rate * 16 / 1e6:.1f} MB/s), "
          f"{answers} answers; gaps {gaps}, misnumbered {misnumbered}, clocks backwards {backwards}, "
          f"dropped by the FPGA {status['dropped'] - dropped_before}")
    if gaps or misnumbered or backwards or status["dropped"] != dropped_before or total == 0:
        ok = False

    # the values: the mean of each channel's last 0.1 s against /system's (read just after)
    measured = {m["source"]: m["value"] for m in system["measurements"]}
    end = last_clock
    for channel in sorted(channels):
        c = channels[channel]
        n = counts.get(channel, 0)
        in_halves = [h.get(channel, 0) for h in halves]
        values = [v for (t, ch, v) in recent if ch == channel and end - t < 0.1 * clock_hz]
        mean = c["sign"] * sum(values) / len(values) if values else float("nan")
        expected = measured.get(c["source"], float("nan"))
        agrees = abs(mean - expected) <= 0.01 * abs(expected) + 0.5
        steady = n > 0 and abs(in_halves[0] - in_halves[1]) <= 0.05 * max(in_halves) + 2
        print(f"  channel {channel} {c['source']:16s} {n / elapsed if elapsed else 0:10.0f} /s "
              f"(halves {in_halves[0]}, {in_halves[1]})  log {mean:10.3f} {c['unit']}  /system {expected:10.3f}"
              f"{'' if agrees else '  DIFFERS'}{'' if steady else '  UNSTEADY'}")
        if n == 0 or not agrees:
            ok = False
    unknown = set(counts) - set(channels)
    if unknown:
        print("channels the scaler does not have:", sorted(unknown))
        ok = False
    print("ok" if ok else "FAILED")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
