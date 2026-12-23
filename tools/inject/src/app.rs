//! What the app knows and what keys, the mouse and the iPhone do to it. Drawing is in ui.rs.

use std::collections::VecDeque;
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::mpsc::Sender;
use std::time::{Duration, Instant};

use crossterm::event::{Event, KeyCode, KeyEvent, KeyEventKind, KeyModifiers, MouseButton, MouseEventKind};
use ratatui::layout::{Position, Rect};
use ratatui::widgets::ListState;

use crate::backend::{self, App as PhoneApp, State};
use crate::critter;
use crate::deb::{self, Deb};
use crate::drop::{self, Found};
use crate::job::{self, Action, Failure, Job};

pub enum Msg {
    Input(Event),
    /// The terminal is gone.
    InputEnded,
    State(Result<State, String>),
    Apps(Result<Vec<PhoneApp>, String>),
    Read(PathBuf, Box<Result<Deb, String>>),
    Found(Vec<Found>),
    Step(String),
    Done(Result<Vec<String>, Failure>),
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Pane {
    Apps,
    Tweaks,
}

pub struct LogView {
    pub text: String,
    pub file: Option<PathBuf>,
    /// The first line shown. Too big means the end; drawing puts it right.
    pub top: usize,
}

pub enum Dialog {
    Help,
    /// None while still searching.
    Pick(Option<Vec<Found>>, ListState),
    Reading(PathBuf),
    Unreadable(PathBuf, String),
    /// Asks before installing into the selected app.
    Install(Arc<Deb>),
    /// Asks before removing, turning on or turning off.
    Change(Job),
    Working {
        job: Job,
        steps: Vec<(String, Instant)>,
        /// None while it waits for the iPhone.
        started: Option<Instant>,
    },
    Success(String, Vec<String>),
    Failed(Job, String, LogView),
    Log(LogView),
}

/// Where things were drawn, for the mouse.
#[derive(Default)]
pub struct Spots {
    pub apps: Rect,
    pub tweaks: Rect,
    pub files: Rect,
    /// Key hints: a click presses the key.
    pub keys: Vec<(Rect, KeyCode)>,
}

pub struct App {
    sender: Sender<Msg>,
    /// None before the first answer.
    pub phone: Option<Result<State, String>>,
    pub apps: Option<Vec<PhoneApp>>,
    pub apps_error: Option<String>,
    /// The folder of the selected app: its place in the list can change.
    pub selected: Option<String>,
    /// The user selected it, so a dropped tweak does not change it.
    chosen: bool,
    pub apps_list: ListState,
    pub tweaks_list: ListState,
    pub pane: Pane,
    pub dialog: Option<Dialog>,
    pub queue: VecDeque<PathBuf>,
    pub notice: Option<(String, Instant)>,
    pub spots: Spots,
    pub frame: usize,
    pub focused: bool,
    pub quit: bool,
    pub redraw: bool,
    /// Text for the clipboard, taken by the main loop.
    pub copy: Option<String>,
    warned_about_quitting: bool,
    /// A path that a terminal types instead of pasting.
    typed: Option<(String, Instant)>,
    next_frame: Instant,
    next_state: Option<Instant>,
    next_apps: Option<Instant>,
}

impl App {
    pub fn new(sender: Sender<Msg>) -> App {
        let now = Instant::now();
        App {
            sender,
            phone: None,
            apps: None,
            apps_error: None,
            selected: None,
            chosen: false,
            apps_list: ListState::default(),
            tweaks_list: ListState::default(),
            pane: Pane::Apps,
            dialog: None,
            queue: VecDeque::new(),
            notice: None,
            spots: Spots::default(),
            frame: 0,
            focused: true,
            quit: false,
            redraw: true,
            copy: None,
            warned_about_quitting: false,
            typed: None,
            next_frame: now,
            next_state: Some(now),
            next_apps: None,
        }
    }

    pub fn app(&self) -> Option<&PhoneApp> {
        let selected = self.selected.as_deref()?;
        self.apps.as_ref()?.iter().find(|a| a.folder == selected)
    }

    pub fn is_ready(&self) -> bool {
        matches!(&self.phone, Some(Ok(state)) if state.is_ready())
    }

    fn is_running(&self) -> bool {
        matches!(self.dialog, Some(Dialog::Working { started: Some(_), .. }))
    }

