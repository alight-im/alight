import KCore
import TarwinBoot
import TarwinMM
import TarwinMMPorts
import Testing

private struct Bytes: ByteSource {
  var bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

/// A minimal flattened-tree writer: structure and strings blocks only,
/// enough to state processor and memory NUMA bindings exactly.
private struct TreeWriter {
  var structure: [UInt8] = []
  var strings: [UInt8] = []
  var offsets: [String: UInt32] = [:]

  static func put32(_ value: UInt32, _ bytes: inout [UInt8]) {
    for shift in stride(from: 24, through: 0, by: -8) {
      bytes.append(UInt8((value >> shift) & 255))
    }
  }

  static func words(_ values: [UInt64]) -> [UInt8] {
    var bytes: [UInt8] = []
    for value in values {
      put32(UInt32(value >> 32), &bytes)
      put32(UInt32(value & 0xffff_ffff), &bytes)
    }
    return bytes
  }

  static func string(_ value: String) -> [UInt8] { Array(value.utf8) + [0] }

  mutating func begin(_ name: String) {
    Self.put32(1, &structure)
    structure += Array(name.utf8) + [0]
    while structure.count & 3 != 0 { structure.append(0) }
  }

  mutating func end() { Self.put32(2, &structure) }

  mutating func property(_ name: String, _ value: [UInt8]) {
    let offset: UInt32
    if let known = offsets[name] {
      offset = known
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

  mutating func cells(_ name: String, _ values: [UInt32]) {
    var bytes: [UInt8] = []
    for value in values { Self.put32(value, &bytes) }
    property(name, bytes)
  }

  mutating func finish() -> Bytes {
    Self.put32(9, &structure)
    var bytes: [UInt8] = []
    let structureOffset = 56
    let stringsOffset = structureOffset + structure.count
    for word in [
      0xd00d_feed, UInt32(stringsOffset + strings.count), UInt32(structureOffset),
      UInt32(stringsOffset), 40, 17, 16, 0, UInt32(strings.count), UInt32(structure.count),
    ] { Self.put32(word, &bytes) }
    bytes += [UInt8](repeating: 0, count: 16)
    bytes += structure
    bytes += strings
    return Bytes(bytes: bytes)
  }
}

/// Fixed storage the topology borrows, kept alive for the whole test.
private final class NodeTopologyScratch {
  let logical: [FirmwareProcessor]
  let cpuNode: UnsafeMutableBufferPointer<UInt8>
  let distances: UnsafeMutableBufferPointer<UInt8>
  let ranges: UnsafeMutableBufferPointer<MemoryNodeRange>
  let rankings: UnsafeMutableBufferPointer<UInt8>
  let nodeCPUs: UnsafeMutableBufferPointer<UInt16>
  let nodeCPUStart: UnsafeMutableBufferPointer<UInt16>

  init(logical: [FirmwareProcessor], rangeCapacity: Int = 16) {
    self.logical = logical
    cpuNode = .allocate(capacity: logical.count)
    distances = .allocate(capacity: 64 * 64)
    ranges = .allocate(capacity: rangeCapacity)
    rankings = .allocate(capacity: 64 * 64)
    nodeCPUs = .allocate(capacity: logical.count)
    nodeCPUStart = .allocate(capacity: 65)
    cpuNode.initialize(repeating: 0)
    distances.initialize(repeating: 0)
    ranges.initialize(repeating: MemoryNodeRange(base: 0, length: 0, node: 0))
    rankings.initialize(repeating: 0)
    nodeCPUs.initialize(repeating: 0)
    nodeCPUStart.initialize(repeating: 0)
  }

  deinit {
    cpuNode.deallocate()
    distances.deallocate()
    ranges.deallocate()
    rankings.deallocate()
    nodeCPUs.deallocate()
    nodeCPUStart.deallocate()
  }

  func tree(_ tree: Bytes) -> Result<MemoryNodeTopology?, MemoryNodeFirmwareFailure> {
    logical.withUnsafeBufferPointer { logical in
      unsafe admitDeviceTreeMemoryNodeTopology(
        deviceTree: tree, logicalCPUs: logical,
        cpuNode: cpuNode, distances: distances, ranges: ranges,
        rankings: rankings, nodeCPUs: nodeCPUs, nodeCPUStart: nodeCPUStart)
    }
  }

  func acpi(srat: Bytes, slit: Bytes) -> Result<MemoryNodeTopology, MemoryNodeFirmwareFailure> {
    logical.withUnsafeBufferPointer { logical in
      unsafe admitACPIMemoryNodeTopology(
        srat: srat, slit: slit, logicalCPUs: logical,
        cpuNode: cpuNode, distances: distances, ranges: ranges,
        rankings: rankings, nodeCPUs: nodeCPUs, nodeCPUStart: nodeCPUStart)
    }
  }

  func acpiPhysical(
    _ memory: Bytes, rsdp: UInt64
  ) -> Result<MemoryNodeTopology?, ACPIMemoryNodeAdmissionFailure> {
    logical.withUnsafeBufferPointer { logical in
      unsafe admitACPIMemoryNodeTopology(
        physicalMemory: memory, rsdp: rsdp, logicalCPUs: logical,
        cpuNode: cpuNode, distances: distances, ranges: ranges,
        rankings: rankings, nodeCPUs: nodeCPUs, nodeCPUStart: nodeCPUStart)
    }
  }
}

private func matrix(_ values: [UInt32]) -> [UInt8] {
  var bytes: [UInt8] = []
  for value in values { TreeWriter.put32(value, &bytes) }
  return bytes
}

private func twoNodeMatrix() -> [UInt8] {
  matrix([
    0, 0, 10, 0, 1, 20,
    1, 0, 30, 1, 1, 10,
  ])
}

private func twoNodeTree(
  cpuNodeIDs: [UInt32?] = [0, 0, 1, 1],
  memoryNodeIDs: [UInt32?] = [0, 1],
  matrixBytes: [UInt8]? = twoNodeMatrix(),
  disabledCPU: Bool = false,
  memoryStatus: String? = nil
) -> Bytes {
  var writer = TreeWriter()
  writer.begin("")
  writer.cells("#address-cells", [2])
  writer.cells("#size-cells", [2])
  writer.begin("cpus")
  writer.cells("#address-cells", [1])
  writer.cells("#size-cells", [0])
  let hardware: [UInt32] = [0, 1, 0x100, 0x101]
  let names = ["cpu@0", "cpu@1", "cpu@100", "cpu@101"]
  for (index, id) in hardware.enumerated() {
    writer.begin(names[index])
    writer.cells("reg", [id])
    writer.property("device_type", TreeWriter.string("cpu"))
    if disabledCPU && index == 3 { writer.property("status", TreeWriter.string("disabled")) }
    if index < cpuNodeIDs.count, let node = cpuNodeIDs[index] {
      writer.cells("numa-node-id", [node])
    }
    writer.end()
  }
  writer.end()

  writer.begin("memory@0")
  writer.property("device_type", TreeWriter.string("memory"))
  writer.property("reg", TreeWriter.words([0, 0x8000_0000]))
  if memoryNodeIDs.count > 0, let node = memoryNodeIDs[0] { writer.cells("numa-node-id", [node]) }
  writer.end()

  writer.begin("memory@80000000")
  writer.property("device_type", TreeWriter.string("memory"))
  writer.property("reg", TreeWriter.words([0x8000_0000, 0x4000_0000]))
  if let memoryStatus { writer.property("status", TreeWriter.string(memoryStatus)) }
  if memoryNodeIDs.count > 1, let node = memoryNodeIDs[1] { writer.cells("numa-node-id", [node]) }
  writer.end()

  if let matrixBytes {
    writer.begin("distance-map")
    writer.property("compatible", TreeWriter.string("numa-distance-map-v1"))
    writer.property("distance-matrix", matrixBytes)
    writer.end()
  }
  writer.end()
  return writer.finish()
}

nonisolated(unsafe) private let fourLogicalCPUs = [
  FirmwareProcessor(hardwareID: 0, acpiUID: 0),
  FirmwareProcessor(hardwareID: 1, acpiUID: 1),
  FirmwareProcessor(hardwareID: 0x100, acpiUID: 2),
  FirmwareProcessor(hardwareID: 0x101, acpiUID: 3),
]

@Test func deviceTreeBuildsValidatedTwoNodeTopology() {
  let scratch = NodeTopologyScratch(logical: fourLogicalCPUs)
  defer { _ = scratch }
  let result = scratch.tree(twoNodeTree())
  guard case .success(.some(let topology)) = result else {
    Issue.record("expected topology, got \(result)")
    return
  }
  #expect(topology.nodeCount == 2)
  #expect(topology.cpuCount == 4)
  #expect(topology.node(ofCPU: 0) == 0)
  #expect(topology.node(ofCPU: 1) == 0)
  #expect(topology.node(ofCPU: 2) == 1)
  #expect(topology.node(ofCPU: 3) == 1)
  #expect(topology.distance(from: 0, to: 1) == 20)
  #expect(topology.distance(from: 1, to: 0) == 30)
  #expect(topology.rankedNode(0, position: 0) == 0)
  #expect(topology.rankedNode(0, position: 1) == 1)
  #expect(topology.cpuCount(ofNode: 0) == 2)
  #expect(topology.cpuCount(ofNode: 1) == 2)
  #expect(topology.node(forMemoryBase: 0x1000, length: 0x1000) == 0)
  #expect(topology.node(forMemoryBase: 0x9000_0000, length: 0x1000) == 1)
  #expect(topology.node(forMemoryBase: 0xc000_0000, length: 0x1000) == nil)
}

@Test func deviceTreeWithoutNUMAStatementIsAbsentNotMalformed() {
  let scratch = NodeTopologyScratch(logical: fourLogicalCPUs)
  defer { _ = scratch }
  let result = scratch.tree(twoNodeTree(cpuNodeIDs: [], memoryNodeIDs: [], matrixBytes: nil))
  guard case .success(let topology) = result else {
    Issue.record("expected successful absence, got \(result)")
    return
  }
  #expect(topology == nil)
}

@Test func deviceTreePartialStatementFailsWholeTopology() {
  let scratch = NodeTopologyScratch(logical: fourLogicalCPUs)
  defer { _ = scratch }
  if case .failure(let failure) = scratch.tree(twoNodeTree(matrixBytes: nil)) {
    #expect(failure == .missingDistanceMatrix)
  } else {
    Issue.record("missing distance map accepted")
  }
  if case .failure(let failure) = scratch.tree(twoNodeTree(cpuNodeIDs: [0, 0, 1, nil])) {
    #expect(failure == .missingCPUAffinity)
  } else {
    Issue.record("partial CPU affinity accepted")
  }
  if case .failure(let failure) = scratch.tree(twoNodeTree(memoryNodeIDs: [0, nil])) {
    #expect(failure == .missingMemoryAffinity)
  } else {
    Issue.record("partial memory affinity accepted")
  }
}

@Test func deviceTreeRejectsAffinitiesOutsideTheDistanceMatrix() {
  let scratch = NodeTopologyScratch(logical: fourLogicalCPUs)
  defer { _ = scratch }
  if case .failure(let failure) = scratch.tree(twoNodeTree(cpuNodeIDs: [0, 0, 1, 2])) {
    #expect(failure == .malformedCPUAffinity)
  } else {
    Issue.record("CPU affinity outside the matrix accepted")
  }
  if case .failure(let failure) = scratch.tree(twoNodeTree(memoryNodeIDs: [0, 2])) {
    #expect(failure == .malformedMemoryAffinity)
  } else {
    Issue.record("memory affinity outside the matrix accepted")
  }
}

@Test func deviceTreeRejectsDuplicateAndIncompleteDistanceEntries() {
  let duplicate = matrix([
    0, 0, 10, 0, 1, 20, 0, 1, 21,
    1, 0, 30, 1, 1, 10,
  ])
  let scratch = NodeTopologyScratch(logical: fourLogicalCPUs)
  defer { _ = scratch }
  if case .failure(let failure) = scratch.tree(twoNodeTree(matrixBytes: duplicate)) {
    #expect(failure == .duplicateDistanceMatrix)
  } else {
    Issue.record("duplicate distance pair accepted")
  }
  let missing = matrix([
    0, 0, 10, 0, 1, 20,
    1, 0, 30,
  ])
  if case .failure(let failure) = scratch.tree(twoNodeTree(matrixBytes: missing)) {
    #expect(failure == .malformedDistanceMatrix)
  } else {
    Issue.record("incomplete distance matrix accepted")
  }
}

@Test func disabledDeviceTreeMembersAreOutsideTheTopologyStatement() {
  let logical = Array(fourLogicalCPUs.dropLast())
  let scratch = NodeTopologyScratch(logical: logical)
  defer { _ = scratch }
  let result = scratch.tree(twoNodeTree(
    cpuNodeIDs: [0, 0, 1, nil], disabledCPU: true, memoryStatus: "disabled"))
  guard case .success(.some(let topology)) = result else {
    Issue.record("expected topology, got \(result)")
    return
  }
  #expect(topology.cpuCount == 3)
  #expect(topology.node(ofCPU: 2) == 1)
  #expect(topology.node(forMemoryBase: 0x9000_0000, length: 0x1000) == nil)
}

@Test func malformedDeviceTreeMemoryStatusFailsTheWholeTopology() {
  let scratch = NodeTopologyScratch(logical: fourLogicalCPUs)
  defer { _ = scratch }
  if case .failure(let failure) = scratch.tree(twoNodeTree(memoryStatus: "sometimes")) {
    #expect(failure == .malformedMemoryAffinity)
  } else {
    Issue.record("malformed memory status accepted")
  }
}

@Test func reservedDeviceTreeMemoryStatusIsDisabledNotMalformed() {
  let logical = Array(fourLogicalCPUs.dropLast())
  let scratch = NodeTopologyScratch(logical: logical)
  defer { _ = scratch }
  let result = scratch.tree(twoNodeTree(
    cpuNodeIDs: [0, 0, 1, nil], disabledCPU: true, memoryStatus: "reserved"))
  guard case .success(.some(let topology)) = result else {
    Issue.record("reserved memory status was not admitted as disabled")
    return
  }
  #expect(topology.node(forMemoryBase: 0x9000_0000, length: 0x1000) == nil)
}

private func append32(_ value: UInt32, _ bytes: inout [UInt8]) {
  for shift in stride(from: 0, through: 24, by: 8) {
    bytes.append(UInt8((value >> shift) & 255))
  }
}

private func append64(_ value: UInt64, _ bytes: inout [UInt8]) {
  for shift in stride(from: 0, through: 56, by: 8) {
    bytes.append(UInt8((value >> shift) & 255))
  }
}

private func acpiTable(_ signature: String, body: [UInt8]) -> Bytes {
  var bytes = Array(signature.utf8)
  append32(UInt32(36 + body.count), &bytes)
  bytes.append(3)
  bytes.append(0)  // checksum, fixed below
  bytes += [UInt8](repeating: 0, count: 36 - bytes.count)
  bytes += body
  let sum = bytes.reduce(UInt8(0)) { $0 &+ $1 }
  bytes[9] = 0 &- sum
  return Bytes(bytes: bytes)
}

private func slit(count: Int, distances: [UInt8]) -> Bytes {
  var body: [UInt8] = []
  append64(UInt64(count), &body)
  body += distances
  return acpiTable("SLIT", body: body)
}

private func gicc(domain: UInt32, uid: UInt32, enabled: Bool = true) -> [UInt8] {
  var record: [UInt8] = [3, 18]
  append32(domain, &record)
  append32(uid, &record)
  append32(enabled ? 1 : 0, &record)
  append32(0, &record)
  return record
}

private func memoryAffinity(
  domain: UInt32, base: UInt64, length: UInt64, enabled: Bool = true
) -> [UInt8] {
  var record: [UInt8] = [1, 40]
  append32(domain, &record)
  record += [0, 0]
  append64(base, &record)
  append64(length, &record)
  append32(0, &record)
  append32(enabled ? 1 : 0, &record)
  append64(0, &record)
  return record
}

private func localAPIC(domain: UInt32, apicID: UInt8, enabled: Bool = true) -> [UInt8] {
  var record: [UInt8] = [0, 16, UInt8(domain), apicID]
  append32(enabled ? 1 : 0, &record)
  record.append(0)
  record.append(UInt8((domain >> 8) & 255))
  record.append(UInt8((domain >> 16) & 255))
  record.append(UInt8((domain >> 24) & 255))
  append32(0, &record)
  return record
}

private func x2APIC(domain: UInt32, apicID: UInt32, enabled: Bool = true) -> [UInt8] {
  var record: [UInt8] = [2, 24]
  record += [0, 0]
  append32(domain, &record)
  append32(apicID, &record)
  append32(enabled ? 1 : 0, &record)
  append32(0, &record)
  append32(0, &record)
  return record
}

private func rintc(domain: UInt32, uid: UInt32, enabled: Bool = true) -> [UInt8] {
  var record: [UInt8] = [7, 20]
  record += [0, 0]
  append32(domain, &record)
  append32(uid, &record)
  append32(enabled ? 1 : 0, &record)
  append32(0, &record)
  return record
}

private func genericAffinity(type: UInt8, domain: UInt32, handleType: UInt8 = 0) -> [UInt8] {
  var record: [UInt8] = [type, 32, 0, handleType]
  append32(domain, &record)
  append64(0, &record)
  append32(0, &record)
  append32(0, &record)
  append32(1, &record)
  append32(0, &record)
  return record
}

private func srat(records: [[UInt8]]) -> Bytes {
  var body: [UInt8] = []
  append32(1, &body)
  append64(0, &body)
  for record in records { body += record }
  return acpiTable("SRAT", body: body)
}

private let acpiRootRSDP: UInt64 = 0x80
private let acpiRootXSDT: UInt64 = 0x100
private let acpiRootMADT: UInt64 = 0x180
private let acpiRootSRAT: UInt64 = 0x200
private let acpiRootSLIT: UInt64 = 0x400

private func writeACPIBytes(_ bytes: [UInt8], at address: UInt64, into memory: inout [UInt8]) {
  let start = Int(address)
  for (index, byte) in bytes.enumerated() { memory[start + index] = byte }
}

private func writeACPILittle(_ value: UInt64, bytes count: Int, at address: UInt64, into memory: inout [UInt8]) {
  for index in 0..<count {
    memory[Int(address) + index] = UInt8((value >> UInt64(index * 8)) & 255)
  }
}

private func checksumACPI(_ memory: inout [UInt8], start: UInt64, length: Int, checksumOffset: Int) {
  let base = Int(start)
  memory[base + checksumOffset] = 0
  var sum: UInt8 = 0
  for index in 0..<length { sum &+= memory[base + index] }
  memory[base + checksumOffset] = 0 &- sum
}

private func madtTable() -> Bytes {
  acpiTable("APIC", body: [UInt8](repeating: 0, count: 8))
}

/// A pinned physical-memory image containing the revision-2 RSDP, a
/// checksum-valid XSDT, the mandatory minimal MADT and caller-selected child
/// tables. Addresses are small test physical addresses; byte-source indexes
/// are the physical addresses themselves, as they are in boot composition.
private func acpiMachine(entries childEntries: [UInt64], tables childTables: [(UInt64, Bytes)]) -> Bytes {
  var tables = childTables
  tables.append((acpiRootMADT, madtTable()))
  var entries = [acpiRootMADT]
  entries += childEntries

  var xsdtBody: [UInt8] = []
  for entry in entries { append64(entry, &xsdtBody) }
  let xsdt = acpiTable("XSDT", body: xsdtBody)
  tables.append((acpiRootXSDT, xsdt))

  var capacity = Int(acpiRootXSDT) + xsdt.bytes.count
  for (address, table) in tables {
    capacity = max(capacity, Int(address) + table.bytes.count)
  }
  capacity = max(capacity, Int(acpiRootRSDP) + 36)
  var memory = [UInt8](repeating: 0, count: capacity)
  for (address, table) in tables { writeACPIBytes(table.bytes, at: address, into: &memory) }

  writeACPIBytes(Array("RSD PTR ".utf8), at: acpiRootRSDP, into: &memory)
  memory[Int(acpiRootRSDP) + 15] = 2
  writeACPILittle(36, bytes: 4, at: acpiRootRSDP + 20, into: &memory)
  writeACPILittle(acpiRootXSDT, bytes: 8, at: acpiRootRSDP + 24, into: &memory)
  checksumACPI(&memory, start: acpiRootRSDP, length: 20, checksumOffset: 8)
  checksumACPI(&memory, start: acpiRootRSDP, length: 36, checksumOffset: 32)
  return Bytes(bytes: memory)
}

@Test func acpiSRATAndSLITBuildValidatedTopology() {
  let scratch = NodeTopologyScratch(logical: fourLogicalCPUs)
  defer { _ = scratch }
  let srat = srat(records: [
    gicc(domain: 0, uid: 0), gicc(domain: 0, uid: 1),
    gicc(domain: 1, uid: 2), gicc(domain: 1, uid: 3),
    memoryAffinity(domain: 1, base: 0x8000_0000, length: 0x4000_0000),
    memoryAffinity(domain: 0, base: 0, length: 0x8000_0000),
  ])
  let slit = slit(count: 2, distances: [10, 20, 30, 10])
  let result = scratch.acpi(srat: srat, slit: slit)
  guard case .success(let topology) = result else {
    Issue.record("expected topology, got \(result)")
    return
  }
  #expect(topology.nodeCount == 2)
  #expect(topology.node(ofCPU: 0) == 0)
  #expect(topology.node(ofCPU: 2) == 1)
  #expect(topology.distance(from: 0, to: 1) == 20)
  #expect(topology.distance(from: 1, to: 0) == 30)
  #expect(topology.node(forMemoryBase: 0x1000, length: 0x1000) == 0)
  #expect(topology.node(forMemoryBase: 0x9000_0000, length: 0x1000) == 1)
}

@Test func acpiRootChainLocatesAndAdmitsMemoryNodeTables() {
  let scratch = NodeTopologyScratch(logical: fourLogicalCPUs)
  defer { _ = scratch }
  let sratTable = srat(records: [
    gicc(domain: 0, uid: 0), gicc(domain: 0, uid: 1),
    gicc(domain: 1, uid: 2), gicc(domain: 1, uid: 3),
    memoryAffinity(domain: 1, base: 0x8000_0000, length: 0x4000_0000),
    memoryAffinity(domain: 0, base: 0, length: 0x8000_0000),
  ])
  let slitTable = slit(count: 2, distances: [10, 20, 30, 10])
  let machine = acpiMachine(
    entries: [acpiRootSRAT, acpiRootSLIT],
    tables: [(acpiRootSRAT, sratTable), (acpiRootSLIT, slitTable)])
  let result = scratch.acpiPhysical(machine, rsdp: acpiRootRSDP)
  guard case .success(.some(let topology)) = result else {
    Issue.record("expected root-chain topology, got \(result)")
    return
  }
  #expect(topology.nodeCount == 2)
  #expect(topology.node(ofCPU: 0) == 0)
  #expect(topology.node(ofCPU: 3) == 1)
  #expect(topology.distance(from: 0, to: 1) == 20)
  #expect(topology.node(forMemoryBase: 0x9000_0000, length: 0x1000) == 1)
}

private func acpiAdmissionFailure(
  _ result: Result<MemoryNodeTopology?, ACPIMemoryNodeAdmissionFailure>,
  is expected: ACPIMemoryNodeAdmissionFailure
) -> Bool {
  guard case .failure(let failure) = result else { return false }
  return failure == expected
}

@Test func acpiRootChainAbsencePartialStatementsAndDuplicatesAreExact() {
  let scratch = NodeTopologyScratch(logical: fourLogicalCPUs)
  defer { _ = scratch }
  let slitTable = slit(count: 2, distances: [10, 20, 30, 10])
  let sratTable = srat(records: [
    gicc(domain: 0, uid: 0), gicc(domain: 0, uid: 1),
    gicc(domain: 1, uid: 2), gicc(domain: 1, uid: 3),
    memoryAffinity(domain: 0, base: 0, length: 0x8000_0000),
  ])

  let absent = acpiMachine(entries: [], tables: [])
  guard case .success(nil) = scratch.acpiPhysical(absent, rsdp: acpiRootRSDP) else {
    Issue.record("ACPI without SRAT and SLIT was not exact negative NUMA evidence")
    return
  }

  let onlySLIT = acpiMachine(
    entries: [acpiRootSLIT], tables: [(acpiRootSLIT, slitTable)])
  #expect(acpiAdmissionFailure(scratch.acpiPhysical(onlySLIT, rsdp: acpiRootRSDP), is: .missingSRAT))

  let onlySRAT = acpiMachine(
    entries: [acpiRootSRAT], tables: [(acpiRootSRAT, sratTable)])
  #expect(acpiAdmissionFailure(scratch.acpiPhysical(onlySRAT, rsdp: acpiRootRSDP), is: .missingSLIT))

  let duplicateSRAT = acpiMachine(
    entries: [acpiRootSRAT, acpiRootSRAT, acpiRootSLIT],
    tables: [(acpiRootSRAT, sratTable), (acpiRootSLIT, slitTable)])
  #expect(
    acpiAdmissionFailure(
      scratch.acpiPhysical(duplicateSRAT, rsdp: acpiRootRSDP),
      is: .duplicateSRAT(entryIndex: 2)))

  let duplicateSLIT = acpiMachine(
    entries: [acpiRootSRAT, acpiRootSLIT, acpiRootSLIT],
    tables: [(acpiRootSRAT, sratTable), (acpiRootSLIT, slitTable)])
  #expect(
    acpiAdmissionFailure(
      scratch.acpiPhysical(duplicateSLIT, rsdp: acpiRootRSDP),
      is: .duplicateSLIT(entryIndex: 3)))
}

@Test func acpiRootChainAndChildTableCorruptionRemainExactFailures() {
  let scratch = NodeTopologyScratch(logical: fourLogicalCPUs)
  defer { _ = scratch }
  let sratTable = srat(records: [
    gicc(domain: 0, uid: 0), gicc(domain: 0, uid: 1),
    gicc(domain: 1, uid: 2), gicc(domain: 1, uid: 3),
    memoryAffinity(domain: 0, base: 0, length: 0x8000_0000),
  ])
  let slitTable = slit(count: 2, distances: [10, 20, 30, 10])
  let machine = acpiMachine(
    entries: [acpiRootSRAT, acpiRootSLIT],
    tables: [(acpiRootSRAT, sratTable), (acpiRootSLIT, slitTable)])

  var corruptRootBytes = machine.bytes
  corruptRootBytes[Int(acpiRootRSDP) + 10] ^= 1
  let corruptRoot = Bytes(bytes: corruptRootBytes)
  #expect(
    acpiAdmissionFailure(
      scratch.acpiPhysical(corruptRoot, rsdp: acpiRootRSDP),
      is: .firmware(.rsdpChecksumMismatch)))

