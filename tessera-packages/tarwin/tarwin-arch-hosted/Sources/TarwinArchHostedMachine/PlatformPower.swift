import KCore

// The power domains and reset lines of a board's devices (Tarwin.md
// sections 19.2, 19.6 and 26.3): what `DeviceSlot.setPowerState` reaches
// "through ACPI or device-tree power domains", and what a platform reset
// of one device is, for the devices firmware describes at fixed addresses.
//
// A `HostedPowerController` is a block of registers, a request, a state
// and a reset register a domain, as the power management unit of a SoC
// has them. A device behind a domain (`gate`) is there only while its
// domain is: a domain rises for as long as the hardware states after the
// kernel asks for it, and only once the domain above it is up; a device
// whose domain is not up, or whose reset line is held, answers nothing;
// and what a device held is gone when its domain goes down or its reset
// line is pulled. The kernel therefore has to do what it does on
// hardware: power the domains from the top, wait for the state it reads
// back, and take a device for reset after either.
//
// The firmware tables state it both ways: the tree names the controller
// and each device's `power-domains` and `resets`, and the ACPI namespace
// gives each such device `_PS0`, `_PS3`, `_PSC` and `_RST` over the same
// registers (`FirmwareTree.swift`, `FirmwareACPI.swift`).

/// One power domain of a controller.
public struct HostedPowerDomainDescription: Equatable, Sendable {
  /// The domain this one is fed from, an earlier one of the controller;
  /// nil for a domain fed by the board.
  public var parent: Int?
  /// Counter ticks from the request, or from the parent coming up when
  /// that is later, until the domain is up.
  public var riseTicks: UInt64
  /// Whether firmware leaves the domain requested, and so up, at boot.
  public var onAtBoot: Bool

  public init(parent: Int? = nil, riseTicks: UInt64 = 0, onAtBoot: Bool = false) {
    self.parent = parent
    self.riseTicks = riseTicks
    self.onAtBoot = onAtBoot
  }
}

/// How a device lost what it held.
public enum HostedPowerLoss: Equatable, Sendable {
  /// Its domain, or one above it, went down.
  case power
  /// Its reset line was pulled.
  case reset
}

/// The power and reset controller of one machine: a `HostedDeviceRegisters`
/// device of `registerBytes`. Registers are four bytes wide; an access of
/// another width reads zero, stores nothing and is counted.
///
/// | Offset | Register |
/// |---|---|
/// | 0x00 | identification (read-only): the number of domains in bits 0 to 15, revision 1 in bits 16 to 23 |
/// | 0x40 + 0x20 n | request: bit 0 asks for domain n |
/// | 0x44 + 0x20 n | state (read-only): 0 when the domain is up, 3 when it is not, the device power states they are |
/// | 0x48 + 0x20 n | reset: bit 0 holds the domain's reset line; writing bit 1 pulls it once and reads back zero |
/// | 0x4C + 0x20 n | flags (read-only): bit 0 requested, bit 1 rising, bit 2 waiting for a domain above |
/// | 0x50 + 0x20 n | parent (read-only): the domain above, all ones for none |
/// | 0x54 + 0x20 n | rise (read-only): microseconds a rise takes, rounded up, saturating |
public final class HostedPowerController: HostedDeviceRegisters, @unchecked Sendable {
  /// The most domains a controller has: what the identification holds.
  public static var maximumDomains: Int { 4096 }
  static let firstDomainOffset: UInt64 = 0x40
  static let domainBytes: UInt64 = 0x20

  public let machine: HostedMachine
  public let domains: [HostedPowerDomainDescription]

  private struct Domain {
    var requested: Bool
    /// The machine counter at the request; zero for firmware's.
    var requestedAt: UInt64
    var held = false
    var children: [Int] = []
    var gates: [HostedGatedDevice] = []
    var cycles: UInt64 = 0
    var resets: UInt64 = 0
  }

  private let lock = HostMonitor()
  private var state: [Domain]
  private let invalid = KernelAtomicUInt64(0)

  /// Nil for no domain or more than `maximumDomains`, or a parent that is
  /// not an earlier domain.
  public init?(machine: HostedMachine, domains: [HostedPowerDomainDescription]) {
    guard !domains.isEmpty, domains.count <= Self.maximumDomains else { return nil }
    var state: [Domain] = []
    state.reserveCapacity(domains.count)
    for (index, domain) in domains.enumerated() {
      if let parent = domain.parent {
        guard parent >= 0, parent < index else { return nil }
        state[parent].children.append(index)
      }
      // Firmware brought up what it left on before the kernel was
      // entered: a request at zero.
      state.append(Domain(requested: domain.onAtBoot, requestedAt: 0))
    }
    self.machine = machine
    self.domains = domains
    self.state = state
  }

  /// Bytes of registers the block has, whole 4 KiB pages.
  public var registerBytes: UInt64 {
    (Self.firstDomainOffset + Self.domainBytes * UInt64(domains.count) + 4095) & ~4095
  }

