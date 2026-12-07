public struct ArmStageOneConfiguration: Equatable, Sendable {
  public var virtualBits: UInt8
  public var physicalBits: UInt8
  /// Translation granule log2. Tarwin's aarch64 target requires the 16 KiB
  /// granule; 4 KiB is accepted for guests on hardware that also offers it.
  public var granuleShift: UInt8
  public var accessFlagUpdate: Bool
  public var dirtyBitManagement: Bool
  public var writeExecuteNever: Bool
  /// Whether the guest hypervisor exposed FEAT_LPA2's 52-bit output-address
  /// descriptor format (TCR.DS) for the 4/16 KiB granules. Without that
  /// evidence descriptor bits 9:8 are not output bits and physical widths
  /// beyond 48 bits are malformed control.
  public var largePhysicalAddresses: Bool
  /// Whether the guest hypervisor exposed FEAT_BTI's guarded-page descriptor
  /// encoding. The bit is leaf metadata in this walker: it does not change
  /// translation, permissions or access state, while the architectural
  /// indirect-branch check belongs to an instruction-execution model rather
  /// than address translation. Without the evidence a leaf carrying the bit
  /// is reserved state and the walk fails closed.
  public var guardedPages: Bool

  public init(
    virtualBits: UInt8 = 48, physicalBits: UInt8 = 48, granuleShift: UInt8 = 12,
    accessFlagUpdate: Bool = true, dirtyBitManagement: Bool = true,
    writeExecuteNever: Bool = false, largePhysicalAddresses: Bool = false,
    guardedPages: Bool = false
  ) {
    self.virtualBits = virtualBits
    self.physicalBits = physicalBits
    self.granuleShift = granuleShift
    self.accessFlagUpdate = accessFlagUpdate
    self.dirtyBitManagement = dirtyBitManagement
    self.writeExecuteNever = writeExecuteNever
    self.largePhysicalAddresses = largePhysicalAddresses
    self.guardedPages = guardedPages
  }

  public var valid: Bool {
    // The baseline output field ends at bit 47. FEAT_LPA2 moves output bits
    // 51:50 into descriptor bits 9:8 and admits a 52-bit output width; it
    // never makes descriptor bit 51 part of the address, where DBM remains.
    virtualBits >= 25 && virtualBits <= 48 && physicalBits >= 32
      && physicalBits <= (largePhysicalAddresses ? 52 : 48)
      && (granuleShift == 12 || granuleShift == 14)
  }
}

/// Which half of an AArch64 stage-one virtual-address space a walk uses.
/// The table indices are the low significant address bits in both halves;
/// only the canonical sign extension differs. A TTBR0-style low-half walk
/// requires the bits above the configured width to be zero, while a
/// TTBR1-style high-half walk requires them to be one.
public enum ArmStageOneTranslationRegion: Equatable, Sendable {
  case low
  case high
}

/// A VMSAv8-64 stage-one walker for the 4 KiB and 16 KiB granules. It uses
/// architecturally numbered levels: level 0 is the highest table and level 3
/// holds page descriptors. The walk implements table, block and page
/// descriptors, hierarchical APTable/UXNTable/PXNTable restrictions, leaf
/// AP[2:1], UXN/PXN, WXN, access-flag faults or updates, and the Armv8.1
/// dirty-bit update in which a writable fault on a read-only DBM leaf clears
/// AP[2]. With explicit FEAT_LPA2 evidence it implements the 52-bit output
/// descriptor encoding, including the moved bits 51:50 and the unchanged DBM
/// position. Memory type, shareability, contiguous hints, tags and granule
/// protection do not alter the address or permission result reported here.
///
/// One walker implements either half of the architectural address space.
/// The default low half is TTBR0's form; passing `.high` applies TTBR1's
/// all-ones canonical rule to the same radix-table walk.
public struct ArmStageOneWalker: Sendable {
  public let configuration: ArmStageOneConfiguration

  public init(configuration: ArmStageOneConfiguration) {
    self.configuration = configuration
  }

  private static let valid: UInt64 = 1
  private static let tableOrPage: UInt64 = 1 << 1
  private static let accessFlag: UInt64 = 1 << 10
  private static let dirtyBitModifier: UInt64 = 1 << 51
  private static let pxn: UInt64 = 1 << 53
  private static let uxn: UInt64 = 1 << 54
  private static let pxnTable: UInt64 = 1 << 59
  private static let uxnTable: UInt64 = 1 << 60
  private static let apTableUserDenied: UInt64 = 1 << 61
  private static let apTablePrivilegedWriteDenied: UInt64 = 1 << 62

