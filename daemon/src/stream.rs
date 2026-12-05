//! The stream: the FPGA's continuous capture to a browser over a WebSocket on port 5004, as fast as the link
//! goes. A client connecting starts a continuous capture with the settings the pages have made (sample rate,
//! the eight sources) into the stream ring; each binary message is 720 segments of 91 records (65520 records of
//! eight int16 channels, sample-major, 1 MB), sent once the capture is MARGIN_RECORDS past its end. As the Ti60
//! card's stream (stream.c), but read by this process from the ring and sent through Linux's TCP: PLAN.md's
//! option (c). When the capture gets a ring ahead of what is still to be sent the data is gone: the stream ends
//! ("overrun", in the scope's status). One client at a time: a new one takes over ("new client").
//!
//! The WebSocket is psud's own here, not the web server's: the upgrade through hyper, and each message a frame
//! header written before the samples, which go to the socket straight from the ring's mapping (the kernel's copy
//! the only one; PLAN.md phase 8). The simulated capture is copied out first.

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::time::Duration;

use axum::Router;
use axum::body::{Body, Bytes};
use axum::extract::{Request, State};
use axum::http::{StatusCode, header};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use hyper_util::rt::TokioIo;
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};

use crate::capture::{RECORD_BYTES, STREAM_SEGMENT_RECORDS, STREAM_SEGMENTS};
use crate::config::CHANNELS;
use crate::scope::Scope;

const MESSAGE_RECORDS: u64 = STREAM_SEGMENTS * STREAM_SEGMENT_RECORDS;
/// the DMA counts a record when it takes it into its buffer and writes it to the memory later
const MARGIN_RECORDS: u64 = 256;
/// how far behind the capture a message may start and still be read whole before the ring laps it
const SAFE_LAG: u64 = 16384;
/// the client acknowledges nothing (its socket takes nothing) for this long: gone
const CLIENT_GONE: Duration = Duration::from_secs(3);

#[derive(Clone)]
pub struct Stream {
    scope: Arc<Scope>,
    generation: Arc<AtomicU32>,
}

pub fn router(scope: Arc<Scope>) -> Router {
    Router::new()
        .route("/", get(connect))
        .with_state(Stream { scope, generation: Arc::new(AtomicU32::new(0)) })
}

/// The WebSocket handshake (RFC 6455): 101 with the key's accept value, then the connection is this module's.
async fn connect(State(stream): State<Stream>, request: Request) -> Response {
    let wants_websocket = request
        .headers()
        .get(header::UPGRADE)
        .and_then(|v| v.to_str().ok())
        .is_some_and(|v| v.eq_ignore_ascii_case("websocket"));
    let Some(key) = request.headers().get("sec-websocket-key").cloned() else {
        return (StatusCode::BAD_REQUEST, "a WebSocket only").into_response();
    };
    if !wants_websocket {
        return (StatusCode::BAD_REQUEST, "a WebSocket only").into_response();
    }
    let accept = tungstenite::handshake::derive_accept_key(key.as_bytes());
    let upgrade = hyper::upgrade::on(request);
    tokio::spawn(async move {
        match upgrade.await {
            Ok(upgraded) => run(stream, TokioIo::new(upgraded)).await,
            Err(e) => eprintln!("psud: stream upgrade: {e}"),
        }
    });
    Response::builder()
        .status(StatusCode::SWITCHING_PROTOCOLS)
        .header(header::UPGRADE, "websocket")
        .header(header::CONNECTION, "Upgrade")
        .header("sec-websocket-accept", accept)
        .body(Body::empty())
        .unwrap()
}

/// A message's samples as the message body without another copy: int16 little endian is the stream's format, and
/// the card and the PCs are little endian (the simulated capture's samples are copied once, into this buffer).
struct Samples(Vec<i16>);

impl AsRef<[u8]> for Samples {
    fn as_ref(&self) -> &[u8] {
        // SAFETY: an i16 slice seen as its bytes: same memory, twice the length, u8 needs no alignment
        unsafe { std::slice::from_raw_parts(self.0.as_ptr() as *const u8, self.0.len() * 2) }
    }
}

#[cfg(target_endian = "little")]
fn to_bytes(records: Vec<i16>) -> Bytes {
    Bytes::from_owner(Samples(records))
}

#[cfg(not(target_endian = "little"))]
fn to_bytes(records: Vec<i16>) -> Bytes {
    Bytes::from(records.iter().flat_map(|r| r.to_le_bytes()).collect::<Vec<u8>>())
}

/// a server frame's header (FIN, no mask) for a payload of n bytes
fn frame_header(opcode: u8, n: usize) -> Vec<u8> {
    let mut h = vec![0x80 | opcode];
    if n < 126 {
        h.push(n as u8);
    } else if n < 65536 {
        h.push(126);
        h.extend_from_slice(&(n as u16).to_be_bytes());
    } else {
        h.push(127);
        h.extend_from_slice(&(n as u64).to_be_bytes());
    }
    h
}

/// The client's frames: none matter but a close; the connection's end or a close frame sets closed.
async fn watch_client<R: AsyncRead + Unpin>(mut reader: R, closed: Arc<AtomicBool>) {
    let mut buffer = Vec::new();
    let mut chunk = [0u8; 4096];
    loop {
        match reader.read(&mut chunk).await {
            Ok(0) | Err(_) => break,
            Ok(n) => buffer.extend_from_slice(&chunk[..n]),
        }
        // whole frames: 2 bytes, the extended length, the 4 byte mask, the payload
        loop {
            if buffer.len() < 2 {
                break;
            }
            let opcode = buffer[0] & 0x0f;
            let (length, at) = match buffer[1] & 0x7f {
                126 if buffer.len() >= 4 => (u16::from_be_bytes([buffer[2], buffer[3]]) as usize, 4),
                127 if buffer.len() >= 10 => (u64::from_be_bytes(buffer[2..10].try_into().unwrap()) as usize, 10),
                126 | 127 => break,
                n => (n as usize, 2),
            };
            let mask = if buffer[1] & 0x80 != 0 { 4 } else { 0 };
            if buffer.len() < at + mask + length {
                break;
            }
            if opcode == 0x8 {
                closed.store(true, Ordering::SeqCst);
                return;
            }
            buffer.drain(..at + mask + length);
        }
    }
    closed.store(true, Ordering::SeqCst);
}

