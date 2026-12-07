/// The public face of the ACPI namespace: evaluation, initialization and
/// the device inventory section 19.1 enumerates.

/// A device's ACPI status (`_STA`, ACPI 6.5 §6.3.7).
import TarwinDevice

public struct AcpiStatus: Equatable, Sendable {
  public let bits: UInt32
  public var present: Bool { bits & 1 != 0 }
  public var enabled: Bool { bits & 2 != 0 }
  public var functioning: Bool { bits & 8 != 0 }

  /// Construct the raw `_STA` bit set; the convenience properties decode its
  /// architectural bits.
  public init(bits: UInt32) { self.bits = bits }
}

/// One device object of the ACPI namespace.
public struct AcpiDevice: Equatable, Sendable {
  public let node: AcpiNodeID
  /// The nearest enclosing device, nil directly under a scope. Interpreter
  /// node keys can be renumbered across hot-plug enumeration and are not
  /// hardware identity.
  public let parent: AcpiNodeID?
  /// The stable absolute namespace path of `parent` when one exists.
  public let parentPath: [UInt8]?
  /// The absolute path, for example `\_SB_.PCI0.ISA_.COM1`: the hardware
  /// bus-path evidence stable identity derivation uses.
  public let path: [UInt8]
  /// `_HID` as text (an EISA identifier is decoded, "PNP0A03").
  public let hardwareID: [UInt8]?
  public let compatibleIDs: [[UInt8]]
  /// `_UID` as text (an integer in decimal).
  public let uniqueID: [UInt8]?
  /// `_ADR`: the address on the parent bus.
  public let address: UInt64?
  public let status: AcpiStatus
  /// `_CRS` decoded; nil when the device has none.
  public let resources: [AcpiResource]?
  /// Segment and base bus when this is a PCI root bridge.
  public let pciRoot: AcpiPciRoot?
  /// Bit n set when the device can enter Dn (`_PSn` or `_PRn` exists; D0 is
  /// always possible).
  public let powerStates: UInt8
  /// `_PRW` exists: the device can wake the system.
  public let wakeCapable: Bool
  /// `_CCA`, nil when absent.
  public let dmaCoherent: Bool?
  /// Device properties decoded from `_DSD`; empty when the device has none.
  public let properties: [AcpiDeviceProperty]
  /// A method this entry needed failed: the fields that depend on it are
  /// absent and the device must not be handed to a driver.
  public let faulted: Bool

  /// Construct one namespace device inventory entry. This initializer is
  /// public so firmware front ends and their parity tests can represent the
  /// exact inventory row they decoded rather than depending on ACPI-table
  /// fixture construction for every consumer contract.
  public init(
    node: AcpiNodeID, parent: AcpiNodeID?, path: [UInt8], hardwareID: [UInt8]?,
    compatibleIDs: [[UInt8]], uniqueID: [UInt8]?, address: UInt64?, status: AcpiStatus,
    resources: [AcpiResource]?, pciRoot: AcpiPciRoot?, powerStates: UInt8,
    wakeCapable: Bool, dmaCoherent: Bool?, properties: [AcpiDeviceProperty], faulted: Bool,
    parentPath: [UInt8]? = nil
  ) {
    self.node = node
    self.parent = parent
    self.parentPath = parentPath
    self.path = path
    self.hardwareID = hardwareID
    self.compatibleIDs = compatibleIDs
    self.uniqueID = uniqueID
    self.address = address
    self.status = status
    self.resources = resources
    self.pciRoot = pciRoot
    self.powerStates = powerStates
    self.wakeCapable = wakeCapable
    self.dmaCoherent = dmaCoherent
    self.properties = properties
    self.faulted = faulted
  }
}

public struct AcpiPciRoot: Equatable, Sendable {
  public let segment: UInt16
  public let bus: UInt8
  public init(segment: UInt16, bus: UInt8) {
    self.segment = segment
    self.bus = bus
  }
}

