//! The board's web server: the pages (web/), the /ws WebSocket of the scope and the supply, the /files store the
//! pages keep their settings in (and the web pages themselves, uploaded), and /update: the FPGA's application
//! image (update.rs) and Linux's RAUC bundles (rauc.rs).
//!
//! A page is looked up in the files directory first (uploaded, writable), then in the web directory (the pages
//! of the root filesystem); name.gz stands for name, sent gzip encoded (the pages upload their files gzipped).
//!
//! /measurements/log serves the measurement log (measurement_log.rs): ?from=N the binary records from record N
//! (or the oldest the ring still holds), their first number in X-Log-First and the next one to ask for in
//! X-Log-Next, the records written so far in X-Log-Written; /measurements/log/status its state, the clocks with
//! the time they were read at and the channels' names, units and signs.

use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use axum::Router;
use axum::body::{Body, Bytes};
use axum::extract::ws::{Message, WebSocket, WebSocketUpgrade};
use axum::extract::{Path as UrlPath, Query, Request, State};
use axum::middleware::{self, Next};
use axum::http::{HeaderValue, StatusCode, Uri, header};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use futures_util::{SinkExt, StreamExt};
use serde_json::json;
use tokio::sync::broadcast::error::RecvError;

use crate::rauc::{self, Rauc};
use crate::scope::{Out, Scope};
use crate::update::{self, FpgaUpdate};

/// a page heard nothing from for this long is gone (every page sends a heartbeat each second)
const CLIENT_GONE: Duration = Duration::from_secs(10);
const NAME_MAX: usize = 64;
/// an FPGA application image and its header (6 MB partition)
const UPLOAD_MAX: usize = 0x60_0000 + 4096;

#[derive(Clone)]
pub struct Web {
    pub scope: Arc<Scope>,
    pub update: Arc<FpgaUpdate>,
    pub rauc: Arc<Rauc>,
    pub web_dir: PathBuf,
    pub files_dir: PathBuf,
    /// the control programs the FPGA's processor runs (programs.rs)
    pub programs: Arc<crate::programs::Loaded>,
    /// the FPGA's measurement log, when the image has one (measurement_log.rs)
    pub log: Option<Arc<crate::measurement_log::MeasurementLog>>,
}

pub fn router(web: Web) -> Router {
    Router::new()
        .route("/ws", get(ws))
        .route("/files/", get(list_files))
        .route("/files/{name}", get(get_file).post(put_file).delete(delete_file))
        .route("/update", get(update_state).post(update_upload))
        .route("/scaling", get(scaling).post(set_scaling))
        .route("/tunables", get(tunables).post(set_tunables))
        .route("/system", get(system))
        .route("/measurements/log", get(measurement_log))
        .route("/measurements/log/status", get(measurement_log_status))
        .route("/programs", get(programs).post(upload_programs).delete(remove_programs))
        .fallback(get(page))
        .layer(middleware::from_fn_with_state(web.clone(), network_works))
        .with_state(web)
}

/// every request served counts: the network works, which confirms the FPGA application image (update.rs) and
/// marks the booted Linux slot good (rauc.rs)
async fn network_works(State(web): State<Web>, request: Request, next: Next) -> Response {
    let response = next.run(request).await;
    let (update, rauc) = (web.update.clone(), web.rauc.clone());
    tokio::task::spawn_blocking(move || {
        update.network_works();
        rauc.network_works();
    });
    response
}

// ------------------------------------------------------------------------------------------------- /ws

async fn ws(State(web): State<Web>, upgrade: WebSocketUpgrade) -> Response {
    upgrade.max_message_size(1 << 20).on_upgrade(move |socket| client(web.scope, socket))
}

