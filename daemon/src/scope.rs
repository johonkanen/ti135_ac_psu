//! The scope and the supply behind the pages' /ws WebSocket, the protocol of ti60_ac_inout_psu's firmware
//! (scope.c) and of fpga/scripts/scope/scope_server.py:
//!   page -> board  JSON {"type": "config", "config": {...}}, run, single, stop, force, heartbeat, and the
//!                  supply's commands (supply_run, supply_stop, supply_power, supply_discharge, output_on, output_off, the tests)
//!   board -> page  JSON hello (the settings, source names, clock), config and status messages, and binary
//!                  captures: u32 header length (little endian), the JSON header padded with spaces, then the
//!                  int16 samples, little endian, sample-major.
//!
//! An acquisition thread takes the captures, a housekeeping thread kicks the FPGA's watchdogs, sends the status
//! when nothing else does and runs the delayed actions. Messages to every page go through a broadcast channel.
//!
//! A script that runs the supply holds the card: {"type": "hold", "name": "..."}, until {"type": "release"} or the
//! end of its connection. Pages stay open and see all of it, but only the holder's messages count as someone there
//! (or an open page would keep the supply up behind a script that died), and of the others' only the stops are done.
//! The status has the holder's name in "held", null when nobody holds it.

use std::fs;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU32, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use axum::body::Bytes;
use serde_json::{Value, json};
use tokio::sync::broadcast;

use crate::capture::{CLOCK_HZ, Capture, InRing, NotYet};
use crate::config::{CHANNELS, Mode, ScopeConfig};
use crate::fpga::{self, ADCS, Fpga};
use crate::levels::Levels;
use crate::panel::Touch;
use crate::scaling::Scaling;
use crate::tunables::Tunables;

/// a page redraws at most this often anyway
const DISPLAY_INTERVAL: Duration = Duration::from_millis(33);
/// an idle board sends its status this often, so the pages follow the supply without asking
const STATUS_IDLE: Duration = Duration::from_millis(500);
/// the output's and the boost's watchdogs (1 s in the FPGA) are kicked this often while someone is there
const WATCHDOG_KICK: Duration = Duration::from_millis(200);
/// someone is there: a message (a page's heartbeat each second, a script's request) within this
const CLIENT_SILENCE: Duration = Duration::from_millis(3000);
/// the acquisition's waits are in slices of this: new settings, a stop or a force take effect within one
const WAIT_SLICE: Duration = Duration::from_millis(10);
/// a holder gone, its hold ends once the supply is down and nothing was kicked for this long: longer than the
/// silence and the FPGA's watchdogs (1 s) together, so nothing it started without the sequencer runs on either
const HOLD_AFTER: Duration = Duration::from_millis(4500);
const HOLDER_NAME_MAX: usize = 40;
const HEADER_MAX: usize = 512;

/// why the sequencer's last start ended (supply_sequencer.vhd, register 0's bits 15:12); none for a stop
fn start_ended(reason: u32) -> Option<&'static str> {
    Some(match reason {
        0 => return None,
        1 => "a trip",
        2 => "the gate driver supplies not on in time",
        3 => "the DHB not running in time",
        4 => "the output not running in time",
        6 => "the boost not at its reference in time",
        7 => "the boost stopped by itself (its watchdog or its overvoltage stop)",
        8 => "the DHB stopped by itself",
        9 => "the boost not stopped for the relay in time",
        10 => "the secondary DC link not discharged in time",
        11 => "the DHB or the boost not off for the discharge",
        OUTPUT_REFUSED => "the output not started: a voltage over its relay",
        _ => "a reason this psud does not know",
    })
}
/// the sequencer's reason for an output given up at idle: what is up stays up, the run does not end by it
const OUTPUT_REFUSED: u32 = 12;
/// the sequencer's state bit of a discharge, from its command to its end (the stop before it, the supplies coming on)
const SEQUENCER_DISCHARGE: u32 = 1 << 10;
/// the DHB's run when the supply starts: held running by the sequencer
const SUPPLY_DHB_RUN_MS: u32 = 100;

#[derive(Clone, Debug)]
pub enum Out {
    Text(Arc<str>),
    Binary(Bytes),
}

/// What a restart would otherwise lose, kept on the data partition beside the settings (.session.json) and
/// taken up again at psud's start: whether the scope ran, the output's loaded waveform (written to the FPGA
/// again), the face panel's levels and the last parameters of the tests (for the pages' fields). Nothing of the
/// supply: a restart leaves it off.
#[derive(Clone, Default, PartialEq)]
struct Session {
    running: bool,
    waveform: Option<(Vec<(f64, u32)>, u32)>, // the points (volts, periods) and the passes
    levels: Levels, // the output as the face panel sets it
    levels_loaded: bool, // the loaded waveform is the levels', not a page's or a script's
    tests: serde_json::Map<String, Value>,
}

impl Session {
    fn load(file: &std::path::Path) -> Session {
        let Some(v) = fs::read_to_string(file).ok().and_then(|t| serde_json::from_str::<Value>(&t).ok()) else {
            return Session::default();
        };
        let waveform = v.get("waveform").and_then(|w| {
            let points: Vec<(f64, u32)> = w.get("points")?.as_array()?.iter()
                .filter_map(|p| Some((p.get(0)?.as_f64()?, p.get(1)?.as_u64()? as u32)))
                .collect();
            (!points.is_empty()).then(|| (points, w.get("passes").and_then(Value::as_u64).unwrap_or(1) as u32))
        });
        Session {
            running: v.get("running").and_then(Value::as_bool).unwrap_or(false),
            levels: Levels::from_json(v.get("levels").unwrap_or(&Value::Null)),
            levels_loaded: waveform.is_some() && v.get("levels_loaded").and_then(Value::as_bool).unwrap_or(false),
            waveform,
            tests: v.get("tests").and_then(Value::as_object).cloned().unwrap_or_default(),
        }
    }

    fn to_json(&self) -> Value {
        json!({
            "running": self.running,
            "waveform": self.waveform.as_ref().map(|(points, passes)| json!({
                "points": points.iter().map(|(v, n)| json!([v, n])).collect::<Vec<_>>(), "passes": passes})),
            "levels": self.levels.to_json(),
            "levels_loaded": self.levels_loaded,
            "tests": self.tests,
        })
    }
}

/// the script that holds the card
struct Holder {
    client: u32,
    name: String,
    /// its connection is open and it has not released the card
    there: bool,
}

/// what is done for anyone while a script holds the card: whatever only stops
fn is_a_stop(kind: &str, message: &Value) -> bool {
    match kind {
        "supply_stop" | "output_off" | "output_stop" | "waveform_stop" | "boost_stop" | "dhb_stop" => true,
        "supply_power" => message.get("on").and_then(Value::as_f64).unwrap_or(0.0) == 0.0,
        _ => false,
    }
}

struct State {
    holder: Option<Holder>,
    config: ScopeConfig,
    session: Session,
    session_save_at: Option<Instant>,
    session_saved: String,
    config_version: u32, // bumped on every config that changes something
    armed_version: u32,  // the config_version the scope last armed with
    running: bool,
    single: bool,
    force: bool,
    captures: u32,
    forced: bool,
    state: &'static str,
    waveform_loaded: u32,
    /// the levels in the FPGA's table while the levels' waveform runs, on their way to the session's
    levels_applied: Levels,
    adc_at: Option<Instant>,
    adc_conversions: [u32; ADCS],
    adc_rates: [u32; ADCS],
    sdm_results: u32,
    sdm_rate: u32,
    copy_us: u32,
    send_us: u32,
    last_status: Instant,
    heard: Instant,
    panel_started: bool,
    /// the sequencer was in a start, idle or running at the last look
    supply_up: bool,
    /// the sequencer refused the output (OUTPUT_REFUSED), logged
    output_refused: bool,
    power_off_at: Option<Instant>,
    power_settled_at: Option<Instant>,
    save_at: Option<Instant>,
    saved: String,
    streaming: bool,
    stream_lost: u32,
    stream_end: &'static str,
}

pub struct ClientGuard {
    scope: Arc<Scope>,
    /// the connection's number, for handle_command
    pub id: u32,
}

impl Drop for ClientGuard {
    fn drop(&mut self) {
        self.scope.clients.fetch_sub(1, Ordering::Relaxed);
        self.scope.let_go(self.id);
    }
}

