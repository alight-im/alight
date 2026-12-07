import KCore
import Testing

@testable import Tarboot

private struct Table: ByteSource {
  var bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

private func le(_ value: UInt64, _ count: Int) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: value >> UInt64(8 * $0)) }
}

/// An ACPI table: 36-byte header with a correct length and checksum.
private func table(_ signature: String, _ body: [UInt8]) -> Table {
  var bytes = Array(signature.utf8) + le(UInt64(36 + body.count), 4) + [1, 0]
  bytes += [UInt8](repeating: 0x20, count: 26) + body
  bytes[9] = 0 &- bytes.reduce(0, &+)
  return Table(bytes: bytes)
}

private func mcfg(_ segments: [UInt16]) -> Table {
  table("MCFG", [UInt8](repeating: 0, count: 8)
    + segments.flatMap { le(0xe000_0000, 8) + le(UInt64($0), 2) + [0, 255, 0, 0, 0, 0] })
}

private func drhd(all: Bool, segment: UInt16, base: UInt64 = 0xfed9_0000) -> [UInt8] {
  le(0, 2) + le(16, 2) + [all ? 1 : 0, 0] + le(UInt64(segment), 2) + le(base, 8)
}

private func dmar(_ units: [[UInt8]]) -> Table {
  table("DMAR", [46, 1] + [UInt8](repeating: 0, count: 10) + units.flatMap { $0 })
}

@Test func dmarCoverageNeedsAnIncludeAllUnitForEverySegment() {
  let rmrr: [UInt8] = le(1, 2) + le(24, 2) + [UInt8](repeating: 0, count: 20)
  #expect(dmarCoversAllDevices(dmar: dmar([drhd(all: true, segment: 0), rmrr]), mcfg: mcfg([0])))
  #expect(dmarCoversAllDevices(
    dmar: dmar([drhd(all: false, segment: 0), drhd(all: true, segment: 1), drhd(all: true, segment: 0)]),
    mcfg: mcfg([0, 1])))
  // A unit scoped to listed devices, a segment with no unit, a unit with no
  // registers, and no MCFG at all leave devices outside translation.
  #expect(!dmarCoversAllDevices(dmar: dmar([drhd(all: false, segment: 0)]), mcfg: mcfg([0])))
  #expect(!dmarCoversAllDevices(dmar: dmar([drhd(all: true, segment: 0)]), mcfg: mcfg([0, 1])))
  #expect(!dmarCoversAllDevices(
    dmar: dmar([drhd(all: true, segment: 0, base: 0)]), mcfg: mcfg([0])))
  #expect(!dmarCoversAllDevices(dmar: dmar([drhd(all: true, segment: 0)]), mcfg: mcfg([])))
  // Corruption anywhere is a refusal.
  var broken = dmar([drhd(all: true, segment: 0)])
  broken.bytes[50] ^= 1
  #expect(!dmarCoversAllDevices(dmar: broken, mcfg: mcfg([0])))
  let truncated = dmar([drhd(all: true, segment: 0), le(0, 2) + le(64, 2)])
  #expect(!dmarCoversAllDevices(dmar: truncated, mcfg: mcfg([0])))
}

private func ivhd(type: UInt8, segment: UInt16, entries: [UInt8]) -> [UInt8] {
  let header = type == 0x10 ? 24 : 40
  var block: [UInt8] = [type, 0] + le(UInt64(header + entries.count), 2) + le(2, 2) + le(0x40, 2)
  block += le(0xfeb8_0000, 8) + le(UInt64(segment), 2)
  block += [UInt8](repeating: 0, count: header - block.count)
  return block + entries
}

private func ivrs(_ blocks: [[UInt8]]) -> Table {
  table("IVRS", [UInt8](repeating: 0, count: 12) + blocks.flatMap { $0 })
}

