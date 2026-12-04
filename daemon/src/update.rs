//! The FPGA's remote update: the port of ti60_ac_inout_psu's fpga_update.c (firmware/module/lib/fw_update) to
//! Linux, for the PSU logic's remote_update block (fpga/psu/remote_update, registers 800..803) and the card's SPI
//! flash partitions (the device tree's, through /dev/mtdN):
//!
//!   fpga_golden       0x000000  the golden image, which the FPGA loads at power-up; written only over JTAG
//!   fpga_application  0x800000  the application image, which an upload replaces
//!   fpga_state        0xe00000  the record of the application image: its size, CRC-32 and sequence, and words
//!                               cleared (programmed to 0 without an erase) as it is tried, confirmed and failed
//!
//! Both images are the same design, built as golden or application (fpga/tz100_soc/build.sh); the role register
//! tells which one runs. At start (psud's, once Linux is up) the golden image switches to the application image if
//! that one has been confirmed, or has never been tried (then it is marked tried first). It stays golden if the
//! application image was tried but never confirmed (it hung: the card was power cycled) or if the FPGA fell back
//! to golden after the application image failed to load. The application image confirms itself CONFIRM after
//! its network has worked (a request served), and stops the FPGA's fallback timer then: unless stopped, the
//! application image reloads the golden image image_fallback_seconds (180 s) after it started, which then stays
//! (tried, never confirmed). No JTAG or power cycle gets a card with a broken image back.
//!
//! After a fallback the FPGA loads no other image until it is powered off (its error flag stays set): an image
//! installed then waits, untried, for the next power cycle.
//!
//! A reconfiguration restarts the whole chip, the hard SoC and Linux with it: psud syncs the filesystems first.
//!
//! Each Linux root slot (rauc.rs) brings the application image built with it (BUNDLED): at start psud installs it
//! when the flash holds another, so a Linux update carries its FPGA image along and a fall back to the other slot
//! takes the old one back. On the golden image the decision below then switches to it (a first try); on the
//! application image psud reloads the FPGA from it. An image that fails is not installed again (same CRC-32).
//!
//! An upload (POST /update) is images/application_update.bin of fpga/tz100_soc/make_images.py: a header
//! ("TZ100FPG", role, address, size, CRC-32, device and design: "Ti135N484 tz100_soc") and the image as the combined
//! flash image holds it. The device must be the one the image's own bitstream header names ("Device: "), and the
//! one of the golden image in fpga_golden: an image for the other chip (the card takes a Ti135N484 or a Tz100N484)
//! is refused before anything is erased. The state
//! record is erased before the image is, so an interrupted upload leaves the golden image running; after the image
//! reads back the new record is written.

use std::fs::{File, OpenOptions};
use std::io;
use std::os::unix::fs::FileExt;
use std::os::unix::io::AsRawFd;
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde_json::{Value, json};

use crate::bus::RegisterBus;

// remote_update.vhd, registers from its base
const BASE: u32 = 800;
const REG_ROLE: u32 = BASE;
const REG_STATUS: u32 = BASE + 1;
const REG_RECONFIGURE: u32 = BASE + 2;
const REG_FALLBACK: u32 = BASE + 3;
const ROLE_MAGIC: u32 = 0x5255_0000; // "RU"
const ROLE_GOLDEN: u8 = 0;
const ROLE_APPLICATION: u8 = 1;
const RECONFIGURE_TO_APPLICATION: u32 = 0x5243_4601; // "RCF", image 1
const FALLBACK_ARMED: u32 = 1;
const FALLBACK_STOP: u32 = 0x4f4b_4f4b; // "OKOK"

// the upload's header, make_images.py
pub const MAGIC: &[u8; 8] = b"TZ100FPG";
const HEADER_SIZE: usize = 64;
const DESIGN: &str = " tz100_soc";
pub const APPLICATION_ADDRESS: u32 = 0x80_0000;
/// the application image of the root filesystem (linux/br2-tz100/board/tz100_psu/post-build.sh)
pub const BUNDLED: &str = "/usr/share/psud/fpga/application_update.bin";

const STATE_MAGIC: u32 = 0x5347_5046; // "FPGS"
const STATE_VERSION: u32 = 1;
const CLEARED: u32 = 0;
const TRIED: u32 = 32; // byte offsets of the flag words
const CONFIRMED: u32 = 36;
const FAILED: u32 = 40;
const RECORD_SIZE: usize = 44;

/// the network has worked for this long: the application image is confirmed
const CONFIRM: Duration = Duration::from_secs(10);

// ------------------------------------------------------------------------------------------------- flash

