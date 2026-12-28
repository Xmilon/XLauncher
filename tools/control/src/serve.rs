//! `serve`: the iPhone's screen as live H.264 and its touch screen, on 127.0.0.1 for the VS Code extension and
//! mirror.html. The protocol is in docs/device-protocol.md.

use crate::{Any, Phone, command::{Command, Point}, h264, provider};
use base64::Engine;
use idevice::{IdeviceService, core_device::{build_keyframe_request, hid::TouchscreenContact}, lockdown::LockdownClient, provider::IdeviceProvider};
use serde_json::{Value, json};
use sha1::{Digest, Sha1};
use std::{fs::File, io, sync::{Arc, Mutex}, time::Duration};
use tokio::{
    io::{AsyncBufReadExt, AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, BufReader},
    net::{TcpListener, TcpStream},
    sync::{Notify, broadcast, mpsc, oneshot},
    time::{Instant, sleep, timeout},
};

const CONFIG: u8 = 1;
const DELTA: u8 = 2;
const KEY: u8 = 4;

type Message = Arc<Vec<u8>>;

enum Ask {
    Touch { touching: bool, at: Point, first: bool },
    Text(String),
    Key(&'static str),
    Shot(oneshot::Sender<Result<Vec<u8>, String>>),
}

struct Shared {
    info: Mutex<Value>,
    /// Sent first to every new viewer, so its decoder can start.
    config: Mutex<Option<Message>>,
    frames: broadcast::Sender<Message>,
    keyframe: Notify,
    asks: mpsc::Sender<Ask>,
    start: Instant,
    port: u16,
}

pub async fn run(port: u16) -> Result<(), Any> {
    let listener = TcpListener::bind(("127.0.0.1", port)).await?;
    eprintln!("Open http://127.0.0.1:{port}/mirror.html to see the iPhone. Ctrl+C stops.");
    let (asks, received) = mpsc::channel(256);
    let shared = Arc::new(Shared {
        info: Mutex::new(json!({"device": null})), config: Mutex::new(None), frames: broadcast::channel(256).0,
        keyframe: Notify::new(), asks, start: Instant::now(), port,
    });
    let serve = async {
        loop {
            let (socket, _) = listener.accept().await?;
            socket.set_nodelay(true)?;
            let shared = shared.clone();
            tokio::spawn(async move { let _ = client(socket, &shared).await; });
        }
    };
    // Not spawned: idevice's errors cannot move between threads.
    tokio::select! { _ = keep_watching(shared.clone(), received) => Ok(()), result = serve => result }
}

async fn keep_watching(shared: Arc<Shared>, mut asks: mpsc::Receiver<Ask>) {
    loop {
        if let Err(e) = watch(&shared, &mut asks).await { eprintln!("{e}"); }
        *shared.config.lock().unwrap() = None;
        *shared.info.lock().unwrap() = json!({"device": null});
        // Answer what came in meanwhile, so nobody waits for an iPhone that is gone.
        while let Ok(ask) = asks.try_recv() { if let Ask::Shot(reply) = ask { let _ = reply.send(Err("The iPhone is not connected.".into())); } }
        sleep(Duration::from_secs(1)).await;
    }
}

/// tools/phone's lock, so agents and this server take turns. Without `wait`, None when someone else has it.
async fn lock(wait: bool) -> Result<Option<File>, Any> {
    let folder = std::path::Path::new(&std::env::var("HOME").or(std::env::var("USERPROFILE"))?).join(".local/share/xlauncher-tools");
    std::fs::create_dir_all(&folder)?;
    let file = File::options().create(true).append(true).open(folder.join("phone.lock"))?;
    if wait { return Ok(Some(tokio::task::spawn_blocking(move || file.lock().map(|_| file)).await??)); }
    Ok(file.try_lock().ok().map(|_| file))
}

async fn about(provider: &dyn IdeviceProvider) -> Result<(String, String), Any> {
    let mut lockdown = LockdownClient::connect(provider).await?;
    lockdown.start_session(&provider.get_pairing_file().await?).await?;
    let name = lockdown.get_value(Some("DeviceName"), None).await?;
    let model = lockdown.get_value(Some("ProductType"), None).await?;
    Ok((name.as_string().unwrap_or_default().into(), model.as_string().unwrap_or_default().into()))
}

async fn watch(shared: &Shared, asks: &mut mpsc::Receiver<Ask>) -> Result<(), Any> {
    let provider = provider().await?;
    let (name, model) = about(&provider).await?;
    let mut phone = {
        // Starting a stream ends the one of a tools/phone run, and its touches with it.
        let _turn = lock(true).await?;
        let mut phone = Phone::connect(&provider, String::new()).await?;
        phone.watching = true;
        phone.input().await?;
        phone
    };
    let screen = image::load_from_memory(&phone.screenshot().await?)?;
    let input = phone.input().await?;
    let (video, ssrc, (width, height)) = (input.video.clone(), input.ssrc, input.size);
    let sideways = screen.width() > screen.height();
    *shared.info.lock().unwrap() = json!({"device": name, "model": model, "width": width, "height": height,
        "scale": screen.width().max(screen.height()) as f64 / width.max(height) as f64,
        "orientation": if sideways { "landscape" } else { "portrait" }, "codec": null, "format": "avcc"});
    eprintln!("Showing {name}.");
    let mut frames = h264::Depacketizer::default();
    let (mut sender, mut wanted, mut asked) = (None, true, Instant::now());
    let mut request = 0u8; // the iPhone may take one with the number of the last as a repeat, and ignore it
    let mut finger: Option<File> = None; // tools/phone's lock, while a finger is down
    loop {
        tokio::select! {
            // Even a still screen sends over 40 pictures a second, so a second of nothing means the stream is gone.
            packet = timeout(Duration::from_secs(1), video.recv()) => {
                // Also when a tools/phone run ends: it stops every stream.
                let packet = packet.map_err(|_| "The screen stream stopped.")??;
                sender = Some(packet.source_port);
                let now = shared.start.elapsed().as_micros() as u64;
                match frames.push(&packet.data) {
                    Some(h264::Out::Config(config)) => {
                        shared.info.lock().unwrap()["codec"] = json!(format!("avc1.{:02x}{:02x}{:02x}", config[1], config[2], config[3]));
                        let message = message(CONFIG, now, &config);
                        *shared.config.lock().unwrap() = Some(message.clone());
                        let _ = shared.frames.send(message);
                    }
                    Some(h264::Out::Frame { key, data }) => { let _ = shared.frames.send(message(if key { KEY } else { DELTA }, now, &data)); }
                    None => wanted |= frames.waiting(),
                }
            }
            _ = shared.keyframe.notified() => wanted = true,
            Some(ask) = asks.recv() => match ask {
                Ask::Touch { touching, at, first } => {
                    if first && finger.is_none() {
                        finger = lock(false).await?;
                        if finger.is_some() { phone.wake().await?; }
                    }
                    if finger.is_some() {
                        let at = crate::upright(at, sideways);
                        let contact = TouchscreenContact { identity: 0, touching, x: at.raw_x(), y: at.raw_y() };
                        phone.input().await?.touch.send_multitouch(&[contact], None).await?;
                        if !touching { finger = None; }
                    }
                }
                Ask::Text(text) => if lock(false).await?.is_some() { phone.run(Command::Paste(text)).await? },
                Ask::Key(name) => if lock(false).await?.is_some() { phone.run(Command::parse(name)?).await? },
                Ask::Shot(reply) => { let _ = reply.send(phone.screenshot().await.map_err(|e| e.to_string())); }
            },
        }
        // A new viewer, or a lost packet: the picture can only start again at a key frame.
        if let Some(port) = sender && wanted && asked.elapsed() > Duration::from_millis(300) {
            timeout(Duration::from_secs(2), video.send_to(port, build_keyframe_request(ssrc, "xlauncher", ssrc, &[], request))).await.map_err(|_| "The iPhone stopped answering.")??;
            request = request.wrapping_add(1);
            (wanted, asked) = (false, Instant::now());
        }
    }
}

fn message(kind: u8, micros: u64, payload: &[u8]) -> Message {
    let mut m = Vec::with_capacity(9 + payload.len());
    m.push(kind);
    m.extend_from_slice(&micros.to_be_bytes());
    m.extend_from_slice(payload);
    Arc::new(m)
}

async fn client(socket: TcpStream, shared: &Shared) -> Result<(), Any> {
    let (reader, mut writer) = socket.into_split();
    let mut reader = BufReader::new(reader);
    let mut head = Vec::new();
    loop {
        let mut line = String::new();
        if reader.read_line(&mut line).await? == 0 || head.len() > 100 { return Ok(()); }
        if line.trim().is_empty() { break; }
        head.push(line.trim().to_string());
    }
    let path = head[0].split(' ').nth(1).unwrap_or("").to_string();
    let header = |name: &str| head.iter().skip(1).find_map(|h| h.split_once(':').filter(|(k, _)| k.eq_ignore_ascii_case(name)).map(|(_, v)| v.trim().to_string()));
    // Every web page in a browser can reach 127.0.0.1: only VS Code and this server's own page may touch the iPhone.
    let origin = header("origin");
    if let Some(origin) = &origin
        && !origin.starts_with("vscode-webview://")
        && ![format!("http://127.0.0.1:{}", shared.port), format!("http://localhost:{}", shared.port)].contains(origin) {
        return reply(&mut writer, "403 Forbidden", "text/plain", b"Not allowed from this page.", None).await;
    }
    if let Some(key) = header("sec-websocket-key") {
        let accept = base64::engine::general_purpose::STANDARD.encode(Sha1::digest(format!("{key}258EAFA5-E914-47DA-95CA-C5AB0DC85B11")));
        writer.write_all(format!("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {accept}\r\n\r\n").as_bytes()).await?;
        return match path.as_str() { "/screen" => screen(reader, writer, shared).await, "/input" => input(reader, shared).await, _ => Ok(()) };
    }
    match path.as_str() {
        "/" => { let info = shared.info.lock().unwrap().to_string(); reply(&mut writer, "200 OK", "application/json", info.as_bytes(), origin).await }
        "/mirror.html" => reply(&mut writer, "200 OK", "text/html; charset=utf-8", include_bytes!("../mirror.html"), None).await,
        "/shot" => {
            let (ask, answer) = oneshot::channel();
            shared.asks.send(Ask::Shot(ask)).await?;
            match timeout(Duration::from_secs(15), answer).await {
                Ok(Ok(Ok(png))) => reply(&mut writer, "200 OK", "image/png", &png, origin).await,
                Ok(Ok(Err(e))) => reply(&mut writer, "503 Service Unavailable", "text/plain", e.as_bytes(), origin).await,
                _ => reply(&mut writer, "503 Service Unavailable", "text/plain", b"The iPhone is busy or not connected.", origin).await,
            }
        }
        _ => reply(&mut writer, "404 Not Found", "text/plain", b"Not found.", None).await,
    }
}

async fn reply(w: &mut (impl AsyncWrite + Unpin), status: &str, kind: &str, body: &[u8], origin: Option<String>) -> Result<(), Any> {
    let allow = origin.map(|o| format!("Access-Control-Allow-Origin: {o}\r\n")).unwrap_or_default();
    w.write_all(format!("HTTP/1.1 {status}\r\nContent-Type: {kind}\r\nContent-Length: {}\r\n{allow}Cache-Control: no-store\r\nConnection: close\r\n\r\n", body.len()).as_bytes()).await?;
    Ok(w.write_all(body).await?)
}

async fn screen(mut reader: impl AsyncRead + Unpin + Send + 'static, mut writer: impl AsyncWrite + Unpin, shared: &Shared) -> Result<(), Any> {
    let mut frames = shared.frames.subscribe();
    let config = shared.config.lock().unwrap().clone();
    if let Some(config) = config { send(&mut writer, 2, &config).await?; }
    shared.keyframe.notify_one();
    let mut closed = tokio::spawn(async move { while let Ok(Some(_)) = read(&mut reader).await {} });
    let mut started = false; // a decoder can only start at a key frame
    loop {
        tokio::select! {
            message = frames.recv() => match message {
                Ok(m) => {
                    started |= m[0] == KEY;
                    if started || m[0] == CONFIG { send(&mut writer, 2, &m).await?; }
                }
                // Too slow to keep up: skip ahead to the next key frame rather than fall behind.
                Err(broadcast::error::RecvError::Lagged(_)) => { started = false; shared.keyframe.notify_one(); }
                Err(_) => return Ok(()),
            },
            _ = &mut closed => return Ok(()),
        }
    }
}

async fn input(mut reader: impl AsyncRead + Unpin, shared: &Shared) -> Result<(), Any> {
    let mut down: Option<Point> = None;
    while let Some((opcode, data)) = read(&mut reader).await? {
        if opcode != 1 { continue; }
        let Ok(m) = serde_json::from_slice::<Value>(&data) else { continue };
        let at = Point::new(m["x"].as_f64().unwrap_or(0.0), m["y"].as_f64().unwrap_or(0.0));
        let ask = match m["t"].as_str().unwrap_or("") {
            t @ ("down" | "move" | "up") => {
                let first = t == "down" && down.is_none();
                down = (t != "up").then_some(at);
                Ask::Touch { touching: t != "up", at, first }
            }
            "text" => Ask::Text(m["s"].as_str().unwrap_or("").into()),
            "key" => Ask::Key(match m["k"].as_str().unwrap_or("") { "home" => "home", "lock" => "lock", "volup" => "volume-up", "voldown" => "volume-down",
                "return" => "key return", "backspace" => "key backspace", "tab" => "key tab", "esc" => "key esc",
                "left" => "key left", "right" => "key right", "up" => "key up", "down" => "key down", _ => continue }),
            _ => continue,
        };
        shared.asks.send(ask).await?;
    }
    // Gone with a finger still down: lift it.
    if let Some(at) = down { shared.asks.send(Ask::Touch { touching: false, at, first: false }).await?; }
    Ok(())
}

/// One WebSocket message: its opcode and data, or None once the other side closes.
async fn read(r: &mut (impl AsyncRead + Unpin)) -> io::Result<Option<(u8, Vec<u8>)>> {
    let mut head = [0; 2];
    if r.read_exact(&mut head).await.is_err() { return Ok(None); }
    let size = match head[1] & 0x7f { 126 => r.read_u16().await? as u64, 127 => r.read_u64().await?, n => n as u64 };
    if size > 1 << 20 { return Err(io::ErrorKind::InvalidData.into()); }
    let mut mask = [0; 4];
    if head[1] & 0x80 != 0 { r.read_exact(&mut mask).await?; }
    let mut data = vec![0; size as usize];
    r.read_exact(&mut data).await?;
    data.iter_mut().enumerate().for_each(|(i, b)| *b ^= mask[i % 4]);
    Ok((head[0] & 0x0f != 8).then_some((head[0] & 0x0f, data)))
}

async fn send(w: &mut (impl AsyncWrite + Unpin), opcode: u8, data: &[u8]) -> io::Result<()> {
    let mut head = vec![0x80 | opcode];
    match data.len() {
        n if n < 126 => head.push(n as u8),
        n if n < 65536 => { head.push(126); head.extend_from_slice(&(n as u16).to_be_bytes()); }
        n => { head.push(127); head.extend_from_slice(&(n as u64).to_be_bytes()); }
    }
    w.write_all(&head).await?;
    w.write_all(data).await
}
