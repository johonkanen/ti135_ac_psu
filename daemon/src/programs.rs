//! The control programs: the output filter's observer, the output voltage's control and the input boost's run as
//! programs on one processor in the FPGA (output_control_processor), which the FPGA image has built in and psud
//! can replace through the processor's loader registers. A control law then changes with psud, without an FPGA
//! image (which restarts Linux; Titanium has no partial reconfiguration).
//!
//! A program file is what the source's simulation writes (fpga/source/control/sim/control_program_dump_tb.vhd,
//! daemon/programs/control.prog), one item a line: `width`, `program_words`, `data_words`, `nop WORD`,
//! `start NAME ADDRESS`, `program ADDRESS WORD`, `data ADDRESS WORD` (words hexadecimal). At its start psud
//! loads the file uploaded to the card (control.prog in the files directory) or else the one of its root
//! filesystem; an upload (/programs) is loaded and kept. Only with the gate drivers' supplies off. While
//! loading the processor starts no step; if what it took differs from what was sent it is left so (the supply
//! then does not run) and the load is an error.

use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use serde_json::{Value, json};

use crate::fpga::Fpga;

/// the loader's registers (output_control_processor.vhd, fpga_registers_pkg's program_loader_registers)
const LOADER: u32 = 1220;
const STARTS: [&str; 6] = ["observer", "disabled", "control", "reset", "boost", "boost_reset"];
pub const FILE: &str = "control.prog";
const FILE_MAX: usize = 1 << 20;

#[derive(Debug, PartialEq)]
pub struct Programs {
    width: u32,
    nop: u64,
    starts: [u32; 6],
    program: Vec<u64>,
    data: Vec<u64>,
}

impl Programs {
    pub fn parse(text: &str) -> Result<Programs, String> {
        if text.len() > FILE_MAX {
            return Err("longer than a program file".into());
        }
        let (mut width, mut program_words, mut data_words, mut nop) = (None, None, None, None);
        let mut starts = [None; 6];
        let (mut program, mut data) = (Vec::new(), Vec::new());
        for (number, line) in text.lines().enumerate() {
            let wrong = || format!("line {}: {line:?}", number + 1);
            let words: Vec<&str> = line.split('#').next().unwrap_or("").split_whitespace().collect();
            let decimal = |w: &str| w.parse::<u32>().map_err(|_| wrong());
            let hex = |w: &str| u64::from_str_radix(w, 16).map_err(|_| wrong());
            match words[..] {
                [] => {}
                ["width", w] => width = Some(decimal(w)?),
                ["program_words", n] => program_words = Some(decimal(n)?),
                ["data_words", n] => data_words = Some(decimal(n)?),
                ["nop", w] => nop = Some(hex(w)?),
                ["start", name, address] => {
                    let at = STARTS.iter().position(|s| *s == name).ok_or_else(wrong)?;
                    starts[at] = Some(decimal(address)?);
                }
                ["program", address, word] => program.push((decimal(address)?, hex(word)?)),
                ["data", address, word] => data.push((decimal(address)?, hex(word)?)),
                _ => return Err(wrong()),
            }
        }
        let missing = |what: &str| format!("no {what} line");
        let width = width.ok_or_else(|| missing("width"))?;
        let program_words = program_words.ok_or_else(|| missing("program_words"))?;
        let data_words = data_words.ok_or_else(|| missing("data_words"))?;
        let nop = nop.ok_or_else(|| missing("nop"))?;
        if !(33..=64).contains(&width) || !program_words.is_power_of_two() || !data_words.is_power_of_two()
            || program_words > 1 << 16 || data_words > 1 << 16
        {
            return Err("not a processor's sizes".into());
        }
        let fits = |word: u64| width == 64 || word >> width == 0;
        let fill = |words: u32, value: u64, items: &[(u32, u64)], what: &str| {
            let mut image = vec![value; words as usize];
            for &(address, word) in items {
                if address >= words || !fits(word) {
                    return Err(format!("{what} {address}: outside the {words} words or the {width} bits"));
                }
                image[address as usize] = word;
            }
            Ok(image)
        };
        let mut start_addresses = [0u32; 6];
        for (n, start) in starts.iter().enumerate() {
            start_addresses[n] = start.filter(|a| *a < program_words).ok_or_else(|| missing(&format!("start {}", STARTS[n])))?;
        }
        if program.is_empty() || !fits(nop) {
            return Err("no program".into());
        }
        Ok(Programs {
            width,
            nop,
            starts: start_addresses,
            program: fill(program_words, nop, &program, "program")?,
            data: fill(data_words, 0, &data, "data")?,
        })
    }

    /// the words that are a program's (not nop), for the state
    fn words(&self) -> usize {
        self.program.iter().filter(|w| **w != self.nop).count()
    }

