//! Draws everything. The background stays the terminal's own.

use std::path::Path;
use std::sync::OnceLock;
use std::time::Instant;

use crossterm::event::KeyCode;
use ratatui::Frame;
use ratatui::layout::{Constraint, Layout, Rect};
use ratatui::style::{Color, Modifier, Style};
use ratatui::text::{Line, Span};
use ratatui::widgets::{Block, BorderType, Clear, List, ListItem, ListState, Padding, Paragraph, Wrap};
use unicode_width::{UnicodeWidthChar, UnicodeWidthStr};

use crate::app::{App, Dialog, LogView, Pane, Spots};
use crate::backend::{App as PhoneApp, Tweak, model_name};
use crate::critter;
use crate::deb::{Deb, Fit, clean};
use crate::drop::Found;
use crate::job::{Action, Job, RESTARTS};

/// #D97757
pub const ACCENT: Color = Color::Rgb(217, 119, 87);
/// Readable on dark and on light backgrounds.
const QUIET: Color = Color::Rgb(135, 131, 123);
const GOOD: Color = Color::Rgb(120, 160, 100);
const BAD: Color = Color::Rgb(205, 80, 70);

const SPINNER: [&str; 4] = ["◐", "◓", "◑", "◒"];

/// crossterm leaves the colours out by itself; this is for shapes that need them.
pub fn colors() -> bool {
    static COLORS: OnceLock<bool> = OnceLock::new();
    *COLORS.get_or_init(|| std::env::var_os("NO_COLOR").is_none_or(|v| v.is_empty()))
}

fn quiet<'a>(text: impl Into<std::borrow::Cow<'a, str>>) -> Span<'a> {
    Span::styled(text, QUIET)
}

fn bold<'a>(text: impl Into<std::borrow::Cow<'a, str>>) -> Span<'a> {
    Span::styled(text, Modifier::BOLD)
}

fn accent<'a>(text: impl Into<std::borrow::Cow<'a, str>>) -> Span<'a> {
    Span::styled(text, Style::new().fg(ACCENT).add_modifier(Modifier::BOLD))
}

/// Cuts text that is too long, with "…".
fn fit(text: &str, width: usize) -> String {
    if text.width() <= width {
        return text.to_string();
    }
    let mut used = 1;
    let kept = text.chars().take_while(|c| {
        used += c.width().unwrap_or(0);
        used <= width
    });
    let kept: String = kept.collect();
    if width == 0 { kept } else { kept.trim_end().to_string() + "…" }
}

pub fn draw(frame: &mut Frame, app: &mut App) {
    app.spots = Spots::default();
    let area = frame.area();
    if area.width < 30 || area.height < 10 {
        let text = "Make this window a little bigger.";
        frame.render_widget(Paragraph::new(text).wrap(Wrap { trim: true }), area);
        return;
    }
    let tall = area.height >= 20 && area.width >= 50;
    let [head, body, foot] = Layout::vertical([
        Constraint::Length(if tall { critter::HEIGHT + 1 } else { 2 }),
        Constraint::Fill(1),
        Constraint::Length(1),
    ])
    .areas(area);
    header(frame, app, head, tall);

    let [left, right] = if area.width >= 64 {
        Layout::horizontal([Constraint::Percentage(45), Constraint::Fill(1)]).areas(body)
    } else {
        Layout::vertical([Constraint::Percentage(45), Constraint::Fill(1)]).areas(body)
    };
    apps(frame, app, left);
    details(frame, app, right);

    if let Some((notice, _)) = &app.notice {
        frame.render_widget(Line::from(accent(format!(" {}", fit(notice, foot.width as usize - 1)))), foot);
    } else if app.dialog.is_none() {
        let keys: &[_] = match app.pane {
            Pane::Apps => &[
                (KeyCode::Char('o'), "o", "add a tweak"),
                (KeyCode::Tab, "Tab", "tweaks"),
                (KeyCode::Char('l'), "l", "log"),
                (KeyCode::Char('?'), "?", "help"),
                (KeyCode::Char('q'), "q", "quit"),
            ],
            Pane::Tweaks => &[
                (KeyCode::Char(' '), "Space", "on/off"),
                (KeyCode::Char('d'), "d", "remove"),
                (KeyCode::Char('o'), "o", "add a tweak"),
                (KeyCode::Tab, "Tab", "apps"),
                (KeyCode::Char('?'), "?", "help"),
                (KeyCode::Char('q'), "q", "quit"),
            ],
        };
        hints(frame, &mut app.spots, foot, keys);
    }
    // Taken out so that the drawing can use the rest of the app.
    if let Some(mut open) = app.dialog.take() {
        dialog(frame, app, &mut open);
        app.dialog = Some(open);
    }
}

