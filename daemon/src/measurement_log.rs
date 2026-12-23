//! The measurement log: every value the FPGA's measurement scaler puts out, as it comes, in a ring in DDR that the
//! FPGA writes itself (fpga/source/measurements/measurement_logger.vhd, capability bit 6, registers 1400..). psud
//! gives the ring's place and restarts the log at its start; from then on record n of the log is at the ring's
//! record n modulo its length, and the FPGA counts the records in the memory. The pages and other clients read the
//! history from there (web.rs: /measurements/log) without a capture.
//!
//! A record is 16 bytes, little endian: the clocks of 125 MHz since the FPGA started (u64), the value (i32, fixed
//! point with 20 fractional bits, in the scaler's units and signs), the scaler's channel (u8), the record's number
//! (its lowest 24 bits).

use std::io;
use std::sync::Arc;
use std::thread::sleep;
use std::time::{Duration, Instant};

use crate::bus::{RegisterBus, Ring};

pub const RECORD_BYTES: usize = 16;
/// the FPGA logic's clock, the records' time base
pub const CLOCK_HZ: f64 = 125_000_000.0;
/// 4 MB: 262144 records (the FPGA may write 528 MB, of which the scope's ring takes 512)
pub const RING_RECORDS: u64 = 1 << 18;
/// the most records one answer carries (1 MB)
pub const ANSWER_RECORDS: u64 = 1 << 16;
/// records next to the newest that the FPGA may be writing, beyond its count (its FIFO and a burst): not served
const IN_FLIGHT: u64 = 1024;

const CAPABILITY_REGISTER: u32 = 1336;
const CAPABILITY_MEASUREMENT_LOG: u32 = 1 << 6;
const BASE: u32 = 1400;
const RING_ADDRESS: u32 = 0;
const RING_LENGTH: u32 = 1;
const COMMAND_STATUS: u32 = 2;
const WRITTEN_LOW: u32 = 3;
const WRITTEN_HIGH: u32 = 4;
const DROPPED: u32 = 5;
const CLOCKS_LOW: u32 = 6;
const CLOCKS_HIGH: u32 = 7;
const RESTART: u32 = 1;
const STATUS_READY: u32 = 1;
const STATUS_REFUSED: u32 = 1 << 1;

/// a record's fields
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct LogRecord {
    pub clocks: u64,
    pub value: f64,
    pub channel: u8,
    /// the record's number, its lowest 24 bits
    pub number: u32,
}

/// a record from its 16 bytes
pub fn parse(bytes: &[u8]) -> LogRecord {
    let clocks = u64::from_le_bytes(bytes[0..8].try_into().unwrap());
    let raw = i32::from_le_bytes(bytes[8..12].try_into().unwrap());
    let last = u32::from_le_bytes(bytes[12..16].try_into().unwrap());
    LogRecord { clocks, value: raw as f64 / (1 << 20) as f64, channel: last as u8, number: last >> 8 }
}

/// The records an answer to `from` carries, (first, count): those the ring still holds of the `written` so far,
/// from `from` or the oldest held if that is later, at most `most`. A `from` past the newest gets none, at
/// `written`.
pub fn span(from: u64, written: u64, ring_records: u64, most: u64) -> (u64, u64) {
    let oldest = written.saturating_sub(ring_records.saturating_sub(IN_FLIGHT));
    let first = from.clamp(oldest, written);
    (first, (written - first).min(most))
}

/// the log's state, for the status answer
pub struct Status {
    pub ready: bool,
    pub refused: bool,
    pub errors: u32,
    pub written: u64,
    pub dropped: u32,
    pub clocks: u64,
}

pub struct MeasurementLog {
    registers: Arc<dyn RegisterBus>,
    ring: Ring,
    records: u64,
}

/// The log stopped for good: given a ring of nothing at address 0, which the FPGA refuses, dropping every record from
/// then on. It says so when the burst under way is in the memory.
pub fn stop(registers: &dyn RegisterBus) -> io::Result<()> {
    if registers.read(CAPABILITY_REGISTER) & CAPABILITY_MEASUREMENT_LOG == 0 {
        return Ok(());
    }
    registers.write(BASE + RING_ADDRESS, 0);
    registers.write(BASE + RING_LENGTH, 0);
    registers.write(BASE + COMMAND_STATUS, RESTART);
    let started = Instant::now();
    while registers.read(BASE + COMMAND_STATUS) & (STATUS_READY | STATUS_REFUSED) != STATUS_REFUSED {
        if started.elapsed() > Duration::from_millis(500) {
            return Err(io::Error::other("the measurement log does not stop"));
        }
        sleep(Duration::from_millis(1));
    }
    Ok(())
}

