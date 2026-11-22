/// Where one interrupt pin of the devices in one slot of a PCI bus is wired.
import TarwinDevice

public struct AcpiPciRoute: Equatable, Sendable {
  /// The device number on the bus below the bridge.
  public let device: UInt8
  /// 0 for INTA through 3 for INTD.
  public let pin: UInt8
  /// The global system interrupt and how it signals; nil when the pin goes
  /// through an interrupt link device that firmware left disabled or
  /// without an interrupt, so the pin delivers nothing.
  public let interrupt: AcpiInterruptResource?
  public init(device: UInt8, pin: UInt8, interrupt: AcpiInterruptResource?) {
    self.device = device
    self.pin = pin
    self.interrupt = interrupt
  }
}

/// The interrupt routing of the bus below one PCI bridge (`_PRT`).
public struct AcpiPciRouting: Equatable, Sendable {
  /// Indexed by device and pin; an absent entry is a pin firmware does not
  /// describe.
  private var slots: [AcpiPciRoute?]
  public private(set) var count = 0

  init() { slots = Array(repeating: nil, count: 32 * 4) }

  public func route(device: UInt8, pin: UInt8) -> AcpiPciRoute? {
    guard device < 32, pin < 4 else { return nil }
    return slots[Int(device) * 4 + Int(pin)]
  }

  /// Every described pin, by device then pin.
  public var routes: [AcpiPciRoute] { slots.compactMap { $0 } }

  mutating func add(_ route: AcpiPciRoute) {
    let index = Int(route.device) * 4 + Int(route.pin)
    // Firmware tables repeat entries; the first one is the routing.
    guard slots[index] == nil else { return }
    slots[index] = route
    count += 1
  }
}

/// The pin a function's interrupt arrives on at the far side of the
/// PCI-to-PCI bridge above it, when that bridge has no routing of its own
/// (PCI-to-PCI Bridge Architecture Specification 1.2 §9.1). `pin` is 0 for
/// INTA; `device` is the function's device number on the bridge's
/// secondary bus.
public func pciBridgePin(device: UInt8, pin: UInt8) -> UInt8 { (pin &+ device) & 3 }

/// The interrupt model `\_PIC` announces to firmware (ACPI 6.5 §5.8.1).
public enum AcpiInterruptModel: UInt64, Sendable {
  case pic = 0
  case apic = 1
  case sapic = 2
}

/// How many routed pins arrive on each interrupt: what the choice of an
/// interrupt for a disabled link is balanced against.
public struct AcpiInterruptLoad: Equatable, Sendable {
  private var counts: [UInt32: Int] = [:]
  public init() {}
  /// Counts one more pin (or other user, such as a legacy device the
  /// caller knows of) on `interrupt`.
  public mutating func add(_ interrupt: UInt32) { counts[interrupt, default: 0] += 1 }
  public func pins(on interrupt: UInt32) -> Int { counts[interrupt] ?? 0 }
  mutating func add(_ other: borrowing AcpiInterruptLoad) {
    for (interrupt, pins) in other.counts { counts[interrupt, default: 0] += pins }
  }
}

extension AcpiInterpreter {
  /// Tells firmware which interrupt model the kernel uses, before any
  /// `_PRT` is read: routing tables commonly differ by model. A machine
  /// without `\_PIC` has one model and the call succeeds.
  public mutating func selectInterruptModel(_ model: AcpiInterruptModel) -> Result<Void, AcpiError>
  {
    guard frames.isEmpty else { return .failure(.notFound) }
    guard let method = child(0, acpiSegment("_PIC")) else { return .success(()) }
    switch evaluate(id(method), [.integer(model.rawValue)]) {
    case .success: return .success(())
    case .failure(let error): return .failure(error)
    }
  }