/// Key hints, as many as fit. They can be clicked.
fn hints(frame: &mut Frame, spots: &mut Spots, area: Rect, keys: &[(KeyCode, &str, &str)]) {
    let mut x = area.x + 1;
    for (code, key, what) in keys {
        let width = (key.width() + 1 + what.width()) as u16;
        if x + width > area.right() {
            break;
        }
        let spot = Rect::new(x, area.y, width, 1);
        frame.render_widget(Line::from(vec![accent(*key), Span::raw(" "), quiet(*what)]), spot);
        spots.keys.push((spot, *code));
        x += width + 3;
    }
}

fn header(frame: &mut Frame, app: &App, area: Rect, tall: bool) {
    let mut phone_line = Vec::new();
    let mut battery = Vec::new();
    let (mark, state, advice) = match &app.phone {
        None => (Span::styled("●", QUIET), "Looking for the iPhone…", String::new()),
        Some(Err(error)) => (Span::styled("●", BAD), "Cannot reach the iPhone", error.clone()),
        Some(Ok(phone)) => {
            let facts = [
                phone.name.as_deref().map(clean),
                phone.model.as_deref().map(|m| clean(model_name(m))),
                phone.ios.as_deref().map(|v| format!("iOS {}", clean(v))),
            ];
            for (at, fact) in facts.into_iter().flatten().enumerate() {
                phone_line.push(if at == 0 { bold(fact) } else { quiet(format!("  {fact}")) });
            }
            if let Some(level) = phone.battery {
                let full = (level / 20.0).round().clamp(0.0, 5.0) as usize;
                battery.push(quiet("   "));
                battery.push(Span::styled("▰".repeat(full), if level <= 20.0 { BAD } else { GOOD }));
                battery.push(quiet("▱".repeat(5 - full)));
                let charging = if phone.charging == Some(true) { ", charging" } else { "" };
                battery.push(quiet(format!(" {level:.0}%{charging}")));
            }
            let (state, advice) = phone.advice();
            let color = if phone.is_ready() { GOOD } else { ACCENT };
            (Span::styled("●", color), state, advice.to_string())
        }
    };
    let mut status = vec![mark, Span::raw(" "), Span::raw(state)];

    if !tall {
        // Two lines: what to do matters more than the battery.
        let mut line = vec![accent(" iosxinject  ")];
        line.append(&mut status);
        if advice.is_empty() {
            line.append(&mut battery);
        }
        let lines = vec![Line::from(line), Line::from(accent(format!(" {advice}")))];
        frame.render_widget(Paragraph::new(lines), area);
        return;
    }
    let [robot, _, text] =
        Layout::horizontal([Constraint::Length(critter::WIDTH), Constraint::Length(1), Constraint::Fill(1)])
            .areas(area);
    frame.render_widget(Paragraph::new(critter::lines(app.frame)), Rect { x: robot.x + 1, ..robot });
    let title = Line::from(vec![accent("iosxinject"), quiet("  tweaks for your apps in XLauncher")]);
    status.append(&mut battery);
    let mut lines = vec![title, Line::from(phone_line), Line::from(status)];
    if advice.is_empty() {
        lines.insert(1, Line::default());
    } else {
        lines.push(Line::from(accent(advice)));
    }
    frame.render_widget(Paragraph::new(lines).wrap(Wrap { trim: true }), text);
}

