/// Intel Total Memory Encryption and TDX KeyID evidence (Tarwin §5.1 and
/// §23.6). These types decode the architectural MSR state firmware must
/// publish before the TDX module can be used. They do not infer that the TDX
/// module is loaded or initialized: module discovery, SEAM initialization,
/// TDMR/PAMT population and guest construction are separate machine evidence.
///
/// Intel's KeyID mechanism differs from AMD's single encryption-bit encoding.
/// BIOS selects how many of the high physical-address bits are KeyID bits in
/// IA32_TME_ACTIVATE. Those bits reduce the width available to ordinary data
/// physical addresses, while a nonzero KeyID value in them selects the memory
/// encryption key of an encrypted physical alias. IA32_MKTME_KEYID_PARTITIONING
/// then divides the nonzero KeyID space between ordinary MKTME keys and TDX
/// private keys. KeyID zero is the unencrypted alias and is never part of
/// either partition count.

/// Intel MSRs whose values are machine evidence for TME/TDX memory encryption.
public enum X64IntelMemoryEncryptionMSR {
  /// IA32_MKTME_KEYID_PARTITIONING. Bits 31...0 are the number of KeyIDs
  /// assigned to MKTME and bits 63...32 the number assigned to TDX.
  public static let keyIDPartitioning: UInt32 = 0x87
  /// IA32_TME_ACTIVATE. Bit 0 is BIOS's lock, bit 1 the TME enable, and bits
  /// 35...32 the number of high physical-address bits used as KeyID bits.
  public static let tmeActivate: UInt32 = 0x982
}

/// CPUID.7.0:ECX[13], Total Memory Encryption instruction/architecture
/// presence. TDX host usability still requires the locked-and-enabled MSR
/// state decoded here; the CPUID bit alone is not activation evidence.
public enum X64IntelTMEProcessorFeature {
  public static let cpuid7ECXBit: UInt64 = UInt64(1) << 13
}

/// Exact fields Tarwin consumes from IA32_TME_ACTIVATE. Other fields of the
/// MSR select cryptographic algorithms and platform policy; they are preserved
/// in `rawValue` for the caller but are not interpreted by this architecture
/// surface until composition has a requirement that depends on them.
public struct X64IntelTMEActivation: Equatable, Sendable {
  public let rawValue: UInt64
  /// Whether firmware locked the activation configuration.
  public let locked: Bool
  /// Whether firmware enabled total memory encryption.
  public let enabled: Bool
  /// IA32_TME_ACTIVATE bits 35...32: the number of upper physical-address
  /// bits consumed by KeyID values.
  public let keyIDBits: UInt8

  @_semantics("tarwin.context.any")
  public init(msr rawValue: UInt64) {
    self.rawValue = rawValue
    locked = rawValue & 1 != 0
    enabled = rawValue & 2 != 0
    keyIDBits = UInt8((rawValue >> 32) & 0xf)
  }

  /// Whether this activation may be used as memory-encryption machine
  /// evidence. An unlocked or disabled machine is exact absence of evidence,
  /// never a zero-KeyID configuration.
  @_semantics("tarwin.context.any")
  public var usable: Bool { locked && enabled }
}

/// The physical-address geometry produced by a TME KeyID width. `hostAddressBits`
/// is the width enumerated before KeyID reduction, matching CPUID.80000008 and
/// the `paBits` arguments of the translation constructors. `dataAddressBits`
/// is the smaller width available to an ordinary data physical address. KeyID
/// bits begin exactly at `dataAddressBits` and occupy contiguous bits through
/// the top of the host width.
public struct X64IntelMemoryEncryptionGeometry: Equatable, Sendable {
  public let hostAddressBits: UInt8
  public let dataAddressBits: UInt8
  public let keyIDBits: UInt8
  /// The largest numeric KeyID representable by the width. Because KeyID zero
  /// is the unencrypted alias, this is also the number of nonzero KeyIDs.
  public let maximumKeyID: UInt32
  /// The aligned mask of all KeyID bits inside a physical-address field.
  public let keyIDMask: UInt64