/// A flash partition: NOR, written only from all ones, erased in erase_size blocks.
pub trait Flash: Send {
    fn size(&self) -> u32;
    fn erase_size(&self) -> u32;
    fn read(&mut self, offset: u32, buf: &mut [u8]) -> io::Result<()>;
    fn write(&mut self, offset: u32, data: &[u8]) -> io::Result<()>;
    fn erase(&mut self, offset: u32, len: u32) -> io::Result<()>;
}

/// A partition of the SPI flash, /dev/mtdN found by its name in /proc/mtd.
pub struct MtdFlash {
    file: File,
    size: u32,
    erase_size: u32,
}

#[repr(C)]
#[derive(Default)]
struct MtdInfoUser {
    kind: u8,
    flags: u32,
    size: u32,
    erasesize: u32,
    writesize: u32,
    oobsize: u32,
    padding: u64,
}

#[repr(C)]
struct EraseInfoUser {
    start: u32,
    length: u32,
}

// <mtd/mtd-abi.h>: MEMGETINFO _IOR('M', 1, struct mtd_info_user), MEMERASE _IOW('M', 2, struct erase_info_user)
const MEMGETINFO: libc::c_ulong = 0x8020_4d01;
const MEMERASE: libc::c_ulong = 0x4008_4d02;

impl MtdFlash {
    pub fn open(name: &str) -> io::Result<MtdFlash> {
        let table = std::fs::read_to_string("/proc/mtd")?;
        let device = table
            .lines()
            .find(|line| line.ends_with(&format!("\"{name}\"")))
            .and_then(|line| line.split(':').next())
            .ok_or_else(|| io::Error::new(io::ErrorKind::NotFound, format!("no flash partition {name}")))?;
        let file = OpenOptions::new().read(true).write(true).open(Path::new("/dev").join(device))?;
        let mut info = MtdInfoUser::default();
        // SAFETY: MEMGETINFO fills an mtd_info_user, which MtdInfoUser lays out
        if unsafe { libc::ioctl(file.as_raw_fd(), MEMGETINFO as _, &mut info) } < 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(MtdFlash { file, size: info.size, erase_size: info.erasesize })
    }
}

impl Flash for MtdFlash {
    fn size(&self) -> u32 {
        self.size
    }
    fn erase_size(&self) -> u32 {
        self.erase_size
    }
    fn read(&mut self, offset: u32, buf: &mut [u8]) -> io::Result<()> {
        self.file.read_exact_at(buf, offset as u64)
    }
    fn write(&mut self, offset: u32, data: &[u8]) -> io::Result<()> {
        self.file.write_all_at(data, offset as u64)
    }
    fn erase(&mut self, offset: u32, len: u32) -> io::Result<()> {
        let erase = EraseInfoUser { start: offset, length: len };
        // SAFETY: MEMERASE reads an erase_info_user
        if unsafe { libc::ioctl(self.file.as_raw_fd(), MEMERASE as _, &erase) } < 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(())
    }
}

/// A file standing for a partition (--sim), with the flash's rules: a write only clears bits, an erase sets
/// whole blocks to ones.
pub struct FileFlash {
    file: File,
    size: u32,
}

impl FileFlash {
    pub const ERASE_SIZE: u32 = 4096;

    /// opens the file: a shorter one (an image put there) padded with erased bytes (all ones) to size, a longer
    /// one erased
    pub fn open(path: &Path, size: u32) -> io::Result<FileFlash> {
        let file = OpenOptions::new().read(true).write(true).create(true).truncate(false).open(path)?;
        let mut len = file.metadata()?.len();
        if len > size as u64 {
            file.set_len(0)?;
            len = 0;
        }
        if len < size as u64 {
            file.write_all_at(&vec![0xff; (size as u64 - len) as usize], len)?;
        }
        Ok(FileFlash { file, size })
    }
}

impl Flash for FileFlash {
    fn size(&self) -> u32 {
        self.size
    }
    fn erase_size(&self) -> u32 {
        Self::ERASE_SIZE
    }
    fn read(&mut self, offset: u32, buf: &mut [u8]) -> io::Result<()> {
        self.file.read_exact_at(buf, offset as u64)
    }
    fn write(&mut self, offset: u32, data: &[u8]) -> io::Result<()> {
        let mut old = vec![0; data.len()];
        self.file.read_exact_at(&mut old, offset as u64)?;
        let new: Vec<u8> = old.iter().zip(data).map(|(o, d)| o & d).collect();
        self.file.write_all_at(&new, offset as u64)
    }
    fn erase(&mut self, offset: u32, len: u32) -> io::Result<()> {
        if offset % Self::ERASE_SIZE != 0 || len % Self::ERASE_SIZE != 0 || offset + len > self.size {
            return Err(io::Error::new(io::ErrorKind::InvalidInput, "erase not on erase blocks"));
        }
        self.file.write_all_at(&vec![0xff; len as usize], offset as u64)
    }
}

