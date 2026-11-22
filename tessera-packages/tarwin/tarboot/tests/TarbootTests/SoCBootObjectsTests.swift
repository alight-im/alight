import KCore
import TarwinBoot
import Testing

@testable import Tarboot

private struct Tree: ByteSource {
  var bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

/// A minimal flattened-tree writer for these tests.
private struct TreeWriter {
  var structure: [UInt8] = []
  var strings: [UInt8] = []
  var offsets: [String: UInt32] = [:]

  static func put32(_ value: UInt32, _ bytes: inout [UInt8]) {
    for shift in stride(from: 24, through: 0, by: -8) { bytes.append(UInt8((value >> shift) & 255)) }
  }
  static func words(_ values: [UInt64]) -> [UInt8] {
    var bytes: [UInt8] = []
    for value in values {
      put32(UInt32(value >> 32), &bytes)
      put32(UInt32(value & 0xffff_ffff), &bytes)
    }
    return bytes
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
  mutating func finish() -> Tree {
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
    return Tree(bytes: bytes)
  }
}

private func chosenTree(_ properties: [(String, [UInt8])], chosenNodes: Int = 1) -> Tree {
  var writer = TreeWriter()
  writer.begin("")
  writer.cells("#address-cells", [2])
  writer.cells("#size-cells", [2])
  for _ in 0..<chosenNodes {
    writer.begin("chosen")
    for (name, value) in properties { writer.property(name, value) }
    writer.end()
  }
  writer.end()
  return writer.finish()
}

private let slotA: [UInt64] = [0x4800_0000, 0x12345, 0x4900_0000, 0x1400]
private let slotB: [UInt64] = [0x4a00_0000, 0x22222, 0x4b00_0000, 0x1400]
private let recovery: [UInt64] = [0x4c00_0000, 0x33333, 0x4d00_0000, 0x1400]

@Test func soCBootObjectsNameExactlyWhatTheChainLoaded() {
  let tree = chosenTree([
    ("bootargs", Array("quiet\0".utf8)),
    ("tarwin,boot-set-a", TreeWriter.words(slotA)),
    ("tarwin,boot-set-recovery", TreeWriter.words(recovery)),
  ])
  let objects = socBootObjects(tree)
  #expect(objects?.a == SoCBootObject(
    archive: SoCMemorySpan(base: slotA[0], length: slotA[1]),
    signature: SoCMemorySpan(base: slotA[2], length: slotA[3])))
  #expect(objects?.b == nil)
  #expect(objects?.recovery?.archive.base == recovery[0])
  // A tree with no Tarwin properties, or no /chosen at all, names nothing.
  #expect(socBootObjects(chosenTree([])) == SoCBootObjects())
  #expect(socBootObjects(chosenTree([], chosenNodes: 0)) == SoCBootObjects())
}

@Test func soCBootObjectFollowsProtectedSelection() {
  let objects = socBootObjects(chosenTree([
    ("tarwin,boot-set-a", TreeWriter.words(slotA)),
    ("tarwin,boot-set-b", TreeWriter.words(slotB)),
    ("tarwin,boot-set-recovery", TreeWriter.words(recovery)),
  ]))!
  #expect(socBootObject(objects, for: .slot(.a)) == objects.a)
  #expect(socBootObject(objects, for: .slot(.b)) == objects.b)
  #expect(socBootObject(objects, for: .recovery) == objects.recovery)
  #expect(socBootObject(objects, for: .persistenceUncertain) == nil)
  // A slot the chain did not load is not replaced by another one.
  var onlyA = SoCBootObjects()
  onlyA.a = objects.a
  #expect(socBootObject(onlyA, for: .slot(.b)) == nil)
  #expect(socBootObject(onlyA, for: .recovery) == nil)
}

@Test func soCBootObjectsRefuseAnAmbiguousOrMalformedInventory() {
  func refused(_ properties: [(String, [UInt8])], chosenNodes: Int = 1) -> Bool {
    socBootObjects(chosenTree(properties, chosenNodes: chosenNodes)) == nil
  }
  let a = TreeWriter.words(slotA)
  // Repeated property, repeated node, wrong size.
  #expect(refused([("tarwin,boot-set-a", a), ("tarwin,boot-set-a", a)]))
  #expect(refused([("tarwin,boot-set-a", a)], chosenNodes: 2))
  #expect(refused([("tarwin,boot-set-a", Array(a.dropLast(8)))]))
  #expect(refused([("tarwin,boot-set-a", a + [0, 0, 0, 0])]))
  // Empty, wrapping and unaligned extents.
  #expect(refused([("tarwin,boot-set-a", TreeWriter.words([slotA[0], 0, slotA[2], slotA[3]]))]))
  #expect(refused([("tarwin,boot-set-a", TreeWriter.words([slotA[0], slotA[1], slotA[2], 0]))]))
  #expect(refused([
    ("tarwin,boot-set-a", TreeWriter.words([UInt64.max - 4095, 0x2000, slotA[2], slotA[3]]))
  ]))
  #expect(refused([
    ("tarwin,boot-set-a", TreeWriter.words([slotA[0] + 8, slotA[1], slotA[2], slotA[3]]))
  ]))
  // A signature inside its archive, and two objects sharing bytes.
  #expect(refused([
    ("tarwin,boot-set-a", TreeWriter.words([slotA[0], slotA[1], slotA[0] + 0x100, 0x10]))
  ]))
  #expect(refused([
    ("tarwin,boot-set-a", a),
    ("tarwin,boot-set-b", TreeWriter.words([slotA[0] + 0x1000, 0x100, slotB[2], slotB[3]])),
  ]))
  // A damaged tree names nothing, even when the property was already read.
  var damaged = chosenTree([("tarwin,boot-set-a", a)])
  damaged.bytes[39] ^= 0x04  // structure size no longer matches
  #expect(socBootObjects(damaged) == nil)
}

