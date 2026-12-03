import TarwinSync

/// Per-CPU reader storage for the epoch tests, as a kernel composition lays
/// it out: one initialized slot per CPU, pinned for the domain's lifetime.
final class EpochSlots: @unchecked Sendable {
  let buffer: UnsafeMutableBufferPointer<EpochReaderSlot>

  init(_ count: Int = 8) {
    buffer = .allocate(capacity: count)
    for i in 0..<count { (buffer.baseAddress! + i).initialize(to: EpochReaderSlot()) }
  }

  deinit {
    buffer.deinitialize()
    buffer.deallocate()
  }
}
