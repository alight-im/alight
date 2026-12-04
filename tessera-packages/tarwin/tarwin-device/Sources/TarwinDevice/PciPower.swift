// The PCI power-management endpoint of `DeviceSlot.setPowerState` (Tarwin.md
// §19.2). The generic `DevicePowerController` owns slot serialization and
// power-domain ordering; this file owns the PCI half: capability discovery,
// the D0-D3hot PMCSR state machine, the mandatory transition delays and the
// D3cold split between bus power and main power.
//
// Nothing here sleeps, allocates or holds a lock. A transition is polled to
// completion through the same idempotent `DevicePowerHardware` methods as a
// platform endpoint. The caller serializes the function's configuration space
// under the hotplug/configuration lock.

/// Whether main power is on. `uncertain` is completion uncertainty, never a
/// guess; `unpowered` means configuration space is inaccessible because the
/// function is in D3cold.
public enum PciPowerDomainRead: Equatable {
  case uncertain
  case powered
  case unpowered
}

/// The ACPI/device-tree power domain of one isolation group. Implementations
/// are idempotent. A completed power-on includes the platform's power-up and
/// configuration-readiness delay; a completed power-off includes its power-down
/// delay. `separatesD3cold` is true only when the domain removes main power
/// from exactly this isolation group, never a shared rail whose removal would
/// power off another group.
public protocol PciPowerDomain: ~Copyable {
  var separatesD3cold: Bool { get }
  mutating func setPowered(_ powered: Bool) -> DeviceControlCompletion
  mutating func readPower() -> PciPowerDomainRead
}

/// A function without a controllable power rail. It keeps the function
/// powered and makes D3cold unsupported.
public struct PciNoPowerDomain: PciPowerDomain {
  public let separatesD3cold = false
  public init() {}
  public mutating func setPowered(_ powered: Bool) -> DeviceControlCompletion {
    powered ? .complete : .unsupported
  }
  public mutating func readPower() -> PciPowerDomainRead { .powered }
}

/// Mediated configuration access and the clock for one PCI function's power
/// transitions. Accesses are synchronous, little endian and naturally aligned.
public protocol PciPowerBus: ~Copyable {
  /// Monotonic nanoseconds.
  func now() -> UInt64
  /// One dword, nil when the target did not answer (no completion, or a
  /// configuration-request-retry answer).
  mutating func read32(_ offset: UInt32) -> UInt32?
  /// One word. False means the write did not complete; the caller treats that
  /// as a hardware fault rather than assuming whether the device acted.
  mutating func write16(_ offset: UInt32, _ value: UInt16) -> Bool
}

/// What enumeration learned about a function's PCI Power Management
/// capability. `capability == 0` means the function has no usable power
/// capability and therefore only D0 is representable.
public struct PciPowerFacts: Equatable, Sendable {
  /// Offset of the PCI Power Management capability, or zero when absent.
  public let capability: UInt8
  /// DevicePowerState bits the bus mechanism supports. A PM-capable function
  /// always has D0 and D3hot; PMC advertises D1 and D2 individually.
  public let busSupported: UInt8
  /// The PMC version field (0...3). A later version is rejected during
  /// discovery rather than interpreted by rules written for an older one.
  public let version: UInt8
  /// PME support as DevicePowerState bits: PMC bits 11...15 shifted down to
  /// states D0...D3cold. This is evidence for inventory and wake policy; the
  /// power-transition machine never uses it as authority to wake.
  public let pmeSupport: UInt8

  public init(capability: UInt8, busSupported: UInt8, version: UInt8, pmeSupport: UInt8) {
    self.capability = capability
    self.busSupported = busSupported
    self.version = version
    self.pmeSupport = pmeSupport
  }

  /// The support mask the registry and slot may expose. D3cold exists only
  /// when this function has PCI bus power management and its power domain can
  /// remove exactly this isolation group's main power.
  public func supportedMask(domainSeparatesD3cold: Bool) -> UInt8 {
    guard capability != 0 else { return DevicePowerState.d0.bit }
    var mask = busSupported
    if domainSeparatesD3cold { mask |= DevicePowerState.d3cold.bit }
    return mask
  }

