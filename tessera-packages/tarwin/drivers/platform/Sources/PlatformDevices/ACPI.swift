// Platform nodes from the ACPI namespace (ACPI 6.4 sections 6.1 and 6.4):
// every present device with a `_HID` becomes a node with `acpi.*`
// properties and the resources its `_CRS` names.

import TarwinDeviceKit

public struct ACPIEnumeration: Sendable {
  /// Present devices that have a hardware ID, parents before children.
  public let nodes: [PlatformNode]
  /// Devices that could not be described, with the object that failed.
  /// Nothing below such a device is listed.
  public let unevaluated: [(path: String, object: String, error: AMLError)]
  /// Devices named only by `_ADR`: positions on a discoverable bus (a PCI
  /// function, a USB port) whose bus driver publishes the node; the pairing
  /// lets it attach the firmware's description.
  public let addressed: [(path: String, address: UInt64)]
}

/// The text of an `_HID`, `_CID` or `_UID`: a string as written, or the
/// seven characters a compressed EISA identifier stands for.
func acpiIdentity(_ value: AMLValue) -> String? {
  switch value {
  case .string(let characters): return firmwareText(characters)
  case .integer(let packed):
    guard packed <= 0xffff_ffff else { return nil }
    let id = UInt32(truncatingIfNeeded: packed).byteSwapped
    var out = [UInt8]()
    for shift in [26, 21, 16] as [UInt32] {
      let letter = UInt8(id >> shift & 0x1f)
      guard letter >= 1, letter <= 26 else { return nil }
      out.append(0x40 + letter)
    }
    let digits = Array("0123456789ABCDEF".utf8)
    for shift in [12, 8, 4, 0] as [UInt32] { out.append(digits[Int(id >> shift & 0xf)]) }
    return String(decoding: out, as: UTF8.self)
  default: return nil
  }
}

