/// Arm Statistical Profiling Extension record-stream decoding (Tarwin
/// section 28.3). The session surface in `StatisticalProfiling.swift` makes
/// hardware write packets into a pinned buffer; this surface turns those
/// bytes back into exact architectural evidence without allocation, recursion
/// or host-library dependence. It is intentionally a packet decoder rather
/// than a profiler: sample grouping, timestamp policy, privilege attribution
/// and storage belong to the performance-session composition.
///
/// The stream format is little-endian and packetized. This is PMSIDR record
/// format zero; discovery refuses nonzero formats rather than letting these
/// packet meanings drift onto hardware this port has not decoded. Short
/// packets have one header byte; extended packets have two. Payload size is
/// the architectural
/// power-of-two encoding in header bits [5:4] (one, two, four or eight
/// bytes). Unknown address, counter or operation indices are preserved as
/// indices instead of being silently coerced into a known meaning: they are
/// evidence this decoder cannot interpret, while their packet framing still
/// lets the composition reach later bytes exactly.

/// Byte evidence used by the statistical-profiling decoder. A source is a
/// bounded snapshot of bytes already drained or copied by the composition.
/// It must be stable for one decode operation; the decoder never writes it
/// and never retains the source beyond the generic cursor that owns it.
public protocol ArmStatisticalProfilingRecordByteSource {
  @_semantics("tarwin.context.any")
  func byte(at offset: UInt64) -> UInt8?
}

/// A byte source over pinned memory. This is the production adapter for a
/// profiling-buffer snapshot; using the original buffer address as the
/// decoder's `bufferAddress` preserves alignment-packet semantics even when
/// the snapshot itself was copied elsewhere.
@safe
public struct ArmStatisticalProfilingRecordMemory: ArmStatisticalProfilingRecordByteSource {
  private let base: UnsafePointer<UInt8>
  public let count: UInt64

  // Invariant: the caller of this `@unsafe` initializer vouches that `base`
  // is readable for `count` bytes for the lifetime of every decode using the
  // value. Normally those are pinned profiling-buffer bytes copied or frozen
  // before PMBSR is cleared. No byte is written through this pointer.
  @_semantics("tarwin.context.any")
  @unsafe public init(base: UnsafePointer<UInt8>, count: UInt64) {
    unsafe self.base = unsafe base
    self.count = count
  }

  @_semantics("tarwin.context.any")
  public func byte(at offset: UInt64) -> UInt8? {
    guard offset < count, let index = Int(exactly: offset) else { return nil }
    // Invariant: the bounds check above and the initializer invariant make
    // `index` inside the pinned readable extent.
    return unsafe base[index]
  }
}

/// Architectural packet classes in the SPE record stream.
public enum ArmStatisticalProfilingPacketKind: UInt8, Equatable, Sendable {
  case pad = 0
  case end = 1
  case timestamp = 2
  case address = 3
  case counter = 4
  case context = 5
  case operationType = 6
  case events = 7
  case dataSource = 8
}

/// One framed packet. `index` is the architectural short or extended index,
/// `payload` is the zero-extended little-endian payload and `byteCount` is
/// the exact number of stream bytes consumed, including headers and padding.
/// Semantic interpretation is layered below; a packet with an unrecognized
/// index still has exact framing evidence.
public struct ArmStatisticalProfilingPacket: Equatable, Sendable {
  public let kind: ArmStatisticalProfilingPacketKind
  public let index: UInt8
  public let payload: UInt64
  public let byteCount: UInt32
  public let extendedHeader: Bool

  @_semantics("tarwin.context.any")
  public init(
    kind: ArmStatisticalProfilingPacketKind,
    index: UInt8,
    payload: UInt64,
    byteCount: UInt32,
    extendedHeader: Bool = false
  ) {
    self.kind = kind
    self.index = index
    self.payload = payload
    self.byteCount = byteCount
    self.extendedHeader = extendedHeader
  }
}

public enum ArmStatisticalProfilingPacketDecodeStatus: UInt8, Equatable, Sendable {
  /// A complete packet was decoded.
  case packet = 0
  /// The supplied byte window ended before the packet was complete. This is
  /// not corruption when the window is a prefix of bytes still being drained.
  case incomplete = 1
  /// The bytes cannot begin a packet in the architectural stream this decoder
  /// implements. The composition must not skip forward and invent resynchronization.
  case malformed = 2
}

/// Result of decoding at one stream offset. `packet` exists exactly when
/// `status == .packet`.
public struct ArmStatisticalProfilingPacketDecode: Equatable, Sendable {
  public let status: ArmStatisticalProfilingPacketDecodeStatus
  public let packet: ArmStatisticalProfilingPacket?

  @_semantics("tarwin.context.any")
  public init(status: ArmStatisticalProfilingPacketDecodeStatus, packet: ArmStatisticalProfilingPacket? = nil) {
    self.status = status
    self.packet = packet
  }
}

@_semantics("tarwin.context.any")
private func armSPEPayloadBytes(header: UInt8) -> UInt64 {
  UInt64(1) << UInt64((header >> 4) & 3)
}

@_semantics("tarwin.context.any")
private func armSPEShortIndex(_ header: UInt8) -> UInt8 {
  header & 7
}

