// The local APICs of one machine and the message routing between them
// (decisions HV-024, HV-026). The bus is a view over storage its owner (the
// machine object) supplies at creation and keeps until every vCPU has
// stopped; the bus allocates nothing, so it builds in the kernel profile.

/// One CPU's APIC with its startup state.
public struct X64ApicSlot: Sendable {
  public var apic: X64LocalApicRegisters
  /// The CPU took INIT (or was never started) and runs nothing until a
  /// startup message arrives.
  public var waitingForStartup: Bool
}

/// The local APICs of one machine and the routing between them. A copy
/// names the same machine: the storage is the machine's, not the value's.
public struct X64ApicBus: @unchecked Sendable {
  private let slots: UnsafeMutablePointer<X64ApicSlot>
  /// CPU indices in identifier order, so a message to one identifier finds
  /// its CPU without visiting the others.
  private let byIdentifier: UnsafeMutablePointer<UInt32>
  public let count: Int

  /// One CPU's state read in place.
  public struct Apics {
    fileprivate let slots: UnsafeMutablePointer<X64ApicSlot>
    public let count: Int
    public var indices: Range<Int> { 0..<count }
    public subscript(cpu: Int) -> X64LocalApicRegisters {
      unsafeAddress {
        precondition(cpu >= 0 && cpu < count)
        return UnsafePointer(slots + cpu).pointer(to: \.apic)!
      }
    }
  }
  public struct StartupWaits {
    fileprivate let slots: UnsafeMutablePointer<X64ApicSlot>
    public let count: Int
    public subscript(cpu: Int) -> Bool {
      precondition(cpu >= 0 && cpu < count)
      return slots[cpu].waitingForStartup
    }
  }
  public var apics: Apics { Apics(slots: slots, count: count) }
  /// CPUs that took INIT (or were never started) and run nothing until a
  /// startup message arrives.
  public var waitingForStartup: StartupWaits { StartupWaits(slots: slots, count: count) }

  /// The most CPUs one bus routes between (the §23.3 vCPU bound).
  public static var cpuLimit: Int { 512 }
  /// The alignment `storage` must have.
  public static var storageAlignment: Int {
    MemoryLayout<X64ApicSlot>.alignment
  }
  private static var orderOffset: Int { MemoryLayout<X64ApicSlot>.stride }
  /// The bytes of storage a machine of `cpus` CPUs needs.
  public static func storageBytes(cpus: Int) -> Int {
    guard cpus > 0, cpus <= cpuLimit else { return 0 }
    return cpus * (MemoryLayout<X64ApicSlot>.stride + MemoryLayout<UInt32>.stride)
  }

  /// `identifier(index)` is vCPU `index`'s APIC identifier; `running(index)`
  /// says whether the machine starts that CPU itself (the boot set). The
  /// first is the boot processor. Identifiers are distinct. `storage` is
  /// at least `storageBytes(cpus:)` long, aligned to `storageAlignment`,
  /// and stays the bus's alone for as long as any copy of it is used.
  @unsafe public init?(
    storage: UnsafeMutableRawBufferPointer, cpus: Int, identifier: (Int) -> UInt32,
    running: (Int) -> Bool
  ) {
    let needed = Self.storageBytes(cpus: cpus)
    guard needed != 0, let base = storage.baseAddress, storage.count >= needed,
      Int(bitPattern: base) % Self.storageAlignment == 0
    else { return nil }
    let slots = base.bindMemory(to: X64ApicSlot.self, capacity: cpus)
    let order = (base + cpus * MemoryLayout<X64ApicSlot>.stride).bindMemory(
      to: UInt32.self, capacity: cpus)
    var index = 0
    while index < cpus {
      guard
        let apic = X64LocalApicRegisters(identifier: identifier(index), bootProcessor: index == 0)
      else { return nil }
      (slots + index).initialize(
        to: X64ApicSlot(apic: apic, waitingForStartup: !running(index)))
      order[index] = UInt32(index)
      index += 1
    }
    // Heap sort of the CPU indices by identifier: in place, and no worse
    // than n log n whatever order the machine numbers its CPUs in.
    func key(_ position: Int) -> UInt32 { slots[Int(order[position])].apic.identifier }
    func sift(_ start: Int, _ end: Int) {
      var root = start
      while true {
        var child = 2 * root + 1
        guard child < end else { return }
        if child + 1 < end, key(child) < key(child + 1) { child += 1 }
        guard key(root) < key(child) else { return }
        let held = order[root]
        order[root] = order[child]
        order[child] = held
        root = child
      }
    }
    var start = cpus / 2
    while start > 0 {
      start -= 1
      sift(start, cpus)
    }
    var end = cpus
    while end > 1 {
      end -= 1
      let held = order[0]
      order[0] = order[end]
      order[end] = held
      sift(0, end)
    }
    index = 1
    while index < cpus {
      guard key(index - 1) != key(index) else { return nil }
      index += 1
    }
    self.slots = slots
    byIdentifier = order
    count = cpus
  }

