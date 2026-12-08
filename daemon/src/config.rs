//! The scope's and the supply's settings as the pages make them (the firmware's struct scope_config): defaults,
//! a config message applied field by field with each value limited, and the settings as JSON with the keys the
//! pages read, in the firmware's order (booleans as 0 / 1, as it printed them).

use serde_json::{Map, Value, json};

use crate::fpga::ADCS;

pub const CHANNELS: usize = 8;
pub const SOURCES: usize = 64;
/// the longest capture asked for; a capture is as long as its ring allows (Capture::max_length)
pub const MAX_LENGTH: u32 = 32_000_000;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Mode {
    Auto,   // trigger, forced when none comes in time
    Normal, // wait for the trigger
    Free,   // no trigger
}

impl Mode {
    pub const NAMES: [&'static str; 3] = ["auto", "normal", "free"];

    pub fn name(self) -> &'static str {
        Mode::NAMES[self as usize]
    }

    fn from_name(name: &str) -> Option<Mode> {
        match name {
            "auto" => Some(Mode::Auto),
            "normal" => Some(Mode::Normal),
            "free" => Some(Mode::Free),
            _ => None,
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct ScopeConfig {
    pub divider: u32, // a sample every divider + 1 clocks
    pub length: u32,  // samples per capture
    pub pre_percent: u32,
    pub trigger_channel: u32,
    pub trigger_edge: u32, // 0 rising, 1 falling, 2 either
    pub trigger_level: i32,
    pub mode: Mode,
    pub sources: [u8; CHANNELS],
    pub generator_hz: f64,
    pub adc_masks: [u8; ADCS],
    pub adc_settle_ns: [u32; ADCS],
    pub sdm_log2: u32,
    pub sdm_phase: u32,
    pub gate_power: u32,
    pub dhb_kp: f64,
    pub dhb_ki: f64,
    pub dhb_limit_high: f64,
    pub dhb_limit_low: f64,
    pub dhb_control: bool,
    pub dhb_overcurrent: f64,
    pub dhb_overvoltage: f64,
    /// the precharge's margin, V: the secondary DC link charged when within this of the primary's
    pub dhb_margin: f64,
    pub dhb_overvoltage_readings: u32,
    pub dhb_filter: u32,
    pub observer: bool,
    pub observer_l: f64,
    pub observer_c: f64,
    pub observer_r: f64,
    pub observer_current_hz: f64,
    pub observer_voltage_hz: f64,
    pub control: bool,
    pub control_current_hz: f64,
    pub control_voltage_hz: f64,
    pub control_b: f64,
    pub control_voltage_zero: f64,
    pub control_du_hz: f64,
    pub control_prefilter_hz: f64,
    pub control_feedforward: f64,
    pub control_i_max: f64,
    pub control_vl_max: f64,
    pub control_u_max: f64,
    pub boost_v_ref: f64,
    pub boost_d_max: f64,
    pub boost_limit: f64,
}

impl Default for ScopeConfig {
    /// the firmware's defaults (scope.c), with its reasons there
    fn default() -> ScopeConfig {
        ScopeConfig {
            divider: 124, // 1 MS/s
            length: 4096,
            pre_percent: 50,
            trigger_channel: 0,
            trigger_edge: 0,
            trigger_level: 0,
            mode: Mode::Auto,
            sources: [0, 1, 2, 3, 4, 5, 6, 7],
            generator_hz: 10000.0,
            adc_masks: [0x07, 0x0b],
            adc_settle_ns: [3000, 3000],
            sdm_log2: 6,
            sdm_phase: 1,
            gate_power: 0,
            dhb_kp: 40.0 / 333.25,
            dhb_ki: 0.4 / 333.25,
            dhb_limit_high: 1.0,
            dhb_limit_low: -1.0,
            dhb_control: false,
            dhb_overcurrent: 15.0,
            dhb_overvoltage: 120.0,
            dhb_margin: 15.0,
            dhb_overvoltage_readings: 8,
            dhb_filter: 6,
            observer: true,
            // the output filter fitted to the bench's open loop 0 -> 30 V step (2026-12-07); the voltage loop
            // at 200 Hz, the best of 100 / 200 / 400 Hz in the +-10 V closed loop on the bench
            observer_l: 0.873e-3,
            observer_c: 18.75e-6,
            observer_r: 0.83,
            observer_current_hz: 1000.0,
            observer_voltage_hz: 200.0,
            control: true,
            // the +-10 V closed loop on the bench (2026-12-07, the observer at 200 Hz): 2000 / 1500 Hz with the
            // zero at 0.3 against 3000 / 1000 Hz at 0.1: to 9 V in 425 against 500 us, the reference's chatter
            // 0.12 against 0.19 V; a 2000 Hz voltage loop or a 1500 Hz prefilter overshoot more
            control_current_hz: 2000.0,
            control_voltage_hz: 1500.0,
            control_b: 1.0,
            control_voltage_zero: 0.3,
            control_du_hz: 20.0,
            control_prefilter_hz: 1000.0,
            control_feedforward: 1.0,
            control_i_max: 5.0,
            control_vl_max: 60.0,
            control_u_max: 0.95 * 94.0,
            boost_v_ref: 100.0,
            boost_d_max: 0.2,
            boost_limit: 115.0,
        }
    }
}

fn number(fields: &Map<String, Value>, key: &str) -> Option<f64> {
    fields.get(key).and_then(Value::as_f64)
}

fn numbers<const N: usize>(fields: &Map<String, Value>, key: &str, out: &mut [f64; N]) -> usize {
    let Some(Value::Array(items)) = fields.get(key) else { return 0 };
    let mut n = 0;
    for item in items.iter().take(N) {
        let Some(v) = item.as_f64() else { break };
        out[n] = v;
        n += 1;
    }
    n
}

fn clamp_u32(v: f64, low: u32, high: u32) -> u32 {
    v.clamp(low as f64, high as f64) as u32
}

impl ScopeConfig {
    /// A config message's fields, each limited as the firmware limits it. The fields are those of the message's
    /// "config" object (or of the message itself, a script's shorthand). The gate driver supplies and the DHB's
    /// control only when `with_gate_power` (a page's message; not the settings kept over a restart).
    pub fn apply(&mut self, message: &Value, with_gate_power: bool) {
        let Some(fields) = message.get("config").and_then(Value::as_object).or_else(|| message.as_object()) else {
            return;
        };
        if let Some(v) = number(fields, "divider") {
            self.divider = clamp_u32(v, 0, 1_000_000);
        }
        if let Some(v) = number(fields, "length") {
            self.length = clamp_u32(v, 16, MAX_LENGTH);
        }
        if let Some(v) = number(fields, "pre_percent") {
            self.pre_percent = clamp_u32(v, 0, 100);
        }
        if let Some(v) = number(fields, "trigger_channel") {
            self.trigger_channel = clamp_u32(v, 0, CHANNELS as u32 - 1);
        }
        if let Some(v) = number(fields, "trigger_edge") {
            self.trigger_edge = clamp_u32(v, 0, 2);
        }
        if let Some(v) = number(fields, "trigger_level") {
            self.trigger_level = v.clamp(-32768.0, 32767.0) as i32;
        }
        if let Some(v) = number(fields, "generator_hz") {
            self.generator_hz = v.max(0.0);
        }
        if let Some(mode) = fields.get("mode").and_then(Value::as_str).and_then(Mode::from_name) {
            self.mode = mode;
        }
        let mut sources = [0.0; CHANNELS];
        for c in 0..numbers(fields, "sources", &mut sources) {
            self.sources[c] = sources[c].clamp(0.0, SOURCES as f64 - 1.0) as u8;
        }
        let mut masks = [0.0; ADCS];
        for a in 0..numbers(fields, "adc_masks", &mut masks) {
            self.adc_masks[a] = masks[a].clamp(1.0, 255.0) as u8; // at least one position
        }
        let mut settle = [0.0; ADCS];
        for a in 0..numbers(fields, "adc_settle_ns", &mut settle) {
            self.adc_settle_ns[a] = clamp_u32(settle[a], 0, 100_000);
        }
        if let Some(v) = number(fields, "sdm_log2") {
            self.sdm_log2 = clamp_u32(v, 5, 8);
        }
        if let Some(v) = number(fields, "sdm_phase") {
            self.sdm_phase = clamp_u32(v, 0, 255);
        }
        let reals: [(&str, &mut f64, f64, f64); 25] = [
            ("dhb_kp", &mut self.dhb_kp, f64::MIN, f64::MAX),
            ("dhb_ki", &mut self.dhb_ki, f64::MIN, f64::MAX),
            ("dhb_limit_high", &mut self.dhb_limit_high, -2.0, 2.0),
            ("dhb_limit_low", &mut self.dhb_limit_low, -2.0, 2.0),
            ("dhb_overcurrent", &mut self.dhb_overcurrent, 0.0, 30.0),
            ("dhb_overvoltage", &mut self.dhb_overvoltage, 0.0, 450.0),
            ("dhb_margin", &mut self.dhb_margin, 0.0, 50.0),
            ("boost_v_ref", &mut self.boost_v_ref, 0.0, 400.0),
            ("boost_d_max", &mut self.boost_d_max, 0.0, 0.4),
            ("boost_limit", &mut self.boost_limit, 0.0, 450.0),
            ("observer_l", &mut self.observer_l, 1.0e-5, 0.1),
            ("observer_c", &mut self.observer_c, 1.0e-7, 1.0e-2),
            ("observer_r", &mut self.observer_r, 0.0, 100.0),
            ("observer_current_hz", &mut self.observer_current_hz, 10.0, 8000.0),
            ("observer_voltage_hz", &mut self.observer_voltage_hz, 1.0, 4000.0),
            ("control_current_hz", &mut self.control_current_hz, 10.0, 6000.0),
            ("control_voltage_hz", &mut self.control_voltage_hz, 1.0, 3000.0),
            ("control_b", &mut self.control_b, 0.0, 1.0),
            ("control_voltage_zero", &mut self.control_voltage_zero, 0.0, 1.0),
            ("control_prefilter_hz", &mut self.control_prefilter_hz, 0.0, 10000.0),
            ("control_feedforward", &mut self.control_feedforward, 0.0, 2.0),
            ("control_du_hz", &mut self.control_du_hz, 0.1, 1000.0),
            ("control_i_max", &mut self.control_i_max, 0.0, 14.0),
            ("control_vl_max", &mut self.control_vl_max, 0.0, 450.0),
            ("control_u_max", &mut self.control_u_max, 0.0, 450.0),
        ];
        for (key, field, low, high) in reals {
            if let Some(v) = number(fields, key) {
                *field = v.clamp(low, high);
            }
        }
        if let Some(v) = number(fields, "dhb_overvoltage_readings") {
            self.dhb_overvoltage_readings = clamp_u32(v, 1, 255);
        }
        if let Some(v) = number(fields, "dhb_filter") {
            self.dhb_filter = clamp_u32(v, 0, 12);
        }
        if let Some(v) = number(fields, "observer") {
            self.observer = v != 0.0;
        }
        if let Some(v) = number(fields, "control") {
            self.control = v != 0.0;
        }
        if with_gate_power {
            if let Some(v) = number(fields, "dhb_control") {
                self.dhb_control = v != 0.0;
            }
            if let Some(v) = number(fields, "gate_power") {
                self.gate_power = (v.max(0.0) as u32) & 0x3f;
            }
        }
    }

    /// the settings as the pages read them (hello, config messages, the kept settings)
    pub fn to_json(&self) -> Value {
        json!({
            "divider": self.divider,
            "length": self.length,
            "pre_percent": self.pre_percent,
            "trigger_channel": self.trigger_channel,
            "trigger_edge": self.trigger_edge,
            "trigger_level": self.trigger_level,
            "mode": self.mode.name(),
            "generator_hz": self.generator_hz,
            "sources": self.sources,
            "adc_masks": self.adc_masks,
            "adc_settle_ns": self.adc_settle_ns,
            "sdm_log2": self.sdm_log2,
            "sdm_phase": self.sdm_phase,
            "gate_power": self.gate_power,
            "dhb_kp": self.dhb_kp,
            "dhb_ki": self.dhb_ki,
            "dhb_limit_high": self.dhb_limit_high,
            "dhb_limit_low": self.dhb_limit_low,
            "dhb_control": self.dhb_control as u32,
            "dhb_overcurrent": self.dhb_overcurrent,
            "dhb_overvoltage": self.dhb_overvoltage,
            "dhb_margin": self.dhb_margin,
            "dhb_overvoltage_readings": self.dhb_overvoltage_readings,
            "dhb_filter": self.dhb_filter,
            "observer": self.observer as u32,
            "observer_l": self.observer_l,
            "observer_c": self.observer_c,
            "observer_r": self.observer_r,
            "observer_current_hz": self.observer_current_hz,
            "observer_voltage_hz": self.observer_voltage_hz,
            "control": self.control as u32,
            "control_current_hz": self.control_current_hz,
            "control_voltage_hz": self.control_voltage_hz,
            "control_b": self.control_b,
            "control_voltage_zero": self.control_voltage_zero,
            "control_prefilter_hz": self.control_prefilter_hz,
            "control_feedforward": self.control_feedforward,
            "control_du_hz": self.control_du_hz,
            "control_i_max": self.control_i_max,
            "control_vl_max": self.control_vl_max,
            "control_u_max": self.control_u_max,
            "boost_v_ref": self.boost_v_ref,
            "boost_d_max": self.boost_d_max,
            "boost_limit": self.boost_limit,
        })
    }

    /// samples before the trigger
    pub fn pre(&self, length: u32) -> u32 {
        (length as u64 * self.pre_percent as u64 / 100).min(length as u64 - 1) as u32
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_config_message_is_limited_field_by_field() {
        let mut c = ScopeConfig::default();
        c.apply(
            &json!({"type": "config", "config": {"length": 5, "pre_percent": 150, "mode": "normal",
                    "sources": [9, 70], "dhb_limit_high": 3.0, "observer": 0, "gate_power": 255}}),
            true,
        );
        assert_eq!(c.length, 16);
        assert_eq!(c.pre_percent, 100);
        assert_eq!(c.mode, Mode::Normal);
        assert_eq!(&c.sources[..3], &[9, 63, 2]);
        assert_eq!(c.dhb_limit_high, 2.0);
        assert!(!c.observer);
        assert_eq!(c.gate_power, 0x3f);
    }

    #[test]
    fn kept_settings_do_not_turn_the_supplies_on() {
        let mut c = ScopeConfig::default();
        c.apply(&json!({"gate_power": 63, "dhb_control": 1, "divider": 9}), false);
        assert_eq!((c.gate_power, c.dhb_control, c.divider), (0, false, 9));
    }

    #[test]
    fn an_empty_message_changes_nothing() {
        let mut c = ScopeConfig::default();
        c.apply(&json!({"type": "config", "config": {}}), true);
        assert_eq!(c, ScopeConfig::default());
    }

    #[test]
    fn the_json_round_trips() {
        let mut c = ScopeConfig::default();
        c.divider = 7;
        c.mode = Mode::Free;
        c.control = false;
        let mut d = ScopeConfig::default();
        d.apply(&c.to_json(), false);
        assert_eq!(d, c);
        let keys: Vec<_> = c.to_json().as_object().unwrap().keys().cloned().collect();
        assert_eq!(keys.first().unwrap(), "divider");
        assert_eq!(keys.last().unwrap(), "boost_limit");
    }
}