private func deviceTree(_ devices: [(name: String, compatible: String, status: String?, reg: [UInt64])],
  addressCells: UInt32 = 2, sizeCells: UInt32 = 2) -> Tree {
  var writer = TreeWriter()
  writer.begin("")
  writer.cells("#address-cells", [addressCells])
  writer.cells("#size-cells", [sizeCells])
  for device in devices {
    writer.begin(device.name)
    writer.property("compatible", Array(device.compatible.utf8))
    if let status = device.status { writer.property("status", Array((status + "\0").utf8)) }
    writer.property("reg", TreeWriter.words(device.reg))
    writer.end()
  }
  writer.end()
  return writer.finish()
}

@Test func soCDeviceWindowIsTheSingleEnabledMatchingDevice() {
  let tpm = "tcg,tpm-tis-mmio\0"
  let tree = deviceTree([
    ("pl011@9000000", "arm,pl011\0arm,primecell\0", nil, [0x900_0000, 0x1000]),
    ("tpm@c000000", tpm, "okay", [0xc00_0000, 0x5000]),
  ])
  #expect(socDeviceWindow(tree, compatible: "tcg,tpm-tis-mmio")
    == SoCMemorySpan(base: 0xc00_0000, length: 0x5000))
  // A later entry of the compatible list matches; a prefix does not.
  #expect(socDeviceWindow(tree, compatible: "arm,primecell")
    == SoCMemorySpan(base: 0x900_0000, length: 0x1000))
  #expect(socDeviceWindow(tree, compatible: "arm,pl01") == nil)
  #expect(socDeviceWindow(tree, compatible: "arm,sbsa-uart") == nil)
}

@Test func soCDeviceWindowNeverGuesses() {
  let tpm = "tcg,tpm-tis-mmio\0"
  // Two candidates, a disabled device, an empty window, other cell geometry.
  #expect(socDeviceWindow(deviceTree([
    ("tpm@c000000", tpm, nil, [0xc00_0000, 0x5000]),
    ("tpm@d000000", tpm, nil, [0xd00_0000, 0x5000]),
  ]), compatible: "tcg,tpm-tis-mmio") == nil)
  #expect(socDeviceWindow(deviceTree([
    ("tpm@c000000", tpm, "disabled", [0xc00_0000, 0x5000])
  ]), compatible: "tcg,tpm-tis-mmio") == nil)
  #expect(socDeviceWindow(deviceTree([
    ("tpm@c000000", tpm, nil, [0xc00_0000, 0])
  ]), compatible: "tcg,tpm-tis-mmio") == nil)
  #expect(socDeviceWindow(deviceTree([
    ("tpm@c000000", tpm, nil, [0xc00_0000, 0x5000])
  ], addressCells: 1, sizeCells: 1), compatible: "tcg,tpm-tis-mmio") == nil)
  // A disabled duplicate does not hide the enabled device.
  #expect(socDeviceWindow(deviceTree([
    ("tpm@c000000", tpm, "disabled", [0xc00_0000, 0x5000]),
    ("tpm@d000000", tpm, "okay", [0xd00_0000, 0x5000]),
  ]), compatible: "tcg,tpm-tis-mmio") == SoCMemorySpan(base: 0xd00_0000, length: 0x5000))
}

@Test func soCBootObjectScanBenchmark() {
  // The scan is one pass over the tree: time grows with the tree, not with
  // anything else. A tree with thousands of unrelated nodes still answers.
  var writer = TreeWriter()
  writer.begin("")
  writer.cells("#address-cells", [2])
  writer.cells("#size-cells", [2])
  for index in 0..<4000 {
    writer.begin("device@\(index)")
    writer.property("compatible", Array("vendor,thing\0".utf8))
    writer.property("reg", TreeWriter.words([UInt64(index) << 16, 0x1000]))
    writer.end()
  }
  writer.begin("chosen")
  writer.property("tarwin,boot-set-b", TreeWriter.words(slotB))
  writer.end()
  writer.end()
  let tree = writer.finish()
  let clock = ContinuousClock()
  var found = 0
  let elapsed = clock.measure {
    for _ in 0..<20 where socBootObjects(tree)?.b != nil { found += 1 }
  }
  #expect(found == 20)
  #expect(elapsed < .seconds(20))
}
