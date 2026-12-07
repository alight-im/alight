import KCore
import TarwinBoot
import Testing

private struct SecureElementTree: ByteSource {
  var bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

private struct SecureElementTreeWriter {
  var structure: [UInt8] = []
  var strings: [UInt8] = []
  var offsets: [String: UInt32] = [:]

  private static func put32(_ x: UInt32, _ bytes: inout [UInt8]) {
    bytes.append(UInt8((x >> 24) & 255))
    bytes.append(UInt8((x >> 16) & 255))
    bytes.append(UInt8((x >> 8) & 255))
    bytes.append(UInt8(x & 255))
  }

  mutating func begin(_ name: String) {
    Self.put32(1, &structure)
    structure += Array(name.utf8) + [0]
    while structure.count & 3 != 0 { structure.append(0) }
  }

  mutating func end() { Self.put32(2, &structure) }

  mutating func property(_ name: String, _ value: [UInt8]) {
    let offset: UInt32
    if let existing = offsets[name] {
      offset = existing
    } else {
      offset = UInt32(strings.count)
      strings += Array(name.utf8) + [0]
      offsets[name] = offset
    }
    Self.put32(3, &structure)
    Self.put32(UInt32(value.count), &structure)
    Self.put32(offset, &structure)
    structure += value
    while structure.count & 3 != 0 { structure.append(0) }
  }

  mutating func stringProperty(_ name: String, _ value: String) {
    property(name, Array(value.utf8) + [0])
  }

  mutating func stringListProperty(_ name: String, _ values: [String]) {
    var bytes: [UInt8] = []
    for value in values { bytes += Array(value.utf8) + [0] }
    property(name, bytes)
  }

  mutating func cellProperty(_ name: String, _ values: [UInt32]) {
    var bytes: [UInt8] = []
    for value in values { Self.put32(value, &bytes) }
    property(name, bytes)
  }

  mutating func cells64Property(_ name: String, _ values: [UInt64]) {
    var bytes: [UInt8] = []
    for value in values {
      Self.put32(UInt32(value >> 32), &bytes)
      Self.put32(UInt32(value & 0xffff_ffff), &bytes)
    }
    property(name, bytes)
  }

