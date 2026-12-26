//! Captures: the FPGA's scope_capture on the card ([`HwCapture`]), or its software stand-in ([`SimCapture`],
//! the Ti60 kit firmware's capture_sim.c: the test signals of test_signal_generator.vhd).
//!
//! On the card every capture is a deep capture: the scope writes records of eight int16 channels around a ring in
//! DDR (bus::Ring): itself, through its own AXI master (capability bit 5, the ring's place in registers 1390..),
//! or in older images through an Efinix DMA that psud sets up. Register 12 gives the ring record of sample 0. The
//! stream uses the same ring, the capture continuous (mode bit 1), register 22 counting the records taken.
//! Captures and the stream never run at once: the [`Capture`] is behind one lock.
//!
//! The hard SoC's DDR port is coherent with the CPUs' caches (Efinix's device trees mark its masters
//! dma-coherent), so the ring is read straight from the mapping. To be checked at bring-up (BRINGUP.md).

use std::sync::Arc;
use std::thread::sleep;
use std::time::{Duration, Instant};

use crate::bus::{RegisterBus, Ring};
use crate::config::{CHANNELS, MAX_LENGTH, Mode, ScopeConfig, SOURCES};

/// the scope's sample clock (fpga/psu: the PSU logic's 125 MHz)
pub const CLOCK_HZ: f64 = 125_000_000.0;
pub const RECORD_BYTES: usize = CHANNELS * 2;

/// a capture longer than this stays in the ring and is sent from there (Captured::in_ring): records
pub const COPIED_UP_TO: u32 = 1_000_000;

/// A capture's records where the scope's DMA wrote them: `length` records from `start` of the ring (wrapping).
/// They stay until the scope is armed again.
#[derive(Clone, Copy)]
pub struct InRing {
    pub view: RingView,
    pub start: u64,
}

pub struct Captured {
    /// sample-major: all channels of sample 0, then sample 1, ... Empty for a capture left in the ring
    pub samples: Vec<i16>,
    pub in_ring: Option<InRing>,
    pub length: u32,
    pub pre: u32,
    pub forced: bool,
    pub lost: u32, // samples the memory did not take since the arm: broken if not 0
}

#[derive(Debug, PartialEq, Eq)]
pub enum NotYet {
    Waiting, // no trigger yet
    Busy,    // the stream has the scope
}

