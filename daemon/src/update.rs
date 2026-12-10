//! The FPGA's remote update: the port of ti60_ac_inout_psu's fpga_update.c (firmware/module/lib/fw_update) to
//! Linux, for the PSU logic's remote_update block (fpga/psu/remote_update, registers 800..803) and the card's SPI
//! flash partitions (the device tree's, through /dev/mtdN):
//!
//!   fpga_golden       0x000000  the golden image, which the FPGA loads at power-up
//!   opensbi, u-boot   0x600000  the boot code the on-chip boot loader copies to the memory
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
//!
//! The golden image and the boot code are written over the network too (decided 2026-12-05: a card with either
//! broken is recovered over JTAG, which nothing else needs any more). Nothing stands behind them: a write that
//! fails or is cut by a power loss leaves a card that does not start. So: each is compared with the flash first
//! and not written when it is there already; written, it is read back and written again (three times at most)
//! until it is right; and both only on a card that runs a confirmed application image.
//!   images/golden_update.bin (make_images.py): the same header with role 0 and address 0. Taken only when it
//!   is the build that runs now as the application image (the version word at the header's end against the
//!   version register, neither from changed sources): a golden image is the same design as its application
//!   image, so what is written has been seen working on this card.
//!   linux/output/images/boot_update.bin (post-image.sh): "TZ100BOT", OpenSBI and U-Boot as they sit in the
//!   flash from 0x600000. Nothing can be tried of it beforehand: its size, its CRC-32 and the write are checked.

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
/// the header's last word: the build's version register value (make_images.py; 0 in older files)
const HEADER_VERSION: usize = 60;
const VERSION_REGISTER: u32 = 1335;
const VERSION_DIRTY: u32 = 1 << 31;
/// the boot code's upload (linux/br2-tz100/board/tz100_psu/post-image.sh)
pub const BOOT_MAGIC: &[u8; 8] = b"TZ100BOT";
const BOOT_KIND: u32 = 2;
const BOOT_ADDRESS: u32 = 0x60_0000;
const OPENSBI_SIZE: usize = 0x8_0000;
const WRITE_ATTEMPTS: usize = 3;
/// the application image of the root filesystem (linux/br2-tz100/board/tz100_psu/post-build.sh)
pub const BUNDLED: &str = "/usr/share/psud/fpga/application_update.bin";

const STATE_MAGIC: u32 = 0x5347_5046; // "FPGS"
const STATE_VERSION: u32 = 1;
const CLEARED: u32 = 0;
const TRIED: u32 = 32; // byte offsets of the flag words
const CONFIRMED: u32 = 36;
const FAILED: u32 = 40;
const RECORD_SIZE: usize = 44;
/// A word behind the record that U-Boot clears (u-boot/tz100_env.txt, fpga_switch) before it reloads the FPGA
/// from a confirmed application image on its own, without Linux started on the golden image first. Once
/// cleared U-Boot does not ask again: a reload that came back to the golden image goes on to Linux, and the
/// decision below. The application image's start writes the record again, the word with it (rearm).
const ASKED: u32 = 44;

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
    golden: Option<Mutex<Box<dyn Flash>>>,
    /// the boot code's partitions: OpenSBI, U-Boot
    boot: Option<Mutex<(Box<dyn Flash>, Box<dyn Flash>)>>,
    /// A file that says a reload to the application image has been asked for (its sequence number in it),
    /// written before the reload and removed by the application image's start. Found by a start on the golden
    /// image, the reload came back to the golden image (seen on the card 2026-12-05: at once, and without the
    /// FPGA's error flag): the image is marked failed and not asked for again, or the card would reload at
    /// every start.
    switching: Option<std::path::PathBuf>,
}

/// What a write of the golden image or the boot code did.
#[derive(Debug)]
pub struct Written {
    pub size: u32,
    pub crc32: u32,
    /// false: the flash held it already, nothing was written
    pub changed: bool,
}

