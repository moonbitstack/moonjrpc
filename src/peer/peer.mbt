///|
/// How long `Peer::call` waits: 60 seconds, the MCP TypeScript SDK's `DEFAULT_REQUEST_TIMEOUT_MSEC`.
pub let timeout_ms : Int32 = 60000

///|
/// Handle to an in-flight outbound call returned by `Peer::call_handle`,
/// allowing callers to cooperatively cancel the request via the peer's `CancelDialect`.
pub struct CallHandle {
  peer : Peer
  id : @moonjrpc.Id
  name : String
  queue : @aqueue.Queue[@moonjrpc.Message]
  timeout_ms : Int32?
  mut settled : Bool
}

///|
/// Request identifier assigned to this outbound call.
pub fn CallHandle::id(self : CallHandle) -> @moonjrpc.Id {
  self.id
}

///|
/// Await the remote peer's response for this call.
pub async fn CallHandle::wait(self : CallHandle) -> Json {
  defer {
    self.settled = true
    self.peer.waiting.remove(self.id.key())
  }
  let answer = match self.timeout_ms {
    None => self.queue.get()
    Some(limit) =>
      match @async.with_timeout_opt(limit, () => self.queue.get()) {
        Some(answer) => answer
        None => raise @moonjrpc.TimedOut(name=self.name, limit~)
      }
  }
  match answer {
    Reply(result~, ..) => result
    Refusal(failure~, ..) => raise @moonjrpc.Failed(failure)
    _ => raise @moonjrpc.Closed(name=self.name)
  }
}

///|
/// Send a cancellation notification to the remote peer using the configured `CancelDialect`
/// and mark this call settled locally with `request_cancelled`.
pub async fn CallHandle::cancel(self : CallHandle, reason? : String) -> Unit {
  if self.settled {
    return
  }
  self.settled = true
  self.peer.waiting.remove(self.id.key())
  if self.peer.dialect is Some(dialect) {
    let msg = dialect.cancel_message(self.id, reason?)
    self.peer.send(msg) catch {
      _ => ()
    }
    let failure = dialect.failure(reason?)
    ignore(
      self.queue.try_put(@moonjrpc.Refusal(id=self.id, failure~)) catch {
        _ => false
      },
    )
  } else {
    let failure : @moonjrpc.Failure = {
      code: @moonjrpc.request_cancelled,
      message: reason.unwrap_or("Request cancelled"),
      data: None,
    }
    ignore(
      self.queue.try_put(@moonjrpc.Refusal(id=self.id, failure~)) catch {
        _ => false
      },
    )
  }
}

///|
priv struct PeerCaller {
  peer : Peer
}

///|
impl @moonjrpc.Caller for PeerCaller with fn call(self, name, params) {
  self.peer.call(name, params?)
}

///|
impl @moonjrpc.Caller for PeerCaller with fn notify(self, name, params) {
  self.peer.notify(name, params?)
}

///|
/// One end of a conversation in which either side may call the other. Messages are taken in the order
/// they arrive: a notice finishes before the next message is looked at, a call starts in its turn and
/// runs on in a task of its own, and a reply wakes its caller in its turn. So the updates a side sends
/// before answering are handled before its caller sees the answer.
///
/// A notice handler that waits on `Peer::call` waits for a reply that cannot be looked at until the
/// handler returns. Start a task for that instead.
struct Peer {
  frames : &Frames
  methods : @moonjrpc.Methods
  router : @moonjrpc.Router?
  dialect : @moonjrpc.CancelDialect?
  limits : @moonjrpc.Limits
  timeout_ms : Int32?
  batch : Bool
  lock : @async.Mutex
  waiting : Map[String, (String, @aqueue.Queue[@moonjrpc.Message])]
  inbound_tokens : Map[String, @moonjrpc.CancelToken]
  mut active_in : Int32
  mut next : Int64
  mut closed : Bool
}

