import TarwinABI
import TarwinSyscall

/// Kernel boundary for System.info. The implementation owns the shared
/// read-only page the structs are produced from; the provider validates the
/// wire shape and copies through the fault-recoverable user accessor.
public protocol SystemInfoContext {
  var userRange: Range<UInt64> { get }
  mutating func writeBytes(to: UInt64, from: UnsafeRawBufferPointer) -> Bool
  /// Fill scratch with the requested topic version. Only topic 0...5 version
  /// 1 exists; the provider rejects everything else before asking.
  mutating func copyInfo(topic: UInt32, version: UInt32, into: UnsafeMutableRawBufferPointer)
}

/// Struct size for one validated topic. The table is a jump-free constant
/// function rather than a Swift array so the kernel provider remains usable in
/// the no-allocation Embedded Swift profile.
public func systemInfoTopicSize(_ topic: UInt32) -> UInt64 {
  switch topic {
  case 0: return 32
  case 1: return 64
  case 2: return 32
  case 3: return 32
  case 4: return 96
  case 5: return 32
  default: return 0
  }
}

/// System.info is synchronous: the structs live in a shared read-only page
/// and the call copies the requested one out. Version 1 is the only version
/// of every topic; anything else is InvalidArgument, since a version the
/// kernel does not serve can never produce meaningful bytes.
public struct SystemInfoCalls<C: SystemInfoContext>: CallProvider {

  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.systemInfo ? 4 : nil
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }

  private static func error(_ code: UInt32, detail: UInt64 = 0) -> CallResult {
    CallResult(status: syscallStatus(code, 1), detail: detail)
  }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.systemInfo else { return Self.error(10) }
    guard words.count == 4, let topic = UInt32(exactly: words[0]), topic <= 5,
      let version = UInt32(exactly: words[1]), version == 1
    else { return Self.error(1) }
    let required = systemInfoTopicSize(topic)
    let address = words[2], available = words[3]
    guard userBufferInRange(
      address, min(available, required), context.userRange.lowerBound, context.userRange.upperBound)
    else { return Self.error(1) }
    var storage: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
      UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    return withUnsafeMutableBytes(of: &storage) { raw in
      let scratch = UnsafeMutableRawBufferPointer(rebasing: raw[..<Int(required)])
      context.copyInfo(topic: topic, version: version, into: scratch)
      guard available >= required else {
        // Report the required size without writing: a partial struct is
        // meaningless to versioned readers.
        return Self.error(7, detail: required)
      }
      guard context.writeBytes(to: address, from: UnsafeRawBufferPointer(scratch)) else {
        return Self.error(1)
      }
      return CallResult(first: required)
    }
  }
}
