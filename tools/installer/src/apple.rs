//! The Apple account: signing in, the certificate, App IDs and profiles, and signing.
//! App IDs and profiles come from the newer JSON API (v1), as in Sources/DeveloperServices.swift: on a free account the older one
//! stops listing an App ID 7 days after it was made.

use crate::{Done, ask, phone::BUNDLE};
use apple_codesign_quick::{BundleInputs, ProvisioningProfile, macho};
use base64::prelude::*;
use isideload::{
    anisette::{AnisetteDataGenerator, AnisetteDataResponse, remote_v3::{ANISETTE_STATE_KEY, RemoteV3AnisetteProvider}},
    auth::{apple_account::{AppToken, AppleAccount, TwoFactorCallbackParams, TwoFactorCallbackResponse}, grandslam::GrandSlam},
    dev::{app_ids::{AppIdsApi, Profile}, certificates::CertificatesApi, developer_session::DeveloperSession, devices::DevicesApi, teams::{DeveloperTeam, TeamsApi}, v1::capabilities::CapabilitiesApi},
    sideload::{application::Application, builder::MaxCertsBehavior, cert_identity::CertificateIdentity, sign},
    util::{callbacks::MaxCertsCallbackBox, device::IdeviceInfo, fs_storage::FsStorage, storage::SideloadingStorage},
};
use rootcause::prelude::*;
use rsa::{RsaPrivateKey, pkcs1::{DecodeRsaPrivateKey, EncodeRsaPublicKey}, pkcs8::{DecodePrivateKey, EncodePrivateKey}};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{collections::BTreeMap, path::{Path, PathBuf}, sync::Arc, time::{Duration, SystemTime, UNIX_EPOCH}};
use x509_cert::{Certificate, der::Decode};

/// They share their machines, and one or another is always down (Sources/Anisette.swift).
const SERVERS: [&str; 6] = ["https://ani.iloader.app", "https://ani.sidestore.io", "https://ani.sidestore.app", "https://ani.sidestore.zip", "https://ani.846969.xyz", "https://new.ani.sidestore.io"];
const SESSION: &str = "session.json";

pub struct Account { session: DeveloperSession, email: String, server: &'static str, pub team: DeveloperTeam }

/// The signed app in a temporary folder, and the day its signature ends.
pub struct Signed { pub folder: PathBuf, pub until: String }

pub fn write_private(path: &Path, data: &[u8]) -> Done<()> {
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create(true).truncate(true);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
    Ok(std::io::Write::write_all(&mut options.open(path)?, data)?)
}

pub fn forget(home: &Path) -> Done<()> {
    match std::fs::remove_file(home.join(SESSION)) { Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e.into()), _ => Ok(()) }
}

fn now() -> u64 { SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_secs() }

/// Apple gives milliseconds, xtool's file seconds.
fn seconds(expiry: u64) -> u64 { if expiry > 100_000_000_000 { expiry / 1000 } else { expiry } }

/// Where isideload looks for the signing key.
fn key_name(email: &str) -> String { format!("{}/key", hex::encode(Sha256::digest(email.as_bytes()))) }

fn anisette(folder: &Path, server: &str) -> Done<RemoteV3AnisetteProvider> {
    RemoteV3AnisetteProvider::new(server, Box::new(FsStorage::new(folder.to_path_buf())), "0".to_string())
}

/// The virtual Mac in this folder, or a new one, on the first server that really makes data for it: some answer and still cannot.
async fn machine(folder: &Path) -> Done<(&'static str, AnisetteDataGenerator, Arc<GrandSlam>)> {
    let mut last = report!("no server");
    for server in SERVERS {
        let attempt = async {
            let mut generator = AnisetteDataGenerator::new(Arc::new(tokio::sync::RwLock::new(anisette(folder, server)?)));
            let client = Arc::new(GrandSlam::new(generator.get_client_info().await?, false, None).await?);
            generator.get_anisette_data(client.clone()).await?;
            Done::Ok((server, generator, client))
        };
        match tokio::time::timeout(Duration::from_secs(30), attempt).await {
            Ok(Ok(found)) => return Ok(found),
            Ok(Err(e)) => last = e.into_dynamic(),
            Err(_) => last = report!("{server} does not answer").into_dynamic(),
        }
    }
    Err(last.context("None of the servers that make Apple's device data works now. Check the internet connection, or try again later.").into())
}

