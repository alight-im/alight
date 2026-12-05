import TarwinHVNested

// §23.2, AArch64: normal guest RAM only, 16 KiB granules, L2/L3,
// 36-bit IPA, 40-bit output, no LPA2, hardware dirty update or block leaves.
public struct ArmStageTwo: ~Copyable {
  public static var pageSize: UInt64 { 1 << 14 }
  public static var ipaLimit: UInt64 { 1 << 36 }
  public static var outputLimit: UInt64 { 1 << 40 }
  // RES1, PS=40, TG0=16K, SH0=inner, ORGN0/IRGN0=WBWA, SL0=L2, T0SZ=28.
  public static var vtcr: UInt64 { 0x8002_b55c }
  public let rootPA: UInt64
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let pages: Int
  private var next = 1

  // Unsafe boundary: the caller exclusively owns a pinned contiguous table
  // arena for this VM's lifetime. 'words' is its coherent, writable alias;
  // CPUs that can walk this root must be stopped throughout every edit.
  // No referenced table is recycled until VM teardown and completed shootdown.
  @unsafe public init?(arena: UnsafeMutableBufferPointer<UInt64>, physicalBase: UInt64) {
    guard arena.baseAddress != nil, arena.count >= 4096, arena.count % 2048 == 0,
      arena.count / 2048 <= 2049, physicalBase % Self.pageSize == 0,
      physicalBase < Self.outputLimit, UInt64(arena.count) * 8 <= Self.outputLimit - physicalBase
    else { return nil }
    words = arena
    pages = arena.count / 2048
    rootPA = physicalBase
    for i in 0..<arena.count { words[i] = 0 }
  }

  // Zero is a missing subtree; -1 is malformed. Never follow an address
  // outside the privately issued part of this arena, including the root.
  private func subtree(_ index: Int) -> Int {
    let d = words[index]
    if d == 0 { return 0 }
    guard d % Self.pageSize == 3, d > rootPA + 3 else { return -1 }
    let frame = (d - rootPA) / Self.pageSize
    return frame < UInt64(next) ? Int(frame) : -1
  }

  private func valid(_ base: UInt64, _ size: UInt64, _ limit: UInt64) -> Bool {
    size != 0 && (base | size) % Self.pageSize == 0 && base < limit && size <= limit - base
  }

  // PA is supplied by the pin owner, never by a VMM. Only RO, RW and RX
  // are supported. An error changes neither the tables nor arena capacity.
  public mutating func install(ipa: UInt64, bytes: UInt64, pinnedPA: UInt64, permissions: UInt64)
    -> Bool
  {
    guard valid(ipa, bytes, Self.ipaLimit), valid(pinnedPA, bytes, Self.outputLimit),
      permissions == 1 || permissions == 3 || permissions == 5,
      pinnedPA + bytes <= rootPA || pinnedPA >= rootPA + UInt64(words.count) * 8
    else { return false }

    var missing = 0
    let first = Int(ipa >> 14)
    let end = Int((ipa + bytes) >> 14)
    for root in (first >> 11)...((end - 1) >> 11) {
      let table = subtree(root)
      if table < 0 { return false }
      if table == 0 {
        missing += 1
        if missing > pages - next { return false }
      } else {
        for p in max(first, root << 11)..<min(end, (root + 1) << 11) {
          if words[table * 2048 + p % 2048] != 0 { return false }
        }
      }
    }
    let access: UInt64 = permissions == 3 ? 0xc0 : 0x40
    let xn: UInt64 = permissions == 5 ? 0 : 1 << 54
    // AF=1, inner shareable, normal WB memory, L3 page. The caller
    // publishes these stores with a DSB before making a vCPU runnable.
    let flags = UInt64(0x73f) | access | xn
    for p in first..<end {
      let root = p >> 11
      var table = subtree(root)
      if table == 0 {
        table = next
        next += 1
        words[root] = (rootPA + UInt64(table) * Self.pageSize) | 3
      }
      words[table * 2048 + p % 2048] = (pinnedPA + UInt64(p - first) * Self.pageSize) | flags
    }
    return true
  }

  /// Read the published leaf for one 16 KiB guest-physical page back through
  /// the walk, for composition audit and invalidation decisions. nil when the
  /// page is unmapped or the path is corrupt.
  public func leaf(_ ipa: UInt64) -> UInt64? {
    guard ipa % Self.pageSize == 0, ipa < Self.ipaLimit else { return nil }
    let table = subtree(Int(ipa >> 14) >> 11)
    guard table > 0 else { return nil }
    let value = words[table * 2048 + Int(ipa >> 14) % 2048]
    return value == 0 ? nil : value
  }

