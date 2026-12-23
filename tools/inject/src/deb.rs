//! Reads a .deb tweak: an "ar" archive holding control.tar (name, version) and data.tar (files).
//! The file is untrusted: nothing in it is run or unpacked to disk, and every size has a limit.

use std::collections::{BTreeMap, BTreeSet};
use std::fs::File;
use std::io::{self, BufReader, BufWriter, Read, Seek, SeekFrom, Write};
use std::path::{Component, Path, PathBuf};

use flate2::{Compression, read::MultiGzDecoder, write::GzEncoder};
use tempfile::TempPath;

const MAX_CONTROL: u64 = 16 << 20;
const MAX_DATA: u64 = 1 << 30;
const MAX_TEXT: u64 = 1 << 20;
const MAX_MEMORY_KB: u32 = 256 << 10;

/// System frameworks that every app loads: a filter naming one means "all apps".
const EVERY_APP: [&str; 5] = [
    "com.apple.UIKit",
    "com.apple.UIKitCore",
    "com.apple.Foundation",
    "com.apple.CoreFoundation",
    "com.apple.Security",
];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Fit {
    Yes,
    No,
    /// The tweak does not say, or says it in a way only the iPhone can check.
    Unknown,
}

#[derive(Debug, Default)]
pub struct Deb {
    pub path: PathBuf,
    pub id: String,
    pub name: String,
    pub version: String,
    pub author: String,
    pub about: String,
    /// The bundle IDs the tweak is made for.
    pub bundles: Vec<String>,
    /// It also (or only) names programs or classes.
    pub other_filter: bool,
    /// A copy XLauncher can unpack, deleted when dropped.
    pub copy: Option<TempPath>,
}

impl Deb {
    /// The file to hand to XLauncher.
    pub fn file(&self) -> &Path {
        self.copy.as_deref().unwrap_or(&self.path)
    }

    pub fn every_app(&self) -> bool {
        self.bundles.iter().any(|b| EVERY_APP.iter().any(|e| e.eq_ignore_ascii_case(b)))
    }

    pub fn fits(&self, bundle: &str) -> Fit {
        if self.every_app() || self.bundles.iter().any(|b| b.eq_ignore_ascii_case(bundle)) {
            Fit::Yes
        } else if self.other_filter || self.bundles.is_empty() {
            Fit::Unknown
        } else {
            Fit::No
        }
    }

    /// The one app this tweak names, if exactly one of them is there.
    pub fn only_match<'a>(&self, bundles: impl Iterator<Item = &'a str>) -> Option<usize> {
        if self.every_app() {
            return None;
        }
        let mut fitting = bundles.enumerate().filter(|(_, b)| self.fits(b) == Fit::Yes);
        let first = fitting.next()?.0;
        fitting.next().is_none().then_some(first)
    }
}

/// Reads the .deb. The error is a plain sentence for the user.
pub fn read(path: &Path) -> Result<Deb, String> {
    // The decoders get hostile input: a panic in one must not take the app down.
    std::panic::catch_unwind(|| read_inner(path)).unwrap_or_else(|_| Err("This .deb file is damaged.".into()))
}

struct Member {
    name: String,
    start: u64,
    size: u64,
}

fn read_inner(path: &Path) -> Result<Deb, String> {
    let path = path.canonicalize().map_err(|e| match e.kind() {
        io::ErrorKind::NotFound => "This file does not exist.".to_string(),
        _ => format!("Cannot open this file: {e}."),
    })?;
    // Checked before opening: opening a pipe would wait forever.
    if !path.is_file() {
        return Err("This is not a file. Drop a .deb file.".into());
    }
    let mut file = File::open(&path).map_err(|e| format!("Cannot open this file: {e}."))?;
    let members = members(&mut file)?;
    let control = find(&members, "control.tar")?;
    let data = find(&members, "data.tar")?;

    let mut deb = Deb { path, ..Deb::default() };
    read_control(&mut deb, unpack(&file, control, MAX_CONTROL)?)?;
    read_data(&mut deb, unpack(&file, data, MAX_DATA)?)?;
    // XLauncher cannot unpack zstd.
    if [control, data].iter().any(|m| m.name.ends_with(".zst")) {
        deb.copy = Some(as_gzip(&file, control, data)?);
    }
    Ok(deb)
}

