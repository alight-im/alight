import TarwinSyscallExact

/// Exact wire edges of the train-private suspended-thread, launcher-process
/// and job-policy creation calls. These validators cover only facts carried
/// by the trap words, the fixed copied records and the user spans those words
/// name. Handle existence, type and rights, executable memory, job-tree
/// position, object quota, image loading and scheduler or memory capacity are
/// implementation evidence.

private let threadCreateMinimumGuardBytes: UInt64 = 64 * 1024
private let threadControlBlockBytes: UInt64 = 64

private func wireSpanRefusal(
  address: UInt64, byteCount: UInt64, userRange: Range<UInt64>, alignment: UInt64 = 1
) -> UserSpanRefusal? {
  switch assessUserByteSpan(
    address: address, byteCount: byteCount, userRange: userRange, alignment: alignment)
  {
  case .valid:
    return nil
  case .zeroLengthNoAccess:
    // Every span validated here is fixed and nonzero, so this outcome can
    // occur only when the caller's user range itself is empty.
    return .emptyUserRange
  case .refused(let refusal):
    return refusal
  }
}

private func creationRangesOverlap(_ left: Range<UInt64>, _ right: Range<UInt64>) -> Bool {
  left.lowerBound < right.upperBound && right.lowerBound < left.upperBound
}

public enum ThreadCreateWireIssue: Equatable, Sendable {
  case zeroEntry
  case zeroStackBase
  case zeroStackSize
  case zeroThreadControlBlock
  case stackRangeOverflow
  case invalidStackSpan(UserSpanRefusal)
  case guardBelowMinimum
  case invalidGuardSpan(UserSpanRefusal)
  case invalidControlBlockSpan(UserSpanRefusal)
  case controlBlockOverlapsGuard
  case controlBlockOverlapsStack
  case controlBlockCopyFailed
  case controlBlockContents(ThreadControlBlockContentIssue)
}

public enum ThreadCreateWireAssessment: Equatable, Sendable {
  case valid(shadowPayloadBytes: UInt64)
  case refused(ThreadCreateWireIssue)
}

/// Validate the five register words and immutable initial TCB copy of
/// private `Thread.create`. The entry is nonzero at the wire boundary, but
/// whether it names executable user code is memory evidence. The stack and
/// the minimum guard below it must lie wholly inside the caller range. The
/// TCB is TVISA's fixed 64-byte block, aligned to 64, disjoint from both the
/// stack and that guard; adjacency is not overlap. `controlBlockCopied` is
/// the kernel's one snapshot of the block after its span has been proved;
/// nil or a short snapshot models the fault-recoverable copy failing. Only
/// the self pointer and the two reserved words are contents the kernel may
/// judge at creation.
public func assessThreadCreateWire(
  entry: UInt64, argument: UInt64, stackBase: UInt64, stackSize: UInt64,
  threadControlBlock: UInt64, controlBlockCopied: UnsafeRawBufferPointer?,
  userRange: Range<UInt64>
) -> ThreadCreateWireAssessment {
  _ = argument
  guard entry != 0 else { return .refused(.zeroEntry) }
  guard stackBase != 0 else { return .refused(.zeroStackBase) }
  guard stackSize != 0 else { return .refused(.zeroStackSize) }
  guard threadControlBlock != 0 else { return .refused(.zeroThreadControlBlock) }
  guard stackBase <= UInt64.max - stackSize else { return .refused(.stackRangeOverflow) }

  if let refusal = wireSpanRefusal(
    address: stackBase, byteCount: stackSize, userRange: userRange)
  {
    return .refused(.invalidStackSpan(refusal))
  }
  guard stackBase >= threadCreateMinimumGuardBytes else { return .refused(.guardBelowMinimum) }
  let guardBase = stackBase - threadCreateMinimumGuardBytes
  if let refusal = wireSpanRefusal(
    address: guardBase, byteCount: threadCreateMinimumGuardBytes, userRange: userRange)
  {
    return .refused(.invalidGuardSpan(refusal))
  }
  if let refusal = wireSpanRefusal(
    address: threadControlBlock, byteCount: threadControlBlockBytes,
    userRange: userRange, alignment: 64)
  {
    return .refused(.invalidControlBlockSpan(refusal))
  }

  // The span proofs above establish that neither end calculation can wrap:
  // both starts are below the exclusive user end and their fixed or stated
  // byte counts fit inside that range.
  let stack = stackBase..<(stackBase + stackSize)
  let guardRegion = guardBase..<stackBase
  let controlBlock = threadControlBlock..<(threadControlBlock + threadControlBlockBytes)
  if creationRangesOverlap(controlBlock, guardRegion) {
    return .refused(.controlBlockOverlapsGuard)
  }
  if creationRangesOverlap(controlBlock, stack) {
    return .refused(.controlBlockOverlapsStack)
  }

  guard let copied = unsafe controlBlockCopied, copied.count == Int(threadControlBlockBytes),
    let facts = unsafe ThreadControlBlockFacts(wire: copied)
  else { return .refused(.controlBlockCopyFailed) }
  switch assessThreadControlBlockContents(facts, address: threadControlBlock) {
  case .valid:
    return .valid(shadowPayloadBytes: threadShadowStackPayloadByteCount(stackByteCount: stackSize))
  case .refused(let issue):
    return .refused(.controlBlockContents(issue))
  }
}

