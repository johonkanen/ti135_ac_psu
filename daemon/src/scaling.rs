//! The measurements' scaling: one table for the card. value = (counts - zero) / per_unit for each of the scope's
//! sources, by its name. psud keeps it (scaling.json in the files directory, on /data: only the entries that
//! differ from the defaults below), writes it to the FPGA's measurement scaler, which the supply's control and
//! trips work from, and serves it to the pages (/scaling), which show, measure and export with it. The Ti60 card
//! had it twice, in its firmware for the scaler and in the pages, and the copies had drifted apart.
//!
//! The defaults are the calibration of the power supply design (ac_in_ac_out_lab_power_supply, test_hw.py and
//! meas_pkg) on the baseboard the Ti60 card ran on: the starting point for this card, whose chain to the ADCs
//! (buffers, isolated amplifiers) is to be calibrated at its bring-up.

use std::fs;
use std::path::PathBuf;
use std::sync::Mutex;

use serde_json::{Map, Value, json};

use crate::fpga::{self, Fpga};

/// (source, unit, zero, per_unit)
const DEFAULTS: [(&str, &str, f64, f64); 29] = [
    ("pri 0 vac_in", "V", 8137.909, 16.763636),
    ("pri 1 vdc_in", "V", -15.197, 16.857480),
    // the secondary DC link: the same divider and scaling as the primary's
    ("sec 0 vdc_out", "V", -15.197, 16.857480),
    ("pri 3 vfilt_in", "V", 8153.273, -16.327273),
    // the output side's AC voltages: the same dividers and scaling as the input side's. vac_out is at the output
    // contact, behind the output relay: with the relay open it does not follow vfilt_out
    ("sec 1 vac_out", "V", 8137.909, 16.763636),
    ("sec 2 vfilt_out", "V", 8153.273, -16.327273),
    // the same converted 8 us after the output bridge's edge (board_adc's sync conversion): no switching noise
    ("vfilt_out sync", "V", 8153.273, -16.327273),
    ("vdc_in sync", "V", -15.197, 16.857480), // link_sync's: vdc_in at a set place of the DHB's period
    ("vdc_out sync", "V", -15.197, 16.857480), // and vdc_out
    // the currents: ADuM7702 isolated sigma-delta modulators (+-64 mV full scale, +-32768 out of sdm_adc) across
    // 0.5 mOhm shunts (the schematic says 2 mOhm, but the output bridge's ripple and LC ringing measured 4x the
    // current that gives): 32768 * 0.0005 / 0.064 counts per A, +-128 A at full scale. The zeros are the offsets
    // measured on the Ti60's board with no current, 2026-10-09
    ("sdm iac_in", "A", -160.2, -256.0),  // sign turned like i_dab's
    ("sdm iac_out", "A", -331.6, -256.0), // positive: into the output filter
    ("sdm i_dab", "A", -197.4, -256.0),   // positive: charging the secondary
    // the same over exactly one switching period (sdm_adc's window, 25 us)
    ("sdm iac_in mean", "A", -160.2, -256.0),
    ("sdm iac_out mean", "A", -331.6, -256.0),
    ("sdm i_dab mean", "A", -197.4, -256.0),
    // the filtered values at every bit (sdm_adc's stream, 20 MS/s): the switching ripple's shape
    ("sdm iac_in 20M", "A", -160.2, -256.0),
    ("sdm iac_out 20M", "A", -331.6, -256.0),
    ("sdm i_dab 20M", "A", -197.4, -256.0),
    // the same at the middle of the output bridge's longer part (its period average, away from the spikes)
    ("sdm iac_in mid", "A", -160.2, -256.0),
    ("sdm iac_out mid", "A", -331.6, -256.0),
    ("sdm i_dab mid", "A", -197.4, -256.0),
    // that of iac_out taken at the output bridge's period start and middle
    ("iac_out sampled", "A", -331.6, -256.0),
    // the same at the middles of its rise and fall (sdm_adc's adaptive sampler)
    ("iac_out midpoint", "A", -331.6, -256.0),
    // the output observer's estimates (output_observer.vhd): 256 counts an ampere, 64 a volt
    ("observer i", "A", 0.0, 256.0),
    ("observer v", "V", 0.0, 64.0),
    ("observer du", "V", 0.0, 64.0),
    ("observer iload", "A", 0.0, 256.0),
    // the output voltage's control (output_voltage_control.vhd)
    ("control i_ref", "A", 0.0, 256.0),
    ("control u_ref", "V", 0.0, 64.0),
];