    /// Into the FPGA's processor through its loader. The caller has the gate drivers' supplies off and writes
    /// the settings' coefficients afterwards (the data starts from the file's).
    pub fn load(&self, fpga: &Fpga) -> Result<(), String> {
        let information = fpga.read(LOADER + 15);
        if information == 0 {
            return Err("this FPGA image has no program loader".into());
        }
        let (width, data_bits, program_bits) = (information & 0xff, (information >> 8) & 0xff, information >> 16);
        if width != self.width || 1 << data_bits != self.data.len() || 1 << program_bits != self.program.len() {
            return Err(format!(
                "the programs are for a processor of {} bit instructions, {} program and {} data words; the FPGA's has \
                 {width}, {} and {}",
                self.width, self.program.len(), self.data.len(), 1u32 << program_bits, 1u32 << data_bits
            ));
        }
        // no step starts from here on; the one running ends
        fpga.write(LOADER, 1);
        let until = Instant::now() + Duration::from_millis(200);
        while fpga.read(LOADER) & 2 == 0 {
            if Instant::now() > until {
                fpga.write(LOADER, 0);
                return Err("the processor did not come to rest".into());
            }
        }
        let mut sum = 0u32;
        fpga.write(LOADER + 1, 0);
        for &word in &self.program {
            let (high, low) = ((word >> 32) as u32, word as u32);
            fpga.write(LOADER + 2, high);
            fpga.write(LOADER + 3, low);
            sum = sum.wrapping_add(low).wrapping_add(high);
        }
        // the data through the processor's write queue (32 deep): a read between the words gives it its time
        for (address, &word) in self.data.iter().enumerate() {
            fpga.write(LOADER + 12, address as u32);
            fpga.write(LOADER + 13, (word >> 32) as u32);
            fpga.write(LOADER + 14, word as u32);
            fpga.read(LOADER);
        }
        for (n, &start) in self.starts.iter().enumerate() {
            fpga.write(LOADER + 6 + n as u32, start);
        }
        let (taken_sum, taken) = (fpga.read(LOADER + 4), fpga.read(LOADER + 5));
        let starts_taken = (0..6).all(|n| fpga.read(LOADER + 6 + n as u32) == self.starts[n]);
        if taken as usize != self.program.len() || taken_sum != sum || !starts_taken {
            // left loading: no step runs a program that is not what was sent
            return Err(format!(
                "the FPGA took {taken} words with the sum {taken_sum:08x}, sent were {} with {sum:08x}{}: the control \
                 is held",
                self.program.len(),
                if starts_taken { "" } else { ", and the programs' starts differ" }
            ));
        }
        fpga.write(LOADER, 0);
        Ok(())
    }
}

/// What the card's processor runs, for the pages.
pub struct Loaded {
    state: Mutex<Value>,
    /// the uploaded file, kept over updates
    uploaded: PathBuf,
    /// the root filesystem's: the programs of the source psud was built with
    built: PathBuf,
}

impl Loaded {
    pub fn new(files_dir: &Path, web_dir: &Path) -> Loaded {
        Loaded {
            state: Mutex::new(json!({"source": "the FPGA image's own", "message": ""})),
            uploaded: files_dir.join(format!(".{FILE}")),
            built: web_dir.parent().unwrap_or(web_dir).join(FILE),
        }
    }

    pub fn state(&self) -> Value {
        self.state.lock().unwrap().clone()
    }

    fn loaded(&self, source: &str, programs: &Programs) {
        *self.state.lock().unwrap() = json!({
            "source": source, "words": programs.words(), "starts": programs.starts, "message": "",
        });
    }

    fn failed(&self, message: &str) {
        self.state.lock().unwrap()["message"] = json!(message);
    }

    /// psud's start: the uploaded file, else the root filesystem's; with neither (or on a PC) the FPGA image's
    /// own stay. `load` is the scope's (it has the FPGA and the settings).
    pub fn start(&self, load: &dyn Fn(&Programs) -> Result<(), String>) {
        for (file, source) in [(&self.uploaded, "uploaded to the card"), (&self.built, "the card's Linux")] {
            let Ok(text) = std::fs::read_to_string(file) else { continue };
            match Programs::parse(&text).and_then(|p| load(&p).map(|_| p)) {
                Ok(p) => {
                    eprintln!("psud: control programs: {} words from {} ({source})", p.words(), file.display());
                    self.loaded(source, &p);
                    return;
                }
                Err(e) => {
                    eprintln!("psud: control programs: {}: {e}", file.display());
                    self.failed(&format!("{}: {e}", file.display()));
                    if e.contains("held") || e.contains("no program loader") {
                        return;
                    }
                }
            }
        }
    }

