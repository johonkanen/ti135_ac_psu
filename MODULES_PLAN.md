# FPGA modules: plan for the next agent

Written 2026-12-05 for a fresh Claude agent that continues the FPGA module work. Read this file whole first, then
`PLAN.md`, `next.md` and `issues.md`. Do the tasks in order; each is a commit of its own.

To start the agent: *"Read MODULES_PLAN.md in ~/dev/tz100_ac_psu and do task 1. Follow its rules. Stop at the
end of the task and report."* Give it one task at a time; task 5 is a design proposal only.

## What the project is

The AC in/out power supply (from ti60_ac_inout_psu) on the efinix_soc_board card: a Ti135N484C4 FPGA with a hard
quad-core RISC-V running Linux (Buildroot), a Rust daemon (`daemon/`, psud) that talks to the FPGA logic through
a register bus and serves the web pages and the scope's stream. The FPGA logic is VHDL under `fpga/psu` (the
PSU's own) and `fpga/source` (modules and submodule libraries); the card's top level is
`fpga/tz100_soc/tz100_soc_top.vhd`, Efinix's Verilog modules are in `fpga/tz100_soc/tz100_soc_platform.v`.

## Rules (the user's; do not break them)

- **The power stage stays off.** Never enable the gate drivers or their supplies, never change what drives the
  gates without the user's review (task 5). The card's board files (efinix_soc_board/kicad) are not touched.
- **The card is written over the network only.** No JTAG, no serial console: the adapter is detached. FPGA
  images reach the card inside the Linux update bundle; psud installs the application image and reloads to it.
  A bad bundle falls back (RAUC A/B, the FPGA's fallback timer). Do not write the golden image or the boot code
  unless the user asks: a failure there needs JTAG. Do not ask the user for power cycles unless needed.
- **Every module has a package and in/out records for its ports** (clocks, resets and a stream's ready may stay
  scalars). Interfaces that other modules call are procedures and functions on those records, in the manner of
  `fpga_interconnect_pkg` (the register bus: `init_bus`, `connect_data_to_address`,
  `write_is_requested_to_address`, `get_data`) and `fpga/source/axi_master/axi_master_pkg.vhd`
  (`init_memory_access`, `request_write`, `request_read`, `memory_is_busy`, `write_is_done`, `read_is_ready`,
  `get_read_data`, `access_failed`).
- **Signals to asynchronous inputs of hard blocks come straight from flip-flops** (a decoded `cfg_CONFIG` once
  made reloads fail, issues.md 11). Clock crossings are explicit modules (`apb_cdc`, `memory_access_cdc`,
  `async_fifo`) with `async_reg` on the synchronisers.
- Efinix's sources stay in the `fpga/efinix_ess` submodule. The other submodules (`fpga/source/fpga_scope`,
  `hVHDL_*`, `fpga_communication`) are the user's own libraries on GitHub: do not edit them in place; new modules
  go under `fpga/source/<area>/` or `fpga/psu/`.
- Comments are prose in the existing files' manner: what the thing is and why, in full sentences, no "we".
  Match the surrounding code. Refer to people as they/them.
