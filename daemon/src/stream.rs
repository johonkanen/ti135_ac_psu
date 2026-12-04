//! The stream: the FPGA's continuous capture to a browser over a WebSocket on port 5004, as fast as the link
//! goes. A client connecting starts a continuous capture with the settings the pages have made (sample rate,
//! the eight sources) into the stream ring; each binary message is 720 segments of 91 records (65520 records of
//! eight int16 channels, sample-major, 1 MB), sent once the capture is MARGIN_RECORDS past its end. As the Ti60
//! card's stream (stream.c), but read by this process from the ring and sent through Linux's TCP: PLAN.md's
//! option (c). When the capture gets a ring ahead of what is still to be sent the data is gone: the stream ends
//! ("overrun", in the scope's status). One client at a time: a new one takes over ("new client").

use std::sync::Arc;
use std::sync::atomic::{AtomicU32, Ordering};
use std::time::Duration;

use axum::Router;
use axum::body::Bytes;
use axum::extract::State;
use axum::extract::ws::{CloseFrame, Message, WebSocket, WebSocketUpgrade};
use axum::response::Response;
use axum::routing::get;
use futures_util::{SinkExt, StreamExt};

use crate::capture::{STREAM_SEGMENT_RECORDS, STREAM_SEGMENTS};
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

async fn connect(State(stream): State<Stream>, upgrade: WebSocketUpgrade) -> Response {
    upgrade.on_upgrade(move |socket| run(stream, socket))
}

/// A message's samples as the message body without another copy: int16 little endian is the stream's format, and
/// the card and the PCs are little endian (the samples are copied once, out of the ring into this buffer).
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

async fn run(stream: Stream, socket: WebSocket) {
    let me = stream.generation.fetch_add(1, Ordering::SeqCst) + 1;
    let scope = stream.scope;
    // the one before ours ends at its next look ("new client"); the capture restarts for this one
    tokio::time::sleep(Duration::from_millis(20)).await;
    let config = scope.config();
    let ring = {
        let mut capture = scope.capture.lock().unwrap();
        capture.stream_start(&config);
        capture.stream_ring_records()
    };
    scope.set_streaming(true, None);
    let (mut sink, mut incoming) = socket.split();
    let mut next = 0u64; // the first record of the next message
    let end = loop {
        if stream.generation.load(Ordering::SeqCst) != me {
            break "new client";
        }
        // the client's close or reset, without waiting for it
        if let Some(Some(message)) = futures_util::FutureExt::now_or_never(incoming.next()) {
            match message {
                Ok(Message::Close(_)) => break "client closed",
                Err(_) => break "client reset",
                Ok(_) => {}
            }
        }
        let written = scope.capture.lock().unwrap().stream_written();
        if written > next + ring - SAFE_LAG {
            scope.stream_overrun();
            break "overrun";
        }
        if written < next + MESSAGE_RECORDS + MARGIN_RECORDS {
            tokio::time::sleep(Duration::from_millis(1)).await;
            continue;
        }
        let mut buffer = vec![0i16; MESSAGE_RECORDS as usize * CHANNELS];
        scope.capture.lock().unwrap().stream_read(next, &mut buffer);
        // read whole: was the ring lapped while it was read?
        if scope.capture.lock().unwrap().stream_written() > next + ring - SAFE_LAG / 2 {
            scope.stream_overrun();
            break "overrun";
        }
        match tokio::time::timeout(CLIENT_GONE, sink.send(Message::Binary(to_bytes(buffer)))).await {
            Ok(Ok(())) => {}
            Ok(Err(_)) => break "client reset",
            Err(_) => break "client gone",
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
    let _ = sink.send(Message::Close(Some(CloseFrame { code: 1000, reason: end.into() }))).await;
    eprintln!("psud: stream ended: {end}, {next} records");
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_message_is_its_samples_int16_little_endian() {
        let bytes = to_bytes(vec![1, -2, 0x1234]);
        assert_eq!(&bytes[..], &[1, 0, 0xfe, 0xff, 0x34, 0x12]);
    }
}
