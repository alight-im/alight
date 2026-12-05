public struct RVStageOneConfiguration: Equatable, Sendable {
  public var levels: UInt8
  public var physicalBits: UInt8
  public var supervisorUserMemoryAccess: Bool
  public var accessAndDirtyBits: Bool
  /// Whether the guest hypervisor exposed Zicfiss shadow-stack memory in
  /// this stage-one translation regime. Without that evidence the write-only
  /// leaf encoding is reserved rather than a shadow-stack page.
  public var shadowStack: Bool

  public init(
    levels: UInt8 = 4, physicalBits: UInt8 = 50,
    supervisorUserMemoryAccess: Bool = false, accessAndDirtyBits: Bool = true,
    shadowStack: Bool = false
  ) {
    self.levels = levels
    self.physicalBits = physicalBits
    self.supervisorUserMemoryAccess = supervisorUserMemoryAccess
    self.accessAndDirtyBits = accessAndDirtyBits
    self.shadowStack = shadowStack
  }

  public var valid: Bool {
    levels >= 3 && levels <= 5 && physicalBits >= 32 && physicalBits <= 56
  }
}

/// An Sv39/Sv48/Sv57 stage-one walker. It implements the RISC-V leaf rules,
/// user/supervisor access with SUM, naturally aligned superpages, and
/// hardware A/D updates. Write-without-read is reserved unless Zicfiss is
/// exposed and the leaf has the architecture's 4 KiB shadow-stack encoding.
/// That encoding is not ordinary write permission: ordinary reads use it,
/// ordinary writes and instruction fetches fault, and the shadow-stack store
/// form is outside TVISA. PBMT, global and software bits do not change
/// address translation here; Svnapot's one architectural 64 KiB contiguous
/// shape is implemented.
public struct RVStageOneWalker: Sendable {
  public let configuration: RVStageOneConfiguration

  public init(configuration: RVStageOneConfiguration) {
    self.configuration = configuration
  }

  private static let valid: UInt64 = 1
  private static let read: UInt64 = 1 << 1
  private static let write: UInt64 = 1 << 2
  private static let execute: UInt64 = 1 << 3
  private static let user: UInt64 = 1 << 4
  private static let accessed: UInt64 = 1 << 6
  private static let dirty: UInt64 = 1 << 7
  private static let napot: UInt64 = 1 << 63
  private static let pbmtMask: UInt64 = 3 << 61

  private var virtualBits: UInt64 { UInt64(configuration.levels) * 9 + 12 }

  private func canonical(_ va: UInt64) -> Bool {
    let used = virtualBits
    let sign = (va >> (used - 1)) & 1
    let high = va >> used
    return sign == 0 ? high == 0 : high == UInt64.max >> used
  }

  private func physicalAddress(in entry: UInt64) -> UInt64 {
    // The PPN field is bits 53...10. NAPOT, PBMT and the extension bits above
    // it are metadata, never high physical-address bits.
    ((entry >> 10) & ((UInt64(1) << 44) - 1)) << 12
  }

  private func reservedPhysicalBits(in entry: UInt64) -> UInt64 {
    let pa = physicalAddress(in: entry)
    guard configuration.physicalBits < 64 else { return 0 }
    return pa >> UInt64(configuration.physicalBits)
  }

