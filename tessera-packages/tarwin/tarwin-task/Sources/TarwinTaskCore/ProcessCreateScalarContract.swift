/// Assessment of the exact scalar input shape of train-private
/// `Process.create`. The three argument-register words are launch resource,
/// target job and options address. The options address names one fixed
/// 64-byte argument block: an array of eight little-endian slots that
/// Appendix A.3 requires to be eight-byte aligned and wholly inside the
/// caller's user range. That scalar proof exists before any object lookup or
/// user-memory copy.
///
/// This boundary deliberately does not decide whether a launch or job handle
/// is valid. Zero, type, rights and object state are object-owner preflight
/// facts whose public error mapping must not be replaced by malformed-input
/// refusal. Nor does it interpret the options bytes: fixed-record layout,
/// handle nonzero rules, signing evidence, flags and stack defaulting belong
/// to `ProcessCreateOptionsWire` after the copy.
public enum ProcessCreateScalarAssessment: Equatable, Sendable {
  case valid(ProcessCreateScalarContract)
  case refused
}

/// Canonical scalar geometry of one `Process.create` invocation.
public struct ProcessCreateScalarContract: Equatable, Sendable {
  public static let argumentCount = 3

  /// Launch resource handle word. Its object type, rights and state are not
  /// scalar facts.
  public let launch: UInt64
  /// Job handle word. Its object type, rights, state and admission authority
  /// are not scalar facts.
  public let job: UInt64
  /// Eight-byte-aligned address of the fixed 64-byte options argument block.
  public let optionsAddress: UInt64
  /// Fixed byte count of the copied options argument block.
  public var optionsByteCount: UInt64 { UInt64(ProcessCreateOptionsWire.byteCount) }
  /// One-past-end address. Construction proves that this value is inside the
  /// user range and therefore cannot overflow.
  public let optionsEnd: UInt64

  private init(
    launch: UInt64,
    job: UInt64,
    optionsAddress: UInt64,
    optionsEnd: UInt64
  ) {
    self.launch = launch
    self.job = job
    self.optionsAddress = optionsAddress
    self.optionsEnd = optionsEnd
  }

  /// Total scalar validation. The user range must be well formed, the block
  /// must be eight-byte aligned and its complete fixed extent must fit inside
  /// the range without overflow. No allocation, user-memory access or object
  /// lookup occurs here.
  public static func assess(
    launch: UInt64,
    job: UInt64,
    optionsAddress: UInt64,
    userRange: Range<UInt64>
  ) -> ProcessCreateScalarAssessment {
    let bytes = UInt64(ProcessCreateOptionsWire.byteCount)
    guard userRange.lowerBound < userRange.upperBound,
      optionsAddress & 7 == 0,
      optionsAddress >= userRange.lowerBound,
      optionsAddress < userRange.upperBound,
      bytes <= userRange.upperBound - optionsAddress
    else { return .refused }
    return .valid(ProcessCreateScalarContract(
      launch: launch,
      job: job,
      optionsAddress: optionsAddress,
      optionsEnd: optionsAddress + bytes))
  }

  /// Assess an exact dispatcher argument-word buffer. Wrong width is
  /// malformed input before any word becomes launch, job or memory evidence.
  public static func assess(
    words: UnsafeBufferPointer<UInt64>,
    userRange: Range<UInt64>
  ) -> ProcessCreateScalarAssessment {
    guard words.count == argumentCount else { return .refused }
    return unsafe assess(
      launch: words[0],
      job: words[1],
      optionsAddress: words[2],
      userRange: userRange)
  }

  /// Canonical projection back into argument-register order.
  public var argumentWords: (UInt64, UInt64, UInt64) {
    (launch, job, optionsAddress)
  }
}
