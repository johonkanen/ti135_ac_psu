# Next

Written 2026-12-04 for the next session. Read `issues.md` (the card's state) and `PLAN.md` ("Web GUI and control
application on Linux": the plan, the user's decisions, the order). The card runs this repository's images and is
updated over the network only (issues.md, bench setup).

1. **Step 1 of the web GUI plan, without the power stage**: the port 5004 stream and its rate (PLAN.md phase 8,
   62.5 MB/s at the Ti60's maximum; `web/collect.html`), the waveform page (load and status), the face panel's LCD
   and touch, settings kept over a reboot and an update; rename the pages (titles still "Ti60").
2. Then: scaling owned by psud, a system page; loadable microprograms; the power stage with the user at the bench.
3. Waiting for the user: the corrupted-image test (needs a power cycle after it), and whether to take the scope
   ring past 64 MB (scatter-gather DMA).

Notes:
- Every FPGA change restarts Linux (no partial reconfiguration on Titanium): build both images, then a Linux build
  (it carries the application image), upload `update.raucb`, make a request within 180 s.
- Do not JTAG-load the card unless needed: it disables the FPGA's internal reconfiguration until a power cycle.
- `wsprobe.py`-style checks: a small raw-socket WebSocket client works (no websocket module on the PC).
