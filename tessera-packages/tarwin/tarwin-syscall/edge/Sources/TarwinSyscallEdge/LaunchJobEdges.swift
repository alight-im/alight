import TarwinSyscallExact

/// Exact argument-wire edges of the process and job calls of Tarwin section
/// 11 and LibTessera section 11. These validators are independent of the
/// production providers: they describe what the wire itself admits, while
/// handle type, rights, entitlement and quota checks remain object-layer
/// decisions.

// Invariant: `bytes` has at least eight bytes at `offset`; callers validate
// the outer record size before using this helper. The integer is the little
// endian wire encoding, never dependent on Swift's in-memory layout.
private func edgeWireUInt64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 {
    unsafe value |= UInt64(bytes[offset + index]) << UInt64(index * 8)
  }
  return value
}

// Invariant: `bytes` has at least four bytes at `offset`, established by the
// caller's record-size and stride validation.
private func edgeWireUInt32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
  var value: UInt32 = 0
  for index in 0..<4 {
    unsafe value |= UInt32(bytes[offset + index]) << UInt32(index * 8)
  }
  return value
}

/// The scalar content of the 64-byte LaunchOptions record. `arguments` and
/// `job` are handle values, not facts this validator can prove; zero means
/// the absent optional handle by LibTessera's handle rule.
public struct LaunchOptionsFacts: Equatable, Sendable {
  public var nameAddress: UInt64
  public var nameByteCount: UInt64
  public var arguments: UInt64
  public var initialHandlesAddress: UInt64
  public var initialCount: UInt32
  public var flags: UInt32
  public var job: UInt64
  public var stackSize: UInt64
  public var reserved: UInt64

  public init(
    nameAddress: UInt64 = 0, nameByteCount: UInt64 = 0, arguments: UInt64 = 0,
    initialHandlesAddress: UInt64 = 0, initialCount: UInt32 = 0, flags: UInt32 = 0,
    job: UInt64 = 0, stackSize: UInt64 = 0, reserved: UInt64 = 0
  ) {
    self.nameAddress = nameAddress
    self.nameByteCount = nameByteCount
    self.arguments = arguments
    self.initialHandlesAddress = initialHandlesAddress
    self.initialCount = initialCount
    self.flags = flags
    self.job = job
    self.stackSize = stackSize
    self.reserved = reserved
  }

  /// Decode the exact wire record. Nil means the copied input was not the
  /// fixed 64 bytes the ABI names.
  // Invariant: the 64-byte guard makes every offset read here inside `bytes`.
  public init?(wire bytes: UnsafeRawBufferPointer) {
    guard bytes.count == 64 else { return nil }
    self.init(
      nameAddress: unsafe edgeWireUInt64(bytes, at: 0),
      nameByteCount: unsafe edgeWireUInt64(bytes, at: 8),
      arguments: unsafe edgeWireUInt64(bytes, at: 16),
      initialHandlesAddress: unsafe edgeWireUInt64(bytes, at: 24),
      initialCount: unsafe edgeWireUInt32(bytes, at: 32),
      flags: unsafe edgeWireUInt32(bytes, at: 36),
      job: unsafe edgeWireUInt64(bytes, at: 40),
      stackSize: unsafe edgeWireUInt64(bytes, at: 48),
      reserved: unsafe edgeWireUInt64(bytes, at: 56))
  }
}

public enum LaunchOptionsIssue: Equatable, Sendable {
  case nameTooLong
  case invalidNameSpan(UserSpanRefusal)
  case tooManyInitialEntries
  case invalidInitialEntrySpan(UserSpanRefusal)
  case unknownFlags(UInt32)
  case nonzeroReserved
}

public enum LaunchOptionsAssessment: Equatable, Sendable {
  case valid
  case refused(LaunchOptionsIssue)
}

private func userSpanIssue(
  address: UInt64, byteCount: UInt64, userRange: Range<UInt64>
) -> UserSpanRefusal? {
  switch assessUserByteSpan(address: address, byteCount: byteCount, userRange: userRange) {
  case .valid, .zeroLengthNoAccess:
    nil
  case .refused(let refusal):
    refusal
  }
}

