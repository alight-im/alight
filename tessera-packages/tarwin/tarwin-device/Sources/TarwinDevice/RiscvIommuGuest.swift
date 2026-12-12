/// RISC-V IOMMU second-stage translation for guests (Tarwin.md §19.4, the
/// device-assignment half a virtual machine monitor composes). A guest
/// domain is the host-owned G-stage table set of exactly one virtual
/// machine: input addresses are guest-physical addresses, the first stage
/// is architecturally Bare, so a device programmed by the guest with
/// guest-physical addresses reaches only the frames the host pinned into
/// the machine's tables. The hypervisor never writes these tables and the
/// kernel never walks guest-controlled memory: every structure the unit
/// reads is pinned, exclusively owned host memory, exactly as for the
/// first-stage domains.

/// The second-stage scheme of one virtual machine. Sv32x4 is
/// unrepresentable: this kernel composition is 64-bit little-endian, so
/// the unit's GXL control is never set and the 32-bit schemes do not
/// exist for it.
public enum RiscvIommuGuestMode: Equatable, Sendable {
  case sv39x4, sv48x4, sv57x4
  /// iohgatp MODE encoding.
  var encoding: UInt64 {
    switch self {
    case .sv39x4: 8
    case .sv48x4: 9
    case .sv57x4: 10
    }
  }
  /// Walk depth of the G-stage tables.
  var levels: UInt8 {
    switch self {
    case .sv39x4: 3
    case .sv48x4: 4
    case .sv57x4: 5
    }
  }
  /// Guest-physical input width in bits: 41, 50 or 59.
  public var inputBits: UInt8 {
    switch self {
    case .sv39x4: 41
    case .sv48x4: 50
    case .sv57x4: 59
    }
  }
  func supported(by unit: RiscvIommuUnit) -> Bool {
    switch self {
    case .sv39x4: unit.sv39x4
    case .sv48x4: unit.sv48x4
    case .sv57x4: unit.sv57x4
    }
  }
}

/// The flat MSI page-table configuration of one virtual machine. Writes a
/// device makes to a guest-physical page matching `pattern` in every bit
/// position `mask` leaves clear are recognized as writes to one of the
/// machine's virtual interrupt files; the index of the table entry is the
/// address bits under `mask`, packed in order. `table` is one pinned,
/// exclusively owned zeroed page of the unit's structure memory: at most
/// eight variable bits, hence at most 256 entries of sixteen bytes, exactly
/// one page. The kernel writes entries and the unit reads them; the memory
/// is never the guest's. Mask and pattern bits above the unit's
/// guest-physical width are architectural reserved-zero evidence and
/// refuse construction rather than being silently ignored.
public struct RiscvIommuGuestMsi: Equatable, Sendable {
  public let mask: UInt64, pattern: UInt64, table: UInt64

  public init?(mask: UInt64, pattern: UInt64, table: UInt64, unit: RiscvIommuUnit) {
    // The width the recognition compares against is the widest x4 scheme
    // the unit implements, falling back to its physical width.
    let guestWidth: UInt64 =
      unit.sv57x4 ? 59 : unit.sv48x4 ? 50 : unit.sv39x4 ? 41 : unit.sv32x4 ? 34 : UInt64(unit.physicalBits)
    let indexBits = guestWidth > 12 ? guestWidth - 12 : 0
    let wide = indexBits >= 64 ? UInt64(0) : ~((UInt64(1) << indexBits) - 1)
    guard mask & wide == 0, pattern & wide == 0,
      mask.nonzeroBitCount <= 8, table != 0, table & 4095 == 0, unit.page(table)
    else { return nil }
    self.mask = mask
    self.pattern = pattern
    self.table = table
  }
  /// One interrupt-file index of the table, in range.
  public func admits(_ file: UInt32) -> Bool {
    file >> mask.nonzeroBitCount == 0
  }
  /// The guest-physical page a write to which is recognized as a write to
  /// interrupt file `file`: the fixed positions of the pattern with the
  /// file's bits spread back through the masked positions in order. This
  /// is the exact untranslated MSI address the architectural invalidation
  /// of one changed entry names.
  public func address(of file: UInt32) -> UInt64 {
    var variable = UInt64(file)
    var spread: UInt64 = 0
    var positions = mask
    while positions != 0 {
      let lowest = positions & (0 &- positions)
      if variable & 1 != 0 { spread |= lowest }
      variable >>= 1
      positions &= positions - 1
    }
    return ((pattern & ~mask) | spread) << 12
  }
}

