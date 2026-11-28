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

@Test func fixedSummaryBitsetSelectsAcrossTreeLevels() {
  let leafCount = 5_000
  var leaves = [UInt64](repeating: 0, count: leafCount)
  var summary = [UInt64](
    repeating: 0, count: FixedSummaryBitset.summaryWords(forLeafWords: leafCount))
  leaves.withUnsafeMutableBufferPointer { leafBuffer in
    summary.withUnsafeMutableBufferPointer { summaryBuffer in
      guard var bits = FixedSummaryBitset(words: leafBuffer, summary: summaryBuffer) else {
        Issue.record("valid summary bitset storage was refused")
        return
      }
      let capacity = bits.capacity
      let initialFirstSet = bits.firstSet()
      let initialFirstClear = bits.firstClear()
      #expect(capacity == leafCount * 64)
      #expect(initialFirstSet == nil)
      #expect(initialFirstClear == 0)

      let highBit = leafCount * 64 - 1
      let setZero = bits.set(0)
      let setHigh = bits.set(highBit)
      #expect(setZero)
      #expect(setHigh)
      let lowFirstSet = bits.firstSet()
      let containsHigh = bits.contains(highBit)
      let countAfterTwoSets = bits.count()
      #expect(lowFirstSet == 0)
      #expect(containsHigh)
      #expect(countAfterTwoSets == 2)
      let clearedZero = bits.clear(0)
      #expect(clearedZero)
      let highFirstSet = bits.firstSet()
      #expect(highFirstSet == highBit)

      // Fill the first leaf, then open one low bit: the clear-present tree
      // must move selection exactly rather than retaining a stale full state.
      var filled = true
      for bit in 0..<64 { filled = bits.set(bit) && filled }
      #expect(filled)
      let fullLeafFirstClear = bits.firstClear()
      #expect(fullLeafFirstClear == 64)
      let reopened = bits.clear(5)
      #expect(reopened)
      let reopenedFirstClear = bits.firstClear()
      let containsReopened = bits.contains(5)
      #expect(reopenedFirstClear == 5)
      #expect(!containsReopened)

      let negativeRefused = bits.set(-1)
      let oversizedRefused = bits.clear(leafCount * 64)
      #expect(!negativeRefused)
      #expect(!oversizedRefused)
      bits.clearAll()
      let resetCount = bits.count()
      let resetFirstSet = bits.firstSet()
      let resetFirstClear = bits.firstClear()
      #expect(resetCount == 0)
      #expect(resetFirstSet == nil)
      #expect(resetFirstClear == 0)
    }
  }

  var shortSummary = [UInt64](
    repeating: 0, count: FixedSummaryBitset.summaryWords(forLeafWords: leafCount) - 1)
  leaves.withUnsafeMutableBufferPointer { leafBuffer in
    shortSummary.withUnsafeMutableBufferPointer { summaryBuffer in
      switch FixedSummaryBitset(words: leafBuffer, summary: summaryBuffer) {
      case .none:
        break
      case .some(_):
        Issue.record("short summary storage was accepted")
      }
    }
  }
}

/// Benchmark: first-set selection does not scan the bitmap. Compare the same
/// sparse lookup work in a one-word bitmap and in one with 65,536 leaf words;
/// a scan would be tens of thousands of times slower, while tree depth adds
/// only a small bounded factor.
@Test func fixedSummaryBitsetSelectionDoesNotGrowWithCapacity() {
  let clock = ContinuousClock()
  let probes = 200_000
  func measure(leafCount: Int) -> Duration {
    var leaves = [UInt64](repeating: 0, count: leafCount)
    var summary = [UInt64](
      repeating: 0, count: FixedSummaryBitset.summaryWords(forLeafWords: leafCount))
    var best: Duration?
    leaves.withUnsafeMutableBufferPointer { leafBuffer in
      summary.withUnsafeMutableBufferPointer { summaryBuffer in
        guard var bits = FixedSummaryBitset(words: leafBuffer, summary: summaryBuffer) else {
          Issue.record("summary bitset storage was refused")
          return
        }
        let selected = leafCount * 64 - 1
        let selectedSet = bits.set(selected)
        #expect(selectedSet)
        for _ in 0..<5 {
          var hits = 0
          let elapsed = clock.measure {
            for _ in 0..<probes {
              if let bit = bits.firstSet(), bit == selected { hits += 1 }
            }
          }
          #expect(hits == probes)
          if let previous = best {
            best = min(previous, elapsed)
          } else {
            best = elapsed
          }
        }
      }
    }
    guard let best else {
      Issue.record("summary bitset benchmark did not run")
      return .zero
    }
    return best
  }
  let small = measure(leafCount: 1)
  let large = measure(leafCount: 1 << 16)
  print("summary bitset: \(probes) sparse selections in \(small) at 64 bits, \(large) at 4194304 bits")
  #expect(large < small * 20 + .milliseconds(10))
}

/// Benchmark: repeated mutation of one bit does not scan the bitmap. The
/// large case has only a few more fixed tree levels than the small case.
@Test func fixedSummaryBitsetMutationDoesNotGrowWithCapacity() {
  let clock = ContinuousClock()
  let probes = 100_000
  func measure(leafCount: Int) -> Duration {
    var leaves = [UInt64](repeating: 0, count: leafCount)
    var summary = [UInt64](
      repeating: 0, count: FixedSummaryBitset.summaryWords(forLeafWords: leafCount))
    var best: Duration?
    leaves.withUnsafeMutableBufferPointer { leafBuffer in
      summary.withUnsafeMutableBufferPointer { summaryBuffer in
        guard var bits = FixedSummaryBitset(words: leafBuffer, summary: summaryBuffer) else {
          Issue.record("summary bitset storage was refused")
          return
        }
        let selected = leafCount * 64 - 1
        for _ in 0..<5 {
          var exact = true
          let elapsed = clock.measure {
            for _ in 0..<probes {
              exact = bits.set(selected) && exact
              exact = bits.clear(selected) && exact
            }
          }
          #expect(exact)
          if let previous = best {
            best = min(previous, elapsed)
          } else {
            best = elapsed
          }
        }
      }
    }
    guard let best else {
      Issue.record("summary bitset benchmark did not run")
      return .zero
    }
    return best
  }
  let small = measure(leafCount: 1)
  let large = measure(leafCount: 1 << 16)
  print("summary bitset: \(probes) set/clear pairs in \(small) at 64 bits, \(large) at 4194304 bits")
  #expect(large < small * 20 + .milliseconds(10))
}