  mutating func finish() -> SecureElementTree {
    Self.put32(9, &structure)
    var bytes: [UInt8] = []
    let structureOffset = 56
    let stringsOffset = structureOffset + structure.count
    let total = stringsOffset + strings.count
    for value in [
      0xd00d_feed, UInt32(total), UInt32(structureOffset), UInt32(stringsOffset), 40, 17, 16,
      0, UInt32(strings.count), UInt32(structure.count),
    ] { Self.put32(UInt32(value), &bytes) }
    bytes += Array(repeating: 0, count: 16)
    bytes += structure
    bytes += strings
    return SecureElementTree(bytes: bytes)
  }
}

private func secureElementNode(
  _ writer: inout SecureElementTreeWriter,
  base: UInt64 = 0xe000_1000, length: UInt64 = 0x200,
  compatible: [String] = ["tarwin,secure-element"], status: String? = nil,
  registerBytes: [UInt8]? = nil, omitRegister: Bool = false
) {
  writer.begin("secure-element@e0001000")
  if !compatible.isEmpty { writer.stringListProperty("compatible", compatible) }
  if let status { writer.stringProperty("status", status) }
  if let registerBytes {
    writer.property("reg", registerBytes)
  } else if !omitRegister {
    writer.cells64Property("reg", [base, length])
  }
  writer.end()
}

private func secureElementTree(
  base: UInt64 = 0xe000_1000, length: UInt64 = 0x200,
  compatible: [String] = ["tarwin,secure-element"], status: String? = nil,
  registerBytes: [UInt8]? = nil, omitRegister: Bool = false, noise: Int = 0
) -> SecureElementTree {
  var writer = SecureElementTreeWriter()
  writer.begin("")
  writer.cellProperty("#address-cells", [2])
  writer.cellProperty("#size-cells", [2])
  secureElementNode(
    &writer, base: base, length: length, compatible: compatible, status: status,
    registerBytes: registerBytes, omitRegister: omitRegister)
  for index in 0..<noise {
    writer.begin("noise@\(String(index, radix: 16))")
    writer.stringListProperty("compatible", ["noise-device"])
    writer.cells64Property("reg", [UInt64(0x1000 * (index + 1)), 0x100])
    writer.end()
  }
  writer.end()
  return writer.finish()
}

private func secureElementFailure(
  _ tree: SecureElementTree
) -> DeviceTreeSecureElementDiscoveryFailure? {
  if case .failure(let failure) = admitDeviceTreeSecureElementInterface(tree) { return failure }
  return nil
}

@Test("device-tree secure-element node admits its translated mailbox window")
func deviceTreeSecureElementPositive() {
  var writer = SecureElementTreeWriter()
  writer.begin("")
  writer.cellProperty("#address-cells", [2])
  writer.cellProperty("#size-cells", [2])
  writer.begin("outer")
  writer.cellProperty("#address-cells", [2])
  writer.cellProperty("#size-cells", [2])
  writer.cells64Property("ranges", [0x2000, 0x8000_0000, 0x1000])
  writer.begin("inner")
  writer.cellProperty("#address-cells", [2])
  writer.cellProperty("#size-cells", [2])
  writer.cells64Property("ranges", [0x1000, 0x2000, 0x200])
  secureElementNode(&writer, base: 0x1000, length: 0x200)
  writer.end()
  writer.end()
  writer.end()
  guard case .success(let evidence) = admitDeviceTreeSecureElementInterface(writer.finish()),
    let interface = evidence
  else { Issue.record("expected positive secure-element evidence"); return }
  #expect(interface.baseAddress == 0x8000_0000)
  #expect(interface.windowBytes == 0x200)
}

@Test("device-tree secure-element valid absence and disabled nodes are negative evidence")
func deviceTreeSecureElementNegativeEvidence() {
  guard case .success(let absent) = admitDeviceTreeSecureElementInterface(
    secureElementTree(compatible: []))
  else { Issue.record("expected tree without a secure element to scan"); return }
  #expect(absent == nil)
  guard case .success(let disabled) = admitDeviceTreeSecureElementInterface(
    secureElementTree(status: "disabled"))
  else { Issue.record("expected disabled secure element to scan"); return }
  #expect(disabled == nil)
}

@Test("device-tree secure-element malformed and ambiguous evidence is exact")
func deviceTreeSecureElementNegativeValidation() {
  #expect(secureElementFailure(secureElementTree(omitRegister: true)) == .missingRegisterWindow(depth: 2))
  #expect(
    secureElementFailure(secureElementTree(registerBytes: [0, 0, 0, 1]))
      == .malformedRegisterWindow(depth: 2))
  #expect(
    secureElementFailure(secureElementTree(length: 0x100))
      == .registerWindowTooSmall(requiredBytes: 0x200, windowBytes: 0x100))

  var writer = SecureElementTreeWriter()
  writer.begin("")
  writer.cellProperty("#address-cells", [2])
  writer.cellProperty("#size-cells", [2])
  secureElementNode(&writer, base: 0xe000_1000)
  secureElementNode(&writer, base: 0xe000_2000)
  writer.end()
  #expect(secureElementFailure(writer.finish()) == .ambiguousSecureElement)
}

@Test("device-tree secure-element refuses absent and incomplete bus mappings")
func deviceTreeSecureElementMappingValidation() {
  var missing = SecureElementTreeWriter()
  missing.begin("")
  missing.cellProperty("#address-cells", [2])
  missing.cellProperty("#size-cells", [2])
  missing.begin("bus")
  missing.cellProperty("#address-cells", [2])
  missing.cellProperty("#size-cells", [2])
  secureElementNode(&missing, base: 0x1000)
  missing.end()
  missing.end()
  #expect(secureElementFailure(missing.finish()) == .unmappedRegisterWindow(depth: 2))

  var incomplete = SecureElementTreeWriter()
  incomplete.begin("")
  incomplete.cellProperty("#address-cells", [2])
  incomplete.cellProperty("#size-cells", [2])
  incomplete.begin("bus")
  incomplete.cellProperty("#address-cells", [2])
  incomplete.cellProperty("#size-cells", [2])
  incomplete.cells64Property("ranges", [0x1000, 0x8000_0000, 0x100])
  secureElementNode(&incomplete, base: 0x1000, length: 0x200)
  incomplete.end()
  incomplete.end()
  #expect(secureElementFailure(incomplete.finish()) == .unmappedRegisterWindow(depth: 2))
}

