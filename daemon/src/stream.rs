//! The stream: the FPGA's continuous capture to a browser over a WebSocket on port 5004, as fast as the link
//! goes. A client connecting starts a continuous capture with the settings the pages have made (sample rate,
//! the eight sources) into the stream ring; each binary message is 720 segments of 91 records (65520 records of
//! eight int16 channels, sample-major, 1 MB), sent once the capture is MARGIN_RECORDS past its end. As the Ti60
//! card's stream (stream.c), but read by this process from the ring and sent through Linux's TCP: PLAN.md's
//! option (c). When the capture gets a ring ahead of what is still to be sent the data is gone: the stream ends
//! ("overrun", in the scope's status). One client at a time: a new one takes over ("new client").
//!
//! The WebSocket and its socket are psud's own here, not the web server's: the handshake read and answered by
//! hand, each message a frame header written before the samples. On the card the samples are not copied at all:
//! the socket sends the ring's pages by reference (MSG_ZEROCOPY), and the Ethernet DMA reads them where the scope's
//! DMA wrote them (PLAN.md phase 8; the copy into the socket was what held the stream at 106 MB/s). What TCP
//! sends again it reads from the ring again: the overrun check keeps a message's records from being overwritten
//! while it is sent, a retransmission much later would carry newer samples. The simulated capture is copied.
//!
//! /log?from=N on the same port follows the measurement log (measurement_log.rs) from its record N (or the oldest
//! the ring still holds): binary messages of the records as they come, each the first record's number (u64 little
//! endian) and whole records after it, sent from the log's ring by reference. A client that falls a ring behind is
//! dropped ("overrun" in the close), as the stream's.

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::time::Duration;

use axum::body::Bytes;
use tokio::io::Interest;
use tokio::net::{TcpListener, TcpStream};

use crate::capture::{RECORD_BYTES, STREAM_SEGMENT_RECORDS, STREAM_SEGMENTS};
use crate::config::CHANNELS;
use crate::measurement_log::{self, MeasurementLog};
use crate::scope::Scope;

const MESSAGE_RECORDS: u64 = STREAM_SEGMENTS * STREAM_SEGMENT_RECORDS;
/// the DMA counts a record when it takes it into its buffer and writes it to the memory later
const MARGIN_RECORDS: u64 = 256;
/// how far behind the capture a message may start and still be read whole before the ring laps it
const SAFE_LAG: u64 = 16384;
/// The same when the samples are sent by reference. What a send has handed to the socket is read from the ring only
/// when TCP sends it (and again if it sends it again), so the oldest record the socket still holds (not yet
/// acknowledged) must not be lapped: looked at before every send and every 20 ms while a send waits, with this
/// much room for what the capture writes in between (4 MB of records). Lapped, the connection is dropped at once
/// with all the socket holds, or a client that stalled would be sent newer samples as old ones.
const REFERENCED_LAG: u64 = 1 << 18;
const LAPPED: &str = "the ring lapped what the socket holds";
/// the client acknowledges nothing (its socket takes nothing) for this long: gone
const CLIENT_GONE: Duration = Duration::from_secs(3);

#[derive(Clone)]
pub struct Stream {
    scope: Arc<Scope>,
    generation: Arc<AtomicU32>,
    log: Option<Arc<MeasurementLog>>,
}

/// Serves the stream's port: each connection a WebSocket handshake, then the stream.
pub async fn serve(listener: TcpListener, scope: Arc<Scope>, log: Option<Arc<MeasurementLog>>) -> std::io::Result<()> {
    let stream = Stream { scope, generation: Arc::new(AtomicU32::new(0)), log };
    loop {
        let (tcp, _) = listener.accept().await?;
        let stream = stream.clone();
        tokio::spawn(async move {
            // without Nagle's algorithm: a message's frame header and its samples are written apart, and held
            // back the end of each message waited for the PC's delayed acknowledgement
            let _ = tcp.set_nodelay(true);
            if let Ok(Ok(path)) = tokio::time::timeout(Duration::from_secs(5), handshake(&tcp)).await {
                // /capture?id=N: a long capture from the ring; /log?from=N the measurement log; anything else the
                // stream
                if let Some(from) = path.strip_prefix("/log?from=") {
                    if let (Some(log), Ok(from)) = (stream.log.clone(), from.parse::<u64>()) {
                        follow_log(log, tcp, from).await;
                    }
                    return;
                }
                match path.strip_prefix("/capture?id=").map(|id| id.parse::<u32>()) {
                    Some(Ok(id)) => send_capture(stream.scope, tcp, id).await,
                    Some(Err(_)) => {}
                    None => run(stream, tcp).await,
                }
            }
        });
    }
}

