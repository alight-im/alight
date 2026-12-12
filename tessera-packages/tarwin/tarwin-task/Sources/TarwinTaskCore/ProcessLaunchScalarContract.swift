/// Assessment of the four scalar input words of asynchronous
/// `Process.launch`. The input is valid or malformed as one shape; the public
/// syscall exposes only invalid-argument refusal, so no finer reason is part
/// of the contract.
public enum ProcessLaunchScalarAssessment: Equatable, Sendable {
  case valid(ProcessLaunchScalarContract)
  case refused
}

/// Canonical scalar geometry of asynchronous `Process.launch` input.
///
/// The wire shape is exact: executable handle, fixed `LaunchOptions` user
/// address, completion-port handle and opaque completion key. The scalar
/// words do not prove object type, rights or handle nonzero shape; those are
/// object-owner proofs with their own public error mapping. They likewise do
/// not prove that the options bytes are accessible. What the scalar boundary
/// does prove is exact field count/order and that the fixed 64-byte options
/// record is one byte-granular, overflow-free extent wholly inside the
/// caller's user range.
///
/// The options address is deliberately byte-granular, with no alignment
/// requirement. Public input records are copied byte-wise before parsing, and
/// alignment would be an architecture-private restatement rather than a fact
/// in the four scalar words. A valid value is immutable evidence for one
/// launch attempt; it does not pin or otherwise stabilize the user memory it
/// names.
public struct ProcessLaunchScalarContract: Equatable, Sendable {
  public static let argumentCount = 4

  /// Raw executable handle word. Type, Execute/Read rights and validity are
  /// proved by the object owner during preflight.
  public let executable: UInt64
  /// Base of the fixed copied `LaunchOptions` record.
  public let optionsAddress: UInt64
  /// Raw completion-port handle word. Type and rights are object-owner proofs.
  public let port: UInt64
  /// Opaque completion key, passed bit-for-bit to the launch request.
  public let key: UInt64
  /// Exact byte count of the fixed record. This is always
  /// `ProcessLaunchOptionsWire.byteCount`; carrying it here makes the extent
  /// arithmetic explicit without allowing a caller-selected size.
  public var optionsByteCount: UInt64 { UInt64(ProcessLaunchOptionsWire.byteCount) }
  /// Exclusive end of the fixed options record. Validation proves this
  /// addition cannot overflow.
  public let optionsEnd: UInt64

  /// Validate the scalar shape against the caller's user-address range.
  /// `userRange` is machine evidence: the half-open range whose addresses user
  /// mappings may occupy. Validation is total and allocation-free; malformed
  /// input is refused before handle preflight, before any user byte is copied
  /// and before launch authority can move startup handles or consume queue,
  /// memory, object or job resources.
  public static func assess(
    executable: UInt64,
    optionsAddress: UInt64,
    port: UInt64,
    key: UInt64,
    userRange: Range<UInt64>
  ) -> ProcessLaunchScalarAssessment {
    let bytes = UInt64(ProcessLaunchOptionsWire.byteCount)
    guard userRange.lowerBound < userRange.upperBound,
      optionsAddress >= userRange.lowerBound,
      optionsAddress < userRange.upperBound,
      bytes <= userRange.upperBound - optionsAddress
    else { return .refused }
    return .valid(ProcessLaunchScalarContract(
      executable: executable,
      optionsAddress: optionsAddress,
      port: port,
      key: key,
      optionsEnd: optionsAddress + bytes))
  }

  /// Validate the exact four copied argument words in wire order. The caller
  /// must have already established `words.count == argumentCount`; this shape
  /// check is repeated here because the contract is the canonical authority
  /// and must fail closed if invoked independently.
  public static func assess(
    words: UnsafeBufferPointer<UInt64>,
    userRange: Range<UInt64>
  ) -> ProcessLaunchScalarAssessment {
    guard words.count == argumentCount else { return .refused }
    return assess(
      executable: unsafe words[0],
      optionsAddress: unsafe words[1],
      port: unsafe words[2],
      key: unsafe words[3],
      userRange: userRange)
  }

  /// The exact scalar argument words in `Process.launch` order. Composition
  /// uses this projection rather than restating field order when forwarding
  /// a validated launch request to architecture or conformance machinery.
  public var argumentWords: (UInt64, UInt64, UInt64, UInt64) {
    (executable, optionsAddress, port, key)
  }

  private init(
    executable: UInt64,
    optionsAddress: UInt64,
    port: UInt64,
    key: UInt64,
    optionsEnd: UInt64
  ) {
    self.executable = executable
    self.optionsAddress = optionsAddress
    self.port = port
    self.key = key
    self.optionsEnd = optionsEnd
  }
}