  // Does not unpin or imply invalidation. GuestExtent.retire requires
  // the caller to complete stage-1+2 TLBI before releasing the pin.
  public mutating func detach(ipa: UInt64, bytes: UInt64) -> Bool {
    guard valid(ipa, bytes, Self.ipaLimit) else { return false }
    let first = Int(ipa >> 14)
    let end = Int((ipa + bytes) >> 14)
    for p in first..<end {
      let table = subtree(p >> 11)
      if table <= 0 || words[table * 2048 + p % 2048] & 3 != 3 { return false }
    }
    for p in first..<end { words[subtree(p >> 11) * 2048 + p % 2048] = 0 }
    return true
  }
}

/// A live, copyable stage-two translation view over one AArch64 table arena.
/// The view owns neither the arena nor the table builder: the caller keeps
/// both pinned and serialized exactly as it already must for the hardware
/// walker. Every lookup walks the published memory again, so a detach or a
/// changed leaf is visible after the composition's invalidation rather than
/// being cached here.
public struct ArmNestedStageTwoView: NestedStageTwoSpace {
  public let rootPA: UInt64
  private let tableWords: UnsafePointer<UInt64>
  private let frameCount: Int

  init(rootPA: UInt64, tableWords: UnsafePointer<UInt64>, frameCount: Int) {
    self.rootPA = rootPA
    self.tableWords = tableWords
    self.frameCount = frameCount
  }

  private func tableFrame(_ descriptor: UInt64) -> Int {
    if descriptor == 0 { return 0 }
    let pageSize = ArmStageTwo.pageSize
    guard descriptor % pageSize == 3 else { return -1 }
    let address = descriptor - 3
    guard address >= rootPA + pageSize,
      address < rootPA + UInt64(frameCount) * pageSize
    else { return -1 }
    return Int((address - rootPA) / pageSize)
  }

  private func leafDescriptor(_ intermediateAddress: UInt64) -> UInt64? {
    guard intermediateAddress < ArmStageTwo.ipaLimit else { return nil }
    let page = intermediateAddress / ArmStageTwo.pageSize
    let table = tableFrame(tableWords[Int(page >> 11)])
    guard table > 0 else { return nil }
    let value = tableWords[table * 2048 + Int(page & 2047)]
    return value == 0 ? nil : value
  }

  /// Decode the exact leaf shape the builder publishes. Bits outside the
  /// normal-WB, inner-shareable, accessed leaf encoding are corruption rather
  /// than a different mapping: this stage-two format admits no block leaves,
  /// write-only HAP encoding, read-write-execute leaf or hardware-updated
  /// dirty state.
  private func leafTranslation(_ descriptor: UInt64) -> (
    physicalAddress: UInt64, permissions: NestedPermissions
  )? {
    let xn = UInt64(1) << 54
    let outputMask = ArmStageTwo.outputLimit - 1
    guard descriptor & 3 == 3,
      descriptor & ~(outputMask | xn) == 0,
      descriptor & 0x3000 == 0
    else { return nil }
    let low = descriptor & 0xfff
    let access = low & 0xc0
    guard low & ~UInt64(0xc0) == 0x73f,
      access == 0x40 || access == 0xc0,
      access != 0xc0 || descriptor & xn != 0
    else { return nil }
    let physical = descriptor & outputMask & ~(ArmStageTwo.pageSize - 1)
    var permissions: NestedPermissions = []
    if access & 0x40 != 0 { permissions.insert(.read) }
    if access & 0x80 != 0 { permissions.insert(.write) }
    if descriptor & xn == 0 { permissions.insert(.execute) }
    return (physical, permissions)
  }

  /// Translate one intermediate-physical byte address through the same leaf
  /// format the hardware walker consumes. Corrupt table contents fail closed
  /// as missing, matching the builder's read-back contract: nothing outside
  /// the private serialized lane may publish them in a well-formed table.
  public func translate(
    intermediateAddress: UInt64,
    operation: NestedMemoryOperation
  ) -> NestedStageTwoOutcome {
    guard let leaf = leafDescriptor(intermediateAddress),
      let translated = leafTranslation(leaf)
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
      hostAddress: translated.physicalAddress + intermediateAddress % ArmStageTwo.pageSize,
      permissions: translated.permissions)
  }
}

extension ArmStageTwo {
  /// Make a copyable live view for the nested engine. The arena has the same
  /// owner and lifetime as the tables themselves; copying the view copies no
  /// translation, only where the published table memory is.
  public func makeNestedStageTwoView() -> ArmNestedStageTwoView {
    ArmNestedStageTwoView(
      rootPA: rootPA, tableWords: words.baseAddress!, frameCount: pages)
  }
}
