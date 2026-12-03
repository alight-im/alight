/// Operation regions, field units and buffer fields (ACPI 6.5 §19.6.48,
/// §19.6.101, §5.5.2.4).
import TarwinDevice

extension AcpiInterpreter {
  func readBits(_ bytes: [UInt8], bit: Int, bits: Int) -> [UInt8] {
    var result = [UInt8](repeating: 0, count: (bits + 7) / 8)
    for i in 0..<bits {
      let source = bit + i
      if bytes[source >> 3] >> UInt8(source & 7) & 1 != 0 {
        result[i >> 3] |= 1 << UInt8(i & 7)
      }
    }
    return result
  }

  func writeBits(_ bytes: inout [UInt8], bit: Int, bits: Int, _ source: [UInt8]) {
    for i in 0..<bits {
      let target = bit + i
      let mask: UInt8 = 1 << UInt8(target & 7)
      if source[i >> 3] >> UInt8(i & 7) & 1 != 0 {
        bytes[target >> 3] |= mask
      } else {
        bytes[target >> 3] &= ~mask
      }
    }
  }

  mutating func readField(_ field: AcpiField, _ node: Int32) throws(AcpiError) -> AcpiValue {
    guard field.bits <= UInt64(limits.objectSize) * 8 else { throw .capacity }
    if field.lock { guard host.globalLock(acquire: true) else { throw .region } }
    let bytes: [UInt8]
    do throws(AcpiError) { bytes = try transfer(field, nil) } catch {
      if field.lock { _ = host.globalLock(acquire: false) }
      throw error
    }
    if field.lock { _ = host.globalLock(acquire: false) }
    return fieldValue(bytes, bits: field.bits)
  }

  mutating func writeField(_ field: AcpiField, _ node: Int32, _ source: [UInt8])
    throws(AcpiError)
  {
    guard field.bits <= UInt64(limits.objectSize) * 8 else { throw .capacity }
    if field.lock { guard host.globalLock(acquire: true) else { throw .region } }
    do throws(AcpiError) { _ = try transfer(field, source) } catch {
      if field.lock { _ = host.globalLock(acquire: false) }
      throw error
    }
    if field.lock { _ = host.globalLock(acquire: false) }
  }

  /// Reads (`source == nil`) or writes a field one access unit at a time.
  /// A unit the field covers only partly is completed by the update rule on
  /// write: Preserve reads it first, WriteAsOnes and WriteAsZeros fill it.
  private mutating func transfer(_ field: AcpiField, _ source: [UInt8]?)
    throws(AcpiError) -> [UInt8]
  {
    let unitBits = UInt64(field.access) * 8
    var result = [UInt8](repeating: 0, count: Int((field.bits + 7) / 8))
    if case .bank(_, let bank, let value) = field.kind {
      try store(.integer(value), toNode: bank)
    }
    var unit = field.bit / unitBits
    let last = (field.bit + field.bits - 1) / unitBits
    while unit <= last {
      try tick()
      let unitStart = unit * unitBits
      let low = max(field.bit, unitStart)
      let high = min(field.bit + field.bits, unitStart + unitBits)
      let count = high - low
      let shift = low - unitStart
      let mask: UInt64 = count == 64 ? .max : ((1 << count) - 1) << shift
      let offset = unit * UInt64(field.access)
      if let source {
        var word: UInt64 = 0
        if count < unitBits {
          switch field.update {
          case 0: word = try unitRead(field, offset) & ~mask
          case 1: word = ~mask
          default: word = 0
          }
        }
        var piece: UInt64 = 0
        let from = low - field.bit
        for i in 0..<count where source[Int((from + i) >> 3)] >> UInt8((from + i) & 7) & 1 != 0 {
          piece |= 1 << i
        }
        word |= piece << shift
        if field.access < 8 { word &= (1 << unitBits) - 1 }
        try unitWrite(field, offset, word)
      } else {
        let word = (try unitRead(field, offset) & mask) >> shift
        let to = low - field.bit
        for i in 0..<count where word >> i & 1 != 0 {
          result[Int((to + i) >> 3)] |= 1 << UInt8((to + i) & 7)
        }
      }
      unit += 1
    }
    return result
  }

  private mutating func unitRead(_ field: AcpiField, _ offset: UInt64) throws(AcpiError) -> UInt64 {
    switch field.kind {
    case .region(let region), .bank(let region, _, _):
      let access = try regionAccess(region, offset, field.access)
      guard let value = host.regionRead(access) else { throw .region }
      return field.access < 8 ? value & ((1 << (UInt64(field.access) * 8)) - 1) : value
    case .index(let index, let data):
      try store(.integer(offset), toNode: index)
      return try toInteger(try nodeValue(data))
    }
  }

  private mutating func unitWrite(_ field: AcpiField, _ offset: UInt64, _ value: UInt64)
    throws(AcpiError)
  {
    switch field.kind {
    case .region(let region), .bank(let region, _, _):
      let access = try regionAccess(region, offset, field.access)
      guard host.regionWrite(access, value) else { throw .region }
    case .index(let index, let data):
      try store(.integer(offset), toNode: index)
      try store(.integer(value), toNode: data)
    }
  }

  private mutating func regionAccess(_ node: Int32, _ offset: UInt64, _ width: UInt8)
    throws(AcpiError) -> AcpiRegionAccess
  {
    guard case .region(let region) = nodes[Int(node)].object else { throw .type }
    guard offset <= region.length, UInt64(width) <= region.length - offset else { throw .region }
    var function: AcpiPciFunction?
    switch region.space {
    case AcpiRegionSpace.pciConfig:
      if let known = regionFunctions[node] {
        function = known
      } else {
        let resolved = try pciFunction(of: node)
        regionFunctions[node] = resolved
        function = resolved
      }
    case AcpiRegionSpace.smbus, AcpiRegionSpace.ipmi, AcpiRegionSpace.genericSerialBus:
      throw .unsupported
    default: break
    }
    return AcpiRegionAccess(
      space: region.space, address: region.base + offset, width: width, pci: function,
      region: id(node))
  }