/// Validate LaunchOptions before any variable-length input is copied. Zero is
/// a valid empty name and a valid empty entry list at any address because no
/// user access occurs. The 256-entry bound is EX-125's private-kernel bound;
/// multiplication is done only after that bound is proved, so no u64 wrap can
/// hide a small apparent span.
public func assessLaunchOptions(
  _ options: LaunchOptionsFacts, userRange: Range<UInt64>
) -> LaunchOptionsAssessment {
  guard options.nameByteCount <= 64 else { return .refused(.nameTooLong) }
  if let issue = userSpanIssue(
    address: options.nameAddress, byteCount: options.nameByteCount, userRange: userRange)
  {
    return .refused(.invalidNameSpan(issue))
  }
  guard options.initialCount <= 256 else { return .refused(.tooManyInitialEntries) }
  let entryBytes = UInt64(options.initialCount) * 16
  if let issue = userSpanIssue(
    address: options.initialHandlesAddress, byteCount: entryBytes, userRange: userRange)
  {
    return .refused(.invalidInitialEntrySpan(issue))
  }
  let unknownFlags = options.flags & ~UInt32(7)
  guard unknownFlags == 0 else { return .refused(.unknownFlags(unknownFlags)) }
  guard options.reserved == 0 else { return .refused(.nonzeroReserved) }
  return .valid
}

/// Whether a StartupTag may be supplied by a parent. Fixed launcher-owned
/// authorities and the reserved Tessera range may not; standard streams and
/// application tags may.
public func parentMaySupplyStartupTag(_ tag: UInt32) -> Bool {
  (tag >= 9 && tag <= 11) || tag >= 4096
}

public enum StartupEntryWireIssue: Equatable, Sendable {
  case byteCountNotWholeEntries
  case reservedTag(index: Int, tag: UInt32)
}

public enum StartupEntryWireAssessment: Equatable, Sendable {
  case valid
  case refused(StartupEntryWireIssue)
}

/// Validate every tag in one copied StartupEntry wire array. Validation is
/// linear in the entries because every entry must be inspected; the entry
/// count itself is bounded before copying, so the cost remains fixed-capacity
/// rather than user-controlled amplification.
// Invariant: the whole-record guard makes `at + 4` lie inside `bytes` on
// every iteration.
public func assessParentStartupEntryWire(
  _ bytes: UnsafeRawBufferPointer
) -> StartupEntryWireAssessment {
  guard bytes.count % 16 == 0 else { return .refused(.byteCountNotWholeEntries) }
  var at = 0
  var index = 0
  while at < bytes.count {
    let tag = unsafe edgeWireUInt32(bytes, at: at)
    guard parentMaySupplyStartupTag(tag) else {
      return .refused(.reservedTag(index: index, tag: tag))
    }
    at += 16
    index += 1
  }
  return .valid
}

public enum ProcessLaunchWireIssue: Equatable, Sendable {
  case invalidOptionsSpan(UserSpanRefusal)
  case optionsCopyFailed
  case options(LaunchOptionsIssue)
  case entriesCopyFailed
  case invalidEntries(StartupEntryWireIssue)
  case nameCopyFailed
  case malformedUTF8Name
}

public enum ProcessLaunchWireAssessment: Equatable, Sendable {
  case valid(LaunchOptionsFacts)
  case refused(ProcessLaunchWireIssue)
}

/// The complete user-memory wire edge of Process.launch after handle
/// authority is assumed to pass. `optionsCopied` is the fixed 64-byte kernel
/// snapshot; `entriesCopied` and `nameCopied` are immutable snapshots of the
/// decoded variable-length spans, with nil modelling a fault-recoverable copy
/// failure. The ordering is the provider's exact ordering for the wire facts
/// it owns: fixed-record span, fixed-record copy, scalar options validation,
/// startup-entry copy and tag validation, then process-name copy and UTF-8
/// validation. Executable, job and port resolution interleaves with that
/// order in production but is object evidence rather than wire shape.
public func assessProcessLaunchWire(
  optionsAddress: UInt64,
  optionsCopied: UnsafeRawBufferPointer?,
  entriesCopied: UnsafeRawBufferPointer?,
  nameCopied: UnsafeRawBufferPointer?,
  userRange: Range<UInt64>
) -> ProcessLaunchWireAssessment {
  if let issue = userSpanIssue(address: optionsAddress, byteCount: 64, userRange: userRange) {
    return .refused(.invalidOptionsSpan(issue))
  }
  guard let optionsCopied = unsafe optionsCopied, optionsCopied.count == 64 else {
    return .refused(.optionsCopyFailed)
  }
  guard let facts = unsafe LaunchOptionsFacts(wire: optionsCopied) else {
    return .refused(.optionsCopyFailed)
  }
  switch assessLaunchOptions(facts, userRange: userRange) {
  case .valid: break
  case .refused(let issue): return .refused(.options(issue))
  }
  let entryBytes = Int(facts.initialCount) * 16
  guard let entries = unsafe entriesCopied, entries.count == entryBytes else {
    return .refused(.entriesCopyFailed)
  }
  switch unsafe assessParentStartupEntryWire(entries) {
  case .valid: break
  case .refused(let issue): return .refused(.invalidEntries(issue))
  }
  guard let name = unsafe nameCopied, name.count == Int(facts.nameByteCount) else {
    return .refused(.nameCopyFailed)
  }
  guard unsafe utf8WireValid(name) else { return .refused(.malformedUTF8Name) }
  return .valid(facts)
}

