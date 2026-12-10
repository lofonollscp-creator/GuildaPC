// SPDX-License-Identifier: GPL-3.0-or-later
//! Drives the real daemon code (`src/guilda-core/tests/conformance_server.py`) through every protocol
//! conformance vector with this client. Valid requests are rebuilt with the `api` builders and must equal
//! the vector's request, so what the window sends is what the protocol expects. Needs Python with
//! guilda-core installed (`GUILDA_TEST_PYTHON`, else `python3`/`python` on PATH); in CI it must run,
//! elsewhere it is skipped when Python is missing.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::time::Duration;

use guilda_ui_client::api::{self, OpenOptions};
use guilda_ui_client::rpc::Connection;
use serde_json::{Value, json};
use tokio::sync::mpsc;

type Saved = HashMap<String, Value>;

fn core_folder() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../../guilda-core")
        .canonicalize()
        .expect("src/guilda-core")
}

fn vectors_folder() -> PathBuf {
    core_folder().join("protocol").join("conformance")
}

fn python() -> Option<String> {
    if let Ok(chosen) = std::env::var("GUILDA_TEST_PYTHON")
        && !chosen.is_empty()
    {
        return Some(chosen);
    }
    let names: &[&str] = if cfg!(windows) {
        &["python.exe"]
    } else {
        &["python3", "python"]
    };
    let path = std::env::var_os("PATH")?;
    std::env::split_paths(&path)
        .flat_map(|dir| names.iter().map(move |n| dir.join(n)))
        .find(|p| p.is_file())
        .map(|p| p.to_string_lossy().into_owned())
}

fn schema() -> Value {
    let text = std::fs::read_to_string(
        core_folder()
            .join("protocol")
            .join("guilda-core.schema.json"),
    )
    .unwrap();
    serde_json::from_str(&text).unwrap()
}

fn names(schema: &Value, key: &str) -> Vec<String> {
    let mut list: Vec<String> = schema[key]
        .as_array()
        .unwrap()
        .iter()
        .map(|v| v.as_str().unwrap().to_owned())
        .collect();
    list.sort();
    list
}

#[test]
fn the_window_forwards_every_notification_of_the_schema() {
    let mut ours: Vec<String> = api::NOTIFICATIONS.iter().map(|s| s.to_string()).collect();
    ours.sort();
    assert_eq!(ours, names(&schema(), "x-notifications"));
}

#[test]
fn the_window_makes_every_request_but_shutdown() {
    let mut ours: Vec<String> = api::REQUESTS.iter().map(|s| s.to_string()).collect();
    ours.push("shutdown".into());
    ours.sort();
    assert_eq!(ours, names(&schema(), "x-requests"));
}

// ------------------------------------------------------------------------------- the vector rules

fn substitute(node: &Value, saved: &Saved) -> Value {
    match node {
        Value::String(s) if s.starts_with("${") && s.ends_with('}') => saved
            .get(&s[2..s.len() - 1])
            .cloned()
            .unwrap_or_else(|| panic!("nothing saved as {s}")),
        Value::String(s) if s.starts_with("$fixture:") => {
            let path = vectors_folder()
                .join("fixtures")
                .join(&s["$fixture:".len()..]);
            Value::String(path.to_string_lossy().into_owned())
        }
        Value::Object(map) => Value::Object(
            map.iter()
                .map(|(k, v)| (k.clone(), substitute(v, saved)))
                .collect(),
        ),
        Value::Array(items) => Value::Array(items.iter().map(|v| substitute(v, saved)).collect()),
        other => other.clone(),
    }
}

/// Objects on the expected keys, lists and scalars exactly, "$any", "$save:name" and "${name}".
fn check(expected: &Value, actual: &Value, saved: &mut Saved, path: &str) -> Result<(), String> {
    if let Value::String(text) = expected {
        if text == "$any" {
            return Ok(());
        }
        if let Some(name) = text.strip_prefix("$save:") {
            saved.insert(name.to_owned(), actual.clone());
            return Ok(());
        }
    }
    let expected = substitute(expected, saved);
    match (&expected, actual) {
        (Value::Object(want), Value::Object(got)) => {
            for (key, item) in want {
                let Some(value) = got.get(key) else {
                    return Err(format!("{path}: missing '{key}' in {actual}"));
                };
                check(item, value, saved, &format!("{path}.{key}"))?;
            }
            Ok(())
        }
        (Value::Array(want), Value::Array(got)) => {
            if want.len() != got.len() {
                return Err(format!("{path}: {actual} != {expected}"));
            }
            for (i, (w, g)) in want.iter().zip(got).enumerate() {
                check(w, g, saved, &format!("{path}[{i}]"))?;
            }
            Ok(())
        }
        (want, got) if want == got => Ok(()),
        _ => Err(format!("{path}: {actual} != {expected}")),
    }
}

fn matches(expected: &Value, actual: &Value, saved: &mut Saved) -> bool {
    let mut trial = saved.clone();
    if check(expected, actual, &mut trial, "$").is_ok() {
        *saved = trial;
        true
    } else {
        false
    }
}

fn map_id(expected: &Value, ids: &HashMap<i64, i64>) -> Value {
    let mut copy = expected.clone();
    if let Some(id) = copy.get("id").and_then(Value::as_i64) {
        copy["id"] = json!(ids[&id]);
    }
    copy
}

fn text(params: &Value, key: &str) -> String {
    params[key]
        .as_str()
        .unwrap_or_else(|| panic!("{key} in {params}"))
        .to_owned()
}

