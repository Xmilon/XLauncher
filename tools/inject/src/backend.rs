//! Talks to the iPhone through the `phone-control device` program next door.

use std::io::{BufRead, BufReader, Read};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::OnceLock;
use std::sync::mpsc::{RecvTimeoutError, Sender, channel};
use std::time::Duration;

use serde::Deserialize;
use serde_json::Value;

use crate::deb::{clean, printable};

#[derive(Debug, Default, Clone, PartialEq, Deserialize)]
pub struct State {
    pub state: String,
    pub name: Option<String>,
    pub model: Option<String>,
    pub ios: Option<String>,
    pub battery: Option<f64>,
    pub charging: Option<bool>,
}

#[derive(Debug, Default, Clone, PartialEq, Deserialize)]
pub struct App {
    pub folder: String,
    pub name: String,
    pub bundle: String,
    pub version: Option<String>,
    pub running: Option<bool>,
    pub usage: Option<Usage>,
    pub tweaks: Option<Vec<Tweak>>,
}

#[derive(Debug, Clone, PartialEq, Deserialize)]
pub struct Usage {
    pub memory: Option<f64>,
    pub cpu: Option<f64>,
}

#[derive(Debug, Default, Clone, PartialEq, Deserialize)]
pub struct Tweak {
    pub id: String,
    pub name: Option<String>,
    pub version: Option<String>,
    pub author: Option<String>,
    pub about: Option<String>,
    #[serde(default)]
    pub on: bool,
}

impl App {
    pub fn tweaks(&self) -> &[Tweak] {
        self.tweaks.as_deref().unwrap_or_default()
    }

    pub fn is_open(&self) -> bool {
        self.running == Some(true)
    }

    pub fn memory(&self) -> Option<f64> {
        self.usage.as_ref()?.memory
    }
}

impl Tweak {
    pub fn name(&self) -> &str {
        self.name.as_deref().filter(|n| !n.is_empty()).unwrap_or(&self.id)
    }
}

impl State {
    pub fn is_ready(&self) -> bool {
        self.state == "ready"
    }

    /// The state in a few words, and what the user has to do.
    pub fn advice(&self) -> (&'static str, &'static str) {
        match self.state.as_str() {
            "ready" => ("Connected", ""),
            "no_cable" => ("No iPhone", "Connect your iPhone with the cable."),
            "untrusted" => ("Not trusted yet", "Unlock the iPhone, tap Trust and enter your PIN."),
            "locked" => ("Locked", "Enter your PIN on the iPhone."),
            "no_xlauncher" => ("No XLauncher", "XLauncher was not found on this iPhone. Install it and open it once."),
            "debug_off" => {
                ("Debug mode is off", "On the iPhone: XLauncher > Settings > Developer tools: turn on Debug mode.")
            }
            _ => ("Not ready", "Unlock the iPhone and open XLauncher."),
        }
    }
}

pub fn model_name(model: &str) -> &str {
    match model {
        "iPhone11,8" => "iPhone XR",
        "iPhone11,2" => "iPhone XS",
        "iPhone11,4" | "iPhone11,6" => "iPhone XS Max",
        "iPhone12,1" => "iPhone 11",
        "iPhone12,3" => "iPhone 11 Pro",
        "iPhone12,5" => "iPhone 11 Pro Max",
        "iPhone12,8" => "iPhone SE (2nd generation)",
        "iPhone13,1" => "iPhone 12 mini",
        "iPhone13,2" => "iPhone 12",
        "iPhone13,3" => "iPhone 12 Pro",
        "iPhone13,4" => "iPhone 12 Pro Max",
        "iPhone14,4" => "iPhone 13 mini",
        "iPhone14,5" => "iPhone 13",
        "iPhone14,2" => "iPhone 13 Pro",
        "iPhone14,3" => "iPhone 13 Pro Max",
        "iPhone14,6" => "iPhone SE (3rd generation)",
        "iPhone14,7" => "iPhone 14",
        "iPhone14,8" => "iPhone 14 Plus",
        "iPhone15,2" => "iPhone 14 Pro",
        "iPhone15,3" => "iPhone 14 Pro Max",
        "iPhone15,4" => "iPhone 15",
        "iPhone15,5" => "iPhone 15 Plus",
        "iPhone16,1" => "iPhone 15 Pro",
        "iPhone16,2" => "iPhone 15 Pro Max",
        "iPhone17,3" => "iPhone 16",
        "iPhone17,4" => "iPhone 16 Plus",
        "iPhone17,1" => "iPhone 16 Pro",
        "iPhone17,2" => "iPhone 16 Pro Max",
        "iPhone17,5" => "iPhone 16e",
        "iPhone18,3" => "iPhone 17",
        "iPhone18,4" => "iPhone Air",
        "iPhone18,1" => "iPhone 17 Pro",
        "iPhone18,2" => "iPhone 17 Pro Max",
        other => other,
    }
}