@_semantics("tarwin.context.any")
private func armSPEExtendedIndex(_ header0: UInt8, _ header1: UInt8) -> UInt8 {
  ((header0 & 3) << 3) | (header1 & 7)
}

@_semantics("tarwin.context.any")
private func armSPEDecodePayload<S: ArmStatisticalProfilingRecordByteSource>(
  source: S,
  offset: UInt64,
  available: UInt64,
  header: UInt8,
  headerBytes: UInt64
) -> (payload: UInt64, bytes: UInt64)? {
  let payloadBytes = armSPEPayloadBytes(header: header)
  let total = headerBytes + payloadBytes
  guard available >= total else { return nil }
  var payload: UInt64 = 0
  var index: UInt64 = 0
  while index < payloadBytes {
    guard let byte = source.byte(at: offset + headerBytes + index) else { return nil }
    payload |= UInt64(byte) << (index * 8)
    index += 1
  }
  return (payload, total)
}

/// Decode the packet beginning at `offset` in a byte window of `length`
/// bytes. `bufferAddress` is the virtual address corresponding to byte zero
/// of the original profiling buffer, not necessarily the address of copied
/// snapshot storage. Alignment packets are defined by that architectural
/// write address; substituting host-copy alignment would decode a different
/// stream.
///
/// The decode touches each packet byte once and performs work independent of
/// record or buffer length. Incomplete input never consumes bytes. A lone
/// extended-header first byte in a finite window is malformed because the
/// second header byte is part of the same packet frame, not optional trailing
/// padding.
@_semantics("tarwin.context.any")
public func armStatisticalProfilingDecodePacket<S: ArmStatisticalProfilingRecordByteSource>(
  source: S,
  offset: UInt64,
  length: UInt64,
  bufferAddress: UInt64
) -> ArmStatisticalProfilingPacketDecode {
  guard offset < length else {
    return ArmStatisticalProfilingPacketDecode(status: .incomplete)
  }
  let available = length - offset
  guard let header0 = source.byte(at: offset) else {
    return ArmStatisticalProfilingPacketDecode(status: .incomplete)
  }

  if header0 == 0 {
    return ArmStatisticalProfilingPacketDecode(
      status: .packet,
      packet: ArmStatisticalProfilingPacket(kind: .pad, index: 0, payload: 0, byteCount: 1))
  }
  if header0 == 1 {
    return ArmStatisticalProfilingPacketDecode(
      status: .packet,
      packet: ArmStatisticalProfilingPacket(kind: .end, index: 0, payload: 0, byteCount: 1))
  }
  if header0 == 0x71 {
    guard let decoded = armSPEDecodePayload(
      source: source, offset: offset, available: available, header: header0, headerBytes: 1)
    else { return ArmStatisticalProfilingPacketDecode(status: .incomplete) }
    return ArmStatisticalProfilingPacketDecode(
      status: .packet,
      packet: ArmStatisticalProfilingPacket(
        kind: .timestamp, index: 0, payload: decoded.payload, byteCount: UInt32(decoded.bytes)))
  }

  let eventSourceMask: UInt8 = 0xc0 | 0x0f
  if header0 & eventSourceMask == 0x42 {
    guard let decoded = armSPEDecodePayload(
      source: source, offset: offset, available: available, header: header0, headerBytes: 1)
    else { return ArmStatisticalProfilingPacketDecode(status: .incomplete) }
    return ArmStatisticalProfilingPacketDecode(
      status: .packet,
      packet: ArmStatisticalProfilingPacket(
        kind: .events,
        index: 0,
        payload: decoded.payload,
        byteCount: UInt32(decoded.bytes)))
  }
  if header0 & eventSourceMask == 0x43 {
    guard let decoded = armSPEDecodePayload(
      source: source, offset: offset, available: available, header: header0, headerBytes: 1)
    else { return ArmStatisticalProfilingPacketDecode(status: .incomplete) }
    return ArmStatisticalProfilingPacketDecode(
      status: .packet,
      packet: ArmStatisticalProfilingPacket(
        kind: .dataSource, index: 0, payload: decoded.payload, byteCount: UInt32(decoded.bytes)))
  }

  let classMask: UInt8 = 0xfc
  if header0 & classMask == 0x64 {
    guard let decoded = armSPEDecodePayload(
      source: source, offset: offset, available: available, header: header0, headerBytes: 1)
    else { return ArmStatisticalProfilingPacketDecode(status: .incomplete) }
    return ArmStatisticalProfilingPacketDecode(
      status: .packet,
      packet: ArmStatisticalProfilingPacket(
        kind: .context,
        index: header0 & 3,
        payload: decoded.payload,
        byteCount: UInt32(decoded.bytes)))
  }
  if header0 & classMask == 0x48 {
    guard let decoded = armSPEDecodePayload(
      source: source, offset: offset, available: available, header: header0, headerBytes: 1)
    else { return ArmStatisticalProfilingPacketDecode(status: .incomplete) }
    return ArmStatisticalProfilingPacketDecode(
      status: .packet,
      packet: ArmStatisticalProfilingPacket(
        kind: .operationType,
        index: header0 & 3,
        payload: decoded.payload,
        byteCount: UInt32(decoded.bytes)))
  }

  var header = header0
  var headerBytes: UInt64 = 1
  var extended = false
  if header0 & classMask == 0x20 {
    guard available > 1, let header1 = source.byte(at: offset + 1) else {
      return ArmStatisticalProfilingPacketDecode(status: .malformed)
    }
    extended = true
    headerBytes = 2
    header = header1

    if header1 == 0 {
      let alignment = UInt64(1) << UInt64((header0 & 0x0f) + 1)
      let (position, overflow) = bufferAddress.addingReportingOverflow(offset)
      guard !overflow else { return ArmStatisticalProfilingPacketDecode(status: .malformed) }
      let consumed = alignment - (position & (alignment - 1))
      guard available >= consumed, consumed <= UInt64(UInt32.max) else {
        return ArmStatisticalProfilingPacketDecode(status: .incomplete)
      }
      return ArmStatisticalProfilingPacketDecode(
        status: .packet,
        packet: ArmStatisticalProfilingPacket(
          kind: .pad,
          index: 0,
          payload: 0,
          byteCount: UInt32(consumed),
          extendedHeader: true))
    }
  }

  let indexedMask: UInt8 = 0xf8
  if header & indexedMask == 0xb0 {
    guard let decoded = armSPEDecodePayload(
      source: source, offset: offset, available: available, header: header, headerBytes: headerBytes)
    else { return ArmStatisticalProfilingPacketDecode(status: .incomplete) }
    let index = extended ? armSPEExtendedIndex(header0, header) : armSPEShortIndex(header)
    return ArmStatisticalProfilingPacketDecode(
      status: .packet,
      packet: ArmStatisticalProfilingPacket(
        kind: .address,
        index: index,
        payload: decoded.payload,
        byteCount: UInt32(decoded.bytes),
        extendedHeader: extended))
  }
  if header & indexedMask == 0x98 {
    guard let decoded = armSPEDecodePayload(
      source: source, offset: offset, available: available, header: header, headerBytes: headerBytes)
    else { return ArmStatisticalProfilingPacketDecode(status: .incomplete) }
    let index = extended ? armSPEExtendedIndex(header0, header) : armSPEShortIndex(header)
    return ArmStatisticalProfilingPacketDecode(
      status: .packet,
      packet: ArmStatisticalProfilingPacket(
        kind: .counter,
        index: index,
        payload: decoded.payload,
        byteCount: UInt32(decoded.bytes),
        extendedHeader: extended))
  }

  return ArmStatisticalProfilingPacketDecode(status: .malformed)
}

