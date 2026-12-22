# Partial builds: the SoC frozen, the PSU logic rebuilt

Written 2026-12-19 from one evening's trial with Efinity 2026.2 on the Ti135N484C4. It tells what a partial
build is here, how to make one, what it saves and what it costs. **No image built this way has run on the
card yet**: the trial ended at bitstreams that meet timing.

**Measured before the eMMC host of our own** (the trial's tree was 1d59ff7). 0ff2e10 (2026-12-20) changed
`tz100_soc_platform.v` and its ports: every time, slack and cell count below is of the design before it, and the
box has not been tried with the larger SoC. The trial's `.part` file and bitstreams are deleted; the first step
now is a new export.

## What it is

Efinity's partitions (Partition Planner, beta, Titanium and Topaz only) let one instance of the design be
placed and routed once, saved to a file, and imported unchanged into later builds. Here the instance is
`u_platform` (`fpga/tz100_soc/tz100_soc_platform.v`): the soft logic around the hard RISC-V SoC, that is the
AXI interconnect, the eMMC host controller, the Ethernet MAC, the DMA and the hard SoC's wrapper. It is
27,000 of the design's 72,000 cells and none of it changes when the PSU logic is worked on.

A partial build then has two steps:

1. **Export**, once: the whole design is built with `u_platform` confined to a box on the chip. Efinity
   writes the SoC's netlist, placement and routing to `outflow_pex/tz100_soc_pex.SoC.part` (8 MB).
2. **Import**, every build after that: the design is built with that file in place of `u_platform`. The SoC's
   cells and wires go where the export put them; the PSU logic and the rest of the top level are synthesized,
   placed and routed as usual. `tz100_soc_platform.v` is replaced by a stub with its ports alone, so the SoC
   is not synthesized either.

This is one of several ways Efinity has to keep part of a build; the others are compared in
"The other ways" below.

## What it saves and what it costs

Measured on the application image, the same sources in every build:

| Build | Synthesis | Place and route | Whole flow |
|---|---|---|---|
| Plain (`build.sh compile`'s project) | 108 s | 72 s | 190 s |
| Import, the SoC's sources kept | 127 s | 68 s | 205 s |
| Import, the SoC as a stub | 62 s | 70 s | 142 s |

- **Time:** a quarter of the build, all of it synthesis. Place and route is no faster with 37 % of the cells
  fixed. Without the stub an import build is slower than a plain one.
- **The same SoC in every image:** all 28,717 cells of the partition (the SoC and its boundary) sat on the
  export's sites in both import builds, and the clock pairs that lie wholly inside the SoC kept their slack to
  the picosecond. The eMMC and DDR logic then has the same timing whatever the PSU logic does. This may be worth
  more than the time, given `FREEZES.md`; it counts only once such an image has run on the card.
- **Margin:** each of the SoC's 2,059 port bits becomes a LUT at the boundary, nothing is optimized across
  it, and the SoC may not leave its box. All builds met timing. Setup slack in ns, worst path per clock pair:

| Clocks | Plain | Export | Import | Import, stub |
|---|---|---|---|---|
| `clk_200m` rise to rise | 0.548 | 1.223 | 1.223 | 1.223 |
| `clk_200m` rise to fall | 0.948 | 0.630 | 0.676 | 0.676 |
| `clk_200m` to `clk_200m_shift` | 1.201 | 0.955 | 0.955 | 0.955 |
| `io_ddrMasters_0_clk` | 0.885 | 0.552 | 0.552 | 0.486 |
| `io_peripheralClk` | 1.302 | 1.067 | 1.067 | 0.931 |
| `psu_clk_200` | 1.708 | 1.282 | 1.264 | 1.106 |

  The export was placed with seed 2 and the others with seed 1, so part of the difference between the plain
  build and the rest is the seed's.

## How to make one

Everything is in `fpga/tz100_soc/`. `partition_trial.sh` is the trial's script, apart from `build.sh`: it
copies the application image's project under another name, adds the partition definition file to it and runs
Efinity into `outflow_<name>/`. `./build.sh peri` must have been run (the IPs and the interface file exist).

```
./partition_trial.sh pex soc_export.pdefn          # export: outflow_pex/tz100_soc_pex.SoC.part
STUB=1 ./partition_trial.sh pst soc_import.pdefn   # import: outflow_pst/tz100_soc_pst.hex and .bit
./partition_trial.sh pbase -                       # a plain build, to compare with
```

A third argument names one stage (`map`, `pnr`, `pgm`) in place of the whole flow.

The two definition files:

```
# Pdefn v0.3
SoC ; u_platform ; export ; { 3, 321, 3, 243 } ; false
```

```
# Pdefn v0.5
SoC ; u_platform ; ImportRoute ; outflow_pex/tz100_soc_pex.SoC.part ;
```

The fields are the partition's name, the instance's path from the top level (levels separated by `|`), the
type, and the box as `{ xMin, xMax, yMin, yMax }` or the file to import. The project file names the definition
file in `<efx:partition_definitions name="..."/>`, after `<efx:top_vhdl_arch>` in `<efx:design_info>`.

The types are `Region` (placement in a box, nothing saved), `Export`, and three imports: `ImportSyn` (the
netlist), `ImportPlace` (and the placement), `ImportRoute` (and the routing). The header's version decides what
is understood: v0.3, which Efinity's own examples use, knows only `import`; `ImportRoute` by name needs v0.5.

## Rules found on the Ti135

- **The box's rows** start at row 3 and are a multiple of 80 high (the regional clock rows): 3, 83, 163, 243,
  323, 403, 483. Other values stop the build at "not aligned to the clock network".
- **The box's columns** must be logic columns: 3 to 321. Columns 2 and 333 are I/O and are refused.
- **The box used** is columns 3 to 321, rows 3 to 243: the lower half, where the plain build puts the SoC
  anyway (next to the hard SoC and the DDR). It is not exclusive, and 6,600 cells of the rest were placed
  inside it. Efinix advises 15 to 25 % of spare logic in a box; this one holds about 64,000 logic cells for
  the SoC's 28,717.
- **Any change to the definition file means synthesis again**, a comment line included: place and route
  alone stops at "does not match the configuration used to compile the current design".
- **Only core logic** can be in a partition. The pins and the hard blocks stay in the interface file, which
  must be the same in the export and the import builds.
- **Clock ports** get no boundary LUT and are routed anew in every build.
- **Timing constraints** are not in the `.part` file: the import build needs the same `tz100_soc.sdc`. Imported
  cells carry the suffix `@SoC.0` in their names. No constraint names a cell inside `u_platform` today; one
  that did would have to match that name in an import build.
- **Unused ports** of the partition are kept: the builds with the partition have 395 inputs from the
  interface where the plain build has 310, and Efinity lists 389 ports of `u_platform` as undriven or unread.

## The other ways

Efinity 2026.2 has four mechanisms, and they differ in what is kept between builds. **Only `ImportRoute` was
tried here**; the rest of this section is from Efinity's help topics (`~/efinity/2026.2/doc/topics/`:
`efn-pp-*.html` for partitions, `syn-ooc*.html`, and `rcf-*.html` and `loc-*.html`).

| Way | What is kept | What is redone each build | Status |
|---|---|---|---|
| Partition, `ImportRoute` | netlist, placement, routing | the rest of the design | beta; the one tried here |
| Partition, `ImportPlace` | netlist, placement | routing inside the partition, and the rest | beta |
| Partition, `ImportSyn` | netlist | placement and routing of everything | beta |
| Out-of-context synthesis (`.ooc`) | netlist | placement and routing of everything | regular feature since 2025.2 |
| Location and routing constraints (`.placeloc`, `.rcf`) | placement and routes of chosen cells and nets | everything else | beta |
| Partition, `Region` | nothing: it only confines a module to a box | everything | beta |

- **`ImportRoute`** is the only one that keeps the frozen block's internal timing the same from build to
  build. The partition stays in its original box and can be imported only once.
- **`ImportPlace` and `ImportSyn`** are looser forms of the same flow. Both can be imported at an offset or
  several times, and can ignore the original box. Efinix says that routing an imported placement anew usually
  improves speed on designs that are not congested.
- **Out-of-context synthesis** works on the RTL: a module or IP core is synthesized once into an archive
  (`.ooc`, with a stub for the top level's synthesis) and instantiated as a black box. It needs no box and
  adds no boundary LUTs. The module's top level may not have parameters, and the archive is for one device.
- **Location and routing constraints** lock chosen cells and nets through files named in
  `efx_pnr_settings.ini`. They are meant for a handful of critical nets, such as a delay line, not for a
  block. LUT names can change when unrelated logic is synthesized again, and the files then need updating.

**For this design:** place and route took about 70 s whether the SoC was frozen or not, so the time saved was
all synthesis. Out-of-context synthesis of `u_platform` should save about as much without the box or the
boundary LUTs, and `tz100_soc_platform.v` has no parameters, so it qualifies; it has not been built that way.
`ImportRoute` is worth its costs only if the SoC's fixed layout is wanted for itself, for the eMMC's timing
for instance.

## When the export must be made again

The `.part` file holds the SoC as it was built. A new export, then new imports, after any of:

- a change in `tz100_soc_platform.v`, in Efinix's Ethernet and eMMC sources, or in an IP (`./build.sh peri`,
  `./build.sh ips`);
- a change in `u_platform`'s ports (the stub is written from the module's port list at each import build,
  and the top level must agree);
