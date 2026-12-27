//! The PSU logic's registers (fpga/psu), as ti60_ac_inout_psu's firmware drives them (capture_hw.c): the ADCs,
//! the sigma-delta modulators' filters, the gate driver supplies, the DHB and its control and protection, the
//! measurement scaler, the output bridge with its observer, control and waveform player, the input boost,
//! the supply sequencer, the LCD and the touch screen. Register numbers and fixed point formats are the VHDL's.
//! The scope's own registers are in capture.rs.

use std::f64::consts::TAU;
use std::sync::Arc;

use crate::bus::RegisterBus;

pub const ADCS: usize = 2;

// measurement_scaler channels (scope.h)
pub const SCALER_SEC_VDC_OUT: u32 = 0;
pub const SCALER_SEC_VFILT_OUT: u32 = 1;
pub const SCALER_PRI_VDC_IN: u32 = 2;
pub const SCALER_SDM_IAC_OUT: u32 = 3;
pub const SCALER_SDM_I_DAB: u32 = 4;
pub const SCALER_IAC_OUT_SAMPLED: u32 = 5;
pub const SCALER_IAC_IN_MEAN: u32 = 6;
pub const SCALER_PRI_VFILT_IN: u32 = 7;
pub const SCALER_PRI_VAC_IN: u32 = 8;

// register blocks (fpga_registers_pkg.vhd)
const ADC_BASE: [u32; ADCS] = [700, 720];
const SDM: u32 = 740;
const GATE_POWER: u32 = 760;
const DHB: u32 = 780;
const SCALER: u32 = 900;
const DHB_CONTROL: u32 = 1100;
const PROTECTION: u32 = 1120;
const OUTPUT: u32 = 1140;
const OBSERVER: u32 = 1160;
const CONTROL: u32 = 1180;
const WAVEFORM: u32 = 1200;
const BOOST: u32 = 1260;
const LCD: u32 = 1300;
const TOUCH: u32 = 1320;
const FPGA_VERSION: u32 = 1335;
const SEQUENCER: u32 = 1340;
const LCD_BUTTONS: u32 = 1360;

const ADC_CONTROL: u32 = 0;
const ADC_SETTLE: u32 = 2; // adc_clock clocks, 5 ns
const ADC_CONVERSIONS: u32 = 3;
const ADC_CLOCK_NS: u32 = 5;
const SDM_FILTER_K: u32 = 4;

/// the output bridge's period (output_bridge_pkg.vhd): 500 sigma-delta bits of 50 ns, 25 us, 40 kHz
const OUTPUT_PERIOD: f64 = 500.0 * 50.0e-9;
const OBSERVER_STEP: f64 = OUTPUT_PERIOD / 2.0;
/// the waveform player's table in images that do not say (register 7)
const WAVEFORM_POINTS_FIRST: u32 = 512;

/// v with `fraction` fractional bits, as the registers take signed fixed point numbers
pub fn fixed(v: f64, fraction: u32) -> u32 {
    (v * (1u64 << fraction) as f64).round() as i64 as i32 as u32
}

pub fn from_fixed(word: u32, fraction: u32) -> f64 {
    word as i32 as f64 / (1u64 << fraction) as f64
}

fn fixed20(v: f64) -> u32 {
    fixed(v, 20)
}

#[derive(Clone)]
pub struct Fpga {
    bus: Arc<dyn RegisterBus>,
}

impl Fpga {
    pub fn new(bus: Arc<dyn RegisterBus>) -> Fpga {
        Fpga { bus }
    }

    pub fn read(&self, register: u32) -> u32 {
        self.bus.read(register)
    }

    pub fn write(&self, register: u32, value: u32) {
        self.bus.write(register, value)
    }

    // ---------------------------------------------------------------- ADCs (board_adc.vhd, sdm_adc.vhd)

