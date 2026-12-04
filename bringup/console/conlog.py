"""Holds the card's console (CONSOLE, default /dev/ttyUSB2, 115200): logs every line with a timestamp to
console.log here, and sends what is written to the FIFO cmd.fifo (a literal \\x03 becomes Ctrl-C).
Run it in the background; con.sh and reload.sh talk through it."""
import os, threading, time
import serial

here = os.path.dirname(os.path.abspath(__file__))
fifo = os.path.join(here, "cmd.fifo")
if not os.path.exists(fifo):
    os.mkfifo(fifo)
port = serial.Serial(os.environ.get("CONSOLE", "/dev/ttyUSB2"), 115200, timeout=0.1)
log = open(os.path.join(here, "console.log"), "a", buffering=1)


def writer():
    while True:
        with open(fifo, "rb") as f:
            for line in f:
                port.write(line.replace(b"\\x03", b"\x03"))


threading.Thread(target=writer, daemon=True).start()
pending = b""
while True:
    data = port.read(4096)
    if data:
        pending += data
        *lines, pending = pending.split(b"\n")
        for line in lines:
            log.write(time.strftime("%H:%M:%S ") + line.decode(errors="replace").rstrip("\r") + "\n")
    elif pending:
        log.write(time.strftime("%H:%M:%S ") + pending.decode(errors="replace").rstrip("\r") + "\n")
        pending = b""
