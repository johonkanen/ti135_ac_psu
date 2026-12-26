//! psud: the Tz100 card's PSU daemon. Serves the pages (the oscilloscope, data collection, waveform and update
//! pages of web/), the scope and the supply over the pages' /ws WebSocket and the stream on port 5004, from the
//! PSU logic's registers (fpga/psu, UIO "psu") and the scope's capture ring in DDR (bus::Ring), and keeps
//! the face panel's LCD and touch screen (panel.rs).
//! The port of ti60_ac_inout_psu's Zephyr firmware (firmware/apps/scope) to Linux.
//!
//!   psud [--sim] [--http ADDRESS] [--stream ADDRESS] [--web DIR] [--files DIR] [--flash DIR]
//!
//! --sim runs without the card: a register file in memory and the software test signals for the captures, the
//! FPGA's flash partitions as files in --flash (default the files directory's flash/; fpga_golden there only if
//! put there).
//!
//! At start, on the golden FPGA image, psud may switch the FPGA to the application image (update.rs): the card
//! restarts with it.

#![recursion_limit = "256"]

mod bus;
mod capture;
mod config;
mod fpga;
mod levels;
mod measurement_log;
mod panel;
mod programs;
mod rauc;
mod scaling;
mod scope;
mod stream;
mod system;
mod tunables;
mod update;
mod web;

use std::path::PathBuf;
use std::process::exit;
use std::sync::Arc;

use bus::{RegisterBus, SimBus, UioMap};
use capture::{Capture, HwCapture, NoCapture, SimCapture};
use fpga::Fpga;
use tokio::signal::unix::{Signal, SignalKind, signal};

struct Options {
    sim: bool,
    http: String,
    stream: String,
    web_dir: PathBuf,
    files_dir: PathBuf,
    flash_dir: Option<PathBuf>,
}

fn options() -> Options {
    let mut o = Options {
        sim: false,
        http: "0.0.0.0:80".into(),
        stream: "0.0.0.0:5004".into(),
        web_dir: "/usr/share/psud/web".into(),
        files_dir: "/var/lib/psud".into(),
        flash_dir: None,
    };
    let mut args = std::env::args().skip(1);
    while let Some(arg) = args.next() {
        let mut value = || args.next().unwrap_or_else(|| { eprintln!("psud: {arg} needs a value"); exit(2) });
        match arg.as_str() {
            "--sim" => o.sim = true,
            "--http" => o.http = value(),
            "--stream" => o.stream = value(),
            "--web" => o.web_dir = value().into(),
            "--files" => o.files_dir = value().into(),
            "--flash" => o.flash_dir = Some(value().into()),
            _ => {
                eprintln!("usage: psud [--sim] [--http ADDRESS] [--stream ADDRESS] [--web DIR] [--files DIR] [--flash DIR]");
                exit(2);
            }
        }
    }
    o
}

fn open_card() -> std::io::Result<(Arc<dyn RegisterBus>, Box<dyn Capture>)> {
    let registers: Arc<dyn RegisterBus> = Arc::new(UioMap::open("psu", 0)?);
    let dma: Arc<dyn RegisterBus> = Arc::new(UioMap::open("psu", 1)?);
    let capture: Box<dyn Capture> = match HwCapture::open(registers.clone(), dma) {
        Ok(capture) => Box::new(capture),
        Err(e) => {
            // the supply, the pages, the updates and the confirmation of the FPGA image need no scope
            eprintln!("psud: NO SCOPE until psud starts again: {e}");
            Box::new(NoCapture)
        }
    };
    Ok((registers, capture))
}

/// the FPGA's flash partitions as files, for --sim
fn sim_flash(bus: Arc<dyn RegisterBus>, dir: PathBuf) -> update::FpgaUpdate {
    use update::{FileFlash, Flash};
    let open = |name: &str, size: u32| -> Option<Box<dyn Flash>> {
        std::fs::create_dir_all(&dir)
            .and_then(|_| FileFlash::open(&dir.join(name), size))
            .map_err(|e| eprintln!("psud: {}/{name}: {e}", dir.display()))
            .ok()
            .map(|f| Box::new(f) as Box<dyn Flash>)
    };
    let update = update::FpgaUpdate::new(bus, open("fpga_application", 0x60_0000), open("fpga_state", 0x1_0000), false);
    // the boot code's second slot, as started by a boot loader that knows it
    let update = match open("boot_b", 0x1f_0000) {
        Some(slot) => update.with_boot_b(slot, Some(update::BootInfo { slot_b: false, crc32: 0 }), dir.clone()),
        None => update,
    };
    // a golden image only when one was put there (images/golden.bin, say): uploads then checked against its chip
    match dir.join("fpga_golden").exists().then(|| open("fpga_golden", 0x60_0000)).flatten() {
        Some(golden) => update.with_golden(golden),
        None => update,
    }
}