    /// the mux positions each ADC converts in turn (control bits 15:8; bit 1 cleared)
    pub fn set_adc_masks(&self, masks: [u8; ADCS]) {
        for (adc, &mask) in masks.iter().enumerate() {
            let r = ADC_BASE[adc] + ADC_CONTROL;
            let control = (self.read(r) & !(0xff << 8) & !2) | (mask as u32) << 8;
            self.write(r, control);
        }
    }

    pub fn set_adc_settle(&self, settle_ns: [u32; ADCS]) {
        for (adc, &ns) in settle_ns.iter().enumerate() {
            self.write(ADC_BASE[adc] + ADC_SETTLE, (ns / ADC_CLOCK_NS).min(0xffff));
        }
    }

    pub fn adc_conversions(&self, adc: usize) -> u32 {
        self.read(ADC_BASE[adc] + ADC_CONVERSIONS)
    }

    /// sigma-delta filters: run, decimation 2^log2, the bit filter's k, the period mean's window (the output
    /// bridge's period, 500 bits), the read phase
    pub fn set_sdm(&self, log2: u32, phase: u32) {
        self.write(SDM, 1 | log2 << 8 | SDM_FILTER_K << 12);
        self.write(SDM + 7, 500);
        self.write(SDM + 2, phase);
    }

    pub fn sdm_results(&self) -> u32 {
        self.read(SDM + 3)
    }

    // ---------------------------------------------------------------- gate driver supplies (gate_power.vhd)

    pub fn set_gate_power(&self, enables: u32) {
        self.write(GATE_POWER, enables & 0x3f);
    }

    pub fn gate_power_on(&self) -> u32 {
        self.read(GATE_POWER + 5) & 0x3f
    }

    // ---------------------------------------------------------------- DHB test (dhb_test.vhd)

    pub fn dhb_prepare(&self, periods: u32, pulse_clocks: u32, ramp_periods: u32, run_periods: u32, inverted: bool) {
        self.write(DHB + 1, periods);
        self.write(DHB + 2, pulse_clocks);
        self.write(DHB + 4, ramp_periods);
        self.write(DHB + 6, run_periods);
        self.write(DHB + 7, inverted as u32);
    }

    /// the precharge's margin: charged with the secondary within this many ADC counts of the primary (0..1000)
    pub fn dhb_margin(&self, counts: u32) {
        self.write(DHB + 5, counts.min(1000));
    }

    pub fn dhb_test(&self, periods: u32, pulse_clocks: u32, ramp_periods: u32, run_periods: u32, inverted: bool) {
        self.dhb_prepare(periods, pulse_clocks, ramp_periods, run_periods, inverted);
        self.write(DHB, 1);
    }

    pub fn dhb_stop(&self) {
        self.write(DHB, 2);
    }

    pub fn dhb_status(&self) -> u32 {
        self.read(DHB)
    }

    pub fn dhb_periods(&self) -> u32 {
        self.read(DHB + 3)
    }

    pub fn dhb_run_periods(&self) -> u32 {
        self.read(DHB + 8)
    }

    // ---------------------------------------------------------------- scaler (measurement_scaler.vhd)

    /// channel i: slope (30 fractional bits) at i, offset (20) at 32 + i, the scaled value (20) at 64 + i
    pub fn set_scaling(&self, channel: u32, zero: f64, per_unit: f64) {
        let slope = 1.0 / per_unit;
        self.write(SCALER + channel, fixed(slope, 30));
        self.write(SCALER + 32 + channel, fixed(-zero * slope, 20));
    }

    pub fn scaled(&self, channel: u32) -> f64 {
        from_fixed(self.read(SCALER + 64 + channel), 20)
    }

    // ---------------------------------------------------------------- DHB control (dhb_voltage_controller.vhd)

