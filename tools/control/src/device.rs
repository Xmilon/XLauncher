//! Files and facts for the VS Code extension (tools/vscode). These need no developer image and no video stream.
//!
//!   device info              JSON: name, model, iOS, battery, whether XLauncher's Debug mode and Developer are on
//!   device apps              JSON: the apps in XLauncher, and whether each one runs (needs Developer on)
//!   device state             JSON: info, and whether the iPhone is ready, locked, not trusted or without XLauncher
//!   device tweak …           installs, removes or switches a tweak in an app: see tweak()
//!   device install FILE.ipa  XLauncher installs and opens it: copies it over and starts XLauncher again
//!   device logs BUNDLE_ID    what the app writes to stdout and stderr, live (needs Developer on)
//!   device agent …           asks something in XLauncher's Agent and waits for the answer: see agent()
//!   device crashes FOLDER    copies XLauncher's crash reports that are not there yet, and prints their paths

use crate::{Any, Phone};
use idevice::{
    IdeviceService, IdeviceError, RsdService,
    afc::{AfcClient, opcode::AfcFopenMode},
    core_device::AppServiceClient,
    crashreportcopymobile::{CrashReportCopyMobileClient, flush_reports},
    house_arrest::HouseArrestClient,
    installation_proxy::InstallationProxyClient,
    lockdown::LockdownClient,
    provider::IdeviceProvider,
};
use serde_json::{Value, json};
use std::{io::Write, time::Duration};
use tokio::{io::{AsyncReadExt, AsyncSeekExt}, time::sleep};

/// XLauncher's bundle ID: XL_APP, or the installed app whose ID ends like build.sh's.
pub async fn xlauncher(provider: &dyn IdeviceProvider) -> Result<String, Any> {
    if let Ok(app) = std::env::var("XL_APP") { return Ok(app); }
    let apps = InstallationProxyClient::connect(provider).await?.get_apps(Some("User"), None).await?;
    Ok(apps.into_keys().find(|id| id.ends_with(".com.example.XLauncher")).ok_or("XLauncher is not installed on this iPhone.")?)
}

pub async fn run(provider: &dyn IdeviceProvider, arguments: &[String]) -> Result<(), Any> {
    let argument = |i: usize| arguments.get(i).map(String::as_str).ok_or("Missing argument. Commands: info, apps, install FILE.ipa, logs BUNDLE_ID, crashes FOLDER");
    match argument(0)? {
        "info" => println!("{}", info(provider).await?),
        "apps" => println!("{}", Value::Array(apps(&mut files(provider).await?).await?)),
        "install" => install(provider, argument(1)?).await?,
        "state" => println!("{}", state(provider).await),
        "tweak" => tweak(provider, argument(1)?, argument(2)?, argument(3)?).await?,
        "logs" => logs(provider, argument(1)?).await?,
        "crashes" => crashes(provider, argument(1)?).await?,
        "agent" => agent(provider, argument(1)?, arguments.get(2).map_or("", String::as_str)).await?,
        other => return Err(format!("Unknown device command: {other}").into()),
    }
    Ok(())
}

async fn files(provider: &dyn IdeviceProvider) -> Result<AfcClient, Any> {
    Ok(HouseArrestClient::connect(provider).await?.vend_container(xlauncher(provider).await?).await?)
}

async fn exists(afc: &mut AfcClient, path: &str) -> bool { afc.get_file_info(path).await.is_ok() }

async fn read(afc: &mut AfcClient, path: &str) -> Result<Vec<u8>, IdeviceError> {
    let mut file = afc.open(path, AfcFopenMode::RdOnly).await?;
    let data = file.read_entire().await;
    file.close().await?;
    data
}

async fn write(afc: &mut AfcClient, path: &str, data: &[u8]) -> Result<(), IdeviceError> {
    let mut file = afc.open(path, AfcFopenMode::WrOnly).await?;
    file.write_entire(data).await?;
    file.close().await
}

