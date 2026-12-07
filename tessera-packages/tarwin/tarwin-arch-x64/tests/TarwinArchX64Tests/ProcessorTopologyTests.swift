import Testing
import TarwinArchX64

private func topologyRowRaw(
  _ subleaf: UInt8, shift: UInt8, logicalProcessors: UInt16,
  type: UInt8, x2APICID: UInt32
) -> X64TopologyCPUIDRow {
  X64TopologyCPUIDRow(
    eax: UInt32(shift), ebx: UInt32(logicalProcessors),
    ecx: UInt32(subleaf) | UInt32(type) << 8, edx: x2APICID)
}

private func topologyRow(
  _ subleaf: UInt8, shift: UInt8, logicalProcessors: UInt16,
  kind: X64TopologyLevelKind, x2APICID: UInt32
) -> X64TopologyCPUIDRow {
  topologyRowRaw(
    subleaf, shift: shift, logicalProcessors: logicalProcessors,
    type: kind.rawValue, x2APICID: x2APICID)
}

private func terminatorRow(_ subleaf: UInt8, x2APICID: UInt32) -> X64TopologyCPUIDRow {
  X64TopologyCPUIDRow(eax: 0, ebx: 0, ecx: UInt32(subleaf), edx: x2APICID)
}

private func rowStorage(_ input: [X64TopologyCPUIDRow]) -> (
  rows: InlineArray<7, X64TopologyCPUIDRow>, count: Int
) {
  var rows = InlineArray<7, X64TopologyCPUIDRow>(repeating: X64TopologyCPUIDRow.zero)
  for index in input.indices { rows[index] = input[index] }
  return (rows, input.count)
}

private func legacyTopology(_ x2APICID: UInt32) -> X64ProcessorTopology? {
  let input = [
    topologyRow(0, shift: 1, logicalProcessors: 2, kind: .smt, x2APICID: x2APICID),
    topologyRow(1, shift: 5, logicalProcessors: 8, kind: .core, x2APICID: x2APICID),
    terminatorRow(2, x2APICID: x2APICID),
  ]
  let storage = rowStorage(input)
  return X64ProcessorTopology(leaf: .legacy, rows: storage.rows, rowCount: storage.count)
}

private func extendedTopology(_ x2APICID: UInt32) -> X64ProcessorTopology? {
  let input = [
    topologyRow(0, shift: 1, logicalProcessors: 2, kind: .smt, x2APICID: x2APICID),
    topologyRow(1, shift: 5, logicalProcessors: 16, kind: .core, x2APICID: x2APICID),
    topologyRow(2, shift: 6, logicalProcessors: 16, kind: .module, x2APICID: x2APICID),
    topologyRow(3, shift: 7, logicalProcessors: 16, kind: .tile, x2APICID: x2APICID),
    topologyRow(4, shift: 8, logicalProcessors: 16, kind: .die, x2APICID: x2APICID),
    terminatorRow(5, x2APICID: x2APICID),
  ]
  let storage = rowStorage(input)
  return X64ProcessorTopology(leaf: .extended, rows: storage.rows, rowCount: storage.count)
}

private func amdExtendedTopology(_ x2APICID: UInt32) -> X64ProcessorTopology? {
  let input = [
    topologyRowRaw(0, shift: 1, logicalProcessors: 2, type: 1, x2APICID: x2APICID),
    topologyRowRaw(1, shift: 4, logicalProcessors: 8, type: 2, x2APICID: x2APICID),
    topologyRowRaw(2, shift: 6, logicalProcessors: 16, type: 3, x2APICID: x2APICID),
    topologyRowRaw(3, shift: 8, logicalProcessors: 32, type: 4, x2APICID: x2APICID),
    terminatorRow(4, x2APICID: x2APICID),
  ]
  let storage = rowStorage(input)
  return X64ProcessorTopology(leaf: .amdExtended, rows: storage.rows, rowCount: storage.count)
}

private func decoded(
  leaf: X64TopologyCPUIDLeaf = .legacy,
  rows input: [X64TopologyCPUIDRow]
) -> X64ProcessorTopology? {
  let storage = rowStorage(input)
  return X64ProcessorTopology(leaf: leaf, rows: storage.rows, rowCount: storage.count)
}

