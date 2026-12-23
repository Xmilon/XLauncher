//! Draws screens into memory. `cargo test screens -- --nocapture` prints them.

use std::path::PathBuf;
use std::sync::Arc;
use std::sync::mpsc::{Receiver, channel};
use std::time::{Duration, Instant, SystemTime};

use crossterm::event::{Event, KeyCode, KeyEvent, KeyModifiers, MouseButton, MouseEvent, MouseEventKind};
use ratatui::Terminal;
use ratatui::backend::TestBackend;
use ratatui::widgets::ListState;

use crate::app::{App, Dialog, LogView, Msg};
use crate::backend::State;
use crate::deb::Deb;
use crate::drop::Found;
use crate::job::{Action, Failure, Job};

fn state(state: &str) -> State {
    let json = format!(
        r#"{{"state":"{state}","name":"Milon's iPhone","model":"iPhone16,2","ios":"27.2","battery":45,"charging":true}}"#
    );
    serde_json::from_str(&json).unwrap()
}

const APPS: &str = r#"[
  {"folder":"f.youtube","name":"YouTube","bundle":"com.google.ios.youtube","version":"20.1.3","running":false,"usage":null,"tweaks":[]},
  {"folder":"f.spotify","name":"Spotify","bundle":"com.spotify.client","version":"9.1.0","running":true,"usage":{"memory":135,"cpu":8.5},
   "tweaks":[{"id":"com.xmilon.littlerobot","name":"Little Robot","version":"1.0","author":"xmilon","about":"A small robot with headphones that walks on the bar and nods to the music.","on":true},
             {"id":"b","name":"Lyrics Plus","version":"2.3","author":null,"about":null,"on":false}]},
  {"folder":"f.long","name":"An App With A Really Long Name That Never Ends 写真","bundle":"x.y","version":"1.0.0-beta.12345","running":true,"usage":null}
]"#;

fn app(ready: &str) -> (App, Receiver<Msg>) {
    let (sender, news) = channel();
    let mut app = App::new(sender);
    app.on_msg(Msg::State(Ok(state(ready))));
    app.on_msg(Msg::Apps(Ok(serde_json::from_str(APPS).unwrap())));
    (app, news)
}

fn buddy(bundle: &str) -> Deb {
    Deb {
        name: "Little Robot".into(),
        id: "com.xmilon.littlerobot".into(),
        version: "1.1".into(),
        author: "xmilon".into(),
        about: "A small robot with headphones that walks on the bar and nods to the music.".into(),
        bundles: vec![bundle.into()],
        ..Deb::default()
    }
}

fn draw(app: &mut App, width: u16, height: u16) -> String {
    let mut terminal = Terminal::new(TestBackend::new(width, height)).unwrap();
    terminal.draw(|frame| crate::ui::draw(frame, app)).unwrap();
    let text = terminal.backend().to_string();
    println!("{text}");
    text
}

fn press(app: &mut App, code: KeyCode) {
    app.on_msg(Msg::Input(Event::Key(KeyEvent::new(code, KeyModifiers::NONE))));
}

fn read(app: &mut App, deb: Deb) {
    app.dialog = Some(Dialog::Reading("x.deb".into()));
    app.on_msg(Msg::Read("x.deb".into(), Box::new(Ok(deb))));
}

fn job(app: &App) -> Job {
    Job { action: Action::Install(Arc::new(buddy("com.spotify.client"))), app: app.app().unwrap().clone() }
}

fn has(text: &str, parts: &[&str]) {
    for part in parts {
        assert!(text.contains(part), "no {part:?} in\n{text}");
    }
}