    pub fn set_dhb_control(&self, enable: bool, kp: f64, ki: f64, limit_high: f64, limit_low: f64) {
        self.write(DHB_CONTROL + 1, fixed20(kp));
        self.write(DHB_CONTROL + 2, fixed20(ki));
        self.write(DHB_CONTROL + 3, fixed20(limit_high));
        self.write(DHB_CONTROL + 4, fixed20(limit_low));
        self.write(DHB_CONTROL, enable as u32);
    }

    pub fn dhb_command(&self) -> f64 {
        from_fixed(self.read(DHB_CONTROL + 8), 20)
    }

    pub fn dhb_phase(&self) -> i32 {
        self.read(DHB_CONTROL + 6) as i32
    }

    pub fn dhb_updates(&self) -> u32 {
        self.read(DHB_CONTROL + 7)
    }

    pub fn set_dhb_filter(&self, n: u32) {
        self.write(DHB_CONTROL + 9, n);
    }

    pub fn dhb_filtered(&self, secondary: bool) -> f64 {
        from_fixed(self.read(DHB_CONTROL + if secondary { 11 } else { 10 }), 20)
    }

    // ---------------------------------------------------------------- DHB protection (dhb_protection.vhd)

    pub fn set_dhb_protection(&self, overcurrent: f64, overvoltage: f64, readings: u32) {
        self.write(PROTECTION, fixed20(overcurrent));
        self.write(PROTECTION + 1, fixed20(overvoltage));
        self.write(PROTECTION + 5, readings);
    }

    pub fn dhb_trips(&self) -> u32 {
        self.read(PROTECTION + 2) & 3
    }

    pub fn dhb_trip_current(&self) -> f64 {
        from_fixed(self.read(PROTECTION + 3), 20)
    }

    pub fn dhb_trip_voltage(&self) -> f64 {
        from_fixed(self.read(PROTECTION + 4), 20)
    }

    pub fn dhb_clear_trips(&self) {
        self.write(PROTECTION + 2, 1);
    }

    // ---------------------------------------------------------------- output observer (output_observer.vhd)

    /// the filter's zero order hold over a step (its matrix exponential and integral by their series, as
    /// output_observer_pkg's observer_coefficients) and the two PIs' gains; 24 fractional bits
    pub fn set_observer(&self, enable: bool, l: f64, c: f64, r: f64, current_hz: f64, voltage_hz: f64) {
        for (n, coefficient) in observer_coefficients(l, c, r, current_hz, voltage_hz).iter().enumerate() {
            self.write(OBSERVER + 1 + n as u32, fixed(*coefficient, 24));
        }
        self.write(OBSERVER, enable as u32);
    }

    pub fn observer(&self, estimate: u32) -> f64 {
        from_fixed(self.read(OBSERVER + 13 + estimate), 20)
    }

    pub fn observer_steps(&self) -> u32 {
        self.read(OBSERVER + 17)
    }

    // ---------------------------------------------------------------- output control (output_voltage_control.vhd)

    #[allow(clippy::too_many_arguments)]
    pub fn set_control(
        &self, enable: bool, l: f64, c: f64, r: f64, current_hz: f64, voltage_hz: f64, b: f64,
        voltage_zero: f64, du_hz: f64, i_max: f64, vl_max: f64, u_max: f64, prefilter_hz: f64, feedforward: f64,
    ) {
        let period = OUTPUT_PERIOD;
        let alpha = if prefilter_hz > 0.0 { 1.0 - (-TAU * prefilter_hz * period).exp() } else { 1.0 };
        let gain = if prefilter_hz > 0.0 { feedforward * c * alpha / period } else { 0.0 };
        let (wi, wv) = (TAU * current_hz, TAU * voltage_hz);
        let kp_i = l * wi;
        let ki_i = kp_i * wi / 5.0;
        let kp_v = c * wv;
        let ki_v = kp_v * wv * voltage_zero;
        let gains = [kp_v * b, kp_v, ki_v * period, kp_i, ki_i * period, r, TAU * du_hz * period];
        for (n, g) in gains.iter().enumerate() {
            self.write(CONTROL + 1 + n as u32, fixed(*g, 24));
        }
        self.write(CONTROL + 8, fixed20(i_max));
        self.write(CONTROL + 9, fixed20(vl_max));
        self.write(CONTROL + 10, fixed20(u_max));
        self.write(CONTROL + 17, fixed(alpha, 24));
        self.write(CONTROL + 18, fixed(gain, 24));
        self.write(CONTROL, enable as u32);
    }

