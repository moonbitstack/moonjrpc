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
