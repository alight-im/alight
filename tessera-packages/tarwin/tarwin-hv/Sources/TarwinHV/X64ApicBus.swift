// The local APICs of one machine and the message routing between them
// (decision HV-024). The bus owns one APIC per vCPU in arrays sized at
// machine creation, so it is built only where the kernel heap exists; the
// allocation-free probes under tests/StageTwoHarness leave this file out.

/// The local APICs of one machine and the routing between them.
public struct X64ApicBus: Sendable {
  public private(set) var apics: [X64LocalApicRegisters]
  /// CPUs that took INIT (or were never started) and run nothing until a
  /// startup message arrives.
  public private(set) var waitingForStartup: [Bool]
  /// CPU indices in identifier order, so a message to one identifier finds
  /// its CPU without visiting the others.
  private let byIdentifier: [Int]

  /// `identifiers[index]` is vCPU `index`'s APIC identifier; `running`
  /// says which CPUs the machine starts itself (the boot set). The first
  /// is the boot processor. Identifiers are distinct.
  public init?(identifiers: [UInt32], running: [Bool]) {
    guard !identifiers.isEmpty, identifiers.count == running.count else { return nil }
    var made: [X64LocalApicRegisters] = []
    made.reserveCapacity(identifiers.count)
    for (index, identifier) in identifiers.enumerated() {
      guard !identifiers[..<index].contains(identifier),
        let apic = X64LocalApicRegisters(identifier: identifier, bootProcessor: index == 0)
      else { return nil }
      made.append(apic)
    }
    apics = made
    waitingForStartup = running.map { !$0 }
    byIdentifier = identifiers.indices.sorted { identifiers[$0] < identifiers[$1] }
  }

  /// The CPU with APIC identifier `identifier`.
  public func cpu(identifier: UInt32) -> Int? {
    var low = 0
    var high = byIdentifier.count
    while low < high {
      let middle = (low + high) / 2
      let found = apics[byIdentifier[middle]].identifier
      if found == identifier { return byIdentifier[middle] }
      if found < identifier { low = middle + 1 } else { high = middle }
    }
    return nil
  }

  /// Run `body` on one CPU's APIC: a register access, an acknowledge, a
  /// timer advance. A `.send` it returns is routed with `send`.
  public mutating func access<Result>(
    cpu: Int, _ body: (inout X64LocalApicRegisters) -> Result
  ) -> Result {
    body(&apics[cpu])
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
    if apic.destinationFormat >> 28 == 0xf { return own & wanted != 0 }
    if wanted == 0xff { return true }
    return own & 0xf0 == wanted & 0xf0 && own & wanted & 0x0f != 0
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
      for cpu in apics.indices where addressed(cpu) && apics[cpu].softwareEnabled {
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
        for member in 0..<UInt32(16) where message.destination >> member & 1 != 0 {
          let identifier = (message.destination >> 16) << 4 | member
          if let cpu = cpu(identifier: identifier), addressed(cpu) {
            deliver(message, to: cpu, effect: effect)
          }
        }
        return
      }
    }
    for cpu in apics.indices where addressed(cpu) { deliver(message, to: cpu, effect: effect) }
  }

  private mutating func deliver(_ message: X64Ipi, to cpu: Int, effect: (X64IpiEffect) -> Void) {
    switch message.kind {
    case .fixed, .lowestPriority:
      if apics[cpu].accept(vector: message.vector, levelTriggered: message.levelTriggered) {
        effect(.interrupt(cpu: cpu))
      }
    case .nmi:
      // A CPU waiting for startup takes nothing but the startup message.
      guard !waitingForStartup[cpu] else { return }
      apics[cpu].acceptNmi()
      effect(.nmi(cpu: cpu))
    case .initialize:
      apics[cpu].reset(powerOn: false)
      waitingForStartup[cpu] = true
      effect(.initialized(cpu: cpu))
    case .startup:
      // Only a CPU that took INIT starts; a running one ignores it.
      guard waitingForStartup[cpu] else { return }
      waitingForStartup[cpu] = false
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
