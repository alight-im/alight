import KCore
import TarwinBoot
import Testing

@testable import Tarboot

private struct TestBytes: ByteSource {
  var bytes: [UInt8]

  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

private struct FdtBuilder {
  var structure: [UInt8] = []
  var strings: [UInt8] = []
  var offsets: [String: UInt32] = [:]

  static func append32(_ value: UInt32, to bytes: inout [UInt8]) {
    bytes.append(UInt8(value >> 24))
    bytes.append(UInt8((value >> 16) & 255))
    bytes.append(UInt8((value >> 8) & 255))
    bytes.append(UInt8(value & 255))
  }

  static func append64(_ value: UInt64, to bytes: inout [UInt8]) {
    append32(UInt32(value >> 32), to: &bytes)
    append32(UInt32(value & 0xffff_ffff), to: &bytes)
  }

  static func pad4(_ bytes: inout [UInt8]) {
    while bytes.count & 3 != 0 { bytes.append(0) }
  }

  mutating func stringOffset(_ name: String) -> UInt32 {
    if let offset = offsets[name] { return offset }
    let offset = UInt32(strings.count)
    strings.append(contentsOf: name.utf8)
    strings.append(0)
    offsets[name] = offset
    return offset
  }

  mutating func beginNode(_ name: String) {
    Self.append32(1, to: &structure)
    structure.append(contentsOf: name.utf8)
    structure.append(0)
    Self.pad4(&structure)
  }

  mutating func endNode() {
    Self.append32(2, to: &structure)
  }

  mutating func property(_ name: String, value: [UInt8]) {
    let nameOffset = stringOffset(name)
    Self.append32(3, to: &structure)
    Self.append32(UInt32(value.count), to: &structure)
    Self.append32(nameOffset, to: &structure)
    structure.append(contentsOf: value)
    Self.pad4(&structure)
  }

  mutating func property32(_ name: String, values: [UInt32]) {
    var value: [UInt8] = []
    for word in values { Self.append32(word, to: &value) }
    property(name, value: value)
  }

