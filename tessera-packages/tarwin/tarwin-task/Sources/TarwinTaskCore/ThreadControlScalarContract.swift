/// Canonical scalar input of the current-thread control calls. `Thread.yield`
/// and `Thread.tlsBase` have zero-width input, `Thread.sleep` carries one
/// opaque Monotonic deadline word, and `Thread.setTlsBase` carries one thread
/// pointer word. The pointer word is not dereferenced by the kernel; range,
/// stack/guard disjointness, writability, exact-generation liveness and
/// machine-register representability remain memory and architecture proofs.
///
/// The scalar edge still rejects zero and non-64-byte-aligned replacement
/// thread pointers because they can never name the TVISA initial thread
/// control block. Making that fact canonical prevents lifecycle providers
/// from splitting width validation, control-block alignment and syscall field
/// order across private copies.
public enum ThreadControlScalarOperation: Equatable, Sendable {
  case yield
  case sleep(deadline: UInt64)
  case tlsBase
  case setTlsBase(base: UInt64)
}

/// Total scalar assessment of one current-thread control invocation. Refusal
/// means malformed input before scheduler, memory or machine evidence is
/// consumed.
public enum ThreadControlScalarAssessment: Equatable, Sendable {
  case valid(ThreadControlScalarOperation)
  case refused
}

/// Namespace for exact current-thread control scalar shapes.
public enum ThreadControlScalarContract {
  public static let zeroArgumentCount = 0
  public static let oneArgumentCount = 1

  /// Assess exact zero-word `Thread.yield` input.
  public static func assessYield(
    words: UnsafeBufferPointer<UInt64>
  ) -> ThreadControlScalarAssessment {
    words.isEmpty ? .valid(.yield) : .refused
  }

  /// Assess exact one-word `Thread.sleep` input. The deadline is opaque at
  /// this boundary; whether it is past, future or cancellable is scheduler
  /// evidence.
  public static func assessSleep(
    words: UnsafeBufferPointer<UInt64>
  ) -> ThreadControlScalarAssessment {
    guard words.count == 1 else { return .refused }
    return .valid(.sleep(deadline: unsafe words[0]))
  }

  /// Assess exact zero-word `Thread.tlsBase` input.
  public static func assessTlsBase(
    words: UnsafeBufferPointer<UInt64>
  ) -> ThreadControlScalarAssessment {
    words.isEmpty ? .valid(.tlsBase) : .refused
  }

  /// Assess exact one-word `Thread.setTlsBase` input. The control block is a
  /// replacement TVISA thread control block, so the scalar edge proves only
  /// nonzero canonical alignment; all memory and machine facts remain with
  /// their owners.
  public static func assessSetTlsBase(
    words: UnsafeBufferPointer<UInt64>
  ) -> ThreadControlScalarAssessment {
    guard words.count == 1 else { return .refused }
    let base = unsafe words[0]
    guard base != 0, base % InitialThreadControlBlockWire.alignment == 0 else {
      return .refused
    }
    return .valid(.setTlsBase(base: base))
  }

  /// Write one valid operation in its exact public argument-word order. The
  /// output width must equal the operation's complete scalar width; false is
  /// returned before writing word one when it does not.
  @discardableResult
  public static func writeArguments(
    _ operation: ThreadControlScalarOperation,
    into output: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    switch operation {
    case .yield, .tlsBase:
      return output.isEmpty
    case .sleep(let deadline):
      guard output.count == 1 else { return false }
      output[0] = deadline
      return true
    case .setTlsBase(let base):
      guard output.count == 1 else { return false }
      output[0] = base
      return true
    }
  }
}