async fn info(provider: &dyn IdeviceProvider) -> Result<Value, Any> {
    let mut lockdown = LockdownClient::connect(provider).await?;
    lockdown.start_session(&provider.get_pairing_file().await?).await?;
    let mut value = async |key: &str, domain: Option<&str>| lockdown.get_value(Some(key), domain).await.ok();
    let text = |v: Option<plist::Value>| v.and_then(|v| v.into_string());
    let name = text(value("DeviceName", None).await);
    let model = text(value("ProductType", None).await);
    let ios = text(value("ProductVersion", None).await);
    let battery = value("BatteryCurrentCapacity", Some("com.apple.mobile.battery")).await.and_then(|v| v.as_unsigned_integer());
    let charging = value("BatteryIsCharging", Some("com.apple.mobile.battery")).await.and_then(|v| v.as_boolean());
    let (installed, debug, developer) = match files(provider).await {
        Ok(mut afc) => (true, exists(&mut afc, "/Library/XLauncher/debug").await, exists(&mut afc, "/Library/XLauncher/developer").await),
        Err(_) => (false, false, false),
    };
    Ok(json!({"name": name, "model": model, "ios": ios, "battery": battery, "charging": charging,
              "xlauncher": installed, "debug": debug, "developer": developer}))
}

/// Each app as LiveContainer keeps it: Documents/Applications/X.app, its data in the folder LCAppInfo.plist names.
async fn apps(afc: &mut AfcClient) -> Result<Vec<Value>, Any> {
    let mut list = Vec::new();
    for folder in afc.list_dir("/Documents/Applications").await? {
        if !folder.ends_with(".app") { continue; }
        let Ok(info) = read(afc, &format!("/Documents/Applications/{folder}/Info.plist")).await else { continue };
        let Ok(info) = plist::from_bytes::<plist::Dictionary>(&info) else { continue };
        let text = |key: &str| info.get(key).and_then(|v| v.as_string()).map(str::to_string);
        let settings = read(afc, &format!("/Documents/Applications/{folder}/LCAppInfo.plist")).await.ok()
            .and_then(|data| plist::from_bytes::<plist::Dictionary>(&data).ok()).unwrap_or_default();
        let data = settings.get("LCContainers").and_then(|v| v.as_array()).and_then(|a| a.first())
            .and_then(|c| c.as_dictionary()?.get("folderName")?.as_string()).filter(|name| !name.contains('/')).map(str::to_string);
        // Guest/Memory.m writes "MB percent" every 2 seconds while the app runs and Developer is on.
        let mut usage = None;
        if let Some(data) = &data {
            let file = format!("/Documents/Data/Application/{data}/Library/XLauncher-memory.txt");
            if let Ok(stat) = afc.get_file_info(&file).await
                && (chrono_now() - stat.modified.and_utc().timestamp()).abs() < 6
                && let Ok(text) = read(afc, &file).await
            {
                let text = String::from_utf8_lossy(&text).to_string();
                let mut parts = text.split_whitespace().map(|p| p.parse::<f64>().ok());
                usage = Some(json!({"memory": parts.next().flatten(), "cpu": parts.next().flatten()}));
            }
        }
        let tweaks = tweaks(afc, &folder).await;
        list.push(json!({"tweaks": tweaks, "version": text("CFBundleShortVersionString"), "folder": folder, "name": text("CFBundleDisplayName").or(text("CFBundleName")), "bundle": text("CFBundleIdentifier"),
                         "data": data, "running": usage.is_some(), "usage": usage}));
    }
    Ok(list)
}

/// Each tweak has a folder with a tweak.json, named PACKAGE or PACKAGE.disabled (Sources/Tweaks.swift).
async fn tweaks(afc: &mut AfcClient, app: &str) -> Vec<Value> {
    let folder = format!("/Documents/Tweaks/{app}");
    let mut list = Vec::new();
    for name in afc.list_dir(&folder).await.unwrap_or_default() {
        if name.starts_with('.') { continue; }
        let Ok(data) = read(afc, &format!("{folder}/{name}/tweak.json")).await else { continue };
        let Ok(mut tweak) = serde_json::from_slice::<Value>(&data) else { continue };
        tweak["on"] = json!(!name.ends_with(".disabled"));
        list.push(tweak);
    }
    list
}