extension AcpiDevice {
  /// The memory ranges this device itself decodes: fixed memory descriptors
  /// and consumed memory address ranges, never a bridge's forwarded windows.
  public var memory: [(base: UInt64, length: UInt64)] {
    var ranges: [(base: UInt64, length: UInt64)] = []
    for resource in resources ?? [] {
      switch resource {
      case .memory(let base, let length, _) where length > 0:
        ranges.append((base, length))
      case .address(.memory, let base, let length, _, false) where length > 0:
        ranges.append((base, length))
      default: break
      }
    }
    return ranges
  }

  public var interrupts: [AcpiInterruptResource] {
    var result: [AcpiInterruptResource] = []
    for resource in resources ?? [] {
      if case .interrupt(let interrupt) = resource { result.append(interrupt) }
    }
    return result
  }
}

extension AcpiInterpreter {
  // MARK: Inspection

  public func kind(of id: AcpiNodeID) -> AcpiNodeKind? {
    guard var node = live(id) else { return nil }
    while case .alias(let target) = nodes[Int(node)].object { node = target }
    switch nodes[Int(node)].object {
    case .scope: return .scope
    case .device: return .device
    case .thermalZone: return .thermalZone
    case .processor: return .processor
    case .powerResource: return .powerResource
    case .value(let value):
      switch value {
      case .uninitialized: return .uninitialized
      case .integer: return .integer
      case .string: return .string
      case .buffer: return .buffer
      case .package: return .package
      case .reference: return .reference
      }
    case .method(let method): return .method(arguments: method.arguments)
    case .interfaceQuery: return .method(arguments: 1)
    case .region: return .region
    case .field: return .field
    case .bufferField: return .bufferField
    case .mutex: return .mutex
    case .event: return .event
    case .alias: return nil
    }
  }

  public func parent(of id: AcpiNodeID) -> AcpiNodeID? {
    guard let node = live(id), nodes[Int(node)].parent >= 0 else { return nil }
    return self.id(nodes[Int(node)].parent)
  }

  public func firstChild(of id: AcpiNodeID) -> AcpiNodeID? {
    guard let node = live(id), nodes[Int(node)].firstChild >= 0 else { return nil }
    return self.id(nodes[Int(node)].firstChild)
  }

  public func nextSibling(of id: AcpiNodeID) -> AcpiNodeID? {
    guard let node = live(id), nodes[Int(node)].nextSibling >= 0 else { return nil }
    return self.id(nodes[Int(node)].nextSibling)
  }

  /// The four-character name of a node.
  public func name(of id: AcpiNodeID) -> [UInt8]? {
    guard let node = live(id) else { return nil }
    let name = nodes[Int(node)].name
    return (0..<4).map { UInt8(truncatingIfNeeded: name >> (8 * UInt32($0))) }
  }

  /// The absolute path of a node, `\` for the root.
  public func path(of id: AcpiNodeID) -> [UInt8]? {
    guard var node = live(id) else { return nil }
    var segments: [UInt32] = []
    while node != 0 {
      segments.append(nodes[Int(node)].name)
      node = nodes[Int(node)].parent
    }
    var path: [UInt8] = [0x5c]
    path.reserveCapacity(1 + 5 * segments.count)
    var index = segments.count - 1
    while index >= 0 {
      for i in 0..<4 { path.append(UInt8(truncatingIfNeeded: segments[index] >> (8 * UInt32(i)))) }
      if index > 0 { path.append(0x2e) }
      index -= 1
    }
    return path
  }

  /// The number of arguments a method takes, nil when `id` is not a method.
  public func argumentCount(of id: AcpiNodeID) -> Int? {
    guard let node = live(id) else { return nil }
    switch nodes[Int(node)].object {
    case .method(let method): return Int(method.arguments)
    case .interfaceQuery: return 1
    default: return nil
    }
  }

  // MARK: Evaluation