// Invariant: `bytes` has at least eight bytes at `offset`; callers establish
// that with the fixed record-size guard before decoding. The representation
// is the little-endian syscall wire encoding, never Swift object layout.
private func creationWireUInt64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 {
    unsafe value |= UInt64(bytes[offset + index]) << UInt64(index * 8)
  }
  return value
}

// Invariant: `bytes` has at least four bytes at `offset`, established by the
// caller's fixed record-size guard.
private func creationWireUInt32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
  var value: UInt32 = 0
  for index in 0..<4 {
    unsafe value |= UInt32(bytes[offset + index]) << UInt32(index * 8)
  }
  return value
}

/// The signer classes version-one process creation can name. The values are
/// Tarwin section 25.3's launch identity vocabulary, not implementation
/// state: a developer-certificate image is additionally constrained by the
/// developer-mode flag below.
public enum ProcessCreateSigningSource: UInt8, Equatable, Sendable {
  case tesseraRelease = 0
  case userPlatform = 1
  case developer = 2
  case device = 3
}

/// Decode the UInt32 wire field as a signer class. Any other bit pattern,
/// including one that merely does not fit in the UInt8 signer field, is
/// malformed input rather than a future signer silently ignored.
public func processCreateSigningSource(_ word: UInt32) -> ProcessCreateSigningSource? {
  guard let byte = UInt8(exactly: word) else { return nil }
  return ProcessCreateSigningSource(rawValue: byte)
}

/// Scalar content of the fixed 64-byte `Process.create` options record.
/// Handle-valued fields are carried here as raw names; nonzero shape is wire
/// input, while their type and rights are object evidence.
public struct ProcessCreateOptionsFacts: Equatable, Sendable {
  public var executable: UInt64
  public var bootstrap: UInt64
  public var appID: UInt64
  public var team: UInt64
  public var entitlements: UInt64
  public var stackSize: UInt64
  public var signingSource: UInt32
  public var flags: UInt32
  public var reserved: UInt64

  public init(
    executable: UInt64 = 0, bootstrap: UInt64 = 0, appID: UInt64 = 0,
    team: UInt64 = 0, entitlements: UInt64 = 0, stackSize: UInt64 = 0,
    signingSource: UInt32 = 0, flags: UInt32 = 0, reserved: UInt64 = 0
  ) {
    self.executable = executable
    self.bootstrap = bootstrap
    self.appID = appID
    self.team = team
    self.entitlements = entitlements
    self.stackSize = stackSize
    self.signingSource = signingSource
    self.flags = flags
    self.reserved = reserved
  }

  public var developerMode: Bool { flags & 1 != 0 }
  public var isMain: Bool { flags & 2 != 0 }

  /// Decode the exact 64-byte little-endian wire record. Nil means the copied
  /// input was not the fixed record the ABI names.
  // Invariant: the count guard makes every offset read inside `bytes`.
  public init?(wire bytes: UnsafeRawBufferPointer) {
    guard bytes.count == 64 else { return nil }
    self.init(
      executable: unsafe creationWireUInt64(bytes, at: 0),
      bootstrap: unsafe creationWireUInt64(bytes, at: 8),
      appID: unsafe creationWireUInt64(bytes, at: 16),
      team: unsafe creationWireUInt64(bytes, at: 24),
      entitlements: unsafe creationWireUInt64(bytes, at: 32),
      stackSize: unsafe creationWireUInt64(bytes, at: 40),
      signingSource: unsafe creationWireUInt32(bytes, at: 48),
      flags: unsafe creationWireUInt32(bytes, at: 52),
      reserved: unsafe creationWireUInt64(bytes, at: 56))
  }
}

