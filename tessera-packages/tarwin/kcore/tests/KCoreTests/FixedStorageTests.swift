import KCore
import Testing

@Test func bitsetBoundsAndScanOrder() {
  var raw = [UInt64](repeating: .max, count: 2)
  raw.withUnsafeMutableBufferPointer { words in
    var bits = FixedBitset(words: words)
    let capacity = bits.capacity
    let initiallyUnset = !bits.contains(0)
    #expect(capacity == 128)
    #expect(initiallyUnset)
    let negativeRefused = !bits.set(-1)
    let oversizedRefused = !bits.set(128)
    #expect(negativeRefused)
    #expect(oversizedRefused)
    let set65 = bits.set(65)
    let set3 = bits.set(3)
    #expect(set65)
    #expect(set3)
    let firstSetThree = bits.firstSet()
    let firstClearZero = bits.firstClear()
    #expect(firstSetThree == 3)
    #expect(firstClearZero == 0)
    let cleared3 = bits.clear(3)
    #expect(cleared3)
    let firstSet65 = bits.firstSet()
    #expect(firstSet65 == 65)
    let cleared65 = bits.clear(65)
    #expect(cleared65)
    let emptyFirstSet = bits.firstSet()
    #expect(emptyFirstSet == nil)
  }
}

@Test func fixedRingPreservesFIFOAroundWrap() {
  var raw = [UInt64](repeating: 0, count: 3)
  raw.withUnsafeMutableBufferPointer { storage in
    var ring = FixedRing(storage: storage)
    let initiallyEmpty = ring.isEmpty
    #expect(initiallyEmpty)
    let pushed1 = ring.push(1)
    let pushed2 = ring.push(2)
    let pushed3 = ring.push(3)
    let full = ring.isFull
    let refused4 = !ring.push(4)
    #expect(pushed1)
    #expect(pushed2)
    #expect(pushed3)
    #expect(full)
    #expect(refused4)
    let popped1 = ring.popFirst()
    let pushed4 = ring.push(4)
    let popped2 = ring.popFirst()
    let popped3 = ring.popFirst()
    let peeked4 = ring.peekFirst()
    let popped4 = ring.popFirst()
    let emptyPop = ring.popFirst()
    #expect(popped1 == 1)
    #expect(pushed4)
    #expect(popped2 == 2)
    #expect(popped3 == 3)
    #expect(peeked4 == 4)
    #expect(popped4 == 4)
    #expect(emptyPop == nil)
  }
}

@Test func utf8ValidationAcceptsScalarsAndRejectsBadBytes() {
  func valid(_ bytes: [UInt8]) -> Bool {
    bytes.withUnsafeBytes { validUTF8($0) }
  }
  #expect(valid([0x61, 0xc3, 0xa9, 0xe2, 0x82, 0xac, 0xf0, 0x9f, 0x92, 0xa5]))
  #expect(valid([]))
  #expect(!valid([0x80]))
  #expect(!valid([0xc0, 0x80]))
  #expect(!valid([0xe0, 0x80, 0x80]))
  #expect(!valid([0xed, 0xa0, 0x80]))
  #expect(!valid([0xf4, 0x90, 0x80, 0x80]))
  #expect(!valid([0xe2, 0x82]))
}