  var corruptChildBytes = machine.bytes
  corruptChildBytes[Int(acpiRootSLIT) + 44] ^= 1
  let corruptChild = Bytes(bytes: corruptChildBytes)
  #expect(
    acpiAdmissionFailure(
      scratch.acpiPhysical(corruptChild, rsdp: acpiRootRSDP),
      is: .memoryNodeTopology(.malformedACPI)))
}

@Test func acpiX2APICAndRINTCAffinitiesUseTheirOwnProcessorIdentities() {
  let slit = slit(count: 2, distances: [10, 20, 30, 10])
  let memory = memoryAffinity(domain: 0, base: 0, length: 0x8000_0000)

  let x2Scratch = NodeTopologyScratch(logical: fourLogicalCPUs)
  defer { _ = x2Scratch }
  let x2SRAT = srat(records: [
    x2APIC(domain: 0, apicID: 0), x2APIC(domain: 0, apicID: 1),
    x2APIC(domain: 1, apicID: 0x100), x2APIC(domain: 1, apicID: 0x101), memory,
  ])
  guard case .success(let x2Topology) = x2Scratch.acpi(srat: x2SRAT, slit: slit) else {
    Issue.record("x2APIC affinity was not admitted")
    return
  }
  #expect(x2Topology.node(ofCPU: 1) == 0)
  #expect(x2Topology.node(ofCPU: 2) == 1)

  let rintcScratch = NodeTopologyScratch(logical: fourLogicalCPUs)
  defer { _ = rintcScratch }
  let rintcSRAT = srat(records: [
    rintc(domain: 0, uid: 0), rintc(domain: 0, uid: 1),
    rintc(domain: 1, uid: 2), rintc(domain: 1, uid: 3), memory,
  ])
  guard case .success(let rintcTopology) = rintcScratch.acpi(srat: rintcSRAT, slit: slit) else {
    Issue.record("RINTC affinity was not admitted")
    return
  }
  #expect(rintcTopology.node(ofCPU: 1) == 0)
  #expect(rintcTopology.node(ofCPU: 2) == 1)
}