/// The WebSocket handshake (RFC 6455): the request's headers read, 101 with the key's accept value written.
/// Gives the request's path.
async fn handshake(tcp: &TcpStream) -> std::io::Result<String> {
    let mut request = Vec::new();
    let mut chunk = [0u8; 2048];
    while !request.windows(4).any(|w| w == b"\r\n\r\n") {
        if request.len() > 16384 {
            return Err(std::io::Error::other("request too long"));
        }
        tcp.readable().await?;
        match tcp.try_read(&mut chunk) {
            Ok(0) => return Err(std::io::ErrorKind::UnexpectedEof.into()),
            Ok(n) => request.extend_from_slice(&chunk[..n]),
            Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {}
            Err(e) => return Err(e),
        }
    }
    let request = String::from_utf8_lossy(&request);
    let path = request.split_whitespace().nth(1).unwrap_or("/").to_string();
    match accept_value(&request) {
        Some(accept) => {
            let response = format!(
                "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\
                 Sec-WebSocket-Accept: {accept}\r\n\r\n"
            );
            write_all(tcp, response.as_bytes()).await.map(|_| path)
        }
        None => {
            let body = "a WebSocket only\n";
            let response = format!(
                "HTTP/1.1 400 Bad Request\r\nContent-Type: text/plain\r\nContent-Length: {}\r\n\
                 Connection: close\r\n\r\n{body}",
                body.len()
            );
            write_all(tcp, response.as_bytes()).await?;
            Err(std::io::Error::other("not a WebSocket request"))
        }
    }
}

/// the Sec-WebSocket-Accept value for a request's headers, if it asks for a WebSocket
fn accept_value(request: &str) -> Option<String> {
    let header = |name: &str| {
        request.lines().skip(1).find_map(|line| {
            let (n, v) = line.split_once(':')?;
            n.trim().eq_ignore_ascii_case(name).then(|| v.trim())
        })
    };
    if !header("upgrade")?.eq_ignore_ascii_case("websocket") {
        return None;
    }
    Some(tungstenite::handshake::derive_accept_key(header("sec-websocket-key")?.as_bytes()))
}

async fn write_all(tcp: &TcpStream, mut data: &[u8]) -> std::io::Result<()> {
    while !data.is_empty() {
        tcp.writable().await?;
        match tcp.try_write(data) {
            Ok(n) => data = &data[n..],
            Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {}
            Err(e) => return Err(e),
        }
    }
    Ok(())
}

/// the bytes the socket holds that the client has not acknowledged (SIOCOUTQ)
fn unacknowledged(tcp: &TcpStream) -> u64 {
    use std::os::fd::AsRawFd;
    let mut bytes: libc::c_int = 0;
    // SAFETY: the ioctl writes an int
    unsafe { libc::ioctl(tcp.as_raw_fd(), libc::TIOCOUTQ as _, &mut bytes) };
    bytes.max(0) as u64
}

/// Drops the connection with everything the socket still holds (a disconnect: the client gets a reset).
fn abort(tcp: &TcpStream) {
    use std::os::fd::AsRawFd;
    // SAFETY: connect to an address of no family disconnects a TCP socket; the structure is zeroed but its family
    let mut nowhere: libc::sockaddr = unsafe { std::mem::zeroed() };
    nowhere.sa_family = libc::AF_UNSPEC as _;
    unsafe { libc::connect(tcp.as_raw_fd(), &nowhere, std::mem::size_of::<libc::sockaddr>() as _) };
}