fn members(file: &mut File) -> Result<Vec<Member>, String> {
    let not_deb = || "This is not a .deb file.".to_string();
    let cut = || "This .deb file is damaged or not fully downloaded.".to_string();
    let length = file.metadata().map_err(|_| cut())?.len();
    let mut magic = [0; 8];
    file.read_exact(&mut magic).map_err(|_| not_deb())?;
    if &magic != b"!<arch>\n" {
        return Err(not_deb());
    }
    let mut found = Vec::new();
    let mut at = 8;
    while at < length {
        let mut header = [0; 60];
        file.seek(SeekFrom::Start(at)).map_err(|_| cut())?;
        file.read_exact(&mut header).map_err(|_| cut())?;
        if &header[58..] != b"`\n" || found.len() == 32 {
            return Err(cut());
        }
        let field = |range: std::ops::Range<usize>| String::from_utf8_lossy(&header[range]).trim().to_string();
        let name = field(0..16).trim_end_matches('/').to_string();
        let size: u64 = field(48..58).parse().map_err(|_| cut())?;
        let start = at + 60;
        if size > length - start {
            return Err(cut());
        }
        found.push(Member { name, start, size });
        at = start + size + size % 2;
    }
    if found.first().is_none_or(|m| m.name != "debian-binary") {
        return Err(not_deb());
    }
    Ok(found)
}

fn find<'a>(members: &'a [Member], name: &str) -> Result<&'a Member, String> {
    let mut hits = members.iter().filter(|m| m.name.starts_with(name));
    match (hits.next(), hits.next()) {
        (Some(member), None) => Ok(member),
        // With two, XLauncher might unpack the other one than was shown here.
        _ => Err("This .deb file is damaged: its contents are missing or there twice.".into()),
    }
}

/// Stops with an error, not a quiet end, once more than the limit came out.
struct Limited<R> {
    inner: R,
    left: u64,
}

impl<R: Read> Read for Limited<R> {
    fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
        let count = self.inner.read(buffer)?;
        self.left =
            self.left.checked_sub(count as u64).ok_or_else(|| io::Error::other("it is too big when unpacked"))?;
        Ok(count)
    }
}

fn unpack<'a>(mut file: &'a File, member: &Member, limit: u64) -> Result<Box<dyn Read + 'a>, String> {
    file.seek(SeekFrom::Start(member.start)).map_err(broken)?;
    let raw = BufReader::new(file.take(member.size));
    let inner: Box<dyn Read> = match member.name.split_once(".tar").map(|(_, end)| end) {
        Some("") => Box::new(raw),
        Some(".gz") => Box::new(MultiGzDecoder::new(raw)),
        Some(".xz") => Box::new(lzma_rust2::XzReader::new_mem_limit(raw, true, MAX_MEMORY_KB)),
        Some(".lzma") => Box::new(lzma_rust2::LzmaReader::new_mem_limit(raw, MAX_MEMORY_KB, None).map_err(broken)?),
        Some(".zst") => Box::new(
            ruzstd::decoding::StreamingDecoder::new_with_max_window_size(raw, u64::from(MAX_MEMORY_KB) << 10)
                .map_err(broken)?,
        ),
        _ => return Err(format!("This .deb is packed in a way this app does not know ({}).", clean(&member.name))),
    };
    Ok(Box::new(Limited { inner, left: limit }))
}

fn broken(error: impl std::fmt::Display) -> String {
    format!("Cannot unpack this .deb: {}.", clean(&error.to_string()))
}

fn read_control(deb: &mut Deb, tar: Box<dyn Read + '_>) -> Result<(), String> {
    for entry in tar::Archive::new(tar).entries().map_err(broken)? {
        let mut entry = entry.map_err(broken)?;
        if parts(&entry.path().map_err(broken)?) != ["control"] {
            continue;
        }
        let mut text = Vec::new();
        entry.by_ref().take(MAX_TEXT).read_to_end(&mut text).map_err(broken)?;
        let fields = fields(&String::from_utf8_lossy(&text));
        let get = |key: &str| fields.get(key).cloned().filter(|v| !v.is_empty());
        let Some(id) = get("package") else { break };
        deb.name = get("name").unwrap_or_else(|| id.clone());
        deb.id = id;
        deb.version = get("version").unwrap_or_default();
        let author = get("author").or_else(|| get("maintainer")).unwrap_or_default();
        // "Name <mail>": the name is enough.
        deb.author = match author.split_once('<') {
            Some((name, _)) if !name.trim().is_empty() => name.trim().to_string(),
            _ => author,
        };
        deb.about = get("description").unwrap_or_default();
        return Ok(());
    }
    Err("This .deb file does not say what it is: its control file is missing or empty.".into())
}