// ------------------------------------------------------------------------------------------------- CRC-32

/// CRC-32 (IEEE 802.3, as zlib's crc32), continued from crc
pub fn crc32(crc: u32, data: &[u8]) -> u32 {
    let mut c = !crc;
    for &byte in data {
        c ^= byte as u32;
        for _ in 0..8 {
            c = if c & 1 != 0 { (c >> 1) ^ 0xedb8_8320 } else { c >> 1 };
        }
    }
    !c
}

// ------------------------------------------------------------------------------------------------- the record

#[derive(Debug, Clone, PartialEq)]
pub struct StateRecord {
    pub size: u32,
    pub crc32: u32,
    pub sequence: u32,
    pub tried: bool,
    pub confirmed: bool,
    pub failed: bool,
}

fn word(bytes: &[u8], offset: usize) -> u32 {
    u32::from_le_bytes(bytes[offset..offset + 4].try_into().unwrap())
}

fn record_bytes(size: u32, crc: u32, sequence: u32) -> [u8; RECORD_SIZE] {
    let mut r = [0xff; RECORD_SIZE];
    for (i, v) in [STATE_MAGIC, STATE_VERSION, size, crc, sequence].iter().enumerate() {
        r[4 * i..4 * i + 4].copy_from_slice(&v.to_le_bytes());
    }
    let header_crc = crc32(0, &r[..20]);
    r[20..24].copy_from_slice(&header_crc.to_le_bytes());
    r
}

// ------------------------------------------------------------------------------------------------- the update

#[derive(Debug)]
pub struct Installed {
    pub size: u32,
    pub crc32: u32,
    pub sequence: u32,
}

pub struct FpgaUpdate {
    bus: Arc<dyn RegisterBus>,
    application: Option<Mutex<Box<dyn Flash>>>,
    application_size: u32,
    state: Option<Mutex<Box<dyn Flash>>>,
    network_seen: AtomicBool,
    /// a reconfiguration restarts the card: false in --sim, where it is only logged
    reconfigures: bool,
    /// the chip, from the golden image's bitstream header (None: no golden image to read, not checked)
    golden_device: Option<String>,
}

/// the device a bitstream's text header names ("Device: Ti135N484"), from its first bytes
pub fn bitstream_device(image: &[u8]) -> Option<String> {
    let head = &image[..image.len().min(1024)];
    if !head.starts_with(b"Version: ") {
        return None;
    }
    let text = String::from_utf8_lossy(head);
    let line = text.lines().find_map(|l| l.strip_prefix("Device: "))?;
    Some(line.trim().to_string())
}

impl FpgaUpdate {
    pub fn new(bus: Arc<dyn RegisterBus>, application: Option<Box<dyn Flash>>, state: Option<Box<dyn Flash>>,
               reconfigures: bool) -> FpgaUpdate {
        FpgaUpdate {
            bus,
            application_size: application.as_ref().map(|a| a.size()).unwrap_or(0),
            application: application.map(Mutex::new),
            state: state.map(Mutex::new),
            network_seen: AtomicBool::new(false),
            reconfigures,
            golden_device: None,
        }
    }

    /// the golden image's device, read from its partition: uploads must be for the same chip
    pub fn with_golden(mut self, mut golden: Box<dyn Flash>) -> FpgaUpdate {
        let mut head = vec![0u8; 1024];
        self.golden_device = golden.read(0, &mut head).ok().and_then(|_| bitstream_device(&head));
        match &self.golden_device {
            Some(d) => eprintln!("psud: the golden FPGA image is for the {d}"),
            None => eprintln!("psud: no bitstream header in fpga_golden: uploads not checked against the chip"),
        }
        self
    }

    /// the card's partitions, each missing one logged (no updates then)
    pub fn open_card(bus: Arc<dyn RegisterBus>) -> FpgaUpdate {
        let open = |name: &str| -> Option<Box<dyn Flash>> {
            MtdFlash::open(name)
                .map_err(|e| eprintln!("psud: flash partition {name}: {e}: no FPGA updates"))
                .ok()
                .map(|f| Box::new(f) as Box<dyn Flash>)
        };
        let update = FpgaUpdate::new(bus, open("fpga_application"), open("fpga_state"), true);
        match open("fpga_golden") {
            Some(golden) => update.with_golden(golden),
            None => update,
        }
    }

