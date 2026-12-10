// SPDX-License-Identifier: GPL-3.0-or-later
//! Which files the webview may attach.
//!
//! The webview shows model output, so it is treated as less trusted than the Rust side: a script running
//! in it must not be able to make the daemon read an arbitrary file and hand it to the model. A path may
//! be attached only if this process produced it from a user action: the file picker, a drop on the window,
//! or `--ask` on the command line (Explorer's "Ask Guilda").

use std::collections::HashSet;
use std::path::Path;

/// How many paths one window remembers; far above any real use, it only bounds memory.
pub const MAX_GRANTS: usize = 4096;

#[derive(Debug, Default)]
pub struct Grants {
    paths: HashSet<String>,
}

impl Grants {
    /// Record paths the user chose; returns those kept (absolute ones, at most `MAX_GRANTS` in all).
    pub fn grant<I, S>(&mut self, paths: I) -> Vec<String>
    where
        I: IntoIterator<Item = S>,
        S: Into<String>,
    {
        let mut kept = Vec::new();
        for path in paths {
            let path = path.into();
            if !is_absolute(&path)
                || (self.paths.len() >= MAX_GRANTS && !self.paths.contains(&path))
            {
                continue;
            }
            self.paths.insert(path.clone());
            kept.push(path);
        }
        kept
    }

    pub fn allows(&self, path: &str) -> bool {
        self.paths.contains(path)
    }

    /// The first path that was not granted, if any.
    pub fn first_refused<'a>(&self, paths: &'a [String]) -> Option<&'a str> {
        paths.iter().map(String::as_str).find(|p| !self.allows(p))
    }
}

/// Absolute on Windows (`C:\…`, `\\server\share\…`) or POSIX (`/…`), whatever OS runs the window.
pub fn is_absolute(path: &str) -> bool {
    if path.starts_with('/') {
        return true;
    }
    let b = path.as_bytes();
    let drive = b.len() >= 3
        && b[0].is_ascii_alphabetic()
        && b[1] == b':'
        && (b[2] == b'\\' || b[2] == b'/');
    drive || path.starts_with(r"\\") || Path::new(path).is_absolute()
}

/// The paths after `--ask` on a command line (`guilda-chat --ask <path>...`); none without the flag.
pub fn asked_paths<I, S>(args: I) -> Vec<String>
where
    I: IntoIterator<Item = S>,
    S: AsRef<str>,
{
    let mut asking = false;
    let mut paths = Vec::new();
    for arg in args {
        let arg = arg.as_ref();
        if asking {
            paths.push(arg.to_owned());
        } else if arg == "--ask" {
            asking = true;
        }
    }
    paths
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_granted_paths_are_allowed() {
        let mut grants = Grants::default();
        let kept = grants.grant(["C:\\Users\\a\\note.txt", "relative.txt", "/home/a/x.png"]);
        assert_eq!(kept, ["C:\\Users\\a\\note.txt", "/home/a/x.png"]);
        assert!(grants.allows("C:\\Users\\a\\note.txt"));
        assert!(!grants.allows("relative.txt"));
        let asked = vec![
            "/home/a/x.png".to_owned(),
            "C:\\Windows\\win.ini".to_owned(),
        ];
        assert_eq!(grants.first_refused(&asked), Some("C:\\Windows\\win.ini"));
    }

    #[test]
    fn absolute_paths_of_both_systems() {
        for p in ["C:\\a", "c:/a", "\\\\server\\share\\a", "/a"] {
            assert!(is_absolute(p), "{p}");
        }
        for p in ["a", "C:a", "..\\a", ""] {
            assert!(!is_absolute(p), "{p}");
        }
    }

    #[test]
    fn grants_are_bounded() {
        let mut grants = Grants::default();
        let many: Vec<String> = (0..MAX_GRANTS + 5).map(|i| format!("/f{i}")).collect();
        assert_eq!(grants.grant(many.clone()).len(), MAX_GRANTS);
        assert!(!grants.allows(&many[MAX_GRANTS]));
        assert_eq!(grants.grant(["/f0"]), ["/f0"]);
    }

    #[test]
    fn ask_takes_the_paths_after_the_flag() {
        assert_eq!(
            asked_paths(["guilda-chat.exe", "--ask", "C:\\a.txt", "C:\\b"]),
            ["C:\\a.txt", "C:\\b"]
        );
        assert!(asked_paths(["guilda-chat.exe"]).is_empty());
    }
}
