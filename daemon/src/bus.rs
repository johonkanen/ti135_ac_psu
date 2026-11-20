//! The PSU's register bus: 32 bit registers, register r at byte offset 4 r of a window.
//!
//! On the card the window is a UIO map of the FPGA's APB slave (`psu` in the device tree, map 0 the register
//! bus, map 1 the scope's DMA). On a PC, [`SimBus`] is a plain register file, enough for the daemon to run and
//! for its tests: it reads back what was written.

use std::collections::HashMap;
use std::fs::{self, File, OpenOptions};
use std::io;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use memmap2::{MmapOptions, MmapRaw};

pub trait RegisterBus: Send + Sync {
    fn read(&self, register: u32) -> u32;
    fn write(&self, register: u32, value: u32);
}

/// One map of a UIO device, mapped once.
pub struct UioMap {
    map: MmapRaw,
    words: usize,
    physical: u64,
}

impl UioMap {
    /// Map `index` of the UIO device whose name (`/sys/class/uio/uioN/name`, the device tree node's name) is
    /// `name`.
    pub fn open(name: &str, index: usize) -> io::Result<UioMap> {
        let device = find_uio(name)?;
        let size = read_hex(&device.sys.join(format!("maps/map{index}/size")))?;
        let physical = read_hex(&device.sys.join(format!("maps/map{index}/addr")))?;
        let file: File = OpenOptions::new().read(true).write(true).open(&device.dev)?;
        // UIO selects map n with an mmap offset of n pages
        let page = 4096u64;
        let map = MmapOptions::new()
            .offset(index as u64 * page)
            .len(size as usize)
            .map_raw(&file)?;
        Ok(UioMap { map, words: size as usize / 4, physical })
    }

    /// the map's physical address, for the FPGA's DMA
    pub fn physical(&self) -> u64 {
        self.physical
    }

    pub fn len_bytes(&self) -> usize {
        self.words * 4
    }

    pub fn as_ptr(&self) -> *const u8 {
        self.map.as_ptr()
    }
}

impl RegisterBus for UioMap {
    fn read(&self, register: u32) -> u32 {
        let r = register as usize;
        assert!(r < self.words, "register {r} outside the window");
        // SAFETY: inside the mapping; device registers are read with volatile 32 bit accesses
        unsafe { std::ptr::read_volatile((self.map.as_ptr() as *const u32).add(r)) }
    }

    fn write(&self, register: u32, value: u32) {
        let r = register as usize;
        assert!(r < self.words, "register {r} outside the window");
        // SAFETY: as read
        unsafe { std::ptr::write_volatile((self.map.as_mut_ptr() as *mut u32).add(r), value) }
    }
}

struct UioDevice {
    sys: PathBuf,
    dev: PathBuf,
}

fn find_uio(name: &str) -> io::Result<UioDevice> {
    for entry in fs::read_dir("/sys/class/uio")? {
        let sys = entry?.path();
        if fs::read_to_string(sys.join("name")).map(|n| n.trim() == name).unwrap_or(false) {
            let dev = Path::new("/dev").join(sys.file_name().unwrap());
            return Ok(UioDevice { sys, dev });
        }
    }
    Err(io::Error::new(io::ErrorKind::NotFound, format!("no UIO device named {name}")))
}

fn read_hex(path: &Path) -> io::Result<u64> {
    let text = fs::read_to_string(path)?;
    u64::from_str_radix(text.trim().trim_start_matches("0x"), 16)
        .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, format!("{}: {e}", path.display())))
}

/// A register file in memory, for running without the card.
#[derive(Default)]
pub struct SimBus {
    registers: Mutex<HashMap<u32, u32>>,
}

impl RegisterBus for SimBus {
    fn read(&self, register: u32) -> u32 {
        *self.registers.lock().unwrap().get(&register).unwrap_or(&0)
    }

    fn write(&self, register: u32, value: u32) {
        self.registers.lock().unwrap().insert(register, value);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sim_bus_reads_back() {
        let bus = SimBus::default();
        assert_eq!(bus.read(760), 0);
        bus.write(760, 0x3f);
        assert_eq!(bus.read(760), 0x3f);
    }
}