  /// Pair the machine's host physical width with its activated KeyID width.
  /// Nil means the geometry cannot be used by Tarwin's supported x64
  /// translation formats: widths remain inside 32...52 bits, a nonzero KeyID
  /// width must leave at least a 32-bit data-address space, and a zero width
  /// is exact no-encryption geometry rather than malformed evidence.
  @_semantics("tarwin.context.any")
  public init?(hostAddressBits: UInt8, keyIDBits: UInt8) {
    guard (32...52).contains(hostAddressBits), keyIDBits <= 15,
      keyIDBits < hostAddressBits
    else { return nil }
    let dataBits = hostAddressBits - keyIDBits
    guard dataBits >= 32 else { return nil }
    self.hostAddressBits = hostAddressBits
    dataAddressBits = dataBits
    self.keyIDBits = keyIDBits
    maximumKeyID = keyIDBits == 0 ? 0 : (UInt32(1) << keyIDBits) - 1
    keyIDMask = keyIDBits == 0 ? 0 : UInt64(maximumKeyID) << UInt64(dataBits)
  }

  /// Encode one data physical address under `keyID` in the physical-address
  /// field of a leaf or hardware structure. The input address must already be
  /// representable in the reduced data width; this function deliberately does
  /// not impose page alignment because leaf size is the caller's encoding
  /// fact. Nil means the data address overlaps KeyID space or the numeric
  /// KeyID is outside the activated width. Bits above the host width can never
  /// be produced here.
  @_semantics("tarwin.context.any")
  public func encode(dataPhysical: UInt64, keyID: UInt32) -> UInt64? {
    guard keyID <= maximumKeyID, dataPhysical < (UInt64(1) << UInt64(dataAddressBits))
    else { return nil }
    return dataPhysical | UInt64(keyID) << UInt64(dataAddressBits)
  }

  /// Extract the KeyID from an already isolated physical-address field. The
  /// caller must mask away architectural permission and metadata bits first;
  /// a page-table leaf as a whole is not a physical-address field. Nil means
  /// nonzero bits above the host width make the input impossible on this
  /// machine. Extraction does not prove ownership: a TDX-private KeyID is
  /// interpreted through `X64IntelKeyIDPartition`, never guessed from its
  /// numeric position alone.
  @_semantics("tarwin.context.any")
  public func keyID(encodedPhysicalField: UInt64) -> UInt32? {
    guard hostAddressBits < 64 else { return nil }
    let hostMask = (UInt64(1) << UInt64(hostAddressBits)) - 1
    guard encodedPhysicalField & ~hostMask == 0 else { return nil }
    return UInt32((encodedPhysicalField & keyIDMask) >> UInt64(dataAddressBits))
  }

  /// Whether a naturally aligned data extent of `size` bytes is wholly inside
  /// the reduced data-address width before KeyID encoding. This is the same
  /// anti-overlap rule the translation constructors apply to encrypted AMD
  /// extents, expressed for Intel's contiguous KeyID form.
  @_semantics("tarwin.context.any")
  public func dataExtentValid(_ dataPhysical: UInt64, size: UInt64) -> Bool {
    guard size != 0, size & (size - 1) == 0,
      dataPhysical & (size - 1) == 0
    else { return false }
    let limit = UInt64(1) << UInt64(dataAddressBits)
    return dataPhysical < limit && size <= limit - dataPhysical
  }