async fn client(scope: Arc<Scope>, socket: WebSocket) {
    let mut rx = scope.subscribe();
    let me = scope.client();
    let id = me.id;
    let (mut sink, mut stream) = socket.split();
    if sink.send(Message::Text(scope.hello().into())).await.is_err() {
        return;
    }
    // the last capture, so a page shows what the scope last took, stopped or not
    if let Some(capture) = scope.last_capture()
        && sink.send(Message::Binary(capture)).await.is_err()
    {
        return;
    }
    let status_scope = scope.clone();
    tokio::task::spawn_blocking(move || status_scope.broadcast_status());
    loop {
        tokio::select! {
            incoming = tokio::time::timeout(CLIENT_GONE, stream.next()) => match incoming {
                Ok(Some(Ok(Message::Text(text)))) => {
                    let scope = scope.clone();
                    // the commands touch the FPGA's registers and the scope's lock: off the async threads
                    let _ = tokio::task::spawn_blocking(move || scope.handle_command(id, &text)).await;
                }
                Ok(Some(Ok(Message::Close(_)))) | Ok(Some(Err(_))) | Ok(None) => break,
                Ok(Some(Ok(_))) => {}
                Err(_) => break, // silent: gone
            },
            out = rx.recv() => match out {
                Ok(Out::Text(text)) => {
                    if sink.send(Message::Text(text.as_ref().into())).await.is_err() { break; }
                }
                Ok(Out::Binary(bytes)) => {
                    if sink.send(Message::Binary(bytes)).await.is_err() { break; }
                }
                Err(RecvError::Lagged(_)) => {} // a slow page skips what it missed
                Err(RecvError::Closed) => break,
            },
        }
    }
}

// ------------------------------------------------------------------------------------------------- /files

fn reply(status: StatusCode, body: serde_json::Value) -> Response {
    (status, [(header::CONTENT_TYPE, "application/json")], body.to_string() + "\n").into_response()
}

fn failed(status: StatusCode, message: impl std::fmt::Display) -> Response {
    reply(status, json!({"ok": false, "message": message.to_string()}))
}

/// a stored file's name: letters, digits, '.', '_', '-', not starting with '.' (the hidden files are the
/// daemon's: its kept settings, uploads under way)
fn valid_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= NAME_MAX
        && !name.starts_with('.')
        && name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'_' || b == b'-')
}

async fn list_files(State(web): State<Web>) -> Response {
    let mut files = Vec::new();
    if let Ok(mut entries) = tokio::fs::read_dir(&web.files_dir).await {
        while let Ok(Some(entry)) = entries.next_entry().await {
            let name = entry.file_name().to_string_lossy().into_owned();
            if let Ok(meta) = entry.metadata().await
                && meta.is_file()
                && valid_name(&name)
            {
                files.push(json!({"name": name, "size": meta.len()}));
            }
        }
    }
    files.sort_by(|a, b| a["name"].as_str().cmp(&b["name"].as_str()));
    reply(StatusCode::OK, json!({"ok": true, "files": files}))
}

async fn get_file(State(web): State<Web>, UrlPath(name): UrlPath<String>) -> Response {
    if !valid_name(&name) {
        return failed(StatusCode::BAD_REQUEST, "bad name");
    }
    match tokio::fs::read(web.files_dir.join(&name)).await {
        Ok(data) => (StatusCode::OK, [(header::CONTENT_TYPE, "application/octet-stream")], data).into_response(),
        Err(_) => failed(StatusCode::NOT_FOUND, "no such file"),
    }
}

/// an upload goes to a hidden file renamed over the old one when complete: a failed upload leaves the old one
async fn put_file(State(web): State<Web>, UrlPath(name): UrlPath<String>, body: Bytes) -> Response {
    if !valid_name(&name) {
        return failed(StatusCode::BAD_REQUEST, "bad name");
    }
    let temp = web.files_dir.join(format!(".{name}"));
    let path = web.files_dir.join(&name);
    let result = async {
        tokio::fs::write(&temp, &body).await?;
        tokio::fs::rename(&temp, &path).await
    }
    .await;
    match result {
        Ok(()) => reply(StatusCode::OK, json!({"ok": true, "name": name})),
        Err(e) => failed(StatusCode::INTERNAL_SERVER_ERROR, format!("not written: {e}")),
    }
}

async fn delete_file(State(web): State<Web>, UrlPath(name): UrlPath<String>) -> Response {
    if !valid_name(&name) {
        return failed(StatusCode::BAD_REQUEST, "bad name");
    }
    match tokio::fs::remove_file(web.files_dir.join(&name)).await {
        Ok(()) => reply(StatusCode::OK, json!({"ok": true, "name": name})),
        Err(_) => failed(StatusCode::NOT_FOUND, "no such file"),
    }
}

// ------------------------------------------------------------------------------------------------- /system

/// The card's state for the system page (system.rs).
async fn system(State(web): State<Web>) -> Response {
    let (scope, files_dir) = (web.scope.clone(), web.files_dir.clone());
    match tokio::task::spawn_blocking(move || crate::system::state(&scope, &files_dir)).await {
        Ok(state) => reply(StatusCode::OK, state),
        Err(e) => failed(StatusCode::INTERNAL_SERVER_ERROR, e),
    }
}