struct Setup {
    program: PathBuf,
    env: Vec<(&'static str, String)>,
}

fn setup() -> &'static Setup {
    static SETUP: OnceLock<Setup> = OnceLock::new();
    SETUP.get_or_init(|| {
        // The real path: iosxinject may be started through a link in ~/.local/bin.
        let exe = std::env::current_exe().and_then(|p| p.canonicalize()).unwrap_or_default();
        let tools = exe.ancestors().find(|d| d.join("control/Cargo.toml").is_file()).unwrap_or(Path::new(".."));
        let program = std::env::var_os("IOSXINJECT_BACKEND")
            .map_or_else(|| tools.join("control/target/release/phone-control"), PathBuf::from);
        let settings = std::fs::read_to_string(tools.join("local.env")).unwrap_or_default();
        Setup { program, env: read_env(&settings) }
    })
}

fn read_env(text: &str) -> Vec<(&'static str, String)> {
    text.lines()
        .filter_map(|line| line.split_once('='))
        .filter_map(|(key, value)| {
            let name = match key.trim() {
                "udid" => "XL_UDID",
                "app" => "XL_APP",
                _ => return None,
            };
            let value = value.trim().trim_matches(['"', '\'']);
            (!value.is_empty()).then(|| (name, value.to_string()))
        })
        .collect()
}

/// The iPhone's UDID and XLauncher's signed ID, which must not end up in a log.
pub fn secrets() -> Vec<String> {
    let inherited = ["XL_UDID", "XL_APP"].into_iter().filter_map(|name| std::env::var(name).ok());
    setup().env.iter().map(|(_, value)| value.clone()).chain(inherited).collect()
}

/// Runs the program and hands over each line it prints; the flag says if it was an error line.
/// The error is for the user.
fn run(args: &[&str], patience: Duration, mut on_line: impl FnMut(bool, &str)) -> Result<(), String> {
    let Setup { program, env } = setup();
    let mut child = Command::new(program)
        .arg("device")
        .args(args)
        .envs(env.iter().map(|(k, v)| (k, v)))
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| match e.kind() {
            std::io::ErrorKind::NotFound => format!(
                "The iPhone helper is missing: {}. To build it, run: cargo build --release in tools/control.",
                program.display()
            ),
            _ => format!("The iPhone helper does not start: {e}."),
        })?;

    let (sender, lines) = channel();
    pass_on(child.stdout.take(), false, sender.clone());
    pass_on(child.stderr.take(), true, sender);
    loop {
        match lines.recv_timeout(patience) {
            Ok((is_error, line)) => on_line(is_error, &line),
            Err(RecvTimeoutError::Disconnected) => break,
            Err(RecvTimeoutError::Timeout) => {
                let _ = child.kill();
                let _ = child.wait();
                return Err("The iPhone does not answer.".into());
            }
        }
    }
    match child.wait() {
        Ok(status) if status.success() => Ok(()),
        Ok(status) => Err(format!("The iPhone helper stopped with an error ({status}).")),
        Err(e) => Err(format!("The iPhone helper stopped with an error ({e}).")),
    }
}

