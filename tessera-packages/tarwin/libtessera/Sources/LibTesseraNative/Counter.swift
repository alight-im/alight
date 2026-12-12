// Tarwin.md sections 10.4 and 17.1: the time page gives clock parameters,
// and the process reads the counter they are calibrated against itself.

@_extern(c, "libtessera_tarwin_counter")
private func readArchitecturalCounter() -> UInt64

/// The counter of the machine the process runs on: `CNTVCT_EL0`, the
/// invariant TSC or `time`, read in user mode by the one instruction in
/// `LibTesseraCounter` inside the architecture's ordering sequence. Earlier
/// time-page loads complete before the sample and the closing sequence load
/// cannot issue before it. This is the `CounterSource` of a process; the
/// kernel calibrates the time page against the same counter on every CPU.
public struct ArchitecturalCounter: CounterSource, Sendable {
  public init() {}
  @inline(__always)
  public func ticks() -> UInt64 { readArchitecturalCounter() }
}

extension TimePage where C == ArchitecturalCounter {
  /// The time page of this process, read with the machine's counter.
  public init?(page: UnsafeRawBufferPointer) {
    self.init(page: page, counter: ArchitecturalCounter())
  }
}
