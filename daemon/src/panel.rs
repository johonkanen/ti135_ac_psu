//! The face panel: its LCD (lcd_display.vhd, a screen of text) and touch screen (touch_reader.vhd), the port of
//! ti60_ac_inout_psu's panel.c.
//!
//! The screen shows the card's address, the supply's state and DC links, the last touch, and the commits psud
//! and the FPGA image were built from (the image's role after them), each on a line of its own; looked at every
//! 200 ms, a line that changed rewritten and the screen redrawn. Under the title the network, once a second: the
//! link, its speed and the /ws clients.
//!
//! The output view, by a touch on [OUTPUT] in the title's row and left by [MAIN]: the output's shape (a 50 Hz sine or
//! DC) and its levels, AC in V rms and DC, each with [-] and [+]: 1 V a touch, held repeated, 5 V each after a while.
//! The levels are Scope's (set_levels: limited, kept, refused while a script or a page's waveform has the output), and with
//! the output on it follows them. The buttons under it stay.
//!
//! The touch screen's calibration: its controller reads 0..4095 on two axes that need not be the screen's
//! (swapped, mirrored, offset), so screen pixels are an affine map of the raw readings,
//!   px = a rx + b ry + c,  py = d rx + e ry + f
//! fitted (least squares) to four touches on "+" targets near the corners. `{"type": "touch_calibrate"}` on /ws
//! starts it: each target held for half a second, then released; the fit kept in the files directory as
//! .touch_calibration (a dot file: the file list leaves it out) and read at start. No touch for 30 s gives up and
//! keeps the old calibration.
//!
//! The STOP button: lcd_display draws it (a red rectangle, its area in pixels below) and touch_reader stops the
//! power stage when it is pressed, in the FPGA alone, so it works without psud or the network. Here only its area
//! is given to touch_reader in raw readings, through the calibration (touch_reader's defaults are the panel's),
//! and a press is shown.
//!
//! START and OUT ON, lcd_display's buttons 1 and 2 left of it, are psud's: START from off or stopped starts the
//! supply as a page's Start (the boost to its reference, then the DAB: idle), OUT ON switches the output on from
//! idle and off when running; each grey when it would do nothing. In the output view it is the view's levels that go
//! on, else the waveform loaded last, the levels' or a page's. A press: the touch inside the button (through
//! the calibration: none, no buttons) in two looks 50 ms apart, then a release before the next. A start from the
//! panel keeps the watchdogs kicked until the supply is stopped (Scope::panel_command), no page needed.
//!
//! Time is counted in the panel's ticks of 50 ms.

use std::fs;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::Duration;

use crate::levels::{FREQUENCY_HZ, Levels, Shape};
use crate::scope::Scope;
use crate::update::FpgaUpdate;

pub const TITLE: &str = "Ti135 AC PSU";
pub const GIT_HASH: &str = env!("PSUD_GIT_HASH");
pub const GIT_DIRTY: bool = matches!(env!("PSUD_GIT_DIRTY").as_bytes(), b"1");

const TICK: Duration = Duration::from_millis(50);
const LINE_MAX_COLS: usize = 24;
const ROWS: u32 = 10;

const TITLE_ROW: usize = 0; // and the way to the other view
// the main view
const LINK_ROW: usize = 1;
const ADDRESS_ROW: usize = 2;
const STATE_ROW: usize = 3;
const TOUCH_ROW: usize = 4; // a press's message instead for a while
const FIRMWARE_ROW: usize = 5;
const FPGA_ROW: usize = 6;
// the output view: a row of keys, the row over it empty but for the first
const NOTE_ROW: usize = 1;
const SHAPE_ROW: usize = 2;
const AC_ROW: usize = 4;
const DC_ROW: usize = 6;
const BUTTON_ROW: usize = 8; // the buttons' labels; rows 7 and 9 kept clear under them

/// the STOP button's area, pixels, as lcd_display's defaults: x from, x to, y from, y to
const STOP_AREA: [u32; 4] = [330, 469, 236, 309];
/// START and OUT ON (lcd_display's buttons 1 and 2), pixels
const START_AREA: [u32; 4] = [10, 159, 236, 309];
const OUTPUT_AREA: [u32; 4] = [170, 319, 236, 309];
/// the views' keys, pixels: psud's alone, text on the screen, each area two rows high round its text
const VIEW_AREA: [u32; 4] = [300, 479, 0, 47];
const SINE_AREA: [u32; 4] = [100, 259, 48, 111];
const DC_SHAPE_AREA: [u32; 4] = [260, 419, 48, 111];
const AC_DOWN_AREA: [u32; 4] = [300, 389, 112, 175];
const AC_UP_AREA: [u32; 4] = [390, 479, 112, 175];
const DC_DOWN_AREA: [u32; 4] = [300, 389, 176, 231];
const DC_UP_AREA: [u32; 4] = [390, 479, 176, 231];
const MAIN_KEYS: &[(Key, [u32; 4])] =
    &[(Key::Start, START_AREA), (Key::Output, OUTPUT_AREA), (Key::View(View::Output), VIEW_AREA)];
const OUTPUT_KEYS: &[(Key, [u32; 4])] = &[
    (Key::Start, START_AREA), (Key::Output, OUTPUT_AREA), (Key::View(View::Main), VIEW_AREA),
    (Key::Shape(Shape::Sine), SINE_AREA), (Key::Shape(Shape::Dc), DC_SHAPE_AREA),
    (Key::Ac(-1.0), AC_DOWN_AREA), (Key::Ac(1.0), AC_UP_AREA),
    (Key::Dc(-1.0), DC_DOWN_AREA), (Key::Dc(1.0), DC_UP_AREA),
];
// a level's key held: again after half a second, then slower than a screen is drawn (0.3 s), so that what it does is seen
const REPEAT_AFTER: u32 = 10;
const REPEAT_EVERY: u32 = 8;
const REPEATS_FAST: u32 = 5; // after this many
const FAST: f64 = 5.0; // V each
const MESSAGE_TICKS: u64 = 100; // 5 s
const GREY: u32 = 0x404040;
const GREEN: u32 = 0x008000;
const BLUE: u32 = 0x0050C0;
const ORANGE: u32 = 0xC06000;
const WHITE: u32 = 0xFFFFFF;