  /// Read the function's capability list. `read` is a mediated read of an
  /// aligned dword of the function, nil when it did not answer. Nil means the
  /// function is absent, its list is malformed, or its PM capability uses a
  /// version this kernel does not know; such a function is not given power
  /// access rather than being driven by guessed register rules.
  public static func discover(read: (UInt32) -> UInt32?) -> PciPowerFacts? {
    guard let identity = read(0), identity & 0xffff != 0xffff, let status = read(4) else {
      return nil
    }
    guard status & 0x0010_0000 != 0 else {
      return PciPowerFacts(
        capability: 0, busSupported: DevicePowerState.d0.bit, version: 0, pmeSupport: 0)
    }
    guard let first = read(0x34) else { return nil }
    var at = first & 0xfc
    // 48 capabilities fit between 0x40 and 0x100; a longer walk is a loop.
    // Validate the whole chain even after power management is found: a loop
    // or duplicate behind it is malformed enumeration evidence, not something
    // a first-match scan may hide.
    var budget = 48
    var power: PciPowerFacts?
    while at != 0 {
      guard at >= 0x40, budget > 0, let head = read(at) else { return nil }
      budget -= 1
      if head & 0xff == 0x01 {
        guard power == nil else { return nil }
        let pmc = UInt16(truncatingIfNeeded: head >> 16)
        let version = pmc & 7
        guard version <= 3 else { return nil }
        var supported = DevicePowerState.d0.bit | DevicePowerState.d3hot.bit
        if pmc & 0x0200 != 0 { supported |= DevicePowerState.d1.bit }
        if pmc & 0x0400 != 0 { supported |= DevicePowerState.d2.bit }
        power = PciPowerFacts(
          capability: UInt8(at), busSupported: supported, version: UInt8(version),
          pmeSupport: UInt8(truncatingIfNeeded: pmc >> 11))
      }
      at = head >> 8 & 0xfc
    }
    return power ?? PciPowerFacts(
      capability: 0, busSupported: DevicePowerState.d0.bit, version: 0, pmeSupport: 0)
  }
}