  mutating func finish(reserveMap customReserveMap: [UInt8]? = nil) -> [UInt8] {
    Self.append32(9, to: &structure)
    var bytes: [UInt8] = []
    let reserveBytes = customReserveMap ?? [UInt8](repeating: 0, count: 16)
    let structureOffset = 40 + reserveBytes.count
    let stringsOffset = structureOffset + structure.count
    Self.append32(0xd00d_feed, to: &bytes)
    Self.append32(UInt32(stringsOffset + strings.count), to: &bytes)
    Self.append32(UInt32(structureOffset), to: &bytes)
    Self.append32(UInt32(stringsOffset), to: &bytes)
    Self.append32(40, to: &bytes)
    Self.append32(17, to: &bytes)
    Self.append32(16, to: &bytes)
    Self.append32(0, to: &bytes)
    Self.append32(UInt32(strings.count), to: &bytes)
    Self.append32(UInt32(structure.count), to: &bytes)
    bytes.append(contentsOf: reserveBytes)
    bytes.append(contentsOf: structure)
    bytes.append(contentsOf: strings)
    return bytes
  }
}

private func fixtureTree(
  memoryBase: UInt32, memoryLength: UInt32, reserveBase: UInt32, reserveLength: UInt32,
  reserveMap: [UInt8]? = nil
) -> [UInt8] {
  var tree = FdtBuilder()
  tree.beginNode("")
  tree.property32("#address-cells", values: [1])
  tree.property32("#size-cells", values: [1])
  tree.beginNode("memory@40000000")
  tree.property("device_type", value: Array("memory\0".utf8))
  tree.property32("reg", values: [memoryBase, memoryLength])
  tree.endNode()
  tree.beginNode("reserved-memory")
  tree.property32("#address-cells", values: [1])
  tree.property32("#size-cells", values: [1])
  tree.property("ranges", value: [])
  tree.beginNode("carve@40040010")
  tree.property32("reg", values: [reserveBase, reserveLength])
  tree.endNode()
  tree.endNode()
  tree.endNode()
  return tree.finish(reserveMap: reserveMap)
}

private func word(_ bytes: [UInt8], at offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 { value |= UInt64(bytes[offset + index]) << UInt64(index * 8) }
  return value
}

private func entry(_ bytes: [UInt8], at index: Int) -> (base: UInt64, length: UInt64, kind: UInt32) {
  let offset = index * 32
  return (
    word(bytes, at: offset), word(bytes, at: offset + 8),
    UInt32(word(bytes, at: offset + 16) & 0xffff_ffff)
  )
}

private func composeFixture(
  tree: TestBytes,
  treeBase: UInt64,
  bootSet: SoCMemorySpan,
  bootInformation: SoCMemorySpan,
  cuts: Int,
  banks: inout [SoCMemorySpan],
  reservations: inout [SoCMemorySpan],
  output: inout [UInt8]
) -> Int? {
  var cutWords = [UInt64](repeating: 0, count: cuts)
  return banks.withUnsafeMutableBufferPointer { bankBuffer in
    reservations.withUnsafeMutableBufferPointer { reservationBuffer in
      cutWords.withUnsafeMutableBufferPointer { cutBuffer in
        output.withUnsafeMutableBytes { outputBuffer in
          writeSoCMemoryMap(
            deviceTree: tree,
            deviceTreePhysicalBase: treeBase,
            bootSet: bootSet,
            bootInformation: bootInformation,
            pageSize: 4096,
            banks: bankBuffer,
            reservations: reservationBuffer,
            cuts: cutBuffer,
            output: outputBuffer)
        }
      }
    }
  }
}

@Test func soCRawPayloadMapCarvesReservationsAndSpecialExtents() {
  let p: UInt64 = 4096
  let base: UInt64 = 0x4000_0000
  let treeBytes = fixtureTree(
    memoryBase: UInt32(base), memoryLength: 0x10_0000,
    reserveBase: UInt32(base + 0x4_0010), reserveLength: 0x20)
  let tree = TestBytes(bytes: treeBytes)
  let treeBase = base + 0x3_0010
  let bootSet = SoCMemorySpan(base: base + 0x1_0000, length: 2 * p)
  let handoff = SoCMemorySpan(base: base + 0x2_0000, length: 2 * p)
  var banks = [SoCMemorySpan](repeating: SoCMemorySpan(base: 0, length: 0), count: 4)
  var reservations = [SoCMemorySpan](repeating: SoCMemorySpan(base: 0, length: 0), count: 4)
  var output = [UInt8](repeating: 0xaa, count: 320)
  let count = composeFixture(
    tree: tree, treeBase: treeBase, bootSet: bootSet, bootInformation: handoff,
    cuts: 10, banks: &banks, reservations: &reservations, output: &output)
  #expect(count == 9)
  #expect(output[288...].allSatisfy { $0 == 0xaa })
  let expected: [(UInt64, UInt64, UInt32)] = [
    (0, 0x1_0000, 0),
    (0x1_0000, 0x2000, 7),
    (0x1_2000, 0xe000, 0),
    (0x2_0000, 0x2000, 8),
    (0x2_2000, 0xe000, 0),
    (0x3_0000, 0x1000, 1),
    (0x3_1000, 0xf000, 0),
    (0x4_0000, 0x1000, 1),
    (0x4_1000, 0xb_f000, 0),
  ]
  for (index, want) in expected.enumerated() {
    let got = entry(output, at: index)
    #expect(got.base == base + want.0)
    #expect(got.length == want.1)
    #expect(got.kind == want.2)
  }
}

@Test func soCMemoryMapRejectsAmbiguousInputBeforeWriting() {
  let p: UInt64 = 4096
  let base: UInt64 = 0x4000_0000
  let bank = [SoCMemorySpan(base: base, length: 0x10_0000)]
  let noReservations = [SoCMemorySpan]()
  let tree = SoCMemorySpan(base: base + 0x3000, length: 0x100)
  let bootSet = SoCMemorySpan(base: base + 0x1000, length: p)
  let handoff = SoCMemorySpan(base: base + 0x2000, length: p)
  var cuts = [UInt64](repeating: 0, count: 10)
  var output = [UInt8](repeating: 0xaa, count: 288)

  func compose(
    banks: [SoCMemorySpan], reservations: [SoCMemorySpan], deviceTree: SoCMemorySpan,
    bootSet: SoCMemorySpan, handoff: SoCMemorySpan
  ) -> Int? {
    banks.withUnsafeBufferPointer { bankBuffer in
      reservations.withUnsafeBufferPointer { reservationBuffer in
        cuts.withUnsafeMutableBufferPointer { cutBuffer in
          output.withUnsafeMutableBytes { outputBuffer in
            writeSoCMemoryMap(
              memoryBanks: bankBuffer,
              reservations: reservationBuffer,
              deviceTree: deviceTree,
              bootSet: bootSet,
              bootInformation: handoff,
              pageSize: p,
              cuts: cutBuffer,
              output: outputBuffer)
          }
        }
      }
    }
  }

  #expect(compose(
    banks: bank, reservations: noReservations, deviceTree: tree, bootSet: bootSet,
    handoff: SoCMemorySpan(base: bootSet.base, length: p)) == nil)
  #expect(compose(
    banks: bank, reservations: noReservations, deviceTree: tree,
    bootSet: SoCMemorySpan(base: base + 0xf_f000, length: 2 * p), handoff: handoff) == nil)
  #expect(compose(
    banks: [SoCMemorySpan(base: base + 0x1000, length: 0x1000), SoCMemorySpan(base: base, length: 0x2000)],
    reservations: noReservations, deviceTree: tree, bootSet: bootSet, handoff: handoff) == nil)
  #expect(compose(
    banks: bank,
    reservations: [SoCMemorySpan(base: base + 0x4010, length: 0x20)],
    deviceTree: tree, bootSet: bootSet, handoff: handoff) == nil)
  #expect(compose(
    banks: bank,
    reservations: [SoCMemorySpan(base: bootSet.base, length: p)],
    deviceTree: tree, bootSet: bootSet, handoff: handoff) == nil)
  #expect(compose(
    banks: bank,
    reservations: [SoCMemorySpan(base: handoff.base, length: p)],
    deviceTree: tree, bootSet: bootSet, handoff: handoff) == nil)
  #expect(compose(
    banks: bank, reservations: noReservations,
    deviceTree: SoCMemorySpan(base: base + 0x1800, length: 0x100),
    bootSet: SoCMemorySpan(base: base + 0x1000, length: 0x800), handoff: handoff) == nil)
  #expect(output.allSatisfy { $0 == 0xaa })
}