  /// The interrupt routing of the bus below `bridge`, nil when the bridge
  /// has no `_PRT` (its functions' pins are then routed by the bridge
  /// above after `pciBridgePin`). An entry names a global system interrupt
  /// directly, which PCI wires level-triggered, active low and shared, or
  /// an interrupt link device, whose current setting (`_CRS`) is read
  /// once. The table is accepted whole or not at all: a malformed entry
  /// fails it, because a wrong routing delivers one device's interrupts to
  /// another's driver. A link firmware left disabled is reported as a pin
  /// that delivers nothing; nothing is changed.
  public mutating func interruptRouting(of bridge: AcpiNodeID)
    -> Result<AcpiPciRouting?, AcpiError>
  {
    var load = AcpiInterruptLoad()
    return routing(of: bridge, program: false, &load)
  }

  /// The same routing, after giving every link the table uses that
  /// firmware left disabled an interrupt: of the ones the link offers
  /// (`_PRS`), the one the fewest pins in `load` already arrive on, the
  /// earliest offered among equals; it is set with `_SRS` and the link is
  /// read back, so the route is what firmware then reports, and a link
  /// that offers nothing, cannot be set or stays disabled still delivers
  /// nothing. A link firmware already enabled is left as it is: devices
  /// may be using it. Every routed pin is added to `load`, so one value
  /// carried across all the machine's bridges spreads the links' pins
  /// over the interrupts. The table is checked whole before any link is
  /// set; a link method that then fails fails the routing, and links set
  /// before it stay set.
  public mutating func interruptRouting(
    of bridge: AcpiNodeID, programming load: inout AcpiInterruptLoad
  ) -> Result<AcpiPciRouting?, AcpiError> {
    routing(of: bridge, program: true, &load)
  }

  private mutating func routing(
    of bridge: AcpiNodeID, program: Bool, _ load: inout AcpiInterruptLoad
  ) -> Result<AcpiPciRouting?, AcpiError> {
    guard frames.isEmpty, var node = live(bridge) else { return .failure(.notFound) }
    while case .alias(let target) = nodes[Int(node)].object { node = target }
    guard hasChild(node, acpiSegment("_PRT")) else { return .success(nil) }
    let table: AcpiValue?
    switch runChild(node, acpiSegment("_PRT")) {
    case .failure(let error): return .failure(error)
    case .success(let value): table = value
    }
    guard case .package(let entries)? = table else { return .failure(.type) }
    // Links already read, by node: a link usually serves many entries.
    var links: [Int32: [AcpiInterruptResource]?] = [:]
    // Each entry's route, and the link of one still waiting to be set.
    var routes: [AcpiPciRoute] = []
    var waiting: [(entry: Int, link: Int32)] = []
    for entry in entries.elements {
      guard case .package(let fields) = entry, fields.elements.count == 4,
        case .integer(let address) = fields.elements[0], address >> 16 < 32,
        case .integer(let pin) = fields.elements[1], pin < 4,
        case .integer(let index) = fields.elements[3]
      else { return .failure(.type) }
      let device = UInt8(address >> 16)
      let link: Int32?
      switch fields.elements[2] {
      case .integer(0): link = nil
      case .reference(.node(let id)):
        guard let found = live(id) else { return .failure(.notFound) }
        link = found
      case .reference(.unresolved(let path, let scope)):
        guard let id = lookup(path.bytes, from: scope), let found = live(id) else {
          return .failure(.notFound)
        }
        link = found
      default: return .failure(.type)
      }
      guard var link else {
        guard index <= UInt64(UInt32.max) else { return .failure(.range) }
        routes.append(
          AcpiPciRoute(
            device: device, pin: UInt8(pin),
            interrupt: AcpiInterruptResource(
              number: UInt32(index), levelTriggered: true, activeLow: true, shared: true,
              wakeCapable: false)))
        continue
      }
      while case .alias(let target) = nodes[Int(link)].object { link = target }
      guard case .device = nodes[Int(link)].object else { return .failure(.type) }
      let settings: [AcpiInterruptResource]?
      if let known = links[link] {
        settings = known
      } else {
        switch linkSettings(link) {
        case .failure(let error): return .failure(error)
        case .success(let read): settings = read
        }
        links[link] = settings
      }
      guard let settings else {
        if program {
          // A link is set to one interrupt, so only its first can be named:
          // any other index would fail the table once the link is set.
          guard index == 0 else { return .failure(.range) }
          waiting.append((routes.count, link))
        }
        routes.append(AcpiPciRoute(device: device, pin: UInt8(pin), interrupt: nil))
        continue
      }
      guard index < UInt64(settings.count) else { return .failure(.range) }
      routes.append(AcpiPciRoute(device: device, pin: UInt8(pin), interrupt: settings[Int(index)]))
    }
    var routing = AcpiPciRouting()
    if !program {
      for route in routes { routing.add(route) }
      return .success(routing)
    }
    // What the table already routes counts before any link is chosen. This
    // table's pins are kept apart until it is routed whole, so a failure
    // leaves `load` as it was without copying it.
    var chosen = AcpiInterruptLoad()
    for route in routes { if let interrupt = route.interrupt { chosen.add(interrupt.number) } }
    var set: [Int32: AcpiInterruptResource?] = [:]
    for (entry, link) in waiting {
      let interrupt: AcpiInterruptResource?
      if let known = set[link] {
        interrupt = known
      } else {
        switch self.program(link, load, chosen) {
        case .failure(let error): return .failure(error)
        case .success(let now): interrupt = now
        }
        set[link] = interrupt
      }
      guard let interrupt else { continue }
      chosen.add(interrupt.number)
      routes[entry] = AcpiPciRoute(
        device: routes[entry].device, pin: routes[entry].pin, interrupt: interrupt)
    }
    for route in routes { routing.add(route) }
    load.add(chosen)
    return .success(routing)
  }

