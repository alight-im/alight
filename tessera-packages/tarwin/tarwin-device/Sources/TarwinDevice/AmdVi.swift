/// Kernel-private AMD-Vi structure memory: the device table, command
/// buffer, event log, completion page (device completion, software generation
/// and ring-recovery epoch) and I/O page tables. Every
/// page is pinned, exclusively owned and zero-filled before allocation
/// returns; `allocateContiguous` returns that many physically adjacent pages.
/// publish stores one aligned little-endian word atomically and makes it
/// visible to the unit before return. word also observes what the unit
/// itself stored (the completion word and event records).
public protocol AmdViMemory: ~Copyable {
  mutating func allocatePage() -> UInt64?
  mutating func allocateContiguous(pages: UInt32) -> UInt64?
  mutating func word(_ physical: UInt64) -> UInt64?
  mutating func publish(_ physical: UInt64, _ value: UInt64) -> Bool
}
/// Ordered uncached register access. expired is relative to a platform
/// monotonic deadline, not the number of poll iterations.
public protocol AmdViRegisters: ~Copyable {
  mutating func read64(_ offset: UInt32) -> UInt64
  mutating func write64(_ offset: UInt32, _ value: UInt64)
  mutating func expired() -> Bool
}

struct AmdViCommand {
  let low: UInt64, high: UInt64
  static let everything: UInt64 = 0x7fff_ffff_ffff_f000
  /// Completes after every earlier command, including a device's answer
  /// (or timeout) to an address-translation-cache invalidation, by storing
  /// `value` at `address`.
  static func wait(storing value: UInt64, at address: UInt64) -> AmdViCommand {
    AmdViCommand(low: 1 << 60 | address | 1, high: value)
  }
  static func device(_ id: UInt16) -> AmdViCommand {
    AmdViCommand(low: 2 << 60 | UInt64(id), high: 0)
  }
  static func domain(_ id: UInt16) -> AmdViCommand {
    AmdViCommand(low: 3 << 60 | UInt64(id) << 32, high: everything | 1 | 2)
  }
  static func page(_ id: UInt16, _ address: UInt64) -> AmdViCommand {
    AmdViCommand(low: 3 << 60 | UInt64(id) << 32, high: address)
  }
  static func deviceCache(_ id: UInt16, _ address: UInt64, _ span: UInt8) -> AmdViCommand {
    var payload = address
    if span >= 52 {
      payload = everything | 1
    } else if span > 0 {
      // The lowest clear address bit at or above bit 12 gives the size.
      payload |= ((UInt64(1) << (11 + span)) - 1) & ~UInt64(4095) | 1
    }
    return AmdViCommand(low: 4 << 60 | UInt64(id) << 32 | UInt64(id), high: payload)
  }
  static let all = AmdViCommand(low: 8 << 60, high: 0)
  /// One page of a PASID's address space (the address is the device's
  /// virtual address). tables: the walk's upper levels may have changed
  /// too, as when a process frees page-table pages.
  static func guestPage(_ id: UInt16, _ pasid: UInt32, _ address: UInt64, tables: Bool)
    -> AmdViCommand
  {
    AmdViCommand(
      low: 3 << 60 | UInt64(id) << 32 | UInt64(pasid), high: address | 4 | (tables ? 2 : 0))
  }
  /// Everything cached for one PASID of a domain, its context entry included.
  static func guestAll(_ id: UInt16, _ pasid: UInt32) -> AmdViCommand {
    AmdViCommand(low: 3 << 60 | UInt64(id) << 32 | UInt64(pasid), high: everything | 1 | 2 | 4)
  }
  /// A device's cached translations of one PASID (below 2^16).
  static func deviceCache(_ id: UInt16, pasid: UInt32, _ address: UInt64, _ span: UInt8)
    -> AmdViCommand
  {
    let plain = deviceCache(id, address, span)
    return AmdViCommand(
      low: plain.low | UInt64((pasid >> 8) & 0xff) << 16 | UInt64(pasid & 0xff) << 48,
      high: plain.high | 4)
  }
}

