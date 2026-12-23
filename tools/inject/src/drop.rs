//! Turns what a terminal sends for dropped files into paths, and finds .deb files to pick from.

use std::collections::BTreeSet;
use std::ffi::OsString;
use std::os::unix::ffi::OsStringExt;
use std::path::{Path, PathBuf};
use std::time::SystemTime;

/// Every terminal writes dropped paths its own way (quoted, escaped, file://, or bare with
/// spaces in it), so the reading whose files all exist wins.
pub fn paths(text: &str, exists: impl Fn(&Path) -> bool) -> Vec<PathBuf> {
    let lines = text.split(['\n', '\r', '\0']).map(str::trim).filter(|l| !l.is_empty());
    lines
        .flat_map(|line| {
            let words = words(line).iter().map(|w| to_path(w)).collect::<Vec<_>>();
            let readings = [vec![to_path(line)], words.clone(), cut_after_deb(line)];
            readings.into_iter().find(|r| r.iter().all(|p| exists(p))).unwrap_or(words)
        })
        .collect()
}

fn to_path(word: &str) -> PathBuf {
    if let Some(rest) = word.strip_prefix("file://") {
        // file:///path or file://computer/path
        let path = rest.find('/').map_or("", |at| &rest[at..]);
        return OsString::from_vec(percent_decode(path)).into();
    }
    match (word.strip_prefix("~/"), std::env::home_dir()) {
        (Some(rest), Some(home)) => home.join(rest),
        _ => word.into(),
    }
}

fn percent_decode(text: &str) -> Vec<u8> {
    let digit = |b: Option<&u8>| b.and_then(|b| (*b as char).to_digit(16));
    let bytes = text.as_bytes();
    let mut out = Vec::new();
    let mut at = 0;
    while at < bytes.len() {
        match (bytes[at], digit(bytes.get(at + 1)), digit(bytes.get(at + 2))) {
            (b'%', Some(high), Some(low)) => {
                out.push((high * 16 + low) as u8);
                at += 3;
            }
            (byte, ..) => {
                out.push(byte);
                at += 1;
            }
        }
    }
    out
}

/// Splits like a shell: 'a b', "a b" and a\ b are one word.
fn words(line: &str) -> Vec<String> {
    let mut words = Vec::new();
    let mut word: Option<String> = None;
    let mut quote = None;
    let mut chars = line.chars();
    while let Some(c) = chars.next() {
        match (quote, c) {
            (Some(q), c) if c == q => quote = None,
            (Some('\''), c) => word.get_or_insert_default().push(c),
            (_, '\\') => word.get_or_insert_default().extend(chars.next()),
            (None, '\'' | '"') => {
                quote = Some(c);
                word.get_or_insert_default();
            }
            (None, c) if c.is_whitespace() => words.extend(word.take()),
            (_, c) => word.get_or_insert_default().push(c),
        }
    }
    words.extend(word);
    words
}

/// "/a b.deb /c.deb" with nothing escaped: only the ending tells where a path stops.
fn cut_after_deb(line: &str) -> Vec<PathBuf> {
    line.split_inclusive(".deb ").map(|part| to_path(part.trim())).collect()
}

pub struct Found {
    pub path: PathBuf,
    pub size: u64,
    pub changed: SystemTime,
}

/// The .deb files in Downloads, here and in Projects, newest first.
pub fn find() -> Vec<Found> {
    let home = std::env::home_dir().unwrap_or_default();
    let roots = [Some(home.join("Downloads")), std::env::current_dir().ok(), Some(home.join("Projects"))];
    find_in(roots.into_iter().flatten())
}

