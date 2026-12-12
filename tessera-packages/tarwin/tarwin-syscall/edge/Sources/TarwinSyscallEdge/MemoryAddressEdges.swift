import TarwinSyscallExact

/// Exact wire edges of the memory address-space calls of LibTessera section
/// 6. These validators cover facts carried entirely by the trap words:
/// protection and option vocabularies, whole-page geometry, representable
/// extents, reservation alignment and fixed output-record shape. Object
/// existence, type, rights, entitlement, backing, reservations already in
/// the address space, placement occupancy, entropy and translation or device
/// revocation remain memory-composition evidence.

private func memoryAddressPageSizeValid(_ pageSize: UInt64) -> Bool {
  pageSize >= 4096 && pageSize & (pageSize - 1) == 0
}

/// The protection combinations the Memory wire defines. Write-only and
/// execute-only are not meaningful version-1 memory protections; writable
/// executable memory is a separately named NotEntitled edge rather than an
/// invalid bit pattern.
public enum MemoryProtectionWire: UInt64, Equatable, Sendable {
  case none = 0
  case read = 1
  case readWrite = 3
  case readExecute = 5
}

public enum MemoryProtectionWireAssessment: Equatable, Sendable {
  case valid(MemoryProtectionWire)
  case writeExecuteNotEntitled
  case invalidProtection(UInt64)
}

/// Validate protection exactly in the production order: a word containing
/// both Write and Execute is the universal NotEntitled edge before the
/// valid-combination lattice is consulted. This preserves the distinction
/// between malformed bits and a well-formed operation the specification
/// refuses to every caller.
public func assessMemoryProtectionWire(_ bits: UInt64) -> MemoryProtectionWireAssessment {
  if bits & 2 != 0 && bits & 4 != 0 { return .writeExecuteNotEntitled }
  guard let protection = MemoryProtectionWire(rawValue: bits) else {
    return .invalidProtection(bits)
  }
  return .valid(protection)
}

public enum MemoryAddressRangeWireIssue: Equatable, Sendable {
  case invalidMachinePageSize(UInt64)
  case zeroLength
  case baseNotWholePages
  case lengthNotWholePages
  case extentWraps
}

public enum MemoryAddressRangeWireAssessment: Equatable, Sendable {
  case valid(end: UInt64)
  case refused(MemoryAddressRangeWireIssue)
}

/// Validate one nonzero page-aligned address-space range. The end is allowed
/// to equal `UInt64.max` but not to wrap; whether the range is inside the
/// user region, mapped, reserved, occupied or backed is address-space state,
/// not wire shape.
public func assessMemoryAddressRangeWire(
  base: UInt64, length: UInt64, machinePageSize: UInt64
) -> MemoryAddressRangeWireAssessment {
  guard memoryAddressPageSizeValid(machinePageSize) else {
    return .refused(.invalidMachinePageSize(machinePageSize))
  }
  guard length != 0 else { return .refused(.zeroLength) }
  guard base % machinePageSize == 0 else { return .refused(.baseNotWholePages) }
  guard length % machinePageSize == 0 else { return .refused(.lengthNotWholePages) }
  guard base <= UInt64.max - length else { return .refused(.extentWraps) }
  return .valid(end: base + length)
}

public struct MemoryMapWireFacts: Equatable, Sendable {
  public var protection: MemoryProtectionWire
  public var fixed: Bool
  public var privateCopy: Bool
  public var guardBelow: Bool
  public var guardAbove: Bool
  public var hugePages: Bool
  public var requiresReadRight: Bool
  public var requiresWriteRight: Bool
  public var requiresExecuteRight: Bool

  public init(
    protection: MemoryProtectionWire, fixed: Bool, privateCopy: Bool,
    guardBelow: Bool, guardAbove: Bool, hugePages: Bool,
    requiresReadRight: Bool, requiresWriteRight: Bool, requiresExecuteRight: Bool
  ) {
    self.protection = protection
    self.fixed = fixed
    self.privateCopy = privateCopy
    self.guardBelow = guardBelow
    self.guardAbove = guardAbove
    self.hugePages = hugePages
    self.requiresReadRight = requiresReadRight
    self.requiresWriteRight = requiresWriteRight
    self.requiresExecuteRight = requiresExecuteRight
  }
}