/// "+" targets in text cells (col, row); one is centred on this pixel: the glyph's centre is its column 6, row 8,
/// the font 10 x 16 at twice its size
const TARGETS: [(u32, u32); 4] = [(1, 1), (22, 1), (22, 8), (1, 8)];
fn target_pixel((col, row): (u32, u32)) -> (f64, f64) {
    ((20 * col + 13) as f64, (32 * row + 17) as f64)
}
const HOLD_TICKS: u32 = 10; // held this long counts
const SETTLE: u32 = 3; // the first ticks of a touch left out
const LIFTED: u32 = 4; // untouched ticks that end a touch (the controller's touch flickers)
const GIVE_UP_TICKS: u64 = 600; // 30 s
const RESULT_TICKS: u64 = 60; // a calibration's result shown 3 s

/// The touch screen's calibration, shared with the scope's status and its /ws command.
#[derive(Default)]
pub struct Touch {
    calibration: Mutex<Option<[f64; 6]>>,
    calibrating: AtomicBool,
    requested: AtomicBool,
}

impl Touch {
    /// a touch (touch_reader's state: touched, raw x, raw y, pressure) in screen pixels, with a calibration
    pub fn pixels(&self, touch: [u32; 4]) -> Option<(i32, i32)> {
        let m = (*self.calibration.lock().unwrap())?;
        Some(apply(&m, touch[1] as f64, touch[2] as f64))
    }

    pub fn calibrating(&self) -> bool {
        self.calibrating.load(Ordering::Relaxed)
    }

    /// from anywhere: the calibration starts at the panel's next tick
    pub fn request_calibration(&self) {
        self.requested.store(true, Ordering::Relaxed);
    }

    fn get(&self) -> Option<[f64; 6]> {
        *self.calibration.lock().unwrap()
    }
}

fn apply(m: &[f64; 6], rx: f64, ry: f64) -> (i32, i32) {
    ((m[0] * rx + m[1] * ry + m[2]).round() as i32, (m[3] * rx + m[4] * ry + m[5]).round() as i32)
}

fn inside(area: [u32; 4], (x, y): (i32, i32)) -> bool {
    x >= area[0] as i32 && x <= area[1] as i32 && y >= area[2] as i32 && y <= area[3] as i32
}

/// The network as the panel shows it.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Net {
    pub address: Option<String>,
    pub link_up: bool,
    pub mbps: u32,
}

/// The card's network: its first interface other than loopback with an IPv4 address (or the first other than
/// loopback), its carrier and speed from /sys/class/net.
pub fn card_net() -> Net {
    let mut net = Net::default();
    let mut interface = None;
    // SAFETY: getifaddrs' list, walked while it lives and freed once
    unsafe {
        let mut list: *mut libc::ifaddrs = std::ptr::null_mut();
        if libc::getifaddrs(&mut list) == 0 {
            let mut p = list;
            while !p.is_null() {
                let a = &*p;
                let name = std::ffi::CStr::from_ptr(a.ifa_name).to_string_lossy().into_owned();
                if name != "lo" && !a.ifa_addr.is_null() && (*a.ifa_addr).sa_family as i32 == libc::AF_INET {
                    let sin = &*(a.ifa_addr as *const libc::sockaddr_in);
                    net.address = Some(std::net::Ipv4Addr::from(u32::from_be(sin.sin_addr.s_addr)).to_string());
                    interface = Some(name);
                    break;
                }
                p = a.ifa_next;
            }
            libc::freeifaddrs(list);
        }
    }
    let interface = interface.or_else(|| {
        let mut names: Vec<String> = fs::read_dir("/sys/class/net").ok()?
            .filter_map(|e| e.ok()?.file_name().into_string().ok())
            .filter(|n| n != "lo")
            .collect();
        names.sort();
        names.into_iter().next()
    });
    if let Some(name) = interface {
        let read = |what: &str| fs::read_to_string(format!("/sys/class/net/{name}/{what}")).unwrap_or_default();
        net.link_up = read("carrier").trim() == "1";
        net.mbps = read("speed").trim().parse::<i64>().unwrap_or(0).max(0) as u32;
    }
    net
}

#[derive(Default)]
struct Calibration {
    active: bool,
    target: usize,
    ticks: u32, // touched ticks of this target
    captured: bool, // held long enough: waiting for the release
    untouched: u32, // ticks since the touch was last seen
    sum: [f64; 2],
    samples: u32,
    raw: [[f64; 2]; 4],
    last_touch: u64,
    message_until: u64, // the result shown until then
}

#[derive(Clone, Copy, Debug, PartialEq)]
enum View {
    Main,
    Output,
}

#[derive(Clone, Copy, Debug, PartialEq)]
enum Key {
    Start,
    Output,
    View(View),
    Shape(Shape),
    /// the level's change, V
    Ac(f64),
    Dc(f64),
}

/// a touch on a key: the one touched, its looks, a release awaited
#[derive(Default)]
struct Press {
    key: Option<Key>,
    ticks: u32,
    released_awaited: bool,
    untouched: u32,
}

pub struct Panel {
    scope: Arc<Scope>,
    update: Option<Arc<FpgaUpdate>>,
    calibration_file: PathBuf,
    net: fn() -> Net,
    net_seen: Net,
    ticks: u64,
    view: View,
    shown: [String; ROWS as usize],
    presses_seen: u32,
    message: String,
    message_until: u64,
    button_colours: [Option<u32>; 2], // as last written
    press: Press,
    cal: Calibration,
}

