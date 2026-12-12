/// Kernel-private RISC-V IOMMU structure memory: directory tables, queues
/// and translation tables. Every page is pinned, exclusively owned and
/// zero-filled before allocation returns. publish stores one aligned
/// little-endian word atomically and makes it visible to the unit before
/// return.
public protocol RiscvIommuMemory: ~Copyable {
  mutating func allocatePage() -> UInt64?
  mutating func word(_ physical: UInt64) -> UInt64?
  mutating func publish(_ physical: UInt64, _ value: UInt64) -> Bool
}
/// Ordered uncached register access. expired is relative to a platform
/// monotonic deadline, not the number of poll iterations.
public protocol RiscvIommuRegisters: ~Copyable {
  mutating func read32(_ offset: UInt32) -> UInt32
  mutating func read64(_ offset: UInt32) -> UInt64
  mutating func write32(_ offset: UInt32, _ value: UInt32)
  mutating func write64(_ offset: UInt32, _ value: UInt64)
  mutating func expired() -> Bool
}

struct RiscvIommuCommand {
  let low: UInt64, high: UInt64
  /// Completes after every earlier command, including a device's answer to
  /// an ATS invalidation, and after earlier reads and writes have drained.
  static let fence = RiscvIommuCommand(low: 2 | 1 << 12 | 1 << 13, high: 0)
  static let allDevices = RiscvIommuCommand(low: 3, high: 0)
  static let allTranslations = RiscvIommuCommand(low: 1, high: 0)
  static let allGuestTranslations = RiscvIommuCommand(low: 1 | 1 << 7, high: 0)
  static func device(_ id: UInt32) -> RiscvIommuCommand {
    RiscvIommuCommand(low: 3 | 1 << 33 | UInt64(id) << 40, high: 0)
  }
  static func process(_ id: UInt32, _ process: UInt32) -> RiscvIommuCommand {
    RiscvIommuCommand(low: 3 | 1 << 7 | UInt64(process) << 12 | 1 << 33 | UInt64(id) << 40, high: 0)
  }
  static func addressSpace(_ space: UInt32) -> RiscvIommuCommand {
    RiscvIommuCommand(low: 1 | UInt64(space) << 12 | 1 << 32, high: 0)
  }
  static func address(_ space: UInt32, _ address: UInt64) -> RiscvIommuCommand {
    RiscvIommuCommand(
      low: 1 | 1 << 10 | UInt64(space) << 12 | 1 << 32, high: (address >> 12) << 10)
  }
  static func deviceCache(_ id: UInt32, _ process: UInt32?, _ address: UInt64, _ span: UInt8)
    -> RiscvIommuCommand
  {
    var payload = address
    if span >= 52 {
      payload = 0x7fff_ffff_ffff_f000 | 1 << 11
    } else if span > 0 {
      payload |= ((UInt64(1) << (12 + span)) - 1) & ~UInt64(4095) | 1 << 11
    }
    var low: UInt64 = 4 | UInt64(id & 0xffff) << 40 | UInt64(id >> 16) << 56
    if id >> 16 != 0 { low |= 1 << 33 }
    if let process { low |= UInt64(process) << 12 | 1 << 32 }
    return RiscvIommuCommand(low: low, high: payload)
  }
  /// Every cached first-stage translation associated with one virtual
  /// machine, IOTINVAL.VMA with the GV operand and neither address nor
  /// process operands. Even when the installed first stage is Bare, the
  /// architectural device-context change sequence invalidates these entries
  /// before the second-stage entries because an implementation may cache
  /// combined translations rather than the two stages separately.
  static func guestFirstStageTranslations(_ machine: UInt32) -> RiscvIommuCommand {
    RiscvIommuCommand(low: 1 | 1 << 33 | UInt64(machine) << 44, high: 0)
  }
  /// Every cached second-stage (guest) translation of one virtual machine,
  /// IOTINVAL.GVMA with the GV operand and no address operand.
  static func guestTranslations(_ machine: UInt32) -> RiscvIommuCommand {
    RiscvIommuCommand(low: 1 | 1 << 7 | 1 << 33 | UInt64(machine) << 44, high: 0)
  }
  /// The cached second-stage translation of one guest-physical page of one
  /// virtual machine, IOTINVAL.GVMA with the GV and AV operands.
  static func guestAddress(_ machine: UInt32, _ address: UInt64) -> RiscvIommuCommand {
    RiscvIommuCommand(
      low: 1 | 1 << 7 | 1 << 10 | 1 << 33 | UInt64(machine) << 44, high: (address >> 12) << 10)
  }
  /// The exact ATS.PRGR command for one page-request group. The payload's
  /// upper sixteen bits are architecturally zero in the command; the unit,
  /// not software, forms the device-visible message body and routing.
  static func pageResponse(_ id: UInt32, _ process: UInt32?, _ group: UInt16, _ status: UInt64)
    -> RiscvIommuCommand
  {
    var low: UInt64 = 4 | 1 << 7 | UInt64(id & 0xffff) << 40 | UInt64(id >> 16) << 56
    if id >> 16 != 0 { low |= 1 << 33 }
    if let process { low |= UInt64(process) << 12 | 1 << 32 }
    return RiscvIommuCommand(
      low: low, high: UInt64(group) << 32 | (status & 0xf) << 44)
  }
}

