import KCore
import TarwinBoot
import Testing

@testable import Tarboot

@Test func treeProcessorScratchDoesNotOverlapTree() {
  var structure: [UInt8] = []
  func word(_ value: UInt32) {
    for i in 0..<4 { structure.append(UInt8(truncatingIfNeeded: value >> (24 - 8 * i))) }
  }
  func node(_ name: String) {
    word(1)
    structure.append(contentsOf: name.utf8)
    structure.append(0)
    while structure.count % 4 != 0 { structure.append(0) }
  }
  func property(_ name: Int, _ value: [UInt8]) {
    word(3); word(UInt32(value.count)); word(UInt32(name))
    structure.append(contentsOf: value)
    while structure.count % 4 != 0 { structure.append(0) }
  }
  let addressName = "#address-cells", sizeName = "#size-cells", typeName = "device_type"
  let sizeOffset = addressName.utf8.count + 1
  let typeOffset = sizeOffset + sizeName.utf8.count + 1
  let regOffset = typeOffset + typeName.utf8.count + 1
  let names = Array((addressName + "\0" + sizeName + "\0" + typeName + "\0reg\0").utf8)
  node(""); node("cpus")
  property(0, [0, 0, 0, 1]); property(sizeOffset, [0, 0, 0, 0])
  node("cpu@0")
  property(typeOffset, [99, 112, 117, 0]); property(regOffset, [0, 0, 0, 0])
  word(2); word(2); word(2); word(9)
  var blob = [UInt8](repeating: 0, count: 56)
  blob.append(contentsOf: structure)
  blob.append(contentsOf: names)
  func header(_ value: UInt32, _ offset: Int) {
    for i in 0..<4 { blob[offset + i] = UInt8(truncatingIfNeeded: value >> (24 - 8 * i)) }
  }
  header(0xd00d_feed, 0); header(UInt32(blob.count), 4)
  header(56, 8); header(UInt32(56 + structure.count), 12); header(40, 16)
  header(17, 20); header(16, 24); header(UInt32(names.count), 32)
  header(UInt32(structure.count), 36)
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { memory.deallocate() }
  blob.withUnsafeBytes { memory.copyMemory(from: $0.baseAddress!, byteCount: blob.count) }
  let base = UInt64(UInt(bitPattern: memory))
  let locations = FirmwareTableLocations(rsdp: 0, deviceTree: base, finalEvents: 0)
  let regions = [FirmwareRegion(base: base, length: 4096, type: 4, attributes: 0)]
  var scratch = [FirmwareProcessor.empty]
  regions.withUnsafeBufferPointer { map in
    scratch.withUnsafeMutableBufferPointer {
      #expect(firmwareProcessors(locations, family: .arm64, in: map, into: $0) == 1)
    }
    let alias = memory.advanced(by: 64).assumingMemoryBound(to: FirmwareProcessor.self)
    #expect(firmwareProcessors(locations, family: .arm64, in: map,
      into: .init(start: alias, count: 1)) == nil)
    #expect(Array(UnsafeRawBufferPointer(start: memory, count: blob.count)) == blob)
    let adjacentOffset = (blob.count + 7) & ~7
    let adjacent = memory.advanced(by: adjacentOffset).bindMemory(to: FirmwareProcessor.self, capacity: 1)
    adjacent.initialize(to: .empty)
    defer { adjacent.deinitialize(count: 1) }
    #expect(firmwareProcessors(locations, family: .arm64, in: map,
      into: .init(start: adjacent, count: 1)) == 1)
  }
}