    /// the role of the running image: golden, application, or None for a design without remote_update
    pub fn role(&self) -> Option<u8> {
        let value = self.bus.read(REG_ROLE);
        (value & 0xffff_0000 == ROLE_MAGIC).then_some(value as u8)
    }

    /// the FPGA fell back to the golden image: it takes no other image before a power cycle
    pub fn fell_back(&self) -> bool {
        self.role().is_some() && self.bus.read(REG_STATUS) & 1 != 0
    }

    pub fn read_state(&self) -> Option<StateRecord> {
        let mut state = self.state.as_ref()?.lock().unwrap();
        let mut r = [0u8; RECORD_SIZE];
        state.read(0, &mut r).ok()?;
        let valid = word(&r, 0) == STATE_MAGIC
            && word(&r, 4) == STATE_VERSION
            && word(&r, 20) == crc32(0, &r[..20])
            && word(&r, 8) > 0
            && word(&r, 8) <= self.application_size;
        valid.then(|| StateRecord {
            size: word(&r, 8),
            crc32: word(&r, 12),
            sequence: word(&r, 16),
            tried: word(&r, TRIED as usize) == CLEARED,
            confirmed: word(&r, CONFIRMED as usize) == CLEARED,
            failed: word(&r, FAILED as usize) == CLEARED,
        })
    }

    fn clear_flag(&self, offset: u32) {
        if let Some(state) = &self.state
            && let Err(e) = state.lock().unwrap().write(offset, &CLEARED.to_le_bytes())
        {
            eprintln!("psud: clearing the FPGA state's word {offset}: {e}");
        }
    }

    // --------------------------------------------------------------------------------------------- the upload

    /// Writes an upload (header and image) to the application partition and its record; Err with the reason.
    pub fn install(&self, upload: &[u8]) -> Result<Installed, String> {
        let (Some(application), Some(state)) = (&self.application, &self.state) else {
            return Err("no flash partitions for the FPGA application image and its state".into());
        };
        if upload.len() < HEADER_SIZE || &upload[..8] != MAGIC || word(upload, 8) as usize != HEADER_SIZE {
            return Err("unknown FPGA update header".into());
        }
        if word(upload, 12) != ROLE_APPLICATION as u32 {
            return Err("not an application image: the golden image is written only over JTAG".into());
        }
        if word(upload, 16) != APPLICATION_ADDRESS {
            return Err("built for another address than this card's application image".into());
        }
        let field = &upload[28..HEADER_SIZE];
        let field = String::from_utf8_lossy(&field[..field.iter().position(|&b| b == 0).unwrap_or(field.len())]);
        let Some(device) = field.strip_suffix(DESIGN) else {
            return Err(format!("an image of another design: {field}"));
        };
        let (size, crc) = (word(upload, 20), word(upload, 24));
        let image = &upload[HEADER_SIZE..];
        if bitstream_device(image).as_deref() != Some(device) {
            return Err(format!("the header says {device}, the bitstream {}",
                               bitstream_device(image).unwrap_or_else(|| "no device".into())));
        }
        if let Some(golden) = &self.golden_device
            && golden != device
        {
            return Err(format!("an image for the {device}: this card's FPGA is a {golden}"));
        }
        let sequence = self.read_state().map(|s| s.sequence).unwrap_or(0) + 1;
        // the locks in read_state's order: the state, then the application image
        let mut state = state.lock().unwrap();
        let mut application = application.lock().unwrap();
        if size == 0 || size > self.application_size {
            return Err("the FPGA image does not fit its partition".into());
        }
        if image.len() != size as usize {
            return Err("the FPGA image is not complete".into());
        }
        if crc32(0, image) != crc {
            return Err("the FPGA image does not match its CRC-32".into());
        }

        // no record of an application image from here until the new one is in
        let state_size = state.size();
        state.erase(0, state_size).map_err(|e| format!("erasing the FPGA state failed: {e}"))?;
        let block = application.erase_size();
        let erase_len = size.div_ceil(block) * block;
        application.erase(0, erase_len).map_err(|e| format!("erasing the FPGA application image failed: {e}"))?;
        application.write(0, image).map_err(|e| format!("writing the FPGA application image failed: {e}"))?;
        let mut back = vec![0; image.len()];
        application.read(0, &mut back).map_err(|e| format!("reading the FPGA image back failed: {e}"))?;
        if crc32(0, &back) != crc {
            return Err("the FPGA image does not read back".into());
        }

        let record = record_bytes(size, crc, sequence);
        let mut record_back = [0u8; RECORD_SIZE];
        state
            .write(0, &record)
            .and_then(|_| state.read(0, &mut record_back))
            .map_err(|e| format!("writing the FPGA state failed: {e}"))?;
        if record_back != record {
            return Err("writing the FPGA state failed: it does not read back".into());
        }
        eprintln!("psud: FPGA application image {sequence}: {size} bytes, crc32 {crc:08x}");
        Ok(Installed { size, crc32: crc, sequence })
    }