public enum MemoryMapWireIssue: Equatable, Sendable {
  case protectionWriteExecuteNotEntitled
  case invalidProtection(UInt64)
  case unknownOptions(UInt64)
  case zeroLength
  case offsetNotWholePages
  case lengthNotWholePages
  case extentWraps
  case fixedHintNotWholePages
  case fixedMappingExtentWraps
  case invalidMachinePageSize(UInt64)
}

public enum MemoryMapWireAssessment: Equatable, Sendable {
  case valid(MemoryMapWireFacts)
  case refused(MemoryMapWireIssue)
}

/// Memory.map's malformed-wire boundary. The source object's size is absent
/// because it is object evidence. Reservation containment, occupancy and the
/// drawn placement are likewise state or entropy evidence. A fixed hint does
/// have wire geometry of its own: it must be page-aligned and the requested
/// mapping extent must be representable before any reservation is consulted.
/// The rights facts are the exact handle authority the operation will
/// require before those object decisions; a private writable mapping does
/// not require Write on the source because the object cannot be changed
/// through the copy-on-write clone.
public func assessMemoryMapWire(
  offset: UInt64, length: UInt64, protectionBits: UInt64, options: UInt64, hint: UInt64,
  machinePageSize: UInt64
) -> MemoryMapWireAssessment {
  let protection: MemoryProtectionWire
  switch assessMemoryProtectionWire(protectionBits) {
  case .valid(let value): protection = value
  case .writeExecuteNotEntitled: return .refused(.protectionWriteExecuteNotEntitled)
  case .invalidProtection(let bits): return .refused(.invalidProtection(bits))
  }
  let unknownOptions = options & ~UInt64(31)
  guard unknownOptions == 0 else { return .refused(.unknownOptions(unknownOptions)) }
  guard memoryAddressPageSizeValid(machinePageSize) else {
    return .refused(.invalidMachinePageSize(machinePageSize))
  }
  guard length != 0 else { return .refused(.zeroLength) }
  guard offset % machinePageSize == 0 else { return .refused(.offsetNotWholePages) }
  guard length % machinePageSize == 0 else { return .refused(.lengthNotWholePages) }
  guard offset <= UInt64.max - length else { return .refused(.extentWraps) }
  if options & 1 != 0 {
    guard hint % machinePageSize == 0 else { return .refused(.fixedHintNotWholePages) }
    guard hint <= UInt64.max - length else { return .refused(.fixedMappingExtentWraps) }
  }
  let privateCopy = options & 2 != 0
  return .valid(
    MemoryMapWireFacts(
      protection: protection,
      fixed: options & 1 != 0,
      privateCopy: privateCopy,
      guardBelow: options & 4 != 0,
      guardAbove: options & 8 != 0,
      hugePages: options & 16 != 0,
      requiresReadRight: protectionBits & 1 != 0,
      requiresWriteRight: protectionBits & 2 != 0 && !privateCopy,
      requiresExecuteRight: protectionBits & 4 != 0))
}

public enum MemoryProtectWireIssue: Equatable, Sendable {
  case protectionWriteExecuteNotEntitled
  case invalidProtection(UInt64)
  case range(MemoryAddressRangeWireIssue)
}

public enum MemoryProtectWireAssessment: Equatable, Sendable {
  case valid(MemoryProtectionWire)
  case refused(MemoryProtectWireIssue)
}

/// Memory.protect uses the same protection lattice as Memory.map followed by
/// the same nonzero whole-page range rule as unmap, commit and decommit. Its
/// per-mapping authority ceiling is established by the map that made each
/// record and is therefore not a fact of the protect trap words.
public func assessMemoryProtectWire(
  base: UInt64, length: UInt64, protectionBits: UInt64, machinePageSize: UInt64
) -> MemoryProtectWireAssessment {
  let protection: MemoryProtectionWire
  switch assessMemoryProtectionWire(protectionBits) {
  case .valid(let value): protection = value
  case .writeExecuteNotEntitled: return .refused(.protectionWriteExecuteNotEntitled)
  case .invalidProtection(let bits): return .refused(.invalidProtection(bits))
  }
  switch assessMemoryAddressRangeWire(
    base: base, length: length, machinePageSize: machinePageSize)
  {
  case .valid:
    return .valid(protection)
  case .refused(let issue):
    return .refused(.range(issue))
  }
}

