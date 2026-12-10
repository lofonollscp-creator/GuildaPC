// SPDX-License-Identifier: GPL-3.0-or-later
//! The narrow set of calls the chat window may make. The webview never sends raw JSON-RPC: each Tauri
//! command maps to one function here, with its parameters checked before they leave the process.
//!
//! Every call is split into a pure `*_params` builder and the async call, so the conformance runner
//! (`tests/conformance.rs`) can check that the window sends exactly the vectors' requests.

use serde::Deserialize;
use serde_json::{Map, Value, json};

use crate::rpc::{Connection, Error};

pub const PROTOCOL: i64 = 1;
pub const CLIENT_NAME: &str = "guilda-tauri";
/// Protocol 1.1: at most this many files per message (the daemon enforces it too).
pub const MAX_ATTACHMENTS: usize = 10;

/// Notifications forwarded to the webview; anything else the daemon sends is dropped.
pub const NOTIFICATIONS: &[&str] = &[
    "turn.text",
    "turn.provider_switched",
    "turn.tool_started",
    "turn.tool_finished",
    "approval.requested",
    "approval.closed",
    "turn.completed",
    "turn.failed",
];

/// The requests this window makes (`shutdown` belongs to the tray shell, which owns the daemon).
pub const REQUESTS: &[&str] = &[
    "initialize",
    "session.open",
    "session.close",
    "session.send",
    "turn.cancel",
    "approval.respond",
    "history.list",
    "history.delete",
    "undo.list",
    "undo.apply",
];

pub fn forwarded(method: &str) -> bool {
    NOTIFICATIONS.contains(&method)
}

/// What a session.open may ask for.
#[derive(Debug, Default, Clone, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct OpenOptions {
    pub provider: Option<String>,
    pub conversation_id: Option<String>,
    pub save: Option<bool>,
}

fn invalid(message: &str) -> Error {
    Error::Rpc {
        code: -32602,
        message: message.to_owned(),
        data: None,
    }
}

fn scope(value: &str) -> Result<&str, Error> {
    match value {
        "user" | "system" => Ok(value),
        _ => Err(invalid("scope must be 'user' or 'system'")),
    }
}

// ------------------------------------------------------------------------------------- builders

pub fn initialize_params(name: &str, version: &str) -> Value {
    json!({"protocol": PROTOCOL, "client": {"name": name, "version": version}})
}

pub fn open_params(options: &OpenOptions) -> Value {
    let mut params = Map::new();
    if let Some(provider) = &options.provider {
        params.insert("provider".into(), provider.as_str().into());
    }
    if let Some(id) = &options.conversation_id {
        params.insert("conversation_id".into(), id.as_str().into());
    }
    if let Some(save) = options.save {
        params.insert("save".into(), save.into());
    }
    Value::Object(params)
}

pub fn close_params(session_id: &str) -> Value {
    json!({"session_id": session_id})
}

/// `attachments` are absolute paths (protocol 1.1); the key is left out when there are none.
pub fn send_params(session_id: &str, text: &str, attachments: &[String]) -> Result<Value, Error> {
    if text.trim().is_empty() {
        return Err(invalid("the message is empty"));
    }
    if attachments.len() > MAX_ATTACHMENTS {
        return Err(invalid("too many files: at most 10 per message"));
    }
    let mut params = json!({"session_id": session_id, "text": text});
    if !attachments.is_empty() {
        params["attachments"] = attachments.iter().map(|p| json!({"path": p})).collect();
    }
    Ok(params)
}

pub fn cancel_params(turn_id: &str) -> Value {
    json!({"turn_id": turn_id})
}

pub fn respond_params(approval_id: &str, approved: bool) -> Value {
    json!({"approval_id": approval_id, "approved": approved})
}

pub fn history_list_params() -> Value {
    json!({})
}

/// One conversation, or all of them with `None`.
pub fn history_delete_params(conversation_id: Option<&str>) -> Value {
    match conversation_id {
        Some(id) => json!({"conversation_id": id}),
        None => json!({"all": true}),
    }
}

pub fn undo_list_params(scope_name: &str) -> Result<Value, Error> {
    Ok(json!({"scope": scope(scope_name)?}))
}

pub fn undo_apply_params(scope_name: &str, id: Option<&str>) -> Result<Value, Error> {
    let mut params = json!({"scope": scope(scope_name)?});
    if let Some(id) = id {
        params["id"] = id.into();
    }
    Ok(params)
}

// ---------------------------------------------------------------------------------------- calls

pub async fn initialize(c: &Connection, client_version: &str) -> Result<Value, Error> {
    c.call("initialize", initialize_params(CLIENT_NAME, client_version))
        .await
}

pub async fn open_session(c: &Connection, options: &OpenOptions) -> Result<Value, Error> {
    c.call("session.open", open_params(options)).await
}

pub async fn close_session(c: &Connection, session_id: &str) -> Result<Value, Error> {
    c.call("session.close", close_params(session_id)).await
}

pub async fn send(
    c: &Connection,
    session_id: &str,
    text: &str,
    attachments: &[String],
) -> Result<Value, Error> {
    c.call("session.send", send_params(session_id, text, attachments)?)
        .await
}

pub async fn cancel(c: &Connection, turn_id: &str) -> Result<Value, Error> {
    c.call("turn.cancel", cancel_params(turn_id)).await
}

pub async fn respond(c: &Connection, approval_id: &str, approved: bool) -> Result<Value, Error> {
    c.call("approval.respond", respond_params(approval_id, approved))
        .await
}

pub async fn history_list(c: &Connection) -> Result<Value, Error> {
    c.call("history.list", history_list_params()).await
}

pub async fn history_delete(c: &Connection, conversation_id: Option<&str>) -> Result<Value, Error> {
    c.call("history.delete", history_delete_params(conversation_id))
        .await
}

pub async fn undo_list(c: &Connection, scope_name: &str) -> Result<Value, Error> {
    c.call("undo.list", undo_list_params(scope_name)?).await
}

pub async fn undo_apply(
    c: &Connection,
    scope_name: &str,
    id: Option<&str>,
) -> Result<Value, Error> {
    c.call("undo.apply", undo_apply_params(scope_name, id)?)
        .await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn send_refuses_empty_text_and_too_many_files() {
        assert_eq!(
            send_params("s", "  ", &[]).unwrap_err().code(),
            Some(-32602)
        );
        let many: Vec<String> = (0..11).map(|i| format!("C:\\f{i}.txt")).collect();
        assert_eq!(
            send_params("s", "hi", &many).unwrap_err().code(),
            Some(-32602)
        );
        assert_eq!(
            send_params("s", "hi", &[]).unwrap(),
            json!({"session_id": "s", "text": "hi"})
        );
    }

    #[test]
    fn scope_is_checked() {
        assert!(undo_list_params("machine").is_err());
        assert_eq!(
            undo_apply_params("user", Some("7")).unwrap(),
            json!({"scope": "user", "id": "7"})
        );
    }

    #[test]
    fn only_known_notifications_are_forwarded() {
        assert!(forwarded("turn.text"));
        assert!(!forwarded("debug.dump"));
    }

    #[test]
    fn open_leaves_out_what_is_not_asked() {
        assert_eq!(open_params(&OpenOptions::default()), json!({}));
        let options = OpenOptions {
            save: Some(false),
            ..Default::default()
        };
        assert_eq!(open_params(&options), json!({"save": false}));
    }
}