  /// Evaluates a named object: a method runs with `arguments`, a data
  /// object or field is read. Each call has its own step budget. Objects a
  /// failed method created are removed; its completed stores to objects
  /// that existed before remain, as on real firmware.
  public mutating func evaluate(_ id: AcpiNodeID, _ arguments: [AcpiValue] = [])
    -> Result<AcpiValue, AcpiError>
  {
    guard frames.isEmpty, let node = live(id) else { return .failure(.notFound) }
    steps = limits.steps
    depth = 0
    return run { (me: inout Self) throws(AcpiError) in try me.evaluateTop(node, arguments) }
  }

  private mutating func run<T>(_ body: (inout Self) throws(AcpiError) -> T)
    -> Result<T, AcpiError>
  {
    let base = nodes.count
    do throws(AcpiError) { return .success(try body(&self)) } catch {
      frames.removeAll(keepingCapacity: true)
      truncate(to: base)
      depth = 0
      return .failure(error)
    }
  }

  private mutating func evaluateTop(_ node: Int32, _ arguments: [AcpiValue])
    throws(AcpiError) -> AcpiValue
  {
    var node = node
    while case .alias(let target) = nodes[Int(node)].object { node = target }
    if case .interfaceQuery = nodes[Int(node)].object {
      guard arguments.count == 1, case .string(let name) = arguments[0] else { throw .type }
      return .integer(host.supportsInterface(name.bytes) ? .max : 0)
    }
    return try withRootFrame { (me: inout Self) throws(AcpiError) in
      try me.evaluateNode(node, arguments)
    }
  }

  /// Evaluates the object `name` directly under `parent`, nil when absent.
  mutating func evaluateChild(_ parent: Int32, _ name: UInt32) throws(AcpiError) -> AcpiValue? {
    guard let found = children[UInt64(UInt32(bitPattern: parent)) << 32 | UInt64(name)] else {
      return nil
    }
    return try evaluateNode(found, [])
  }

  func hasChild(_ parent: Int32, _ name: UInt32) -> Bool {
    children[UInt64(UInt32(bitPattern: parent)) << 32 | UInt64(name)] != nil
  }

  // MARK: Initialization

  /// Brings the namespace up as ACPI 6.5 §6.5.1 requires: `\_SB._INI`,
  /// then for every device in tree order `_STA`; a present device runs its
  /// `_INI` and its children are visited, a device that is neither present
  /// nor functioning hides its whole subtree. A failing method does not
  /// stop the walk: that device's subtree is skipped and counted.
  /// Returns the number of devices whose `_STA` or `_INI` failed.
  public mutating func initialize() -> Int {
    guard frames.isEmpty, !blocks.isEmpty else { return 0 }
    var failures = 0
    walk { (me: inout Self, node: Int32) in
      guard case .device = me.nodes[Int(node)].object else {
        // \_SB is a scope that may carry _INI.
        if node == me.child(0, acpiSegment("_SB_")), me.hasChild(node, acpiSegment("_INI")) {
          if case .failure = me.runChild(node, acpiSegment("_INI")) { failures += 1 }
        }
        return true
      }
      switch me.status(node) {
      case .failure:
        failures += 1
        return false
      case .success(let status):
        guard status.present else { return status.functioning }
        if me.hasChild(node, acpiSegment("_INI")),
          case .failure = me.runChild(node, acpiSegment("_INI"))
        {
          failures += 1
          return false
        }
        return true
      }
    }
    return failures
  }

  mutating func runChild(_ parent: Int32, _ name: UInt32) -> Result<AcpiValue?, AcpiError> {
    steps = limits.steps
    depth = 0
    return run { (me: inout Self) throws(AcpiError) in
      try me.withRootFrame { (me: inout Self) throws(AcpiError) in
        try me.evaluateChild(parent, name)
      }
    }
  }

  mutating func status(_ device: Int32) -> Result<AcpiStatus, AcpiError> {
    switch runChild(device, acpiSegment("_STA")) {
    case .failure(let error): return .failure(error)
    // No _STA: present, enabled, shown and functioning.
    case .success(nil): return .success(AcpiStatus(bits: 0x0f))
    case .success(.some(.integer(let bits))):
      return .success(AcpiStatus(bits: UInt32(truncatingIfNeeded: bits)))
    case .success: return .failure(.type)
    }
  }