/// A bounded streaming cursor over a finite drained byte window. It is value
/// state only: no allocation, no ownership of the underlying memory and no
/// implicit resynchronization after malformed input. On `.incomplete` or
/// `.malformed` the offset remains at the offending packet so a caller can
/// retain the tail or diagnose corruption exactly.
public struct ArmStatisticalProfilingRecordCursor<Source: ArmStatisticalProfilingRecordByteSource> {
  public let source: Source
  public let length: UInt64
  public let bufferAddress: UInt64
  public private(set) var offset: UInt64

  @_semantics("tarwin.context.any")
  public init(source: Source, length: UInt64, bufferAddress: UInt64, offset: UInt64 = 0) {
    self.source = source
    self.length = length
    self.bufferAddress = bufferAddress
    self.offset = offset
  }

  @_semantics("tarwin.context.any")
  public mutating func nextPacket() -> ArmStatisticalProfilingPacketDecode {
    let decoded = armStatisticalProfilingDecodePacket(
      source: source, offset: offset, length: length, bufferAddress: bufferAddress)
    if decoded.status == .packet, let packet = decoded.packet {
      offset += UInt64(packet.byteCount)
    }
    return decoded
  }

  /// Scan one complete record without copying it. Leading padding is stream
  /// separation, not sample evidence. The cursor commits only when an END
  /// packet is reached; a truncated or malformed partial record leaves the
  /// original offset intact so the caller can retain the tail or fail the
  /// session without losing the exact corruption position. Scanning one
  /// record touches each of its packets once and never scans unrelated bytes.
  @_semantics("tarwin.context.any")
  public mutating func nextRecord() -> ArmStatisticalProfilingRecordScan {
    var probe = self
    var recordStart: UInt64?
    var packetCount: UInt64 = 0
    while true {
      let packetOffset = probe.offset
      let decoded = probe.nextPacket()
      guard decoded.status == .packet, let packet = decoded.packet else {
        return ArmStatisticalProfilingRecordScan(
          status: decoded.status == .incomplete ? .incomplete : .malformed,
          failingOffset: packetOffset)
      }
      if packet.kind == .pad, recordStart == nil { continue }
      if recordStart == nil { recordStart = packetOffset }
      packetCount += 1
      guard packet.kind == .end else { continue }
      guard let start = recordStart else {
        return ArmStatisticalProfilingRecordScan(status: .malformed, failingOffset: packetOffset)
      }
      self = probe
      return ArmStatisticalProfilingRecordScan(
        status: .record,
        recordRange: start..<probe.offset,
        packetCount: packetCount)
    }
  }