/// Why a device transaction was terminated. Only `outsideDomain` and
/// `unassigned` describe device behaviour; `integrity` means the unit could
/// not use its own structures and is never attributed to a driver.
public enum RiscvIommuFaultKind: Equatable, Sendable {
  case outsideDomain
  case unassigned
  case integrity
}
public struct RiscvIommuFault: Equatable, Sendable {
  public let kind: RiscvIommuFaultKind
  /// Architectural cause, for diagnostics only.
  public let cause: UInt16
  public let device: UInt32
  public let process: UInt32?
  /// Input address and direction; meaningful for `outsideDomain` only.
  public let address: UInt64
  public let write: Bool
}
public enum RiscvIommuFaultPoll: Equatable, Sendable {
  case empty
  /// lost: the unit dropped at least one record because the queue was
  /// full. Treat every device as suspect.
  case fault(RiscvIommuFault, lost: Bool)
  case lost
  /// Impossible queue state or unreadable memory. Nothing was consumed.
  case invalid
}

/// One RISC-V IOMMU with first-stage Sv39 translation and software-owned
/// little-endian structures. The caller serializes all use under the unit
/// lock. Neither the unit nor any device is ever put in pass-through.
public struct RiscvIommuUnit {
  public let deviceBits: UInt8, processBits: UInt8, physicalBits: UInt8
  public let sv48: Bool, sv57: Bool, ats: Bool
  /// Second-stage translation schemes for guests (capabilities bits 16...19)
  /// and whether ATS translation completions may carry guest-physical
  /// addresses (bit 26), the containment ATS of an assigned device needs.
  public let sv32x4: Bool, sv39x4: Bool, sv48x4: Bool, sv57x4: Bool, t2gpa: Bool
  /// The unit can signal its queue interrupts as message writes the kernel
  /// routes (capabilities IGS of MSI or both); wire-signaled-only units
  /// leave interrupt routing to the platform's composition evidence.
  public let msiInterrupts: Bool
  let extended: Bool, guests: Bool
  let processModes: UInt8
  let directory: UInt64, levels: UInt8
  let commands: UInt64, faults: UInt64, pageRequests: UInt64
  static let commandSlots: UInt32 = 256, faultSlots: UInt32 = 128
  static let pageRequestSlots: UInt32 = 256
  enum Reg {
    static let capabilities: UInt32 = 0x00, featureControl: UInt32 = 0x08, directory: UInt32 = 0x10
    static let commandBase: UInt32 = 0x18, commandHead: UInt32 = 0x20, commandTail: UInt32 = 0x24
    static let faultBase: UInt32 = 0x28, faultHead: UInt32 = 0x30, faultTail: UInt32 = 0x34
    static let pageRequestBase: UInt32 = 0x38, pageRequestHead: UInt32 = 0x40
    static let pageRequestTail: UInt32 = 0x44
    static let commandControl: UInt32 = 0x48, faultControl: UInt32 = 0x4c, pageRequestControl: UInt32 = 0x50
    static let interruptPending: UInt32 = 0x54, causeVector: UInt32 = 0x2f8, msiTable: UInt32 = 0x300
    // The architectural register file continues through the sixteen-entry
    // MSI configuration table at 0x300...0x3ff.
    static let extent: UInt32 = 0x400
  }
  static let commandErrors: UInt32 = 1 << 8 | 1 << 9 | 1 << 10

