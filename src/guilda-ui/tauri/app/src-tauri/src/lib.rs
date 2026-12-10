// SPDX-License-Identifier: GPL-3.0-or-later
//! The Tauri chat window (ADR-0015). This process owns the connection to guilda-core; the webview only
//! gets the narrow commands below and the forwarded notifications (`guilda://notification`), with no
//! file system, shell or opener access. Files are attached only if this process saw the user choose them
//! (picker, drop, `--ask`): see `guilda_ui_client::grants`.

use std::sync::{Arc, Mutex};

use guilda_ui_client::api::{self, OpenOptions};
use guilda_ui_client::grants::{Grants, asked_paths};
use guilda_ui_client::rpc::{Connection, Error};
use guilda_ui_client::transport;
use serde::Serialize;
use serde_json::{Value, json};
use tauri::{AppHandle, DragDropEvent, Emitter, Manager, State, UserAttentionType, WindowEvent};
use tauri_plugin_dialog::DialogExt;

const NOTIFICATION_EVENT: &str = "guilda://notification";
const CLOSED_EVENT: &str = "guilda://closed";
const FILES_EVENT: &str = "guilda://files";

/// What a command error looks like to the webview.
#[derive(Debug, Serialize)]
struct CommandError {
    code: Option<i64>,
    message: String,
    data: Option<Value>,
}

impl From<Error> for CommandError {
    fn from(error: Error) -> Self {
        match error {
            Error::Rpc {
                code,
                message,
                data,
            } => Self {
                code: Some(code),
                message,
                data,
            },
            Error::Disconnected(_) => Self {
                code: None,
                message: error.to_string(),
                data: None,
            },
        }
    }
}

impl From<transport::ConnectError> for CommandError {
    fn from(error: transport::ConnectError) -> Self {
        Self {
            code: None,
            message: error.to_string(),
            data: None,
        }
    }
}

type Reply = Result<Value, CommandError>;

/// Files the user chose (now attachable) and folders (offered as text: the daemon reads files only).
#[derive(Debug, Default, Clone, Serialize)]
struct Offer {
    paths: Vec<String>,
    folders: Vec<String>,
}

impl Offer {
    fn is_empty(&self) -> bool {
        self.paths.is_empty() && self.folders.is_empty()
    }
}

#[derive(Default)]
struct Core {
    connection: tokio::sync::Mutex<Option<Arc<Connection>>>,
    info: Mutex<Option<Value>>,
    child: Mutex<Option<tokio::process::Child>>,
    grants: Mutex<Grants>,
    /// Files and folders from `--ask` waiting for the webview to take them.
    asked: Mutex<Offer>,
}

impl Core {
    async fn connection(&self) -> Result<Arc<Connection>, CommandError> {
        match self.connection.lock().await.as_ref() {
            Some(c) if !c.is_closed() => Ok(c.clone()),
            _ => Err(Error::Disconnected(None).into()),
        }
    }
}

async fn open_link() -> Result<transport::Link, transport::ConnectError> {
    #[cfg(windows)]
    {
        transport::connect_pipe().await
    }
    #[cfg(not(windows))]
    {
        // The Linux edition has no tray shell yet: the window runs the daemon itself.
        let python = std::env::var("GUILDA_PYTHON").unwrap_or_else(|_| "python3".into());
        transport::spawn(transport::stdio_command(&python))
    }
}

/// Connect (once) and return the daemon's `initialize` answer.
#[tauri::command]
async fn connect(app: AppHandle, core: State<'_, Core>) -> Reply {
    let mut slot = core.connection.lock().await;
    if let Some(c) = slot.as_ref()
        && !c.is_closed()
        && let Some(info) = core.info.lock().expect("info lock").clone()
    {
        return Ok(info);
    }
    let link = open_link().await?;
    let info = api::initialize(&link.connection, env!("CARGO_PKG_VERSION")).await?;
    *slot = Some(link.connection.clone());
    *core.info.lock().expect("info lock") = Some(info.clone());
    *core.child.lock().expect("child lock") = link.child;
    let mut notifications = link.notifications;
    let closed = link.closed;
    let forward = app.clone();
    tauri::async_runtime::spawn(async move {
        while let Some(n) = notifications.recv().await {
            if !api::forwarded(&n.method) {
                continue;
            }
            if n.method == "approval.requested"
                && let Some(window) = forward.get_webview_window("main")
            {
                // The shell does not toast for this window's approvals: flash the taskbar button instead.
                let _ = window.request_user_attention(Some(UserAttentionType::Informational));
            }
            let _ = forward.emit(
                NOTIFICATION_EVENT,
                json!({"method": n.method, "params": n.params}),
            );
        }
        let reason = closed.await.ok().flatten();
        let _ = forward.emit(CLOSED_EVENT, json!({"reason": reason}));
    });
    Ok(info)
}

