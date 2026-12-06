import TarwinABI
import TarwinSyscall

/// What the kernel answered to one performance-session call.
public enum PerformanceSessionOutcome: Equatable {
  /// The new handle, the events counted, or zero.
  case ok(UInt64)
  /// A sampling session's object handle and the handle of its TPSR Memory
  /// object, in first and second result order.
  case okWithSampleRing(UInt64, UInt64)
  case invalidArgument, invalidHandle, wrongType, accessDenied
  /// Another call on the same session is in progress.
  case busy
  /// A start of a started session or a stop of a stopped one.
  case badState
  /// No session object, handle or counter-table room is free.
  case limit
}

/// Kernel boundary for the four `PerformanceSession` calls (Tarwin §28.3).
/// The provider checks the shape of the words; the implementation owns the
/// objects, their authority and the counters.
public protocol PerformanceSessionContext {
  /// `scope` is 1 a thread, 2 a process, 3 the system; `target` names the
  /// thread, the process, or the `Debug` resource.
  mutating func createSession(scope: UInt64, target: UInt64) -> PerformanceSessionOutcome
  /// `word`, `raw` and `period` are the selection as OB-050 packs it.
  mutating func startSession(_ session: UInt64, word: UInt64, raw: UInt64, period: UInt64)
    -> PerformanceSessionOutcome
  mutating func readSession(_ session: UInt64) -> PerformanceSessionOutcome
  mutating func stopSession(_ session: UInt64) -> PerformanceSessionOutcome
}

public struct PerformanceSessionCalls<C: PerformanceSessionContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.performanceSessionCreate: return 2
    case TarwinCall.performanceSessionStart: return 4
    case TarwinCall.performanceSessionRead, TarwinCall.performanceSessionStop: return 1
    default: return nil
    }
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  private static func map(_ outcome: PerformanceSessionOutcome) -> CallResult {
    switch outcome {
    case .ok(let first): return CallResult(first: first)
    case .okWithSampleRing(let first, let second): return CallResult(first: first, second: second)
    case .invalidArgument: return error(1)
    case .invalidHandle: return error(2)
    case .wrongType: return error(3)
    case .accessDenied: return error(4)
    case .busy: return error(22)
    case .badState: return error(23)
    case .limit: return error(33)
    }
  }

  // Invariant: `words` holds exactly this call's argument count, checked
  // before any word is read, so every index is inside it.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number) else { return Self.error(10) }
    guard words.count == Int(count) else { return Self.error(1) }
    switch number {
    case TarwinCall.performanceSessionCreate:
      return unsafe Self.map(context.createSession(scope: words[0], target: words[1]))
    case TarwinCall.performanceSessionStart:
      return unsafe Self.map(
        context.startSession(words[0], word: words[1], raw: words[2], period: words[3]))
    case TarwinCall.performanceSessionRead:
      return unsafe Self.map(context.readSession(words[0]))
    default:
      return unsafe Self.map(context.stopSession(words[0]))
    }
  }
}