  /// deviceBits is the device-ID width the trusted platform routes (for
  /// example 16 for one PCI segment).
  public init?<R: RiscvIommuRegisters & ~Copyable, M: RiscvIommuMemory & ~Copyable>(
    registerBytes: UInt32, deviceBits: UInt8, registers r: inout R, memory: inout M
  ) {
    guard registerBytes >= Reg.extent, deviceBits > 0, deviceBits <= 24 else { return nil }
    let cap = r.read64(Reg.capabilities)
    let control = r.read32(Reg.featureControl)
    guard cap != .max, control != .max else { return nil }
    let physical = UInt8((cap >> 32) & 63)
    let interruptGeneration = UInt8((cap >> 28) & 3)
    // Version 1 and Sv39 first stage are mandatory for this composition.
    // A big-endian-only unit can never carry the little-endian structures
    // the kernel publishes; one configurable endianness is selected during
    // cold start while the unit is still off. Interrupt generation value 3
    // is architectural reserved evidence, not a MSI-capable unit.
    guard cap & 0xf0 == 0x10, cap & (1 << 9) != 0, interruptGeneration != 3,
      control & 1 == 0 || cap & (1 << 27) != 0, (32...56).contains(physical)
    else { return nil }
    let extended = cap & (1 << 22) != 0
    let leaf: UInt8 = extended ? 6 : 7
    let levels: UInt8 = deviceBits <= leaf ? 1 : deviceBits <= leaf + 9 ? 2 : 3
    let limit = (UInt64(1) << physical) - 1
    let wantsPageRequests = cap & (1 << 25) != 0
    guard let directory = memory.allocatePage(), Self.page(directory, limit),
      let commands = memory.allocatePage(), Self.page(commands, limit),
      let faults = memory.allocatePage(), Self.page(faults, limit),
      directory != commands, directory != faults, commands != faults
    else { return nil }
    let pageRequests: UInt64
    if wantsPageRequests {
      guard let allocated = memory.allocatePage(), Self.page(allocated, limit),
        allocated != directory, allocated != commands, allocated != faults
      else { return nil }
      pageRequests = allocated
    } else {
      pageRequests = 0
    }
    self.deviceBits = deviceBits
    let modes = UInt8((cap >> 38) & 7)
    processModes = modes
    processBits = modes & 4 != 0 ? 20 : modes & 2 != 0 ? 17 : modes & 1 != 0 ? 8 : 0
    physicalBits = physical
    sv48 = cap & (1 << 10) != 0
    sv57 = cap & (1 << 11) != 0
    ats = cap & (1 << 25) != 0
    sv32x4 = cap & (1 << 16) != 0
    sv39x4 = cap & (1 << 17) != 0
    sv48x4 = cap & (1 << 18) != 0
    sv57x4 = cap & (1 << 19) != 0
    t2gpa = cap & (1 << 26) != 0
    msiInterrupts = interruptGeneration == 0 || interruptGeneration == 2
    self.extended = extended
    guests = cap & (0xf << 16) != 0
    self.directory = directory
    self.levels = levels
    self.commands = commands
    self.faults = faults
    self.pageRequests = pageRequests
  }

  /// Whether this unit owns an initialized architectural page-request
  /// queue. ATS-capable units always do; a unit without ATS never exposes
  /// the queue registers to service.
  public var servicesPageRequests: Bool { pageRequests != 0 }
  static func page(_ p: UInt64, _ limit: UInt64) -> Bool {
    p != 0 && p & 4095 == 0 && p <= limit - 4095
  }
  var limit: UInt64 { (UInt64(1) << physicalBits) - 1 }
  func page(_ p: UInt64) -> Bool { Self.page(p, limit) }
  static func number(_ physical: UInt64) -> UInt64 { (physical >> 12) << 10 }
  static func physical(_ entry: UInt64) -> UInt64 { ((entry >> 10) & 0xfff_ffff_ffff) << 12 }

  private func running<R: RiscvIommuRegisters & ~Copyable>(_ offset: UInt32, _ r: inout R) -> Bool {
    while true {
      let value = r.read32(offset)
      if value == .max { return false }
      if value & (1 << 16) != 0 && value & (1 << 17) == 0 { return true }
      if r.expired() { return false }
    }
  }

