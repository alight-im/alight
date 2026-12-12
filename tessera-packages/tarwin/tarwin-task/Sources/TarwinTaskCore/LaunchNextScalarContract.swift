/// Assessment of the exact scalar input shape of train-private `Launch.next`.
/// The input is valid or malformed as one shape; the public syscall exposes
/// only invalid-argument refusal, so no finer reason is part of the contract.
public enum LaunchNextScalarAssessment: Equatable, Sendable {
  case valid(LaunchNextScalarContract)
  case refused
}

/// Canonical scalar geometry of one `Launch.next` invocation.
///
/// The Launch service call carries three argument-register words in exact
/// order: the caller's Launch resource handle, the base of its receiving
/// buffer and that buffer's byte capacity. The scalar edge owns only width,
/// order and output-buffer geometry. Capacity must be at least the canonical
/// maximum request size of `LaunchRequestWire`, and the complete claimed
/// byte-granular output extent must fit inside the caller's user range
/// without overflow before launch-resource authority is consulted. The
/// launch handle itself remains opaque object-owner evidence: zero, type,
/// rights and object state retain their object-owner error mapping rather
/// than becoming malformed scalar input.
///
/// The output address is deliberately byte-granular. `Launch.next` writes a
/// byte record whose exact occupied length is known only after a request is
/// dequeued; requiring machine-word alignment would be an implementation
/// restatement rather than a fact in the public scalar shape. Validation
/// does not touch user memory and does not pin the buffer it describes.
public struct LaunchNextScalarContract: Equatable, Sendable {
  public static let argumentCount = 3

  /// Launch resource handle word. Type, rights and object state are proved
  /// by the object owner after this scalar assessment.
  public let launch: UInt64
  /// Base of the caller's receiving byte buffer.
  public let outputAddress: UInt64
  /// Byte capacity claimed by the caller. Valid input is at least
  /// `maximumRequestByteCount`; larger capacities are preserved exactly.
  public let outputCapacity: UInt64
  /// Canonical maximum byte count of one version-one launch request.
  public var maximumRequestByteCount: UInt64 {
    UInt64(LaunchRequestWire.maximumByteCount)
  }
  /// Exclusive end of the complete claimed output extent. Construction
  /// proves that this addition is inside the user range and cannot overflow.
  public let outputEnd: UInt64

  private init(
    launch: UInt64,
    outputAddress: UInt64,
    outputCapacity: UInt64,
    outputEnd: UInt64
  ) {
    self.launch = launch
    self.outputAddress = outputAddress
    self.outputCapacity = outputCapacity
    self.outputEnd = outputEnd
  }

  /// Total allocation-free scalar validation. The user range must be well
  /// formed, capacity must cover the largest canonical request and the whole
  /// claimed output extent must be contained in the range. No user-memory
  /// access, object lookup or launch-queue operation occurs here.
  public static func assess(
    launch: UInt64,
    outputAddress: UInt64,
    outputCapacity: UInt64,
    userRange: Range<UInt64>
  ) -> LaunchNextScalarAssessment {
    let maximum = UInt64(LaunchRequestWire.maximumByteCount)
    guard userRange.lowerBound < userRange.upperBound,
      outputCapacity >= maximum,
      outputAddress >= userRange.lowerBound,
      outputAddress < userRange.upperBound,
      outputCapacity <= userRange.upperBound - outputAddress
    else { return .refused }
    return .valid(LaunchNextScalarContract(
      launch: launch,
      outputAddress: outputAddress,
      outputCapacity: outputCapacity,
      outputEnd: outputAddress + outputCapacity))
  }

  /// Assess an exact dispatcher argument-word buffer. Wrong width is
  /// malformed input before any word becomes launch-resource or memory
  /// evidence.
  public static func assess(
    words: UnsafeBufferPointer<UInt64>,
    userRange: Range<UInt64>
  ) -> LaunchNextScalarAssessment {
    guard words.count == argumentCount else { return .refused }
    return unsafe assess(
      launch: words[0],
      outputAddress: words[1],
      outputCapacity: words[2],
      userRange: userRange)
  }

  /// Canonical projection back into argument-register order.
  public var argumentWords: (UInt64, UInt64, UInt64) {
    (launch, outputAddress, outputCapacity)
  }

  /// Write the exact public argument words. The destination width must be
  /// the complete scalar width; false is returned before writing word one
  /// when it is not, so neither a short nor an overwide destination can
  /// expose a prefix as a complete `Launch.next` input.
  @discardableResult
  public func writeArguments(into output: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard output.count == Self.argumentCount else { return false }
    output[0] = launch
    output[1] = outputAddress
    output[2] = outputCapacity
    return true
  }
}
