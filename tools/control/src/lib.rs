//! Controls an iPhone over USB or Wi-Fi: touch, keyboard, buttons, screenshots. Run through tools/phone, which explains the commands.
//! All commands of one run share a connection, so a whole sequence is much faster than one run per command.

mod command;
mod device;
mod elements;
mod guard;
mod h264;
#[cfg(target_os = "ios")]
mod ios;
mod mcp;
mod profile;
mod screen;
mod serve;
mod stream;

use command::{Command, Point, Target};
use idevice::{
    IdeviceService, ReadWrite, RsdService,
    core_device::{AppServiceClient, GENERAL_PASTEBOARD, PasteboardServiceClient, hid::*},
    core_device_proxy::CoreDeviceProxy,
    cryptexd::{Cryptex1Assets, install_ddi, installed_ddi},
    dvt::{remote_server::RemoteServerClient, screenshot::ScreenshotClient},
    provider::IdeviceProvider,
    remote_pairing::{RemotePairingClient, RemotePairingLockdownService, RpPairingFile, RpPairingSocket, connect_tls_psk_tunnel_native},
    rsd::RsdHandshake,
    tcp::{adapter::Adapter, handle::{AdapterHandle, UdpSocketHandle}},
    usbmuxd::{UsbmuxdAddr, UsbmuxdConnection},
};
use std::{error::Error, sync::Arc, time::Duration};
use tokio::{net::TcpStream, time::{Instant, MissedTickBehavior, interval, sleep, timeout}};

type Any = Box<dyn Error>;
type Stream = Box<dyn ReadWrite>;

/// The phone samples its own touchscreen this often.
const FRAME: Duration = Duration::from_micros(8333);

struct Input {
    touch: UniversalHidServiceClient<Stream>,
    buttons: IndigoHidClient<Stream>,
    keyboard: Option<MainKeyboardService>,
    screen: idevice::core_device::DisplayServiceClient<Stream>,
    touched: bool,
    /// The screen as H.264 over RTP, for serve; commands throw it away.
    video: Arc<UdpSocketHandle>,
    ssrc: u32,
    size: (u32, u32),
}

struct Phone {
    adapter: AdapterHandle,
    services: RsdHandshake,
    input: Option<Input>,
    app: String,
    watching: bool,
    /// What the commands found out, for whoever asked.
    said: String,
    /// Only for the commands of one run.
    guard: Option<guard::Guard>,
}

// How far a finger has gone after a share of the time.
/// Slow at both ends like a careful finger, so nothing keeps sliding after it lifts.
fn careful(t: f64) -> f64 { t * t * t * (10.0 - 15.0 * t + 6.0 * t * t) }
fn steady(t: f64) -> f64 { t }

impl Phone {
    async fn connect(provider: &dyn IdeviceProvider, app: String) -> Result<Self, Any> {
        let proxy = CoreDeviceProxy::connect(provider).await?;
        let port = proxy.tunnel_info().server_rsd_port;
        let mut adapter = proxy.create_software_tunnel()?.to_async_handle();
        let services = RsdHandshake::new(adapter.connect(port).await?).await?;
        Ok(Self { adapter, services, input: None, app, watching: false, said: String::new(), guard: None })
    }

    /// Without the cable, on the same Wi-Fi, with the file that `pair` made. Only checks that pairing and never makes a new one,
    /// so another iPhone in the house is not asked anything.
    async fn connect_wifi(address: std::net::SocketAddr, pairing: &str, app: String) -> Result<Self, Any> {
        let wait = Duration::from_secs(5);
        let mut client = RemotePairingClient::new(RpPairingSocket::new(timeout(wait, TcpStream::connect(address)).await??), "XLauncher");
        client.attempt_pair_verify().await?;
        client.validate_pairing(&mut RpPairingFile::read_from_file(pairing).await?).await?;
        let port = client.create_tcp_listener().await?;
        let socket = timeout(wait, TcpStream::connect((address.ip(), port))).await??;
        let tunnel = connect_tls_psk_tunnel_native(socket, client.encryption_key()).await?;
        let info = &tunnel.info;
        let (host, device, mtu, port) = (info.client_address.parse()?, info.server_address.parse()?, info.mtu as usize, info.server_rsd_port);
        let mut adapter = Adapter::new(Box::new(tunnel.into_inner()), host, device);
        adapter.set_mss(mtu.min(8192) - 60);
        let mut adapter = adapter.to_async_handle();
        let services = RsdHandshake::new(adapter.connect(port).await?).await?;
        Ok(Self { adapter, services, input: None, app, watching: false, said: String::new(), guard: None })
    }