/// The memory, port, interrupt, GPIO and serial-bus resources of a resource
/// template (the buffer `_CRS` returns). Returns nil when the template's
/// structure is broken; descriptors of other kinds (DMA and bus numbers)
/// are skipped, and so is a connection whose controller name is not a
/// namespace path.
public func acpiResources(_ template: [UInt8]) -> (resources: [PlatformResource], wake: Bool)? {
  var out: [PlatformResource] = []
  var wake = false
  var at = 0
  func little(_ offset: Int, _ count: Int) -> UInt64 {
    amlInteger(template[offset..<offset + count])
  }
  func add(_ resource: PlatformResource) {
    if out.count < PlatformLimits.resources { out.append(resource) }
  }
  func memory(_ base: UInt64, _ length: UInt64) {
    if length > 0, !base.addingReportingOverflow(length - 1).overflow {
      add(.memory(base: base, length: length))
    }
  }
  func ports(_ base: UInt64, _ length: UInt64) {
    if length > 0, base + length <= 0x1_0000 {
      add(.ports(base: UInt16(base), length: UInt16(truncatingIfNeeded: length == 0x1_0000 ? 0xffff : length)))
    }
  }
  // The controller a connection names, as an absolute namespace path. The
  // string runs from `start` to its terminator, which must come before `end`.
  func source(_ start: Int, _ end: Int) -> String? {
    guard start < end, let stop = template[start..<end].firstIndex(of: 0) else { return nil }
    return acpiAbsolutePath(template[start..<stop])
  }
  while at < template.count {
    let tag = template[at]
    if tag & 0x80 == 0 {
      let length = Int(tag & 7), body = at + 1
      guard body + length <= template.count else { return nil }
      switch tag >> 3 {
      case 0x04:
        guard length >= 2 else { return nil }
        let mask = little(body, 2)
        let flags: UInt8 = length >= 3 ? template[body + 2] : 0x01
        if flags & 0x20 != 0 { wake = true }
        for line in 0..<16 where mask >> UInt64(line) & 1 != 0 {
          add(
            .interrupt(
              number: UInt32(line), trigger: flags & 1 != 0 ? .edge : .level,
              activeLow: flags & 0x08 != 0, shared: flags & 0x10 != 0))
        }
      case 0x08:
        guard length >= 7 else { return nil }
        ports(little(body + 1, 2), UInt64(template[body + 6]))
      case 0x09:
        guard length >= 3 else { return nil }
        ports(little(body, 2) & 0x3ff, UInt64(template[body + 2]))
      case 0x0f:
        return (out, wake)
      default: break
      }
      at = body + length
    } else {
      guard at + 3 <= template.count else { return nil }
      let length = Int(little(at + 1, 2)), body = at + 3
      guard body + length <= template.count else { return nil }
      switch tag {
      case 0x81:
        guard length >= 9 else { return nil }
        memory(little(body + 1, 2) << 8, little(body + 7, 2) << 8)
      case 0x85:
        guard length >= 17 else { return nil }
        memory(little(body + 1, 4), little(body + 13, 4))
      case 0x86:
        guard length >= 9 else { return nil }
        memory(little(body + 1, 4), little(body + 5, 4))
      case 0x87, 0x88, 0x8a, 0x8b:
        let width = tag == 0x88 ? 2 : tag == 0x87 ? 4 : 8
        let fields = tag == 0x8b ? body + 5 : body + 3
        guard length >= fields - body + 5 * width else { return nil }
        let base = little(fields + width, width), span = little(fields + 4 * width, width)
        switch template[body] {
        case 0: memory(base, span)
        case 1: ports(base, span)
        default: break
        }
      case 0x89:
        guard length >= 2 else { return nil }
        let flags = template[body], count = Int(template[body + 1])
        guard length >= 2 + 4 * count else { return nil }
        if flags & 0x10 != 0 { wake = true }
        for index in 0..<count {
          add(
            .interrupt(
              number: UInt32(little(body + 2 + 4 * index, 4)),
              trigger: flags & 0x02 != 0 ? .edge : .level, activeLow: flags & 0x04 != 0,
              shared: flags & 0x08 != 0))
        }
      case 0x8c:
        // A GPIO connection; its offsets count from the descriptor's tag.
        guard length >= 20 else { return nil }
        let end = body + length
        let flags = little(at + 7, 2)
        let pins = at + Int(little(at + 14, 2)), name = at + Int(little(at + 17, 2))
        let vendor = at + Int(little(at + 19, 2))
        guard pins >= at + 23, pins <= name, name <= end, (name - pins) % 2 == 0 else { return nil }
        if let controller = source(name, vendor > name && vendor <= end ? vendor : end) {
          switch template[at + 4] {
          case 0:  // GpioInt
            if flags & 0x10 != 0 { wake = true }
            for pin in stride(from: pins, to: name, by: 2) {
              add(
                .gpioInterrupt(
                  controller: controller, pin: UInt16(little(pin, 2)),
                  trigger: flags & 1 != 0 ? .edge : .level, activeLow: flags >> 1 & 3 == 1,
                  shared: flags & 0x08 != 0))
            }
          case 1:  // GpioIo; an empty pin table assigns nothing
            let restriction = flags & 3
            for pin in stride(from: pins, to: name, by: 2) {
              add(
                .gpioLine(
                  controller: controller, pin: UInt16(little(pin, 2)),
                  input: restriction != 2, output: restriction != 1))
            }
          default: break
          }
        }
      case 0x8e:
        // A serial bus connection. Vendor bytes, when present, count in the
        // type-specific length and sit before the controller name; they are
        // opaque to the driver and skipped.
        guard length >= 9 else { return nil }
        let specific = Int(little(body + 7, 2))
        guard 9 + specific <= length else { return nil }
        let controller = source(body + 9 + specific, body + length)
        let typeData = body + 9
        switch template[body + 2] {
        case 1:  // I2C
          guard specific >= 6 else { return nil }
          let tenBit = template[body + 4] & 1 != 0
          let address = little(typeData + 4, 2)
          if address <= (tenBit ? 0x3ff : 0x7f), let controller {
            add(
              .i2c(
                controller: controller, address: UInt16(address), tenBit: tenBit,
                hertz: UInt32(little(typeData, 4))))
          }
        case 2:  // SPI
          guard specific >= 9 else { return nil }
          let flags = little(body + 4, 2)
          let dataBits = template[typeData + 4]
          let chipSelect = little(typeData + 7, 2)
          let hertz = little(typeData, 4)
          // A signaling value the bus cannot carry describes nothing, the
          // way an out-of-range I2C address does.
          if let wireMode = PlatformSpiWireMode(rawValue: UInt8(flags & 1)),
            let devicePolarity = PlatformSpiDevicePolarity(rawValue: UInt8(flags >> 1 & 1)),
            let clockPhase = PlatformSpiClockPhase(rawValue: template[typeData + 5]),
            let clockPolarity = PlatformSpiClockPolarity(rawValue: template[typeData + 6]),
            dataBits >= 4, dataBits <= 32, hertz != 0, let controller
          {
            add(
              .spi(
                controller: controller, chipSelect: UInt16(chipSelect), wireMode: wireMode,
                devicePolarity: devicePolarity, dataBits: dataBits, clockPhase: clockPhase,
                clockPolarity: clockPolarity, hertz: UInt32(hertz)))
          }
        case 3:  // UART
          guard specific >= 10 else { return nil }
          let flags = little(body + 4, 2)
          if let flowControl = PlatformUartFlowControl(rawValue: UInt8(flags & 3)),
            let stopBits = PlatformUartStopBits(rawValue: UInt8(flags >> 2 & 3)),
            let dataBits = PlatformUartDataBits(rawValue: UInt8(flags >> 4 & 7)),
            let endianness = PlatformUartEndianness(rawValue: UInt8(flags >> 7 & 1)),
            let parity = PlatformUartParity(rawValue: template[typeData + 8]),
            let controller
          {
            add(
              .uart(
                controller: controller, endianness: endianness, dataBits: dataBits,
                stopBits: stopBits, flowControl: flowControl, parity: parity,
                linesEnabled: template[typeData + 9],
                receiveFIFOBytes: UInt16(little(typeData + 4, 2)),
                transmitFIFOBytes: UInt16(little(typeData + 6, 2)),
                baudRate: UInt32(little(typeData, 4))))
          }
        default: break
        }
      default: break
      }
      at = body + length
    }
  }
  // A template without an end tag is tolerated only when it is empty.
  return template.isEmpty ? (out, wake) : nil
}