@Test func ivrsCoverageNeedsAllDevicesOrTheWholeRange() {
  let all: [UInt8] = [1, 0, 0, 0]
  let wholeRange: [UInt8] = [3, 0, 0, 0, 4, 0xff, 0xff, 0]
  let partRange: [UInt8] = [3, 8, 0, 0, 4, 0xff, 0xff, 0]
  let special: [UInt8] = [72, 0, 0, 0, 0, 0xa0, 0, 1]
  #expect(ivrsCoversAllDevices(ivrs: ivrs([ivhd(type: 0x10, segment: 0, entries: all)]), mcfg: mcfg([0])))
  #expect(ivrsCoversAllDevices(
    ivrs: ivrs([ivhd(type: 0x11, segment: 0, entries: special + wholeRange)]), mcfg: mcfg([0])))
  #expect(!ivrsCoversAllDevices(
    ivrs: ivrs([ivhd(type: 0x11, segment: 0, entries: partRange)]), mcfg: mcfg([0])))
  #expect(!ivrsCoversAllDevices(
    ivrs: ivrs([ivhd(type: 0x10, segment: 0, entries: all)]), mcfg: mcfg([0, 3])))
  #expect(!ivrsCoversAllDevices(
    ivrs: ivrs([ivhd(type: 0x10, segment: 0, entries: [0x90, 0, 0, 0] + all)]), mcfg: mcfg([0])))
}

private func iortNode(type: UInt8, body: Int, maps: [(base: UInt32, count: UInt32, to: UInt32, single: Bool)])
  -> [UInt8]
{
  let first = 16 + body
  var node: [UInt8] = [type] + le(UInt64(first + 20 * maps.count), 2) + [0] + le(0, 4)
  node += le(UInt64(maps.count), 4) + le(UInt64(maps.isEmpty ? 0 : first), 4)
  node += [UInt8](repeating: 0, count: body)
  for map in maps {
    node += le(UInt64(map.base), 4) + le(UInt64(map.count), 4) + le(0, 4)
      + le(UInt64(map.to), 4) + le(map.single ? 1 : 0, 4)
  }
  return node
}

private func iort(_ nodes: [[UInt8]]) -> Table {
  table("IORT", le(UInt64(nodes.count), 4) + le(48, 4) + le(0, 4) + nodes.flatMap { $0 })
}

@Test func ivrsCoverageBenchmark() {
  // 1,024 segment groups, each satisfied by the final unit in table order.
  // Coverage must remain a single table pass plus one bitmap probe per MCFG
  // segment even when the segment inventory is large and adversarially
  // ordered.
  let segments = (0..<1024).map { UInt16($0) }
  let units = segments.reversed().map { ivhd(type: 0x10, segment: $0, entries: [1, 0, 0, 0]) }
  let large = ivrs(units)
  let map = mcfg(segments)
  let clock = ContinuousClock()
  var covered = false
  let elapsed = clock.measure {
    for _ in 0..<100 { covered = ivrsCoversAllDevices(ivrs: large, mcfg: map) }
  }
  #expect(covered)
  print("IVRS coverage, 1,024 segments x 1,024 units, 100 passes: \(elapsed)")
}