  /// Cold start only. The unit must be off (every transaction disallowed)
  /// with both queues disabled; a translating or pass-through unit is never
  /// taken over. The device directory is empty, so every transaction stays
  /// disallowed until a domain is bound. On failure keep every device
  /// blocked.
  public func start<R: RiscvIommuRegisters & ~Copyable, M: RiscvIommuMemory & ~Copyable>(
    allDevicesBlocked: Bool, registers r: inout R, memory: inout M
  ) -> Bool {
    let pointer = r.read64(Reg.directory)
    guard allDevicesBlocked, pointer != .max, pointer & 31 == 0,
      r.read32(Reg.commandControl) == 0, r.read32(Reg.faultControl) == 0,
      !servicesPageRequests || r.read32(Reg.pageRequestControl) == 0
    else { return false }
    // Feature control may only change while the unit is off and its queues
    // are disabled, exactly the state proven above. Select little-endian
    // structure access, 64-bit second-stage schemes (GXL clear) and message
    // signaling wherever the unit can signal messages. WPRI and custom bits
    // are written back with the values they already carry; a WARL field that
    // cannot take the required value is evidence the unit cannot run this
    // composition. A wire-signaled-only unit keeps its hardwired WSI bit and
    // leaves interrupt delivery to the platform instead.
    let control = r.read32(Reg.featureControl)
    guard control != .max else { return false }
    let wantedControl = control & ~UInt32(7)
    if wantedControl != control { r.write32(Reg.featureControl, wantedControl) }
    let selectedControl = r.read32(Reg.featureControl)
    guard selectedControl != .max, selectedControl & (1 | 4) == 0,
      !msiInterrupts || selectedControl & 2 == 0
    else { return false }
    let commandBase = Self.number(commands) | 7
    r.write64(Reg.commandBase, commandBase)
    r.write32(Reg.commandTail, 0)
    guard r.read64(Reg.commandBase) == commandBase, r.read32(Reg.commandHead) == 0 else {
      return false
    }
    r.write32(Reg.commandControl, 1)
    guard running(Reg.commandControl, &r) else { return false }
    let faultBase = Self.number(faults) | 6
    r.write64(Reg.faultBase, faultBase)
    r.write32(Reg.faultHead, 0)
    guard r.read64(Reg.faultBase) == faultBase, r.read32(Reg.faultTail) == 0 else { return false }
    r.write32(Reg.faultControl, 1)
    guard running(Reg.faultControl, &r) else { return false }
    if servicesPageRequests {
      // 256 16-byte records occupy exactly one aligned page. Enabling the
      // queue resets its tail and clears memory/overflow evidence; the
      // software-owned head is made exact before the queue can produce.
      let pageRequestBase = Self.number(pageRequests) | 7
      r.write64(Reg.pageRequestBase, pageRequestBase)
      r.write32(Reg.pageRequestHead, 0)
      guard r.read64(Reg.pageRequestBase) == pageRequestBase else { return false }
      r.write32(Reg.pageRequestControl, 1)
      guard running(Reg.pageRequestControl, &r),
        r.read32(Reg.pageRequestHead) == 0, r.read32(Reg.pageRequestTail) == 0
      else { return false }
    }
    let wanted = Self.number(directory) | UInt64(levels) + 1
    r.write64(Reg.directory, wanted)
    while true {
      let now = r.read64(Reg.directory)
      if now == .max { return false }
      if now & 16 == 0 {
        // An unsupported directory depth is not accepted by the unit.
        guard now == wanted else { return false }
        break
      }
      if r.expired() { return false }
    }
    return execute(.allDevices, .allTranslations, registers: &r, memory: &memory)
      && (!guests || execute(.allGuestTranslations, nil, registers: &r, memory: &memory))
  }

  private func put<M: RiscvIommuMemory & ~Copyable>(
    _ command: RiscvIommuCommand, at tail: inout UInt32, memory: inout M
  ) -> Bool {
    let slot = commands + UInt64(tail) * 16
    guard memory.publish(slot, command.low), memory.publish(slot + 8, command.high) else {
      return false
    }
    tail = (tail + 1) % Self.commandSlots
    return true
  }
  /// Acknowledge latched command errors so processing resumes. An illegal
  /// command is replaced by a fence first. The failed batch stays failed.
  private func recover<R: RiscvIommuRegisters & ~Copyable, M: RiscvIommuMemory & ~Copyable>(
    _ latched: UInt32, _ r: inout R, _ memory: inout M
  ) {
    if latched & (1 << 10) != 0 {
      var head = r.read32(Reg.commandHead)
      guard head < Self.commandSlots, put(.fence, at: &head, memory: &memory) else { return }
    }
    r.write32(Reg.commandControl, 1 | latched)
  }
  private func settled<R: RiscvIommuRegisters & ~Copyable, M: RiscvIommuMemory & ~Copyable>(
    _ tail: UInt32, _ r: inout R, _ memory: inout M
  ) -> Bool {
    while true {
      let control = r.read32(Reg.commandControl)
      let head = r.read32(Reg.commandHead)
      guard control != .max, head < Self.commandSlots else { return false }
      if control & Self.commandErrors != 0 {
        recover(control & Self.commandErrors, &r, &memory)
        return false
      }
      if head == tail { return true }
      if r.expired() { return false }
    }
  }
  /// Run up to two commands and a fence to completion. false is uncertain:
  /// the commands may still execute later, so every caller keeps what it
  /// was invalidating quarantined and retries the same idempotent batch.
  func execute<R: RiscvIommuRegisters & ~Copyable, M: RiscvIommuMemory & ~Copyable>(
    _ first: RiscvIommuCommand, _ second: RiscvIommuCommand?, registers r: inout R,
    memory: inout M
  ) -> Bool {
    var tail = r.read32(Reg.commandTail)
    // The serialized owner starts from a drained, error-free queue.
    guard tail < Self.commandSlots, settled(tail, &r, &memory),
      put(first, at: &tail, memory: &memory)
    else { return false }
    if let second { guard put(second, at: &tail, memory: &memory) else { return false } }
    guard put(.fence, at: &tail, memory: &memory) else { return false }
    r.write32(Reg.commandTail, tail)
    return settled(tail, &r, &memory)
  }

  /// Invalidate a device's address translation cache for 2^span pages at an
  /// address aligned to that span (span 52 with address 0 is everything).
  /// A device that does not answer makes this false and the pages stay
  /// quarantined.
  public func invalidateDeviceCache<
    R: RiscvIommuRegisters & ~Copyable, M: RiscvIommuMemory & ~Copyable
  >(
    device: UInt32, process: UInt32? = nil, address: UInt64, span: UInt8, registers r: inout R,
    memory: inout M
  ) -> Bool {
    guard ats, valid(device), span <= 52, address & 4095 == 0, address >> 63 == 0,
      span == 52 ? address == 0 : (address >> 12) & ((UInt64(1) << span) - 1) == 0
    else { return false }
    if let process {
      guard process != 0, process >> processBits == 0 else { return false }
    }
    return execute(
      .deviceCache(device, process, address, span), nil, registers: &r, memory: &memory)
  }

