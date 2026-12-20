#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Android)
  import Android
#endif

/// The advisory lock a spool writer holds on the segment it writes, which
/// tells a reader whether the writer is still alive. Where the platform has
/// no `flock` (WASI), a process is its only writer and reader, and every
/// segment counts as unlocked.
enum SegmentLock {
  /// Takes the exclusive lock on `descriptor` without waiting.
  static func hold(_ descriptor: Int32) {
    #if !os(WASI) && !os(Windows)
      _ = flock(descriptor, LOCK_EX | LOCK_NB)
    #endif
  }

  /// Whether no one holds the lock on `descriptor`'s file.
  static func isFree(_ descriptor: Int32) -> Bool {
    #if os(WASI) || os(Windows)
      return true
    #else
      guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return false }
      _ = flock(descriptor, LOCK_UN)
      return true
    #endif
  }
}