@Test func iortCoverageNeedsEveryDeviceBehindAnSMMU() {
  // Node offsets: ITS group at 48 (24 bytes), SMMUv3 at 72 (68 bytes), then devices at 140.
  let its = iortNode(type: 0, body: 8, maps: [])
  let smmu = iortNode(type: 4, body: 52, maps: [])
  func root(_ maps: [(base: UInt32, count: UInt32, to: UInt32, single: Bool)]) -> [UInt8] {
    iortNode(type: 2, body: 20, maps: maps)
  }
  let whole = root([(0, 0xffff, 72, false)])
  #expect(iortCoversAllDevices(iort: iort([its, smmu, whole])))
  #expect(iortCoversAllDevices(
    iort: iort([its, smmu, root([(0, 0xff, 72, false), (0x100, 0xfeff, 72, false)]),
      iortNode(type: 1, body: 44, maps: [(0, 0, 72, true)])])))
  // Serialization order is not part of coverage: the same two contiguous
  // ranges in reverse order still cover every requester exactly once as a
  // set. Overlapping ordered ranges are evidence too when their union is the
  // whole space.
  #expect(iortCoversAllDevices(
    iort: iort([its, smmu, root([(0x100, 0xfeff, 72, false), (0, 0xff, 72, false)])])))
  #expect(iortCoversAllDevices(
    iort: iort([its, smmu, root([(0, 0x8000, 72, false), (0x8000, 0x7fff, 72, false)])])))
  // IORT's Number of IDs is inclusive-end form (the number of IDs minus
  // one). One short at the top of the requester space leaves requester
  // 0xffff outside translation even though every lower ID is contiguously
  // covered; zero still covers requester zero, but never the whole space.
  #expect(!iortCoversAllDevices(iort: iort([its, smmu, root([(0, 0xfffe, 72, false)])])))
  #expect(!iortCoversAllDevices(iort: iort([its, smmu, root([(0, 0, 72, false)])])))
  // An SMMUv1/v2 node is not the mandatory SMMUv3 even when its mappings
  // cover the whole requester space. Move the root mapping to node type 3 at
  // the same offset: coverage must fail as a generation shortfall, not pass
  // as translation evidence.
  let oldSMMU = iortNode(type: 3, body: 52, maps: [])
  #expect(!iortCoversAllDevices(iort: iort([its, oldSMMU, whole])))
  // A hole in the requester IDs, a device wired straight to the ITS, a
  // device with no mapping, and a table with no devices are all refused.
  #expect(!iortCoversAllDevices(
    iort: iort([its, smmu, root([(0, 0xff, 72, false), (0x200, 0xfdff, 72, false)])])))
  #expect(!iortCoversAllDevices(iort: iort([its, smmu, root([(0, 0xffff, 48, false)])])))
  #expect(!iortCoversAllDevices(
    iort: iort([its, smmu, whole, iortNode(type: 1, body: 44, maps: [])])))
  #expect(!iortCoversAllDevices(iort: iort([its, smmu])))
  var broken = iort([its, smmu, whole])
  broken.bytes[40] = 44
  #expect(!iortCoversAllDevices(iort: broken))
}

/// A RIMT IOMMU node: a platform device, or a PCIe function at `function`.
private func rimtIOMMU(id: UInt16, function: (segment: UInt16, bdf: UInt16)? = nil) -> [UInt8] {
  var node: [UInt8] = [0, 1] + le(40, 2) + le(0, 2) + le(UInt64(id), 2)
  node += Array("RSCV0004".utf8) + le(function == nil ? 0x0301_0000 : 0, 8)
  node += le(function == nil ? 0 : 1, 4) + le(0, 4)
  node += le(UInt64(function?.segment ?? 0), 2) + le(UInt64(function?.bdf ?? 0), 2)
  return node + le(0, 2) + le(40, 2)
}

/// Evaluate RIMT coverage with exactly the caller-pinned node-index scratch
/// production admission uses. The table itself decides the scratch capacity;
/// malformed tables simply fail closed.
private func rimtCovers<R: ByteSource, M: ByteSource>(rimt: R, mcfg: M) -> Bool {
  guard let count = rimtNodeIndexCapacity(rimt) else { return false }
  var entries = [RIMTNodeIndexEntry](
    repeating: RIMTNodeIndexEntry(offset: 0, type: 0, size: 0, functionSegment: 0, functionID: 0),
    count: count)
  return entries.withUnsafeMutableBufferPointer {
    rimtCoversAllDevices(rimt: rimt, mcfg: mcfg, nodeIndexEntries: $0)
  }
}