- **Commit before building images** (an image carries its commit's hash), then build, install, verify,
  **commit and push** to `origin main` (GitHub johonkanen/ti135_ac_psu, public). End every commit message with:

      Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
      Claude-Session: <the session's link>

- The register map is in `fpga/psu/fpga_registers_pkg.vhd`; psud has the same numbers (`daemon/src/fpga.rs`,
  `capture.rs`, ...). A new feature psud must detect gets a capability bit (register 1336; bits 0..5 used, the
  value set in `psu_core.vhd`), and psud keeps working with images that lack it (the golden image fda392d has
  0x0F).

## How to build and check

Testbenches (VUnit with nvc, 182 of them now; all must pass):

    cd ~/dev/tz100_ac_psu && python3 vunit_run.py -p 8              # all
    python3 vunit_run.py "*ring_writer*" -p 4                        # some

New VHDL files: add them to `vunit_run.py` (most directories are globbed) **and** to
`fpga/tz100_soc/make_project.py`'s list, in dependency order (a package before its users).

FPGA images (Efinity 2026.2), one after the other, never in parallel:

    cd fpga/tz100_soc
    ./build.sh golden && ./build.sh compile && ./build.sh images
    grep -m1 "^Slack" outflow_application/tz100_soc_application.timing.rpt    # must be positive
    # errors: outflow_application/tz100_soc_application.err.log

Daemon: `cd daemon && PATH=$HOME/.cargo/bin:$PATH cargo test` (47 tests). Linux bundle with psud and the FPGA
image: `cd linux && ./build.sh` (rebuilds psud every time) -> `linux/output/images/update.raucb`.

On the card (it is at `$(bringup/find_card.sh)`, the address changes):

    IP=$(bringup/find_card.sh)
    curl -s -m 300 -X POST --data-binary @linux/output/images/update.raucb http://$IP/update
    # ~3 minutes: Linux reboots, psud installs the FPGA image and reloads to it
    curl -s http://$IP/update      # "fpga": role application, version = 0 + the commit's 7 hex digits, confirmed
    curl -s http://$IP/system      # measurements; "log": psud's messages
    bringup/card.sh 'command'      # SSH as admin/admin with sudo; devmem works (register r at 0xe8100000 + 4 r)

    PY=/mnt/c/Users/jaarh/AppData/Local/Programs/Python/Python311/python.exe
    (cd /mnt/c && $PY 'C:\Users\jaarh\AppData\Local\Temp\streamcheck.py' $IP 16 6)     # ~120 MB/s, continuous
    (cd /mnt/c && $PY 'C:\Users\jaarh\AppData\Local\Temp\capcheck.py' $IP 4000000)     # lost 0, continuous
    timeout 120 python3 daemon/tests/test_end_to_end.py $IP:80                          # ok

(Copies of the Windows-side checks are in `daemon/tests/stream_check.py` and `capture_check.py`.) Expected
measurements with the power stage off: vdc_out 1.6–2.1, vfilt_out ≈ 498.5, vdc_in 0.9, iac_out 126.7,
i_dab 127.2, vfilt_in 499.4, vac_in −485.5. A task is done when all of this is as before plus the task's own
check.

## Where things are

| What | Where |
|---|---|
| PSU logic, its register blocks | `fpga/psu/psu_core.vhd`, `psu_core_pkg.vhd`, `fpga_registers_pkg.vhd` |
| Top level, pins, clock crossings | `fpga/tz100_soc/tz100_soc_top.vhd` |
| Efinix plumbing, DDR interconnect | `fpga/tz100_soc/tz100_soc_platform.v` (`AXIM_DEV` masters: `MTSE` 0, `M_EMMC_HC` 1, `M_SCOPE` 2, `M_LOGIC` 3; each needs an id in both `axi4_id_seq` id lists) |
| Memory access, ring writer | `fpga/source/axi_master/` (`axi_master_pkg`, `axi_master`, `memory_access_cdc`, `ring_writer_pkg`, `ring_writer`; testbenches and `sim/axi_memory_model.vhd` in `sim/`) |
| Scope | `fpga/psu/scope/scope_subsystem.vhd` (probes, the ring writer), `fpga/source/fpga_scope/source/scope_capture.vhd` (submodule) |
| Measurements | `fpga/source/measurements/` (`measurement_scaler`, `scaler_channels_pkg`: 9 channels) |
| Ethernet transmit path | `fpga/source/ethernet/` (`eth_stream_pkg`, `eth_tx_path`, `tx_tso_segmenter`, `tx_checksum_inserter`) |
| psud's capture ring | `daemon/src/capture.rs` (`HwCapture`), `bus.rs` (`Ring::allocate`: contiguous memory from `/dev/dma_heap/linux,cma`) |
| Memory the FPGA may write | the device tree's `linux,cma`: 0x1f000000..0x3fffffff (528 MB); the scope's ring takes 512 MB of it |

Clocks: the PSU logic runs at 125 MHz (`io_tseClk`), the DDR port and its interconnect at 200 MHz
(`io_ddrMasters_0_clk`), 128-bit data, 32-bit addresses.

## Task 1: bursts in the memory access

(Done 2026-12-05, commit 38981a5; its record in `git show 222ef6f:PLAN.md`, "Blocks in the memory access".)

`axi_master` moves one 32-bit word per request (one beat, two clock crossings: ~0.2 µs a word). Add block
transfers so a module can read or write many words at the port's speed.

- In `axi_master_pkg`: block requests of up to 256 beats (4 kB, never across a 4 kB page) of 128-bit words, and
  a per-beat handshake the user drives with calls (for example `request_block_read(request, address, beats)`,
  `block_data_is_ready(response)`, `get_block_data(response)`, `request_block_write(...)`,
  `block_data_is_wanted(response)`, `write_block_data(request, data)`; choose the names to match the package).
  The single-word calls keep working unchanged.
- The crossing: block data goes through `async_fifo`s (one each way) rather than toggles; keep
  `memory_access_cdc`'s single-word path.
- The window check covers the whole block.
- Testbench: extend `axi_master_tb` (random stalls, both directions, blocks at a page's end, a block that would
  cross a page refused, a block outside the window refused, mixed with single words).
- Card check: extend `psu/memory_access_test` (registers 1380..; there is room up to 1389) with a block write of
  a counter pattern and a block read that checks it in the FPGA, and `bringup/memory_access_test.sh` with Linux
  reading the block back. Note the test address is inside the scope's ring: only while no capture runs.

## Task 2: the measurement log in DDR

(Done 2026-12-05, commits abb2bc2 and 5575510; `git show 222ef6f:PLAN.md`, "The measurement log". The log comes at 25 MB/s, so the
4 MB ring holds 0.17 s; a longer history needs a larger ring or fewer records, the user's choice.)

The user asked whether the FPGA buffers the measurements to DDR. The scope does (the selected channels at the
sample rate); this task adds a log of **every scaled measurement as it arrives**, so psud and the web pages can
read history without a capture.

- A module in `fpga/source/measurements/` (for example `measurement_logger` with its package) that takes
  `measurement_scaler`'s output record (`scaled_measurements_record`: `values`, `ready` a clock's strobe,
  `channel`) and writes one 16-byte record per new value through a `ring_writer`: a 64-bit count of 125 MHz
  clocks since start, the channel, the value (fixed point, 20 fractional bits). Document the record layout in
  the package.
- Its own interconnect master: `AXIM_DEV` 5, `M_LOG` 4, ids in both `axi4_id_seq` lists, ports through the
  platform and the top level as the scope's (`scope_*` in both files are the model to copy).
- Registers (next free block, for example 1400..1405): the ring's address and records (taken at a restart
  command), status (ready, refused, memory errors), records written (64-bit as two words). Capability bit 6.
