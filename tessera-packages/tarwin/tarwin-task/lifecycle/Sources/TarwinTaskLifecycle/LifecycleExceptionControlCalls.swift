import TarwinABI
import TarwinObjectCalls
import TarwinSyscall
import TarwinTaskCore

/// Tarwin §11.4 exception-control input validation at the lifecycle boundary.
/// The canonical scalar contract owns argument order, exact width and the
/// closed unhandled/resume/terminate response domain before the Debug resource,
/// subject handle, channel handle or open exchange is consulted. Object
/// identity, type, rights, entitlement, lane ownership and exchange generation
/// remain with the exception-control context.
public struct LifecycleExceptionControlCalls<C: ExceptionControlContext>: CallProvider {
  public var context: C

  public init(context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.debugAnswerException:
      UInt32(ExceptionControlScalarContract.answerArgumentCount)
    case TarwinCall.debugBindException:
      UInt32(ExceptionControlScalarContract.bindArgumentCount)
    case TarwinCall.debugUnbindException:
      UInt32(ExceptionControlScalarContract.unbindArgumentCount)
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

  // Invariant: `words` is the dispatcher's checked argument buffer. Scalar
  // assessment is total before any handle word reaches the object or exchange
  // owner; after projection the words are forwarded unchanged in meaning, not
  // reinterpreted by a second private layout.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let scalar: ExceptionControlScalarOperation
    switch number {
    case TarwinCall.debugBindException:
      guard case .valid(let operation) = unsafe ExceptionControlScalarContract.assessBind(words: words)
      else { return Self.error(1) }
      scalar = operation
    case TarwinCall.debugUnbindException:
      guard case .valid(let operation) = unsafe ExceptionControlScalarContract.assessUnbind(words: words)
      else { return Self.error(1) }
      scalar = operation
    case TarwinCall.debugAnswerException:
      guard case .valid(let operation) = unsafe ExceptionControlScalarContract.assessAnswer(words: words)
      else { return Self.error(1) }
      scalar = operation
    default:
      return Self.error(10)
    }

    switch scalar {
    case .bind(let resource, let subject, let channel):
      return unsafe Self.map(
        context.bindException(resource: resource, subject: subject, channel: channel))
    case .unbind(let resource, let subject):
      return unsafe Self.map(context.unbindException(resource: resource, subject: subject))
    case .answer(let channel, let thread, let exchange, let response):
      return unsafe Self.map(
        context.answerException(
          channel: channel, thread: thread, exchange: exchange, response: response))
    }
  }
}
