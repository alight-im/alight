import LibTesseraRandom
import LibTesseraTarwin
import TarwinABI
import TarwinRandomCore

// LibTessera.md section 19, Tarwin.md section 31: the kernel's ChaCha20
// generator seeds one generator per thread, which is thrown away and
// reseeded when the kernel reports a new virtual-machine generation (a
// snapshot restore), so no two restored copies ever share output.

/// Where the kernel publishes the current random epoch (the shared page's
/// generation observation). Nil while it is mid-update or unavailable.
public protocol RandomEpochSource {
  func current() -> RandomEpoch?
}

/// One thread's generator. Keep exactly one per thread, in thread-local
/// storage; it is not safe to share.
public struct ThreadRandom: ~Copyable {
  private var generator = NativeRandom()
  public init() {}

  /// `Random.fill`: fills `out` with cryptographically secure bytes. On any
  /// failure the buffer holds zeros, never partial or stale output.
  public mutating func randomFill<G: NativeGate, E: RandomEpochSource>(
    _ out: UnsafeMutableRawBufferPointer, kernel: inout LibTessera<G>, epoch: E
  ) throws(TesseraError) {
    if out.isEmpty { return }
    let result = generator.fill(out, gate: &kernel.gate, epoch: { epoch.current() })
    if result.status != 0 {
      for i in out.indices { out[i] = 0 }
    }
    _ = try checked(result)
  }
}