fn frame_block<'a>(title: impl Into<Line<'a>>, active: bool) -> Block<'a> {
    Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(if active { ACCENT } else { QUIET })
        .title(title)
        .padding(Padding::horizontal(1))
}

fn empty(frame: &mut Frame, area: Rect, text: &str) {
    frame.render_widget(Paragraph::new(quiet(text)).wrap(Wrap { trim: true }), area);
}

/// "left …… right", cutting the left part if needed.
fn row<'a>(mark: Span<'a>, left: &str, right: Span<'a>, width: usize, style: Style) -> Line<'a> {
    let room = width.saturating_sub(mark.width() + right.width() + 1);
    let left = fit(left, room);
    let gap = room + 1 - left.width();
    Line::from(vec![mark, Span::styled(left, style), Span::raw(" ".repeat(gap)), right])
}

fn chosen_style(chosen: bool, active: bool) -> Style {
    match (chosen, active) {
        (true, true) if colors() => Style::new().fg(ACCENT).add_modifier(Modifier::BOLD),
        (true, true) => Style::new().add_modifier(Modifier::BOLD | Modifier::REVERSED),
        _ => Style::new().add_modifier(Modifier::BOLD),
    }
}

fn bar(chosen: bool, active: bool) -> Span<'static> {
    Span::styled(if chosen { "▌" } else { " " }, if active { ACCENT } else { QUIET })
}

fn count(tweaks: usize) -> String {
    match tweaks {
        0 => "no tweaks".into(),
        1 => "1 tweak".into(),
        n => format!("{n} tweaks"),
    }
}

fn apps(frame: &mut Frame, app: &mut App, area: Rect) {
    let active = app.pane == Pane::Apps && app.dialog.is_none();
    let title = match &app.apps {
        Some(apps) => Line::from(vec![bold(" Apps "), quiet(format!("{} ", apps.len()))]),
        None => Line::from(bold(" Apps ")),
    };
    let block = frame_block(title, active);
    let inner = block.inner(area);
    frame.render_widget(block, area);
    let Some(apps) = &app.apps else {
        let text = match (&app.apps_error, &app.phone) {
            (Some(error), _) => error.as_str(),
            (_, Some(Ok(phone))) if phone.is_ready() => "Getting the apps…",
            _ => "Your apps show up here once the iPhone is connected.",
        };
        return empty(frame, inner, text);
    };
    if apps.is_empty() {
        return empty(frame, inner, "No apps in XLauncher yet. Add one on the iPhone first.");
    }
    let at = apps.iter().position(|a| Some(&a.folder) == app.selected.as_ref());
    app.apps_list.select(at);
    let width = inner.width as usize;
    let items = apps.iter().enumerate().map(|(n, a)| {
        let chosen = at == Some(n);
        let mut facts = Vec::new();
        if a.is_open() {
            facts.push(a.memory().map_or("open".into(), |m| format!("open, {m:.0} MB")));
        }
        facts.push(count(a.tweaks().len()));
        let dot = if a.is_open() { Span::styled("●", GOOD) } else { quiet("○") };
        let version = quiet(fit(a.version.as_deref().unwrap_or_default(), 12));
        let mut first = row(Span::raw(""), &a.name, version, width.saturating_sub(3), chosen_style(chosen, active));
        first.spans.splice(0..1, [bar(chosen, active), dot, Span::raw(" ")]);
        let second = Line::from(vec![
            bar(chosen, active),
            Span::raw("  "),
            quiet(fit(&facts.join(" · "), width.saturating_sub(3))),
        ]);
        ListItem::new(vec![first, second])
    });
    let list = List::new(items);
    app.spots.apps = inner;
    frame.render_stateful_widget(list, inner, &mut app.apps_list);
}