/// Why the unit logged an event. `outsideDomain`, `unassigned`,
/// `invalidRequest` and `unresponsive` describe device behaviour;
/// `integrity` means the unit could not use its own structures or commands
/// and is never attributed to a driver.
public enum AmdViFaultKind: Equatable, Sendable {
  /// An assigned device reached outside its slot's mappings.
  case outsideDomain
  /// A device no slot is bound to attempted DMA.
  case unassigned
  /// A request the device was not allowed to make at all (for example a
  /// translation request without the address-translation cache enabled).
  case invalidRequest
  /// The device did not answer an address-translation-cache invalidation.
  case unresponsive
  case integrity
}
public struct AmdViFault: Equatable, Sendable {
  public let kind: AmdViFaultKind
  /// Architectural event code, for diagnostics only.
  public let code: UInt8
  public let device: UInt16
  /// The process address space the device was reaching through, for a
  /// device of a shared-addressing domain; nil is its DMA address space.
  public let pasid: UInt32?
  /// Input address and direction; meaningful for `outsideDomain` and
  /// `unassigned` only.
  public let address: UInt64
  public let write: Bool
  /// The blocked request was an interrupt, not DMA: the device raised what
  /// its interrupt table (`AmdViInterruptTable`) does not hold, or has no
  /// table. `kind` still tells by the device's DMA domain whether a slot
  /// is bound to it.
  public let interrupt: Bool
  public init(
    kind: AmdViFaultKind, code: UInt8, device: UInt16, pasid: UInt32? = nil, address: UInt64,
    write: Bool, interrupt: Bool = false
  ) {
    self.interrupt = interrupt
    self.kind = kind
    self.code = code
    self.device = device
    self.pasid = pasid
    self.address = address
    self.write = write
  }
}
public enum AmdViFaultPoll: Equatable, Sendable {
  case empty
  /// lost: the unit dropped at least one record because the log was full.
  /// Treat every device as suspect.
  case fault(AmdViFault, lost: Bool)
  case lost
  /// Impossible log state or unreadable memory. Nothing was consumed.
  case invalid
}

/// One AMD I/O virtualization unit. A slot's domain uses host (version 1)
/// I/O page tables (`AmdViDomain`) or, for a group that shares process
/// address spaces with its devices, processor-format tables selected by
/// PASID (`AmdViSharedDomain`). The caller serializes all use under the
/// unit lock. A device is either bound to a slot's domain or blocked; none
/// is ever left untranslated.
public struct AmdViUnit {
  public let deviceBits: UInt8
  /// Devices may be offered an address translation cache (PCIe ATS).
  public let ats: Bool
  /// Width of the PASIDs a shared-addressing domain can carry; 0 when the
  /// unit cannot translate by PASID with user/supervisor protection.
  public let pasidBits: UInt8
  /// The unit can log peripheral page requests.
  public let pageRequests: Bool
  /// The unit remaps interrupts to x2APIC destinations (32-bit CPU
  /// identifiers in 128-bit table entries), which `AmdViInterruptTable`
  /// needs. Without it every device's interrupts stay blocked.
  public let interruptRemapping: Bool
  /// The PASID table can have a second level.
  let contextLevels: Bool
  let table: UInt64, commands: UInt64, events: UInt64, completion: UInt64, requests: UInt64
  private static let slots: UInt64 = 256
  static let requestBytes: UInt64 = 8192
  enum Reg {
    static let table: UInt32 = 0x00, commands: UInt32 = 0x08, events: UInt32 = 0x10
    static let control: UInt32 = 0x18, features: UInt32 = 0x30, pageRequests: UInt32 = 0x38
    static let commandHead: UInt32 = 0x2000, commandTail: UInt32 = 0x2008
    static let eventHead: UInt32 = 0x2010, eventTail: UInt32 = 0x2018
    static let status: UInt32 = 0x2020, extent: UInt32 = 0x2028
    static let pageRequestHead: UInt32 = 0x2030, pageRequestTail: UInt32 = 0x2038
  }
  enum Control {
    static let unit: UInt64 = 1, eventLog: UInt64 = 1 << 2, commandBuffer: UInt64 = 1 << 12
    static let pageRequestLog: UInt64 = 1 << 13, pageRequestInterrupt: UInt64 = 1 << 14
    static let pageRequests: UInt64 = 1 << 15
    static let guestTranslation: UInt64 = 1 << 16
    /// 128-bit interrupt table entries, with 32-bit destinations in them.
    static let wideInterrupts: UInt64 = 1 << 17 | 1 << 50
    // Firmware-left dynamic translation and page-request state is never
    // adopted. `start` itself enables the supported subset after programming
    // fresh kernel-owned structures.
    static let unused: UInt64 = pageRequestLog | pageRequestInterrupt | pageRequests
      | guestTranslation
    static let timeoutMask: UInt64 = 7 << 5
    /// One second for a device to answer a cache invalidation.
    static let timeout: UInt64 = 4 << 5
  }
  enum Status {
    static let overflow: UInt64 = 1, eventsRunning: UInt64 = 1 << 3
    static let commandsRunning: UInt64 = 1 << 4
    static let pageRequestOverflow: UInt64 = 1 << 5, pageRequestInterruptStatus: UInt64 = 1 << 6
    static let pageRequestsRunning: UInt64 = 1 << 7
  }
  static let limit: UInt64 = (1 << 52) - 1
  /// A blocked device: valid, translation valid, no table, no permission.
  static let blocked: UInt64 = 3
  /// The third word of a device's entry while it has no interrupt table:
  /// interrupt control valid, fixed and arbitrated requests aborted, and
  /// INIT, external, NMI and LINT requests not passed either.
  static let interruptsBlocked: UInt64 = 1