impl Drop for MeasurementLog {
    /// the FPGA must not write the ring's memory once it is Linux's again
    fn drop(&mut self) {
        if let Err(e) = stop(self.registers.as_ref()) {
            eprintln!("psud: {e}");
        }
    }
}

impl MeasurementLog {
    /// The log started at its first record, in a ring of its own; None with an image without it (capability bit 6:
    /// the golden image fda392d and older).
    pub fn start(registers: Arc<dyn RegisterBus>) -> io::Result<Option<MeasurementLog>> {
        if registers.read(CAPABILITY_REGISTER) & CAPABILITY_MEASUREMENT_LOG == 0 {
            return Ok(None);
        }
        // a psud that was killed has left the log writing into memory that is Linux's again
        stop(registers.as_ref())?;
        let ring = Ring::allocate(RING_RECORDS as usize * RECORD_BYTES)?;
        registers.write(BASE + RING_ADDRESS, ring.physical() as u32);
        registers.write(BASE + RING_LENGTH, RING_RECORDS as u32);
        registers.write(BASE + COMMAND_STATUS, RESTART);
        let log = MeasurementLog { registers, ring, records: RING_RECORDS };
        let started = Instant::now();
        loop {
            let status = log.status();
            if status.refused {
                return Err(io::Error::other(format!("the FPGA refused the ring at {:#x}", log.ring.physical())));
            }
            if status.ready {
                break;
            }
            if started.elapsed() > Duration::from_millis(100) {
                return Err(io::Error::other("the log did not restart"));
            }
            sleep(Duration::from_millis(1));
        }
        eprintln!("psud: the measurement log: {} records ({} MB) at {:#x}", log.records,
                  log.ring.len_bytes() >> 20, log.ring.physical());
        Ok(Some(log))
    }

    pub fn ring_records(&self) -> u64 {
        self.records
    }

    /// where the ring is mapped, for sending it by reference (stream.rs: /log on the stream's port)
    pub fn view(&self) -> crate::capture::RingView {
        crate::capture::RingView { base: self.ring.as_ptr(), records: self.records }
    }

    /// the records in the memory since the start
    pub fn written(&self) -> u64 {
        let low = self.registers.read(BASE + WRITTEN_LOW);
        let high = self.registers.read(BASE + WRITTEN_HIGH);
        (high as u64) << 32 | low as u64
    }

    pub fn status(&self) -> Status {
        let status = self.registers.read(BASE + COMMAND_STATUS);
        let low = self.registers.read(BASE + CLOCKS_LOW);
        let high = self.registers.read(BASE + CLOCKS_HIGH);
        Status {
            ready: status & STATUS_READY != 0,
            refused: status & STATUS_REFUSED != 0,
            errors: status >> 16,
            written: self.written(),
            dropped: self.registers.read(BASE + DROPPED),
            clocks: (high as u64) << 32 | low as u64,
        }
    }