async fn run<S: AsyncRead + AsyncWrite + Send + 'static>(stream: Stream, io: S) {
    let me = stream.generation.fetch_add(1, Ordering::SeqCst) + 1;
    let scope = stream.scope;
    // the one before ours ends at its next look ("new client"); the capture restarts for this one
    tokio::time::sleep(Duration::from_millis(20)).await;
    let config = scope.config();
    let (ring, view) = {
        let mut capture = scope.capture.lock().unwrap();
        capture.stream_start(&config);
        (capture.stream_ring_records(), capture.stream_ring_view())
    };
    scope.set_streaming(true, None);
    let (reader, mut writer) = tokio::io::split(io);
    let closed = Arc::new(AtomicBool::new(false));
    tokio::spawn(watch_client(reader, closed.clone()));
    let message_bytes = MESSAGE_RECORDS as usize * CHANNELS * 2;
    let header = frame_header(0x2, message_bytes);
    let mut next = 0u64; // the first record of the next message
    let started = std::time::Instant::now();
    let (mut writing, mut waits) = (Duration::ZERO, 0u64); // time inside the socket writes; waits for records
    let end = loop {
        if stream.generation.load(Ordering::SeqCst) != me {
            break "new client";
        }
        if closed.load(Ordering::SeqCst) {
            break "client closed";
        }
        let written = scope.capture.lock().unwrap().stream_written();
        if written > next + ring - SAFE_LAG {
            scope.stream_overrun();
            break "overrun";
        }
        if written < next + MESSAGE_RECORDS + MARGIN_RECORDS {
            waits += 1;
            tokio::time::sleep(Duration::from_millis(1)).await;
            continue;
        }
        let write_started = std::time::Instant::now();
        let sent = tokio::time::timeout(CLIENT_GONE, async {
            writer.write_all(&header).await?;
            match view {
                // the card: the ring's records next.. straight from its mapping, in at most two pieces
                Some(v) => {
                    let mut done = 0u64;
                    while done < MESSAGE_RECORDS {
                        let at = (next + done) % v.records;
                        let n = (MESSAGE_RECORDS - done).min(v.records - at);
                        // one write a piece: writes of 32 to 512 kB were measured slower (46 to 83 MB/s for 85)
                        // SAFETY: records at..at+n lie inside the ring's mapping (RingView), which lives as long
                        // as the process; the DMA may overwrite them meanwhile, caught by the lap check below
                        let piece = unsafe {
                            std::slice::from_raw_parts(v.base.add(at as usize * RECORD_BYTES), n as usize * RECORD_BYTES)
                        };
                        writer.write_all(piece).await?;
                        done += n;
                    }
                }
                None => {
                    let mut buffer = vec![0i16; MESSAGE_RECORDS as usize * CHANNELS];
                    scope.capture.lock().unwrap().stream_read(next, &mut buffer);
                    writer.write_all(&to_bytes(buffer)).await?;
                }
            }
            Ok::<(), std::io::Error>(())
        })
        .await;
        writing += write_started.elapsed();
        match sent {
            Ok(Ok(())) => {}
            Ok(Err(_)) => break "client reset",
            Err(_) => break "client gone",
        }
        // sent whole: was the ring lapped while the kernel copied it?
        if scope.capture.lock().unwrap().stream_written() > next + ring - SAFE_LAG / 2 {
            scope.stream_overrun();
            break "overrun";
        }
        next += MESSAGE_RECORDS;
    };
    // the capture is the scope's again unless a new client has it
    if stream.generation.load(Ordering::SeqCst) == me {
        scope.capture.lock().unwrap().stream_stop();
        scope.set_streaming(false, Some(end));
    } else {
        scope.set_streaming(true, Some(end));
    }
    let mut close = 1000u16.to_be_bytes().to_vec();
    close.extend_from_slice(end.as_bytes());
    let mut frame = frame_header(0x8, close.len());
    frame.extend_from_slice(&close);
    let _ = tokio::time::timeout(Duration::from_secs(1), writer.write_all(&frame)).await;
    let _ = writer.shutdown().await;
    // where the time went: inside the socket writes (the network's pace) or waiting for records (the sample rate's)
    eprintln!(
        "psud: stream ended: {end}, {next} records in {:.2} s, {:.2} s in socket writes, {waits} waits for records",
        started.elapsed().as_secs_f64(),
        writing.as_secs_f64()
    );
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn frame_headers_carry_the_length_in_the_shortest_form() {
        assert_eq!(frame_header(0x2, 5), vec![0x82, 5]);
        assert_eq!(frame_header(0x8, 300), vec![0x88, 126, 1, 44]);
        assert_eq!(frame_header(0x2, 1048320), vec![0x82, 127, 0, 0, 0, 0, 0, 0x0f, 0xff, 0x00]);
    }

    #[test]
    fn a_message_is_its_samples_int16_little_endian() {
        let bytes = to_bytes(vec![1, -2, 0x1234]);
        assert_eq!(&bytes[..], &[1, 0, 0xfe, 0xff, 0x34, 0x12]);
    }
}