  /// deviceBits is the device-ID width the trusted platform routes to this
  /// unit (16 for a whole PCI segment); ats is the firmware table's
  /// statement that the unit forwards translation-cache traffic.
  public init?<R: AmdViRegisters & ~Copyable, M: AmdViMemory & ~Copyable>(
    registerBytes: UInt32, deviceBits: UInt8, ats: Bool, registers r: inout R, memory: inout M
  ) {
    guard registerBytes >= Reg.extent, deviceBits > 0, deviceBits <= 16 else { return nil }
    let features = r.read64(Reg.features)
    // INVALIDATE_IOMMU_ALL, and a defined host table depth.
    guard features != .max, features & (1 << 6) != 0, (features >> 10) & 3 != 3 else {
      return nil
    }
    // Translation by PASID needs guest tables with four-level walks,
    // requests without a PASID routed to PASID 0, and user/supervisor
    // protection so a device never reaches a process's supervisor pages.
    let shared =
      features & (1 << 4) != 0 && features & (1 << 37) != 0 && features & (1 << 48) != 0
      && (features >> 12) & 3 <= 1 && (features >> 14) & 3 != 3
    // A page-request feature without PASID translation or the enhanced
    // request format (EPHSUP, bit 50) is unusable to Tarwin and gets no
    // kernel memory: legacy requests cannot carry the nonzero PASID and
    // permission evidence shared addressing needs. When usable, the
    // architectural registers must be inside the caller's trusted extent.
    let wantsPageRequests = features & 2 != 0 && shared && features & (1 << 50) != 0
    guard !wantsPageRequests || registerBytes >= Reg.pageRequestTail + 8 else { return nil }
    let pages = max(1, (UInt32(1) << deviceBits) * 32 / 4096)
    guard let table = memory.allocateContiguous(pages: pages), Self.page(table),
      table <= Self.limit - (UInt64(pages) * 4096 - 1),
      let commands = memory.allocatePage(), Self.page(commands),
      let events = memory.allocatePage(), Self.page(events),
      let completion = memory.allocatePage(), Self.page(completion)
    else { return nil }
    let requests = wantsPageRequests ? memory.allocateContiguous(pages: 2) ?? 0 : 0
    guard !wantsPageRequests || Self.page(requests),
      !wantsPageRequests || requests <= Self.limit - 8191
    else { return nil }
    let end = table + UInt64(pages) * 4096
    guard
      commands < table || commands >= end, events < table || events >= end,
      completion < table || completion >= end,
      !wantsPageRequests || requests < table || requests >= end,
      commands != events, commands != completion, events != completion,
      !wantsPageRequests
        || (requests != commands && requests != events && requests != completion)
    else { return nil }
    self.deviceBits = deviceBits
    self.ats = ats
    pasidBits = shared ? UInt8((features >> 32) & 31) + 1 : 0
    contextLevels = (features >> 14) & 3 != 0
    pageRequests = features & 2 != 0
    interruptRemapping = features & (1 << 7) != 0 && features & (1 << 2) != 0
    self.table = table
    self.commands = commands
    self.events = events
    self.completion = completion
    self.requests = requests
  }
  static func page(_ p: UInt64) -> Bool { p != 0 && p & 4095 == 0 && p <= limit - 4095 }
  var entries: UInt32 { UInt32(1) << deviceBits }
  /// Whether this unit owns a usable enhanced page-request log and can
  /// translate the nonzero PASIDs those requests name. `requests` is nonzero
  /// exactly when initialization allocated that log: legacy-format hardware
  /// can still report the PPR feature and PASID translation, but its records
  /// cannot be trusted as shared-addressing evidence. Tarwin does not enable
  /// a page-request log for PASID-zero traffic because PASID zero is never a
  /// shared-address binding.
  public var servicesPageRequests: Bool { requests != 0 }
  func valid(_ device: UInt16) -> Bool { UInt32(device) < entries }
  func entry(_ device: UInt16) -> UInt64? {
    valid(device) ? table + UInt64(device) * 32 : nil
  }