    pub fn control(&self, value: u32) -> f64 {
        from_fixed(self.read(CONTROL + 11 + value), 20)
    }

    pub fn control_flags(&self) -> u32 {
        self.read(CONTROL + 15) & 7
    }

    pub fn control_steps(&self) -> u32 {
        self.read(CONTROL + 16)
    }

    // ---------------------------------------------------------------- output bridge tests (output_bridge_test.vhd)

    pub fn output_test(&self, before: f64, after: f64, step_periods: u32, periods: u32) {
        self.write(OUTPUT + 7, 0);
        self.write(OUTPUT + 1, fixed20(before));
        self.write(OUTPUT + 2, fixed20(after));
        self.write(OUTPUT + 3, step_periods);
        self.write(OUTPUT + 4, periods);
        self.write(OUTPUT, 1);
    }

    pub fn output_voltage_test(&self, before: f64, after: f64, step_periods: u32, periods: u32) {
        self.write(OUTPUT + 7, 1);
        self.write(OUTPUT + 8, fixed20(before));
        self.write(OUTPUT + 9, fixed20(after));
        self.write(OUTPUT + 3, step_periods);
        self.write(OUTPUT + 4, periods);
        self.write(OUTPUT, 1);
    }

    pub fn output_control_test(&self, amplitude: f64, half_periods: u32, periods: u32) {
        self.write(OUTPUT + 7, 2);
        self.write(OUTPUT + 10, fixed20(amplitude));
        self.write(OUTPUT + 11, half_periods);
        self.write(OUTPUT + 4, periods);
        self.write(OUTPUT, 1);
    }

    pub fn output_waveform_test(&self, periods: u32) {
        self.output_waveform_prepare(periods);
        self.write(OUTPUT, 1);
    }

    pub fn output_waveform_prepare(&self, periods: u32) {
        self.write(OUTPUT + 7, 2 | 4);
        self.write(OUTPUT + 4, periods);
    }

    pub fn output_stop(&self) {
        self.write(OUTPUT, 2);
    }

    pub fn output_status(&self) -> u32 {
        self.read(OUTPUT) & 15
    }

    pub fn output_periods(&self) -> u32 {
        self.read(OUTPUT + 6)
    }

    /// the output's watchdog (1 s): kicked while someone is there
    pub fn output_kick(&self) {
        self.write(OUTPUT + 12, 1);
    }

    // ---------------------------------------------------------------- waveform player (waveform_player.vhd)

    /// the points the table holds: the image's (512 in the first images, 16384 since 2026-12-05)
    pub fn waveform_points(&self) -> u32 {
        match self.read(WAVEFORM + 7) {
            0 => WAVEFORM_POINTS_FIRST,
            points => points,
        }
    }

    pub fn waveform_load(&self, volts: &[f64], periods: &[u32], passes: u32) {
        let count = volts.len().min(periods.len()).min(self.waveform_points() as usize);
        self.write(WAVEFORM, (count as u32).max(1));
        self.write(WAVEFORM + 1, passes);
        self.write(WAVEFORM + 2, 0);
        for n in 0..count {
            self.write(WAVEFORM + 3, fixed20(volts[n]));
            self.write(WAVEFORM + 4, periods[n].max(1));
        }
    }

    pub fn waveform_status(&self) -> u32 {
        self.read(WAVEFORM + 5)
    }

    // ---------------------------------------------------------------- supply sequencer (supply_sequencer.vhd)

    pub fn sequencer_start(&self) {
        self.write(SEQUENCER, 1);
    }

