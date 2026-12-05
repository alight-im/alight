import KCore
import Testing

private struct ModelBytes: ByteSource {
  let bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

private struct ModelByteBuffer: ByteBuffer {
  var bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }
}

@Test func littleDecodesEachByteIntoItsOwnLane() {
  // A fixed-width little-endian read must place the byte at the lowest
  // address in the lowest lane: every trust-boundary record parser in the
  // kernel composes multi-byte fields out of this one ordering.
  let source = ModelBytes(bytes: [0x88, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x77])
  #expect(little(source, at: 1, bytes: 1) == 0x01)
  #expect(little(source, at: 1, bytes: 2) == 0x0201)
  #expect(little(source, at: 1, bytes: 4) == 0x0804_0201)
  #expect(little(source, at: 1, bytes: 8) == 0x8040_2010_0804_0201)
  // Offsets slide the window rather than the lane order.
  #expect(little(source, at: 2, bytes: 2) == 0x0402)
  #expect(little(source, at: 0, bytes: 1) == 0x88)
  #expect(little(source, at: 9, bytes: 1) == 0x77)
  // A lane moved one position over changes the value by exactly its place,
  // proving no byte is dropped, duplicated or reversed for any width.
  for width in UInt64(1)...8 {
    var bytes = [UInt8](repeating: 0, count: 16)
    for lane in 0..<Int(width) { bytes[lane] = UInt8(lane * 17 + 3) }
    let model = ModelBytes(bytes: bytes)
    var expected: UInt64 = 0
    for lane in 0..<Int(width) {
      expected |= UInt64(bytes[lane]) << (8 * lane)
    }
    #expect(little(model, at: 0, bytes: width) == expected)
  }
}

@Test func bigDecodesEachByteIntoItsOwnLane() {
  // Firmware and device records use their own byte order even on a
  // little-endian processor: in a big-endian field the byte at the lowest
  // address is the highest lane, so reversing this ordering corrupts every
  // multi-byte value the kernel trusts.
  let source = ModelBytes(bytes: [0x88, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x77])
  #expect(big(source, at: 1, bytes: 1) == 0x01)
  #expect(big(source, at: 1, bytes: 2) == 0x0102)
  #expect(big(source, at: 1, bytes: 4) == 0x0102_0408)
  #expect(big(source, at: 1, bytes: 8) == 0x0102_0408_1020_4080)
  #expect(big(source, at: 2, bytes: 2) == 0x0204)
  #expect(big(source, at: 0, bytes: 1) == 0x88)
  #expect(big(source, at: 9, bytes: 1) == 0x77)
  for width in UInt64(1)...8 {
    var bytes = [UInt8](repeating: 0, count: 16)
    for lane in 0..<Int(width) { bytes[lane] = UInt8(lane * 17 + 3) }
    let model = ModelBytes(bytes: bytes)
    var expected: UInt64 = 0
    for lane in 0..<Int(width) {
      expected |= UInt64(bytes[lane]) << (8 * (Int(width) - 1 - lane))
    }
    #expect(big(model, at: 0, bytes: width) == expected)
  }
}

@Test func writeLittlePlacesExactlyOneByteInEachAscendingLane() {
  var buffer = ModelByteBuffer(bytes: [UInt8](repeating: 0xa5, count: 12))
  writeLittle(&buffer, at: 2, bytes: 4, value: 0x0804_0201)
  #expect(buffer.bytes[0] == 0xa5)
  #expect(buffer.bytes[1] == 0xa5)
  #expect(buffer.bytes[2] == 0x01)
  #expect(buffer.bytes[3] == 0x02)
  #expect(buffer.bytes[4] == 0x04)
  #expect(buffer.bytes[5] == 0x08)
  #expect(buffer.bytes[6] == 0xa5)
  #expect(little(buffer, at: 2, bytes: 4) == 0x0804_0201)

  for width in UInt64(1)...8 {
    buffer = ModelByteBuffer(bytes: [UInt8](repeating: 0, count: 16))
    var value: UInt64 = 0
    for lane in 0..<Int(width) { value |= UInt64(UInt8(lane * 17 + 3)) << (8 * lane) }
    writeLittle(&buffer, at: 0, bytes: width, value: value)
    #expect(little(buffer, at: 0, bytes: width) == value)
    for lane in 0..<Int(width) {
      #expect(buffer.bytes[lane] == UInt8((value >> (8 * lane)) & 0xff))
    }
  }
}