    /// Installs the root filesystem's application image (BUNDLED) if the flash's record names another; true
    /// when it did. Nothing without the file (a root filesystem built without an FPGA image) or after a failed
    /// install (logged; the flash keeps a working golden image).
    pub fn install_bundled(&self, path: &Path) -> bool {
        let Ok(upload) = std::fs::read(path) else {
            return false;
        };
        if upload.len() < HEADER_SIZE || &upload[..8] != MAGIC {
            eprintln!("psud: {}: not an FPGA update file", path.display());
            return false;
        }
        let crc = word(&upload, 24);
        if self.read_state().is_some_and(|s| s.crc32 == crc) {
            return false;
        }
        eprintln!("psud: the root filesystem's FPGA application image (crc32 {crc:08x}) differs from the flash's: \
                   installing it");
        match self.install(&upload) {
            Ok(i) => {
                eprintln!("psud: the root filesystem's FPGA image is application image {}", i.sequence);
                true
            }
            Err(e) => {
                eprintln!("psud: the root filesystem's FPGA image: {e}");
                false
            }
        }
    }

    /// the application image runs and the FPGA has not fallen back since its power-up
    pub fn running_application(&self) -> bool {
        self.role() == Some(ROLE_APPLICATION)
    }

    // --------------------------------------------------------------------------------------------- switching

    /// Reloads the FPGA from the application image: the card restarts. Returns, with an error logged, only if the
    /// FPGA did not reload (or in --sim).
    pub fn switch(&self) {
        if let Some(s) = self.read_state()
            && !s.tried
        {
            self.clear_flag(TRIED);
        }
        if !self.reconfigures {
            eprintln!("psud: (sim) would reload the FPGA from the application image");
            return;
        }
        eprintln!("psud: reloading the FPGA from the application image");
        // SAFETY: sync takes no arguments and cannot fail
        unsafe { libc::sync() };
        std::thread::sleep(Duration::from_millis(500));
        self.bus.write(REG_RECONFIGURE, RECONFIGURE_TO_APPLICATION);
        // the FPGA reloads within microseconds and nothing after this runs, unless it does not
        std::thread::sleep(Duration::from_millis(200));
        eprintln!("psud: the FPGA did not reload: still the {} image (loaded over JTAG? internal reconfiguration \
                   works only after the FPGA configured itself from the flash)",
                  if self.role() == Some(ROLE_GOLDEN) { "golden" } else { "application" });
        self.untry();
    }

    /// The application image was marked tried but never loaded (the switch did nothing): its record is written
    /// again, untried, so that the golden image tries it after the next power-up. The image itself stays.
    fn untry(&self) {
        let Some(s) = self.read_state() else { return };
        if !s.tried || s.confirmed {
            return;
        }
        let Some(state) = &self.state else { return };
        let mut state = state.lock().unwrap();
        let record = record_bytes(s.size, s.crc32, s.sequence);
        let mut back = [0u8; RECORD_SIZE];
        let size = state.size();
        let result = state.erase(0, size)
            .and_then(|_| state.write(0, &record))
            .and_then(|_| state.read(0, &mut back));
        match result {
            Ok(()) if back == record => {
                eprintln!("psud: FPGA application image {} not loaded: marked untried again", s.sequence)
            }
            Ok(()) => eprintln!("psud: rewriting the FPGA state: it does not read back"),
            Err(e) => eprintln!("psud: rewriting the FPGA state: {e}"),
        }
    }

    /// The image works: the network is up. Stops the FPGA's fallback timer, which would reload the golden image,
    /// and marks the image confirmed.
    pub fn confirm(&self) {
        if self.role() != Some(ROLE_APPLICATION) {
            return;
        }
        let fallback = self.bus.read(REG_FALLBACK);
        if fallback & FALLBACK_ARMED != 0 {
            self.bus.write(REG_FALLBACK, FALLBACK_STOP);
            eprintln!("psud: FPGA fallback timer stopped, {} s left", self.bus.read(REG_FALLBACK) >> 16);
        }
        if let Some(s) = self.read_state()
            && !s.confirmed
        {
            self.clear_flag(CONFIRMED);
            eprintln!("psud: FPGA application image {} confirmed", s.sequence);
        }
    }

