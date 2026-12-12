/// Canonical scalar input of the three thread-management system calls in
/// Tarwin §11.6. The thread handle is the first word of every operation but
/// is deliberately opaque here: handle type, Manage rights, object lifetime,
/// entitlement, job ceiling and execution-state evidence belong to the object
/// and scheduler owners. This boundary owns only exact argument width, field
/// order and the scalar domain that needs no object proof.
///
/// Keeping that geometry in one contract prevents replacement lifecycle
/// providers from drifting on QoS width, realtime field order or realtime's
/// nonzero-computation rule before a thread object is consumed.
public enum ThreadManagementScalarOperation: Equatable, Sendable {
  /// `Thread.setQos(thread, qos)`. QoS is the closed public zero-through-five
  /// class domain used by LibTessera version one.
  case setQos(thread: UInt64, qos: UInt32)
  /// `Thread.setRealtime(thread, period, computation, constraint)`, with the
  /// three realtime words already validated as one exact reservation contract.
  case setRealtime(thread: UInt64, policy: ThreadRealtimeContract)
  /// `Thread.kill(thread)`.
  case kill(thread: UInt64)
}

/// Total scalar assessment of one thread-management invocation. Refusal means
/// malformed input; no object lookup, entitlement decision or scheduler state
/// has been consulted.
public enum ThreadManagementScalarAssessment: Equatable, Sendable {
  case valid(ThreadManagementScalarOperation)
  case refused
}

/// Namespace for the exact scalar shapes of thread management.
public enum ThreadManagementScalarContract {
  public static let setQosArgumentCount = 2
  public static let setRealtimeArgumentCount = 4
  public static let killArgumentCount = 1

  /// Assess exact `Thread.setQos` argument words in public order.
  public static func assessSetQos(
    words: UnsafeBufferPointer<UInt64>
  ) -> ThreadManagementScalarAssessment {
    guard words.count == setQosArgumentCount,
      let qos = unsafe UInt32(exactly: words[1]), qos <= 5
    else { return .refused }
    return .valid(.setQos(thread: unsafe words[0], qos: qos))
  }

  /// Assess exact `Thread.setRealtime` argument words in public order. The
  /// realtime triple is valid only as one contract: zero computation, inverted
  /// period/constraint ordering and unrepresentable reservation arithmetic are
  /// malformed before the thread handle can authorize anything.
  public static func assessSetRealtime(
    words: UnsafeBufferPointer<UInt64>
  ) -> ThreadManagementScalarAssessment {
    guard words.count == setRealtimeArgumentCount else { return .refused }
    guard case .valid(let policy) = unsafe ThreadRealtimeContract.assess(
      period: words[1], computation: words[2], constraint: words[3])
    else { return .refused }
    return .valid(.setRealtime(thread: unsafe words[0], policy: policy))
  }

  /// Assess exact `Thread.kill` argument words in public order.
  public static func assessKill(
    words: UnsafeBufferPointer<UInt64>
  ) -> ThreadManagementScalarAssessment {
    guard words.count == killArgumentCount else { return .refused }
    return .valid(.kill(thread: unsafe words[0]))
  }

  /// Write one valid operation in its exact public argument-word order. The
  /// output width must equal that operation's complete scalar width; partial
  /// writes are never a valid shorter operation. Returns false before writing
  /// word one when the width is wrong.
  @discardableResult
  public static func writeArguments(
    _ operation: ThreadManagementScalarOperation,
    into output: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    switch operation {
    case .setQos(let thread, let qos):
      guard output.count == setQosArgumentCount else { return false }
      output[0] = thread
      output[1] = UInt64(qos)
      return true
    case .setRealtime(let thread, let policy):
      guard output.count == setRealtimeArgumentCount else { return false }
      output[0] = thread
      output[1] = policy.period
      output[2] = policy.computation
      output[3] = policy.constraint
      return true
    case .kill(let thread):
      guard output.count == killArgumentCount else { return false }
      output[0] = thread
      return true
    }
  }
}