@Test func soCMemoryMapRejectsInvalidReservationExtentAndPageSize() {
  let p: UInt64 = 4096
  let base: UInt64 = 0x4000_0000
  var reserveMap: [UInt8] = []
  FdtBuilder.append64(0xffff_ffff_ffff_ff00, to: &reserveMap)
  FdtBuilder.append64(0x200, to: &reserveMap)
  FdtBuilder.append64(0, to: &reserveMap)
  FdtBuilder.append64(0, to: &reserveMap)
  let treeBytes = fixtureTree(
    memoryBase: UInt32(base), memoryLength: 0x10_0000,
    reserveBase: UInt32(base + 0x4_0000), reserveLength: 0x1000,
    reserveMap: reserveMap)
  let tree = TestBytes(bytes: treeBytes)
  let bootSet = SoCMemorySpan(base: base + 0x1000, length: p)
  let handoff = SoCMemorySpan(base: base + 0x2000, length: p)
  var banks = [SoCMemorySpan](repeating: SoCMemorySpan(base: 0, length: 0), count: 2)
  var reservations = [SoCMemorySpan](repeating: SoCMemorySpan(base: 0, length: 0), count: 3)
  var cutWords = [UInt64](repeating: 0, count: 12)
  var output = [UInt8](repeating: 0xaa, count: 160)

  func compose(pageSize: UInt64) -> Int? {
    banks.withUnsafeMutableBufferPointer { bankBuffer in
      reservations.withUnsafeMutableBufferPointer { reservationBuffer in
        cutWords.withUnsafeMutableBufferPointer { cutBuffer in
          output.withUnsafeMutableBytes { outputBuffer in
            writeSoCMemoryMap(
              deviceTree: tree,
              deviceTreePhysicalBase: base + 0x3000,
              bootSet: bootSet,
              bootInformation: handoff,
              pageSize: pageSize,
              banks: bankBuffer,
              reservations: reservationBuffer,
              cuts: cutBuffer,
              output: outputBuffer)
          }
        }
      }
    }
  }

  #expect(compose(pageSize: 0) == nil)
  #expect(compose(pageSize: p) == nil)
  #expect(output.allSatisfy { $0 == 0xaa })
}

@Test func soCMemoryMapCapacityFailureIsNotAPartialMap() {
  let p: UInt64 = 4096
  let base: UInt64 = 0x4000_0000
  let banks = [SoCMemorySpan(base: base, length: 0x10_0000)]
  let tree = SoCMemorySpan(base: base + 0x3000, length: 0x100)
  let bootSet = SoCMemorySpan(base: base + 0x1000, length: p)
  let handoff = SoCMemorySpan(base: base + 0x2000, length: p)
  let noReservations = [SoCMemorySpan]()
  var cuts = [UInt64](repeating: 0, count: 8)
  var output = [UInt8](repeating: 0xaa, count: 96)
  let count = banks.withUnsafeBufferPointer { bankBuffer in
    noReservations.withUnsafeBufferPointer { reservationBuffer in
      cuts.withUnsafeMutableBufferPointer { cutBuffer in
        output.withUnsafeMutableBytes { outputBuffer in
          writeSoCMemoryMap(
            memoryBanks: bankBuffer,
            reservations: reservationBuffer,
            deviceTree: tree,
            bootSet: bootSet,
            bootInformation: handoff,
            pageSize: p,
            cuts: cutBuffer,
            output: outputBuffer)
        }
      }
    }
  }
  #expect(count == nil)
  #expect(output.allSatisfy { $0 == 0xaa })
}

@Test func soCMemoryMapRejectsAMisalignedDeviceTreeBase() {
  let p: UInt64 = 4096
  let base: UInt64 = 0x4000_0000
  let banks = [SoCMemorySpan(base: base, length: 0x10_0000)]
  let noReservations = [SoCMemorySpan]()
  let tree = SoCMemorySpan(base: base + 0x3004, length: 0x100)
  let bootSet = SoCMemorySpan(base: base + 0x1000, length: p)
  let handoff = SoCMemorySpan(base: base + 0x2000, length: p)
  var cuts = [UInt64](repeating: 0, count: 8)
  var output = [UInt8](repeating: 0xaa, count: 96)
  let count = banks.withUnsafeBufferPointer { bankBuffer in
    noReservations.withUnsafeBufferPointer { reservationBuffer in
      cuts.withUnsafeMutableBufferPointer { cutBuffer in
        output.withUnsafeMutableBytes { outputBuffer in
          writeSoCMemoryMap(
            memoryBanks: bankBuffer,
            reservations: reservationBuffer,
            deviceTree: tree,
            bootSet: bootSet,
            bootInformation: handoff,
            pageSize: p,
            cuts: cutBuffer,
            output: outputBuffer)
        }
      }
    }
  }
  #expect(count == nil)
  #expect(output.allSatisfy { $0 == 0xaa })
}