    async fn input(&mut self) -> Result<&mut Input, Any> {
        if self.input.is_none() {
            // iOS ignores touches from a computer that is not also watching the screen.
            let stream = stream::start_screen_media_stream(&mut self.adapter, &mut self.services, 1).await?;
            // Pictures nobody reads pile up in memory: throw them away.
            let (video, audio) = (Arc::new(stream.video_udp), stream.audio_udp);
            if !self.watching {
                let video = video.clone();
                tokio::spawn(async move { while video.recv().await.is_ok() {} });
            }
            tokio::spawn(async move { while audio.recv().await.is_ok() {} });
            sleep(Duration::from_millis(300)).await; // until iOS accepts the new input devices
            self.input = Some(Input {
                touch: UniversalHidServiceClient::connect_rsd(&mut self.adapter, &mut self.services).await?,
                buttons: IndigoHidClient::connect_rsd(&mut self.adapter, &mut self.services).await?,
                keyboard: None,
                screen: stream.client,
                touched: false,
                video,
                ssrc: stream.ssrc,
                size: stream.size,
            });
        }
        Ok(self.input.as_mut().unwrap())
    }

    /// Touches with one or two fingers: waits `before`, moves for `seconds`, rests for `after`, then lifts.
    async fn stroke(&mut self, fingers: &[(Point, Point)], before: f64, seconds: f64, after: f64, way: fn(f64) -> f64) -> Result<(), Any> {
        self.wake().await?;
        let input = self.input().await?;
        let frame = |way: f64, touching: bool| -> Vec<TouchscreenContact> {
            fingers.iter().enumerate().map(|(i, (from, to))| {
                let at = from.toward(*to, way);
                TouchscreenContact { identity: i as u8, touching, x: at.raw_x(), y: at.raw_y() }
            }).collect()
        };
        let start = Instant::now();
        let mut clock = interval(FRAME);
        clock.set_missed_tick_behavior(MissedTickBehavior::Skip);
        loop {
            clock.tick().await;
            let passed = start.elapsed().as_secs_f64();
            if passed >= before + seconds + after { break; }
            let time = if seconds > 0.0 { ((passed - before) / seconds).clamp(0.0, 1.0) } else { 1.0 };
            input.touch.send_multitouch(&frame(way(time), true), None).await?;
        }
        Ok(input.touch.send_multitouch(&frame(1.0, false), None).await?)
    }

    /// iOS often misses the first touch of a connection if it is quick, so first rest a finger in the bottom right corner.
    /// Not just anywhere on the edge: iOS gives a touch to a button close by.
    async fn wake(&mut self) -> Result<(), Any> {
        if !self.input().await?.touched {
            self.input().await?.touched = true;
            let corner = Point { x: 1.0, y: 1.0 };
            Box::pin(self.stroke(&[(corner, corner)], 0.0, 0.0, 0.4, steady)).await?;
            sleep(Duration::from_millis(100)).await;
        }
        Ok(())
    }

    async fn press(&mut self, usage: u64, hold: f64) -> Result<(), Any> {
        let buttons = &mut self.input().await?.buttons;
        buttons.send_button(0x0C, usage, ButtonState::Down).await?;
        sleep(Duration::from_secs_f64(hold)).await;
        Ok(buttons.send_button(0x0C, usage, ButtonState::Up).await?)
    }