  /// Visits scopes, devices, processors and thermal zones in tree order,
  /// parents first; `visit` returns whether to descend. Only nodes that
  /// exist when the walk starts are visited, each once: the cost is the
  /// size of the namespace.
  private mutating func walk(_ visit: (inout Self, Int32) -> Bool) {
    var node: Int32 = 0
    var descend = true
    while true {
      var next: Int32 = -1
      if descend { next = nodes[Int(node)].firstChild }
      while next < 0 {
        guard node != 0 else { return }
        next = nodes[Int(node)].nextSibling
        if next < 0 { node = nodes[Int(node)].parent }
      }
      node = next
      switch nodes[Int(node)].object {
      case .scope, .device, .processor, .thermalZone, .powerResource:
        descend = visit(&self, node)
      default:
        descend = false
      }
    }
  }

  // MARK: Device inventory

  /// Every device the namespace describes that is present or functioning,
  /// parents before children. Evaluates each device's identification and
  /// current-resource objects once.
  public mutating func devices() -> [AcpiDevice] {
    guard frames.isEmpty, !blocks.isEmpty else { return [] }
    var result: [AcpiDevice] = []
    walk { (me: inout Self, node: Int32) in
      guard case .device = me.nodes[Int(node)].object else { return true }
      guard case .success(let status) = me.status(node) else {
        result.append(me.describe(node, AcpiStatus(bits: 0), failed: true))
        return false
      }
      guard status.present || status.functioning else { return false }
      result.append(me.describe(node, status, failed: false))
      return true
    }
    return result
  }

  private mutating func describe(_ node: Int32, _ status: AcpiStatus, failed: Bool) -> AcpiDevice {
    var faulted = failed
    var hardwareID: [UInt8]?
    var compatible: [[UInt8]] = []
    var uniqueID: [UInt8]?
    var address: UInt64?
    var resources: [AcpiResource]?
    var pciRoot: AcpiPciRoot?
    var coherent: Bool?
    var properties: [AcpiDeviceProperty] = []

    func value(_ me: inout Self, _ name: StaticString) -> AcpiValue? {
      guard !failed, me.hasChild(node, acpiSegment(name)) else { return nil }
      switch me.runChild(node, acpiSegment(name)) {
      case .success(let value): return value
      case .failure:
        faulted = true
        return nil
      }
    }
    func identifier(_ value: AcpiValue) -> [UInt8]? {
      switch value {
      case .integer(let id): return acpiEisaText(UInt32(truncatingIfNeeded: id))
      case .string(let text): return text.bytes
      default: return nil
      }
    }

    if let value = value(&self, "_HID") {
      hardwareID = identifier(value)
      if hardwareID == nil { faulted = true }
    }
    if let value = value(&self, "_CID") {
      if case .package(let package) = value {
        for element in package.elements {
          if let text = identifier(element) { compatible.append(text) } else { faulted = true }
        }
      } else if let text = identifier(value) {
        compatible.append(text)
      } else {
        faulted = true
      }
    }
    if let value = value(&self, "_UID") {
      switch value {
      case .integer(let number):
        var digits: [UInt8] = []
        var rest = number
        repeat {
          digits.append(0x30 + UInt8(rest % 10))
          rest /= 10
        } while rest != 0
        uniqueID = digits.reversed()
      case .string(let text): uniqueID = text.bytes
      default: faulted = true
      }
    }
    if let value = value(&self, "_ADR") {
      if case .integer(let number) = value { address = number } else { faulted = true }
    }
    if status.present, let value = value(&self, "_CRS") {
      if case .buffer(let template) = value, let decoded = acpiResources(template.bytes) {
        resources = decoded
      } else {
        faulted = true
      }
    }
    if let value = value(&self, "_CCA") {
      if case .integer(let number) = value { coherent = number != 0 } else { faulted = true }
    }
    if let value = value(&self, "_DSD") {
      if let decoded = acpiDeviceProperties(value) {
        properties = decoded
      } else {
        faulted = true
      }
    }
    let rootIDs = [Array("PNP0A03".utf8), Array("PNP0A08".utf8)]
    if let hardwareID, rootIDs.contains(hardwareID) || compatible.contains(where: rootIDs.contains)
    {
      var segment: UInt64 = 0
      var bus: UInt64 = 0
      if let value = value(&self, "_SEG") {
        if case .integer(let number) = value { segment = number } else { faulted = true }
      }
      if let value = value(&self, "_BBN") {
        if case .integer(let number) = value { bus = number } else { faulted = true }
      }
      if segment <= 0xffff, bus <= 0xff {
        pciRoot = AcpiPciRoot(segment: UInt16(segment), bus: UInt8(bus))
      } else {
        faulted = true
      }
    }
    var power: UInt8 = 1
    let states: [(StaticString, StaticString)] = [
      ("_PS1", "_PR1"), ("_PS2", "_PR2"), ("_PS3", "_PR3"),
    ]
    for (index, names) in states.enumerated()
    where hasChild(node, acpiSegment(names.0)) || hasChild(node, acpiSegment(names.1)) {
      power |= 1 << UInt8(index + 1)
    }
    var enclosing: AcpiNodeID?
    var at = nodes[Int(node)].parent
    while at > 0 {
      if case .device = nodes[Int(at)].object {
        enclosing = id(at)
        break
      }
      at = nodes[Int(at)].parent
    }
    return AcpiDevice(
      node: id(node), parent: enclosing, path: path(of: id(node)) ?? [], hardwareID: hardwareID,
      compatibleIDs: compatible, uniqueID: uniqueID, address: address, status: status,
      resources: resources, pciRoot: pciRoot, powerStates: power,
      wakeCapable: hasChild(node, acpiSegment("_PRW")), dmaCoherent: coherent,
      properties: properties, faulted: faulted,
      parentPath: enclosing.flatMap { path(of: $0) })
  }