    /// Works beside the screen. Sending the answer fails only when the app is quitting.
    fn spawn(&self, work: impl FnOnce(&Sender<Msg>) + Send + 'static) {
        let sender = self.sender.clone();
        std::thread::spawn(move || work(&sender));
    }

    // ---- time ----

    /// When the next thing is due.
    pub fn deadline(&self) -> Instant {
        let far = Instant::now() + Duration::from_secs(3600);
        // The iPhone is busy during a change: leave it alone.
        let polls = [self.next_state, self.next_apps].map(|t| t.filter(|_| !self.is_running()));
        let frame = self.focused.then_some(self.next_frame);
        let typed = self.typed.as_ref().map(|t| t.1);
        let notice = self.notice.as_ref().map(|n| n.1);
        polls.into_iter().chain([frame, typed, notice]).flatten().min().unwrap_or(far)
    }

    pub fn tick(&mut self) {
        let now = Instant::now();
        if self.focused && now >= self.next_frame {
            let working = matches!(self.dialog, Some(Dialog::Working { .. }));
            self.redraw |= working || critter::pose(self.frame) != critter::pose(self.frame + 1);
            self.frame += 1;
            self.next_frame = now + Duration::from_millis(250);
        }
        if self.typed.as_ref().is_some_and(|t| now >= t.1) {
            self.typed_ends();
        }
        if self.notice.as_ref().is_some_and(|n| now >= n.1) {
            self.notice = None;
            self.redraw = true;
        }
        if self.is_running() {
            return;
        }
        // None until the answer is there, so questions never pile up.
        if self.next_state.is_some_and(|t| now >= t) {
            self.next_state = None;
            self.spawn(|s| {
                let _ = s.send(Msg::State(backend::state()));
            });
        }
        if self.next_apps.is_some_and(|t| now >= t) {
            self.next_apps = None;
            self.spawn(|s| {
                let _ = s.send(Msg::Apps(backend::apps()));
            });
        }
    }

    // ---- news ----

    pub fn on_msg(&mut self, msg: Msg) {
        match msg {
            Msg::Input(event) => self.on_event(event),
            Msg::InputEnded => self.quit = true,
            Msg::State(state) => self.on_state(state),
            Msg::Apps(apps) => self.on_apps(apps),
            Msg::Read(path, result) => {
                // Only if it is still waited for.
                if matches!(&self.dialog, Some(Dialog::Reading(p)) if *p == path) {
                    self.dialog = Some(match *result {
                        Ok(deb) => Dialog::Install(Arc::new(deb)),
                        Err(error) => Dialog::Unreadable(path, error),
                    });
                    self.choose_for_tweak();
                }
            }
            Msg::Found(found) => {
                if let Some(Dialog::Pick(files, list)) = &mut self.dialog {
                    list.select((!found.is_empty()).then_some(0));
                    *files = Some(found);
                }
            }
            Msg::Step(step) => {
                if let Some(Dialog::Working { steps, .. }) = &mut self.dialog {
                    steps.push((step, Instant::now()));
                }
            }
            Msg::Done(result) => self.on_done(result),
        }
        self.redraw = true;
    }

    fn on_state(&mut self, mut state: Result<State, String>) {
        // A locked iPhone may not tell its name; keep the one from before.
        if let (Ok(new), Some(Ok(old))) = (&mut state, &self.phone)
            && new.state != "no_cable"
        {
            new.name = new.name.take().or_else(|| old.name.clone());
            new.model = new.model.take().or_else(|| old.model.clone());
            new.ios = new.ios.take().or_else(|| old.ios.clone());
        }
        let was_ready = self.is_ready();
        self.phone = Some(state);
        self.next_state = Some(Instant::now() + Duration::from_secs(if self.is_ready() { 5 } else { 2 }));
        let reachable = matches!(&self.phone, Some(Ok(s)) if s.is_ready() || s.state == "locked");
        if reachable && (!was_ready && self.is_ready() || self.apps.is_none()) && self.next_apps.is_none() {
            self.next_apps = Some(Instant::now());
        }
        if self.is_ready() && matches!(self.dialog, Some(Dialog::Working { started: None, .. })) {
            self.launch();
        }
    }