  /// Cold start only. A disabled unit forwards every transaction
  /// untranslated, and so does an invalid device-table entry: the caller
  /// asserts every device behind the unit cannot issue DMA or raise an
  /// interrupt, and every entry is written blocked, for DMA and for
  /// interrupts, before the unit is enabled. From then on a device's
  /// interrupt request is aborted until an `AmdViInterruptTable` is
  /// attached to it. A unit firmware left enabled is never taken over. On
  /// failure keep every device blocked at the bus.
  public func start<R: AmdViRegisters & ~Copyable, M: AmdViMemory & ~Copyable>(
    allDevicesBlocked: Bool, registers r: inout R, memory: inout M
  ) -> Bool {
    let control = r.read64(Reg.control)
    guard allDevicesBlocked, control != .max,
      control & (Control.unit | Control.eventLog | Control.commandBuffer | Control.unused) == 0
    else { return false }
    for device in 0..<UInt64(entries) {
      guard memory.publish(table + device * 32, Self.blocked),
        memory.publish(table + device * 32 + 16, Self.interruptsBlocked)
      else { return false }
    }
    let pages = max(1, UInt64(entries) * 32 / 4096)
    let tableBase = table | (pages - 1)
    // Length code 8 is 256 sixteen-byte entries: one page. The PPR log
    // follows the architectural default of 512 entries in two contiguous
    // pages (length code 9), halving overflow pressure for bursty faults.
    let commandBase = commands | 8 << 56
    let eventBase = events | 8 << 56
    let requestBase = requests | 9 << 56
    r.write64(Reg.table, tableBase)
    r.write64(Reg.commands, commandBase)
    r.write64(Reg.events, eventBase)
    if servicesPageRequests {
      r.write64(Reg.pageRequests, requestBase)
      r.write64(Reg.pageRequestHead, 0)
      r.write64(Reg.pageRequestTail, 0)
    }
    r.write64(Reg.commandHead, 0)
    r.write64(Reg.commandTail, 0)
    r.write64(Reg.eventHead, 0)
    r.write64(Reg.eventTail, 0)
    guard r.read64(Reg.table) == tableBase, r.read64(Reg.commands) == commandBase,
      r.read64(Reg.events) == eventBase, r.read64(Reg.commandHead) == 0,
      r.read64(Reg.commandTail) == 0, r.read64(Reg.eventHead) == 0, r.read64(Reg.eventTail) == 0,
      !servicesPageRequests
        || (r.read64(Reg.pageRequests) == requestBase && r.read64(Reg.pageRequestHead) == 0
          && r.read64(Reg.pageRequestTail) == 0),
      let expected = memory.word(completion + 8), memory.publish(completion, expected)
    else { return false }
    let running =
      control & ~(Control.timeoutMask | Control.wideInterrupts) | Control.timeout | Control.eventLog | Control.commandBuffer
      | (servicesPageRequests
        ? Control.pageRequestLog | Control.pageRequestInterrupt | Control.pageRequests : 0)
      | (pasidBits != 0 ? Control.guestTranslation : 0)
      | (interruptRemapping ? Control.wideInterrupts : 0)
    r.write64(Reg.control, running)
    r.write64(Reg.control, running | Control.unit)
    while true {
      let status = r.read64(Reg.status)
      if status == .max { return false }
      let logsRunning = !servicesPageRequests || status & Status.pageRequestsRunning != 0
      if status & Status.eventsRunning != 0 && status & Status.commandsRunning != 0 && logsRunning {
        break
      }
      if r.expired() { return false }
    }
    return execute(.all, nil, registers: &r, memory: &memory)
  }

