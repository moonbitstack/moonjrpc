///|
test "limits resolve follows preset < config < flat precedence" {
  let cfg = @moonjrpc.Limits::new(max_batch_size=32, allow_batch=false)
  let eff = @moonjrpc.Limits::resolve(config=cfg, max_batch_size=16)
  assert_eq(eff.max_batch_size, 16)
  assert_eq(eff.allow_batch, false)
  assert_eq(eff.max_frame_bytes, @moonjrpc.default_max_frame_bytes)
  let strict = @moonjrpc.Limits::strict()
  assert_eq(strict.allow_batch, false)
  assert_eq(strict.max_in_flight_inbound, 32)
}

///|
test "failed maps cleanly to moonward ErrorClass" {
  assert_eq(
    @moonjrpc.error_class_of_code(@moonjrpc.server_busy),
    @moonward.Exceeded,
  )
  assert_eq(
    @moonjrpc.error_class_of_code(@moonjrpc.invalid_params),
    @moonward.Refused,
  )
  assert_eq(
    @moonjrpc.error_class_of_code(@moonjrpc.request_cancelled),
    @moonward.Refused,
  )
  assert_eq(
    @moonjrpc.error_class_of_code(@moonjrpc.internal_error),
    @moonward.Broken,
  )
  let timed : @moonjrpc.Failed = @moonjrpc.TimedOut(name="ping", limit=100)
  assert_eq(timed.error_class(), @moonward.Exceeded)
}

///|
test "session correlates out-of-order replies and evicts timeouts" {
  let s = @moonjrpc.Session::new(
    limits=@moonjrpc.Limits::new(timeout_ms=Some(50), max_in_flight_outbound=4),
  )
  let (id1, _msg1) = s.send_call("a", now_ms=10L)
  let (id2, _msg2) = s.send_call("b", now_ms=20L)
  assert_eq(s.in_flight_outbound(), 2)

  // Reply to id2 arrives before id1
  let evs = s.feed_text(
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":\"ok2\"}",
    now_ms=30L,
  )
  assert_eq(id2.key(), "n:2")
  assert_eq(evs, [
    @moonjrpc.OutboundReply(
      id=@moonjrpc.Num(2.0, repr=Some("2")),
      name="b",
      result=Json::string("ok2"),
    ),
  ])
  assert_eq(s.in_flight_outbound(), 1)

  // Not expired at t=59
  assert_eq(s.poll_timeouts(now_ms=59L), [])
  // Expired at t=60 (10 + 50)
  let expired = s.poll_timeouts(now_ms=60L)
  assert_eq(expired.length(), 1)
  assert_eq(expired[0].0.key(), id1.key())
  assert_eq(s.in_flight_outbound(), 0)
}

///|
test "session enforces inbound duplicate id and batch limits" {
  let s = @moonjrpc.Session::new(
    limits=@moonjrpc.Limits::new(max_batch_size=2, max_in_flight_inbound=2),
  )
  let e1 = s.feed_text(
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"work\"}",
    now_ms=0L,
  )
  assert_eq(e1.length(), 1)
  assert_eq(s.in_flight_inbound(), 1)

  // Duplicate id rejected
  let e2 = s.feed_text(
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"work\"}",
    now_ms=1L,
  )
  assert_true(e2[0] is @moonjrpc.DuplicateInbound(id=_))
  assert_true(
    e2[1]
    is @moonjrpc.SendMessage(
      @moonjrpc.Refusal(failure={ code: -32600, .. }, ..),
    ),
  )

  // Oversized batch (3 > 2) rejected with -32600
  let e3 = s.feed_text(
    "[{\"jsonrpc\":\"2.0\",\"method\":\"n1\"},{\"jsonrpc\":\"2.0\",\"method\":\"n2\"},{\"jsonrpc\":\"2.0\",\"method\":\"n3\"}]",
    now_ms=2L,
  )
  assert_true(
    e3[0]
    is @moonjrpc.SendMessage(
      @moonjrpc.Refusal(failure={ code: -32600, .. }, ..),
    ),
  )

  assert_true(
    s.complete_inbound(@moonjrpc.Id::int(10), Json::boolean(true)) is Some(_),
  )
  assert_eq(s.in_flight_inbound(), 0)
}
