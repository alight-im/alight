import KCore
import TarwinBoot
import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private struct FdtTestBytes: ByteSource {
  let bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

private func be32(_ value: UInt32) -> [UInt8] {
  [
    UInt8(truncatingIfNeeded: value >> 24), UInt8(truncatingIfNeeded: value >> 16),
    UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value),
  ]
}

private func blob32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
  UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
    | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
}

private func blob64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
  UInt64(blob32(bytes, offset)) << 32 | UInt64(blob32(bytes, offset + 4))
}

private func itemName(_ blob: [UInt8], _ item: FdtItem) -> String {
  String(decoding: blob[Int(item.nameAt)..<Int(item.nameAt + item.nameLength)], as: UTF8.self)
}

private func itemValue(_ blob: [UInt8], _ item: FdtItem) -> [UInt8] {
  Array(blob[Int(item.valueAt)..<Int(item.valueAt + item.valueLength)])
}

private func sampleTree() -> FdtNode {
  FdtNode(
    name: "",
    properties: [
      FdtProperty(name: "#address-cells", value: fdtCells([2])),
      FdtProperty(name: "#size-cells", value: fdtCells([2])),
      FdtProperty(name: "compatible", value: fdtString("tessera,tvmm")),
    ],
    children: [
      FdtNode(
        name: "memory@100000",
        properties: [
          FdtProperty(name: "device_type", value: fdtString("memory")),
          FdtProperty(
            name: "reg", value: fdtCells([0, 0x100000, 0, 0x100000])),
        ])
    ])
}

@Test func flattenedDeviceTreeHasExactHeaderReserveMapAndLayout() {
  let reservations = [
    FdtMemoryReservation(base: 0x200000, length: 0x3000),
    FdtMemoryReservation(base: 0x100000, length: 0x1000),
  ]
  guard let blob = flattenedDeviceTree(
    root: sampleTree(), memoryReservations: reservations, bootCpu: 3)
  else {
    Issue.record("valid device tree was rejected")
    return
  }
  #expect(blob32(blob, 0) == 0xd00d_feed)
  #expect(blob32(blob, 4) == UInt32(blob.count))
  #expect(blob32(blob, 16) == 40)
  #expect(blob32(blob, 20) == 17)
  #expect(blob32(blob, 24) == 16)
  #expect(blob32(blob, 28) == 3)
  let structureOffset = Int(blob32(blob, 8))
  let stringsOffset = Int(blob32(blob, 12))
  #expect(structureOffset == 40 + 3 * 16)
  #expect(stringsOffset == structureOffset + Int(blob32(blob, 36)))
  #expect(stringsOffset + Int(blob32(blob, 32)) == blob.count)
  #expect(blob64(blob, 40) == 0x100000)
  #expect(blob64(blob, 48) == 0x1000)
  #expect(blob64(blob, 56) == 0x200000)
  #expect(blob64(blob, 64) == 0x3000)
  #expect(blob64(blob, 72) == 0)
  #expect(blob64(blob, 80) == 0)
}

@Test func flattenedDeviceTreePassesTarwinBootParserAndPreservesItems() {
  guard let blob = flattenedDeviceTree(root: sampleTree()) else {
    Issue.record("valid device tree was rejected")
    return
  }
  let source = FdtTestBytes(bytes: blob)
  var cursor = openTree(source)
  #expect(!cursor.failed)

  let root = nextItem(source, c: &cursor)
  #expect(root.token == 1)
  #expect(root.nameLength == 0)
  let addressCells = nextItem(source, c: &cursor)
  #expect(addressCells.token == 3)
  #expect(itemName(blob, addressCells) == "#address-cells")
  #expect(itemValue(blob, addressCells) == be32(2))
  let sizeCells = nextItem(source, c: &cursor)
  #expect(itemName(blob, sizeCells) == "#size-cells")
  #expect(itemValue(blob, sizeCells) == be32(2))
  let compatible = nextItem(source, c: &cursor)
  #expect(itemName(blob, compatible) == "compatible")
  #expect(itemValue(blob, compatible) == fdtString("tessera,tvmm"))

  let memory = nextItem(source, c: &cursor)
  #expect(memory.token == 1)
  #expect(itemName(blob, memory) == "memory@100000")
  let deviceType = nextItem(source, c: &cursor)
  #expect(itemName(blob, deviceType) == "device_type")
  #expect(itemValue(blob, deviceType) == fdtString("memory"))
  let reg = nextItem(source, c: &cursor)
  #expect(itemName(blob, reg) == "reg")
  #expect(itemValue(blob, reg) == fdtCells([0, 0x100000, 0, 0x100000]))

  var ends = 0
  var final = nextItem(source, c: &cursor)
  while final.token != 9 && !cursor.failed {
    if final.token == 2 { ends += 1 }
    final = nextItem(source, c: &cursor)
  }
  #expect(final.token == 9)
  #expect(ends == 2)
  #expect(cursor.ended && !cursor.failed)
}

@Test func flattenedDeviceTreeDeduplicatesOnlyStringNamesNotValues() {
  let tree = FdtNode(
    name: "",
    children: [
      FdtNode(name: "a", properties: [FdtProperty(name: "compatible", value: fdtString("one"))]),
      FdtNode(name: "b", properties: [FdtProperty(name: "compatible", value: fdtString("two"))]),
    ])
  guard let blob = flattenedDeviceTree(root: tree) else {
    Issue.record("valid device tree was rejected")
    return
  }
  let strings = Array(blob[Int(blob32(blob, 12))...])
  #expect(strings == fdtString("compatible"))
}

@Test func flattenedDeviceTreeRejectsAmbiguousOrMalformedInput() {
  let duplicateProperty = FdtNode(
    name: "",
    properties: [
      FdtProperty(name: "reg", value: []), FdtProperty(name: "reg", value: [1]),
    ])
  #expect(flattenedDeviceTree(root: duplicateProperty) == nil)

  let duplicateChild = FdtNode(
    name: "", children: [FdtNode(name: "cpu@0"), FdtNode(name: "cpu@0")])
  #expect(flattenedDeviceTree(root: duplicateChild) == nil)

  let badName = FdtNode(name: "", children: [FdtNode(name: "bad/name")])
  #expect(flattenedDeviceTree(root: badName) == nil)

  #expect(
    flattenedDeviceTree(
      root: sampleTree(),
      memoryReservations: [
        FdtMemoryReservation(base: 0x1000, length: 0x2000),
        FdtMemoryReservation(base: 0x2000, length: 0x1000),
      ]) == nil)
}

private func fdtNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Encoding is linear in the input tree once, never in numeric addresses or
/// property values. Repeating the same finite machine description must remain
/// constant work after warm-up.
@Test func flattenedDeviceTreeEncodingCostDoesNotGrowAtScale() {
  let iterations = 2_000
  let batch = 200
  var times: [UInt64] = []
  var checksum = 0
  var start = fdtNanoseconds()
  for iteration in 0..<iterations {
    if let blob = flattenedDeviceTree(root: sampleTree(), bootCpu: UInt32(iteration & 1)) {
      checksum += blob.count
    }
    if (iteration + 1) % batch == 0 {
      let end = fdtNanoseconds()
      times.append(end - start)
      start = end
    }
  }
  #expect(checksum != 0)
  let halves = times.count / 2
  let early = times[..<halves].sorted()[halves / 2]
  let late = times[halves...].sorted()[halves / 2]
  print("fdt encoding batch times (ns per \(batch)): \(times)")
  #expect(late <= max(early * 2, 250_000))
}