  private func offset(_ value: UInt64) -> UInt64? {
    value != .max && value & 15 == 0 && value < Self.slots * 16 ? value : nil
  }
  /// A stopped command buffer (illegal command or hardware error) is
  /// emptied and restarted. Whatever was queued stays failed.
  private func recover<R: AmdViRegisters & ~Copyable, M: AmdViMemory & ~Copyable>(
    _ r: inout R, _ memory: inout M
  ) {
    let control = r.read64(Reg.control)
    guard control != .max, let expected = memory.word(completion + 8) else { return }
    r.write64(Reg.control, control & ~Control.commandBuffer)
    r.write64(Reg.commandHead, 0)
    r.write64(Reg.commandTail, 0)
    // A command-ring reset can drop or reorder evidence of an already visible
    // non-idempotent response. Mark a new recovery epoch before making the
    // ring usable again so completion-generation equality alone can never
    // prove that such a response executed.
    guard let epoch = memory.word(completion + 16),
      memory.publish(completion + 16, epoch &+ 1), memory.publish(completion, expected)
    else { return }
    r.write64(Reg.control, control | Control.commandBuffer)
  }
  /// Every queued command was fetched and the last completion wait stored
  /// its value. Internal so the page-request service can distinguish polling
  /// an already visible response from writing a second copy of it.
  func settled<R: AmdViRegisters & ~Copyable, M: AmdViMemory & ~Copyable>(
    _ r: inout R, _ memory: inout M
  ) -> UInt64? {
    while true {
      let status = r.read64(Reg.status)
      guard status != .max, let head = offset(r.read64(Reg.commandHead)),
        let tail = offset(r.read64(Reg.commandTail)), let stored = memory.word(completion),
        let expected = memory.word(completion + 8)
      else { return nil }
      if status & Status.commandsRunning == 0 {
        recover(&r, &memory)
        return nil
      }
      if head == tail && stored == expected { return tail }
      if r.expired() { return nil }
    }
  }
  private func put<M: AmdViMemory & ~Copyable>(
    _ command: AmdViCommand, at tail: inout UInt64, memory: inout M
  ) -> Bool {
    guard memory.publish(commands + tail, command.low),
      memory.publish(commands + tail + 8, command.high)
    else { return false }
    tail = (tail + 16) % (Self.slots * 16)
    return true
  }
  /// How far one command batch reached. This distinction matters for the
  /// one command that is not idempotent, a page-request response: before
  /// the tail write the ring cannot contain the response, while after it the
  /// response may already be hardware-visible and must never be written
  /// again.
  enum CommandExecution: Equatable {
    /// The batch and its completion wait completed definitely.
    case complete
    /// The batch never became part of the hardware-visible ring. Retrying it
    /// cannot duplicate execution.
    case notVisible
    /// The tail was published but completion is uncertain. The batch may
    /// still execute; only its completion may be polled, never a copy.
    case uncertain
  }

  /// Run up to two commands and a completion wait to completion, preserving
  /// the exact visibility boundary. Every failure before the tail write is
  /// `.notVisible`; only a timeout or unit failure after that write is
  /// `.uncertain`.
  func executeDetailed<R: AmdViRegisters & ~Copyable, M: AmdViMemory & ~Copyable>(
    _ first: AmdViCommand, _ second: AmdViCommand?, registers r: inout R, memory: inout M
  ) -> CommandExecution {
    // The serialized owner starts from a drained, running buffer. An earlier
    // uncertain batch may still be visible, but this batch is not.
    guard var tail = settled(&r, &memory), let last = memory.word(completion + 8) else {
      return .notVisible
    }
    // A fresh value each batch: a wait left over from a batch that timed
    // out can never be mistaken for this one's.
    let value = last == .max ? 1 : last + 1
    guard memory.publish(completion + 8, value), put(first, at: &tail, memory: &memory) else {
      return .notVisible
    }
    if let second { guard put(second, at: &tail, memory: &memory) else { return .notVisible } }
    guard put(.wait(storing: value, at: completion), at: &tail, memory: &memory) else {
      return .notVisible
    }
    r.write64(Reg.commandTail, tail)
    return settled(&r, &memory) != nil ? .complete : .uncertain
  }

