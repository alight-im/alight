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
    // One scratch allocation per call: 64 bytes for the subsystem, 64 for
    // the category and up to 4 KiB for the message, laid end to end.
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4224, alignment: 8)
    defer { scratch.deallocate() }
    let pieces = [
      (words[1], words[2], UnsafeMutableRawBufferPointer(rebasing: scratch[0..<64])),
      (words[3], words[4], UnsafeMutableRawBufferPointer(rebasing: scratch[64..<128])),
      (words[5], words[6], UnsafeMutableRawBufferPointer(rebasing: scratch[128..<4224])),
    ]
    for (address, count, storage) in pieces {
      guard count <= UInt64(storage.count),
        userBufferInRange(address, count, context.userRange.lowerBound, context.userRange.upperBound)
      else { return Self.error(1) }
      if count != 0 {
        guard context.readBytes(
          from: address,
          into: UnsafeMutableRawBufferPointer(rebasing: storage[..<Int(count)]))
        else { return Self.error(1) }
      }
    }
    context.appendRecord(
      level: level,
      subsystem: UnsafeRawBufferPointer(rebasing: scratch[0..<Int(words[2])]),
      category: UnsafeRawBufferPointer(rebasing: scratch[64..<64 + Int(words[4])]),
      message: UnsafeRawBufferPointer(rebasing: scratch[128..<128 + Int(words[6])]))
    return CallResult()
  }
}
