import TarwinABI
import TarwinSyscall

public protocol RandomCallContext {
  var userRange: Range<UInt64> { get }
  /// Fill kernel memory from the seeded cryptographic random source.
  mutating func randomBytes(into: UnsafeMutableRawBufferPointer) -> Bool
  /// Copy through the fault-recoverable unprivileged user accessor.
  mutating func writeBytes(to: UInt64, from: UnsafeRawBufferPointer) -> Bool
}

public struct RandomCalls<C: RandomCallContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.randomFill ? 2 : nil
  }
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it. Buffers are kernel scratch,
  // sliced only inside the size they were made with; a user address is never
  // turned into a pointer and goes to the context's fault-recoverable copy.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.randomFill else { return Self.error(10) }
    guard words.count == 2 else { return Self.error(1) }
    let address = unsafe words[0], count = unsafe words[1]
    guard userBufferInRange(
      address, count, context.userRange.lowerBound, context.userRange.upperBound)
    else { return Self.error(1) }
    var storage: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) =
      (0, 0, 0, 0, 0, 0, 0, 0)
    var done: UInt64 = 0
    while done < count {
      let chunk = min(UInt64(64), count - done)
      var randomFailed = false
      let copied = withUnsafeMutableBytes(of: &storage) { raw -> Bool in
        let exact = unsafe UnsafeMutableRawBufferPointer(rebasing: raw[..<Int(chunk)])
        guard unsafe context.randomBytes(into: exact) else {
          randomFailed = true
          return false
        }
        return unsafe context.writeBytes(to: address + done, from: UnsafeRawBufferPointer(exact))
      }
      if randomFailed { return Self.error(23) }
      guard copied else { return Self.error(1) }
      done += chunk
    }
    return CallResult()
  }
}