public enum StartupRightsInterpretation: Equatable, Sendable {
  case passAsIs
  case narrowTo(UInt32)
}

/// The exact meaning of StartupEntry.rights: zero passes the handle as it is;
/// any nonzero low-32-bit mask narrows the existing rights. A requested bit
/// the parent handle lacks cannot be created by the child entry.
public func interpretStartupRights(_ rights: UInt32) -> StartupRightsInterpretation {
  rights == 0 ? .passAsIs : .narrowTo(rights)
}

public func startupEntryRights(callerRights: UInt64, requestedRights: UInt32) -> UInt64 {
  requestedRights == 0 ? callerRights : callerRights & UInt64(requestedRights)
}

/// Scalar content of the 64-byte JobPolicy record, including the reserved
/// words needed for exact nonzero-reserved validation.
public struct JobPolicyFacts: Equatable, Sendable {
  public var maxProcesses: UInt32
  public var maxThreads: UInt32
  public var maxHandlesPerProcess: UInt32
  public var memoryLimit: UInt64
  public var cpuShare: UInt32
  public var maxQos: UInt32
  public var flags: UInt32
  public var reserved0: UInt32
  public var reserved1: InlineArray<7, UInt32>

  public init(
    maxProcesses: UInt32 = 0, maxThreads: UInt32 = 0, maxHandlesPerProcess: UInt32 = 0,
    memoryLimit: UInt64 = 0, cpuShare: UInt32 = 0, maxQos: UInt32 = 0, flags: UInt32 = 0,
    reserved0: UInt32 = 0, reserved1: InlineArray<7, UInt32> = InlineArray(repeating: 0)
  ) {
    self.maxProcesses = maxProcesses
    self.maxThreads = maxThreads
    self.maxHandlesPerProcess = maxHandlesPerProcess
    self.memoryLimit = memoryLimit
    self.cpuShare = cpuShare
    self.maxQos = maxQos
    self.flags = flags
    self.reserved0 = reserved0
    self.reserved1 = reserved1
  }

  public static func == (left: JobPolicyFacts, right: JobPolicyFacts) -> Bool {
    guard left.maxProcesses == right.maxProcesses,
      left.maxThreads == right.maxThreads,
      left.maxHandlesPerProcess == right.maxHandlesPerProcess,
      left.memoryLimit == right.memoryLimit,
      left.cpuShare == right.cpuShare,
      left.maxQos == right.maxQos,
      left.flags == right.flags,
      left.reserved0 == right.reserved0
    else { return false }
    for index in 0..<7 where left.reserved1[index] != right.reserved1[index] {
      return false
    }
    return true
  }

  /// Decode the exact little-endian 64-byte JobPolicy record.
  // Invariant: the 64-byte guard makes every offset read here inside `bytes`.
  public init?(wire bytes: UnsafeRawBufferPointer) {
    guard bytes.count == 64 else { return nil }
    var rest = InlineArray<7, UInt32>(repeating: 0)
    for index in 0..<7 {
      rest[index] = unsafe edgeWireUInt32(bytes, at: 36 + index * 4)
    }
    self.init(
      maxProcesses: unsafe edgeWireUInt32(bytes, at: 0),
      maxThreads: unsafe edgeWireUInt32(bytes, at: 4),
      maxHandlesPerProcess: unsafe edgeWireUInt32(bytes, at: 8),
      memoryLimit: unsafe edgeWireUInt64(bytes, at: 16),
      cpuShare: unsafe edgeWireUInt32(bytes, at: 24),
      maxQos: unsafe edgeWireUInt32(bytes, at: 28),
      flags: unsafe edgeWireUInt32(bytes, at: 32),
      reserved0: unsafe edgeWireUInt32(bytes, at: 12),
      reserved1: rest)
  }
}

