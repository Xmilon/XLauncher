//! The commands without a screen, for scripts.

use std::path::Path;
use std::sync::Arc;
use std::time::{Duration, Instant};

use crate::backend::{self, App, State, Tweak, model_name};
use crate::deb::{self, Deb, Fit, clean};
use crate::job::{self, Action, Job, RESTARTS};

pub const HELP: &str = "\
iosxinject puts tweaks (.deb files) into the apps inside XLauncher.

  iosxinject                          open the app, then drop a .deb file on it
  iosxinject list                     show the apps and their tweaks
  iosxinject install FILE.deb [APP]   add a tweak; without APP, to the app it is made for
  iosxinject remove APP TWEAK         remove a tweak again
  iosxinject on APP TWEAK             turn a tweak on
  iosxinject off APP TWEAK            turn a tweak off
  iosxinject log                      show the newest log of a failure
  iosxinject --help                   show this

APP is the app's name, its ID (com.spotify.client) or its folder. TWEAK is a name or an ID.
Changes restart XLauncher, so every app open in it closes.

It uses ../control/target/release/phone-control; IOSXINJECT_BACKEND names another program.
Exit codes: 0 done, 1 it did not work, 2 wrong command.";

pub enum Error {
    Usage,
    Failed(String),
    /// Already explained.
    Shown,
}

impl From<String> for Error {
    fn from(text: String) -> Error {
        Error::Failed(text)
    }
}

pub fn run(args: &[&str]) -> Result<(), Error> {
    match args {
        ["-h" | "--help" | "help"] => println!("{HELP}"),
        ["-V" | "--version"] => println!("iosxinject {}", env!("CARGO_PKG_VERSION")),
        ["list"] => list()?,
        ["log"] => match job::newest_log() {
            Some((file, text)) => {
                println!("{text}");
                eprintln!("\n{}", file.display());
            }
            None => return Err(Error::Failed("No logs yet. One is saved when something fails.".into())),
        },
        ["install", file] => install(file, None)?,
        ["install", file, app] => install(file, Some(app))?,
        [what @ ("remove" | "on" | "off"), app, tweak] => {
            let phone = phone(true)?;
            let app = find_app(&backend::apps()?, app)?.clone();
            let tweak = find_tweak(&app, tweak)?.clone();
            let action = match *what {
                "remove" => Action::Remove(tweak),
                "on" => Action::On(tweak),
                _ => Action::Off(tweak),
            };
            change(&phone, Job { action, app })?;
        }
        _ => return Err(Error::Usage),
    }
    Ok(())
}

/// The iPhone, once it can be used. A change needs it unlocked, the list does not.
fn phone(unlocked: bool) -> Result<State, String> {
    let mut asked = false;
    let end = Instant::now() + Duration::from_secs(120);
    loop {
        let phone = backend::state()?;
        let locked = phone.state == "locked";
        if phone.is_ready() || locked && !unlocked {
            return Ok(phone);
        }
        let (state, advice) = phone.advice();
        if !locked || Instant::now() > end {
            return Err(format!("{state}. {advice}"));
        }
        if !asked {
            eprintln!("{advice}");
            asked = true;
        }
        std::thread::sleep(Duration::from_secs(2));
    }
}

fn list() -> Result<(), String> {
    let phone = phone(false)?;
    let apps = backend::apps()?;
    let name = phone.name.as_deref().map(clean).unwrap_or_else(|| "iPhone".into());
    let model = phone.model.as_deref().map(|m| format!(", {}", clean(model_name(m)))).unwrap_or_default();
    let ios = phone.ios.as_deref().map(|v| format!(", iOS {}", clean(v))).unwrap_or_default();
    println!("{name}{model}{ios}");
    if apps.is_empty() {
        println!("No apps in XLauncher yet.");
    }
    for app in &apps {
        let memory = app.memory().map(|m| format!(", {m:.0} MB")).unwrap_or_default();
        let open = if app.is_open() { format!("  open{memory}") } else { String::new() };
        println!("\n{} {}  ({}){open}", app.name, app.version.as_deref().unwrap_or_default(), app.bundle);
        for tweak in app.tweaks() {
            let switch = if tweak.on { "on " } else { "off" };
            println!(
                "  {switch}  {} {}  ({})",
                tweak.name(),
                tweak.version.as_deref().unwrap_or_default(),
                clean(&tweak.id)
            );
        }
    }
    Ok(())
}