  /// Run up to two idempotent commands and a completion wait to completion.
  /// false is uncertain for an idempotent invalidation batch: the commands
  /// may still execute later, so every caller keeps what it was invalidating
  /// quarantined and retries the same batch.
  func execute<R: AmdViRegisters & ~Copyable, M: AmdViMemory & ~Copyable>(
    _ first: AmdViCommand, _ second: AmdViCommand?, registers r: inout R, memory: inout M
  ) -> Bool {
    executeDetailed(first, second, registers: &r, memory: &memory) == .complete
  }

  /// Invalidate a device's address translation cache for 2^span pages at an
  /// address aligned to that span (span 52 with address 0 is everything).
  /// The unit completes the command when the device's answer times out, so
  /// success also requires that no timeout for this device is logged and
  /// that no event record was lost. Otherwise the pages stay quarantined.
  /// With a PASID the invalidation covers the device's cached translations
  /// of that process address space only; without one, those of its DMA
  /// address space only.
  public func invalidateDeviceCache<R: AmdViRegisters & ~Copyable, M: AmdViMemory & ~Copyable>(
    device: UInt16, pasid: UInt32? = nil, address: UInt64, span: UInt8, registers r: inout R,
    memory: inout M
  ) -> Bool {
    guard ats, valid(device), span <= 52, address & 4095 == 0, address >> 63 == 0,
      span == 52 ? address == 0 : (address >> 12) & ((UInt64(1) << span) - 1) == 0
    else { return false }
    let command: AmdViCommand
    if let pasid {
      guard pasid != 0, pasid >> min(pasidBits, 16) == 0 else { return false }
      command = .deviceCache(device, pasid: pasid, address, span)
    } else {
      command = .deviceCache(device, address, span)
    }
    guard execute(command, nil, registers: &r, memory: &memory) else { return false }
    let status = r.read64(Reg.status)
    guard status != .max, status & Status.overflow == 0,
      var head = offset(r.read64(Reg.eventHead)), let tail = offset(r.read64(Reg.eventTail))
    else { return false }
    while head != tail {
      guard let record = memory.word(events + head) else { return false }
      if record >> 60 == 7 && UInt16(truncatingIfNeeded: record) == device { return false }
      head = (head + 16) % (Self.slots * 16)
    }
    return true
  }

  /// Consume one event record. The caller turns `outsideDomain` into the
  /// §19.6 restart of the device's group; this never blocks or allocates.
  public func nextFault<R: AmdViRegisters & ~Copyable, M: AmdViMemory & ~Copyable>(
    registers r: inout R, memory: inout M
  ) -> AmdViFaultPoll {
    let status = r.read64(Reg.status)
    guard status != .max, let head = offset(r.read64(Reg.eventHead)),
      let tail = offset(r.read64(Reg.eventTail))
    else { return .invalid }
    let overflow = status & Status.overflow != 0
    if head == tail {
      guard overflow else { return .empty }
      // A full log stops logging: restart it once it has been drained.
      let control = r.read64(Reg.control)
      guard control != .max else { return .invalid }
      r.write64(Reg.control, control & ~Control.eventLog)
      r.write64(Reg.status, Status.overflow)
      r.write64(Reg.control, control | Control.eventLog)
      return .lost
    }
    guard let first = memory.word(events + head), let address = memory.word(events + head + 8)
    else { return .invalid }
    let code = UInt8(first >> 60)
    let kind: AmdViFaultKind
    // A fault in a translation by PASID names the PASID where a host
    // fault names the domain. Only a bound device has such translations.
    let guest = code == 2 && first & (1 << 48) != 0
    switch code {
    case 2:
      // Reserved bits in a table the kernel wrote are the unit's own
      // structures failing. Domain 0 is the blocked entry.
      if first & (1 << 55) != 0 && !guest {
        kind = .integrity
      } else if guest {
        kind = .outsideDomain
      } else if (first >> 32) & 0xffff == 0 {
        kind = .unassigned
      } else {
        kind = .outsideDomain
      }
    case 7: kind = .unresponsive
    case 8: kind = .invalidRequest
    default: kind = .integrity
    }
    let addressed = kind == .outsideDomain || kind == .unassigned
    let pasid = guest ? UInt32((first >> 32) & 0xffff) | UInt32((first >> 16) & 15) << 16 : 0
    let fault = AmdViFault(
      kind: kind, code: code, device: UInt16(truncatingIfNeeded: first),
      pasid: pasid != 0 ? pasid : nil, address: addressed ? address : 0,
      write: addressed && first & (1 << 53) != 0, interrupt: code == 2 && first & (1 << 51) != 0)
    r.write64(Reg.eventHead, (head + 16) % (Self.slots * 16))
    return .fault(fault, lost: overflow)
  }
}