public enum JobPolicyWireIssue: Equatable, Sendable {
  case nonzeroReserved(offset: Int)
  case unknownFlags(UInt32)
  case processesAboveArchitecturalMaximum
  case threadsAboveArchitecturalMaximum
  case handlesAboveArchitecturalMaximum
  case unknownQos(UInt32)
}

public enum JobPolicyWireAssessment: Equatable, Sendable {
  case valid
  case refused(JobPolicyWireIssue)
}

/// Validate the representable shape of JobPolicy. A policy that exceeds an
/// architectural maximum is malformed input, not quota exhaustion: it could
/// never name a tighter policy of this kernel. Zero remains meaningful in the
/// axes whose LibTessera contract gives it inheritance/default semantics.
public func assessJobPolicy(_ policy: JobPolicyFacts) -> JobPolicyWireAssessment {
  if policy.reserved0 != 0 { return .refused(.nonzeroReserved(offset: 12)) }
  for index in policy.reserved1.indices where policy.reserved1[index] != 0 {
    return .refused(.nonzeroReserved(offset: 36 + index * 4))
  }
  let unknownFlags = policy.flags & ~UInt32(7)
  if unknownFlags != 0 { return .refused(.unknownFlags(unknownFlags)) }
  if policy.maxProcesses > 1_048_576 { return .refused(.processesAboveArchitecturalMaximum) }
  if policy.maxThreads > 65_536 { return .refused(.threadsAboveArchitecturalMaximum) }
  if policy.maxHandlesPerProcess > 1_048_576 {
    return .refused(.handlesAboveArchitecturalMaximum)
  }
  if policy.maxQos > 5 { return .refused(.unknownQos(policy.maxQos)) }
  return .valid
}

/// The complete ceiling state relevant to whether one policy tightens another.
/// Axes absent from the public JobPolicy record are inherited and therefore
/// cannot be loosened through this ABI.
public struct JobPolicyCeilingFacts: Equatable, Sendable {
  public var maxProcesses: UInt32
  public var maxThreads: UInt32
  public var maxHandlesPerProcess: UInt32
  public var memoryLimit: UInt64
  public var cpuShare: UInt32
  public var maxQos: UInt32

  public init(
    maxProcesses: UInt32, maxThreads: UInt32, maxHandlesPerProcess: UInt32,
    memoryLimit: UInt64, cpuShare: UInt32, maxQos: UInt32
  ) {
    self.maxProcesses = maxProcesses
    self.maxThreads = maxThreads
    self.maxHandlesPerProcess = maxHandlesPerProcess
    self.memoryLimit = memoryLimit
    self.cpuShare = cpuShare
    self.maxQos = maxQos
  }
}

/// Exact tightening comparison. Zero memory and CPU share are unstated and
/// inherit, so they never loosen. Zero threads or handles state no width and
/// likewise cannot loosen; they are resolved by `resolveJobPolicyWidth`.
/// Zero maxProcesses is a real empty-process policy, not an inheritance marker.
public func jobPolicyTightens(
  _ requested: JobPolicyFacts, ceiling: JobPolicyCeilingFacts
) -> Bool {
  requested.maxProcesses <= ceiling.maxProcesses
    && requested.maxThreads <= ceiling.maxThreads
    && requested.maxHandlesPerProcess <= ceiling.maxHandlesPerProcess
    && (requested.memoryLimit == 0 || requested.memoryLimit <= ceiling.memoryLimit)
    && (requested.cpuShare == 0 || requested.cpuShare <= ceiling.cpuShare)
    && requested.maxQos <= ceiling.maxQos
}

/// Resolve a zero width exactly as EX-130 states. Creation receives the
/// system default narrowed by the parent's ceiling; changing an existing job
/// keeps its current width. A stated nonzero width is used as stated after
/// the tightening check.
public func resolveJobPolicyWidth(
  requested: UInt32, ceiling: UInt32, systemDefault: UInt32, creating: Bool
) -> UInt32 {
  guard requested == 0 else { return requested }
  return creating ? min(systemDefault, ceiling) : ceiling
}