// ------------------------------------------------------------------------------------------------- /measurements/log

/// The measurement log's records from ?from= (0 when not given): application/octet-stream, 16 bytes a record.
async fn measurement_log(State(web): State<Web>, Query(query): Query<std::collections::HashMap<String, String>>)
    -> Response
{
    let Some(log) = web.log.clone() else {
        return failed(StatusCode::NOT_FOUND, "no measurement log in this FPGA image");
    };
    let from = match query.get("from").map(|f| f.parse::<u64>()) {
        None => 0,
        Some(Ok(from)) => from,
        Some(Err(_)) => return failed(StatusCode::BAD_REQUEST, "from: a record's number"),
    };
    match tokio::task::spawn_blocking(move || log.read(from)).await {
        Ok((first, written, bytes)) => {
            let next = first + (bytes.len() / crate::measurement_log::RECORD_BYTES) as u64;
            (
                StatusCode::OK,
                [
                    (header::CONTENT_TYPE, "application/octet-stream".to_string()),
                    (header::HeaderName::from_static("x-log-first"), first.to_string()),
                    (header::HeaderName::from_static("x-log-next"), next.to_string()),
                    (header::HeaderName::from_static("x-log-written"), written.to_string()),
                ],
                bytes,
            ).into_response()
        }
        Err(e) => failed(StatusCode::INTERNAL_SERVER_ERROR, e),
    }
}

async fn measurement_log_status(State(web): State<Web>) -> Response {
    let Some(log) = web.log.clone() else {
        return failed(StatusCode::NOT_FOUND, "no measurement log in this FPGA image");
    };
    let scope = web.scope.clone();
    let result = tokio::task::spawn_blocking(move || {
        let status = log.status();
        let time = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs_f64())
            .unwrap_or(0.0);
        json!({
            "ok": true,
            "ring_records": log.ring_records(),
            "record_bytes": crate::measurement_log::RECORD_BYTES,
            "ready": status.ready,
            "refused": status.refused,
            "memory_errors": status.errors,
            "written": status.written,
            "dropped": status.dropped,
            "clock_hz": crate::measurement_log::CLOCK_HZ,
            "clocks": status.clocks,
            "time": time,
            "channels": scope.scaling.channels(),
        })
    }).await;
    match result {
        Ok(state) => reply(StatusCode::OK, state),
        Err(e) => failed(StatusCode::INTERNAL_SERVER_ERROR, e),
    }
}

// ------------------------------------------------------------------------------------------------- /programs

/// The control programs the FPGA's processor runs (programs.rs).
async fn programs(State(web): State<Web>) -> Response {
    reply(StatusCode::OK, web.programs.state())
}

/// A program file (daemon/programs/control.prog's form): loaded into the processor and kept on the card.
async fn upload_programs(State(web): State<Web>, body: Bytes) -> Response {
    let Ok(text) = String::from_utf8(body.to_vec()) else {
        return failed(StatusCode::BAD_REQUEST, "not a program file");
    };
    programs_changed(web, move |loaded, load| loaded.upload(&text, load)).await
}

/// The uploaded file forgotten: the programs of the card's Linux again.
async fn remove_programs(State(web): State<Web>) -> Response {
    programs_changed(web, |loaded, load| loaded.remove(load)).await
}

async fn programs_changed(
    web: Web,
    change: impl FnOnce(&crate::programs::Loaded, &dyn Fn(&crate::programs::Programs) -> Result<(), String>) -> Result<(), String>
        + Send + 'static,
) -> Response {
    let (scope, loaded) = (web.scope.clone(), web.programs.clone());
    let result = tokio::task::spawn_blocking(move || change(&loaded, &|p| scope.load_programs(p))).await;
    match result {
        Ok(Ok(())) => reply(StatusCode::OK, json!({"ok": true, "programs": web.programs.state()})),
        Ok(Err(e)) => failed(StatusCode::CONFLICT, e),
        Err(e) => failed(StatusCode::INTERNAL_SERVER_ERROR, e),
    }
}

// ------------------------------------------------------------------------------------------------- /scaling

/// The measurements' scaling (scaling.rs), by source name.
async fn scaling(State(web): State<Web>) -> Response {
    reply(StatusCode::OK, web.scope.scaling.table())
}

