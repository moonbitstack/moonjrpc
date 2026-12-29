///|
async test "router nest and onion middleware execution order" {
  let trace : Array[String] = []
  let sub = @moonjrpc.Router::new()
  sub.call("add", fn(_ctx, params) {
    trace.push("handler")
    match params {
      Some(Object(m)) => {
        let a = match m.get("a") {
          Some(Number(n, ..)) => n
          _ => 0.0
        }
        let b = match m.get("b") {
          Some(Number(n, ..)) => n
          _ => 0.0
        }
        Json::number(a + b)
      }
      _ => Json::number(0.0)
    }
  })

  let root = @moonjrpc.Router::new()
  root.nest("math/", sub)
  root.use_mid(
    @moonjrpc.Middleware::new(fn(next) {
      @moonjrpc.fn_handler(async fn(ctx, params) {
        trace.push("outer:before")
        let res = next.handle(ctx, params)
        trace.push("outer:after")
        res
      })
    }),
  )
  root.use_mid(
    @moonjrpc.with_hook(on_start=fn(_ctx) { trace.push("inner:start") }, on_finish=fn(
      _ctx,
      _ms,
      _err,
    ) {
      trace.push("inner:finish")
    }),
  )

  let body = root.body(
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"math/add\",\"params\":{\"a\":2,\"b\":3}}",
  )
  assert_eq(body, Some("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":5}"))
  assert_eq(trace, [
    "outer:before", "inner:start", "handler", "inner:finish", "outer:after",
  ])
}

///|
async test "middleware recover redacts internal errors and auth blocks" {
  let root = @moonjrpc.Router::new()
  let mut caught = ""
  root.use_mid(
    @moonjrpc.with_recover(on_error=fn(name, _err) { caught = name }),
  )
  root.use_mid(@moonjrpc.with_auth(fn(ctx) { ctx.name != "secret" }))
  root.call("boom", (_ctx, _params) => {
    raise @moonjrpc.Closed(name="db-password-leak")
  })
  root.call("secret", fn(_ctx, _params) { Json::string("ok") })

  let r1 = root.answer(
    @moonjrpc.Call(id=@moonjrpc.Id::int(1), name="boom", params=None),
  )
  assert_eq(caught, "boom")
  assert_true(
    r1
    is Some(
      @moonjrpc.Refusal(
        failure={ code: -32603, message: "Internal error", data: None, },
        ..
      ),
    ),
  )
  let r2 = root.answer(
    @moonjrpc.Call(id=@moonjrpc.Id::int(2), name="secret", params=None),
  )
  assert_true(r2 is Some(@moonjrpc.Refusal(failure={ code: -32001, .. }, ..)))
}

///|
test "cancel dialects lsp mcp acp custom and token idempotence" {
  let tok = @moonjrpc.CancelToken::new()
  let mut calls = 0
  tok.on_cancel(fn() { calls += 1 })
  tok.cancel(reason="bye")
  tok.cancel(reason="ignored")
  assert_true(tok.is_cancelled())
  assert_eq(tok.reason(), Some("bye"))
  assert_eq(calls, 1)

  for
    d in [
      @moonjrpc.CancelDialect::lsp(),
      @moonjrpc.CancelDialect::mcp(),
      @moonjrpc.CancelDialect::acp(),
      @moonjrpc.CancelDialect::custom(
        "x/abort",
        id_field="tid",
        reason_field="why",
      ),
    ] {
    let msg = d.cancel_message(@moonjrpc.Id::int(7), reason="timeout")
    let matched = d.match_cancel(msg)
    assert_true(matched is Some((@moonjrpc.Num(7.0, ..), _)))
  }
}

///|
test "progress hub and bounded subscription backpressure" {
  let hub = @moonjrpc.ProgressHub::new()
  let seen : Array[Json] = []
  let tok = @moonjrpc.ProgressToken::Text("work-1")
  hub.watch(tok, fn(v) { seen.push(v) })
  let msg = @moonjrpc.progress_notice(tok, Json::number(50.0))
  guard @moonjrpc.parse_progress(msg) is Some(ev) else {
    abort("expected progress event")
  }
  assert_true(hub.dispatch(ev))
  assert_eq(seen, [Json::number(50.0)])

  let s_old : @moonjrpc.Subscription[Int32] = @moonjrpc.Subscription::new(
    cap=2,
    policy=@moonjrpc.DropOldest,
  )
  assert_true(s_old.push(1))
  assert_true(s_old.push(2))
  assert_true(s_old.push(3))
  assert_eq(s_old.dropped(), 1L)
  assert_eq(s_old.drain(), [2, 3])

  let sh = @moonjrpc.SubscriptionHub::new()
  let sub = sh.open("sub-1", cap=2, policy=@moonjrpc.DropNewest)
  assert_true(sh.publish("sub-1", Json::number(1.0)))
  assert_true(sh.publish("sub-1", Json::number(2.0)))
  assert_true(!sh.publish("sub-1", Json::number(3.0)))
  assert_eq(sub.dropped(), 1L)
  assert_true(sh.unsubscribe("sub-1"))
  assert_true(!sh.publish("sub-1", Json::number(4.0)))
}

///|
async test "openrpc discover and stub generator" {
  let router = @moonjrpc.Router::new()
  let info = @moonjrpc.ServiceInfo::new("demo", "1.0.0", description="demo rpc")
  router.call("ping", fn(_ctx, _params) { Json::string("pong") })
  router.with_openrpc_discover(info)
  let reply = router.answer(
    @moonjrpc.Call(id=@moonjrpc.Id::int(1), name="rpc.discover", params=None),
  )
  guard reply is Some(@moonjrpc.Reply(result=Object(doc), ..)) else {
    abort("expected OpenRPC document")
  }
  assert_eq(doc.get("openrpc"), Some(Json::string("1.3.2")))
  let stub = @moonjrpc.render_stub("math", [
    @moonjrpc.StubSpec::new(
      "add",
      "math/add",
      param_type="Json",
      result_type="Json",
    ),
  ])
  assert_true(stub.contains("pub async fn math_add"))
}