/// Every screen in every size, with what must be readable at the usual ones.
#[test]
fn screens() {
    let failure = "✗ The app did not start";
    let log: String = (1..60).map(|n| format!("  log line {n}\n")).collect();
    let long = "a/very".repeat(40);
    type Make = Box<dyn Fn(&mut App)>;
    let dialogs: Vec<(Make, Vec<&str>)> = vec![
        (
            Box::new(|_| {}),
            vec![
                "Milon's iPhone",
                "iPhone 15 Pro Max",
                "iOS 27.2",
                "45%",
                "Connected",
                "Spotify",
                "135 MB",
                "2 tweaks",
                "Little Robot",
                " on ",
                " off ",
            ],
        ),
        (Box::new(|a| a.dialog = Some(Dialog::Help)), vec!["Drop a .deb file", "remove the tweak", "close"]),
        (
            Box::new(|a| read(a, buddy("com.spotify.client"))),
            vec![
                "Add this tweak?",
                "Little Robot  1.1",
                "by xmilon",
                "‹ Spotify ›",
                "Replaces version 1.0",
                "every app open in it closes",
                "Enter add",
            ],
        ),
        (Box::new(|a| read(a, buddy("com.other.app"))), vec!["com.other.app", "It is not made for Spotify"]),
        (
            Box::new(|a| {
                press(a, KeyCode::Tab);
                press(a, KeyCode::Char('d'))
            }),
            vec!["Remove this tweak?", "Enter remove", "closes"],
        ),
        (
            Box::new(|a| {
                let steps = vec![
                    ("Copying".into(), Instant::now()),
                    ("Signing".into(), Instant::now() + Duration::from_secs(2)),
                ];
                a.dialog = Some(Dialog::Working { job: job(a), steps, started: Some(Instant::now()) });
            }),
            vec!["Adding Little Robot to Spotify", "✓ Copying  2.0 s", "Signing"],
        ),
        (
            Box::new(|a| {
                a.dialog = Some(Dialog::Success("Little Robot is now in Spotify.".into(), vec!["It is old.".into()]))
            }),
            vec!["✓ Little Robot is now in Spotify.", "! It is old."],
        ),
        (
            Box::new(move |a| {
                a.dialog = Some(Dialog::Working { job: job(a), steps: vec![], started: Some(Instant::now()) });
                let failure = Failure {
                    error: "The app did not start".into(),
                    report: log.clone(),
                    file: Some("/logs/x.log".into()),
                };
                a.on_msg(Msg::Done(Err(failure)));
            }),
            vec![failure, "try again", "log line 59", "/logs/x.log", "copy log"],
        ),
        (
            Box::new(move |a| {
                a.dialog = Some(Dialog::Unreadable(long.clone().into(), "This is not a .deb file.".into()))
            }),
            vec!["This is not a .deb file."],
        ),
        (
            Box::new(|a| {
                let files = (0..30).map(|n| Found {
                    path: PathBuf::from(format!("/a/tweak{n}.deb")),
                    size: 40_000,
                    changed: SystemTime::now(),
                });
                let mut list = ListState::default();
                list.select(Some(1));
                a.dialog = Some(Dialog::Pick(Some(files.collect()), list));
            }),
            vec!["tweak1.deb", "40 KB", "Enter open"],
        ),
    ];
    for (make, parts) in dialogs {
        for (width, height) in [(80, 24), (120, 35)] {
            let (mut app, _news) = app("ready");
            make(&mut app);
            has(&draw(&mut app, width, height), &parts);
        }
        // Small and odd sizes only must not crash.
        for (width, height) in [(1, 1), (30, 10), (40, 12), (63, 20), (200, 11), (50, 60)] {
            let (mut app, _news) = app("ready");
            make(&mut app);
            draw(&mut app, width, height);
        }
    }
}

#[test]
fn says_what_to_do() {
    for (name, advice) in [
        ("no_cable", "Connect your iPhone"),
        ("untrusted", "tap Trust and enter your PIN"),
        ("locked", "Enter your PIN on the iPhone"),
        ("no_xlauncher", "Install it"),
        ("debug_off", "Debug mode"),
    ] {
        for size in [(80, 24), (120, 35), (80, 14)] {
            let (mut app, _news) = app(name);
            has(&draw(&mut app, size.0, size.1), &[advice, "Spotify"]);
        }
    }
    let (sender, _news) = channel();
    let mut app = App::new(sender);
    has(&draw(&mut app, 80, 24), &["Looking for the iPhone"]);
    app.on_msg(Msg::State(Err("The iPhone helper is missing: /x.".into())));
    has(&draw(&mut app, 80, 24), &["The iPhone helper is missing: /x."]);
}