  public func translate<M: NestedPhysicalMemory, S: NestedStageTwoSpace>(
    virtualAddress: UInt64,
    rootIntermediateAddress: UInt64,
    operation: NestedMemoryOperation,
    privilege: NestedPrivilege,
    stage2: S,
    memory: M
  ) -> NestedTranslation {
    guard configuration.valid else { return .fault(.unsupported) }
    guard nestedAligned(rootIntermediateAddress, to: 4096) else {
      return .fault(.unalignedAddress(rootIntermediateAddress))
    }
    guard canonical(virtualAddress) else { return .fault(.nonCanonical(virtualAddress)) }

    var entries = InlineArray<5, UInt64>(repeating: 0)
    var entryHosts = InlineArray<5, UInt64>(repeating: 0)
    var entryAddresses = InlineArray<5, UInt64>(repeating: 0)
    var leafLevel = -1
    var leafEntry: UInt64 = 0
    var table = rootIntermediateAddress
    var level = Int(configuration.levels) - 1

    while level >= 0 {
      let shift = UInt64(12 + 9 * level)
      let index = (virtualAddress >> shift) & 511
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
      guard reservedPhysicalBits(in: entry) == 0 else {
        return .fault(.stage1Reserved(virtualAddress))
      }
      let rwx = entry & 0xe
      if rwx == 0 {
        // A non-leaf is a pointer only, and the leaf level cannot hold one.
        // RVA23 reserves the access state and user bits there, and N/PBMT
        // have no meaning on a table reference.
        guard level > 0,
          entry & (Self.user | Self.accessed | Self.dirty | Self.napot | Self.pbmtMask) == 0,
          entry & (0x7f << 54) == 0
        else { return .fault(.stage1Reserved(virtualAddress)) }
        table = physicalAddress(in: entry)
        level -= 1
        continue
      }
      // Bits 58...54 are reserved. Bits 60 and 59 are the architecture's
      // software-reserved extension and do not alter translation. PBMT 3 is
      // reserved; the other memory types do not alter permissions or address.
      guard entry & (0x1f << 54) == 0, entry & Self.pbmtMask != 3 << 61 else {
        return .fault(.stage1Reserved(virtualAddress))
      }
      let writeWithoutRead = entry & Self.write != 0 && entry & Self.read == 0
      if writeWithoutRead {
        // Zicfiss gives one write-only encoding a meaning: a shadow-stack
        // page at the 4 KiB leaf level with X clear. Without the feature's
        // control evidence the same bits are reserved. TVISA has no shadow-
        // stack store operation, so ordinary writes through this walker fault
        // below even when the encoding itself is valid. Write-only with X
        // set, or above the leaf level, remains reserved in every regime.
        guard configuration.shadowStack, level == 0, entry & Self.execute == 0 else {
          return .fault(.stage1Reserved(virtualAddress))
        }
      }
      if entry & Self.napot != 0 {
        // Svnapot's one currently architectural NAPOT shape is 64 KiB at the
        // 4 KiB leaf level. The order marker is PPN bit three (1000 in the low
        // nibble); the walker clears that marker to form the naturally aligned
        // base. Any other encoding is reserved.
        guard level == 0, (physicalAddress(in: entry) >> 12) & 0xf == 8 else {
          return .fault(.stage1Reserved(virtualAddress))
        }
      } else {
        let lowMask = (UInt64(1) << shift) - 1
        guard physicalAddress(in: entry) & lowMask == 0 else {
          return .fault(.stage1Reserved(virtualAddress))
        }
      }
      leafLevel = level
      leafEntry = entry
      break
    }

    guard leafLevel >= 0 else { return .fault(.stage1Malformed(virtualAddress)) }
    let shadowStackPage = leafEntry & Self.write != 0 && leafEntry & Self.read == 0
    let userPage = leafEntry & Self.user != 0
    switch privilege {
    case .user:
      guard userPage else { return .fault(.stage1Permission(virtualAddress, operation)) }
    case .supervisor:
      if userPage {
        if operation == .execute
          || (operation != .execute && !configuration.supervisorUserMemoryAccess)
        {
          return .fault(.stage1Permission(virtualAddress, operation))
        }
      }
    }
    switch operation {
    case .read:
      // In the shadow-stack encoding the write-only bit pattern is not the
      // data-read bit's ordinary meaning: Zicfiss explicitly leaves ordinary
      // reads of a shadow-stack page legal while refusing ordinary writes.
      guard shadowStackPage || leafEntry & Self.read != 0 else {
        return .fault(.stage1Permission(virtualAddress, operation))
      }
    case .write:
      guard leafEntry & Self.write != 0, !shadowStackPage else {
        return .fault(.stage1Permission(virtualAddress, operation))
      }
    case .execute:
      guard leafEntry & Self.execute != 0 else {
        return .fault(.stage1Permission(virtualAddress, operation))
      }
    }

    // In RISC-V the A and D bits are leaf state; non-leaf PTEs do not carry
    // architectural accessed state. Hardware that does not update them
    // (Svade without Svadu, or the update enable clear) instead faults the
    // first access to an unaccessed page and the first store to a clean one;
    // the guest hypervisor's software walker owns marking it then. Treating
    // clear marks as already updated would let nested reclaim or migration
    // silently lose memory activity.
    let leafState = entries[leafLevel]
    let needsAccessed = leafState & Self.accessed == 0
    let needsDirty = operation == .write && leafState & Self.dirty == 0
    if configuration.accessAndDirtyBits {
      var bits = needsAccessed ? Self.accessed : 0
      if needsDirty { bits |= Self.dirty }
      if bits != 0 {
        switch nestedHostWord(
          intermediateAddress: entryAddresses[leafLevel], operation: .write,
          stage2: stage2, memory: memory)
        {
        case .failure(let fault): return .fault(fault)
        case .success(let translated):
          guard translated.host == entryHosts[leafLevel] else {
            return .fault(.stage2Missing(entryAddresses[leafLevel]))
          }
          guard memory.atomicOr64(entryHosts[leafLevel], bits) else {
            return .fault(.memoryMissing(entryHosts[leafLevel]))
          }
        }
      }
    } else if needsAccessed || needsDirty {
      return .fault(.stage1AccessState(virtualAddress, operation))
    }

    let shift = UInt64(12 + 9 * leafLevel)
    var leafBase = physicalAddress(in: leafEntry)
    var translationSize = UInt64(1) << shift
    if leafEntry & Self.napot != 0 {
      leafBase &= ~(UInt64(64 * 1024) - 1)
      translationSize = 64 * 1024
    }
    let ipa = leafBase + (virtualAddress & (translationSize - 1))
    switch stage2.translate(intermediateAddress: ipa, operation: operation) {
    case .missing: return .fault(.stage2Missing(ipa))
    case .permission: return .fault(.stage2Permission(ipa, operation))
    case .translated(let host, let stage2Permissions):
      var stage1: NestedPermissions = []
      // SUM is a data-access filter for supervisor mode on user pages, and
      // supervisor execution of a user page is never one of the rights the
      // leaf can grant. Report the page's effective ring-filtered rights so
      // an execute-only walk cannot be reused as a data translation.
      let dataAccessible = privilege == .user || !userPage
        || configuration.supervisorUserMemoryAccess
      if dataAccessible {
        if shadowStackPage || leafEntry & Self.read != 0 { stage1.insert(.read) }
        if leafEntry & Self.write != 0, !shadowStackPage { stage1.insert(.write) }
      }
      let executeRingAllowed = privilege == .user || !userPage
      if executeRingAllowed, leafEntry & Self.execute != 0 { stage1.insert(.execute) }
      return .translated(
        hostAddress: host, intermediateAddress: ipa,
        permissions: stage1.intersection(stage2Permissions))
    }
  }
}