- another chip or timing model: an `ImportRoute` partition is refused on a device it was not made for;
- another box.

`outflow_pex/` is a build directory that git ignores. The `.part` file is as much a source of the import build
as the VHDL is: an image that is to be built again later needs that file kept somewhere.

## Open

- **The card.** No import image has been loaded. Until one has started Linux and psud and run the eMMC and the
  network, the method is unproven.
- **The golden image.** The trial built the application image only. The two roles differ in
  `build_info_pkg_<role>.vhd`, which the PSU side reads, so one export should serve both; this was not tried.
- **A placer crash.** The first export run died in the global placer with `SIGILL`. The same run repeated
  passed, and so did the five place and route runs after it. If it comes back, run the build again.
- **The beta.** The Partition Planner is beta in 2026.2, and its file format changed between the examples
  (v0.3) and the tool (v0.5).
- **`build.sh`.** If the method is kept, the export and the import belong there as commands, with the `.part`
  file's place decided. `partition_trial.sh` leaves
  `tz100_soc_<name>.xml`, `tz100_soc_<name>.peri.xml` and `work_*_<name>` in `fpga/tz100_soc/`, which
  `.gitignore` does not cover. Delete them by their whole names: `tz100_soc_p*` matches
  `tz100_soc_platform.v` too.
