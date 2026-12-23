//! Configuration profiles, the way Apple Configurator hands them over. On an iPhone that no company manages, iOS still asks its owner.

use crate::{Any, Phone};
use idevice::{Idevice, IdeviceError, ReadWrite, RsdService};
use plist::{Dictionary, Value};
use std::borrow::Cow;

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