/// A byte source that counts validation reads without changing bytes.
private final class CountingTable: ByteSource {
  let table: Table
  private(set) var reads = 0
  init(_ table: Table) { self.table = table }
  func byteCount() -> UInt64 { table.byteCount() }
  func byteAt(_ offset: UInt64) -> UInt8 {
    reads += 1
    return table.byteAt(offset)
  }
}

private typealias RimtMap = (base: UInt32, count: UInt32, to: UInt32)

private func rimtMaps(_ maps: [RimtMap]) -> [UInt8] {
  var bytes: [UInt8] = []
  for map in maps {
    bytes += le(UInt64(map.base), 4)
    bytes += le(UInt64(map.count), 4)
    bytes += le(UInt64(map.base), 4)
    bytes += le(UInt64(map.to), 4)
    bytes += le(0, 4)
  }
  return bytes
}

private func rimtRoot(id: UInt16, segment: UInt16, maps: [RimtMap]) -> [UInt8] {
  [1, 1] + le(UInt64(20 + 20 * maps.count), 2) + le(0, 2) + le(UInt64(id), 2) + le(0, 4)
    + le(0, 2) + le(UInt64(segment), 2) + le(20, 2) + le(UInt64(maps.count), 2) + rimtMaps(maps)
}

private func rimtPlatform(id: UInt16, maps: [RimtMap]) -> [UInt8] {
  let name = Array("\\_SB.DEV0".utf8) + [0, 0, 0]
  return [2, 1] + le(UInt64(12 + name.count + 20 * maps.count), 2) + le(0, 2) + le(UInt64(id), 2)
    + le(UInt64(12 + name.count), 2) + le(UInt64(maps.count), 2) + name + rimtMaps(maps)
}

private func rimt(_ nodes: [[UInt8]]) -> Table {
  table("RIMT", le(UInt64(nodes.count), 4) + le(48, 4) + le(0, 4) + nodes.flatMap { $0 })
}

@Test func rimtCoverageNeedsEveryDeviceBehindAnIOMMU() {
  let unit = rimtIOMMU(id: 0)
  func root(_ maps: [RimtMap], segment: UInt16 = 0) -> [UInt8] {
    rimtRoot(id: 1, segment: segment, maps: maps)
  }
  let whole = root([(0, 0x1_0000, 48)])
  #expect(rimtCovers(rimt: rimt([unit, whole]), mcfg: mcfg([0])))
  #expect(rimtCovers(
    rimt: rimt([unit, root([(0, 0x100, 48), (0x100, 0xff00, 48)]),
      rimtPlatform(id: 2, maps: [(0, 1, 48)])]),
    mcfg: mcfg([0])))
  // As with IORT, serialization order is not coverage. Reverse order and
  // overlaps describe the same requester set and must not become holes.
  #expect(rimtCovers(
    rimt: rimt([unit, root([(0x100, 0xff00, 48), (0, 0x100, 48)])]), mcfg: mcfg([0])))
  #expect(rimtCovers(
    rimt: rimt([unit, root([(0, 0x9000, 48), (0x8000, 0x8000, 48)])]), mcfg: mcfg([0])))
  // An IOMMU that is a PCIe function is the one requester ID its own
  // mappings may leave out, and only in its own segment.
  let onBus = rimtIOMMU(id: 0, function: (0, 0x0008))
  let around = root([(0, 8, 48), (9, 0xfff7, 48)])
  #expect(rimtCovers(rimt: rimt([onBus, around]), mcfg: mcfg([0])))
  #expect(!rimtCovers(rimt: rimt([unit, around]), mcfg: mcfg([0])))
  #expect(!rimtCovers(
    rimt: rimt([rimtIOMMU(id: 0, function: (1, 0x0008)), around]), mcfg: mcfg([0])))
  // A count is a count: one ID short at the top, a hole, a mapping to a node
  // that is not an IOMMU, a device with no mapping, no device at all and a
  // segment without a root complex node all leave a device untranslated.
  #expect(!rimtCovers(rimt: rimt([unit, root([(0, 0xffff, 48)])]), mcfg: mcfg([0])))
  #expect(!rimtCovers(
    rimt: rimt([unit, root([(0, 0x100, 48), (0x200, 0xfe00, 48)])]), mcfg: mcfg([0])))
  #expect(!rimtCovers(rimt: rimt([unit, root([(0, 0x1_0000, 88)])]), mcfg: mcfg([0])))
  #expect(!rimtCovers(rimt: rimt([unit, root([(0, 0x1_0000, 0)])]), mcfg: mcfg([0])))
  #expect(!rimtCovers(rimt: rimt([unit, root([(0, 0x1_0000, 50)])]), mcfg: mcfg([0])))
  #expect(!rimtCovers(
    rimt: rimt([unit, whole, rimtPlatform(id: 2, maps: [])]), mcfg: mcfg([0])))
  #expect(!rimtCovers(rimt: rimt([unit]), mcfg: mcfg([0])))
  #expect(!rimtCovers(rimt: rimt([unit, whole]), mcfg: mcfg([0, 1])))
  #expect(!rimtCovers(rimt: rimt([unit, whole]), mcfg: mcfg([])))
  var broken = rimt([unit, whole])
  broken.bytes[60] ^= 1
  #expect(!rimtCovers(rimt: broken, mcfg: mcfg([0])))
  // A node count that runs past the table is not a table.
  var long = rimt([unit, whole])
  long.bytes[36] = 3
  long.bytes[9] = 0
  long.bytes[9] = 0 &- long.bytes.reduce(0, &+)
  #expect(!rimtCovers(rimt: long, mcfg: mcfg([0])))
}


