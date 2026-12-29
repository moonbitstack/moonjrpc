///|
/// Kleisli onion middleware transforming a `&Handler` into a wrapped `&Handler`.
/// The first middleware in a `chain` runs outermost (before inner layers on entry,
/// after inner layers on exit).
pub(all) struct Middleware {
  wrap : (&Handler) -> &Handler
}

///|
/// Construct a `Middleware` from a wrapper function `(&Handler) -> &Handler`.
pub fn Middleware::new(wrap : (&Handler) -> &Handler) -> Middleware {
  { wrap, }
}

///|
/// Compose an array of middlewares around `inner` in onion order:
/// `chain([outer, inner_mid], handler)` executes `outer -> inner_mid -> handler`.
pub fn chain(middlewares : Array[Middleware], inner : &Handler) -> &Handler {
  let mut acc = inner
  let mut i = middlewares.length()
  while i > 0 {
    i -= 1
    acc = (middlewares[i].wrap)(acc)
  }
  acc
}

///|
/// Bulkhead concurrency limiter middleware.
/// Rejects excess concurrent requests immediately with `server_busy` (`-32000`).
pub fn with_bulkhead(
  max_in_flight : Int32,
  on_reject? : (RequestCtx) -> Unit,
) -> Middleware {
  let active : Ref[Int32] = { val: 0, }
  let limit = if max_in_flight < 1 { 1 } else { max_in_flight }
  Middleware::new(fn(next) {
    fn_handler(async fn(ctx, params) {
      if active.val >= limit {
        if on_reject is Some(cb) {
          cb(ctx)
        }
        fail(server_busy, "Server busy")
      }
      active.val += 1
      defer {
        active.val -= 1
      }
      next.handle(ctx, params)
    })
  })
}

///|
/// Deadline/timeout middleware driven by an injected monotonic clock (`now_ms`).
/// Rejects requests whose execution exceeds `limit_ms` with `TimedOut`.
pub fn with_timeout(limit_ms : Int32, clock~ : () -> Int64) -> Middleware {
  Middleware::new(fn(next) {
    fn_handler(async fn(ctx, params) {
      let start = clock()
      let result = next.handle(ctx, params)
      let elapsed = clock() - start
      if elapsed > limit_ms.to_int64() {
        raise TimedOut(name=ctx.name, limit=limit_ms)
      }
      result
    })
  })
}

///|
/// Exception recovery and redaction middleware.
/// Passes `Failed` through unchanged; converts any other error into `-32603 Internal error`
/// with no stack/detail leaked to the caller.
pub fn with_recover(on_error? : (String, Error) -> Unit) -> Middleware {
  Middleware::new(fn(next) {
    fn_handler(async fn(ctx, params) {
      try next.handle(ctx, params) catch {
        Failed(failure) => raise Failed(failure)
        error => {
          if on_error is Some(cb) {
            cb(ctx.name, error)
          }
          fail(internal_error, "Internal error")
        }
      } noraise {
        result => result
      }
    })
  })
}

///|
/// Observation hook middleware invoking `on_start` before dispatch and `on_finish`
/// with elapsed duration and optional error afterward.
pub fn with_hook(
  clock~ : () -> Int64 = fn() { 0L },
  on_start? : (RequestCtx) -> Unit,
  on_finish? : (RequestCtx, Int64, Error?) -> Unit,
) -> Middleware {
  Middleware::new(fn(next) {
    fn_handler(async fn(ctx, params) {
      if on_start is Some(cb) {
        cb(ctx)
      }
      let start = clock()
      let res : Result[Json, Error] = Ok(next.handle(ctx, params)) catch {
        error => Err(error)
      }
      let elapsed = clock() - start
      match res {
        Ok(value) => {
          if on_finish is Some(cb) {
            cb(ctx, elapsed, None)
          }
          value
        }
        Err(error) => {
          if on_finish is Some(cb) {
            cb(ctx, elapsed, Some(error))
          }
          raise error
        }
      }
    })
  })
}

///|
/// Authorization gate middleware. Rejects unauthorized calls before reaching inner layers.
pub fn with_auth(
  check : (RequestCtx) -> Bool,
  code~ : Int32 = -32001,
  message~ : String = "Unauthorized",
) -> Middleware {
  Middleware::new(fn(next) {
    fn_handler(async fn(ctx, params) {
      if !check(ctx) {
        fail(code, message)
      }
      next.handle(ctx, params)
    })
  })
}
