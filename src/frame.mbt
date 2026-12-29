///|
/// Wire framing mode for the pure Sans-I/O `Deframer` and `encode_frame`.
#derive(Eq, Debug)
pub(all) enum FrameMode {
  /// LSP base protocol MIME headers (`Content-Length: N\r\n\r\n<body>`).
  ContentLength
  /// Newline-delimited JSON (`<json>\n`), used by MCP and ACP stdio transports.
  Ndjson
  /// Discrete message packets (WebSocket, `MessagePort`, WebRTC DataChannel).
  Packet
}

///|
/// Decode UTF-8 bytes into a `String`, replacing invalid byte sequences with U+FFFD
/// so malformed input fails cleanly at JSON parsing time.
fn decode_utf8_lossy(bytes : Bytes) -> String {
  @utf8.decode(bytes) catch {
    _ => "\u{FFFD}"
  }
}

///|
/// Parse the `Content-Length` header value from a header block.
/// Header names are matched ASCII case-insensitively; extra headers such as
/// `Content-Type` are accepted and ignored.
pub fn parse_content_length(headers : StringView) -> Int64 raise Failed {
  for line in headers.split("\r\n") {
    guard line.find(":") is Some(at) else {
      raise Malformed("header without a colon: \{line}")
    }
    if line[:at].to_lower() == "content-length" {
      let digits = line[at + 1:].trim(chars=" \t")
      guard !digits.is_empty() && digits.length() <= 10 else {
        raise Malformed("bad Content-Length: \{line}")
      }
      let mut length = 0L
      for digit in digits {
        guard digit is ('0'..<='9') else {
          raise Malformed("bad Content-Length: \{line}")
        }
        length = length * 10 + (digit.to_int() - '0'.to_int()).to_int64()
      }
      return length
    }
  }
  raise Malformed("no Content-Length")
}

///|
/// Encode a single JSON-RPC payload according to `mode`.
pub fn encode_frame(
  payload : StringView,
  mode~ : FrameMode = ContentLength,
  content_type? : String,
) -> Bytes {
  let body = @utf8.encode(payload)
  match mode {
    Packet => body
    Ndjson => {
      let out : Array[Byte] = Array(capacity=body.length() + 1)
      for i in 0..<body.length() {
        out.push(body[i])
      }
      out.push(b'\n')
      Bytes::from_array(out)
    }
    ContentLength => {
      let header = match content_type {
        Some(ct) =>
          "Content-Length: \{body.length()}\r\nContent-Type: \{ct}\r\n\r\n"
        None => "Content-Length: \{body.length()}\r\n\r\n"
      }
      let hb = @utf8.encode(header)
      let out : Array[Byte] = Array(capacity=hb.length() + body.length())
      for i in 0..<hb.length() {
        out.push(hb[i])
      }
      for i in 0..<body.length() {
        out.push(body[i])
      }
      Bytes::from_array(out)
    }
  }
}

///|
/// Pure Sans-I/O incremental byte deframer. Accepts arbitrary chunk sizes (including
/// 1-byte fragments) and enforces the byte budget before buffering unbounded data.
pub struct Deframer {
  mode : FrameMode
  limit : Int32
  mut store : FixedArray[Byte]
  mut start : Int32
  mut stop : Int32
  mut searched : Int32
  mut body_len : Int32?
}

///|
/// Create a new `Deframer` for `mode` with a maximum frame size of `limit` bytes.
pub fn Deframer::new(
  mode~ : FrameMode = ContentLength,
  limit~ : Int32 = default_max_frame_bytes,
) -> Deframer {
  {
    mode,
    limit,
    store: FixedArray::make(4096, b'\x00'),
    start: 0,
    stop: 0,
    searched: 0,
    body_len: None,
  }
}

///|
/// Number of unread bytes currently buffered inside this deframer.
pub fn Deframer::buffered(self : Deframer) -> Int32 {
  self.stop - self.start
}

///|
/// Reset buffered state and pending header length.
pub fn Deframer::reset(self : Deframer) -> Unit {
  self.start = 0
  self.stop = 0
  self.searched = 0
  self.body_len = None
}