@Test func rimtTargetValidationUsesIndexedNodeBoundariesAndExactScratch() {
  // Four IOMMUs make alternating target references. Every reference is to an
  // exact node boundary, so coverage is independent of how often adjacent
  // mappings switch targets.
  let units = (0..<4).map { rimtIOMMU(id: UInt16($0)) }
  var maps: [RimtMap] = []
  for index in 0..<16 {
    let base = UInt32(index) * 0x1000
    let to = UInt32(48 + 40 * (index % 4))
    maps.append((base: base, count: 0x1000, to: to))
  }
  let root = rimtRoot(id: 8, segment: 0, maps: maps)
  let evidence = rimt(units + [root])
  #expect(rimtCovers(rimt: evidence, mcfg: mcfg([0])))

  // Target 50 lies inside the first IOMMU node rather than on any node
  // boundary. Byte-level type probing must not turn it into an IOMMU.
  let interior = rimt(units + [rimtRoot(id: 8, segment: 0, maps: [(0, 0x1_0000, 50)])])
  #expect(!rimtCovers(rimt: interior, mcfg: mcfg([0])))

  // Scratch is exact evidence memory: one entry short is refusal, not a
  // silently partial index.
  guard let capacity = rimtNodeIndexCapacity(evidence) else {
    Issue.record("well-formed RIMT evidence has no index capacity")
    return
  }
  var short = [RIMTNodeIndexEntry](
    repeating: RIMTNodeIndexEntry(offset: 0, type: 0, size: 0, functionSegment: 0, functionID: 0),
    count: capacity - 1)
  let refused = short.withUnsafeMutableBufferPointer {
    rimtCoversAllDevices(rimt: evidence, mcfg: mcfg([0]), nodeIndexEntries: $0)
  }
  #expect(!refused)
}