@Test func writeBigPlacesExactlyOneByteInEachDescendingLane() {
  var buffer = ModelByteBuffer(bytes: [UInt8](repeating: 0xa5, count: 12))
  writeBig(&buffer, at: 2, bytes: 4, value: 0x0102_0408)
  #expect(buffer.bytes[0] == 0xa5)
  #expect(buffer.bytes[1] == 0xa5)
  #expect(buffer.bytes[2] == 0x01)
  #expect(buffer.bytes[3] == 0x02)
  #expect(buffer.bytes[4] == 0x04)
  #expect(buffer.bytes[5] == 0x08)
  #expect(buffer.bytes[6] == 0xa5)
  #expect(big(buffer, at: 2, bytes: 4) == 0x0102_0408)

  for width in UInt64(1)...8 {
    buffer = ModelByteBuffer(bytes: [UInt8](repeating: 0, count: 16))
    var value: UInt64 = 0
    for lane in 0..<Int(width) {
      value |= UInt64(UInt8(lane * 17 + 3)) << (8 * lane)
    }
    writeBig(&buffer, at: 0, bytes: width, value: value)
    #expect(big(buffer, at: 0, bytes: width) == value)
    for lane in 0..<Int(width) {
      #expect(buffer.bytes[lane] == UInt8((value >> (8 * (Int(width) - 1 - lane))) & 0xff))
    }
  }
}

@Test func fixedRingOverEmptyStorageNeverStoresOrIndexes() {
  // A ring handed zero-capacity storage has no slot it may touch: push must
  // refuse rather than write out of bounds, and the reads must answer empty.
  var raw: [UInt64] = []
  raw.withUnsafeMutableBufferPointer { storage in
    var ring = FixedRing(storage: storage)
    let initiallyEmpty = ring.isEmpty
    let refusedPush = !ring.push(1)
    let stillEmpty = ring.isEmpty
    let popped = ring.popFirst()
    let peeked = ring.peekFirst()
    #expect(initiallyEmpty)
    #expect(refusedPush)
    #expect(stillEmpty)
    #expect(popped == nil)
    #expect(peeked == nil)
  }
}

@Test func setBitScansBracketEverySingleBitPositionExactly() {
  #expect(lowestSetBit(0) == nil)
  #expect(highestSetBit(0) == nil)
  for position in 0..<64 {
    let lone = UInt64(1) << position
    #expect(lowestSetBit(lone) == position)
    #expect(highestSetBit(lone) == position)
  }
  // With several bits set the scans name the outermost ones and nothing
  // inside the bracket.
  let spread = UInt64(1) << 5 | UInt64(1) << 17 | UInt64(1) << 60
  #expect(lowestSetBit(spread) == 5)
  #expect(highestSetBit(spread) == 60)
  #expect(lowestSetBit(UInt64.max) == 0)
  #expect(highestSetBit(UInt64.max) == 63)
  #expect(lowestSetBit(UInt64(1) << 63) == 63)
  #expect(highestSetBit(UInt64(1) << 63) == 63)
}

@Test func kernelMix64NeverCollidesAcrossSequentialInputs() {
  // The fixed kernel hash tables size their probe behavior on the mix being
  // a permutation of the machine word: two inputs that collided would be
  // indistinguishable keys inside every table seeded through it.
  var seen = Set<UInt64>()
  seen.reserveCapacity(65_536)
  for input in UInt64(0)..<65_536 {
    let mixed = kernelMix64(input)
    #expect(seen.insert(mixed).inserted)
  }
  // Small differences in high key bits must likewise stay distinct: kernel
  // keys are often addresses, which differ in high bits far more than low.
  var highSeen = Set<UInt64>()
  for input in 0..<4_096 {
    let mixed = kernelMix64(UInt64(input) << 40)
    #expect(highSeen.insert(mixed).inserted)
  }
}

@Test func kernelMix64AvalanchesSingleBitFlipsAcrossTheWord() {
  // A distributor that did not avalanche would leave a table's low bucket
  // bits correlated with its input bits; the behavior required is that
  // flipping one input bit flips about half the output bits, for inputs of
  // every weight. The band is wide so the property, not a constant of the
  // permutation, is what is pinned.
  var totalFlips = 0
  var trials = 0
  for input: UInt64 in [0, 1, 0xffff, 0x1_0000_0000, 0xdead_beef, .max] {
    let base = kernelMix64(input)
    for bit in 0..<64 {
      let flipped = kernelMix64(input ^ (UInt64(1) << bit))
      totalFlips += (base ^ flipped).nonzeroBitCount
      trials += 1
    }
  }
  let average = Double(totalFlips) / Double(trials)
  #expect(average > 20 && average < 44)
}
