///|
/// Event emitted by the pure Sans-I/O `Session` state machine when feeding wire text.
#derive(Eq, Debug)
pub(all) enum SessionEvent {
  /// Inbound request requiring a response via `Session::complete_inbound`.
  InboundCall(id~ : Id, name~ : String, params~ : Json?)
  /// Inbound notification (no response expected).
  InboundNotice(name~ : String, params~ : Json?)
  /// Matched successful response for an outbound call.
  OutboundReply(id~ : Id, name~ : String, result~ : Json)
  /// Matched error response for an outbound call.
  OutboundRefusal(id~ : Id, name~ : String, failure~ : Failure)
  /// Outbound call that exceeded its deadline.
  OutboundTimeout(id~ : Id, name~ : String, limit~ : Int32)
  /// Immediate protocol-level refusal ready to send back (parse/invalid/busy/batch errors).
  SendMessage(Message)
  /// Duplicate inbound request id rejected with `-32600 Invalid Request`.
  DuplicateInbound(id~ : Id)
}

///|
priv struct PendingOut {
  name : String
  deadline_ms : Int64?
  limit_ms : Int32?
}

///|
/// Pure Sans-I/O bidirectional JSON-RPC 2.0 session correlation engine.
/// Zero async runtime, zero ambient clock: callers supply explicit `now_ms`.
struct Session {
  limits : Limits
  mut next_id : Int64
  outbound : Map[String, PendingOut]
  inbound : Map[String, String]
}

///|
/// Create a new Sans-I/O `Session` bounded by `limits`.
pub fn Session::new(limits~ : Limits = Limits::new()) -> Session {
  { limits, next_id: 0, outbound: {}, inbound: {}, }
}

///|
/// Number of currently awaiting outbound calls.
pub fn Session::in_flight_outbound(self : Session) -> Int32 {
  self.outbound.length()
}

///|
/// Number of currently executing inbound calls.
pub fn Session::in_flight_inbound(self : Session) -> Int32 {
  self.inbound.length()
}

///|
/// Allocate an outbound `Call` message and register it in the pending table.
/// Raises `Failed` with `server_busy` (`-32000`) when `max_in_flight_outbound` is reached.
pub fn Session::send_call(
  self : Session,
  name : String,
  params? : Json,
  now_ms~ : Int64 = 0L,
  timeout_ms~ : Int32? = self.limits.timeout_ms,
) -> (Id, Message) raise Failed {
  if self.outbound.length() >= self.limits.max_in_flight_outbound {
    fail(server_busy, "Too many outbound requests in flight")
  }
  self.next_id += 1
  let id = Id::int(self.next_id)
  let deadline_ms = timeout_ms.map(ms => now_ms + ms.to_int64())
  self.outbound[id.key()] = { name, deadline_ms, limit_ms: timeout_ms, }
  (id, Call(id~, name~, params~))
}

///|
/// Build an outbound `Notice` message (does not consume an id or pending slot).
pub fn Session::send_notice(
  _self : Session,
  name : String,
  params? : Json,
) -> Message {
  Notice(name~, params~)
}

///|
/// Remove and forget an outbound pending call by `id`.
/// Returns `true` if the call was still pending.
pub fn Session::cancel_outbound(self : Session, id : Id) -> Bool {
  let key = id.key()
  if self.outbound.contains(key) {
    self.outbound.remove(key)
    true
  } else {
    false
  }
}

///|
/// Mark an inbound call completed and build its wire response message.
/// Returns `None` if `id` is not currently tracked as an active inbound call.
pub fn Session::complete_inbound(
  self : Session,
  id : Id,
  result : Json,
) -> Message? {
  let key = id.key()
  if self.inbound.contains(key) {
    self.inbound.remove(key)
    Some(Reply(id~, result~))
  } else {
    None
  }
}

///|
/// Fail an active inbound call with a `Failure` object.
/// Returns `None` if `id` is not currently tracked.
pub fn Session::fail_inbound(
  self : Session,
  id : Id,
  failure : Failure,
) -> Message? {
  let key = id.key()
  if self.inbound.contains(key) {
    self.inbound.remove(key)
    Some(Refusal(id~, failure~))
  } else {
    None
  }
}

