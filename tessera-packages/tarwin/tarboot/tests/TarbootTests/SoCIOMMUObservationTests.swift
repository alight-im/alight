import KCore
import TarwinBoot
import Testing

@testable import Tarboot

private struct ObservedTree: ByteSource {
  var bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

/// A minimal flattened-tree writer for observation tests.
private struct ObservationTreeWriter {
  var structure: [UInt8] = []
  var strings: [UInt8] = []
  var offsets: [String: UInt32] = [:]

  static func put32(_ value: UInt32, _ bytes: inout [UInt8]) {
    for shift in stride(from: 24, through: 0, by: -8) { bytes.append(UInt8((value >> shift) & 255)) }
  }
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
  mutating func finish() -> ObservedTree {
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
    return ObservedTree(bytes: bytes)
  }
}

private func observe(
  _ tree: ObservedTree, nodePadding: Int = 0, orderingPadding: Int = 0
) -> SoCIOMMUObservation {
  // A malformed tree still receives enough scratch for the observation
  // entry point to return its typed malformed-tree evidence.
  let capacity = countSoCDeviceTreeIOMMUObservationCapacity(tree)
    ?? SoCIOMMUObservationCapacity(nodes: 4, mapRows: 0)
  var nodes = [SoCIOMMUObservationNode](
    repeating: SoCIOMMUObservationNode(), count: capacity.nodes + nodePadding)
  var ordering = [Int](repeating: 0, count: capacity.nodes + orderingPadding)
  var rows = [SoCIOMMUMapRowObservation](
    repeating: SoCIOMMUMapRowObservation(), count: capacity.mapRows)
  return nodes.withUnsafeMutableBufferPointer { nodeBuffer in
    ordering.withUnsafeMutableBufferPointer { orderingBuffer in
      rows.withUnsafeMutableBufferPointer { rowBuffer in
        observeSoCDeviceTreeIOMMUBindings(
          tree, nodes: nodeBuffer, ordering: orderingBuffer, mapRows: rowBuffer)
      }
    }
  }
}

private func iommuBindingTree(
  dmaStatus: String? = nil,
  iommuStatus: String? = nil,
  dmaCells: [UInt32]? = [7, 41],
  duplicatePhandle: Bool = false
) -> ObservedTree {
  var writer = ObservationTreeWriter()
  writer.begin("")
  writer.begin("iommu@90000000")
  writer.cells("phandle", [7])
  writer.cells("#iommu-cells", [1])
  if let iommuStatus { writer.property("status", Array((iommuStatus + "\0").utf8)) }
  writer.end()
  writer.begin("device@a0000000")
  if duplicatePhandle { writer.cells("phandle", [7]) }
  writer.property("dma-coherent", [])
  if let dmaCells { writer.cells("iommus", dmaCells) }
  if let dmaStatus { writer.property("status", Array((dmaStatus + "\0").utf8)) }
  writer.end()
  writer.end()
  return writer.finish()
}

@Test func soCIOMMUObservationAcceptsCompleteExplicitBindings() {
  let tree = iommuBindingTree()
  #expect(countSoCDeviceTreeNodes(tree) == 3)
  #expect(observe(tree) == .consistent(1))
  #expect(!soCIOMMUObservationContradictsCoverage(observe(tree)))
}

@Test func soCIOMMUObservationRefusesPositiveContradictions() {
  // An enabled DMA-capable device without a binding directly contradicts a
  // covers-all declaration; a disabled device does not.
  #expect(observe(iommuBindingTree(dmaCells: nil)) == .unboundDMAMaster)
  #expect(soCIOMMUObservationContradictsCoverage(observe(iommuBindingTree(dmaCells: nil))))
  #expect(observe(iommuBindingTree(dmaStatus: "disabled", dmaCells: nil)) == .noObservableDMAMasters)
  // DTSpec's `reserved` status is valid non-operational evidence too: it
  // cannot corroborate DMA coverage, but it is not malformed input.
  #expect(observe(iommuBindingTree(dmaStatus: "reserved", dmaCells: nil)) == .noObservableDMAMasters)
  // References to no node, a disabled IOMMU and a colliding phandle are not
  // usable security evidence.
  #expect(observe(iommuBindingTree(dmaCells: [8, 41])) == .malformedIOMMUBinding)
  #expect(
    observe(iommuBindingTree(iommuStatus: "disabled")) == .malformedIOMMUBinding)
  #expect(observe(iommuBindingTree(duplicatePhandle: true)) == .malformedIOMMUBinding)
}