#[tauri::command]
async fn session_open(core: State<'_, Core>, options: OpenOptions) -> Reply {
    Ok(api::open_session(&*core.connection().await?, &options).await?)
}

#[tauri::command]
async fn session_close(core: State<'_, Core>, session_id: String) -> Reply {
    Ok(api::close_session(&*core.connection().await?, &session_id).await?)
}

#[tauri::command]
async fn session_send(
    core: State<'_, Core>,
    session_id: String,
    text: String,
    attachments: Vec<String>,
) -> Reply {
    if let Some(path) = core
        .grants
        .lock()
        .expect("grants lock")
        .first_refused(&attachments)
    {
        return Err(CommandError {
            code: None,
            message:
                "Attach files with the button, by dropping them on the window or from Explorer."
                    .into(),
            data: Some(json!({"path": path, "reason": "not_chosen"})),
        });
    }
    Ok(api::send(&*core.connection().await?, &session_id, &text, &attachments).await?)
}

#[tauri::command]
async fn turn_cancel(core: State<'_, Core>, turn_id: String) -> Reply {
    Ok(api::cancel(&*core.connection().await?, &turn_id).await?)
}

#[tauri::command]
async fn approval_respond(core: State<'_, Core>, approval_id: String, approved: bool) -> Reply {
    Ok(api::respond(&*core.connection().await?, &approval_id, approved).await?)
}

#[tauri::command]
async fn history_list(core: State<'_, Core>) -> Reply {
    Ok(api::history_list(&*core.connection().await?).await?)
}

/// Undo the latest change of a scope ("user" or "system"; the client checks it).
#[tauri::command]
async fn undo_apply(core: State<'_, Core>, scope: String) -> Reply {
    Ok(api::undo_apply(&*core.connection().await?, &scope, None).await?)
}

#[tauri::command]
async fn history_delete(core: State<'_, Core>, conversation_id: Option<String>) -> Reply {
    Ok(api::history_delete(&*core.connection().await?, conversation_id.as_deref()).await?)
}

/// Let the user pick files; they become attachable. Returns the chosen paths (empty if cancelled).
#[tauri::command]
async fn pick_files(app: AppHandle, core: State<'_, Core>) -> Result<Vec<String>, CommandError> {
    let (tx, rx) = tokio::sync::oneshot::channel();
    app.dialog()
        .file()
        .set_title("Attach files")
        .pick_files(move |files| {
            let _ = tx.send(files);
        });
    let chosen = rx.await.ok().flatten().unwrap_or_default();
    let paths = chosen
        .into_iter()
        .filter_map(|f| f.into_path().ok())
        .map(|p| p.to_string_lossy().into_owned());
    Ok(core.grants.lock().expect("grants lock").grant(paths))
}

/// What Explorer's "Ask Guilda" passed at start-up (taken once).
#[tauri::command]
fn take_asked(core: State<'_, Core>) -> Offer {
    std::mem::take(&mut *core.asked.lock().expect("asked lock"))
}

/// Grant the files among `paths` and keep the folders apart.
fn sort_out(core: &Core, paths: Vec<String>) -> Offer {
    let (folders, files): (Vec<String>, Vec<String>) = paths
        .into_iter()
        .partition(|p| std::path::Path::new(p).is_dir());
    let paths = core.grants.lock().expect("grants lock").grant(files);
    Offer { paths, folders }
}

fn grant_and_offer(app: &AppHandle, paths: Vec<String>) {
    let offer = sort_out(&app.state::<Core>(), paths);
    if !offer.is_empty() {
        let _ = app.emit(FILES_EVENT, offer);
    }
}

pub fn run() {
    tauri::Builder::default()
        // A second launch (Explorer's "Ask Guilda" while the window is open) hands its files to this one.
        .plugin(tauri_plugin_single_instance::init(|app, argv, _cwd| {
            grant_and_offer(app, asked_paths(argv));
            if let Some(window) = app.get_webview_window("main") {
                let _ = window.unminimize();
                let _ = window.set_focus();
            }
        }))
        .plugin(tauri_plugin_dialog::init())
        .manage(Core::default())
        .setup(|app| {
            let core = app.state::<Core>();
            let offer = sort_out(&core, asked_paths(std::env::args().skip(1)));
            *core.asked.lock().expect("asked lock") = offer;
            Ok(())
        })
        .on_window_event(|window, event| {
            if let WindowEvent::DragDrop(DragDropEvent::Drop { paths, .. }) = event {
                let paths = paths
                    .iter()
                    .map(|p| p.to_string_lossy().into_owned())
                    .collect();
                grant_and_offer(window.app_handle(), paths);
            }
        })
        .invoke_handler(tauri::generate_handler![
            connect,
            session_open,
            session_close,
            session_send,
            turn_cancel,
            approval_respond,
            history_list,
            history_delete,
            undo_apply,
            pick_files,
            take_asked,
        ])
        .run(tauri::generate_context!())
        .expect("error while running the Guilda chat window");
}