/// One PCI function's power endpoint over a mediated configuration bus.
///
/// The PMCSR PowerState field carries only D0...D3hot. D3cold is the pair
/// "PMCSR in D3hot, then main power off"; power-up is the reverse under the
/// generic controller's ordering. Transitions obey PCI's direction rule:
/// from a low-power state software may enter D0 or a deeper state, but not a
/// shallower nonzero state directly. This endpoint therefore performs a
/// D3hot/D2-to-D1 style transition through D0 inside one logical slot power
/// transition; the intermediate D0 is never published as completion.
///
/// PCI PM 1.2's mandatory delays are enforced before the bus write is
/// complete: 200 us whenever D2 is entered or left, 10 ms whenever D3hot is
/// entered or left. A D3hot-to-D0 transition with No_Soft_Reset clear is then
/// given up to one second for configuration access to stop answering with
/// retry evidence. A mismatch after its mandatory delay is a hardware fault,
/// not silent evidence of the old state.
public struct PciFunctionPower<Bus: PciPowerBus & ~Copyable, Domain: PciPowerDomain & ~Copyable>:
  DevicePowerHardware, ~Copyable
{
  public static var d2TransitionNanoseconds: UInt64 { 200_000 }
  public static var d3hotTransitionNanoseconds: UInt64 { 10_000_000 }
  public static var configurationReadyNanoseconds: UInt64 { 1_000_000_000 }

  private enum WriteStep: Equatable {
    case idle
    case throughD0(
      target: DevicePowerState, busTarget: UInt8, readyAt: UInt64, giveUp: UInt64)
    case settling(
      target: DevicePowerState, busTarget: UInt8, readyAt: UInt64, giveUp: UInt64)
  }

  public var bus: Bus
  public var domain: Domain
  public let facts: PciPowerFacts
  private var step = WriteStep.idle

  public init(bus: consuming Bus, domain: consuming Domain, facts: PciPowerFacts) {
    self.bus = bus
    self.domain = domain
    self.facts = facts
  }

  public var supportsD3cold: Bool {
    facts.capability != 0 && domain.separatesD3cold
  }

  /// A power write is between its first PMCSR write and its completion
  /// evidence. `DevicePowerController` may hold a logical target before the
  /// first write; this property is the hardware sequence exclusion evidence.
  public var inProgress: Bool { step != .idle }

  private var controlOffset: UInt32 { UInt32(facts.capability) &+ 4 }

  private func busTarget(for target: DevicePowerState) -> UInt8 {
    target == .d3cold ? DevicePowerState.d3hot.rawValue : target.rawValue
  }

  private func transitionDelay(from source: UInt8, to target: UInt8) -> UInt64 {
    guard source != target else { return 0 }
    if source == DevicePowerState.d3hot.rawValue || target == DevicePowerState.d3hot.rawValue {
      return Self.d3hotTransitionNanoseconds
    }
    if source == DevicePowerState.d2.rawValue || target == DevicePowerState.d2.rawValue {
      return Self.d2TransitionNanoseconds
    }
    return 0
  }

  public mutating func configurePowerDomain(for target: DevicePowerState)
    -> DeviceControlCompletion
  {
    if target == .d3cold {
      guard domain.separatesD3cold else { return .unsupported }
      return domain.setPowered(false)
    }
    return domain.setPowered(true)
  }

  /// Write the control register without disturbing wake/data control bits.
  /// PME_Status is write-one-to-clear, so it is always written zero here:
  /// preserving a latched one would clear the very event wake policy owns.
  private mutating func writeState(_ state: UInt8, preserving pmcsr: UInt16) -> Bool {
    let preserved = pmcsr & ~(0x8000 | 0x0003)
    return bus.write16(controlOffset, preserved | UInt16(state))
  }

  private enum ControlRead {
    case wait
    case bad
    case value(UInt16)
  }

  private mutating func readControl(readyAt: UInt64, giveUp: UInt64) -> ControlRead {
    let now = bus.now()
    guard now >= readyAt else { return .wait }
    guard let word = bus.read32(controlOffset) else {
      return now >= giveUp ? .bad : .wait
    }
    let pmcsr = UInt16(truncatingIfNeeded: word)
    // An all-ones control word is configuration retry or removal evidence,
    // never a plausible power state: several bits in it are reserved zero.
    guard pmcsr != 0xffff else {
      return now >= giveUp ? .bad : .wait
    }
    return .value(pmcsr)
  }

  private mutating func failWrite() -> DeviceControlCompletion {
    step = .idle
    return .fault
  }

  /// Continue an incomplete write phase. At most three register-writing
  /// phases compose one logical operation: direct write, an intermediate D0,
  /// and the final nonzero write. Waiting polls touch only the clock until
  /// their mandatory delay has passed.
  private mutating func continueWrite() -> DeviceControlCompletion {
    var budget = 4
    while budget > 0 {
      budget -= 1
      switch step {
      case .idle:
        return .complete
      case .throughD0(let target, let busTarget, let readyAt, let giveUp):
        switch readControl(readyAt: readyAt, giveUp: giveUp) {
        case .wait:
          return .uncertain
        case .bad:
          return failWrite()
        case .value(let pmcsr):
          guard pmcsr & 3 == 0 else { return failWrite() }
          guard writeState(busTarget, preserving: pmcsr) else { return failWrite() }
          let now = bus.now()
          let delay = transitionDelay(from: 0, to: busTarget)
          step = .settling(
            target: target, busTarget: busTarget, readyAt: now &+ delay,
            giveUp: now &+ delay &+ Self.configurationReadyNanoseconds)
        }
      case .settling(_, let busTarget, let readyAt, let giveUp):
        switch readControl(readyAt: readyAt, giveUp: giveUp) {
        case .wait:
          return .uncertain
        case .bad:
          return failWrite()
        case .value(let pmcsr):
          guard pmcsr & 3 == UInt16(busTarget) else { return failWrite() }
          step = .idle
          return .complete
        }
      }
    }
    return failWrite()
  }

  public mutating func writeBusPower(_ target: DevicePowerState) -> DeviceControlCompletion {
    guard target != .d3cold || supportsD3cold else { return .unsupported }
    let busTarget = busTarget(for: target)
    guard facts.busSupported & (UInt8(1) << busTarget) != 0 else { return .unsupported }
    if step != .idle { return continueWrite() }
    guard facts.capability != 0 else {
      return busTarget == 0 ? .complete : .unsupported
    }

    // Domain power-up is the controller's first step for movement toward D0,
    // and a downward transition has not removed power yet. If it is off here
    // the sequencing contract was broken; do not probe configuration space.
    switch domain.readPower() {
    case .uncertain: return .uncertain
    case .unpowered: return .fault
    case .powered: break
    }
    guard let word = bus.read32(controlOffset) else { return .fault }
    let pmcsr = UInt16(truncatingIfNeeded: word)
    guard pmcsr != 0xffff else { return .fault }
    let current = UInt8(truncatingIfNeeded: pmcsr & 3)
    guard current != busTarget else { return .complete }

    if current > busTarget && busTarget != 0 {
      // PCI power management permits D0 or a deeper state from a low-power
      // state, never a shallower nonzero state directly. Pass through D0 as
      // part of this one serialized operation.
      guard writeState(0, preserving: pmcsr) else { return .fault }
      let now = bus.now()
      let delay = transitionDelay(from: current, to: 0)
      step = .throughD0(
        target: target, busTarget: busTarget, readyAt: now &+ delay,
        giveUp: now &+ delay &+ Self.configurationReadyNanoseconds)
      return continueWrite()
    }

    guard writeState(busTarget, preserving: pmcsr) else { return .fault }
    let now = bus.now()
    let delay = transitionDelay(from: current, to: busTarget)
    step = .settling(
      target: target, busTarget: busTarget, readyAt: now &+ delay,
      giveUp: now &+ delay &+ Self.configurationReadyNanoseconds)
    return continueWrite()
  }

  public mutating func readBusPower() -> DevicePowerRead {
    guard step == .idle else { return .uncertain }
    switch domain.readPower() {
    case .uncertain:
      return .uncertain
    case .unpowered:
      return .state(.d3cold)
    case .powered:
      guard facts.capability != 0 else { return .state(.d0) }
      guard let word = bus.read32(controlOffset) else { return .uncertain }
      let pmcsr = UInt16(truncatingIfNeeded: word)
      guard pmcsr != 0xffff else { return .uncertain }
      switch pmcsr & 3 {
      case 0: return .state(.d0)
      case 1: return .state(.d1)
      case 2: return .state(.d2)
      default: return .state(.d3hot)
      }
    }
  }
}
