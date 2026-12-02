import LibTesseraPortRings
import LibTesseraTarwin
import TarwinABI

// Tarwin.md sections 10.5 and 16.3: a ring-backed port delivers
// completions through memory shared with the kernel.

extension LibTessera {
  /// `Port.wait` on a ring-backed port. Completions already in the ring are
  /// taken with no system call; the kernel is entered (`Port.enter`) only
  /// to sleep on an empty ring, with the same absolute deadline across
  /// spurious wakes. Returns 0 only for a poll of an empty ring.
  public mutating func portWait<D: NativePortRingDirectory>(
    _ port: Handle, out: UnsafeMutableBufferPointer<Completion>, deadline: UInt64,
    rings: inout D
  ) throws(TesseraError) -> Int {
    guard !out.isEmpty, out.count <= Int(UInt32.max) else { throw TesseraError(.invalidArgument) }
    let words = UnsafeMutableRawBufferPointer(out).bindMemory(to: UInt64.self)
    defer { _ = UnsafeMutableRawBufferPointer(out).bindMemory(to: Completion.self) }
    let result = NativePorts.wait(
      port.raw, into: words, deadline: deadline, directory: &rings, gate: &gate)
    do throws(TesseraError) {
      return Int(try checked(result).first)
    } catch {
      if error.code == .timeout, deadline == Deadline.poll { return 0 }
      throw error
    }
  }
}
