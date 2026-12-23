//! The same control on the iPhone itself: XLauncher reaches iOS's developer services through the loopback VPN, as for JIT,
//! so iOS sees a computer with a paired cable. Built as a static library into XLControl.dylib (Control/XLControl.swift).

use crate::{Any, Phone, mcp, screen::{Line, Word}};
use idevice::{RsdService, core_device::AppServiceClient};
use plist::{Dictionary, Value};
use std::{ffi::{CStr, CString, c_char}, ptr::null_mut, str::FromStr};
use tokio::sync::Notify;

// From Control/XLControl.swift. The texts are ours to free.
unsafe extern "C" {
    /// Where iOS's pairing service listens, as IP:PORT.
    fn xl_address() -> *mut c_char;
    /// One word per line: line number, left, top, right, bottom (0 to 1), sureness, word, with tabs in between.
    fn xl_read_text(png: *const u8, length: usize) -> *mut c_char;
    fn free(pointer: *mut std::ffi::c_void);
}

static STOP: Notify = Notify::const_new();

fn take(text: *mut c_char) -> Option<String> {
    if text.is_null() { return None; }
    let copy = unsafe { CStr::from_ptr(text) }.to_string_lossy().into_owned();
    unsafe { free(text.cast()) };
    Some(copy)
}

/// Safe only with a C text that lives through the call.
unsafe fn given(text: *const c_char) -> String { unsafe { CStr::from_ptr(text) }.to_string_lossy().into_owned() }

pub async fn read(png: &[u8]) -> Result<Vec<Line>, Any> {
    let png = png.to_vec();
    let table = tokio::task::spawn_blocking(move || take(unsafe { xl_read_text(png.as_ptr(), png.len()) })).await?.ok_or("The text on the screen could not be read.")?;
    let mut lines: Vec<(&str, Line)> = Vec::new();
    for row in table.lines() {
        let cells = row.splitn(7, '\t').collect::<Vec<_>>();
        if cells.len() != 7 { continue; }
        let number = |i: usize| f64::from_str(cells[i]).unwrap_or(0.0);
        let word = Word { left: number(1), top: number(2), right: number(3), bottom: number(4), sure: number(5), text: cells[6].into() };
        match lines.last_mut() {
            Some((line, words)) if *line == cells[0] => words.push(word),
            _ => lines.push((cells[0], vec![word])),
        }
    }
    Ok(lines.into_iter().map(|(_, words)| words).collect())
}

async fn connect(pairing: &str, app: &str) -> Result<Phone, Any> {
    // Asked every time: the port changes when iOS restarts its service.
    let address = tokio::task::spawn_blocking(|| take(unsafe { xl_address() })).await?.ok_or("The loopback VPN is off.")?;
    Phone::connect_wifi(address.parse()?, pairing, app.to_string()).await
}

/// Runs work to its end on a thread with the stack idevice needs. Returns the error, for the caller to free, or null.
fn finish<F: AsyncFnOnce() -> Result<(), Any> + Send + 'static>(work: F) -> *mut c_char {
    let worker = std::thread::Builder::new().stack_size(16 << 20).spawn(|| {
        let runtime = tokio::runtime::Builder::new_multi_thread().worker_threads(2).enable_all().build().map_err(|e| e.to_string())?;
        runtime.block_on(work()).map_err(|e| e.to_string())
    });
    let result = worker.map_err(|e| e.to_string()).and_then(|w| w.join().unwrap_or_else(|_| Err("The phone control crashed.".into())));
    match result { Ok(()) => null_mut(), Err(e) => CString::new(e.replace('\0', "")).unwrap().into_raw_c() }
}

trait IntoC { fn into_raw_c(self) -> *mut c_char; }
impl IntoC for CString {
    /// Copied with C's malloc, so Swift can free it.
    fn into_raw_c(self) -> *mut c_char {
        unsafe extern "C" { fn strdup(text: *const c_char) -> *mut c_char; }
        unsafe { strdup(self.as_ptr()) }
    }
}

/// Serves the tools (mcp.rs) until xl_stop. note gets the commands of each request; the text is gone after the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xl_serve(port: u16, token: *const c_char, pairing: *const c_char, app: *const c_char, note: extern "C" fn(*const c_char)) -> *mut c_char {
    let (token, pairing, app) = unsafe { (given(token), given(pairing), given(app)) };
    finish(async move || {
        let say = |text: &str| if let Ok(text) = CString::new(text) { note(text.as_ptr()) };
        tokio::select! {
            result = mcp::run(port, &token, async || connect(&pairing, &app).await, say) => result,
            _ = STOP.notified() => Ok(()),
        }
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn xl_stop() { STOP.notify_waiters() }

/// Opens a window of XLauncher as its own card in the app switcher: the one with this session ID, or a new one if it is empty.
/// iOS takes these options only from a trusted caller such as this one, not from an app.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xl_open_window(pairing: *const c_char, app: *const c_char, session: *const c_char) -> *mut c_char {
    let (pairing, app, session) = unsafe { (given(pairing), given(app), given(session)) };
    finish(async move || {
        let mut phone = connect(&pairing, "").await?;
        let option = if session.is_empty() { ("__ForceNewScene", Value::Boolean(true)) } else { ("__TargetSceneSessionPersistentIdentifier", Value::String(session)) };
        AppServiceClient::connect_rsd(&mut phone.adapter, &mut phone.services).await?
            .launch_application(app, &[], false, false, None, Some(Dictionary::from_iter([option])), None).await?;
        Ok(())
    })
}
