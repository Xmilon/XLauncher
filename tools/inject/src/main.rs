//! iosxinject: puts .deb tweaks into the apps inside XLauncher.

mod app;
mod backend;
mod cli;
mod critter;
mod deb;
mod drop;
mod job;
mod ui;
#[cfg(test)]
mod ui_tests;

use std::io::{self, IsTerminal, stdout};
use std::process::ExitCode;
use std::sync::mpsc::{RecvTimeoutError, channel};
use std::time::Instant;

use crossterm::clipboard::CopyToClipboard;
use crossterm::cursor::Show;
use crossterm::event::{
    DisableBracketedPaste, DisableFocusChange, DisableMouseCapture, EnableBracketedPaste, EnableFocusChange,
    EnableMouseCapture,
};
use crossterm::execute;
use crossterm::terminal::{self, EnterAlternateScreen, LeaveAlternateScreen, SetTitle};
use ratatui::Terminal;
use ratatui::backend::CrosstermBackend;

use app::{App, Msg};

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args_os().skip(1).map(|a| a.to_string_lossy().into_owned()).collect();
    quiet_worker_panics();
    let result = if args.is_empty() {
        if !(io::stdin().is_terminal() && stdout().is_terminal()) {
            eprintln!("iosxinject needs a terminal. See iosxinject --help for commands without one.");
            return ExitCode::from(2);
        }
        screen().map_err(|e| cli::Error::Failed(format!("The terminal does not work: {e}.")))
    } else {
        cli::run(&args.iter().map(String::as_str).collect::<Vec<_>>())
    };
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(cli::Error::Usage) => {
            eprintln!("{}", cli::HELP);
            ExitCode::from(2)
        }
        Err(cli::Error::Failed(text)) => {
            eprintln!("{text}");
            ExitCode::FAILURE
        }
        Err(cli::Error::Shown) => ExitCode::FAILURE,
    }
}

/// A panic while reading a broken .deb is caught there and must not write over the screen.
/// One in the app itself puts the terminal back first, so that its message can be read.
fn quiet_worker_panics() {
    let main = std::thread::current().id();
    let print = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        if std::thread::current().id() == main {
            restore();
            print(info);
        }
    }));
}

fn restore() {
    if terminal::is_raw_mode_enabled().unwrap_or(false) {
        let _ = execute!(
            stdout(),
            DisableFocusChange,
            DisableMouseCapture,
            DisableBracketedPaste,
            LeaveAlternateScreen,
            Show
        );
        let _ = terminal::disable_raw_mode();
    }
}

fn screen() -> io::Result<()> {
    terminal::enable_raw_mode()?;
    let result = execute!(
        stdout(),
        EnterAlternateScreen,
        SetTitle("iosxinject"),
        EnableBracketedPaste,
        EnableMouseCapture,
        EnableFocusChange
    )
    .and_then(|()| run());
    restore();
    result
}

fn run() -> io::Result<()> {
    let mut terminal = Terminal::new(CrosstermBackend::new(stdout()))?;
    let (sender, news) = channel();
    let input = sender.clone();
    std::thread::spawn(move || {
        while let Ok(event) = crossterm::event::read() {
            if input.send(Msg::Input(event)).is_err() {
                return;
            }
        }
        let _ = input.send(Msg::InputEnded);
    });
    let mut app = App::new(sender);
    while !app.quit {
        app.tick();
        if std::mem::take(&mut app.redraw) {
            terminal.draw(|frame| ui::draw(frame, &mut app))?;
        }
        match news.recv_timeout(app.deadline().saturating_duration_since(Instant::now())) {
            Ok(msg) => app.on_msg(msg),
            Err(RecvTimeoutError::Timeout) => {}
            Err(RecvTimeoutError::Disconnected) => break,
        }
        // Everything that is already there, before drawing once.
        news.try_iter().for_each(|msg| app.on_msg(msg));
        if let Some(text) = app.copy.take() {
            execute!(stdout(), CopyToClipboard::to_clipboard_from(text))?;
        }
    }
    app.clean_up();
    Ok(())
}