    async fn keys(&mut self, chords: &[Vec<u16>]) -> Result<(), Any> {
        let input = self.input().await?;
        if input.keyboard.is_none() {
            input.keyboard = Some(input.touch.create_main_keyboard().await?);
            sleep(Duration::from_millis(400)).await; // iOS swaps the on-screen keyboard for the new one
        }
        let keyboard = input.keyboard.as_mut().unwrap();
        let pause = Duration::from_millis(15);
        for chord in chords {
            let usages = chord.iter().map(|k| KeyboardUsage::new(*k)).collect::<Result<Vec<_>, _>>()?;
            // Modifiers first, or a fast app can miss them.
            if usages.len() > 1 {
                input.touch.set_main_keyboard_usages(keyboard, usages[..usages.len() - 1].iter().copied()).await?;
                sleep(pause).await;
            }
            input.touch.set_main_keyboard_usages(keyboard, usages).await?;
            sleep(pause).await;
            input.touch.set_main_keyboard_usages(keyboard, []).await?;
            sleep(pause).await;
        }
        Ok(())
    }

    async fn screenshot(&mut self) -> Result<Vec<u8>, Any> {
        for _ in 0..4 {
            if let Ok(picture) = tokio::time::timeout(Duration::from_secs(4), self.try_screenshot()).await { return picture; }
        }
        Err("the iPhone does not send screenshots".into())
    }

    /// A third of the size, as JPEG.
    async fn small_picture(&mut self) -> Result<Vec<u8>, Any> {
        let picture = image::load_from_memory(&self.screenshot().await?)?.to_rgb8();
        let mut jpeg = std::io::Cursor::new(Vec::new());
        image::imageops::resize(&picture, picture.width() / 3, picture.height() / 3, image::imageops::FilterType::Triangle).write_to(&mut jpeg, image::ImageFormat::Jpeg)?;
        Ok(jpeg.into_inner())
    }

    async fn try_screenshot(&mut self) -> Result<Vec<u8>, Any> {
        // A new connection every time: iOS does not answer a second request on the same one.
        let mut camera = RemoteServerClient::connect_rsd(&mut self.adapter, &mut self.services).await?;
        camera.read_message(0).await?;
        Ok(ScreenshotClient::new(&mut camera).await?.take_screenshot().await?)
    }

    /// Looks again until the text is there, for a few seconds. An error stops the whole sequence, so nothing
    /// gets tapped on a screen that is not the expected one.
    async fn find(&mut self, text: &str, whole_only: bool, seconds: f64) -> Result<Vec<Point>, Any> {
        let start = Instant::now();
        loop {
            let picture = self.screenshot().await?;
            let lines = self.read(&picture).await?;
            let found = screen::find(&lines, text, whole_only);
            if !found.is_empty() {
                let (width, height) = image::ImageReader::new(std::io::Cursor::new(&picture)).with_guessed_format()?.into_dimensions()?;
                return Ok(found.into_iter().map(|at| upright(at, width > height)).collect());
            }
            if start.elapsed().as_secs_f64() > seconds { return Err(format!("\"{text}\" is not on the screen: {}", self.place().await.unwrap_or_default()).into()); }
        }
    }

    /// The text on a picture, and on the Home Screen every icon at its place, also those whose name is hard to read.
    async fn read(&mut self, picture: &[u8]) -> Result<Vec<screen::Line>, Any> {
        let (lines, page) = tokio::join!(screen::read(picture), elements::here(self));
        let mut lines = lines?;
        // Without the accessibility service the picture alone has to do.
        if let Ok((_, Some(page))) = page { elements::add_icons(&page, &mut lines); }
        Ok(lines)
    }

    async fn place(&mut self) -> Result<String, Any> {
        let (front, page) = elements::here(self).await?;
        Ok(elements::place(&front, page.as_ref()))
    }

    async fn locate(&mut self, target: Target) -> Result<Point, Any> {
        let (text, which) = match target { Target::At(point) => return Ok(point), Target::Text(text, which) => (text, which) };
        // A label may still be on its way while a sentence with the same word is already there.
        let label = self.find(&text, true, 4.0).await;
        let is_label = label.is_ok();
        let found = if is_label || which.is_some() { label? } else { self.find(&text, false, 0.0).await? };
        match which {
            Some(n) => found.get(n - 1).copied().ok_or(format!("\"{text}\" is on the screen only {} times", found.len()).into()),
            None if found.len() == 1 => Ok(found[0]),
            None => Err(format!("\"{text}\" is on the screen {} times; {}: {}", found.len(),
                if is_label { "add #1, #2 and so on, counted from the top" } else { "tap one of these places" }, found.iter().map(|p| format!("{:.2} {:.2}", p.x, p.y)).collect::<Vec<_>>().join(", ")).into()),
        }
    }

