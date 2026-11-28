import TarwinABI
import TarwinSyscall

public enum ProcessLaunchOutcome {
  case submitted
  case invalidArgument
  case invalidHandle
  case wrongType
  case accessDenied
  case notEntitled
  case notFound
  case quotaExceeded
  case outOfMemory
}

/// Kernel boundary for Process.launch. The implementation resolves the
/// executable node (Read | Execute), the optional job handle and the port,
/// copies and validates the StartupEntry list — tags 1...2 and 15...4095 are
/// not the parent's to supply — moves the entry handles, and routes the
/// request to the Launcher. The provider validates the wire shape and the
/// user ranges before any of that, and copies the fixed 64-byte options
/// struct itself.
public protocol ProcessLaunchContext {
  var userRange: Range<UInt64> { get }
  mutating func readBytes(from: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool
  /// §9.3.2 ordering: resolve the executable (node, Read | Execute) and the
  /// completion port before any user memory is copied. Returns nil when both
  /// are usable. The job handle lives inside the options struct, so `launch`
  /// re-validates it against the copied value.
  mutating func preflight(executable: UInt64, job: UInt64, port: UInt64) -> ProcessLaunchOutcome?
  mutating func launch(
    executable: UInt64, name: UnsafeRawBufferPointer, arguments: UInt64,
    initialHandles: UInt64, initialCount: UInt32, flags: UInt32, job: UInt64,
    stackSize: UInt64, port: UInt64, key: UInt64
  ) -> ProcessLaunchOutcome
}

/// Process.launch is asynchronous: the completion carries the process handle,
/// the parent end of the private channel and the child process id. The wire
/// shape is (executable, options pointer, port, key).
public struct ProcessLaunchCalls<C: ProcessLaunchContext>: CallProvider {
  /// Parent-supplied startup entries are capped; the spec does not bound the
  /// list, and an unbounded one is a copy amplification channel.
  public static var maximumStartupEntries: UInt64 { 256 }

  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.processLaunch ? 4 : nil
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.processLaunch else { return Self.error(10) }
    guard words.count == 4 else { return Self.error(1) }
    let optionsAddress = words[1]
    guard userBufferInRange(
      optionsAddress, 64, context.userRange.lowerBound, context.userRange.upperBound)
    else { return Self.error(1) }
    var storage: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) =
      (0, 0, 0, 0, 0, 0, 0, 0)
    if let failure = context.preflight(executable: words[0], job: 0, port: words[2]) {
      switch failure {
      case .invalidHandle: return Self.error(2)
      case .wrongType: return Self.error(3)
      case .accessDenied: return Self.error(4)
      case .notEntitled: return Self.error(5)
      case .notFound: return Self.error(20)
      case .quotaExceeded: return Self.error(32)
      default: return Self.error(1)
      }
    }
    let copied = withUnsafeMutableBytes(of: &storage) { raw in
      context.readBytes(from: optionsAddress, into: raw)
    }
    guard copied else { return Self.error(1) }
    // name Buffer @0, arguments @16, initialHandles @24, initialCount u32 @32,
    // flags u32 @36, job @40, stackSize @48, reserved @56.
    let nameCount = storage.1
    let initialCount64 = storage.4 & 0xFFFF_FFFF
    let flags = UInt32(truncatingIfNeeded: storage.4 >> 32)
    guard nameCount <= 64,
      userBufferInRange(storage.0, nameCount, context.userRange.lowerBound, context.userRange.upperBound),
      initialCount64 <= Self.maximumStartupEntries,
      userBufferInRange(
        storage.3, initialCount64 &* 16, context.userRange.lowerBound, context.userRange.upperBound),
      flags & ~7 == 0, storage.7 == 0
    else { return Self.error(1) }
    var nameStorage: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) =
      (0, 0, 0, 0, 0, 0, 0, 0)
    return withUnsafeMutableBytes(of: &nameStorage) { raw in
      let scratch = UnsafeMutableRawBufferPointer(rebasing: raw[..<Int(nameCount)])
      guard context.readBytes(from: storage.0, into: scratch) else { return Self.error(1) }
      switch context.launch(
        executable: words[0], name: UnsafeRawBufferPointer(scratch), arguments: storage.2,
        initialHandles: storage.3, initialCount: UInt32(initialCount64), flags: flags,
        job: storage.5, stackSize: storage.6, port: words[2], key: words[3]
      ) {
      case .submitted: return CallResult()
      case .invalidArgument: return Self.error(1)
      case .invalidHandle: return Self.error(2)
      case .wrongType: return Self.error(3)
      case .accessDenied: return Self.error(4)
      case .notEntitled: return Self.error(5)
      case .notFound: return Self.error(20)
      case .quotaExceeded: return Self.error(32)
      case .outOfMemory: return Self.error(30)
      }
    }
  }
}
