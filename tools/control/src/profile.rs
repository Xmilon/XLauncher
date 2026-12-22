//! Configuration profiles, the way Apple Configurator hands them over. On an iPhone that no company manages, iOS still asks its owner.

use crate::{Any, Phone, command::{Command, Point, Target}, screen::{self, Line}};
use idevice::{Idevice, IdeviceError, ReadWrite, RsdService, core_device::AppServiceClient};
use plist::{Dictionary, Value};
use std::{borrow::Cow, time::Duration};
use tokio::time::{Instant, sleep};

struct Profiles(Idevice);

impl RsdService for Profiles {
    fn rsd_service_name() -> Cow<'static, str> { "com.apple.mobile.MCInstall.shim.remote".into() }

    async fn from_stream(stream: Box<dyn ReadWrite>) -> Result<Self, IdeviceError> {
        let mut service = Idevice::new(stream, "XLauncher");
        service.rsd_checkin().await?;
        Ok(Self(service))
    }
}

pub async fn install(phone: &mut Phone, profile: Vec<u8>) -> Result<(), Any> {
    let mut service = Profiles::connect_rsd(&mut phone.adapter, &mut phone.services).await?.0;
    let request = Dictionary::from_iter([("RequestType", Value::String("InstallProfile".into())), ("Payload", Value::Data(profile))]);
    let mut message = Vec::new();
    plist::to_writer_xml(&mut message, &request)?;
    service.send_raw(&(message.len() as u32).to_be_bytes()).await?;
    service.send_raw(&message).await?;
    let length = u32::from_be_bytes(service.read_raw(4).await?[..].try_into()?);
    if length > 1 << 20 { return Err("iOS sent an answer that is too long.".into()); }
    let answer: Dictionary = plist::from_bytes(&service.read_raw(length as usize).await?)?;
    match answer.get("Status").and_then(Value::as_string) {
        Some("Acknowledged") => Ok(()),
        _ => Err(answer.get("ErrorChain").and_then(|e| e.as_array()?.first()?.as_dictionary()?.get("LocalizedDescription")?.as_string())
            .unwrap_or("iOS did not take the profile.").into()),
    }
}

const SETTINGS: &str = "com.apple.Preferences";

/// What to tap once the passcode is in: only on the pages about this profile, so nothing else that says Install gets tapped.
fn next(lines: &[Line], name: &str) -> Option<(Point, bool)> {
    let has = |text| !screen::find(lines, text, false).is_empty();
    if !(has(name) || has("Unsigned Profile") || has("Profile Installed")) { return None; }
    if let Some(done) = screen::find(lines, "Done", true).first() { return Some((*done, true)); }
    // iOS asks a second time at the bottom, under the first button.
    screen::find(lines, "Install", true).last().map(|at| (*at, false))
}

/// Goes through Settings for the owner, who only has to enter the passcode. English only; elsewhere it stops with an error,
/// and the owner taps the rest.
pub async fn approve(phone: &mut Phone, name: &str) -> Result<(), Any> {
    let tap = |text: &str| Command::Tap(Target::Text(text.into(), Some(1)));
    phone.run(tap("Close")).await?; // "Profile Downloaded" over whatever is open
    // Started again, Settings opens on its first page.
    AppServiceClient::connect_rsd(&mut phone.adapter, &mut phone.services).await?.launch_application(SETTINGS, &[], true, false, None, None, None).await?;
    for text in ["Profile Downloaded", name, "Install"] {
        phone.run(tap(text)).await?;
        sleep(Duration::from_millis(800)).await;
    }
    let start = Instant::now();
    while start.elapsed() < Duration::from_secs(90) {
        let lines = screen::read(&phone.screenshot().await?).await?;
        if let Some((at, done)) = next(&lines, name) {
            phone.run(Command::Tap(Target::At(at))).await?;
            if done { return phone.run(Command::parse("home")?).await; }
        }
        sleep(Duration::from_secs(1)).await;
    }
    Err("The passcode was not entered.".into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::screen::Word;

    #[test]
    fn taps_only_on_the_profile_pages() {
        let page = |texts: &[&str]| texts.iter().enumerate().map(|(i, text)| {
            let top = i as f64 / 10.0;
            text.split(' ').map(|w| Word { text: w.into(), sure: 90.0, left: 0.1, right: 0.2, top, bottom: top + 0.02 }).collect()
        }).collect::<Vec<Line>>();
        let name = "XLauncher icons";
        assert_eq!(next(&page(&["Enter your passcode"]), name), None);
        assert_eq!(next(&page(&["Some App", "Install"]), name), None);
        assert!(!next(&page(&["Install", "Unsigned Profile", "Install"]), name).unwrap().1);
        assert!(next(&page(&["Install", "Unsigned Profile", "Install"]), name).unwrap().0.y > 0.15);
        assert!(next(&page(&["Profile Installed", name, "Done"]), name).unwrap().1);
    }
}