/// The params the window's builders make for a vector request, or None for a method it does not make.
fn rebuild(method: &str, p: &Value) -> Option<Value> {
    let opt = |key: &str| p.get(key).and_then(Value::as_str);
    Some(match method {
        "initialize" => {
            api::initialize_params(&text(&p["client"], "name"), &text(&p["client"], "version"))
        }
        "session.open" => api::open_params(&OpenOptions {
            provider: opt("provider").map(str::to_owned),
            conversation_id: opt("conversation_id").map(str::to_owned),
            save: p.get("save").and_then(Value::as_bool),
        }),
        "session.close" => api::close_params(&text(p, "session_id")),
        "session.send" => {
            let files: Vec<String> = p
                .get("attachments")
                .and_then(Value::as_array)
                .map(|a| a.iter().map(|f| text(f, "path")).collect())
                .unwrap_or_default();
            api::send_params(&text(p, "session_id"), &text(p, "text"), &files)
                .expect("a valid send")
        }
        "turn.cancel" => api::cancel_params(&text(p, "turn_id")),
        "approval.respond" => {
            api::respond_params(&text(p, "approval_id"), p["approved"].as_bool().unwrap())
        }
        "history.list" => api::history_list_params(),
        "history.delete" => api::history_delete_params(opt("conversation_id")),
        "undo.list" => api::undo_list_params(&text(p, "scope")).expect("a valid scope"),
        "undo.apply" => {
            api::undo_apply_params(&text(p, "scope"), opt("id")).expect("a valid scope")
        }
        _ => return None,
    })
}

async fn next(incoming: &mut mpsc::UnboundedReceiver<Value>) -> Value {
    incoming
        .recv()
        .await
        .expect("the daemon closed the connection early")
}

async fn run(
    vector: &Value,
    connection: &std::sync::Arc<Connection>,
    incoming: &mut mpsc::UnboundedReceiver<Value>,
) {
    let mut saved = Saved::new();
    let mut ids: HashMap<i64, i64> = HashMap::new();
    let mut calls = Vec::new();
    let mut rebuilt = 0;
    for step in vector["steps"].as_array().unwrap() {
        if let Some(client) = step.get("client") {
            let message = substitute(client, &saved);
            let method = text(&message, "method");
            let params = message.get("params").cloned().unwrap_or_else(|| json!({}));
            let built = if step.get("invalid").is_none() {
                rebuild(&method, &params)
            } else {
                None
            };
            let params = match built {
                Some(built) => {
                    assert_eq!(
                        built, params,
                        "{method}: the window would send something else"
                    );
                    rebuilt += 1;
                    built
                }
                None => params,
            };
            match message.get("id").and_then(Value::as_i64) {
                Some(vector_id) => {
                    ids.insert(vector_id, connection.peek_next_id());
                    // Errors are checked against the vector through the raw message.
                    calls.push(
                        connection
                            .begin(&method, params)
                            .await
                            .expect("request written"),
                    );
                }
                None => connection.notify(&method, params).await.unwrap(),
            }
        } else if let Some(raw) = step.get("client_raw") {
            connection
                .send_raw(format!("{}\n", raw.as_str().unwrap()).as_bytes())
                .await
                .unwrap();
        } else if let Some(expected) = step.get("server") {
            let actual = next(incoming).await;
            if let Err(e) = check(&map_id(expected, &ids), &actual, &mut saved, "$") {
                panic!("{e}");
            }
        } else {
            let mut pending: Vec<Value> = step["server_unordered"]
                .as_array()
                .unwrap()
                .iter()
                .map(|e| map_id(e, &ids))
                .collect();
            while !pending.is_empty() {
                let actual = next(incoming).await;
                let found = pending.iter().position(|e| matches(e, &actual, &mut saved));
                let index = found.unwrap_or_else(|| panic!("unexpected {actual}"));
                pending.remove(index);
            }
        }
    }
    for call in calls {
        let _ = call.await.expect("every call is answered");
    }
    assert!(rebuilt > 0, "no request went through the window's builders");
    if let Ok(extra) = incoming.try_recv() {
        panic!("unexpected extra message {extra}");
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn every_vector_against_the_real_daemon() {
    let in_ci = std::env::var("CI").as_deref() == Ok("true");
    let Some(python) = python() else {
        assert!(
            !in_ci,
            "CI must run the conformance vectors: Python not found"
        );
        eprintln!("skipped: Python with guilda-core is not available");
        return;
    };
    let mut files: Vec<PathBuf> = std::fs::read_dir(vectors_folder())
        .unwrap()
        .map(|e| e.unwrap().path())
        .filter(|p| p.extension().is_some_and(|x| x == "json"))
        .collect();
    files.sort();
    assert!(files.len() >= 7, "expected the protocol 1.1 vectors");
    for file in files {
        let name = file.file_name().unwrap().to_string_lossy().into_owned();
        let vector: Value = serde_json::from_str(&std::fs::read_to_string(&file).unwrap()).unwrap();
        let mut command = tokio::process::Command::new(&python);
        command
            .current_dir(core_folder())
            .args(["-m", "tests.conformance_server"])
            .arg(Path::new("protocol").join("conformance").join(&name))
            .stdin(std::process::Stdio::piped())
            .stdout(std::process::Stdio::piped())
            .stderr(std::process::Stdio::inherit())
            .kill_on_drop(true);
        let mut child = command.spawn().expect("start the conformance server");
        let (tap, mut incoming) = mpsc::unbounded_channel();
        let stdout = child.stdout.take().unwrap();
        let stdin = child.stdin.take().unwrap();
        let (connection, _notifications, _closed) = Connection::with_tap(stdout, stdin, Some(tap));
        tokio::time::timeout(
            Duration::from_secs(30),
            run(&vector, &connection, &mut incoming),
        )
        .await
        .unwrap_or_else(|_| panic!("{name}: timed out"));
        drop(connection);
        let _ = child.kill().await;
        eprintln!("{name}: ok");
    }
}
