//! Installs, updates and renews XLauncher on an iPhone over the cable, on Linux and Windows. It signs the app itself with the
//! user's Apple account, through isideload, so it needs no other program than Apple's USB service (usbmuxd).
//! It never revokes a certificate and never removes an app.

mod apple;
mod phone;

use rootcause::prelude::*;
use std::{io::{IsTerminal, Write}, path::{Path, PathBuf}, time::Duration};

type Done<T> = Result<T, Report>;

const USAGE: &str = "xlauncher: XLauncher on your iPhone, over the cable

  xlauncher install [FILE.ipa]     install the newest XLauncher, or this file
  xlauncher update                 the newest version of XLauncher and of this program; your apps and their data stay
  xlauncher renew                  7 more days for the version you have
  xlauncher certificate FILE.p12   your signing certificate as a file (XLauncher gets it by itself)
  xlauncher login | logout         sign in with another Apple account, or forget this one

Your password goes only to Apple and is not saved. Files: ";
const RELEASE: &str = "https://github.com/Xmilon/XLauncher/releases/latest/download";
const NEXT: &str = "On the iPhone, only the first time:
  1. Settings > General > VPN & Device Management: tap your account and trust it.
  2. Settings > Privacy & Security > Developer Mode: turn it on and restart.
  3. Open XLauncher. Your certificate and sign-in are already in it: it can add apps and renew itself.";

/// Where the sign-in, the signing key and the last .ipa are. Only for this user: the key signs as you.
fn home() -> Done<PathBuf> {
    let var = |name: &str| std::env::var_os(name).filter(|v| !v.is_empty()).map(PathBuf::from);
    let base = if cfg!(windows) { var("LOCALAPPDATA") } else { var("XDG_DATA_HOME").or(var("HOME").map(|h| h.join(".local/share"))) };
    let folder = base.ok_or_else(|| report!("There is no home folder."))?.join("xlauncher");
    std::fs::create_dir_all(&folder)?;
    #[cfg(unix)]
    std::fs::set_permissions(&folder, std::os::unix::fs::PermissionsExt::from_mode(0o700))?;
    Ok(folder)
}

/// What went wrong and why, a line each, without the places in the code that the library adds.
fn plain(error: &Report) -> String { error.iter_reports().map(|part| part.format_current_context().to_string()).collect::<Vec<_>>().join("\n  ") }

/// Asks in the terminal. Without one, such as in a renewal by a timer, there is nobody to answer.
fn ask(question: &str) -> Done<String> {
    if !std::io::stdin().is_terminal() { bail!("{question} There is no terminal to ask in: run xlauncher login yourself."); }
    print!("{question} ");
    std::io::stdout().flush()?;
    let mut answer = String::new();
    std::io::stdin().read_line(&mut answer)?;
    Ok(answer.trim().to_string())
}

async fn download(name: &str, to: &Path) -> Done<()> {
    let client = reqwest::Client::builder().connect_timeout(Duration::from_secs(20)).read_timeout(Duration::from_secs(60)).build()?;
    let mut answer = client.get(format!("{RELEASE}/{name}")).send().await?.error_for_status()?;
    let (all, mut have) = (answer.content_length().unwrap_or(0), 0);
    let mut file = std::fs::File::create(to)?;
    while let Some(part) = answer.chunk().await? {
        file.write_all(&part)?;
        have += part.len() as u64;
        progress("Downloading", have * 100 / all.max(1));
    }
    Ok(file.sync_all()?)
}

fn progress(what: &str, percent: u64) {
    if std::io::stdout().is_terminal() {
        print!("\r{what}: {}%{}", percent.min(100), if percent >= 100 { "\n" } else { "" });
        let _ = std::io::stdout().flush();
    }
}

/// This program in its newest version. A running .exe cannot be overwritten, but it can be moved aside.
async fn update_self() -> Done<()> {
    let me = std::env::current_exe()?;
    if me.components().any(|part| part.as_os_str() == "target") { return Ok(()); } // a developer's own build
    let (new, old) = (me.with_extension("new"), me.with_extension("old"));
    let _ = std::fs::remove_file(&old);
    download(&format!("xlauncher-{}-{}{}", std::env::consts::OS, std::env::consts::ARCH, std::env::consts::EXE_SUFFIX), &new).await?;
    if std::fs::read(&new)? == std::fs::read(&me)? { return Ok(std::fs::remove_file(&new)?); }
    #[cfg(unix)]
    std::fs::set_permissions(&new, std::os::unix::fs::PermissionsExt::from_mode(0o755))?;
    std::fs::rename(&me, &old)?;
    if let Err(e) = std::fs::rename(&new, &me) { std::fs::rename(&old, &me)?; return Err(e.into()); }
    let _ = std::fs::remove_file(&old); // on Windows the next update does it
    Ok(())
}