public enum ProcessCreateWireIssue: Equatable, Sendable {
  case invalidOptionsSpan(UserSpanRefusal)
  case optionsCopyFailed
  case zeroExecutableHandle
  case zeroBootstrapHandle
  case unknownSigningSource(UInt32)
  case unknownFlags(UInt32)
  case nonzeroReserved(UInt64)
  case absentDefaultStack
  case developerSignatureWithoutDeveloperMode
}

public enum ProcessCreateWireAssessment: Equatable, Sendable {
  case valid(ProcessCreateOptionsFacts)
  case refused(ProcessCreateWireIssue)
}

/// Validate private `Process.create`'s 64-byte options operand. The options
/// span is byte granular because the ABI copies a fixed byte record, not an
/// aligned tail block. `optionsCopied` is the immutable kernel snapshot; nil
/// or a short snapshot models the fault-recoverable copy failing. Executable
/// and bootstrap handles must be nonzero names, the signer field is the
/// closed four-class vocabulary, flags are limited to developer-mode and
/// main-process bits and the reserved word is zero. A zero stack size is the
/// default selector and is valid only when the composition supplies nonzero
/// `defaultStackSize` evidence; a developer signer requires the
/// developer-mode flag. Resource, job, executable, bootstrap and identity
/// authority remain implementation evidence.
public func assessProcessCreateWire(
  optionsAddress: UInt64, optionsCopied: UnsafeRawBufferPointer?,
  userRange: Range<UInt64>, defaultStackSize: UInt64
) -> ProcessCreateWireAssessment {
  if let refusal = wireSpanRefusal(address: optionsAddress, byteCount: 64, userRange: userRange) {
    return .refused(.invalidOptionsSpan(refusal))
  }
  guard let copied = unsafe optionsCopied, copied.count == 64,
    let facts = unsafe ProcessCreateOptionsFacts(wire: copied)
  else { return .refused(.optionsCopyFailed) }
  guard facts.executable != 0 else { return .refused(.zeroExecutableHandle) }
  guard facts.bootstrap != 0 else { return .refused(.zeroBootstrapHandle) }
  guard let signingSource = processCreateSigningSource(facts.signingSource) else {
    return .refused(.unknownSigningSource(facts.signingSource))
  }
  let unknownFlags = facts.flags & ~UInt32(3)
  guard unknownFlags == 0 else { return .refused(.unknownFlags(unknownFlags)) }
  guard facts.reserved == 0 else { return .refused(.nonzeroReserved(facts.reserved)) }
  guard facts.stackSize != 0 || defaultStackSize != 0 else {
    return .refused(.absentDefaultStack)
  }
  guard signingSource != .developer || facts.developerMode else {
    return .refused(.developerSignatureWithoutDeveloperMode)
  }
  return .valid(facts)
}

public enum JobPolicyOperandWireIssue: Equatable, Sendable {
  case invalidPolicySpan(UserSpanRefusal)
  case policyCopyFailed
  case policy(JobPolicyWireIssue)
}

public enum JobPolicyOperandWireAssessment: Equatable, Sendable {
  case valid(JobPolicyFacts)
  case refused(JobPolicyOperandWireIssue)
}

/// Validate the fixed JobPolicy operand shared by `Job.create` and
/// `Job.setPolicy`. The ABI copies eight words and the production boundary
/// requires the source address to be eight-byte aligned before any copy.
/// `policyCopied` is the immutable kernel snapshot; nil or a short snapshot
/// models the fault-recoverable copy failing. Handle authority is proved
/// before this operand is copied, but is not itself a wire fact this oracle
/// can decide.
public func assessJobPolicyOperandWire(
  policyAddress: UInt64, policyCopied: UnsafeRawBufferPointer?,
  userRange: Range<UInt64>
) -> JobPolicyOperandWireAssessment {
  if let refusal = wireSpanRefusal(
    address: policyAddress, byteCount: 64, userRange: userRange, alignment: 8)
  {
    return .refused(.invalidPolicySpan(refusal))
  }
  guard let copied = unsafe policyCopied, copied.count == 64,
    let facts = unsafe JobPolicyFacts(wire: copied)
  else { return .refused(.policyCopyFailed) }
  switch assessJobPolicy(facts) {
  case .valid:
    return .valid(facts)
  case .refused(let issue):
    return .refused(.policy(issue))
  }
}