fn details(frame: &mut Frame, app: &mut App, area: Rect) {
    let active = app.pane == Pane::Tweaks && app.dialog.is_none();
    let Some(chosen) = app.app().cloned() else {
        let block = frame_block(bold(" Details "), active);
        let inner = block.inner(area);
        frame.render_widget(block, area);
        return empty(frame, inner, "Drop a .deb file on this window to add a tweak to an app.");
    };
    let width = area.width.saturating_sub(4) as usize;
    let block = frame_block(bold(format!(" {} ", fit(&chosen.name, width.saturating_sub(2)))), active);
    let inner = block.inner(area);
    frame.render_widget(block, area);

    let facts = app_facts(&chosen, inner.height >= 9);
    let [top, title, list, more] = Layout::vertical([
        Constraint::Length(facts.len() as u16 + 1),
        Constraint::Length(1),
        Constraint::Fill(1),
        Constraint::Length(if inner.height >= 16 && !chosen.tweaks().is_empty() { 5 } else { 0 }),
    ])
    .areas(inner);
    frame.render_widget(Paragraph::new(facts), top);
    frame.render_widget(Line::from(vec![bold("Tweaks "), quiet(chosen.tweaks().len().to_string())]), title);
    if chosen.tweaks().is_empty() {
        return empty(frame, list, "None yet. Drop a .deb file on this window, or press o to pick one.");
    }
    let at = app.tweaks_list.selected();
    let items = chosen.tweaks().iter().enumerate().map(|(n, t)| {
        let picked = at == Some(n);
        // Words, not only colours, tell on from off.
        let switch = if t.on { Span::styled(" on  ", GOOD) } else { quiet(" off ") };
        let version = quiet(fit(t.version.as_deref().unwrap_or_default(), 10));
        let mut first = row(Span::raw(""), t.name(), version, width.saturating_sub(6), chosen_style(picked, active));
        first.spans.splice(0..1, [bar(picked, active), switch]);
        let second =
            Line::from(vec![bar(picked, active), Span::raw("     "), quiet(fit(&about(t), width.saturating_sub(6)))]);
        ListItem::new(vec![first, second])
    });
    app.spots.tweaks = list;
    frame.render_stateful_widget(List::new(items), list, &mut app.tweaks_list);
    // The whole description of the chosen one, where there is room.
    if let Some(tweak) = at.and_then(|at| chosen.tweaks().get(at)) {
        let mut lines = vec![Line::default()];
        lines.extend(tweak.author.as_deref().filter(|a| !a.is_empty()).map(|a| Line::from(quiet(format!("By {a}")))));
        lines.push(Line::from(tweak.about.as_deref().unwrap_or_default()));
        frame.render_widget(Paragraph::new(lines).wrap(Wrap { trim: true }), more);
    }
}

fn about(tweak: &Tweak) -> String {
    [&tweak.about, &tweak.author].into_iter().flatten().find(|t| !t.is_empty()).cloned().unwrap_or_default()
}

fn app_facts(app: &PhoneApp, all: bool) -> Vec<Line<'static>> {
    let mut lines = Vec::new();
    if all {
        lines.push(fact("ID", app.bundle.clone()));
        lines.push(fact("Version", app.version.clone().unwrap_or_else(|| "unknown".into())));
    }
    let usage = app.usage.as_ref();
    let mut now = vec![if app.is_open() { "Open" } else { "Not open" }.to_string()];
    now.extend(usage.and_then(|u| u.memory).map(|m| format!("{m:.0} MB memory")));
    now.extend(usage.and_then(|u| u.cpu).map(|c| format!("{c:.0}% CPU")));
    lines.push(fact("Now", now.join(", ")));
    lines
}

fn fact(name: &str, value: String) -> Line<'static> {
    Line::from(vec![quiet(format!("{name:<9}")), Span::raw(value)])
}

// ---- dialogs ----

type Keys = &'static [(KeyCode, &'static str, &'static str)];