    pub fn sequencer_stop(&self) {
        self.write(SEQUENCER, 2);
    }

    pub fn sequencer_power_off(&self) {
        self.write(SEQUENCER, 4);
    }

    pub fn sequencer_output_on(&self) {
        self.write(SEQUENCER, 8);
    }

    pub fn sequencer_output_off(&self) {
        self.write(SEQUENCER, 16);
    }

    /// the secondary DC link discharged by the output bridge's losses, whatever is up stopped first; the FPGA does
    /// all of it (bit 10 of its state from here to its end)
    pub fn sequencer_discharge(&self) {
        self.write(SEQUENCER, 32);
    }

    /// the image has the discharge (fpga_registers_pkg's capabilities, bit 7)
    pub fn can_discharge(&self) -> bool {
        self.read(FPGA_VERSION + 1) & 1 << 7 != 0
    }

    pub fn sequencer_state(&self) -> u32 {
        self.read(SEQUENCER) & 0xffff
    }

    // ---------------------------------------------------------------- input boost (input_boost_control.vhd)

    /// the gains (2 kp, 3 ki) and the prefilter (19) with 24 fractional bits, the rest 20
    pub fn boost_set(&self, register: u32, value: f64) {
        let fraction = if matches!(register, 2 | 3 | 19) { 24 } else { 20 };
        self.write(BOOST + register, fixed(value, fraction));
    }

    pub fn boost_gain(&self, register: u32) -> f64 {
        from_fixed(self.read(BOOST + register), 24)
    }

    pub fn boost_start(&self) {
        self.write(BOOST, 1);
    }

    pub fn boost_stop(&self) {
        self.write(BOOST, 2);
    }

    pub fn boost_kick(&self) {
        self.write(BOOST + 9, 1);
    }

    /// state (bit 5: leg 1, the input reversed) and register 15
    pub fn boost_state(&self) -> [u32; 2] {
        [self.read(BOOST) & 63, self.read(BOOST + 15)]
    }

    pub fn boost_value(&self, which: usize) -> f64 {
        const REGISTERS: [u32; 7] = [11, 12, 13, 14, 17, 18, 1];
        from_fixed(self.read(BOOST + REGISTERS[which]), 20)
    }

    // ---------------------------------------------------------------- LCD and touch (lcd_display.vhd, touch_reader.vhd)
    // the face panel's (panel.rs)

    pub fn lcd_text(&self, place: u32, text: &str) {
        for (n, byte) in text.bytes().enumerate() {
            self.write(LCD + 4, (place + n as u32) << 16 | byte as u32);
        }
    }

    pub fn lcd_draw(&self) {
        self.write(LCD, 2);
    }

    /// the SoC's console on the LCD (lcd_display's register 14): shown from power up and each SoC reset until
    /// psud takes the screen
    pub fn lcd_console(&self, shown: bool) {
        self.write(LCD + 14, shown as u32);
    }

    pub fn lcd_cols(&self) -> u32 {
        self.read(LCD + 7) & 0xff
    }

    /// button 0 at the LCD's registers 8..13, buttons 1 and 2 from 1360
    pub fn lcd_button(&self, button: u32, area: [u32; 4], text_rgb: u32, background_rgb: u32) {
        let base = if button == 0 { LCD + 8 } else { LCD_BUTTONS + 6 * (button - 1) };
        for (r, a) in area.iter().enumerate() {
            self.write(base + r as u32, *a);
        }
        self.write(base + 4, text_rgb);
        self.write(base + 5, background_rgb);
    }

    pub fn touch_button(&self, x_from: u32, x_to: u32, y_from: u32, y_to: u32) {
        self.write(TOUCH + 7, x_from);
        self.write(TOUCH + 8, x_to);
        self.write(TOUCH + 9, y_from);
        self.write(TOUCH + 10, y_to);
    }

    pub fn touch_presses(&self) -> u32 {
        self.read(TOUCH + 11)
    }

