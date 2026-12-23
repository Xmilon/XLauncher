//! One change to an app (install, remove, on, off) and the log that is saved when it fails.

use std::fmt::Write as _;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::Arc;
use std::time::Instant;

use crate::backend::{self, App, Outcome, State, Tweak, model_name};
use crate::deb::{Deb, clean, printable};

const KEEP_LOGS: usize = 20;

pub const RESTARTS: &str = "XLauncher restarts for this, so every app open in it closes.";

#[derive(Debug, Clone)]
pub enum Action {
    Install(Arc<Deb>),
    Remove(Tweak),
    On(Tweak),
    Off(Tweak),
}

#[derive(Debug, Clone)]
pub struct Job {
    pub action: Action,
    pub app: App,
}

#[derive(Debug, Clone)]
pub struct Failure {
    pub error: String,
    /// The whole report, as saved.
    pub report: String,
    pub file: Option<PathBuf>,
}

impl Job {
    pub fn tweak(&self) -> (&str, &str) {
        match &self.action {
            Action::Install(deb) => (&deb.name, &deb.version),
            Action::Remove(tweak) | Action::On(tweak) | Action::Off(tweak) => {
                (tweak.name(), tweak.version.as_deref().unwrap_or_default())
            }
        }
    }

    pub fn doing(&self) -> String {
        let (tweak, app) = (self.tweak().0, &self.app.name);
        match self.action {
            Action::Install(_) => format!("Adding {tweak} to {app}"),
            Action::Remove(_) => format!("Removing {tweak} from {app}"),
            Action::On(_) => format!("Turning on {tweak} in {app}"),
            Action::Off(_) => format!("Turning off {tweak} in {app}"),
        }
    }

    pub fn done(&self) -> String {
        let (tweak, app) = (self.tweak().0, &self.app.name);
        match self.action {
            Action::Install(_) => format!("{tweak} is now in {app}."),
            Action::Remove(_) => format!("{tweak} is gone from {app}."),
            Action::On(_) => format!("{tweak} is on in {app}."),
            Action::Off(_) => format!("{tweak} is off in {app}."),
        }
    }

    /// Does it, which takes up to a minute. Gives back the warnings.
    pub fn run(&self, phone: &State, mut on_step: impl FnMut(String)) -> Result<Vec<String>, Failure> {
        let started = Instant::now();
        let mut steps: Vec<(f64, String)> = Vec::new();
        let folder = self.app.folder.as_str();
        let step = |step: String| {
            steps.push((started.elapsed().as_secs_f64(), step.clone()));
            on_step(step);
        };
        let Outcome { result, log } = match &self.action {
            Action::Install(deb) => match deb.file().to_str() {
                Some(file) => backend::tweak(&["install", file, folder], step),
                None => Outcome {
                    result: Err("The file's name has letters this app cannot use. Rename it.".into()),
                    log: vec![],
                },
            },
            Action::Remove(tweak) => backend::tweak(&["remove", folder, &tweak.id], step),
            Action::On(tweak) => backend::tweak(&["on", folder, &tweak.id], step),
            Action::Off(tweak) => backend::tweak(&["off", folder, &tweak.id], step),
        };
        result.map_err(|error| {
            let secrets = backend::secrets();
            let time = now();
            let report = self.report(phone, &time, &steps, started.elapsed().as_secs_f64(), &error, &log);
            let report = mask(&report, &secrets);
            let file = folder_of_logs().and_then(|dir| save(&dir, &time, self.tweak().0, &report));
            Failure { error: mask(&error, &secrets), report, file }
        })
    }