  /// Scan and semantically aggregate one END-terminated record in the same
  /// single pass. This is still only architectural evidence: no timestamp is
  /// converted to a composition clock, no context identifier is attributed to
  /// an owner and no sample record is serialized. Repeated packets are counted
  /// exactly and stop the corresponding `uniqueValue` convenience from
  /// pretending that one ambiguous value is authoritative.
  @_semantics("tarwin.context.any")
  public mutating func nextRecordEvidence() -> ArmStatisticalProfilingRecordEvidenceScan {
    var probe = self
    var recordStart: UInt64?
    var packetCount: UInt64 = 0
    var evidence = ArmStatisticalProfilingRecordEvidence()
    while true {
      let packetOffset = probe.offset
      let decoded = probe.nextPacket()
      guard decoded.status == .packet, let packet = decoded.packet else {
        return ArmStatisticalProfilingRecordEvidenceScan(
          status: decoded.status == .incomplete ? .incomplete : .malformed,
          failingOffset: packetOffset)
      }
      if packet.kind == .pad, recordStart == nil { continue }
      if recordStart == nil { recordStart = packetOffset }
      packetCount += 1
      evidence.consume(packet: packet)
      guard packet.kind == .end else { continue }
      guard let start = recordStart else {
        return ArmStatisticalProfilingRecordEvidenceScan(
          status: .malformed, failingOffset: packetOffset)
      }
      self = probe
      return ArmStatisticalProfilingRecordEvidenceScan(
        status: .record,
        recordRange: start..<probe.offset,
        packetCount: packetCount,
        evidence: evidence)
    }
  }
}

public enum ArmStatisticalProfilingRecordScanStatus: UInt8, Equatable, Sendable {
  case record = 0
  case incomplete = 1
  case malformed = 2
}

/// One END-terminated record scan. `recordRange` indexes the original
/// drained byte window, including any non-leading padding physically inside
/// the record but excluding separation padding before its first evidence
/// packet. `failingOffset` is the exact packet start that was truncated or
/// malformed when no record was produced.
public struct ArmStatisticalProfilingRecordScan: Equatable, Sendable {
  public let status: ArmStatisticalProfilingRecordScanStatus
  public let recordRange: Range<UInt64>?
  public let packetCount: UInt64
  public let failingOffset: UInt64?

  @_semantics("tarwin.context.any")
  public init(
    status: ArmStatisticalProfilingRecordScanStatus,
    recordRange: Range<UInt64>? = nil,
    packetCount: UInt64 = 0,
    failingOffset: UInt64? = nil
  ) {
    self.status = status
    self.recordRange = recordRange
    self.packetCount = packetCount
    self.failingOffset = failingOffset
  }
}

// MARK: - Address packets

/// Meaning of an architectural address-packet index known to this decoder.
public enum ArmStatisticalProfilingAddressKind: UInt8, Equatable, Sendable {
  case instruction = 0
  case branchTarget = 1
  case dataVirtual = 2
  case dataPhysical = 3
  case previousBranchTarget = 4
  case unknown = 5
}

/// Decoded address evidence. Address packets carry an eight-byte payload;
/// for instruction, branch and physical addresses byte seven contains
/// metadata and is therefore not folded into `address`. Data virtual-address
/// packets use the payload as address evidence directly.
public struct ArmStatisticalProfilingAddress: Equatable, Sendable {
  public let kind: ArmStatisticalProfilingAddressKind
  public let index: UInt8
  public let address: UInt64
  public let nonSecure: Bool?
  /// Architectural EL field for instruction and branch-target packets.
  public let exceptionLevel: UInt8?
  /// Physical-address CH attribute evidence.
  public let cacheableHome: Bool?
  /// Physical-address page-attribute bits [3:0].
  public let pageAttributes: UInt8?
  public let rawPayload: UInt64

  @_semantics("tarwin.context.any")
  public init(packet: ArmStatisticalProfilingPacket) {
    precondition(packet.kind == .address)
    index = packet.index
    rawPayload = packet.payload
    let low56 = packet.payload & 0x00ff_ffff_ffff_ffff
    switch packet.index {
    case 0:
      kind = .instruction
      address = low56
      nonSecure = packet.payload & (UInt64(1) << 63) != 0
      exceptionLevel = UInt8((packet.payload >> 61) & 3)
      cacheableHome = nil
      pageAttributes = nil
    case 1:
      kind = .branchTarget
      address = low56
      nonSecure = packet.payload & (UInt64(1) << 63) != 0
      exceptionLevel = UInt8((packet.payload >> 61) & 3)
      cacheableHome = nil
      pageAttributes = nil
    case 2:
      kind = .dataVirtual
      address = packet.payload
      nonSecure = nil
      exceptionLevel = nil
      cacheableHome = nil
      pageAttributes = nil
    case 3:
      kind = .dataPhysical
      address = low56
      nonSecure = packet.payload & (UInt64(1) << 63) != 0
      exceptionLevel = nil
      cacheableHome = packet.payload & (UInt64(1) << 62) != 0
      pageAttributes = UInt8((packet.payload >> 56) & 0x0f)
    case 4:
      kind = .previousBranchTarget
      address = low56
      nonSecure = packet.payload & (UInt64(1) << 63) != 0
      exceptionLevel = UInt8((packet.payload >> 61) & 3)
      cacheableHome = nil
      pageAttributes = nil
    default:
      kind = .unknown
      address = packet.payload
      nonSecure = nil
      exceptionLevel = nil
      cacheableHome = nil
      pageAttributes = nil
    }
  }
}

// MARK: - Context packets

