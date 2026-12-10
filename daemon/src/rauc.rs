//! Linux's A/B update through RAUC (linux/br2-tz100/board/tz100_psu: rootfs_overlay/etc/rauc/system.conf,
//! u-boot/tz100_env.txt). The eMMC has two root slots, each a whole Linux (the kernel in /boot) with psud and the
//! FPGA application image it brings along (update.rs: install_bundled). A bundle (update.raucb, signed, from
//! linux/build.sh) uploaded to /update goes into the slot not running; U-Boot boots it next, three tries, and
//! falls back to the other slot unless the new one marks itself good. psud marks the booted slot good once the
//! network works (a request served, then MARK_GOOD_AFTER), as it confirms the FPGA application image.
//!
//! RAUC runs as a command (no D-Bus service on the card): rauc install, rauc status.

use std::path::Path;
use std::process::Command;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use serde_json::{Value, json};

const BOOT_ENVIRONMENT: &str = "/usr/sbin/tz100-bootenv";
const SYSTEM_CONF: &str = "/etc/rauc/system.conf";
/// an uploaded bundle, on the data partition (4 GiB), deleted after its install
pub const BUNDLE_PATH: &str = "/data/update.raucb";
/// a bundle is a squashfs image
pub const BUNDLE_MAGIC: &[u8; 4] = b"hsqs";
/// a slot's root filesystem, compressed (1 GiB slots)
pub const BUNDLE_MAX: u64 = 1 << 30;
/// the network has worked for this long: the booted slot is good
const MARK_GOOD_AFTER: Duration = Duration::from_secs(10);

pub struct Rauc {
    available: bool,
    network_seen: AtomicBool,
    installing: AtomicBool,
}

/// runs rauc; its standard output, or the end of what it printed when it fails
fn rauc(args: &[&str]) -> Result<String, String> {
    let out = Command::new("rauc").args(args).output().map_err(|e| format!("rauc: {e}"))?;
    let stdout = String::from_utf8_lossy(&out.stdout).into_owned();
    if out.status.success() {
        return Ok(stdout);
    }
    let text = format!("{stdout}{}", String::from_utf8_lossy(&out.stderr));
    let tail: Vec<&str> = text.lines().filter(|l| !l.trim().is_empty()).collect();
    Err(tail[tail.len().saturating_sub(3)..].join(" / "))
}

/// U-Boot's boot scripts as this Linux brings them (post-build.sh, from u-boot/tz100_env.txt), set in the stored
/// environment where they differ: a card's environment is otherwise the one of its first installation. Only
/// from a slot marked good; nothing stands behind the environment but its redundant copy.
fn boot_environment() {
    match Command::new(BOOT_ENVIRONMENT).output() {
        Ok(out) => {
            let text = format!("{}{}", String::from_utf8_lossy(&out.stdout), String::from_utf8_lossy(&out.stderr));
            for line in text.lines().filter(|l| !l.trim().is_empty()) {
                eprintln!("psud: {line}");
            }
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
        Err(e) => eprintln!("psud: {BOOT_ENVIRONMENT}: {e}"),
    }
}

impl Rauc {
    /// on the card: RAUC is there when its configuration is
    pub fn open() -> Rauc {
        let available = Path::new(SYSTEM_CONF).exists();
        if !available {
            eprintln!("psud: no {SYSTEM_CONF}: no Linux updates");
        }
        Rauc { available, network_seen: AtomicBool::new(false), installing: AtomicBool::new(false) }
    }

    /// --sim: no slots
    pub fn none() -> Rauc {
        Rauc { available: false, network_seen: AtomicBool::new(false), installing: AtomicBool::new(false) }
    }

    pub fn available(&self) -> bool {
        self.available
    }

    /// rauc status, for GET /update: the booted slot, the next one, and each slot's state and bundle
    pub fn status(&self) -> Value {
        if !self.available {
            return Value::Null;
        }
        match rauc(&["status", "--detailed", "--output-format=json"]) {
            Ok(out) => serde_json::from_str(&out).unwrap_or_else(|e| json!({"error": format!("rauc status: {e}")})),
            Err(e) => json!({"error": e}),
        }
    }

    /// A request served over the network: the booted slot is marked good MARK_GOOD_AFTER later (its tries in
    /// U-Boot's environment refilled), once per boot.
    pub fn network_works(self: &Arc<Self>) {
        if self.available && !self.network_seen.swap(true, Ordering::SeqCst) {
            let rauc_ = self.clone();
            std::thread::spawn(move || {
                std::thread::sleep(MARK_GOOD_AFTER);
                rauc_.mark_good();
            });
        }
    }

    fn mark_good(&self) {
        match rauc(&["status", "mark-good"]) {
            Ok(_) => {
                eprintln!("psud: RAUC: the booted slot is marked good");
                boot_environment();
            }
            Err(e) => eprintln!("psud: RAUC: marking the booted slot good failed: {e}"),
        }
    }

    /// Installs a bundle into the slot not running and makes it the next to boot; what RAUC said, or why not.
    pub fn install(&self, bundle: &Path) -> Result<String, String> {
        if !self.available {
            return Err("this card has no RAUC slots".into());
        }
        if self.installing.swap(true, Ordering::SeqCst) {
            return Err("another Linux update is being installed".into());
        }
        let path = bundle.to_string_lossy();
        eprintln!("psud: RAUC: installing {path}");
        let result = rauc(&["install", &path]);
        self.installing.store(false, Ordering::SeqCst);
        match &result {
            Ok(out) => eprintln!("psud: RAUC: {}", out.lines().last().unwrap_or("installed").trim()),
            Err(e) => eprintln!("psud: RAUC: the install failed: {e}"),
        }
        result.map(|out| out.lines().last().unwrap_or("installed").trim().to_string())
    }
}
