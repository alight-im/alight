/// FEAT_HDBSS hardware dirty-state tracking structure control.
///
/// HDBSS is a stage-two mechanism: the walker can record dirty-state evidence
/// in a pinned machine memory structure instead of requiring the hypervisor to
/// rediscover every write by scanning descriptors. This file owns only the
/// architectural register encodings plus the bounded caller-owned memory scan
/// that consumes one producer generation. Pinning the structure, publishing it
/// on a CPU, ordering production against consumption, recovering after a
/// structure fault and the interaction with VM destruction remain hypervisor
/// composition proofs.
///
/// The structure register is exact machine state, not a hint: bits outside
/// BADDR/SZ are reserved, sizes outside the architectural encoding cannot be
/// represented, and a base whose complete structure crosses the machine's
/// output-address limit is refused before any register write.

/// HDBSSBR_EL2.SZ encoding. The structure sizes double from 4 KiB through
/// 2 MiB; encodings ten through fifteen are reserved and must never be
/// rounded to another size.
public enum ArmHDBSStructureSize: UInt8, CaseIterable, Equatable, Sendable {
  case bytes4KiB = 0
  case bytes8KiB = 1
  case bytes16KiB = 2
  case bytes32KiB = 3
  case bytes64KiB = 4
  case bytes128KiB = 5
  case bytes256KiB = 6
  case bytes512KiB = 7
  case bytes1MiB = 8
  case bytes2MiB = 9

  /// Byte count named by this encoding.
  @_semantics("tarwin.context.any")
  public var bytes: UInt64 { UInt64(4096) << UInt64(rawValue) }

  /// Number of eight-byte entries in a structure of this size.
  @_semantics("tarwin.context.any")
  public var entryCount: UInt32 { UInt32(1) << UInt32(rawValue + 9) }

  /// Decode exactly an architectural SZ field. nil is reserved evidence.
  @_semantics("tarwin.context.any")
  public init?(encoding: UInt64) {
    guard encoding <= 9, let value = Self(rawValue: UInt8(encoding)) else { return nil }
    self = value
  }
}

/// A validated HDBSSBR_EL2 value and its architectural meaning.
public struct ArmHDBSSBaseRegister: Equatable, Sendable {
  /// Complete HDBSSBR_EL2 machine value.
  public let rawValue: UInt64
  /// Physical base of the pinned tracking structure.
  public let physicalBase: UInt64
  /// Architecturally encoded byte size of the structure.
  public let size: ArmHDBSStructureSize

  /// Construct exact HDBSSBR_EL2 state. BADDR is 4 KiB granular, and the
  /// architecture requires stronger natural alignment for every structure
  /// larger than 4 KiB. The complete byte extent
  /// must be representable below `physicalAddressBits`; passing the width of
  /// the stage-two output regime rather than the machine is a composition
  /// error the caller can avoid by using the smaller of the two.
  @_semantics("tarwin.context.any")
  public init?(
    physicalBase: UInt64,
    size: ArmHDBSStructureSize,
    physicalAddressBits: UInt8
  ) {
    guard physicalBase & 0xfff == 0,
      physicalBase % size.bytes == 0,
      physicalAddressBits >= 12 && physicalAddressBits <= 56
    else { return nil }
    let limit = UInt64(1) << UInt64(physicalAddressBits)
    guard physicalBase < limit, size.bytes <= limit - physicalBase else { return nil }
    self.physicalBase = physicalBase
    self.size = size
    rawValue = (physicalBase & (((UInt64(1) << 44) - 1) << 12))
      | UInt64(size.rawValue)
  }

  /// Decode HDBSSBR_EL2 exactly. Reserved upper bits, reserved low bits and
  /// reserved size encodings are malformed machine state, never ignored.
  /// `physicalAddressBits` bounds the complete structure extent rather than
  /// merely its first byte.
  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64, physicalAddressBits: UInt8) {
    guard rawValue >> 56 == 0,
      rawValue & 0xff0 == 0,
      let size = ArmHDBSStructureSize(encoding: rawValue & 0xf)
    else { return nil }
    let base = rawValue & (((UInt64(1) << 44) - 1) << 12)
    guard let exact = Self(
      physicalBase: base, size: size, physicalAddressBits: physicalAddressBits),
      exact.rawValue == rawValue
    else { return nil }
    self = exact
  }
}


