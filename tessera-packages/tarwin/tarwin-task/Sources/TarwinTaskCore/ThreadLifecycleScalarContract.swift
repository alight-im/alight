/// Canonical scalar input of the thread identity and lifecycle calls in
/// Tarwin §11. `Thread.current` has zero-width input; `Thread.exit` carries
/// one exit-code word; `Thread.id` and the train-private `Thread.start` each
/// carry one opaque thread handle word.
///
/// The scalar edge owns only exact width and field order. Exit-code bits are
/// exact signed scalar evidence. Handle existence, type, rights, process
/// membership, execution generation and start state remain object and
/// execution-owner proofs. Making those boundaries explicit prevents the
/// creation, object-information and current-thread providers from restating
/// the same small public shapes independently.
public enum ThreadLifecycleScalarOperation: Equatable, Sendable {
  /// `Thread.current()`.
  case current
  /// `Thread.exit(code)`. The stored value is the exact two's-complement
  /// signed interpretation of the input word.
  case exit(code: Int64)
  /// `Thread.id(thread)`.
  case id(thread: UInt64)
  /// Train-private `Thread.start(thread)`.
  case start(thread: UInt64)
}

/// Total scalar assessment of one thread identity or lifecycle invocation.
/// Refusal means malformed scalar input only; it never encodes object,
/// authorization or execution-state failure.
public enum ThreadLifecycleScalarAssessment: Equatable, Sendable {
  case valid(ThreadLifecycleScalarOperation)
  case refused
}

/// Namespace for exact thread identity and lifecycle scalar shapes.
public enum ThreadLifecycleScalarContract {
  public static let zeroArgumentCount = 0
  public static let oneArgumentCount = 1

  /// Assess exact zero-word `Thread.current` input.
  public static func assessCurrent(
    words: UnsafeBufferPointer<UInt64>
  ) -> ThreadLifecycleScalarAssessment {
    words.isEmpty ? .valid(.current) : .refused
  }

  /// Assess exact one-word `Thread.exit` input. Every bit pattern is a valid
  /// signed exit code; whether the current thread can end is execution-owner
  /// evidence rather than scalar shape.
  public static func assessExit(
    words: UnsafeBufferPointer<UInt64>
  ) -> ThreadLifecycleScalarAssessment {
    guard words.count == oneArgumentCount else { return .refused }
    return .valid(.exit(code: Int64(bitPattern: unsafe words[0])))
  }

  /// Assess exact one-word `Thread.id` input. The thread handle remains
  /// opaque object-owner evidence.
  public static func assessId(
    words: UnsafeBufferPointer<UInt64>
  ) -> ThreadLifecycleScalarAssessment {
    guard words.count == oneArgumentCount else { return .refused }
    return .valid(.id(thread: unsafe words[0]))
  }

  /// Assess exact one-word train-private `Thread.start` input. The thread
  /// handle remains opaque object-owner evidence.
  public static func assessStart(
    words: UnsafeBufferPointer<UInt64>
  ) -> ThreadLifecycleScalarAssessment {
    guard words.count == oneArgumentCount else { return .refused }
    return .valid(.start(thread: unsafe words[0]))
  }

  /// Write one valid operation in its exact public argument-word order. The
  /// output width must equal the operation's complete scalar width; false is
  /// returned before writing word one when it does not.
  @discardableResult
  public static func writeArguments(
    _ operation: ThreadLifecycleScalarOperation,
    into output: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    switch operation {
    case .current:
      return output.isEmpty
    case .exit(let code):
      guard output.count == oneArgumentCount else { return false }
      output[0] = UInt64(bitPattern: code)
      return true
    case .id(let thread), .start(let thread):
      guard output.count == oneArgumentCount else { return false }
      output[0] = thread
      return true
    }
  }
}
