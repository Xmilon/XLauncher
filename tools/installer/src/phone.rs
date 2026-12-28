//! The iPhone on the cable: what is installed, installing, and XLauncher's own folder.

use crate::Done;
use idevice::{
    IdeviceService,
    afc::{AfcClient, opcode::AfcFopenMode},
    house_arrest::HouseArrestClient,
    installation_proxy::InstallationProxyClient,
    provider::UsbmuxdProvider,
    remote_pairing::{RemotePairingLockdownService, RpPairingFile},
    usbmuxd::{Connection, UsbmuxdAddr, UsbmuxdConnection},
};
use isideload::util::device::IdeviceInfo;
use rootcause::prelude::*;
use std::{path::Path, time::Duration};

pub const BUNDLE: &str = "com.example.XLauncher";
/// The file is in XLauncher's private folder for a moment only, and XLauncher expects this one (Sources/Launcher.swift).
pub const P12_PASSWORD: &str = "XLauncher";
const FOLDER: &str = "/Library/XLauncher";

pub struct Installed { pub bundle_id: String, pub team: String }

pub struct Phone { provider: UsbmuxdProvider, pub info: IdeviceInfo, pub installed: Vec<Installed> }

/// xtool writes the team before the bundle ID, Impactor and others after it.
fn is_xlauncher(bundle_id: &str) -> bool {
    bundle_id == BUNDLE || bundle_id.ends_with(&format!(".{BUNDLE}")) || bundle_id.strip_prefix(&format!("{BUNDLE}.")).is_some_and(|team| !team.contains('.'))
}

/// The ID to install under. Another one than before would make a second, empty XLauncher.
pub fn bundle_id(installed: &[Installed], team: &str) -> Done<String> {
    match installed.iter().find(|app| app.team == team) {
        Some(app) => Ok(app.bundle_id.clone()),
        None if installed.is_empty() => Ok(format!("XTL-{team}.{BUNDLE}")), // as xtool names it, so both can renew it
        None => bail!("The XLauncher on this iPhone was installed with another Apple account. Sign in with that one: xlauncher login.\nDo not delete XLauncher: that deletes the apps in it and their data."),
    }
}

impl Phone {
    pub async fn find() -> Done<Self> {
        let service = if cfg!(windows) { "Apple's USB service is not running. Install Apple Devices from the Microsoft Store, or run the installer again." }
            else { "The USB service usbmuxd is not running. Install it, then plug the iPhone in again." };
        let mut usb = UsbmuxdConnection::default().await.map_err(|_| report!("{service}"))?;
        let wanted = std::env::var("XL_UDID").ok();
        let mut found: Vec<_> = usb.get_devices().await?.into_iter()
            .filter(|d| matches!(d.connection_type, Connection::Usb) && wanted.as_ref().is_none_or(|udid| *udid == d.udid)).collect();
        if found.len() != 1 { bail!("Found {} iPhones on USB. Connect one, unlock it and tap Trust.", found.len()); }
        let provider = found.remove(0).to_provider(UsbmuxdAddr::from_env_var()?, "xlauncher");
        let mut tries = 0;
        let info = loop {
            match IdeviceInfo::from_device(&provider).await {
                Ok(info) => break info,
                Err(_) if tries < 60 => {
                    if tries == 0 { println!("Unlock the iPhone and tap Trust."); }
                    tries += 1;
                    tokio::time::sleep(Duration::from_secs(2)).await;
                }
                Err(e) => return Err(e.context("The iPhone does not trust this computer yet. Unlock it, plug it in again and tap Trust.").into()),
            }
        };
        let apps = InstallationProxyClient::connect(&provider).await?.get_apps(Some("User"), None).await?;
        let installed = apps.into_iter().filter(|(id, _)| is_xlauncher(id)).map(|(bundle_id, app)| {
            let team = app.as_dictionary().and_then(|d| d.get("Entitlements")?.as_dictionary()?.get("com.apple.developer.team-identifier")?.as_string()).unwrap_or_default();
            Installed { team: team.to_string(), bundle_id }
        }).collect();
        Ok(Self { provider, info, installed })
    }