#[test]
fn chooses_the_app_only_for_people_who_did_not() {
    let (mut one, _news) = app("ready");
    assert_eq!(one.app().unwrap().name, "Spotify", "the open app comes first");
    read(&mut one, buddy("com.google.ios.youtube"));
    assert_eq!(one.app().unwrap().name, "YouTube");

    let (mut two, _news) = app("ready");
    press(&mut two, KeyCode::Down);
    read(&mut two, buddy("com.google.ios.youtube"));
    assert_ne!(two.app().unwrap().name, "YouTube");
    press(&mut two, KeyCode::Left);
    press(&mut two, KeyCode::Left);
    assert_eq!(two.app().unwrap().name, "YouTube");
}

#[test]
fn waits_for_the_pin_then_can_be_cancelled() {
    let (mut app, _news) = app("locked");
    read(&mut app, buddy("com.spotify.client"));
    press(&mut app, KeyCode::Enter);
    has(&draw(&mut app, 80, 24), &["Locked", "Enter your PIN on the iPhone.", "goes on by itself"]);
    press(&mut app, KeyCode::Esc);
    assert!(app.dialog.is_none());
}

#[test]
fn mouse_selects_and_presses_keys() {
    let (mut app, _news) = app("ready");
    let click = |app: &mut App, what: &str| {
        let text = draw(app, 80, 24);
        // The backend prints each line in quotes.
        let (row, line) = text.lines().enumerate().find(|(_, l)| l.contains(what)).unwrap();
        let column = line[..line.find(what).unwrap()].chars().count() - 1;
        let kind = MouseEventKind::Down(MouseButton::Left);
        let mouse = MouseEvent { kind, column: column as u16, row: row as u16, modifiers: KeyModifiers::NONE };
        app.on_msg(Msg::Input(Event::Mouse(mouse)));
    };
    click(&mut app, "YouTube");
    assert_eq!(app.app().unwrap().name, "YouTube");
    click(&mut app, "Spotify");
    click(&mut app, "Lyrics Plus");
    click(&mut app, "d remove");
    has(&draw(&mut app, 80, 24), &["Lyrics Plus goes away"]);
    click(&mut app, "Esc keep it");
    assert!(app.dialog.is_none());
}

#[test]
fn typed_and_pasted_paths_open_the_file() {
    let (mut typed, _news) = app("ready");
    for c in "/nope/a.deb".chars() {
        press(&mut typed, KeyCode::Char(c));
    }
    press(&mut typed, KeyCode::Enter);
    assert!(matches!(&typed.dialog, Some(Dialog::Reading(p)) if p.ends_with("a.deb")));

    let (mut pasted, news) = app("ready");
    pasted.on_msg(Msg::Input(Event::Paste("'/nope/b.deb' '/nope/c.deb'\n".into())));
    assert_eq!(pasted.queue.len(), 1);
    pasted.on_msg(news.recv_timeout(Duration::from_secs(5)).unwrap());
    has(&draw(&mut pasted, 80, 24), &["b.deb", "This file does not exist."]);
    press(&mut pasted, KeyCode::Enter);
    assert!(matches!(&pasted.dialog, Some(Dialog::Reading(p)) if p.ends_with("c.deb")));
}

#[test]
fn log_scrolls_and_copies() {
    let (mut app, _news) = app("ready");
    let text: String = (1..100).map(|n| format!("line {n}\n")).collect();
    app.dialog = Some(Dialog::Log(LogView { text, file: None, top: usize::MAX }));
    has(&draw(&mut app, 80, 24), &["line 99"]);
    press(&mut app, KeyCode::Home);
    has(&draw(&mut app, 80, 24), &["line 1 "]);
    press(&mut app, KeyCode::Char('c'));
    assert!(app.copy.as_ref().is_some_and(|c| c.contains("line 99")));
}