  /// The CPU with APIC identifier `identifier`.
  public func cpu(identifier: UInt32) -> Int? {
    var low = 0
    var high = count
    while low < high {
      let middle = (low + high) / 2
      let cpu = Int(byIdentifier[middle])
      let found = slots[cpu].apic.identifier
      if found == identifier { return cpu }
      if found < identifier { low = middle + 1 } else { high = middle }
    }
    return nil
  }

  /// Run `body` on one CPU's APIC: a register access, an acknowledge, a
  /// timer advance. A `.send` it returns is routed with `send`.
  /// Register set 4's startup bit for `cpu` (HV-028): a restored CPU that
  /// had taken INIT waits for its startup message again; one that had
  /// started does not.
  public mutating func restore(cpu: Int, waitingForStartup: Bool) {
    precondition(cpu >= 0 && cpu < count)
    slots[cpu].waitingForStartup = waitingForStartup
  }

  public mutating func access<Result>(
    cpu: Int, _ body: (inout X64LocalApicRegisters) -> Result
  ) -> Result {
    precondition(cpu >= 0 && cpu < count)
    return body(&slots[cpu].apic)
  }

  private func matches(_ message: X64Ipi, target: Int) -> Bool {
    let apic = apics[target]
    guard apic.mode != .disabled else { return false }
    let extended = apic.mode == .x2apic
    if !message.logical {
      if message.destination == (message.wide ? 0xffff_ffff : 0xff) { return true }
      return extended
        ? message.destination == apic.identifier : message.destination == apic.xapicIdentifier
    }
    if extended {
      let own = apic.logicalDestination
      return message.destination >> 16 == own >> 16 && message.destination & own & 0xffff != 0
    }
    let own = apic.logicalDestination >> 24
    let wanted = message.destination & 0xff
    let format = apic.destinationFormat >> 28
    if format == 0xf { return own & wanted != 0 }
    // Only the flat and cluster encodings are architectural logical-APIC
    // models. A reserved destination-format value is not a second spelling
    // of cluster mode; it names no logical membership at all.
    guard format == 0 else { return false }
    if wanted == 0xff { return true }
    return own & 0xf0 == wanted & 0xf0 && own & wanted & 0x0f != 0
  }

  /// Visit exactly the CPUs `message` addresses, with the same arbitration
  /// as delivery. The APIC is passed in place so hardware-composed paths can
  /// synchronize state without routing the message a second time.
  public mutating func forEachTarget(
    of message: X64Ipi, from sender: Int,
    _ body: (Int, inout X64LocalApicRegisters) -> Void
  ) {
    func addressed(_ cpu: Int) -> Bool {
      switch message.shorthand {
      case .current: return cpu == sender
      case .allIncludingSelf: return apics[cpu].mode != .disabled
      case .allExcludingSelf: return cpu != sender && apics[cpu].mode != .disabled
      case .none: return matches(message, target: cpu)
      }
    }
    if message.kind == .lowestPriority {
      // One target: the addressed, enabled APIC with the lowest processor
      // priority, the lowest index among equals.
      var chosen: Int?
      var cpu = 0
      while cpu < count {
        defer { cpu += 1 }
        guard addressed(cpu), apics[cpu].softwareEnabled else { continue }
        if let best = chosen, apics[best].processorPriority <= apics[cpu].processorPriority {
          continue
        }
        chosen = cpu
      }
      if let chosen { body(chosen, &slots[chosen].apic) }
      return
    }
    if message.shorthand == .none {
      // One identifier names at most one CPU, and an x2APIC logical
      // destination at most the sixteen of one cluster: neither visits
      // the rest of the machine.
      let broadcast: UInt32 = message.wide ? 0xffff_ffff : 0xff
      if !message.logical && message.destination != broadcast {
        if let cpu = cpu(identifier: message.destination), addressed(cpu) {
          body(cpu, &slots[cpu].apic)
        }
        return
      }
      if message.logical && message.wide {
        var member: UInt32 = 0
        while member < 16 {
          defer { member += 1 }
          guard message.destination >> member & 1 != 0 else { continue }
          let identifier = (message.destination >> 16) << 4 | member
          if let cpu = cpu(identifier: identifier), addressed(cpu) {
            body(cpu, &slots[cpu].apic)
          }
        }
        return
      }
    }
    var cpu = 0
    while cpu < count {
      if addressed(cpu) { body(cpu, &slots[cpu].apic) }
      cpu += 1
    }
  }

