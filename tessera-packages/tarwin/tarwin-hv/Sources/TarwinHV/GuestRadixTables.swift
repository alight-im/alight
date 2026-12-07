import TarwinHVNested

// §23 normal RAM and §23.5 non-executable device MMIO, 4 KiB leaves, no
// large pages or A/D logging. Guest rights are read (1) with write (2),
// execute (4) or both for RAM; device apertures never carry execute. RV64
// Sv48x4 uses PBMT=IO when Svpbmt evidence was supplied and otherwise the
// aperture's physical memory attributes; AMD NPT uses the nested PAT UC
// encoding; Intel EPT uses its architectural UC memory type.
public enum GuestRadixFormat {
  case sv48x4, npt, ept

  var rootFrames: Int { self == .sv48x4 ? 4 : 1 }
  public var ipaLimit: UInt64 { 1 << (self == .sv48x4 ? 50 : 48) }

  func branch(_ pa: UInt64) -> UInt64 {
    self == .sv48x4 ? (pa >> 2) | 1 : pa | 7
  }
  fileprivate func leaf(_ pa: UInt64, _ rights: UInt64, device: Bool, svpbmt: Bool) -> UInt64 {
    switch self {
    case .sv48x4:
      // G-stage accesses are checked as U-mode. Set A/D in software. Where
      // Svpbmt exists, device MMIO selects its IO override; without the
      // extension bits 62:61 are reserved and the physical aperture's PMA is
      // the architectural memory type.
      let pbmt: UInt64 = device && svpbmt ? 2 << 61 : 0
      return (pa >> 2) | 0x51 | (rights << 1) | (rights & 2 != 0 ? 0x80 : 0) | pbmt
    case .npt:
      // NPT carries the same 4 KiB PAT-index bits as ordinary x64 paging.
      // Index three is the reset architectural UC entry; device MMIO uses it.
      let cache: UInt64 = device ? 0x18 : 0
      return pa | 5 | (rights & 2) | (rights & 4 != 0 ? 0 : (1 << 63)) | cache
    case .ept:
      // EPT bits [5:3] are the memory type directly: UC zero for MMIO, WB
      // six for guest RAM.
      return pa | rights | (device ? 0 : 6 << 3)
    }
  }

  /// Whether one published leaf is in the device-memory class. Without
  /// Svpbmt, an Sv48x4 device aperture relies on its physical memory
  /// attributes and is intentionally indistinguishable at the leaf; write
  /// tracking is a RAM operation and never depends on distinguishing it.
  func isDeviceLeaf(_ descriptor: UInt64, svpbmt: Bool) -> Bool {
    switch self {
    case .sv48x4: return svpbmt && descriptor >> 61 & 3 == 2
    case .npt: return descriptor & 0x18 == 0x18
    case .ept: return descriptor & (7 << 3) == 0
    }
  }
}

public struct GuestRadixTables: ~Copyable {
  public let format: GuestRadixFormat
  public let rootPA: UInt64
  /// Machine evidence for Svpbmt on rv64. It is ignored by x64 formats.
  public let svpbmt: Bool
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let capacity: Int
  private var next: Int

  // Caller owns the contiguous coherent arena (PA == physicalBase), kept
  // private/pinned until every vCPU is stopped and all translations retired.
  // Root and all initially empty lower tables are zeroed before publication.
  @unsafe public init?(
    format: GuestRadixFormat, arena: UnsafeMutableBufferPointer<UInt64>,
    physicalBase: UInt64, svpbmt: Bool = false
  ) {
    let frames = arena.count / 512
    guard arena.baseAddress != nil, arena.count % 512 == 0,
      frames >= format.rootFrames + 3, frames <= 65536,
      physicalBase % UInt64(4096 * format.rootFrames) == 0, physicalBase < 1 << 48,
      UInt64(frames) << 12 <= (1 << 48) - physicalBase
    else { return nil }
    self.format = format
    rootPA = physicalBase
    self.svpbmt = svpbmt
    capacity = frames
    next = format.rootFrames
    words = arena
    for i in arena.indices { words[i] = 0 }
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
      pa < rootPA + UInt64(next * 4096)
    else { return -1 }
    return Int((pa - rootPA) >> 12)
  }