/// The fixed-size stage-two dirty extent recorded in one HDBSS entry for
/// Tarwin's 16 KiB stage-two granule. The architectural TTWL field is a
/// signed three-bit walk-level encoding; Tarwin's stage-two regime can emit
/// only these final leaf levels.
public enum ArmHDBSSDirtyExtent: Equatable, Sendable {
  /// A 16 KiB level-three page descriptor.
  case page16KiB
  /// A 32 MiB level-two block descriptor.
  case block32MiB
  /// A 64 GiB level-one block descriptor, available only in the LPA2 format.
  case block64GiB

  /// Translation-table walk level encoded in TTWL.
  @_semantics("tarwin.context.any")
  public var walkLevel: Int8 {
    switch self {
    case .page16KiB: 3
    case .block32MiB: 2
    case .block64GiB: 1
    }
  }

  /// Required IPA alignment of the dirty leaf.
  @_semantics("tarwin.context.any")
  public var alignment: UInt64 {
    switch self {
    case .page16KiB: 1 << 14
    case .block32MiB: 1 << 25
    case .block64GiB: 1 << 36
    }
  }
}

/// One eight-byte HDBSS entry. Hardware writes the entry as a 64-bit
/// single-copy atomic operation when a stage-two leaf changes from writable
/// clean to writable dirty. In Tarwin's Non-secure EL2 regime NSIPA is RES0;
/// the type therefore has no boolean policy argument that could accidentally
/// publish architecturally reserved state.
public struct ArmHDBSSEntry: Equatable, Sendable {
  /// Complete little-endian architectural entry value.
  public let rawValue: UInt64
  /// IPA translated by the dirtied leaf, aligned to that leaf's extent.
  public let ipa: UInt64
  /// Dirty extent and therefore exact final walk level.
  public let extent: ArmHDBSSDirtyExtent

  /// Construct one valid entry. `physicalAddressBits` is the implemented PA
  /// width whose upper bound the architecture also applies to the IPA field;
  /// reserved upper evidence is refused rather than masked.
  @_semantics("tarwin.context.any")
  public init?(
    ipa: UInt64,
    extent: ArmHDBSSDirtyExtent,
    physicalAddressBits: UInt8
  ) {
    guard physicalAddressBits >= 12 && physicalAddressBits <= 56,
      ipa % extent.alignment == 0,
      ipa < (UInt64(1) << UInt64(physicalAddressBits))
    else { return nil }
    self.ipa = ipa
    self.extent = extent
    let levelBits = UInt64(UInt8(bitPattern: extent.walkLevel) & 0x7)
    rawValue = (ipa & (((UInt64(1) << 44) - 1) << 12))
      | levelBits << 1
      | 1
  }

  /// Decode one HDBSS entry exactly for Tarwin's Non-secure stage-two regime.
  /// Valid entries with NSIPA set, reserved bits, malformed IPA alignment or
  /// IPA evidence above the implemented address width are corruption, not a
  /// partially valid record. A zero entry is invalid and decodes as nil.
  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64, physicalAddressBits: UInt8) {
    guard rawValue & 1 != 0,
      rawValue >> 56 == 0,
      rawValue & (1 << 11) == 0,
      rawValue & 0x7f0 == 0
    else { return nil }
    let ipa = rawValue & (((UInt64(1) << 44) - 1) << 12)
    let level = Int8(bitPattern: UInt8((rawValue >> 1) & 0x7))
    let extent: ArmHDBSSDirtyExtent
    switch level {
    case 3: extent = .page16KiB
    case 2: extent = .block32MiB
    case 1: extent = .block64GiB
    default: return nil
    }
    guard let exact = Self(ipa: ipa, extent: extent, physicalAddressBits: physicalAddressBits),
      exact.rawValue == rawValue
    else { return nil }
    self = exact
  }
}