    /// A request served over the network: frames have gone both ways through the FPGA's MAC. The confirmation
    /// follows CONFIRM later.
    pub fn network_works(self: &Arc<Self>) {
        if self.role() == Some(ROLE_APPLICATION) && !self.network_seen.swap(true, Ordering::SeqCst) {
            let update = self.clone();
            std::thread::spawn(move || {
                std::thread::sleep(CONFIRM);
                update.confirm();
            });
        }
    }

    /// The decision at start, see the top: true when the golden image should switch to the application image.
    /// Clears the failed word after a fallback.
    pub fn decide(&self) -> bool {
        match self.role() {
            None => false, // a design without remote_update
            Some(ROLE_APPLICATION) => {
                let fallback = self.bus.read(REG_FALLBACK);
                if fallback & FALLBACK_ARMED != 0 {
                    eprintln!("psud: FPGA fallback timer: the golden image in {} s unless a request is served",
                              fallback >> 16);
                }
                false
            }
            Some(_) => {
                let state = self.read_state();
                if self.fell_back() {
                    // the FPGA loads no other image until it is powered off: an image installed since then has
                    // not been tried, and will be after the power cycle
                    eprintln!("psud: the FPGA application image failed to load: running the golden image");
                    if let Some(s) = state
                        && s.tried
                        && !s.failed
                    {
                        self.clear_flag(FAILED);
                    }
                    return false;
                }
                match state {
                    None => {
                        eprintln!("psud: golden FPGA image, no application image");
                        false
                    }
                    Some(s) if s.confirmed || !s.tried => {
                        eprintln!("psud: golden FPGA image: switching to application image {}{}", s.sequence,
                                  if s.confirmed { "" } else { ", a first try" });
                        true
                    }
                    Some(s) => {
                        eprintln!("psud: golden FPGA image: application image {} was tried and never confirmed",
                                  s.sequence);
                        false
                    }
                }
            }
        }
    }

