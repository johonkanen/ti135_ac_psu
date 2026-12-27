//! Kept registers: settings of the FPGA's blocks that have no field in the pages' settings (config.rs) and were
//! set by hand over SSH, lost at every restart. Each has a name here; a value set through /tunables (the system
//! page's table) is written to its register, kept on the data partition (.tunables.json beside the settings)
//! and written again at psud's start, after the settings. By name, not by register number: the register map
//! moves between FPGA builds, and psud comes with its FPGA image in the same bundle. A kept name this psud does
//! not know (an older or newer build's) stays in the file and is skipped, with a line in the log.
//!
//! A name without a kept value leaves its register at the FPGA's own default.

use std::collections::BTreeMap;
use std::fs;
use std::path::PathBuf;
use std::sync::Mutex;

use serde_json::{Value, json};

use crate::fpga::Fpga;

pub struct Tunable {
    pub name: &'static str,
    pub register: u32,
    pub min: i64,
    pub max: i64,
    /// a signed value in the register's low 16 bits
    pub signed16: bool,
    pub help: &'static str,
}

/// fpga/psu: dhb_test.vhd (780 + 9), output_bridge_test.vhd (1140 + 15, 16), link_sync.vhd (1420, 1421),
/// supply_sequencer.vhd (1340 + 8)
pub const TUNABLES: [Tunable; 6] = [
    Tunable { name: "dhb_start", register: 789, min: 0, max: 8191, signed16: false,
              help: "the DHB's start in the 40 kHz period: 4096 (aligned) + an offset of 0..3124 clocks; \
                     under 4096: a start at once" },
    Tunable { name: "output_sync_offset_rising", register: 1155, min: -32768, max: 32767, signed16: true,
              help: "taken off the sync voltage reading after leg 1's rising edge, board ADC counts" },
    Tunable { name: "output_sync_offset_falling", register: 1156, min: -32768, max: 32767, signed16: true,
              help: "the same after its falling edge" },
    Tunable { name: "output_relay_ms", register: 1348, min: 0, max: 1000, signed16: false,
              help: "the output relay's time to close before the output starts, ms (50); 0: left open, the terminals \
                     without the output" },
    Tunable { name: "link_sync_control", register: 1420, min: 0, max: 0xff_ffff, signed16: false,
              help: "the DC links read synchronously to the DHB: bit 0 on, bits 15:8 the primary's every n-th \
                     period, bits 23:16 the secondary's (66049: on, every second and every period)" },
    Tunable { name: "link_sync_delay", register: 1421, min: 0, max: 4095, signed16: false,
              help: "its delay from the DHB gate's rise to the request, clocks of 125 MHz" },
];

pub struct Tunables {
    file: PathBuf,
    kept: Mutex<BTreeMap<String, i64>>,
}

fn find(name: &str) -> Option<&'static Tunable> {
    TUNABLES.iter().find(|t| t.name == name)
}

fn to_register(t: &Tunable, value: i64) -> u32 {
    let v = value.clamp(t.min, t.max);
    if t.signed16 { v as i16 as u16 as u32 } else { v as u32 }
}

fn from_register(t: &Tunable, word: u32) -> i64 {
    if t.signed16 { word as u16 as i16 as i64 } else { word as i64 }
}

impl Tunables {
    pub fn load(file: PathBuf) -> Tunables {
        let kept = fs::read_to_string(&file)
            .ok()
            .and_then(|text| serde_json::from_str::<BTreeMap<String, i64>>(&text).ok())
            .unwrap_or_default();
        Tunables { file, kept: Mutex::new(kept) }
    }

    /// the kept values into their registers (psud's start)
    pub fn apply(&self, fpga: &Fpga) {
        let kept = self.kept.lock().unwrap();
        let mut written = Vec::new();
        for (name, value) in kept.iter() {
            match find(name) {
                Some(t) => {
                    fpga.write(t.register, to_register(t, *value));
                    written.push(format!("{name} = {value}"));
                }
                None => eprintln!("psud: kept register {name} = {value}: not a name of this build, left alone"),
            }
        }
        if !written.is_empty() {
            eprintln!("psud: kept registers: {}", written.join(", "));
        }
    }