/// Sends memory the kernel has pages for by reference (MSG_ZEROCOPY: the socket must have SO_ZEROCOPY). Without
/// room for the kernel's bookkeeping (ENOBUFS) the piece is copied as usual. `lapped`, asked before every send
/// and every 20 ms of waiting with the bytes of this piece handed over so far, ends it with the error LAPPED.
async fn send_pages(tcp: &TcpStream, piece: &[u8], lapped: &(dyn Fn(usize) -> bool + Sync)) -> std::io::Result<()> {
    use std::os::fd::AsRawFd;
    let fd = tcp.as_raw_fd();
    let mut data = piece;
    while !data.is_empty() {
        if lapped(piece.len() - data.len()) {
            return Err(std::io::Error::other(LAPPED));
        }
        match tokio::time::timeout(Duration::from_millis(20), tcp.writable()).await {
            Ok(ready) => ready?,
            Err(_) => continue,
        }
        let sent = tcp.try_io(Interest::WRITABLE, || {
            // SAFETY: data is valid for its length; the kernel pins its pages for as long as it needs them
            let n = unsafe {
                libc::send(fd, data.as_ptr().cast(), data.len(), libc::MSG_ZEROCOPY | libc::MSG_NOSIGNAL | libc::MSG_DONTWAIT)
            };
            if n < 0 { Err(std::io::Error::last_os_error()) } else { Ok(n as usize) }
        });
        match sent {
            Ok(n) => {
                data = &data[n..];
                reap_notifications(tcp);
            }
            Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {}
            Err(e) if e.raw_os_error() == Some(libc::ENOBUFS) => {
                reap_notifications(tcp);
                return write_all(tcp, data).await;
            }
            Err(e) => return Err(e),
        }
    }
    Ok(())
}