///|
/// `timeout_ms=None` waits as long as it takes. `batch=false` answers an array with -32600, for
/// protocols that forbid batches.
pub fn Peer::new(
  frames : &Frames,
  methods~ : @moonjrpc.Methods = @moonjrpc.Methods::new(),
  router? : @moonjrpc.Router,
  dialect? : @moonjrpc.CancelDialect,
  limits? : @moonjrpc.Limits,
  timeout_ms~ : Int32? = Some(timeout_ms),
  batch~ : Bool = true,
) -> Peer {
  let effective_limits = match limits {
    Some(l) => l
    None => @moonjrpc.Limits::new(timeout_ms~, allow_batch=batch)
  }
  {
    frames,
    methods,
    router,
    dialect,
    limits: effective_limits,
    timeout_ms: effective_limits.timeout_ms,
    batch: effective_limits.allow_batch,
    lock: @async.Mutex::Mutex(),
    waiting: {},
    inbound_tokens: {},
    active_in: 0,
    next: 0,
    closed: false,
  }
}

///|
/// Number of currently executing inbound calls on this peer.
pub fn Peer::active_inbound(self : Peer) -> Int32 {
  self.active_in
}

///|
/// Number of currently awaiting outbound calls on this peer.
pub fn Peer::active_outbound(self : Peer) -> Int32 {
  self.waiting.length()
}

///|
async fn Peer::write(self : Peer, text : String) -> Unit {
  self.lock.acquire()
  defer self.lock.release()
  self.frames.write(text)
}

///|
async fn Peer::send(self : Peer, message : @moonjrpc.Message) -> Unit {
  self.write(@moonjson.dumps(message.to_json()))
}

///|
/// Send an outbound call and return a `CallHandle` that can be awaited or cancelled.
/// Raises `Failed(server_busy)` if `max_in_flight_outbound` is exceeded.
pub async fn Peer::call_handle(
  self : Peer,
  name : String,
  params? : Json,
  timeout_ms~ : Int32? = self.timeout_ms,
) -> CallHandle {
  if self.closed {
    raise @moonjrpc.Closed(name~)
  }
  if self.waiting.length() >= self.limits.max_in_flight_outbound {
    @moonjrpc.fail(
      @moonjrpc.server_busy, "Too many outbound requests in flight",
    )
  }
  self.next += 1
  let id = @moonjrpc.Id::int(self.next)
  let queue : @aqueue.Queue[@moonjrpc.Message] = @aqueue.Queue::Queue(
    kind=@aqueue.Kind::Unbounded,
  )
  self.waiting[id.key()] = (name, queue)
  self.send(@moonjrpc.Message::Call(id~, name~, params~))
  { peer: self, id, name, queue, timeout_ms, settled: false, }
}

///|
/// Send a call and wait for its answer. The other side's error object raises `Failed`; no answer in
/// time raises `TimedOut`, and the side going away raises `Closed`.
pub async fn Peer::call(
  self : Peer,
  name : String,
  params? : Json,
  timeout_ms~ : Int32? = self.timeout_ms,
) -> Json {
  let handle = self.call_handle(name, params?, timeout_ms~)
  handle.wait()
}

///|
/// Send a notice. It raises `Closed` once the other side has gone away.
pub async fn Peer::notify(self : Peer, name : String, params? : Json) -> Unit {
  if self.closed {
    raise @moonjrpc.Closed(name~)
  }
  self.send(@moonjrpc.Message::Notice(name~, params~))
}

///|
/// Hand a reply to its caller. One nobody is waiting for is dropped: the wait may have given up.
fn Peer::settle(
  self : Peer,
  id : @moonjrpc.Id,
  answer : @moonjrpc.Message,
) -> Unit {
  if self.waiting.get(id.key()) is Some((_, queue)) {
    ignore(queue.try_put(answer) catch { _ => false })
  }
}

///|
/// Everything still waiting learns the other side is gone.
fn Peer::shut(self : Peer) -> Unit {
  self.closed = true
  for _, waiting in self.waiting {
    let (name, queue) = waiting
    queue.close(error=@moonjrpc.Closed(name~))
  }
  for _, token in self.inbound_tokens {
    token.cancel(reason="Connection closed")
  }
  self.inbound_tokens.clear()
}

///|
/// Dispatch one inbound call through `router` (if set) or `methods`.
async fn Peer::answer_call(
  self : Peer,
  message : @moonjrpc.Message,
  token : @moonjrpc.CancelToken,
) -> @moonjrpc.Message? {
  match self.router {
    Some(router) => {
      let caller : &@moonjrpc.Caller = ({ peer: self, } : PeerCaller)
      router.answer(message, make_ctx=fn(id, name) {
        @moonjrpc.RequestCtx::new(id, name, cancel=token, caller~)
      })
    }
    None => self.methods.answer(message)
  }
}