/// Entries of the scaling table changed by a page: kept, and written to the FPGA's scaler. Not with the gate
/// drivers powered: the supply's control and trips work from the scaler.
async fn set_scaling(State(web): State<Web>, body: Bytes) -> Response {
    let Ok(table) = serde_json::from_slice::<serde_json::Value>(&body) else {
        return reply(StatusCode::BAD_REQUEST, json!({"ok": false, "message": "not JSON"}));
    };
    let scope = web.scope.clone();
    let result = tokio::task::spawn_blocking(move || {
        if scope.fpga.gate_power_on() != 0 {
            return Err((StatusCode::CONFLICT, "the gate drivers are powered: power the supply off first".to_string()));
        }
        let changed = scope.scaling.set(&table).map_err(|e| (StatusCode::BAD_REQUEST, e))?;
        scope.scaling.apply(&scope.fpga);
        Ok(changed)
    })
    .await;
    match result {
        Ok(Ok(changed)) => reply(StatusCode::OK, json!({"ok": true, "changed": changed})),
        Ok(Err((status, message))) => reply(status, json!({"ok": false, "message": message})),
        Err(e) => reply(StatusCode::INTERNAL_SERVER_ERROR, json!({"ok": false, "message": e.to_string()})),
    }
}

/// The kept registers (tunables.rs): each name's kept value and what its register reads.
async fn tunables(State(web): State<Web>) -> Response {
    reply(StatusCode::OK, web.scope.tunables.table(&web.scope.fpga))
}

/// {"name": value, ...}: written to the registers and kept over restarts; null forgets a name.
async fn set_tunables(State(web): State<Web>, body: Bytes) -> Response {
    let Ok(values) = serde_json::from_slice::<serde_json::Value>(&body) else {
        return reply(StatusCode::BAD_REQUEST, json!({"ok": false, "message": "not JSON"}));
    };
    let scope = web.scope.clone();
    match tokio::task::spawn_blocking(move || scope.tunables.set(&scope.fpga, &values)).await {
        Ok(Ok(changed)) => reply(StatusCode::OK, json!({"ok": true, "changed": changed})),
        Ok(Err(message)) => reply(StatusCode::BAD_REQUEST, json!({"ok": false, "message": message})),
        Err(e) => reply(StatusCode::INTERNAL_SERVER_ERROR, json!({"ok": false, "message": e.to_string()})),
    }
}

// ------------------------------------------------------------------------------------------------- /update

/// The update page's state: the FPGA's images (update.rs) and its version register, and Linux's slots (rauc
/// status, null without RAUC).
async fn update_state(State(web): State<Web>) -> Response {
    let (scope, update, rauc) = (web.scope.clone(), web.update.clone(), web.rauc.clone());
    let (version, mut fpga, linux) =
        tokio::task::spawn_blocking(move || (scope.fpga.fpga_version(), update.status(), rauc.status()))
            .await
            .unwrap_or_default();
    fpga["version"] = json!(format!("{version:08x}"));
    reply(StatusCode::OK, json!({"ok": true, "fpga": fpga, "linux": linux, "slots": [], "running": -1}))
}

/// An upload, told apart by its first bytes: an FPGA application image (make_images.py's application_update.bin,
/// held in memory) or a RAUC bundle (linux/build.sh's update.raucb, a squashfs image, streamed to the data
/// partition).
async fn update_upload(State(web): State<Web>, body: Body) -> Response {
    // nothing is installed under a running supply: an FPGA image reloads the chip, a Linux update reboots the
    // card, and either would drop the power stage's control from one clock to the next
    if web.scope.fpga.gate_power_on() != 0 {
        return failed(StatusCode::CONFLICT, "the gate drivers are powered: power the supply off first");
    }
    let mut stream = body.into_data_stream();
    let mut head = Vec::new();
    while head.len() < 8 {
        match stream.next().await {
            Some(Ok(chunk)) => head.extend_from_slice(&chunk),
            Some(Err(_)) => return failed(StatusCode::BAD_REQUEST, "the upload broke off"),
            None => break,
        }
    }
    if head.len() >= 8 && &head[..8] == update::MAGIC {
        let mut data = head;
        while let Some(chunk) = stream.next().await {
            let Ok(chunk) = chunk else { return failed(StatusCode::BAD_REQUEST, "the upload broke off") };
            data.extend_from_slice(&chunk);
            if data.len() > UPLOAD_MAX {
                return failed(StatusCode::PAYLOAD_TOO_LARGE, "larger than the FPGA application partition");
            }
        }
        return fpga_upload(web, Bytes::from(data)).await;
    }
    if head.len() >= 8 && &head[..8] == update::BOOT_MAGIC {
        let mut data = head;
        while let Some(chunk) = stream.next().await {
            let Ok(chunk) = chunk else { return failed(StatusCode::BAD_REQUEST, "the upload broke off") };
            data.extend_from_slice(&chunk);
            if data.len() > UPLOAD_MAX {
                return failed(StatusCode::PAYLOAD_TOO_LARGE, "larger than the boot code's partitions");
            }
        }
        return boot_upload(web, Bytes::from(data), false).await;
    }
    if head.len() >= 4 && &head[..4] == rauc::BUNDLE_MAGIC {
        return bundle_upload(web, head, stream).await;
    }
    failed(StatusCode::BAD_REQUEST, "not an image the card takes: a Linux update is linux/output/images/update.raucb, \
                                     an FPGA image images/application_update.bin or golden_update.bin, the boot \
                                     code linux/output/images/boot_update.bin")
}