    /// Waits until two pictures in a row look the same. False if the screen keeps moving.
    async fn still(&mut self, seconds: f64) -> Result<bool, Any> {
        let start = Instant::now();
        let mut last: Option<Vec<u8>> = None;
        while start.elapsed().as_secs_f64() < seconds {
            let picture = image::load_from_memory(&self.screenshot().await?)?.to_rgb8();
            // Every fourth pixel is plenty, and the clock at the top does not count.
            let mut now = Vec::new();
            for y in (picture.height() / 14..picture.height()).step_by(4) {
                for x in (0..picture.width()).step_by(4) { now.push((picture.get_pixel(x, y).0.iter().map(|c| *c as u32).sum::<u32>() / 3) as u8); }
            }
            if let Some(last) = &last {
                let changed = now.iter().zip(last).filter(|(a, b)| a.abs_diff(**b) > 8).count();
                if now.len() == last.len() && changed * 1000 < now.len() { return Ok(true); }
            }
            last = Some(now);
        }
        Ok(false)
    }

    async fn run(&mut self, command: Command) -> Result<(), Any> {
        let Some(mut guard) = self.guard.take() else { return self.perform(command).await };
        let checked = guard::check(&mut guard, self, &command).await;
        let result = match &checked { Ok(_) => self.perform(command).await, Err(_) => Ok(()) };
        guard::ran(&mut guard, checked.as_ref().is_ok_and(|leaves| *leaves));
        self.guard = Some(guard);
        checked.and(result)
    }

    async fn perform(&mut self, command: Command) -> Result<(), Any> {
        match command {
            Command::Guard(whole, apps) => self.guard = Some(guard::Guard::new(whole, apps)),
            Command::Tap(target) => {
                let at = self.locate(target).await?;
                self.stroke(&[(at, at)], 0.0, 0.0, 0.07, steady).await?
            }
            Command::See => {
                let picture = self.screenshot().await?;
                for line in self.read(&picture).await? {
                    let at = screen::center(&line);
                    self.said += &format!("{:.2} {:.2}  {}\n", at.x, at.y, screen::text(&line));
                }
            }
            Command::Where => { let place = self.place().await?; self.said += &(place + "\n"); }
            Command::Tree => { let tree = elements::tree(self).await?; self.said += &tree; }
            Command::Until(text) => { self.find(&text, false, 15.0).await?; }
            Command::Double(at) => for _ in 0..2 {
                self.stroke(&[(at, at)], 0.0, 0.0, 0.05, steady).await?;
                sleep(Duration::from_millis(70)).await;
            },
            Command::Hold(target, seconds) => {
                let at = self.locate(target).await?;
                self.stroke(&[(at, at)], 0.0, 0.0, seconds, steady).await?
            }
            Command::Drag { from, to, seconds, grab } => self.stroke(&[(from, to)], grab, seconds, 0.08 + grab / 4.0, careful).await?,
            Command::Scroll { at, direction, amount } => {
                let mut left = amount;
                while left > 0.001 {
                    let part = left.min(command::LONGEST_SCROLL);
                    self.stroke(&[command::scroll_stroke(at, direction, part)], 0.0, 0.25 + 0.5 * part, 0.08, careful).await?;
                    left -= part;
                }
            }
            Command::Flick { at, direction } => self.stroke(&[command::scroll_stroke(at, direction, 0.35)], 0.0, 0.11, 0.0, steady).await?,
            Command::Pinch { at, spread } => {
                let finger = |distance: f64| Point::new(at.x + distance, at.y + distance / 2.0);
                let (from, to) = if spread { (0.05, 0.3) } else { (0.3, 0.05) };
                self.stroke(&[(finger(-from), finger(-to)), (finger(from), finger(to))], 0.0, 0.5, 0.05, careful).await?
            }
            Command::Keys(chords) => self.keys(&chords).await?,
            Command::Paste(text) => {
                PasteboardServiceClient::connect_rsd(&mut self.adapter, &mut self.services).await?.set_text(&text, GENERAL_PASTEBOARD).await?;
                self.keys(&[vec![command::COMMAND, 0x19]]).await? // Command-V
            }
            Command::Button(usage, hold, times) => for _ in 0..times {
                self.press(usage, hold).await?;
                sleep(Duration::from_millis(90)).await;
            },
            Command::Open(app) => {
                let app = app.unwrap_or_else(|| self.app.clone());
                AppServiceClient::connect_rsd(&mut self.adapter, &mut self.services).await?.launch_application(app, &[], false, false, None, None, None).await?;
            }
            Command::Shot(path) => {
                let picture = if path.ends_with(".jpg") { self.small_picture().await? } else { self.screenshot().await? };
                std::fs::write(&path, picture)?;
            }
            Command::Still(seconds) => if !self.still(seconds).await? { eprintln!("The screen was still moving after {seconds} seconds."); },
            Command::Wait(seconds) => sleep(Duration::from_secs_f64(seconds)).await,
        }
        Ok(())
    }