///|
/// A batch: replies go to their callers, the rest are answered together in one array.
fn Peer::take_batch(
  self : Peer,
  group : @async.TaskGroup[Unit],
  items : Array[Json],
) -> Unit {
  guard self.batch &&
    !items.is_empty() &&
    items.length() <= self.limits.max_batch_size else {
    self.answer_later(group, @moonjrpc.Message::invalid(Json::null()))
    return
  }
  let rest : Array[Json] = []
  for item in items {
    let message : @moonjrpc.Message? = try @json.from_json(item) catch {
      _ => None
    } noraise {
      message => Some(message)
    }
    match message {
      Some(Reply(id~, ..) as answer) | Some(Refusal(id~, ..) as answer) =>
        self.settle(id, answer)
      _ => rest.push(item)
    }
  }
  if rest.is_empty() {
    return
  }
  group.spawn_bg(allow_failure=true, async fn() {
    let text = match self.router {
      Some(router) => {
        let caller : &@moonjrpc.Caller = ({ peer: self, } : PeerCaller)
        router.body(@moonjson.dumps(Json::array(rest)), limits=self.limits, make_ctx=fn(
          id,
          name,
        ) {
          @moonjrpc.RequestCtx::new(id, name, caller~)
        })
      }
      None => self.methods.body(@moonjson.dumps(Json::array(rest)))
    }
    if text is Some(reply) {
      self.write(reply)
    }
  })
}

///|
/// Reading never waits on writing: two sides that each wait for the other to read would stop for good
/// once the buffers between them fill.
fn Peer::answer_later(
  self : Peer,
  group : @async.TaskGroup[Unit],
  message : @moonjrpc.Message,
) -> Unit {
  group.spawn_bg(allow_failure=true, () => self.send(message))
}

///|
async fn Peer::take(
  self : Peer,
  group : @async.TaskGroup[Unit],
  json : Json,
) -> Unit {
  let message : @moonjrpc.Message = @json.from_json(json) catch {
    _ => {
      self.answer_later(group, @moonjrpc.Message::invalid(json))
      return
    }
  }
  match message {
    Reply(id~, ..) | Refusal(id~, ..) => self.settle(id, message)
    Notice(_) => {
      if self.dialect is Some(dialect) &&
        dialect.match_cancel(message) is Some((target_id, reason)) {
        if self.inbound_tokens.get(target_id.key()) is Some(token) {
          token.cancel(reason?)
        }
        return
      }
      match self.router {
        Some(router) => ignore(router.answer(message))
        None => ignore(self.methods.answer(message))
      }
    }
    Call(id~, ..) => {
      if self.active_in >= self.limits.max_in_flight_inbound {
        self.answer_later(
          group,
          @moonjrpc.Refusal(id~, failure={
            code: @moonjrpc.server_busy,
            message: "Server busy",
            data: None,
          }),
        )
        return
      }
      let key = id.key()
      let token = @moonjrpc.CancelToken::new()
      self.inbound_tokens[key] = token
      self.active_in += 1
      group.spawn_bg(allow_failure=true, async fn() {
        defer {
          self.inbound_tokens.remove(key)
          self.active_in -= 1
        }
        if self.answer_call(message, token) is Some(answer) {
          self.send(answer)
        }
      })
    }
  }
}

///|
/// Read until the other side closes. Calls still running are waited for, so a client that writes its
/// requests and closes its end still gets its answers; cancel this task to stop sooner.
/// Close the transport after this task has returned: a call woken in the round it is cancelled
/// still writes its answer.
pub async fn Peer::run(self : Peer) -> Unit {
  defer self.shut()
  @async.with_task_group(async fn(group) {
    while self.frames.read() is Some(text) {
      let json = @moonjson.loads(text, flavor=@moonjson.strict) catch {
        _ => {
          self.answer_later(group, @moonjrpc.Message::unreadable())
          continue
        }
      }
      match json {
        Array(items) => self.take_batch(group, items)
        one => self.take(group, one)
      }
    }
    self.shut()
  })
}