- Memory: the scope's ring uses 512 of the 528 MB the FPGA may write. Check `CmaFree` in `/proc/meminfo` on the
  card before choosing; a ring of 4 MB (262144 records) should fit. If it does not, ask the user before making the
  scope's ring smaller (`scope_subsystem`'s `g_deep_records`).
- psud: allocate the ring (`Ring::allocate`), give its place, restart it at start, and serve the records: an
  HTTP endpoint (for example `GET /measurements/log?from=<record>` returning the binary records since then, and
  the newest record's number) in `web.rs`. Unit tests for the parsing.
- Testbench for the logger (with `axi_memory_model`): records in order, every strobe logged, the counter rising,
  wrap-around.
- Card check: a script under `daemon/tests/` that reads the log for some seconds and checks every channel is
  there at its expected rate, the counts continuous, and the values agree with `/system`'s measurements.

## Task 3: `axi_stream_pkg`

(Done 2026-12-05, commits 521d5a0 and 7e307dc; `git show 222ef6f:PLAN.md`, "axi_stream_pkg".)

Our AXI streams are written out by hand in each module (`tx_tso_segmenter`, `tx_checksum_inserter`,
`eth_tx_path`; `eth_stream_pkg` has only a record).

- `fpga/source/common/axi_stream_pkg.vhd`: a stream record with the data's width left open (as `async_fifo_pkg`
  does), the ready as its own record or signal, and calls such as `init_stream`, `write_stream(data, last)`,
  `stream_is_ready`, `write_was_accepted`, `stream_data_is_valid`, `get_stream_data`, `stream_is_last`.
- Make `eth_stream_pkg`'s record a use of it (or replace it), and the three Ethernet modules use the calls.
- The Ethernet testbenches (`tx_tso_segmenter_tb`, `tx_checksum_inserter_tb`, `tx_tso_chain_tb`) must pass
  unchanged in what they check.
- Card check: the stream check and end-to-end test (the stream goes through this path), and
  `bringup/card.sh 'nstat -az TcpRetransSegs TcpOutSegs'` before and after a 6 s stream: retransmissions stay
  a handful in hundreds of thousands of segments.

## Task 4: the module bodies on their records

(Done 2026-12-06, commits 82ba67d to 20737c1, checked on the card with build 20737c1. Left with their glue on
purpose: async_fifo, input_boost_control's outputs, ad_subsystem's scope and pins outputs. Build 6c7d255 could not
stop its fallback timer: a port's field as an instance's actual, see PLAN.md's rules.)

Each converted module keeps its old port names as internal signals glued to the record fields at the top of its
architecture ("-- the ports' records by the names used here"). Remove the glue: the body uses the fields. One
module or a few related ones per commit, testbenches after each, an Efinity build and a card check at the end of
the task. Keep behaviour identical; this is renaming only. Start with the small ones (`gate_power`,
`supply_sequencer`, `dhb_test`, `output_bridge_test`), leave `psu_core` last.

## Task 5: the overlaps in driving the power stage (proposal only)

(Proposal in PLAN.md, section 2. The user decided on 2026-12-06 that the precharge margin is in volts; the rest
waits for the user's review.)

`PLAN.md` lists what is left from the conversion of the Ti60 design: the bridges' drivers apart from their
tests (`dhb_test`, `output_bridge_test`), the sequencer using the drivers' records instead of their registers'
meaning; the DHB's voltage loop onto the microprogram processor and one filtering of the DC links instead of
three; one module for the trips, the watchdogs and why the supply stopped. These change how the gates are
driven. **Write a design proposal** (a section in `PLAN.md`: what moves where, the records, the testbenches that
prove the behaviour is unchanged, the bench steps with the power stage) and stop: the user reviews it and does
the bench work with the agent.

## When a task is done

Report to the user: what was built, the test and build results (slack), the card checks with their numbers, what
is left. Record it in the commit messages and `next.md`, keep `PLAN.md` to what is still to do, update `next.md` if the card's state
changed, commit and push.