impl Account {
    /// With the saved sign-in, or a new one when there is none or Apple ended it. wanted: the teams of the XLauncher that is installed.
    pub async fn open<'a>(home: &Path, wanted: impl Iterator<Item = &'a str>) -> Done<Self> {
        if let Err(e) = adopt_xtool(home) { println!("The sign-in of xtool could not be used: {}", crate::plain(&e)); }
        let wanted: Vec<&str> = wanted.collect();
        if let Some((mut session, email, server)) = saved(home).await? {
            match session.list_teams().await {
                Ok(teams) => return Ok(Self { team: choose(teams, &wanted)?, session, email, server }),
                Err(e) if is_ended(&format!("{e}")) => println!("Apple ended your sign-in."),
                Err(e) => return Err(e),
            }
        }
        let (mut session, email, server) = Self::sign_in(home).await?;
        let teams = session.list_teams().await?;
        Ok(Self { team: choose(teams, &wanted)?, session, email, server })
    }

    pub async fn sign_in(home: &Path) -> Done<(DeveloperSession, String, &'static str)> {
        println!("Sign in with your Apple account. The password goes only to Apple and is not saved.");
        let email = ask("Apple account (email):")?.to_lowercase();
        let password = rpassword::prompt_password("Password (does not show): ")?;
        // Always with a new virtual Mac: for one made under other version numbers Apple only says "try again" (-22410).
        let fresh = home.join("tmp/machine");
        let (server, ..) = machine(&fresh).await?;
        let mut account = AppleAccount::builder(&email).anisette_provider(anisette(&fresh, server)?).login(&password, two_factor).await
            .map_err(|e| if format!("{e}").contains("IDMS") { e.context("Apple does not know this account. Check the email address.") } else { e.context("Apple did not sign you in.") })?;
        let session = DeveloperSession::from_account(&mut account).await?;
        let saved = json!({"appleID": email, "adsid": session.adsid, "token": session.token.token, "duration": session.token.duration, "expiry": seconds(session.token.expiry)});
        write_private(&home.join(ANISETTE_STATE_KEY), &std::fs::read(fresh.join(ANISETTE_STATE_KEY))?)?;
        write_private(&home.join(SESSION), saved.to_string().as_bytes())?;
        Ok((session, email, server))
    }

    /// The certificate for the saved key, or a new one. Never revokes one to make room.
    pub async fn certificate(&mut self, home: &Path) -> Done<CertificateIdentity> {
        let storage = FsStorage::new(home.to_path_buf());
        if let Some(key) = storage.retrieve_data(&key_name(&self.email))? {
            let private_key = RsaPrivateKey::from_pkcs8_der(&key)?;
            let public_key = private_key.to_public_key().to_pkcs1_der()?;
            for entry in self.session.list_all_development_certs(&self.team, None).await? {
                let Some(certificate) = entry.cert_content.as_ref().and_then(|der| Certificate::from_der(der.as_ref()).ok()) else { continue };
                if certificate.tbs_certificate.subject_public_key_info.subject_public_key.as_bytes() == Some(public_key.as_bytes()) {
                    return Ok(CertificateIdentity { machine_id: entry.machine_id.unwrap_or_default(), machine_name: entry.machine_name.unwrap_or_default(), private_key, certificate });
                }
            }
        }
        println!("Asking Apple for a certificate");
        let never_revoke = MaxCertsBehavior::<MaxCertsCallbackBox>::Error;
        let made = CertificateIdentity::retrieve("XLauncher", &self.email, &mut self.session, &self.team, &storage, &never_revoke).await;
        #[cfg(unix)]
        let _ = std::fs::set_permissions(home.join(key_name(&self.email)), std::os::unix::fs::PermissionsExt::from_mode(0o600));
        Ok(made.map_err(|e| e.context("Apple gave no certificate. A free account has few of them, and nothing was revoked. If you signed apps with another program before, export its certificate there, or use another Apple account."))?)
    }

    /// Signs a copy of the app under this ID, its extensions too.
    pub async fn sign(&mut self, ipa: &Path, bundle_id: &str, certificate: &CertificateIdentity, iphone: &IdeviceInfo) -> Done<Signed> {
        let mut app = Application::new(ipa.to_path_buf()).map_err(|e| e.context("The .ipa is damaged. Try again."))?;
        if app.main_bundle_id()? != BUNDLE { bail!("This file is not XLauncher. Add other apps in XLauncher itself, with +."); }
        app.update_bundle_id(BUNDLE, bundle_id)?;

        self.session.ensure_device_registered(&self.team, &iphone.name, &iphone.udid, None).await?;
        let devices: Vec<Value> = self.session.list_devices(&self.team, None).await?.into_iter().filter(|d| d.device_number.eq_ignore_ascii_case(&iphone.udid))
            .filter_map(|d| d.device_id).map(|id| json!({"type": "devices", "id": id})).collect();
        let serial = certificate.get_serial_number();
        let certificates = self.session.list_all_development_certs(&self.team, None).await?;
        let certificate_id = certificates.iter().find(|c| c.serial_number.as_ref().is_some_and(|s| s.trim_start_matches('0').eq_ignore_ascii_case(&serial)))
            .and_then(|c| c.certificate_id.clone()).ok_or_else(|| report!("Apple does not list the certificate it gave. Try again in a minute."))?;

        let mut known = self.app_ids().await?;
        let mut inputs = BTreeMap::new();
        let (mut main, mut until) = (None, String::new());
        for bundle in std::iter::once(&app.bundle).chain(app.bundle.app_extensions()) {
            let id = bundle.bundle_identifier().unwrap_or_default().to_string();
            if !known.contains_key(&id) {
                println!("New App ID: {id}");
                let new = self.session.add_app_id(&self.team, bundle.bundle_name().unwrap_or("XLauncher"), &id, None).await?;
                let program = bundle.executable().ok_or_else(|| report!("{id} has no program"))?;
                // Extras such as more memory. XLauncher also works without them.
                if let Some(wants) = macho::read_macho_entitlements(&program)? && let Err(e) = self.session.v1_apply_capabilities_for_entitlements(&self.team, &new, &wants).await {
                    println!("Apple did not turn on every feature: {}", crate::plain(&e));
                }
                known = self.app_ids().await?;
            }
            let app_id = known.get(&id).ok_or_else(|| report!("Apple does not list the App ID {id} yet. Try again in a minute."))?;
            let (encoded, ends) = self.new_profile(app_id, &devices, &certificate_id).await?;
            let profile = profile(encoded.clone());
            let mut entitlements = ProvisioningProfile::parse(&encoded)?.entitlements().clone();
            // As xtool does it: with another group first, the apps inside would lose the logins they keep in the Keychain.
            if let Some(own) = entitlements.get("application-identifier").cloned() { entitlements.insert("keychain-access-groups".to_string(), plist::Value::Array(vec![own])); }
            let folder = bundle.bundle_dir.strip_prefix(&app.bundle.bundle_dir)?.to_path_buf();
            inputs.insert(folder, BundleInputs { entitlements, profile: Some(encoded) });
            if main.is_none() { (main, until) = (Some(profile), ends); }
        }
        app.bundle.write_info()?;
        for extension in app.bundle.app_extensions_mut() { extension.write_info()?; }
        let main = main.ok_or_else(|| report!("The .ipa has no app"))?;
        sign::sign(&mut app, certificate, &main, inputs, None::<fn(f32) -> std::future::Ready<()>>).await?;
        Ok(Signed { folder: app.bundle.bundle_dir.clone(), until })
    }

    /// Every App ID of the team: its bundle ID, and Apple's name for it.
    async fn app_ids(&mut self) -> Done<BTreeMap<String, String>> {
        let answer = self.v1("GET", "bundleIds", "limit=200", None).await?;
        Ok(items(&answer).filter_map(|item| Some((item["attributes"]["identifier"].as_str()?.to_string(), item["id"].as_str()?.to_string()))).collect())
    }

    /// Takes the place of the profile that xtool or XLauncher itself made: Apple wants every name once, and they use this one too.
    /// An installed app keeps the profile inside it.
    async fn new_profile(&mut self, app_id: &str, devices: &[Value], certificate_id: &str) -> Done<(Vec<u8>, String)> {
        let name = format!("XTL profile {app_id}");
        let old = self.v1("GET", "profiles", &format!("filter[name]={}&limit=200", name.replace(' ', "%20")), None).await?;
        for item in items(&old).filter(|item| item["attributes"]["name"] == name.as_str()) {
            self.v1("DELETE", &format!("profiles/{}", item["id"].as_str().unwrap_or_default()), "", None).await?;
        }
        let body = json!({"type": "profiles", "attributes": {"name": name, "profileType": "IOS_APP_DEVELOPMENT", "teamId": self.team.team_id}, "relationships": {
            "bundleId": {"data": {"type": "bundleIds", "id": app_id}}, "devices": {"data": devices},
            "certificates": {"data": [{"type": "certificates", "id": certificate_id}]}}});
        let mut tries = 0;
        let answer = loop {
            match self.v1("POST", "profiles", "", Some(&body)).await {
                Err(e) if tries < 8 && format!("{e}").contains("no current IOS devices") => {
                    tries += 1; // a device added just now takes Apple a while
                    tokio::time::sleep(Duration::from_secs(4)).await;
                }
                other => break other?,
            }
        };
        let made = &answer["data"]["attributes"];
        let content = made["profileContent"].as_str().ok_or_else(|| report!("Apple sent no profile"))?;
        Ok((BASE64_STANDARD.decode(content)?, made["expirationDate"].as_str().unwrap_or("the date in Settings").chars().take(10).collect()))
    }

    /// Always a POST: Xcode names the real method in a header, and puts the query and the team into the body.
    async fn v1(&mut self, method: &str, path: &str, query: &str, body: Option<&Value>) -> Done<Value> {
        let mut headers = self.session.v1_headers().await?;
        let body = match body {
            Some(body) => json!({"data": body}),
            None => {
                headers.insert("X-HTTP-Method-Override", method.parse()?);
                json!({"urlEncodedQueryParams": format!("{query}&teamId={}", self.team.team_id).trim_start_matches('&'), "teamId": self.team.team_id})
            }
        };
        let request = self.session.get_grandslam_client().post(&format!("https://developerservices2.apple.com/services/v1/{path}"))?.headers(headers).json(&body);
        let answer = request.send().await?;
        let (status, text) = (answer.status(), answer.text().await?);
        let answer: Value = serde_json::from_str(&text).unwrap_or(Value::Null); // a DELETE has none
        if status.is_success() && (answer.is_object() || text.trim().is_empty()) { return Ok(answer); }
        let error = &answer["errors"][0];
        bail!("Apple: {} ({status})", error["detail"].as_str().or(error["title"].as_str()).unwrap_or("no explanation"))
    }

    /// What XLauncher needs to renew itself: the sign-in, and the machine it belongs to (Renewal.importFromPC).
    pub async fn for_phone(&mut self, home: &Path) -> Done<Vec<u8>> {
        let provider = self.session.get_anisette_provider();
        let AnisetteDataResponse::Data(now) = provider.read().await.get_anisette_data().await? else { bail!("There is no device data yet") };
        let state: plist::Dictionary = plist::from_bytes(&std::fs::read(home.join(ANISETTE_STATE_KEY))?)?;
        let data = |key: &str| state.get(key).and_then(|v| v.as_data()).ok_or_else(|| report!("The device data has no {key}"));
        let id: [u8; 16] = data("keychain_identifier")?.try_into()?;
        let token = &self.session.token;
        Ok(json!({"appleID": self.email, "adsid": self.session.adsid, "token": token.token, "expiry": seconds(token.expiry),
                  "machine": {"id": uuid_text(&id), "adiPb": BASE64_STANDARD.encode(data("adi_pb")?), "routingInfo": now.routing_info, "server": self.server}}).to_string().into_bytes())
    }
}