@Test func soCIOMMUObservationRefusesMalformedBindingsAndTruncation() {
  // One missing stream-ID cell leaves a tail that could otherwise be read as
  // a second phandle; the exact cell grammar refuses it.
  #expect(observe(iommuBindingTree(dmaCells: [7])) == .malformedIOMMUBinding)

  var malformed = iommuBindingTree()
  malformed.bytes[39] ^= 0x04
  #expect(countSoCDeviceTreeNodes(malformed) == nil)
  #expect(observe(malformed) == .malformedTree)

  let tree = iommuBindingTree()
  // A malformed tree still receives enough scratch for the observation
  // entry point to return its typed malformed-tree evidence.
  let count = countSoCDeviceTreeNodes(tree) ?? 4
  var shortNodes = [SoCIOMMUObservationNode](
    repeating: SoCIOMMUObservationNode(), count: count - 1)
  var ordering = [Int](repeating: 0, count: count)
  var rows = [SoCIOMMUMapRowObservation]()
  let outcome = shortNodes.withUnsafeMutableBufferPointer { nodeBuffer in
    ordering.withUnsafeMutableBufferPointer { orderingBuffer in
      rows.withUnsafeMutableBufferPointer { rowBuffer in
        observeSoCDeviceTreeIOMMUBindings(
          tree, nodes: nodeBuffer, ordering: orderingBuffer, mapRows: rowBuffer)
      }
    }
  }
  #expect(outcome == .scratchUnavailable)
}

@Test func soCIOMMUObservationHandlesNoPhandlesAndUnsortedPhandleOrder() {
  // No phandle inventory at all is valid tree evidence: the unbound DMA
  // master is the security contradiction, not a scratch or ordering failure.
  var writer = ObservationTreeWriter()
  writer.begin("")
  writer.begin("device@a0000000")
  writer.property("dma-coherent", [])
  writer.end()
  writer.end()
  #expect(observe(writer.finish()) == .unboundDMAMaster)

  // Firmware may serialize phandles in either order. Lookup must use the
  // sorted fixed index rather than assuming tree order is numeric order.
  writer = ObservationTreeWriter()
  writer.begin("")
  writer.begin("iommu-zero@91000000")
  writer.cells("phandle", [8])
  writer.cells("#iommu-cells", [0])
  writer.end()
  writer.begin("iommu-one@90000000")
  writer.cells("phandle", [7])
  writer.cells("#iommu-cells", [1])
  writer.end()
  writer.begin("device@a0000000")
  writer.property("dma-coherent", [])
  writer.cells("iommus", [7, 41, 8])
  writer.end()
  writer.end()
  #expect(observe(writer.finish()) == .consistent(1))
}

@Test func soCIOMMUObservationScalesAcrossManyMasters() {
  var writer = ObservationTreeWriter()
  writer.begin("")
  writer.begin("iommu@90000000")
  writer.cells("phandle", [7])
  writer.cells("#iommu-cells", [1])
  writer.end()
  for index in 0..<240 {
    writer.begin("device@\(index)")
    writer.property(index & 1 == 0 ? "dma-coherent" : "dma-noncoherent", [])
    writer.cells("iommus", [7, UInt32(index)])
    writer.end()
  }
  writer.end()
  let tree = writer.finish()
  let clock = ContinuousClock()
  var outcome = SoCIOMMUObservation.noObservableDMAMasters
  let elapsed = clock.measure {
    for _ in 0..<20 { outcome = observe(tree) }
  }
  #expect(outcome == .consistent(240))
  // Twenty complete observations include twenty tree walks, sorting of the
  // phandle inventory and every binding lookup. The proof remains quick at
  // the largest plausible mobile-tree scale, rather than quadratic in nodes.
  #expect(elapsed < .seconds(20))
}