  /// The address of domain `index`'s request register in the block; the
  /// state, reset, flags, parent and rise registers follow, four bytes each.
  public static func registerOffset(ofDomain index: Int) -> UInt64 {
    firstDomainOffset + domainBytes * UInt64(index)
  }

  // MARK: What is up

  /// When domain `index` is up: nil while it, or a domain above it, is not
  /// requested. The cost is the depth of the hierarchy. Under the lock.
  private func upAt(_ index: Int) -> UInt64? {
    guard state[index].requested else { return nil }
    var above: UInt64 = 0
    if let parent = domains[index].parent {
      guard let up = upAt(parent) else { return nil }
      above = up
    }
    // The rise begins at the request, or when the domain above is up.
    // What firmware left on (a request at zero, under nothing later) was
    // up before the kernel was entered.
    let start = max(above, state[index].requestedAt)
    guard start != 0 else { return 0 }
    let (up, overflow) = start.addingReportingOverflow(domains[index].riseTicks)
    return overflow ? .max : up
  }

  /// Under the lock.
  private func isUp(_ index: Int, at now: UInt64) -> Bool {
    guard machine.resetState.loadSeqCst() == 0, let up = upAt(index) else { return false }
    return now >= up
  }

  /// Whether domain `index` is up now. False for a domain the controller
  /// lacks and on a machine that has reset.
  public func isUp(_ index: Int) -> Bool {
    guard index >= 0, index < domains.count else { return false }
    let now = machine.counter()
    return lock.withLock { isUp(index, at: now) }
  }

  /// Whether the kernel asked for domain `index`.
  public func isRequested(_ index: Int) -> Bool {
    guard index >= 0, index < domains.count else { return false }
    return lock.withLock { state[index].requested }
  }

  /// Whether domain `index`'s reset line is held.
  public func isHeldInReset(_ index: Int) -> Bool {
    guard index >= 0, index < domains.count else { return false }
    return lock.withLock { state[index].held }
  }

  /// How many times domain `index` was taken down by its own request.
  public func powerCycleCount(_ index: Int) -> UInt64 {
    guard index >= 0, index < domains.count else { return 0 }
    return lock.withLock { state[index].cycles }
  }

  /// How many times domain `index`'s reset line was pulled or taken hold of.
  public func resetCount(_ index: Int) -> UInt64 {
    guard index >= 0, index < domains.count else { return 0 }
    return lock.withLock { state[index].resets }
  }

  /// Accesses of a width the block does not take.
  public var invalidAccessCount: UInt64 { invalid.loadAcquire() }

  // MARK: Devices

  /// Puts a device model's registers behind domain `domain`: the result is
  /// what to map (`mapDeviceMemory`) instead of the model. `onStateLost`
  /// is told when the device loses what it held, on the thread whose
  /// store caused it, with no lock of the controller held. Nil for a
  /// domain the controller lacks.
  public func gate(
    _ registers: any HostedDeviceRegisters, domain: Int,
    onStateLost: (@Sendable (HostedPowerLoss) -> Void)? = nil
  ) -> HostedGatedDevice? {
    guard domain >= 0, domain < domains.count else { return nil }
    let gate = HostedGatedDevice(
      controller: self, domain: domain, registers: registers, onStateLost: onStateLost)
    lock.withLock { state[domain].gates.append(gate) }
    return gate
  }

  /// Whether a device of `domain` answers: its domain is up and its reset
  /// line is not held.
  func answers(_ domain: Int) -> Bool {
    let now = machine.counter()
    return lock.withLock { !state[domain].held && isUp(domain, at: now) }
  }

  /// The devices of `index` and of every requested domain below it: those
  /// that had power to lose. Under the lock.
  private func collect(below index: Int, into gates: inout [HostedGatedDevice]) {
    var pending = [index]
    while let current = pending.popLast() {
      gates.append(contentsOf: state[current].gates)
      for child in state[current].children where state[child].requested { pending.append(child) }
    }
  }

  // MARK: Registers

  /// Under the lock.
  private func register(_ offset: UInt64, at now: UInt64) -> UInt32 {
    if offset == 0 { return UInt32(domains.count) | 1 << 16 }
    guard offset >= Self.firstDomainOffset else { return 0 }
    let index = Int((offset - Self.firstDomainOffset) / Self.domainBytes)
    guard index < domains.count else { return 0 }
    switch (offset - Self.firstDomainOffset) % Self.domainBytes {
    case 0x00: return state[index].requested ? 1 : 0
    case 0x04: return isUp(index, at: now) ? 0 : 3
    case 0x08: return state[index].held ? 1 : 0
    case 0x0C:
      guard state[index].requested else { return 0 }
      if isUp(index, at: now) { return 1 }
      // Waiting while something above is not up; rising otherwise.
      let above = domains[index].parent.map { isUp($0, at: now) } ?? true
      return above ? 1 | 2 : 1 | 4
    case 0x10: return domains[index].parent.map { UInt32($0) } ?? .max
    case 0x14:
      let ticks = domains[index].riseTicks
      let microseconds = ticks / 1000 + (ticks % 1000 == 0 ? 0 : 1)
      return UInt32(exactly: microseconds) ?? .max
    default: return 0
    }
  }