/// A box in the middle, as high as its text, with its keys below. Gives back the text's place.
fn card(frame: &mut Frame, spots: &mut Spots, title: &str, width: u16, height: u16, keys: Keys) -> Rect {
    let area = frame.area();
    let width = width.min(area.width - 2);
    let height = (height + 4).min(area.height - 1);
    let place = Rect::new((area.width - width) / 2, (area.height - 1 - height) / 2, width, height);
    // Nothing behind the card can be clicked.
    *spots = Spots::default();
    frame.render_widget(Clear, place);
    let block = frame_block(accent(format!(" {} ", fit(title, width as usize - 4))), true);
    let inner = block.inner(place);
    frame.render_widget(block, place);
    let [text, _, foot] =
        Layout::vertical([Constraint::Fill(1), Constraint::Length(1), Constraint::Length(1)]).areas(inner);
    hints(frame, spots, Rect { x: foot.x - 1, width: foot.width + 1, ..foot }, keys);
    text
}

/// A card with lines that wrap.
fn text_card(frame: &mut Frame, spots: &mut Spots, title: &str, lines: Vec<Line>, keys: Keys) {
    let width = 66.min(frame.area().width - 2);
    let lines: Vec<Line> = lines.into_iter().flat_map(|l| wrap(l, width as usize - 4)).collect();
    let place = card(frame, spots, title, width, lines.len() as u16, keys);
    frame.render_widget(Paragraph::new(lines), place);
}

/// Wraps one line at spaces, going on under where its last part began.
fn wrap(line: Line, width: usize) -> Vec<Line> {
    let indent = match line.spans.split_last() {
        Some((_, before)) => before.iter().map(Span::width).sum::<usize>().min(width / 2),
        None => 0,
    };
    let mut out = vec![Line::default()];
    let mut used = 0;
    for span in line.spans {
        for word in span.content.split_inclusive(' ') {
            for piece in pieces(word, width - indent) {
                if used + piece.trim_end().width() > width && used > indent {
                    out.push(Line::from(" ".repeat(indent)));
                    used = indent;
                }
                used += piece.width();
                if let Some(last) = out.last_mut() {
                    last.push_span(Span::styled(piece, span.style));
                }
            }
        }
    }
    out
}

/// Cuts a word that is wider than a whole line, such as a long path.
fn pieces(word: &str, width: usize) -> Vec<String> {
    let mut pieces = vec![String::new()];
    let mut used = 0;
    for c in word.chars() {
        let wide = c.width().unwrap_or(0);
        if used + wide > width.max(2) && c != ' ' {
            pieces.push(String::new());
            used = 0;
        }
        used += wide;
        if let Some(last) = pieces.last_mut() {
            last.push(c);
        }
    }
    pieces
}

fn file_name(path: &Path) -> String {
    clean(&path.file_name().unwrap_or(path.as_os_str()).to_string_lossy())
}

/// With ~ for the home folder.
fn short_path(path: &Path) -> String {
    match std::env::home_dir().and_then(|home| path.strip_prefix(home).ok().map(Path::to_path_buf)) {
        Some(rest) => clean(&Path::new("~").join(rest).to_string_lossy()),
        None => clean(&path.to_string_lossy()),
    }
}

fn note<'a>(text: impl Into<std::borrow::Cow<'a, str>>) -> Line<'a> {
    Line::from(vec![accent("! "), Span::raw(text)])
}

const CLOSE: Keys = &[(KeyCode::Enter, "Enter", "close")];