/// The image's capabilities (register 1336, fpga_registers_pkg's capability_register): bit 0 the Ethernet transmit
/// checksum inserter. With it Linux leaves the TCP / UDP / IPv4 checksums to the FPGA (ethtool's tx: the efinix_tse
/// patch makes that NETIF_F_IP_CSUM, tseCore's own engine left off); without it, as with an older or golden image
/// built before the inserter, Linux computes them (the driver's default, also when psud never runs).
const CAPABILITY_REGISTER: u32 = 1336;
const CAPABILITY_TX_CHECKSUMS: u32 = 1;
/// bit 1: the TCP segmenter (tx_tso_segmenter): Linux sends TCP frames of up to 64 kB (ethtool's tso)
const CAPABILITY_TSO: u32 = 2;

fn transmit_checksums(bus: &dyn RegisterBus) {
    let capabilities = bus.read(CAPABILITY_REGISTER);
    let on = capabilities & CAPABILITY_TX_CHECKSUMS != 0;
    let tso = on && capabilities & CAPABILITY_TSO != 0;
    let setting = |b: bool| if b { "on" } else { "off" };
    let by = |b: bool| if b { "by the FPGA" } else { "by Linux" };
    match std::process::Command::new("ethtool").args(["-K", "eth0", "tx", setting(on), "tso", setting(tso)]).status() {
        Ok(s) if s.success() => eprintln!("psud: transmit checksums {}, TCP segmentation {}", by(on), by(tso)),
        Ok(s) => eprintln!("psud: ethtool -K eth0 tx {} tso {}: {s}", setting(on), setting(tso)),
        Err(e) => eprintln!("psud: ethtool: {e}"),
    }
}

/// Seconds since the SoC's reset: the processor's timer (200 MHz, the device tree's timebase-frequency), which
/// starts with the SoC, so the boot loader's, OpenSBI's and U-Boot's time is in it. None off the card.
fn seconds_since_reset() -> Option<f64> {
    #[cfg(target_arch = "riscv32")]
    {
        let ticks = loop {
            let (high, low, again): (u32, u32, u32);
            // SAFETY: reads the time CSR, which Linux lets programs read (its vDSO's clock does)
            unsafe { std::arch::asm!("rdtimeh {0}", "rdtime {1}", "rdtimeh {2}", out(reg) high, out(reg) low, out(reg) again) };
            if high == again {
                break (high as u64) << 32 | low as u64;
            }
        };
        let hz = std::fs::read("/proc/device-tree/cpus/timebase-frequency").ok()?;
        let hz = u32::from_be_bytes(hz.get(..4)?.try_into().ok()?);
        (hz > 0).then(|| ticks as f64 / hz as f64)
    }
    #[cfg(not(target_arch = "riscv32"))]
    None
}

/// What an open page compares with the hello after a reconnect to know that it runs scripts of another build
/// (it then loads itself again): psud itself, the pages' files (names, sizes, times) and the FPGA image.
fn build_id(web_dir: &std::path::Path, fpga_version: u32) -> String {
    use std::os::unix::fs::MetadataExt;
    let mut files: Vec<(String, u64, i64)> = Vec::new();
    let mut add = |path: &std::path::Path| {
        if let Ok(m) = std::fs::metadata(path) {
            files.push((path.file_name().unwrap_or_default().to_string_lossy().into_owned(), m.len(), m.mtime()));
        }
    };
    if let Ok(exe) = std::env::current_exe() {
        add(&exe);
    }
    if let Ok(entries) = std::fs::read_dir(web_dir) {
        for entry in entries.flatten() {
            add(&entry.path());
        }
    }
    files.sort();
    let mut hash: u64 = 0xcbf2_9ce4_8422_2325; // FNV-1a
    for byte in format!("{files:?}").bytes() {
        hash = (hash ^ byte as u64).wrapping_mul(0x0000_0100_0000_01b3);
    }
    format!("{hash:016x}-{fpga_version:08x}")
}

/// The FPGA writes the scope's ring and the measurement log's into memory of psud's by itself. When psud ends the memory
/// is Linux's again, so both are stopped first, whichever way main ends.
struct FpgaWriters {
    bus: Arc<dyn RegisterBus>,
    scope: Arc<scope::Scope>,
}

impl Drop for FpgaWriters {
    fn drop(&mut self) {
        // the lock is never given back: nothing arms the scope between here and the process's end
        let mut capture = std::mem::ManuallyDrop::new(self.scope.capture.lock().unwrap_or_else(|e| e.into_inner()));
        let scope = capture.end();
        let log = measurement_log::stop(self.bus.as_ref());
        for r in [&scope, &log] {
            if let Err(e) = r {
                eprintln!("psud: ends with the FPGA still writing its memory: {e}");
            }
        }
        if scope.is_ok() && log.is_ok() {
            eprintln!("psud: the scope and the measurement log stopped");
        }
    }
}

/// The signals that end psud (S01psud's stop and the shutdown send TERM), instead of ending it at once.
struct EndSignals {
    terminate: Signal,
    interrupt: Signal,
    hangup: Signal,
}

impl EndSignals {
    fn new() -> std::io::Result<EndSignals> {
        Ok(EndSignals {
            terminate: signal(SignalKind::terminate())?,
            interrupt: signal(SignalKind::interrupt())?,
            hangup: signal(SignalKind::hangup())?,
        })
    }