    fn on_apps(&mut self, apps: Result<Vec<PhoneApp>, String>) {
        let reachable = matches!(&self.phone, Some(Ok(s)) if s.is_ready() || s.state == "locked");
        self.next_apps = reachable.then(|| Instant::now() + Duration::from_secs(5));
        match apps {
            Ok(apps) => {
                self.apps_error = None;
                self.apps = Some(apps);
                if self.app().is_none() {
                    self.chosen = false;
                    let apps = self.apps.as_deref().unwrap_or_default();
                    let first = apps.iter().find(|a| a.is_open()).or(apps.first());
                    self.selected = first.map(|a| a.folder.clone());
                    self.choose_for_tweak();
                }
                self.keep_tweak_in_range();
            }
            // The old list stays: it is still right most of the time.
            Err(error) => self.apps_error = Some(error),
        }
    }

    fn on_done(&mut self, result: Result<Vec<String>, Failure>) {
        let Some(Dialog::Working { job, .. }) = self.dialog.take() else { return };
        self.dialog = Some(match result {
            Ok(warnings) => Dialog::Success(job.done(), warnings),
            Err(Failure { error, report, file }) => {
                Dialog::Failed(job, error, LogView { text: report, file, top: usize::MAX })
            }
        });
        self.warned_about_quitting = false;
        let now = Instant::now();
        self.next_state = Some(now);
        self.next_apps = Some(now);
    }

    /// Nobody chose an app: take the one the tweak is made for.
    fn choose_for_tweak(&mut self) {
        let (Some(Dialog::Install(deb)), Some(apps), false) = (&self.dialog, &self.apps, self.chosen) else { return };
        if let Some(at) = deb.only_match(apps.iter().map(|a| a.bundle.as_str())) {
            self.selected = Some(apps[at].folder.clone());
            self.tweaks_list = ListState::default();
        }
    }

    // ---- keys and mouse ----

    fn on_event(&mut self, event: Event) {
        match event {
            Event::Key(key) if key.kind != KeyEventKind::Release => self.on_key(key),
            Event::Paste(text) => self.on_drop(&text),
            Event::FocusGained => {
                self.focused = true;
                self.next_frame = Instant::now();
            }
            Event::FocusLost => self.focused = false,
            Event::Mouse(mouse) => {
                let at = Position::new(mouse.column, mouse.row);
                match mouse.kind {
                    MouseEventKind::Down(MouseButton::Left) => self.on_click(at),
                    MouseEventKind::ScrollUp => self.on_scroll(at, -1),
                    MouseEventKind::ScrollDown => self.on_scroll(at, 1),
                    _ => {}
                }
            }
            _ => {}
        }
    }

    fn on_key(&mut self, key: KeyEvent) {
        if key.modifiers.contains(KeyModifiers::CONTROL) {
            if key.code == KeyCode::Char('c') {
                self.quit_now();
            }
            return;
        }
        if self.typed_goes_on(key.code) {
            return;
        }
        self.press(key.code);
    }

    /// Terminals without bracketed paste type a dropped path. No key in the app starts like one.
    fn typed_goes_on(&mut self, code: KeyCode) -> bool {
        let soon = Instant::now() + Duration::from_millis(80);
        match (&mut self.typed, code) {
            (Some((text, until)), KeyCode::Char(c)) => {
                text.push(c);
                *until = soon;
            }
            (Some(_), KeyCode::Enter) => self.typed_ends(),
            (None, KeyCode::Char(c @ ('/' | '\'' | '"' | '~' | 'f'))) => self.typed = Some((c.to_string(), soon)),
            _ => return false,
        }
        true
    }

    fn typed_ends(&mut self) {
        // One key is a slip of the finger, not a file.
        if let Some((text, _)) = self.typed.take().filter(|t| t.0.len() > 3) {
            self.on_drop(&text);
        }
    }

    fn quit_now(&mut self) {
        if self.is_running() && !self.warned_about_quitting {
            self.warned_about_quitting = true;
            self.say("Still working on the iPhone. Press Ctrl+C again to quit anyway.");
        } else {
            self.quit = true;
        }
    }

    fn say(&mut self, text: &str) {
        self.notice = Some((text.to_string(), Instant::now() + Duration::from_secs(4)));
        self.redraw = true;
    }