  // MARK: Firmware services

  /// Runs an ACPI method as a device firmware service (section 19.2,
  /// `DeviceSlot.firmwareCall`): integer inputs, integer outputs. The
  /// method's result is one word for an Integer, one word per element for a
  /// Package of Integers, and no words when it returns nothing. Any other
  /// result, or more than `maximumFirmwareServiceWords`, is a fault. A
  /// method that fails part-way may already have written hardware, so its
  /// failure is `uncertain`, never retried here.
  public mutating func firmwareService(_ method: AcpiNodeID, _ input: UnsafeBufferPointer<UInt64>)
    -> FirmwareInvocation
  {
    guard let count = argumentCount(of: method) else { return .unsupported }
    guard input.count == count else { return .fault }
    var arguments: [AcpiValue] = []
    arguments.reserveCapacity(count)
    for word in input { arguments.append(.integer(word)) }
    switch evaluate(method, arguments) {
    case .failure(let error):
      switch error {
      case .notFound, .unsupported: return .unsupported
      default: return .uncertain
      }
    case .success(let value):
      switch value {
      case .uninitialized: return .completed(FirmwareWords())
      case .integer(let word):
        var words = FirmwareWords()
        words.append(word)
        return .completed(words)
      case .package(let package):
        guard package.elements.count <= maximumFirmwareServiceWords else { return .fault }
        var words = FirmwareWords()
        for element in package.elements {
          guard case .integer(let word) = element else { return .fault }
          words.append(word)
        }
        return .completed(words)
      default: return .fault
      }
    }
  }
}

/// Decodes a compressed EISA identifier (ACPI 6.5 §19.3.4, `EISAID`).
func acpiEisaText(_ id: UInt32) -> [UInt8] {
  let swapped = id.byteSwapped
  var text: [UInt8] = [
    0x40 + UInt8(swapped >> 26 & 0x1f), 0x40 + UInt8(swapped >> 21 & 0x1f),
    0x40 + UInt8(swapped >> 16 & 0x1f),
  ]
  for shift in [12, 8, 4, 0] as [UInt32] {
    text.append(acpiHexCharacter(UInt8(truncatingIfNeeded: swapped >> shift)))
  }
  return text
}
