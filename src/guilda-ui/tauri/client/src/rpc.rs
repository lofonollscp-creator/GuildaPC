// SPDX-License-Identifier: GPL-3.0-or-later
//! JSON-RPC 2.0 over NDJSON (protocol v1, `src/guilda-core/protocol/README.md`).

use std::collections::HashMap;
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::{Arc, Mutex};

use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt, AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, BufReader};
use tokio::sync::{mpsc, oneshot};

/// The longest line either side may send (the daemon enforces the same limit).
pub const MAX_LINE: usize = 1024 * 1024;

pub mod codes {
    pub const UNKNOWN_SESSION: i64 = -32001;
    pub const BUSY: i64 = -32002;
    pub const PROVIDER: i64 = -32003;
    pub const PRIVSVC: i64 = -32004;
    pub const NOT_FOUND: i64 = -32005;
    pub const NOT_INITIALIZED: i64 = -32006;
    pub const UNSUPPORTED_PROTOCOL: i64 = -32007;
    pub const ATTACHMENT_REFUSED: i64 = -32008;
}

#[derive(Debug, thiserror::Error, Clone, PartialEq)]
pub enum Error {
    /// The daemon answered with a JSON-RPC error.
    #[error("{message}")]
    Rpc {
        code: i64,
        message: String,
        data: Option<Value>,
    },
    /// The connection is closed (or closed while waiting); the reason, if any.
    #[error("guilda-core is not connected{}", .0.as_ref().map(|r| format!(": {r}")).unwrap_or_default())]
    Disconnected(Option<String>),
}

impl Error {
    pub fn code(&self) -> Option<i64> {
        match self {
            Error::Rpc { code, .. } => Some(*code),
            Error::Disconnected(_) => None,
        }
    }
}

/// A notification from the daemon: its method and params.
#[derive(Debug, Clone, PartialEq)]
pub struct Notification {
    pub method: String,
    pub params: Value,
}

type Pending = Arc<Mutex<Option<HashMap<i64, oneshot::Sender<Result<Value, Error>>>>>>;

/// One connection. Calls may run concurrently; notifications go to the receiver returned by `new`.
pub struct Connection {
    writer: tokio::sync::Mutex<Box<dyn AsyncWrite + Send + Unpin>>,
    pending: Pending,
    next_id: AtomicI64,
}

impl Connection {
    /// Start reading `reader` in a task. The receiver yields notifications, then `None` once the
    /// connection closes; `closed` resolves with the reason (None for a clean end of stream).
    pub fn new<R, W>(
        reader: R,
        writer: W,
    ) -> (
        Arc<Self>,
        mpsc::UnboundedReceiver<Notification>,
        oneshot::Receiver<Option<String>>,
    )
    where
        R: AsyncRead + Send + Unpin + 'static,
        W: AsyncWrite + Send + Unpin + 'static,
    {
        Self::with_tap(reader, writer, None)
    }

    /// As `new`, and every message read is also sent, as is, to `tap` (the conformance runner).
    pub fn with_tap<R, W>(
        reader: R,
        writer: W,
        tap: Option<mpsc::UnboundedSender<Value>>,
    ) -> (
        Arc<Self>,
        mpsc::UnboundedReceiver<Notification>,
        oneshot::Receiver<Option<String>>,
    )
    where
        R: AsyncRead + Send + Unpin + 'static,
        W: AsyncWrite + Send + Unpin + 'static,
    {
        let pending: Pending = Arc::new(Mutex::new(Some(HashMap::new())));
        let (notify, notifications) = mpsc::unbounded_channel();
        let (closed_tx, closed) = oneshot::channel();
        let connection = Arc::new(Self {
            writer: tokio::sync::Mutex::new(Box::new(writer)),
            pending: pending.clone(),
            next_id: AtomicI64::new(1),
        });
        tokio::spawn(async move {
            let reason = read_loop(reader, &pending, &notify, tap.as_ref()).await;
            let waiting = pending
                .lock()
                .expect("pending lock")
                .take()
                .unwrap_or_default();
            for (_, sender) in waiting {
                let _ = sender.send(Err(Error::Disconnected(reason.clone())));
            }
            let _ = closed_tx.send(reason);
        });
        (connection, notifications, closed)
    }

    pub fn is_closed(&self) -> bool {
        self.pending.lock().expect("pending lock").is_none()
    }

    /// The id the next call will use (the conformance runner maps vector ids with it).
    pub fn peek_next_id(&self) -> i64 {
        self.next_id.load(Ordering::SeqCst)
    }