/// "Key: value" lines; lines starting with a space go on with the value before.
fn fields(text: &str) -> BTreeMap<String, String> {
    let mut fields: BTreeMap<String, String> = BTreeMap::new();
    let mut last = String::new();
    for line in text.lines() {
        if line.starts_with([' ', '\t']) {
            let more = clean(line);
            if let Some(value) = fields.get_mut(&last)
                && !more.is_empty()
                && more != "."
            {
                value.push(' ');
                value.push_str(&more);
            }
        } else if let Some((key, value)) = line.split_once(':') {
            last = key.trim().to_ascii_lowercase();
            fields.insert(last.clone(), clean(value));
        }
    }
    fields
}

fn read_data(deb: &mut Deb, tar: Box<dyn Read + '_>) -> Result<(), String> {
    let mut dylibs = BTreeSet::new();
    let mut plists = BTreeMap::new();
    for entry in tar::Archive::new(tar).entries().map_err(broken)? {
        let mut entry = entry.map_err(broken)?;
        let path = entry.path().map_err(broken)?.into_owned();
        let Some(file) = tweak_file(&path) else { continue };
        if !entry.header().entry_type().is_file() {
            continue;
        }
        if let Some(stem) = file.strip_suffix(".dylib") {
            dylibs.insert(stem.to_string());
        } else if let Some(stem) = file.strip_suffix(".plist") {
            let mut bytes = Vec::new();
            entry.by_ref().take(MAX_TEXT).read_to_end(&mut bytes).map_err(broken)?;
            plists.insert(stem.to_string(), bytes);
        }
    }
    if dylibs.is_empty() {
        return Err(
            "This .deb holds no tweak for apps. Themes, command line tools and whole apps do not work here.".into()
        );
    }
    for bytes in dylibs.iter().filter_map(|stem| plists.get(stem)) {
        read_filter(deb, bytes);
    }
    Ok(())
}

/// The file's name, if it lies right in a folder that tweaks load from.
fn tweak_file(path: &Path) -> Option<String> {
    let parts = parts(path);
    let parts: Vec<&str> = parts.iter().map(String::as_str).collect();
    match parts.strip_prefix(&["var", "jb"]).unwrap_or(&parts) {
        ["Library", "MobileSubstrate", "DynamicLibraries", file] | ["usr", "lib", "TweakInject", file] => {
            Some(file.to_string())
        }
        _ => None,
    }
}

fn parts(path: &Path) -> Vec<String> {
    let real = path.components().filter(|c| matches!(c, Component::Normal(_) | Component::ParentDir));
    real.map(|c| c.as_os_str().to_string_lossy().into_owned()).collect()
}

/// { Filter = { Bundles = ( "com.app" ); Executables = ( … ); Classes = ( … ); }; }
fn read_filter(deb: &mut Deb, bytes: &[u8]) {
    let value = plist::from_bytes(bytes).or_else(|_| plist::Value::from_reader_ascii(bytes));
    let Ok(value) = value else { return };
    let Some(filter) = value.as_dictionary().and_then(|d| d.get("Filter")).and_then(|f| f.as_dictionary()) else {
        return;
    };
    for bundle in filter.get("Bundles").and_then(|b| b.as_array()).into_iter().flatten() {
        let bundle = clean(bundle.as_string().unwrap_or_default());
        if !bundle.is_empty() && !deb.bundles.contains(&bundle) {
            deb.bundles.push(bundle);
        }
    }
    deb.other_filter |= filter.contains_key("Executables") || filter.contains_key("Classes");
}

fn as_gzip(file: &File, control: &Member, data: &Member) -> Result<TempPath, String> {
    let failed = |e: io::Error| format!("Cannot repack this .deb: {e}.");
    let temp = tempfile::Builder::new().prefix("iosxinject-").suffix(".deb").tempfile().map_err(failed)?;
    let mut out = BufWriter::new(temp);
    out.write_all(b"!<arch>\n").map_err(failed)?;
    header(&mut out, "debian-binary", 4).map_err(failed)?;
    out.write_all(b"2.0\n").map_err(failed)?;
    for (name, member, limit) in [("control.tar.gz", control, MAX_CONTROL), ("data.tar.gz", data, MAX_DATA)] {
        // The size stands before the data but is known after it: write the header twice.
        let start = out.stream_position().map_err(failed)?;
        header(&mut out, name, 0).map_err(failed)?;
        let mut gzip = GzEncoder::new(&mut out, Compression::fast());
        io::copy(&mut unpack(file, member, limit)?, &mut gzip).map_err(failed)?;
        gzip.finish().map_err(failed)?;
        let end = out.stream_position().map_err(failed)?;
        let size = end - start - 60;
        out.seek(SeekFrom::Start(start)).map_err(failed)?;
        header(&mut out, name, size).map_err(failed)?;
        out.seek(SeekFrom::Start(end)).map_err(failed)?;
        if size % 2 == 1 {
            out.write_all(b"\n").map_err(failed)?;
        }
    }
    Ok(out.into_inner().map_err(|e| failed(e.into_error()))?.into_temp_path())
}