impl Panel {
    pub fn new(scope: Arc<Scope>, update: Option<Arc<FpgaUpdate>>, calibration_file: PathBuf, net: fn() -> Net)
               -> Panel {
        let presses_seen = scope.fpga.touch_presses();
        let panel = Panel {
            scope, update, calibration_file, net,
            net_seen: Net::default(),
            ticks: 0,
            view: View::Main,
            shown: Default::default(),
            presses_seen,
            message: String::new(),
            message_until: 0,
            button_colours: [None, None],
            press: Press::default(),
            cal: Calibration::default(),
        };
        panel.load_calibration();
        panel.set_stop_area();
        panel.write_row(0, TITLE);
        panel
    }

    /// the panel's thread: a tick every 50 ms
    pub fn start(mut self) {
        // the screen from the console (the boot's messages) to the panel's own
        self.scope.fpga.lcd_console(false);
        thread::Builder::new().name("panel".into()).spawn(move || loop {
            thread::sleep(TICK);
            self.tick();
        }).unwrap();
    }

    fn cols(&self) -> usize {
        (self.scope.fpga.lcd_cols() as usize).min(LINE_MAX_COLS)
    }

    /// a row of text padded with spaces (or cut) to the screen's width
    fn padded(&self, text: &str) -> String {
        let cols = self.cols();
        let mut line: String = text.chars().take(cols).collect();
        while line.len() < cols {
            line.push(' ');
        }
        line
    }

    fn write_row(&self, row: u32, text: &str) {
        let line = self.padded(text);
        self.scope.fpga.lcd_text(row * self.cols() as u32, &line);
    }

    fn clear_screen(&mut self) {
        for row in 0..ROWS {
            self.write_row(row, "");
        }
        self.shown = Default::default(); // every line written again
    }

    /// a row of the view, written when it is not what is shown
    fn show_row(&mut self, row: usize, text: &str) -> bool {
        let line = self.padded(text);
        if line == self.shown[row] {
            return false;
        }
        self.scope.fpga.lcd_text((row * self.cols()) as u32, &line);
        self.shown[row] = line;
        true
    }

    /// the STOP button's area in raw readings: its corners through the calibration's inverse, their bounding box
    /// (the screen's axes may be the controller's swapped: a box either way)
    fn set_stop_area(&self) {
        let Some(m) = self.scope.touch.get() else { return }; // touch_reader's defaults
        let det = m[0] * m[4] - m[1] * m[3];
        if det.abs() < 1e-12 {
            return;
        }
        let [x0, x1, y0, y1] = STOP_AREA.map(|v| v as f64);
        let (mut low, mut high) = ([4095.0f64; 2], [0.0f64; 2]);
        for (x, y) in [(x0, y0), (x1, y0), (x1, y1), (x0, y1)] {
            let (px, py) = (x - m[2], y - m[5]);
            let raw = [(m[4] * px - m[1] * py) / det, (m[0] * py - m[3] * px) / det];
            for k in 0..2 {
                low[k] = low[k].min(raw[k]);
                high[k] = high[k].max(raw[k]);
            }
        }
        let clamp = |v: f64| v.round().clamp(0.0, 4095.0) as u32;
        self.scope.fpga.touch_button(clamp(low[0]), clamp(high[0]), clamp(low[1]), clamp(high[1]));
        eprintln!("psud: the STOP button: raw x {:.0}..{:.0}, y {:.0}..{:.0}", low[0], high[0], low[1], high[1]);
    }

    fn show_message(&mut self, text: &str) {
        self.message = text.to_string();
        self.message_until = self.ticks + MESSAGE_TICKS;
    }

    /// START and OUT ON as the supply's state allows; their labels; true when a colour changed
    fn show_buttons(&mut self, state: &str) -> (String, bool) {
        let can_start = state == "off" || state == "stopped";
        let colours = [if can_start { GREEN } else { GREY },
                       match state { "idle" => BLUE, "running" => ORANGE, _ => GREY }];
        let labels = format!("  START  {:<7}  STOP", if state == "running" { "OUT OFF" } else { "OUT ON" });
        if self.scope.touch.get().is_none() {
            return (labels, false); // no calibration: no buttons but STOP
        }
        let mut changed = false;
        for b in 0..2 {
            if self.button_colours[b] != Some(colours[b]) {
                self.scope.fpga.lcd_button(b as u32 + 1, if b == 0 { START_AREA } else { OUTPUT_AREA }, WHITE,
                                           colours[b]);
                self.button_colours[b] = Some(colours[b]);
                changed = true;
            }
        }
        (labels, changed)
    }

    fn fpga_line(&self) -> String {
        let version = self.scope.fpga.fpga_version();
        let role = match &self.update {
            Some(u) if u.fell_back() => " fallback",
            Some(u) => match u.role() { Some(0) => " golden", Some(1) => " app", _ => "" },
            None => "",
        };
        format!("fpga {:07x}{}{role}", version & 0x0fff_ffff, if version & 1 << 31 != 0 { "+" } else { "" })
    }

    /// the main view's rows over the buttons
    fn main_rows(&self, state: &str, rows: &mut [String; ROWS as usize]) {
        let f = &self.scope.fpga;
        let touch = f.touch_state();
        rows[TITLE_ROW] = if self.scope.touch.get().is_some() { format!("{TITLE}    [OUTPUT]") } else { TITLE.into() };
        let n = &self.net_seen;
        rows[LINK_ROW] = format!("link {} {} ws {}", if n.link_up { "up" } else { "DOWN" }, n.mbps,
                                 self.scope.client_count());
        rows[ADDRESS_ROW] = format!("IP {}", n.address.as_deref().unwrap_or("..."));
        // the supply: its state, the DC links
        let dc = (f.scaled(crate::fpga::SCALER_PRI_VDC_IN), f.scaled(crate::fpga::SCALER_SEC_VDC_OUT));
        let state = if state == "discharging" { "draining" } else { state }; // the row's 24 columns
        rows[STATE_ROW] = format!("{state:<8} {:5.1}/{:5.1} V", dc.0, dc.1);
        rows[TOUCH_ROW] = if self.ticks < self.message_until {
            self.message.clone()
        } else if touch[0] == 0 {
            "touch -".into()
        } else if let Some((x, y)) = self.scope.touch.pixels(touch) {
            format!("touch {x} {y}")
        } else {
            format!("touch raw {} {}", touch[1], touch[2])
        };
        rows[FIRMWARE_ROW] = format!("psud {GIT_HASH}{}", if GIT_DIRTY { "+" } else { "" });
        rows[FPGA_ROW] = self.fpga_line();
    }