  private var stride: UInt64 { UInt64(configuration.granuleShift) - 3 }
  private var granule: UInt64 { UInt64(1) << UInt64(configuration.granuleShift) }

  /// The bit position at which an entry at architecturally numbered `level`
  /// takes its index or, for a block, begins its output displacement.
  private func lowBit(level: Int) -> UInt64 {
    UInt64(configuration.granuleShift) + stride * UInt64(3 - level)
  }

  /// The first architectural level needed for the configured virtual width.
  /// A width exactly at a level's low bit starts at the next level because
  /// the upper level would index only nonexistent bits.
  private var firstLevel: Int {
    for level in 0...3 where UInt64(configuration.virtualBits) > lowBit(level: level) {
      return level
    }
    return 3
  }

  /// Decode the descriptor's output address into one canonical bit position
  /// per intermediate-address bit. In the base format bits 12...49 are the
  /// contiguous low output field. With FEAT_LPA2 descriptor bits 9:8 are
  /// output bits 51:50; they are deliberately decoded separately because the
  /// same positions are shareability metadata when that extension is absent.
  private func encodedOutputAddress(in entry: UInt64) -> UInt64 {
    var address = entry & ((UInt64(1) << 50) - 1) & ~(granule - 1)
    if configuration.largePhysicalAddresses {
      address |= ((entry >> 8) & 3) << 50
    }
    return address
  }

  private func physicalAddress(in entry: UInt64) -> UInt64 {
    let physicalMask = (UInt64(1) << UInt64(configuration.physicalBits)) - 1
    return encodedOutputAddress(in: entry) & physicalMask
  }

  private func hasReservedPhysicalBits(in entry: UInt64, leaf: Bool) -> Bool {
    // Output bits beyond the admitted width are address-size evidence and
    // are fail-closed malformed translation state here. Bit 51 is DBM only
    // on a leaf when DBM is admitted; otherwise it is reserved. With a 16 KiB
    // granule bits 12 and 13 are holes in the descriptor, never low output
    // bits. LPA2 does not use those holes: its high output bits are 9:8.
    if encodedOutputAddress(in: entry) >> UInt64(configuration.physicalBits) != 0 {
      return true
    }
    if entry & (granule - 1) & ~UInt64(0xfff) != 0 { return true }
    // Descriptor bit 50 is FEAT_BTI guarded-page metadata, not an LPA2
    // output bit. It has the leaf meaning only with explicit evidence; in a
    // table descriptor, or without BTI evidence, it remains reserved state.
    if entry & (UInt64(1) << 50) != 0, !leaf || !configuration.guardedPages { return true }
    return entry & Self.dirtyBitModifier != 0 && (!leaf || !configuration.dirtyBitManagement)
  }

  private func ap(_ entry: UInt64) -> UInt64 { (entry >> 6) & 3 }

  private func leafWritable(_ entry: UInt64, privilege: NestedPrivilege) -> Bool {
    let value = ap(entry)
    if privilege == .user { return value == 1 }
    return value == 0 || value == 1
  }

  private func leafUserAccessible(_ entry: UInt64) -> Bool { ap(entry) & 1 != 0 }

  private func updateLeaf<M: NestedPhysicalMemory, S: NestedStageTwoSpace>(
    host: UInt64, intermediate: UInt64, setBits: UInt64, clearBits: UInt64,
    stage2: S, memory: M
  ) -> NestedFault? {
    if setBits == 0 && clearBits == 0 { return nil }
    switch nestedHostWord(
      intermediateAddress: intermediate, operation: .write, stage2: stage2, memory: memory)
    {
    case .failure(let fault): return fault
    case .success(let translated):
      guard translated.host == host else { return .stage2Missing(intermediate) }
      return memory.atomicUpdate64(host, setBits: setBits, clearBits: clearBits)
        ? nil : .memoryMissing(host)
    }
  }

