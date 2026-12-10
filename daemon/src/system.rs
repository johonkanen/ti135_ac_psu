//! The card's state for the system page (/system): Linux (kernel, uptime, clock, load, memory, the data
//! partition, the network), the FPGA's version, the measurements as the FPGA's scaler has them, and the end of
//! psud's log. Read from /proc and /sys when asked; what a PC running `psud --sim` lacks is left out.

use std::fs;
use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};

use serde_json::{Map, Value, json};

use crate::scope::Scope;

/// the logs kept over starts (the root filesystem's S02bootlog, S03psud)
const LOGS: &str = "/data/log";
const LOG_LINES: usize = 200;
/// of the starts kept, the newest ones shown with the end of what the kernel said
const STARTS_SHOWN: usize = 3;
const START_LINES: usize = 120;

fn text(path: &str) -> Option<String> {
    fs::read_to_string(path).ok().map(|t| t.trim().to_string())
}

/// /proc/meminfo's fields named, in kB
fn memory() -> Value {
    let mut fields = Map::new();
    for line in text("/proc/meminfo").unwrap_or_default().lines() {
        if let Some((name, rest)) = line.split_once(':') {
            if ["MemTotal", "MemAvailable", "CmaTotal", "CmaFree"].contains(&name) {
                let kb: u64 = rest.trim().trim_end_matches("kB").trim().parse().unwrap_or(0);
                fields.insert(name.to_string(), json!(kb));
            }
        }
    }
    Value::Object(fields)
}

/// the file system a directory is on: total and free bytes
fn storage(dir: &Path) -> Value {
    let Ok(path) = std::ffi::CString::new(dir.to_string_lossy().as_bytes()) else { return Value::Null };
    // SAFETY: statvfs fills the structure for a path that is a C string
    let mut s: libc::statvfs = unsafe { std::mem::zeroed() };
    if unsafe { libc::statvfs(path.as_ptr(), &mut s) } != 0 {
        return Value::Null;
    }
    json!({"total": s.f_blocks as u64 * s.f_frsize as u64, "free": s.f_bavail as u64 * s.f_frsize as u64})
}

/// the interfaces that are up, without the loopback: name, MAC, speed, IPv4 addresses, bytes
fn network() -> Value {
    let addresses = std::process::Command::new("ip").args(["-o", "-4", "addr", "show"]).output()
        .map(|o| String::from_utf8_lossy(&o.stdout).into_owned())
        .unwrap_or_default();
    let mut interfaces = Vec::new();
    let Ok(entries) = fs::read_dir("/sys/class/net") else { return json!([]) };
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        let sys = |file: &str| text(&format!("/sys/class/net/{name}/{file}"));
        if name == "lo" || sys("operstate").as_deref() == Some("down") {
            continue;
        }
        // "2: eth0    inet 192.168.1.249/24 brd ..."
        let ipv4: Vec<&str> = addresses.lines()
            .filter_map(|l| {
                let mut words = l.split_whitespace().skip(1);
                (words.next() == Some(name.as_str()) && words.next() == Some("inet")).then(|| words.next()).flatten()
            })
            .collect();
        interfaces.push(json!({
            "name": name,
            "mac": sys("address"),
            "speed": sys("speed").and_then(|s| s.parse::<i64>().ok()),
            "ipv4": ipv4,
            "rx_bytes": sys("statistics/rx_bytes").and_then(|s| s.parse::<u64>().ok()),
            "tx_bytes": sys("statistics/tx_bytes").and_then(|s| s.parse::<u64>().ok()),
        }));
    }
    json!(interfaces)
}

fn tail(path: &Path, count: usize) -> Vec<String> {
    let log = fs::read(path).unwrap_or_default();
    let log = String::from_utf8_lossy(&log);
    let lines: Vec<&str> = log.lines().collect();
    lines[lines.len().saturating_sub(count)..].iter().map(|l| l.to_string()).collect()
}

/// The starts before this one whose kernel messages were still in the memory at the next start (a reset by the
/// watchdog after a hang, a panic, a reboot): the newest first, each with the end of its messages and whether
/// it ended in a panic (pstore's dmesg record).
fn earlier_starts(logs: &Path) -> Value {
    let mut starts: Vec<_> = fs::read_dir(logs.join("starts"))
        .map(|d| d.flatten().map(|e| e.path()).filter(|p| p.is_dir()).collect())
        .unwrap_or_default();
    starts.sort();
    starts.iter().rev().take(STARTS_SHOWN)
        .map(|start| {
            let mut files: Vec<_> = fs::read_dir(start).map(|d| d.flatten().map(|e| e.path()).collect()).unwrap_or_default();
            files.sort();
            let named = |prefix: &str| {
                files.iter().find(|f| f.file_name().is_some_and(|n| n.to_string_lossy().starts_with(prefix)))
            };
            json!({
                "name": start.file_name().map(|n| n.to_string_lossy().into_owned()),
                "panic": named("dmesg").is_some(),
                "messages": named("dmesg").or(named("console")).map(|f| tail(f, START_LINES)).unwrap_or_default(),
            })
        })
        .collect()
}

pub fn state(scope: &Scope, files_dir: &Path) -> Value {
    let seconds = |t: Option<String>, word: usize| {
        t.and_then(|t| t.split_whitespace().nth(word).and_then(|w| w.parse::<f64>().ok()))
    };
    json!({
        "ok": true,
        "psud": env!("CARGO_PKG_VERSION"),
        "hostname": text("/proc/sys/kernel/hostname"),
        "kernel": text("/proc/sys/kernel/osrelease"),
        "kernel_build": text("/proc/sys/kernel/version"),
        "time": SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0),
        "uptime": seconds(text("/proc/uptime"), 0),
        "load": text("/proc/loadavg").map(|l| l.split_whitespace().take(3).collect::<Vec<_>>().join(" ")),
        "memory": memory(),
        "storage": storage(files_dir),
        "network": network(),
        "fpga_version": format!("{:08x}", scope.fpga.fpga_version()),
        "supply": scope.supply_state(),
        "measurements": scope.scaling.measurements(&scope.fpga),
        "start_count": text(&format!("{LOGS}/start_count")).and_then(|c| c.parse::<u64>().ok()),
        "earlier_starts": earlier_starts(Path::new(LOGS)),
        "log": tail(&Path::new(LOGS).join("psud.log"), LOG_LINES),
    })
}
