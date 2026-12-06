import KCore
import TarwinBoot
import Testing

private struct SerialTree: ByteSource {
  var bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

private struct SerialTreeWriter {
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

  mutating func finish() -> SerialTree {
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
    return SerialTree(bytes: bytes)
  }
}

private func serialNode(
  _ writer: inout SerialTreeWriter, compatible: [String] = ["ns16550a"],
  base: UInt64 = 0x1000, length: UInt64 = 0x100, shift: UInt32? = 0,
  width: UInt32? = 1, clock: UInt32? = 24_000_000, speed: UInt32? = 115_200,
  status: String? = nil, extraReg: Bool = false
) {
  writer.begin("serial@1000")
  if !compatible.isEmpty { writer.stringListProperty("compatible", compatible) }
  if let status { writer.stringProperty("status", status) }
  if extraReg {
    writer.cells64Property("reg", [base, length, base + 0x1000, length])
  } else {
    writer.cells64Property("reg", [base, length])
  }
  if let shift { writer.cellProperty("reg-shift", [shift]) }
  if let width { writer.cellProperty("reg-io-width", [width]) }
  if let clock { writer.cellProperty("clock-frequency", [clock]) }
  if let speed { writer.cellProperty("current-speed", [speed]) }
  writer.end()
}

private func serialTree(
  stdout: String? = "/soc/serial@1000", alias: String? = nil,
  ranges: [UInt64]? = [], compatible: [String] = ["ns16550a"],
  status: String? = nil, shift: UInt32? = 0, width: UInt32? = 1,
  clock: UInt32? = 24_000_000, speed: UInt32? = 115_200, base: UInt64 = 0x1000,
  length: UInt64 = 0x100, extraReg: Bool = false, unrelated: Int = 0
) -> SerialTree {
  var writer = SerialTreeWriter()
  writer.begin("")
  writer.cellProperty("#address-cells", [2])
  writer.cellProperty("#size-cells", [2])
  writer.begin("chosen")
  if let stdout { writer.stringProperty("stdout-path", stdout) }
  writer.end()
  if let alias {
    writer.begin("aliases")
    writer.stringProperty("serial0", alias)
    writer.end()
  }
  writer.begin("soc")
  writer.cellProperty("#address-cells", [2])
  writer.cellProperty("#size-cells", [2])
  if let ranges {
    if ranges.isEmpty { writer.property("ranges", []) }
    else { writer.cells64Property("ranges", ranges) }
  }
  serialNode(
    &writer, compatible: compatible, base: base, length: length, shift: shift, width: width,
    clock: clock, speed: speed, status: status, extraReg: extraReg)
  for index in 0..<unrelated {
    writer.begin("noise@\(String(index, radix: 16))")
    writer.stringProperty("compatible", "noise")
    writer.end()
  }
  writer.end()
  writer.end()
  return writer.finish()
}

private func serialFailure(_ tree: SerialTree) -> DeviceTreeSerial16550DiscoveryFailure? {
  if case .failure(let failure) = admitDeviceTreeSerial16550Console(tree) { return failure }
  return nil
}

@Test("device-tree stdout-path directly selects and translates a 16550")
func deviceTreeSerialDirectPositive() {
  let tree = serialTree(ranges: [0x1000, 0xe000_0000, 0x2000])
  guard case .success(let evidence) = admitDeviceTreeSerial16550Console(tree),
    let console = evidence
  else { Issue.record("expected positive 16550 evidence"); return }
  #expect(console.baseAddress == 0xe000_0000)
  #expect(console.registerStride == 1)
  #expect(console.windowBytes == 0x100)
  #expect(console.baudRate == 115_200)
  #expect(console.uartClockFrequency == 24_000_000)
}

@Test("device-tree console aliases and colon options select without interpreting options")
func deviceTreeSerialAliasPositive() {
  let tree = serialTree(stdout: "serial0:115200n8", alias: "/soc/serial@1000")
  guard case .success(let evidence) = admitDeviceTreeSerial16550Console(tree),
    let console = evidence
  else { Issue.record("expected positive aliased 16550 evidence"); return }
  #expect(console.baseAddress == 0x1000)
  #expect(console.baudRate == 115_200)
}

@Test("device-tree reg-shift produces byte stride and proves the last register")
func deviceTreeSerialRegisterShift() {
  let tree = serialTree(shift: 1, width: 1, length: 16)
  guard case .success(let evidence) = admitDeviceTreeSerial16550Console(tree),
    let console = evidence
  else { Issue.record("expected positive shifted 16550 evidence"); return }
  #expect(console.registerStride == 2)
  #expect(console.windowBytes == 16)
}

@Test("device-tree no selection, another UART and disabled selection are negative evidence")
func deviceTreeSerialNegativeEvidence() {
  for tree in [
    serialTree(stdout: nil),
    serialTree(compatible: ["arm,pl011"]),
    serialTree(status: "disabled"),
  ] {
    guard case .success(let evidence) = admitDeviceTreeSerial16550Console(tree)
    else { Issue.record("expected successful negative evidence"); continue }
    #expect(evidence == nil)
  }
}

@Test("device-tree missing ranges means no translation, not identity mapping")
func deviceTreeSerialMissingRanges() {
  #expect(serialFailure(serialTree(ranges: nil)) == .unmappedRegisterWindow(depth: 2))
}

@Test("device-tree console refuses malformed selection and binding evidence")
func deviceTreeSerialExactFailures() {
  #expect(serialFailure(serialTree(stdout: "/soc/missing@1000")) == .unresolvedConsolePath)
  #expect(serialFailure(serialTree(width: 4)) == .unsupportedRegisterIOWidth)
  #expect(serialFailure(serialTree(clock: nil)) == .missingClockFrequency)
  #expect(serialFailure(serialTree(speed: 0)) == .malformedCurrentSpeed)
  #expect(serialFailure(serialTree(shift: 1, length: 14)) ==
    .registerWindowTooSmall(requiredBytes: 15, windowBytes: 14))
  #expect(serialFailure(serialTree(extraReg: true)) == .malformedRegisterWindow)
}

