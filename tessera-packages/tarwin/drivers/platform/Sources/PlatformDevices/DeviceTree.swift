// Platform nodes from a flattened device tree (Devicetree Specification 0.4).
//
// The blob is firmware input and is not trusted: every offset and length is
// checked against the blob, depth, node, property and string sizes are
// bounded, and a tree that breaks the format is refused whole instead of
// being half-read.

import TarwinDeviceKit

public enum DeviceTreeRefusal: Error, Equatable, Sendable {
  case notADeviceTree
  case unsupportedVersion
  case malformed(at: Int)
  case tooLarge
}

private struct RawNode {
  var name = ""
  var path = ""
  var parent: Int?
  var enabled = true
  var compatible: [String] = []
  var model: String?
  var addressCells = 2
  var sizeCells = 1
  var register: [UInt8] = []
  var ranges: [UInt8]?
  var interrupts: [UInt8] = []
  var interruptsExtended: [UInt8] = []
  var interruptParent: UInt32?
  var interruptCells: UInt32?
  var gpioController = false
  var interruptMap: [UInt8]?
  var interruptMapMask: [UInt8]?
  var phandle: UInt32?
  var wake = false
  var clockFrequency: UInt32?
  var hidDescriptor: UInt32?
  var spiMaxFrequency: UInt32?
  var spiBitsPerWord: UInt32?
  var spiClockPolarityHigh = false
  var spiClockPhaseSecond = false
  var spiChipSelectHigh = false
  var spiThreeWire = false
  var clockCells: UInt32?
  var resetCells: UInt32?
  var powerDomainCells: UInt32?
  var interconnectCells: UInt32?
  var gpioCells: UInt32?
  /// Raw `gpio-ranges` and `gpio-ranges-group-names` values. They are kept
  /// apart from consumer reference properties because the GPIO controller,
  /// not a consumer, owns this mapping evidence.
  var gpioRangeProperty: [UInt8]?
  var gpioRangeGroupNamesProperty: [UInt8]?
  /// The raw values of the properties that name power-plane services,
  /// pin-control states and lines. They are decoded only after the whole
  /// tree has been read, because what one entry means depends on the
  /// controller its phandle names.
  var referenceProperties: [String: [UInt8]] = [:]

  /// Whether this node is an I2C controller by the binding's naming rule:
  /// the node is called `i2c`, with an optional unit address or `-suffix`.
  var isI2CBus: Bool {
    let base = name.split(separator: "@", omittingEmptySubsequences: false).first ?? ""
    return (base == "i2c" || base.hasPrefix("i2c-")) && addressCells == 1 && sizeCells == 0
  }

  /// Whether this node is a SPI controller by the binding's naming rule:
  /// the node is called `spi`, with an optional unit address or `-suffix`.
  var isSPIBus: Bool {
    let base = name.split(separator: "@", omittingEmptySubsequences: false).first ?? ""
    return (base == "spi" || base.hasPrefix("spi-")) && addressCells == 1 && sizeCells == 0
  }
}

private struct Blob {
  let bytes: [UInt8]
  func word(_ at: Int) -> UInt32? {
    guard at >= 0, at <= bytes.count - 4 else { return nil }
    return UInt32(bytes[at]) << 24 | UInt32(bytes[at + 1]) << 16 | UInt32(bytes[at + 2]) << 8
      | UInt32(bytes[at + 3])
  }
}

private func cells(_ bytes: [UInt8]) -> [UInt32]? {
  guard bytes.count % 4 == 0 else { return nil }
  var out = [UInt32]()
  out.reserveCapacity(bytes.count / 4)
  var at = 0
  while at < bytes.count {
    out.append(
      UInt32(bytes[at]) << 24 | UInt32(bytes[at + 1]) << 16 | UInt32(bytes[at + 2]) << 8
        | UInt32(bytes[at + 3]))
    at += 4
  }
  return out
}

/// A device-tree string list: every string nonempty, printable and ended,
/// the list ended by its last NUL.
private func deviceTreeStrings(_ value: [UInt8]) -> [String]? {
  guard value.last == 0 else { return nil }
  var out: [String] = []
  for part in value.split(separator: 0, omittingEmptySubsequences: false).dropLast() {
    guard let text = firmwareText(part), out.count < PlatformLimits.dependencies else { return nil }
    out.append(text)
  }
  return out
}

/// The position of a `pinctrl-N` property, or nil for every other name.
private func pinControlPosition(_ name: String) -> UInt32? {
  guard name.hasPrefix("pinctrl-") else { return nil }
  let digits = name.dropFirst("pinctrl-".count)
  guard !digits.isEmpty, digits.allSatisfy({ $0 >= "0" && $0 <= "9" }), digits.count <= 10 else {
    return nil
  }
  return UInt32(String(digits))
}

