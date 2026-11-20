//! psud: the Tz100 card's PSU daemon. Serves the pages (the oscilloscope, data collection, waveform and update
//! pages of web/), the scope and the supply over the pages' /ws WebSocket and the stream on port 5004, from the
//! PSU logic's registers (fpga/psu, UIO "psu") and the scope's capture ring in DDR (UIO "scope-ring").
//! The port of ti60_ac_inout_psu's Zephyr firmware (firmware/apps/scope) to Linux.
//!
//!   psud [--sim] [--http ADDRESS] [--stream ADDRESS] [--web DIR] [--files DIR]
//!
//! --sim runs without the card: a register file in memory and the software test signals for the captures.

#![recursion_limit = "256"]

mod bus;
mod capture;
mod config;
mod fpga;
mod scope;
mod stream;
mod web;

use std::path::PathBuf;
use std::process::exit;
use std::sync::Arc;

use bus::{RegisterBus, SimBus, UioMap};
use capture::{Capture, HwCapture, SimCapture};
use fpga::Fpga;

struct Options {
    sim: bool,
    http: String,
    stream: String,
    web_dir: PathBuf,
    files_dir: PathBuf,
}

fn options() -> Options {
    let mut o = Options {
        sim: false,
        http: "0.0.0.0:80".into(),
        stream: "0.0.0.0:5004".into(),
        web_dir: "/usr/share/psud/web".into(),
        files_dir: "/var/lib/psud".into(),
    };
    let mut args = std::env::args().skip(1);
    while let Some(arg) = args.next() {
        let mut value = || args.next().unwrap_or_else(|| { eprintln!("psud: {arg} needs a value"); exit(2) });
        match arg.as_str() {
            "--sim" => o.sim = true,
            "--http" => o.http = value(),
            "--stream" => o.stream = value(),
            "--web" => o.web_dir = value().into(),
            "--files" => o.files_dir = value().into(),
            _ => {
                eprintln!("usage: psud [--sim] [--http ADDRESS] [--stream ADDRESS] [--web DIR] [--files DIR]");
                exit(2);
            }
        }
    }
    o
}

fn open_card() -> std::io::Result<(Arc<dyn RegisterBus>, Box<dyn Capture>)> {
    let registers: Arc<dyn RegisterBus> = Arc::new(UioMap::open("psu", 0)?);
    let dma: Arc<dyn RegisterBus> = Arc::new(UioMap::open("psu", 1)?);
    let ring = UioMap::open("scope-ring", 0)?;
    Ok((registers.clone(), Box::new(HwCapture::new(registers, dma, ring))))
}

#[tokio::main]
async fn main() {
    let o = options();
    let (bus, capture): (Arc<dyn RegisterBus>, Box<dyn Capture>) = if o.sim {
        (Arc::new(SimBus::default()), Box::new(SimCapture::default()))
    } else {
        open_card().unwrap_or_else(|e| {
            eprintln!("psud: the card's registers: {e} (run with --sim without the card)");
            exit(1)
        })
    };
    if let Err(e) = std::fs::create_dir_all(&o.files_dir) {
        eprintln!("psud: {}: {e}", o.files_dir.display());
        exit(1);
    }
    let scope = scope::Scope::new(Fpga::new(bus), capture, o.files_dir.join(".scope_settings.json"));
    scope.start_threads();

    let web = web::router(web::Web { scope: scope.clone(), web_dir: o.web_dir.clone(), files_dir: o.files_dir });
    let http = tokio::net::TcpListener::bind(&o.http).await.unwrap_or_else(|e| {
        eprintln!("psud: {}: {e}", o.http);
        exit(1)
    });
    let stream = tokio::net::TcpListener::bind(&o.stream).await.unwrap_or_else(|e| {
        eprintln!("psud: {}: {e}", o.stream);
        exit(1)
    });
    eprintln!("psud: {} on http://{}/, the stream on {}, pages from {}", if o.sim { "simulated card" } else { "card" },
              o.http, o.stream, o.web_dir.display());
    let streams = stream::router(scope);
    tokio::select! {
        r = axum::serve(http, web) => eprintln!("psud: the web server ended: {r:?}"),
        r = axum::serve(stream, streams) => eprintln!("psud: the stream server ended: {r:?}"),
    }
}