/// Signs the .ipa for this iPhone and puts it on it, then hands XLauncher what it needs to go on by itself.
async fn install(home: &Path, ipa: &Path) -> Done<()> {
    let iphone = phone::Phone::find().await?;
    println!("iPhone: {} (iOS {})", iphone.info.name, iphone.info.version);
    let mut account = apple::Account::open(home, iphone.installed.iter().map(|app| app.team.as_str())).await?;
    let bundle_id = phone::bundle_id(&iphone.installed, &account.team.team_id)?;
    println!("Signing");
    let certificate = account.certificate(home).await?;
    let app = account.sign(ipa, &bundle_id, &certificate, &iphone.info).await?;
    let is_new = iphone.installed.is_empty();
    iphone.install(&bundle_id, &app.folder, !is_new).await?;
    // XLauncher works without these, so a problem here is no failed install.
    let hand_over = async { iphone.hand_over(&bundle_id, &account.for_phone(home).await?, &certificate.as_p12(phone::P12_PASSWORD).await?).await };
    if let Err(e) = hand_over.await {
        println!("XLauncher is installed, but could not get your certificate and sign-in: {}", plain(&e));
    }
    println!("Done. XLauncher works until {}.", app.until);
    if is_new { println!("\n{NEXT}"); }
    Ok(())
}

async fn run(home: &Path, arguments: &[&str]) -> Done<()> {
    let (saved, part) = (home.join("XLauncher.ipa"), home.join("tmp/XLauncher.ipa"));
    match arguments {
        ["install"] | ["update"] => {
            download("XLauncher.ipa", &part).await?;
            install(home, &part).await?;
            std::fs::rename(&part, &saved)?; // only now: renew needs one that works
            if arguments == ["update"] && let Err(e) = update_self().await { println!("This program could not update itself: {}", plain(&e)); }
        }
        ["install", file] => {
            std::fs::copy(file, &part).context(format!("Could not read {file}"))?;
            install(home, &part).await?;
            std::fs::rename(&part, &saved)?;
        }
        ["renew"] => {
            if !saved.exists() { bail!("Nothing to renew yet: run xlauncher install first."); }
            install(home, &saved).await?;
        }
        ["certificate", file] => {
            let mut account = apple::Account::open(home, std::iter::empty()).await?;
            let p12 = account.certificate(home).await?.as_p12(&rpassword::prompt_password("A password for the file (may be empty): ")?).await?;
            apple::write_private(Path::new(file), &p12)?;
            println!("{file} has your private key: delete it once it is imported.");
        }
        ["login"] => { apple::Account::sign_in(home).await?; println!("Signed in."); }
        ["logout"] => { apple::forget(home)?; println!("Signed out. Your signing key stays, as your apps are signed with it."); }
        _ => bail!("{USAGE}{}", home.display()),
    }
    Ok(())
}

fn main() -> std::process::ExitCode {
    let arguments: Vec<String> = std::env::args().skip(1).collect();
    let result = home().and_then(|home| {
        // isideload unpacks into the shared temporary folder under a name anyone could guess, so it gets its own.
        let temporary = home.join("tmp");
        let _ = std::fs::remove_dir_all(&temporary);
        std::fs::create_dir_all(&temporary)?;
        // SAFETY: nothing else runs yet.
        for name in ["TMPDIR", "TMP", "TEMP"] { unsafe { std::env::set_var(name, &temporary); } }
        #[allow(deprecated)] // isideload brings this one, not the newer
        let _ = rustls::crypto::ring::default_provider().install_default();
        isideload::init()?;
        let result = tokio::runtime::Builder::new_multi_thread().enable_all().build()?.block_on(run(&home, &arguments.iter().map(String::as_str).collect::<Vec<_>>()));
        let _ = std::fs::remove_dir_all(&temporary);
        result
    });
    match result {
        Ok(()) => std::process::ExitCode::SUCCESS,
        Err(e) => { eprintln!("{}", plain(&e)); std::process::ExitCode::FAILURE }
    }
}