/// Data into a partition from its start so that it is surely there: nothing if the partition holds it already;
/// else erased, written and read back, again until it reads back (WRITE_ATTEMPTS times at most).
fn write_surely(flash: &mut dyn Flash, data: &[u8], what: &str) -> Result<bool, String> {
    if data.is_empty() || data.len() > flash.size() as usize {
        return Err(format!("{what} does not fit its partition"));
    }
    let mut back = vec![0; data.len()];
    if flash.read(0, &mut back).is_ok() && back == data {
        return Ok(false);
    }
    let block = flash.erase_size();
    let erase_len = (data.len() as u32).div_ceil(block) * block;
    let mut last = String::new();
    for attempt in 1..=WRITE_ATTEMPTS {
        let result = flash.erase(0, erase_len)
            .and_then(|_| flash.write(0, data))
            .and_then(|_| flash.read(0, &mut back));
        match result {
            Ok(()) if back == data => return Ok(true),
            Ok(()) => last = "it does not read back".into(),
            Err(e) => last = e.to_string(),
        }
        eprintln!("psud: writing {what}, attempt {attempt}: {last}");
    }
    Err(format!("writing {what} failed {WRITE_ATTEMPTS} times ({last}): THE FLASH NOW HOLDS A BROKEN COPY. Do not \
                 power the card off; upload it again"))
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
            golden: None,
            boot: None,
            switching: None,
        }
    }

    /// where the reload's marker is kept (a file on the data partition)
    pub fn with_marker(mut self, file: std::path::PathBuf) -> FpgaUpdate {
        self.switching = Some(file);
        self
    }

    /// the sequence number of the image a reload was asked for and not seen arriving, the marker removed
    fn take_marker(&self) -> Option<u32> {
        let file = self.switching.as_ref()?;
        let sequence = std::fs::read_to_string(file).ok()?.trim().parse().ok();
        let _ = std::fs::remove_file(file);
        sequence
    }

    /// the boot code's partitions (OpenSBI, U-Boot)
    pub fn with_boot(mut self, opensbi: Box<dyn Flash>, uboot: Box<dyn Flash>) -> FpgaUpdate {
        self.boot = Some(Mutex::new((opensbi, uboot)));
        self
    }

    /// the golden image's device, read from its partition: uploads must be for the same chip
    pub fn with_golden(mut self, mut golden: Box<dyn Flash>) -> FpgaUpdate {
        let mut head = vec![0u8; 1024];
        self.golden_device = golden.read(0, &mut head).ok().and_then(|_| bitstream_device(&head));
        match &self.golden_device {
            Some(d) => eprintln!("psud: the golden FPGA image is for the {d}"),
            None => eprintln!("psud: no bitstream header in fpga_golden: uploads not checked against the chip"),
        }
        self.golden = Some(Mutex::new(golden));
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
        let update = match open("fpga_golden") {
            Some(golden) => update.with_golden(golden),
            None => update,
        };
        match (open("opensbi"), open("u-boot")) {
            (Some(opensbi), Some(uboot)) => update.with_boot(opensbi, uboot),
            _ => update,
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

    /// The application image runs: if U-Boot asked for it (ASKED), the record is written again with its flags, so
    /// that U-Boot asks at the next power-up too. An erase cut by a power loss leaves no record: the golden
    /// image then stays until an image is installed (the root filesystem's is, at psud's start).
    fn rearm(&self) {
        let Some(s) = self.read_state() else { return };
        let Some(state) = &self.state else { return };
        let mut state = state.lock().unwrap();
        let mut asked = [0u8; 4];
        if state.read(ASKED, &mut asked).is_err() || asked == [0xff; 4] {
            return;
        }
        let mut record = record_bytes(s.size, s.crc32, s.sequence);
        for (flag, set) in [(TRIED, s.tried), (CONFIRMED, s.confirmed), (FAILED, s.failed)] {
            if set {
                record[flag as usize..flag as usize + 4].copy_from_slice(&CLEARED.to_le_bytes());
            }
        }
        let mut back = [0u8; RECORD_SIZE + 4];
        let block = state.erase_size();
        let result = state.erase(0, block)
            .and_then(|_| state.write(0, &record))
            .and_then(|_| state.read(0, &mut back));
        match result {
            Ok(()) if back[..RECORD_SIZE] == record && back[RECORD_SIZE..] == [0xff; 4] => {
                eprintln!("psud: FPGA application image {} loaded by U-Boot: its record written again", s.sequence)
            }
            Ok(()) => eprintln!("psud: rewriting the FPGA state after U-Boot's reload: it does not read back"),
            Err(e) => eprintln!("psud: rewriting the FPGA state after U-Boot's reload: {e}"),
        }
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
            return Err("not an application image".into());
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

    /// true for an upload with the FPGA header and the golden role (install_golden's)
    pub fn is_golden(upload: &[u8]) -> bool {
        upload.len() >= HEADER_SIZE && &upload[..8] == MAGIC && word(upload, 12) == ROLE_GOLDEN as u32
    }

    /// the card runs an application image that has been confirmed: the state the golden image and the boot code
    /// are written in
    fn settled(&self) -> Result<(), String> {
        if self.role() != Some(ROLE_APPLICATION) || self.fell_back() {
            return Err("the card runs its golden image: first an application image that works".into());
        }
        match self.read_state() {
            Some(s) if s.confirmed && !s.failed => Ok(()),
            _ => Err("the running application image is not confirmed yet (10 s after a request)".into()),
        }
    }

    /// The golden image (images/golden_update.bin) into its partition: see the module's text for the checks.
    pub fn install_golden(&self, upload: &[u8]) -> Result<Written, String> {
        let Some(golden) = &self.golden else { return Err("no flash partition for the golden image".into()) };
        if upload.len() < HEADER_SIZE || &upload[..8] != MAGIC || word(upload, 8) as usize != HEADER_SIZE {
            return Err("unknown FPGA update header".into());
        }
        if word(upload, 12) != ROLE_GOLDEN as u32 || word(upload, 16) != 0 {
            return Err("not a golden image".into());
        }
        let field = &upload[28..HEADER_VERSION];
        let field = String::from_utf8_lossy(&field[..field.iter().position(|&b| b == 0).unwrap_or(field.len())]);
        let Some(device) = field.strip_suffix(DESIGN) else {
            return Err(format!("an image of another design: {field}"));
        };
        let (size, crc, version) = (word(upload, 20), word(upload, 24), word(upload, HEADER_VERSION));
        let image = &upload[HEADER_SIZE..];
        if bitstream_device(image).as_deref() != Some(device) {
            return Err(format!("the header says {device}, the bitstream {}",
                               bitstream_device(image).unwrap_or_else(|| "no device".into())));
        }
        if let Some(present) = &self.golden_device
            && present != device
        {
            return Err(format!("an image for the {device}: this card's FPGA is a {present}"));
        }
        if image.len() != size as usize || crc32(0, image) != crc {
            return Err("the golden image is not complete or does not match its CRC-32".into());
        }
        self.settled()?;
        let running = self.bus.read(VERSION_REGISTER);
        if version == 0 || version & VERSION_DIRTY != 0 || running & VERSION_DIRTY != 0 {
            return Err("a golden image is taken only from a build of committed sources, with the same build \
                        running as the application image".into());
        }
        if version != running {
            return Err(format!("the golden image is build {version:07x}, the application image running is \
                                {running:07x}: install that build's update first, then its golden image"));
        }
        let changed = write_surely(golden.lock().unwrap().as_mut(), image, "the golden FPGA image")?;
        eprintln!("psud: golden FPGA image {version:07x}: {size} bytes, crc32 {crc:08x}{}",
                  if changed { "" } else { ", already in the flash" });
        Ok(Written { size, crc32: crc, changed })
    }

    /// The boot code (boot_update.bin: OpenSBI and U-Boot) into its two partitions.
    pub fn install_boot(&self, upload: &[u8]) -> Result<Written, String> {
        let Some(boot) = &self.boot else { return Err("no flash partitions for the boot code".into()) };
        if upload.len() < HEADER_SIZE || &upload[..8] != BOOT_MAGIC || word(upload, 8) as usize != HEADER_SIZE
            || word(upload, 12) != BOOT_KIND || word(upload, 16) != BOOT_ADDRESS
        {
            return Err("unknown boot code header".into());
        }
        let (size, crc) = (word(upload, 20), word(upload, 24));
        let image = &upload[HEADER_SIZE..];
        if image.len() != size as usize || crc32(0, image) != crc {
            return Err("the boot code is not complete or does not match its CRC-32".into());
        }
        // each part without the erased bytes after it
        let part = |bytes: &'_ [u8]| -> Vec<u8> {
            let end = bytes.iter().rposition(|&b| b != 0xff).map_or(0, |p| p + 1);
            bytes[..end].to_vec()
        };
        if image.len() <= OPENSBI_SIZE {
            return Err("no U-Boot in the boot code".into());
        }
        let (opensbi, uboot) = (part(&image[..OPENSBI_SIZE]), part(&image[OPENSBI_SIZE..]));
        if opensbi.len() < 1024 || uboot.len() < 1024 {
            return Err("OpenSBI or U-Boot is missing in the boot code".into());
        }
        self.settled()?;
        let mut boot = boot.lock().unwrap();
        let (opensbi_flash, uboot_flash) = &mut *boot;
        let changed_uboot = write_surely(uboot_flash.as_mut(), &uboot, "U-Boot")?;
        let changed_opensbi = write_surely(opensbi_flash.as_mut(), &opensbi, "OpenSBI")?;
        let changed = changed_uboot || changed_opensbi;
        eprintln!("psud: boot code: OpenSBI {} bytes, U-Boot {} bytes, crc32 {crc:08x}{}", opensbi.len(), uboot.len(),
                  if changed { "" } else { ", already in the flash" });
        Ok(Written { size, crc32: crc, changed })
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
        if let (Some(file), Some(s)) = (&self.switching, self.read_state()) {
            let _ = std::fs::write(file, s.sequence.to_string());
        }
        // SAFETY: sync takes no arguments and cannot fail
        unsafe { libc::sync() };
        std::thread::sleep(Duration::from_millis(500));
        self.bus.write(REG_RECONFIGURE, RECONFIGURE_TO_APPLICATION);
        // the FPGA reloads within microseconds and nothing after this runs, unless it does not
        std::thread::sleep(Duration::from_millis(200));
        eprintln!("psud: the FPGA did not reload: still the {} image (loaded over JTAG? internal reconfiguration \
                   works only after the FPGA configured itself from the flash)",
                  if self.role() == Some(ROLE_GOLDEN) { "golden" } else { "application" });
        self.take_marker();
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
                self.take_marker(); // the reload arrived
                self.rearm();
                let fallback = self.bus.read(REG_FALLBACK);
                if fallback & FALLBACK_ARMED != 0 {
                    eprintln!("psud: FPGA fallback timer: the golden image in {} s unless a request is served",
                              fallback >> 16);
                }
                false
            }
            Some(_) => {
                let state = self.read_state();
                // a reload asked for at the last start, and this is the golden image again
                if let (Some(asked), Some(s)) = (self.take_marker(), &state)
                    && asked == s.sequence
                {
                    eprintln!("psud: the reload to FPGA application image {} came back to the golden image: the image \
                               is marked failed and not tried again", s.sequence);
                    if !s.failed {
                        self.clear_flag(FAILED);
                    }
                    return false;
                }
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
                    Some(s) if s.failed => {
                        eprintln!("psud: golden FPGA image: application image {} failed before", s.sequence);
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

    /// a card on a confirmed application image of build `version`, with its golden and boot code partitions
    fn settled_card(name: &str, version: u32) -> Card {
        let dir = std::env::temp_dir().join(format!("psud_update_{name}_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let bus = Arc::new(SimBus::default());
        bus.write(REG_ROLE, ROLE_MAGIC | ROLE_APPLICATION as u32);
        bus.write(VERSION_REGISTER, version);
        let flash = |file: &str, size: u32| Box::new(FileFlash::open(&dir.join(file), size).unwrap()) as Box<dyn Flash>;
        let update = FpgaUpdate::new(bus.clone(), Some(flash("fpga_application", 0x60_0000)),
                                     Some(flash("fpga_state", 0x1_0000)), false)
            .with_golden(flash("fpga_golden", 0x60_0000))
            .with_boot(flash("opensbi", 0x8_0000), flash("u-boot", 0x10_0000));
        update.install(&upload(&image())).unwrap();
        update.clear_flag(TRIED);
        update.clear_flag(CONFIRMED);
        Card { bus, update: Arc::new(update), _dir: TempDir(dir) }
    }

    fn golden_upload(image: &[u8], version: u32) -> Vec<u8> {
        let mut u = upload(image);
        u[12..16].copy_from_slice(&(ROLE_GOLDEN as u32).to_le_bytes());
        u[16..20].copy_from_slice(&0u32.to_le_bytes());
        u[HEADER_VERSION..HEADER_SIZE].copy_from_slice(&version.to_le_bytes());
        u
    }

    fn boot_upload(opensbi: &[u8], uboot: &[u8]) -> Vec<u8> {
        let mut image = vec![0xff; OPENSBI_SIZE + uboot.len()];
        image[..opensbi.len()].copy_from_slice(opensbi);
        image[OPENSBI_SIZE..].copy_from_slice(uboot);
        let mut u = BOOT_MAGIC.to_vec();
        for v in [HEADER_SIZE as u32, BOOT_KIND, BOOT_ADDRESS, image.len() as u32, crc32(0, &image)] {
            u.extend_from_slice(&v.to_le_bytes());
        }
        u.resize(HEADER_SIZE, 0);
        u.extend_from_slice(&image);
        u
    }

    #[test]
    fn the_golden_image_is_taken_only_as_the_build_that_runs() {
        let c = settled_card("golden", 0x05b2d671);
        let image = image();
        // another build, a build of changed sources, an application image's file
        assert!(c.update.install_golden(&golden_upload(&image, 0x0af4ff3c)).unwrap_err().contains("install that build"));
        assert!(c.update.install_golden(&golden_upload(&image, 0x85b2d671)).unwrap_err().contains("committed"));
        assert!(c.update.install_golden(&golden_upload(&image, 0)).is_err());
        assert!(c.update.install_golden(&upload(&image)).unwrap_err().contains("not a golden"));
        assert!(FpgaUpdate::is_golden(&golden_upload(&image, 1)) && !FpgaUpdate::is_golden(&upload(&image)));
        // the build that runs: written, and found there the second time
        let done = c.update.install_golden(&golden_upload(&image, 0x05b2d671)).unwrap();
        assert!(done.changed && done.size == image.len() as u32);
        let mut back = vec![0; image.len()];
        c.update.golden.as_ref().unwrap().lock().unwrap().read(0, &mut back).unwrap();
        assert_eq!(back, image);
        assert!(!c.update.install_golden(&golden_upload(&image, 0x05b2d671)).unwrap().changed);
        // a damaged file
        let mut damaged = golden_upload(&image, 0x05b2d671);
        *damaged.last_mut().unwrap() ^= 1;
        assert!(c.update.install_golden(&damaged).unwrap_err().contains("CRC"));
    }

    #[test]
    fn the_golden_image_and_boot_code_only_on_a_settled_card() {
        // the application image running, but not confirmed
        let c = settled_card("unsettled", 0x05b2d671);
        c.update.install(&upload(&image())).unwrap();
        assert!(c.update.install_golden(&golden_upload(&image(), 0x05b2d671)).unwrap_err().contains("not confirmed"));
        assert!(c.update.install_boot(&boot_upload(&[1; 2000], &[2; 3000])).unwrap_err().contains("not confirmed"));
        // on the golden image
        c.bus.write(REG_ROLE, ROLE_MAGIC | ROLE_GOLDEN as u32);
        assert!(c.update.install_golden(&golden_upload(&image(), 0x05b2d671)).unwrap_err().contains("golden image"));
    }

    #[test]
    fn the_boot_code_goes_into_its_two_partitions() {
        let c = settled_card("boot", 0x05b2d671);
        let (opensbi, uboot) = (vec![0x13u8; 130_000], (0..600_000u32).map(|n| (n * 3) as u8 | 1).collect::<Vec<u8>>());
        let done = c.update.install_boot(&boot_upload(&opensbi, &uboot)).unwrap();
        assert!(done.changed);
        let mut boot = c.update.boot.as_ref().unwrap().lock().unwrap();
        let (mut a, mut b) = (vec![0; opensbi.len() + 1], vec![0; uboot.len()]);
        boot.0.read(0, &mut a).unwrap();
        boot.1.read(0, &mut b).unwrap();
        assert!(a[..opensbi.len()] == opensbi[..] && a[opensbi.len()] == 0xff && b == uboot);
        drop(boot);
        assert!(!c.update.install_boot(&boot_upload(&opensbi, &uboot)).unwrap().changed);
        // not the boot code
        let mut damaged = boot_upload(&opensbi, &uboot);
        damaged[100] ^= 1;
        assert!(c.update.install_boot(&damaged).unwrap_err().contains("CRC"));
        assert!(c.update.install_boot(&boot_upload(&opensbi, &[])).is_err());
        assert!(c.update.install_boot(&upload(&image())).unwrap_err().contains("header"));
    }

    /// a flash whose first `bad` writes store a wrong byte
    struct Flaky {
        flash: FileFlash,
        bad: usize,
    }

    impl Flash for Flaky {
        fn size(&self) -> u32 { self.flash.size() }
        fn erase_size(&self) -> u32 { self.flash.erase_size() }
        fn read(&mut self, offset: u32, buf: &mut [u8]) -> io::Result<()> { self.flash.read(offset, buf) }
        fn erase(&mut self, offset: u32, len: u32) -> io::Result<()> { self.flash.erase(offset, len) }
        fn write(&mut self, offset: u32, data: &[u8]) -> io::Result<()> {
            if self.bad == 0 {
                return self.flash.write(offset, data);
            }
            self.bad -= 1;
            let mut wrong = data.to_vec();
            wrong[0] ^= 0x10;
            self.flash.write(offset, &wrong)
        }
    }

    #[test]
    fn a_write_is_repeated_until_it_reads_back() {
        let dir = std::env::temp_dir().join(format!("psud_update_flaky_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let _cleanup = TempDir(dir.clone());
        let data = vec![0x5a; 70_000];
        let mut flash = Flaky { flash: FileFlash::open(&dir.join("a"), 0x10_0000).unwrap(), bad: 2 };
        assert_eq!(write_surely(&mut flash, &data, "the test"), Ok(true));
        assert_eq!(write_surely(&mut flash, &data, "the test"), Ok(false));
        let mut flash = Flaky { flash: FileFlash::open(&dir.join("b"), 0x10_0000).unwrap(), bad: 9 };
        assert!(write_surely(&mut flash, &data, "the test").unwrap_err().contains("BROKEN"));
        assert!(write_surely(&mut flash, &vec![0; 0x20_0000], "the test").unwrap_err().contains("fit"));
    }

    #[test]
    fn a_reload_that_comes_back_to_golden_is_not_asked_for_again() {
        // a confirmed application image, the card on the golden image (a power-up): switched to, the marker left
        let c = settled_card("loop", 0x05b2d671);
        let marker = c._dir.0.join("switching");
        let update = Arc::try_unwrap(c.update).ok().unwrap().with_marker(marker.clone());
        c.bus.write(REG_ROLE, ROLE_MAGIC | ROLE_GOLDEN as u32);
        assert!(update.decide(), "a confirmed image is switched to");
        update.switch(); // (not reconfiguring in the tests: the marker is written all the same below)
        std::fs::write(&marker, update.read_state().unwrap().sequence.to_string()).unwrap();
        // the next start is the golden image again: no second reload, the image failed
        assert!(!update.decide());
        assert!(!marker.exists());
        assert!(update.read_state().unwrap().failed);
        assert!(!update.decide(), "nor at the start after that");
        // a marker of another image, or the application image's start, changes nothing
        std::fs::write(&marker, "999").unwrap();
        assert!(!update.decide());
        std::fs::write(&marker, "1").unwrap();
        c.bus.write(REG_ROLE, ROLE_MAGIC | ROLE_APPLICATION as u32);
        assert!(!update.decide());
        assert!(!marker.exists(), "the application image's start takes the marker");
    }

    #[test]
    fn the_application_images_start_writes_the_record_again_after_u_boots_reload() {
        let c = settled_card("rearm", 0x05b2d671);
        let before = c.update.read_state().unwrap();
        assert!(before.tried && before.confirmed && !before.failed);
        // U-Boot clears the word behind the record and reloads
        c.update.clear_flag(ASKED);
        assert!(!c.update.decide());
        let mut asked = [0u8; 4];
        c.update.state.as_ref().unwrap().lock().unwrap().read(ASKED, &mut asked).unwrap();
        assert_eq!(asked, [0xff; 4], "U-Boot asks again at the next power-up");
        let after = c.update.read_state().unwrap();
        assert_eq!((after.size, after.crc32, after.sequence), (before.size, before.crc32, before.sequence));
        assert!(after.tried && after.confirmed && !after.failed);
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
        assert!(c.update.install(&bad).unwrap_err().contains("not an application"));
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