/// For tools/agent. XLauncher (Sources/Agent.swift) signs its answers, so nothing here has to be trusted.
///   agent keys          the public keys of this iPhone's Agent, or nothing while it is off
///   agent icon FILE     the picture that notifications show
///   agent ask FOLDER    copies the request in FOLDER (its name is the ID), wakes XLauncher and prints the answer once there is one
///   agent cancel ID     takes a request back
async fn agent(provider: &dyn IdeviceProvider, action: &str, given: &str) -> Result<(), Any> {
    const HOME: &str = "/Library/XLauncher/agent";
    let mut afc = files(provider).await?;
    match action {
        "keys" => if let Ok(keys) = read(&mut afc, &format!("{HOME}/device.json")).await { println!("{}", String::from_utf8_lossy(&keys)); },
        "icon" => write(&mut afc, &format!("{HOME}/icon.png"), &std::fs::read(given)?).await?,
        "ask" => {
            let id = std::path::Path::new(given).file_name().and_then(|n| n.to_str()).ok_or("The folder has no name.")?;
            let place = format!("{HOME}/{id}");
            // After a lost connection the request is there already, maybe with its answer.
            if !exists(&mut afc, &place).await {
                // XLauncher watches HOME, so the folder must be complete when it shows up there.
                let draft = format!("{HOME}-{id}");
                let _ = afc.remove_all(&draft).await;
                afc.mk_dir(&draft).await?;
                for file in std::fs::read_dir(given)? {
                    let file = file?;
                    write(&mut afc, &format!("{draft}/{}", file.file_name().to_string_lossy()), &std::fs::read(file.path())?).await?;
                }
                afc.rename(&draft, &place).await?;
                wake(provider).await?;
            }
            println!("delivered");
            loop {
                if let Ok(answer) = read(&mut afc, &format!("{place}/answer.json")).await {
                    println!("{}", String::from_utf8_lossy(&answer));
                    let _ = afc.remove_all(&place).await;
                    return Ok(());
                }
                if !exists(&mut afc, &place).await { return Err("The request is gone from the iPhone.".into()); }
                sleep(Duration::from_secs(1)).await;
            }
        }
        "cancel" => {
            if afc.remove_all(&format!("{HOME}/{given}")).await.is_ok() { wake(provider).await?; }
        }
        other => return Err(format!("Unknown agent command: {other}").into()),
    }
    Ok(())
}

/// Starts or resumes XLauncher without showing it: no card opens, and the app on the screen stays.
async fn wake(provider: &dyn IdeviceProvider) -> Result<(), Any> {
    let mut phone = Phone::connect(provider, String::new()).await?;
    let options = plist::Dictionary::from_iter([("__ActivateSuspended", plist::Value::Boolean(true))]);
    AppServiceClient::connect_rsd(&mut phone.adapter, &mut phone.services).await?
        .launch_application(xlauncher(provider).await?, &[], false, false, None, Some(options), None).await?;
    Ok(())
}

/// What stands between the PC and XLauncher, for iosxinject (tools/inject). lib.rs answers no_cable itself.
async fn state(provider: &dyn IdeviceProvider) -> Value {
    let Ok(mut answer) = info(provider).await else { return json!({"state": "untrusted"}) };
    let locked = async {
        let mut lockdown = LockdownClient::connect(provider).await.ok()?;
        lockdown.start_session(&provider.get_pairing_file().await.ok()?).await.ok()?;
        lockdown.get_value(Some("PasswordProtected"), None).await.ok()?.as_boolean()
    }.await.unwrap_or(false);
    answer["state"] = json!(if answer["xlauncher"] != true { "no_xlauncher" } else if answer["debug"] != true { "debug_off" } else if locked { "locked" } else { "ready" });
    answer
}

/// What a crash report says, short enough for a log: why it ended, and where.
fn crash_summary(report: &[u8]) -> Vec<String> {
    let text = String::from_utf8_lossy(report);
    let Some(body) = text.split_once('\n').and_then(|(_, body)| serde_json::from_str::<Value>(body).ok()) else { return text.lines().take(30).map(Into::into).collect() };
    let mut lines = vec![];
    for key in ["captureTime", "exception", "termination", "asi", "lastExceptionBacktrace"] {
        if !body[key].is_null() { lines.push(format!("{key}: {}", body[key].to_string().chars().take(600).collect::<String>())); }
    }
    let frames = body["threads"].as_array().and_then(|t| t.iter().find(|t| t["triggered"] == true)).and_then(|t| t["frames"].as_array());
    for frame in frames.into_iter().flatten().take(15) {
        let image = &body["usedImages"][frame["imageIndex"].as_u64().unwrap_or(0) as usize]["name"];
        lines.push(format!("  {} {} + {}", image.as_str().unwrap_or("?"), frame["symbol"].as_str().unwrap_or("?"), frame["symbolLocation"].as_u64().or(frame["imageOffset"].as_u64()).unwrap_or(0)));
    }
    lines
}