    fn press(&mut self, code: KeyCode) {
        use KeyCode::{BackTab, Char, Down, End, Enter, Esc, Home, Left, PageDown, PageUp, Right, Tab, Up};
        let step = match code {
            Up | Char('k') => -1,
            Down | Char('j') => 1,
            PageUp => -8,
            PageDown => 8,
            Home => -1_000_000,
            End => 1_000_000,
            _ => 0,
        };
        let code = if code == Char('q') && self.dialog.is_some() { Esc } else { code };
        match &mut self.dialog {
            None => match code {
                Char('q') => self.quit_now(),
                Char('?') => self.dialog = Some(Dialog::Help),
                Char('o') => {
                    self.dialog = Some(Dialog::Pick(None, ListState::default()));
                    self.spawn(|s| {
                        let _ = s.send(Msg::Found(drop::find()));
                    });
                }
                Char('l') => match job::newest_log() {
                    Some((file, text)) => {
                        self.dialog = Some(Dialog::Log(LogView { text, file: Some(file), top: 0 }));
                    }
                    None => self.say("No logs yet. One is saved when something fails."),
                },
                Char('r') => {
                    let now = Some(Instant::now());
                    // Not while a question is still open.
                    self.next_state = self.next_state.and(now);
                    self.next_apps = self.next_apps.and(now);
                }
                Tab | BackTab => self.pane = if self.pane == Pane::Apps { Pane::Tweaks } else { Pane::Apps },
                Left | Char('h') | Esc => self.pane = Pane::Apps,
                Right => self.pane = Pane::Tweaks,
                Enter if self.pane == Pane::Apps => self.pane = Pane::Tweaks,
                Enter | Char(' ') | Char('d') | KeyCode::Delete => self.ask_change(matches!(code, Enter | Char(' '))),
                _ if step != 0 => self.go(step),
                _ => {}
            },
            Some(Dialog::Pick(files, list)) => match code {
                Esc => self.dialog = None,
                Enter => {
                    let file = files.as_ref().zip(list.selected()).and_then(|(files, at)| files.get(at));
                    if let Some(path) = file.map(|f| f.path.clone()) {
                        self.queue = [path].into();
                        self.next_file();
                    }
                }
                _ => move_by(list, files.as_ref().map_or(0, Vec::len), step),
            },
            Some(Dialog::Install(deb)) => match code {
                Esc => self.next_file(),
                Enter => {
                    let deb = deb.clone();
                    match self.app().cloned() {
                        Some(app) => self.start(Job { action: Action::Install(deb), app }),
                        None => self.say("Wait until the apps are listed."),
                    }
                }
                Left | Char('h') => self.go_app(-1),
                Right | Tab => self.go_app(1),
                _ => self.go_app(step),
            },
            Some(Dialog::Change(job)) => match code {
                Esc => self.dialog = None,
                Enter => {
                    let job = job.clone();
                    self.start(job);
                }
                _ => {}
            },
            Some(Dialog::Working { started, .. }) => {
                if code == Esc && started.is_none() {
                    self.next_file();
                } else if code == Esc {
                    self.say("This cannot be stopped halfway. It is done in a moment.");
                }
            }
            Some(Dialog::Failed(_, _, view) | Dialog::Log(view)) if step != 0 => {
                view.top = view.top.saturating_add_signed(step);
            }
            Some(Dialog::Failed(_, _, view) | Dialog::Log(view)) if code == Char('c') => {
                self.copy = Some(view.text.clone());
                self.say("Copied the log.");
            }
            Some(Dialog::Failed(job, ..)) if code == Char('r') => {
                let job = job.clone();
                self.start(job);
            }
            Some(_) if matches!(code, Esc | Enter) => self.next_file(),
            Some(_) => {}
        }
    }

    fn go(&mut self, step: isize) {
        match self.pane {
            Pane::Apps => self.go_app(step),
            Pane::Tweaks => {
                let count = self.app().map_or(0, |a| a.tweaks().len());
                move_by(&mut self.tweaks_list, count, step);
            }
        }
    }

    fn go_app(&mut self, step: isize) {
        let (Some(apps), true) = (&self.apps, step != 0) else { return };
        let now = apps.iter().position(|a| Some(&a.folder) == self.selected.as_ref()).unwrap_or(0);
        let next = now.saturating_add_signed(step).min(apps.len().saturating_sub(1));
        self.select(next);
    }

    fn select(&mut self, at: usize) {
        let Some(app) = self.apps.as_ref().and_then(|a| a.get(at)) else { return };
        self.chosen = true;
        if self.selected.as_ref() != Some(&app.folder) {
            self.selected = Some(app.folder.clone());
            self.tweaks_list = ListState::default();
            self.keep_tweak_in_range();
        }
    }

    fn keep_tweak_in_range(&mut self) {
        let count = self.app().map_or(0, |a| a.tweaks().len());
        let at = self.tweaks_list.selected().unwrap_or(0).min(count.saturating_sub(1));
        self.tweaks_list.select((count > 0).then_some(at));
    }