fn header(out: &mut impl Write, name: &str, size: u64) -> io::Result<()> {
    writeln!(out, "{name:<16}{:<12}{:<6}{:<6}{:<8}{size:<10}`", 0, 0, 0, 100644)
}

/// No control characters: the text comes from strangers and goes to a terminal.
pub fn printable(text: &str) -> String {
    text.chars()
        .map(|c| if c.is_control() { ' ' } else { c })
        // These flip the reading direction and could disguise a name.
        .filter(|c| !matches!(c, '\u{200e}' | '\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}'))
        .collect()
}

/// Printable, on one line, with single spaces.
pub fn clean(text: &str) -> String {
    printable(text).split_whitespace().collect::<Vec<_>>().join(" ")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tar(files: &[(&str, &[u8])]) -> Vec<u8> {
        let mut tar = tar::Builder::new(Vec::new());
        for (name, bytes) in files {
            let mut header = tar::Header::new_gnu();
            header.set_size(bytes.len() as u64);
            header.set_mode(0o644);
            tar.append_data(&mut header, name, *bytes).unwrap();
        }
        tar.into_inner().unwrap()
    }

    fn pack(bytes: &[u8], kind: &str) -> Vec<u8> {
        match kind {
            ".gz" => {
                let mut gzip = GzEncoder::new(Vec::new(), Compression::fast());
                gzip.write_all(bytes).unwrap();
                gzip.finish().unwrap()
            }
            ".xz" => {
                let mut xz = lzma_rust2::XzWriter::new(Vec::new(), lzma_rust2::XzOptions::with_preset(1)).unwrap();
                xz.write_all(bytes).unwrap();
                xz.finish().unwrap()
            }
            ".lzma" => {
                let options = lzma_rust2::LzmaOptions::with_preset(1);
                let mut lzma = lzma_rust2::LzmaWriter::new_use_header(Vec::new(), &options, None).unwrap();
                lzma.write_all(bytes).unwrap();
                lzma.finish().unwrap()
            }
            ".zst" => ruzstd::encoding::compress_to_vec(bytes, ruzstd::encoding::CompressionLevel::Fastest),
            _ => bytes.to_vec(),
        }
    }

    const CONTROL: &str = "Package: com.xmilon.littlerobot\nName: Little Robot\nVersion: 1.0\nAuthor: xmilon <x@y.z>\nDescription: A little robot\n that walks\x1b[31m on your bar\n";
    const FILTER: &str = "{ Filter = { Bundles = ( \"com.spotify.client\" ); }; }";
    const DYLIB: &str = "./Library/MobileSubstrate/DynamicLibraries/Buddy.dylib";
    const PLIST: &str = "./Library/MobileSubstrate/DynamicLibraries/Buddy.plist";

    fn deb(kind: &str, files: &[(&str, &[u8])]) -> tempfile::NamedTempFile {
        let control = pack(&tar(&[("./control", CONTROL.as_bytes())]), kind);
        let data = pack(&tar(files), kind);
        let mut out = b"!<arch>\n".to_vec();
        for (name, bytes) in [
            ("debian-binary", b"2.0\n".to_vec()),
            (&format!("control.tar{kind}"), control),
            (&format!("data.tar{kind}"), data),
        ] {
            header(&mut out, name, bytes.len() as u64).unwrap();
            out.extend(&bytes);
            if bytes.len() % 2 == 1 {
                out.push(b'\n');
            }
        }
        file(&out)
    }

    fn file(bytes: &[u8]) -> tempfile::NamedTempFile {
        let mut file = tempfile::Builder::new().suffix(".deb").tempfile().unwrap();
        file.write_all(bytes).unwrap();
        file
    }

    #[test]
    fn reads_every_packing() {
        for kind in ["", ".gz", ".xz", ".lzma", ".zst"] {
            let made = deb(kind, &[(DYLIB, b"code"), (PLIST, FILTER.as_bytes())]);
            let deb = read(made.path()).unwrap_or_else(|e| panic!("{kind}: {e}"));
            assert_eq!((deb.name.as_str(), deb.version.as_str()), ("Little Robot", "1.0"), "{kind}");
            assert_eq!(deb.author, "xmilon");
            assert_eq!(deb.about, "A little robot that walks [31m on your bar");
            assert_eq!(deb.bundles, ["com.spotify.client"]);
            assert_eq!(deb.file() != deb.path, kind == ".zst");
        }
    }

    #[test]
    fn repacks_zstd_and_deletes_the_copy() {
        let made = deb(".zst", &[(DYLIB, b"code"), (PLIST, FILTER.as_bytes())]);
        let first = read(made.path()).unwrap();
        let copy = first.file().to_path_buf();
        let second = read(&copy).unwrap();
        assert_eq!((second.name.as_str(), &second.bundles), ("Little Robot", &first.bundles));
        assert_eq!(second.file(), second.path);
        drop(first);
        assert!(!copy.exists());
    }

    #[test]
    fn finds_rootless_and_tweakinject() {
        for path in [
            "var/jb/Library/MobileSubstrate/DynamicLibraries/A.dylib",
            "./var/jb/usr/lib/TweakInject/A.dylib",
            "usr/lib/TweakInject/A.dylib",
        ] {
            assert!(read(deb(".gz", &[(path, b"x")]).path()).is_ok(), "{path}");
        }
        for path in ["Library/Themes/A.dylib", "usr/lib/TweakInject/sub/A.dylib", "usr/lib/TweakInject/A.plist"] {
            assert!(read(deb(".gz", &[(path, b"x")]).path()).unwrap_err().contains("no tweak"), "{path}");
        }
    }

    #[test]
    fn rejects_other_and_damaged_files() {
        assert_eq!(read(file(b"PK\x03\x04 zip").path()).unwrap_err(), "This is not a .deb file.");
        assert_eq!(read(file(b"").path()).unwrap_err(), "This is not a .deb file.");
        assert!(read(Path::new("/nope.deb")).unwrap_err().contains("does not exist"));
        assert!(read(Path::new("/")).unwrap_err().contains("not a file"));
        // Cut or flipped anywhere: an error or a result, never a crash or a hang.
        for kind in ["", ".gz", ".xz", ".lzma", ".zst"] {
            let whole = std::fs::read(deb(kind, &[(DYLIB, b"code")]).path()).unwrap();
            for at in (0..whole.len()).step_by(37) {
                let _ = read(file(&whole[..at]).path());
                let mut flipped = whole.clone();
                flipped[at] ^= 0x55;
                let _ = read(file(&flipped).path());
            }
        }
    }

    #[test]
    fn stops_at_the_size_limit() {
        let mut limited = Limited { inner: io::repeat(0), left: 1000 };
        assert!(io::copy(&mut limited, &mut io::sink()).is_err());
        let mut fits = Limited { inner: &[0; 1000][..], left: 1000 };
        assert_eq!(io::copy(&mut fits, &mut io::sink()).unwrap(), 1000);
    }

    #[test]
    fn matches_filters() {
        let mut deb = Deb { bundles: vec!["com.spotify.client".into()], ..Deb::default() };
        assert_eq!(deb.fits("com.Spotify.client"), Fit::Yes);
        assert_eq!(deb.fits("com.google.youtube"), Fit::No);
        let apps = ["com.google.youtube", "com.spotify.client"];
        assert_eq!(deb.only_match(apps.into_iter()), Some(1));
        assert_eq!(deb.only_match(["com.spotify.client"; 2].into_iter()), None);
        assert_eq!(deb.only_match(["a"].into_iter()), None);

        deb.other_filter = true;
        assert_eq!(deb.fits("com.google.youtube"), Fit::Unknown);
        assert_eq!(Deb::default().fits("a"), Fit::Unknown);

        deb.bundles.push("com.apple.UIKit".into());
        assert_eq!(deb.fits("com.google.youtube"), Fit::Yes);
        assert_eq!(deb.only_match(["com.google.youtube"].into_iter()), None);
    }

    #[test]
    fn reads_xml_filters() {
        let xml = br#"<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>Filter</key><dict>
            <key>Bundles</key><array><string>com.a</string></array>
            <key>Classes</key><array><string>B</string></array></dict></dict></plist>"#;
        let deb = read(deb(".gz", &[(DYLIB, b"x"), (PLIST, xml)]).path()).unwrap();
        assert_eq!((deb.bundles.clone(), deb.other_filter), (vec!["com.a".to_string()], true));
    }
}
