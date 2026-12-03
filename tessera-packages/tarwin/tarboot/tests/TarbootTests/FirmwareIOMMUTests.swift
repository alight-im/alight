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

@Test func firmwareIOMMUCoverageBenchmark() {
  // A large server: 64 segments, 64 remapping units, the match found last.
  let segments = (0..<64).map { UInt16($0) }
  let units = segments.reversed().map { drhd(all: true, segment: $0) }
  let large = dmar(units)
  let map = mcfg(segments)
  let clock = ContinuousClock()
  var covered = false
  let elapsed = clock.measure {
    for _ in 0..<100 { covered = dmarCoversAllDevices(dmar: large, mcfg: map) }
  }
  #expect(covered)
  print("DMAR coverage, 64 segments x 64 units, 100 passes: \(elapsed)")
}