/// Context-identifier evidence. Indices zero and one select the architectural
/// CONTEXTIDR_EL1 and CONTEXTIDR_EL2 registers. Indices two and three are
/// reserved: AArch64 has no CONTEXTIDR_EL3 or CONTEXTIDR_EL4, so retaining
/// them as unknown-index facts is fail-closed evidence rather than inventing
/// exception levels that cannot exist. Tarwin's host
/// composition decides whether a valid identifier names a user process,
/// kernel partition or guest context; this type preserves only the
/// architectural register identity and value.
public struct ArmStatisticalProfilingContext: Equatable, Sendable {
  public let index: UInt8
  /// The architectural exception level for indices zero and one, or nil for
  /// reserved indices two and three.
  public let exceptionLevel: UInt8?
  public let value: UInt32
  public let rawPayload: UInt64

  @_semantics("tarwin.context.any")
  public init(packet: ArmStatisticalProfilingPacket) {
    precondition(packet.kind == .context)
    index = packet.index
    exceptionLevel = packet.index <= 1 ? packet.index + 1 : nil
    value = UInt32(truncatingIfNeeded: packet.payload)
    rawPayload = packet.payload
  }
}

// MARK: - Counter packets

public enum ArmStatisticalProfilingLatencyKind: UInt8, Equatable, Sendable {
  case total = 0
  case issue = 1
  case translation = 2
  case unknown = 3
}

/// Latency-counter evidence. The architectural packet payload is retained in
/// full; `value` is its low sixteen-bit counter field. Whether the counter
/// saturates at 12 or 16 bits is machine evidence in the session capabilities.
public struct ArmStatisticalProfilingLatency: Equatable, Sendable {
  public let kind: ArmStatisticalProfilingLatencyKind
  public let index: UInt8
  public let value: UInt16
  public let rawPayload: UInt64

  @_semantics("tarwin.context.any")
  public init(packet: ArmStatisticalProfilingPacket) {
    precondition(packet.kind == .counter)
    index = packet.index
    rawPayload = packet.payload
    value = UInt16(truncatingIfNeeded: packet.payload)
    switch packet.index {
    case 0: kind = .total
    case 1: kind = .issue
    case 2: kind = .translation
    default: kind = .unknown
    }
  }
}

// MARK: - Event packets

/// Architecturally assigned SPE event bits. Bits not assigned by the SPE
/// architecture implemented by this decoder remain exact raw evidence rather
/// than being discarded; implementation-defined meanings require CPU-model
/// evidence outside this architecture surface.
public struct ArmStatisticalProfilingEvents: OptionSet, Equatable, Sendable {
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  public static let exceptionGenerated = Self(rawValue: 1 << 0)
  public static let retired = Self(rawValue: 1 << 1)
  public static let level1DataAccess = Self(rawValue: 1 << 2)
  public static let level1DataRefill = Self(rawValue: 1 << 3)
  public static let tlbAccess = Self(rawValue: 1 << 4)
  public static let tlbWalk = Self(rawValue: 1 << 5)
  public static let notTaken = Self(rawValue: 1 << 6)
  public static let mispredicted = Self(rawValue: 1 << 7)
  public static let lastLevelCacheAccess = Self(rawValue: 1 << 8)
  public static let lastLevelCacheMiss = Self(rawValue: 1 << 9)
  public static let remoteAccess = Self(rawValue: 1 << 10)
  public static let alignmentFault = Self(rawValue: 1 << 11)
  public static let transactional = Self(rawValue: 1 << 16)
  public static let partialPredicate = Self(rawValue: 1 << 17)
  public static let emptyPredicate = Self(rawValue: 1 << 18)
  public static let level2DataAccess = Self(rawValue: 1 << 19)
  public static let level2DataMiss = Self(rawValue: 1 << 20)
  public static let cacheDataModified = Self(rawValue: 1 << 21)
  public static let recentlyFetched = Self(rawValue: 1 << 22)
  public static let dataSnooped = Self(rawValue: 1 << 23)
  public static let streamingSVEMode = Self(rawValue: 1 << 24)
  public static let smcu = Self(rawValue: 1 << 25)

  public static let architecturallyAssigned: Self = [
    .exceptionGenerated, .retired, .level1DataAccess, .level1DataRefill,
    .tlbAccess, .tlbWalk, .notTaken, .mispredicted,
    .lastLevelCacheAccess, .lastLevelCacheMiss, .remoteAccess, .alignmentFault,
    .transactional, .partialPredicate, .emptyPredicate,
    .level2DataAccess, .level2DataMiss, .cacheDataModified,
    .recentlyFetched, .dataSnooped, .streamingSVEMode, .smcu,
  ]

  /// Payload bits outside the architectural set this decoder implements.
  /// These are not noise: implementations may assign them, but interpreting
  /// them requires exact CPU-model evidence.
  @_semantics("tarwin.context.any")
  public var implementationDefinedBits: UInt64 {
    rawValue & ~Self.architecturallyAssigned.rawValue
  }
}

// MARK: - Operation-type packets

public enum ArmStatisticalProfilingOperationClass: UInt8, Equatable, Sendable {
  case other = 0
  case loadStoreAtomic = 1
  case branchOrExceptionReturn = 2
  case unknown = 3
}

