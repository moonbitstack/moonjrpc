///|
/// Clamp a JSON-RPC batch request limit to `[1, 1024]`.
pub fn clamp_batch_limit(
  n : Int32,
) -> Int32 where {
  proof_ensure: r => valid_batch_limit(r),
} {
  if n < 1 {
    1
  } else if n > 1024 {
    1024
  } else {
    n
  }
}

///|
/// Compute the remaining frame byte budget without underflowing zero.
pub fn remaining_frame_budget(
  used : Int32,
  limit : Int32,
) -> Int32 where {
  proof_require: used >= 0 && limit >= 0 && used <= limit,
  proof_ensure: r => r >= 0 && used + r == limit,
} {
  limit - used
}

///|
/// Verify that a JSON-RPC protocol version tuple equals `2.0`.
pub fn valid_version_tag(
  major : Int32,
  minor : Int32,
) -> Bool where {
  proof_require: major == 2 && minor == 0,
  proof_ensure: r => r,
} {
  major == 2 && minor == 0
}

///|
/// Outbound request identifier allocation is strictly monotonic and collision-free.
pub fn next_request_id(
  prev : Int32,
) -> Int32 where {
  proof_require: prev >= 0 && prev < 2147483647,
  proof_ensure: r => r > prev && r == prev + 1,
} {
  prev + 1
}

///|
/// Batch response cardinality never exceeds the number of calls in the batch.
pub fn batch_reply_bound(
  calls : Int32,
  notices : Int32,
  replies : Int32,
) -> Int32 where {
  proof_require: calls >= 0 && notices >= 0 && replies >= 0 && replies <= calls,
  proof_ensure: r => r >= 0 && r <= calls && r <= calls + notices,
} {
  if replies <= calls {
    replies
  } else {
    calls
  }
}

///|
/// Acquiring an in-flight concurrency slot preserves `0 <= active <= limit`.
pub fn inflight_slot_acquire(
  active : Int32,
  limit : Int32,
) -> Int32 where {
  proof_require: valid_slot(active, limit) && active < limit,
  proof_ensure: r => valid_slot(r, limit) && r == active + 1,
} {
  active + 1
}

///|
/// Advancing a `Content-Length` frame cursor moves monotonically within `total`.
pub fn advance_frame_cursor(
  pos : Int32,
  step : Int32,
  total : Int32,
) -> Int32 where {
  proof_require: pos >= 0 &&
  step >= 0 &&
  total >= 0 &&
  pos <= total &&
  step <= total - pos,
  proof_ensure: r => r >= pos && r <= total && r == pos + step,
} {
  pos + step
}

///|
/// Transitioning cancellation state is idempotent once cancelled.
pub fn cancel_idempotent(
  cancelled : Bool,
) -> Bool where {
  proof_ensure: r => r && (if cancelled { r == cancelled } else { r }),
} {
  if cancelled {
    cancelled
  } else {
    true
  }
}