    /// every name with its kept value (null: none, the FPGA's default) and what its register reads now
    pub fn table(&self, fpga: &Fpga) -> Value {
        let kept = self.kept.lock().unwrap();
        let known: Vec<Value> = TUNABLES.iter().map(|t| json!({
            "name": t.name, "register": t.register, "min": t.min, "max": t.max, "help": t.help,
            "kept": kept.get(t.name), "value": from_register(t, fpga.read(t.register)),
        })).collect();
        let unknown: Vec<Value> = kept.iter().filter(|(name, _)| find(name).is_none())
            .map(|(name, value)| json!({"name": name, "kept": value})).collect();
        json!({"tunables": known, "unknown": unknown})
    }

    /// {"name": value, ...}: each written and kept; null forgets a name (its register stays as it is until the
    /// next start). Nothing is changed when any name is unknown or any value out of its range.
    pub fn set(&self, fpga: &Fpga, values: &Value) -> Result<usize, String> {
        let Some(values) = values.as_object() else { return Err("not an object of name: value".into()) };
        let mut kept = self.kept.lock().unwrap();
        for (name, value) in values {
            if value.is_null() {
                continue;
            }
            let Some(t) = find(name) else { return Err(format!("{name}: no kept register of that name")) };
            let Some(v) = value.as_i64() else { return Err(format!("{name}: not a whole number")) };
            if v < t.min || v > t.max {
                return Err(format!("{name}: {v} is outside {}..{}", t.min, t.max));
            }
        }
        for (name, value) in values {
            match value.as_i64() {
                Some(v) => {
                    let t = find(name).unwrap();
                    fpga.write(t.register, to_register(t, v));
                    kept.insert(name.clone(), v);
                }
                None => {
                    kept.remove(name);
                }
            }
        }
        let text = serde_json::to_string(&*kept).map_err(|e| e.to_string())?;
        let new = self.file.with_extension("json.new");
        fs::write(&new, text).and_then(|_| fs::rename(&new, &self.file))
            .map_err(|e| format!("{}: {e}", self.file.display()))?;
        Ok(values.len())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::bus::{RegisterBus, SimBus};
    use std::sync::Arc;

    #[test]
    fn a_value_is_written_kept_and_written_again_at_the_next_start() {
        let dir = std::env::temp_dir().join(format!("psud_tunables_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let file = dir.join(".tunables.json");
        let bus = Arc::new(SimBus::default());
        let fpga = Fpga::new(bus.clone());
        let tunables = Tunables::load(file.clone());
        assert_eq!(tunables.set(&fpga, &json!({"output_sync_offset_rising": -68, "link_sync_delay": 416})), Ok(2));
        assert_eq!(bus.read(1155), 0xffbc);
        assert_eq!(bus.read(1421), 416);
        assert!(tunables.set(&fpga, &json!({"link_sync_delay": 5000})).is_err(), "out of range");
        assert!(tunables.set(&fpga, &json!({"no_such": 1, "link_sync_delay": 1})).is_err());
        assert_eq!(bus.read(1421), 416, "nothing changed by a refused set");
        // the next start: another FPGA, the file's values, a name of another build left alone
        fs::write(&file, r#"{"link_sync_delay":416,"output_sync_offset_rising":-68,"of_another_build":7}"#).unwrap();
        let bus = Arc::new(SimBus::default());
        let fpga = Fpga::new(bus.clone());
        let tunables = Tunables::load(file);
        tunables.apply(&fpga);
        assert_eq!(bus.read(1155), 0xffbc);
        assert_eq!(bus.read(1421), 416);
        let table = tunables.table(&fpga);
        assert_eq!(table["tunables"][1]["value"], -68);
        assert_eq!(table["unknown"][0]["name"], "of_another_build");
        // forgotten: out of the file, the register as it is
        tunables.set(&fpga, &json!({"link_sync_delay": null})).unwrap();
        assert_eq!(tunables.table(&fpga)["tunables"][4]["kept"], Value::Null);
        let _ = fs::remove_dir_all(&dir);
    }
}
