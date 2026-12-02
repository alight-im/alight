import TarwinABI
import TarwinSyscall

/// Kernel boundary for Log.write. The implementation owns the ring buffer,
/// privacy redaction and Fault capture; the provider only validates the wire
/// shape and copies the three records fields in. Appending never fails: a
/// full ring drops its oldest record, never the newest.
public protocol LogCallContext {
  var userRange: Range<UInt64> { get }
  /// Copy through the fault-recoverable unprivileged user accessor.
  mutating func readBytes(from: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool
  mutating func appendRecord(
    level: UInt32, subsystem: UnsafeRawBufferPointer, category: UnsafeRawBufferPointer,
    message: UnsafeRawBufferPointer)
}

/// Log.write takes seven words: the level, then pointer/length pairs for
/// subsystem, category and message. Subsystem and category are at most 64
/// bytes, the message at most 4 KiB; any of them may be empty.
public struct LogCalls<C: LogCallContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.logWrite ? 7 : nil
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.logWrite else { return Self.error(10) }
    guard words.count == 7, let level = UInt32(exactly: words[0]), level <= 6 else {
      return Self.error(1)
    }
    // Fixed kernel scratch: 64 bytes for the subsystem, 64 for the category
    // and up to 4 KiB for the message, laid end to end. Log.write is a kernel
    // hot path, so it must not allocate or depend on the host runtime heap.
    var scratch = InlineArray<4224, UInt8>(repeating: 0)
    return withUnsafeMutableBytes(of: &scratch) { raw -> CallResult in
      let subsystemStorage = UnsafeMutableRawBufferPointer(rebasing: raw[0..<64])
      let categoryStorage = UnsafeMutableRawBufferPointer(rebasing: raw[64..<128])
      let messageStorage = UnsafeMutableRawBufferPointer(rebasing: raw[128..<4224])

      func copyPart(
        _ address: UInt64, _ count: UInt64,
        into storage: UnsafeMutableRawBufferPointer
      ) -> Bool {
        guard count <= UInt64(storage.count),
          userBufferInRange(address, count, context.userRange.lowerBound, context.userRange.upperBound)
        else { return false }
        if count == 0 { return true }
        return context.readBytes(
          from: address,
          into: UnsafeMutableRawBufferPointer(rebasing: storage[..<Int(count)]))
      }

      guard copyPart(words[1], words[2], into: subsystemStorage),
        copyPart(words[3], words[4], into: categoryStorage),
        copyPart(words[5], words[6], into: messageStorage)
      else { return Self.error(1) }
      context.appendRecord(
        level: level,
        subsystem: UnsafeRawBufferPointer(rebasing: raw[0..<Int(words[2])]),
        category: UnsafeRawBufferPointer(rebasing: raw[64..<64 + Int(words[4])]),
        message: UnsafeRawBufferPointer(rebasing: raw[128..<128 + Int(words[6])]))
      return CallResult()
    }
  }
}