  /// Apply `keyID` to a leaf or root physical-address encoding whose data
  /// physical field was constructed for `dataPhysical` in the reduced data
  /// width. The helper refuses an unaligned address, a nonzero KeyID already
  /// present in the encoding, or a data field different from the independent
  /// ownership evidence passed as `dataPhysical`; it never clears or rewrites
  /// permission, cache, table or execution metadata. KeyID zero is the
  /// architectural unencrypted alias and therefore leaves those bits zero.
  ///
  /// This is the composition point for Intel encryption: construct the leaf
  /// with the reduced data width and unencoded data physical address, then
  /// apply the exact KeyID once. Constructing with the unreduced host width
  /// first could silently admit data bits that overlap KeyID space, so the
  /// comparison here is mandatory rather than a convenience check.
  @_semantics("tarwin.context.any")
  public func applyingKeyID(
    _ keyID: UInt32,
    toLeaf leaf: UInt64,
    dataPhysical: UInt64
  ) -> UInt64? {
    guard dataPhysical & 4095 == 0,
      encode(dataPhysical: dataPhysical, keyID: keyID) != nil
    else { return nil }
    let dataMask = (UInt64(1) << UInt64(dataAddressBits)) - 1
    let dataFieldMask = dataMask & ~UInt64(4095)
    guard leaf & keyIDMask == 0,
      leaf & dataFieldMask == dataPhysical & dataFieldMask
    else { return nil }
    return leaf | UInt64(keyID) << UInt64(dataAddressBits)
  }
}

/// Exact nonzero-KeyID partitioning read from IA32_MKTME_KEYID_PARTITIONING.
/// The counts are firmware evidence. KeyID zero is excluded architecturally;
/// ordinary MKTME KeyIDs therefore begin at one and TDX KeyIDs begin after
/// the last MKTME KeyID. Validation rejects only a partition that cannot fit
/// in the activated KeyID width. A partition assigning no TDX KeyIDs is valid
/// evidence of a TME-only machine, not malformed input.
public struct X64IntelKeyIDPartition: Equatable, Sendable {
  public let mktmeKeyIDCount: UInt32
  public let tdxKeyIDCount: UInt32
  /// The largest numeric KeyID admitted by the activation width.
  public let maximumKeyID: UInt32

  /// Decode the MSR against the KeyID width from IA32_TME_ACTIVATE. Nil means
  /// firmware evidence is internally impossible because the two nonzero
  /// partitions together exceed the representable nonzero KeyID space.
  @_semantics("tarwin.context.any")
  public init?(partitioningMSR: UInt64, keyIDBits: UInt8) {
    guard keyIDBits <= 15 else { return nil }
    let mktme = UInt32(partitioningMSR & 0xffff_ffff)
    let tdx = UInt32(partitioningMSR >> 32)
    let maximum = keyIDBits == 0 ? 0 : (UInt32(1) << keyIDBits) - 1
    guard UInt64(mktme) + UInt64(tdx) <= UInt64(maximum) else { return nil }
    mktmeKeyIDCount = mktme
    tdxKeyIDCount = tdx
    maximumKeyID = maximum
  }

  /// Nonzero KeyIDs firmware left outside both partitions. Tarwin does not
  /// treat these as a hidden pool; exposing them is composition policy and
  /// requires explicit evidence, so this count is diagnostic evidence only.
  @_semantics("tarwin.context.any")
  public var unassignedKeyIDCount: UInt32 {
    maximumKeyID - mktmeKeyIDCount - tdxKeyIDCount
  }

  /// The TDX module's one global private KeyID, or nil when firmware assigned
  /// no KeyIDs to TDX. The first TDX KeyID follows the MKTME partition because
  /// KeyID zero is the architectural unencrypted alias.
  @_semantics("tarwin.context.any")
  public var tdxGlobalKeyID: UInt32? {
    guard tdxKeyIDCount != 0 else { return nil }
    return mktmeKeyIDCount + 1
  }

  /// The exact half-open range usable for confidential guests after reserving
  /// the module's global KeyID. Nil means the TDX partition is empty or has no
  /// KeyID left after that reservation. The range is numeric evidence only;
  /// allocation serialization and key destruction remain composition work.
  @_semantics("tarwin.context.any")
  public var tdxGuestKeyIDs: Range<UInt32>? {
    guard tdxKeyIDCount >= 2, let global = tdxGlobalKeyID else { return nil }
    return (global + 1)..<(global + tdxKeyIDCount)
  }
}