    fn report(
        &self,
        phone: &State,
        time: &str,
        steps: &[(f64, String)],
        total: f64,
        error: &str,
        log: &[String],
    ) -> String {
        let or_unknown = |text: Option<&str>| text.filter(|t| !t.is_empty()).unwrap_or("unknown").to_string();
        let (tweak, version) = self.tweak();
        let mut text = String::new();
        let _ = writeln!(text, "{}", self.doing());
        let _ = writeln!(text, "Time:    {time}");
        let _ = writeln!(text, "Tweak:   {tweak}, version {}", or_unknown(Some(version)));
        let _ = writeln!(
            text,
            "App:     {} ({}), version {}",
            self.app.name,
            self.app.bundle,
            or_unknown(self.app.version.as_deref())
        );
        let model = phone.model.as_deref().map(|m| format!("{} ({m})", model_name(m)));
        let _ = writeln!(text, "iPhone:  {}, iOS {}", or_unknown(model.as_deref()), or_unknown(phone.ios.as_deref()));
        let _ = writeln!(text, "\nSteps:");
        for (at, (start, step)) in steps.iter().enumerate() {
            let end = steps.get(at + 1).map_or(total, |next| next.0);
            let _ = writeln!(text, "  {:>6.1} s  {step}", end - start);
        }
        let _ = writeln!(text, "  {total:>6.1} s  in total\n\nError:   {error}\n\nLog:");
        for line in log {
            let _ = writeln!(text, "  {line}");
        }
        if log.is_empty() {
            let _ = writeln!(text, "  (nothing more was reported)");
        }
        text
    }
}

/// The local time. The standard library only knows UTC.
fn now() -> String {
    let date = Command::new("date").arg("+%Y-%m-%d %H:%M:%S").output();
    date.map(|o| clean(&String::from_utf8_lossy(&o.stdout))).ok().filter(|t| !t.is_empty()).unwrap_or_else(|| {
        let since = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default();
        since.as_secs().to_string()
    })
}

fn folder_of_logs() -> Option<PathBuf> {
    let state = std::env::var_os("XDG_STATE_HOME").map(PathBuf::from).filter(|p| p.is_absolute());
    let state = state.or_else(|| Some(std::env::home_dir()?.join(".local/state")))?;
    Some(state.join("iosxinject/logs"))
}

fn save(dir: &Path, time: &str, tweak: &str, report: &str) -> Option<PathBuf> {
    // The name comes from the .deb: no slashes or dots may get through.
    let safe: String = tweak.chars().map(|c| if c.is_alphanumeric() { c } else { '-' }).take(40).collect();
    let file = dir.join(format!("{}-{safe}.log", time.replace(' ', "_").replace(':', "-")));
    std::fs::create_dir_all(dir).ok()?;
    std::fs::write(&file, report).ok()?;
    for old in logs(dir).iter().rev().skip(KEEP_LOGS) {
        let _ = std::fs::remove_file(old);
    }
    Some(file)
}

/// Oldest first: the names start with the time.
fn logs(dir: &Path) -> Vec<PathBuf> {
    let files = std::fs::read_dir(dir).into_iter().flatten().flatten().map(|e| e.path());
    let mut logs: Vec<_> = files.filter(|p| p.extension().is_some_and(|e| e == "log")).collect();
    logs.sort();
    logs
}

/// The newest saved log and its text.
pub fn newest_log() -> Option<(PathBuf, String)> {
    let file = logs(&folder_of_logs()?).pop()?;
    let bytes = std::fs::read(&file).ok()?;
    let text = String::from_utf8_lossy(&bytes).lines().map(printable).collect::<Vec<_>>().join("\n");
    Some((file, text))
}