/// a page fetches a long capture within this of its header, or the scope goes on
const LONG_CAPTURE_WAIT: Duration = Duration::from_secs(3);
/// and its sending takes no longer than this (512 MB at the link's speed are 5 s)
const LONG_CAPTURE_SEND: Duration = Duration::from_secs(60);

struct LongCapture {
    id: u32,
    in_ring: InRing,
    length: u32,
    taking: bool,
}

pub struct Scope {
    pub fpga: Fpga,
    /// the face panel's touch screen calibration (panel.rs)
    pub touch: Touch,
    clients: AtomicUsize,
    next_client: AtomicU32,
    pub capture: Mutex<Box<dyn Capture>>,
    state: Mutex<State>,
    names: Vec<String>,
    tx: broadcast::Sender<Out>,
    last_capture: Mutex<Option<Bytes>>,
    /// a capture left in the ring for the stream's port to send (stream.rs), until it is sent or given up
    long_capture: Mutex<Option<LongCapture>>,
    settings_file: PathBuf,
    session_file: PathBuf,
    /// what the pages compare to know that the card's software or FPGA image changed under them (main.rs)
    build: Mutex<String>,
    /// the kept registers (tunables.rs)
    pub tunables: Tunables,
    /// the measurements' scaling: the FPGA's scaler has it, the pages get it (/scaling)
    pub scaling: Scaling,
}

impl Scope {
    /// The board's start: the source names, the settings kept from before (not the gate driver supplies),
    /// everything written to the FPGA with the supplies and the DHB's control off.
    pub fn new(fpga: Fpga, mut capture: Box<dyn Capture>, settings_file: PathBuf) -> Arc<Scope> {
        let names = capture.source_names();
        let mut config = ScopeConfig::default();
        let saved = fs::read_to_string(&settings_file).unwrap_or_default();
        if let Ok(kept) = serde_json::from_str::<Value>(&saved) {
            config.apply(&kept, false);
            eprintln!("psud: kept settings from {}", settings_file.display());
        }
        // the session of before the restart
        let session_file = settings_file.with_file_name(".session.json");
        let session = Session::load(&session_file);
        let session_saved = session.to_json().to_string();
        let (tx, _) = broadcast::channel(64);
        let now = Instant::now();
        let scope = Scope {
            fpga,
            touch: Touch::default(),
            clients: AtomicUsize::new(0),
            next_client: AtomicU32::new(1),
            capture: Mutex::new(capture),
            state: Mutex::new(State {
                holder: None,
                config,
                session_save_at: None,
                session_saved,
                config_version: 0,
                armed_version: 0,
                running: session.running,
                single: false,
                force: false,
                captures: 0,
                forced: false,
                state: "stopped",
                waveform_loaded: session.waveform.as_ref().map_or(0, |(points, _)| points.len() as u32),
                levels_applied: session.levels,
                session,
                adc_at: None,
                adc_conversions: [0; ADCS],
                adc_rates: [0; ADCS],
                sdm_results: 0,
                sdm_rate: 0,
                copy_us: 0,
                send_us: 0,
                last_status: now,
                heard: now - CLIENT_SILENCE * 2,
                panel_started: false,
                supply_up: false,
                output_refused: false,
                power_off_at: None,
                power_settled_at: None,
                save_at: None,
                saved,
                streaming: false,
                stream_lost: 0,
                stream_end: "none",
            }),
            names,
            tx,
            last_capture: Mutex::new(None),
            long_capture: Mutex::new(None),
            scaling: Scaling::load(settings_file.with_file_name("scaling.json")),
            tunables: Tunables::load(settings_file.with_file_name(".tunables.json")),
            session_file,
            build: Mutex::new(String::new()),
            settings_file,
        };
        scope.scaling.apply(&scope.fpga);
        {
            let s = scope.state.lock().unwrap();
            scope.apply_hardware(&s.config);
            scope.tunables.apply(&scope.fpga);
            if let Some((points, passes)) = &s.session.waveform {
                let volts: Vec<f64> = points.iter().map(|p| p.0).collect();
                let periods: Vec<u32> = points.iter().map(|p| p.1).collect();
                scope.fpga.waveform_load(&volts, &periods, *passes);
                eprintln!("psud: the waveform of before the restart loaded again: {} points", points.len());
            }
            if s.session.running {
                eprintln!("psud: the scope runs again, as before the restart");
            }
        }
        Arc::new(scope)
    }

    /// the card's build as the pages see it (main.rs: psud, the pages' files, the FPGA image)
    pub fn set_build(&self, build: String) {
        *self.build.lock().unwrap() = build;
    }

    pub fn subscribe(&self) -> broadcast::Receiver<Out> {
        self.tx.subscribe()
    }

    /// a /ws client for as long as the guard lives (the face panel shows how many)
    pub fn client(self: &Arc<Scope>) -> ClientGuard {
        self.clients.fetch_add(1, Ordering::Relaxed);
        ClientGuard { scope: self.clone(), id: self.next_client.fetch_add(1, Ordering::Relaxed) }
    }

    /// the holder's connection ended or it released the card: the hold ends in supply_watch, with the supply down
    fn let_go(&self, client: u32) {
        if let Some(holder) = self.state.lock().unwrap().holder.as_mut()
            && holder.client == client
        {
            holder.there = false;
        }
    }

    /// a script holds the card: the stream's port turns pages away
    pub fn held(&self) -> bool {
        self.state.lock().unwrap().holder.is_some()
    }

    /// The card for one script alone. One that holds it already keeps it, unless it is gone with the supply down.
    fn hold(&self, s: &mut State, client: u32, name: &str) {
        let step = self.fpga.sequencer_state() & 0xf;
        let down = step == 0 || step == 9;
        if s.holder.as_ref().is_some_and(|h| h.client != client && (h.there || !down)) {
            return;
        }
        let name: String = name.chars().filter(|c| !c.is_control()).take(HOLDER_NAME_MAX).collect();
        let name = if name.is_empty() { "a script".to_string() } else { name };
        if s.holder.as_ref().is_none_or(|h| h.client != client) {
            eprintln!("psud: held by {name}: pages watch and can stop");
        }
        s.holder = Some(Holder { client, name, there: true });
        s.heard = Instant::now();
    }

    pub fn client_count(&self) -> usize {
        self.clients.load(Ordering::Relaxed)
    }

    fn send_all(&self, out: Out) {
        let _ = self.tx.send(out); // no pages: nobody to tell
    }

    /// Control programs into the FPGA's processor (programs.rs), then the settings' coefficients into its data
    /// again. Only with the gate drivers' supplies off.
    pub fn load_programs(&self, programs: &crate::programs::Programs) -> Result<(), String> {
        let s = self.state.lock().unwrap();
        if self.fpga.gate_power_on() != 0 {
            return Err("the gate drivers are powered: power the supply off first".into());
        }
        programs.load(&self.fpga)?;
        self.apply_hardware(&s.config);
        Ok(())
    }

    /// the settings into the FPGA's blocks (the scope's own at its next arm)
    fn apply_hardware(&self, c: &ScopeConfig) {
        let f = &self.fpga;
        f.set_adc_masks(c.adc_masks);
        f.set_adc_settle(c.adc_settle_ns);
        f.set_sdm(c.sdm_log2, c.sdm_phase);
        f.set_gate_power(c.gate_power);
        f.set_dhb_control(c.dhb_control, c.dhb_kp, c.dhb_ki, c.dhb_limit_high, c.dhb_limit_low);
        f.set_dhb_protection(c.dhb_overcurrent, c.dhb_overvoltage, c.dhb_overvoltage_readings);
        f.set_dhb_filter(c.dhb_filter);
        f.set_observer(c.observer, c.observer_l, c.observer_c, c.observer_r, c.observer_current_hz,
                       c.observer_voltage_hz);
        f.set_control(c.control, c.observer_l, c.observer_c, c.observer_r, c.control_current_hz,
                      c.control_voltage_hz, c.control_b, c.control_voltage_zero, c.control_du_hz, c.control_i_max,
                      c.control_vl_max, c.control_u_max, c.control_prefilter_hz, c.control_feedforward);
    }

    // ------------------------------------------------------------------------------------------- messages

