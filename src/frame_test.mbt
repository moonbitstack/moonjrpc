///|
test "deframer content_length handles 1-byte fragments and mime headers" {
  let payload = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}"
  let wire = @moonjrpc.encode_frame(
    payload,
    mode=@moonjrpc.ContentLength,
    content_type="application/vscode-jsonrpc; charset=utf-8",
  )
  let df = @moonjrpc.Deframer::new(mode=@moonjrpc.ContentLength)
  let got : Array[String] = []
  for i in 0..<wire.length() {
    let chunk = wire[i:i + 1]
    for msg in df.push(chunk) {
      got.push(msg)
    }
  }
  assert_eq(got, [payload])
  assert_eq(df.finish(), [])
  assert_eq(df.buffered(), 0)
}

///|
test "deframer ndjson handles blank lines and trailing frame without newline" {
  let df = @moonjrpc.Deframer::new(mode=@moonjrpc.Ndjson)
  let part1 = @utf8.encode("\n  {\"a\":1}\r\n\n{\"b\":")
  let part2 = @utf8.encode("2}")
  let first = df.push(part1)
  assert_eq(first, ["{\"a\":1}"])
  let second = df.push(part2)
  assert_eq(second, [])
  assert_eq(df.finish(), ["{\"b\":2}"])
}

///|
test "deframer packet roundtrips and enforces limit" {
  let df = @moonjrpc.Deframer::new(mode=@moonjrpc.Packet, limit=16)
  let ok = @moonjrpc.encode_frame("{\"ok\":true}", mode=@moonjrpc.Packet)
  assert_eq(df.push(ok), ["{\"ok\":true}"])
  let big = @moonjrpc.encode_frame(
    "{\"too\":\"long payload\"}",
    mode=@moonjrpc.Packet,
  )
  let raised = try {
    ignore(df.push(big))
    false
  } catch {
    @moonjrpc.TooLong(limit=16, got=_) => true
    _ => false
  }
  assert_true(raised)
}

///|
test "deframer content_length rejects truncated stream and oversized body" {
  let df = @moonjrpc.Deframer::new(mode=@moonjrpc.ContentLength, limit=32)
  let raised_len = try {
    ignore(df.push(@utf8.encode("Content-Length: 99\r\n\r\n")))
    false
  } catch {
    @moonjrpc.TooLong(limit=32, got=99L) => true
    _ => false
  }
  assert_true(raised_len)

  let df2 = @moonjrpc.Deframer::new(mode=@moonjrpc.ContentLength)
  ignore(df2.push(@utf8.encode("Content-Length: 10\r\n\r\nabc")))
  let raised_eof = try {
    ignore(df2.finish())
    false
  } catch {
    @moonjrpc.Malformed(_) => true
    _ => false
  }
  assert_true(raised_eof)
}

///|
test "parse_content_length is case insensitive and rejects bad headers" {
  let n = @moonjrpc.parse_content_length("X-Custom: ok\r\ncontent-length:  42 ")
  assert_eq(n, 42L)
  let bad = try {
    ignore(@moonjrpc.parse_content_length("Content-Length: abc"))
    false
  } catch {
    @moonjrpc.Malformed(_) => true
    _ => false
  }
  assert_true(bad)
}
