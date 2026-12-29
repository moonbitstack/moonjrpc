///|
/// Reverse-call capability injected into `RequestCtx` so an inbound handler can
/// invoke methods or emit notifications back to the remote peer without deadlocks.
pub(open) trait Caller {
  async fn call(Self, String, Json?) -> Json
  async fn notify(Self, String, Json?) -> Unit
}

///|
/// Default no-op `Caller` used when dispatching without a connected peer.
priv struct NoopCaller {
  _u : Unit
}

///|
impl Caller for NoopCaller with fn call(_self, name, _params) {
  raise Closed(name~)
}

///|
impl Caller for NoopCaller with fn notify(_self, name, _params) {
  raise Closed(name~)
}

///|
/// Create a disconnected `Caller` that fails calls with `Closed`.
pub fn noop_caller() -> &Caller {
  ({ _u: (), } : NoopCaller)
}

///|
/// Per-request execution context handed to every `Handler`.
pub struct RequestCtx {
  id : Id
  name : String
  cancel : CancelToken
  progress : ProgressSender
  caller : &Caller
  meta : Map[String, Json]
}

///|
/// Construct a `RequestCtx` with optional cancel token, progress sender, caller, and metadata.
pub fn RequestCtx::new(
  id : Id,
  name : String,
  cancel~ : CancelToken = CancelToken::new(),
  progress~ : ProgressSender = ProgressSender::noop(),
  caller~ : &Caller = noop_caller(),
  meta~ : Map[String, Json] = {},
) -> RequestCtx {
  { id, name, cancel, progress, caller, meta, }
}

///|
/// Return the reverse `Caller` bound to this request.
pub fn RequestCtx::get_caller(self : RequestCtx) -> &Caller {
  self.caller
}

///|
/// Emit an incremental `$/progress` update if the caller attached a progress token.
pub fn RequestCtx::report_progress(self : RequestCtx, value : Json) -> Unit {
  self.progress.send(value)
}

///|
/// Raise `Failed(request_cancelled)` if the request has been cancelled.
pub fn RequestCtx::check_cancelled(self : RequestCtx) -> Unit raise Failed {
  self.cancel.check()
}

///|
/// Open handler contract: implement this to replace or wrap method dispatch.
pub(open) trait Handler {
  async fn handle(Self, RequestCtx, Json?) -> Json
}

///|
/// Function-backed `Handler` adapter.
priv struct FnHandler {
  run : async (RequestCtx, Json?) -> Json
}

///|
impl Handler for FnHandler with fn handle(self, ctx, params) {
  (self.run)(ctx, params)
}

///|
/// Wrap an async function as a `&Handler`.
pub fn fn_handler(run : async (RequestCtx, Json?) -> Json) -> &Handler {
  ({ run, } : FnHandler)
}

///|
/// Open, composable JSON-RPC 2.0 router supporting prefix nesting, middleware
/// chains, reverse peer `Caller` injection, and bidirectional `Methods` interop.
pub struct Router {
  calls : Map[String, &Handler]
  notices : Map[String, async (Json?) -> Unit]
  middlewares : Array[Middleware]
  on_error : ((String, Error) -> Unit)?
}

///|
/// Create an empty `Router`.
pub fn Router::new(on_error? : (String, Error) -> Unit) -> Router {
  { calls: {}, notices: {}, middlewares: [], on_error, }
}

///|
/// Wrap an existing `Methods` table as a `Router`.
pub fn Router::from_methods(methods : Methods) -> Router {
  let router = Router::new(on_error?=methods.on_error)
  methods.calls.each(fn(name, run) {
    router.calls[name] = fn_handler(async fn(_ctx, params) { run(params) })
  })
  methods.notices.each(fn(name, run) { router.notices[name] = run })
  router
}

///|
/// Convert this `Router` into a plain `Methods` table (using a default `RequestCtx`).
pub fn Router::to_methods(self : Router) -> Methods {
  let methods = Methods::new(on_error?=self.on_error)
  let self_ref = self
  self.calls.each(fn(name, _handler) {
    methods.call(name, async fn(params) {
      let ctx = RequestCtx::new(Null, name)
      self_ref.dispatch(ctx, params)
    })
  })
  self.notices.each(fn(name, run) { methods.notice(name, run) })
  methods
}

///|
/// Attach an onion `Middleware` applied to all registered request handlers in order.
pub fn Router::use_mid(self : Router, mid : Middleware) -> Unit {
  self.middlewares.push(mid)
}

///|
/// Register an open `&Handler` for request `name`.
pub fn Router::handle(self : Router, name : String, handler : &Handler) -> Unit {
  self.calls[name] = handler
}

///|
/// Register a plain async request handler for `name`.
pub fn Router::call(
  self : Router,
  name : String,
  run : async (RequestCtx, Json?) -> Json,
) -> Unit {
  self.calls[name] = fn_handler(run)
}

///|
/// Register a notification handler for `name`.
pub fn Router::notice(
  self : Router,
  name : String,
  run : async (Json?) -> Unit,
) -> Unit {
  self.notices[name] = run
}

