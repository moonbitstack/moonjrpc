///|
priv struct PacketFrames {
  recv : async () -> String?
  send : async (String) -> Unit
  limit : Int32
}

///|
impl Frames for PacketFrames with fn read(self) {
  match (self.recv)() {
    None => None
    Some(text) => {
      let n = @utf8.encode(text).length()
      if n > self.limit {
        raise @moonjrpc.TooLong(limit=self.limit, got=n.to_int64())
      }
      Some(text)
    }
  }
}

///|
impl Frames for PacketFrames with fn write(self, text) {
  let n = @utf8.encode(text).length()
  if n > self.limit {
    raise @moonjrpc.TooLong(limit=self.limit, got=n.to_int64())
  }
  (self.send)(text)
}

///|
/// Discrete message-packet adapter for WebSocket, `MessagePort`, WebRTC DataChannel,
/// or any transport that preserves message boundaries without `Content-Length` framing.
pub fn packet(
  recv : async () -> String?,
  send : async (String) -> Unit,
  limit~ : Int32 = limit,
) -> &Frames {
  ({ recv, send, limit, } : PacketFrames)
}

///|
priv struct MemoryFrames {
  inbox : @aqueue.Queue[String?]
  outbox : @aqueue.Queue[String?]
}

///|
impl Frames for MemoryFrames with fn read(self) {
  self.inbox.get()
}

///|
impl Frames for MemoryFrames with fn write(self, text) {
  self.outbox.put(Some(text))
}

///|
/// Create a deterministic in-memory full-duplex pair of `&Frames` endpoints
/// for zero-socket unit and integration testing.
pub fn memory_pair(cap~ : Int32 = 64) -> (&Frames, &Frames) {
  let kind = if cap < 1 {
    @aqueue.Kind::Unbounded
  } else {
    @aqueue.Kind::Blocking(cap)
  }
  let a_to_b : @aqueue.Queue[String?] = @aqueue.Queue::Queue(kind~)
  let b_to_a : @aqueue.Queue[String?] = @aqueue.Queue::Queue(kind~)
  let left : &Frames = ({ inbox: b_to_a, outbox: a_to_b, } : MemoryFrames)
  let right : &Frames = ({ inbox: a_to_b, outbox: b_to_a, } : MemoryFrames)
  (left, right)
}

///|
priv struct TapFrames {
  inner : &Frames
  on_read : ((String) -> Unit)?
  on_write : ((String) -> Unit)?
}

///|
impl Frames for TapFrames with fn read(self) {
  match self.inner.read() {
    Some(text) => {
      if self.on_read is Some(cb) {
        cb(text)
      }
      Some(text)
    }
    None => None
  }
}

///|
impl Frames for TapFrames with fn write(self, text) {
  if self.on_write is Some(cb) {
    cb(text)
  }
  self.inner.write(text)
}

///|
/// Wrap any `&Frames` transport to observe raw inbound and outbound messages
/// without altering wire behavior.
pub fn tap(
  inner : &Frames,
  on_read? : (String) -> Unit,
  on_write? : (String) -> Unit,
) -> &Frames {
  ({ inner, on_read, on_write, } : TapFrames)
}