/// The fault-status class hardware reports in HDBSSPROD_EL2.FSC. These are
/// evidence of the tracking structure access, not of the guest access whose
/// dirty state was being recorded. Reserved values are not representable.
public enum ArmHDBSSProducerFaultStatus: UInt8, Equatable, Sendable {
  /// No structure fault is being reported.
  case ok = 0
  /// The structure access received an external abort.
  case externalAbort = 0x10
  /// The structure access was stopped by granule protection.
  case granuleProtectionFault = 0x28

  @_semantics("tarwin.context.any")
  public init?(encoding: UInt64) {
    guard encoding <= 0x3f, let value = Self(rawValue: UInt8(encoding)) else { return nil }
    self = value
  }
}

/// A validated HDBSSPROD_EL2 value. INDEX is architectural producer state;
/// this type preserves it exactly and deliberately does not infer the record
/// format or wrap position, which are part of the structure contract consumed
/// by the hypervisor.
public struct ArmHDBSSProducerRegister: Equatable, Sendable {
  /// Complete HDBSSPROD_EL2 machine value.
  public let rawValue: UInt64
  /// Producer fault status.
  public let faultStatus: ArmHDBSSProducerFaultStatus
  /// Architectural producer index in bits 18...0.
  public let index: UInt32

  /// Construct exact producer state. INDEX is nineteen bits wide; a larger
  /// value is refused rather than truncated into a different position.
  @_semantics("tarwin.context.any")
  public init?(index: UInt32, faultStatus: ArmHDBSSProducerFaultStatus = .ok) {
    guard index <= 0x7ffff else { return nil }
    self.index = index
    self.faultStatus = faultStatus
    rawValue = UInt64(faultStatus.rawValue) << 26 | UInt64(index)
  }

  /// Decode HDBSSPROD_EL2 exactly. Reserved bits and reserved fault-status
  /// encodings are malformed machine state.
  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    guard rawValue >> 32 == 0,
      rawValue & 0x03f8_0000 == 0,
      let status = ArmHDBSSProducerFaultStatus(encoding: (rawValue >> 26) & 0x3f)
    else { return nil }
    index = UInt32(rawValue & 0x7ffff)
    faultStatus = status
    self.rawValue = rawValue
  }
}

/// Bit 45 of VTCR_EL2, enabling hardware dirty-state tracking structure use
/// for the stage-two translation regime.
public let armStage2HDBSSControlBit = UInt64(1) << 45

/// Whether the architectural full condition has been reached for a structure
/// of `size`. When full or faulted, stage-two dirty-state hardware updates are
/// prevented and writes that require one fault as though VTCR_EL2.HD were zero,
/// with HDBSSF reported in the appropriate syndrome register.
@_semantics("tarwin.context.any")
public func armHDBSSProducerIsFull(
  _ producer: ArmHDBSSProducerRegister,
  size: ArmHDBSStructureSize
) -> Bool {
  producer.index >= size.entryCount
}