public enum ArmStatisticalProfilingOperationSubclass: UInt8, Equatable, Sendable {
  case unspecified = 0
  case other = 1
  case sveOther = 2
  case smeOther = 3
  case generalPurposeRegister = 4
  case simdFloatingPointRegister = 5
  case unspecifiedRegister = 6
  case nestedVirtualizationSystemRegister = 7
  case memoryTaggingTagOperation = 8
  case memoryCopy = 9
  case memorySet = 10
  case extendedLoadStoreAtomic = 11
  case sveOrSMERegister = 12
  case guardedControlStack = 13
  case unknown = 14
}

public enum ArmStatisticalProfilingCallReturnKind: UInt8, Equatable, Sendable {
  case none = 0
  case branchWithLink = 1
  case returnBranch = 2
  case nonLinkReturn = 3
}

/// Operation-classification evidence decoded from one operation-type packet.
/// The payload reuses bit positions by class and subclass, so every Boolean
/// is optional: nil means the architectural packet class does not assign that
/// meaning, never false evidence. Lengths are in bits and are nil unless the
/// classified vector/matrix subclass carries the corresponding field.
public struct ArmStatisticalProfilingOperation: Equatable, Sendable {
  public let operationClass: ArmStatisticalProfilingOperationClass
  public let subclass: ArmStatisticalProfilingOperationSubclass
  /// Load/store direction for load-store-atomic class packets.
  public let isStore: Bool?
  /// Atomic-operation evidence, assigned for the extended load/store subclass.
  public let isAtomic: Bool?
  /// Exclusive-operation evidence, assigned for the extended load/store subclass.
  public let isExclusive: Bool?
  /// Acquire/release evidence, assigned for the extended load/store subclass.
  public let isAcquireRelease: Bool?
  /// Floating-point evidence for other, SVE-other and SME-other operations.
  public let isFloatingPoint: Bool?
  /// Advanced SIMD evidence for the plain other-operation subclass.
  public let isAdvancedSIMD: Bool?
  /// Predication evidence for SVE operation subclasses.
  public let isPredicated: Bool?
  /// Scatter/gather evidence for the load-store SVE/SME register subclass.
  public let isScatterGather: Bool?
  /// Conditional-branch evidence for branch/exception-return packets.
  public let isConditional: Bool?
  /// Conditional-select evidence for the plain other-operation subclass.
  public let isConditionalSelect: Bool?
  /// Indirect-branch evidence for branch/exception-return packets.
  public let isIndirectBranch: Bool?
  /// Guarded-control-stack evidence for branch/exception-return packets.
  public let usesGuardedControlStack: Bool?
  /// Common-operation evidence for the load-store guarded-control-stack subclass.
  public let isGuardedControlStackCommon: Bool?
  /// Call-return subclassification for branch/exception-return packets.
  public let callReturnKind: ArmStatisticalProfilingCallReturnKind?
  public let effectiveVectorLength: UInt32?
  public let effectiveTileSize: UInt32?
  public let rawPayload: UInt64