@Test("device-tree secure-element malformed compatible tails and deep candidates refuse exactly")
func deviceTreeSecureElementStructuralRefusals() {
  var malformed = SecureElementTreeWriter()
  malformed.begin("")
  malformed.cellProperty("#address-cells", [2])
  malformed.cellProperty("#size-cells", [2])
  malformed.begin("secure-element@e0001000")
  malformed.property("compatible", Array("tarwin,secure-element".utf8) + [0, 65])
  malformed.cells64Property("reg", [0xe000_1000, 0x200])
  malformed.end()
  malformed.end()
  #expect(secureElementFailure(malformed.finish()) == .malformedCompatible(depth: 2))

  var deep = SecureElementTreeWriter()
  deep.begin("")
  deep.cellProperty("#address-cells", [2])
  deep.cellProperty("#size-cells", [2])
  for depth in 0..<15 {
    deep.begin("bus\(depth)")
    deep.cellProperty("#address-cells", [2])
    deep.cellProperty("#size-cells", [2])
    deep.property("ranges", [])
  }
  secureElementNode(&deep)
  for _ in 0..<16 { deep.end() }
  #expect(
    secureElementFailure(deep.finish())
      == .unsupportedNodeDepth(depth: 17, maximum: 16))
}

@Test("device-tree secure-element scan cost stays linear in tree size")
func deviceTreeSecureElementScanScale() {
  final class CountingSource: ByteSource {
    let base: SecureElementTree
    var reads = 0
    init(_ base: SecureElementTree) { self.base = base }
    func byteCount() -> UInt64 { base.byteCount() }
    func byteAt(_ offset: UInt64) -> UInt8 {
      reads += 1
      return base.byteAt(offset)
    }
  }
  func scanCost(noise: Int) -> (bytes: UInt64, reads: Int) {
    let source = CountingSource(secureElementTree(noise: noise))
    guard case .success(let answer) = admitDeviceTreeSecureElementInterface(source),
      answer != nil
    else { Issue.record("expected positive evidence during scale scan"); return (0, 0) }
    return (source.byteCount(), source.reads)
  }
  let small = scanCost(noise: 16)
  let large = scanCost(noise: 512)
  #expect(large.bytes > small.bytes * 8)
  #expect(Double(large.reads) / Double(large.bytes) <= Double(small.reads) / Double(small.bytes))
}

private struct SecureElementCompositionFixture {
  var block: [UInt8]
  var map: [UInt8]
  var blockAddress: UInt64 = 0x10000
  var mapAddress: UInt64 = 0x12000
  var deviceTree: UInt64 = 0x50000
}

private func secureElementCompositionFixture(
  deviceTree: UInt64 = 0x50000
) -> SecureElementCompositionFixture {
  let regions = [
    PhysicalRegion(base: 0x10000, length: 0x1000, kind: 8, attributes: 0),
    PhysicalRegion(base: 0x12000, length: 0x1000, kind: 8, attributes: 0),
    PhysicalRegion(base: 0x20000, length: 0x1800, kind: 7, attributes: 0),
    PhysicalRegion(base: 0x30000, length: 0x800, kind: 1, attributes: 0),
    PhysicalRegion(base: 0x30800, length: 0x800, kind: 5, attributes: 0),
    PhysicalRegion(base: 0x40000, length: 0x1000, kind: 1, attributes: 0),
    PhysicalRegion(base: 0x50000, length: 0x1000, kind: 1, attributes: 0),
    PhysicalRegion(base: 0x51000, length: 0xf000, kind: 0, attributes: 0),
    PhysicalRegion(base: 0x100000, length: 0x800000, kind: 0, attributes: 0),
    PhysicalRegion(base: 0x900000, length: 0x800000, kind: 0, attributes: 0),
  ].sorted { $0.base < $1.base }
  var info = emptyBootInfo()
  info.year = 26
  info.month = 11
  info.week = 1
  info.mapAddress = 0x12000
  info.deviceTree = deviceTree
  info.rsdp = 0x50800
  info.mapCount = UInt64(regions.count)
  info.bootSet = 0x20000
  info.bootSetSize = UInt64(verificationBootSet.count)
  info.logAddress = 0x30000
  info.logSize = 0x800
  info.kernelVirtual = 0xffff_8000_0000_4000
  info.kernelPhysical = 0x40000
  info.slot = 1
  info.security = 1
  info.entropy0 = 0x9e37_79b9_7f4a_7c15
  info.entropy3 = 0x243f_6a88_85a3_08d3
  var map: [UInt8] = []
  for region in regions {
    for offset in 0..<32 { map.append(regionByte(region, offset: UInt64(offset))) }
  }
  return SecureElementCompositionFixture(
    block: (0..<4096).map { bootInfoByte(info, offset: UInt64($0)) }, map: map,
    deviceTree: deviceTree)
}

