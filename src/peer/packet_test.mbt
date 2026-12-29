///|
async test "memory_pair and tap support bidirectional reverse call via Router" {
  let (left_raw, right_raw) = @peer.memory_pair(cap=16)
  let seen_out : Array[String] = []
  let left = @peer.tap(left_raw, on_write=fn(s) { seen_out.push(s) })

  let server_router = @moonjrpc.Router::new()
  server_router.call("ask_client", async fn(ctx, _params) {
    let ans = ctx
      .get_caller()
      .call("client/echo", Some(Json::array([Json::string("hi")])))
    ans
  })

  let client_router = @moonjrpc.Router::new()
  client_router.call("client/echo", fn(_ctx, params) {
    params.unwrap_or(Json::null())
  })

  let server_peer = @peer.Peer::new(right_raw, router=server_router)
  let client_peer = @peer.Peer::new(left, router=client_router)

  @async.with_task_group(async fn(group) {
    let s_task = group.spawn(async fn() { server_peer.run() })
    let c_task = group.spawn(async fn() { client_peer.run() })
    let res = client_peer.call("ask_client")
    assert_eq(res, Json::array([Json::string("hi")]))
    assert_true(seen_out.length() >= 2)
    s_task.cancel()
    c_task.cancel()
  })
}

///|
async test "peer call_handle cancel propagates via lsp CancelDialect" {
  let (left, right) = @peer.memory_pair(cap=16)
  let dialect = @moonjrpc.CancelDialect::lsp()
  let mut was_cancelled = false

  let server_router = @moonjrpc.Router::new()
  server_router.call("slow", async fn(ctx, _params) {
    for _ in 0..<50 {
      if ctx.cancel.is_cancelled() {
        was_cancelled = true
        ctx.check_cancelled()
      }
      @async.sleep(2)
    }
    Json::string("done")
  })

  let server_peer = @peer.Peer::new(right, router=server_router, dialect~)
  let client_peer = @peer.Peer::new(left, dialect~)

  @async.with_task_group(async fn(group) {
    let s_task = group.spawn(async fn() { server_peer.run() })
    let c_task = group.spawn(async fn() { client_peer.run() })
    let handle = client_peer.call_handle("slow")
    @async.sleep(10)
    handle.cancel(reason="abort")
    let err = try {
      ignore(handle.wait())
      None
    } catch {
      e => Some(e)
    }
    assert_true(err is Some(@moonjrpc.Failed({ code: -32800, .. })))
    @async.sleep(20)
    assert_true(was_cancelled)
    s_task.cancel()
    c_task.cancel()
  })
}

///|
async test "peer enforces max_in_flight_outbound server_busy" {
  let (left, right) = @peer.memory_pair(cap=16)
  let limits = @moonjrpc.Limits::new(max_in_flight_outbound=1)
  let client = @peer.Peer::new(left, limits~)
  let server = @peer.Peer::new(right)

  @async.with_task_group(async fn(group) {
    let c_task = group.spawn(async fn() { client.run() })
    let s_task = group.spawn(async fn() { server.run() })
    let _h1 = client.call_handle("first")
    let busy = try {
      ignore(client.call_handle("second"))
      false
    } catch {
      @moonjrpc.Failed({ code: -32000, .. }) => true
      _ => false
    }
    assert_true(busy)
    c_task.cancel()
    s_task.cancel()
  })
}