/// One virtual machine's second-stage address space. The root table is
/// caller-supplied because the architecture requires it to be 16 KiB in
/// extent and alignment (the x4 schemes widen the top level by two bits);
/// the composition pins four contiguous aligned pages, zero-filled, for
/// the life of the domain. Every lower level is one ordinary pinned page
/// from the unit's structure memory. `machine` is the guest soft-context
/// ID the unit's translation caches are fenced by; it is nonzero because
/// the kernel never names a machine it cannot quarantine exactly, and it
/// fits the architectural sixteen bits. One GSCID belongs to one virtual
/// machine for as long as any of its devices or translations is live.
public struct RiscvIommuGuestDomain: ~Copyable {
  public let machine: UInt32, mode: RiscvIommuGuestMode, root: UInt64
  /// The machine's MSI recognition and translation when it has assigned
  /// devices that interrupt; nil only on a unit without the extended
  /// device context or where the machine's devices are never granted MSI.
  public let msi: RiscvIommuGuestMsi?
  private let limit: UInt64

  public init?(
    machine: UInt32, mode: RiscvIommuGuestMode, root: UInt64, unit: RiscvIommuUnit,
    msi: RiscvIommuGuestMsi? = nil
  ) {
    // The root is 16 KiB of contiguous zeroed pinned memory; its address
    // alignment is the architectural iohgatp constraint and each of its
    // four pages must be visible to the walker. MSI recognition exists
    // only in the extended device context.
    guard machine != 0, machine >> 16 == 0, mode.supported(by: unit),
      root != 0, root & 16383 == 0,
      unit.page(root), unit.page(root + 4096), unit.page(root + 8192), unit.page(root + 12288),
      msi == nil || unit.extended
    else { return nil }
    self.machine = machine
    self.mode = mode
    self.root = root
    self.msi = msi
    limit = unit.limit
  }

  private func page(_ p: UInt64) -> Bool { RiscvIommuUnit.page(p, limit) }
  private var inputLimit: UInt64 { UInt64(1) << mode.inputBits }

  /// Physical address of the leaf entry covering `gpa`, allocating
  /// intermediate levels when `create` is set. The top level indexes the
  /// 16 KiB root by eleven bits; each lower level is one 4 KiB page
  /// indexed by nine.
  private func leaf<M: RiscvIommuMemory & ~Copyable>(_ gpa: UInt64, create: Bool, memory: inout M)
    -> UInt64?
  {
    guard gpa != 0, gpa & 4095 == 0, gpa < inputLimit else { return nil }
    var level = root
    var shift = UInt32(12 + 9 * (mode.levels - 1))
    var width = UInt32(11)
    while true {
      let slot = level + ((gpa >> shift) & ((1 << width) - 1)) * 8
      if shift == 12 { return slot }
      guard let entry = memory.word(slot) else { return nil }
      if entry == 0 {
        guard create, let fresh = memory.allocatePage(), page(fresh),
          memory.publish(slot, RiscvIommuUnit.number(fresh) | 1)
        else { return nil }
        level = fresh
      } else {
        let next = RiscvIommuUnit.physical(entry)
        guard entry == RiscvIommuUnit.number(next) | 1, page(next) else { return nil }
        level = next
      }
      shift -= 9
      width = 9
    }
  }

  /// What the domain holds at `gpa`, read without changing anything. A
  /// missing table on the way down is a vacant page; an entry of a shape
  /// this domain never writes is damage.
  public func leaf<M: RiscvIommuMemory & ~Copyable>(gpa: UInt64, memory: inout M) -> DmaLeaf {
    guard gpa != 0, gpa & 4095 == 0, gpa < inputLimit else { return .damaged }
    var level = root
    var shift = UInt32(12 + 9 * (mode.levels - 1))
    var width = UInt64((1 << 11) - 1)
    while shift > 12 {
      guard let entry = memory.word(level + ((gpa >> shift) & width) * 8) else { return .damaged }
      if entry == 0 { return .vacant }
      let next = RiscvIommuUnit.physical(entry)
      guard entry == RiscvIommuUnit.number(next) | 1, page(next) else { return .damaged }
      level = next
      shift -= 9
      width = 511
    }
    guard let word = memory.word(level + ((gpa >> 12) & 511) * 8) else { return .damaged }
    if word == 0 { return .vacant }
    let frame = RiscvIommuUnit.physical(word)
    guard page(frame) else { return .damaged }
    if word & 1 == 1 { return .live(frame) }
    return word == RiscvIommuUnit.number(frame) ? .detached(frame) : .damaged
  }