    pub fn hello(&self) -> String {
        let max_length = self.capture.lock().unwrap().max_length();
        let s = self.state.lock().unwrap();
        let mut hello = json!({
            "type": "hello",
            "config_version": s.config_version,
            "config": s.config.to_json(),
            "source_names": self.names,
            "clock_hz": CLOCK_HZ,
            "max_length": max_length,
            "build": *self.build.lock().unwrap(),
            // what psud took up again at its start, for the pages' fields (Session)
            "session": s.session.to_json(),
        });
        hello["waveform"] = json!({"capacity": self.fpga.waveform_points()});
        hello.to_string()
    }

    /// The capture `id` left in the ring, for sending: the scope is not armed again until capture_sent.
    pub fn take_long_capture(&self, id: u32) -> Option<(InRing, u32)> {
        let mut long = self.long_capture.lock().unwrap();
        match long.as_mut() {
            Some(l) if l.id == id && !l.taking => {
                l.taking = true;
                Some((l.in_ring, l.length))
            }
            _ => None,
        }
    }

    pub fn long_capture_sent(&self) {
        *self.long_capture.lock().unwrap() = None;
    }

    /// The scope's loop after a capture left in the ring: until it has been sent, nobody has come for it for
    /// LONG_CAPTURE_WAIT, or its sending has taken LONG_CAPTURE_SEND.
    fn wait_for_long_capture(&self) {
        let published = Instant::now();
        loop {
            {
                let mut long = self.long_capture.lock().unwrap();
                let give_up = match long.as_ref() {
                    None => return,
                    Some(l) if l.taking => published.elapsed() > LONG_CAPTURE_SEND,
                    Some(_) => published.elapsed() > LONG_CAPTURE_WAIT,
                };
                if give_up {
                    *long = None;
                    return;
                }
            }
            thread::sleep(Duration::from_millis(5));
        }
    }

    pub fn last_capture(&self) -> Option<Bytes> {
        self.last_capture.lock().unwrap().clone()
    }

    fn broadcast_config(&self) {
        let message = {
            let s = self.state.lock().unwrap();
            json!({"type": "config", "version": s.config_version, "config": s.config.to_json()}).to_string()
        };
        self.send_all(Out::Text(message.into()));
    }