    /// an upload: loaded, then kept
    pub fn upload(&self, text: &str, load: &dyn Fn(&Programs) -> Result<(), String>) -> Result<(), String> {
        let programs = Programs::parse(text)?;
        load(&programs)?;
        self.loaded("uploaded to the card", &programs);
        let temp = self.uploaded.with_extension("new");
        std::fs::write(&temp, text).and_then(|_| std::fs::rename(&temp, &self.uploaded))
            .map_err(|e| format!("loaded, but not kept: {}: {e}", self.uploaded.display()))
    }

    /// the uploaded file forgotten: the root filesystem's programs again
    pub fn remove(&self, load: &dyn Fn(&Programs) -> Result<(), String>) -> Result<(), String> {
        let text = std::fs::read_to_string(&self.built).map_err(|e| format!("{}: {e}", self.built.display()))?;
        let programs = Programs::parse(&text)?;
        load(&programs)?;
        self.loaded("the card's Linux", &programs);
        match std::fs::remove_file(&self.uploaded) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(format!("{}: {e}", self.uploaded.display())),
            _ => Ok(()),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::bus::{RegisterBus, SimBus};
    use std::sync::Arc;

    const BUILT: &str = include_str!("../programs/control.prog");

    #[test]
    fn the_sources_program_file_parses() {
        let p = Programs::parse(BUILT).unwrap();
        assert_eq!((p.width, p.program.len(), p.data.len()), (36, 1024, 256));
        assert_eq!(p.starts, [768, 128, 192, 448, 512, 640]);
        assert!(p.words() > 100);
        assert_eq!(p.program[1023], p.nop);
        assert_ne!(p.program[p.starts[0] as usize], p.nop); // the observer's first instruction
    }

    #[test]
    fn what_is_not_a_program_file_is_refused() {
        assert!(Programs::parse("").is_err());
        assert!(Programs::parse("hello\n").is_err());
        let without = |line: &str| BUILT.lines().filter(|l| !l.starts_with(line)).collect::<Vec<_>>().join("\n");
        assert!(Programs::parse(&without("start reset")).is_err());
        assert!(Programs::parse(&without("nop")).is_err());
        assert!(Programs::parse(&format!("{BUILT}program 1024 0\n")).is_err());
        assert!(Programs::parse(&format!("{BUILT}program 5 1000000000\n")).is_err()); // 37 bits
        assert!(Programs::parse(&format!("{BUILT}data 256 0\n")).is_err());
    }

    /// the loader as the FPGA's, in the plain register file: its information, the count and the sum
    struct Loader {
        bus: SimBus,
        corrupt: bool,
    }

    impl RegisterBus for Loader {
        fn read(&self, register: u32) -> u32 {
            match register - LOADER {
                0 => self.bus.read(register) | 2,
                15 => 10 << 16 | 8 << 8 | 36,
                _ => self.bus.read(register),
            }
        }

        fn write(&self, register: u32, value: u32) {
            self.bus.write(register, value);
            match register - LOADER {
                0 if value & 1 == 1 => {
                    self.bus.write(LOADER + 4, 0);
                    self.bus.write(LOADER + 5, 0);
                }
                3 => {
                    let sum = self.bus.read(LOADER + 4).wrapping_add(value).wrapping_add(self.bus.read(LOADER + 2));
                    self.bus.write(LOADER + 4, sum + self.corrupt as u32);
                    self.bus.write(LOADER + 5, self.bus.read(LOADER + 5) + 1);
                }
                _ => {}
            }
        }
    }

    #[test]
    fn a_load_is_checked_against_what_the_fpga_took() {
        let p = Programs::parse(BUILT).unwrap();
        let bus = Arc::new(Loader { bus: SimBus::default(), corrupt: false });
        let fpga = Fpga::new(bus.clone());
        assert_eq!(p.load(&fpga), Ok(()));
        assert_eq!(bus.read(LOADER) & 1, 0, "loading over");
        assert_eq!(bus.read(LOADER + 5), 1024);
        assert_eq!(bus.read(LOADER + 8), 192);
        // a word lost on the way: an error, and the processor left held
        let bus = Arc::new(Loader { bus: SimBus::default(), corrupt: true });
        let fpga = Fpga::new(bus.clone());
        assert!(p.load(&fpga).unwrap_err().contains("held"));
        assert_eq!(bus.read(LOADER) & 1, 1);
        // an image without the loader (the plain register file reads 0)
        let plain: Arc<dyn RegisterBus> = Arc::new(SimBus::default());
        assert!(Programs::parse(BUILT).unwrap().load(&Fpga::new(plain)).unwrap_err().contains("no program loader"));
    }
}