/// A Linux update: the bundle onto the data partition, then rauc install into the slot not running (RAUC checks
/// its signature and the compatible "tz100-psu"). Installed, the card reboots a second after the reply, into the
/// new slot; the bundle file is deleted either way.
async fn bundle_upload(web: Web, head: Vec<u8>, mut stream: axum::body::BodyDataStream) -> Response {
    use tokio::io::AsyncWriteExt;
    if !web.rauc.available() {
        return failed(StatusCode::BAD_REQUEST, "this card has no RAUC slots: Linux is not updated over the network");
    }
    let path = std::path::PathBuf::from(rauc::BUNDLE_PATH);
    let received = async {
        let mut file = tokio::fs::File::create(&path).await.map_err(|e| format!("{}: {e}", path.display()))?;
        file.write_all(&head).await.map_err(|e| format!("writing the bundle: {e}"))?;
        let mut size = head.len() as u64;
        while let Some(chunk) = stream.next().await {
            let chunk = chunk.map_err(|_| "the upload broke off".to_string())?;
            size += chunk.len() as u64;
            if size > rauc::BUNDLE_MAX {
                return Err("larger than a Linux slot".to_string());
            }
            file.write_all(&chunk).await.map_err(|e| format!("writing the bundle: {e}"))?;
        }
        file.sync_all().await.map_err(|e| format!("writing the bundle: {e}"))?;
        Ok(size)
    }
    .await;
    let size = match received {
        Ok(size) => size,
        Err(message) => {
            let _ = tokio::fs::remove_file(&path).await;
            return failed(StatusCode::BAD_REQUEST, &message);
        }
    };
    let rauc_ = web.rauc.clone();
    let install_path = path.clone();
    let result = tokio::task::spawn_blocking(move || rauc_.install(&install_path))
        .await
        .unwrap_or_else(|_| Err("the install failed".into()));
    let _ = tokio::fs::remove_file(&path).await;
    match result {
        Ok(message) => {
            let scope = web.scope.clone();
            tokio::spawn(async move {
                tokio::time::sleep(Duration::from_secs(1)).await;
                eprintln!("psud: rebooting into the new Linux slot");
                scope.flush_session();
                // SAFETY: sync takes no arguments and cannot fail
                unsafe { libc::sync() };
                let _ = tokio::process::Command::new("reboot").status().await;
            });
            reply(StatusCode::OK, json!({"ok": true, "kind": "linux", "size": size, "message": "rebooting",
                                         "rauc": message}))
        }
        Err(message) => failed(StatusCode::BAD_REQUEST, &message),
    }
}