    /// The supply's state as the pages' banner shows it: starting (the sequencer bringing up the supplies, the
    /// boost, the DHB), idle (all up, the output off), running (the output on, or a test's run), stopping, off
    /// discharging (the secondary DC link, by the output bridge's losses), off
    /// (the gate driver supplies off), tripped (the DHB's protection), stopped (supplies on, nothing switching).
    pub fn supply_state(&self) -> &'static str {
        let f = &self.fpga;
        let sequencer = f.sequencer_state();
        if sequencer & SEQUENCER_DISCHARGE != 0 {
            return "discharging";
        }
        match sequencer & 0xf {
            1..=5 | 10..=12 => return "starting",
            6 => return "idle",
            7 | 8 => return "running",
            9 => return "stopping",
            _ => {}
        }
        if f.gate_power_on() == 0 {
            "off"
        } else if f.dhb_trips() != 0 {
            "tripped"
        } else if f.dhb_status() & 3 != 0 || f.output_status() & 5 != 0 || f.boost_state()[0] & 1 != 0 {
            "running"
        } else {
            "stopped"
        }
    }

    pub fn broadcast_status(&self) {
        let f = &self.fpga;
        let mut s = self.state.lock().unwrap();
        let now = Instant::now();
        s.last_status = now;
        if s.adc_at.is_none_or(|at| now - at >= Duration::from_millis(500)) {
            let ms = s.adc_at.map(|at| (now - at).as_millis() as u64).unwrap_or(0);
            for a in 0..ADCS {
                let conversions = f.adc_conversions(a);
                s.adc_rates[a] = if ms == 0 { 0 } else {
                    (conversions.wrapping_sub(s.adc_conversions[a]) as u64 * 1000 / ms) as u32
                };
                s.adc_conversions[a] = conversions;
            }
            let results = f.sdm_results();
            s.sdm_rate = if ms == 0 { 0 } else { (results.wrapping_sub(s.sdm_results) as u64 * 1000 / ms) as u32 };
            s.sdm_results = results;
            s.adc_at = Some(now);
        }
        let boost = f.boost_state();
        let touch = f.touch_state();
        let pixels = self.touch.pixels(touch).unwrap_or((-1, -1));
        let message = json!({
            "type": "status",
            "state": s.state,
            "captures": s.captures,
            "forced": s.forced,
            "error": "",
            "running": s.running,
            "lost_words": s.stream_lost,
            "pacing": 0,
            "adc_rates": s.adc_rates,
            "sdm_rate": s.sdm_rate,
            "gate_power_on": f.gate_power_on(),
            "capture_us": s.copy_us,
            "send_us": s.send_us,
            "dhb": [f.dhb_status(), f.dhb_periods(), f.dhb_run_periods()],
            "dc_links": [f.scaled(fpga::SCALER_PRI_VDC_IN), f.scaled(fpga::SCALER_SEC_VDC_OUT)],
            "dhb_control": [f.dhb_command(), f.dhb_phase(), f.dhb_updates()],
            "dhb_trip": [f.dhb_trips(), f.dhb_trip_current(), f.dhb_trip_voltage()],
            "dhb_filtered": [f.dhb_filtered(false), f.dhb_filtered(true)],
            "output": [f.output_status(), f.output_periods()],
            "observer": [f.observer(0), f.observer(1), f.observer(2), f.observer(3), f.observer_steps()],
            "control": [f.control(0), f.control(1), f.control(2), f.control(3), f.control_flags(), f.control_steps()],
            "waveform": [s.waveform_loaded, f.waveform_status()],
            "boost": [boost[0], f.boost_value(0), f.boost_value(1), f.boost_value(2), f.boost_value(3),
                      f.boost_value(4), f.boost_value(5), f.boost_value(6), boost[1]],
            // touch_reader's state, the touch in pixels through the face panel's calibration (none: -1)
            "touch": [touch[0], touch[1], touch[2], touch[3], pixels.0, pixels.1, self.touch.calibrating() as u32,
                      f.touch_presses()],
            "supply": self.supply_state(),
            "gate_power": s.config.gate_power,
            "sequencer": f.sequencer_state(),
            "can_discharge": f.can_discharge(),
            "held": s.holder.as_ref().map(|h| h.name.as_str()),
            "stream_end": s.stream_end,
            "armed_version": s.armed_version,
        });
        drop(s);
        self.send_all(Out::Text(message.to_string().into()));
    }

    // ------------------------------------------------------------------------------------------- the supply

    /// everything switching stopped, the supplies left on: the sequencer's stop and the same directly for a
    /// run the sequencer did not start
    fn supply_stop(&self) {
        let f = &self.fpga;
        f.sequencer_stop();
        f.output_stop();
        f.boost_stop();
        if f.output_status() & 5 == 0 {
            f.dhb_stop();
        }
    }

    /// the precharge's margin in the primary DC link's ADC counts (the FPGA compares the two links' counts, the
    /// same scaling for both), from volts by the scaling
    fn dhb_margin_counts(&self, volts: f64) -> u32 {
        let (_, per_unit) = self.scaling.of("pri 1 vdc_in");
        (volts * per_unit.abs()).round().clamp(0.0, 1000.0) as u32
    }

    /// start from off or stopped: the boost and the DHB's control set up, then the sequencer brings up the
    /// supplies, the boost to its reference, the DHB: idle, the output off
    fn supply_run(&self, s: &mut State) {
        let state = self.supply_state();
        if state != "stopped" && state != "off" {
            eprintln!("psud: start refused: the supply is {state}");
            return;
        }
        let f = &self.fpga;
        f.boost_set(1, s.config.boost_v_ref);
        f.boost_set(7, s.config.boost_d_max);
        f.boost_set(8, s.config.boost_limit);
        s.config.dhb_control = true;
        let c = &s.config;
        f.set_dhb_control(true, c.dhb_kp, c.dhb_ki, c.dhb_limit_high, c.dhb_limit_low);
        f.dhb_prepare(75000, 40, 124, SUPPLY_DHB_RUN_MS * 160, true);
        f.dhb_margin(self.dhb_margin_counts(c.dhb_margin));
        s.power_off_at = None;
        s.config.gate_power = 0x3f;
        f.set_gate_power(0x3f);
        eprintln!("psud: start: the gate driver supplies, the boost to {:.1} V, then the DHB", s.config.boost_v_ref);
        f.sequencer_start();
    }

    /// The secondary DC link discharged: the FPGA's sequencer stops what is up, then the output bridge switches with
    /// 0 V out until its losses have the link down, the output relay closed. It ends by itself, with nobody there
    /// too; the supplies are on after it only if they were before.
    fn supply_discharge(&self, s: &mut State) {
        let state = self.supply_state();
        if !self.fpga.can_discharge() {
            eprintln!("psud: discharge refused: this FPGA image does not have it");
            return;
        }
        if !matches!(state, "off" | "stopped" | "tripped" | "idle" | "running") {
            eprintln!("psud: discharge refused: the supply is {state}");
            return;
        }
        eprintln!("psud: the secondary DC link's discharge from {:.1} V", self.fpga.scaled(fpga::SCALER_SEC_VDC_OUT));
        if self.fpga.sequencer_state() & 0xf == 0 {
            self.supply_stop(); // a test's run that the sequencer did not start
        }
        s.power_off_at = None;
        self.fpga.sequencer_discharge();
    }

    /// the output on from idle, in closed loop on the loaded waveform (none loaded: 0 V held)
    fn output_on(&self, s: &mut State) {
        let state = self.supply_state();
        if state != "idle" {
            eprintln!("psud: output on refused: the supply is {state}, not idle");
            return;
        }
        if s.waveform_loaded == 0 {
            self.fpga.waveform_load(&[0.0], &[40], 0);
            s.waveform_loaded = 1;
        }
        self.levels_from_zero(s);
        self.fpga.output_waveform_prepare(0);
        self.fpga.sequencer_output_on();
    }

    // the face panel's levels (levels.rs)

    pub fn levels(&self) -> Levels {
        self.state.lock().unwrap().session.levels
    }

    /// a waveform other than the levels' is on the output, or armed
    fn output_not_levels(&self, s: &State) -> bool {
        !s.session.levels_loaded && self.fpga.output_status() & 5 != 0
    }

    /// the same for the face panel to show
    pub fn output_by_a_page(&self) -> bool {
        self.output_not_levels(&self.state.lock().unwrap())
    }

    /// The output's shape and levels from the face panel, limited, and their waveform the loaded one in place of a
    /// page's: the next output on starts it, and with it running already the output goes to the new levels
    /// (levels_step). Not done, with why in the panel's 24 columns: a level raised over the peak's limit, anything
    /// while a script holds the card or another waveform runs, and another shape while the output is on.
    pub fn set_levels(&self, levels: Levels) -> Result<(), &'static str> {
        let mut s = self.state.lock().unwrap();
        if s.holder.is_some() {
            return Err("a script has the card");
        }
        if self.output_not_levels(&s) {
            return Err("a page's waveform is on");
        }
        let on = self.fpga.output_status() & 5 != 0;
        if on && levels.shape != s.session.levels.shape {
            return Err("output off first");
        }
        let limited = levels.limited(s.config.control_u_max);
        // (one level raised never takes from the other; a shape or a limit changed since does)
        if limited != levels && levels.shape == s.session.levels.shape && levels.peak() > s.session.levels.peak() {
            return Err("at the peak's limit");
        }
        let levels = limited;
        let points = levels.points();
        s.waveform_loaded = points.len() as u32;
        s.session.waveform = Some((points, 0));
        s.session.levels = levels;
        s.session.levels_loaded = true;
        self.levels_from_zero(&mut s);
        s.session_save_at = Some(Instant::now() + Duration::from_secs(2));
        Ok(())
    }

    fn load_points(&self, points: &[(f64, u32)]) {
        let (volts, periods): (Vec<f64>, Vec<u32>) = points.iter().copied().unzip();
        self.fpga.waveform_load(&volts, &periods, 0);
    }

    /// with the output off: the levels' waveform, if it is the loaded one, will begin at 0 V
    fn levels_from_zero(&self, s: &mut State) {
        if s.session.levels_loaded && self.fpga.output_status() & 5 == 0 {
            s.levels_applied = s.session.levels.zero();
            self.load_points(&s.levels_applied.points());
        }
    }

    /// The housekeeping's, every 20 ms: the levels' waveform, while it runs, a step nearer to the levels set. The table is
    /// written under the player: each point is written whole, so the output goes over to the new points within a cycle.
    fn levels_step(&self, s: &mut State) {
        if !s.session.levels_loaded || s.levels_applied == s.session.levels || self.fpga.output_status() & 1 == 0 {
            return;
        }
        s.levels_applied = s.levels_applied.toward(s.session.levels);
        self.load_points(&s.levels_applied.points());
    }

    /// The housekeeping's look at the supply, every WATCHDOG_KICK: the FPGA's watchdogs kicked while someone is
    /// there (a page or a script heard from within CLIENT_SILENCE, or the panel's START until the supply stops);
    /// with nobody there and the sequencer up the supply is stopped here, a second before the boost's watchdog
    /// would end it (the sequencer's reason 7), and the log says so. A run that ended for a reason of the
    /// sequencer's own is logged too.
    fn supply_watch(&self, s: &mut State, now: Instant) {
        let sequencer = self.fpga.sequencer_state();
        let step = sequencer & 0xf;
        if step == 0 || step == 9 {
            s.panel_started = false;
        }
        // (a discharge needs nobody there and ends by itself: logged as a run, never stopped here)
        let discharging = sequencer & SEQUENCER_DISCHARGE != 0;
        let up = discharging || matches!(step, 1..=8 | 10..=14);
        let reason = sequencer >> 12 & 0xf;
        let refused = reason == OUTPUT_REFUSED;
        if refused && !s.output_refused {
            eprintln!("psud: {}", start_ended(reason).unwrap_or_default());
        }
        s.output_refused = refused;
        if s.supply_up && !up && !refused {
            if let Some(why) = start_ended(reason) {
                eprintln!("psud: the supply's run ended: {why}");
            }
        }
        s.supply_up = up;
        if !up && s.holder.as_ref().is_some_and(|h| !h.there) && now.saturating_duration_since(s.heard) >= HOLD_AFTER {
            s.holder = None;
        }
        if now - s.heard < CLIENT_SILENCE || s.panel_started {
            self.fpga.output_kick();
            self.fpga.boost_kick();
        } else if up && !discharging {
            eprintln!(
                "psud: nothing heard from a page or a script for {} s with the supply up: stopped",
                CLIENT_SILENCE.as_secs()
            );
            self.supply_stop();
            s.supply_up = false;
        }
    }

    fn supply_power(&self, s: &mut State, on: bool) {
        if on {
            s.power_off_at = None;
            s.config.gate_power = 0x3f;
            self.fpga.set_gate_power(0x3f);
            // the trip latched while the supplies were off cleared once they are up
            s.power_settled_at = Some(Instant::now() + Duration::from_millis(500));
        } else {
            self.supply_stop();
            self.fpga.sequencer_power_off();
            s.power_off_at = Some(Instant::now() + Duration::from_millis(100));
        }
    }

    // ------------------------------------------------------------------------------------------- commands

    /// a page's or a script's message, `client` its connection (ClientGuard)
    pub fn handle_command(&self, client: u32, text: &str) {
        let Ok(message) = serde_json::from_str::<Value>(text) else { return };
        let kind = message.get("type").and_then(Value::as_str).unwrap_or("");
        let number = |key: &str, default: f64| message.get(key).and_then(Value::as_f64).unwrap_or(default);
        let mut configured = false;
        let mut s = self.state.lock().unwrap();
        match kind {
            "hold" => {
                self.hold(&mut s, client, message.get("name").and_then(Value::as_str).unwrap_or(""));
                drop(s);
                self.broadcast_status();
                return;
            }
            "release" => {
                drop(s);
                self.let_go(client);
                return;
            }
            _ => {}
        }
        if s.holder.as_ref().is_none_or(|h| h.client == client && h.there) {
            s.heard = Instant::now();
        } else if !is_a_stop(kind, &message) {
            drop(s);
            match kind {
                "heartbeat" => {}
                // the page has shown its own change already: the card's settings to it again
                "config" => self.broadcast_config(),
                _ => self.broadcast_status(),
            }
            return;
        }
        if kind == "heartbeat" {
            return; // a page still there
        }
        let f = &self.fpga;
        let session_before = s.session.clone();
        if matches!(kind, "dhb_test" | "output_test" | "waveform_run")
            && let Some(parameters) = message.as_object()
        {
            let mut parameters = parameters.clone();
            parameters.remove("type");
            s.session.tests.insert(kind.to_string(), Value::Object(parameters));
        }
        match kind {
            "config" => {
                let before = s.config.clone();
                s.config.apply(&message, true);
                if s.config != before {
                    s.config_version = s.config_version.wrapping_add(1);
                    configured = true;
                    s.save_at = Some(Instant::now() + Duration::from_secs(2));
                    self.apply_hardware(&s.config);
                }
            }
            "run" => {
                s.running = true;
                s.single = false;
                s.session.running = true;
            }
            "single" => {
                s.running = true;
                s.single = true;
                s.session.running = false;
            }
            "stop" => {
                s.running = false;
                s.state = "stopped";
                s.session.running = false;
            }
            "force" => s.force = true,
            "dhb_test" => {
                f.dhb_margin(self.dhb_margin_counts(s.config.dhb_margin));
                f.dhb_test(number("periods", 3000.0) as u32, number("pulse", 40.0) as u32,
                                     number("ramp", 0.0) as u32, number("run", 0.0) as u32,
                                     number("invert", 1.0) != 0.0) // inverted unless told: this transformer's winding
            }
            "waveform_load" => {
                let passes = number("passes", 1.0).max(0.0) as u32;
                let (mut volts, mut periods) = (Vec::new(), Vec::new());
                if let Some(points) = message.get("points").and_then(Value::as_array) {
                    for point in points.iter().take(f.waveform_points() as usize) {
                        let (Some(v), Some(n)) = (point.get(0).and_then(Value::as_f64),
                                                  point.get(1).and_then(Value::as_f64)) else { break };
                        volts.push(v.clamp(-450.0, 450.0));
                        periods.push(n.clamp(1.0, 4.0e9) as u32);
                    }
                }
                if !volts.is_empty() {
                    f.waveform_load(&volts, &periods, passes);
                }
                s.waveform_loaded = volts.len() as u32;
                s.session.levels_loaded = false;
                s.session.waveform = (!volts.is_empty())
                    .then(|| (volts.iter().copied().zip(periods.iter().copied()).collect(), passes));
            }
            "waveform_run" => {
                self.levels_from_zero(&mut s);
                f.output_waveform_test(number("periods", 4000.0).clamp(0.0, 1073741824.0) as u32)
            }
            "boost_start" | "boost_set" => {
                // each given setting limited; the prefilter follows the PI's zero (ki / kp) when the gains are
                // given without it
                const SETTINGS: [(&str, u32, f64, f64); 7] = [
                    ("v_ref", 1, 0.0, 400.0), ("kp", 2, 0.0, 0.1), ("ki", 3, 0.0, 0.001), ("d_max", 7, 0.0, 0.4),
                    ("limit", 8, 0.0, 450.0), ("ramp", 16, 0.0, 10.0), ("prefilter", 19, 0.0, 1.0),
                ];
                let (mut gains, mut prefilter) = (false, false);
                for (name, register, low, high) in SETTINGS {
                    if let Some(v) = message.get(name).and_then(Value::as_f64) {
                        f.boost_set(register, v.clamp(low, high));
                        gains |= register == 2 || register == 3;
                        prefilter |= register == 19;
                    }
                }
                if gains && !prefilter {
                    let (kp, ki) = (f.boost_gain(2), f.boost_gain(3));
                    f.boost_set(19, if kp > 0.0 { (ki / kp).clamp(0.0, 1.0) } else { 1.0 });
                }
                if kind == "boost_start" {
                    f.boost_start();
                }
            }
            "boost_stop" => f.boost_stop(),
            "waveform_stop" | "output_stop" => f.output_stop(),
            "output_test" => {
                let periods = number("periods", 2200.0) as u32;
                match message.get("mode").and_then(Value::as_str) {
                    Some("control") => f.output_control_test(number("amplitude", 20.0).clamp(-400.0, 400.0),
                                                             number("half", 200.0) as u32, periods),
                    Some("voltage") => f.output_voltage_test(number("before", 0.5).clamp(-450.0, 450.0),
                                                             number("after", 0.5).clamp(-450.0, 450.0),
                                                             number("step", 1100.0) as u32, periods),
                    _ => f.output_test(number("before", 0.5).clamp(0.0, 1.0), number("after", 0.5).clamp(0.0, 1.0),
                                       number("step", 1100.0) as u32, periods),
                }
            }
            "supply_power" => self.supply_power(&mut s, number("on", 0.0) != 0.0),
            "output_on" => self.output_on(&mut s),
            "output_off" => f.sequencer_output_off(),
            "supply_run" => self.supply_run(&mut s),
            "supply_discharge" => self.supply_discharge(&mut s),
            "supply_stop" => {
                if s.supply_up {
                    eprintln!("psud: stopped by a page or a script");
                }
                self.supply_stop()
            }
            "dhb_clear_trip" => f.dhb_clear_trips(),
            "dhb_stop" => f.dhb_stop(),
            "touch_calibrate" => self.touch.request_calibration(),
            _ => {}
        }
        if s.session != session_before {
            s.session_save_at = Some(Instant::now() + Duration::from_millis(300));
        }
        drop(s);
        if configured {
            self.broadcast_config();
        }
        self.broadcast_status();
    }

    /// the face panel's buttons (START, OUTPUT on and off)
    pub fn panel_command(&self, kind: &str) {
        let mut s = self.state.lock().unwrap();
        // (START would also keep the supply up behind a script that died)
        let held = s.holder.is_some();
        match kind {
            "supply_run" | "output_on" if held => eprintln!("psud: the face panel's {kind} not done: a script holds the card"),
            "supply_run" => {
                self.supply_run(&mut s);
                if self.fpga.sequencer_state() & 0xf != 0 {
                    s.panel_started = true;
                }
            }
            "output_on" => self.output_on(&mut s),
            "output_off" => self.fpga.sequencer_output_off(),
            _ => {}
        }
        drop(s);
        self.broadcast_status();
    }

    // ------------------------------------------------------------------------------------------- the stream

    pub fn config(&self) -> ScopeConfig {
        self.state.lock().unwrap().config.clone()
    }

    pub fn set_streaming(&self, streaming: bool, end: Option<&'static str>) {
        let mut s = self.state.lock().unwrap();
        s.streaming = streaming;
        if let Some(end) = end {
            s.stream_end = end;
        }
    }

    pub fn stream_overrun(&self) {
        self.state.lock().unwrap().stream_lost += 1;
    }

    // ------------------------------------------------------------------------------------------- threads

    pub fn start_threads(self: &Arc<Scope>) {
        let scope = self.clone();
        thread::Builder::new().name("acquisition".into()).spawn(move || scope.acquisition()).unwrap();
        let scope = self.clone();
        thread::Builder::new().name("housekeeping".into()).spawn(move || scope.housekeeping()).unwrap();
    }

    fn housekeeping(&self) {
        let mut last_kick = Instant::now();
        loop {
            thread::sleep(Duration::from_millis(20));
            let now = Instant::now();
            let (status_due, save, save_session) = {
                let mut s = self.state.lock().unwrap();
                if now - last_kick >= WATCHDOG_KICK {
                    last_kick = now;
                    self.supply_watch(&mut s, now);
                }
                self.levels_step(&mut s);
                if s.power_off_at.is_some_and(|at| now >= at) {
                    s.power_off_at = None;
                    s.config.gate_power = 0;
                    self.fpga.set_gate_power(0);
                }
                if s.power_settled_at.is_some_and(|at| now >= at) {
                    s.power_settled_at = None;
                    if self.fpga.gate_power_on() == 0x3f {
                        self.fpga.dhb_clear_trips();
                    }
                }
                let save = if s.save_at.is_some_and(|at| now >= at) {
                    s.save_at = None;
                    let text = s.config.to_json().to_string();
                    if text != s.saved { Some(text) } else { None }
                } else {
                    None
                };
                let save_session = if s.session_save_at.is_some_and(|at| now >= at) {
                    s.session_save_at = None;
                    let text = s.session.to_json().to_string();
                    if text != s.session_saved { Some(text) } else { None }
                } else {
                    None
                };
                (now - s.last_status >= STATUS_IDLE, save, save_session)
            };
            if let Some(text) = save {
                self.save_settings(text);
            }
            if let Some(text) = save_session {
                self.write_session(text);
            }
            if status_due {
                self.broadcast_status();
            }
        }
    }

    fn write_session(&self, text: String) {
        let new = self.session_file.with_extension("json.new");
        match fs::write(&new, &text).and_then(|_| fs::rename(&new, &self.session_file)) {
            Ok(()) => self.state.lock().unwrap().session_saved = text,
            Err(e) => eprintln!("psud: the session not kept: {e}"),
        }
    }

    /// The session written now if it has changed: before a restart psud itself asks for (an update's), which
    /// would not wait for the housekeeping's turn.
    pub fn flush_session(&self) {
        let text = {
            let mut s = self.state.lock().unwrap();
            s.session_save_at = None;
            let text = s.session.to_json().to_string();
            (text != s.session_saved).then_some(text)
        };
        if let Some(text) = text {
            self.write_session(text);
        }
    }

    fn save_settings(&self, text: String) {
        let new = self.settings_file.with_extension("json.new");
        let result = fs::write(&new, &text).and_then(|_| fs::rename(&new, &self.settings_file));
        match result {
            Ok(()) => self.state.lock().unwrap().saved = text,
            Err(e) => eprintln!("psud: settings not kept: {e}"),
        }
    }

    /// sleeps up to `wait`, back early when the settings change, the scope stops or a force comes
    fn wait_unless_changed(&self, wait: Duration, version: u32) {
        let until = Instant::now() + wait;
        loop {
            let now = Instant::now();
            {
                let s = self.state.lock().unwrap();
                if now >= until || s.config_version != version || !s.running || s.force {
                    return;
                }
            }
            thread::sleep(WAIT_SLICE.min(until - now));
        }
    }

    fn acquisition(&self) {
        let mut last_publish = Instant::now() - Duration::from_secs(1);
        loop {
            let (config, version, running, streaming) = {
                let mut s = self.state.lock().unwrap();
                if s.streaming && s.state != "streaming" {
                    s.state = "streaming";
                } else if !s.streaming && s.state == "streaming" {
                    s.state = if s.running { "waiting" } else { "stopped" };
                }
                (s.config.clone(), s.config_version, s.running, s.streaming)
            };
            if streaming || !running {
                thread::sleep(Duration::from_millis(50));
                continue;
            }
            // a capture takes at least its record time, the display needs no more; new settings end the wait
            let record = Duration::from_secs_f64(config.length as f64 * (config.divider as f64 + 1.0) / CLOCK_HZ);
            let next = last_publish + DISPLAY_INTERVAL.max(record);
            if let Some(wait) = next.checked_duration_since(Instant::now()) {
                self.wait_unless_changed(wait, version);
            }
            let (config, version) = {
                let mut s = self.state.lock().unwrap();
                s.state = "waiting";
                (s.config.clone(), s.config_version)
            };
            let armed = Instant::now();
            let started = Instant::now();
            let result = loop {
                let force = {
                    let mut s = self.state.lock().unwrap();
                    let force = s.force
                        || (config.mode == Mode::Auto
                            && armed.elapsed() > Duration::from_millis(100).max(record * 2));
                    s.force = false;
                    force
                };
                let result = self.capture.lock().unwrap().run(&config, force);
                let (still_running, changed) = {
                    let mut s = self.state.lock().unwrap();
                    let announce = !matches!(result, Err(NotYet::Busy)) && s.armed_version != version;
                    if announce {
                        s.armed_version = version; // a script waits for this before it starts what it captures
                    }
                    let state = (s.running, s.config_version != version);
                    drop(s);
                    if announce {
                        self.broadcast_status();
                    }
                    state
                };
                if result.is_ok() || matches!(result, Err(NotYet::Busy)) || !still_running || changed {
                    break result;
                }
                self.wait_unless_changed(Duration::from_millis(10).max(record / 4), version);
            };
            let Ok(captured) = result else { continue };
            let copy_us = started.elapsed().as_micros() as u32;

            let header = {
                let mut s = self.state.lock().unwrap();
                if s.config_version != version {
                    continue; // taken with settings that no longer apply
                }
                s.captures = s.captures.wrapping_add(1);
                s.forced = captured.forced;
                s.state = "done";
                if s.single {
                    s.running = false;
                    s.state = "stopped";
                }
                json!({
                    "type": "capture",
                    "channels": CHANNELS,
                    "length": captured.length,
                    "pre": captured.pre,
                    "sample_rate": CLOCK_HZ / (config.divider as f64 + 1.0),
                    "sources": config.sources,
                    "forced": captured.forced,
                    "capture": s.captures,
                    "trigger_channel": config.trigger_channel,
                    "trigger_level": config.trigger_level,
                    "lost": captured.lost,
                    "download": captured.in_ring.is_some(),
                })
                .to_string()
            };
            let sent = Instant::now();
            let message = capture_message(&header, &captured.samples);
            match captured.in_ring {
                // a long capture: its header to the pages, which fetch the samples from the stream's port; the
                // ring is theirs until then (a client coming later gets no stale header)
                Some(in_ring) => {
                    let id = serde_json::from_str::<Value>(&header).ok().and_then(|h| h["capture"].as_u64()).unwrap_or(0);
                    *self.long_capture.lock().unwrap() =
                        Some(LongCapture { id: id as u32, in_ring, length: captured.length, taking: false });
                    *self.last_capture.lock().unwrap() = None;
                    self.send_all(Out::Binary(message));
                    self.wait_for_long_capture();
                }
                None => {
                    *self.last_capture.lock().unwrap() = Some(message.clone());
                    self.send_all(Out::Binary(message));
                }
            }
            {
                let mut s = self.state.lock().unwrap();
                s.copy_us = copy_us;
                s.send_us = sent.elapsed().as_micros() as u32;
            }
            last_publish = Instant::now();
            self.broadcast_status();
        }
    }
}