  private func valid(_ base: UInt64, _ count: UInt64, _ limit: UInt64) -> Bool {
    count != 0 && (base | count) & 0xfff == 0 && base < limit && count <= limit - base
  }

  // Hold the VM writer lock and stop all walkers. Install is all-or-nothing;
  // preflight counts each missing prefix once in ascending page order.
  /// Install one contiguous pinned RAM extent. The pin owner supplies the
  /// physical base; callers cannot choose host memory through the hypervisor
  /// interface itself. Rights use Tarwin's read/write/execute bit shape, with
  /// read/write/execute admitted because stage two is not the guest W^X policy.
  public mutating func install(ipa: UInt64, bytes: UInt64, pinnedPA: UInt64, permissions: UInt64)
    -> Bool
  {
    installImpl(ipa: ipa, bytes: bytes, pinnedPA: pinnedPA, permissions: permissions, device: false)
  }

  private mutating func installImpl(
    ipa: UInt64, bytes: UInt64, pinnedPA: UInt64, permissions: UInt64,
    device: Bool
  ) -> Bool {
    guard valid(ipa, bytes, format.ipaLimit), valid(pinnedPA, bytes, 1 << 48),
      permissions == 1 || permissions == 3 || permissions == 5 || permissions == 7,
      !device || permissions == 1 || permissions == 3,
      pinnedPA + bytes <= rootPA || pinnedPA >= rootPA + UInt64(capacity * 4096)
    else { return false }
    let end = ipa + bytes
    var need = 0
    var g = ipa
    while g < end {
      var table = 0
      var missing = false
      for depth in 0..<3 {
        if !missing {
          table = child(words[slot(g, depth, table)])
          if table < 0 { return false }
          missing = table == 0
        }
        if missing && (g == ipa || (g >> (39 - depth * 9)) != ((g - 4096) >> (39 - depth * 9))) {
          need += 1
          if need > capacity - next { return false }
        }
      }
      if !missing && words[slot(g, 3, table)] != 0 { return false }
      g += 4096
    }
    g = ipa
    while g < end {
      var table = 0
      for depth in 0..<3 {
        let i = slot(g, depth, table)
        table = child(words[i])
        if table == 0 {
          table = next
          next += 1
          words[i] = format.branch(rootPA + UInt64(table * 4096))
        }
      }
      words[slot(g, 3, table)] = format.leaf(
        pinnedPA + (g - ipa), permissions, device: device, svpbmt: svpbmt)
      g += 4096
    }
    return true
  }


  /// Install one assigned-device MMIO aperture. Device execution is refused
  /// architecturally rather than merely in policy, because no supported
  /// stage-two format defines MMIO instruction fetch as a normal-RAM-like
  /// operation. The device physical address must still be the isolated
  /// aperture supplied by device assignment; these tables cannot prove that
  /// machine ownership by themselves.
  public mutating func installDevice(
    ipa: UInt64, bytes: UInt64, devicePA: UInt64, permissions: UInt64
  ) -> Bool {
    guard permissions == 1 || permissions == 3 else { return false }
    return installImpl(ipa: ipa, bytes: bytes, pinnedPA: devicePA, permissions: permissions, device: true)
  }

  /// Read the published leaf for one guest-physical page back through the
  /// walk, for composition audit and invalidation decisions. nil when the
  /// page is unmapped or the path is corrupt; corrupt is indistinguishable
  /// from unmapped here because the builder never publishes either.
  public func leaf(_ ipa: UInt64) -> UInt64? {
    guard ipa % 4096 == 0, ipa < format.ipaLimit else { return nil }
    var table = 0
    for depth in 0..<3 {
      table = child(words[slot(ipa, depth, table)])
      guard table > 0 else { return nil }
    }
    let value = words[slot(ipa, 3, table)]
    return value == 0 ? nil : value
  }