@Test("device-tree serial scan remains exact with many unrelated nodes")
func deviceTreeSerialScaleScan() {
  let tree = serialTree(unrelated: 256)
  guard case .success(let evidence) = admitDeviceTreeSerial16550Console(tree),
    let console = evidence
  else { Issue.record("expected positive scaled 16550 evidence"); return }
  #expect(console.baseAddress == 0x1000)
}

private struct SerialCompositionFixture {
  var block: [UInt8]
  var map: [UInt8]
  var blockAddress: UInt64 = 0x10000
  var mapAddress: UInt64 = 0x12000
  var deviceTree: UInt64 = 0x50000
}

private func serialCompositionFixture(deviceTree: UInt64 = 0x50000) -> SerialCompositionFixture {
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
  return SerialCompositionFixture(
    block: (0..<4096).map { bootInfoByte(info, offset: UInt64($0)) }, map: map,
    deviceTree: deviceTree)
}

private func admitSerialComposition(
  _ fixture: SerialCompositionFixture, into composition: inout EarlyBootComposition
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

private func serialCompositionMemory(_ tree: SerialTree) -> HostBytes {
  var memory = HostBytes(count: 0x52000)
  for (index, byte) in tree.bytes.enumerated() {
    memory.putByte(UInt64(0x50000 + index), value: byte)
  }
  return memory
}

@Test("composition admits device-tree serial hardware exact-once after ownership binding")
func compositionAdmitsDeviceTreeSerialPositive() {
  let fixture = serialCompositionFixture()
  let memory = serialCompositionMemory(serialTree())
  var composition = EarlyBootComposition()
  #expect(admitSerialComposition(fixture, into: &composition) == nil)
  let result = fixture.map.withUnsafeBytes {
    composition.admitDeviceTreeSerial16550Console(memory, map: $0, at: fixture.mapAddress)
  }
  guard case .success(let answer) = result, let console = answer else {
    Issue.record("expected positive composition evidence")
    return
  }
  #expect(console.baseAddress == 0x1000)
  #expect(composition.deviceTreeSerialConsole == console)
  #expect(composition.deviceTreeSerialConsoleEvidenceAdmitted)
  let again = fixture.map.withUnsafeBytes {
    composition.admitDeviceTreeSerial16550Console(memory, map: $0, at: fixture.mapAddress)
  }
  #expect(again == .failure(.deviceTreeSerialConsoleAlreadyAdmitted))
}

@Test("composition records valid device-tree serial negative evidence exact-once")
func compositionAdmitsDeviceTreeSerialNegative() {
  let fixture = serialCompositionFixture()
  let memory = serialCompositionMemory(serialTree(stdout: nil))
  var composition = EarlyBootComposition()
  #expect(admitSerialComposition(fixture, into: &composition) == nil)
  let result = fixture.map.withUnsafeBytes {
    composition.admitDeviceTreeSerial16550Console(memory, map: $0, at: fixture.mapAddress)
  }
  guard case .success(let answer) = result else {
    Issue.record("expected successful negative composition evidence")
    return
  }
  #expect(answer == nil)
  #expect(composition.deviceTreeSerialConsoleEvidenceAdmitted)
  #expect(composition.deviceTreeSerialConsole == nil)
}

@Test("composition refuses device serial windows overlapping allocator memory")
func compositionRefusesDeviceTreeSerialAllocatorOverlap() {
  let fixture = serialCompositionFixture()
  let memory = serialCompositionMemory(serialTree(base: 0x100000))
  var composition = EarlyBootComposition()
  #expect(admitSerialComposition(fixture, into: &composition) == nil)
  let result = fixture.map.withUnsafeBytes {
    composition.admitDeviceTreeSerial16550Console(memory, map: $0, at: fixture.mapAddress)
  }
  #expect(result == .failure(.deviceTreeSerialConsoleOwnership(.deviceMemoryWindowInUsableMemory)))
  #expect(!composition.deviceTreeSerialConsoleEvidenceAdmitted)
}

@Test("composition requires the handoff tree root and exact memory-map extent")
func compositionDeviceTreeSerialInputEvidence() {
  let absentFixture = serialCompositionFixture(deviceTree: 0)
  let memory = serialCompositionMemory(serialTree())
  var absent = EarlyBootComposition()
  #expect(admitSerialComposition(absentFixture, into: &absent) == nil)
  let absentResult = absentFixture.map.withUnsafeBytes {
    absent.admitDeviceTreeSerial16550Console(memory, map: $0, at: absentFixture.mapAddress)
  }
  #expect(absentResult == .failure(.deviceTreeSerialConsoleAbsentInHandoff))

  let fixture = serialCompositionFixture()
  var composition = EarlyBootComposition()
  #expect(admitSerialComposition(fixture, into: &composition) == nil)
  let wrong = fixture.map.withUnsafeBytes {
    composition.admitDeviceTreeSerial16550Console(memory, map: $0, at: fixture.mapAddress + 1)
  }
  #expect(wrong == .failure(.memoryMapAddressMismatch(
    admitted: fixture.mapAddress, presented: fixture.mapAddress + 1)))
}