fn find_in(roots: impl Iterator<Item = PathBuf>) -> Vec<Found> {
    let mut found: Vec<Found> = Vec::new();
    let mut seen = BTreeSet::new();
    let mut folders: Vec<(PathBuf, u32)> = roots.filter_map(|r| r.canonicalize().ok()).map(|r| (r, 0)).collect();
    // shortcut: 6 levels and 50,000 folders, raise when someone's file is not listed.
    while let Some((folder, depth)) = folders.pop() {
        if seen.len() == 50_000 {
            break;
        }
        seen.insert(folder.clone());
        for entry in std::fs::read_dir(&folder).into_iter().flatten().flatten() {
            let path = entry.path();
            // Not following links, so there are no loops.
            let Ok(kind) = entry.file_type() else { continue };
            if kind.is_dir() {
                let name = entry.file_name();
                let name = name.to_string_lossy();
                if depth < 6 && !name.starts_with('.') && name != "node_modules" && name != "target" {
                    folders.push((path, depth + 1));
                }
            } else if kind.is_file()
                && path.extension().is_some_and(|e| e.eq_ignore_ascii_case("deb"))
                && let Ok(meta) = entry.metadata()
                // The current folder may lie inside Downloads or Projects.
                && !found.iter().any(|f| f.path == path)
            {
                let changed = meta.modified().unwrap_or(SystemTime::UNIX_EPOCH);
                found.push(Found { path, size: meta.len(), changed });
            }
        }
    }
    found.sort_by_key(|f| std::cmp::Reverse(f.changed));
    found
}

#[cfg(test)]
mod tests {
    use super::*;

    fn read(text: &str, real: &[&str]) -> Vec<String> {
        let paths = paths(text, |p| real.iter().any(|r| Path::new(r) == p));
        paths.iter().map(|p| p.display().to_string()).collect()
    }

    #[test]
    fn one_file_however_the_terminal_writes_it() {
        let real = "/home/x/My Tweak (1).deb";
        for text in [
            "/home/x/My Tweak (1).deb",
            "/home/x/My Tweak (1).deb \n",
            "'/home/x/My Tweak (1).deb' ",
            "\"/home/x/My Tweak (1).deb\"",
            r"/home/x/My\ Tweak\ \(1\).deb",
            "file:///home/x/My%20Tweak%20(1).deb\r\n",
            "file://pc/home/x/My%20Tweak%20%281%29.deb",
            "'file:///home/x/My%20Tweak%20(1).deb'",
        ] {
            assert_eq!(read(text, &[real]), [real], "{text}");
        }
        assert_eq!(read(r"'/a/it'\''s.deb'", &["/a/it's.deb"]), ["/a/it's.deb"]);
        assert_eq!(read("file:///a/%C3%A9.deb", &["/a/é.deb"]), ["/a/é.deb"]);
        assert_eq!(read("file:///a/100%.deb", &["/a/100%.deb"]), ["/a/100%.deb"]);
    }

    #[test]
    fn several_files() {
        let real = ["/a/one.deb", "/a/t w o.deb"];
        for text in [
            "'/a/one.deb' '/a/t w o.deb'",
            "/a/one.deb /a/t\\ w\\ o.deb ",
            "/a/one.deb /a/t w o.deb ",
            "file:///a/one.deb\r\nfile:///a/t%20w%20o.deb\r\n",
            "/a/one.deb\n/a/t w o.deb",
        ] {
            assert_eq!(read(text, &real), real, "{text}");
        }
    }

    #[test]
    fn missing_files_and_nonsense_still_give_something() {
        assert_eq!(read("/gone.deb", &[]), ["/gone.deb"]);
        assert_eq!(read("hello there", &[]), ["hello", "there"]);
        assert!(read(" \n ", &[]).is_empty());
        assert_eq!(read("'open", &[]), ["open"]);
        assert_eq!(read("file://", &[]), [""]);
    }

    #[test]
    fn finds_newest_first_and_skips_build_folders() {
        let dir = tempfile::tempdir().unwrap();
        for (name, age) in [("old.deb", 100), ("a/new.DEB", 1), ("target/x.deb", 0), (".git/x.deb", 0), ("a/no.txt", 0)]
        {
            let path = dir.path().join(name);
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            let file = std::fs::File::create(&path).unwrap();
            file.set_modified(SystemTime::now() - std::time::Duration::from_secs(age)).unwrap();
        }
        let root = || dir.path().to_path_buf();
        let found = find_in([root(), root().join("a")].into_iter());
        let names: Vec<_> = found.iter().map(|f| f.path.file_name().unwrap().to_str().unwrap()).collect();
        assert_eq!(names, ["new.DEB", "old.deb"]);
    }
}