  /// Sets a disabled link to the least loaded interrupt it offers and
  /// returns what it then delivers, nil when it cannot be set.
  private mutating func program(
    _ link: Int32, _ load: borrowing AcpiInterruptLoad, _ table: borrowing AcpiInterruptLoad
  ) -> Result<AcpiInterruptResource?, AcpiError> {
    switch status(link) {
    case .failure(let error): return .failure(error)
    case .success(let status): guard status.present else { return .success(nil) }
    }
    guard let set = child(link, acpiSegment("_SRS")), hasChild(link, acpiSegment("_PRS")) else {
      return .success(nil)
    }
    let template: [UInt8]
    switch runChild(link, acpiSegment("_PRS")) {
    case .failure(let error): return .failure(error)
    case .success(.some(.buffer(let possible))): template = possible.bytes
    case .success: return .failure(.type)
    }
    guard let resources = acpiResources(template) else { return .failure(.malformed) }
    var best: (choice: Int, pins: Int)? = nil
    var choice = 0
    for resource in resources {
      guard case .interrupt(let interrupt) = resource else { continue }
      let pins = load.pins(on: interrupt.number) + table.pins(on: interrupt.number)
      if best == nil || pins < best!.pins { best = (choice, pins) }
      choice += 1
    }
    guard let best else { return .success(nil) }
    guard let setting = acpiInterruptSetting(template, choice: best.choice) else {
      return .failure(.malformed)
    }
    if case .failure(let error) = evaluate(id(set), [.buffer(AcpiBytes(setting))]) {
      return .failure(error)
    }
    switch linkSettings(link) {
    case .failure(let error): return .failure(error)
    case .success(let settings): return .success(settings?.first)
    }
  }

  /// The interrupts an interrupt link device currently delivers, nil when
  /// it is disabled or set to none.
  private mutating func linkSettings(_ link: Int32)
    -> Result<[AcpiInterruptResource]?, AcpiError>
  {
    switch status(link) {
    case .failure(let error): return .failure(error)
    case .success(let status):
      guard status.present, status.enabled else { return .success(nil) }
    }
    switch runChild(link, acpiSegment("_CRS")) {
    case .failure(let error): return .failure(error)
    case .success(.some(.buffer(let template))):
      guard let resources = acpiResources(template.bytes) else { return .failure(.malformed) }
      var interrupts: [AcpiInterruptResource] = []
      for resource in resources {
        if case .interrupt(let interrupt) = resource { interrupts.append(interrupt) }
      }
      return .success(interrupts.isEmpty ? nil : interrupts)
    case .success: return .failure(.type)
    }
  }
}
