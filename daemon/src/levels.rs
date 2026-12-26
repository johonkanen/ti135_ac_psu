//! The output as the face panel sets it (panel.rs, its output view): a shape and its AC and DC levels, played from the
//! waveform player's table (waveform_player.vhd) as a page's waveform is.
//!
//! A sine of FREQUENCY_HZ with its AC level in V rms on the DC level, or the DC level alone. The peak is limited
//! (PEAK_MAX, and the control's bridge voltage limit where that is lower). The output starts at 0 V and goes to its levels,
//! and from one level to the next, at STEP_PEAK a step (Scope::levels_step).

use std::f64::consts::{SQRT_2, TAU};

use serde_json::{Value, json};

/// the highest peak run on the bench (100 V sines without a load, POWER_STAGE_TESTS.md, session B)
pub const PEAK_MAX: f64 = 100.0;
pub const FREQUENCY_HZ: u32 = 50;
/// a sine's points, two of the output bridge's 25 us periods each: 20 ms
const SINE_POINTS: usize = 400;
const SINE_PERIODS: u32 = 2;
/// DC's one point: a new level is taken up within two of its holds
const DC_PERIODS: u32 = 40;
/// the peak's change in one step, V: with a step each 20 ms, 100 V/s
const STEP_PEAK: f64 = 2.0;

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub enum Shape {
    #[default]
    Sine,
    Dc,
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Levels {
    pub shape: Shape,
    /// V rms; kept, not played, while the shape is DC
    pub ac: f64,
    pub dc: f64,
}

impl Levels {
    /// what of the AC level is played
    fn ac_played(&self) -> f64 {
        if self.shape == Shape::Sine { self.ac } else { 0.0 }
    }

    pub fn peak(&self) -> f64 {
        self.dc.abs() + SQRT_2 * self.ac_played()
    }

    /// The same with its peak within the limit: the DC level first, then as much AC, in whole volts, as is left.
    pub fn limited(self, peak: f64) -> Levels {
        let peak = peak.clamp(0.0, PEAK_MAX).floor();
        let dc = self.dc.clamp(-peak, peak);
        let left = if self.shape == Shape::Sine { peak - dc.abs() } else { peak };
        Levels { shape: self.shape, ac: self.ac.clamp(0.0, (left / SQRT_2).floor()), dc }
    }

    pub fn zero(self) -> Levels {
        Levels { shape: self.shape, ac: 0.0, dc: 0.0 }
    }

    /// one step from here towards `to` (of the same shape)
    pub fn toward(self, to: Levels) -> Levels {
        let (ac, dc) = (to.ac - self.ac, to.dc - self.dc);
        let peak = dc.abs() + if to.shape == Shape::Sine { SQRT_2 * ac.abs() } else { 0.0 };
        if peak <= STEP_PEAK {
            return to;
        }
        let part = STEP_PEAK / peak;
        Levels { shape: to.shape, ac: self.ac + part * ac, dc: self.dc + part * dc }
    }

    /// the waveform player's table: V and the output bridge's periods of each point, repeated until stopped
    pub fn points(&self) -> Vec<(f64, u32)> {
        let rounded = |v: f64| (v * 1.0e4).round() / 1.0e4;
        match self.shape {
            Shape::Dc => vec![(rounded(self.dc), DC_PERIODS)],
            Shape::Sine => (0..SINE_POINTS)
                .map(|n| {
                    let angle = TAU * n as f64 / SINE_POINTS as f64;
                    (rounded(self.dc + SQRT_2 * self.ac * angle.sin()), SINE_PERIODS)
                })
                .collect(),
        }
    }

    pub fn to_json(self) -> Value {
        json!({"shape": if self.shape == Shape::Sine { "sine" } else { "dc" }, "ac_rms": self.ac, "dc": self.dc})
    }

    /// from the kept session; whatever is not there or not a level is the default's
    pub fn from_json(v: &Value) -> Levels {
        let number = |key: &str| v.get(key).and_then(Value::as_f64).unwrap_or(0.0);
        Levels {
            shape: if v.get("shape").and_then(Value::as_str) == Some("dc") { Shape::Dc } else { Shape::Sine },
            ac: number("ac_rms"),
            dc: number("dc"),
        }
        .limited(PEAK_MAX)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_sine_is_one_cycle_of_its_rms_on_its_dc() {
        let levels = Levels { shape: Shape::Sine, ac: 35.0, dc: 10.0 };
        let points = levels.points();
        let periods: u32 = points.iter().map(|p| p.1).sum();
        assert_eq!(periods * FREQUENCY_HZ, 40_000, "whole seconds of 25 us periods");
        let n = points.len() as f64;
        let mean = points.iter().map(|p| p.0).sum::<f64>() / n;
        let rms = (points.iter().map(|p| (p.0 - mean).powi(2)).sum::<f64>() / n).sqrt();
        assert!((mean - 10.0).abs() < 1e-3 && (rms - 35.0).abs() < 1e-3, "{mean} {rms}");
        let highest = points.iter().map(|p| p.0).fold(f64::MIN, f64::max);
        assert!((highest - levels.peak()).abs() < 1e-3);
    }

    #[test]
    fn dc_is_its_level_alone() {
        let levels = Levels { shape: Shape::Dc, ac: 35.0, dc: -20.0 };
        assert_eq!(levels.points(), [(-20.0, DC_PERIODS)]);
        assert_eq!(levels.peak(), 20.0);
    }

    #[test]
    fn the_peak_is_limited() {
        let sine = |ac, dc| Levels { shape: Shape::Sine, ac, dc };
        assert_eq!(sine(90.0, 0.0).limited(1000.0), sine(70.0, 0.0), "never over PEAK_MAX");
        assert_eq!(sine(70.0, -50.0).limited(100.0), sine(35.0, -50.0), "the AC level gives way to the DC");
        assert_eq!(sine(-5.0, 200.0).limited(89.3), sine(0.0, 89.0));
        let dc = Levels { shape: Shape::Dc, ac: 60.0, dc: 100.0 };
        assert_eq!(dc.limited(100.0), dc, "an AC level that is not played limits nothing");
        for (ac, level) in [(70.0, 30.0), (33.0, -99.0), (1.0, 100.0)] {
            assert!(sine(ac, level).limited(100.0).peak() <= 100.0);
        }
    }

    #[test]
    fn steps_reach_the_levels() {
        let to = Levels { shape: Shape::Sine, ac: 35.0, dc: -20.0 };
        let (mut at, mut steps) = (to.zero(), 0);
        while at != to {
            let next = at.toward(to);
            let change = at.points().iter().zip(next.points()).map(|(a, b)| (a.0 - b.0).abs()).fold(0.0, f64::max);
            assert!(change <= STEP_PEAK + 1e-3, "{change}");
            at = next;
            steps += 1;
        }
        assert_eq!(steps, (to.peak() / STEP_PEAK).ceil() as u32);
    }

    #[test]
    fn the_json_round_trips() {
        for levels in [Levels { shape: Shape::Sine, ac: 12.0, dc: -3.0 }, Levels { shape: Shape::Dc, ac: 7.0, dc: 5.0 }] {
            assert_eq!(Levels::from_json(&levels.to_json()), levels);
        }
        assert_eq!(Levels::from_json(&Value::Null), Levels::default());
        assert_eq!(Levels::from_json(&json!({"shape": "sine", "ac_rms": 500.0})).ac, 70.0, "limited");
    }
}