@Test func soCMemoryMapRejectsAnUnownedOrAmbiguousKernelExtentBeforeWriting() {
  let p: UInt64 = 4096
  let base: UInt64 = 0x4000_0000
  let banks = [SoCMemorySpan(base: base, length: 16 * p)]
  let bootSet = SoCMemorySpan(base: base + p, length: p)
  let handoff = SoCMemorySpan(base: base + 2 * p, length: p)
  let tree = SoCMemorySpan(base: base + 3 * p + 0x10, length: 0x20)
  let kernel = SoCMemorySpan(base: base + 7 * p, length: 2 * p)
  var cuts = [UInt64](repeating: 0, count: 12)
  var output = [UInt8](repeating: 0xaa, count: 7 * 32)

  func compose(kernel: SoCMemorySpan, reservations: [SoCMemorySpan] = []) -> Int? {
    banks.withUnsafeBufferPointer { bankBuffer in
      reservations.withUnsafeBufferPointer { reservationBuffer in
        cuts.withUnsafeMutableBufferPointer { cutBuffer in
          output.withUnsafeMutableBytes { outputBuffer in
            writeSoCMemoryMap(
              memoryBanks: bankBuffer,
              reservations: reservationBuffer,
              deviceTree: tree,
              bootSet: bootSet,
              bootInformation: handoff,
              pageSize: p,
              kernel: kernel,
              cuts: cutBuffer,
              output: outputBuffer)
          }
        }
      }
    }
  }

  #expect(compose(kernel: kernel) != nil)
  #expect(output.contains(0xaa) == false)
  output = [UInt8](repeating: 0xaa, count: 7 * 32)
  #expect(compose(kernel: SoCMemorySpan(base: base + p, length: p)) == nil)
  #expect(compose(kernel: SoCMemorySpan(base: base + 3 * p, length: p)) == nil)
  #expect(compose(
    kernel: kernel,
    reservations: [SoCMemorySpan(base: base + 8 * p, length: p)]) == nil)
  #expect(compose(kernel: SoCMemorySpan(base: base + 15 * p, length: 2 * p)) == nil)
  #expect(compose(kernel: SoCMemorySpan(base: base + 7 * p, length: p + 1)) == nil)
  #expect(output.allSatisfy { $0 == 0xaa })
}

@Test func soCMemoryMapAcceptsAKernelAcrossPageAlignedAdjacentBanks() {
  let p: UInt64 = 4096
  let base: UInt64 = 0x4000_0000
  let contiguousBanks = [
    SoCMemorySpan(base: base, length: 2 * p),
    SoCMemorySpan(base: base + 2 * p, length: 6 * p),
  ]
  let bootSet = SoCMemorySpan(base: base + 5 * p, length: p)
  let handoff = SoCMemorySpan(base: base + 6 * p, length: p)
  let tree = SoCMemorySpan(base: base + 7 * p + 0x10, length: 0x20)
  let kernel = SoCMemorySpan(base: base + p, length: 3 * p)
  let noReservations = [SoCMemorySpan]()
  var cuts = [UInt64](repeating: 0, count: 12)
  var output = [UInt8](repeating: 0xaa, count: 7 * 32)

  func compose(banks: [SoCMemorySpan], kernel: SoCMemorySpan) -> Int? {
    banks.withUnsafeBufferPointer { bankBuffer in
      noReservations.withUnsafeBufferPointer { reservationBuffer in
        cuts.withUnsafeMutableBufferPointer { cutBuffer in
          output.withUnsafeMutableBytes { outputBuffer in
            writeSoCMemoryMap(
              memoryBanks: bankBuffer,
              reservations: reservationBuffer,
              deviceTree: tree,
              bootSet: bootSet,
              bootInformation: handoff,
              pageSize: p,
              kernel: kernel,
              cuts: cutBuffer,
              output: outputBuffer)
          }
        }
      }
    }
  }

  #expect(compose(banks: contiguousBanks, kernel: kernel) == 6)
  let expected: [(UInt64, UInt64, UInt32)] = [
    (0, 1, 0),
    (1, 3, 1),
    (4, 1, 0),
    (5, 1, 7),
    (6, 1, 8),
    (7, 1, 1),
  ]
  for (index, want) in expected.enumerated() {
    let got = entry(output, at: index)
    #expect(got.base == base + want.0 * p)
    #expect(got.length == want.1 * p)
    #expect(got.kind == want.2)
  }

  output = [UInt8](repeating: 0xaa, count: 7 * 32)
  let separatedBanks = [
    SoCMemorySpan(base: base, length: 2 * p),
    SoCMemorySpan(base: base + 3 * p, length: 5 * p),
  ]
  #expect(compose(banks: separatedBanks, kernel: kernel) == nil)
  #expect(output.allSatisfy { $0 == 0xaa })
}

@Test func soCMemoryMapKeepsThePageJoiningUnalignedAdjacentBanksOwned() {
  let p: UInt64 = 4096
  let base: UInt64 = 0x4000_0000
  let banks = [
    SoCMemorySpan(base: base, length: p + p / 2),
    SoCMemorySpan(base: base + p + p / 2, length: 6 * p + p / 2),
  ]
  // The joint second page straddles the unaligned node edge. It is contiguous
  // usable memory, so the whole pinned boot-set page may own it.
  let bootSet = SoCMemorySpan(base: base + p, length: p)
  let handoff = SoCMemorySpan(base: base + 4 * p, length: p)
  let tree = SoCMemorySpan(base: base + 5 * p + 0x10, length: 0x20)
  let noReservations = [SoCMemorySpan]()
  var cuts = [UInt64](repeating: 0, count: 12)
  var output = [UInt8](repeating: 0xaa, count: 8 * 32)

  let count = banks.withUnsafeBufferPointer { bankBuffer in
    noReservations.withUnsafeBufferPointer { reservationBuffer in
      cuts.withUnsafeMutableBufferPointer { cutBuffer in
        output.withUnsafeMutableBytes { outputBuffer in
          writeSoCMemoryMap(
            memoryBanks: bankBuffer,
            reservations: reservationBuffer,
            deviceTree: tree,
            bootSet: bootSet,
            bootInformation: handoff,
            pageSize: p,
            cuts: cutBuffer,
            output: outputBuffer)
        }
      }
    }
  }

  #expect(count == 6)
  let expected: [(UInt64, UInt64, UInt32)] = [
    (0, 1, 0),
    (1, 1, 7),
    (2, 2, 0),
    (4, 1, 8),
    (5, 1, 1),
    (6, 2, 0),
  ]
  for (index, want) in expected.enumerated() {
    let got = entry(output, at: index)
    #expect(got.base == base + want.0 * p)
    #expect(got.length == want.1 * p)
    #expect(got.kind == want.2)
  }
}