    pub fn touch_state(&self) -> [u32; 4] {
        [self.read(TOUCH) & 1, self.read(TOUCH + 1), self.read(TOUCH + 2), self.read(TOUCH + 3)]
    }

    pub fn fpga_version(&self) -> u32 {
        self.read(FPGA_VERSION)
    }
}

/// output_observer_pkg's observer_design: phi, gamma (the filter over half a period, the model's half step; the
/// observer steps once a period, two of them) and the PIs' gains
pub fn observer_coefficients(l: f64, c: f64, r: f64, current_hz: f64, voltage_hz: f64) -> [f64; 12] {
    let dt = OBSERVER_STEP;
    let zeta = 0.7;
    let (wi, wv) = (TAU * current_hz, TAU * voltage_hz);
    let a = [[-r / l * dt, -1.0 / l * dt], [1.0 / c * dt, 0.0]];
    let b = [[1.0 / l, 0.0], [0.0, -1.0 / c]];
    let mut term = [[1.0, 0.0], [0.0, 1.0]];
    let mut phi = [[1.0, 0.0], [0.0, 1.0]];
    let mut integral = [[dt, 0.0], [0.0, dt]];
    for k in 1..=30 {
        term = multiply(&term, &a);
        for m in 0..2 {
            for n in 0..2 {
                term[m][n] /= k as f64;
                phi[m][n] += term[m][n];
                integral[m][n] += term[m][n] * dt / (k + 1) as f64;
            }
        }
    }
    let gamma = multiply(&integral, &b);
    [
        phi[0][0], phi[0][1], phi[1][0], phi[1][1],
        gamma[0][0], gamma[0][1], gamma[1][0], gamma[1][1],
        // the PIs step once a period: their integral gains a period's worth, two of dt
        2.0 * zeta * wi * l - r, l * wi * wi * 2.0 * dt,
        2.0 * zeta * wv * c, c * wv * wv * 2.0 * dt,
    ]
}

fn multiply(a: &[[f64; 2]; 2], b: &[[f64; 2]; 2]) -> [[f64; 2]; 2] {
    let mut r = [[0.0; 2]; 2];
    for m in 0..2 {
        for n in 0..2 {
            r[m][n] = a[m][0] * b[0][n] + a[m][1] * b[1][n];
        }
    }
    r
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::bus::SimBus;

    #[test]
    fn fixed_point_round_trip() {
        assert_eq!(fixed(1.0, 20), 1 << 20);
        assert_eq!(fixed(-1.0, 20), (-(1i32 << 20)) as u32);
        assert!((from_fixed(fixed(-12.345, 20), 20) + 12.345).abs() < 1e-6);
    }

    #[test]
    fn observer_phi_is_close_to_identity_over_a_short_step() {
        // the default filter: 0.83 mH, 18 uF, 0.51 ohm
        let c = observer_coefficients(0.83e-3, 18.0e-6, 0.51, 1000.0, 100.0);
        assert!((c[0] - 1.0).abs() < 0.02 && (c[3] - 1.0).abs() < 0.02);
        // phi12 = -dt / L to first order, phi21 = dt / C
        assert!((c[1] + OBSERVER_STEP / 0.83e-3).abs() / (OBSERVER_STEP / 0.83e-3) < 0.01);
        assert!((c[2] - OBSERVER_STEP / 18.0e-6).abs() / (OBSERVER_STEP / 18.0e-6) < 0.01);
    }

    #[test]
    fn adc_masks_keep_the_other_control_bits() {
        let bus = Arc::new(SimBus::default());
        let fpga = Fpga::new(bus.clone());
        bus.write(700, 0x1 | 0x2 | 0xff00);
        fpga.set_adc_masks([0x07, 0x0b]);
        assert_eq!(bus.read(700), 0x1 | 0x0700);
        assert_eq!(bus.read(720), 0x0b00);
    }
}
