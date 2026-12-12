/// Assessment of the exact scalar input shape shared by `Job.create` and
/// `Job.setPolicy`: target job handle followed by the address of one fixed
/// 64-byte policy argument block. Appendix A.3 makes that block an array of
/// eight little-endian slots, so its address is eight-byte aligned and its
/// complete extent must be inside the caller's user range before object or
/// memory authority is consumed.
///
/// The job word is deliberately not interpreted here. Zero, type, Manage
/// rights, tree membership and object state are object-owner proofs with
/// their own public error mapping. Policy bytes are likewise not interpreted
/// here; `JobPolicyWire` owns that meaning after the fault-recoverable copy.
public enum JobPolicyScalarAssessment: Equatable, Sendable {
  case valid(JobPolicyScalarContract)
  case refused
}

/// Canonical scalar geometry of one policy-bearing job-control invocation.
public struct JobPolicyScalarContract: Equatable, Sendable {
  public static let argumentCount = 2

  /// Job handle word whose type and Manage authority remain object-owner
  /// evidence.
  public let job: UInt64
  /// Eight-byte-aligned address of the fixed policy argument block.
  public let optionsAddress: UInt64
  /// Fixed byte count of the copied policy argument block.
  public var optionsByteCount: UInt64 { UInt64(JobPolicyWire.byteCount) }
  /// One-past-end address. Construction proves that the complete extent is
  /// contained in the user range and therefore that this addition cannot
  /// overflow.
  public let optionsEnd: UInt64

  private init(job: UInt64, optionsAddress: UInt64, optionsEnd: UInt64) {
    self.job = job
    self.optionsAddress = optionsAddress
    self.optionsEnd = optionsEnd
  }

  /// Total allocation-free scalar validation. No user-memory access or object
  /// lookup occurs here.
  public static func assess(
    job: UInt64,
    optionsAddress: UInt64,
    userRange: Range<UInt64>
  ) -> JobPolicyScalarAssessment {
    let bytes = UInt64(JobPolicyWire.byteCount)
    guard userRange.lowerBound < userRange.upperBound,
      optionsAddress & 7 == 0,
      optionsAddress >= userRange.lowerBound,
      optionsAddress < userRange.upperBound,
      bytes <= userRange.upperBound - optionsAddress
    else { return .refused }
    return .valid(JobPolicyScalarContract(
      job: job,
      optionsAddress: optionsAddress,
      optionsEnd: optionsAddress + bytes))
  }

  /// Assess an exact dispatcher argument-word buffer. Wrong width is
  /// malformed input before either word becomes job or memory evidence.
  public static func assess(
    words: UnsafeBufferPointer<UInt64>,
    userRange: Range<UInt64>
  ) -> JobPolicyScalarAssessment {
    guard words.count == argumentCount else { return .refused }
    return unsafe assess(job: words[0], optionsAddress: words[1], userRange: userRange)
  }

  /// Canonical projection back into argument-register order.
  public var argumentWords: (UInt64, UInt64) {
    (job, optionsAddress)
  }
}