    /// the output view's
    fn output_rows(&self, state: &str, rows: &mut [String; ROWS as usize]) {
        let levels = self.scope.levels();
        let sine = levels.shape == Shape::Sine;
        rows[TITLE_ROW] = format!("OUTPUT {state:<8}   [MAIN]");
        rows[NOTE_ROW] = if self.ticks < self.message_until {
            self.message.clone()
        } else if self.scope.output_by_a_page() {
            "a page's waveform is on".into()
        } else {
            format!("peak {:.1} V", levels.peak())
        };
        rows[SHAPE_ROW] = if sine { format!("     [SINE {FREQUENCY_HZ}Hz]   DC") } else { format!("      SINE {FREQUENCY_HZ}Hz   [DC]") };
        rows[AC_ROW] = if sine { format!("AC  {:4.0} V rms   [-] [+]", levels.ac) } else { "AC     -".into() };
        rows[DC_ROW] = format!("DC  {:4.0} V       [-] [+]", levels.dc + 0.0);
    }

    fn show_view(&mut self) {
        let presses = self.scope.fpga.touch_presses();
        if presses != self.presses_seen {
            eprintln!("psud: stopped by the face panel's STOP button");
            self.show_message("stopped (panel)");
            self.presses_seen = presses;
        }
        // the network, once a second
        if self.ticks % 20 == 1 {
            self.net_seen = (self.net)();
        }
        let state = self.scope.supply_state();
        let mut rows: [String; ROWS as usize] = Default::default();
        match self.view {
            View::Main => self.main_rows(state, &mut rows),
            View::Output => self.output_rows(state, &mut rows),
        }
        // the buttons' labels (STOP's in its columns 18..21), the rows above and below clear
        let (labels, mut changed) = self.show_buttons(state);
        rows[BUTTON_ROW] = labels;
        for (row, text) in rows.iter().enumerate() {
            changed |= self.show_row(row, text);
        }
        if changed {
            self.scope.fpga.lcd_draw();
        }
    }

    /// every tick: a press on a key (two looks inside, then a release before the next, but the levels' keys held repeat);
    /// true when one was taken
    fn keys_tick(&mut self) -> bool {
        let touch = self.scope.fpga.touch_state();
        let keys = if self.view == View::Main { MAIN_KEYS } else { OUTPUT_KEYS };
        let key = if touch[0] != 0 {
            self.scope.touch.pixels(touch)
                .and_then(|p| keys.iter().find(|(_, area)| inside(*area, p)).map(|(key, _)| *key))
        } else {
            None
        };
        let press = &mut self.press;
        if press.released_awaited {
            // lifted for 200 ms (the controller's touch flickers)
            if touch[0] == 0 {
                press.untouched += 1;
                if press.untouched >= LIFTED {
                    *press = Press::default();
                }
                return false;
            }
            press.untouched = 0;
            if key != press.key {
                press.key = None; // slid off: no more repeats
            }
            let Some(key @ (Key::Ac(_) | Key::Dc(_))) = press.key else { return false };
            press.ticks += 1;
            if press.ticks < REPEAT_AFTER || (press.ticks - REPEAT_AFTER) % REPEAT_EVERY != 0 {
                return false;
            }
            let fast = (press.ticks - REPEAT_AFTER) / REPEAT_EVERY >= REPEATS_FAST;
            self.pressed(key, if fast { FAST } else { 1.0 });
            return true;
        }
        if key.is_none() || key != press.key {
            press.key = key;
            press.ticks = key.map_or(0, |_| 1);
            return false;
        }
        press.ticks += 1;
        if press.ticks < 2 {
            return false;
        }
        press.released_awaited = true;
        press.untouched = 0;
        press.ticks = 0;
        if let Some(key) = key {
            self.pressed(key, 1.0);
        }
        true
    }

    /// a key's doing; a level's step times `times`
    fn pressed(&mut self, key: Key, times: f64) {
        let levels = self.scope.levels();
        match (key, self.scope.supply_state()) {
            (Key::Start, "off" | "stopped") => {
                self.scope.panel_command("supply_run");
                self.show_message("start (panel)");
            }
            // from the output view what it shows goes on, not a waveform that a page has loaded since
            (Key::Output, "idle") if self.view == View::Main || self.set_levels(levels) => {
                self.scope.panel_command("output_on");
                self.show_message("output on (panel)");
            }
            (Key::Output, "running") => {
                self.scope.panel_command("output_off");
                self.show_message("output off (panel)");
            }
            (Key::View(view), _) => self.view = view,
            (Key::Shape(shape), _) if shape != levels.shape => {
                self.set_levels(Levels { shape, ..levels });
            }
            (Key::Ac(step), _) if levels.shape == Shape::Sine => {
                self.set_levels(Levels { ac: levels.ac + step * times, ..levels });
            }
            (Key::Dc(step), _) => {
                self.set_levels(Levels { dc: levels.dc + step * times, ..levels });
            }
            _ => {}
        }
    }

    /// the output view's levels to the scope; why not, in the view's note
    fn set_levels(&mut self, levels: Levels) -> bool {
        match self.scope.set_levels(levels) {
            Ok(()) => {
                if self.scope.levels() != levels {
                    self.show_message("at the peak's limit");
                }
                true
            }
            Err(why) => {
                self.show_message(why);
                false
            }
        }
    }