  /// Evaluates a child object such as `_ADR` to an integer, if it exists.
  mutating func childInteger(_ node: Int32, _ name: UInt32) throws(AcpiError) -> UInt64? {
    guard let found = children[UInt64(UInt32(bitPattern: node)) << 32 | UInt64(name)] else {
      return nil
    }
    return try toInteger(try evaluateNode(found, []))
  }

  /// Evaluates a node as the root of a nested evaluation: a method is
  /// invoked, anything else read.
  mutating func evaluateNode(_ node: Int32, _ arguments: [AcpiValue])
    throws(AcpiError) -> AcpiValue
  {
    var node = node
    while case .alias(let target) = nodes[Int(node)].object { node = target }
    if case .method(let method) = nodes[Int(node)].object {
      return try invoke(node, method, arguments)
    }
    guard arguments.isEmpty else { throw .type }
    // Reading a field needs an integer width; outside any method the
    // defining block of the namespace root decides.
    if frames.isEmpty { return try withRootFrame { (me: inout Self) throws(AcpiError) in try me.nodeValue(node) } }
    return try nodeValue(node)
  }

  mutating func withRootFrame<T>(_ body: (inout Self) throws(AcpiError) -> T)
    throws(AcpiError) -> T
  {
    guard !blocks.isEmpty else { throw .notFound }
    frames.append(
      AcpiFrame(
        serial: nextFrame, block: 0, scope: 0, locals: [], arguments: [], base: nodes.count,
        method: false))
    nextFrame &+= 1
    defer { frames.removeLast() }
    return try body(&self)
  }

  /// The PCI function a PCI_Config region addresses (ACPI 6.5 §6.5.6.. and
  /// §19.6.100): device and function from the `_ADR` of the device that
  /// contains the region, segment and base bus from `_SEG` and `_BBN` of the
  /// enclosing PCI root bridge, and the bus by following the secondary bus
  /// of every bridge between them.
  private mutating func pciFunction(of region: Int32) throws(AcpiError) -> AcpiPciFunction {
    var chain: [Int32] = []
    var at = nodes[Int(region)].parent
    var rootBridge: Int32?
    while at >= 0 {
      if case .device = nodes[Int(at)].object {
        if try isPciRoot(at) {
          rootBridge = at
          break
        }
        chain.append(at)
      }
      at = nodes[Int(at)].parent
    }
    guard let rootBridge, chain.count <= 255 else { throw .region }
    let segment = try childInteger(rootBridge, acpiSegment("_SEG")) ?? 0
    var bus = try childInteger(rootBridge, acpiSegment("_BBN")) ?? 0
    guard segment <= 0xffff, bus <= 0xff else { throw .region }
    if chain.isEmpty {
      // The region belongs to the root bridge itself: its host bridge
      // function on the base bus.
      let address = try childInteger(rootBridge, acpiSegment("_ADR")) ?? 0
      return AcpiPciFunction(
        segment: UInt16(segment), bus: UInt8(bus),
        device: UInt8(truncatingIfNeeded: address >> 16) & 0x1f,
        function: UInt8(truncatingIfNeeded: address) & 7)
    }
    var index = chain.count - 1
    while index > 0 {
      let address = try childInteger(chain[index], acpiSegment("_ADR")) ?? 0
      let bridge = AcpiPciFunction(
        segment: UInt16(segment), bus: UInt8(bus),
        device: UInt8(truncatingIfNeeded: address >> 16) & 0x1f,
        function: UInt8(truncatingIfNeeded: address) & 7)
      func config(_ offset: UInt64) -> UInt64? {
        host.regionRead(
          AcpiRegionAccess(
            space: AcpiRegionSpace.pciConfig, address: offset, width: 1, pci: bridge,
            region: id(region)))
      }
      guard let header = config(0x0e), let secondary = config(0x19) else { throw .region }
      // Only a PCI-to-PCI or CardBus bridge has a bus behind it.
      guard header & 0x7f == 1 || header & 0x7f == 2 else { throw .region }
      bus = secondary & 0xff
      index -= 1
    }
    let address = try childInteger(chain[0], acpiSegment("_ADR")) ?? 0
    return AcpiPciFunction(
      segment: UInt16(segment), bus: UInt8(bus),
      device: UInt8(truncatingIfNeeded: address >> 16) & 0x1f,
      function: UInt8(truncatingIfNeeded: address) & 7)
  }

  /// `_HID` or `_CID` names a PCI or PCI Express root bridge.
  mutating func isPciRoot(_ device: Int32) throws(AcpiError) -> Bool {
    func isRootID(_ value: AcpiValue) -> Bool {
      switch value {
      case .integer(let id): return id == 0x030a_d041 || id == 0x080a_d041
      case .string(let name):
        return name.bytes == Array("PNP0A03".utf8) || name.bytes == Array("PNP0A08".utf8)
      default: return false
      }
    }
    for name in [acpiSegment("_HID"), acpiSegment("_CID")] {
      guard let found = children[UInt64(UInt32(bitPattern: device)) << 32 | UInt64(name)] else {
        continue
      }
      let value = try evaluateNode(found, [])
      if isRootID(value) { return true }
      if case .package(let package) = value {
        for element in package.elements {
          if isRootID(element) { return true }
        }
      }
    }
    return false
  }
}