@Test func soCMemoryInventoryIsNormalizedForPlacementAndMapComposition() {
  let base: UInt64 = 0x4000_0000
  let tree = TestBytes(bytes: fixtureTree(
    memoryBase: UInt32(base), memoryLength: 0x10_0000,
    reserveBase: UInt32(base + 0x4_0010), reserveLength: 0x20))
  var banks = [SoCMemorySpan](repeating: SoCMemorySpan(base: 0, length: 0), count: 4)
  var reservations = [SoCMemorySpan](repeating: SoCMemorySpan(base: 0, length: 0), count: 4)
  let inventory = banks.withUnsafeMutableBufferPointer { bankBuffer in
    reservations.withUnsafeMutableBufferPointer { reservationBuffer in
      discoverSoCMemoryInventory(
        deviceTree: tree, pageSize: 4096, banks: bankBuffer, reservations: reservationBuffer)
    }
  }
  #expect(inventory?.bankCount == 1)
  #expect(inventory?.reservationCount == 1)
  #expect(banks[0] == SoCMemorySpan(base: base, length: 0x10_0000))
  // The sub-page carve-out is rounded outward to whole pages.
  #expect(reservations[0] == SoCMemorySpan(base: base + 0x4_0000, length: 0x1000))

  // The discovered inventory composes the same map the one-step writer does.
  let bootSet = SoCMemorySpan(base: base + 0x1_0000, length: 0x2000)
  let handoff = SoCMemorySpan(base: base + 0x2_0000, length: 0x2000)
  var direct = [UInt8](repeating: 0, count: 320)
  var cuts = [UInt64](repeating: 0, count: 10)
  let composed = banks.withUnsafeBufferPointer { bankBuffer in
    reservations.withUnsafeBufferPointer { reservationBuffer in
      cuts.withUnsafeMutableBufferPointer { cutBuffer in
        direct.withUnsafeMutableBytes { output in
          writeSoCMemoryMap(
            memoryBanks: UnsafeBufferPointer(rebasing: bankBuffer[..<1]),
            reservations: UnsafeBufferPointer(rebasing: reservationBuffer[..<1]),
            deviceTree: SoCMemorySpan(base: base + 0x3_0010, length: UInt64(tree.bytes.count)),
            bootSet: bootSet, bootInformation: handoff, pageSize: 4096, kernel: nil,
            cuts: cutBuffer, output: output)
        }
      }
    }
  }
  var oneStep = [UInt8](repeating: 0, count: 320)
  var scratchBanks = banks, scratchReservations = reservations
  let reference = composeFixture(
    tree: tree, treeBase: base + 0x3_0010, bootSet: bootSet, bootInformation: handoff,
    cuts: 10, banks: &scratchBanks, reservations: &scratchReservations, output: &oneStep)
  #expect(composed != nil)
  #expect(composed == reference)
  #expect(direct == oneStep)

  // No storage for the inventory, or a damaged tree, is refused.
  var none: [SoCMemorySpan] = []
  let refused = none.withUnsafeMutableBufferPointer { empty in
    reservations.withUnsafeMutableBufferPointer { reservationBuffer in
      discoverSoCMemoryInventory(
        deviceTree: tree, pageSize: 4096, banks: empty, reservations: reservationBuffer)
    }
  }
  #expect(refused == nil)
  var damaged = tree
  damaged.bytes[39] ^= 4
  let malformed = banks.withUnsafeMutableBufferPointer { bankBuffer in
    reservations.withUnsafeMutableBufferPointer { reservationBuffer in
      discoverSoCMemoryInventory(
        deviceTree: damaged, pageSize: 4096, banks: bankBuffer, reservations: reservationBuffer)
    }
  }
  #expect(malformed == nil)
}

// Decision BO-081: the panic record region of a SoC boot chain.

private func panicRecordTree(
  nodes: [(name: String, compatible: String, reg: [UInt32], status: String?)],
  cells: UInt32 = 2
) -> TestBytes {
  var tree = FdtBuilder()
  tree.beginNode("")
  tree.property32("#address-cells", values: [2])
  tree.property32("#size-cells", values: [2])
  tree.beginNode("memory@40000000")
  tree.property("device_type", value: Array("memory\0".utf8))
  tree.property32("reg", values: [0, 0x4000_0000, 0, 0x1000_0000])
  tree.endNode()
  tree.beginNode("reserved-memory")
  tree.property32("#address-cells", values: [cells])
  tree.property32("#size-cells", values: [cells])
  tree.property("ranges", value: [])
  for node in nodes {
    tree.beginNode(node.name)
    tree.property("compatible", value: Array((node.compatible + "\0").utf8))
    tree.property32("reg", values: node.reg)
    if let status = node.status { tree.property("status", value: Array((status + "\0").utf8)) }
    tree.endNode()
  }
  tree.endNode()
  tree.endNode()
  return TestBytes(bytes: tree.finish())
}

