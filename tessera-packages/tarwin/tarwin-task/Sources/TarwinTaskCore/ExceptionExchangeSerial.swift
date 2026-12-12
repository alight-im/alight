/// Result of issuing one exception-exchange serial. Exhaustion is terminal:
/// zero is reserved as the never-valid exchange identity, so when monotonic
/// issuance reaches the end of the nonzero UInt64 numbering no later offer
/// may open an exchange rather than wrapping or repeating an old serial.
public enum ExceptionExchangeSerialIssue: Equatable, Sendable {
  case issued(UInt64)
  case exhausted
}

/// Fail-closed issuer of never-reused exception-exchange serials.
///
/// The value stored by the issuer is the next serial to hand out. It must
/// begin nonzero; production compositions use one, while conformance
/// machinery may begin near the end of the numbering. Issuing returns the
/// current value exactly once and advances monotonically. Issuing
/// `UInt64.max` stores zero as terminal exhaustion rather than wrapping, and
/// every later issue reports `.exhausted` without mutation.
///
/// The issuer is noncopyable because copying it would create a second owner
/// capable of handing out the same serial. The exception-space lane lock
/// remains the serialization boundary; this type owns only the numbering
/// lattice and deliberately knows nothing about lane storage, channel offers
/// or answer matching.
public struct ExceptionExchangeSerialIssuer: ~Copyable, Sendable {
  private var next: UInt64

  /// Construct an issuer whose first issued serial is `first`. Zero is never
  /// a valid fresh serial because it is both the public absence sentinel and
  /// this lattice's terminal exhaustion state.
  public init?(first: UInt64) {
    guard first != 0 else { return nil }
    next = first
  }

  /// Whether the nonzero numbering has been exhausted. Terminal exhaustion
  /// is stable and can never return to issuance.
  public var exhausted: Bool { next == 0 }

  /// Issue the current serial exactly once. Success is nonzero by
  /// construction; exhaustion performs no mutation and invents no identity.
  public mutating func issue() -> ExceptionExchangeSerialIssue {
    guard next != 0 else { return .exhausted }
    let issued = next
    next = issued == UInt64.max ? 0 : issued + 1
    return .issued(issued)
  }
}