@Test func soCIOMMUObservationParsesMixedSpecifierWidthsExactly() {
  var writer = ObservationTreeWriter()
  writer.begin("")
  writer.begin("iommu-one@90000000")
  writer.cells("phandle", [7])
  writer.cells("#iommu-cells", [1])
  writer.end()
  writer.begin("iommu-zero@91000000")
  writer.cells("phandle", [8])
  writer.cells("#iommu-cells", [0])
  writer.end()
  writer.begin("device@a0000000")
  writer.property("dma-noncoherent", [])
  writer.cells("iommus", [7, 41, 8])
  writer.end()
  writer.end()
  #expect(observe(writer.finish()) == .consistent(1))

  // If the zero-cell IOMMU's absent specifier were miscounted as present, the
  // tail would either move backwards or be treated as another phandle. Both
  // malformed layouts refuse rather than guessing.
  writer = ObservationTreeWriter()
  writer.begin("")
  writer.begin("iommu@90000000")
  writer.cells("phandle", [8])
  writer.cells("#iommu-cells", [0])
  writer.end()
  writer.begin("device@a0000000")
  writer.property("dma-coherent", [])
  writer.cells("iommus", [8, 0])
  writer.end()
  writer.end()
  #expect(observe(writer.finish()) == .malformedIOMMUBinding)
}

private func iommuMapTree(rows: [[UInt32]], mask: [UInt32]? = nil, targetCells: UInt32 = 1) -> ObservedTree {
  var writer = ObservationTreeWriter()
  writer.begin("")
  writer.begin("iommu@90000000")
  writer.cells("phandle", [7])
  writer.cells("#iommu-cells", [targetCells])
  writer.end()
  writer.begin("pci@a0000000")
  if let mask { writer.cells("iommu-map-mask", mask) }
  writer.cells("iommu-map", rows.flatMap { $0 })
  writer.end()
  writer.end()
  return writer.finish()
}

private func iommuMapMasterTree(
  rows: [[UInt32]], mask: [UInt32]? = nil, targetCells: UInt32 = 1,
  nexusStatus: String? = nil, ordinaryInterposer: Bool = false
) -> ObservedTree {
  var writer = ObservationTreeWriter()
  writer.begin("")
  writer.begin("iommu@90000000")
  writer.cells("phandle", [7])
  writer.cells("#iommu-cells", [targetCells])
  writer.end()
  writer.begin("pci@a0000000")
  if let nexusStatus { writer.property("status", Array((nexusStatus + "\0").utf8)) }
  if let mask { writer.cells("iommu-map-mask", mask) }
  writer.cells("iommu-map", rows.flatMap { $0 })
  if ordinaryInterposer { writer.begin("interposer") }
  writer.begin("device@0")
  writer.property("dma-coherent", [])
  writer.end()
  if ordinaryInterposer { writer.end() }
  writer.end()
  writer.end()
  return writer.finish()
}

@Test func soCIOMMUObservationValidatesNexusMapsWithoutRequiringOrder() {
  // The valid rows are deliberately serialized backwards. Disjoint coverage
  // is a set property: sorting the copied fixed rows must accept the same
  // translation evidence firmware meant, not its accidental order.
  let tree = iommuMapTree(rows: [
    [0x8000, 7, 0x8000, 0x8000],
    [0, 7, 0, 0x8000],
  ], mask: [0xffff])
  #expect(countSoCDeviceTreeIOMMUObservationCapacity(tree) == .init(nodes: 3, mapRows: 2))
  #expect(observe(tree) == .noObservableDMAMasters)
}