/// Hides the iPhone's UDID and the Apple team ID: from the settings, and anything that looks like one.
fn mask(text: &str, secrets: &[String]) -> String {
    let mut hidden: Vec<(String, &str)> = Vec::new();
    for word in secrets
        .iter()
        .map(String::as_str)
        .chain([text])
        .flat_map(|t| t.split(|c: char| !c.is_ascii_alphanumeric() && c != '-'))
    {
        if is_udid(word) {
            hidden.push((word.to_string(), "[UDID]"));
            hidden.push((word.replace('-', ""), "[UDID]"));
        }
        // XTL-<team>.com.example.XLauncher; the team also shows up alone.
        if let Some(team) = word.find("XTL-").and_then(|at| word.get(at + 4..at + 14))
            && team.bytes().all(|b| b.is_ascii_alphanumeric())
        {
            hidden.push((team.to_string(), "[TEAM]"));
        }
    }
    // Whatever stands in the settings is hidden, also in a form not known here.
    hidden.extend(secrets.iter().filter(|s| s.len() >= 8).map(|s| (s.clone(), "[HIDDEN]")));
    let mut text = text.to_string();
    for (secret, name) in hidden {
        text = replace_any_case(&text, &secret, name);
    }
    text
}

/// 00008130-001234567890ABCD, or 40 hex digits on older models.
fn is_udid(word: &str) -> bool {
    let hex = |part: &str, length| part.len() == length && part.bytes().all(|b| b.is_ascii_hexdigit());
    hex(word, 40) || word.split_once('-').is_some_and(|(a, b)| hex(a, 8) && hex(b, 16))
}

fn replace_any_case(text: &str, what: &str, with: &str) -> String {
    // ASCII only, so positions in both texts are the same.
    let (lower, what) = (text.to_ascii_lowercase(), what.to_ascii_lowercase());
    let mut out = String::new();
    let mut from = 0;
    for (at, _) in lower.match_indices(&what) {
        out += &text[from..at];
        out += with;
        from = at + what.len();
    }
    out + &text[from..]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hides_udid_and_team() {
        let secrets = ["00008130-001A2B3C4D5E6F70".to_string(), "XTL-AB12CD34EF.com.example.XLauncher".to_string()];
        let text = "phone 00008130-001a2b3c4d5e6f70 / 00008130001A2B3C4D5E6F70, team ab12cd34ef, app XTL-AB12CD34EF.com.example.XLauncher é";
        let masked = mask(text, &secrets);
        assert_eq!(masked, "phone [UDID] / [UDID], team [TEAM], app XTL-[TEAM].com.example.XLauncher é");
        // Also without a settings file.
        assert_eq!(mask(text, &[]), masked);
        assert_eq!(mask("com.spotify.client 9.1.0", &secrets), "com.spotify.client 9.1.0");
    }

    #[test]
    fn report_says_everything() {
        let tweak =
            Tweak { id: "a.b".into(), name: Some("Buddy".into()), version: Some("1.0".into()), ..Tweak::default() };
        let app = App {
            name: "Spotify".into(),
            bundle: "com.spotify.client".into(),
            version: Some("9.1".into()),
            ..App::default()
        };
        let phone = State { model: Some("iPhone16,2".into()), ios: Some("27.2".into()), ..State::default() };
        let steps = [(0.0, "Copying".to_string()), (1.5, "Signing".to_string())];
        let job = Job { action: Action::Remove(tweak), app };
        let text = job.report(&phone, "2026-01-02 03:04:05", &steps, 4.0, "No space", &["line one".into()]);
        for part in [
            "2026-01-02 03:04:05",
            "Buddy, version 1.0",
            "Spotify (com.spotify.client), version 9.1",
            "iPhone 15 Pro Max (iPhone16,2), iOS 27.2",
            "1.5 s  Copying",
            "2.5 s  Signing",
            "Error:   No space",
            "line one",
        ] {
            assert!(text.contains(part), "{part} in {text}");
        }
    }

    #[test]
    fn keeps_the_newest_logs_and_safe_names() {
        let dir = tempfile::tempdir().unwrap();
        for n in 10..35 {
            save(dir.path(), &format!("2026-01-01 00:00:{n}"), "../../Evil/Tweak", "x").unwrap();
        }
        let logs = logs(dir.path());
        assert_eq!(logs.len(), KEEP_LOGS);
        assert_eq!(logs[0].file_name().unwrap(), "2026-01-01_00-00-15-------Evil-Tweak.log");
    }
}