async fn crash_names(provider: &dyn IdeviceProvider) -> Result<Vec<String>, Any> {
    flush_reports(provider).await?;
    let names = CrashReportCopyMobileClient::connect(provider).await?.ls(None).await?;
    Ok(names.into_iter().filter(|n| n.starts_with("LiveContainer") || n.starts_with("LiveProcess")).collect())
}

/// Whether the app still runs with its tweaks, from what Guest/Tweaks.m leaves. The error is for the user, the lines are for the log.
async fn check_loaded(provider: &dyn IdeviceProvider, afc: &mut AfcClient, app: &str, since: &str, log: &mut Vec<String>) -> Result<Option<String>, String> {
    let path = report_path(afc, app).await;
    let (mut loaded, mut running) = (false, false);
    for _ in 0..75 {
        if let Ok(data) = read(afc, &path).await && let Ok(report) = serde_json::from_slice::<Value>(&data) && report["app"] == app {
            if !loaded { log.push(format!("In the app: {}", report["tweaks"])); }
            loaded = true;
            let failed = report["tweaks"].as_array().into_iter().flatten().find_map(|t| t["error"].as_str().map(|e| {
                // dyld lists every place it looked; the log has all of it.
                let reason = if e.contains("code signature invalid") { "iOS does not accept its signature" } else if e.contains("Library not loaded") { "a library it needs is missing" }
                    else if e.contains("Symbol not found") { "it was made for another version of iOS or the app" } else { "iOS could not load it" };
                format!("The tweak did not load: {reason}.")
            }));
            if let Some(failed) = failed { return Err(failed); }
            if report["running"] == true { running = true; break; }
        }
        sleep(Duration::from_millis(400)).await;
    }
    if running { return Ok(None); }
    let new: Vec<String> = crash_names(provider).await.unwrap_or_default().into_iter().filter(|n| n.split_once('-').is_some_and(|(_, time)| time > since)).collect();
    // The app starts its output file anew only after its tweaks loaded; before that it is the last run's.
    if loaded { log.extend(output_tail(afc, app).await); }
    let Some(name) = new.last() else { return Ok(Some("Could not check whether the tweak loaded: the app did not report back.".into())) };
    if let Ok(mut reports) = CrashReportCopyMobileClient::connect(provider).await && let Ok(report) = reports.pull(name.as_str()).await {
        log.push(format!("Crash report {name}"));
        log.extend(crash_summary(&report));
    }
    Err(if loaded { "The app crashed soon after it started with the tweak." } else { "The app crashed while it loaded the tweak." }.into())
}

/// The last lines the app printed. They exist only with Developer tools on.
async fn output_tail(afc: &mut AfcClient, app: &str) -> Vec<String> {
    let list = apps(afc).await.unwrap_or_default();
    let Some(data) = list.iter().find(|a| a["folder"] == app).and_then(|a| a["data"].as_str()) else { return vec![] };
    let Ok(text) = read(afc, &format!("/Documents/Data/Application/{data}/Library/XLauncher-output.log")).await else { return vec![] };
    let text = String::from_utf8_lossy(&text);
    let lines: Vec<&str> = text.lines().collect();
    lines[lines.len().saturating_sub(40)..].iter().map(|l| format!("app: {l}")).collect()
}

/// Where Guest/Tweaks.m leaves its report.
async fn report_path(afc: &mut AfcClient, app: &str) -> String {
    let list = apps(afc).await.unwrap_or_default();
    let data = list.iter().find(|a| a["folder"] == app).and_then(|a| a["data"].as_str()).unwrap_or("none");
    format!("/Documents/Data/Application/{data}/Library/XLauncher-tweaks.json")
}