    /// The records from `from` (see span): (the first one's number, the written count, their bytes). Records the
    /// FPGA wrote over while they were copied are left out from the front.
    pub fn read(&self, from: u64) -> (u64, u64, Vec<u8>) {
        let written = self.written();
        let (mut first, count) = span(from, written, self.records, ANSWER_RECORDS);
        let mut bytes = vec![0u8; count as usize * RECORD_BYTES];
        let mut done = 0u64;
        while done < count {
            let slot = (first + done) % self.records;
            let run = (count - done).min(self.records - slot);
            // SAFETY: inside the ring's mapping, which lives as long as the log; the FPGA writes it, a record
            // written over meanwhile is found below
            unsafe {
                std::ptr::copy_nonoverlapping(
                    self.ring.as_ptr().add(slot as usize * RECORD_BYTES),
                    bytes.as_mut_ptr().add(done as usize * RECORD_BYTES),
                    run as usize * RECORD_BYTES,
                );
            }
            done += run;
        }
        // what the ring still held when the copy ended, and each record's own number
        let (oldest, _) = span(0, self.written(), self.records, 0);
        let mut skip = oldest.saturating_sub(first).min(count);
        while skip < count {
            let record = parse(&bytes[skip as usize * RECORD_BYTES..][..RECORD_BYTES]);
            if record.number == ((first + skip) & 0xff_ffff) as u32 {
                break;
            }
            skip += 1;
        }
        bytes.drain(..skip as usize * RECORD_BYTES);
        first += skip;
        (first, written, bytes)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// the log's registers as the FPGA has them: a restart takes the ring's place after `busy` looks at the status (the
    /// burst under way), and refuses one outside the memory it may write
    struct LogModel {
        capable: bool,
        state: std::sync::Mutex<(u32, u32, u32, u32)>, // address, records, status, looks left
        busy: u32,
    }

    impl LogModel {
        fn new(capable: bool, busy: u32) -> LogModel {
            LogModel { capable, state: std::sync::Mutex::new((0x3f30_0000, 1 << 18, STATUS_READY, 0)), busy }
        }
    }

    impl RegisterBus for LogModel {
        fn read(&self, register: u32) -> u32 {
            let mut s = self.state.lock().unwrap();
            match register {
                CAPABILITY_REGISTER => if self.capable { CAPABILITY_MEASUREMENT_LOG } else { 0 },
                r if r == BASE + COMMAND_STATUS => {
                    if s.2 == 0 {
                        if s.3 == 0 {
                            s.2 = if s.0 < 0x1f00_0000 || s.1 == 0 { STATUS_REFUSED } else { STATUS_READY };
                        } else {
                            s.3 -= 1;
                        }
                    }
                    s.2
                }
                r => panic!("register {r} read"),
            }
        }
        fn write(&self, register: u32, value: u32) {
            let mut s = self.state.lock().unwrap();
            match register - BASE {
                RING_ADDRESS => s.0 = value,
                RING_LENGTH => s.1 = value,
                COMMAND_STATUS => {
                    assert_eq!(value, RESTART);
                    (s.2, s.3) = (0, self.busy);
                }
                r => panic!("register {r} written"),
            }
        }
    }

    #[test]
    fn the_log_is_refused_its_ring_when_its_stop_returns() {
        for busy in [0, 1, 20] {
            let log = LogModel::new(true, busy);
            stop(&log).unwrap();
            assert_eq!(log.state.lock().unwrap().2, STATUS_REFUSED);
            stop(&log).unwrap(); // and once more, as main and the log's own end do
            assert_eq!(log.state.lock().unwrap().2, STATUS_REFUSED);
        }
    }

    #[test]
    fn a_log_that_does_not_stop_is_an_error() {
        assert!(stop(&LogModel::new(true, u32::MAX)).is_err());
    }

    #[test]
    fn an_image_without_the_log_is_left_alone() {
        let log = LogModel::new(false, 0);
        stop(&log).unwrap();
        assert_eq!(log.state.lock().unwrap().0, 0x3f30_0000);
    }

    #[test]
    fn a_record_s_fields() {
        let mut bytes = [0u8; 16];
        bytes[0..8].copy_from_slice(&0x0123_4567_89ab_cdefu64.to_le_bytes());
        bytes[8..12].copy_from_slice(&(-(3i32 << 20) - (1 << 19)).to_le_bytes()); // -3.5
        bytes[12..16].copy_from_slice(&((0x12_3456u32 << 8) | 7).to_le_bytes());
        let record = parse(&bytes);
        assert_eq!(record, LogRecord { clocks: 0x0123_4567_89ab_cdef, value: -3.5, channel: 7, number: 0x12_3456 });
    }

    #[test]
    fn what_an_answer_carries() {
        let ring = 10_000;
        // from the start, all written so far
        assert_eq!(span(0, 10, ring, 100), (0, 10));
        // at most `most`
        assert_eq!(span(0, 500, ring, 100), (0, 100));
        // a from past the newest: none, at the newest
        assert_eq!(span(20, 10, ring, 100), (10, 0));
        assert_eq!(span(10, 10, ring, 100), (10, 0));
    }

    #[test]
    fn records_written_over_are_not_served() {
        // ring 4096 records: the oldest held keeps IN_FLIGHT records away from the FPGA's writing
        let ring = 4096;
        assert_eq!(span(0, 10_000, ring, 1 << 20), (10_000 - (ring - IN_FLIGHT), ring - IN_FLIGHT));
        assert_eq!(span(9_000, 10_000, ring, 1 << 20), (9_000, 1_000));
    }
}