    /// the role, fallback and application image, for GET /update
    pub fn status(&self) -> Value {
        let role = self.role();
        let mut status = json!({
            "role": match role { Some(ROLE_GOLDEN) => "golden", Some(ROLE_APPLICATION) => "application", _ => "none" },
            "fell_back": self.fell_back(),
            "updates": self.application.is_some() && self.state.is_some(),
            "device": self.golden_device,
        });
        if role == Some(ROLE_APPLICATION) {
            let fallback = self.bus.read(REG_FALLBACK);
            status["fallback_s"] = json!(if fallback & FALLBACK_ARMED != 0 { fallback >> 16 } else { 0 });
        }
        if let Some(s) = self.read_state() {
            status["image"] = json!({
                "sequence": s.sequence, "size": s.size, "crc32": format!("{:08x}", s.crc32),
                "tried": s.tried, "confirmed": s.confirmed, "failed": s.failed,
            });
        }
        status
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::bus::SimBus;

    struct Card {
        bus: Arc<SimBus>,
        update: Arc<FpgaUpdate>,
        _dir: TempDir,
    }

    struct TempDir(std::path::PathBuf);
    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    fn card(name: &str, role: u8) -> Card {
        let dir = std::env::temp_dir().join(format!("psud_update_{name}_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let bus = Arc::new(SimBus::default());
        bus.write(REG_ROLE, ROLE_MAGIC | role as u32);
        let application = FileFlash::open(&dir.join("fpga_application"), 0x60_0000).unwrap();
        let state = FileFlash::open(&dir.join("fpga_state"), 0x1_0000).unwrap();
        let update = Arc::new(FpgaUpdate::new(bus.clone(), Some(Box::new(application)), Some(Box::new(state)), false));
        Card { bus, update, _dir: TempDir(dir) }
    }

    fn upload(image: &[u8]) -> Vec<u8> {
        upload_for(image, "Ti135N484")
    }

    fn upload_for(image: &[u8], device: &str) -> Vec<u8> {
        let mut u = Vec::new();
        u.extend_from_slice(MAGIC);
        for v in [HEADER_SIZE as u32, 1, APPLICATION_ADDRESS, image.len() as u32, crc32(0, image)] {
            u.extend_from_slice(&v.to_le_bytes());
        }
        u.extend_from_slice(format!("{device}{DESIGN}").as_bytes());
        u.resize(HEADER_SIZE, 0);
        u.extend_from_slice(image);
        u
    }

    fn image() -> Vec<u8> {
        let mut i = b"Version: test\nFamily: Titanium\nDevice: Ti135N484\nWidth: 4\n".to_vec();
        i.extend((0..10_000u32).map(|n| (n * 7) as u8));
        i
    }

    #[test]
    fn crc32_is_zlibs() {
        assert_eq!(crc32(0, b"123456789"), 0xcbf4_3926);
        assert_eq!(crc32(crc32(0, b"12345"), b"6789"), 0xcbf4_3926);
    }

    #[test]
    fn make_images_record_reads() {
        // the record as make_images.py packs it (struct.pack('<IIIII', ...) and its CRC), taken as untried
        let c = card("record", ROLE_GOLDEN);
        let r = record_bytes(1234, 0xdead_beef, 1);
        c.update.state.as_ref().unwrap().lock().unwrap().write(0, &r).unwrap();
        let s = c.update.read_state().unwrap();
        assert_eq!((s.size, s.crc32, s.sequence, s.tried, s.confirmed, s.failed), (1234, 0xdead_beef, 1, false, false, false));
    }

    #[test]
    fn install_writes_image_and_record() {
        let c = card("install", ROLE_GOLDEN);
        assert!(!c.update.decide(), "no application image");
        let image = image();
        let done = c.update.install(&upload(&image)).unwrap();
        assert_eq!((done.size, done.sequence), (image.len() as u32, 1));
        let mut back = vec![0; image.len()];
        c.update.application.as_ref().unwrap().lock().unwrap().read(0, &mut back).unwrap();
        assert_eq!(back, image);
        let s = c.update.read_state().unwrap();
        assert!(!s.tried && !s.confirmed && !s.failed);
        // a second install counts on
        assert_eq!(c.update.install(&upload(&image)).unwrap().sequence, 2);
    }

    #[test]
    fn the_root_filesystems_image_is_installed_once_and_switched_to() {
        let c = card("bundled", ROLE_GOLDEN);
        let file = c._dir.0.join("application_update.bin");
        assert!(!c.update.install_bundled(&file), "no file, nothing");
        let image = image();
        std::fs::write(&file, upload(&image)).unwrap();
        assert!(c.update.install_bundled(&file));
        assert!(c.update.decide(), "golden tries it");
        assert!(!c.update.install_bundled(&file), "the flash holds it: not again");
        // a failed try is not repeated: same CRC-32, no new install, golden stays
        c.update.switch();
        assert!(!c.update.install_bundled(&file));
        assert!(!c.update.decide());
        // another root filesystem (the other slot's) brings its own image back
        let mut other = image.clone();
        other[100] ^= 1;
        std::fs::write(&file, upload(&other)).unwrap();
        assert!(c.update.install_bundled(&file));
        assert_eq!(c.update.read_state().unwrap().sequence, 2);
        // a file that is no update file is refused
        std::fs::write(&file, b"not an image").unwrap();
        assert!(!c.update.install_bundled(&file));
    }

    #[test]
    fn a_switch_that_did_nothing_leaves_the_image_untried() {
        let c = card("untry", ROLE_GOLDEN);
        let image = image();
        c.update.install(&upload(&image)).unwrap();
        c.update.clear_flag(TRIED);
        assert!(c.update.read_state().unwrap().tried);
        c.update.untry();
        let s = c.update.read_state().unwrap();
        assert!(!s.tried && !s.confirmed && s.sequence == 1);
        assert!(c.update.decide(), "golden tries it again");
        // a confirmed image is left as it is
        c.update.clear_flag(TRIED);
        c.update.clear_flag(CONFIRMED);
        c.update.untry();
        assert!(c.update.read_state().unwrap().confirmed);
    }

    #[test]
    fn install_refuses_bad_uploads() {
        let c = card("refuse", ROLE_GOLDEN);
        let image = image();
        let mut bad = upload(&image);
        bad[12] = 0; // role golden
        assert!(c.update.install(&bad).unwrap_err().contains("golden"));
        let mut bad = upload(&image);
        bad[46] = b'X'; // another design: "tz100_soX"
        assert!(c.update.install(&bad).unwrap_err().contains("another design"));
        let bad = upload_for(&image, "Tz100N484"); // the header against the bitstream's own
        assert!(c.update.install(&bad).unwrap_err().contains("the bitstream Ti135N484"));
        let mut bad = upload(&image);
        *bad.last_mut().unwrap() ^= 1;
        assert!(c.update.install(&bad).unwrap_err().contains("CRC"));
        let bad = &upload(&image)[..HEADER_SIZE + 100];
        assert!(c.update.install(bad).unwrap_err().contains("not complete"));
        assert!(c.update.read_state().is_none(), "refused before anything was erased or written");
    }

    #[test]
    fn golden_tries_a_new_image_once() {
        let c = card("try", ROLE_GOLDEN);
        c.update.install(&upload(&image())).unwrap();
        assert!(c.update.decide(), "a new image is tried");
        c.update.switch(); // marks it tried (in sim it does not reconfigure)
        assert!(c.update.read_state().unwrap().tried);
        assert!(!c.update.decide(), "tried and never confirmed: stays golden");
    }

    #[test]
    fn a_confirmed_image_is_switched_to_every_time() {
        let c = card("confirmed", ROLE_GOLDEN);
        c.update.install(&upload(&image())).unwrap();
        c.update.switch();
        // the application image runs and confirms itself
        c.bus.write(REG_ROLE, ROLE_MAGIC | ROLE_APPLICATION as u32);
        c.bus.write(REG_FALLBACK, (170 << 16) | FALLBACK_ARMED);
        c.update.confirm();
        assert_eq!(c.bus.read(REG_FALLBACK), FALLBACK_STOP, "the fallback timer stopped");
        assert!(c.update.read_state().unwrap().confirmed);
        // the next power-up
        c.bus.write(REG_ROLE, ROLE_MAGIC | ROLE_GOLDEN as u32);
        assert!(c.update.decide());
        assert!(c.update.decide());
    }

    #[test]
    fn after_a_fallback_golden_stays_and_marks_the_image_failed() {
        let c = card("fallback", ROLE_GOLDEN);
        c.update.install(&upload(&image())).unwrap();
        c.update.switch();
        c.bus.write(REG_STATUS, 1); // cfg_ERROR: the image did not load
        assert!(!c.update.decide());
        let s = c.update.read_state().unwrap();
        assert!(s.tried && s.failed && !s.confirmed);
        assert_eq!(c.update.status()["fell_back"], true);
    }

    #[test]
    fn status_reports_the_role_and_image() {
        let c = card("status", ROLE_APPLICATION);
        c.bus.write(REG_FALLBACK, (100 << 16) | FALLBACK_ARMED);
        assert_eq!(c.update.status()["role"], "application");
        assert_eq!(c.update.status()["fallback_s"], 100);
        c.update.install(&upload(&image())).unwrap();
        assert_eq!(c.update.status()["image"]["sequence"], 1);
        let none = FpgaUpdate::new(Arc::new(SimBus::default()), None, None, false);
        assert_eq!(none.status()["role"], "none");
        assert_eq!(none.status()["updates"], false);
        assert!(none.install(&upload(&image())).is_err());
    }
}

#[cfg(test)]
mod device_tests {
    use super::*;
    use crate::bus::SimBus;

    #[test]
    fn uploads_must_be_for_the_golden_images_chip() {
        let dir = std::env::temp_dir().join(format!("psud_update_device_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let bus = Arc::new(SimBus::default());
        bus.write(REG_ROLE, ROLE_MAGIC | ROLE_GOLDEN as u32);
        let mut golden = FileFlash::open(&dir.join("fpga_golden"), 0x1_0000).unwrap();
        golden.write(0, b"Version: 2026.1\nFamily: Topaz\nDevice: Tz100N484\nWidth: 4\n").unwrap();
        let update = FpgaUpdate::new(bus,
                                     Some(Box::new(FileFlash::open(&dir.join("fpga_application"), 0x60_0000).unwrap())),
                                     Some(Box::new(FileFlash::open(&dir.join("fpga_state"), 0x1_0000).unwrap())), false)
            .with_golden(Box::new(golden));
        assert_eq!(update.status()["device"], "Tz100N484");

        let mut image = b"Version: test\nFamily: Titanium\nDevice: Ti135N484\n".to_vec();
        image.extend([0x5a; 1000]);
        let mut u = MAGIC.to_vec();
        for v in [HEADER_SIZE as u32, 1, APPLICATION_ADDRESS, image.len() as u32, crc32(0, &image)] {
            u.extend_from_slice(&v.to_le_bytes());
        }
        u.extend_from_slice(b"Ti135N484 tz100_soc");
        u.resize(HEADER_SIZE, 0);
        u.extend_from_slice(&image);
        let refused = update.install(&u).unwrap_err();
        assert!(refused.contains("this card's FPGA is a Tz100N484"), "{refused}");
        assert!(update.read_state().is_none(), "refused before anything was written");
        let _ = std::fs::remove_dir_all(&dir);
    }
}