fn uuid_text(id: &[u8; 16]) -> String {
    let hex = hex::encode_upper(id);
    [&hex[..8], &hex[8..12], &hex[12..16], &hex[16..20], &hex[20..]].join("-")
}

fn items(answer: &Value) -> impl Iterator<Item = &Value> { answer["data"].as_array().into_iter().flatten() }

fn is_ended(error: &str) -> bool { ["error 1100", "(401", "(403"].iter().any(|code| error.contains(code)) }

/// The team of the XLauncher that is installed, the only one, or the one the user picks.
fn choose(teams: Vec<DeveloperTeam>, wanted: &[&str]) -> Done<DeveloperTeam> {
    if let Some(team) = teams.iter().find(|t| wanted.contains(&t.team_id.as_str())) { return Ok(team.clone()); }
    if teams.len() <= 1 { return teams.into_iter().next().ok_or_else(|| report!("This Apple account has no developer team yet. Sign in once at developer.apple.com and accept the agreement.")); }
    for (number, team) in teams.iter().enumerate() { println!("{}: {}", number + 1, team.name.as_deref().unwrap_or(&team.team_id)); }
    let number: usize = ask("Which team?")?.parse().unwrap_or(0);
    number.checked_sub(1).and_then(|n| teams.get(n).cloned()).ok_or_else(|| report!("There is no such team."))
}