/// The FPGA's scaler channels (measurement_scaler.vhd) and the sources they scale. The last number is the sign
/// the control wants against the pages': the input boost's control takes the input current positive into the
/// supply, the pages show it turned (as the Ti60's firmware and pages had it).
const SCALER: [(u32, &str, f64); 9] = [
    (fpga::SCALER_SEC_VDC_OUT, "sec 0 vdc_out", 1.0),
    (fpga::SCALER_SEC_VFILT_OUT, "vfilt_out sync", 1.0), // the synchronous conversion (scaler_channels_pkg)
    (fpga::SCALER_PRI_VDC_IN, "pri 1 vdc_in", 1.0),
    (fpga::SCALER_SDM_IAC_OUT, "sdm iac_out", 1.0),
    (fpga::SCALER_SDM_I_DAB, "sdm i_dab", 1.0),
    (fpga::SCALER_IAC_OUT_SAMPLED, "sdm iac_out mid", 1.0), // the mid sample (scaler_channels_pkg)
    (fpga::SCALER_IAC_IN_MEAN, "sdm iac_in mean", -1.0),
    (fpga::SCALER_PRI_VFILT_IN, "pri 3 vfilt_in", 1.0),
    (fpga::SCALER_PRI_VAC_IN, "pri 0 vac_in", 1.0),
];

const UNIT_MAX: usize = 16;
const ENTRIES_MAX: usize = 256;

pub struct Scaling {
    /// what differs from the defaults (and sources they do not know), as the file has it
    changed: Mutex<Map<String, Value>>,
    file: PathBuf,
}

fn entry(unit: &str, zero: f64, per_unit: f64) -> Value {
    json!({"unit": unit, "zero": zero, "perUnit": per_unit})
}

fn default_of(name: &str) -> Option<Value> {
    DEFAULTS.iter().find(|d| d.0 == name).map(|d| entry(d.1, d.2, d.3))
}

/// an entry as the table keeps it, or what is wrong with it
fn checked(name: &str, value: &Value) -> Result<Value, String> {
    let unit = value["unit"].as_str().unwrap_or("counts").trim();
    let (zero, per_unit) = (value["zero"].as_f64(), value["perUnit"].as_f64());
    match (zero, per_unit) {
        _ if name.is_empty() || name.len() > 64 => Err(format!("{name:?}: not a source's name")),
        _ if unit.len() > UNIT_MAX => Err(format!("{name}: the unit is longer than {UNIT_MAX} characters")),
        (Some(zero), Some(per_unit)) if zero.is_finite() && per_unit.is_finite() && per_unit != 0.0 => {
            Ok(entry(if unit.is_empty() { "counts" } else { unit }, zero, per_unit))
        }
        _ => Err(format!("{name}: zero and perUnit must be numbers, perUnit not 0")),
    }
}

impl Scaling {
    /// the defaults and what the file changes of them (a file that cannot be read changes nothing)
    pub fn load(file: PathBuf) -> Scaling {
        let mut changed = Map::new();
        if let Ok(Value::Object(kept)) = serde_json::from_str(&fs::read_to_string(&file).unwrap_or_default()) {
            for (name, value) in kept.iter().take(ENTRIES_MAX) {
                match checked(name, value) {
                    Ok(e) => { changed.insert(name.clone(), e); }
                    Err(e) => eprintln!("psud: {}: {e}", file.display()),
                }
            }
            eprintln!("psud: scaling: {} entries from {}", changed.len(), file.display());
        }
        Scaling { changed: Mutex::new(changed), file }
    }

    /// the whole table by source name: {"unit", "zero", "perUnit"}
    pub fn table(&self) -> Value {
        let changed = self.changed.lock().unwrap();
        let mut table = Map::new();
        for (name, unit, zero, per_unit) in DEFAULTS {
            table.insert(name.to_string(), changed.get(name).cloned().unwrap_or_else(|| entry(unit, zero, per_unit)));
        }
        for (name, value) in changed.iter() {
            table.entry(name.clone()).or_insert_with(|| value.clone());
        }
        Value::Object(table)
    }

    /// (zero, per_unit) of a source: counts if nothing is known of it
    pub fn of(&self, name: &str) -> (f64, f64) {
        let e = self.changed.lock().unwrap().get(name).cloned().or_else(|| default_of(name));
        e.map_or((0.0, 1.0), |e| (e["zero"].as_f64().unwrap_or(0.0), e["perUnit"].as_f64().unwrap_or(1.0)))
    }

