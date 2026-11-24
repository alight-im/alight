import TarwinABI
import TarwinObject
import TarwinSyscall

/// Kernel boundary for Thread.exit. The implementation terminates the calling
/// thread at the next safe point, reclaims nothing LibTessera owns, and when
/// the dying thread is the process's last, terminates the process with the
/// same code. The call does not return, so there is no error surface beyond
/// the wire shape.
public protocol ThreadExitContext {
  mutating func exitCurrentThread(code: Int64)
}

public struct ThreadExitCalls<C: ThreadExitContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.threadExit ? 1 : nil
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.threadExit else {
      return CallResult(status: syscallStatus(10, 1))
    }
    guard words.count == 1 else { return CallResult(status: syscallStatus(1, 1)) }
    unsafe context.exitCurrentThread(code: Int64(bitPattern: words[0]))
    // Unreachable in the kernel: the boundary never returns. A test double
    // that does return observes success, which the caller never sees.
    return CallResult()
  }
}

/// Kernel boundary for Crash.setReporter. The implementation checks the
/// caller's tessera.debug.crash entitlement, installs the channel as the
/// process's crash-report destination and drops any previous registration.
public enum CrashReporterLookup: Equatable {
  case registered
  case notEntitled
  case invalidHandle
  case wrongType
  case accessDenied
  /// The process is terminating, or the kernel delivers no exceptions:
  /// there is nothing left to report.
  case badState
  /// The kernel has no record left to hold the registration.
  case outOfMemory
}

public protocol CrashReporterContext {
  /// Resolve the channel handle in the caller's table requiring Write — the
  /// kernel writes reports into the caller's end — and register it atomically.
  mutating func registerCrashReporter(named: UInt64) -> CrashReporterLookup
}

public struct CrashReporterCalls<C: CrashReporterContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.crashSetReporter ? 1 : nil
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.crashSetReporter else { return Self.error(10) }
    guard words.count == 1 else { return Self.error(1) }
    switch unsafe context.registerCrashReporter(named: words[0]) {
    case .registered: return CallResult()
    case .accessDenied: return Self.error(4)
    case .notEntitled: return Self.error(5)
    case .invalidHandle: return Self.error(2)
    case .wrongType: return Self.error(3)
    case .badState: return Self.error(23)
    case .outOfMemory: return Self.error(30)
    }
  }
}