private func keepsReferenceProperty(_ name: String) -> Bool {
  switch name {
  case "clocks", "clock-names", "resets", "reset-names", "power-domains", "interconnects",
    "interconnect-names", "gpios", "gpio-names", "pinctrl-names":
    return true
  default:
    return name.hasSuffix("-supply") || name.hasSuffix("-gpios")
      || pinControlPosition(name) != nil
  }
}

/// One or two cells as a number; wider addresses (a PCI bus's three) are not
/// CPU addresses and are not translated.
private func number(_ cells: ArraySlice<UInt32>) -> UInt64? {
  switch cells.count {
  case 0: return 0
  case 1: return UInt64(cells[cells.startIndex])
  case 2: return UInt64(cells[cells.startIndex]) << 32 | UInt64(cells[cells.startIndex + 1])
  default: return nil
  }
}

/// The platform nodes of a flattened device tree, parents before children.
///
/// A node is listed when it has a `compatible` property and neither it nor an
/// ancestor is disabled. Register blocks are translated through every
/// ancestor's `ranges` to CPU physical addresses; a block below a bus that
/// has no `ranges` (an I2C or SPI address) is not memory and is left out.
public func deviceTreePlatformNodes(_ blob: [UInt8]) -> Result<[PlatformNode], DeviceTreeRefusal> {
  let tree = Blob(bytes: blob)
  guard let magic = tree.word(0), magic == 0xd00d_feed else { return .failure(.notADeviceTree) }
  guard let total = tree.word(4), let structOffset = tree.word(8), let stringOffset = tree.word(12),
    let version = tree.word(20), let compatibleVersion = tree.word(24),
    let stringSize = tree.word(32), let structSize = tree.word(36)
  else { return .failure(.notADeviceTree) }
  guard version >= 17, compatibleVersion <= 17 else { return .failure(.unsupportedVersion) }
  let size = Int(total)
  guard size <= blob.count, size >= 40,
    UInt64(structOffset) + UInt64(structSize) <= UInt64(size),
    UInt64(stringOffset) + UInt64(stringSize) <= UInt64(size), structOffset % 4 == 0
  else { return .failure(.malformed(at: 4)) }
  let structEnd = Int(structOffset) + Int(structSize)
  let stringStart = Int(stringOffset)
  let stringEnd = stringStart + Int(stringSize)

  func propertyName(_ offset: UInt32) -> ArraySlice<UInt8>? {
    let start = stringStart + Int(offset)
    guard start < stringEnd else { return nil }
    var end = start
    while end < stringEnd, blob[end] != 0 {
      end += 1
      guard end - start <= PlatformLimits.stringBytes else { return nil }
    }
    guard end < stringEnd else { return nil }
    return blob[start..<end]
  }

  var nodes: [RawNode] = []
  var stack: [Int] = []
  var at = Int(structOffset)
  var finished = false
  while !finished {
    guard at + 4 <= structEnd, let token = tree.word(at) else { return .failure(.malformed(at: at)) }
    at += 4
    switch token {
    case 1:
      var end = at
      while end < structEnd, blob[end] != 0 { end += 1 }
      guard end < structEnd, stack.count < PlatformLimits.depth,
        nodes.count < PlatformLimits.nodes * 4
      else { return .failure(nodes.count < PlatformLimits.nodes * 4 ? .malformed(at: at) : .tooLarge) }
      var node = RawNode()
      if let parent = stack.last {
        guard let name = firmwareText(blob[at..<end]), !name.contains("/") else {
          return .failure(.malformed(at: at))
        }
        node.name = name
        node.parent = parent
        node.path = (nodes[parent].path == "/" ? "" : nodes[parent].path) + "/" + name
        node.enabled = nodes[parent].enabled
        guard node.path.utf8.count <= PlatformLimits.pathBytes else { return .failure(.tooLarge) }
      } else {
        // The root's name is empty; anything else is not a tree.
        guard end == at, nodes.isEmpty else { return .failure(.malformed(at: at)) }
        node.name = "/"
        node.path = "/"
      }
      stack.append(nodes.count)
      nodes.append(node)
      at = (end + 4) & ~3
    case 2:
      guard stack.popLast() != nil else { return .failure(.malformed(at: at)) }
    case 3:
      guard let length = tree.word(at), let nameOffset = tree.word(at + 4),
        let current = stack.last, let name = propertyName(nameOffset)
      else { return .failure(.malformed(at: at)) }
      let start = at + 8
      guard UInt64(start) + UInt64(length) <= UInt64(structEnd) else {
        return .failure(.malformed(at: at))
      }
      let value = Array(blob[start..<start + Int(length)])
      at = (start + Int(length) + 3) & ~3
      func cell() -> UInt32? { value.count == 4 ? cells(value)![0] : nil }
      let property = String(decoding: name, as: UTF8.self)
      switch property {
      case "compatible":
        var list: [String] = []
        for part in value.split(separator: 0, omittingEmptySubsequences: false).dropLast() {
          guard let text = firmwareText(part), list.count < PlatformLimits.identities else {
            list = []
            break
          }
          if !list.contains(text) { list.append(text) }
        }
        guard value.last == 0 else { break }
        nodes[current].compatible = list
      case "model":
        if value.last == 0 { nodes[current].model = firmwareText(value.dropLast()) }
      case "status":
        // Only "okay" and the historical "ok" mean the device is usable.
        let text = value.last == 0 ? firmwareText(value.dropLast()) : nil
        if text != "okay", text != "ok" { nodes[current].enabled = false }
      case "#address-cells":
        guard let count = cell(), count <= 4 else { return .failure(.malformed(at: start)) }
        nodes[current].addressCells = Int(count)
      case "#size-cells":
        guard let count = cell(), count <= 4 else { return .failure(.malformed(at: start)) }
        nodes[current].sizeCells = Int(count)
      case "reg": nodes[current].register = value
      case "ranges": nodes[current].ranges = value
      case "interrupts": nodes[current].interrupts = value
      case "interrupts-extended": nodes[current].interruptsExtended = value
      case "interrupt-parent": nodes[current].interruptParent = cell()
      case "#interrupt-cells": nodes[current].interruptCells = cell()
      case "gpio-controller": nodes[current].gpioController = true
      case "interrupt-map": nodes[current].interruptMap = value
      case "interrupt-map-mask": nodes[current].interruptMapMask = value
      case "phandle", "linux,phandle": nodes[current].phandle = cell()
      case "wakeup-source": nodes[current].wake = true
      case "clock-frequency": nodes[current].clockFrequency = cell()
      case "hid-descr-addr": nodes[current].hidDescriptor = cell()
      case "spi-max-frequency": nodes[current].spiMaxFrequency = cell()
      case "spi-bits-per-word": nodes[current].spiBitsPerWord = cell()
      case "spi-cpol": nodes[current].spiClockPolarityHigh = true
      case "spi-cpha": nodes[current].spiClockPhaseSecond = true
      case "spi-cs-high": nodes[current].spiChipSelectHigh = true
      case "spi-3wire": nodes[current].spiThreeWire = true
      case "#clock-cells": nodes[current].clockCells = cell()
      case "#reset-cells": nodes[current].resetCells = cell()
      case "#power-domain-cells": nodes[current].powerDomainCells = cell()
      case "#interconnect-cells": nodes[current].interconnectCells = cell()
      case "#gpio-cells": nodes[current].gpioCells = cell()
      case "gpio-ranges": nodes[current].gpioRangeProperty = value
      case "gpio-ranges-group-names": nodes[current].gpioRangeGroupNamesProperty = value
      default:
        // At most `dependencies` entries of a phandle plus eight cells. The
        // property count is bounded too: a tree may not use a thousand
        // supply names to make the inventory hold copies of them all.
        if keepsReferenceProperty(property),
          nodes[current].referenceProperties.count < PlatformLimits.dependencies,
          value.count <= PlatformLimits.dependencies * 9 * 4
        {
          nodes[current].referenceProperties[property] = value
        }
      }
    case 4: break
    case 9:
      guard stack.isEmpty, !nodes.isEmpty else { return .failure(.malformed(at: at)) }
      finished = true
    default:
      return .failure(.malformed(at: at - 4))
    }
  }

  var interruptCellsByHandle: [UInt32: UInt32] = [:]
  for node in nodes {
    if let handle = node.phandle, let count = node.interruptCells, count >= 1, count <= 16 {
      interruptCellsByHandle[handle] = count
    }
  }

  // Phandle references into the tree. A phandle that does not single out
  // one node resolves nothing; a controller width over eight cells is not
  // one the power plane accepts. Zero is a valid width (a fixed clock, for
  // example, has no selector).
  struct ReferenceTarget {
    var index: Int
    var cells: Int
  }
  var nodeByHandle: [UInt32: Int] = [:]
  var repeatedHandles: Set<UInt32> = []
  for (index, node) in nodes.enumerated() {
    guard let handle = node.phandle, handle != 0, handle != .max else { continue }
    if nodeByHandle.updateValue(index, forKey: handle) != nil { repeatedHandles.insert(handle) }
  }
  for handle in repeatedHandles { nodeByHandle[handle] = nil }
  func referenceTargets(_ width: (RawNode) -> UInt32?) -> [UInt32: ReferenceTarget] {
    var out: [UInt32: ReferenceTarget] = [:]
    for (handle, index) in nodeByHandle {
      guard let count = width(nodes[index]), count <= 8 else { continue }
      out[handle] = ReferenceTarget(index: index, cells: Int(count))
    }
    return out
  }
  let clockTargets = referenceTargets { $0.clockCells }
  let resetTargets = referenceTargets { $0.resetCells }
  let powerDomainTargets = referenceTargets { $0.powerDomainCells }
  let interconnectTargets = referenceTargets { $0.interconnectCells }
  let gpioTargets = referenceTargets { $0.gpioCells }

  /// The entries of a phandle-and-cells property. A handle that is unknown
  /// or whose width does not fit what remains ends the list there; what was
  /// already whole is still firmware's description.
  func referenceList(_ raw: [UInt8]?, _ targets: [UInt32: ReferenceTarget])
    -> [(handle: UInt32, target: ReferenceTarget, cells: [UInt32])]
  {
    guard let raw, let words = cells(raw) else { return [] }
    var out: [(handle: UInt32, target: ReferenceTarget, cells: [UInt32])] = []
    var at = 0
    while at < words.count, out.count < PlatformLimits.dependencies {
      let handle = words[at]
      at += 1
      guard let target = targets[handle], at + target.cells <= words.count else { break }
      out.append((handle, target, Array(words[at..<at + target.cells])))
      at += target.cells
    }
    return out
  }
  func referenceNames(_ node: RawNode, _ property: String) -> [String] {
    guard let raw = node.referenceProperties[property], let names = deviceTreeStrings(raw) else {
      return []
    }
    return names
  }
  func name(_ names: [String], _ position: Int) -> String? {
    position < names.count ? names[position] : nil
  }

  // A GPIO controller's `gpio-ranges` is mapping evidence owned by that
  // controller. Decode it only after phandles are known. A malformed property
  // is not partially usable ownership evidence: the controller is marked so
  // acquisition fails closed rather than treating missing rows as direct wiring.
  func gpioRangeStrings(_ value: [UInt8]) -> [String]? {
    guard value.last == 0 else { return nil }
    var out: [String] = []
    for part in value.split(separator: 0, omittingEmptySubsequences: false).dropLast() {
      if part.isEmpty {
        out.append("")
      } else if let text = firmwareText(part) {
        out.append(text)
      } else {
        return nil
      }
      guard out.count <= PlatformLimits.dependencies else { return nil }
    }
    return out
  }
  var gpioRangesByNode: [Int: (ranges: [PlatformGpioRange], malformed: Bool)] = [:]
  for (index, node) in nodes.enumerated() where node.gpioController {
    guard let rawRanges = node.gpioRangeProperty else {
      if node.gpioRangeGroupNamesProperty != nil { gpioRangesByNode[index] = ([], true) }
      continue
    }
    var malformed = false
    var words: [UInt32] = []
    if let decoded = cells(rawRanges), !decoded.isEmpty, decoded.count % 4 == 0,
      decoded.count / 4 <= PlatformLimits.dependencies
    {
      words = decoded
    } else {
      malformed = true
    }
    var names: [String]?
    if !malformed, let rawNames = node.gpioRangeGroupNamesProperty {
      if let decodedNames = gpioRangeStrings(rawNames), decodedNames.count == words.count / 4 {
        names = decodedNames
      } else {
        malformed = true
      }
    }
    var ranges: [PlatformGpioRange] = []
    if !malformed {
      for position in 0..<words.count / 4 {
        let at = position * 4
        let handle = words[at]
        let gpioOffset = words[at + 1]
        let pinOffset = words[at + 2]
        let count = words[at + 3]
        guard let target = nodeByHandle[handle] else {
          malformed = true
          break
        }
        if count == 0 {
          guard pinOffset == 0, let group = names?[position], !group.isEmpty else {
            malformed = true
            break
          }
          ranges.append(
            PlatformGpioRange(
              pinControllerHandle: handle, pinControllerPath: nodes[target].path,
              gpioOffset: gpioOffset, pinOffset: 0, count: 0, groupName: group))
        } else {
          // An empty string is the placeholder for a numerical range in a
          // mixed group-name list; a real name on a numerical row is not
          // alternative evidence to choose between.
          if names?[position].isEmpty == false {
            malformed = true
            break
          }
          guard UInt64(gpioOffset) + UInt64(count) <= 0x1_0000_0000,
            UInt64(pinOffset) + UInt64(count) <= 0x1_0000_0000
          else {
            malformed = true
            break
          }
          ranges.append(
            PlatformGpioRange(
              pinControllerHandle: handle, pinControllerPath: nodes[target].path,
              gpioOffset: gpioOffset, pinOffset: pinOffset, count: count))
        }
      }
    }
    if malformed { ranges = [] }
    gpioRangesByNode[index] = (ranges, malformed)
  }

  // Interrupt nexus nodes (DTSpec 0.4 section 2.4.3). A map entry has a
  // child unit address and specifier, the parent's phandle, and a parent
  // unit address and specifier; because the parent's two widths are its
  // own, entries are walked rather than counted with one stride. Lookup is
  // by the masked child pair. The first entry of a key wins, as the first
  // matching row of firmware's table would.
  struct InterruptMapEntry {
    var parent: Int
    var parentAddress: [UInt32]
    var parentSpecifier: [UInt32]
  }
  struct InterruptNexus {
    var childAddressCells: Int
    var childInterruptCells: Int
    var mask: [UInt32]
    var entries: [[UInt32]: InterruptMapEntry]

    func key(unitAddress: [UInt32], specifier: [UInt32]) -> [UInt32] {
      (unitAddress + specifier).enumerated().map { position, value in value & mask[position] }
    }

    func lookup(unitAddress: [UInt32], specifier: [UInt32]) -> InterruptMapEntry? {
      entries[key(unitAddress: unitAddress, specifier: specifier)]
    }
  }
  var nexusByIndex: [Int: InterruptNexus] = [:]
  for (index, node) in nodes.enumerated() where node.interruptMap != nil {
    var nexus = InterruptNexus(
      childAddressCells: node.addressCells,
      childInterruptCells: Int(node.interruptCells ?? 0), mask: [], entries: [:])
    defer { nexusByIndex[index] = nexus }
    guard let raw = node.interruptMap, let words = cells(raw),
      node.addressCells <= 4, nexus.childInterruptCells >= 1, nexus.childInterruptCells <= 16
    else { continue }
    let incomingCells = nexus.childAddressCells + nexus.childInterruptCells
    var mask = [UInt32](repeating: .max, count: incomingCells)
    if let rawMask = node.interruptMapMask {
      guard let given = cells(rawMask), given.count == incomingCells else { continue }
      mask = given
    }
    nexus.mask = mask
    func masked(_ values: ArraySlice<UInt32>) -> [UInt32] {
      (0..<incomingCells).map { values[values.startIndex + $0] & mask[$0] }
    }
    var at = 0
    var rowCount = 0
    var valid = true
    while at < words.count {
      guard rowCount < PlatformLimits.resources * 8,
        at + incomingCells < words.count
      else {
        valid = false
        break
      }
      let child = words[at..<at + incomingCells]
      at += incomingCells
      guard at < words.count, let parent = nodeByHandle[words[at]] else {
        valid = false
        break
      }
      at += 1
      let parentNode = nodes[parent]
      guard parentNode.addressCells <= 4, let parentInterruptCells = parentNode.interruptCells,
        parentInterruptCells >= 1, parentInterruptCells <= 16
      else {
        valid = false
        break
      }
      let parentCells = parentNode.addressCells + Int(parentInterruptCells)
      guard at + parentCells <= words.count else {
        valid = false
        break
      }
      let parentAddress = Array(words[at..<at + parentNode.addressCells])
      at += parentNode.addressCells
      let parentSpecifier = Array(words[at..<at + Int(parentInterruptCells)])
      at += Int(parentInterruptCells)
      rowCount += 1
      let key = masked(child)
      if nexus.entries[key] == nil {
        nexus.entries[key] = InterruptMapEntry(
          parent: parent, parentAddress: parentAddress, parentSpecifier: parentSpecifier)
      }
    }
    if !valid || at != words.count { nexus.entries = [:] }
  }

  /// The child unit address of `index` on its devicetree parent's bus.
  func interruptUnitAddress(_ index: Int) -> [UInt32]? {
    guard let parent = nodes[index].parent else { return nil }
    let width = nodes[parent].addressCells
    if width == 0 { return [] }
    guard let register = cells(nodes[index].register), register.count >= width else { return nil }
    return Array(register[..<width])
  }

  /// Follows interrupt nexus nodes from the parent firmware names to the
  /// controller domain the interrupt reaches. An interrupt with no matching
  /// row resolves to nothing rather than being given to the wrong parent.
  func resolvedInterrupt(
    child index: Int, parent handle: UInt32, specifier: [UInt32]
  ) -> (parent: UInt32, node: Int, cells: [UInt32])? {
    guard var parent = nodeByHandle[handle] else { return nil }
    var unitAddress = interruptUnitAddress(index)
    var cells = specifier
    var hops = 0
    while nexusByIndex[parent] != nil {
      hops += 1
      guard hops <= PlatformLimits.depth, let nexus = nexusByIndex[parent],
        let incomingAddress = unitAddress,
        incomingAddress.count == nexus.childAddressCells,
        cells.count == nexus.childInterruptCells,
        let entry = nexus.lookup(unitAddress: incomingAddress, specifier: cells)
      else { return nil }
      parent = entry.parent
      unitAddress = entry.parentAddress
      cells = entry.parentSpecifier
    }
    guard let final = nodes[parent].phandle else { return nil }
    return (final, parent, cells)
  }

  /// The GPIO interrupt form of a standard two-cell specifier, when the
  /// controller it reaches is a GPIO controller. Anything else stays the
  /// controller-domain interrupt evidence it was.
  func gpioInterrupt(controller: Int, cells: [UInt32]) -> PlatformResource? {
    guard nodes[controller].gpioController, cells.count == 2, cells[0] <= UInt32(UInt16.max)
    else { return nil }
    let trigger: PlatformInterruptTrigger
    let activeLow: Bool
    switch cells[1] {
    case 1: (trigger, activeLow) = (.edge, false)
    case 2: (trigger, activeLow) = (.edge, true)
    case 4: (trigger, activeLow) = (.level, false)
    case 8: (trigger, activeLow) = (.level, true)
    default: return nil
    }
    return .gpioInterrupt(
      controller: nodes[controller].path, pin: UInt16(cells[0]), trigger: trigger,
      activeLow: activeLow, shared: false)
  }

  /// Carries a child-bus address of `bus`'s children up to the root.
  func translate(_ address: UInt64, length: UInt64, from bus: Int) -> UInt64? {
    var address = address
    var bus = bus
    var steps = 0
    while let parent = nodes[bus].parent {
      steps += 1
      guard steps <= PlatformLimits.depth, let raw = nodes[bus].ranges, let map = cells(raw) else {
        return nil
      }
      if !map.isEmpty {
        let child = nodes[bus].addressCells, up = nodes[parent].addressCells
        let sizes = nodes[bus].sizeCells
        let stride = child + up + sizes
        guard stride > 0, map.count % stride == 0 else { return nil }
        var found: UInt64?
        var entry = 0
        while entry < map.count {
          guard let from = number(map[entry..<entry + child]),
            let to = number(map[entry + child..<entry + child + up]),
            let span = number(map[entry + child + up..<entry + stride])
          else { return nil }
          if address >= from, address - from < span, length <= span - (address - from) {
            let (sum, overflow) = to.addingReportingOverflow(address - from)
            guard !overflow else { return nil }
            found = sum
            break
          }
          entry += stride
        }
        guard let found else { return nil }
        address = found
      }
      bus = parent
    }
    return address
  }

  var out: [PlatformNode] = []
  var published = [Bool](repeating: false, count: nodes.count)
  for (index, node) in nodes.enumerated() where node.enabled && !node.compatible.isEmpty {
    guard out.count < PlatformLimits.nodes else { return .failure(.tooLarge) }
    var resources: [PlatformResource] = []
    if let parent = node.parent, let register = cells(node.register) {
      let addressCells = nodes[parent].addressCells, sizeCells = nodes[parent].sizeCells
      let stride = addressCells + sizeCells
      if stride > 0, sizeCells > 0, register.count % stride == 0 {
        var entry = 0
        while entry < register.count, resources.count < PlatformLimits.resources {
          if let address = number(register[entry..<entry + addressCells]),
            let length = number(register[entry + addressCells..<entry + stride]), length > 0,
            let base = translate(address, length: length, from: parent),
            !base.addingReportingOverflow(length - 1).overflow
          {
            resources.append(.memory(base: base, length: length))
          }
          entry += stride
        }
      }
    }
    if let parent = node.parent, nodes[parent].isI2CBus, let register = cells(node.register),
      register.count == 1, resources.count < PlatformLimits.resources
    {
      // Bit 31 of the cell marks a ten-bit address; bit 30 an address the
      // board itself answers at, which is not a device to drive.
      let tenBit = register[0] & 0x8000_0000 != 0
      let address = register[0] & 0x3fff_ffff
      if register[0] & 0x4000_0000 == 0, address <= (tenBit ? 0x3ff : 0x7f) {
        resources.append(
          .i2c(
            controller: nodes[parent].path, address: UInt16(address), tenBit: tenBit,
            hertz: nodes[parent].clockFrequency ?? 100_000))
      }
    }
    if let parent = node.parent, nodes[parent].isSPIBus, let register = cells(node.register),
      register.count == 1, register[0] <= UInt32(UInt16.max), let hertz = node.spiMaxFrequency,
      hertz != 0, resources.count < PlatformLimits.resources
    {
      let dataBits = node.spiBitsPerWord ?? 8
      if dataBits >= 4, dataBits <= 32 {
        resources.append(
          .spi(
            controller: nodes[parent].path, chipSelect: UInt16(register[0]),
            wireMode: node.spiThreeWire ? .threeWire : .fourWire,
            devicePolarity: node.spiChipSelectHigh ? .activeHigh : .activeLow,
            dataBits: UInt8(dataBits),
            clockPhase: node.spiClockPhaseSecond ? .second : .first,
            clockPolarity: node.spiClockPolarityHigh ? .startsHigh : .startsLow,
            hertz: hertz))
      }
    }
    if let extended = cells(node.interruptsExtended), !extended.isEmpty {
      var entry = 0
      while entry < extended.count, resources.count < PlatformLimits.resources {
        guard let count = interruptCellsByHandle[extended[entry]],
          entry + 1 + Int(count) <= extended.count
        else { break }
        let specifier = Array(extended[entry + 1..<entry + 1 + Int(count)])
        if let resolved = resolvedInterrupt(child: index, parent: extended[entry], specifier: specifier) {
          resources.append(
            gpioInterrupt(controller: resolved.node, cells: resolved.cells)
              ?? .interruptCells(parent: resolved.parent, cells: resolved.cells))
        }
        entry += 1 + Int(count)
      }
    } else if let specifiers = cells(node.interrupts), !specifiers.isEmpty {
      // An explicit parent wins. Without one the devicetree parent is the
      // interrupt parent when it is the root of an interrupt domain (a
      // controller or nexus, marked by `#interrupt-cells`); otherwise the
      // inherited parent of the nearest ancestor naming one applies. When
      // that domain root has no phandle the resource cannot be named in this
      // inventory at all, so inheritance must not bypass it.
      var handle = node.interruptParent
      var directParentIsDomain = false
      if handle == nil, let parent = node.parent, nodes[parent].interruptCells != nil {
        directParentIsDomain = true
        handle = nodes[parent].phandle
      }
      if !directParentIsDomain {
        var up = node.parent
        while handle == nil, let ancestor = up {
          handle = nodes[ancestor].interruptParent
          up = nodes[ancestor].parent
        }
      }
      if let handle, let count = interruptCellsByHandle[handle], specifiers.count % Int(count) == 0 {
        var entry = 0
        while entry < specifiers.count, resources.count < PlatformLimits.resources {
          let specifier = Array(specifiers[entry..<entry + Int(count)])
          if let resolved = resolvedInterrupt(child: index, parent: handle, specifier: specifier) {
            resources.append(
              gpioInterrupt(controller: resolved.node, cells: resolved.cells)
                ?? .interruptCells(parent: resolved.parent, cells: resolved.cells))
          }
          entry += Int(count)
        }
      }
    }

    // Power-plane references. The controller path plus the unchanged cells
    // are the name `PowerControl` and the platform-service families share;
    // the name lists only explain the reference to a driver that already
    // knows its own binding.
    var dependencies: [PlatformDependency] = []
    func addDependency(_ dependency: PlatformDependency) {
      if dependencies.count < PlatformLimits.dependencies { dependencies.append(dependency) }
    }
    let clockNames = referenceNames(node, "clock-names")
    for (position, reference) in referenceList(node.referenceProperties["clocks"], clockTargets)
      .enumerated()
    {
      addDependency(
        .clock(
          controller: nodes[reference.target.index].path, cells: reference.cells,
          name: name(clockNames, position)))
    }
    let resetNames = referenceNames(node, "reset-names")
    for (position, reference) in referenceList(node.referenceProperties["resets"], resetTargets)
      .enumerated()
    {
      addDependency(
        .reset(
          controller: nodes[reference.target.index].path, cells: reference.cells,
          name: name(resetNames, position)))
    }
    for reference in referenceList(node.referenceProperties["power-domains"], powerDomainTargets) {
      addDependency(.powerDomain(controller: nodes[reference.target.index].path, cells: reference.cells))
    }
    let interconnectNames = referenceNames(node, "interconnect-names")
    for (position, reference) in referenceList(
      node.referenceProperties["interconnects"], interconnectTargets
    ).enumerated() {
      addDependency(
        .interconnect(
          controller: nodes[reference.target.index].path, cells: reference.cells,
          name: name(interconnectNames, position)))
    }

    let gpioNames = referenceNames(node, "gpio-names")
    for (position, reference) in referenceList(node.referenceProperties["gpios"], gpioTargets)
      .enumerated()
    {
      addDependency(
        .gpio(
          controller: nodes[reference.target.index].path, cells: reference.cells,
          name: name(gpioNames, position)))
    }
    for property in node.referenceProperties.keys.sorted() where property.hasSuffix("-gpios") {
      let purpose = String(property.dropLast("-gpios".count))
      guard !purpose.isEmpty else { continue }
      for reference in referenceList(node.referenceProperties[property], gpioTargets) {
        addDependency(
          .gpio(controller: nodes[reference.target.index].path, cells: reference.cells, name: purpose))
      }
    }

    for property in node.referenceProperties.keys.sorted() where property.hasSuffix("-supply") {
      let supply = String(property.dropLast("-supply".count))
      guard !supply.isEmpty, supply.utf8.count <= PlatformLimits.stringBytes,
        let raw = node.referenceProperties[property], raw.count == 4,
        let handle = cells(raw)?.first, let target = nodeByHandle[handle]
      else { continue }
      addDependency(.regulator(supply: supply, node: nodes[target].path, handle: handle))
    }

    let pinNames = referenceNames(node, "pinctrl-names")
    let pinControls = node.referenceProperties.keys.compactMap { key in
      pinControlPosition(key).map { (key, $0) }
    }.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 < $1.1 }
    for (pinControl, position) in pinControls {
      guard let raw = node.referenceProperties[pinControl],
        let handles = cells(raw)
      else { continue }
      var states: [PlatformPinControlState] = []
      for handle in handles {
        guard let target = nodeByHandle[handle], states.count < PlatformLimits.dependencies else {
          continue
        }
        states.append(PlatformPinControlState(handle: handle, path: nodes[target].path))
      }
      if !states.isEmpty {
        addDependency(
          .pinControl(position: position, name: name(pinNames, Int(position)), states: states))
      }
    }

    // A SPI controller's `cs-gpios` is not a consumer dependency of the
    // controller in the power-plane sense: it is chip-select wiring evidence
    // whose entry position is the logical chip-select number. Decode it
    // separately and fail closed on any truncation, unsupported GPIO width,
    // unknown flag or duplicated line; the generic dependency pass above is
    // intentionally not authority for this meaning.
    var spiChipSelects: [PlatformSPIChipSelectGPIO] = []
    var malformedSPIChipSelects = false
    if node.isSPIBus, let rawSelects = node.referenceProperties["cs-gpios"] {
      if let words = cells(rawSelects), !words.isEmpty {
        var at = 0
        var seenLines: Set<String> = []
        while at < words.count, !malformedSPIChipSelects {
          guard spiChipSelects.count <= Int(UInt16.max) else {
            malformedSPIChipSelects = true
            break
          }
          let handle = words[at]
          at += 1
          guard let target = gpioTargets[handle], at + target.cells <= words.count else {
            malformedSPIChipSelects = true
            break
          }
          let specifier = Array(words[at..<at + target.cells])
          at += target.cells
          guard target.cells == 2, specifier[1] & ~UInt32(1) == 0 else {
            malformedSPIChipSelects = true
            break
          }
          let controllerPath = nodes[target.index].path
          let pin = specifier[0]
          guard seenLines.insert("\(controllerPath)#\(pin)").inserted else {
            malformedSPIChipSelects = true
            break
          }
          spiChipSelects.append(
            PlatformSPIChipSelectGPIO(
              position: UInt16(spiChipSelects.count), gpioControllerPath: controllerPath,
              pin: pin, activeLow: specifier[1] & 1 != 0))
        }
        if at != words.count { malformedSPIChipSelects = true }
      } else {
        malformedSPIChipSelects = true
      }
    }

    var properties: [String: PropertyValue] = [
      "dt.path": .string(node.path),
      "dt.compatible": node.compatible.count == 1
        ? .string(node.compatible[0]) : .array(node.compatible.map { .string($0) }),
      "power.wakeCapable": .bool(node.wake),
    ]
    if let model = node.model { properties["dt.model"] = .string(model) }
    var ancestor = node.parent
    while let up = ancestor, !published[up] { ancestor = nodes[up].parent }
    published[index] = true
    var described = PlatformNode(
      source: .deviceTree,
      description: NodeDescriptionInput(
        name: node.name, busLocalAddress: Array(node.path.utf8), properties: properties),
      parentPath: ancestor.map { nodes[$0].path }, path: node.path, resources: resources,
      identities: node.compatible)
    described.dependencies = dependencies
    if let gpioRanges = gpioRangesByNode[index] {
      described.gpioRanges = gpioRanges.ranges
      described.hasMalformedGPIORanges = gpioRanges.malformed
    }
    described.spiChipSelectGPIOs = malformedSPIChipSelects ? [] : spiChipSelects
    described.hasMalformedSPIChipSelectGPIOs = malformedSPIChipSelects
    if node.compatible.contains(PlatformHIDOverI2C.deviceTreeCompatible),
      let register = node.hidDescriptor, register <= 0xffff
    {
      described.hidDescriptorRegister = UInt16(register)
    }
    out.append(described)
  }
  return .success(out)
}