  /// Give the machine's devices access to one pinned host frame at one
  /// guest-physical page. The composition supplies only a frame the
  /// virtual machine is entitled to — ordinarily a frame of the machine's
  /// own memory — pinned for the life of the mapping. Second-stage
  /// translation is always user-privilege evidence, so every leaf carries
  /// the user bit; accessed and dirty are preset because this kernel never
  /// enables the unit's A/D update on a device context it owns. RISC-V
  /// page tables have no write-only encoding, so a device-write mapping is
  /// also device-readable: it is refused unless the caller holds read
  /// authority over the same memory.
  public func mapPage<M: RiscvIommuMemory & ~Copyable>(
    gpa: UInt64, frame: UInt64, access: DmaAccess, memoryReadable: Bool, memory: inout M
  ) -> Bool {
    guard page(frame), access == .deviceRead || memoryReadable,
      let entry = leaf(gpa, create: true, memory: &memory), memory.word(entry) == 0
    else { return false }
    // Valid, readable, user, accessed; writable and dirty unless read-only.
    var bits: UInt64 = 1 | 2 | 1 << 4 | 1 << 6
    if access != .deviceRead { bits |= 4 | 1 << 7 }
    return memory.publish(entry, RiscvIommuUnit.number(frame) | bits)
  }

  /// Stop new walks to the frame. The nonzero invalid leaf keeps the
  /// guest-physical page quarantined through `drainDetached`, the device
  /// address-translation-cache invalidations that must follow it, and
  /// `releaseDetached`.
  public func detach<M: RiscvIommuMemory & ~Copyable>(gpa: UInt64, frame: UInt64, memory: inout M)
    -> Bool
  {
    guard page(frame), let e = leaf(gpa, create: false, memory: &memory),
      let old = memory.word(e), old & 1 == 1, RiscvIommuUnit.physical(old) == frame
    else { return false }
    return memory.publish(e, RiscvIommuUnit.number(frame))
  }

  /// Drain the unit's cached second-stage translation of one detached
  /// guest-physical page. The leaf deliberately remains nonzero: a device
  /// address-translation cache may still hold the guest-physical answer it
  /// received before this invalidation. The caller must complete
  /// `RiscvIommuGuestBinding.invalidateDeviceCachePage` for every binding
  /// of this machine that was offered ATS, after this unit invalidation and
  /// before `releaseDetached`; that order is architectural because a device
  /// invalidated first could refill its cache from the unit's stale entry.
  /// false leaves the quarantine in place for a retry of the same
  /// idempotent batch.
  public func drainDetached<M: RiscvIommuMemory & ~Copyable, R: RiscvIommuRegisters & ~Copyable>(
    gpa: UInt64, frame: UInt64, unit: RiscvIommuUnit, memory: inout M, registers: inout R
  ) -> Bool {
    guard page(frame), let e = leaf(gpa, create: false, memory: &memory),
      memory.word(e) == RiscvIommuUnit.number(frame)
    else { return false }
    return unit.execute(.guestAddress(machine, gpa), nil, registers: &registers, memory: &memory)
  }

  /// Release one detached guest-physical page after `drainDetached` and
  /// the required device-cache invalidations have all completed. Until
  /// this publishes zero the nonzero invalid leaf keeps the page
  /// quarantined against a new mapping.
  public func releaseDetached<M: RiscvIommuMemory & ~Copyable>(
    gpa: UInt64, frame: UInt64, memory: inout M
  ) -> Bool {
    guard page(frame), let e = leaf(gpa, create: false, memory: &memory),
      memory.word(e) == RiscvIommuUnit.number(frame)
    else { return false }
    return memory.publish(e, 0)
  }

  /// Point one of the machine's interrupt files at its real backing page.
  /// `file` is the index inside the table the recognition mask admits;
  /// `hostPage` is the pinned page of the host interrupt controller the
  /// writes must land on. The entry is written in the architectural
  /// basic-translate form: valid, no custom interpretation, upper half
  /// zero. An entry already carrying a page is not silently replaced,
  /// because a live device may have the old translation cached; replacing
  /// one is `removeMsiFile`, the new installation, `invalidateMsiFile`,
  /// and then the per-binding device-cache invalidation in that order.
  /// Returns false on any malformed evidence.
  public func installMsiFile<M: RiscvIommuMemory & ~Copyable>(
    _ file: UInt32, hostPage: UInt64, memory: inout M
  ) -> Bool {
    guard let msi, msi.admits(file), page(hostPage) else { return false }
    let slot = msi.table + UInt64(file) * 16
    guard memory.word(slot) == 0, memory.word(slot + 8) == 0 else { return false }
    // V=1, M=3 (basic translate), PPN of the host page at bit 10.
    return memory.publish(slot, 1 | 3 << 1 | RiscvIommuUnit.number(hostPage))
  }