async fn two_factor(asked: TwoFactorCallbackParams) -> Result<TwoFactorCallbackResponse, Report> {
    if let Some(error) = &asked.last_error { println!("{error}"); }
    for number in &asked.numbers { println!("  p{}: a text message to {}", number.id, number.number_with_dial_code); }
    let answer = ask(if asked.unknown { "That way did not work. p and a number from above, or d for a code on your devices:" }
        else { "The code Apple sent you (or p and a number from above, d for your devices, r for a new one):" })?;
    Ok(match answer.as_str() {
        "d" => TwoFactorCallbackResponse::SendToDevices,
        "r" => TwoFactorCallbackResponse::ResendCode,
        _ => match answer.strip_prefix('p').and_then(|id| id.parse().ok()) {
            Some(id) => TwoFactorCallbackResponse::SendSms(id),
            None => TwoFactorCallbackResponse::SubmitCode(answer.replace(' ', "")),
        },
    })
}

async fn saved(home: &Path) -> Done<Option<(DeveloperSession, String, &'static str)>> {
    let Ok(file) = std::fs::read(home.join(SESSION)) else { return Ok(None) };
    let saved: Value = serde_json::from_slice(&file)?;
    let text = |key: &str| saved[key].as_str().map(str::to_string);
    let (Some(email), Some(adsid), Some(token)) = (text("appleID"), text("adsid"), text("token")) else { return Ok(None) };
    let expiry = saved["expiry"].as_u64().unwrap_or(0);
    if expiry < now() + 600 { return Ok(None); }
    let token = AppToken { token, duration: saved["duration"].as_u64().unwrap_or(0), expiry };
    let (server, generator, client) = machine(home).await?;
    Ok(Some((DeveloperSession::new(token, adsid, client, generator), email, server)))
}