  /// Route a message `sender` wrote to its command register (the `.send`
  /// result of a register write). Each effect is reported once per target.
  public mutating func send(_ message: X64Ipi, from sender: Int, effect: (X64IpiEffect) -> Void) {
    func addressed(_ cpu: Int) -> Bool {
      switch message.shorthand {
      case .current: return cpu == sender
      case .allIncludingSelf: return apics[cpu].mode != .disabled
      case .allExcludingSelf: return cpu != sender && apics[cpu].mode != .disabled
      case .none: return matches(message, target: cpu)
      }
    }
    if message.kind == .lowestPriority {
      // One target: the addressed, enabled APIC with the lowest processor
      // priority, the lowest index among equals.
      var chosen: Int?
      var cpu = 0
      while cpu < count {
        defer { cpu += 1 }
        guard addressed(cpu), apics[cpu].softwareEnabled else { continue }
        if let best = chosen, apics[best].processorPriority <= apics[cpu].processorPriority {
          continue
        }
        chosen = cpu
      }
      if let chosen { deliver(message, to: chosen, effect: effect) }
      return
    }
    if message.shorthand == .none {
      // One identifier names at most one CPU, and an x2APIC logical
      // destination at most the sixteen of one cluster: neither visits
      // the rest of the machine.
      let broadcast: UInt32 = message.wide ? 0xffff_ffff : 0xff
      if !message.logical && message.destination != broadcast {
        if let cpu = cpu(identifier: message.destination), addressed(cpu) {
          deliver(message, to: cpu, effect: effect)
        }
        return
      }
      if message.logical && message.wide {
        var member: UInt32 = 0
        while member < 16 {
          defer { member += 1 }
          guard message.destination >> member & 1 != 0 else { continue }
          let identifier = (message.destination >> 16) << 4 | member
          if let cpu = cpu(identifier: identifier), addressed(cpu) {
            deliver(message, to: cpu, effect: effect)
          }
        }
        return
      }
    }
    var cpu = 0
    while cpu < count {
      if addressed(cpu) { deliver(message, to: cpu, effect: effect) }
      cpu += 1
    }
  }

  private mutating func deliver(_ message: X64Ipi, to cpu: Int, effect: (X64IpiEffect) -> Void) {
    switch message.kind {
    case .fixed, .lowestPriority:
      if slots[cpu].apic.accept(vector: message.vector, levelTriggered: message.levelTriggered) {
        effect(.interrupt(cpu: cpu))
      }
    case .nmi:
      // A CPU waiting for startup takes nothing but the startup message.
      guard !slots[cpu].waitingForStartup else { return }
      slots[cpu].apic.acceptNmi()
      effect(.nmi(cpu: cpu))
    case .initialize:
      slots[cpu].apic.reset(powerOn: false)
      slots[cpu].waitingForStartup = true
      effect(.initialized(cpu: cpu))
    case .startup:
      // Only a CPU that took INIT starts; a running one ignores it.
      guard slots[cpu].waitingForStartup else { return }
      slots[cpu].waitingForStartup = false
      effect(.started(cpu: cpu, vector: message.vector))
    case .smi:
      // No system-management mode is presented to the guest.
      break
    }
  }

  /// Deliver a device message (MSI) to the APICs it addresses.
  public mutating func deliver(
    address: UInt64, data: UInt64, effect: (X64IpiEffect) -> Void
  ) -> Bool {
    guard let decoded = X64InterruptMessage(address: address, data: data) else { return false }
    let command =
      decoded.vector | (decoded.lowestPriority ? 1 << 8 : 0)
      | (decoded.logicalDestination ? 1 << 11 : 0) | decoded.destination << 56
    guard let message = X64Ipi(command: command, wide: false) else { return false }
    send(message, from: 0, effect: effect)
    return true
  }
}