/// One slot's DMA address space: a three-level host I/O page table (39-bit
/// input, 4 KiB pages) under its own nonzero domain ID.
public struct AmdViDomain: ~Copyable {
  public let id: UInt16, root: UInt64
  private static let present: UInt64 = 1, read: UInt64 = 1 << 61, write: UInt64 = 1 << 62
  private static let address: UInt64 = 0x000f_ffff_ffff_f000

  public init?<M: AmdViMemory & ~Copyable>(id: UInt16, memory: inout M) {
    guard id != 0, let root = memory.allocatePage(), AmdViUnit.page(root) else { return nil }
    self.id = id
    self.root = root
  }

  private func leaf<M: AmdViMemory & ~Copyable>(_ iova: UInt64, create: Bool, memory: inout M)
    -> UInt64?
  {
    guard iova != 0, iova & 4095 == 0, iova < (1 << 39) else { return nil }
    var table = root
    var level: UInt64 = 3
    while level > 1 {
      let slot = table + ((iova >> (12 + 9 * (level - 1))) & 511) * 8
      guard let entry = memory.word(slot) else { return nil }
      // Permissions accumulate down the walk; only leaves restrict.
      let link = Self.present | (level - 1) << 9 | Self.read | Self.write
      if entry == 0 {
        guard create, let fresh = memory.allocatePage(), AmdViUnit.page(fresh),
          memory.publish(slot, fresh | link)
        else { return nil }
        table = fresh
      } else {
        let next = entry & Self.address
        guard entry == next | link, AmdViUnit.page(next) else { return nil }
        table = next
      }
      level -= 1
    }
    return table + ((iova >> 12) & 511) * 8
  }

  /// What the domain holds at `iova`, read without changing anything. A
  /// missing table on the way down is a vacant page; an entry of a shape
  /// this domain never writes is damage.
  public func leaf<M: AmdViMemory & ~Copyable>(iova: UInt64, memory: inout M) -> DmaLeaf {
    guard iova != 0, iova & 4095 == 0, iova < (1 << 39) else { return .damaged }
    var table = root
    var level: UInt64 = 3
    while level > 1 {
      guard let entry = memory.word(table + ((iova >> (12 + 9 * (level - 1))) & 511) * 8) else {
        return .damaged
      }
      if entry == 0 { return .vacant }
      let next = entry & Self.address
      guard entry == next | Self.present | (level - 1) << 9 | Self.read | Self.write,
        AmdViUnit.page(next)
      else { return .damaged }
      table = next
      level -= 1
    }
    guard let word = memory.word(table + ((iova >> 12) & 511) * 8) else { return .damaged }
    if word == 0 { return .vacant }
    if word & Self.present != 0 {
      let frame = word & Self.address
      return AmdViUnit.page(frame) ? .live(frame) : .damaged
    }
    return AmdViUnit.page(word) ? .detached(word) : .damaged
  }

  /// The slot/domain owner supplies only a currently pinned, authorized
  /// frame. An existing entry cannot be widened or overwritten. The leaf
  /// carries exactly the pin's direction: a device-write mapping is not
  /// device-readable.
  public func mapPage<M: AmdViMemory & ~Copyable>(
    iova: UInt64, frame: UInt64, access: DmaAccess, memory: inout M
  ) -> Bool {
    guard AmdViUnit.page(frame), let entry = leaf(iova, create: true, memory: &memory),
      memory.word(entry) == 0
    else { return false }
    var bits = Self.present
    if access != .deviceWrite { bits |= Self.read }
    if access != .deviceRead { bits |= Self.write }
    return memory.publish(entry, frame | bits)
  }
  public func detach<M: AmdViMemory & ~Copyable>(iova: UInt64, frame: UInt64, memory: inout M)
    -> Bool
  {
    guard AmdViUnit.page(frame), let e = leaf(iova, create: false, memory: &memory),
      let old = memory.word(e), old & Self.present != 0, old & Self.address == frame
    else { return false }
    return memory.publish(e, frame)
  }
  /// A not-present but nonzero leaf quarantines the IOVA across failed
  /// invalidations; mapping requires a zero slot. Every offered device
  /// cache is invalidated after this unit drain and before
  /// `releaseDetached`; reversing that order lets a device refill its cache
  /// from the unit's stale entry.
  public func drainDetached<M: AmdViMemory & ~Copyable, R: AmdViRegisters & ~Copyable>(
    iova: UInt64, frame: UInt64, unit: AmdViUnit, memory: inout M, registers: inout R
  ) -> Bool {
    guard AmdViUnit.page(frame), let e = leaf(iova, create: false, memory: &memory),
      memory.word(e) == frame
    else { return false }
    return unit.execute(.page(id, iova), nil, registers: &registers, memory: &memory)
  }
  /// Complete a detached page's quarantine after the unit and every offered
  /// device cache have been drained. The exact frame proof prevents a lost or
  /// reordered invalidation from becoming an aliased slot.
  public func releaseDetached<M: AmdViMemory & ~Copyable>(
    iova: UInt64, frame: UInt64, memory: inout M
  ) -> Bool {
    guard AmdViUnit.page(frame), let e = leaf(iova, create: false, memory: &memory),
      memory.word(e) == frame
    else { return false }
    return memory.publish(e, 0)
  }