  /// Whether `virtualAddress` is canonical in `region` for this walker's
  /// configured virtual width. TTBR0's low half has zero sign-extension bits
  /// and TTBR1's high half has them all set; addresses between the two forms
  /// belong to neither table.
  public func canonical(
    _ virtualAddress: UInt64,
    region: ArmStageOneTranslationRegion = .low
  ) -> Bool {
    let high = virtualAddress >> UInt64(configuration.virtualBits)
    switch region {
    case .low: return high == 0
    case .high: return high == UInt64.max >> UInt64(configuration.virtualBits)
    }
  }

  public func translate<M: NestedPhysicalMemory, S: NestedStageTwoSpace>(
    virtualAddress: UInt64,
    rootIntermediateAddress: UInt64,
    operation: NestedMemoryOperation,
    privilege: NestedPrivilege,
    stage2: S,
    memory: M,
    region: ArmStageOneTranslationRegion = .low
  ) -> NestedTranslation {
    guard configuration.valid else { return .fault(.unsupported) }
    guard nestedAligned(rootIntermediateAddress, to: granule) else {
      return .fault(.unalignedAddress(rootIntermediateAddress))
    }
    guard rootIntermediateAddress >> UInt64(configuration.physicalBits) == 0 else {
      return .fault(.stage1Reserved(rootIntermediateAddress))
    }
    guard canonical(virtualAddress, region: region) else {
      return .fault(.nonCanonical(virtualAddress))
    }
    // Canonical sign-extension bits are not table-index bits. TTBR1's ones
    // would otherwise occupy the unused upper positions of the first-level
    // index even though only the configured significant width selects tables.
    // Faults below still report the architectural `virtualAddress`; this value
    // is solely the walk's significant input bits.
    let significantAddress = virtualAddress & ((UInt64(1) << UInt64(configuration.virtualBits)) - 1)

    var entries = InlineArray<4, UInt64>(repeating: 0)
    var entryHosts = InlineArray<4, UInt64>(repeating: 0)
    var entryAddresses = InlineArray<4, UInt64>(repeating: 0)
    var leafLevel = -1
    var leafEntry: UInt64 = 0
    var table = rootIntermediateAddress
    var level = firstLevel
    var tableUserDenied = false
    var tablePrivilegedWriteDenied = false
    var tableUserExecuteNever = false
    var tablePrivilegedExecuteNever = false

    while level <= 3 {
      let shift = lowBit(level: level)
      let index = (significantAddress >> shift) & ((UInt64(1) << stride) - 1)
      let entryIPA = table + index * 8
      switch nestedLoadTableWord(intermediateAddress: entryIPA, stage2: stage2, memory: memory) {
      case .failure(let fault): return .fault(fault)
      case .success(let loaded):
        entries[level] = loaded.value
        entryHosts[level] = loaded.host
        entryAddresses[level] = entryIPA
      }
      let entry = entries[level]
      guard entry & Self.valid != 0 else { return .fault(.stage1Missing(virtualAddress)) }

      if level < 3, entry & Self.tableOrPage != 0 {
        // A table descriptor. Its output address is a next-level table; its
        // hierarchical permissions accumulate down the rest of the walk.
        guard !hasReservedPhysicalBits(in: entry, leaf: false) else {
          return .fault(.stage1Reserved(virtualAddress))
        }
        tableUserDenied = tableUserDenied || entry & Self.apTableUserDenied != 0
        tablePrivilegedWriteDenied = tablePrivilegedWriteDenied
          || entry & Self.apTablePrivilegedWriteDenied != 0
        tableUserExecuteNever = tableUserExecuteNever || entry & Self.uxnTable != 0
        tablePrivilegedExecuteNever = tablePrivilegedExecuteNever || entry & Self.pxnTable != 0
        table = physicalAddress(in: entry)
        level += 1
        continue
      }

      // A block at level 1 or 2, or a page at level 3. Level 0 has no block
      // descriptor in VMSAv8-64. The sixteen-KiB granule's level-one
      // sixty-four-GiB block exists only in the FEAT_LPA2 descriptor format;
      // in the base format that encoding is reserved even when every output
      // bit is otherwise aligned and inside the admitted physical width.
      guard level == 1 || level == 2 || level == 3,
        level != 1 || configuration.granuleShift != 14 || configuration.largePhysicalAddresses
      else {
        return .fault(.stage1Reserved(virtualAddress))
      }
      if level == 3 {
        guard entry & Self.tableOrPage != 0 else {
          return .fault(.stage1Reserved(virtualAddress))
        }
      } else {
        guard entry & Self.tableOrPage == 0 else {
          return .fault(.stage1Malformed(virtualAddress))
        }
      }
      guard !hasReservedPhysicalBits(in: entry, leaf: true) else {
        return .fault(.stage1Reserved(virtualAddress))
      }
      let lowMask = (UInt64(1) << shift) - 1
      guard physicalAddress(in: entry) & lowMask == 0 else {
        return .fault(.stage1Reserved(virtualAddress))
      }
      leafLevel = level
      leafEntry = entry
      break
    }

    guard leafLevel >= 0 else { return .fault(.stage1Malformed(virtualAddress)) }
    let leafUser = leafUserAccessible(leafEntry) && !tableUserDenied
    if privilege == .user {
      guard leafUser else { return .fault(.stage1Permission(virtualAddress, operation)) }
    }

    var writeAllowed = leafWritable(leafEntry, privilege: privilege)
    if privilege == .supervisor, tablePrivilegedWriteDenied { writeAllowed = false }
    var dbmReadOnlyWrite = false
    switch operation {
    case .read:
      break
    case .write:
      if !writeAllowed {
        // DBM can turn only the leaf's own read-only AP encoding into write.
        // A hierarchical table write denial is not software-dirty state and
        // remains a permission fault.
        let leafSaysWritableShape = leafEntry & Self.dirtyBitModifier != 0
          && !(privilege == .user && !leafUserAccessible(leafEntry))
        guard configuration.dirtyBitManagement, leafSaysWritableShape,
          !(privilege == .supervisor && tablePrivilegedWriteDenied)
        else { return .fault(.stage1Permission(virtualAddress, operation)) }
        dbmReadOnlyWrite = true
      }
    case .execute:
      let leafXN = privilege == .user ? leafEntry & Self.uxn != 0 : leafEntry & Self.pxn != 0
      let tableXN = privilege == .user ? tableUserExecuteNever : tablePrivilegedExecuteNever
      let wxn = configuration.writeExecuteNever && privilege == .supervisor && writeAllowed
      guard !leafXN && !tableXN && !wxn else {
        return .fault(.stage1Permission(virtualAddress, operation))
      }
    }

    if leafEntry & Self.accessFlag == 0 {
      guard configuration.accessFlagUpdate else {
        return .fault(.stage1AccessState(virtualAddress, operation))
      }
    }

    let setBits: UInt64 = leafEntry & Self.accessFlag == 0 ? Self.accessFlag : 0
    var clearBits: UInt64 = 0
    if dbmReadOnlyWrite {
      // AP[2] is descriptor bit 7. Armv8.1 dirty-bit management clears it
      // atomically on a write to a read-only DBM leaf; AP[1] is unchanged.
      clearBits = 1 << 7
    }
    if setBits != 0 || clearBits != 0 {
      if let fault = updateLeaf(
        host: entryHosts[leafLevel], intermediate: entryAddresses[leafLevel],
        setBits: setBits, clearBits: clearBits, stage2: stage2, memory: memory)
      {
        return .fault(fault)
      }
      leafEntry |= setBits
      leafEntry &= ~clearBits
    }
    if dbmReadOnlyWrite { writeAllowed = true }

    let shift = lowBit(level: leafLevel)
    let ipa = physicalAddress(in: leafEntry) + (virtualAddress & ((UInt64(1) << shift) - 1))
    switch stage2.translate(intermediateAddress: ipa, operation: operation) {
    case .missing: return .fault(.stage2Missing(ipa))
    case .permission: return .fault(.stage2Permission(ipa, operation))
    case .translated(let host, let stage2Permissions):
      var stage1: NestedPermissions = [.read]
      if writeAllowed { stage1.insert(.write) }
      let leafXN = privilege == .user ? leafEntry & Self.uxn != 0 : leafEntry & Self.pxn != 0
      let tableXN = privilege == .user ? tableUserExecuteNever : tablePrivilegedExecuteNever
      let wxn = configuration.writeExecuteNever && privilege == .supervisor && writeAllowed
      if !leafXN && !tableXN && !wxn { stage1.insert(.execute) }
      return .translated(
        hostAddress: host, intermediateAddress: ipa,
        permissions: stage1.intersection(stage2Permissions))
    }
  }
}