/// Owner-backed allocation state for the guest half of one validated TDX
/// KeyID partition. The bitmap lives entirely in caller memory so the kernel
/// profile performs no heap allocation. Allocation and release are serialized
/// by the owning composition; this type's obligation is exact occupancy state,
/// never key lifecycle policy. In particular `release` is correct only after
/// the TDX module and memory-controller evidence prove the old key can never
/// decrypt newly written memory again.
///
/// The architectural KeyID width is at most fifteen bits, so the complete
/// bitmap is bounded to 512 words independent of machine memory, guest count
/// or history. Allocation scans only that fixed architectural bound and uses
/// the next-free hint to keep the ordinary operation proportional to one word;
/// it never scans guests, pages or prior lifecycle events.
@safe
public struct X64TDXGuestKeyIDAllocator: ~Copyable {
  private let words: UnsafeMutableBufferPointer<UInt64>
  /// The exact half-open machine KeyID range this allocator may vend.
  public let keyIDs: Range<UInt32>
  /// Exact current occupancy of the firmware guest range. This is allocator
  /// state only, never evidence about how many guests exist or ran.
  public private(set) var allocatedCount: UInt32 = 0
  private var nextRelativeHint: UInt32 = 0

  /// The exact bitmap bytes required for `guestKeyIDCount` keys. The count is
  /// bounded by the architectural fifteen-bit KeyID width.
  @_semantics("tarwin.context.any")
  public static func bitmapBytes(guestKeyIDCount: UInt32) -> Int? {
    guard guestKeyIDCount != 0, guestKeyIDCount < 32768 else { return nil }
    return ((Int(guestKeyIDCount) + 63) / 64) * 8
  }

  // Invariant: The guard proved one exact whole-word bitmap at a non-nil
  // eight-byte-aligned base. Binding and initializing it stay inside caller
  // storage. The caller of this `@unsafe` initializer vouches the storage is
  // pinned and exclusively owned for the allocator's lifetime.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    backing: UnsafeMutableRawBufferPointer,
    partition: X64IntelKeyIDPartition
  ) {
    guard let keyIDs = partition.tdxGuestKeyIDs,
      let bytes = Self.bitmapBytes(guestKeyIDCount: UInt32(keyIDs.count)),
      backing.count == bytes,
      let base = backing.baseAddress,
      UInt(bitPattern: base) & 7 == 0
    else { return nil }
    unsafe words = unsafe backing.bindMemory(to: UInt64.self)
    unsafe words.initialize(repeating: 0)
    self.keyIDs = keyIDs

    // Padding above the final representable key is permanently occupied so
    // allocation cannot vend a bit outside the firmware partition.
    let count = UInt32(keyIDs.count)
    let validInLast = count & 63
    if validInLast != 0 {
      let last = Int(count / 64)
      unsafe words[last] = UInt64.max << validInLast
    }
  }

  /// Allocate one currently free guest KeyID. Nil means exact exhaustion of
  /// the firmware partition. The result is never the module global KeyID and
  /// never outside `keyIDs`.
  // Invariant: `keyIDs.count` is below 32768, so relative bit positions fit
  // in UInt32. `wordIndex` is bounded by the initialized word count; padding
  // bits are permanently set, making every clear bit a representable key.
  @_semantics("tarwin.context.any")
  public mutating func allocate() -> UInt32? {
    let count = UInt32(keyIDs.count)
    guard allocatedCount < count else { return nil }
    let wordCount = UInt32(unsafe words.count)
    var scanned: UInt32 = 0
    var wordIndex = nextRelativeHint / 64
    while scanned < wordCount {
      let word = unsafe words[Int(wordIndex)]
      if word != UInt64.max {
        let bit = UInt32((~word).trailingZeroBitCount)
        let relative = wordIndex * 64 + bit
        unsafe words[Int(wordIndex)] = word | UInt64(1) << bit
        allocatedCount += 1
        nextRelativeHint = relative + 1 == count ? 0 : relative + 1
        return keyIDs.lowerBound + relative
      }
      wordIndex = wordIndex + 1 == wordCount ? 0 : wordIndex + 1
      scanned += 1
    }
    return nil
  }

  /// Release exactly one allocated guest KeyID. False means the key is outside
  /// the allocator's firmware range or was not allocated, and in either case
  /// the bitmap is unchanged. Successful release does not itself prove memory
  /// reclaim or key destruction; that evidence remains a composition input to
  /// calling this operation.
  // Invariant: The range check proves `relative < keyIDs.count`, and padding
  // in the final word is never a valid key, so the indexed word exists.
  @_semantics("tarwin.context.any")
  public mutating func release(_ keyID: UInt32) -> Bool {
    guard keyID >= keyIDs.lowerBound, keyID < keyIDs.upperBound else { return false }
    let relative = keyID - keyIDs.lowerBound
    let wordIndex = Int(relative / 64)
    let bit = relative & 63
    let mask = UInt64(1) << bit
    let word = unsafe words[wordIndex]
    guard word & mask != 0 else { return false }
    unsafe words[wordIndex] = word & ~mask
    allocatedCount -= 1
    if relative < nextRelativeHint { nextRelativeHint = relative }
    return true
  }

  /// Whether `keyID` is currently allocated by this allocator. Keys outside
  /// the firmware range are false rather than evidence of availability.
  // Invariant: The range check proves the indexed bitmap bit exists.
  @_semantics("tarwin.context.any")
  public func allocated(_ keyID: UInt32) -> Bool {
    guard keyID >= keyIDs.lowerBound, keyID < keyIDs.upperBound else { return false }
    let relative = keyID - keyIDs.lowerBound
    return unsafe words[Int(relative / 64)] & (UInt64(1) << (relative & 63)) != 0
  }
}