    async fn files(&self, bundle_id: &str) -> Done<AfcClient> {
        Ok(HouseArrestClient::connect(&self.provider).await?.vend_container(bundle_id).await?)
    }

    pub async fn install(&self, bundle_id: &str, app: &Path, replaces: bool) -> Done<()> {
        let marker = format!("{FOLDER}/installing");
        if replaces {
            // iOS does not replace XLauncher while one of its apps runs, such as music. This closes them (Guest/Install.m), after 3 s.
            if let Ok(mut files) = self.files(bundle_id).await && write(&mut files, &marker, b"").await.is_ok() { tokio::time::sleep(Duration::from_secs(4)).await; }
        }
        let install = isideload::sideload::install::install_app(&self.provider, app, |percent| crate::progress("Installing", percent));
        let result = tokio::time::timeout(Duration::from_secs(600), install).await;
        if replaces && let Ok(mut files) = self.files(bundle_id).await { let _ = files.remove(marker).await; }
        match result {
            Ok(done) => Ok(done.map_err(|e| e.context("The iPhone did not install it. Go to its Home Screen, keep it unlocked and try again. Do not delete XLauncher."))?),
            Err(_) => bail!("The iPhone did not finish. Go to its Home Screen, close XLauncher and try again. Do not delete it."),
        }
    }

    /// XLauncher takes these files in and deletes the first two when it opens: Renewal.importFromPC and Launcher.certificateFromPC.
    pub async fn hand_over(&self, bundle_id: &str, sign_in: &[u8], p12: &[u8]) -> Done<()> {
        let mut files = self.files(bundle_id).await?;
        let _ = files.mk_dir(FOLDER).await;
        write(&mut files, &format!("{FOLDER}/certificate.p12"), p12).await?;
        write(&mut files, &format!("{FOLDER}/pc-signin.json"), sign_in).await?;
        // For JIT and for installing by itself. The one that is there may be in use, so it stays.
        let pairing = format!("{FOLDER}/pairing.plist");
        if files.get_file_info(&pairing).await.is_err() { write(&mut files, &pairing, &self.pair().await?).await?; }
        Ok(())
    }

    async fn pair(&self) -> Done<Vec<u8>> {
        let mut client = RemotePairingLockdownService::connect(&self.provider).await?.into_client("XLauncher")?;
        let mut file = RpPairingFile::generate("XLauncher");
        // The cable is already trusted, so iOS does not ask for this code.
        client.connect(&mut file, async || "000000".to_string()).await?;
        Ok(file.to_bytes())
    }
}

async fn write(files: &mut AfcClient, path: &str, data: &[u8]) -> Done<()> {
    let mut file = files.open(path, AfcFopenMode::WrOnly).await?;
    if !data.is_empty() { file.write_entire(data).await?; }
    Ok(file.close().await?)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keeps_the_name_it_was_installed_with() {
        assert!(is_xlauncher("XTL-ABC.com.example.XLauncher") && is_xlauncher("com.example.XLauncher.ABC") && is_xlauncher(BUNDLE));
        assert!(!is_xlauncher("com.example.XLauncher.ABC.Widget") && !is_xlauncher("com.example.XLauncherX") && !is_xlauncher("com.other.app"));
        let app = |id: &str, team: &str| Installed { bundle_id: id.into(), team: team.into() };
        assert_eq!(bundle_id(&[], "ABC").unwrap(), "XTL-ABC.com.example.XLauncher");
        assert_eq!(bundle_id(&[app("x", "OLD"), app("com.example.XLauncher.ABC", "ABC")], "ABC").unwrap(), "com.example.XLauncher.ABC");
        assert!(bundle_id(&[app("com.example.XLauncher.OLD", "OLD")], "ABC").is_err());
    }
}