/// u32 header length, the JSON header padded with spaces (to HEADER_MAX, so the samples are aligned), the
/// samples little endian
pub fn capture_message(header: &str, samples: &[i16]) -> Bytes {
    let header_len = header.len().max(HEADER_MAX).next_multiple_of(4);
    let mut message = Vec::with_capacity(4 + header_len + 2 * samples.len());
    message.extend_from_slice(&(header_len as u32).to_le_bytes());
    message.extend_from_slice(header.as_bytes());
    message.resize(4 + header_len, b' ');
    for s in samples {
        message.extend_from_slice(&s.to_le_bytes());
    }
    Bytes::from(message)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::bus::{RegisterBus, SimBus};
    use crate::capture::SimCapture;

    fn scope() -> Arc<Scope> {
        let dir = std::env::temp_dir().join(format!("psud-test-{}-{:?}", std::process::id(), thread::current().id()));
        fs::create_dir_all(&dir).unwrap();
        let bus = Arc::new(SimBus::default());
        Scope::new(Fpga::new(bus), Box::new(SimCapture::default()), dir.join(".scope_settings.json"))
    }

    #[test]
    fn a_capture_message_is_header_then_samples() {
        let m = capture_message("{\"type\":\"capture\"}", &[1, -2]);
        let len = u32::from_le_bytes(m[..4].try_into().unwrap()) as usize;
        assert_eq!(len, HEADER_MAX);
        let header: Value = serde_json::from_slice(&m[4..4 + len]).unwrap();
        assert_eq!(header["type"], "capture");
        assert_eq!(&m[4 + len..], &[1, 0, 0xfe, 0xff]);
    }

    #[test]
    fn a_restart_takes_up_the_session() {
        let dir = std::env::temp_dir().join(format!("psud-session-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let start = || {
            let bus = Arc::new(SimBus::default());
            let scope = Scope::new(Fpga::new(bus.clone()), Box::new(SimCapture::default()),
                                   dir.join(".scope_settings.json"));
            (scope, bus)
        };
        let (scope, _) = start();
        let hello: Value = serde_json::from_str(&scope.hello()).unwrap();
        assert_eq!(hello["session"]["running"], false);
        assert_eq!(hello["session"]["waveform"], Value::Null);
        scope.handle_command(0, r#"{"type":"run"}"#);
        scope.handle_command(0, r#"{"type":"waveform_load","points":[[10.5,40],[-10.5,40]],"passes":3}"#);
        scope.handle_command(0, r#"{"type":"output_test","mode":"voltage","before":0,"after":20,"step":1100,"periods":2200}"#);
        scope.flush_session();

        let (scope, bus) = start();
        let hello: Value = serde_json::from_str(&scope.hello()).unwrap();
        assert_eq!(hello["session"]["running"], true);
        assert_eq!(hello["session"]["waveform"]["points"][1][0], -10.5);
        assert_eq!(hello["session"]["waveform"]["passes"], 3);
        assert_eq!(hello["session"]["tests"]["output_test"]["after"], 20);
        {
            let s = scope.state.lock().unwrap();
            assert!(s.running);
            assert_eq!(s.waveform_loaded, 2);
        }
        assert_eq!(bus.read(760), 0, "the gate driver supplies stay off");
        assert_eq!(scope.supply_state(), "off");
        // stopped: the next start stays stopped
        scope.handle_command(0, r#"{"type":"stop"}"#);
        scope.flush_session();
        let (scope, _) = start();
        assert!(!scope.state.lock().unwrap().running);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn hello_has_the_settings_and_the_names() {
        let hello: Value = serde_json::from_str(&scope().hello()).unwrap();
        assert_eq!(hello["type"], "hello");
        assert_eq!(hello["config"]["divider"], 124);
        assert_eq!(hello["source_names"][0], "sine");
        assert_eq!(hello["source_names"].as_array().unwrap().len(), 64);
    }

    #[test]
    fn a_config_command_is_broadcast_and_reaches_the_fpga() {
        let scope = scope();
        let mut rx = scope.subscribe();
        scope.handle_command(0, r#"{"type":"config","config":{"adc_masks":[3,5],"gate_power":1}}"#);
        let Out::Text(config) = rx.try_recv().unwrap() else { panic!() };
        let config: Value = serde_json::from_str(&config).unwrap();
        assert_eq!((config["type"].as_str(), config["version"].as_u64()), (Some("config"), Some(1)));
        let Out::Text(status) = rx.try_recv().unwrap() else { panic!() };
        assert!(status.contains("\"type\":\"status\""));
        assert_eq!(scope.fpga.read(700) >> 8 & 0xff, 3);
        assert_eq!(scope.fpga.read(760), 1);
    }

    #[test]
    fn the_supply_starts_only_from_off_or_stopped() {
        let scope = scope();
        assert_eq!(scope.supply_state(), "off");
        scope.handle_command(0, r#"{"type":"supply_run"}"#);
        assert_eq!(scope.fpga.read(1340), 1, "the sequencer started");
        assert_eq!(scope.fpga.read(760), 0x3f, "the gate driver supplies asked on");
        scope.fpga.write(1340, 6); // the sequencer at idle
        scope.handle_command(0, r#"{"type":"supply_run"}"#);
        assert_eq!(scope.fpga.read(1340), 6, "refused while idle");
    }

    #[test]
    fn the_supply_is_stopped_when_nobody_is_heard_from() {
        let scope = scope();
        let at = Instant::now();
        scope.handle_command(0, r#"{"type":"heartbeat"}"#);
        scope.fpga.write(1340, 6); // the sequencer at idle
        scope.supply_watch(&mut scope.state.lock().unwrap(), at + Duration::from_millis(2900));
        assert_eq!(scope.fpga.read(1340), 6, "left running while someone is there");
        assert_eq!((scope.fpga.read(1140 + 12), scope.fpga.read(1260 + 9)), (1, 1), "the watchdogs kicked");
        scope.supply_watch(&mut scope.state.lock().unwrap(), at + Duration::from_millis(3100));
        assert_eq!(scope.fpga.read(1340), 2, "the sequencer's stop");
        // the panel's START holds without a page
        scope.fpga.write(1340, 6);
        {
            let mut s = scope.state.lock().unwrap();
            s.panel_started = true;
            scope.supply_watch(&mut s, at + Duration::from_secs(60));
        }
        assert_eq!(scope.fpga.read(1340), 6, "the panel's start is not stopped");
        // nobody there and the supply off: nothing written
        scope.fpga.write(1340, 0);
        scope.supply_watch(&mut scope.state.lock().unwrap(), at + Duration::from_secs(60));
        assert_eq!(scope.fpga.read(1340), 0);
    }

    #[test]
    fn a_page_does_not_keep_the_supply_up_for_a_script_that_holds_the_card() {
        let scope = scope();
        let (script, page) = (scope.client(), scope.client());
        let watch = |at: Instant| scope.supply_watch(&mut scope.state.lock().unwrap(), at);
        let heard = || scope.state.lock().unwrap().heard;
        scope.handle_command(script.id, r#"{"type":"hold","name":"sine"}"#);
        assert!(scope.held());
        scope.fpga.write(1340, 6); // the sequencer at idle
        watch(heard());
        let last = heard();
        drop(script); // killed
        thread::sleep(Duration::from_millis(5));
        scope.handle_command(page.id, r#"{"type":"heartbeat"}"#);
        scope.handle_command(page.id, r#"{"type":"hold","name":"another"}"#);
        assert_eq!(heard(), last, "neither a page's heartbeat nor a hold with the supply up counts");
        watch(last + Duration::from_millis(2900));
        assert_eq!(scope.fpga.read(1340), 6);
        watch(last + Duration::from_millis(3100));
        assert_eq!(scope.fpga.read(1340), 2, "stopped with the page open");
        scope.fpga.write(1340, 9); // stopped
        watch(last + Duration::from_millis(3300));
        assert!(scope.held(), "until the watchdogs have ended what the sequencer did not start");
        watch(last + Duration::from_millis(4600));
        assert!(!scope.held());
        scope.handle_command(page.id, r#"{"type":"heartbeat"}"#);
        assert!(heard() > last, "a page counts again");
    }

    #[test]
    fn pages_can_only_stop_while_a_script_holds_the_card() {
        let scope = scope();
        let (script, page) = (scope.client(), scope.client());
        scope.handle_command(script.id, r#"{"type":"hold","name":"sine"}"#);
        scope.handle_command(page.id, r#"{"type":"hold","name":"another"}"#);
        assert_eq!(scope.state.lock().unwrap().holder.as_ref().unwrap().name, "sine");
        let before = scope.config();
        scope.handle_command(page.id, r#"{"type":"config","config":{"length":256}}"#);
        scope.handle_command(page.id, r#"{"type":"run"}"#);
        scope.handle_command(page.id, r#"{"type":"supply_run"}"#);
        scope.handle_command(page.id, r#"{"type":"supply_power","on":1}"#);
        scope.panel_command("supply_run");
        assert!(scope.config() == before && !scope.state.lock().unwrap().running);
        assert_eq!((scope.fpga.read(1340), scope.fpga.read(760)), (0, 0), "nothing started");
        scope.handle_command(script.id, r#"{"type":"config","config":{"length":256}}"#);
        assert_eq!(scope.config().length, 256, "the script's own");
        scope.fpga.write(1340, 6);
        scope.handle_command(page.id, r#"{"type":"supply_stop"}"#);
        assert_eq!(scope.fpga.read(1340), 2, "a page's stop");
        scope.fpga.write(1340, 6);
        scope.handle_command(page.id, r#"{"type":"supply_power","on":0}"#);
        assert_ne!(scope.fpga.read(1340), 6, "a page's power off");
        // the next script right after a release, with the supply down
        scope.fpga.write(1340, 0);
        scope.handle_command(script.id, r#"{"type":"release"}"#);
        scope.handle_command(page.id, r#"{"type":"hold","name":"another"}"#);
        assert_eq!(scope.state.lock().unwrap().holder.as_ref().unwrap().name, "another");
    }

    /// the voltages written to the waveform player's table by `run`, in order
    fn table_writes(scope: &Scope, log: &LogBus, run: impl FnOnce(&Scope)) -> Vec<f64> {
        log.volts.lock().unwrap().clear();
        run(scope);
        log.volts.lock().unwrap().clone()
    }

    /// registers, with the voltages written to the waveform player's table kept
    #[derive(Default)]
    struct LogBus {
        registers: SimBus,
        volts: Mutex<Vec<f64>>,
    }

    impl RegisterBus for LogBus {
        fn read(&self, register: u32) -> u32 {
            self.registers.read(register)
        }

        fn write(&self, register: u32, value: u32) {
            if register == 1203 {
                self.volts.lock().unwrap().push(fpga::from_fixed(value, 20));
            }
            self.registers.write(register, value);
        }
    }

    fn levels_scope(name: &str) -> (Arc<Scope>, Arc<LogBus>, PathBuf) {
        let dir = std::env::temp_dir().join(format!("psud-levels-{name}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let bus = Arc::new(LogBus::default());
        let scope = Scope::new(Fpga::new(bus.clone()), Box::new(SimCapture::default()), dir.join(".scope_settings.json"));
        (scope, bus, dir)
    }

    #[test]
    fn the_panels_levels_start_at_zero_and_are_approached_in_steps() {
        let (scope, bus, dir) = levels_scope("ramp");
        let dc = |v| Levels { shape: crate::levels::Shape::Dc, ac: 0.0, dc: v };
        let step = || table_writes(&scope, &bus, |s| s.levels_step(&mut s.state.lock().unwrap()));
        assert_eq!(table_writes(&scope, &bus, |s| s.set_levels(dc(5.0)).unwrap()), [0.0], "0 V while the output is off");
        assert!(step().is_empty(), "nothing while the output is off");
        scope.fpga.write(1340, 6); // idle
        assert_eq!(table_writes(&scope, &bus, |s| s.handle_command(0, r#"{"type":"output_on"}"#)), [0.0]);
        assert_eq!(scope.fpga.read(1340), 8, "the sequencer's output on");
        assert_eq!((scope.fpga.read(1200), scope.fpga.read(1201)), (1, 0), "one point, until stopped");
        assert!(step().is_empty(), "not running yet");
        scope.fpga.write(1140, 1); // running
        assert_eq!([step(), step(), step(), step()], [vec![2.0], vec![4.0], vec![5.0], vec![]]);
        // a new level while it runs, from where the output is
        assert!(table_writes(&scope, &bus, |s| s.set_levels(dc(2.0)).unwrap()).is_empty(), "no jump");
        assert_eq!([step(), step(), step()], [vec![3.0], vec![2.0], vec![]]);
        // stopped and on again: from 0 V again
        scope.fpga.write(1140, 0);
        scope.fpga.write(1340, 6);
        assert_eq!(table_writes(&scope, &bus, |s| s.panel_command("output_on")), [0.0]);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_panels_levels_leave_a_scripts_and_a_pages_output_alone() {
        use crate::levels::Shape;
        let (scope, bus, dir) = levels_scope("refused");
        let sine = Levels { shape: Shape::Sine, ac: 10.0, dc: 0.0 };
        let nothing_written = |why| {
            assert!(table_writes(&scope, &bus, |s| assert_eq!(s.set_levels(sine), Err(why))).is_empty());
            assert_eq!(scope.levels(), Levels::default());
        };
        let script = scope.client();
        scope.handle_command(script.id, r#"{"type":"hold","name":"sine"}"#);
        nothing_written("a script has the card");
        scope.handle_command(script.id, r#"{"type":"release"}"#);
        scope.state.lock().unwrap().holder = None;
        scope.handle_command(0, r#"{"type":"waveform_load","points":[[10,40]],"passes":0}"#);
        scope.fpga.write(1140, 1); // running
        assert!(scope.output_by_a_page());
        nothing_written("a page's waveform is on");
        scope.fpga.write(1140, 0);
        scope.set_levels(sine).unwrap();
        scope.fpga.write(1140, 1);
        assert!(!scope.output_by_a_page());
        assert_eq!(scope.set_levels(Levels { shape: Shape::Dc, ..sine }), Err("output off first"));
        // a page's waveform takes the table: no more steps into it
        scope.handle_command(0, r#"{"type":"waveform_load","points":[[10,40]],"passes":0}"#);
        assert!(table_writes(&scope, &bus, |s| s.levels_step(&mut s.state.lock().unwrap())).is_empty());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_panels_levels_are_limited_and_kept_over_a_restart() {
        use crate::levels::Shape;
        let (scope, _, dir) = levels_scope("kept");
        scope.handle_command(0, r#"{"type":"config","config":{"control_u_max":60}}"#);
        let sine = Levels { shape: Shape::Sine, ac: 30.0, dc: 17.0 };
        scope.set_levels(sine).unwrap();
        assert!(scope.set_levels(Levels { dc: 18.0, ..sine }).is_err(), "over the bridge's voltage limit");
        assert!(scope.set_levels(Levels { ac: 31.0, ..sine }).is_err());
        assert_eq!(scope.levels(), sine, "neither level takes from the other");
        scope.set_levels(Levels { shape: Shape::Dc, ac: 30.0, dc: 60.0 }).unwrap();
        scope.set_levels(Levels { shape: Shape::Sine, ac: 30.0, dc: 60.0 }).unwrap();
        assert_eq!(scope.levels(), Levels { shape: Shape::Sine, ac: 0.0, dc: 60.0 }, "no room for the AC level");
        scope.set_levels(Levels { shape: Shape::Dc, ac: 0.0, dc: 60.0 }).unwrap();
        scope.flush_session();
        let bus = Arc::new(LogBus::default());
        let scope = Scope::new(Fpga::new(bus.clone()), Box::new(SimCapture::default()), dir.join(".scope_settings.json"));
        assert_eq!(scope.levels(), Levels { shape: Shape::Dc, ac: 0.0, dc: 60.0 });
        scope.fpga.write(1340, 6);
        assert_eq!(table_writes(&scope, &bus, |s| s.panel_command("output_on")), [0.0], "from 0 V after a restart too");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_discharge() {
        let scope = scope();
        let discharge = || scope.handle_command(0, r#"{"type":"supply_discharge"}"#);
        discharge();
        assert_eq!(scope.fpga.read(1340), 0, "an image without it: refused");
        scope.fpga.write(1336, 1 << 7);
        for (state, done) in [(0, true), (6, true), (8, true), (4, false), (9, false)] {
            scope.fpga.write(1340, state);
            discharge();
            assert_eq!(scope.fpga.read(1340), if done { 32 } else { state }, "from the sequencer's state {state}");
        }
        // on its way: its own state, no start, no second one, and with nobody there not stopped
        for step in [9, 1, 3, 13, 14] {
            let at_work = SEQUENCER_DISCHARGE | step;
            scope.fpga.write(1340, at_work);
            assert_eq!(scope.supply_state(), "discharging");
            discharge();
            scope.handle_command(0, r#"{"type":"supply_run"}"#);
            let later = Instant::now() + Duration::from_secs(60);
            scope.supply_watch(&mut scope.state.lock().unwrap(), later);
            assert_eq!(scope.fpga.read(1340), at_work);
        }
        scope.handle_command(0, r#"{"type":"supply_stop"}"#);
        assert_eq!(scope.fpga.read(1340), 2, "a stop stops it");
        // a page's not done while a script holds the card
        let (script, page) = (scope.client(), scope.client());
        scope.fpga.write(1340, 0);
        scope.handle_command(script.id, r#"{"type":"hold","name":"sine"}"#);
        scope.handle_command(page.id, r#"{"type":"supply_discharge"}"#);
        assert_eq!(scope.fpga.read(1340), 0);
        scope.handle_command(script.id, r#"{"type":"supply_discharge"}"#);
        assert_eq!(scope.fpga.read(1340), 32, "the script's own");
    }

    #[test]
    fn why_a_run_ended() {
        assert_eq!(start_ended(0), None);
        assert_eq!(start_ended(7), Some("the boost stopped by itself (its watchdog or its overvoltage stop)"));
        assert!(start_ended(5).is_some());
        assert_eq!(start_ended(OUTPUT_REFUSED), Some("the output not started: a voltage over its relay"));
    }

    #[test]
    fn run_takes_captures() {
        let scope = scope();
        scope.start_threads();
        let mut rx = scope.subscribe();
        scope.handle_command(0, r#"{"type":"config","config":{"length":256}}"#);
        scope.handle_command(0, r#"{"type":"run"}"#);
        let deadline = Instant::now() + Duration::from_secs(5);
        while Instant::now() < deadline {
            if let Ok(Out::Binary(m)) = rx.try_recv() {
                let len = u32::from_le_bytes(m[..4].try_into().unwrap()) as usize;
                let header: Value = serde_json::from_slice(&m[4..4 + len]).unwrap();
                assert_eq!(header["length"], 256);
                assert_eq!(m.len(), 4 + len + 256 * CHANNELS * 2);
                return;
            }
            thread::sleep(Duration::from_millis(5));
        }
        panic!("no capture in 5 s");
    }
}