@Test func rimtValidationByteReadsScaleWithTableSize() {
  func evidence(_ segments: Int) -> (rimt: Table, mcfg: Table) {
    let units = (0..<segments).map { rimtIOMMU(id: UInt16($0)) }
    var roots: [[UInt8]] = []
    for segment in 0..<segments {
      var maps: [RimtMap] = []
      for index in 0..<16 {
        let base = UInt32(index) * 0x1000
        let to = UInt32(48 + 40 * segment)
        maps.append((base: base, count: 0x1000, to: to))
      }
      roots.append(rimtRoot(id: UInt16(64 + segment), segment: UInt16(segment), maps: maps))
    }
    return (rimt(units + roots), mcfg((0..<segments).map { UInt16($0) }))
  }
  func reads(for segments: Int) -> Int {
    let input = evidence(segments)
    let rimt = CountingTable(input.rimt)
    #expect(rimtCovers(rimt: rimt, mcfg: input.mcfg))
    return rimt.reads
  }
  let small = reads(for: 16)
  let large = reads(for: 32)
  // Doubling the evidence may carry a small fixed-table overhead, but not the
  // quadratic growth of rescanning the node array for each mapping target.
  #expect(large * 2 < small * 5)
}

@Test func iortCoverageBenchmark() {
  // 64 PCI root complexes, each split into sixteen contiguous requester
  // ranges behind one SMMUv3 and serialized in reverse order so the exact
  // unordered-coverage path is the measured one. Unlike VT-d or RIMT this
  // table evaluates no per-segment remapping-unit search, so the pass should
  // stay linear in the evidence firmware publishes.
  let smmu = iortNode(type: 4, body: 52, maps: [])
  var roots: [[UInt8]] = []
  for _ in 0..<64 {
    var maps: [(base: UInt32, count: UInt32, to: UInt32, single: Bool)] = []
    for index in 0..<16 {
      let base = UInt32(15 - index) * 0x1000
      maps.append((base: base, count: 0xfff, to: 48, single: false))
    }
    roots.append(iortNode(type: 2, body: 20, maps: maps))
  }
  let large = iort([smmu] + roots)
  let clock = ContinuousClock()
  var covered = false
  let elapsed = clock.measure {
    for _ in 0..<100 { covered = iortCoversAllDevices(iort: large) }
  }
  #expect(covered)
  print("IORT coverage, 64 roots x 16 mappings, 100 passes: \(elapsed)")
}

@Test func rimtCoverageBenchmark() {
  // 64 segments, each with its own IOMMU and a root complex of 16 mappings.
  let segments = (0..<64).map { UInt16($0) }
  let units = segments.map { rimtIOMMU(id: $0) }
  var roots: [[UInt8]] = []
  for segment in segments {
    var maps: [RimtMap] = []
    for index in 0..<16 {
      let base = UInt32(index) * 0x1000
      let to = 48 + 40 * UInt32(segment)
      maps.append((base: base, count: 0x1000, to: to))
    }
    roots.append(rimtRoot(id: 64 + segment, segment: segment, maps: maps))
  }
  let large = rimt(units + roots)
  let map = mcfg(segments)
  let clock = ContinuousClock()
  var covered = false
  let elapsed = clock.measure {
    for _ in 0..<100 { covered = rimtCovers(rimt: large, mcfg: map) }
  }
  #expect(covered)
  print("RIMT coverage, 64 segments x 16 mappings, 100 passes: \(elapsed)")
}

/// Exercise firmware-table integration with the exact scratch contract a
/// boot loader provides through its arena.
private func integratedFirmwareIOMMUCoverage(
  _ locations: FirmwareTableLocations, in map: UnsafeBufferPointer<FirmwareRegion>
) -> Bool {
  let count = max(1, firmwareRIMTNodeIndexCapacity(locations, in: map) ?? 0)
  var entries = [RIMTNodeIndexEntry](
    repeating: RIMTNodeIndexEntry(offset: 0, type: 0, size: 0, functionSegment: 0, functionID: 0),
    count: count)
  return entries.withUnsafeMutableBufferPointer {
    firmwareIOMMUCoversAllDevices(locations, in: map, rimtNodeIndex: $0)
  }
}