///|
fn Deframer::append(self : Deframer, chunk : BytesView) -> Unit {
  let n = chunk.length()
  if n == 0 {
    return
  }
  let used = self.stop - self.start
  if self.stop + n > self.store.length() {
    let needed = used + n
    let mut cap = self.store.length()
    if cap < 16 {
      cap = 16
    }
    while cap < needed {
      cap *= 2
    }
    let next = if cap == self.store.length() {
      self.store
    } else {
      FixedArray::make(cap, b'\x00')
    }
    if used > 0 {
      FixedArray::blit_to(self.store, next, len=used, src_offset=self.start)
    }
    self.store = next
    self.searched -= self.start
    if self.searched < 0 {
      self.searched = 0
    }
    self.start = 0
    self.stop = used
  }
  for i in 0..<n {
    self.store[self.stop + i] = chunk[i]
  }
  self.stop += n
}

///|
fn Deframer::find(self : Deframer, mark : Bytes) -> Int32? {
  let last = self.stop - mark.length()
  let mut at = @cmp.maximum(self.start, self.searched)
  while at <= last {
    let mut same = true
    for i in 0..<mark.length() {
      if self.store[at + i] != mark[i] {
        same = false
        break
      }
    }
    if same {
      return Some(at - self.start)
    }
    at += 1
  }
  self.searched = at
  None
}

///|
fn Deframer::take(self : Deframer, n : Int32, skip : Int32) -> Bytes {
  let out = Bytes::makei(n, i => self.store[self.start + i])
  self.start += n + skip
  self.searched = self.start
  if self.start == self.stop {
    self.start = 0
    self.stop = 0
    self.searched = 0
  }
  out
}

///|
fn Deframer::check_limit(self : Deframer, got : Int32) -> Unit raise Failed {
  if got > self.limit {
    raise TooLong(limit=self.limit, got=got.to_int64())
  }
}

///|
/// Feed `chunk` into the deframer and return all complete JSON-RPC message texts
/// extracted so far. Raises `TooLong` immediately if a frame exceeds `limit`, or
/// `Malformed` if a `Content-Length` header block is invalid.
pub fn Deframer::push(
  self : Deframer,
  chunk : BytesView,
) -> Array[String] raise Failed {
  let out : Array[String] = []
  match self.mode {
    Packet => {
      let n = chunk.length()
      self.check_limit(n)
      if n > 0 {
        let bytes = Bytes::makei(n, i => chunk[i])
        out.push(decode_utf8_lossy(bytes))
      }
    }
    Ndjson => {
      self.append(chunk)
      while true {
        match self.find(b"\n") {
          Some(at) => {
            self.check_limit(at)
            let text = decode_utf8_lossy(self.take(at, 1))
              .trim(chars=" \t\r")
              .to_owned()
            if !text.is_empty() {
              out.push(text)
            }
          }
          None => {
            self.check_limit(self.buffered())
            break
          }
        }
      }
    }
    ContentLength => {
      self.append(chunk)
      let mark = b"\r\n\r\n"
      while true {
        match self.body_len {
          None =>
            match self.find(mark) {
              Some(at) => {
                self.check_limit(at)
                let headers = decode_utf8_lossy(self.take(at, mark.length()))
                let length = parse_content_length(headers)
                if length > self.limit.to_int64() {
                  raise TooLong(limit=self.limit, got=length)
                }
                self.body_len = Some(length.to_int())
              }
              None => {
                self.check_limit(self.buffered())
                break
              }
            }
          Some(len) => {
            if self.buffered() < len {
              break
            }
            let body = self.take(len, 0)
            self.body_len = None
            out.push(decode_utf8_lossy(body))
          }
        }
      }
    }
  }
  out
}

///|
/// Signal end-of-stream and flush any trailing partial frame.
/// For `Ndjson`, a non-empty trailing line without `\n` is returned.
/// For `ContentLength`, leftover incomplete headers or body raise `Malformed`.
pub fn Deframer::finish(self : Deframer) -> Array[String] raise Failed {
  let out : Array[String] = []
  match self.mode {
    Packet => ()
    Ndjson => {
      let rem = self.buffered()
      if rem > 0 {
        self.check_limit(rem)
        let text = decode_utf8_lossy(self.take(rem, 0))
          .trim(chars=" \t\r")
          .to_owned()
        if !text.is_empty() {
          out.push(text)
        }
      }
    }
    ContentLength =>
      match self.body_len {
        Some(_) => {
          self.reset()
          raise Malformed("the input ended inside a message")
        }
        None =>
          if self.buffered() > 0 {
            self.reset()
            raise Malformed("the input ended inside the headers")
          }
      }
  }
  out
}

///|
pub extend FrameMode with Eq::{not_equal, equal}

///|
pub extend FrameMode with Debug::{to_repr}