    // ------------------------------------------------------------------------------------------- calibration

    fn show_target(&mut self) {
        self.clear_screen();
        self.write_row(4, "   touch the + and hold");
        self.write_row(5, &format!("   until it moves ({}/{})", self.cal.target + 1, TARGETS.len()));
        let (col, row) = TARGETS[self.cal.target];
        self.scope.fpga.lcd_text(row * self.cols() as u32 + col, "+");
        self.scope.fpga.lcd_draw();
    }

    fn start_calibration(&mut self) {
        self.cal = Calibration { active: true, last_touch: self.ticks, ..Default::default() };
        self.scope.touch.calibrating.store(true, Ordering::Relaxed);
        eprintln!("psud: touch screen calibration started");
        self.show_target();
    }

    fn finish(&mut self, message: &str) {
        self.cal.active = false;
        self.scope.touch.calibrating.store(false, Ordering::Relaxed);
        self.clear_screen();
        self.write_row(4, message);
        self.scope.fpga.lcd_draw();
        self.cal.message_until = self.ticks + RESULT_TICKS;
    }

    /// a tick of the calibration: the touch held on the target, then released
    fn calibration_tick(&mut self) {
        let touch = self.scope.fpga.touch_state();
        let cal = &mut self.cal;
        if touch[0] != 0 {
            cal.last_touch = self.ticks;
            cal.untouched = 0;
            if !cal.captured {
                cal.ticks += 1;
                if cal.ticks > SETTLE {
                    cal.sum[0] += touch[1] as f64;
                    cal.sum[1] += touch[2] as f64;
                    cal.samples += 1;
                }
                if cal.ticks >= HOLD_TICKS {
                    let samples = cal.samples as f64;
                    cal.raw[cal.target] = [cal.sum[0] / samples, cal.sum[1] / samples];
                    cal.captured = true;
                    eprintln!("psud: touch target {}: raw {:.0} {:.0}", cal.target + 1, cal.raw[cal.target][0],
                              cal.raw[cal.target][1]);
                }
            }
            return;
        }
        cal.untouched += 1;
        if cal.untouched < LIFTED {
            return; // a flicker, or not yet lifted for long
        }
        let captured = cal.captured;
        cal.ticks = 0;
        cal.samples = 0;
        cal.sum = [0.0; 2];
        if !captured {
            // lifted too early: this target again
            if self.ticks - cal.last_touch > GIVE_UP_TICKS {
                self.finish("calibration given up");
            }
            return;
        }
        // released: the next target, or the fit
        cal.target += 1;
        cal.captured = false;
        cal.untouched = 0;
        if cal.target < TARGETS.len() {
            self.show_target();
            return;
        }
        match fit(&self.cal.raw) {
            None => self.finish("calibration failed"),
            Some((m, error)) => {
                *self.scope.touch.calibration.lock().unwrap() = Some(m);
                self.save_calibration(&m);
                self.set_stop_area();
                self.button_colours = [None, None]; // drawn again through the new calibration
                eprintln!("psud: touch calibrated: {:.5} {:.5} {:.1} / {:.5} {:.5} {:.1}, error {error:.1} px",
                          m[0], m[1], m[2], m[3], m[4], m[5]);
                self.finish(&format!("calibrated: {error:.1} px"));
            }
        }
    }

    fn save_calibration(&self, m: &[f64; 6]) {
        let text = format!("{} {} {} {} {} {}\n", m[0], m[1], m[2], m[3], m[4], m[5]);
        let new = self.calibration_file.with_extension("new");
        if let Err(e) = fs::write(&new, text).and_then(|_| fs::rename(&new, &self.calibration_file)) {
            eprintln!("psud: touch calibration not kept: {e}");
        }
    }

    fn load_calibration(&self) {
        let Ok(text) = fs::read_to_string(&self.calibration_file) else {
            eprintln!("psud: the touch screen is not calibrated");
            return;
        };
        let m: Vec<f64> = text.split_whitespace().filter_map(|w| w.parse().ok()).collect();
        if let Ok(m) = <[f64; 6]>::try_from(m) {
            *self.scope.touch.calibration.lock().unwrap() = Some(m);
            eprintln!("psud: touch calibration read");
        }
    }

    // -------------------------------------------------------------------------------------------

    /// the panel's 50 ms
    pub fn tick(&mut self) {
        self.ticks += 1;
        if self.scope.touch.requested.swap(false, Ordering::Relaxed) {
            self.start_calibration();
        }
        if self.cal.active {
            self.calibration_tick();
            return;
        }
        if self.cal.message_until != 0 {
            if self.ticks < self.cal.message_until {
                return;
            }
            self.cal.message_until = 0;
            self.clear_screen();
        }
        // the keys looked at every tick, the screen every fourth and after a press
        let pressed = self.keys_tick();
        if pressed || self.ticks % 4 == 1 {
            self.show_view();
        }
    }
}

/// The 3 x 3 system A v = b by Gaussian elimination with partial pivoting.
fn solve3(mut a: [[f64; 3]; 3], mut b: [f64; 3]) -> Option<[f64; 3]> {
    for c in 0..3 {
        let p = (c..3).max_by(|&i, &j| a[i][c].abs().total_cmp(&a[j][c].abs())).unwrap();
        if a[p][c].abs() < 1e-12 {
            return None;
        }
        a.swap(c, p);
        b.swap(c, p);
        for r in c + 1..3 {
            let f = a[r][c] / a[c][c];
            for k in c..3 {
                a[r][k] -= f * a[c][k];
            }
            b[r] -= f * b[c];
        }
    }
    let mut v = [0.0; 3];
    for r in (0..3).rev() {
        let s = b[r] - (r + 1..3).map(|k| a[r][k] * v[k]).sum::<f64>();
        v[r] = s / a[r][r];
    }
    Some(v)
}