    async fn finish(mut self) {
        if let Some(mut input) = self.input.take() {
            if let Some(mut keyboard) = input.keyboard.take() { let _ = input.touch.remove_main_keyboard(&mut keyboard).await; }
            let _ = input.screen.stop_media_stream().await;
        }
    }
}

async fn pair(provider: &dyn IdeviceProvider, path: &str) -> Result<(), Any> {
    let mut client = RemotePairingLockdownService::connect(provider).await?.into_client("XLauncher")?;
    let mut file = RpPairingFile::generate("XLauncher");
    // The cable is already trusted, so iOS does not ask for this code.
    client.connect(&mut file, async || "000000".to_string()).await?;
    Ok(file.write_to_file(path).await?)
}

async fn load_developer_image(phone: &mut Phone, folder: &str) -> Result<(), Any> {
    if installed_ddi(&mut phone.adapter, &mut phone.services).await?.is_some() { println!("Already loaded."); return Ok(()); }
    let assets = Cryptex1Assets::load(folder).await?;
    install_ddi(&mut phone.adapter, &mut phone.services, &assets).await?;
    Ok(())
}

/// The iPhone in XL_UDID, or else the first one on USB, as an editor extension has no local.env.
async fn provider() -> Result<impl IdeviceProvider, Any> {
    let mut usb = UsbmuxdConnection::default().await.map_err(|_| "Apple's USB service is not running. On Windows, install Apple Devices or iTunes.")?;
    let device = match std::env::var("XL_UDID") {
        Ok(udid) => usb.get_device(&udid).await.ok(),
        Err(_) => usb.get_devices().await?.into_iter().find(|d| matches!(d.connection_type, idevice::usbmuxd::Connection::Usb)),
    };
    Ok(device.ok_or("The iPhone is not connected.")?.to_provider(UsbmuxdAddr::from_env_var()?, "xlauncher-phone"))
}