    pub async fn call(&self, method: &str, params: Value) -> Result<Value, Error> {
        self.begin(method, params)
            .await?
            .await
            .unwrap_or(Err(Error::Disconnected(None)))
    }

    /// Send a request and return the receiver of its answer, once the request is written: callers that
    /// must keep requests in order (the conformance runner) await this, then the answer later.
    pub async fn begin(
        &self,
        method: &str,
        params: Value,
    ) -> Result<oneshot::Receiver<Result<Value, Error>>, Error> {
        let id = self.next_id.fetch_add(1, Ordering::SeqCst);
        let (tx, rx) = oneshot::channel();
        match self.pending.lock().expect("pending lock").as_mut() {
            Some(map) => map.insert(id, tx),
            None => return Err(Error::Disconnected(None)),
        };
        let message = json!({"jsonrpc": "2.0", "id": id, "method": method, "params": params});
        if let Err(err) = self.write(&message).await {
            if let Some(map) = self.pending.lock().expect("pending lock").as_mut() {
                map.remove(&id);
            }
            return Err(err);
        }
        Ok(rx)
    }

    pub async fn notify(&self, method: &str, params: Value) -> Result<(), Error> {
        self.write(&json!({"jsonrpc": "2.0", "method": method, "params": params}))
            .await
    }

    /// Send a line as is (tests use it for malformed input).
    pub async fn send_raw(&self, line: &[u8]) -> Result<(), Error> {
        let mut writer = self.writer.lock().await;
        let result = async {
            writer.write_all(line).await?;
            writer.flush().await
        }
        .await;
        result.map_err(|e| Error::Disconnected(Some(e.to_string())))
    }

    async fn write(&self, message: &Value) -> Result<(), Error> {
        if self.is_closed() {
            return Err(Error::Disconnected(None));
        }
        let mut line = serde_json::to_vec(message).expect("a Value always serialises");
        if line.len() >= MAX_LINE {
            return Err(Error::Rpc {
                code: -32602,
                message: "request too large".into(),
                data: None,
            });
        }
        line.push(b'\n');
        self.send_raw(&line).await
    }
}

async fn read_loop<R: AsyncRead + Unpin>(
    reader: R,
    pending: &Pending,
    notify: &mpsc::UnboundedSender<Notification>,
    tap: Option<&mpsc::UnboundedSender<Value>>,
) -> Option<String> {
    let mut reader = BufReader::new(reader);
    let mut line = Vec::new();
    loop {
        line.clear();
        let read = (&mut reader)
            .take(MAX_LINE as u64 + 1)
            .read_until(b'\n', &mut line)
            .await;
        match read {
            Err(e) => return Some(e.to_string()),
            Ok(0) => return None,
            Ok(_) if line.len() > MAX_LINE => return Some("message too long".into()),
            Ok(_) if line.last() != Some(&b'\n') => {
                return Some("the stream ended inside a message".into());
            }
            Ok(_) => {}
        }
        let message: Value = match serde_json::from_slice(&line) {
            Ok(Value::Object(map)) => Value::Object(map),
            Ok(_) => return Some("a message that is not a JSON object".into()),
            Err(e) => return Some(format!("invalid JSON: {e}")),
        };
        if let Some(tap) = tap {
            let _ = tap.send(message.clone());
        }
        if let Some(method) = message.get("method").and_then(Value::as_str) {
            if message.get("id").is_none() {
                let params = message.get("params").cloned().unwrap_or_else(|| json!({}));
                let _ = notify.send(Notification {
                    method: method.to_owned(),
                    params,
                });
            }
            continue; // the daemon sends no requests to clients
        }
        let Some(id) = message.get("id").and_then(Value::as_i64) else {
            continue; // an error without an id (parse error on our side) is not addressed to a call
        };
        let sender = pending
            .lock()
            .expect("pending lock")
            .as_mut()
            .and_then(|m| m.remove(&id));
        if let Some(sender) = sender {
            let _ = sender.send(answer(&message));
        }
    }
}