/// The affine map from the targets' raw readings to their pixels (least squares), and the fit's rms error in
/// pixels.
fn fit(raw: &[[f64; 2]; 4]) -> Option<([f64; 6], f64)> {
    let (mut a, mut bx, mut by) = ([[0.0; 3]; 3], [0.0; 3], [0.0; 3]);
    for (i, r) in raw.iter().enumerate() {
        let row = [r[0], r[1], 1.0];
        let (px, py) = target_pixel(TARGETS[i]);
        for j in 0..3 {
            for k in 0..3 {
                a[j][k] += row[j] * row[k];
            }
            bx[j] += row[j] * px;
            by[j] += row[j] * py;
        }
    }
    let x = solve3(a, bx)?;
    let y = solve3(a, by)?;
    let m = [x[0], x[1], x[2], y[0], y[1], y[2]];
    let sum: f64 = raw.iter().enumerate().map(|(i, r)| {
        let (px, py) = target_pixel(TARGETS[i]);
        let dx = m[0] * r[0] + m[1] * r[1] + m[2] - px;
        let dy = m[3] * r[0] + m[4] * r[1] + m[5] - py;
        dx * dx + dy * dy
    }).sum();
    Some((m, (sum / raw.len() as f64).sqrt()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::bus::RegisterBus;
    use crate::capture::SimCapture;
    use crate::fpga::Fpga;
    use std::collections::HashMap;

    const LCD: u32 = 1300;
    const TOUCH: u32 = 1320;
    const COLS: usize = 24;

    /// registers, with the LCD's text register kept as the screen it writes
    struct PanelBus {
        registers: Mutex<HashMap<u32, u32>>,
        screen: Mutex<Vec<u8>>,
        draws: Mutex<u32>,
    }

    impl RegisterBus for PanelBus {
        fn read(&self, register: u32) -> u32 {
            *self.registers.lock().unwrap().get(&register).unwrap_or(&0)
        }

        fn write(&self, register: u32, value: u32) {
            if register == LCD + 4 {
                self.screen.lock().unwrap()[(value >> 16) as usize] = value as u8;
            } else if register == LCD && value == 2 {
                *self.draws.lock().unwrap() += 1;
            }
            self.registers.lock().unwrap().insert(register, value);
        }
    }

    impl PanelBus {
        fn row(&self, row: usize) -> String {
            String::from_utf8_lossy(&self.screen.lock().unwrap()[row * COLS..(row + 1) * COLS]).trim_end().into()
        }

        fn touch(&self, raw: Option<(u32, u32)>) {
            let mut r = self.registers.lock().unwrap();
            r.insert(TOUCH, raw.is_some() as u32);
            if let Some((x, y)) = raw {
                r.insert(TOUCH + 1, x);
                r.insert(TOUCH + 2, y);
            }
        }
    }

    fn net() -> Net {
        Net { address: Some("192.168.20.11".into()), link_up: true, mbps: 1000 }
    }

    fn panel(dir: &std::path::Path) -> (Panel, Arc<PanelBus>) {
        let bus = Arc::new(PanelBus {
            registers: Mutex::new(HashMap::from([(LCD + 7, COLS as u32)])),
            screen: Mutex::new(vec![b' '; COLS * ROWS as usize]),
            draws: Mutex::new(0),
        });
        let scope = Scope::new(Fpga::new(bus.clone()), Box::new(SimCapture::default()), dir.join("settings.json"));
        (Panel::new(scope, None, dir.join(".touch_calibration"), net), bus)
    }

    fn temp_dir(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("psud_panel_{name}_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    /// a controller whose axes are the screen's swapped and mirrored: raw x from the screen's y, raw y from x
    fn raw_of(px: f64, py: f64) -> (u32, u32) {
        ((4000.0 - py * 11.0).round() as u32, (100.0 + px * 8.0).round() as u32)
    }

    #[test]
    fn fit_finds_the_affine_map() {
        let raw = TARGETS.map(|t| {
            let (px, py) = target_pixel(t);
            let (x, y) = raw_of(px, py);
            [x as f64, y as f64]
        });
        let (m, error) = fit(&raw).unwrap();
        assert!(error < 0.1, "error {error}");
        assert_eq!(apply(&m, raw_of(240.0, 160.0).0 as f64, raw_of(240.0, 160.0).1 as f64), (240, 160));
        assert!(fit(&[[1000.0, 1000.0]; 4]).is_none(), "one point fits nothing");
    }

    #[test]
    fn the_screen_shows_the_card() {
        let dir = temp_dir("screen");
        let (mut panel, bus) = panel(&dir);
        panel.tick();
        assert_eq!(bus.row(0), TITLE);
        assert_eq!(bus.row(LINK_ROW), "link up 1000 ws 0");
        assert_eq!(bus.row(ADDRESS_ROW), "IP 192.168.20.11");
        assert!(bus.row(STATE_ROW).starts_with("off"), "{}", bus.row(STATE_ROW));
        assert_eq!(bus.row(TOUCH_ROW), "touch -");
        assert!(bus.row(FIRMWARE_ROW).starts_with("psud "));
        assert_eq!(bus.row(FPGA_ROW), "fpga 0000000");
        assert_eq!(bus.row(BUTTON_ROW), "  START  OUT ON   STOP");
        let draws = *bus.draws.lock().unwrap();
        assert_eq!(draws, 1);
        for _ in 0..8 {
            panel.tick();
        }
        assert_eq!(*bus.draws.lock().unwrap(), draws, "nothing changed: not drawn again");
        bus.touch(Some((1234, 567)));
        for _ in 0..4 {
            panel.tick();
        }
        assert_eq!(bus.row(TOUCH_ROW), "touch raw 1234 567", "no calibration: raw");
    }

    /// calibrates by touching the targets as a hand would: held, with a flicker, then lifted
    fn calibrate(panel: &mut Panel, bus: &PanelBus) {
        panel.scope.touch.request_calibration();
        for (i, &target) in TARGETS.iter().enumerate() {
            panel.tick();
            assert!(panel.scope.touch.calibrating());
            assert_eq!(bus.row(5), format!("   until it moves ({}/4)", i + 1));
            let (col, row) = target;
            assert_eq!(bus.screen.lock().unwrap()[row as usize * COLS + col as usize], b'+');
            let (px, py) = target_pixel(target);
            for t in 0..12 {
                bus.touch(if t == 5 { None } else { Some(raw_of(px, py)) });
                panel.tick();
            }
            bus.touch(None);
            for _ in 0..LIFTED - 1 {
                panel.tick();
            }
        }
        panel.tick();
    }

    #[test]
    fn calibration_fits_keeps_and_sets_the_stop_button() {
        let dir = temp_dir("calibration");
        let (mut panel, bus) = panel(&dir);
        calibrate(&mut panel, &bus);
        assert!(!panel.scope.touch.calibrating());
        assert!(bus.row(4).starts_with("calibrated: 0."), "{}", bus.row(4));
        assert_eq!(panel.scope.touch.pixels([1, raw_of(100.0, 200.0).0, raw_of(100.0, 200.0).1, 0]), Some((100, 200)));

        // the STOP button's area in raw readings: the screen's y on raw x, mirrored
        let r = bus.registers.lock().unwrap().clone();
        let (x_from, x_to, y_from, y_to) = (r[&(TOUCH + 7)], r[&(TOUCH + 8)], r[&(TOUCH + 9)], r[&(TOUCH + 10)]);
        assert_eq!((x_from, x_to), (raw_of(0.0, 309.0).0, raw_of(0.0, 236.0).0));
        assert_eq!((y_from, y_to), (raw_of(330.0, 0.0).1, raw_of(469.0, 0.0).1));

        // the result for 3 s, then the normal screen with the buttons
        for _ in 0..RESULT_TICKS + 1 {
            panel.tick();
        }
        assert_eq!(bus.row(0), "Ti135 AC PSU    [OUTPUT]");
        assert_eq!(bus.row(TOUCH_ROW), "touch -");
        assert_eq!(r.get(&1365).copied(), None, "no buttons before the calibration");
        assert_eq!(bus.read(1360 + 5), GREEN, "START: the supply is off");
        assert_eq!(bus.read(1366 + 5), GREY, "OUTPUT: nothing to switch");

        // kept: a new panel reads it
        let (panel2, _) = self::panel(&dir);
        assert!(panel2.scope.touch.pixels([1, 2000, 2000, 0]).is_some());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn calibration_gives_up_after_30_s() {
        let dir = temp_dir("give_up");
        let (mut panel, bus) = panel(&dir);
        panel.scope.touch.request_calibration();
        for _ in 0..GIVE_UP_TICKS + 10 {
            panel.tick();
        }
        assert!(!panel.scope.touch.calibrating());
        assert_eq!(bus.row(4), "calibration given up");
        assert!(panel.scope.touch.pixels([1, 1, 1, 0]).is_none());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn start_takes_a_held_touch_once() {
        let dir = temp_dir("start");
        let (mut panel, bus) = panel(&dir);
        calibrate(&mut panel, &bus);
        for _ in 0..RESULT_TICKS + 1 {
            panel.tick();
        }
        // the supply off: START allowed; the sequencer's start is its register 0 written 1
        let sequencer = 1340;
        bus.touch(Some(raw_of(80.0, 270.0)));
        panel.tick();
        assert_eq!(bus.read(sequencer), 0, "one look is not a press");
        panel.tick();
        assert_eq!(bus.read(sequencer), 1, "two looks: started");
        assert_eq!(panel.message, "start (panel)");
        bus.write(sequencer, 0);
        for _ in 0..10 {
            panel.tick();
        }
        assert_eq!(bus.read(sequencer), 0, "held on: no second press");
        bus.touch(None);
        for _ in 0..LIFTED {
            panel.tick();
        }
        assert!(!panel.press.released_awaited, "released");
        bus.touch(Some(raw_of(240.0, 100.0)));
        for _ in 0..4 {
            panel.tick();
        }
        assert_eq!(bus.read(sequencer), 0, "outside the buttons: nothing");
        let _ = fs::remove_dir_all(&dir);
    }

    /// a calibrated panel, its result gone from the screen
    fn calibrated(name: &str) -> (Panel, Arc<PanelBus>, PathBuf) {
        let dir = temp_dir(name);
        let (mut panel, bus) = panel(&dir);
        calibrate(&mut panel, &bus);
        for _ in 0..RESULT_TICKS + 1 {
            panel.tick();
        }
        (panel, bus, dir)
    }

    /// a finger at x, y for some ticks (two are a press), then lifted for long enough
    fn touch_at(panel: &mut Panel, bus: &PanelBus, (x, y): (u32, u32), ticks: u32) {
        bus.touch(Some(raw_of(x as f64, y as f64)));
        for _ in 0..ticks {
            panel.tick();
        }
        bus.touch(None);
        for _ in 0..LIFTED {
            panel.tick();
        }
    }

    /// the middle of what a row of the screen has written at `text`: where a finger goes for it
    fn middle_of(bus: &PanelBus, row: usize, text: &str) -> (u32, u32) {
        let line = bus.row(row);
        let col = line.find(text).unwrap_or_else(|| panic!("no {text} in {line}"));
        ((20 * col + 10 * text.len()) as u32, 32 * row as u32 + 16)
    }

    fn press_text(panel: &mut Panel, bus: &PanelBus, row: usize, text: &str) {
        let at = middle_of(bus, row, text);
        touch_at(panel, bus, at, 2);
    }

    #[test]
    fn the_output_view_sets_the_shape_and_the_levels() {
        let (mut panel, bus, dir) = calibrated("levels");
        press_text(&mut panel, &bus, TITLE_ROW, "[OUTPUT]");
        assert_eq!(bus.row(TITLE_ROW), "OUTPUT off        [MAIN]");
        assert_eq!(bus.row(NOTE_ROW), "peak 0.0 V");
        assert_eq!(bus.row(SHAPE_ROW), "     [SINE 50Hz]   DC");
        assert_eq!(bus.row(AC_ROW), "AC     0 V rms   [-] [+]");
        assert_eq!(bus.row(DC_ROW), "DC     0 V       [-] [+]");
        assert_eq!(bus.row(BUTTON_ROW), "  START  OUT ON   STOP");
        for _ in 0..3 {
            press_text(&mut panel, &bus, AC_ROW, "[+]");
        }
        press_text(&mut panel, &bus, AC_ROW, "[-]");
        press_text(&mut panel, &bus, DC_ROW, "[-]");
        assert_eq!(bus.row(AC_ROW), "AC     2 V rms   [-] [+]");
        assert_eq!(bus.row(DC_ROW), "DC    -1 V       [-] [+]");
        assert_eq!(bus.row(NOTE_ROW), "peak 3.8 V");
        press_text(&mut panel, &bus, SHAPE_ROW, "DC");
        assert_eq!(bus.row(SHAPE_ROW), "      SINE 50Hz   [DC]");
        assert_eq!(bus.row(AC_ROW), "AC     -");
        assert_eq!(panel.scope.levels(), Levels { shape: Shape::Dc, ac: 2.0, dc: -1.0 });
        touch_at(&mut panel, &bus, (430, 144), 2);
        assert_eq!(panel.scope.levels().ac, 2.0, "no AC key in DC");
        press_text(&mut panel, &bus, SHAPE_ROW, "SINE");
        assert_eq!(bus.row(AC_ROW), "AC     2 V rms   [-] [+]", "the AC level is kept");
        press_text(&mut panel, &bus, TITLE_ROW, "[MAIN]");
        assert_eq!(bus.row(LINK_ROW), "link up 1000 ws 0");
        assert_eq!(bus.row(FPGA_ROW), "fpga 0000000");
        touch_at(&mut panel, &bus, (430, 144), 2);
        assert_eq!(panel.scope.levels().ac, 2.0, "the output view's keys only in it");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_level_key_held_repeats_up_to_the_limit() {
        let (mut panel, bus, dir) = calibrated("repeat");
        panel.view = View::Output;
        let up = (430, 208);
        let at = |repeats: u32| 2 + REPEAT_AFTER + REPEAT_EVERY * repeats;
        touch_at(&mut panel, &bus, up, at(0) - 1);
        assert_eq!(panel.scope.levels().dc, 1.0, "half a second: one press");
        touch_at(&mut panel, &bus, up, at(REPEATS_FAST - 1));
        assert_eq!(panel.scope.levels().dc, 2.0 + REPEATS_FAST as f64);
        touch_at(&mut panel, &bus, up, at(REPEATS_FAST + 1));
        assert_eq!(panel.scope.levels().dc, 8.0 + REPEATS_FAST as f64 + 2.0 * FAST);
        touch_at(&mut panel, &bus, up, at(40));
        // (the bridge's voltage limit of the default settings, 89.3 V)
        assert_eq!(panel.scope.levels().dc, 89.0);
        assert_eq!(bus.row(NOTE_ROW), "at the peak's limit");
        // slid off the key: no more repeats
        bus.touch(Some(raw_of(350.0, 208.0)));
        panel.tick();
        panel.tick();
        assert_eq!(panel.scope.levels().dc, 88.0);
        bus.touch(Some(raw_of(200.0, 208.0)));
        panel.tick();
        touch_at(&mut panel, &bus, (350, 208), at(3));
        assert_eq!(panel.scope.levels().dc, 88.0, "not without a release");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_output_views_levels_go_on_and_a_pages_waveform_from_the_main_view() {
        let (mut panel, bus, dir) = calibrated("output_on");
        const OUTPUT_ON: u32 = 8;
        let output_button = (245, 272);
        let page = r#"{"type":"waveform_load","points":[[10,40],[-10,40]],"passes":0}"#;
        panel.scope.handle_command(0, page);
        bus.write(1340, 6); // the supply idle
        touch_at(&mut panel, &bus, output_button, 2);
        assert_eq!((bus.read(1340), bus.read(1200)), (OUTPUT_ON, 2), "the page's two points");
        bus.write(1340, 6);
        press_text(&mut panel, &bus, TITLE_ROW, "[OUTPUT]");
        touch_at(&mut panel, &bus, output_button, 2);
        assert_eq!((bus.read(1340), bus.read(1200)), (OUTPUT_ON, 400), "the view's sine");
        // another shape not while it is on
        bus.write(1340, 7);
        bus.write(1140, 1);
        press_text(&mut panel, &bus, SHAPE_ROW, "DC");
        assert_eq!(bus.row(NOTE_ROW), "output off first");
        assert_eq!(panel.scope.levels().shape, Shape::Sine);
        // a script's card is left alone
        bus.write(1140, 0);
        bus.write(1340, 6);
        let script = panel.scope.client();
        panel.scope.handle_command(script.id, r#"{"type":"hold","name":"sine"}"#);
        touch_at(&mut panel, &bus, output_button, 2);
        assert_eq!(bus.read(1340), 6);
        assert_eq!(bus.row(NOTE_ROW), "a script has the card");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_keys_are_apart_from_each_other_and_from_stop() {
        for keys in [MAIN_KEYS, OUTPUT_KEYS] {
            let mut areas: Vec<[u32; 4]> = keys.iter().map(|k| k.1).collect();
            areas.push(STOP_AREA);
            for (n, a) in areas.iter().enumerate() {
                for b in &areas[n + 1..] {
                    assert!(a[1] < b[0] || b[1] < a[0] || a[3] < b[2] || b[3] < a[2], "{a:?} {b:?}");
                }
            }
        }
    }
}