  private func installedTranslation(_ ipa: UInt64) -> (physical: UInt64, permissions: UInt64)? {
    guard let descriptor = leaf(ipa),
      let translated = format.nestedLeafTranslation(descriptor)
    else { return nil }
    var permissions: UInt64 = 0
    if translated.permissions.contains(.read) { permissions |= 1 }
    if translated.permissions.contains(.write) { permissions |= 2 }
    if translated.permissions.contains(.execute) { permissions |= 4 }
    guard permissions == 1 || permissions == 3 || permissions == 5 || permissions == 7
    else { return nil }
    return (translated.physicalAddress, permissions)
  }

  /// Change exactly one page inside a contiguous pinned extent. On these
  /// formats the extent pin is the pinned physical base, so the difference
  /// between `ipa` and `extentStart` selects the backing frame. The caller
  /// serializes the VM lane and stops walkers. The method proves the old leaf
  /// belongs to that backing before editing, detaches only the selected leaf,
  /// invalidates before and after installation and attempts to reinstall the
  /// old permission if a middle step fails. False is fail-closed because
  /// invalidation or rollback evidence may be incomplete.
  public mutating func changePinnedPagePermissions(
    extentStart: UInt64, ipa: UInt64, pinnedExtentBase: UInt64, permissions: UInt64,
    invalidate: (UInt64, UInt64) -> Bool
  ) -> Bool {
    guard ipa & 0xfff == 0, extentStart & 0xfff == 0,
      ipa >= extentStart,
      permissions == 1 || permissions == 3 || permissions == 5 || permissions == 7
    else { return false }
    let offset = ipa - extentStart
    guard pinnedExtentBase <= UInt64.max - offset else { return false }
    let pinnedPA = pinnedExtentBase + offset
    guard valid(ipa, 4096, format.ipaLimit), valid(pinnedPA, 4096, 1 << 48),
      let old = installedTranslation(ipa), old.physical == pinnedPA
    else { return false }
    guard old.permissions != permissions else { return true }
    let deviceLeaf = leaf(ipa).map { format.isDeviceLeaf($0, svpbmt: svpbmt) } ?? false

    guard detach(ipa: ipa, bytes: 4096) else { return false }
    if !invalidate(ipa, 4096) {
      _ = installImpl(
        ipa: ipa, bytes: 4096, pinnedPA: pinnedPA, permissions: old.permissions, device: deviceLeaf)
      _ = invalidate(ipa, 4096)
      return false
    }
    guard installImpl(
      ipa: ipa, bytes: 4096, pinnedPA: pinnedPA, permissions: permissions, device: deviceLeaf)
    else {
      _ = installImpl(
        ipa: ipa, bytes: 4096, pinnedPA: pinnedPA, permissions: old.permissions, device: deviceLeaf)
      _ = invalidate(ipa, 4096)
      return false
    }
    return invalidate(ipa, 4096)
  }

  // No branch pages are recycled while walkers/TLBs can refer to the root.
  // Use the extent lifecycle to invalidate before returning a backing page.
  public mutating func detach(ipa: UInt64, bytes: UInt64) -> Bool {
    guard valid(ipa, bytes, format.ipaLimit) else { return false }
    for commit in 0...1 {
      var g = ipa
      while g < ipa + bytes {
        var table = 0
        for depth in 0..<3 {
          table = child(words[slot(g, depth, table)])
          if table <= 0 { return false }
        }
        let leaf = slot(g, 3, table)
        if words[leaf] == 0 { return false }
        if commit == 1 { words[leaf] = 0 }
        g += 4096
      }
    }
    return true
  }
}

extension GuestRadixTables {
  /// Make a copyable live view for the nested engine. The arena has the same
  /// owner and lifetime as the tables themselves; copying the view copies no
  /// translation, only where the published table memory is.
  public func makeNestedStageTwoView() -> GuestRadixStageTwoView {
    GuestRadixStageTwoView(
      format: format, rootPA: rootPA, tableWords: words.baseAddress!, frameCount: capacity)
  }
}