@Test func soCIOMMUObservationRefusesMalformedNexusMaps() {
  // Overlapping input ranges make one requester's translation ambiguous.
  #expect(observe(iommuMapTree(rows: [
    [0, 7, 0, 0x9000], [0x8000, 7, 0x8000, 0x9000],
  ])) == .malformedIOMMUBinding)
  // Zero length, input overflow, output overflow and references to no unit
  // are malformed evidence rather than partial coverage.
  #expect(observe(iommuMapTree(rows: [[0, 7, 0, 0]])) == .malformedIOMMUBinding)
  #expect(observe(iommuMapTree(rows: [[0xffff_ffff, 7, 0, 2]])) == .malformedIOMMUBinding)
  #expect(observe(iommuMapTree(rows: [[0, 7, 0xffff_ffff, 2]])) == .malformedIOMMUBinding)
  #expect(observe(iommuMapTree(rows: [[0, 8, 0, 0x10000]])) == .malformedIOMMUBinding)

  var truncated = ObservationTreeWriter()
  truncated.begin("")
  truncated.begin("iommu@90000000")
  truncated.cells("phandle", [7])
  truncated.cells("#iommu-cells", [1])
  truncated.end()
  truncated.begin("pci@a0000000")
  truncated.property("iommu-map", [0, 0, 0, 0])
  truncated.end()
  truncated.end()
  #expect(observe(truncated.finish()) == .malformedIOMMUBinding)

  var reservedPhandle = ObservationTreeWriter()
  reservedPhandle.begin("")
  reservedPhandle.begin("iommu@90000000")
  reservedPhandle.cells("phandle", [UInt32.max])
  reservedPhandle.cells("#iommu-cells", [1])
  reservedPhandle.end()
  reservedPhandle.begin("device@a0000000")
  reservedPhandle.property("dma-coherent", [])
  reservedPhandle.cells("iommus", [UInt32.max, 41])
  reservedPhandle.end()
  reservedPhandle.end()
  #expect(observe(reservedPhandle.finish()) == .malformedIOMMUBinding)

  var badMask = ObservationTreeWriter()
  badMask.begin("")
  badMask.begin("iommu@90000000")
  badMask.cells("phandle", [7])
  badMask.cells("#iommu-cells", [1])
  badMask.end()
  badMask.begin("pci@a0000000")
  badMask.cells("iommu-map-mask", [0xffff, 0])
  badMask.cells("iommu-map", [0, 7, 0, 0x10000])
  badMask.end()
  badMask.end()
  #expect(observe(badMask.finish()) == .malformedIOMMUBinding)
}

@Test func soCIOMMUObservationCompleteNexusMapCoversChildDMAMasters() {
  let rows = [[UInt32(0), 7, 0, 0x10000]]
  #expect(observe(iommuMapMasterTree(rows: rows, mask: [0xffff])) == .consistent(1))
  // QEMU's PCI identity map omits the optional mask. The architectural
  // requester identifier is sixteen bits even without that property, so the
  // complete identity interval remains proof rather than failure evidence.
  #expect(observe(iommuMapMasterTree(rows: rows)) == .consistent(1))
  // Ordinary bridges without their own map pass the transaction upward, so
  // the nearest nexus still answers for a positive DMA marker beneath them.
  #expect(
    observe(iommuMapMasterTree(rows: rows, mask: [0xffff], ordinaryInterposer: true))
      == .consistent(1))

  // Coverage is a union property, not a one-row shape: adjacent unordered
  // rows covering the 16-bit requester domain are complete evidence.
  #expect(
    observe(iommuMapMasterTree(rows: [
      [0x8000, 7, 0x8000, 0x8000], [0, 7, 0, 0x8000],
    ], mask: [0xffff])) == .consistent(1))
}