@Test func processorDiscoveryRejectsAliasedScratch() {
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { memory.deallocate() }
  memory.initializeMemory(as: UInt8.self, repeating: 0, count: 4096)
  let bytes = UnsafeMutableRawBufferPointer(start: memory, count: 4096)
  let base = UInt64(UInt(bitPattern: memory))
  let xsdt = 40
  let madt = 96
  func put(_ value: UInt64, at offset: Int, size: Int) {
    for i in 0..<size { bytes[offset + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
  }
  func seal(_ offset: Int, length: Int, checksum: Int) {
    bytes[offset + checksum] = 0
    var sum: UInt8 = 0
    for i in 0..<length { sum &+= bytes[offset + i] }
    bytes[offset + checksum] = 0 &- sum
  }
  for (i, byte) in "RSD PTR ".utf8.enumerated() { bytes[i] = byte }
  bytes[15] = 2
  put(36, at: 20, size: 4)
  put(base + UInt64(xsdt), at: 24, size: 8)
  seal(0, length: 20, checksum: 8)
  seal(0, length: 36, checksum: 32)
  for (i, byte) in "XSDT".utf8.enumerated() { bytes[xsdt + i] = byte }
  put(44, at: xsdt + 4, size: 4)
  put(base + UInt64(madt), at: xsdt + 36, size: 8)
  seal(xsdt, length: 44, checksum: 9)
  for (i, byte) in "APIC".utf8.enumerated() { bytes[madt + i] = byte }
  put(52, at: madt + 4, size: 4)
  bytes[madt + 44] = 0
  bytes[madt + 45] = 8
  bytes[madt + 46] = 1
  bytes[madt + 47] = 2
  bytes[madt + 48] = 1
  seal(madt, length: 52, checksum: 9)
  let locations = FirmwareTableLocations(rsdp: base, deviceTree: 0, finalEvents: 0)
  var regions = [FirmwareRegion(base: base, length: 4096, type: 9, attributes: 0)]
  var scratch = [FirmwareProcessor.empty]
  regions.withUnsafeMutableBufferPointer { map in
    scratch.withUnsafeMutableBufferPointer { output in
      #expect(firmwareProcessors(locations, family: .x64, in: .init(map), into: output) == 1)
      #expect(output[0].hardwareID == 2)
    }
    let before = Array(UnsafeRawBufferPointer(bytes))
    for offset in [0, xsdt, madt] {
      let output = UnsafeMutableBufferPointer(
        start: memory.advanced(by: offset).assumingMemoryBound(to: FirmwareProcessor.self), count: 1)
      #expect(firmwareProcessors(locations, family: .x64, in: .init(map), into: output) == nil)
    }
    #expect(Array(UnsafeRawBufferPointer(bytes)) == before)
    let mapBefore = Array(UnsafeRawBufferPointer(map))
    let mapAlias = UnsafeMutableRawPointer(map.baseAddress!).assumingMemoryBound(to: FirmwareProcessor.self)
    #expect(firmwareProcessors(locations, family: .x64, in: .init(map),
      into: .init(start: mapAlias, count: 1)) == nil)
    #expect(Array(UnsafeRawBufferPointer(map)) == mapBefore)
  }
}

