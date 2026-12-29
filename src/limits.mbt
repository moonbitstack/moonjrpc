///|
/// Server busy / backpressure error code (`-32000`, implementation-defined server error range).
pub let server_busy : Int32 = -32000

///|
/// LSP 3.17 collaborative request cancellation error code (`-32800`).
pub let request_cancelled : Int32 = -32800

///|
/// Default maximum frame payload size in bytes (64 MiB).
pub let default_max_frame_bytes : Int32 = 67108864

///|
/// Default maximum number of items accepted in a single JSON-RPC batch array.
pub let default_max_batch_size : Int32 = 1024

///|
/// Default maximum number of concurrent inbound calls accepted by a peer.
pub let default_max_in_flight_inbound : Int32 = 256

///|
/// Default maximum number of concurrent outbound calls allowed by a peer or session.
pub let default_max_in_flight_outbound : Int32 = 256

///|
/// Default per-call timeout in milliseconds (60 seconds).
pub let default_timeout_ms : Int32 = 60000

///|
/// Three-layer merged JSON-RPC transport and session limits (`Preset < Config < Flat`).
#derive(Eq, Debug)
pub(all) struct Limits {
  max_frame_bytes : Int32
  max_batch_size : Int32
  max_in_flight_inbound : Int32
  max_in_flight_outbound : Int32
  timeout_ms : Int32?
  allow_batch : Bool
}

///|
/// Construct a `Limits` value using safe production defaults for omitted fields.
pub fn Limits::new(
  max_frame_bytes~ : Int32 = default_max_frame_bytes,
  max_batch_size~ : Int32 = default_max_batch_size,
  max_in_flight_inbound~ : Int32 = default_max_in_flight_inbound,
  max_in_flight_outbound~ : Int32 = default_max_in_flight_outbound,
  timeout_ms~ : Int32? = Some(default_timeout_ms),
  allow_batch~ : Bool = true,
) -> Limits {
  {
    max_frame_bytes,
    max_batch_size,
    max_in_flight_inbound,
    max_in_flight_outbound,
    timeout_ms,
    allow_batch,
  }
}

///|
/// Strict preset suitable for untrusted public endpoints (4 MiB frame, 64 batch, 32 in-flight).
pub fn Limits::strict() -> Limits {
  Limits::new(
    max_frame_bytes=4194304,
    max_batch_size=64,
    max_in_flight_inbound=32,
    max_in_flight_outbound=32,
    timeout_ms=Some(15000),
    allow_batch=false,
  )
}

///|
pub impl Default for Limits with fn default() {
  Limits::new()
}

///|
pub impl @moonknob.Mergeable for Limits with fn merge_into(
  self,
  extra,
  m,
  prefix,
) {
  {
    max_frame_bytes: m.pick(
      @moonknob.Merge::scoped_name(prefix, "max_frame_bytes"),
      self.max_frame_bytes,
      Some(extra.max_frame_bytes),
    ),
    max_batch_size: m.pick(
      @moonknob.Merge::scoped_name(prefix, "max_batch_size"),
      self.max_batch_size,
      Some(extra.max_batch_size),
    ),
    max_in_flight_inbound: m.pick(
      @moonknob.Merge::scoped_name(prefix, "max_in_flight_inbound"),
      self.max_in_flight_inbound,
      Some(extra.max_in_flight_inbound),
    ),
    max_in_flight_outbound: m.pick(
      @moonknob.Merge::scoped_name(prefix, "max_in_flight_outbound"),
      self.max_in_flight_outbound,
      Some(extra.max_in_flight_outbound),
    ),
    timeout_ms: m.pick(
      @moonknob.Merge::scoped_name(prefix, "timeout_ms"),
      self.timeout_ms,
      Some(extra.timeout_ms),
    ),
    allow_batch: m.pick(
      @moonknob.Merge::scoped_name(prefix, "allow_batch"),
      self.allow_batch,
      Some(extra.allow_batch),
    ),
  }
}

///|
/// Resolve effective `Limits` with `@moonknob` precedence (`Preset < Config < Flat`).
#callsite(autofill(loc))
pub fn Limits::resolve(
  config? : Limits,
  max_frame_bytes? : Int32,
  max_batch_size? : Int32,
  max_in_flight_inbound? : Int32,
  max_in_flight_outbound? : Int32,
  timeout_ms? : Int32?,
  allow_batch? : Bool,
  wins~ : @moonknob.Wins = @moonknob.Wins::Extra,
  clash~ : @moonknob.OnClash[Limits] = @moonknob.OnClash::Ignore,
  loc~ : SourceLoc,
) -> Limits {
  let preset = Limits::new()
  let m = @moonknob.Merge::new(wins)
  let base = match config {
    None => preset
    Some(cfg) => m.combine(preset, cfg)
  }
  let merged : Limits = {
    max_frame_bytes: m.pick(
      "max_frame_bytes",
      base.max_frame_bytes,
      max_frame_bytes,
    ),
    max_batch_size: m.pick(
      "max_batch_size",
      base.max_batch_size,
      max_batch_size,
    ),
    max_in_flight_inbound: m.pick(
      "max_in_flight_inbound",
      base.max_in_flight_inbound,
      max_in_flight_inbound,
    ),
    max_in_flight_outbound: m.pick(
      "max_in_flight_outbound",
      base.max_in_flight_outbound,
      max_in_flight_outbound,
    ),
    timeout_ms: m.pick("timeout_ms", base.timeout_ms, timeout_ms),
    allow_batch: m.pick("allow_batch", base.allow_batch, allow_batch),
  }
  m.settle(clash, base, merged, "moonjrpc.Limits", loc~)
}

///|
/// Map a JSON-RPC 2.0 error code into `@moonward.ErrorClass`.
pub fn error_class_of_code(code : Int32) -> @moonward.ErrorClass {
  if code == server_busy {
    @moonward.Exceeded
  } else if code == parse_error ||
    code == invalid_request ||
    code == method_not_found ||
    code == invalid_params ||
    code == request_cancelled {
    @moonward.Refused
  } else {
    @moonward.Broken
  }
}

///|
/// Return the `@moonward.ErrorClass` for a `Failed` error.
pub fn Failed::error_class(self : Failed) -> @moonward.ErrorClass {
  match self {
    Failed(failure) => error_class_of_code(failure.code)
    TimedOut(_) | TooLong(_) => @moonward.Exceeded
    Closed(_) => @moonward.Broken
    Malformed(_) => @moonward.Refused
  }
}

///|
pub impl @moonward.ErrorClassified for Failed with fn error_class(self) {
  Failed::error_class(self)
}

///|
pub extend Limits with Eq::{not_equal, equal}

///|
pub extend Limits with Debug::{to_repr}

///|
pub extend Limits with Default::{default}

///|
pub extend Limits with @moonknob.Mergeable::{merge_into}