fn dialog(frame: &mut Frame, app: &mut App, open: &mut Dialog) {
    match open {
        Dialog::Help => help(frame, &mut app.spots),
        Dialog::Pick(files, list) => pick(frame, &mut app.spots, files.as_deref(), list),
        Dialog::Reading(path) => {
            let text = vec![Line::from(file_name(path))];
            text_card(frame, &mut app.spots, "Reading the file…", text, &[(KeyCode::Esc, "Esc", "cancel")]);
        }
        Dialog::Unreadable(path, error) => {
            let text = vec![Line::from(bold(file_name(path))), Line::default(), Line::from(error.as_str())];
            text_card(frame, &mut app.spots, "This file does not work", text, CLOSE);
        }
        Dialog::Install(deb) => install(frame, app, deb),
        Dialog::Change(job) => change(frame, app, job),
        Dialog::Working { job, steps, started } => working(frame, app, job, steps, *started),
        Dialog::Success(text, warnings) => {
            let mut lines = vec![Line::from(vec![Span::styled("✓ ", GOOD), bold(text.as_str())])];
            lines.push(Line::from(vec![Span::raw("  "), Span::raw("The app opens again on the iPhone.")]));
            if !warnings.is_empty() {
                lines.push(Line::default());
                lines.extend(warnings.iter().map(|w| note(w.as_str())));
            }
            let keys: Keys = if app.queue.is_empty() { CLOSE } else { &[(KeyCode::Enter, "Enter", "next file")] };
            text_card(frame, &mut app.spots, "Done", lines, keys);
        }
        Dialog::Failed(_, error, view) => {
            let keys: Keys = &[
                (KeyCode::Char('r'), "r", "try again"),
                (KeyCode::Char('c'), "c", "copy log"),
                (KeyCode::Up, "↑", "up"),
                (KeyCode::Down, "↓", "down"),
                (KeyCode::Enter, "Enter", "close"),
            ];
            let text = vec![
                Line::from(vec![Span::styled("✗ ", BAD), bold(error.as_str())]),
                Line::from(vec![
                    Span::raw("  "),
                    Span::raw(
                        "Keep the iPhone connected and unlocked, with XLauncher open. Then press r to try again.",
                    ),
                ]),
            ];
            log(frame, &mut app.spots, "It did not work", text, view, keys);
        }
        Dialog::Log(view) => {
            let keys: Keys = &[
                (KeyCode::Char('c'), "c", "copy log"),
                (KeyCode::Up, "↑", "up"),
                (KeyCode::Down, "↓", "down"),
                (KeyCode::Enter, "Enter", "close"),
            ];
            log(frame, &mut app.spots, "The newest log", Vec::new(), view, keys);
        }
    }
}

fn help(frame: &mut Frame, spots: &mut Spots) {
    let mut lines = vec![Line::from("Drop a .deb file on this window to put a tweak into an app."), Line::default()];
    for (key, what) in [
        ("o", "pick a .deb file from a list"),
        ("↑ ↓  j k", "move"),
        ("Tab  ← →", "switch between apps and tweaks"),
        ("Space", "turn the tweak on or off"),
        ("d", "remove the tweak"),
        ("l", "show the newest log"),
        ("r", "refresh now"),
        ("q  Ctrl+C", "quit"),
    ] {
        lines.push(Line::from(vec![accent(format!("{key:<11}")), Span::raw(what)]));
    }
    lines.extend([Line::default(), Line::from(quiet("The mouse works too, also on the keys below."))]);
    text_card(frame, spots, "Help", lines, CLOSE);
}

fn pick(frame: &mut Frame, spots: &mut Spots, files: Option<&[Found]>, list: &mut ListState) {
    let Some(files) = files.filter(|f| !f.is_empty()) else {
        let text = if files.is_none() {
            "Looking for .deb files…"
        } else {
            "No .deb files in Downloads, Projects or the current folder. Drop one on this window instead."
        };
        return text_card(frame, spots, "Add a tweak", vec![Line::from(text)], &[(KeyCode::Esc, "Esc", "close")]);
    };
    let keys: Keys = &[(KeyCode::Enter, "Enter", "open"), (KeyCode::Esc, "Esc", "cancel")];
    let place = card(frame, spots, "Add a tweak", 70, (files.len() * 2) as u16, keys);
    let width = place.width as usize;
    let at = list.selected();
    let items = files.iter().enumerate().map(|(n, file)| {
        let chosen = at == Some(n);
        let folder = file.path.parent().unwrap_or(&file.path);
        let facts = format!("{}, {}", age(file), size(file.size));
        ListItem::new(vec![
            row(bar(chosen, true), &file_name(&file.path), quiet(facts), width, chosen_style(chosen, true)),
            Line::from(vec![bar(chosen, true), quiet(fit(&short_path(folder), width.saturating_sub(1)))]),
        ])
    });
    spots.files = place;
    frame.render_stateful_widget(List::new(items), place, list);
}