@Test func soCIOMMUObservationPartialOrUnusableNexusMapDoesNotCoverChild() {
  let complete = [[UInt32(0), 7, 0, 0x10000]]
  // A hole at the top of the masked requester domain means the nexus cannot
  // prove every child master, however much of the domain it does translate.
  #expect(
    observe(iommuMapMasterTree(rows: [[0, 7, 0, 0x8000]], mask: [0xffff]))
      == .unboundDMAMaster)
  // A disabled translation unit is not coverage for an enabled child.
  #expect(
    observe(iommuMapMasterTree(rows: complete, mask: [0xffff], nexusStatus: "disabled"))
      == .unboundDMAMaster)
  // The scalar fixed row supplies one output stream-ID cell. A wider target
  // cannot be interpreted without inventing the rest of its specifier.
  #expect(
    observe(iommuMapMasterTree(rows: complete, mask: [0xffff], targetCells: 2))
      == .malformedIOMMUBinding)
  // The mask compares requester identifiers, not arbitrary 32-bit words.
  #expect(
    observe(iommuMapMasterTree(rows: complete, mask: [0x1_0000]))
      == .malformedIOMMUBinding)
}

@Test func soCIOMMUObservationNearestPartialNexusBlocksOuterCoverage() {
  var writer = ObservationTreeWriter()
  writer.begin("")
  writer.begin("iommu@90000000")
  writer.cells("phandle", [7])
  writer.cells("#iommu-cells", [1])
  writer.end()
  writer.begin("outer-pci@a0000000")
  writer.cells("iommu-map-mask", [0xffff])
  writer.cells("iommu-map", [0, 7, 0, 0x10000])
  writer.begin("inner-pci@0")
  writer.cells("iommu-map-mask", [0xffff])
  writer.cells("iommu-map", [0, 7, 0, 0x8000])
  writer.begin("device@0")
  writer.property("dma-noncoherent", [])
  writer.end()
  writer.end()
  writer.end()
  writer.end()
  #expect(observe(writer.finish()) == .unboundDMAMaster)
}

@Test func soCIOMMUObservationNexusMapScratchIsExact() {
  let tree = iommuMapTree(rows: [[0, 7, 0, 0x10000]])
  guard let capacity = countSoCDeviceTreeIOMMUObservationCapacity(tree) else {
    Issue.record("valid map tree must count")
    return
  }
  var nodes = [SoCIOMMUObservationNode](
    repeating: SoCIOMMUObservationNode(), count: capacity.nodes)
  var ordering = [Int](repeating: 0, count: capacity.nodes)
  var rows = [SoCIOMMUMapRowObservation]()
  let outcome = nodes.withUnsafeMutableBufferPointer { nodeBuffer in
    ordering.withUnsafeMutableBufferPointer { orderingBuffer in
      rows.withUnsafeMutableBufferPointer { rowBuffer in
        observeSoCDeviceTreeIOMMUBindings(
          tree, nodes: nodeBuffer, ordering: orderingBuffer, mapRows: rowBuffer)
      }
    }
  }
  #expect(outcome == .scratchUnavailable)
}

@Test func soCIOMMUObservationScalesAcrossManyUnorderedNexusRows() {
  var rows: [[UInt32]] = []
  for reverse in 0..<512 {
    let index = 511 - reverse
    rows.append([UInt32(index * 2), 7, UInt32(index * 2), 1])
  }
  let tree = iommuMapTree(rows: rows)
  let clock = ContinuousClock()
  var outcome = SoCIOMMUObservation.noObservableDMAMasters
  let elapsed = clock.measure {
    for _ in 0..<20 { outcome = observe(tree) }
  }
  #expect(outcome == .noObservableDMAMasters)
  // Twenty observations include twenty tree walks and twenty heap sorts of a
  // fully reversed 512-row nexus map. The gate catches quadratic pairwise
  // validation while staying loose enough for a shared debug host.
  #expect(elapsed < .seconds(20))
}