/// tweak install FILE.deb APP | tweak remove|on|off APP PACKAGE. XLauncher does the work, as only it can sign:
/// it finds the request when it starts, and leaves an answer. Prints a line of JSON for each step.
async fn tweak(provider: &dyn IdeviceProvider, action: &str, first: &str, second: &str) -> Result<(), Any> {
    let mut log = vec![];
    let done = add_and_check(provider, action, first, second, &mut log).await;
    println!("{}", match done {
        Ok(warnings) => json!({"ok": true, "warnings": warnings, "log": log}),
        Err(error) => json!({"ok": false, "error": error.to_string(), "log": log}),
    });
    Ok(())
}

async fn add_and_check(provider: &dyn IdeviceProvider, action: &str, first: &str, second: &str, log: &mut Vec<String>) -> Result<Vec<Value>, Any> {
    let adds = action == "install" || action == "on";
    let app = if action == "install" { second } else { first };
    // iOS can hand out older reports late, so go by the time in the name: LiveProcess-2026-12-23-190901.ips
    let since = std::process::Command::new("date").arg("+%Y-%m-%d-%H%M%S").output().map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())?;
    let mut afc = files(provider).await?;
    let report = report_path(&mut afc, app).await;
    let _ = afc.remove(&report).await;
    let before = tweaks(&mut afc, app).await;
    let mut warnings = tweak_steps(provider, action, first, second, log).await?.as_array().cloned().unwrap_or_default();
    if !adds { return Ok(warnings); }
    println!("{}", json!({"step": "Checking that it loaded"}));
    let mut afc = files(provider).await?;
    let failed = match check_loaded(provider, &mut afc, app, &since, log).await {
        Ok(warning) => { warnings.extend(warning.map(Value::from)); return Ok(warnings); }
        Err(failed) => failed,
    };
    // So that the app opens again: what is on now and was not before, or was another version, goes off.
    let mut off = false;
    for tweak in tweaks(&mut afc, app).await {
        if tweak["on"] != true || (action == "on" && tweak["id"] != second) || (action == "install" && before.contains(&tweak)) { continue; }
        println!("{}", json!({"step": "Turning it off again"}));
        off = tweak_steps(provider, "off", app, tweak["id"].as_str().unwrap_or(""), log).await.is_ok();
    }
    Err(format!("{failed} {}", if off { "It is turned off again, so the app works as before." } else { "Turn it off or remove it if the app does not open." }).into())
}

async fn tweak_steps(provider: &dyn IdeviceProvider, action: &str, first: &str, second: &str, log: &mut Vec<String>) -> Result<Value, Any> {
    let step = |text: &str| println!("{}", json!({"step": text}));
    if !["install", "remove", "on", "off"].contains(&action) { return Err(format!("Unknown tweak command: {action}").into()); }
    let id = format!("{}-{}", std::process::id(), chrono_now());
    let mut request = json!({"id": id, "action": action});
    let mut afc = files(provider).await?;
    if !exists(&mut afc, "/Library/XLauncher/debug").await { return Err("Debug mode is off. Turn it on in XLauncher: Settings > Developer tools.".into()); }
    let _ = afc.mk_dir("/Documents/Debug").await;
    let mut dropped = None;
    if action == "install" {
        step("Copying to the iPhone");
        let deb = std::fs::read(first)?;
        let name = format!("{id}.deb");
        let path = format!("/Documents/Debug/{name}");
        write(&mut afc, &path, &deb).await?;
        (request["file"], request["app"]) = (json!(name), json!(second));
        dropped = Some(path);
    } else { (request["app"], request["tweak"]) = (json!(first), json!(second)); }
    let (wish, answer) = ("/Documents/Debug/tweak-request.json", "/Documents/Debug/tweak-answer.json");
    let _ = afc.remove(answer).await;
    write(&mut afc, wish, request.to_string().as_bytes()).await?;
    let result = async {
        step("Starting XLauncher");
        restart(provider).await?;
        step(if action == "install" { "Signing and installing" } else { "Changing the app" });
        for _ in 0..150 {
            sleep(Duration::from_millis(400)).await;
            let Ok(data) = read(&mut afc, answer).await else { continue };
            let Ok(data) = serde_json::from_slice::<Value>(&data) else { continue };
            if data["id"] != id.as_str() { continue; }
            log.extend(data["log"].as_array().into_iter().flatten().filter_map(|l| l.as_str()).flat_map(|l| l.lines()).map(String::from));
            return match data["error"].as_str() { Some(error) => Err(error.to_string().into()), None => Ok(data["warnings"].clone()) };
        }
        Err("XLauncher did not answer. Is the iPhone unlocked, and XLauncher new enough for tweaks?".into())
    }.await;
    // Nothing may happen later that the user was told had failed.
    let _ = afc.remove(wish).await;
    if let Some(path) = dropped { let _ = afc.remove(path).await; }
    let _ = afc.remove(answer).await;
    result
}