    async fn any(&mut self) -> &'static str {
        tokio::select! {
            _ = self.terminate.recv() => "TERM",
            _ = self.interrupt.recv() => "INT",
            _ = self.hangup.recv() => "HUP",
        }
    }
}

#[tokio::main]
async fn main() {
    exit(run().await)
}

/// psud until its end: the exit code. What must be put right before the process ends is dropped here.
async fn run() -> i32 {
    let o = options();
    if let Some(s) = seconds_since_reset() {
        eprintln!("psud: started {s:.2} s after the SoC's reset");
    }
    let (bus, capture): (Arc<dyn RegisterBus>, Box<dyn Capture>) = if o.sim {
        (Arc::new(SimBus::default()), Box::new(SimCapture::default()))
    } else {
        open_card().unwrap_or_else(|e| {
            eprintln!("psud: the card's registers: {e} (run with --sim without the card)");
            exit(1)
        })
    };
    if let Err(e) = std::fs::create_dir_all(&o.files_dir) {
        eprintln!("psud: {}: {e}", o.files_dir.display());
        exit(1);
    }
    let update = Arc::new(if o.sim {
        sim_flash(bus.clone(), o.flash_dir.clone().unwrap_or_else(|| o.files_dir.join("flash")))
    } else {
        update::FpgaUpdate::open_card(bus.clone())
            .with_marker(o.files_dir.join(".fpga_switching"))
            .with_card_boot_b(o.files_dir.clone())
    });
    if !o.sim {
        transmit_checksums(bus.as_ref());
    }
    let rauc = Arc::new(if o.sim { rauc::Rauc::none() } else { rauc::Rauc::open() });
    // the root filesystem's FPGA image into the flash if it differs (update.rs), then the golden image's decision:
    // switch to the application image (the card restarts) or stay. On the application image a newly installed
    // one is loaded at once.
    let bundled = !o.sim && update.install_bundled(std::path::Path::new(update::BUNDLED));
    if update.decide() || (bundled && update.running_application()) {
        update.switch();
    }
    // The network works when the gateway has answered (update.rs): the FPGA image and the boot code on trial are
    // confirmed and the Linux slot marked good without anybody asking the card. Looked for twice a second for
    // five minutes; a request served counts all along (web.rs).
    if !o.sim {
        let (update, rauc) = (update.clone(), rauc.clone());
        std::thread::spawn(move || {
            for _ in 0..600 {
                if update::gateway_answers() {
                    eprintln!("psud: the gateway answers: the network works");
                    update.network_works();
                    rauc.network_works();
                    return;
                }
                std::thread::sleep(std::time::Duration::from_millis(500));
            }
        });
    }

    // from here on the FPGA writes psud's memory: a signal ends psud through the select below
    let mut end = match EndSignals::new() {
        Ok(end) => end,
        Err(e) => {
            eprintln!("psud: signals: {e}");
            return 1;
        }
    };
    // the measurement log after the scope's ring, which comes first in the memory the FPGA may write
    let log = if o.sim {
        None
    } else {
        match measurement_log::MeasurementLog::start(bus.clone()) {
            Ok(log) => log.map(Arc::new),
            Err(e) => {
                eprintln!("psud: no measurement log: {e}");
                None
            }
        }
    };
    let scope = scope::Scope::new(Fpga::new(bus.clone()), capture, o.files_dir.join(".scope_settings.json"));
    let _writers = FpgaWriters { bus, scope: scope.clone() };
    // the control programs: the uploaded ones or those of this Linux, before anything runs them
    let programs = Arc::new(programs::Loaded::new(&o.files_dir, &o.web_dir));
    programs.start(&|p| scope.load_programs(p));
    scope.set_build(build_id(&o.web_dir, scope.fpga.fpga_version()));
    scope.start_threads();
    panel::Panel::new(scope.clone(), Some(update.clone()), o.files_dir.join(".touch_calibration"), panel::card_net)
        .start();

    let web = web::router(web::Web {
        scope: scope.clone(), update, rauc, web_dir: o.web_dir.clone(), files_dir: o.files_dir, programs,
        log: log.clone(),
    });
    let http = match tokio::net::TcpListener::bind(&o.http).await {
        Ok(listener) => listener,
        Err(e) => {
            eprintln!("psud: {}: {e}", o.http);
            return 1;
        }
    };
    let stream = match tokio::net::TcpListener::bind(&o.stream).await {
        Ok(listener) => listener,
        Err(e) => {
            eprintln!("psud: {}: {e}", o.stream);
            return 1;
        }
    };
    eprintln!("psud: {} on http://{}/, the stream on {}, pages from {}", if o.sim { "simulated card" } else { "card" },
              o.http, o.stream, o.web_dir.display());
    if let Some(s) = seconds_since_reset() {
        eprintln!("psud: serving {s:.2} s after the SoC's reset");
    }
    tokio::select! {
        r = axum::serve(http, web) => eprintln!("psud: the web server ended: {r:?}"),
        r = stream::serve(stream, scope, log) => eprintln!("psud: the stream server ended: {r:?}"),
        by = end.any() => {
            eprintln!("psud: ends (signal {by})");
            return 0;
        }
    }
    1
}