@Test func soCPanicRecordRegionIsTheOneTheChainDeclares() {
  let other = (name: "fw@40100000", compatible: "vendor,firmware", reg: [UInt32](
    [0, 0x4010_0000, 0, 0x1_0000]), status: String?.none)
  let record = (name: "panic@4f000000", compatible: "tarwin,panic-record", reg: [UInt32](
    [0, 0x4f00_0000, 0, 0x10_0000]), status: String?.none)
  #expect(socPanicRecordRegion(panicRecordTree(nodes: [other])) == .none)
  #expect(
    socPanicRecordRegion(panicRecordTree(nodes: [other, record]))
      == .region(SoCMemorySpan(base: 0x4f00_0000, length: 0x10_0000)))
  #expect(
    socPanicRecordRegion(panicRecordTree(nodes: [record, other]))
      == .region(SoCMemorySpan(base: 0x4f00_0000, length: 0x10_0000)))

  // Nothing is guessed from a declaration that does not name one region of
  // whole pages.
  var second = record
  second.name = "panic@4e000000"
  second.reg = [0, 0x4e00_0000, 0, 0x10_0000]
  #expect(socPanicRecordRegion(panicRecordTree(nodes: [record, second])) == .malformed)
  var disabled = record
  disabled.status = "disabled"
  #expect(socPanicRecordRegion(panicRecordTree(nodes: [disabled])) == .malformed)
  var partial = record
  partial.reg = [0, 0x4f00_0000, 0, 0x10_0800]
  #expect(socPanicRecordRegion(panicRecordTree(nodes: [partial])) == .malformed)
  var empty = record
  empty.reg = [0, 0x4f00_0000, 0, 0]
  #expect(socPanicRecordRegion(panicRecordTree(nodes: [empty])) == .malformed)
  var two = record
  two.reg = [0, 0x4f00_0000, 0, 0x1000, 0, 0x4f10_0000, 0, 0x1000]
  #expect(socPanicRecordRegion(panicRecordTree(nodes: [two])) == .malformed)
  var narrow = record
  narrow.reg = [0x4f00_0000, 0x10_0000]
  #expect(socPanicRecordRegion(panicRecordTree(nodes: [narrow], cells: 1)) == .malformed)
  var damaged = panicRecordTree(nodes: [record])
  damaged.bytes[0] ^= 0xff
  #expect(socPanicRecordRegion(damaged) == .malformed)
}

@Test func previousPanicRecordIsStatedOnlyForACommittedRegion() {
  // What the kernel's writer does last is what tarboot goes by: a record in
  // progress, a cleared one and a region never written state nothing.
  var region = [UInt8](repeating: 0, count: 64)
  #expect(previousPanicRecordAddress(region: 0x4f00_0000, firstByte: region[0]) == 0)
  region[1] = 1
  region[12] = 5
  #expect(previousPanicRecordAddress(region: 0x4f00_0000, firstByte: region[0]) == 0)
  region[0] = 0xa5
  #expect(previousPanicRecordAddress(region: 0x4f00_0000, firstByte: region[0]) == 0x4f00_0000)
  region[0] = 0
  #expect(previousPanicRecordAddress(region: 0x4f00_0000, firstByte: region[0]) == 0)
}

@Test func soCMemoryMapGivesThePanicRecordRegionItsOwnType() {
  let p: UInt64 = 4096
  let base: UInt64 = 0x4000_0000
  let banks = [SoCMemorySpan(base: base, length: 0x10_0000)]
  // The region sits inside a larger merged reservation: only its own pages
  // take the type.
  let reservations = [SoCMemorySpan(base: base + 0x8_0000, length: 8 * p)]
  let record = SoCMemorySpan(base: base + 0x8_2000, length: 4 * p)
  func compose(
    record: SoCMemorySpan?, kernel: SoCMemorySpan? = nil, output: inout [UInt8]
  ) -> Int? {
    var cuts = [UInt64](repeating: 0, count: 16)
    return banks.withUnsafeBufferPointer { bankBuffer in
      reservations.withUnsafeBufferPointer { reservationBuffer in
        cuts.withUnsafeMutableBufferPointer { cutBuffer in
          output.withUnsafeMutableBytes { outputBuffer in
            writeSoCMemoryMap(
              memoryBanks: bankBuffer, reservations: reservationBuffer,
              deviceTree: SoCMemorySpan(base: base + 0x3_0000, length: 0x800),
              bootSet: SoCMemorySpan(base: base + 0x1_0000, length: 2 * p),
              bootInformation: SoCMemorySpan(base: base + 0x2_0000, length: 2 * p),
              pageSize: p, kernel: kernel, panicRecord: record, cuts: cutBuffer,
              output: outputBuffer)
          }
        }
      }
    }
  }
  var output = [UInt8](repeating: 0, count: 32 * 16)
  guard let count = compose(record: record, output: &output) else {
    Issue.record("no map")
    return
  }
  var typed: [(UInt64, UInt64)] = []
  var end = base
  for index in 0..<count {
    let got = entry(output, at: index)
    #expect(got.base == end)
    end = got.base + got.length
    if got.kind == 9 { typed.append((got.base, got.length)) }
    if got.kind == 0 {
      #expect(got.base + got.length <= record.base || got.base >= record.base + record.length)
    }
  }
  #expect(end == base + 0x10_0000)
  #expect(typed.count == 1)
  #expect(typed.first?.0 == record.base)
  #expect(typed.first?.1 == record.length)

  // Without the region the same pages are plain reserved memory.
  var plain = [UInt8](repeating: 0, count: 32 * 16)
  let plainCount = compose(record: nil, output: &plain) ?? 0
  #expect(plainCount > 0)
  #expect((0..<plainCount).allSatisfy { entry(plain, at: $0).kind != 9 })

  // A region nothing reserved, one under the kernel, and a partial page are
  // refused before a byte is written.
  var untouched = [UInt8](repeating: 0xaa, count: 32 * 16)
  #expect(
    compose(record: SoCMemorySpan(base: base + 0xc_0000, length: p), output: &untouched) == nil)
  #expect(
    compose(
      record: record, kernel: SoCMemorySpan(base: base + 0x8_3000, length: p),
      output: &untouched) == nil)
  #expect(
    compose(record: SoCMemorySpan(base: base + 0x8_2000, length: 0x800), output: &untouched)
      == nil)
  #expect(untouched.allSatisfy { $0 == 0xaa })
}