/// An FPGA application image (make_images.py's application_update.bin). Written and checked, then the FPGA
/// reloads from it a second after the reply (the card restarts), unless the FPGA has fallen back to the golden
/// image since its power-up: then the image waits for the next power cycle.
/// The golden FPGA image or the boot code (update.rs). The golden image is written only on a settled card,
/// checked and written until right, and restarts nothing: it is loaded at the next power-up. The boot code goes
/// into its second slot and is tried at once: the FPGA reloads from the application image a second after the
/// reply (the card restarts), as after an FPGA upload; after a fallback of the FPGA it waits for the next power
/// cycle. Not with the gate drivers powered.
async fn boot_upload(web: Web, body: Bytes, golden: bool) -> Response {
    let (update, scope) = (web.update.clone(), web.scope.clone());
    let result = tokio::task::spawn_blocking(move || {
        if scope.fpga.gate_power_on() != 0 {
            return Err("the gate drivers are powered: power the supply off first".to_string());
        }
        let written = if golden { update.install_golden(&body) } else { update.install_boot(&body) };
        written.map(|w| (w, update.fell_back()))
    })
    .await
    .unwrap_or_else(|_| Err("the install failed".into()));
    match result {
        Ok((written, fell_back)) => {
            let reloads = written.changed && !golden && !fell_back;
            if reloads {
                let update = web.update.clone();
                let scope = web.scope.clone();
                tokio::spawn(async move {
                    tokio::time::sleep(Duration::from_secs(1)).await;
                    scope.flush_session();
                    let _ = tokio::task::spawn_blocking(move || update.switch()).await;
                });
            }
            reply(StatusCode::OK, json!({
                "ok": true, "kind": if golden { "golden" } else { "boot" }, "size": written.size,
                "crc32": format!("{:08x}", written.crc32), "changed": written.changed,
                "message": match (written.changed, golden) {
                    (false, _) => "already in the flash: nothing written",
                    (true, true) => "written and read back: loaded at the next power-up",
                    // the page waits for the card on these two (web/update.js)
                    (true, false) if reloads => "trying",
                    (true, false) => "power cycle",
                },
            }))
        }
        Err(message) => failed(StatusCode::BAD_REQUEST, &message),
    }
}

async fn fpga_upload(web: Web, body: Bytes) -> Response {
    if FpgaUpdate::is_golden(&body) {
        return boot_upload(web, body, true).await;
    }
    let update = web.update.clone();
    let result = tokio::task::spawn_blocking(move || update.install(&body).map(|i| (i, update.fell_back())))
        .await
        .unwrap_or_else(|_| Err("the install failed".into()));
    match result {
        Ok((installed, fell_back)) => {
            if !fell_back {
                let update = web.update.clone();
                let scope = web.scope.clone();
                tokio::spawn(async move {
                    tokio::time::sleep(Duration::from_secs(1)).await;
                    scope.flush_session();
                    let _ = tokio::task::spawn_blocking(move || update.switch()).await;
                });
            }
            reply(StatusCode::OK, json!({
                "ok": true, "kind": "fpga", "size": installed.size, "crc32": format!("{:08x}", installed.crc32),
                "sequence": installed.sequence, "message": if fell_back { "power cycle" } else { "reconfiguring" },
            }))
        }
        Err(message) => failed(StatusCode::BAD_REQUEST, &message),
    }
}

// ------------------------------------------------------------------------------------------------- pages

fn content_type(name: &str) -> &'static str {
    match Path::new(name).extension().and_then(|e| e.to_str()).unwrap_or("") {
        "html" => "text/html; charset=utf-8",
        "js" => "text/javascript; charset=utf-8",
        "css" => "text/css; charset=utf-8",
        "json" => "application/json",
        "svg" => "image/svg+xml",
        "png" => "image/png",
        "ico" => "image/x-icon",
        "txt" | "uPlot" => "text/plain; charset=utf-8",
        _ => "application/octet-stream",
    }
}

async fn page(State(web): State<Web>, uri: Uri) -> Response {
    let mut name = uri.path().trim_start_matches('/').to_string();
    if name.is_empty() {
        name = "index.html".into();
    }
    if name.split('/').any(|part| part.is_empty() || part.starts_with('.')) {
        return StatusCode::NOT_FOUND.into_response();
    }
    for dir in [&web.files_dir, &web.web_dir] {
        if let Ok(data) = tokio::fs::read(dir.join(&name)).await {
            return ([(header::CONTENT_TYPE, content_type(&name)), (header::CACHE_CONTROL, "no-cache")], data)
                .into_response();
        }
        if let Ok(data) = tokio::fs::read(dir.join(format!("{name}.gz"))).await {
            let mut response = Response::new(Body::from(data));
            let headers = response.headers_mut();
            headers.insert(header::CONTENT_TYPE, HeaderValue::from_static(content_type(&name)));
            headers.insert(header::CONTENT_ENCODING, HeaderValue::from_static("gzip"));
            headers.insert(header::CACHE_CONTROL, HeaderValue::from_static("no-cache"));
            return response;
        }
    }
    StatusCode::NOT_FOUND.into_response()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names() {
        assert!(valid_name("scaling.json.gz"));
        assert!(!valid_name(".scope_settings.json"));
        assert!(!valid_name("../etc/passwd"));
        assert!(!valid_name("a/b"));
        assert!(!valid_name(""));
    }
}