/// Whether producer state has reported a fault that makes the structure no
/// longer trustworthy as complete dirty evidence. `.ok` is the only state in
/// which the hypervisor may consume the structure as though no evidence was
/// lost.
@_semantics("tarwin.context.any")
public func armHDBSSProducerIsFaulted(_ producer: ArmHDBSSProducerRegister) -> Bool {
  producer.faultStatus != .ok
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_aarch64_read_hdbssbr")
  @_semantics("tarwin.context.any")
  private func readHDBSSBR() -> UInt64

  @_extern(c, "tarwin_aarch64_write_hdbssbr")
  @_semantics("tarwin.context.any")
  private func writeHDBSSBR(_ value: UInt64)

  @_extern(c, "tarwin_aarch64_read_hdbssprod")
  @_semantics("tarwin.context.any")
  private func readHDBSSPROD() -> UInt64

  @_extern(c, "tarwin_aarch64_write_hdbssprod")
  @_semantics("tarwin.context.any")
  private func writeHDBSSPROD(_ value: UInt64)

  /// Current raw HDBSS machine state. These reads are architectural evidence;
  /// decoding through the validated types above is what separates a
  /// Tarwin-produced structure description from foreign or reserved state.
  @_semantics("tarwin.context.any")
  public func armReadHDBSSBaseRaw() -> UInt64 { readHDBSSBR() }

  /// Current raw HDBSS producer state.
  @_semantics("tarwin.context.any")
  public func armReadHDBSSProducerRaw() -> UInt64 { readHDBSSPROD() }

  /// Publish one validated tracking structure and initial producer state on
  /// this CPU. Validation completes before the first register write. The
  /// caller must own pinned, contiguous, zeroed structure memory and must
  /// have ordered this publication with the stage-two control change that
  /// uses it. Readback equality is required for success: false means the
  /// CPU did not accept the exact state and the machine must be treated as
  /// lacking the feature rather than assumed to have part of it.
  @_semantics("tarwin.context.any")
  public func armPublishHDBSS(
    base: ArmHDBSSBaseRegister,
    producer: ArmHDBSSProducerRegister
  ) -> Bool {
    writeHDBSSBR(base.rawValue)
    writeHDBSSPROD(producer.rawValue)
    return readHDBSSBR() == base.rawValue && readHDBSSPROD() == producer.rawValue
  }
#endif

// MARK: - Caller-owned structure consumption

/// Why HDBSS evidence cannot be consumed as a complete producer generation.
/// A faulted or overflowing producer means dirty evidence may already have
/// been lost, so no prefix of the structure may be promoted to a complete
/// scan. A corrupt entry is exact memory evidence: entries already delivered
/// remain conservative dirty evidence (re-marking a page dirty is idempotent),
/// but the generation is incomplete and must be recovered rather than cleared.
public enum ArmHDBSSConsumptionOutcome: Equatable, Sendable {
  /// Every entry below producer INDEX was valid and was delivered in index
  /// order. `full` is the architectural full boundary for this structure size.
  case complete(entries: UInt32, full: Bool)
  /// HDBSSPROD_EL2.FSC is not OK. The structure access itself failed, so the
  /// generation is not trustworthy even when some memory words look valid.
  case faulted(ArmHDBSSProducerFaultStatus)
  /// INDEX exceeds the capacity encoded by HDBSSBR_EL2.SZ. This is malformed
  /// machine state: exactly `capacity` entries may exist and no larger index
  /// can be interpreted as a wrap count.
  case producerBeyondCapacity(index: UInt32, capacity: UInt32)
  /// An entry the producer said exists is zero, reserved, misaligned or above
  /// the implemented output width. Every valid entry before `index` was already
  /// delivered and is usable only as incomplete evidence.
  case corruptEntry(index: UInt32)
}

/// Caller-owned HDBSS memory whose architectural entry capacity is fixed by
/// the validated SZ encoding. This type performs no allocation and copies no
/// records. It interprets the pinned structure hardware writes through
/// HDBSSBR_EL2; ownership, cache maintenance, publication ordering and the
/// decision to stop production before consuming or clearing it remain the
/// hypervisor composition's synchronization proof.
@safe
public struct ArmHDBSSTrackingStructure: ~Copyable {
  private let entries: UnsafeMutableBufferPointer<UInt64>
  public let size: ArmHDBSStructureSize

  /// Pin initialized structure memory for this value's lifetime. The buffer
  /// may be larger than the architectural size because composition memory is
  /// page rounded, but it may never be smaller. The first `size.entryCount`
  /// eight-byte words are the architectural records; any tail is outside the
  /// structure and is neither scanned nor cleared here.
  // Invariant: Stores the buffer after checking its count against the
  // architectural capacity; nothing is read or written. The caller of this
  // `@unsafe` initializer vouches that the memory is initialized, pinned,
  // contiguous in the physical address range published in HDBSSBR_EL2 and not
  // accessed through a conflicting mutable Swift binding for the lifetime of
  // this value.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    entries: UnsafeMutableBufferPointer<UInt64>,
    size: ArmHDBSStructureSize
  ) {
    guard entries.count >= Int(size.entryCount) else { return nil }
    unsafe self.entries = unsafe entries
    self.size = size
  }

  /// Architectural entry capacity, fixed entirely by SZ.
  @_semantics("tarwin.context.any")
  public var capacity: UInt32 { size.entryCount }

  /// Zero every architectural entry before publication or reuse. Never call
  /// this while the structure is published for hardware production: the write
  /// is deliberately not hidden inside consumption because erasing records is
  /// the recovery decision that makes their dirty evidence consumed.
  // Invariant: `entries.count` was checked against `capacity` by the
  // initializer. The caller of this `@unsafe` function vouches that hardware
  // and every other CPU cannot produce into the structure while it is cleared,
  // and performs the memory ordering needed before any later publication.
  @_semantics("tarwin.context.any")
  @unsafe public func clearForPublication() {
    var index = 0
    while index < Int(capacity) {
      unsafe entries[index] = 0
      index += 1
    }
  }

  /// Whether every architectural entry is zero before publication or reuse.
  /// HDBSS hardware treats zero as an invalid entry; publishing leftover or
  /// uninitialized nonzero memory would make foreign records indistinguishable
  /// from fresh dirty evidence. This is a bounded exact validation scan, not a
  /// substitute for the ownership and ordering proof of `clearForPublication`.
  // Invariant: `entries.count` was checked against `capacity` by the
  // initializer. The caller of this `@unsafe` function vouches that no hardware
  // or software producer can write while publication evidence is being
  // established; a positive answer is evidence only for that serialized point.
  @_semantics("tarwin.context.any")
  @unsafe public func isZeroedForPublication() -> Bool {
    var index = 0
    while index < Int(capacity) {
      guard unsafe entries[index] == 0 else { return false }
      index += 1
    }
    return true
  }

  /// Consume one producer generation in bounded architectural index order.
  ///
  /// `producer` must be a complete HDBSSPROD_EL2 value decoded after the
  /// composition has ordered the structure memory reads with that register
  /// sample. Entries `0..<INDEX` are the generation. INDEX equal to capacity
  /// is a complete full generation, not overflow; INDEX above capacity is
  /// malformed machine state. Every occupied entry must decode exactly under
  /// `physicalAddressBits`. `body` is invoked in ascending index order for
  /// each valid entry before any completion is reported.
  ///
  /// The scan is deliberately linear in this generation's bounded capacity
  /// and never scans unused tail memory. It does not clear entries, reset the
  /// producer, disable VTCR_EL2.HDBSS or rearm descriptor dirty bits: those
  /// are distinct composition operations and are correct only after this
  /// outcome says what was lost.
  // Invariant: `entries.count` was checked against `capacity` by the
  // initializer and every index read is below `capacity`. The caller of this
  // `@unsafe` function vouches that the buffer remains pinned and that its
  // memory ordering with the producer sample is the architectural ordering of
  // the machine; it also serializes this scan with any software writer. The
  // entries are hardware-written single-copy atomic words, so reading the
  // pinned shared structure through this unchecked buffer is the mechanism
  // boundary rather than ordinary mutable Swift state.
  @_semantics("tarwin.context.any")
  @unsafe public func consume(
    producer: ArmHDBSSProducerRegister,
    physicalAddressBits: UInt8,
    body: (ArmHDBSSEntry) -> Void
  ) -> ArmHDBSSConsumptionOutcome {
    guard producer.faultStatus == .ok else { return .faulted(producer.faultStatus) }
    guard producer.index <= capacity else {
      return .producerBeyondCapacity(index: producer.index, capacity: capacity)
    }

    var delivered: UInt32 = 0
    while delivered < producer.index {
      let raw = unsafe entries[Int(delivered)]
      guard let entry = ArmHDBSSEntry(
        rawValue: raw, physicalAddressBits: physicalAddressBits)
      else {
        return .corruptEntry(index: delivered)
      }
      body(entry)
      delivered += 1
    }
    return .complete(
      entries: delivered, full: armHDBSSProducerIsFull(producer, size: size))
  }
}
