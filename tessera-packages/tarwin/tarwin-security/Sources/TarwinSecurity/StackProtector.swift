// The kernel stack protector's guard value (Tarwin.md section 25.2, "Heap
// and stack safety"). The compiler places the guard between a frame's
// buffers and its saved return state and compares it before returning; the
// kernel supplies the value and the failure path. The symbols themselves
// live in `stack-protector/StackProtectorRuntime.swift`, which is compiled
// only into the kernel: a hosted test process already has its C library's.

/// Derive the guard from 64 bits of boot entropy. The lowest-addressed byte
/// is zero, so a string copy that overruns a buffer stops at the guard rather
/// than reading or reproducing it; the other 56 bits stay secret. Nil when
/// those bits are all zero: the caller draws again, never installs a
/// guessable guard.
public func kernelStackGuard(entropy: UInt64) -> UInt64? {
  let value = entropy & ~UInt64(0xff)
  guard value != 0 else { return nil }
  return value
}

/// Installs the guard exactly once per boot. The guard may never change
/// while a protected frame is live: that frame would compare against a
/// different value and fail. Boot therefore installs it from the entry
/// routine that never returns, before any other CPU or thread runs.
public struct StackGuardInstallation {
  public private(set) var installed = false

  public init() {}

  /// Draw entropy until a usable guard results, store it, and close the
  /// installation. `drawEntropy` returns nil when the platform entropy source
  /// fails; `attempts` bounds the draws. False, with nothing stored, when the
  /// guard was already installed or no usable value was drawn: the boot is
  /// then not hardened and user code must not run.
  public mutating func install(
    attempts: Int, drawEntropy: () -> UInt64?, store: (UInt64) -> Void
  ) -> Bool {
    guard !installed, attempts > 0 else { return false }
    for _ in 0..<attempts {
      guard let entropy = drawEntropy() else { return false }
      if let value = kernelStackGuard(entropy: entropy) {
        store(value)
        installed = true
        return true
      }
    }
    return false
  }
}
