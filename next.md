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

State 2026-12-05: the stream runs at the link's speed, 117 MB/s (PLAN.md phase 8 progress: the DDR at 3200 Mbps,
zero-copy sends from a ring in the kernel's contiguous memory). Steps 1 and 2 of the web GUI plan are done (the pages
checked in headless Edge, the scaling psud's, the system page) but for the panel's LCD, which is not connected;
step 3's loadable control programs are in (psud loads
them into the FPGA's processor; PLAN.md). The submodule fpga/source/hVHDL_microprogram_processor is on its local
branch `program-write-port` (one commit): push it to hVHDL before pushing this repository's commits that need it.
Next: the larger waveform table, then the power stage (step 4, with the user at the bench). Not yet done: (the power cycle is done: on
2026-12-05 the card came up by itself, golden image, then the flashed 3200 Mbps application image with the loader,
confirmed, the stream at 119 MB/s with every record in place). After a JTAG load use the application image,
not the golden one (issues.md 9).

Notes:
- The bench supply's current limit froze the card (issues.md 7): suspect it first when the console goes dead.
- Every FPGA change restarts Linux (no partial reconfiguration on Titanium): build both images, then a Linux build
  (it carries the application image), upload `update.raucb`, make a request within 180 s.
- Do not JTAG-load the card unless needed: it disables the FPGA's internal reconfiguration until a power cycle.
- `wsprobe.py`-style checks: a small raw-socket WebSocket client works (no websocket module on the PC).
