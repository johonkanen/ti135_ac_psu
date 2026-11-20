//! The board's web server: the pages (web/), the /ws WebSocket of the scope and the supply, the /files store the
//! pages keep their settings in (and the web pages themselves, uploaded), and /update.
//!
//! A page is looked up in the files directory first (uploaded, writable), then in the web directory (the pages
//! of the root filesystem); name.gz stands for name, sent gzip encoded (the pages upload their files gzipped).

use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use axum::Router;
use axum::body::{Body, Bytes};
use axum::extract::ws::{Message, WebSocket, WebSocketUpgrade};
use axum::extract::{Path as UrlPath, State};
use axum::http::{HeaderValue, StatusCode, Uri, header};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use futures_util::{SinkExt, StreamExt};
use serde_json::json;
use tokio::sync::broadcast::error::RecvError;

use crate::scope::{Out, Scope};

/// a page heard nothing from for this long is gone (every page sends a heartbeat each second)
const CLIENT_GONE: Duration = Duration::from_secs(10);
const NAME_MAX: usize = 64;

#[derive(Clone)]
pub struct Web {
    pub scope: Arc<Scope>,
    pub web_dir: PathBuf,
    pub files_dir: PathBuf,
}

pub fn router(web: Web) -> Router {
    Router::new()
        .route("/ws", get(ws))
        .route("/files/", get(list_files))
        .route("/files/{name}", get(get_file).post(put_file).delete(delete_file))
        .route("/update", get(update_state).post(update_upload))
        .fallback(get(page))
        .with_state(web)
}

// ------------------------------------------------------------------------------------------------- /ws

async fn ws(State(web): State<Web>, upgrade: WebSocketUpgrade) -> Response {
    upgrade.max_message_size(1 << 20).on_upgrade(move |socket| client(web.scope, socket))
}

async fn client(scope: Arc<Scope>, socket: WebSocket) {
    let mut rx = scope.subscribe();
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
                    let _ = tokio::task::spawn_blocking(move || scope.handle_command(&text)).await;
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

// ------------------------------------------------------------------------------------------------- /update

/// The update page's state. The Tz100 card's update scheme (FPGA application image in the flash, Linux on the
/// eMMC) is not written yet (PLAN.md): the FPGA's version register and no slots.
async fn update_state(State(web): State<Web>) -> Response {
    let scope = web.scope.clone();
    let version = tokio::task::spawn_blocking(move || scope.fpga.fpga_version()).await.unwrap_or(0);
    reply(StatusCode::OK, json!({
        "ok": true,
        "fpga": {"role": "golden", "version": format!("{version:08x}")},
        "slots": [],
        "running": -1,
    }))
}

async fn update_upload() -> Response {
    failed(StatusCode::NOT_IMPLEMENTED, "updates are not written yet for the Tz100 card")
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
