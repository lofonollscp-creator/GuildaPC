// SPDX-License-Identifier: GPL-3.0-or-later
//! How the chat window reaches guilda-core.
//!
//! - Windows: the tray shell owns the daemon (ADR-0014); the window opens the user's pipe
//!   `\\.\pipe\guilda-core-<SID>` and checks that the process serving it runs as the same user.
//! - Elsewhere (the Linux edition): the window starts the daemon itself with `--stdio`.

use std::sync::Arc;

use tokio::sync::{mpsc, oneshot};

use crate::rpc::{Connection, Notification};

/// A live connection plus what owns the other end (a child daemon, outside Windows).
pub struct Link {
    pub connection: Arc<Connection>,
    pub notifications: mpsc::UnboundedReceiver<Notification>,
    pub closed: oneshot::Receiver<Option<String>>,
    pub child: Option<tokio::process::Child>,
}

#[derive(Debug, thiserror::Error)]
pub enum ConnectError {
    #[error("guilda-core is not running (start GuildaOS from the Start menu)")]
    NotRunning,
    #[error("refusing to use {0}: it is served by another user's process")]
    WrongOwner(String),
    #[error("{0}")]
    Io(#[from] std::io::Error),
}

/// The daemon's command line for `--stdio` (outside Windows): the configured Python, isolated (`-P`).
pub fn stdio_command(python: &str) -> tokio::process::Command {
    let mut command = tokio::process::Command::new(python);
    command
        .args(["-P", "-m", "guilda_core.server", "--stdio"])
        .stdin(std::process::Stdio::piped())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::inherit())
        .kill_on_drop(true);
    command
}

/// Start a daemon (or anything speaking the protocol on stdio) and connect to it.
pub fn spawn(mut command: tokio::process::Command) -> Result<Link, ConnectError> {
    let mut child = command.spawn()?;
    let stdin = child
        .stdin
        .take()
        .ok_or_else(|| std::io::Error::other("no stdin"))?;
    let stdout = child
        .stdout
        .take()
        .ok_or_else(|| std::io::Error::other("no stdout"))?;
    let (connection, notifications, closed) = Connection::new(stdout, stdin);
    Ok(Link {
        connection,
        notifications,
        closed,
        child: Some(child),
    })
}

#[cfg(windows)]
pub use windows::{connect_pipe, pipe_name};

#[cfg(windows)]
mod windows {
    use std::os::windows::io::AsRawHandle;
    use std::time::Duration;

    use tokio::net::windows::named_pipe::ClientOptions;
    use windows_sys::Win32::Foundation::{CloseHandle, ERROR_PIPE_BUSY, HANDLE, HLOCAL, LocalFree};
    use windows_sys::Win32::Security::Authorization::ConvertSidToStringSidW;
    use windows_sys::Win32::Security::{GetTokenInformation, TOKEN_QUERY, TOKEN_USER, TokenUser};
    use windows_sys::Win32::System::Pipes::GetNamedPipeServerProcessId;
    use windows_sys::Win32::System::Threading::{
        GetCurrentProcess, OpenProcess, OpenProcessToken, PROCESS_QUERY_LIMITED_INFORMATION,
    };

    use super::{ConnectError, Link};
    use crate::rpc::Connection;

    pub fn pipe_name(sid: &str) -> String {
        format!(r"\\.\pipe\guilda-core-{sid}")
    }

    /// The string SID of the user a process runs as.
    fn process_user(process: HANDLE) -> std::io::Result<String> {
        unsafe {
            let mut token: HANDLE = std::ptr::null_mut();
            if OpenProcessToken(process, TOKEN_QUERY, &mut token) == 0 {
                return Err(std::io::Error::last_os_error());
            }
            // u64 elements: TOKEN_USER holds a pointer, so the buffer must be pointer-aligned.
            let mut buffer = vec![0u64; 64];
            let mut length = 0u32;
            let ok = GetTokenInformation(
                token,
                TokenUser,
                buffer.as_mut_ptr().cast(),
                (buffer.len() * 8) as u32,
                &mut length,
            );
            CloseHandle(token);
            if ok == 0 {
                return Err(std::io::Error::last_os_error());
            }
            let user = &*(buffer.as_ptr() as *const TOKEN_USER);
            let mut text: *mut u16 = std::ptr::null_mut();
            if ConvertSidToStringSidW(user.User.Sid, &mut text) == 0 {
                return Err(std::io::Error::last_os_error());
            }
            let len = (0..).take_while(|&i| *text.add(i) != 0).count();
            let sid = String::from_utf16_lossy(std::slice::from_raw_parts(text, len));
            LocalFree(text as HLOCAL);
            Ok(sid)
        }
    }

    pub fn current_user_sid() -> std::io::Result<String> {
        process_user(unsafe { GetCurrentProcess() })
    }

    /// Connect to the user's pipe and refuse it unless its server runs as this user.
    pub async fn connect_pipe() -> Result<Link, ConnectError> {
        let sid = current_user_sid()?;
        let name = pipe_name(&sid);
        let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
        let pipe = loop {
            match ClientOptions::new().open(&name) {
                Ok(pipe) => break pipe,
                Err(e)
                    if e.raw_os_error() == Some(ERROR_PIPE_BUSY as i32)
                        && tokio::time::Instant::now() < deadline =>
                {
                    tokio::time::sleep(Duration::from_millis(50)).await;
                }
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
                    return Err(ConnectError::NotRunning);
                }
                Err(e) => return Err(e.into()),
            }
        };
        let owner = unsafe {
            let mut pid = 0u32;
            if GetNamedPipeServerProcessId(pipe.as_raw_handle() as HANDLE, &mut pid) == 0 {
                return Err(std::io::Error::last_os_error().into());
            }
            let process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
            if process.is_null() {
                return Err(std::io::Error::last_os_error().into());
            }
            let owner = process_user(process);
            CloseHandle(process);
            owner?
        };
        if owner != sid {
            return Err(ConnectError::WrongOwner(name));
        }
        let (reader, writer) = tokio::io::split(pipe);
        let (connection, notifications, closed) = Connection::new(reader, writer);
        Ok(Link {
            connection,
            notifications,
            closed,
            child: None,
        })
    }
}