@Test("device-tree serial translation composes nested bus ranges exactly")
func deviceTreeSerialNestedRanges() {
  var writer = SerialTreeWriter()
  writer.begin("")
  writer.cellProperty("#address-cells", [2])
  writer.cellProperty("#size-cells", [2])
  writer.begin("chosen")
  writer.stringProperty("stdout-path", "/outer/inner/serial@1000")
  writer.end()
  writer.begin("outer")
  writer.cellProperty("#address-cells", [2])
  writer.cellProperty("#size-cells", [2])
  writer.cells64Property("ranges", [0x2000, 0x8000_0000, 0x1000])
  writer.begin("inner")
  writer.cellProperty("#address-cells", [2])
  writer.cellProperty("#size-cells", [2])
  writer.cells64Property("ranges", [0x1000, 0x2000, 0x100])
  serialNode(&writer)
  writer.end()
  writer.end()
  writer.end()
  let tree = writer.finish()
  guard case .success(let evidence) = admitDeviceTreeSerial16550Console(tree),
    let console = evidence
  else { Issue.record("expected positive nested-range 16550 evidence"); return }
  #expect(console.baseAddress == 0x8000_0000)
  #expect(console.windowBytes == 0x100)
}

@Test("device-tree serial distinguishes absent and indeterminate firmware rates")
func deviceTreeSerialOptionalRates() {
  let tree = serialTree(clock: 0, speed: nil)
  guard case .success(let evidence) = admitDeviceTreeSerial16550Console(tree),
    let console = evidence
  else { Issue.record("expected positive indeterminate-rate evidence"); return }
  #expect(console.baudRate == nil)
  #expect(console.uartClockFrequency == nil)
}