  func valid(_ device: UInt32) -> Bool { device >> deviceBits == 0 }
  /// Physical address of a device's context. Fresh directory pages hold
  /// only invalid entries, so publishing one needs no invalidation.
  func context<M: RiscvIommuMemory & ~Copyable>(_ device: UInt32, memory: inout M) -> UInt64? {
    guard valid(device) else { return nil }
    let leaf: UInt32 = extended ? 6 : 7
    var table = directory
    var level = levels
    while level > 1 {
      let shift = leaf + 9 * UInt32(level - 2)
      let slot = table + UInt64((device >> shift) & 511) * 8
      guard let old = memory.word(slot) else { return nil }
      if old == 0 {
        guard let fresh = memory.allocatePage(), page(fresh),
          memory.publish(slot, Self.number(fresh) | 1)
        else { return nil }
        table = fresh
      } else {
        table = Self.physical(old)
        guard old == Self.number(table) | 1, page(table) else { return nil }
      }
      level -= 1
    }
    return table + UInt64(device & ((1 << leaf) - 1)) * (extended ? 64 : 32)
  }

  /// Consume one fault record. The caller turns `outsideDomain` into the
  /// §19.6 restart of the device's group; this never blocks or allocates.
  public func nextFault<R: RiscvIommuRegisters & ~Copyable, M: RiscvIommuMemory & ~Copyable>(
    registers r: inout R, memory: inout M
  ) -> RiscvIommuFaultPoll {
    let control = r.read32(Reg.faultControl)
    let head = r.read32(Reg.faultHead)
    let tail = r.read32(Reg.faultTail)
    guard control != .max, head < Self.faultSlots, tail < Self.faultSlots else { return .invalid }
    let overflow = control & (1 << 9) != 0
    if head == tail {
      guard overflow else { return .empty }
      r.write32(Reg.faultControl, 1 | 1 << 9)
      return .lost
    }
    let slot = faults + UInt64(head) * 32
    guard let first = memory.word(slot), let iotval = memory.word(slot + 16),
      let iotval2 = memory.word(slot + 24)
    else {
      return .invalid
    }
    let cause = UInt16(first & 0xfff)
    let type = (first >> 34) & 63
    let tagged = first & (1 << 32) != 0 && (first >> 12) & 0xfffff != 0
    let kind: RiscvIommuFaultKind
    switch cause {
    case 12, 13, 15, 260: kind = .outsideDomain
    // An invalid MSI PTE is the assigned device writing an interrupt file
    // the machine does not currently own. The table itself is host memory;
    // load, corruption and misconfiguration causes stay integrity evidence.
    case 262: kind = .outsideDomain
    // A guest page fault is the assigned device reaching a guest-physical
    // address the virtual machine does not own: device behaviour outside
    // its domain, never the host-owned second-stage tables failing.
    case 20, 21, 23: kind = .outsideDomain
    // A device naming a process nothing is bound to. The kernel writes
    // process contexts valid or zero, so on process 0 this is the unit's
    // own structure failing instead.
    case 266 where tagged: kind = .outsideDomain
    case 256, 258: kind = .unassigned
    default: kind = .integrity
    }
    // A guest page fault reports the guest-physical address in the upper
    // bits of the second value word; its lowest two bits are the implicit-
    // access and write evidence of a first-stage walk, not address bits.
    let address = cause == 20 || cause == 21 || cause == 23 ? iotval2 & ~UInt64(3) : iotval
    let fault = RiscvIommuFault(
      kind: kind, cause: cause, device: UInt32(truncatingIfNeeded: first >> 40),
      process: first & (1 << 32) != 0 ? UInt32((first >> 12) & 0xfffff) : nil,
      address: kind == .outsideDomain ? address : 0,
      write: kind == .outsideDomain && (type == 3 || type == 7))
    r.write32(Reg.faultHead, (head + 1) % Self.faultSlots)
    if overflow { r.write32(Reg.faultControl, 1 | 1 << 9) }
    return .fault(fault, lost: overflow)
  }
}

/// A process address space a device reaches through one process ID
/// (PASID), for shared virtual addressing. The table is the process's own
/// CPU page-table root, pinned by the caller for the life of the context.
public struct RiscvIommuProcessTables: Equatable, Sendable {
  public enum Mode: Equatable, Sendable { case sv39, sv48, sv57 }
  public let table: UInt64, space: UInt32, mode: Mode
  public init(table: UInt64, space: UInt32, mode: Mode) {
    self.table = table
    self.space = space
    self.mode = mode
  }
}

