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

/// The stores to memory finished before one to a device, as Linux's writel does it. The card's CPU cores need it: some 60
/// stores to memory in a row, then one to a device, and the core can stand for good at its next fence (CPU_HANG.md).
/// It also lets the FPGA see what was written into the memory for it before the register that starts it. The standard
/// library's fences order the memory only, not devices.
#[inline(always)]
fn memory_before_device() {
    #[cfg(any(target_arch = "riscv32", target_arch = "riscv64"))]
    // SAFETY: a fence only
    unsafe {
        std::arch::asm!("fence w, o", options(nostack, preserves_flags))
    };
}

/// One map of a UIO device, mapped once.
pub struct UioMap {
    map: MmapRaw,
    words: usize,
}

impl UioMap {
    /// Map `index` of the UIO device whose name (`/sys/class/uio/uioN/name`, the device tree node's name) is
    /// `name`.
    pub fn open(name: &str, index: usize) -> io::Result<UioMap> {
        let device = find_uio(name)?;
        let size = read_hex(&device.sys.join(format!("maps/map{index}/size")))?;
        let file: File = OpenOptions::new().read(true).write(true).open(&device.dev)?;
        // UIO selects map n with an mmap offset of n pages
        let page = 4096u64;
        let map = MmapOptions::new()
            .offset(index as u64 * page)
            .len(size as usize)
            .map_raw(&file)?;
        Ok(UioMap { map, words: size as usize / 4 })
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
        memory_before_device();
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

/// The scope's capture ring: contiguous memory from the kernel's contiguous area, through its dma-buf heap
/// (/dev/dma_heap, the device tree's `linux,cma`), mapped here and written by the FPGA's DMA at its physical
/// address. Memory the kernel has pages for (a UIO map of reserved memory has none), so a socket can send it by
/// reference.
pub struct Ring {
    map: MmapRaw,
    physical: u64,
    _buffer: File, // the dma-buf: the memory is the process's while it is open
}

/// DMA_HEAP_IOCTL_ALLOC's argument (linux/dma-heap.h)
#[repr(C)]
struct DmaHeapAllocation {
    len: u64,
    fd: u32,
    fd_flags: u32,
    heap_flags: u64,
}

const DMA_HEAP_IOCTL_ALLOC: u32 = 0xc018_4800; // _IOWR('H', 0, struct dma_heap_allocation_data)
const PAGE: usize = 4096;

impl Ring {
    pub fn allocate(bytes: usize) -> io::Result<Ring> {
        use std::os::fd::{AsRawFd, FromRawFd};
        use std::os::unix::fs::FileExt;
        // the contiguous area's heap: the one that is not the page allocator's ("system")
        let heap = fs::read_dir("/dev/dma_heap")?
            .filter_map(|e| e.ok().map(|e| e.path()))
            .find(|p| p.file_name().is_some_and(|n| n != "system"))
            .ok_or_else(|| io::Error::new(io::ErrorKind::NotFound, "no contiguous memory heap in /dev/dma_heap"))?;
        let heap_file = File::open(&heap)?;
        let mut allocation = DmaHeapAllocation {
            len: bytes as u64,
            fd: 0,
            fd_flags: (libc::O_RDWR | libc::O_CLOEXEC) as u32,
            heap_flags: 0,
        };
        // SAFETY: the ioctl fills the structure it is given
        if unsafe { libc::ioctl(heap_file.as_raw_fd(), DMA_HEAP_IOCTL_ALLOC as _, &mut allocation) } < 0 {
            let e = io::Error::last_os_error();
            return Err(io::Error::new(e.kind(), format!("{} bytes from {}: {e}", bytes, heap.display())));
        }
        // SAFETY: the descriptor the kernel has just made, owned from here on
        let buffer = unsafe { File::from_raw_fd(allocation.fd as i32) };
        let map = MmapOptions::new().len(bytes).map_raw(&buffer)?;
        // Where it is: the page frame numbers from /proc/self/pagemap (bit 63 present, bits 0..54 the frame) of
        // pages touched here, which must lie in one run. The first and the last page and one in every 4 MB
        // between: the heap gives one contiguous allocation, and touching and looking up every page of 512 MB
        // was seconds of psud's start. The other pages are mapped at their first access.
        let pagemap = File::open("/proc/self/pagemap")?;
        let pages = bytes.div_ceil(PAGE);
        let mut first = 0u64;
        for page in (0..pages).step_by(1024).chain(std::iter::once(pages - 1)) {
            // SAFETY: inside the mapping
            let address = unsafe { map.as_mut_ptr().add(page * PAGE) };
            unsafe { std::ptr::write_volatile(address, 0) };
            let mut entry = [0u8; 8];
            pagemap.read_exact_at(&mut entry, (address as usize / PAGE) as u64 * 8)?;
            let entry = u64::from_le_bytes(entry);
            let frame = entry & ((1 << 55) - 1);
            if entry >> 63 == 0 || frame == 0 {
                return Err(io::Error::other("the ring's page frames cannot be read (/proc/self/pagemap)"));
            }
            if page == 0 {
                first = frame;
            } else if frame != first + page as u64 {
                return Err(io::Error::other("the ring's memory is not contiguous"));
            }
        }
        Ok(Ring { map, physical: first * PAGE as u64, _buffer: buffer })
    }

    /// the ring's physical address, for the FPGA's DMA
    pub fn physical(&self) -> u64 {
        self.physical
    }

    pub fn len_bytes(&self) -> usize {
        self.map.len()
    }

    pub fn as_ptr(&self) -> *const u8 {
        self.map.as_ptr()
    }

    pub fn as_mut_ptr(&self) -> *mut u8 {
        self.map.as_mut_ptr()
    }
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