/// Composed activation, geometry and partition evidence needed before Tarwin
/// may even attempt TDX-module initialization. A value of this type still is
/// not module evidence: it proves only that firmware locked TME on, supplies a
/// representable KeyID geometry and publishes a partition that fits it.
public struct X64IntelTDXHostKeyIDEvidence: Equatable, Sendable {
  public let activation: X64IntelTMEActivation
  public let geometry: X64IntelMemoryEncryptionGeometry
  public let partition: X64IntelKeyIDPartition

  /// Decode the two architectural MSRs against the machine's host physical
  /// width. Nil means the activation is not locked and enabled, the resulting
  /// geometry cannot be used by Tarwin x64 translation, or the partition does
  /// not fit the geometry. These failures are kept as one closed admission
  /// boundary because using any subset independently can invent TDX capacity.
  @_semantics("tarwin.context.any")
  public init?(
    activationMSR: UInt64,
    partitioningMSR: UInt64,
    hostAddressBits: UInt8
  ) {
    let activation = X64IntelTMEActivation(msr: activationMSR)
    guard activation.usable,
      let geometry = X64IntelMemoryEncryptionGeometry(
        hostAddressBits: hostAddressBits, keyIDBits: activation.keyIDBits),
      let partition = X64IntelKeyIDPartition(
        partitioningMSR: partitioningMSR, keyIDBits: activation.keyIDBits)
    else { return nil }
    self.activation = activation
    self.geometry = geometry
    self.partition = partition
  }

  /// Whether at least one TDX private KeyID remains for guest memory after
  /// the module's global KeyID. This is capacity evidence only, not proof
  /// that the TDX module is loaded or initialized.
  @_semantics("tarwin.context.any")
  public var hasGuestKeyIDCapacity: Bool { partition.tdxGuestKeyIDs != nil }

  /// Decode the locked MSRs against the narrowest validated physical width of
  /// the folded online machine. Supplying a boot CPU width directly would be
  /// too broad for a heterogeneous machine; nil here is therefore both MSR and
  /// machine-width refusal.
  @_semantics("tarwin.context.any")
  public init?(
    activationMSR: UInt64,
    partitioningMSR: UInt64,
    machine: X64ProcessorSetFeatures
  ) {
    guard let widths = machine.machineWideAddressWidths else { return nil }
    self.init(
      activationMSR: activationMSR,
      partitioningMSR: partitioningMSR,
      hostAddressBits: widths.physicalAddressBits)
  }
}