@Test func firmwareTreeUsesItsDescriptorExtentWithoutAnImplicitSizeLimit() {
  let length = (32 << 20) + 4096
  let memory = UnsafeMutableRawPointer.allocate(byteCount: length, alignment: 4096)
  defer { memory.deallocate() }
  memory.initializeMemory(as: UInt8.self, repeating: 0, count: 72)
  let bytes = UnsafeMutableRawBufferPointer(start: memory, count: 72)
  func put(_ value: UInt32, at offset: Int) {
    for i in 0..<4 { bytes[offset + i] = UInt8(truncatingIfNeeded: value >> (24 - 8 * i)) }
  }
  put(0xd00d_feed, at: 0)
  put(UInt32(length), at: 4)
  put(56, at: 8)
  put(72, at: 12)
  put(40, at: 16)
  put(17, at: 20)
  put(16, at: 24)
  put(16, at: 36)
  put(1, at: 56)
  put(2, at: 64)
  put(9, at: 68)
  let base = UInt64(UInt(bitPattern: memory))
  let locations = FirmwareTableLocations(rsdp: 0, deviceTree: base, finalEvents: 0)
  for (regionSize, expected) in [(length, true), (length - 1, false)] {
    let regions = [FirmwareRegion(base: base, length: UInt64(regionSize), type: 4, attributes: 0)]
    let result = regions.withUnsafeBufferPointer { inspectFirmwareTables(locations, in: $0) }
    #expect((result != nil) == expected)
    if let result { #expect(result.treeBytes == UInt64(length)) }
  }
}

@Test func firmwareTreeCoverageMayCrossAdjacentBackingDescriptors() {
  let length = 8192
  let memory = UnsafeMutableRawPointer.allocate(byteCount: length, alignment: 4096)
  defer { memory.deallocate() }
  memory.initializeMemory(as: UInt8.self, repeating: 0, count: length)
  let bytes = UnsafeMutableRawBufferPointer(start: memory, count: 72)
  func put(_ value: UInt32, at offset: Int) {
    for i in 0..<4 { bytes[offset + i] = UInt8(truncatingIfNeeded: value >> (24 - 8 * i)) }
  }
  put(0xd00d_feed, at: 0)
  put(UInt32(length), at: 4)
  put(56, at: 8)
  put(72, at: 12)
  put(40, at: 16)
  put(17, at: 20)
  put(16, at: 24)
  put(16, at: 36)
  put(1, at: 56)
  put(2, at: 64)
  put(9, at: 68)
  let base = UInt64(UInt(bitPattern: memory))
  let locations = FirmwareTableLocations(rsdp: 0, deviceTree: base, finalEvents: 0)
  func inspect(_ secondBase: UInt64, secondType: UInt32) -> Bool {
    let regions = [
      FirmwareRegion(base: base, length: 4096, type: 0, attributes: 8),
      FirmwareRegion(base: secondBase, length: 4096, type: secondType, attributes: 8),
    ]
    return regions.withUnsafeBufferPointer { inspectFirmwareTables(locations, in: $0)?.treeBytes == UInt64(length) }
  }
  #expect(inspect(base + 4096, secondType: 4))
  #expect(!inspect(base + 4096, secondType: 7))
  #expect(!inspect(base + 8192, secondType: 4))
}

@Test func acpiDiscoveryAcceptsMoreThan4096Entries() {
  let count = 4097
  let xsdt = 40
  let xsdtSize = 36 + 8 * count
  let other = xsdt + xsdtSize
  let fadt = other + 36
  var storage = [UInt8](repeating: 0, count: fadt + 276)
  storage.withUnsafeMutableBytes { bytes in
    let base = UInt64(UInt(bitPattern: bytes.baseAddress!))
    func put(_ value: UInt64, at offset: Int, size: Int) {
      for i in 0..<size { bytes[offset + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    func seal(_ offset: Int, length: Int, checksum: Int) {
      bytes[offset + checksum] = 0
      var sum: UInt8 = 0
      for i in 0..<length { sum &+= bytes[offset + i] }
      bytes[offset + checksum] = 0 &- sum
    }
    for (i, byte) in "RSD PTR ".utf8.enumerated() { bytes[i] = byte }
    bytes[15] = 2
    put(36, at: 20, size: 4)
    put(base + UInt64(xsdt), at: 24, size: 8)
    seal(0, length: 20, checksum: 8)
    seal(0, length: 36, checksum: 32)
    for (i, byte) in "XSDT".utf8.enumerated() { bytes[xsdt + i] = byte }
    put(UInt64(xsdtSize), at: xsdt + 4, size: 4)
    for i in 0..<count {
      let child = i == count - 1 ? fadt : other
      put(base + UInt64(child), at: xsdt + 36 + 8 * i, size: 8)
    }
    seal(xsdt, length: xsdtSize, checksum: 9)
    for (i, byte) in "TEST".utf8.enumerated() { bytes[other + i] = byte }
    put(36, at: other + 4, size: 4)
    for (i, byte) in "FACP".utf8.enumerated() { bytes[fadt + i] = byte }
    put(276, at: fadt + 4, size: 4)
    bytes[fadt + 8] = 6
    bytes[fadt + 129] = 1
    bytes[fadt + 131] = 4
    seal(fadt, length: 276, checksum: 9)
    let locations = FirmwareTableLocations(rsdp: base, deviceTree: 0, finalEvents: 0)
    let regions = [FirmwareRegion(base: base, length: UInt64(bytes.count), type: 9, attributes: 0)]
    regions.withUnsafeBufferPointer {
      #expect(armPSCIConduit(locations, in: $0) == .smc)
      let version = firmwareACPIVersion(locations, in: $0)
      #expect(version == FirmwareACPIVersion(major: 6, minor: 4))
      #expect(version.map(admitsFirmwareACPIVersion) == true)
    }
  }
}

@Test func armPSCIRequiresValidFADTAndUnambiguousBootFlags() {
  var s = Bytes(data: Array(repeating: 0, count: 268))
  s.data.replaceSubrange(0..<4, with: "FACP".utf8)
  s.data[4] = 12
  s.data[5] = 1
  s.data[8] = 5
  s.data[131] = 1
  for (flag, expected): (UInt8, PSCIConduit?) in [(1,.smc),(3,.hvc),(0,nil),(2,nil),(5,nil)] {
    s.data[129] = flag
    s.seal(at: 9, through: 268)
    #expect(fadtPSCI(s) == expected)
  }
  s.data[129] = 1
  s.data[131] = 0
  s.seal(at: 9, through: 268)
  #expect(fadtPSCI(s) == nil)
  // A 5.0 errata letter in the high nibble is not the ACPI 5.1 layout that
  // introduced ARM boot flags.
  s.data[131] = 0x10
  s.seal(at: 9, through: 268)
  #expect(fadtPSCI(s) == nil)
  s.data[131] = 1 // checksum now stale
  #expect(fadtPSCI(s) == nil)
  s.data.removeLast()
  #expect(fadtPSCI(s) == nil)
}

@Test func acpiVersionAdmissionUsesTheCompleteValidatedFADT() {
  var table = Bytes(data: Array(repeating: 0, count: 276))
  table.data.replaceSubrange(0..<4, with: "FACP".utf8)
  table.data[4] = 20
  table.data[5] = 1
  table.data[8] = 6
  table.data[131] = 4
  table.seal(at: 9, through: 276)
  #expect(fadtACPIVersion(table) == FirmwareACPIVersion(major: 6, minor: 4))
  #expect(fadtACPIVersion(table).map(admitsFirmwareACPIVersion) == true)

  table.data[131] = 3
  table.seal(at: 9, through: 276)
  #expect(fadtACPIVersion(table).map(admitsFirmwareACPIVersion) == false)

  // The high nibble is an errata letter, not extra minor-version magnitude.
  table.data[131] = 0x14
  table.seal(at: 9, through: 276)
  #expect(fadtACPIVersion(table) == FirmwareACPIVersion(major: 6, minor: 4))
  #expect(fadtACPIVersion(table).map(admitsFirmwareACPIVersion) == true)
  table.data[131] = 0x13
  table.seal(at: 9, through: 276)
  #expect(fadtACPIVersion(table).map(admitsFirmwareACPIVersion) == false)

  table.data[8] = 7
  table.data[131] = 0
  table.seal(at: 9, through: 276)
  #expect(fadtACPIVersion(table).map(admitsFirmwareACPIVersion) == true)

  // The minor field exists only in the ACPI 5.1 extended layout. Bytes at
  // that offset in an older table are reserved wire data, not version facts.
  table.data[8] = 4
  table.data[131] = 9
  table.seal(at: 9, through: 276)
  #expect(fadtACPIVersion(table) == FirmwareACPIVersion(major: 4, minor: 0))
  #expect(fadtACPIVersion(table).map(admitsFirmwareACPIVersion) == false)

  table.data[8] = 6
  table.data[131] = 4
  // An ACPI 6 table must continue through the hypervisor-id field. The
  // ACPI 5 extent is complete wire data for ACPI 5, not a short ACPI 6 table.
  table.data[4] = 12
  table.seal(at: 9, through: 276)
  #expect(fadtACPIVersion(table) == nil)
  table.data[4] = 20
  table.seal(at: 9, through: 276)
  table.data[131] ^= 1 // The checksum is now stale: no version evidence.
  #expect(fadtACPIVersion(table) == nil)
  table.data.removeLast()
  #expect(fadtACPIVersion(table) == nil)
}

private struct Bytes: ByteSource {
  var data: [UInt8]
  func byteCount() -> UInt64 { UInt64(data.count) }
  func byteAt(_ i: UInt64) -> UInt8 { data[Int(i)] }
  mutating func seal(at i: Int, through n: Int) {
    data[i] = 0
    data[i] = 0 &- data.prefix(n).reduce(0, &+)
  }
}

@Test func q35GenerationRejectsAlteredAddressMethodEvenWithValidChecksum() {
  // q35 11.1.3 etc/acpi/tables, relocated to a synthetic reserved page.
  let dump = """
    53 53 44 54 ca 00 00 00 01 00 42 4f 43 48 53 20 56 4d 47 45 4e 49 44 00 01 00 00 00
    42 58 50 43 01 00 00 00 08 56 47 49 41 0c 00 20 00 00 10 41 08 5c 5f 53 42 5f 5b 82
    48 07 56 47 45 4e 08 5f 48 49 44 0d 51 45 4d 55 56 47 49 44 00 08 5f 43 49 44 0d 56
    4d 5f 47 65 6e 5f 43 6f 75 6e 74 65 72 00 08 5f 44 44 4e 0d 56 4d 5f 47 65 6e 5f 43
    6f 75 6e 74 65 72 00 14 17 5f 53 54 41 00 70 0a 0f 60 a0 0a 93 56 47 49 41 00 70 00
    60 a4 60 14 20 41 44 44 52 00 70 12 02 02 60 70 72 56 47 49 41 0a 28 00 88 60 00 00
    70 00 88 60 01 00 a4 60 14 19 5c 2e 5f 47 50 45 5f 45 30 35 00 86 5c 2e 5f 53 42 5f
    56 47 45 4e 0a 80
    """
  var table = Bytes(data: dump.split(whereSeparator: { $0.isWhitespace }).map { UInt8($0, radix: 16)! })
  table.seal(at: 9, through: 202)
  #expect(q35GenerationBase(table) == 0x2000)
  for i in [0,4,8,16,36,41,42,65,123,141,162,193,201] {
    var wrong = table
    wrong.data[i] ^= 1
    wrong.seal(at: 9, through: 202)
    #expect(q35GenerationBase(wrong) == nil)
  }
  table.data[9] ^= 1
  #expect(q35GenerationBase(table) == nil)
  table.data.removeLast()
  #expect(q35GenerationBase(table) == nil)
}

@Test func acpiRootChecksBothChecksumsAndTableExtent() {
  var root = Bytes(data: Array(repeating: 0, count: 36))
  root.data.replaceSubrange(0..<8, with: "RSD PTR ".utf8)
  root.data[15] = 2
  root.data[20] = 36
  root.data[25] = 1
  root.seal(at: 8, through: 20)
  root.seal(at: 32, through: 36)
  #expect(xsdtAddress(root) == 256)
  for index in [0, 8, 15, 20, 25, 32, 35] {
    var bad = root
    bad.data[index] ^= 1
    #expect(xsdtAddress(bad) == nil)
  }
  root.data[25] = 0
  root.seal(at: 32, through: 36)
  #expect(xsdtAddress(root) == nil)
  var xsdt = Bytes(data: Array(repeating: 0, count: 44))
  xsdt.data.replaceSubrange(0..<4, with: "XSDT".utf8)
  xsdt.data[4] = 44
  xsdt.data[8] = 1
  xsdt.data[36] = 128
  xsdt.seal(at: 9, through: 44)
  #expect(validXSDT(xsdt))
  var truncated = xsdt
  truncated.data.removeLast()
  #expect(!validXSDT(truncated))
  for index in [0, 4, 9, 36] {
    var bad = xsdt
    bad.data[index] ^= 1
    #expect(!validXSDT(bad))
  }
  xsdt.data[36] = 0
  xsdt.seal(at: 9, through: 44)
  #expect(!validXSDT(xsdt))
}