/// What a field's `Connection` descriptor names: the pins or the bus device
/// firmware reaches through the fields declared after it.
public enum ACPIConnection: Equatable, Sendable {
  /// Pins of a GPIO controller, in the order the fields index them
  /// (`GpioIo`). `input` and `output` say which directions the descriptor
  /// allows.
  case gpio(controller: String, pins: [UInt16], input: Bool, output: Bool)
  /// A device on an I2C bus (`I2cSerialBus`).
  case i2c(controller: String, address: UInt16, tenBit: Bool, hertz: UInt32)
}

/// Decodes the resource descriptor of a `Connection` (what
/// `AMLHost.readPins`, `writePins` and `transact` are handed). Nil when it
/// is not a GPIO I/O connection or an I2C connection, is malformed, or
/// names a controller that is not a namespace path.
public func acpiConnection(_ descriptor: [UInt8]) -> ACPIConnection? {
  guard descriptor.count >= 3 else { return nil }
  let length = Int(amlInteger(descriptor[1..<3]))
  guard 3 + length <= descriptor.count else { return nil }
  func little(_ offset: Int, _ count: Int) -> Int {
    Int(amlInteger(descriptor[offset..<offset + count]))
  }
  switch descriptor[0] {
  case 0x8c:
    guard length >= 20, descriptor[4] == 1 else { return nil }
    let end = 3 + length
    let pins = little(14, 2), name = little(17, 2), vendor = little(19, 2)
    let nameEnd = vendor > name && vendor <= end ? vendor : end
    guard pins >= 23, pins < name, name < nameEnd, (name - pins) % 2 == 0,
      let stop = descriptor[name..<nameEnd].firstIndex(of: 0),
      let controller = acpiAbsolutePath(descriptor[name..<stop])
    else { return nil }
    let restriction = descriptor[7] & 3
    return .gpio(
      controller: controller,
      pins: stride(from: pins, to: name, by: 2).map { UInt16(little($0, 2)) },
      input: restriction != 2, output: restriction != 1)
  case 0x8e:
    // The one descriptor, with the end tag a template needs.
    guard let resources = acpiResources(Array(descriptor[0..<3 + length]) + [0x79, 0])?.resources,
      resources.count == 1, case .i2c(let controller, let address, let tenBit, let hertz) = resources[0]
    else { return nil }
    return .i2c(controller: controller, address: address, tenBit: tenBit, hertz: hertz)
  default: return nil
  }
}

/// A name string from a resource descriptor (`\_SB.PCI0.I2C1`) as the
/// absolute namespace path this package uses (`\_SB_.PCI0.I2C1`); a name
/// without the root prefix is taken from the root. Nil when it is not a
/// name string, or climbs with `^`.
func acpiAbsolutePath(_ bytes: some Sequence<UInt8>) -> String? {
  guard var text = firmwareText(bytes)?[...] else { return nil }
  if text.first == "\\" { text = text.dropFirst() }
  var path = "\\"
  for segment in text.split(separator: ".", omittingEmptySubsequences: false) {
    guard (1...4).contains(segment.utf8.count),
      segment.utf8.allSatisfy({ $0 == 0x5f || (0x41...0x5a).contains($0) || (0x30...0x39).contains($0) }),
      !(0x30...0x39).contains(segment.utf8.first!)
    else { return nil }
    if path.utf8.count > 1 { path += "." }
    path += segment + String(repeating: "_", count: 4 - segment.utf8.count)
  }
  return path.utf8.count > 1 && path.utf8.count <= PlatformLimits.pathBytes ? path : nil
}