async fn start() -> Result<(), Any> {
    let arguments: Vec<String> = std::env::args().skip(1).collect();
    if arguments.first().map(String::as_str) == Some("serve") {
        let port = match arguments.get(1..) { Some([flag, port]) if flag == "--port" => port.parse()?, _ => 7310 };
        return serve::run(port).await;
    }
    if arguments.first().map(String::as_str) == Some("mcp") {
        let port = arguments.get(1).ok_or("mcp needs a port")?.parse()?;
        let connect = async || -> Result<Phone, Any> { let provider = provider().await?; Phone::connect(&provider, device::xlauncher(&provider).await?).await };
        return mcp::run(port, &std::env::var("XL_TOKEN")?, connect, |text| eprintln!("{text}")).await;
    }
    // tools/phone sets XL_WIFI, addresses with ports, when the iPhone is not on USB.
    let wifi = std::env::var("XL_WIFI").unwrap_or_default();
    if !wifi.is_empty() { return run_commands(wifi_phone(&wifi).await?, &arguments).await; }
    let provider = match provider().await {
        Err(_) if arguments == ["device", "state"] => { println!("{}", serde_json::json!({"state": "no_cable"})); return Ok(()); }
        other => other?,
    };
    match (arguments.first().map(String::as_str), arguments.get(1)) {
        (Some("pair"), Some(path)) => return pair(&provider, path).await,
        (Some("device"), _) => return device::run(&provider, &arguments[1..]).await,
        (Some("profile"), Some(path)) => return profile::install(&mut Phone::connect(&provider, String::new()).await?, std::fs::read(path)?).await,
        (Some("image"), Some(folder)) => return load_developer_image(&mut Phone::connect(&provider, String::new()).await?, folder).await,
        _ => {}
    }
    run_commands(Phone::connect(&provider, device::xlauncher(&provider).await?).await?, &arguments).await
}

async fn wifi_phone(addresses: &str) -> Result<Phone, Any> {
    let mut last: Any = "The iPhone is not on USB and not on this Wi-Fi.".into();
    for address in addresses.split_whitespace() {
        match Phone::connect_wifi(address.parse()?, &std::env::var("XL_PAIRING")?, std::env::var("XL_APP")?).await {
            Ok(phone) => return Ok(phone),
            Err(e) => last = format!("{address}: {e}").into(),
        }
    }
    Err(last)
}

async fn run_commands(mut phone: Phone, arguments: &[String]) -> Result<(), Any> {
    let lines: Vec<String> = match arguments.first().map(String::as_str) {
        Some("do") => arguments[1..].to_vec(),
        Some("-") => std::io::stdin().lines().collect::<Result<Vec<_>, _>>()?.into_iter().filter(|l| !l.trim().is_empty()).collect(),
        _ => vec![arguments.join(" ")],
    };
    let result = run_lines(&mut phone, &lines).await;
    print!("{}", phone.said);
    phone.finish().await;
    result
}

async fn run_lines(phone: &mut Phone, lines: &[String]) -> Result<(), Any> {
    // Check everything first: half a sequence could leave the phone anywhere.
    let commands = lines.iter().map(|line| Command::parse(line).map_err(|e| format!("{line}: {e}"))).collect::<Result<Vec<_>, _>>()?;
    for (line, command) in lines.iter().zip(commands) {
        // Longer than any command may take, so a silent iPhone cannot hang this forever.
        match tokio::time::timeout(Duration::from_secs(90), phone.run(command)).await {
            Ok(Ok(())) => {}
            Ok(Err(e)) => return Err(format!("{line}: {e}").into()),
            Err(_) => return Err(format!("{line}: the iPhone stopped answering").into()),
        }
    }
    Ok(())
}

pub fn main() {
    // idevice needs more stack than a default thread has.
    let worker = std::thread::Builder::new().stack_size(16 << 20).spawn(|| {
        tokio::runtime::Builder::new_multi_thread().enable_all().build().unwrap().block_on(start()).map_err(|e| e.to_string())
    }).unwrap();
    if let Err(e) = worker.join().unwrap() { eprintln!("{e}"); std::process::exit(1); }
}

/// A screenshot is taken the way the screen shows it, but touches are counted on the upright iPhone.
/// shortcut: sideways means the USB port on the right, as games turn by default; with the port on the left, taps by text land mirrored.
fn upright(at: Point, sideways: bool) -> Point {
    if sideways { Point { x: 1.0 - at.y, y: at.x } } else { at }
}

#[cfg(test)]
mod upright_tests {
    use super::*;
    #[test]
    fn sideways_text_maps_to_the_upright_screen() {
        // Cancel below the middle of a sideways alert: left of the middle on the upright screen, same distance along.
        let at = upright(Point { x: 0.5, y: 0.62 }, true);
        assert!((at.x - 0.38).abs() < 1e-9 && (at.y - 0.5).abs() < 1e-9);
        assert_eq!(upright(Point { x: 0.2, y: 0.3 }, false), Point { x: 0.2, y: 0.3 });
    }
}
