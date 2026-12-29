///|
/// Cooperative cancellation token passed into handlers and attached to outbound calls.
/// Cancellation is strictly monotonic and idempotent: once cancelled, it stays cancelled.
pub struct CancelToken {
  mut cancelled : Bool
  mut reason : String?
  hooks : Array[() -> Unit]
}

///|
/// Create a fresh, uncancelled `CancelToken`.
pub fn CancelToken::new() -> CancelToken {
  { cancelled: false, reason: None, hooks: [], }
}

///|
/// Whether cancellation has been requested.
pub fn CancelToken::is_cancelled(self : CancelToken) -> Bool {
  self.cancelled
}

///|
/// Optional human-readable cancellation reason supplied when cancelling.
pub fn CancelToken::reason(self : CancelToken) -> String? {
  self.reason
}

///|
/// Transition this token to cancelled and invoke registered hooks once.
/// Subsequent calls are no-ops.
pub fn CancelToken::cancel(self : CancelToken, reason? : String) -> Unit {
  if self.cancelled {
    return
  }
  self.cancelled = true
  self.reason = reason
  for hook in self.hooks {
    hook()
  }
  self.hooks.clear()
}

///|
/// Register a callback invoked when the token is cancelled.
/// If already cancelled, the callback runs immediately.
pub fn CancelToken::on_cancel(self : CancelToken, hook : () -> Unit) -> Unit {
  if self.cancelled {
    hook()
  } else {
    self.hooks.push(hook)
  }
}

///|
/// Raise `Failed(request_cancelled)` if this token has been cancelled.
pub fn CancelToken::check(
  self : CancelToken,
  code~ : Int32 = request_cancelled,
) -> Unit raise Failed {
  if self.cancelled {
    fail(code, self.reason.unwrap_or("Request cancelled"))
  }
}

///|
/// Pluggable cancellation notification dialect unifying LSP (`$/cancelRequest`),
/// MCP (`notifications/cancelled`), ACP (`session/cancel`), and custom protocols.
#derive(Eq, Debug)
pub(all) struct CancelDialect {
  /// Notification method name, e.g. `"$/cancelRequest"`.
  method_name : String
  /// JSON object field holding the target request id, e.g. `"id"` or `"requestId"`.
  id_field : String
  /// Optional JSON object field holding a cancellation reason string.
  reason_field : String?
  /// Error code returned to the caller when an inbound call is cancelled.
  error_code : Int32
}

///|
/// LSP 3.17 cancellation dialect (`$/cancelRequest`, param `id`, error code `-32800`).
pub fn CancelDialect::lsp() -> CancelDialect {
  {
    method_name: "$/cancelRequest",
    id_field: "id",
    reason_field: None,
    error_code: request_cancelled,
  }
}

///|
/// MCP cancellation dialect (`notifications/cancelled`, params `requestId`/`reason`).
pub fn CancelDialect::mcp() -> CancelDialect {
  {
    method_name: "notifications/cancelled",
    id_field: "requestId",
    reason_field: Some("reason"),
    error_code: request_cancelled,
  }
}

///|
/// ACP cancellation dialect (`session/cancel`, param `sessionId`).
pub fn CancelDialect::acp() -> CancelDialect {
  {
    method_name: "session/cancel",
    id_field: "sessionId",
    reason_field: None,
    error_code: request_cancelled,
  }
}

///|
/// Construct a custom cancellation dialect for any upper-layer JSON-RPC protocol.
pub fn CancelDialect::custom(
  method_name : String,
  id_field~ : String = "id",
  reason_field? : String,
  error_code~ : Int32 = request_cancelled,
) -> CancelDialect {
  { method_name, id_field, reason_field, error_code, }
}

///|
/// Build the cancellation `Notice` message for `id` using this dialect.
pub fn CancelDialect::cancel_message(
  self : CancelDialect,
  id : Id,
  reason? : String,
) -> Message {
  let params : Map[String, Json] = Map([])
  params[self.id_field] = id.to_json()
  if (self.reason_field, reason) is (Some(field), Some(text)) {
    params[field] = Json::string(text)
  }
  Notice(name=self.method_name, params=Some(Json(params)))
}

///|
/// Inspect `message` and extract `(target_id, optional_reason)` if it matches
/// this cancellation dialect.
pub fn CancelDialect::match_cancel(
  self : CancelDialect,
  message : Message,
) -> (Id, String?)? {
  guard message is Notice(name~, params=Some(Object(fields))) &&
    name == self.method_name else {
    return None
  }
  guard fields.get(self.id_field).bind(id_of) is Some(id) else { return None }
  let reason = match self.reason_field {
    None => None
    Some(field) =>
      match fields.get(field) {
        Some(String(text)) => Some(text)
        _ => None
      }
  }
  Some((id, reason))
}

///|
/// Build a cancellation refusal `Failure` using this dialect's error code.
pub fn CancelDialect::failure(
  self : CancelDialect,
  reason? : String,
) -> Failure {
  {
    code: self.error_code,
    message: reason.unwrap_or("Request cancelled"),
    data: None,
  }
}

///|
pub extend CancelDialect with Eq::{not_equal, equal}

///|
pub extend CancelDialect with Debug::{to_repr}