  /// Clear one interrupt file's translation. New writes to the file fault
  /// against the invalid entry rather than reaching the host page. Cached
  /// unit translations die with `invalidateMsiFile`; every ATS-capable
  /// binding of the machine must then invalidate the same guest-physical
  /// file page before the old backing page may be released.
  public func removeMsiFile<M: RiscvIommuMemory & ~Copyable>(
    _ file: UInt32, memory: inout M
  ) -> Bool {
    guard let msi, msi.admits(file) else { return false }
    let slot = msi.table + UInt64(file) * 16
    guard memory.word(slot) != 0 else { return false }
    return memory.publish(slot, 0)
  }

  /// The exact unit invalidation the architecture requires after one MSI
  /// page-table entry of this machine changed: IOTINVAL.GVMA with the
  /// address operand naming the untranslated MSI interrupt-file page of
  /// that entry, scoped to the machine. When ATS was offered this must be
  /// followed by `RiscvIommuGuestBinding.invalidateDeviceCachePage` at the
  /// same address for every such binding before the old backing page is
  /// released; doing the device first would let it refill from the unit.
  /// false leaves the quarantine in place for a retry of the same
  /// idempotent batch.
  public func invalidateMsiFile<M: RiscvIommuMemory & ~Copyable, R: RiscvIommuRegisters & ~Copyable>(
    _ file: UInt32, unit: RiscvIommuUnit, memory: inout M, registers: inout R
  ) -> Bool {
    guard let msi, msi.admits(file) else { return false }
    return unit.execute(
      .guestAddress(machine, msi.address(of: file)), nil, registers: &registers, memory: &memory)
  }

  /// Install an isolated, blocked device as assigned to this virtual
  /// machine. First-stage translation is architecturally Bare: the guest
  /// programs the device with guest-physical addresses and the only
  /// translation is the host-owned second stage. When ATS is offered it
  /// is always the containment form: T2GPA makes the unit answer
  /// translation requests with guest-physical addresses and translate the
  /// device's own translated traffic through the same G-stage tables, so
  /// a device misusing its cache cannot leave the machine. A unit that
  /// cannot return guest-physical completions is never given an
  /// ATS-capable guest binding. Page requests are refused: a process of
  /// the host never shares its address space with an assigned device, and
  /// the guest's own paging is the virtual machine monitor's evidence,
  /// not this unit's. The device stays unusable until `activate`
  /// succeeds.
  public func bind<M: RiscvIommuMemory & ~Copyable>(
    device: UInt32, ats: Bool, unit: RiscvIommuUnit, memory: inout M
  ) -> RiscvIommuGuestBinding? {
    guard !ats || (unit.ats && unit.t2gpa),
      let entry = unit.context(device, memory: &memory),
      memory.word(entry) == 0, memory.word(entry + 8) == 0, memory.word(entry + 24) == 0
    else { return nil }
    // An extended-format context carries the MSI half after the base
    // context; a guest binding without MSI page tables leaves it zero,
    // which is the architectural Off every MSI recognition requires.
    if unit.extended {
      guard memory.word(entry + 32) == 0, memory.word(entry + 40) == 0,
        memory.word(entry + 48) == 0
      else { return nil }
    }
    // tc: valid, EN_ATS/T2GPA as offered; DTF clear so device faults are
    // reported; little-endian structures, 64-bit schemes, no A/D updates
    // and no process directory. iohgatp: mode, machine and the aligned
    // root. ta and fsc are zero: no PSCID applies to a Bare first stage
    // and the first-stage context itself is Bare.
    let control: UInt64 = 1 | (ats ? 2 | 1 << 3 : 0)
    let guest: UInt64 = mode.encoding << 60 | UInt64(machine) << 44 | root >> 12
    if let msi {
      // Flat MSI recognition: table root, index mask and match pattern,
      // all three before the context is valid. Mode 1 is the
      // architectural flat page table.
      // msiptp is a configuration pointer, not a PTE: its PPN occupies
      // bits 0...43 and has no ten-bit PTE permission shift.
      let root: UInt64 = 1 << 60 | msi.table >> 12
      guard memory.publish(entry + 48, msi.pattern), memory.publish(entry + 40, msi.mask),
        memory.publish(entry + 32, root)
      else { return nil }
    }
    guard memory.publish(entry + 24, 0), memory.publish(entry + 16, 0),
      memory.publish(entry + 8, guest), memory.publish(entry, control)
    else { return nil }
    return RiscvIommuGuestBinding(
      device: device, entry: entry, control: control, guest: guest, machine: machine, ats: ats,
      interrupts: msi != nil)
  }
}