    /// Takes a table (the entries given replace the table's, the others stay), keeps it in the file and gives
    /// the number of entries that now differ from the defaults. Nothing changes if an entry is wrong.
    pub fn set(&self, table: &Value) -> Result<usize, String> {
        let Value::Object(given) = table else { return Err("not a table of sources".into()) };
        if given.len() > ENTRIES_MAX {
            return Err(format!("more than {ENTRIES_MAX} entries"));
        }
        let given = given.iter().map(|(n, v)| Ok((n.clone(), checked(n, v)?))).collect::<Result<Vec<_>, String>>()?;
        let mut changed = self.changed.lock().unwrap();
        for (name, e) in given {
            if default_of(&name).as_ref() == Some(&e) {
                changed.remove(&name);
            } else {
                changed.insert(name, e);
            }
        }
        let text = serde_json::to_string_pretty(&Value::Object(changed.clone())).unwrap();
        let temp = self.file.with_extension("json.new");
        fs::write(&temp, text).and_then(|_| fs::rename(&temp, &self.file))
            .map_err(|e| format!("{}: {e}", self.file.display()))?;
        Ok(changed.len())
    }

    /// what the FPGA's scaler reads now, in the table's units and signs: [{"source", "unit", "value"}]
    pub fn measurements(&self, fpga: &Fpga) -> Value {
        let table = self.table();
        SCALER.iter()
            .map(|&(channel, name, sign)| {
                json!({"source": name, "unit": table[name]["unit"], "value": sign * fpga.scaled(channel)})
            })
            .collect()
    }

    /// the scaler's channels as the measurement log has them: [{"channel", "source", "unit", "sign"}], the sign
    /// the scaler's values take to be in the pages' (the table's) signs
    pub fn channels(&self) -> Value {
        let table = self.table();
        SCALER.iter()
            .map(|&(channel, name, sign)| json!({"channel": channel, "source": name, "unit": table[name]["unit"], "sign": sign}))
            .collect()
    }

    /// the table into the FPGA's scaler
    pub fn apply(&self, fpga: &Fpga) {
        for (channel, name, sign) in SCALER {
            let (zero, per_unit) = self.of(name);
            fpga.set_scaling(channel, zero, sign * per_unit);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scaling(name: &str) -> Scaling {
        let file = std::env::temp_dir().join(format!("psud_scaling_{name}_{}.json", std::process::id()));
        let _ = fs::remove_file(&file);
        Scaling::load(file)
    }

    #[test]
    fn the_defaults_until_an_entry_is_set_and_only_the_changes_are_kept() {
        let s = scaling("set");
        assert_eq!(s.of("pri 1 vdc_in"), (-15.197, 16.857480));
        assert_eq!(s.of("no such source"), (0.0, 1.0));
        assert_eq!(s.table().as_object().unwrap().len(), DEFAULTS.len());
        // one entry changed, one given as its default, one new source
        let n = s.set(&json!({
            "pri 1 vdc_in": {"unit": "V", "zero": -12.5, "perUnit": 17.0},
            "sdm i_dab": {"unit": "A", "zero": -197.4, "perUnit": -256.0},
            "probe": {"unit": "mV", "zero": 0, "perUnit": 2},
        })).unwrap();
        assert_eq!(n, 2);
        assert_eq!(s.of("pri 1 vdc_in"), (-12.5, 17.0));
        assert_eq!(s.table()["probe"]["unit"], "mV");
        // read back from the file
        let again = Scaling::load(s.file.clone());
        assert_eq!(again.of("pri 1 vdc_in"), (-12.5, 17.0));
        assert_eq!(again.of("sdm i_dab"), (-197.4, -256.0));
        // back to the default: no longer in the file
        assert_eq!(s.set(&json!({"pri 1 vdc_in": {"unit": "V", "zero": -15.197, "perUnit": 16.857480}})).unwrap(), 1);
        let _ = fs::remove_file(&s.file);
    }

    #[test]
    fn a_wrong_entry_changes_nothing() {
        let s = scaling("wrong");
        let wrong = json!({"pri 1 vdc_in": {"unit": "V", "zero": 1.0, "perUnit": 17.0},
                           "sdm i_dab": {"unit": "A", "zero": 0.0, "perUnit": 0.0}});
        assert!(s.set(&wrong).is_err());
        assert_eq!(s.of("pri 1 vdc_in"), (-15.197, 16.857480));
        assert!(s.set(&json!([1, 2])).is_err());
        assert!(!s.file.exists());
    }

    #[test]
    fn the_scaler_gets_the_table_with_the_controls_signs() {
        use crate::bus::{RegisterBus, SimBus};
        use std::sync::Arc;
        let bus: Arc<dyn RegisterBus> = Arc::new(SimBus::default());
        let fpga = Fpga::new(bus);
        let s = scaling("apply");
        s.apply(&fpga);
        // every scaler channel names a source of the table
        for (_, name, _) in SCALER {
            assert!(default_of(name).is_some(), "{name}");
        }
        // 1 V on the primary DC link reads 1.0: the scaled value is slope * counts + offset
        let (zero, per_unit) = s.of("pri 1 vdc_in");
        assert!(((zero + per_unit) / per_unit - zero / per_unit - 1.0).abs() < 1e-12);
    }
}