fn age(file: &Found) -> String {
    let minutes = file.changed.elapsed().unwrap_or_default().as_secs() / 60;
    match minutes {
        0..60 => format!("{minutes} min ago"),
        60..1440 => format!("{} h ago", minutes / 60),
        1440..2880 => "1 day ago".into(),
        _ => format!("{} days ago", minutes / 1440),
    }
}

fn size(bytes: u64) -> String {
    if bytes < 1_000_000 { format!("{} KB", bytes.div_ceil(1000)) } else { format!("{:.1} MB", bytes as f64 / 1e6) }
}

fn install(frame: &mut Frame, app: &mut App, deb: &Deb) {
    let target = app.app().cloned();
    let name = target.as_ref().map_or("…", |a| a.name.as_str());
    let named: Vec<&str> = deb
        .bundles
        .iter()
        .map(|b| {
            let known = app.apps.iter().flatten().find(|a| a.bundle.eq_ignore_ascii_case(b));
            known.map_or(b.as_str(), |a| a.name.as_str())
        })
        .collect();
    let made_for = match named.len() {
        _ if deb.every_app() => "all apps".to_string(),
        0 => "not stated".to_string(),
        1..=4 => named.join(", "),
        n => format!("{} and {} more", named[..3].join(", "), n - 3),
    };
    let mut lines = vec![Line::from(vec![bold(deb.name.clone()), quiet(format!("  {}", deb.version))])];
    if !deb.author.is_empty() {
        lines.push(Line::from(quiet(format!("by {}", deb.author))));
    }
    if !deb.about.is_empty() {
        lines.push(Line::from(fit(&deb.about, 180)));
    }
    lines.extend([Line::default(), fact("Made for", made_for)]);
    lines.push(Line::from(vec![quiet("Goes in  "), accent("‹ "), bold(name), accent(" ›")]));
    if let Some(target) = &target {
        if let Some(old) = target.tweaks().iter().find(|t| t.id == deb.id) {
            lines.push(fact("Replaces", format!("version {}", old.version.as_deref().unwrap_or("unknown"))));
        }
        match deb.fits(&target.bundle) {
            Fit::Yes => {}
            Fit::No => lines.push(note(format!("It is not made for {name}. It may do nothing or make the app crash."))),
            Fit::Unknown => lines.push(note(format!("It does not say if it works in {name}."))),
        }
    }
    lines.extend([Line::default(), Line::from(quiet(RESTARTS))]);
    let title = match app.queue.len() {
        0 => "Add this tweak?".to_string(),
        n => format!("Add this tweak? ({n} more after it)"),
    };
    let keys: Keys =
        &[(KeyCode::Enter, "Enter", "add"), (KeyCode::Right, "← →", "other app"), (KeyCode::Esc, "Esc", "cancel")];
    text_card(frame, &mut app.spots, &title, lines, keys);
}

fn change(frame: &mut Frame, app: &mut App, job: &Job) {
    let (tweak, _) = job.tweak();
    let name = &job.app.name;
    let (title, text, keys): (_, _, Keys) = match job.action {
        Action::Remove(_) => (
            "Remove this tweak?",
            format!("{tweak} goes away, and {name} is as it was before it."),
            &[(KeyCode::Enter, "Enter", "remove"), (KeyCode::Esc, "Esc", "keep it")],
        ),
        Action::Off(_) => (
            "Turn it off?",
            format!("{name} starts without {tweak}. You can turn it on again any time."),
            &[(KeyCode::Enter, "Enter", "turn off"), (KeyCode::Esc, "Esc", "cancel")],
        ),
        _ => (
            "Turn it on?",
            format!("{name} starts with {tweak} again."),
            &[(KeyCode::Enter, "Enter", "turn on"), (KeyCode::Esc, "Esc", "cancel")],
        ),
    };
    let lines = vec![Line::from(text), Line::default(), Line::from(quiet(RESTARTS))];
    text_card(frame, &mut app.spots, title, lines, keys);
}