/// One slot's DMA address space: first stage, Sv39, 4 KiB pages, its own
/// nonzero address-space ID. With process IDs it is process 0 of the
/// group's process directory, which requests without a process ID use.
public struct RiscvIommuDomain: ~Copyable {
  public let space: UInt32, root: UInt64, processBits: UInt8
  private let processes: UInt64, depth: UInt8, limit: UInt64

  public init?<M: RiscvIommuMemory & ~Copyable>(
    space: UInt32, processBits wanted: UInt8, unit: RiscvIommuUnit, memory: inout M
  ) {
    guard space != 0, space >> 20 == 0, let root = memory.allocatePage(), unit.page(root) else {
      return nil
    }
    // The smallest supported directory that covers the request, else the
    // largest supported.
    let bits = min(wanted, unit.processBits)
    var depth: UInt8 = 0
    if bits != 0 {
      if bits <= 8 && unit.processModes & 1 != 0 {
        depth = 1
      } else if bits <= 17 && unit.processModes & 2 != 0 {
        depth = 2
      } else if unit.processModes & 4 != 0 {
        depth = 3
      } else {
        depth = unit.processModes & 2 != 0 ? 2 : 1
      }
    }
    var processes: UInt64 = 0
    if depth != 0 {
      guard let top = memory.allocatePage(), unit.page(top), top != root else { return nil }
      var table = top
      var level = depth
      while level > 1 {
        guard let below = memory.allocatePage(), unit.page(below),
          memory.publish(table, RiscvIommuUnit.number(below) | 1)
        else { return nil }
        table = below
        level -= 1
      }
      // Process 0. Published valid last; nothing references the directory.
      guard memory.publish(table + 8, 8 << 60 | root >> 12),
        memory.publish(table, UInt64(space) << 12 | 1)
      else { return nil }
      processes = top
    }
    self.space = space
    self.root = root
    processBits = depth == 0 ? 0 : min(bits, depth == 1 ? 8 : depth == 2 ? 17 : 20)
    self.processes = processes
    self.depth = depth
    limit = unit.limit
  }
  private func page(_ p: UInt64) -> Bool { RiscvIommuUnit.page(p, limit) }

  private func context<M: RiscvIommuMemory & ~Copyable>(
    _ process: UInt32, create: Bool, memory: inout M
  ) -> UInt64? {
    guard process != 0, process >> processBits == 0 else { return nil }
    var table = processes
    var level = depth
    while level > 1 {
      let slot = table + UInt64((process >> (8 + 9 * UInt32(level - 2))) & 511) * 8
      guard let old = memory.word(slot) else { return nil }
      if old == 0 {
        guard create, let fresh = memory.allocatePage(), page(fresh),
          memory.publish(slot, RiscvIommuUnit.number(fresh) | 1)
        else { return nil }
        table = fresh
      } else {
        table = RiscvIommuUnit.physical(old)
        guard old == RiscvIommuUnit.number(table) | 1, page(table) else { return nil }
      }
      level -= 1
    }
    return table + UInt64(process & 255) * 16
  }

  private func leaf<M: RiscvIommuMemory & ~Copyable>(_ iova: UInt64, create: Bool, memory: inout M)
    -> UInt64?
  {
    // Sv39 input addresses are sign-extended; only the lower half is used.
    guard iova != 0, iova & 4095 == 0, iova < (1 << 38) else { return nil }
    var level = root
    var shift = 30
    while shift > 12 {
      let slot = level + ((iova >> shift) & 511) * 8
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
    }
    return level + ((iova >> 12) & 511) * 8
  }

  /// What the domain holds at `iova`, read without changing anything. A
  /// missing table on the way down is a vacant page; an entry of a shape
  /// this domain never writes is damage.
  public func leaf<M: RiscvIommuMemory & ~Copyable>(iova: UInt64, memory: inout M) -> DmaLeaf {
    guard iova != 0, iova & 4095 == 0, iova < (1 << 38) else { return .damaged }
    var level = root
    var shift = 30
    while shift > 12 {
      guard let entry = memory.word(level + ((iova >> shift) & 511) * 8) else { return .damaged }
      if entry == 0 { return .vacant }
      let next = RiscvIommuUnit.physical(entry)
      guard entry == RiscvIommuUnit.number(next) | 1, page(next) else { return .damaged }
      level = next
      shift -= 9
    }
    guard let word = memory.word(level + ((iova >> 12) & 511) * 8) else { return .damaged }
    if word == 0 { return .vacant }
    let frame = RiscvIommuUnit.physical(word)
    guard page(frame) else { return .damaged }
    if word & 1 == 1 { return .live(frame) }
    return word == RiscvIommuUnit.number(frame) ? .detached(frame) : .damaged
  }

