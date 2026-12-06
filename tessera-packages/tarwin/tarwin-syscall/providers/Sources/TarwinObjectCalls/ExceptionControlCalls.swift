import TarwinABI
import TarwinSyscall

/// The result of one exception-control operation.
///
/// `bound` replaces any previous handler of the same lane. `unbound` means a
/// lane existed and was removed; `notFound` means there was no such lane or
/// no such open exception exchange. `answered` means the exchange accepted
/// the response exactly once.
public enum ExceptionControlOutcome {
  case bound, unbound, answered
  case notFound
  case invalidHandle, wrongType, accessDenied, notEntitled, badState, outOfMemory
}

/// Kernel boundary for the train-private exception-control calls.
///
/// The implementation resolves the Debug resource by object identity, resolves
/// the subject and exception-channel handles in the caller's table, installs
/// or removes the lane atomically, and answers open exchanges only through the
/// handler object they were offered to. The provider owns only the wire shape
/// and error numbering; all authority and object-lifetime proofs remain in the
/// implementation.
public protocol ExceptionControlContext {
  /// Bind `channel` as the exception channel of the thread, process or job
  /// named by `subject`, under the Debug resource named by `resource`.
  mutating func bindException(resource: UInt64, subject: UInt64, channel: UInt64)
    -> ExceptionControlOutcome
  /// Remove the exception channel of the thread, process or job named by
  /// `subject`, under the Debug resource named by `resource`.
  mutating func unbindException(resource: UInt64, subject: UInt64) -> ExceptionControlOutcome
  /// Answer one open exception exchange through its handler channel. Response
  /// zero is unhandled, one resumes the thread and two terminates the thread.
  mutating func answerException(
    channel: UInt64, thread: UInt64, exchange: UInt64, response: UInt64
  ) -> ExceptionControlOutcome
}

/// The exception-control system calls (Tarwin §11.4; decision EX-223).
///
/// `Debug.bindException` carries `(resource, subject, channel)`.
/// `Debug.unbindException` carries `(resource, subject)`.
/// `Debug.answerException` carries `(channel, threadKoid, exchange, response)`.
@safe
public struct ExceptionControlCalls<C: ExceptionControlContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.debugAnswerException: 4
    case TarwinCall.debugBindException: 3
    case TarwinCall.debugUnbindException: 2
    default: nil
    }
  }

  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  private static func map(_ outcome: ExceptionControlOutcome) -> CallResult {
    switch outcome {
    case .bound, .unbound, .answered: return CallResult()
    case .invalidHandle: return error(2)
    case .wrongType: return error(3)
    case .accessDenied: return error(4)
    case .notEntitled: return error(5)
    case .notFound: return error(20)
    case .badState: return error(23)
    case .outOfMemory: return error(30)
    }
  }

  // Invariant: `words` holds exactly this call's argument count, checked
  // before any word is read, so every index is inside it.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number) else { return Self.error(10) }
    guard words.count == Int(count) else { return Self.error(1) }
    switch number {
    case TarwinCall.debugBindException:
      return unsafe Self.map(
        context.bindException(resource: words[0], subject: words[1], channel: words[2]))
    case TarwinCall.debugUnbindException:
      return unsafe Self.map(context.unbindException(resource: words[0], subject: words[1]))
    default:
      // A response outside the three §11.4 answers is malformed input and
      // must never reach the exchange machinery.
      guard unsafe words[3] <= 2 else { return Self.error(1) }
      return unsafe Self.map(
        context.answerException(
          channel: words[0], thread: words[1], exchange: words[2], response: words[3]))
    }
  }
}
