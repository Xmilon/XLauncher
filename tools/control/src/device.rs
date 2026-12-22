//! Files and facts for the VS Code extension (tools/vscode). These need no developer image and no video stream.
//!
//!   device info              JSON: name, model, iOS, battery, whether XLauncher's Debug mode and Developer are on
//!   device apps              JSON: the apps in XLauncher, and whether each one runs (needs Developer on)
//!   device install FILE.ipa  XLauncher installs and opens it: copies it over and starts XLauncher again
//!   device logs BUNDLE_ID    what the app writes to stdout and stderr, live (needs Developer on)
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
        "logs" => logs(provider, argument(1)?).await?,
        "crashes" => crashes(provider, argument(1)?).await?,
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
        list.push(json!({"folder": folder, "name": text("CFBundleDisplayName").or(text("CFBundleName")), "bundle": text("CFBundleIdentifier"),
                         "data": data, "running": usage.is_some(), "usage": usage}));
    }
    Ok(list)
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
    // Starting XLauncher again makes it look at once, even when it was in front with an app open.
    let mut phone = Phone::connect(provider, String::new()).await?;
    let launched = AppServiceClient::connect_rsd(&mut phone.adapter, &mut phone.services).await?.launch_application(xlauncher(provider).await?, &[], true, false, None, None, None).await;
    match launched {
        // LiveContainer starts itself again at once, so iOS loses the process it launched. XLauncher still opens.
        Err(e) if e.to_string().contains("10004") => Ok(()),
        other => other.map(|_| ()).map_err(Into::into),
    }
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