@Test func acpiLocalAPICAffinitiesMatchProcessorHardwareIDs() {
  let logical = Array(fourLogicalCPUs.prefix(2))
  let scratch = NodeTopologyScratch(logical: logical)
  defer { _ = scratch }
  let slit = slit(count: 2, distances: [10, 20, 30, 10])
  let srat = srat(records: [
    localAPIC(domain: 0, apicID: 0), localAPIC(domain: 1, apicID: 1),
    memoryAffinity(domain: 0, base: 0, length: 0x8000_0000),
  ])
  guard case .success(let topology) = scratch.acpi(srat: srat, slit: slit) else {
    Issue.record("local APIC affinity was not admitted")
    return
  }
  #expect(topology.cpuCount == 2)
  #expect(topology.node(ofCPU: 0) == 0)
  #expect(topology.node(ofCPU: 1) == 1)
}

@Test func acpiRejectsUnknownDuplicateAndMissingProcessorAffinity() {
  let distances: [UInt8] = [10, 20, 30, 10]
  let slit = slit(count: 2, distances: distances)
  let memory = memoryAffinity(domain: 0, base: 0, length: 0x8000_0000)
  let scratch = NodeTopologyScratch(logical: fourLogicalCPUs)
  defer { _ = scratch }

  let missing = srat(records: [
    gicc(domain: 0, uid: 0), gicc(domain: 0, uid: 1), gicc(domain: 1, uid: 2), memory,
  ])
  if case .failure(let failure) = scratch.acpi(srat: missing, slit: slit) {
    #expect(failure == .missingCPUAffinity)
  } else {
    Issue.record("missing ACPI processor affinity accepted")
  }

  let unknownCPU = srat(records: [
    gicc(domain: 0, uid: 0), gicc(domain: 0, uid: 1), gicc(domain: 1, uid: 2),
    gicc(domain: 1, uid: 99), memory,
  ])
  if case .failure(let failure) = scratch.acpi(srat: unknownCPU, slit: slit) {
    #expect(failure == .unknownCPUAffinity)
  } else {
    Issue.record("unknown ACPI processor affinity accepted")
  }

  let duplicateCPU = srat(records: [
    gicc(domain: 0, uid: 0), gicc(domain: 0, uid: 1), gicc(domain: 1, uid: 2),
    gicc(domain: 1, uid: 3), gicc(domain: 0, uid: 3), memory,
  ])
  if case .failure(let failure) = scratch.acpi(srat: duplicateCPU, slit: slit) {
    #expect(failure == .duplicateCPUAffinity)
  } else {
    Issue.record("duplicate ACPI processor affinity accepted")
  }
}