    fn ask_change(&mut self, switch: bool) {
        self.pane = Pane::Tweaks;
        let Some(app) = self.app().cloned() else { return };
        let Some(tweak) = self.tweaks_list.selected().and_then(|at| app.tweaks().get(at)).cloned() else {
            return self.say("No tweak to change here. Drop a .deb file to add one.");
        };
        let action = match (switch, tweak.on) {
            (false, _) => Action::Remove(tweak),
            (true, true) => Action::Off(tweak),
            (true, false) => Action::On(tweak),
        };
        self.dialog = Some(Dialog::Change(Job { action, app }));
    }

    fn on_click(&mut self, at: Position) {
        if let Some((_, code)) = self.spots.keys.iter().find(|(area, _)| area.contains(at)) {
            return self.press(*code);
        }
        // Each app, tweak and file takes two lines.
        let row =
            |area: Rect, list: &ListState| area.contains(at).then(|| list.offset() + usize::from(at.y - area.y) / 2);
        match &mut self.dialog {
            Some(Dialog::Pick(Some(files), list)) => {
                if let Some(hit) = row(self.spots.files, list).filter(|hit| *hit < files.len()) {
                    // The second click on the same file opens it.
                    if list.selected() == Some(hit) {
                        self.press(KeyCode::Enter);
                    } else {
                        list.select(Some(hit));
                    }
                }
            }
            Some(_) => {}
            None => {
                if let Some(hit) = row(self.spots.apps, &self.apps_list) {
                    self.pane = Pane::Apps;
                    self.select(hit);
                } else if let Some(hit) = row(self.spots.tweaks, &self.tweaks_list) {
                    self.pane = Pane::Tweaks;
                    if hit < self.app().map_or(0, |a| a.tweaks().len()) {
                        self.tweaks_list.select(Some(hit));
                    }
                }
            }
        }
    }

    fn on_scroll(&mut self, at: Position, step: isize) {
        match &mut self.dialog {
            None => {
                self.pane = if self.spots.apps.contains(at) { Pane::Apps } else { Pane::Tweaks };
                self.go(step);
            }
            Some(Dialog::Pick(files, list)) => move_by(list, files.as_ref().map_or(0, Vec::len), step),
            Some(Dialog::Failed(_, _, view) | Dialog::Log(view)) => view.top = view.top.saturating_add_signed(step * 3),
            Some(_) => {}
        }
    }

    // ---- tweaks ----

    pub fn on_drop(&mut self, text: &str) {
        if matches!(self.dialog, Some(Dialog::Working { .. })) {
            return self.say("Wait until this is done, then drop it again.");
        }
        let files = drop::paths(text, |p| p.exists());
        if files.is_empty() {
            return;
        }
        self.queue = files.into();
        self.next_file();
    }

    /// Closes the dialog and goes on with the next dropped file.
    fn next_file(&mut self) {
        self.dialog = self.queue.pop_front().map(|path| {
            let file = path.clone();
            self.spawn(move |s| {
                let result = Box::new(deb::read(&file));
                let _ = s.send(Msg::Read(file, result));
            });
            Dialog::Reading(path)
        });
    }

    fn start(&mut self, job: Job) {
        self.dialog = Some(Dialog::Working { job, steps: Vec::new(), started: None });
        if self.is_ready() {
            self.launch();
        }
    }

    fn launch(&mut self) {
        let Some(Dialog::Working { job, started, .. }) = &mut self.dialog else { return };
        *started = Some(Instant::now());
        let job = job.clone();
        let phone = self.phone.clone().and_then(Result::ok).unwrap_or_default();
        self.spawn(move |s| {
            let result = job.run(&phone, |step| {
                let _ = s.send(Msg::Step(step));
            });
            let _ = s.send(Msg::Done(result));
        });
    }

    /// Quitting in the middle leaves a thread holding the repacked copy: delete it here.
    pub fn clean_up(&self) {
        if let Some(Dialog::Working { job: Job { action: Action::Install(deb), .. }, .. }) = &self.dialog
            && let Some(copy) = &deb.copy
        {
            let _ = std::fs::remove_file(copy);
        }
    }
}

fn move_by(list: &mut ListState, count: usize, step: isize) {
    if count > 0 && step != 0 {
        let now = list.selected().unwrap_or(0);
        list.select(Some(now.saturating_add_signed(step).min(count - 1)));
    }
}
