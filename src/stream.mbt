///|
/// Progress token identifying a streaming `$/progress` notification stream (integer or string).
#derive(Eq, Debug)
pub(all) enum ProgressToken {
  Num(Int64)
  Text(String)
}

///|
/// Canonical map key for correlating progress notifications to subscribers.
pub fn ProgressToken::key(self : ProgressToken) -> String {
  match self {
    Num(n) => "n:\{n}"
    Text(s) => "s:\{s}"
  }
}

///|
pub impl ToJson for ProgressToken with fn to_json(self) {
  match self {
    Num(n) => Json::number(n.to_double())
    Text(s) => Json::string(s)
  }
}

///|
/// Parse a `ProgressToken` from JSON.
pub fn progress_token_of(value : Json) -> ProgressToken? {
  match value {
    Number(n, ..) => Some(Num(n.to_int64()))
    String(s) => Some(Text(s))
    _ => None
  }
}

///|
/// A decoded LSP-style `$/progress` notification payload.
#derive(Eq, Debug)
pub(all) struct ProgressEvent {
  token : ProgressToken
  value : Json
}

///|
/// Build a `$/progress` notification `Message` carrying `(token, value)`.
pub fn progress_notice(
  token : ProgressToken,
  value : Json,
  method_name~ : String = "$/progress",
) -> Message {
  let params : Map[String, Json] = { "token": token.to_json(), "value": value }
  Notice(name=method_name, params=Some(Json(params)))
}

///|
/// Extract a `ProgressEvent` from a `$/progress` notification message.
pub fn parse_progress(
  message : Message,
  method_name~ : String = "$/progress",
) -> ProgressEvent? {
  guard message is Notice(name~, params=Some(Object(fields))) &&
    name == method_name else {
    return None
  }
  guard fields.get("token").bind(progress_token_of) is Some(token) &&
    fields.get("value") is Some(value) else {
    return None
  }
  Some({ token, value, })
}

///|
/// Handle passed inside `RequestCtx` allowing handlers to emit incremental progress updates.
pub struct ProgressSender {
  token : ProgressToken?
  emit : (ProgressToken, Json) -> Unit
}

///|
/// Construct a no-op `ProgressSender` when no progress token was supplied.
pub fn ProgressSender::noop() -> ProgressSender {
  { token: None, emit: fn(_, _) { () }, }
}

///|
/// Construct a `ProgressSender` bound to `token` and callback `emit`.
pub fn ProgressSender::new(
  token : ProgressToken,
  emit : (ProgressToken, Json) -> Unit,
) -> ProgressSender {
  { token: Some(token), emit, }
}

///|
/// Whether this sender is bound to an active `ProgressToken`.
pub fn ProgressSender::is_active(self : ProgressSender) -> Bool {
  self.token is Some(_)
}

///|
/// Emit one progress payload if a token is attached.
pub fn ProgressSender::send(self : ProgressSender, value : Json) -> Unit {
  if self.token is Some(token) {
    (self.emit)(token, value)
  }
}

///|
/// Registry routing incoming `$/progress` events to per-token callbacks.
pub struct ProgressHub {
  listeners : Map[String, (Json) -> Unit]
}

///|
/// Create an empty `ProgressHub`.
pub fn ProgressHub::new() -> ProgressHub {
  { listeners: {}, }
}

///|
/// Register a callback for progress notifications matching `token`.
pub fn ProgressHub::watch(
  self : ProgressHub,
  token : ProgressToken,
  on_progress : (Json) -> Unit,
) -> Unit {
  self.listeners[token.key()] = on_progress
}

///|
/// Remove the callback registered for `token`.
pub fn ProgressHub::unwatch(self : ProgressHub, token : ProgressToken) -> Unit {
  self.listeners.remove(token.key())
}

///|
/// Dispatch a `ProgressEvent` to its registered callback.
/// Returns `true` if a listener was found.
pub fn ProgressHub::dispatch(self : ProgressHub, event : ProgressEvent) -> Bool {
  if self.listeners.get(event.token.key()) is Some(cb) {
    cb(event.value)
    true
  } else {
    false
  }
}

///|
/// Backpressure policy for bounded `Subscription[T]` ring buffers.
#derive(Eq, Debug)
pub(all) enum Backpressure {
  /// Drop the oldest buffered item so the consumer always sees fresher updates.
  DropOldest
  /// Drop the incoming item when the buffer is full.
  DropNewest
}

///|
/// Bounded ring-buffer subscription stream for JSON-RPC pub/sub notifications.
/// Protects memory under slow consumers by applying the chosen `Backpressure` policy.
pub struct Subscription[T] {
  cap : Int32
  policy : Backpressure
  items : Array[T?]
  mut head : Int32
  mut count : Int32
  mut dropped_count : Int64
  mut closed : Bool
}