  /// The slot/domain owner supplies only a currently pinned, authorized
  /// frame. An existing entry cannot be widened or overwritten. RISC-V
  /// page tables have no write-only encoding, so a device-write mapping is
  /// also device-readable: it is refused unless the caller holds read
  /// authority over the same memory.
  public func mapPage<M: RiscvIommuMemory & ~Copyable>(
    iova: UInt64, frame: UInt64, access: DmaAccess, memoryReadable: Bool, memory: inout M
  ) -> Bool {
    guard page(frame), access == .deviceRead || memoryReadable,
      let entry = leaf(iova, create: true, memory: &memory), memory.word(entry) == 0
    else { return false }
    // Valid, readable, user, accessed; writable and dirty unless read-only.
    var bits: UInt64 = 1 | 2 | 1 << 4 | 1 << 6
    if access != .deviceRead { bits |= 4 | 1 << 7 }
    return memory.publish(entry, RiscvIommuUnit.number(frame) | bits)
  }
  public func detach<M: RiscvIommuMemory & ~Copyable>(iova: UInt64, frame: UInt64, memory: inout M)
    -> Bool
  {
    guard page(frame), let e = leaf(iova, create: false, memory: &memory),
      let old = memory.word(e), old & 1 == 1, RiscvIommuUnit.physical(old) == frame
    else { return false }
    return memory.publish(e, RiscvIommuUnit.number(frame))
  }
  /// An invalid but nonzero leaf quarantines the IOVA across failed
  /// invalidations; mapping requires a zero slot. The unit drain must complete
  /// before every ATS-capable device's page invalidation, because a device
  /// invalidated first could refill its cache from the unit's stale entry.
  /// `releaseDetached` opens the slot only after both cache levels drained.
  public func drainDetached<M: RiscvIommuMemory & ~Copyable, R: RiscvIommuRegisters & ~Copyable>(
    iova: UInt64, frame: UInt64, unit: RiscvIommuUnit, memory: inout M, registers: inout R
  ) -> Bool {
    guard page(frame), let e = leaf(iova, create: false, memory: &memory),
      memory.word(e) == RiscvIommuUnit.number(frame)
    else { return false }
    return unit.execute(.address(space, iova), nil, registers: &registers, memory: &memory)
  }
  /// Complete a detached page's quarantine after the unit and every offered
  /// device cache have been drained. The exact frame proof prevents a lost or
  /// reordered invalidation from becoming an aliased slot.
  public func releaseDetached<M: RiscvIommuMemory & ~Copyable>(
    iova: UInt64, frame: UInt64, memory: inout M
  ) -> Bool {
    guard page(frame), let e = leaf(iova, create: false, memory: &memory),
      memory.word(e) == RiscvIommuUnit.number(frame)
    else { return false }
    return memory.publish(e, 0)
  }

  /// Bind a process address space to a vacant process ID. The kernel chose
  /// the ID; its previous occupant was fully retired. Only user-privilege
  /// requests are honoured.
  public func installContext<M: RiscvIommuMemory & ~Copyable>(
    process: UInt32, tables: RiscvIommuProcessTables, unit: RiscvIommuUnit, memory: inout M
  ) -> Bool {
    let mode: UInt64
    switch tables.mode {
    case .sv39: mode = 8
    case .sv48:
      guard unit.sv48 else { return false }
      mode = 9
    case .sv57:
      guard unit.sv57 else { return false }
      mode = 10
    }
    guard tables.space != 0, tables.space != space, tables.space >> 20 == 0, page(tables.table),
      tables.table != root, let context = context(process, create: true, memory: &memory),
      memory.word(context) == 0, memory.word(context + 8) == 0
    else { return false }
    return memory.publish(context + 8, mode << 60 | tables.table >> 12)
      && memory.publish(context, UInt64(tables.space) << 12 | 1)
  }
  /// Stop new walks through a process context. The table word stays as the
  /// quarantine marker until `releaseContext`.
  public func detachContext<M: RiscvIommuMemory & ~Copyable>(process: UInt32, memory: inout M)
    -> Bool
  {
    guard let context = context(process, create: false, memory: &memory),
      let control = memory.word(context), let table = memory.word(context + 8), table != 0
    else { return false }
    return control == 0 || memory.publish(context, 0)
  }
  /// Drop one device's cached copy of a detached context and every cached
  /// translation of its address space. Run for each device bound to the
  /// domain.
  public func invalidateContext<
    M: RiscvIommuMemory & ~Copyable, R: RiscvIommuRegisters & ~Copyable
  >(
    process: UInt32, space other: UInt32, device: UInt32, unit: RiscvIommuUnit, memory: inout M,
    registers: inout R
  ) -> Bool {
    guard other != 0, other != space, other >> 20 == 0, unit.valid(device),
      let context = context(process, create: false, memory: &memory),
      memory.word(context) == 0, let table = memory.word(context + 8), table != 0
    else { return false }
    return unit.execute(
      .process(device, process), .addressSpace(other), registers: &registers, memory: &memory)
  }
  /// After the process removed or narrowed one page of a live context: drop
  /// the unit's cached translation of it. The process's own shootdown does
  /// not complete before this and the device-cache step have.
  public func invalidateContextPage<
    M: RiscvIommuMemory & ~Copyable, R: RiscvIommuRegisters & ~Copyable
  >(
    process: UInt32, space other: UInt32, address: UInt64, unit: RiscvIommuUnit, memory: inout M,
    registers: inout R
  ) -> Bool {
    guard other != 0, other != space, address & 4095 == 0,
      let context = context(process, create: false, memory: &memory),
      memory.word(context) == UInt64(other) << 12 | 1
    else { return false }
    return unit.execute(.address(other, address), nil, registers: &registers, memory: &memory)
  }
  /// After every device's `invalidateContext` (and device-cache
  /// invalidation) succeeded: make the process ID reusable. The still nonzero
  /// table word is the exact detached-context proof; a vacant entry is false
  /// rather than an idempotently repeated release.
  public func releaseContext<M: RiscvIommuMemory & ~Copyable>(process: UInt32, memory: inout M)
    -> Bool
  {
    guard let context = context(process, create: false, memory: &memory),
      memory.word(context) == 0, let table = memory.word(context + 8), table != 0
    else { return false }
    return memory.publish(context + 8, 0)
  }