private func admitSecureElementHandoff(
  _ fixture: SecureElementCompositionFixture, into composition: inout EarlyBootComposition
) -> EarlyBootCompositionFailure? {
  let history = [TarwinTrainVersion.current]
  return history.withUnsafeBufferPointer { trainHistory in
    fixture.block.withUnsafeBytes { block in
      fixture.map.withUnsafeBytes { map in
        if case .failure(let failure) = composition.admitHandoff(
          block: block, at: fixture.blockAddress, map: map, at: fixture.mapAddress,
          currentTrain: .current, trainHistory: trainHistory)
        { return failure }
        return nil
      }
    }
  }
}

private func secureElementCompositionMemory(_ tree: SecureElementTree) -> HostBytes {
  var memory = HostBytes(count: 0x52000)
  for (index, byte) in tree.bytes.enumerated() {
    memory.putByte(UInt64(0x50000 + index), value: byte)
  }
  return memory
}

@Test("composition admits device-tree secure-element evidence exact-once after ownership binding")
func compositionAdmitsDeviceTreeSecureElementPositive() {
  let fixture = secureElementCompositionFixture()
  let memory = secureElementCompositionMemory(secureElementTree())
  var composition = EarlyBootComposition()
  #expect(admitSecureElementHandoff(fixture, into: &composition) == nil)
  let result = fixture.map.withUnsafeBytes {
    composition.admitDeviceTreeSecureElementInterface(memory, map: $0, at: fixture.mapAddress)
  }
  guard case .success(let answer) = result, let interface = answer else {
    Issue.record("expected positive composition evidence")
    return
  }
  #expect(interface.baseAddress == 0xe000_1000)
  #expect(interface.windowBytes == 0x200)
  #expect(composition.deviceTreeSecureElement == interface)
  #expect(composition.deviceTreeSecureElementEvidenceAdmitted)
  let again = fixture.map.withUnsafeBytes {
    composition.admitDeviceTreeSecureElementInterface(memory, map: $0, at: fixture.mapAddress)
  }
  #expect(again == .failure(.deviceTreeSecureElementAlreadyAdmitted))
}

@Test("composition records device-tree secure-element valid negative evidence exact-once")
func compositionAdmitsDeviceTreeSecureElementNegative() {
  let fixture = secureElementCompositionFixture()
  let memory = secureElementCompositionMemory(secureElementTree(status: "disabled"))
  var composition = EarlyBootComposition()
  #expect(admitSecureElementHandoff(fixture, into: &composition) == nil)
  let result = fixture.map.withUnsafeBytes {
    composition.admitDeviceTreeSecureElementInterface(memory, map: $0, at: fixture.mapAddress)
  }
  guard case .success(let answer) = result else {
    Issue.record("expected successful negative composition evidence")
    return
  }
  #expect(answer == nil)
  #expect(composition.deviceTreeSecureElementEvidenceAdmitted)
  #expect(composition.deviceTreeSecureElement == nil)
}

@Test("composition refuses secure-element windows overlapping allocator memory")
func compositionRefusesDeviceTreeSecureElementAllocatorOverlap() {
  let fixture = secureElementCompositionFixture()
  let memory = secureElementCompositionMemory(secureElementTree(base: 0x100000))
  var composition = EarlyBootComposition()
  #expect(admitSecureElementHandoff(fixture, into: &composition) == nil)
  let result = fixture.map.withUnsafeBytes {
    composition.admitDeviceTreeSecureElementInterface(memory, map: $0, at: fixture.mapAddress)
  }
  #expect(result == .failure(.deviceTreeSecureElementOwnership(.deviceMemoryWindowInUsableMemory)))
  #expect(!composition.deviceTreeSecureElementEvidenceAdmitted)
}