///|
/// Create a new bounded `Subscription` with capacity `cap` (clamped to at least 1).
pub fn[T] Subscription::new(
  cap~ : Int32 = 64,
  policy~ : Backpressure = DropOldest,
) -> Subscription[T] {
  let capacity = if cap < 1 { 1 } else { cap }
  {
    cap: capacity,
    policy,
    items: Array::make(capacity, None),
    head: 0,
    count: 0,
    dropped_count: 0,
    closed: false,
  }
}

///|
/// Maximum number of buffered items this subscription retains.
pub fn[T] Subscription::capacity(self : Subscription[T]) -> Int32 {
  self.cap
}

///|
/// Number of items currently buffered.
pub fn[T] Subscription::length(self : Subscription[T]) -> Int32 {
  self.count
}

///|
/// Total number of items dropped due to backpressure.
pub fn[T] Subscription::dropped(self : Subscription[T]) -> Int64 {
  self.dropped_count
}

///|
/// Whether the subscription has been closed.
pub fn[T] Subscription::is_closed(self : Subscription[T]) -> Bool {
  self.closed
}

///|
/// Close the subscription; subsequent `push` calls return `false`.
pub fn[T] Subscription::close(self : Subscription[T]) -> Unit {
  self.closed = true
}

///|
/// Push one item into the ring buffer.
/// Returns `true` if the item was retained, `false` if closed or dropped under `DropNewest`.
pub fn[T] Subscription::push(self : Subscription[T], item : T) -> Bool {
  if self.closed {
    return false
  }
  if self.count < self.cap {
    let tail = (self.head + self.count) % self.cap
    self.items[tail] = Some(item)
    self.count += 1
    true
  } else {
    match self.policy {
      DropOldest => {
        self.items[self.head] = Some(item)
        self.head = (self.head + 1) % self.cap
        self.dropped_count += 1
        true
      }
      DropNewest => {
        self.dropped_count += 1
        false
      }
    }
  }
}

///|
/// Pop the oldest buffered item, or `None` if empty.
pub fn[T] Subscription::try_next(self : Subscription[T]) -> T? {
  if self.count == 0 {
    return None
  }
  let item = self.items[self.head]
  self.items[self.head] = None
  self.head = (self.head + 1) % self.cap
  self.count -= 1
  item
}

///|
/// Drain up to `max` buffered items in FIFO order.
pub fn[T] Subscription::drain(
  self : Subscription[T],
  max~ : Int32 = self.cap,
) -> Array[T] {
  let out : Array[T] = []
  let mut taken = 0
  while taken < max && self.count > 0 {
    if self.try_next() is Some(item) {
      out.push(item)
    }
    taken += 1
  }
  out
}

///|
/// Hub managing multiple named `Subscription[Json]` streams keyed by subscription id.
pub struct SubscriptionHub {
  streams : Map[String, Subscription[Json]]
}

///|
/// Create an empty `SubscriptionHub`.
pub fn SubscriptionHub::new() -> SubscriptionHub {
  { streams: {}, }
}

///|
/// Register a new bounded subscription under `id`.
pub fn SubscriptionHub::open(
  self : SubscriptionHub,
  id : String,
  cap~ : Int32 = 64,
  policy~ : Backpressure = DropOldest,
) -> Subscription[Json] {
  let sub : Subscription[Json] = Subscription::new(cap~, policy~)
  self.streams[id] = sub
  sub
}

///|
/// Publish a value to subscription `id`. Returns `false` if unknown, closed, or dropped.
pub fn SubscriptionHub::publish(
  self : SubscriptionHub,
  id : String,
  value : Json,
) -> Bool {
  match self.streams.get(id) {
    Some(sub) => sub.push(value)
    None => false
  }
}

///|
/// Unsubscribe and close `id`, preventing stale notifications from leaking.
pub fn SubscriptionHub::unsubscribe(
  self : SubscriptionHub,
  id : String,
) -> Bool {
  match self.streams.get(id) {
    Some(sub) => {
      sub.close()
      self.streams.remove(id)
      true
    }
    None => false
  }
}

///|
/// Number of currently active subscriptions.
pub fn SubscriptionHub::active(self : SubscriptionHub) -> Int32 {
  self.streams.length()
}

///|
pub extend ProgressToken with Eq::{not_equal, equal}

///|
pub extend ProgressToken with Debug::{to_repr}

///|
pub extend ProgressToken with ToJson::{to_json}

///|
pub extend ProgressEvent with Eq::{not_equal, equal}

///|
pub extend ProgressEvent with Debug::{to_repr}

///|
pub extend Backpressure with Eq::{not_equal, equal}

///|
pub extend Backpressure with Debug::{to_repr}