// Decision BO-082: the framebuffer a SoC boot chain left configured.

private struct FramebufferNode {
  var name = "framebuffer@50000000"
  var compatible = "vendor,panel-fb\0simple-framebuffer\0"
  var reg: [UInt32] = [0, 0x5000_0000, 0, 0x20_0000]
  var width: UInt32? = 640
  var height: UInt32? = 480
  var stride: UInt32? = 2560
  var format: String? = "a8r8g8b8"
  var status: String?
}

private func framebufferTree(
  root: [FramebufferNode] = [], chosen: [FramebufferNode] = [],
  chosenCells: UInt32? = 2, chosenRanges: [UInt8]? = []
) -> TestBytes {
  var tree = FdtBuilder()
  func node(_ node: FramebufferNode) {
    tree.beginNode(node.name)
    tree.property("compatible", value: Array(node.compatible.utf8))
    tree.property32("reg", values: node.reg)
    if let width = node.width { tree.property32("width", values: [width]) }
    if let height = node.height { tree.property32("height", values: [height]) }
    if let stride = node.stride { tree.property32("stride", values: [stride]) }
    if let format = node.format { tree.property("format", value: Array((format + "\0").utf8)) }
    if let status = node.status { tree.property("status", value: Array((status + "\0").utf8)) }
    // A child's properties are not the framebuffer's.
    tree.beginNode("port")
    tree.property32("width", values: [1])
    tree.endNode()
    tree.endNode()
  }
  tree.beginNode("")
  tree.property32("#address-cells", values: [2])
  tree.property32("#size-cells", values: [2])
  tree.beginNode("memory@40000000")
  tree.property("device_type", value: Array("memory\0".utf8))
  tree.property32("reg", values: [0, 0x4000_0000, 0, 0x1000_0000])
  tree.endNode()
  tree.beginNode("chosen")
  if let chosenCells {
    tree.property32("#address-cells", values: [chosenCells])
    tree.property32("#size-cells", values: [chosenCells])
  }
  if let chosenRanges { tree.property("ranges", value: chosenRanges) }
  for item in chosen { node(item) }
  tree.endNode()
  for item in root { node(item) }
  tree.endNode()
  return TestBytes(bytes: tree.finish())
}

@Test func soCFramebufferIsTheFirstUsableOneTheChainDeclares() throws {
  #expect(socFramebuffer(framebufferTree()) == nil)

  // Under /chosen and at the root, with the stride a kernel indexes pixels by.
  for tree in [
    framebufferTree(chosen: [FramebufferNode()]), framebufferTree(root: [FramebufferNode()]),
  ] {
    let found = try #require(socFramebuffer(tree))
    #expect(found.base == 0x5000_0000)
    #expect(found.aperture == SoCMemorySpan(base: 0x5000_0000, length: 0x20_0000))
    #expect(found.mode.width == 640 && found.mode.height == 480)
    #expect(found.mode.stride * 4 == 2560)
    #expect(found.mode.byteCount == 2560 * 480)
  }

  // The two byte orders are told apart; alpha or padding in the top byte
  // makes no difference.
  func format(_ name: String) -> UInt32? {
    var node = FramebufferNode()
    node.format = name
    return socFramebuffer(framebufferTree(chosen: [node]))?.mode.format
  }
  let blueFirst = try #require(format("a8r8g8b8"))
  let redFirst = try #require(format("a8b8g8r8"))
  #expect(blueFirst != redFirst)
  #expect(format("x8r8g8b8") == blueFirst && format("x8b8g8r8") == redFirst)
  #expect(blueFirst == graphicsOutputPixelFormat(1, red: 0, green: 0, blue: 0))
  #expect(redFirst == graphicsOutputPixelFormat(0, red: 0, green: 0, blue: 0))

  // One-cell addresses under /chosen.
  var narrow = FramebufferNode()
  narrow.reg = [0x5000_0000, 0x20_0000]
  #expect(socFramebuffer(framebufferTree(chosen: [narrow], chosenCells: 1))?.base == 0x5000_0000)

  // A node the block cannot state is passed over for the next one.
  var unusable: [FramebufferNode] = []
  func add(_ change: (inout FramebufferNode) -> Void) {
    var node = FramebufferNode()
    change(&node)
    unusable.append(node)
  }
  add { $0.format = "r5g6b5" }
  add { $0.format = nil }
  add { $0.status = "disabled" }
  add { $0.compatible = "vendor,panel-fb\0" }
  add { $0.stride = 2559 }
  add { $0.stride = 2556 }
  add { $0.width = nil }
  add { $0.height = 0 }
  add { $0.reg = [0, 0x5000_0000, 0, 2560 * 480 - 4] }
  add { $0.reg = [0, 0x5000_0002, 0, 0x20_0000] }
  add { $0.reg = [0, 0, 0, 0x20_0000] }
  add { $0.reg = [0xffff_ffff, 0xffff_f000, 0, 0x20_0000] }
  add { $0.reg = [0, 0x5000_0000] }
  for node in unusable {
    #expect(socFramebuffer(framebufferTree(chosen: [node])) == nil)
    #expect(socFramebuffer(framebufferTree(root: [node])) == nil)
  }
  var second = FramebufferNode()
  second.name = "framebuffer@60000000"
  second.reg = [0, 0x6000_0000, 0, 0x20_0000]
  #expect(socFramebuffer(framebufferTree(chosen: unusable + [second]))?.base == 0x6000_0000)
  #expect(
    socFramebuffer(framebufferTree(root: [second], chosen: [FramebufferNode()]))?.base
      == 0x5000_0000)

  // /chosen must map its children one to one.
  #expect(socFramebuffer(framebufferTree(chosen: [FramebufferNode()], chosenRanges: nil)) == nil)
  #expect(
    socFramebuffer(
      framebufferTree(chosen: [FramebufferNode()], chosenRanges: [UInt8](repeating: 0, count: 24)))
      == nil)
  // Without cells of its own /chosen has the defaults: two address cells, one size cell.
  #expect(socFramebuffer(framebufferTree(chosen: [FramebufferNode()], chosenCells: nil)) == nil)
  var defaults = FramebufferNode()
  defaults.reg = [0, 0x5000_0000, 0x20_0000]
  #expect(
    socFramebuffer(framebufferTree(chosen: [defaults], chosenCells: nil))?.aperture
      == SoCMemorySpan(base: 0x5000_0000, length: 0x20_0000))

  var damaged = framebufferTree(chosen: [FramebufferNode()])
  damaged.bytes[0] ^= 0xff
  #expect(socFramebuffer(damaged) == nil)
}