/// The assigned-device half of a guest binding. Retirement is the same
/// resumable sequence as a host binding with the machine's GSCID in the
/// place of the domain's address-space ID: context invalidated, every
/// cached second-stage translation of the machine invalidated, the
/// device's whole cache when ATS was offered, and only then the context
/// released. Keep the device and the machine's GSCID quarantined on
/// failure; retry under the same unit lock.
public struct RiscvIommuGuestBinding: ~Copyable {
  public let device: UInt32
  private let entry: UInt64, control: UInt64, guest: UInt64, machine: UInt32, ats: Bool
  private let interrupts: Bool
  private enum Phase { case installed, bound, configuration, translations, device, release, retired }
  private var phase: Phase = .installed
  fileprivate init(
    device: UInt32, entry: UInt64, control: UInt64, guest: UInt64, machine: UInt32, ats: Bool,
    interrupts: Bool
  ) {
    self.device = device
    self.entry = entry
    self.control = control
    self.guest = guest
    self.machine = machine
    self.ats = ats
    self.interrupts = interrupts
  }
  /// Invalidate this device's cached copy of one guest-physical page after
  /// the unit's matching second-stage invalidation and before the page's
  /// slot is released. A binding never offered ATS has no device cache to
  /// drain and reports true without queueing a command. The device's answer
  /// is the completion evidence; false leaves the page quarantined for a
  /// retry of the same idempotent invalidation.
  public func invalidateDeviceCachePage<
    M: RiscvIommuMemory & ~Copyable, R: RiscvIommuRegisters & ~Copyable
  >(
    gpa: UInt64, unit: RiscvIommuUnit, memory: inout M, registers: inout R
  ) -> Bool {
    guard ats else { return true }
    return unit.invalidateDeviceCache(
      device: device, address: gpa, span: 0, registers: &registers, memory: &memory)
  }

  /// The unit has observed the new context. Only then may the device's
  /// bus mastering be enabled toward the guest.
  public mutating func activate<M: RiscvIommuMemory & ~Copyable, R: RiscvIommuRegisters & ~Copyable>(
    unit: RiscvIommuUnit, memory: inout M, registers: inout R
  ) -> Bool {
    if phase == .bound { return true }
    guard phase == .installed, memory.word(entry) == control,
      unit.execute(.device(device), nil, registers: &registers, memory: &memory)
    else { return false }
    phase = .bound
    return true
  }
  public mutating func retire<M: RiscvIommuMemory & ~Copyable, R: RiscvIommuRegisters & ~Copyable>(
    deviceStoppedAndDrained: Bool, unit: RiscvIommuUnit, memory: inout M, registers: inout R
  ) -> Bool {
    guard deviceStoppedAndDrained else { return false }
    if phase == .installed || phase == .bound {
      guard memory.word(entry) == control, memory.word(entry + 8) == guest,
        memory.publish(entry, 0)
      else { return false }
      phase = .configuration
    }
    if phase == .configuration {
      guard unit.execute(.device(device), nil, registers: &registers, memory: &memory) else {
        return false
      }
      phase = .translations
    }
    if phase == .translations {
      // The architectural context-change sequence invalidates guest
      // first-stage/combined translation entries before the second-stage
      // entries of the same machine, all in the batch whose fence proves
      // completion.
      guard
        unit.execute(
          .guestFirstStageTranslations(machine), .guestTranslations(machine),
          registers: &registers, memory: &memory)
      else { return false }
      phase = ats ? .device : .release
    }
    if phase == .device {
      guard
        unit.invalidateDeviceCache(
          device: device, address: 0, span: 52, registers: &registers, memory: &memory)
      else { return false }
      phase = .release
    }
    if phase == .release {
      // The MSI half dies with the context: the table root, mask and
      // pattern this binding published are cleared first so a failed
      // batch retries the same idempotent sequence, and the iohgatp word
      // is the last write so the slot returns exactly to the vacant
      // evidence `bind` demands only when every word is back at zero.
      guard memory.word(entry) == 0, memory.word(entry + 8) == guest else { return false }
      if interrupts {
        guard memory.publish(entry + 48, 0), memory.publish(entry + 40, 0),
          memory.publish(entry + 32, 0)
        else { return false }
      }
      guard memory.publish(entry + 8, 0) else { return false }
      phase = .retired
    }
    return true
  }
}