public enum MemoryReserveWireIssue: Equatable, Sendable {
  case invalidMachinePageSize(UInt64)
  case zeroLength
  case lengthNotWholePages
  case zeroAlignment
  case alignmentNotWholePages
  case alignmentNotPowerOfTwo(UInt64)
  case hintRoundingWraps
}

public enum MemoryReserveWireAssessment: Equatable, Sendable {
  case valid
  case refused(MemoryReserveWireIssue)
}

/// Memory.reserve carries no fixed-address bit. Its alignment is a nonzero
/// power-of-two number of machine pages, and the hint must be able to round
/// up to that alignment in a representable address. Whether a suitably large
/// gap exists is placement evidence rather than malformed input.
public func assessMemoryReserveWire(
  length: UInt64, alignment: UInt64, hint: UInt64, machinePageSize: UInt64
) -> MemoryReserveWireAssessment {
  guard memoryAddressPageSizeValid(machinePageSize) else {
    return .refused(.invalidMachinePageSize(machinePageSize))
  }
  guard length != 0 else { return .refused(.zeroLength) }
  guard length % machinePageSize == 0 else { return .refused(.lengthNotWholePages) }
  guard alignment != 0 else { return .refused(.zeroAlignment) }
  guard alignment % machinePageSize == 0 else { return .refused(.alignmentNotWholePages) }
  guard alignment & (alignment - 1) == 0 else {
    return .refused(.alignmentNotPowerOfTwo(alignment))
  }
  guard hint <= UInt64.max - (alignment - 1) else { return .refused(.hintRoundingWraps) }
  return .valid
}

public enum MemoryQueryWireIssue: Equatable, Sendable {
  case invalidOutputSpan(UserSpanRefusal)
}

public enum MemoryQueryWireAssessment: Equatable, Sendable {
  /// The output offer is large enough and the fixed 56-byte record span is
  /// valid. The queried address itself is deliberately unconstrained: a hole
  /// is NotFound evidence, never malformed wire.
  case valid
  /// A short output offer is the ABI's BufferTooSmall edge. No part of the
  /// output span is accessed in this case, however malformed its address is.
  case bufferTooSmall(required: UInt64)
  case refused(MemoryQueryWireIssue)
}

/// Memory.query writes exactly one 56-byte record when the offered capacity
/// reaches that size. Extra capacity is caller slack and is not accessed;
/// insufficient capacity is the distinct BufferTooSmall outcome before any
/// output access.
public func assessMemoryQueryWire(
  outputAddress: UInt64, outputCapacity: UInt64, userRange: Range<UInt64>
) -> MemoryQueryWireAssessment {
  guard outputCapacity >= 56 else { return .bufferTooSmall(required: 56) }
  switch assessUserByteSpan(address: outputAddress, byteCount: 56, userRange: userRange) {
  case .valid:
    return .valid
  case .zeroLengthNoAccess:
    // A fixed 56-byte record never performs a zero-length access; this case
    // cannot be produced by assessUserByteSpan for that byte count.
    return .refused(.invalidOutputSpan(.emptyUserRange))
  case .refused(let refusal):
    return .refused(.invalidOutputSpan(refusal))
  }
}

public enum MemoryCachePolicyWireAssessment: Equatable, Sendable {
  case valid(policy: UInt64)
  case unknownPolicy(UInt64)
}

/// Memory.setCachePolicy has the closed scalar vocabulary write-back,
/// write-combining, uncached and device. Whether uncached/device policies are
/// admissible for the object, whether the caller has the driver entitlement
/// and whether all translations can be revoked are memory-owner evidence.
public func assessMemoryCachePolicyWire(_ policyWord: UInt64) -> MemoryCachePolicyWireAssessment {
  policyWord <= 3 ? .valid(policy: policyWord) : .unknownPolicy(policyWord)
}