/// Takes the kernel's notifications of zero-copy sends completed off the socket's error queue (they would pile
/// up there). True if one says the kernel copied the data after all.
fn reap_notifications(tcp: &TcpStream) -> bool {
    use std::os::fd::AsRawFd;
    const SO_EE_ORIGIN_ZEROCOPY: u8 = 5;
    const SO_EE_CODE_ZEROCOPY_COPIED: u8 = 1;
    let mut copied = false;
    loop {
        let mut control = [0u64; 16];
        // SAFETY: a zeroed msghdr with a control buffer of its stated size is what recvmsg expects
        let mut message: libc::msghdr = unsafe { std::mem::zeroed() };
        message.msg_control = control.as_mut_ptr().cast();
        message.msg_controllen = std::mem::size_of_val(&control) as _;
        if unsafe { libc::recvmsg(tcp.as_raw_fd(), &mut message, libc::MSG_ERRQUEUE | libc::MSG_DONTWAIT) } < 0 {
            return copied;
        }
        // SAFETY: the control messages recvmsg has written into the buffer
        unsafe {
            let mut header = libc::CMSG_FIRSTHDR(&message);
            while !header.is_null() {
                let error = std::ptr::read_unaligned(libc::CMSG_DATA(header) as *const libc::sock_extended_err);
                if error.ee_origin == SO_EE_ORIGIN_ZEROCOPY && error.ee_code & SO_EE_CODE_ZEROCOPY_COPIED != 0 {
                    copied = true;
                }
                header = libc::CMSG_NXTHDR(&message, header);
            }
        }
    }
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
async fn watch_client(tcp: Arc<TcpStream>, closed: Arc<AtomicBool>) {
    let mut buffer = Vec::new();
    let mut chunk = [0u8; 4096];
    loop {
        if tcp.readable().await.is_err() {
            break;
        }
        match tcp.try_read(&mut chunk) {
            Ok(0) => break,
            Ok(n) => buffer.extend_from_slice(&chunk[..n]),
            Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => continue,
            Err(_) => break,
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

/// A long capture (scope.rs's, left in the ring): one binary message of its records, sent from the ring by
/// reference as the stream's messages are, then the close. The scope waits with its next capture until this is
/// through.
async fn send_capture(scope: Arc<Scope>, tcp: TcpStream, id: u32) {
    let Some((in_ring, length)) = scope.take_long_capture(id) else {
        let mut frame = frame_header(0x8, 2);
        frame.extend_from_slice(&1000u16.to_be_bytes());
        let _ = write_all(&tcp, &frame).await;
        return;
    };
    let started = std::time::Instant::now();
    let by_reference = {
        use std::os::fd::AsRawFd;
        let on: libc::c_int = 1;
        // SAFETY: an int option of the socket
        unsafe { libc::setsockopt(tcp.as_raw_fd(), libc::SOL_SOCKET, libc::SO_ZEROCOPY, (&raw const on).cast(), 4) == 0 }
    };
    let sent = tokio::time::timeout(Duration::from_secs(55), async {
        // (the view whole in this block: its pointer alone is not Sync)
        let (view, start) = (in_ring.view, in_ring.start);
        write_all(&tcp, &frame_header(0x2, length as usize * RECORD_BYTES)).await?;
        let mut done = 0u64;
        while done < length as u64 {
            let at = (start + done) % view.records;
            let n = (length as u64 - done).min(view.records - at);
            // SAFETY: records at..at+n lie inside the ring's mapping, which lives as long as the process; the scope
            // does not arm (and so write the ring) until long_capture_sent
            let piece = unsafe {
                std::slice::from_raw_parts(view.base.add(at as usize * RECORD_BYTES), n as usize * RECORD_BYTES)
            };
            if by_reference {
                // the scope does not write the ring while a capture is sent: nothing laps it
                send_pages(&tcp, piece, &|_| false).await?;
            } else {
                write_all(&tcp, piece).await?;
            }
            done += n;
        }
        let mut frame = frame_header(0x8, 2);
        frame.extend_from_slice(&1000u16.to_be_bytes());
        write_all(&tcp, &frame).await
    })
    .await;
    // what was sent by reference has been read from the ring only once TCP has it acknowledged: wait for the
    // client's close (or 2 s) before the scope may write the ring again
    let mut rest = [0u8; 256];
    let _ = tokio::time::timeout(Duration::from_secs(2), async {
        loop {
            if tcp.readable().await.is_err() {
                break;
            }
            match tcp.try_read(&mut rest) {
                Ok(0) => break,
                Err(e) if e.kind() != std::io::ErrorKind::WouldBlock => break,
                _ => {}
            }
        }
    })
    .await;
    scope.long_capture_sent();
    eprintln!(
        "psud: capture {id}: {length} records from the ring in {:.2} s{}",
        started.elapsed().as_secs_f64(),
        match sent { Ok(Ok(())) => "", _ => ", not completed" }
    );
}

/// the most records of a log message (1 MB), and the fewest worth a message unless LOG_WAIT has passed
const LOG_MESSAGE_RECORDS: u64 = 1 << 16;
const LOG_MESSAGE_MIN: u64 = 4096;
const LOG_WAIT: Duration = Duration::from_millis(20);
/// what the socket may hold unacknowledged of the log (its send buffer), so that it stays well inside the ring
const LOG_SEND_BUFFER: libc::c_int = 1 << 20;

/// The measurement log followed from record `from`: messages of the records as they come, each its first record's
/// number and the records, from the log's ring by reference, until the client closes or falls a ring behind.
async fn follow_log(log: Arc<MeasurementLog>, tcp: TcpStream, from: u64) {
    use std::os::fd::AsRawFd;
    let view = log.view();
    let ring = view.records;
    let by_reference = {
        let on: libc::c_int = 1;
        let buffer: libc::c_int = LOG_SEND_BUFFER;
        // SAFETY: int options of the socket; the send buffer kept small: what it holds is read from the ring later
        unsafe {
            libc::setsockopt(tcp.as_raw_fd(), libc::SOL_SOCKET, libc::SO_SNDBUF, (&raw const buffer).cast(), 4);
            libc::setsockopt(tcp.as_raw_fd(), libc::SOL_SOCKET, libc::SO_ZEROCOPY, (&raw const on).cast(), 4) == 0
        }
    };
    let tcp = Arc::new(tcp);
    let closed = Arc::new(AtomicBool::new(false));
    tokio::spawn(watch_client(tcp.clone(), closed.clone()));
    // the oldest record the socket still holds, `handed` records having gone to it, must stay a margin away from
    // what the FPGA writes
    let (tcp_for_check, log_for_check) = (tcp.clone(), log.clone());
    let lapped = move |handed: u64| {
        let oldest = handed.saturating_sub(unacknowledged(&tcp_for_check) / measurement_log::RECORD_BYTES as u64);
        log_for_check.written() > oldest + ring - REFERENCED_LAG / 4
    };
    let (mut next, _) = measurement_log::span(from, log.written(), ring, 0);
    let started = std::time::Instant::now();
    let first = next;
    let mut waited = std::time::Instant::now();
    let end = loop {
        if closed.load(Ordering::SeqCst) {
            break "client closed";
        }
        let written = log.written();
        if lapped(next) {
            break "overrun";
        }
        let available = written - next;
        if available == 0 || (available < LOG_MESSAGE_MIN && waited.elapsed() < LOG_WAIT) {
            tokio::time::sleep(Duration::from_millis(2)).await;
            continue;
        }
        let count = available.min(LOG_MESSAGE_RECORDS);
        let sent = tokio::time::timeout(CLIENT_GONE, async {
            let view = view; // the view whole in this block: its pointer alone is not Sync
            let mut header = frame_header(0x2, 8 + count as usize * measurement_log::RECORD_BYTES);
            header.extend_from_slice(&next.to_le_bytes());
            write_all(&tcp, &header).await?;
            let mut done = 0u64;
            while done < count {
                let at = (next + done) % ring;
                let n = (count - done).min(ring - at);
                // SAFETY: records at..at+n lie inside the log's ring mapping, which lives as long as the process;
                // the FPGA writing over them is caught by the lap check
                let piece = unsafe {
                    std::slice::from_raw_parts(view.base.add(at as usize * measurement_log::RECORD_BYTES),
                                               n as usize * measurement_log::RECORD_BYTES)
                };
                if by_reference {
                    let start = next + done;
                    send_pages(&tcp, piece, &|bytes| lapped(start + (bytes / measurement_log::RECORD_BYTES) as u64))
                        .await?;
                } else {
                    write_all(&tcp, piece).await?;
                }
                done += n;
            }
            Ok::<(), std::io::Error>(())
        })
        .await;
        if by_reference {
            reap_notifications(&tcp);
        }
        match sent {
            Ok(Ok(())) => {}
            Ok(Err(e)) if e.to_string() == LAPPED => break "overrun",
            Ok(Err(_)) => break "client reset",
            Err(_) => break "client gone",
        }
        if !by_reference && log.written() > next + ring - REFERENCED_LAG / 4 {
            break "overrun";
        }
        next += count;
        waited = std::time::Instant::now();
    };
    if by_reference && (end == "overrun" || end == "client gone") {
        abort(&tcp);
    }
    let mut close = 1000u16.to_be_bytes().to_vec();
    close.extend_from_slice(end.as_bytes());
    let mut frame = frame_header(0x8, close.len());
    frame.extend_from_slice(&close);
    let _ = tokio::time::timeout(Duration::from_secs(1), write_all(&tcp, &frame)).await;
    // SAFETY: the socket's descriptor; the reader's task still holds the socket
    unsafe { libc::shutdown(tcp.as_raw_fd(), libc::SHUT_WR) };
    eprintln!("psud: measurement log followed: {end}, records {first}..{next} in {:.2} s",
              started.elapsed().as_secs_f64());
}

/// A stream that does not start: why, in the status and in the close frame.
async fn end_unstarted(scope: &Scope, tcp: &TcpStream, end: &'static str) {
    scope.set_streaming(false, Some(end));
    let mut close = 1011u16.to_be_bytes().to_vec();
    close.extend_from_slice(end.as_bytes());
    let mut frame = frame_header(0x8, close.len());
    frame.extend_from_slice(&close);
    let _ = tokio::time::timeout(Duration::from_secs(1), write_all(tcp, &frame)).await;
}

/// a stream's end when a script holds the card (scope.rs): the capture is the script's then
const HELD: &str = "held by a script";

async fn run(stream: Stream, tcp: TcpStream) {
    if stream.scope.held() {
        return end_unstarted(&stream.scope, &tcp, HELD).await;
    }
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
    if ring == 0 {
        // no memory for the scope's ring (capture.rs, NoCapture)
        return end_unstarted(&scope, &tcp, "no scope").await;
    }
    scope.set_streaming(true, None);
    let tcp = Arc::new(tcp);
    let closed = Arc::new(AtomicBool::new(false));
    tokio::spawn(watch_client(tcp.clone(), closed.clone()));
    // the ring's pages by reference, if the socket takes the option (Linux 4.14 on)
    let by_reference = view.is_some() && {
        use std::os::fd::AsRawFd;
        let on: libc::c_int = 1;
        // SAFETY: an int option of the socket
        unsafe { libc::setsockopt(tcp.as_raw_fd(), libc::SOL_SOCKET, libc::SO_ZEROCOPY, (&raw const on).cast(), 4) == 0 }
    };
    let mut copied = false; // the kernel said it copied a zero-copy send (a device that cannot gather, loopback)
    // by reference: is the oldest record the socket holds about to be written over? `handed` records of the
    // stream have gone to the socket
    let tcp_for_check = tcp.clone();
    let scope_for_check = scope.clone();
    let lapped = move |handed: u64| {
        let oldest = handed.saturating_sub(unacknowledged(&tcp_for_check) / RECORD_BYTES as u64);
        scope_for_check.capture.lock().unwrap().stream_written() > oldest + ring - REFERENCED_LAG
    };
    let message_bytes = MESSAGE_RECORDS as usize * CHANNELS * 2;
    let header = frame_header(0x2, message_bytes);
    let mut next = 0u64; // the first record of the next message
    let started = std::time::Instant::now();
    let (mut writing, mut waits) = (Duration::ZERO, 0u64); // time inside the socket writes; waits for records
    let end = loop {
        if stream.generation.load(Ordering::SeqCst) != me {
            break "new client";
        }
        if scope.held() {
            break HELD;
        }
        if closed.load(Ordering::SeqCst) {
            break "client closed";
        }
        let written = scope.capture.lock().unwrap().stream_written();
        if written > next + ring - SAFE_LAG || (by_reference && lapped(next)) {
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
            write_all(&tcp, &header).await?;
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
                        if by_reference {
                            let start = next + done;
                            send_pages(&tcp, piece, &|bytes| lapped(start + (bytes / RECORD_BYTES) as u64)).await?;
                        } else {
                            write_all(&tcp, piece).await?;
                        }
                        done += n;
                    }
                }
                None => {
                    let mut buffer = vec![0i16; MESSAGE_RECORDS as usize * CHANNELS];
                    scope.capture.lock().unwrap().stream_read(next, &mut buffer);
                    write_all(&tcp, &to_bytes(buffer)).await?;
                }
            }
            Ok::<(), std::io::Error>(())
        })
        .await;
        writing += write_started.elapsed();
        if by_reference {
            copied |= reap_notifications(&tcp);
        }
        match sent {
            Ok(Ok(())) => {}
            Ok(Err(e)) if e.to_string() == LAPPED => {
                scope.stream_overrun();
                break "overrun";
            }
            Ok(Err(_)) => break "client reset",
            Err(_) => break "client gone",
        }
        // sent whole: was the ring lapped while the kernel copied it (by reference: what the socket holds)?
        let lapped_meanwhile = if by_reference {
            lapped(next + MESSAGE_RECORDS)
        } else {
            scope.capture.lock().unwrap().stream_written() > next + ring - SAFE_LAG / 2
        };
        if lapped_meanwhile {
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
    // By reference, an end that leaves the client behind drops the connection with what the socket holds: sent
    // later it would be read from a ring written over since. The pages take the reason from the scope's status.
    if by_reference && (end == "overrun" || end == "client gone") {
        abort(&tcp);
    }
    let mut close = 1000u16.to_be_bytes().to_vec();
    close.extend_from_slice(end.as_bytes());
    let mut frame = frame_header(0x8, close.len());
    frame.extend_from_slice(&close);
    let _ = tokio::time::timeout(Duration::from_secs(1), write_all(&tcp, &frame)).await;
    // SAFETY: the socket's descriptor; the reader's task still holds the socket, the client sees the end now
    unsafe { libc::shutdown(std::os::fd::AsRawFd::as_raw_fd(&*tcp), libc::SHUT_WR) };
    // where the time went: inside the socket writes (the network's pace) or waiting for records (the sample rate's)
    eprintln!(
        "psud: stream ended: {end}, {next} records in {:.2} s, {:.2} s in socket writes, {waits} waits for records, {}",
        started.elapsed().as_secs_f64(),
        writing.as_secs_f64(),
        match (by_reference, copied) {
            (true, false) => "sent by reference",
            (true, true) => "by reference asked, the kernel copied",
            (false, _) => "copied",
        }
    );
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_handshake_answers_a_websocket_request_only() {
        // RFC 6455's example key and its accept value
        let request = "GET / HTTP/1.1\r\nHost: card\r\nupgrade: WebSocket\r\nConnection: Upgrade\r\n\
                       Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n";
        assert_eq!(accept_value(request).as_deref(), Some("s3pPLMBiTxaQ9kYGzzhZRbK+xOo="));
        assert_eq!(accept_value("GET / HTTP/1.1\r\nHost: card\r\n\r\n"), None);
        assert_eq!(accept_value("GET / HTTP/1.1\r\nUpgrade: websocket\r\n\r\n"), None);
    }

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