fn pass_on(pipe: Option<impl Read + Send + 'static>, is_error: bool, sender: Sender<(bool, String)>) {
    std::thread::spawn(move || {
        for line in pipe.into_iter().flat_map(|p| BufReader::new(p).split(b'\n')).map_while(Result::ok) {
            let _ = sender.send((is_error, String::from_utf8_lossy(&line).into_owned()));
        }
    });
}

fn ask<T: serde::de::DeserializeOwned>(what: &str) -> Result<T, String> {
    let (mut text, mut complaint) = (String::new(), String::new());
    let end = run(&[what], Duration::from_secs(20), |is_error, line| {
        if !is_error {
            text += line;
        } else if !line.trim().is_empty() {
            complaint = clean(line);
        }
    });
    // An answer counts even if the program then ends with an error code.
    match (serde_json::from_str(&text), end) {
        (Ok(answer), _) => Ok(answer),
        (Err(_), Err(_)) if !complaint.is_empty() => Err(complaint),
        (Err(_), Err(error)) => Err(error),
        (Err(_), Ok(())) => Err("The iPhone helper gave an answer this app does not understand.".into()),
    }
}

pub fn state() -> Result<State, String> {
    ask("state")
}

pub fn apps() -> Result<Vec<App>, String> {
    let mut apps: Vec<App> = ask("apps")?;
    for app in &mut apps {
        app.name = clean(&app.name);
        app.bundle = clean(&app.bundle);
        app.version = app.version.as_deref().map(clean);
        for tweak in app.tweaks.iter_mut().flatten() {
            for text in [&mut tweak.name, &mut tweak.version, &mut tweak.author, &mut tweak.about] {
                *text = text.as_deref().map(clean);
            }
        }
    }
    apps.sort_by_key(|a| a.name.to_lowercase());
    Ok(apps)
}

/// How a change went, with whatever the backend says about it.
pub struct Outcome {
    /// The warnings, or the error.
    pub result: Result<Vec<String>, String>,
    pub log: Vec<String>,
}

/// Runs `device tweak …`.
pub fn tweak(args: &[&str], mut on_step: impl FnMut(String)) -> Outcome {
    let mut result = None;
    let (mut log, mut complaints) = (Vec::new(), Vec::new());
    let mut all = vec!["tweak"];
    all.extend(args);
    // A single step can be slow, but not this slow.
    let end = run(&all, Duration::from_secs(180), |is_error, line| {
        let value = serde_json::from_str::<Value>(line).ok().filter(|v| v.is_object() && !is_error);
        let Some(value) = value else {
            complaints.push(printable(line.trim_end()));
            return;
        };
        if let Some(step) = value["step"].as_str() {
            on_step(clean(step));
        }
        let texts = |key: &str| value[key].as_array().into_iter().flatten().filter_map(|v| v.as_str());
        if let Some(ok) = value["ok"].as_bool() {
            log = texts("log").flat_map(str::lines).map(printable).collect();
            result = Some(if ok {
                Ok(texts("warnings").map(clean).collect())
            } else {
                Err(clean(value["error"].as_str().unwrap_or("It did not work.")))
            });
        }
    });
    if !complaints.is_empty() {
        log.push("The iPhone helper also said:".into());
        log.append(&mut complaints);
    }
    if let Err(error) = &end {
        log.push(error.clone());
    }
    let unfinished = || Err(end.err().unwrap_or_else(|| "The iPhone helper stopped before it was done.".into()));
    Outcome { result: result.unwrap_or_else(unfinished), log }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_the_settings_file() {
        let env = read_env("# note\nudid=123\napp = \"XTL.x\"\nother=1\n");
        assert_eq!(env, [("XL_UDID", "123".to_string()), ("XL_APP", "XTL.x".to_string())]);
        assert!(read_env("udid=\napp=").is_empty());
    }

    #[test]
    fn missing_fields_are_fine() {
        let state: State = serde_json::from_str(r#"{"state":"no_cable","name":null}"#).unwrap();
        assert_eq!(state.name, None);
        let app: App = serde_json::from_str(r#"{"folder":"a","name":"A","bundle":"b","usage":null,"new":1}"#).unwrap();
        assert!(app.tweaks().is_empty() && !app.is_open());
    }
}
