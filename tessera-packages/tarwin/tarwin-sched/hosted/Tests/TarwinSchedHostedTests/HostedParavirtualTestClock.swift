import Foundation

/// Host monotonic time for test-side bounded startup waits. This is only a
/// timeout clock: scheduler behavior under test is read from hosted machine
/// evidence rather than from wall-clock timing.
func hostMonotonicNanos() -> UInt64 {
  var now = timespec()
  clock_gettime(CLOCK_MONOTONIC, &now)
  return UInt64(now.tv_sec) * 1_000_000_000 + UInt64(now.tv_nsec)
}