///|
/// Register a strongly typed request handler decoding `P` and encoding `R`.
pub fn[P : @json.FromJson, R : ToJson] Router::typed(
  self : Router,
  name : String,
  run : async (RequestCtx, P) -> R,
) -> Unit {
  self.call(name, async fn(ctx, params) {
    let input : P = @json.from_json(params.unwrap_or(Json::null())) catch {
      JsonDecodeError((path, reason)) =>
        fail(
          invalid_params,
          "Invalid params",
          data=Json::string("\{path}: \{reason}"),
        )
    }
    run(ctx, input).to_json()
  })
}

///|
/// Whether a request handler named `name` is registered.
pub fn Router::has_call(self : Router, name : String) -> Bool {
  self.calls.contains(name)
}

///|
/// Whether a notification handler named `name` is registered.
pub fn Router::has_notice(self : Router, name : String) -> Bool {
  self.notices.contains(name)
}

///|
/// Registered request method names in sorted deterministic order.
pub fn Router::call_names(self : Router) -> Array[String] {
  let out : Array[String] = []
  self.calls.each(fn(k, _) { out.push(k) })
  out.sort_by(fn(a, b) { a.lexical_compare(b) })
  out
}

///|
/// Registered notification method names in sorted deterministic order.
pub fn Router::notice_names(self : Router) -> Array[String] {
  let out : Array[String] = []
  self.notices.each(fn(k, _) { out.push(k) })
  out.sort_by(fn(a, b) { a.lexical_compare(b) })
  out
}

///|
/// Remove any registered request and/or notification handler named `name`.
pub fn Router::remove(self : Router, name : String) -> Bool {
  let had_call = self.calls.contains(name)
  let had_notice = self.notices.contains(name)
  if had_call {
    self.calls.remove(name)
  }
  if had_notice {
    self.notices.remove(name)
  }
  had_call || had_notice
}

///|
/// Merge all request and notification handlers from `other` into `self`.
pub fn Router::merge(self : Router, other : Router) -> Unit {
  other.calls.each(fn(k, v) { self.calls[k] = v })
  other.notices.each(fn(k, v) { self.notices[k] = v })
}

///|
/// Mount every handler of `sub` under `prefix` (e.g. `router.nest("workspace/", sub)`).
pub fn Router::nest(self : Router, prefix : String, sub : Router) -> Unit {
  sub.calls.each(fn(k, v) {
    let wrapped = if sub.middlewares.is_empty() {
      v
    } else {
      chain(sub.middlewares, v)
    }
    self.calls[prefix + k] = wrapped
  })
  sub.notices.each(fn(k, v) { self.notices[prefix + k] = v })
}

///|
fn Router::heard(self : Router, name : String, error : Error) -> Unit {
  if self.on_error is Some(cb) {
    cb(name, error)
  }
}

///|
/// Dispatch a request directly through the router's middleware stack.
pub async fn Router::dispatch(
  self : Router,
  ctx : RequestCtx,
  params : Json?,
) -> Json {
  guard self.calls.get(ctx.name) is Some(handler) else {
    fail(method_not_found, "Method not found")
  }
  let wrapped = if self.middlewares.is_empty() {
    handler
  } else {
    chain(self.middlewares, handler)
  }
  wrapped.handle(ctx, params)
}

///|
/// Answer a single JSON-RPC `Message` using an optional `RequestCtx` factory.
pub async fn Router::answer(
  self : Router,
  message : Message,
  make_ctx~ : (Id, String) -> RequestCtx = fn(id, name) {
    RequestCtx::new(id, name)
  },
) -> Message? {
  match message {
    Call(id~, name~, params~) => {
      let ctx = make_ctx(id, name)
      try self.dispatch(ctx, params) catch {
        Failed(failure) => Some(Refusal(id~, failure~))
        error => {
          self.heard(name, error)
          Some(
            Refusal(id~, failure={
              code: internal_error,
              message: "Internal error",
              data: None,
            }),
          )
        }
      } noraise {
        result => Some(Reply(id~, result~))
      }
    }
    Notice(name~, params~) => {
      if self.notices.get(name) is Some(run) {
        run(params) catch {
          error => self.heard(name, error)
        }
      }
      None
    }
    Reply(_) | Refusal(_) => None
  }
}

///|
/// Process a raw JSON-RPC request body (single or batch) honoring `limits`.
pub async fn Router::body(
  self : Router,
  text : StringView,
  limits~ : Limits = Limits::new(),
  make_ctx~ : (Id, String) -> RequestCtx = fn(id, name) {
    RequestCtx::new(id, name)
  },
) -> String? {
  let json = @moonjson.loads(text, flavor=@moonjson.strict) catch {
    _ => return Some(@moonjson.dumps(Message::unreadable().to_json()))
  }
  match json {
    Array(items) => {
      if !limits.allow_batch ||
        items.is_empty() ||
        items.length() > limits.max_batch_size {
        return Some(@moonjson.dumps(Message::invalid(Json::null()).to_json()))
      }
      let out : Array[Json] = []
      for item in items {
        match message_of(item) {
          None => out.push(Message::invalid(item).to_json())
          Some(message) =>
            if self.answer(message, make_ctx~) is Some(answer) {
              out.push(answer.to_json())
            }
        }
      }
      if out.is_empty() {
        None
      } else {
        Some(@moonjson.dumps(Json::array(out)))
      }
    }
    one =>
      match message_of(one) {
        None => Some(@moonjson.dumps(Message::invalid(one).to_json()))
        Some(message) =>
          self
          .answer(message, make_ctx~)
          .map(answer => @moonjson.dumps(answer.to_json()))
      }
  }
}
