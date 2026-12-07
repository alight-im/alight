import TarwinHVNested

/// A live, copyable stage-two translation view over one guest radix-table
/// arena. The view owns neither the arena nor the table builder: the caller
/// keeps both pinned and serialized exactly as it already must for the
/// hardware walker. Every lookup walks the published memory again, so a
/// detach or changed leaf is visible after the composition's invalidation
/// rather than being cached here.
public struct GuestRadixStageTwoView: NestedStageTwoSpace {
  public let format: GuestRadixFormat
  public let rootPA: UInt64
  private let tableWords: UnsafePointer<UInt64>
  private let frameCount: Int

  init(format: GuestRadixFormat, rootPA: UInt64, tableWords: UnsafePointer<UInt64>, frameCount: Int) {
    self.format = format
    self.rootPA = rootPA
    self.tableWords = tableWords
    self.frameCount = frameCount
  }

  private func slot(_ ipa: UInt64, _ depth: Int, _ table: Int) -> Int {
    let mask = depth == 0 ? format.rootFrames * 512 - 1 : 511
    return table * 512 + (Int(ipa >> (39 - depth * 9)) & mask)
  }

  private func child(_ descriptor: UInt64) -> Int {
    if descriptor == 0 { return 0 }
    // NPT hardware may set A on visited non-leaves; EPT A/D is disabled.
    let d = format == .npt ? descriptor & ~0x20 : descriptor
    let pa = format == .sv48x4 ? (d >> 10) << 12 : d & ~0xfff
    guard d == format.branch(pa), pa >= rootPA + UInt64(format.rootFrames * 4096),
      pa < rootPA + UInt64(frameCount * 4096)
    else { return -1 }
    return Int((pa - rootPA) >> 12)
  }

  private func leafDescriptor(_ ipa: UInt64) -> UInt64? {
    guard ipa % 4096 == 0, ipa < format.ipaLimit else { return nil }
    var table = 0
    for depth in 0..<3 {
      table = child(tableWords[slot(ipa, depth, table)])
      guard table > 0 else { return nil }
    }
    let value = tableWords[slot(ipa, 3, table)]
    return value == 0 ? nil : value
  }

  /// Translate one intermediate-physical byte address through the same leaf
  /// format the hardware walker consumes. Corrupt table contents fail closed
  /// as missing, matching the builder's read-back contract: nothing outside
  /// the private serialized lane may publish them in a well-formed table.
  public func translate(
    intermediateAddress: UInt64,
    operation: NestedMemoryOperation
  ) -> NestedStageTwoOutcome {
    let page = intermediateAddress & ~UInt64(0xfff)
    guard let leaf = leafDescriptor(page),
      let translated = format.nestedLeafTranslation(leaf)
    else { return .missing(intermediateAddress: intermediateAddress) }

    let required: NestedPermissions
    switch operation {
    case .read: required = .read
    case .write: required = .write
    case .execute: required = .execute
    }
    guard translated.permissions.contains(required) else {
      return .permission(intermediateAddress: intermediateAddress, operation: operation)
    }
    return .translated(
      hostAddress: translated.physicalAddress + (intermediateAddress & 0xfff),
      permissions: translated.permissions)
  }
}

extension GuestRadixFormat {
  /// Decode the architecture's leaf back to its physical base and effective
  /// access rights. Hardware A/D state is metadata, not a different mapping;
  /// malformed fixed fields are no translation at all.
  func nestedLeafTranslation(_ descriptor: UInt64) -> (physicalAddress: UInt64, permissions: NestedPermissions)? {
    let physicalMask = (UInt64(1) << 48) - 1
    switch self {
    case .sv48x4:
      // V, U and A are fixed in every leaf the builder publishes; D may be
      // either state after hardware or software dirty accounting. PBMT PMA
      // and PBMT IO are valid memory classes; both nonstandard/reserved PBMT
      // values fail closed, and IO never carries execute.
      guard descriptor & 0x51 == 0x51 else { return nil }
      let pbmt = descriptor >> 61 & 3
      guard pbmt == 0 || pbmt == 2 else { return nil }
      let physical = (descriptor >> 10) << 12
      guard physical & ~physicalMask == 0 else { return nil }
      var permissions: NestedPermissions = []
      if descriptor & (1 << 1) != 0 { permissions.insert(.read) }
      if descriptor & (1 << 2) != 0 { permissions.insert(.write) }
      if descriptor & (1 << 3) != 0, pbmt == 0 { permissions.insert(.execute) }
      return (physical, permissions)
    case .npt:
      guard descriptor & 1 != 0 else { return nil }
      let physical = descriptor & physicalMask & ~UInt64(0xfff)
      var permissions: NestedPermissions = [.read]
      if descriptor & (1 << 1) != 0 { permissions.insert(.write) }
      if descriptor & (UInt64(1) << 63) == 0 { permissions.insert(.execute) }
      return (physical, permissions)
    case .ept:
      let rights = descriptor & 7
      // EPT bits [5:3] are the architectural memory type. This builder uses
      // WB for RAM, WC for write-combining memory and UC for device MMIO;
      // reserved types fail closed, and non-WB memory never carries execute.
      // EPT has no present bit: a leaf with no rights is not a translation,
      // however many metadata or memory-type bits are nonzero.
      let memoryType = descriptor >> 3 & 7
      guard rights != 0, memoryType == 0 || memoryType == 1 || memoryType == 6,
        memoryType == 6 || rights & 4 == 0
      else { return nil }
      let physical = descriptor & physicalMask & ~UInt64(0xfff)
      var permissions: NestedPermissions = []
      if rights & 1 != 0 { permissions.insert(.read) }
      if rights & 2 != 0 { permissions.insert(.write) }
      if rights & 4 != 0 { permissions.insert(.execute) }
      return (physical, permissions)
    }
  }
}