fn working(frame: &mut Frame, app: &mut App, job: &Job, steps: &[(String, Instant)], started: Option<Instant>) {
    let spinner = SPINNER[app.frame % SPINNER.len()];
    let Some(started) = started else {
        let (state, advice) = match &app.phone {
            Some(Ok(phone)) => phone.advice(),
            Some(Err(error)) => ("Cannot reach the iPhone", error.as_str()),
            None => ("Looking for the iPhone…", ""),
        };
        let lines = vec![
            Line::from(vec![accent(format!("{spinner} ")), bold(state)]),
            Line::from(vec![Span::raw("  "), Span::raw(advice.to_string())]),
            Line::default(),
            Line::from(quiet("It goes on by itself after that.")),
        ];
        return text_card(frame, &mut app.spots, &job.doing(), lines, &[(KeyCode::Esc, "Esc", "cancel")]);
    };
    let mut lines = Vec::new();
    for (n, (step, at)) in steps.iter().enumerate() {
        lines.push(match steps.get(n + 1) {
            Some((_, end)) => {
                let time = format!("  {:.1} s", (*end - *at).as_secs_f64());
                Line::from(vec![Span::styled("✓ ", GOOD), Span::raw(step.as_str()), quiet(time)])
            }
            None => Line::from(vec![accent(format!("{spinner} ")), bold(step.as_str())]),
        });
    }
    if steps.is_empty() {
        lines.push(Line::from(vec![accent(format!("{spinner} ")), bold("Starting")]));
    }
    lines.push(Line::default());
    let seconds = started.elapsed().as_secs();
    lines.push(Line::from(quiet(format!("{seconds} s. Keep the iPhone connected and unlocked."))));
    // On a small window the newest steps matter.
    let room = usize::from(frame.area().height.saturating_sub(6));
    let lines = lines.split_off(lines.len().saturating_sub(room));
    text_card(frame, &mut app.spots, &job.doing(), lines, &[]);
}

fn log(frame: &mut Frame, spots: &mut Spots, title: &str, head: Vec<Line>, view: &mut LogView, keys: Keys) {
    let area = frame.area();
    let width = 100.min(area.width - 2);
    let inside = width as usize - 4;
    let head: Vec<Line> = head.into_iter().flat_map(|l| wrap(l, inside)).collect();
    let lines: Vec<String> = view.text.lines().flat_map(|l| pieces(l, inside - 2)).collect();
    let head_height = head.len() as u16 + u16::from(!head.is_empty());
    let wanted = head_height + lines.len() as u16 + 2;
    let place = card(frame, spots, title, width, wanted.min(area.height), keys);
    let [top, text, _, path] = Layout::vertical([
        Constraint::Length(head_height.min(place.height.saturating_sub(4))),
        Constraint::Fill(1),
        Constraint::Length(1),
        Constraint::Length(1),
    ])
    .areas(place);
    frame.render_widget(Paragraph::new(head), top);
    let height = text.height as usize;
    view.top = view.top.min(lines.len().saturating_sub(height));
    let shown = lines.iter().skip(view.top).take(height);
    // A line on the left sets the log apart; its bright part shows where you are.
    let from = view.top * height / lines.len().max(1);
    let to = (view.top + height) * height / lines.len().max(1);
    let shown = shown.enumerate().map(|(n, line)| {
        let here = lines.len() > height && (from..=to).contains(&n);
        Line::from(vec![Span::styled("│ ", if here { ACCENT } else { QUIET }), Span::raw(line.as_str())])
    });
    frame.render_widget(Paragraph::new(shown.collect::<Vec<_>>()), text);
    let file = match &view.file {
        Some(file) => short_path(file),
        None => "The log could not be saved. Press c to copy it.".into(),
    };
    // The end of the path is the part that matters.
    let cut: String = file.chars().rev().take(inside).collect::<Vec<_>>().into_iter().rev().collect();
    frame.render_widget(quiet(cut), path);
}