/// Walks the loaded namespace the way ACPI initialization does: `_INI` of
/// the system bus first, then for every device `_STA`, `_INI` when it is
/// present, and its children when it is present or functioning.
public func acpiPlatformNodes(_ namespace: AMLNamespace) -> ACPIEnumeration {
  acpiScan(namespace, scope: "\\", parent: nil, only: nil)
}

/// The same walk over part of the namespace: the objects of `scope`, or just
/// `only` among them, and everything below. `parent` is the nearest listed
/// ancestor of `scope`. A device's `_INI` runs when it is found present
/// after not having been; a device found absent is forgotten, so it is
/// initialized again when it comes back.
func acpiScan(_ namespace: AMLNamespace, scope: String, parent: String?, only: String?)
  -> ACPIEnumeration
{
  var nodes: [PlatformNode] = []
  var unevaluated: [(path: String, object: String, error: AMLError)] = []
  var addressed: [(path: String, address: UInt64)] = []

  func value(_ path: String, _ object: String) -> AMLValue? {
    let full = amlJoin(path, object)
    guard namespace.kind(of: full) != nil else { return nil }
    switch namespace.evaluate(full) {
    case .success(let value): return value
    case .failure(let error):
      unevaluated.append((path, object, error))
      return nil
    }
  }
  func exists(_ path: String, _ object: String) -> Bool {
    namespace.kind(of: amlJoin(path, object)) != nil
  }

  if scope == "\\", !namespace.systemBusInitialized {
    namespace.systemBusInitialized = true
    if exists("\\_SB_", "_INI") { _ = value("\\_SB_", "_INI") }
  }

  // Depth first, in definition order; `parent` is the nearest listed
  // ancestor, and `fresh` says an ancestor has just appeared.
  var pending: [(path: String, parent: String?, fresh: Bool)] = [(scope, parent, false)]
  var visited = 0
  var first = true
  while let (scope, parent, fresh) = pending.popLast() {
    var below: [(path: String, parent: String?, fresh: Bool)] = []
    let chosen = first ? only : nil
    first = false
    // A look at one device goes straight to it: its siblings are not walked.
    for path in chosen.map({ [$0] }) ?? namespace.children(of: scope) {
      visited += 1
      guard visited <= AMLLimits.objects else { break }
      switch namespace.kind(of: path) {
      case .scope?, .processor?, .thermalZone?, .powerResource?:
        below.append((path, parent, fresh))
        continue
      case .device?: break
      default: continue
      }
      var status: UInt64 = 0xf
      if exists(path, "_STA") {
        guard case .integer(let reported)? = value(path, "_STA") else {
          if unevaluated.last?.path != path {
            unevaluated.append((path, "_STA", .type))
          }
          continue
        }
        status = reported
      }
      let present = status & 1 != 0
      if !present { namespace.initialized.remove(path) }
      guard present || status & 8 != 0 else { continue }
      var listed = parent
      var appeared = fresh
      if present {
        if namespace.initialized.insert(path).inserted || fresh {
          appeared = true
          if exists(path, "_INI") { _ = value(path, "_INI") }
        }
        if exists(path, "_HID") {
          if let hardware = value(path, "_HID").flatMap(acpiIdentity) {
            if nodes.count < PlatformLimits.nodes,
              let node = describe(path, hardware: hardware, parent: parent)
            {
              nodes.append(node)
              listed = path
            }
          } else if unevaluated.last?.path != path {
            unevaluated.append((path, "_HID", .type))
          }
        } else if case .integer(let address)? = value(path, "_ADR") {
          addressed.append((path, address))
        }
      }
      below.append((path, listed, appeared))
    }
    pending.append(contentsOf: below.reversed())
  }

  func describe(_ path: String, hardware: String, parent: String?) -> PlatformNode? {
    guard path.utf8.count <= PlatformLimits.pathBytes else { return nil }
    var identities = [hardware]
    var compatible: [String] = []
    switch value(path, "_CID") {
    case .package(let elements)?:
      for element in elements {
        if let text = acpiIdentity(element) { compatible.append(text) }
      }
    case let single?:
      if let text = acpiIdentity(single) { compatible.append(text) }
    case nil: break
    }
    for text in compatible
    where !identities.contains(text) && identities.count < PlatformLimits.identities {
      identities.append(text)
    }
    var properties: [String: PropertyValue] = ["acpi.hid": .string(hardware)]
    if identities.count == 2 {
      properties["acpi.cid"] = .string(identities[1])
    } else if identities.count > 2 {
      properties["acpi.cid"] = .array(identities.dropFirst().map { .string($0) })
    }
    switch value(path, "_UID") {
    case .integer(let number)?: properties["acpi.uid"] = .u64(number)
    case .string(let characters)?:
      if let text = firmwareText(characters) { properties["acpi.uid"] = .string(text) }
    default: break
    }
    if case .integer(let address)? = value(path, "_ADR") { properties["acpi.adr"] = .u64(address) }
    var resources: [PlatformResource] = []
    var wake = exists(path, "_PRW")
    if wake, let description = value(path, "_PRW") {
      var gpe: UInt64?
      var gpeBlock: String?
      var powerResources: [String] = []
      var valid: Bool
      if case .package(let elements) = description, elements.count >= 2,
        case .integer(let sleepState) = elements[1], sleepState <= 5
      {
        switch elements[0] {
        case .integer(let number):
          gpe = number
          valid = true
        case .package(let event) where event.count == 2:
          if case .reference(.name(let block)) = event[0],
            case .integer(let number) = event[1], namespace.kind(of: block) == .device
          {
            gpeBlock = block
            gpe = number
            valid = true
          } else {
            valid = false
          }
        default:
          valid = false
        }
        if valid {
          for element in elements.dropFirst(2) {
            guard case .reference(.name(let resource)) = element,
              namespace.kind(of: resource) == .powerResource
            else {
              powerResources = []
              valid = false
              break
            }
            powerResources.append(resource)
          }
        }
        if valid {
          properties["power.wakeSleepState"] = .u64(sleepState)
          if let gpe { properties["acpi.wakeGpe"] = .u64(gpe) }
          if let gpeBlock { properties["acpi.wakeGpeBlock"] = .string(gpeBlock) }
          if !powerResources.isEmpty {
            properties["acpi.wakePowerResources"] = .array(powerResources.map { .string($0) })
          }
        } else {
          unevaluated.append((path, "_PRW", .type))
        }
      } else {
        unevaluated.append((path, "_PRW", .type))
      }
    }
    if exists(path, "_CRS") {
      if case .buffer(let template)? = value(path, "_CRS"), let decoded = acpiResources(template) {
        resources = decoded.resources
        wake = wake || decoded.wake
      } else if unevaluated.last?.path != path || unevaluated.last?.object != "_CRS" {
        unevaluated.append((path, "_CRS", .type))
      }
    }
    var deviceProperties: [PlatformACPIProperty] = []
    if let described = value(path, "_DSD") {
      if let decoded = acpiDeviceProperties(described, namespace: namespace) {
        deviceProperties = decoded
      } else if unevaluated.last?.path != path || unevaluated.last?.object != "_DSD" {
        unevaluated.append((path, "_DSD", .type))
      }
    }
    properties["power.wakeCapable"] = .bool(wake)
    var name = String(path.suffix(4))
    while name.count > 1, name.hasSuffix("_") { name.removeLast() }
    var node = PlatformNode(
      source: .acpi,
      description: NodeDescriptionInput(
        name: name, busLocalAddress: Array(path.utf8), properties: properties),
      parentPath: parent, path: path, resources: resources, identities: identities)
    node.acpiProperties = deviceProperties
    if identities.contains(where: PlatformHIDOverI2C.acpiIdentities.contains), exists(path, "_DSM") {
      // Function 1 of the HID over I2C interface, revision 1.
      switch namespace.evaluate(
        amlJoin(path, "_DSM"),
        arguments: [
          .buffer(PlatformHIDOverI2C.methodInterface), .integer(1), .integer(1), .package([]),
        ])
      {
      case .success(.integer(let register)) where register <= 0xffff:
        node.hidDescriptorRegister = UInt16(register)
      case .success: unevaluated.append((path, "_DSM", .type))
      case .failure(let error): unevaluated.append((path, "_DSM", error))
      }
    }
    return node
  }

  return ACPIEnumeration(nodes: nodes, unevaluated: unevaluated, addressed: addressed)
}