  @_semantics("tarwin.context.any")
  public init(packet: ArmStatisticalProfilingPacket) {
    precondition(packet.kind == .operationType)
    let payload = packet.payload
    rawPayload = payload

    switch packet.index & 3 {
    case 0: operationClass = .other
    case 1: operationClass = .loadStoreAtomic
    case 2: operationClass = .branchOrExceptionReturn
    default: operationClass = .unknown
    }

    var decodedSubclass: ArmStatisticalProfilingOperationSubclass = .unspecified
    var vectorLength: UInt32?
    var tileSize: UInt32?
    switch operationClass {
    case .other:
      let sveMask = UInt64(1 << 7 | 1 << 3 | 1)
      if payload & sveMask == 1 << 3 {
        decodedSubclass = .sveOther
        vectorLength = UInt32(32) << UInt32((payload >> 4) & 7)
      } else if payload & sveMask == (1 << 7 | 1 << 3) {
        decodedSubclass = .smeOther
        let tileShift = UInt32(((payload >> 4) & 7) << 1 | ((payload >> 2) & 1))
        tileSize = UInt32(128) << tileShift
      } else if payload & 0xf8 == 0 {
        decodedSubclass = .other
      } else {
        decodedSubclass = .unknown
      }
    case .loadStoreAtomic:
      if payload & ((UInt64(7) << 5) | (1 << 1)) == 1 << 1 {
        decodedSubclass = .extendedLoadStoreAtomic
      } else if payload & 0xfe == 0x04 {
        decodedSubclass = .simdFloatingPointRegister
      } else if payload & 0xfe == 0 {
        decodedSubclass = .generalPurposeRegister
      } else if payload & 0xfe == 0x10 {
        decodedSubclass = .unspecifiedRegister
      } else if payload & 0xfe == 0x30 {
        decodedSubclass = .nestedVirtualizationSystemRegister
      } else if payload & 0xfe == 0x14 {
        decodedSubclass = .memoryTaggingTagOperation
      } else if payload & 0xfe == 0x20 {
        decodedSubclass = .memoryCopy
      } else if payload & 0xff == 0x25 {
        decodedSubclass = .memorySet
      } else if payload & (UInt64(1 << 3) | (1 << 1)) == 1 << 3 {
        decodedSubclass = .sveOrSMERegister
        vectorLength = UInt32(32) << UInt32((payload >> 4) & 7)
      } else if payload & ((UInt64(0x1f) << 3) | (1 << 1)) == UInt64(1) << 6 {
        decodedSubclass = .guardedControlStack
      } else {
        decodedSubclass = .unknown
      }
    case .branchOrExceptionReturn, .unknown:
      decodedSubclass = operationClass == .unknown ? .unknown : .unspecified
    }
    subclass = decodedSubclass

    isStore = operationClass == .loadStoreAtomic ? payload & 1 != 0 : nil
    let extendedLoadStore = operationClass == .loadStoreAtomic
      && decodedSubclass == .extendedLoadStoreAtomic
    isAtomic = extendedLoadStore ? payload & (1 << 2) != 0 : nil
    isExclusive = extendedLoadStore ? payload & (1 << 3) != 0 : nil
    isAcquireRelease = extendedLoadStore ? payload & (1 << 4) != 0 : nil

    let floatingPointClass = operationClass == .other
      && decodedSubclass != .unknown && decodedSubclass != .unspecified
    isFloatingPoint = floatingPointClass ? payload & (1 << 1) != 0 : nil
    isAdvancedSIMD = operationClass == .other && decodedSubclass == .other
      ? payload & (1 << 2) != 0 : nil
    isPredicated = decodedSubclass == .sveOther || decodedSubclass == .sveOrSMERegister
      ? payload & (1 << 2) != 0 : nil
    isScatterGather = decodedSubclass == .sveOrSMERegister
      ? payload & (1 << 7) != 0 : nil

    let branchClass = operationClass == .branchOrExceptionReturn
    isConditional = branchClass ? payload & 1 != 0 : nil
    isConditionalSelect = operationClass == .other && decodedSubclass == .other
      ? payload & 1 != 0 : nil
    isIndirectBranch = branchClass ? payload & (1 << 1) != 0 : nil
    usesGuardedControlStack = branchClass ? payload & (1 << 2) != 0 : nil
    isGuardedControlStackCommon = decodedSubclass == .guardedControlStack
      ? payload & (1 << 2) != 0 : nil
    if branchClass {
      switch (payload >> 3) & 3 {
      case 1: callReturnKind = .branchWithLink
      case 2: callReturnKind = .returnBranch
      case 3: callReturnKind = .nonLinkReturn
      default: callReturnKind = ArmStatisticalProfilingCallReturnKind.none
      }
    } else {
      callReturnKind = nil
    }
    effectiveVectorLength = vectorLength
    effectiveTileSize = tileSize
  }
}

// MARK: - Architectural record evidence

/// Zero, one or repeated occurrences of one architectural fact in an SPE
/// record. No allocation or variable-length storage is needed: the first and
/// last values are retained for diagnosis, while `count` is the exact fact
/// that decides uniqueness. `uniqueValue` is nil both when the fact is absent
/// and when repetition makes any single answer ambiguous.
public struct ArmStatisticalProfilingEvidenceOccurrence<Value: Equatable & Sendable>: Equatable, Sendable {
  public private(set) var count: UInt64 = 0
  public private(set) var first: Value?
  public private(set) var last: Value?

  @_semantics("tarwin.context.any")
  public init() {}

  /// The one value when exactly one occurrence exists. Equal repeated values
  /// are still repeated architectural packets, not proof of uniqueness, so
  /// repetition never collapses into this convenience.
  @_semantics("tarwin.context.any")
  public var uniqueValue: Value? { count == 1 ? first : nil }

  /// Whether more than one packet carried this fact in the record.
  @_semantics("tarwin.context.any")
  public var isRepeated: Bool { count > 1 }

  @_semantics("tarwin.context.any")
  mutating func record(_ value: Value) {
    if count == 0 { first = value }
    last = value
    count += 1
  }
}