  public func load(offset: UInt64, width: Int) -> UInt64 {
    guard width == 4 else {
      _ = invalid.wrappingAddRelease(1)
      return 0
    }
    let now = machine.counter()
    guard machine.resetState.loadSeqCst() == 0 else { return 0xFFFF_FFFF }
    return UInt64(lock.withLock { register(offset, at: now) })
  }

  public func store(offset: UInt64, width: Int, value: UInt64) {
    guard width == 4 else {
      _ = invalid.wrappingAddRelease(1)
      return
    }
    guard machine.resetState.loadSeqCst() == 0, offset >= Self.firstDomainOffset else { return }
    let index = Int((offset - Self.firstDomainOffset) / Self.domainBytes)
    guard index < domains.count else { return }
    let now = machine.counter()
    var lost: [HostedGatedDevice] = []
    var loss = HostedPowerLoss.power
    lock.lock()
    switch (offset - Self.firstDomainOffset) % Self.domainBytes {
    case 0x00:
      let request = value & 1 != 0
      if request, !state[index].requested {
        state[index].requested = true
        // Zero is firmware's "before the kernel": a request is later.
        state[index].requestedAt = max(now, 1)
      } else if !request, state[index].requested {
        collect(below: index, into: &lost)
        state[index].requested = false
        state[index].cycles &+= 1
      }
    case 0x08:
      let hold = value & 1 != 0
      let pull = value & 2 != 0 || (hold && !state[index].held)
      state[index].held = hold
      if pull {
        state[index].resets &+= 1
        // A reset line reaches the devices of its own domain, and only
        // those with power have anything to lose.
        if state[index].requested {
          lost = state[index].gates
          loss = .reset
        }
      }
    default: break
    }
    lock.unlock()
    for gate in lost { gate.onStateLost?(loss) }
  }
}

/// A device model's registers behind a power domain. While the domain is
/// not up, or its reset line is held, the device is not there: a load
/// reads all ones, a store is lost, and either is counted.
public final class HostedGatedDevice: HostedDeviceRegisters, @unchecked Sendable {
  public let controller: HostedPowerController
  public let domain: Int
  public let registers: any HostedDeviceRegisters
  let onStateLost: (@Sendable (HostedPowerLoss) -> Void)?
  private let unanswered = KernelAtomicUInt64(0)

  init(
    controller: HostedPowerController, domain: Int, registers: any HostedDeviceRegisters,
    onStateLost: (@Sendable (HostedPowerLoss) -> Void)?
  ) {
    self.controller = controller
    self.domain = domain
    self.registers = registers
    self.onStateLost = onStateLost
  }

  /// Whether the device answers now: what a device model asks before it
  /// raises its interrupt or masters the bus.
  public var isPowered: Bool { controller.answers(domain) }

  /// Accesses made while the device was not there: a kernel that orders
  /// power, reset and access correctly makes none.
  public var unansweredAccessCount: UInt64 { unanswered.loadAcquire() }

  public func load(offset: UInt64, width: Int) -> UInt64 {
    guard controller.answers(domain) else {
      _ = unanswered.wrappingAddRelease(1)
      return width >= 8 ? .max : (1 << (8 * UInt64(width))) - 1
    }
    return registers.load(offset: offset, width: width)
  }

  public func store(offset: UInt64, width: Int, value: UInt64) {
    guard controller.answers(domain) else {
      _ = unanswered.wrappingAddRelease(1)
      return
    }
    registers.store(offset: offset, width: width, value: value)
  }
}

/// A power controller as the firmware tables state it: the block and
/// where its registers are.
public struct HostedFirmwarePowerController: Sendable {
  public let controller: HostedPowerController
  public let base: UInt64

  /// Nil for a base that is not a multiple of a 4 KiB page.
  public init?(controller: HostedPowerController, base: UInt64) {
    guard base & 0xFFF == 0 else { return nil }
    self.controller = controller
    self.base = base
  }

  var decoded: HostedFirmwareRange? {
    HostedFirmwareRange(base: base, byteCount: controller.registerBytes)
  }
}

extension HostedMachine {
  /// The registers of the board's power controller, none for a board
  /// without one. Nil when the board's power cannot be described: a
  /// controller of another machine or one whose registers run past the
  /// address space, or a device in a domain the board's controller lacks.
  func firmwarePower(_ board: HostedFirmwareDescription) -> [HostedFirmwareRange]? {
    let count = board.powerController?.controller.domains.count ?? 0
    for device in board.devices {
      if let domain = device.powerDomain {
        guard domain >= 0, domain < count else { return nil }
      }
    }
    guard let power = board.powerController else { return [] }
    guard power.controller.machine === self, let range = power.decoded else { return nil }
    return [range]
  }
}