  /// Install on an isolated, blocked device. The device stays unusable
  /// until `activate` succeeds. ATS is offered to the device only when
  /// asked and implemented; otherwise translation requests are refused.
  /// Page requests are offered only with ATS on a unit whose page-request
  /// queue this kernel owns. `responsePasidRequired` is the device-context
  /// PRPR policy for the unit's own generated answers: success and
  /// invalid-request answers then retain the request PASID, while response
  /// failure always does. Software-generated answers must separately follow
  /// the same PCIe device capability through the page-request service.
  public func bind<M: RiscvIommuMemory & ~Copyable>(
    device: UInt32, ats: Bool, pageRequests: Bool = false,
    responsePasidRequired: Bool = false, unit: RiscvIommuUnit, memory: inout M
  ) -> RiscvIommuBinding? {
    guard !ats || unit.ats, !pageRequests || (ats && unit.servicesPageRequests),
      !responsePasidRequired || pageRequests,
      let entry = unit.context(device, memory: &memory),
      memory.word(entry) == 0, memory.word(entry + 24) == 0
    else { return nil }
    // No second stage. With a process directory, requests without a
    // process ID use process 0. EN_PRI is architectural bit 2 and PRPR bit
    // 6 of the translation-control word.
    let control: UInt64 =
      1 | (ats ? 2 : 0) | (pageRequests ? 1 << 2 : 0)
      | (responsePasidRequired ? 1 << 6 : 0) | (depth != 0 ? 1 << 5 | 1 << 9 : 0)
    // pdtp.MODE is the architectural encoding of exactly this tree depth:
    // PD8 is 1, PD17 is 2 and PD20 is 3.
    let stage: UInt64 =
      depth != 0 ? UInt64(depth) << 60 | processes >> 12 : 8 << 60 | root >> 12
    guard memory.publish(entry + 24, stage), memory.publish(entry + 16, UInt64(space) << 12),
      memory.publish(entry + 8, 0), memory.publish(entry, control)
    else { return nil }
    return RiscvIommuBinding(
      device: device, entry: entry, control: control, stage: stage, space: space, ats: ats)
  }
}

/// Keep the device and the domain's address-space ID quarantined on
/// failure; retry under the same unit lock. Do not assign the device or
/// free the tables until every binding of the group has completed teardown.
public struct RiscvIommuBinding: ~Copyable {
  public let device: UInt32
  private let entry: UInt64, control: UInt64, stage: UInt64, space: UInt32, ats: Bool
  private enum Phase { case installed, bound, configuration, translations, device, release, retired }
  private var phase: Phase = .installed
  fileprivate init(
    device: UInt32, entry: UInt64, control: UInt64, stage: UInt64, space: UInt32, ats: Bool
  ) {
    self.device = device
    self.entry = entry
    self.control = control
    self.stage = stage
    self.space = space
    self.ats = ats
  }
  /// The unit has observed the new context. Only then may the device's bus
  /// mastering be enabled.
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
      guard memory.word(entry) == control, memory.word(entry + 24) == stage,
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
      // A direct first-stage context carries one PSCID and is invalidated
      // exactly by it. A process-directory context has no single PSCID in
      // the device context, so the architectural device-context change is
      // the broad host translation invalidation instead.
      let translations =
        control & (1 << 5) != 0
        ? RiscvIommuCommand.allTranslations : RiscvIommuCommand.addressSpace(space)
      guard unit.execute(translations, nil, registers: &registers, memory: &memory) else {
        return false
      }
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
      guard memory.word(entry) == 0, memory.word(entry + 24) == stage,
        memory.publish(entry + 16, 0), memory.publish(entry + 24, 0)
      else { return false }
      phase = .retired
    }
    return true
  }
}
