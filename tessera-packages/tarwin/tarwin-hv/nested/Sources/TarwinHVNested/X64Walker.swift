public struct X64StageOneConfiguration: Equatable, Sendable {
  public var levels: UInt8
  public var physicalBits: UInt8
  public var nxe: Bool
  public var writeProtect: Bool
  public var smep: Bool
  public var smap: Bool
  /// CR4.PKE: user-page protection keys in leaf bits 62...59 are active
  /// against data accesses. PKRU is runtime control state supplied to each
  /// translation rather than part of this static paging configuration.
  public var protectionKeys: Bool
  /// CR4.CET: a leaf entry with R/W clear and D set is a shadow-stack page
  /// rather than an ordinary read-only dirty one. Without that evidence the
  /// same bits keep their ordinary meaning and nothing here is reserved.
  public var shadowStack: Bool
  public var accessAndDirtyBits: Bool

  public init(
    levels: UInt8 = 4, physicalBits: UInt8 = 48, nxe: Bool = true,
    writeProtect: Bool = true, smep: Bool = false, smap: Bool = false,
    protectionKeys: Bool = false, shadowStack: Bool = false,
    accessAndDirtyBits: Bool = true
  ) {
    self.levels = levels
    self.physicalBits = physicalBits
    self.nxe = nxe
    self.writeProtect = writeProtect
    self.smep = smep
    self.smap = smap
    self.protectionKeys = protectionKeys
    self.shadowStack = shadowStack
    self.accessAndDirtyBits = accessAndDirtyBits
  }

  public var valid: Bool {
    (levels == 4 || levels == 5) && physicalBits >= 32 && physicalBits <= 52
  }
}

/// A long-mode x64 stage-one walker. It supports four- and five-level paging,
/// 4 KiB, 2 MiB and 1 GiB leaves, NX, SMEP/SMAP, CR0.WP and hardware A/D
/// updates, user-page protection keys when CR4.PKE is exposed and CR4.CET
/// shadow-stack pages: with the control evidence, a leaf whose R/W is clear
/// and D set is shadow-stack memory, ordinary reads remain legal, ordinary
/// writes fault in every ring whatever CR0.WP says — the shadow-stack store
/// forms that could write it are outside TVISA — and the set D is encoding,
/// never dirtiness software or hardware maintains. When
/// hardware updates are disabled, a valid permitted access
/// instead reports access state until software marks every hierarchical
/// accessed entry and, for a write, the leaf dirty entry. Accessed state is
/// published for every entry used to reach a leaf, including when the leaf
/// then permission-faults; dirty state is published only for a write the
/// walker permits. Bits the architecture leaves to
/// software stay software bits; a reserved physical-address bit or NX with
/// NXE clear is a walk fault.
public struct X64StageOneWalker: Sendable {
  public let configuration: X64StageOneConfiguration

  public init(configuration: X64StageOneConfiguration) {
    self.configuration = configuration
  }

  private static let present: UInt64 = 1
  private static let writable: UInt64 = 1 << 1
  private static let user: UInt64 = 1 << 2
  private static let accessed: UInt64 = 1 << 5
  private static let dirty: UInt64 = 1 << 6
  private static let pageSize: UInt64 = 1 << 7
  private static let noExecute: UInt64 = 1 << 63

  /// PKRU pairs AD in bit 0 and WD in bit 1 of each two-bit key field.
  /// Protection keys restrict data accesses to user pages; instruction
  /// fetches and supervisor pages are outside the facility. The restriction
  /// is a property of the page, not only of user-mode execution, so a
  /// supervisor data access that SMAP permits is still subject to PKRU.
  private static func protectionKeyRight(_ pkru: UInt32, key: UInt64, write: Bool) -> Bool {
    guard key < 16, pkru != 0 else { return true }
    let pair = pkru >> UInt32(key * 2)
    return write ? pair & 3 == 0 : pair & 1 == 0
  }
  private func canonical(_ va: UInt64) -> Bool {
    let used: UInt64 = configuration.levels == 4 ? 48 : 57
    let sign = (va >> (used - 1)) & 1
    let high = va >> used
    return sign == 0 ? high == 0 : high == UInt64.max >> used
  }

  private func physicalAddress(in entry: UInt64) -> UInt64 {
    let physicalMask = (UInt64(1) << UInt64(configuration.physicalBits)) - 1
    return entry & physicalMask & ~UInt64(0xfff)
  }

  private func reservedEntryBits(in entry: UInt64) -> UInt64 {
    let all = (UInt64(1) << 52) - 1
    let allowed = (UInt64(1) << UInt64(configuration.physicalBits)) - 1
    return entry & (all ^ allowed) & ~UInt64(0xfff)
  }