pub trait Capture: Send {
    fn source_names(&mut self) -> Vec<String>;
    /// one capture with the settings: taken, or not yet (the trigger has not come); `force` takes it without
    fn run(&mut self, config: &ScopeConfig, force: bool) -> Result<Captured, NotYet>;
    /// the longest capture: samples
    fn max_length(&self) -> u32 {
        1 << 16
    }
    /// the continuous capture into the stream ring, from record 0
    fn stream_start(&mut self, config: &ScopeConfig);
    fn stream_stop(&mut self);
    /// records taken since stream_start
    fn stream_written(&mut self) -> u64;
    /// stream records first.. into out (whole records), from the ring (first taken modulo its length)
    fn stream_read(&mut self, first: u64, out: &mut [i16]);
    fn stream_ring_records(&self) -> u64;
    /// the stream ring's memory, for sending straight from it (the card's); None: read through stream_read
    fn stream_ring_view(&self) -> Option<RingView> {
        None
    }
    /// Nothing writes the ring any more, for psud's end: its memory goes back to Linux then, and the FPGA would go
    /// on writing it. Whoever calls it keeps the capture's lock until psud has ended, so nothing arms it again.
    fn end(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

/// Where the stream ring is mapped: valid as long as the process runs (the card's ring is never unmapped). Memory
/// the kernel has pages for: a socket can send it by reference.
#[derive(Clone, Copy)]
pub struct RingView {
    pub base: *const u8,
    pub records: u64,
}

// SAFETY: the mapping is the process's for its whole life; the stream only reads it
unsafe impl Send for RingView {}
unsafe impl Sync for RingView {}

fn sample_rate(config: &ScopeConfig) -> f64 {
    CLOCK_HZ / (config.divider as f64 + 1.0)
}

fn phase_step(config: &ScopeConfig) -> u32 {
    (config.generator_hz / sample_rate(config) * 4_294_967_296.0) as i64 as u32
}

// ------------------------------------------------------------------------------------------------- card

// scope_capture's registers, from its base (fpga_registers_pkg: the scope at 600)
const SCOPE_BASE: u32 = 600;
const REG_COMMAND: u32 = 0;
const REG_DIVIDER: u32 = 1;
const REG_TRIGGER: u32 = 2;
const REG_LEVEL: u32 = 3;
const REG_PRE: u32 = 4;
const REG_LENGTH: u32 = 5;
const REG_SOURCES_LO: u32 = 6;
const REG_PHASE_STEP: u32 = 7;
const REG_INFORMATION: u32 = 8;
const REG_MODE: u32 = 10;
const REG_OVERFLOWS: u32 = 11;
const REG_START_RECORD: u32 = 12;
const REG_DEEP_RECORDS: u32 = 13;
const REG_SOURCES_HI: u32 = 14;
const REG_PROBE_INDEX: u32 = 16;
const REG_PROBE_NAME: u32 = 17;
const REG_WRITTEN: u32 = 22;

const COMMAND_ARM: u32 = 1;
const COMMAND_FORCE: u32 = 2;
const COMMAND_STOP: u32 = 4;
const STATE_MASK: u32 = 7;
const STATE_IDLE: u32 = 0;
const STATE_DONE: u32 = 4;
const STATUS_FORCED: u32 = 1 << 8;
const TRIGGER_ENABLE: u32 = 1 << 8;
const MODE_DEEP: u32 = 1;
const MODE_CONTINUOUS: u32 = 2;

// the scope's DMA (an Efinix DMA's channel 0, dmasg.h), word registers of its map
const DMA_INPUT_STREAM: u32 = 0x08 / 4;
const DMA_INPUT_CONFIG: u32 = 0x0c / 4;
const DMA_OUTPUT_ADDRESS: u32 = 0x10 / 4;
const DMA_OUTPUT_CONFIG: u32 = 0x1c / 4;
const DMA_DIRECT_BYTES: u32 = 0x20 / 4;
const DMA_STATUS: u32 = 0x2c / 4;
const DMA_STATUS_BUSY: u32 = 1;
const DMA_STATUS_START: u32 = 1;
const DMA_STATUS_SELF_RESTART: u32 = 2;
const DMA_STATUS_STOP: u32 = 4;
const DMA_STATUS_LINKED_LIST_START: u32 = 1 << 4;
const DMA_LINKED_LIST_HEAD: u32 = 0x70 / 4;
/// a linked list descriptor (dmasg.h): status, control, from, to, next, in a 64 byte slot
const DESCRIPTOR_BYTES: usize = 64;
const DESCRIPTOR_COMPLETED: u32 = 1 << 31;
/// the most one transfer or descriptor moves: the DMA's byte count is 26 bits (Efinix's DMA IP has no wider option)
const TRANSFER_BYTES: u64 = 1 << 26;
/// the FPGA image's capabilities (fpga_registers_pkg's capability_register), bit 3: the scope's DMA takes linked
/// lists, the ring may be longer than one transfer
const CAPABILITY_REGISTER: u32 = 1336;
const CAPABILITY_SCOPE_LIST: u32 = 1 << 3;
/// bit 5: the scope writes its ring itself (no DMA): the ring's place in its registers 1390.. (scope_ring_registers)
const CAPABILITY_SCOPE_RING: u32 = 1 << 5;
const RING_REGISTERS: u32 = 1390;
const RING_ADDRESS: u32 = 0;
const RING_RECORDS: u32 = 1;
const RING_STATUS: u32 = 2;
const RING_REFUSED: u32 = 1 << 1;
const DMA_CONFIG_MEMORY: u32 = 1 << 12;
const DMA_BURST_BYTES: u32 = 256;

/// The ring is as long as the FPGA's scope says (register 13, scope_subsystem's g_deep_records: a power of two of
/// records, 64 MB in the first images, 512 MB since the scope's DMA takes linked lists). The triggered captures
/// use all of it; a capture and its padding must fit.
/// records of the ring a capture leaves free (the scope's padding)
const RING_MARGIN: u32 = 64;
/// the stream's ring: messages of 720 segments of 91 records (as the Ti60 card's), whole DMA bursts; as many as fit
/// in the ring (61 in 64 MB, 512 in 512 MB; the Ti60 card had 32)
pub const STREAM_SEGMENT_RECORDS: u64 = 91;
pub const STREAM_SEGMENTS: u64 = 720;
const STREAM_MESSAGE_RECORDS: u64 = STREAM_SEGMENTS * STREAM_SEGMENT_RECORDS;
/// the simulated capture's stream ring
const SIM_STREAM_RING_RECORDS: u64 = 61 * STREAM_MESSAGE_RECORDS;

/// the shortest ring worth having: 64 MB, the first images' length
const SHORTEST_RING_RECORDS: u32 = 1 << 22;
/// the longest ring is asked for this many times, this long apart, before a shorter one
const RING_TRIES: u32 = 3;
const RING_RETRY: Duration = Duration::from_millis(200);

/// The longest ring there is memory for, and its records: `longest` or that halved until `shortest`. The kernel may
/// refuse the 512 MB with nearly all of its contiguous area free, when a page that cannot be moved lies in the
/// middle (issues.md 13): psud without its longest ring is better than no psud, which also serves the supply.
fn longest_ring<R>(
    longest: u32, shortest: u32, wait: Duration, mut allocate: impl FnMut(u32) -> std::io::Result<R>,
) -> std::io::Result<(R, u32)> {
    let mut records = longest;
    let mut tries = RING_TRIES;
    loop {
        let e = match allocate(records) {
            Ok(ring) => return Ok((ring, records)),
            Err(e) => e,
        };
        eprintln!("psud: no memory for a capture ring of {} MB: {e}", (records as u64 * RECORD_BYTES as u64) >> 20);
        tries -= 1;
        if tries > 0 {
            sleep(wait);
        } else if records / 2 >= shortest {
            records /= 2;
            tries = 1;
        } else {
            return Err(e);
        }
    }
}

/// how long a writer of the FPGA's may take to stand still
const STOP_WITHIN: Duration = Duration::from_millis(500);

/// The scope stopped, and what it still had on the way in the memory: its state idle and its count of records in the
/// memory the same a millisecond later. The stop is given again until the state says so: the scope drops one that
/// comes on the very clock its state changes.
pub fn stop_scope(registers: &dyn RegisterBus) -> std::io::Result<()> {
    let until = Instant::now() + STOP_WITHIN;
    loop {
        registers.write(SCOPE_BASE + REG_COMMAND, COMMAND_STOP);
        let before = registers.read(SCOPE_BASE + REG_WRITTEN);
        sleep(Duration::from_millis(1));
        if registers.read(SCOPE_BASE + REG_COMMAND) & STATE_MASK == STATE_IDLE
            && registers.read(SCOPE_BASE + REG_WRITTEN) == before
        {
            return Ok(());
        }
        if Instant::now() >= until {
            return Err(std::io::Error::other("the scope does not stop"));
        }
    }
}

/// The scope's DMA of the older images stopped.
fn stop_dma(dma: &dyn RegisterBus) -> std::io::Result<()> {
    dma.write(DMA_STATUS, DMA_STATUS_STOP);
    let until = Instant::now() + STOP_WITHIN;
    while dma.read(DMA_STATUS) & DMA_STATUS_BUSY != 0 {
        if Instant::now() >= until {
            return Err(std::io::Error::other("the scope's DMA does not stop"));
        }
        sleep(Duration::from_millis(1));
    }
    Ok(())
}

/// The DMA's descriptors: a circular list over the ring, in memory of their own. The DMA stops at a descriptor it
/// has completed before, so a thread clears the completed marks behind it (a lap of the ring is seconds, the
/// thread looks every 20 ms).
struct Descriptors {
    memory: Ring,
}

// SAFETY: plain memory, written word by word by psud and by the DMA, each word's writer one at a time by design
unsafe impl Send for Descriptors {}
unsafe impl Sync for Descriptors {}

impl Descriptors {
    fn word(&self, descriptor: usize, word: usize) -> *mut u32 {
        debug_assert!((descriptor + 1) * DESCRIPTOR_BYTES <= self.memory.len_bytes() && word < 8);
        // SAFETY: inside the mapping (asserted above; the callers' counts come from `count`)
        unsafe { (self.memory.as_mut_ptr() as *mut u32).add(descriptor * DESCRIPTOR_BYTES / 4 + word) }
    }

    fn count(&self) -> usize {
        self.memory.len_bytes() / DESCRIPTOR_BYTES
    }

    /// `count` descriptors of `bytes` each over the memory from `to`, the last one's next the first
    fn chain(&self, to: u64, bytes: u64, count: usize) {
        assert!(count <= self.count() && bytes <= TRANSFER_BYTES);
        let base = self.memory.physical();
        for d in 0..count {
            let target = to + d as u64 * bytes;
            let next = base + ((d + 1) % count * DESCRIPTOR_BYTES) as u64;
            let words = [0, bytes as u32 - 1, 0, 0, target as u32, (target >> 32) as u32, next as u32, (next >> 32) as u32];
            for (w, value) in words.into_iter().enumerate() {
                // SAFETY: word() gives an address inside the mapping
                unsafe { std::ptr::write_volatile(self.word(d, w), value) };
            }
        }
    }

    /// the completed marks cleared: the DMA goes on through these descriptors at its next lap
    fn rearm(&self) {
        for d in 0..self.count() {
            // SAFETY: as chain
            unsafe {
                if std::ptr::read_volatile(self.word(d, 0)) & DESCRIPTOR_COMPLETED != 0 {
                    std::ptr::write_volatile(self.word(d, 0), 0);
                }
            }
        }
    }
}

pub struct HwCapture {
    registers: Arc<dyn RegisterBus>,
    dma: Arc<dyn RegisterBus>,
    ring: Ring,
    /// with an image whose scope DMA takes linked lists
    descriptors: Option<Arc<Descriptors>>,
    /// with an image whose scope writes the ring itself: no DMA at all
    writes_itself: bool,
    ring_records: u32,
    stream_ring_records: u64,
    armed: Option<ScopeConfig>,
    streaming: bool,
    written_high: u64,
    written_low: u32,
}

impl HwCapture {
    /// The card's capture: the ring as long as the FPGA's scope has it, from the kernel's contiguous memory; with
    /// a ring longer than one transfer the descriptors' list and the thread that keeps it armed.
    pub fn open(registers: Arc<dyn RegisterBus>, dma: Arc<dyn RegisterBus>) -> std::io::Result<HwCapture> {
        let ring_records = registers.read(SCOPE_BASE + REG_DEEP_RECORDS);
        if !ring_records.is_power_of_two() || ring_records < 1 << 16 {
            return Err(std::io::Error::other(format!("the FPGA's scope has a ring of {ring_records} records")));
        }
        let ring_bytes = ring_records as u64 * RECORD_BYTES as u64;
        let capabilities = registers.read(CAPABILITY_REGISTER);
        let writes_itself = capabilities & CAPABILITY_SCOPE_RING != 0;
        let list = capabilities & CAPABILITY_SCOPE_LIST != 0 && !writes_itself;
        if ring_bytes > TRANSFER_BYTES && !list && !writes_itself {
            return Err(std::io::Error::other("a ring longer than one transfer, and a scope DMA without linked lists"));
        }
        // a psud that was killed has left the scope writing into memory that is Linux's again
        let left = stop_scope(registers.as_ref());
        let left = if writes_itself { left } else { left.and(stop_dma(dma.as_ref())) };
        if let Err(e) = left {
            eprintln!("psud: before the start: {e}");
        }
        // a scope that writes the ring itself takes a shorter one too: it counts its records modulo the longest, a
        // power of two that every shorter power of two divides
        let shortest = if writes_itself { SHORTEST_RING_RECORDS.min(ring_records) } else { ring_records };
        let (ring, ring_records) = longest_ring(ring_records, shortest, RING_RETRY, |records| {
            Ring::allocate(records as usize * RECORD_BYTES)
        })?;
        let ring_bytes = ring_records as u64 * RECORD_BYTES as u64;
        eprintln!(
            "psud: the capture ring: {} MB at {:#x}, {}",
            ring.len_bytes() >> 20,
            ring.physical(),
            if writes_itself { "written by the FPGA's scope itself" } else { "written by the scope's DMA" }
        );
        let descriptors = if list {
            let descriptors = Arc::new(Descriptors { memory: Ring::allocate(4096)? });
            let keep = descriptors.clone();
            std::thread::Builder::new().name("scope-dma".into()).spawn(move || loop {
                keep.rearm();
                sleep(Duration::from_millis(20));
            })?;
            Some(descriptors)
        } else {
            None
        };
        // whole messages, and with a list the same number of them in each descriptor
        let pieces = if writes_itself { 1 } else { ring_bytes.div_ceil(TRANSFER_BYTES) };
        let messages = ring_bytes / (STREAM_MESSAGE_RECORDS * RECORD_BYTES as u64) / pieces * pieces;
        Ok(HwCapture {
            registers, dma, ring, descriptors, writes_itself, ring_records,
            stream_ring_records: messages * STREAM_MESSAGE_RECORDS,
            armed: None, streaming: false, written_high: 0, written_low: 0,
        })
    }

    fn reg_read(&self, r: u32) -> u32 {
        self.registers.read(SCOPE_BASE + r)
    }

    fn reg_write(&self, r: u32, value: u32) {
        self.registers.write(SCOPE_BASE + r, value)
    }

    /// The DMA around the ring's first `bytes`, from its start: one transfer that restarts itself, or with a
    /// list the descriptors' circle (as many as the bytes need, the same length each).
    fn dma_restart(&self, bytes: u64) {
        if self.writes_itself {
            // the scope takes its ring's place at the arm that follows
            self.registers.write(RING_REGISTERS + RING_ADDRESS, self.ring.physical() as u32);
            self.registers.write(RING_REGISTERS + RING_RECORDS, (bytes / RECORD_BYTES as u64) as u32);
            return;
        }
        self.dma.write(DMA_STATUS, DMA_STATUS_STOP);
        let until = Instant::now() + Duration::from_millis(10);
        while self.dma.read(DMA_STATUS) & DMA_STATUS_BUSY != 0 && Instant::now() < until {}
        self.dma.write(DMA_INPUT_STREAM, 0);
        self.dma.write(DMA_INPUT_CONFIG, 0);
        self.dma.write(DMA_OUTPUT_CONFIG, DMA_CONFIG_MEMORY | (DMA_BURST_BYTES - 1));
        match &self.descriptors {
            Some(descriptors) => {
                let count = bytes.div_ceil(TRANSFER_BYTES);
                assert!(bytes % count == 0 && bytes / count % DMA_BURST_BYTES as u64 == 0);
                descriptors.chain(self.ring.physical(), bytes / count, count as usize);
                self.dma.write(DMA_LINKED_LIST_HEAD, descriptors.memory.physical() as u32);
                self.dma.write(DMA_STATUS, DMA_STATUS_LINKED_LIST_START);
            }
            None => {
                self.dma.write(DMA_OUTPUT_ADDRESS, self.ring.physical() as u32);
                self.dma.write(DMA_DIRECT_BYTES, bytes as u32 - 1);
                self.dma.write(DMA_STATUS, DMA_STATUS_START | DMA_STATUS_SELF_RESTART);
            }
        }
    }

    /// after an arm: a ring the scope refused (outside the memory the FPGA may write) stops every capture
    fn check_ring(&self) {
        if self.writes_itself {
            sleep(Duration::from_micros(10));
            if self.registers.read(RING_REGISTERS + RING_STATUS) & RING_REFUSED != 0 {
                eprintln!("psud: the FPGA's scope refused the ring at {:#x}: outside the memory it may write", self.ring.physical());
            }
        }
    }

    fn set_sources_and_generator(&self, config: &ScopeConfig) {
        let (mut lo, mut hi) = (0u32, 0u32);
        for c in 0..4 {
            lo |= (config.sources[c] as u32) << (8 * c);
            hi |= (config.sources[c + 4] as u32) << (8 * c);
        }
        self.reg_write(REG_SOURCES_LO, lo);
        self.reg_write(REG_SOURCES_HI, hi);
        self.reg_write(REG_DIVIDER, config.divider);
        self.reg_write(REG_PHASE_STEP, phase_step(config));
    }

    fn arm(&mut self, config: &ScopeConfig) {
        let mut trigger = config.trigger_channel % CHANNELS as u32 | config.trigger_edge.min(2) << 4;
        if config.mode != Mode::Free {
            trigger |= TRIGGER_ENABLE;
        }
        self.reg_write(REG_COMMAND, COMMAND_STOP);
        self.dma_restart(self.ring_records as u64 * RECORD_BYTES as u64);
        self.reg_write(REG_TRIGGER, trigger);
        self.reg_write(REG_LEVEL, config.trigger_level as u16 as u32);
        let length = config.length.min(self.max_length());
        self.reg_write(REG_PRE, config.pre(length));
        self.reg_write(REG_LENGTH, length);
        self.set_sources_and_generator(config);
        self.reg_write(REG_MODE, MODE_DEEP);
        self.reg_write(REG_COMMAND, COMMAND_ARM);
        self.check_ring();
        self.armed = Some(config.clone());
    }

    /// records r.. of the ring (wrapping) into out
    fn copy_ring(&self, ring_records: u64, first: u64, out: &mut [i16]) {
        let records = out.len() / CHANNELS;
        let base = self.ring.as_ptr() as *const i16;
        let mut done = 0;
        while done < records {
            let at = (first + done as u64) % ring_records;
            let n = (records - done).min((ring_records - at) as usize);
            // SAFETY: at + n records lie inside the ring's mapping (checked at construction)
            unsafe {
                std::ptr::copy_nonoverlapping(
                    base.add(at as usize * CHANNELS),
                    out[done * CHANNELS..].as_mut_ptr(),
                    n * CHANNELS,
                );
            }
            done += n;
        }
    }
}

impl Capture for HwCapture {
    fn source_names(&mut self) -> Vec<String> {
        let information = self.reg_read(REG_INFORMATION);
        let count = ((information >> 24) as usize).min(SOURCES);
        (0..SOURCES)
            .map(|s| {
                if s >= count {
                    return "-".to_string();
                }
                self.reg_write(REG_PROBE_INDEX, s as u32);
                sleep(Duration::from_micros(1)); // its words fetched from the names' block RAM
                let mut bytes = Vec::with_capacity(16);
                for w in 0..4 {
                    bytes.extend_from_slice(&self.reg_read(REG_PROBE_NAME + w).to_be_bytes());
                }
                let name: String = bytes.iter().take_while(|&&b| b != 0).map(|&b| b as char).collect();
                if name.is_empty() { "-".to_string() } else { name }
            })
            .collect()
    }

    fn run(&mut self, config: &ScopeConfig, force: bool) -> Result<Captured, NotYet> {
        if self.streaming {
            return Err(NotYet::Busy);
        }
        if self.armed.as_ref() != Some(config) {
            self.arm(config);
        }
        if force {
            self.reg_write(REG_COMMAND, COMMAND_FORCE);
        }
        // a short wait for the trigger, the caller comes back
        let until = Instant::now() + Duration::from_millis(20);
        let mut status = self.reg_read(REG_COMMAND);
        while status & STATE_MASK != STATE_DONE && Instant::now() < until {
            sleep(Duration::from_millis(1));
            status = self.reg_read(REG_COMMAND);
        }
        if status & STATE_MASK != STATE_DONE {
            return Err(NotYet::Waiting);
        }
        self.armed = None;
        let lost = self.reg_read(REG_OVERFLOWS);
        // the last records are in the memory microseconds after the scope is done
        sleep(Duration::from_micros(20));
        let start = self.reg_read(REG_START_RECORD) & (self.ring_records - 1);
        let length = config.length.min(self.max_length());
        // a long capture is not copied: it is sent from the ring (the stream's port), which a copy of that
        // length would not fit beside
        let (samples, in_ring) = if length > COPIED_UP_TO {
            let view = RingView { base: self.ring.as_ptr(), records: self.ring_records as u64 };
            (Vec::new(), Some(InRing { view, start: start as u64 }))
        } else {
            let mut samples = vec![0i16; length as usize * CHANNELS];
            self.copy_ring(self.ring_records as u64, start as u64, &mut samples);
            (samples, None)
        };
        Ok(Captured { samples, in_ring, length, pre: config.pre(length), forced: status & STATUS_FORCED != 0, lost })
    }

    fn max_length(&self) -> u32 {
        MAX_LENGTH.min(self.ring_records - RING_MARGIN)
    }

    fn stream_start(&mut self, config: &ScopeConfig) {
        self.streaming = true;
        self.reg_write(REG_COMMAND, COMMAND_STOP);
        self.dma_restart(self.stream_ring_records * RECORD_BYTES as u64);
        self.reg_write(REG_TRIGGER, 0); // no trigger: from the start
        self.reg_write(REG_PRE, 0);
        self.reg_write(REG_LENGTH, 1);
        self.set_sources_and_generator(config);
        self.reg_write(REG_MODE, MODE_DEEP | MODE_CONTINUOUS);
        self.reg_write(REG_COMMAND, COMMAND_ARM);
        self.check_ring();
        self.armed = None;
        self.written_high = 0;
        self.written_low = 0;
    }

    fn stream_stop(&mut self) {
        self.reg_write(REG_COMMAND, COMMAND_STOP);
        self.armed = None;
        self.streaming = false;
    }

    fn stream_written(&mut self) -> u64 {
        let low = self.reg_read(REG_WRITTEN);
        if low < self.written_low {
            self.written_high += 1 << 32;
        }
        self.written_low = low;
        self.written_high | low as u64
    }

    fn stream_read(&mut self, first: u64, out: &mut [i16]) {
        self.copy_ring(self.stream_ring_records, first, out);
    }

    fn stream_ring_records(&self) -> u64 {
        self.stream_ring_records
    }

    fn stream_ring_view(&self) -> Option<RingView> {
        Some(RingView { base: self.ring.as_ptr(), records: self.stream_ring_records })
    }

    fn end(&mut self) -> std::io::Result<()> {
        self.armed = None;
        stop_scope(self.registers.as_ref())?;
        if self.writes_itself { Ok(()) } else { stop_dma(self.dma.as_ref()) }
    }
}

/// The card without memory for the scope's ring: no captures and no stream, everything else of psud works.
pub struct NoCapture;

impl Capture for NoCapture {
    fn source_names(&mut self) -> Vec<String> {
        vec!["-".to_string(); SOURCES]
    }

    fn run(&mut self, _config: &ScopeConfig, _force: bool) -> Result<Captured, NotYet> {
        Err(NotYet::Waiting)
    }

    fn stream_start(&mut self, _config: &ScopeConfig) {}

    fn stream_stop(&mut self) {}

    fn stream_written(&mut self) -> u64 {
        0
    }

    fn stream_read(&mut self, _first: u64, _out: &mut [i16]) {}

    /// none: the stream's port turns its clients away
    fn stream_ring_records(&self) -> u64 {
        0
    }
}

// ------------------------------------------------------------------------------------------------- simulation

const SINE_POINTS: usize = 1024;

/// test_signal_generator.vhd in software: sources 0..9 (sine, cosine, triangle, square, sawtooth, noise,
/// sine + noise, counter, the clock's two halves), sampled every divider + 1 clocks
pub struct SimCapture {
    sine: Vec<i16>,
    phase: u32,
    lfsr: u32,
    counter: u16,
    clock_count: u32,
    last: Instant,
    stream: Option<(ScopeConfig, Instant)>,
}

impl Default for SimCapture {
    fn default() -> SimCapture {
        let sine = (0..SINE_POINTS)
            .map(|i| (32000.0 * (std::f64::consts::TAU * i as f64 / SINE_POINTS as f64).sin()).round() as i16)
            .collect();
        SimCapture { sine, phase: 0, lfsr: 0xACE11234, counter: 0, clock_count: 0, last: Instant::now(), stream: None }
    }
}

impl SimCapture {
    fn value(&self, source: u8, phase: u32, lfsr: u32, counter: u16, clock_count: u32) -> i16 {
        let index = (phase >> 22) as usize;
        let noise = (lfsr & 0xffff) as u16 as i16;
        match source {
            0 => self.sine[index],
            1 => self.sine[(index + 256) % SINE_POINTS],
            2 => {
                let triangle = ((phase >> 15) & 0xffff) as i32;
                (if phase & 1 << 31 != 0 { 32767 - triangle } else { triangle - 32768 }) as i16
            }
            3 => {
                if phase & 1 << 31 != 0 { -24000 } else { 24000 }
            }
            4 => ((phase >> 16) ^ 0x8000) as u16 as i16,
            5 => noise,
            6 => (self.sine[index] / 2).wrapping_add(noise >> 4),
            7 => counter as i16,
            8 => (clock_count & 0xffff) as u16 as i16,
            9 => (clock_count >> 16) as u16 as i16,
            _ => 0,
        }
    }

    fn step(&mut self, increment: u32, clocks: u32) {
        self.phase = self.phase.wrapping_add(increment);
        let l = self.lfsr;
        self.lfsr = l << 1 | (((l >> 31) ^ (l >> 21) ^ (l >> 1) ^ l) & 1);
        self.counter = self.counter.wrapping_add(1);
        self.clock_count = self.clock_count.wrapping_add(clocks);
    }
}

fn crossed(before: i16, now: i16, level: i32, edge: u32) -> bool {
    let rising = (before as i32) < level && now as i32 >= level;
    let falling = before as i32 >= level && (now as i32) < level;
    match edge {
        0 => rising,
        1 => falling,
        _ => rising || falling,
    }
}

impl Capture for SimCapture {
    fn source_names(&mut self) -> Vec<String> {
        let names = [
            "sine", "cosine", "triangle", "square", "sawtooth", "noise", "sine + noise", "counter",
            "probe 0: clock 15:0", "probe 1: clock 31:16",
        ];
        (0..SOURCES).map(|s| names.get(s).copied().unwrap_or("-").to_string()).collect()
    }

    /// the generator runs on between captures as if it never stopped; a capture is taken from twice the record
    /// length of fresh samples, placed so that the first trigger crossing with room for the pre-trigger
    /// samples lands at sample pre
    fn run(&mut self, config: &ScopeConfig, force: bool) -> Result<Captured, NotYet> {
        if self.stream.is_some() {
            return Err(NotYet::Busy);
        }
        let increment = phase_step(config);
        let clocks = config.divider + 1;
        let length = config.length.min(1 << 16);
        let pre = config.pre(length);
        let passed = (self.last.elapsed().as_secs_f64() * sample_rate(config)) as u64;
        self.last = Instant::now();
        self.phase = self.phase.wrapping_add((passed as u32).wrapping_mul(increment));
        self.counter = self.counter.wrapping_add(passed as u16);
        self.clock_count = self.clock_count.wrapping_add((passed as u32).wrapping_mul(clocks));

        let window_len = 2 * length as usize;
        let mut window = vec![0i16; window_len * CHANNELS];
        for s in 0..window_len {
            for c in 0..CHANNELS {
                window[s * CHANNELS + c] =
                    self.value(config.sources[c], self.phase, self.lfsr, self.counter, self.clock_count);
            }
            self.step(increment, clocks);
        }
        let mut start = 0usize;
        let mut found = false;
        if config.mode != Mode::Free {
            let channel = (config.trigger_channel as usize) % CHANNELS;
            let mut s = (pre as usize).max(1);
            while s + (length - pre) as usize <= window_len {
                if crossed(window[(s - 1) * CHANNELS + channel], window[s * CHANNELS + channel],
                           config.trigger_level, config.trigger_edge) {
                    start = s - pre as usize;
                    found = true;
                    break;
                }
                s += 1;
            }
            if !found && !force {
                return Err(NotYet::Waiting);
            }
        }
        let samples = window[start * CHANNELS..(start + length as usize) * CHANNELS].to_vec();
        Ok(Captured { samples, in_ring: None, length, pre, forced: config.mode != Mode::Free && !found, lost: 0 })
    }

    fn stream_start(&mut self, config: &ScopeConfig) {
        self.stream = Some((config.clone(), Instant::now()));
    }

    fn stream_stop(&mut self) {
        self.stream = None;
    }

    fn stream_written(&mut self) -> u64 {
        match &self.stream {
            Some((config, started)) => (started.elapsed().as_secs_f64() * sample_rate(config)) as u64,
            None => 0,
        }
    }

    /// stream record n is the generator n samples after the start: the same every time it is read
    fn stream_read(&mut self, first: u64, out: &mut [i16]) {
        let Some((config, _)) = self.stream.clone() else { return };
        let increment = phase_step(&config);
        let clocks = config.divider + 1;
        for (r, record) in out.chunks_exact_mut(CHANNELS).enumerate() {
            let n = first + r as u64;
            let phase = (n as u32).wrapping_mul(increment);
            let lfsr = (n as u32).wrapping_mul(0x9E37_79B9) ^ 0xACE1_1234;
            for c in 0..CHANNELS {
                record[c] = self.value(config.sources[c], phase, lfsr, n as u16, (n as u32).wrapping_mul(clocks));
            }
        }
    }

    fn stream_ring_records(&self) -> u64 {
        SIM_STREAM_RING_RECORDS
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// the scope's command and count as the FPGA has them: records come until it stops, `late` more after that, one a
    /// read; the first `deaf` stops are dropped
    struct ScopeModel {
        state: std::sync::Mutex<(u32, u32, u32, u32)>, // state, written, deaf, late
    }

    impl ScopeModel {
        fn new(deaf: u32, late: u32) -> ScopeModel {
            ScopeModel { state: std::sync::Mutex::new((2, 100, deaf, late)) }
        }
    }

    impl RegisterBus for ScopeModel {
        fn read(&self, register: u32) -> u32 {
            let mut s = self.state.lock().unwrap();
            if s.0 != STATE_IDLE || s.3 > 0 {
                s.1 += 1;
                if s.0 == STATE_IDLE {
                    s.3 -= 1;
                }
            }
            match register - SCOPE_BASE {
                REG_COMMAND => s.0,
                REG_WRITTEN => s.1,
                r => panic!("register {r} read"),
            }
        }
        fn write(&self, register: u32, value: u32) {
            assert_eq!((register, value), (SCOPE_BASE + REG_COMMAND, COMMAND_STOP));
            let mut s = self.state.lock().unwrap();
            if s.2 > 0 { s.2 -= 1 } else { s.0 = STATE_IDLE }
        }
    }

    #[test]
    fn the_scope_stands_when_its_stop_returns() {
        for (deaf, late) in [(0, 0), (1, 0), (3, 0), (0, 7), (2, 5)] {
            let scope = ScopeModel::new(deaf, late);
            stop_scope(&scope).unwrap();
            let s = scope.state.lock().unwrap();
            assert_eq!((s.0, s.2, s.3), (STATE_IDLE, 0, 0), "deaf {deaf}, late {late}");
        }
    }

    #[test]
    fn a_scope_that_does_not_stop_is_an_error() {
        assert!(stop_scope(&ScopeModel::new(u32::MAX, 0)).is_err());
    }

    /// longest_ring with room for `room` records from the `from`th question on: what it got, and what it asked for
    fn asked(longest: u32, shortest: u32, room: u32, from: usize) -> (Option<u32>, Vec<u32>) {
        let mut questions = Vec::new();
        let got = longest_ring(longest, shortest, Duration::ZERO, |records| {
            questions.push(records);
            if records <= room && questions.len() > from { Ok(()) } else { Err(std::io::Error::other("no room")) }
        });
        (got.ok().map(|(_, records)| records), questions)
    }

    #[test]
    fn the_ring_is_the_longest_there_is_memory_for() {
        assert_eq!(asked(32, 4, 32, 0), (Some(32), vec![32]));
        assert_eq!(asked(32, 4, 32, 2), (Some(32), vec![32; 3]), "asked again before a shorter one");
        assert_eq!(asked(32, 4, 31, 0), (Some(16), vec![32, 32, 32, 16]));
        assert_eq!(asked(32, 4, 4, 0), (Some(4), vec![32, 32, 32, 16, 8, 4]));
        assert_eq!(asked(32, 4, 3, 0), (None, vec![32, 32, 32, 16, 8, 4]));
        assert_eq!(asked(32, 32, 16, 0), (None, vec![32; 3]), "an image that needs its whole ring");
    }

    #[test]
    fn without_a_ring_nothing_is_captured() {
        let config = ScopeConfig::default();
        assert_eq!(NoCapture.run(&config, true).err(), Some(NotYet::Waiting));
        assert_eq!((NoCapture.source_names().len(), NoCapture.stream_ring_records()), (SOURCES, 0));
        assert!(NoCapture.stream_ring_view().is_none());
    }

    #[test]
    fn a_rising_trigger_lands_at_pre() {
        let mut sim = SimCapture::default();
        let config = ScopeConfig { length: 1000, pre_percent: 25, ..ScopeConfig::default() };
        let c = sim.run(&config, false).expect("a sine crosses 0");
        assert_eq!((c.length, c.pre), (1000, 250));
        assert!(!c.forced);
        let at = |s: usize| c.samples[s * CHANNELS]; // channel 0: the sine
        assert!(at(249) < 0 && at(250) >= 0);
    }

    #[test]
    fn free_running_needs_no_trigger_and_normal_waits() {
        let mut sim = SimCapture::default();
        let free = ScopeConfig { mode: Mode::Free, ..ScopeConfig::default() };
        assert!(!sim.run(&free, false).unwrap().forced);
        // a level the sine never reaches
        let normal = ScopeConfig { mode: Mode::Normal, trigger_level: 32767, ..ScopeConfig::default() };
        assert_eq!(sim.run(&normal, false).err(), Some(NotYet::Waiting));
        assert!(sim.run(&normal, true).unwrap().forced);
    }

    #[test]
    fn the_stream_is_the_same_each_time_it_is_read() {
        let mut sim = SimCapture::default();
        let config = ScopeConfig::default();
        sim.stream_start(&config);
        let (mut a, mut b) = (vec![0i16; 8 * 100], vec![0i16; 8 * 100]);
        sim.stream_read(12345, &mut a);
        sim.stream_read(12345, &mut b);
        assert_eq!(a, b);
        assert_eq!(sim.run(&config, true).err(), Some(NotYet::Busy));
    }
}
