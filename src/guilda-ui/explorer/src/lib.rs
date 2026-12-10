// SPDX-License-Identifier: GPL-3.0-or-later
//! "Ask Guilda" in the Windows 11 File Explorer menu (ADR-0015).
//!
//! An `IExplorerCommand` COM class in a DLL. The sparse package (`package/AppxManifest.xml`) registers it
//! as a surrogate server, so Windows loads it in `dllhost.exe`, never inside Explorer. On click it starts
//! `GuildaShell.exe --ask <paths>` from the DLL's own folder; the shell hands the paths to the chat window.
//! It reads nothing but the selected items' file-system paths and parses no file content.

/// The COM class id; it must match `package/AppxManifest.xml` and `Guilda.ExplorerMenu.psm1`.
pub const CLSID_TEXT: &str = "EBF262F5-8FFE-4004-89BA-B20D81DD5879";
pub const TITLE: &str = "Ask Guilda";
pub const SHELL_EXE: &str = "GuildaShell.exe";
pub const ICON: &str = "guilda.ico";
/// More selected items than this are cut: the chat takes 10 files per message, folders become text.
pub const MAX_ITEMS: usize = 64;

/// The arguments for the shell: `--ask` and the paths, at most `MAX_ITEMS`, empty ones dropped.
pub fn shell_arguments<I, S>(paths: I) -> Vec<String>
where
    I: IntoIterator<Item = S>,
    S: Into<String>,
{
    let mut arguments = vec!["--ask".to_owned()];
    arguments.extend(
        paths
            .into_iter()
            .map(Into::into)
            .filter(|p: &String| !p.is_empty())
            .take(MAX_ITEMS),
    );
    arguments
}

/// A file next to the DLL (`dll` is the DLL's full path).
pub fn sibling(dll: &std::path::Path, name: &str) -> std::path::PathBuf {
    dll.with_file_name(name)
}

#[cfg(windows)]
mod com;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn arguments_start_with_ask_and_are_bounded() {
        assert_eq!(
            shell_arguments(["C:\\a.txt", "", "C:\\b"]),
            ["--ask", "C:\\a.txt", "C:\\b"]
        );
        let many: Vec<String> = (0..MAX_ITEMS + 3).map(|i| format!("C:\\f{i}")).collect();
        assert_eq!(shell_arguments(many).len(), MAX_ITEMS + 1);
    }

    #[test]
    fn siblings_live_next_to_the_dll() {
        let dll = std::path::Path::new("/opt/GuildaOS/guilda_explorer.dll");
        assert_eq!(
            sibling(dll, SHELL_EXE),
            std::path::Path::new("/opt/GuildaOS/GuildaShell.exe")
        );
    }

    #[test]
    fn the_clsid_is_the_one_the_manifest_registers() {
        let manifest = include_str!("../package/AppxManifest.xml");
        assert_eq!(manifest.matches(&format!("{{{CLSID_TEXT}}}")).count(), 3);
    }
}