  /// The output base of a leaf. In a large leaf bit 12 is the PAT selector,
  /// not the lowest physical-address bit; the remaining bits below the leaf
  /// size are reserved zero. Cache policy does not alter the translation,
  /// so PAT itself is accepted and otherwise left uninterpreted.
  private func leafBase(in entry: UInt64, shift: UInt64, large: Bool) -> UInt64? {
    let physical = physicalAddress(in: entry)
    guard large else { return physical }
    let lowMask = (UInt64(1) << shift) - 1
    let belowAddress = lowMask & ~UInt64(0xfff)
    let reservedLow = belowAddress & ~(UInt64(1) << 12)
    guard entry & reservedLow == 0 else { return nil }
    return physical & ~lowMask
  }

  private func mark<M: NestedPhysicalMemory, S: NestedStageTwoSpace>(
    host: UInt64, intermediate: UInt64, bits: UInt64, stage2: S, memory: M
  ) -> NestedFault? {
    if bits == 0 { return nil }
    switch nestedHostWord(
      intermediateAddress: intermediate, operation: .write, stage2: stage2, memory: memory)
    {
    case .failure(let fault): return fault
    case .success(let translated):
      guard translated.host == host else { return .stage2Missing(intermediate) }
      return memory.atomicOr64(host, bits) ? nil : .memoryMissing(host)
    }
  }