///|
/// Cancel an active inbound call by `id`, returning `true` if it was active.
pub fn Session::cancel_inbound(self : Session, id : Id) -> Bool {
  let key = id.key()
  if self.inbound.contains(key) {
    self.inbound.remove(key)
    true
  } else {
    false
  }
}

///|
/// Process one decoded JSON value into `SessionEvent`s.
fn Session::feed_json(
  self : Session,
  json : Json,
  out : Array[SessionEvent],
) -> Unit {
  guard message_of(json) is Some(message) else {
    out.push(SendMessage(Message::invalid(json)))
    return
  }
  match message {
    Reply(id~, result~) => {
      let key = id.key()
      if self.outbound.get(key) is Some(pending) {
        self.outbound.remove(key)
        out.push(OutboundReply(id~, name=pending.name, result~))
      }
    }
    Refusal(id~, failure~) => {
      let key = id.key()
      if self.outbound.get(key) is Some(pending) {
        self.outbound.remove(key)
        out.push(OutboundRefusal(id~, name=pending.name, failure~))
      }
    }
    Notice(name~, params~) => out.push(InboundNotice(name~, params~))
    Call(id~, name~, params~) => {
      let key = id.key()
      if self.inbound.contains(key) {
        out.push(DuplicateInbound(id~))
        out.push(
          SendMessage(
            Refusal(id~, failure={
              code: invalid_request,
              message: "Duplicate request id",
              data: None,
            }),
          ),
        )
        return
      }
      if self.inbound.length() >= self.limits.max_in_flight_inbound {
        out.push(
          SendMessage(
            Refusal(id~, failure={
              code: server_busy,
              message: "Server busy",
              data: None,
            }),
          ),
        )
        return
      }
      self.inbound[key] = name
      out.push(InboundCall(id~, name~, params~))
    }
  }
}

///|
/// Feed raw JSON-RPC wire text into the session state machine.
/// Parses strictly via `@moonjson`, enforces `allow_batch` and `max_batch_size`,
/// correlates replies with pending outbound calls, tracks inbound calls, and
/// produces deterministic `SessionEvent`s.
pub fn Session::feed_text(
  self : Session,
  text : StringView,
  now_ms~ : Int64 = 0L,
) -> Array[SessionEvent] {
  ignore(now_ms)
  let out : Array[SessionEvent] = []
  let json = @moonjson.loads(text, flavor=@moonjson.strict) catch {
    _ => {
      out.push(SendMessage(Message::unreadable()))
      return out
    }
  }
  match json {
    Array(items) => {
      if !self.limits.allow_batch ||
        items.is_empty() ||
        items.length() > self.limits.max_batch_size {
        out.push(SendMessage(Message::invalid(Json::null())))
        return out
      }
      for item in items {
        self.feed_json(item, out)
      }
    }
    one => self.feed_json(one, out)
  }
  out
}

///|
/// Evict and return all pending outbound calls whose deadline is `<= now_ms`.
pub fn Session::poll_timeouts(
  self : Session,
  now_ms~ : Int64,
) -> Array[(Id, Failed)] {
  let expired : Array[(String, Id, String, Int32)] = []
  self.outbound.each(fn(key, pending) {
    if pending.deadline_ms is Some(deadline) && now_ms >= deadline {
      let id = key_to_id(key)
      let limit = pending.limit_ms.unwrap_or(0)
      expired.push((key, id, pending.name, limit))
    }
  })
  let out : Array[(Id, Failed)] = []
  for entry in expired {
    let (key, id, name, limit) = entry
    self.outbound.remove(key)
    out.push((id, TimedOut(name~, limit~)))
  }
  out
}

///|
/// Reconstruct an `Id` from its canonical `Id::key()` representation.
fn key_to_id(key : String) -> Id {
  if key.has_prefix("s:") {
    Text(key[2:].to_owned())
  } else if key.has_prefix("n:") {
    let raw = key[2:].to_owned()
    let parsed : Json = @moonjson.loads(raw, flavor=@moonjson.strict) catch {
      _ => Json::number(0.0)
    }
    match parsed {
      Number(n, repr~) => Num(n, repr~)
      _ => Null
    }
  } else {
    Null
  }
}

///|
pub extend SessionEvent with Eq::{not_equal, equal}

///|
pub extend SessionEvent with Debug::{to_repr}
