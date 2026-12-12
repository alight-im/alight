/// Canonical scalar input of the Debug exception-control calls in Tarwin
/// §11.4. Every handle-like word remains opaque here: resource identity,
/// handle type, rights, exception-lane ownership and open-exchange generation
/// are object and exception-owner proofs. This contract owns exact argument
/// width, field order and the closed three-value response domain, all of which
/// can be proved before any object authority is consumed.
public enum ExceptionControlScalarOperation: Equatable, Sendable {
  /// `Debug.bindException(resource, subject, channel)`.
  case bind(resource: UInt64, subject: UInt64, channel: UInt64)
  /// `Debug.unbindException(resource, subject)`.
  case unbind(resource: UInt64, subject: UInt64)
  /// `Debug.answerException(channel, thread, exchange, response)`. Response
  /// zero is unhandled, one resumes the thread and two terminates it.
  case answer(channel: UInt64, thread: UInt64, exchange: UInt64, response: UInt64)
}

/// Total scalar assessment of one exception-control invocation. Refusal is
/// malformed input only; it never encodes object, authority or lane failure.
public enum ExceptionControlScalarAssessment: Equatable, Sendable {
  case valid(ExceptionControlScalarOperation)
  case refused
}

/// Namespace for exact exception-control scalar shapes.
public enum ExceptionControlScalarContract {
  public static let bindArgumentCount = 3
  public static let unbindArgumentCount = 2
  public static let answerArgumentCount = 4

  /// Largest response value admitted by §11.4: two terminates the thread.
  public static let maximumResponse: UInt64 = 2

  /// Assess exact `Debug.bindException` argument words in public order.
  public static func assessBind(
    words: UnsafeBufferPointer<UInt64>
  ) -> ExceptionControlScalarAssessment {
    guard words.count == bindArgumentCount else { return .refused }
    return .valid(.bind(
      resource: unsafe words[0], subject: unsafe words[1], channel: unsafe words[2]))
  }

  /// Assess exact `Debug.unbindException` argument words in public order.
  public static func assessUnbind(
    words: UnsafeBufferPointer<UInt64>
  ) -> ExceptionControlScalarAssessment {
    guard words.count == unbindArgumentCount else { return .refused }
    return .valid(.unbind(resource: unsafe words[0], subject: unsafe words[1]))
  }

  /// Assess exact `Debug.answerException` argument words in public order. A
  /// response outside zero through two is malformed scalar input and must not
  /// reach exchange ownership, where it could otherwise become an
  /// implementation-specific action.
  public static func assessAnswer(
    words: UnsafeBufferPointer<UInt64>
  ) -> ExceptionControlScalarAssessment {
    guard words.count == answerArgumentCount,
      unsafe words[3] <= maximumResponse
    else { return .refused }
    return .valid(.answer(
      channel: unsafe words[0], thread: unsafe words[1],
      exchange: unsafe words[2], response: unsafe words[3]))
  }

  /// Write one valid operation in its exact public argument-word order. The
  /// output width must equal the operation's complete scalar width; false is
  /// returned before writing word one when it does not.
  @discardableResult
  public static func writeArguments(
    _ operation: ExceptionControlScalarOperation,
    into output: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    switch operation {
    case .bind(let resource, let subject, let channel):
      guard output.count == bindArgumentCount else { return false }
      output[0] = resource
      output[1] = subject
      output[2] = channel
      return true
    case .unbind(let resource, let subject):
      guard output.count == unbindArgumentCount else { return false }
      output[0] = resource
      output[1] = subject
      return true
    case .answer(let channel, let thread, let exchange, let response):
      guard output.count == answerArgumentCount else { return false }
      output[0] = channel
      output[1] = thread
      output[2] = exchange
      output[3] = response
      return true
    }
  }
}