/// Starts XLauncher again, so that it looks at once, even when it was in front with an app open.
async fn restart(provider: &dyn IdeviceProvider) -> Result<(), Any> {
    let mut phone = Phone::connect(provider, String::new()).await?;
    let launched = AppServiceClient::connect_rsd(&mut phone.adapter, &mut phone.services).await?.launch_application(xlauncher(provider).await?, &[], true, false, None, None, None).await;
    match launched {
        // LiveContainer starts itself again at once, so iOS loses the process it launched. XLauncher still opens.
        Err(e) if e.to_string().contains("10004") => Ok(()),
        other => other.map(|_| ()).map_err(Into::into),
    }
}

fn chrono_now() -> i64 { std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_secs() as i64) }

async fn install(provider: &dyn IdeviceProvider, path: &str) -> Result<(), Any> {
    let ipa = std::fs::read(path)?;
    let name = std::path::Path::new(path).file_name().and_then(|n| n.to_str()).ok_or("Not a file name")?;
    let mut afc = files(provider).await?;
    if !exists(&mut afc, "/Library/XLauncher/debug").await { return Err("Debug mode is off. Turn it on in XLauncher: Settings > Developer tools.".into()); }
    let _ = afc.mk_dir("/Documents/Debug").await;
    // Under another name first: XLauncher must never see half a file.
    let part = format!("/Documents/Debug/{name}.part");
    write(&mut afc, &part, &ipa).await?;
    afc.rename(&part, format!("/Documents/Debug/{name}")).await?;
    write(&mut afc, "/Documents/Debug/open", name.as_bytes()).await?; // Launcher.activate opens it after installing
    restart(provider).await
}

/// Follows Library/XLauncher-output.log in the app's data folder. Guest/Developer.m empties it each time the app opens.
async fn logs(provider: &dyn IdeviceProvider, bundle: &str) -> Result<(), Any> {
    let mut afc = files(provider).await?;
    let mut position = 0u64;
    let mut file = None;
    loop {
        if file.is_none() {
            let list = apps(&mut afc).await?;
            file = list.iter().find(|a| a["bundle"] == bundle).and_then(|a| a["data"].as_str())
                .map(|data| format!("/Documents/Data/Application/{data}/Library/XLauncher-output.log"));
        }
        let size = match &file { Some(f) => afc.get_file_info(f).await.map(|s| s.size as u64).ok(), None => None };
        if let (Some(f), Some(size)) = (&file, size) {
            if size < position { position = 0; println!("--- the app started again ---"); }
            if size > position {
                let mut handle = afc.open(f, AfcFopenMode::RdOnly).await?;
                handle.seek(std::io::SeekFrom::Start(position)).await?;
                let mut new = Vec::new();
                (&mut handle).take(size - position).read_to_end(&mut new).await?;
                handle.close().await?;
                position += new.len() as u64;
                std::io::stdout().write_all(&new)?;
                std::io::stdout().flush()?;
            }
        } else { file = None; }
        sleep(Duration::from_millis(400)).await;
    }
}

async fn crashes(provider: &dyn IdeviceProvider, folder: &str) -> Result<(), Any> {
    flush_reports(provider).await?;
    let mut reports = CrashReportCopyMobileClient::connect(provider).await?;
    std::fs::create_dir_all(folder)?;
    // LiveContainer-* is XLauncher itself, LiveProcess-* the helper process the apps run in. They stay on the iPhone.
    for name in reports.ls(None).await? {
        let path = std::path::Path::new(folder).join(&name);
        if !(name.starts_with("LiveContainer") || name.starts_with("LiveProcess")) || path.exists() { continue; }
        std::fs::write(&path, reports.pull(name.as_str()).await?)?;
        println!("{}", path.display());
    }
    Ok(())
}