/// RSDP and XSDT in front of `tables`, all in one buffer firmware would
/// report as ACPI reclaim memory; `body` gets the verdict's inputs.
private func withFirmwareTables(
  _ tables: [Table], _ body: (FirmwareTableLocations, UnsafeBufferPointer<FirmwareRegion>) -> Void
) {
  let xsdtSize = 36 + 8 * tables.count
  var storage = [UInt8](repeating: 0, count: 36 + xsdtSize) + tables.flatMap { $0.bytes }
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
    put(base + 36, at: 24, size: 8)
    seal(0, length: 20, checksum: 8)
    seal(0, length: 36, checksum: 32)
    for (i, byte) in "XSDT".utf8.enumerated() { bytes[36 + i] = byte }
    put(UInt64(xsdtSize), at: 40, size: 4)
    var at = 36 + xsdtSize
    for (index, table) in tables.enumerated() {
      put(base + UInt64(at), at: 72 + 8 * index, size: 8)
      at += table.bytes.count
    }
    seal(36, length: xsdtSize, checksum: 9)
    let regions = [FirmwareRegion(base: base, length: UInt64(bytes.count), type: 9, attributes: 0)]
    regions.withUnsafeBufferPointer {
      body(FirmwareTableLocations(rsdp: base, deviceTree: 0, finalEvents: 0), $0)
    }
  }
}

@Test func firmwareCoverageNeedsExactlyOneRemappingTableThatCoversEverything() {
  let its = iortNode(type: 0, body: 8, maps: [])
  let smmu = iortNode(type: 4, body: 52, maps: [])
  let arm = iort([its, smmu, iortNode(type: 2, body: 20, maps: [(0, 0xffff, 72, false)])])
  let oldArm = iort([its, iortNode(type: 3, body: 52, maps: []),
    iortNode(type: 2, body: 20, maps: [(0, 0xffff, 72, false)])])
  let intel = dmar([drhd(all: true, segment: 0)])
  let other = table("TEST", [1, 2, 3, 4])
  func covered(_ tables: [Table]) -> Bool {
    var verdict = false
    withFirmwareTables(tables) { verdict = integratedFirmwareIOMMUCoverage($0, in: $1) }
    return verdict
  }
  #expect(covered([other, arm]))
  #expect(!covered([other, oldArm]))
  #expect(covered([intel, other, mcfg([0])]))
  let riscv = rimt([rimtIOMMU(id: 0), rimtRoot(id: 1, segment: 0, maps: [(0, 0x1_0000, 48)])])
  #expect(covered([riscv, mcfg([0])]))
  #expect(!covered([riscv]))
  #expect(!covered([riscv, mcfg([0]), arm]))
  // No remapping table, VT-d without MCFG, a unit that misses a segment, two
  // kinds of remapping table at once, and a duplicate table are not coverage.
  #expect(!covered([other]))
  #expect(!covered([intel]))
  #expect(!covered([intel, mcfg([0, 1])]))
  #expect(!covered([intel, mcfg([0]), arm]))
  #expect(!covered([arm, arm]))
  withFirmwareTables([arm]) { locations, _ in
    // Tables outside every region firmware reported are not read.
    let nothing: [FirmwareRegion] = []
    nothing.withUnsafeBufferPointer {
      #expect(!integratedFirmwareIOMMUCoverage(locations, in: $0))
    }
  }
}

@Test func firmwareIOMMUCoverageBenchmark() {
  // A large server: 1,024 segments, 1,024 remapping units, the matches
  // ordered opposite the MCFG segment inventory. The fixed segment bitmap
  // keeps this one table pass rather than a quadratic nested scan.
  let segments = (0..<1024).map { UInt16($0) }
  let units = segments.reversed().map { drhd(all: true, segment: $0) }
  let large = dmar(units)
  let map = mcfg(segments)
  let clock = ContinuousClock()
  var covered = false
  let elapsed = clock.measure {
    for _ in 0..<100 { covered = dmarCoversAllDevices(dmar: large, mcfg: map) }
  }
  #expect(covered)
  print("DMAR coverage, 1,024 segments x 1,024 units, 100 passes: \(elapsed)")
}