/// Who used xtool so far goes on with its sign-in, machine and signing key: a second certificate would only take room.
/// Only the first time, and xtool's files stay as they are.
fn adopt_xtool(home: &Path) -> Done<()> {
    let Some(data) = std::env::var_os("HOME").map(|h| Path::new(&h).join(".config/xtool/data")) else { return Ok(()) };
    if home.join(SESSION).exists() || home.join(ANISETTE_STATE_KEY).exists() || !data.join("XTLAuthToken").exists() { return Ok(()); }
    let token: Value = serde_json::from_slice(&std::fs::read(data.join("XTLAuthToken"))?)?;
    let token = &token["xcode"]["_0"];
    let text = |key: &str| token[key].as_str().ok_or_else(|| report!("no {key}"));
    let (email, team) = (text("appleID")?, text("teamID")?);
    let expiry = token["expiry"].as_f64().ok_or_else(|| report!("no expiry"))? + 978_307_200.0; // from 2001, as every Apple date
    let id: Vec<u8> = hex::decode(std::fs::read_to_string(data.join("XTLLocalUserUID"))?.trim().replace('-', ""))?;

    let key: plist::Dictionary = plist::from_file(data.join(team))?;
    let key = key.get("privateKey").and_then(|v| v.as_dictionary()?.get("data")?.as_data()).ok_or_else(|| report!("no signing key"))?;
    let key = std::str::from_utf8(key)?;
    let key = RsaPrivateKey::from_pkcs1_pem(key).or_else(|_| RsaPrivateKey::from_pkcs8_pem(key))?;

    let path = home.join(key_name(email));
    if !path.exists() {
        std::fs::create_dir_all(path.parent().unwrap_or(home))?;
        write_private(&path, key.to_pkcs8_der()?.as_bytes())?;
    }
    let machine = plist::Dictionary::from_iter([("keychain_identifier", plist::Value::Data(id)), ("adi_pb", plist::Value::Data(std::fs::read(data.join("XTLProvisioningInfo"))?))]);
    let mut state = Vec::new();
    plist::to_writer_xml(&mut state, &machine)?;
    write_private(&home.join(ANISETTE_STATE_KEY), &state)?;
    let session = json!({"appleID": email, "adsid": text("adsid")?, "token": text("token")?, "duration": 0, "expiry": expiry as u64});
    write_private(&home.join(SESSION), session.to_string().as_bytes())
}

/// isideload's signer wants its own API's answer, but only reads the profile itself.
fn profile(encoded: Vec<u8>) -> Profile {
    Profile {
        encoded_profile: plist::Data::new(encoded), filename: String::new(), provisioning_profile_id: String::new(), name: String::new(), status: String::new(),
        r#type: String::new(), distribution_method: String::new(), pro_pro_platorm: None, uuid: String::new(), date_expire: SystemTime::now().into(), managing_app: None,
        app_id_id: String::new(), is_template_profile: false, is_team_profile: None, is_free_provisioning_profile: None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_what_apple_and_xtool_write() {
        assert_eq!((seconds(1_800_000_000_000), seconds(1_800_000_000)), (1_800_000_000, 1_800_000_000));
        assert_eq!(uuid_text(&[0xAB; 16]), "ABABABAB-ABAB-ABAB-ABAB-ABABABABABAB");
        assert!(is_ended("Developer error 1100: expired") && !is_ended("timed out"));
        let team = |id: &str| DeveloperTeam { name: None, team_id: id.into(), r#type: None, status: None };
        assert_eq!(choose(vec![team("A"), team("B")], &["B"]).unwrap().team_id, "B");
        assert!(choose(vec![], &[]).is_err());
    }
}