@Test func soCFramebufferIsDescribedOnlyWhenTheMapKeepsItFromUsableMemory() {
  let banks = [
    SoCMemorySpan(base: 0x4000_0000, length: 0x1000_0000),
    SoCMemorySpan(base: 0x8000_0000, length: 0x1000_0000),
  ]
  let reservations = [
    SoCMemorySpan(base: 0x4800_0000, length: 0x20_0000),
    SoCMemorySpan(base: 0x8000_0000, length: 0x10_0000),
  ]
  func kept(_ base: UInt64, _ length: UInt64) -> Bool {
    banks.withUnsafeBufferPointer { banks in
      reservations.withUnsafeBufferPointer { reservations in
        socFramebufferIsKeptFromMemory(
          SoCMemorySpan(base: base, length: length), banks: banks, reservations: reservations)
      }
    }
  }
  // Device memory outside every bank.
  #expect(kept(0x5000_0000, 0x20_0000))
  #expect(kept(0x1000, 0x1000))
  // Reserved memory, whole or in part.
  #expect(kept(0x4800_0000, 0x20_0000))
  #expect(kept(0x4810_0000, 0x1000))
  // Reaching out of a bank from a reservation at its start.
  #expect(kept(0x7ff0_0000, 0x20_0000))
  // Usable memory, or any byte of it.
  #expect(!kept(0x4400_0000, 0x20_0000))
  #expect(!kept(0x4800_0000, 0x20_1000))
  #expect(!kept(0x47ff_f000, 0x2000))
  #expect(!kept(0x3ff0_0000, 0x20_0000))
  #expect(!kept(0x8000_0000, 0x20_0000))
  #expect(!kept(0x5000_0000, 0))
  #expect(!kept(UInt64.max - 4095, 0x2000))
}

@Test func graphicsOutputModesAreHandedOverOnlyAsOneOfTheTwoLinearLayouts() {
  let redFirst = graphicsOutputPixelFormat(0, red: 0, green: 0, blue: 0)
  let blueFirst = graphicsOutputPixelFormat(1, red: 0, green: 0, blue: 0)
  #expect(redFirst != nil && blueFirst != nil && redFirst != blueFirst)
  // A bit-mask mode with the masks of a linear layout is that layout.
  #expect(graphicsOutputPixelFormat(2, red: 0xff, green: 0xff00, blue: 0xff_0000) == redFirst)
  #expect(graphicsOutputPixelFormat(2, red: 0xff_0000, green: 0xff00, blue: 0xff) == blueFirst)
  // Other masks (16-bit and 10-bit channels) and a mode without an aperture are not.
  #expect(graphicsOutputPixelFormat(2, red: 0xf800, green: 0x07e0, blue: 0x001f) == nil)
  #expect(graphicsOutputPixelFormat(2, red: 0x3ff0_0000, green: 0xf_fc00, blue: 0x3ff) == nil)
  #expect(graphicsOutputPixelFormat(2, red: 0xff, green: 0xff_0000, blue: 0xff00) == nil)
  #expect(graphicsOutputPixelFormat(3, red: 0xff, green: 0xff00, blue: 0xff_0000) == nil)
}

@Test func outwardRoundingCannotWrapHandoffOwnership() {
  #expect(
    soCMemorySpanRoundedOutward(SoCMemorySpan(base: 0x1234, length: 1), alignment: 4096)
      == SoCMemorySpan(base: 0x1000, length: 4096))
  #expect(
    soCMemorySpanRoundedOutward(SoCMemorySpan(base: 0x1001, length: 4096), alignment: 4096)
      == SoCMemorySpan(base: 0x1000, length: 8192))
  // A valid extent near the end of the address space cannot claim bytes the
  // half-open rounded end cannot represent.
  #expect(
    soCMemorySpanRoundedOutward(
      SoCMemorySpan(base: 0xffff_ffff_ffff_e000, length: 4097), alignment: 4096) == nil)
  #expect(
    soCMemorySpanRoundedOutward(SoCMemorySpan(base: 0x1000, length: 0), alignment: 4096) == nil)
  #expect(
    soCMemorySpanRoundedOutward(SoCMemorySpan(base: 0x1000, length: 1), alignment: 24) == nil)
}