  public func translate<M: NestedPhysicalMemory, S: NestedStageTwoSpace>(
    virtualAddress: UInt64,
    rootIntermediateAddress: UInt64,
    operation: NestedMemoryOperation,
    privilege: NestedPrivilege,
    stage2: S,
    memory: M,
    protectionKey: UInt32 = 0
  ) -> NestedTranslation {
    guard configuration.valid else { return .fault(.unsupported) }
    guard nestedAligned(rootIntermediateAddress, to: 4096) else {
      return .fault(.unalignedAddress(rootIntermediateAddress))
    }
    guard rootIntermediateAddress >> UInt64(configuration.physicalBits) == 0 else {
      return .fault(.stage1Reserved(rootIntermediateAddress))
    }
    guard canonical(virtualAddress) else { return .fault(.nonCanonical(virtualAddress)) }

    var writePermitted = true
    var userPermitted = true
    var executionDisabled = false
    var entries = InlineArray<5, UInt64>(repeating: 0)
    var entryHosts = InlineArray<5, UInt64>(repeating: 0)
    var entryAddresses = InlineArray<5, UInt64>(repeating: 0)
    var leafLevel = -1
    var leafBaseAddress: UInt64 = 0

    var table = rootIntermediateAddress
    var level = Int(configuration.levels) - 1
    while level >= 0 {
      let shift = UInt64(12 + 9 * level)
      let index = (virtualAddress >> shift) & 511
      let entryIPA = table + index * 8
      let read = nestedLoadTableWord(
        intermediateAddress: entryIPA, stage2: stage2, memory: memory)
      let entry: UInt64
      switch read {
      case .failure(let fault): return .fault(fault)
      case .success(let loaded):
        entry = loaded.value
        entryHosts[level] = loaded.host
        entryAddresses[level] = entryIPA
      }
      entries[level] = entry

      guard entry & Self.present != 0 else {
        return .fault(.stage1Missing(virtualAddress))
      }
      guard reservedEntryBits(in: entry) == 0,
        configuration.nxe || entry & Self.noExecute == 0
      else {
        return .fault(.stage1Reserved(virtualAddress))
      }

      writePermitted = writePermitted && entry & Self.writable != 0
      userPermitted = userPermitted && entry & Self.user != 0
      executionDisabled = executionDisabled || entry & Self.noExecute != 0

      let largeLeaf = level > 0 && level <= 2 && entry & Self.pageSize != 0
      let leaf = level == 0 || largeLeaf
      if leaf {
        guard let base = leafBase(in: entry, shift: shift, large: largeLeaf) else {
          return .fault(.stage1Reserved(virtualAddress))
        }
        leafLevel = level
        leafBaseAddress = base
        break
      }
      guard entry & Self.pageSize == 0 else {
        return .fault(.stage1Reserved(virtualAddress))
      }
      table = physicalAddress(in: entry)
      level -= 1
    }

    guard leafLevel >= 0 else { return .fault(.stage1Malformed(virtualAddress)) }

    // The processor has used every entry on the walk once a leaf is reached.
    // Accessed state is therefore published even when the access then fails
    // the leaf or hierarchical permission check. Dirty state is different:
    // it means a write reached the page, so it is published only after the
    // write permission decision below.
    if configuration.accessAndDirtyBits {
      var depth = Int(configuration.levels) - 1
      while depth >= leafLevel {
        if entries[depth] & Self.accessed == 0,
          let fault = mark(
            host: entryHosts[depth], intermediate: entryAddresses[depth], bits: Self.accessed,
            stage2: stage2, memory: memory)
        {
          return .fault(fault)
        }
        if depth == 0 { break }
        depth -= 1
      }
    }

    let userPage = userPermitted
    let leafProtectionKey = (entries[leafLevel] >> 59) & 15
    let protectionKeyApplies = configuration.protectionKeys && userPage
    if protectionKeyApplies, operation != .execute,
      !Self.protectionKeyRight(protectionKey, key: leafProtectionKey, write: operation == .write)
    {
      return .fault(.stage1Permission(virtualAddress, operation))
    }
    if privilege == .user {
      guard userPage else { return .fault(.stage1Permission(virtualAddress, operation)) }
    } else if userPage {
      if operation == .execute, configuration.smep {
        return .fault(.stage1Permission(virtualAddress, operation))
      }
      if operation != .execute, configuration.smap {
        return .fault(.stage1Permission(virtualAddress, operation))
      }
    }

    // With CR4.CET exposed, a leaf whose own R/W is clear while D is set is
    // a shadow-stack page. The marking is the leaf entry's alone: hierarchy
    // bits decide the ordinary write right but never undo the encoding, and
    // the set D is part of it rather than evidence of a completed store.
    // Ordinary stores to shadow-stack memory fault in every ring — CR0.WP
    // does not admit supervisor writes to it — because only the shadow-stack
    // store forms may write there, and those forms are outside TVISA. The
    // same bits without the control evidence are an ordinary read-only page
    // that happens to be dirty, so nothing is reserved either way.
    let leafEntry = entries[leafLevel]
    let shadowStackPage = configuration.shadowStack
      && leafEntry & Self.writable == 0 && leafEntry & Self.dirty != 0

    switch operation {
    case .write:
      let allowed = privilege == .user ? writePermitted : writePermitted || !configuration.writeProtect
      guard allowed, !shadowStackPage else {
        return .fault(.stage1Permission(virtualAddress, operation))
      }
    case .execute:
      guard !(configuration.nxe && executionDisabled) else {
        return .fault(.stage1Permission(virtualAddress, operation))
      }
    case .read:
      break
    }

    if !configuration.accessAndDirtyBits {
      // With hardware access-state management off, a valid permitted access
      // still cannot use a walk whose accessed state is clear. x64 carries
      // accessed state in every table entry, unlike the leaf-only state of
      // aarch64 and rv64, so the software-managed refusal is hierarchical.
      // Dirty state is the leaf's and is required only of a write. The fault
      // is access state, not permission: the guest hypervisor marks the
      // entries in its own walker and retries the unchanged access.
      var depth = Int(configuration.levels) - 1
      while depth >= leafLevel {
        if entries[depth] & Self.accessed == 0 {
          return .fault(.stage1AccessState(virtualAddress, operation))
        }
        if depth == 0 { break }
        depth -= 1
      }
      if operation == .write, entries[leafLevel] & Self.dirty == 0 {
        return .fault(.stage1AccessState(virtualAddress, operation))
      }
    }

    if configuration.accessAndDirtyBits, operation == .write,
      entries[leafLevel] & Self.dirty == 0,
      let fault = mark(
        host: entryHosts[leafLevel], intermediate: entryAddresses[leafLevel], bits: Self.dirty,
        stage2: stage2, memory: memory)
    {
      return .fault(fault)
    }

    let shift = UInt64(12 + 9 * leafLevel)
    let offsetMask = (UInt64(1) << shift) - 1
    let ipa = leafBaseAddress + (virtualAddress & offsetMask)
    switch stage2.translate(intermediateAddress: ipa, operation: operation) {
    case .missing:
      return .fault(.stage2Missing(ipa))
    case .permission:
      return .fault(.stage2Permission(ipa, operation))
    case .translated(let host, let stage2Permissions):
      var stage1: NestedPermissions = []
      // SMAP removes both data rights of a user page from supervisor mode,
      // even when the access that caused this walk was an instruction fetch.
      // CR0.WP then decides whether supervisor writes are the hierarchical
      // write bit or every writable user/supervisor page.
      let dataAccessible = privilege == .user || !userPage || !configuration.smap
      if dataAccessible {
        let readKey = !protectionKeyApplies
          || Self.protectionKeyRight(protectionKey, key: leafProtectionKey, write: false)
        let writeKey = !protectionKeyApplies
          || Self.protectionKeyRight(protectionKey, key: leafProtectionKey, write: true)
        if readKey { stage1.insert(.read) }
        let writeAccessible = privilege == .user
          ? writePermitted
          : writePermitted || !configuration.writeProtect
        // A shadow-stack page never reports an ordinary write right: no
        // access through a reused translation may store to it either.
        if writeAccessible, writeKey, !shadowStackPage { stage1.insert(.write) }
      }
      // SMEP is likewise a right-filter, not only a property of an execute
      // operation: a supervisor instruction fetch of a user page cannot use
      // the translation even when its NX bits would otherwise permit it.
      let executeRingAllowed = privilege == .user || !userPage || !configuration.smep
      if executeRingAllowed, !(configuration.nxe && executionDisabled) {
        stage1.insert(.execute)
      }
      return .translated(
        hostAddress: host, intermediateAddress: ipa,
        permissions: stage1.intersection(stage2Permissions))
    }
  }
}