/// Fixed-size architectural evidence aggregated from one END-terminated SPE
/// record. This type does not decide sampling policy and does not copy packet
/// payloads into variable-length storage. It correlates only the packet facts
/// the architecture places in one record: the first/last occurrence and exact
/// repetition count of each typed packet. Absence, uniqueness and ambiguity
/// therefore survive without a pass over unbounded memory.
///
/// `packetCount` counts every packet consumed into the evidence, including
/// the END terminator and any padding physically inside the record. Leading
/// separation padding skipped by the cursor is outside the record and is not
/// counted. Unknown address, counter or operation indices are counted both as
/// packets and in their explicit unknown counters; their raw packets remain in
/// the original drained bytes indexed by the scan range.
public struct ArmStatisticalProfilingRecordEvidence: Equatable, Sendable {
  public private(set) var packetCount: UInt64 = 0
  /// Padding packets physically inside the record. Leading padding before the
  /// first evidence packet is stream separation and never reaches this count.
  public private(set) var paddingPackets: UInt64 = 0
  public private(set) var timestamp = ArmStatisticalProfilingEvidenceOccurrence<UInt64>()
  public private(set) var events = ArmStatisticalProfilingEvidenceOccurrence<ArmStatisticalProfilingEvents>()
  public private(set) var dataSource = ArmStatisticalProfilingEvidenceOccurrence<UInt64>()
  public private(set) var contextEL1 = ArmStatisticalProfilingEvidenceOccurrence<ArmStatisticalProfilingContext>()
  public private(set) var contextEL2 = ArmStatisticalProfilingEvidenceOccurrence<ArmStatisticalProfilingContext>()
  public private(set) var operation = ArmStatisticalProfilingEvidenceOccurrence<ArmStatisticalProfilingOperation>()
  public private(set) var instructionAddress = ArmStatisticalProfilingEvidenceOccurrence<ArmStatisticalProfilingAddress>()
  public private(set) var branchTargetAddress = ArmStatisticalProfilingEvidenceOccurrence<ArmStatisticalProfilingAddress>()
  public private(set) var dataVirtualAddress = ArmStatisticalProfilingEvidenceOccurrence<ArmStatisticalProfilingAddress>()
  public private(set) var dataPhysicalAddress = ArmStatisticalProfilingEvidenceOccurrence<ArmStatisticalProfilingAddress>()
  public private(set) var previousBranchTargetAddress = ArmStatisticalProfilingEvidenceOccurrence<ArmStatisticalProfilingAddress>()
  public private(set) var totalLatency = ArmStatisticalProfilingEvidenceOccurrence<ArmStatisticalProfilingLatency>()
  public private(set) var issueLatency = ArmStatisticalProfilingEvidenceOccurrence<ArmStatisticalProfilingLatency>()
  public private(set) var translationLatency = ArmStatisticalProfilingEvidenceOccurrence<ArmStatisticalProfilingLatency>()
  public private(set) var unknownAddressPackets: UInt64 = 0
  public private(set) var unknownCounterPackets: UInt64 = 0
  public private(set) var unknownOperationPackets: UInt64 = 0
  public private(set) var unknownContextPackets: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init() {}

  /// The unique sampled instruction address when exactly one instruction
  /// address packet exists. Nil means either no PC evidence or ambiguous
  /// repeated PC evidence; it never picks the first or last packet by policy.
  @_semantics("tarwin.context.any")
  public var uniqueSampledInstructionAddress: UInt64? {
    instructionAddress.uniqueValue?.address
  }

  /// Fold one decoded packet into the record evidence. The input must already
  /// belong to one END-terminated record; stream boundary policy remains in
  /// `ArmStatisticalProfilingRecordCursor`. The operation is fixed-cost and
  /// allocation-free for every packet kind.
  @_semantics("tarwin.context.any")
  public mutating func consume(packet: ArmStatisticalProfilingPacket) {
    packetCount += 1
    switch packet.kind {
    case .pad:
      paddingPackets += 1
    case .end:
      break
    case .timestamp:
      timestamp.record(packet.payload)
    case .events:
      events.record(ArmStatisticalProfilingEvents(rawValue: packet.payload))
    case .dataSource:
      dataSource.record(packet.payload)
    case .context:
      let context = ArmStatisticalProfilingContext(packet: packet)
      switch context.index {
      case 0: contextEL1.record(context)
      case 1: contextEL2.record(context)
      default: unknownContextPackets += 1
      }
    case .operationType:
      let operation = ArmStatisticalProfilingOperation(packet: packet)
      self.operation.record(operation)
      if operation.operationClass == .unknown { unknownOperationPackets += 1 }
    case .address:
      let address = ArmStatisticalProfilingAddress(packet: packet)
      switch address.kind {
      case .instruction: instructionAddress.record(address)
      case .branchTarget: branchTargetAddress.record(address)
      case .dataVirtual: dataVirtualAddress.record(address)
      case .dataPhysical: dataPhysicalAddress.record(address)
      case .previousBranchTarget: previousBranchTargetAddress.record(address)
      case .unknown: unknownAddressPackets += 1
      }
    case .counter:
      let latency = ArmStatisticalProfilingLatency(packet: packet)
      switch latency.kind {
      case .total: totalLatency.record(latency)
      case .issue: issueLatency.record(latency)
      case .translation: translationLatency.record(latency)
      case .unknown: unknownCounterPackets += 1
      }
    }
  }
}

/// Result of scanning and aggregating one END-terminated record. `evidence`
/// exists only for `.record`; truncated and malformed scans preserve no
/// partial aggregate as if it were a sample.
public struct ArmStatisticalProfilingRecordEvidenceScan: Equatable, Sendable {
  public let status: ArmStatisticalProfilingRecordScanStatus
  public let recordRange: Range<UInt64>?
  public let packetCount: UInt64
  public let failingOffset: UInt64?
  public let evidence: ArmStatisticalProfilingRecordEvidence?

  @_semantics("tarwin.context.any")
  public init(
    status: ArmStatisticalProfilingRecordScanStatus,
    recordRange: Range<UInt64>? = nil,
    packetCount: UInt64 = 0,
    failingOffset: UInt64? = nil,
    evidence: ArmStatisticalProfilingRecordEvidence? = nil
  ) {
    self.status = status
    self.recordRange = recordRange
    self.packetCount = packetCount
    self.failingOffset = failingOffset
    self.evidence = evidence
  }
}

/// Whether a packet terminates one statistical-profiling record. Packets
/// before the terminator belong to the same record only under the session
/// composition's timestamp and ownership rules; this helper exposes only the
/// stream-format boundary.
@_semantics("tarwin.context.any")
public func armStatisticalProfilingPacketEndsRecord(_ packet: ArmStatisticalProfilingPacket) -> Bool {
  packet.kind == .end
}