@Test func topologyLeafSelectionPrefersTheExtendedArchitecturalLeaf() {
  #expect(X64TopologyCPUIDLeaf.select(maximumBasicLeaf: 0x0a) == nil)
  #expect(X64TopologyCPUIDLeaf.select(maximumBasicLeaf: 0x0b) == .legacy)
  #expect(X64TopologyCPUIDLeaf.select(maximumBasicLeaf: 0x1f) == .extended)
  #expect(X64TopologyCPUIDLeaf.select(maximumBasicLeaf: 0x20) == .extended)
  #expect(
    X64TopologyCPUIDLeaf.select(
      maximumBasicLeaf: 0x1f, maximumExtendedLeaf: 0x8000_0026, amdCompatibleVendor: true)
      == .amdExtended)
  #expect(
    X64TopologyCPUIDLeaf.select(
      maximumBasicLeaf: 0x1f, maximumExtendedLeaf: 0x8000_0026, amdCompatibleVendor: false)
      == .extended)
  #expect(
    X64TopologyCPUIDLeaf.select(
      maximumBasicLeaf: 0x0b, maximumExtendedLeaf: 0x8000_0025, amdCompatibleVendor: true)
      == .legacy)
}

@Test func amdExtendedTopologyUsesItsCanonicalOuterDomains() throws {
  let first = try #require(amdExtendedTopology(0x10))
  let sameCCD = try #require(amdExtendedTopology(0x1e))
  let differentSocket = try #require(amdExtendedTopology(0x90))

  #expect(first.leaf == .amdExtended)
  #expect(first.sharesCore(with: sameCCD) == .some(false))
  #expect(first.shares(.tile, with: sameCCD) == .some(true))
  #expect(first.shares(.die, with: differentSocket) == .some(false))
  #expect(first.shape.level(.module) == nil)
  #expect(first.shape.level(.tile)?.boundaryShift == 4)
  #expect(first.shape.level(.die)?.widthShift == 8)
}

@Test func legacyTopologyAnswersExactCoreSiblingRelations() throws {
  let first = try #require(legacyTopology(0x10))
  let sibling = try #require(legacyTopology(0x11))
  let anotherCore = try #require(legacyTopology(0x12))
  let anotherPackage = try #require(legacyTopology(0x40))

  #expect(first.sharesCore(with: sibling) == .some(true))
  #expect(first.sharesCore(with: anotherCore) == .some(false))
  #expect(first.sharesPackage(with: anotherCore) == .some(true))
  #expect(first.sharesPackage(with: anotherPackage) == .some(false))
  #expect(first.shape.outermostWidthShift == 5)
  #expect(first.shape.level(.smt)?.logicalProcessors == 2)
  #expect(first.shape.level(.core)?.boundaryShift == 1)
  #expect(!first.enumeratesSingleThreadCores)
}

@Test func extendedTopologyUsesTheNextInnerWidthForEveryDomain() throws {
  let first = try #require(extendedTopology(0x10))
  let sameModule = try #require(extendedTopology(0x1e))
  let differentTile = try #require(extendedTopology(0x50))

  #expect(first.shares(.core, with: sameModule) == .some(false))
  #expect(first.shares(.module, with: sameModule) == .some(true))
  #expect(first.shares(.tile, with: differentTile) == .some(false))
  #expect(first.shape.level(.module)?.boundaryShift == 5)
  #expect(first.shape.level(.tile)?.widthShift == 7)
}

@Test func coreOnlyTopologyIsPositiveSingleThreadEvidence() throws {
  let topology = try #require(
    decoded(rows: [
      topologyRow(0, shift: 5, logicalProcessors: 8, kind: .core, x2APICID: 0x10),
      terminatorRow(1, x2APICID: 0x10),
    ]))
  #expect(topology.enumeratesSingleThreadCores)
}

@Test func missingDomainEvidenceIsDistinctFromSeparation() throws {
  let first = try #require(legacyTopology(0x10))
  let second = try #require(legacyTopology(0x12))

  #expect(first.shares(.die, with: second) == nil)
  #expect(first.sharesPackage(with: second) == .some(true))
  if let extended = extendedTopology(0x10) {
    #expect(first.sharesPackage(with: extended) == nil)
  }
}

@Test func machineTopologyInsertionIsConstantShapeEvidenceAtProcessorScale() throws {
  var machine = X64ProcessorTopologyMachine()
  var inserted = true
  for index in 0..<4096 {
    guard let topology = legacyTopology(UInt32(index * 2)) else {
      inserted = false
      break
    }
    inserted = inserted && machine.insert(topology)
  }

  let firstShape = legacyTopology(0)?.shape
  #expect(inserted && machine.shape == firstShape)
}

