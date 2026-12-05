import TarwinABI
import TarwinSyscall

public extension ChannelUserInput {
  /// Copy an Appendix A.3 system-call argument tail through this immutable
  /// user-input boundary. The tail is not a channel message capture: it is
  /// the dispatcher's argument block, gathered before invocation can take
  /// an object lock. Its span rule is exactly the system-call tail rule.
  ///
  /// The memory owner may be value state, so this is a mutating operation:
  /// the caller writes the advanced owner back into its context whether the
  /// copy succeeds or faults.
  // Invariant: `destination` is the dispatcher's private kernel scratch; the
  // copy writes only its indices after the captured word count matches it.
  mutating func copyUserWordsThroughImmutableInput(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    guard !destination.isEmpty else { return true }
    guard UInt64(destination.count) <= UInt64.max / 8 else { return false }
    let byteCount = UInt64(destination.count) * 8
    guard syscallTailInRange(
      address, byteCount, userRange.lowerBound, userRange.upperBound)
    else { return false }
    let range = address..<(address + byteCount)
    var copied = false
    let captured = unsafe withCaptured(names: range, bytes: nil) { words, _ in
      guard words.count == destination.count else {
        return CallResult(status: syscallStatus(1, 1))
      }
      for index in destination.indices { unsafe destination[index] = words[index] }
      copied = true
      return CallResult()
    }
    return captured != nil && copied
  }
}