@Test func acpiDisabledAffinityContentsAreIgnored() {
  let scratch = NodeTopologyScratch(logical: fourLogicalCPUs)
  defer { _ = scratch }
  let slit = slit(count: 2, distances: [10, 20, 30, 10])
  let srat = srat(records: [
    gicc(domain: 0, uid: 0), gicc(domain: 0, uid: 1),
    gicc(domain: 1, uid: 2), gicc(domain: 1, uid: 3),
    memoryAffinity(domain: 0, base: 0, length: 0x8000_0000),
    gicc(domain: 63, uid: 99, enabled: false),
    memoryAffinity(domain: 63, base: UInt64.max, length: UInt64.max, enabled: false),
  ])
  guard case .success(let topology) = scratch.acpi(srat: srat, slit: slit) else {
    Issue.record("disabled affinity contents were not ignored")
    return
  }
  #expect(topology.nodeCount == 2)
  #expect(topology.node(forMemoryBase: 0x1000, length: 0x1000) == 0)
}

@Test func acpiGenericAffinityRecordsAreValidatedAndSkipped() {
  let scratch = NodeTopologyScratch(logical: fourLogicalCPUs)
  defer { _ = scratch }
  let slit = slit(count: 2, distances: [10, 20, 30, 10])
  let required: [[UInt8]] = [
    gicc(domain: 0, uid: 0), gicc(domain: 0, uid: 1),
    gicc(domain: 1, uid: 2), gicc(domain: 1, uid: 3),
    memoryAffinity(domain: 0, base: 0, length: 0x8000_0000),
  ]
  let valid = srat(records: required + [
    genericAffinity(type: 5, domain: 1), genericAffinity(type: 6, domain: 0, handleType: 1),
  ])
  guard case .success(let topology) = scratch.acpi(srat: valid, slit: slit) else {
    Issue.record("valid generic affinity records were not skipped")
    return
  }
  #expect(topology.nodeCount == 2)

  let reservedType = srat(records: required + [genericAffinity(type: 5, domain: 0, handleType: 2)])
  if case .failure(let failure) = scratch.acpi(srat: reservedType, slit: slit) {
    #expect(failure == .malformedACPI)
  } else {
    Issue.record("reserved generic device-handle type accepted")
  }

  var reservedHandle = genericAffinity(type: 6, domain: 0)
  reservedHandle[20] = 1
  let malformed = srat(records: required + [reservedHandle])
  if case .failure(let failure) = scratch.acpi(srat: malformed, slit: slit) {
    #expect(failure == .malformedACPI)
  } else {
    Issue.record("nonzero generic device-handle reserved bytes accepted")
  }
}

@Test func acpiRejectsMalformedTables() {
  let scratch = NodeTopologyScratch(logical: fourLogicalCPUs)
  defer { _ = scratch }
  let memory = memoryAffinity(domain: 0, base: 0, length: 0x8000_0000)
  let cpus = [
    gicc(domain: 0, uid: 0), gicc(domain: 0, uid: 1),
    gicc(domain: 1, uid: 2), gicc(domain: 1, uid: 3), memory,
  ]
  let srat = srat(records: cpus)
  let badSlit = slit(count: 2, distances: [10, 20, 30])
  if case .failure(let failure) = scratch.acpi(srat: srat, slit: badSlit) {
    #expect(failure == .malformedDistanceMatrix)
  } else {
    Issue.record("truncated SLIT accepted")
  }

  var corruptBytes = srat.bytes
  corruptBytes[corruptBytes.count - 1] ^= 1
  let corrupt = Bytes(bytes: corruptBytes)
  if case .failure(let failure) = scratch.acpi(
    srat: corrupt, slit: slit(count: 2, distances: [10, 20, 30, 10]))
  {
    #expect(failure == .malformedACPI)
  } else {
    Issue.record("bad SRAT checksum accepted")
  }
}