@Test func heterogeneousTopologyShapesAreRefused() throws {
  var machine = X64ProcessorTopologyMachine()
  let legacy = try #require(legacyTopology(0x10))
  let extended = try #require(extendedTopology(0x10))

  let firstInserted = machine.insert(legacy)
  let heterogeneousInserted = machine.insert(extended)
  #expect(firstInserted && !heterogeneousInserted)
  #expect(machine.shape == legacy.shape)
}

@Test func amdHeterogeneousEncodingIsUnsupportedEvidence() {
  var heterogeneous = topologyRowRaw(
    0, shift: 1, logicalProcessors: 2, type: 1, x2APICID: 0x10)
  heterogeneous = X64TopologyCPUIDRow(
    eax: heterogeneous.eax | 0x4000_0000, ebx: heterogeneous.ebx | 0x1000_0000,
    ecx: heterogeneous.ecx, edx: heterogeneous.edx)
  #expect(
    decoded(leaf: .amdExtended, rows: [
      heterogeneous,
      topologyRowRaw(1, shift: 4, logicalProcessors: 8, type: 2, x2APICID: 0x10),
      terminatorRow(2, x2APICID: 0x10),
    ]) == nil)
}

@Test func malformedTopologySequenceIsNotEvidence() {
  let valid = [
    topologyRow(0, shift: 1, logicalProcessors: 2, kind: .smt, x2APICID: 0x10),
    topologyRow(1, shift: 5, logicalProcessors: 8, kind: .core, x2APICID: 0x10),
  ]
  #expect(decoded(rows: valid) == nil)
}

@Test func invalidTypeTerminatesTopologyEvenWhenCountIsNonzero() throws {
  let terminating = X64TopologyCPUIDRow(eax: 0, ebx: 1, ecx: 2, edx: 0x10)
  let topology = try #require(
    decoded(rows: [
      topologyRow(0, shift: 1, logicalProcessors: 2, kind: .smt, x2APICID: 0x10),
      topologyRow(1, shift: 5, logicalProcessors: 8, kind: .core, x2APICID: 0x10),
      terminating,
    ]))
  #expect(terminating.terminatesSequence)
  #expect(topology.shape.level(.core)?.logicalProcessors == 8)
}

@Test func topologyRejectsReservedCountAndIdentityContradictions() {
  var reserved = terminatorRow(2, x2APICID: 0x10)
  reserved = X64TopologyCPUIDRow(
    eax: reserved.eax, ebx: reserved.ebx | 0x1_0000, ecx: reserved.ecx, edx: reserved.edx)
  #expect(
    decoded(rows: [
      topologyRow(0, shift: 1, logicalProcessors: 2, kind: .smt, x2APICID: 0x10),
      topologyRow(1, shift: 5, logicalProcessors: 8, kind: .core, x2APICID: 0x10),
      reserved,
    ]) == nil)

  #expect(
    decoded(rows: [
      topologyRow(0, shift: 1, logicalProcessors: 3, kind: .smt, x2APICID: 0x10),
      topologyRow(1, shift: 5, logicalProcessors: 8, kind: .core, x2APICID: 0x10),
      terminatorRow(2, x2APICID: 0x10),
    ]) == nil)

  #expect(
    decoded(rows: [
      topologyRow(0, shift: 1, logicalProcessors: 2, kind: .smt, x2APICID: 0x10),
      topologyRow(1, shift: 5, logicalProcessors: 8, kind: .core, x2APICID: 0x12),
      terminatorRow(2, x2APICID: 0x10),
    ]) == nil)
}

@Test func topologyRejectsDuplicateWiderOrMisorderedRows() {
  #expect(
    decoded(rows: [
      topologyRow(0, shift: 1, logicalProcessors: 2, kind: .smt, x2APICID: 0x10),
      topologyRow(1, shift: 5, logicalProcessors: 8, kind: .smt, x2APICID: 0x10),
      terminatorRow(2, x2APICID: 0x10),
    ]) == nil)

  #expect(
    decoded(rows: [
      topologyRow(0, shift: 1, logicalProcessors: 2, kind: .smt, x2APICID: 0x10),
      topologyRow(1, shift: 5, logicalProcessors: 8, kind: .module, x2APICID: 0x10),
      terminatorRow(2, x2APICID: 0x10),
    ]) == nil)

  #expect(
    decoded(rows: [
      topologyRow(0, shift: 5, logicalProcessors: 2, kind: .smt, x2APICID: 0x10),
      topologyRow(1, shift: 5, logicalProcessors: 8, kind: .core, x2APICID: 0x10),
      terminatorRow(2, x2APICID: 0x10),
    ]) == nil)
}