fn install(file: &str, app: Option<&str>) -> Result<(), Error> {
    // Before asking the iPhone anything: a wrong file is the quickest thing to find out.
    let deb = deb::read(Path::new(file)).map_err(|e| format!("{}: {e}", clean(file)))?;
    let phone = phone(true)?;
    let apps = backend::apps()?;
    let app = match app {
        Some(name) => find_app(&apps, name)?,
        None => match_app(&apps, &deb)?,
    };
    match deb.fits(&app.bundle) {
        Fit::Yes => {}
        Fit::No => eprintln!("Warning: {} is not made for {}.", deb.name, app.name),
        Fit::Unknown => eprintln!("Warning: {} does not say if it works in {}.", deb.name, app.name),
    }
    change(&phone, Job { app: app.clone(), action: Action::Install(Arc::new(deb)) })
}

fn match_app<'a>(apps: &'a [App], deb: &Deb) -> Result<&'a App, String> {
    let at = deb.only_match(apps.iter().map(|a| a.bundle.as_str()));
    at.map(|at| &apps[at]).ok_or_else(|| {
        format!("{} does not name exactly one of your apps. Say which one: {}", deb.name, names(apps.iter()))
    })
}

fn names<'a>(apps: impl Iterator<Item = &'a App>) -> String {
    apps.map(|a| a.name.as_str()).collect::<Vec<_>>().join(", ")
}

fn find_app<'a>(apps: &'a [App], name: &str) -> Result<&'a App, String> {
    let wanted = name.to_lowercase();
    let hits: Vec<&App> =
        apps.iter().filter(|a| [&a.name, &a.bundle, &a.folder].iter().any(|t| t.to_lowercase() == wanted)).collect();
    match hits[..] {
        [app] => Ok(app),
        [] => Err(format!("No app called {name}. There are: {}", names(apps.iter()))),
        _ => {
            let folders: Vec<_> = hits.iter().map(|a| clean(&a.folder)).collect();
            Err(format!("{name} is there more than once. Use its folder: {}", folders.join(", ")))
        }
    }
}

fn find_tweak<'a>(app: &'a App, name: &str) -> Result<&'a Tweak, String> {
    let wanted = name.to_lowercase();
    let hits: Vec<&Tweak> =
        app.tweaks().iter().filter(|t| t.id.to_lowercase() == wanted || t.name().to_lowercase() == wanted).collect();
    match hits[..] {
        [tweak] => Ok(tweak),
        [] if app.tweaks().is_empty() => Err(format!("{} has no tweaks.", app.name)),
        [] => {
            let names: Vec<_> = app.tweaks().iter().map(Tweak::name).collect();
            Err(format!("{} has no tweak called {name}. There are: {}", app.name, names.join(", ")))
        }
        _ => {
            let ids: Vec<_> = hits.iter().map(|t| clean(&t.id)).collect();
            Err(format!("{name} is there more than once. Use its ID: {}", ids.join(", ")))
        }
    }
}

fn change(phone: &State, job: Job) -> Result<(), Error> {
    println!("{}. {RESTARTS}", job.doing());
    match job.run(phone, |step| println!("  {step}")) {
        Ok(warnings) => {
            println!("{}", job.done());
            for warning in warnings {
                eprintln!("Warning: {warning}");
            }
            Ok(())
        }
        Err(failure) => {
            let lines: Vec<&str> = failure.report.lines().collect();
            eprintln!("\nIt did not work: {}\n\nThe end of the log:", failure.error);
            for line in &lines[lines.len().saturating_sub(20)..] {
                eprintln!("  {line}");
            }
            match failure.file {
                Some(file) => eprintln!("\nThe whole log: {}", file.display()),
                None => eprintln!("\nThe log could not be saved."),
            }
            Err(Error::Shown)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn app(name: &str, bundle: &str, folder: &str) -> App {
        App { name: name.into(), bundle: bundle.into(), folder: folder.into(), ..App::default() }
    }

    #[test]
    fn finds_apps_by_any_name() {
        let apps = [
            app("Spotify", "com.spotify.client", "one.app"),
            app("Clock", "a.b", "two.app"),
            app("clock", "a.c", "three.app"),
        ];
        for name in ["spotify", "COM.spotify.client", "One.app"] {
            assert_eq!(find_app(&apps, name).unwrap().folder, "one.app");
        }
        assert!(find_app(&apps, "Clock").unwrap_err().contains("two.app, three.app"));
        assert!(find_app(&apps, "Spot").unwrap_err().contains("No app called Spot"));
    }
}