fn answer(message: &Value) -> Result<Value, Error> {
    if let Some(error) = message.get("error") {
        return Err(Error::Rpc {
            code: error.get("code").and_then(Value::as_i64).unwrap_or(-32603),
            message: error
                .get("message")
                .and_then(Value::as_str)
                .unwrap_or("unknown error")
                .to_owned(),
            data: error.get("data").cloned(),
        });
    }
    Ok(message.get("result").cloned().unwrap_or(Value::Null))
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader, DuplexStream, duplex};

    type Pair = (
        Arc<Connection>,
        mpsc::UnboundedReceiver<Notification>,
        oneshot::Receiver<Option<String>>,
        BufReader<DuplexStream>,
        DuplexStream,
    );

    /// A connection whose far end the test plays: it reads what the connection writes and writes what
    /// the connection reads, through two one-way pipes.
    fn pair() -> Pair {
        let (incoming, far_w) = duplex(4 * MAX_LINE);
        let (outgoing, far_r) = duplex(4 * MAX_LINE);
        let (c, n, closed) = Connection::new(incoming, outgoing);
        (c, n, closed, BufReader::new(far_r), far_w)
    }

    async fn read_message(far: &mut BufReader<DuplexStream>) -> Value {
        let mut line = String::new();
        far.read_line(&mut line).await.unwrap();
        serde_json::from_str(&line).unwrap()
    }

    #[tokio::test]
    async fn answers_and_errors_reach_their_calls() {
        let (c, _n, _closed, mut far_r, mut far_w) = pair();
        let call = tokio::spawn({
            let c = c.clone();
            async move { c.call("history.list", json!({})).await }
        });
        let request = read_message(&mut far_r).await;
        assert_eq!(request["method"], "history.list");
        let id = request["id"].as_i64().unwrap();
        far_w
            .write_all(
                format!("{{\"jsonrpc\":\"2.0\",\"id\":{id},\"result\":{{\"items\":[]}}}}\n")
                    .as_bytes(),
            )
            .await
            .unwrap();
        assert_eq!(call.await.unwrap().unwrap(), json!({"items": []}));

        let call = tokio::spawn({
            let c = c.clone();
            async move { c.call("session.send", json!({})).await }
        });
        let id = read_message(&mut far_r).await["id"].as_i64().unwrap();
        let error = json!({"jsonrpc": "2.0", "id": id, "error": {"code": -32008, "message": "no", "data": {"reason": "binary"}}});
        far_w
            .write_all(format!("{error}\n").as_bytes())
            .await
            .unwrap();
        let err = call.await.unwrap().unwrap_err();
        assert_eq!(err.code(), Some(codes::ATTACHMENT_REFUSED));
        assert!(matches!(err, Error::Rpc { data: Some(_), .. }));
    }

    #[tokio::test]
    async fn notifications_are_delivered_and_a_close_fails_pending_calls() {
        let (c, mut n, closed, mut far_r, mut far_w) = pair();
        far_w
            .write_all(
                b"{\"jsonrpc\":\"2.0\",\"method\":\"turn.text\",\"params\":{\"text\":\"hi\"}}\n",
            )
            .await
            .unwrap();
        let note = n.recv().await.unwrap();
        assert_eq!(
            (note.method.as_str(), note.params["text"].as_str()),
            ("turn.text", Some("hi"))
        );

        let call = tokio::spawn({
            let c = c.clone();
            async move { c.call("history.list", json!({})).await }
        });
        let _ = read_message(&mut far_r).await;
        drop(far_w);
        assert!(matches!(call.await.unwrap(), Err(Error::Disconnected(_))));
        assert_eq!(closed.await.unwrap(), None);
        assert!(c.is_closed());
        assert!(matches!(
            c.call("history.list", json!({})).await,
            Err(Error::Disconnected(None))
        ));
    }

    #[tokio::test]
    async fn a_too_long_or_broken_line_closes_the_connection() {
        let (_c, _n, closed, _far_r, mut far_w) = pair();
        far_w.write_all(&vec![b'a'; MAX_LINE + 10]).await.unwrap();
        assert_eq!(closed.await.unwrap().as_deref(), Some("message too long"));

        let (_c, _n, closed, _far_r, mut far_w) = pair();
        far_w.write_all(b"[1,2]\n").await.unwrap();
        assert_eq!(
            closed.await.unwrap().as_deref(),
            Some("a message that is not a JSON object")
        );

        let (_c, _n, closed, _far_r, mut far_w) = pair();
        far_w.write_all(b"{\"jsonrpc\":").await.unwrap();
        drop(far_w);
        assert_eq!(
            closed.await.unwrap().as_deref(),
            Some("the stream ended inside a message")
        );
    }

    #[tokio::test]
    async fn a_request_too_large_is_refused_before_sending() {
        let (c, _n, _closed, _far_r, _far_w) = pair();
        let err = c
            .call("session.send", json!({"text": "x".repeat(MAX_LINE)}))
            .await
            .unwrap_err();
        assert_eq!(err.code(), Some(-32602));
    }
}