  /// Install on a blocked device. The device stays unusable until
  /// `activate` succeeds. The address translation cache is offered to the
  /// device only when asked and forwarded by the unit.
  public func bind<M: AmdViMemory & ~Copyable>(
    device: UInt16, ats: Bool, unit: AmdViUnit, memory: inout M
  ) -> AmdViBinding? {
    guard !ats || unit.ats, let entry = unit.entry(device),
      memory.word(entry) == AmdViUnit.blocked, memory.word(entry + 8) == 0
    else { return nil }
    let control = UInt64(id) | (ats ? 1 << 32 : 0)
    let translation = AmdViUnit.blocked | 3 << 9 | root | Self.read | Self.write
    guard memory.publish(entry + 8, control), memory.publish(entry, translation) else {
      return nil
    }
    return AmdViBinding(
      device: device, entry: entry, translation: translation, control: control, domain: id,
      ats: ats)
  }
}

/// Keep the device and the domain ID quarantined on failure; retry under
/// the same unit lock. Retire every process context of a shared domain
/// first. Do not assign the device or free the tables until
/// every binding of the group has completed teardown.
public struct AmdViBinding: ~Copyable {
  public let device: UInt16
  private let entry: UInt64, translation: UInt64, control: UInt64, domain: UInt16, ats: Bool
  /// The domain translates by PASID: its DMA address space is PASID 0.
  private let shared: Bool
  private enum Phase { case installed, bound, configuration, translations, device, release, retired }
  private var phase: Phase = .installed
  init(
    device: UInt16, entry: UInt64, translation: UInt64, control: UInt64, domain: UInt16, ats: Bool,
    shared: Bool = false
  ) {
    self.shared = shared
    self.device = device
    self.entry = entry
    self.translation = translation
    self.control = control
    self.domain = domain
    self.ats = ats
  }
  /// The unit has dropped its cached blocked entry. Only then may the
  /// device's bus mastering be enabled.
  public mutating func activate<M: AmdViMemory & ~Copyable, R: AmdViRegisters & ~Copyable>(
    unit: AmdViUnit, memory: inout M, registers: inout R
  ) -> Bool {
    if phase == .bound { return true }
    guard phase == .installed, memory.word(entry) == translation,
      unit.execute(.device(device), nil, registers: &registers, memory: &memory)
    else { return false }
    phase = .bound
    return true
  }
  public mutating func retire<M: AmdViMemory & ~Copyable, R: AmdViRegisters & ~Copyable>(
    deviceStoppedAndDrained: Bool, unit: AmdViUnit, memory: inout M, registers: inout R
  ) -> Bool {
    guard deviceStoppedAndDrained else { return false }
    if phase == .installed || phase == .bound {
      guard memory.word(entry) == translation, memory.word(entry + 8) == control,
        memory.publish(entry, AmdViUnit.blocked)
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
      guard
        unit.execute(
          .domain(domain), shared ? .guestAll(domain, 0) : nil, registers: &registers,
          memory: &memory)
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
      guard memory.word(entry) == AmdViUnit.blocked, memory.word(entry + 8) == control,
        memory.publish(entry + 8, 0)
      else { return false }
      phase = .retired
    }
    return true
  }
}
