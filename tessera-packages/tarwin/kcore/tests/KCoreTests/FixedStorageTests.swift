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

@Test func fixedRingBatchPrefixesAreExactAcrossWrapAndBackpressure() {
  var raw = [UInt64](repeating: 0, count: 3)
  raw.withUnsafeMutableBufferPointer { storage in
    var ring = FixedRing(storage: storage)

    let input: [UInt64] = [1, 2, 3, 4]
    let acceptedInitially = input.withUnsafeBufferPointer { ring.pushBatch($0) }
    #expect(acceptedInitially == 3)
    #expect(ring.count == 3 && ring.isFull)

    var firstOutput = [UInt64](repeating: 0xff, count: 2)
    let removedFirst = firstOutput.withUnsafeMutableBufferPointer {
      ring.popBatch(into: $0)
    }
    #expect(removedFirst == 2)
    #expect(firstOutput == [1, 2])
    #expect(ring.count == 1)

    // The live tail now wraps: capacity three, head two and one live entry
    // means the two free slots are zero and one. The short input prefix must
    // fill them in FIFO order rather than overwriting the live entry.
    let wrappedInput: [UInt64] = [4, 5, 6]
    let acceptedWrapped = wrappedInput.withUnsafeBufferPointer { ring.pushBatch($0) }
    #expect(acceptedWrapped == 2)
    #expect(ring.count == 3 && ring.isFull)

    var secondOutput = [UInt64](repeating: 0xff, count: 4)
    let removedSecond = secondOutput.withUnsafeMutableBufferPointer {
      ring.popBatch(into: $0)
    }
    #expect(removedSecond == 3)
    #expect(secondOutput == [3, 4, 5, 0xff])
    #expect(ring.count == 0 && ring.isEmpty)

    var untouched = [UInt64](repeating: 0xff, count: 2)
    let removedEmpty = untouched.withUnsafeMutableBufferPointer {
      ring.popBatch(into: $0)
    }
    #expect(removedEmpty == 0)
    #expect(untouched == [0xff, 0xff])

    let emptyInput: [UInt64] = []
    let acceptedEmpty = emptyInput.withUnsafeBufferPointer { ring.pushBatch($0) }
    #expect(acceptedEmpty == 0)
    #expect(ring.count == 0)
  }
}

@Test func fixedRingBatchOperationsRefuseZeroCapacityWithoutIndexingIt() {
  var raw: [UInt64] = []
  raw.withUnsafeMutableBufferPointer { storage in
    var ring = FixedRing(storage: storage)
    let input: [UInt64] = [1]
    let accepted = input.withUnsafeBufferPointer { ring.pushBatch($0) }
    var output: [UInt64] = [0xff]
    let removed = output.withUnsafeMutableBufferPointer { ring.popBatch(into: $0) }
    #expect(accepted == 0)
    #expect(removed == 0)
    #expect(output == [0xff])
    #expect(ring.count == 0 && ring.isEmpty && ring.isFull)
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

/// Population is part of the bitmap state, not a reporting scan that may
/// become linear when the tree is added. Drive several widths through a
/// deterministic mutation sequence and compare every count with an
/// independent flat reference, including duplicate set and clear operations.
@Test func fixedSummaryBitsetPopulationMatchesReferenceUnderChurn() {
  for leafCount in [1, 2, 63, 64, 65, 257, 1_024] {
    var leaves = [UInt64](repeating: 0, count: leafCount)
    var summary = [UInt64](
      repeating: 0, count: FixedSummaryBitset.summaryWords(forLeafWords: leafCount))
    leaves.withUnsafeMutableBufferPointer { leafBuffer in
      summary.withUnsafeMutableBufferPointer { summaryBuffer in
        guard var bits = FixedSummaryBitset(words: leafBuffer, summary: summaryBuffer) else {
          Issue.record("summary bitset storage was refused")
          return
        }
        var reference = [Bool](repeating: false, count: leafCount * 64)
        var expected = 0
        var expectedClear = leafCount * 64
        var state: UInt64 = UInt64(leafCount) &* 0x9e37_79b9_7f4a_7c15
        for step in 0..<2_000 {
          state = state &* 6364136223846793005 &+ 1442695040888963407
          let bit = Int((state >> 33) % UInt64(reference.count))
          let shouldSet = (state & 0x2000) != 0
          let accepted = shouldSet ? bits.set(bit) : bits.clear(bit)
          #expect(accepted)
          if reference[bit] != shouldSet {
            reference[bit] = shouldSet
            expected += shouldSet ? 1 : -1
            expectedClear += shouldSet ? -1 : 1
          }
          #expect(bits.count() == expected)
          #expect(bits.countSet() == expected)
          #expect(bits.countClear() == expectedClear)
          #expect(bits.count() + bits.countClear() == leafCount * 64)
          if step & 127 == 0 {
            // Repeating the same transition must not move the population.
            let repeated = shouldSet ? bits.set(bit) : bits.clear(bit)
            #expect(repeated)
            #expect(bits.count() == expected)
            #expect(bits.countClear() == expectedClear)
          }
        }
        bits.clearAll()
        #expect(bits.count() == 0)
        #expect(bits.countClear() == leafCount * 64)
      }
    }
  }
}

/// Benchmark: exact population lookup is one root-counter read. If count
/// scans leaf storage, raising the bitmap width by 65,536 times multiplies
/// the measured cost far beyond the bounded constant factor allowed here.
@Test func fixedSummaryBitsetPopulationCostDoesNotGrowWithCapacity() {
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
        let seedAccepted = bits.set(leafCount * 64 - 1)
        #expect(seedAccepted)
        for _ in 0..<5 {
          var total = 0
          let elapsed = clock.measure {
            for _ in 0..<probes { total += bits.count() + bits.countClear() }
          }
          #expect(total == probes * leafCount * 64)
          best = best.map { min($0, elapsed) } ?? elapsed
        }
      }
    }
    guard let best else {
      Issue.record("summary population benchmark did not run")
      return .zero
    }
    return best
  }
  let small = measure(leafCount: 1)
  let large = measure(leafCount: 1 << 16)
  print("summary population: \(probes) counts in \(small) at 64 bits, \(large) at 4194304 bits")
  #expect(large < small * 8 + .milliseconds(5))
}

/// Rank and select are inverse population-tree operations. Drive several
/// widths through deterministic churn and compare both against independent
/// flat-reference scans at boundaries, random positions and random ranks.
@Test func fixedSummaryBitsetRankSelectMatchReferenceUnderChurn() {
  var exact = true
  for leafCount in [1, 2, 63, 64, 65, 257, 1_024] {
    var leaves = [UInt64](repeating: 0, count: leafCount)
    var summary = [UInt64](
      repeating: 0, count: FixedSummaryBitset.summaryWords(forLeafWords: leafCount))
    leaves.withUnsafeMutableBufferPointer { leafBuffer in
      summary.withUnsafeMutableBufferPointer { summaryBuffer in
        guard var bits = FixedSummaryBitset(words: leafBuffer, summary: summaryBuffer) else {
          Issue.record("summary bitset storage was refused")
          exact = false
          return
        }
        let capacity = leafCount * 64
        var reference = [UInt64](repeating: 0, count: leafCount)
        var referencePopulation = 0
        var referenceClearPopulation = capacity
        var state = UInt64(leafCount) &* 0x9e37_79b9_7f4a_7c15
        func advance() {
          state = state &* 6364136223846793005 &+ 1442695040888963407
        }
        func referenceRank(before bit: Int) -> Int {
          var result = 0
          let fullWords = bit / 64
          for index in 0..<fullWords { result += reference[index].nonzeroBitCount }
          let inside = bit & 63
          if inside != 0 {
            result += (reference[fullWords] & ((UInt64(1) << UInt64(inside)) - 1)).nonzeroBitCount
          }
          return result
        }
        func referenceSelect(_ rank: Int) -> Int? {
          var remaining = rank
          for wordIndex in reference.indices {
            let word = reference[wordIndex]
            let population = word.nonzeroBitCount
            if remaining >= population {
              remaining -= population
              continue
            }
            for offset in 0..<64 where word & (UInt64(1) << UInt64(offset)) != 0 {
              if remaining == 0 { return wordIndex * 64 + offset }
              remaining -= 1
            }
          }
          return nil
        }
        func referenceClearRank(before bit: Int) -> Int {
          var result = 0
          let fullWords = bit / 64
          for index in 0..<fullWords { result += (~reference[index]).nonzeroBitCount }
          let inside = bit & 63
          if inside != 0 {
            result += ((~reference[fullWords]) & ((UInt64(1) << UInt64(inside)) - 1)).nonzeroBitCount
          }
          return result
        }
        func referenceClearSelect(_ rank: Int) -> Int? {
          var remaining = rank
          for wordIndex in reference.indices {
            let word = ~reference[wordIndex]
            let population = word.nonzeroBitCount
            if remaining >= population {
              remaining -= population
              continue
            }
            for offset in 0..<64 where word & (UInt64(1) << UInt64(offset)) != 0 {
              if remaining == 0 { return wordIndex * 64 + offset }
              remaining -= 1
            }
          }
          return nil
        }

        exact = exact && bits.rank(before: 0) == 0
        exact = exact && bits.rank(before: capacity) == 0
        exact = exact && bits.rank(before: -1) == nil
        exact = exact && bits.rank(before: capacity + 1) == nil
        exact = exact && bits.select(0) == nil
        exact = exact && bits.rankClear(before: 0) == 0
        exact = exact && bits.rankClear(before: capacity) == capacity
        exact = exact && bits.rankClear(before: -1) == nil
        exact = exact && bits.rankClear(before: capacity + 1) == nil
        exact = exact && bits.selectClear(0) == 0
        exact = exact && bits.selectClear(capacity) == nil

        for step in 0..<1_200 {
          advance()
          let bit = Int((state >> 33) % UInt64(capacity))
          let referenceWord = bit / 64
          let referenceMask = UInt64(1) << UInt64(bit & 63)
          let referenceWasSet = reference[referenceWord] & referenceMask != 0
          if (state & 0x4000) != 0 {
            exact = bits.set(bit) && exact
            reference[referenceWord] |= referenceMask
            if !referenceWasSet {
              referencePopulation += 1
              referenceClearPopulation -= 1
            }
          } else {
            exact = bits.clear(bit) && exact
            reference[referenceWord] &= ~referenceMask
            if referenceWasSet {
              referencePopulation -= 1
              referenceClearPopulation += 1
            }
          }

          advance()
          let query = step % 5 == 0
            ? capacity
            : Int((state >> 32) % UInt64(capacity + 1))
          let expectedRank = referenceRank(before: query)
          exact = exact && bits.rank(before: query) == expectedRank
          exact = exact && bits.rankSet(before: query) == expectedRank
          let expectedClearRank = referenceClearRank(before: query)
          exact = exact && bits.rankClear(before: query) == expectedClearRank
          exact = exact && expectedRank + expectedClearRank == query

          let population = referencePopulation
          if population != 0 {
            advance()
            let rank = Int((state >> 35) % UInt64(population))
            exact = exact && bits.select(rank) == referenceSelect(rank)
            exact = exact && bits.selectSet(rank) == referenceSelect(rank)
            if let selected = bits.select(rank) {
              exact = exact && bits.rank(before: selected) == rank
            } else {
              exact = false
            }
          }
          exact = exact && bits.select(population) == nil

          let clearPopulation = referenceClearPopulation
          if clearPopulation != 0 {
            advance()
            let clearRank = Int((state >> 35) % UInt64(clearPopulation))
            exact = exact && bits.selectClear(clearRank) == referenceClearSelect(clearRank)
            if let selected = bits.selectClear(clearRank) {
              exact = exact && bits.rankClear(before: selected) == clearRank
            } else {
              exact = false
            }
          }
          exact = exact && bits.selectClear(clearPopulation) == nil
          exact = exact && bits.countSet() + bits.countClear() == capacity
        }
      }
    }
  }
  #expect(exact)
}

/// Benchmark: rank/select use the population tree rather than scanning leaf
/// storage. The large bitmap is 65,536 times wider than the small one; a
/// leaf scan would grow by that factor, while the tree adds only a few fixed
/// 64-way levels.
@Test func fixedSummaryBitsetRankSelectCostDoesNotScanCapacity() {
  let clock = ContinuousClock()
  let probes = 100_000
  var exact = true
  func measure(leafCount: Int) -> Duration {
    var leaves = [UInt64](repeating: 0, count: leafCount)
    var summary = [UInt64](
      repeating: 0, count: FixedSummaryBitset.summaryWords(forLeafWords: leafCount))
    var best: Duration?
    leaves.withUnsafeMutableBufferPointer { leafBuffer in
      summary.withUnsafeMutableBufferPointer { summaryBuffer in
        guard var bits = FixedSummaryBitset(words: leafBuffer, summary: summaryBuffer) else {
          Issue.record("summary rank/select benchmark storage was refused")
          return
        }
        let high = leafCount * 64 - 1
        exact = bits.set(high) && exact
        for _ in 0..<5 {
          var hits = 0
          let elapsed = clock.measure {
            for _ in 0..<probes {
              if bits.rank(before: high) == 0, bits.select(0) == high,
                bits.rankClear(before: high) == high,
                bits.selectClear(high - 1) == high - 1
              { hits += 1 }
            }
          }
          exact = hits == probes && exact
          best = best.map { min($0, elapsed) } ?? elapsed
        }
      }
    }
    guard let best else {
      Issue.record("summary rank/select benchmark did not run")
      return .zero
    }
    return best
  }
  let small = measure(leafCount: 1)
  let large = measure(leafCount: 1 << 16)
  print("summary rank/select: \(probes) pairs in \(small) at 64 bits, \(large) at 4194304 bits")
  #expect(exact && large < small * 24 + .milliseconds(10))
}

/// Formation over already seeded leaves is a parity problem: every query and
/// every later incremental mutation must behave as if the bitmap had been
/// built by setting exactly those bits one at a time. Corrupting one summary
/// lane must be visible to the quiescent validator, and rebuilding must make
/// the authoritative leaves and all three trees agree again.
@Test func fixedSummaryBitsetPreservingFormationMatchesReferenceAndRebuilds() {
  var exact = true
  for leafCount in [1, 2, 63, 64, 65, 257] {
    let capacity = leafCount * 64
    var leaves = [UInt64](repeating: 0, count: leafCount)
    var seed = UInt64(leafCount) &* 0x9e37_79b9_7f4a_7c15
    for index in leaves.indices {
      seed ^= seed << 13
      seed ^= seed >> 7
      seed ^= seed << 17
      leaves[index] = seed
    }
    // Force the three leaf states a selection tree must distinguish: a full
    // leaf where there is one, an empty leaf and a final leaf with both a
    // set high bit and at least one clear bit.
    if leafCount > 1 { leaves[0] = UInt64.max }
    if leafCount > 2 { leaves[1] = 0 }
    leaves[leafCount - 1] |= UInt64(1) << 63
    leaves[leafCount - 1] &= ~(UInt64(1) << 1)
    var reference = leaves
    var summary = [UInt64](
      repeating: 0, count: FixedSummaryBitset.summaryWords(forLeafWords: leafCount))

    leaves.withUnsafeMutableBufferPointer { leafBuffer in
      summary.withUnsafeMutableBufferPointer { summaryBuffer in
        guard var bits = FixedSummaryBitset(
          preservingWords: leafBuffer, summary: summaryBuffer)
        else {
          Issue.record("preserving summary bitset storage was refused")
          exact = false
          return
        }

        func referencePopulation() -> Int {
          var population = 0
          for word in reference { population += word.nonzeroBitCount }
          return population
        }
        func referenceRank(before bit: Int) -> Int {
          var result = 0
          let fullWords = bit / 64
          for index in 0..<fullWords { result += reference[index].nonzeroBitCount }
          let inside = bit & 63
          if inside != 0 {
            result += (reference[fullWords] & ((UInt64(1) << UInt64(inside)) - 1)).nonzeroBitCount
          }
          return result
        }
        func referenceSelect(_ rank: Int) -> Int? {
          var remaining = rank
          for wordIndex in reference.indices {
            let word = reference[wordIndex]
            let population = word.nonzeroBitCount
            if remaining >= population {
              remaining -= population
              continue
            }
            for offset in 0..<64 where word & (UInt64(1) << UInt64(offset)) != 0 {
              if remaining == 0 { return wordIndex * 64 + offset }
              remaining -= 1
            }
          }
          return nil
        }
        func referenceClearSelect(_ rank: Int) -> Int? {
          var remaining = rank
          for wordIndex in reference.indices {
            let word = ~reference[wordIndex]
            let population = word.nonzeroBitCount
            if remaining >= population {
              remaining -= population
              continue
            }
            for offset in 0..<64 where word & (UInt64(1) << UInt64(offset)) != 0 {
              if remaining == 0 { return wordIndex * 64 + offset }
              remaining -= 1
            }
          }
          return nil
        }
        func referenceFirst(set wanted: Bool) -> Int? {
          for wordIndex in reference.indices {
            let word = wanted ? reference[wordIndex] : ~reference[wordIndex]
            if word != 0 { return wordIndex * 64 + word.trailingZeroBitCount }
          }
          return nil
        }

        exact = bits.validate() && exact
        exact = bits.count() == referencePopulation() && exact
        exact = bits.countClear() == capacity - referencePopulation() && exact
        exact = bits.firstSet() == referenceFirst(set: true) && exact
        exact = bits.firstClear() == referenceFirst(set: false) && exact
        for query in [0, 1, 2, 63, 64, 65, capacity / 2, capacity - 1, capacity]
        where query <= capacity {
          let setRank = referenceRank(before: query)
          exact = bits.rank(before: query) == setRank && exact
          exact = bits.rankSet(before: query) == setRank && exact
          exact = bits.rankClear(before: query) == query - setRank && exact
        }
        let initialPopulation = referencePopulation()
        for rank in [0, initialPopulation / 2, initialPopulation - 1] where rank >= 0 {
          exact = bits.select(rank) == referenceSelect(rank) && exact
          exact = bits.selectSet(rank) == referenceSelect(rank) && exact
        }
        let initialClearPopulation = capacity - initialPopulation
        for rank in [0, initialClearPopulation / 2, initialClearPopulation - 1] where rank >= 0 {
          exact = bits.selectClear(rank) == referenceClearSelect(rank) && exact
        }

        // Incremental mutation after formation must repair the same trees
        // the rebuild produced, rather than relying on a freshly zeroed
        // bitmap shape.
        var state = UInt64(leafCount) &* 0xd6e8_feb8_6659_fd93
        for step in 0..<240 {
          state = state &* 6364136223846793005 &+ 1442695040888963407
          let bit = Int((state >> 33) % UInt64(capacity))
          let leaf = bit / 64
          let mask = UInt64(1) << UInt64(bit & 63)
          if (state & 0x8000) != 0 {
            exact = bits.set(bit) && exact
            reference[leaf] |= mask
          } else {
            exact = bits.clear(bit) && exact
            reference[leaf] &= ~mask
          }
          if step % 37 == 0 {
            let query = Int((state >> 41) % UInt64(capacity + 1))
            let setRank = referenceRank(before: query)
            exact = bits.rank(before: query) == setRank && exact
            exact = bits.rankClear(before: query) == query - setRank && exact
          }
        }
        exact = bits.count() == referencePopulation() && exact
        exact = bits.countClear() == capacity - referencePopulation() && exact
        exact = bits.firstSet() == referenceFirst(set: true) && exact
        exact = bits.firstClear() == referenceFirst(set: false) && exact
        exact = bits.validate() && exact

        // The validator is evidence only if it notices a lane that no longer
        // describes the leaves. Rebuilding must restore behavior rather than
        // masking the corruption behind the still-authoritative leaf bits.
        summaryBuffer[0] ^= 1
        exact = !bits.validate() && exact
        bits.rebuildSummaryFromLeaves()
        exact = bits.validate() && exact
        summaryBuffer[FixedSummaryBitset.summaryWords(forLeafWords: leafCount) - 1] ^= 1
        exact = !bits.validate() && exact
        bits.rebuildSummaryFromLeaves()
        exact = bits.validate() && exact
        exact = bits.count() == referencePopulation() && exact
        exact = bits.countClear() == capacity - referencePopulation() && exact
        exact = bits.firstSet() == referenceFirst(set: true) && exact
        exact = bits.firstClear() == referenceFirst(set: false) && exact
        let finalPopulation = referencePopulation()
        if finalPopulation != 0 {
          let rank = finalPopulation / 2
          exact = bits.select(rank) == referenceSelect(rank) && exact
        }
        let finalClearPopulation = capacity - finalPopulation
        if finalClearPopulation != 0 {
          let rank = finalClearPopulation / 2
          exact = bits.selectClear(rank) == referenceClearSelect(rank) && exact
        }
      }
    }
  }
  #expect(exact)
}

/// Benchmark: rebuilding is a controlled formation/deserialization pass over
/// authoritative leaves, so it must remain linear in their width. A quadratic
/// scan of summaries against leaves would multiply cost by the 64-times width
/// ratio again here; the generous bound admits cache and scheduler noise while
/// excluding that shape.
@Test func fixedSummaryBitsetRebuildCostTracksLeafWidthNotWidthSquared() {
  let clock = ContinuousClock()
  let repetitions = 5_000
  var exact = true
  func measure(leafCount: Int) -> Duration {
    var leaves = [UInt64](repeating: 0xaa55_aa55_aa55_aa55, count: leafCount)
    var summary = [UInt64](
      repeating: 0, count: FixedSummaryBitset.summaryWords(forLeafWords: leafCount))
    var best: Duration?
    leaves.withUnsafeMutableBufferPointer { leafBuffer in
      summary.withUnsafeMutableBufferPointer { summaryBuffer in
        guard var bits = FixedSummaryBitset(
          preservingWords: leafBuffer, summary: summaryBuffer)
        else {
          Issue.record("summary rebuild benchmark storage was refused")
          exact = false
          return
        }
        for round in 0..<5 {
          let elapsed = clock.measure {
            for step in 0..<repetitions {
              leafBuffer[step % leafCount] ^= UInt64(1) << UInt64((step + round) & 63)
              bits.rebuildSummaryFromLeaves()
            }
          }
          exact = bits.validate() && exact
          best = best.map { min($0, elapsed) } ?? elapsed
        }
      }
    }
    guard let best else {
      Issue.record("summary rebuild benchmark did not run")
      return .zero
    }
    return best
  }
  let small = measure(leafCount: 64)
  let large = measure(leafCount: 4_096)
  print("summary rebuild: \(repetitions) rebuilds in \(small) at 64 leaves, \(large) at 4096 leaves")
  #expect(exact && large < small * 192 + .milliseconds(2))
}

/// The preserving form has exactly the same fail-closed storage-shape rule
/// as the zeroing form: a summary too small for the leaf width is not a
/// bitmap with approximate indexes.
@Test func fixedSummaryBitsetPreservingFormationRefusesShortSummary() {
  let leafCount = 65
  var leaves = [UInt64](repeating: 0, count: leafCount)
  var shortSummary = [UInt64](
    repeating: 0, count: FixedSummaryBitset.summaryWords(forLeafWords: leafCount) - 1)
  leaves.withUnsafeMutableBufferPointer { leafBuffer in
    shortSummary.withUnsafeMutableBufferPointer { summaryBuffer in
      if case .some = FixedSummaryBitset(
        preservingWords: leafBuffer, summary: summaryBuffer)
      {
        Issue.record("preserving formation accepted short summary storage")
      }
    }
  }
}

@Test func fixedSummaryBitsetExactRunClaimsAndReleasesAcrossWords() {
  let leafCount = 4
  var leaves = [UInt64](repeating: 0, count: leafCount)
  var summary = [UInt64](
    repeating: 0, count: FixedSummaryBitset.summaryWords(forLeafWords: leafCount))
  leaves.withUnsafeMutableBufferPointer { leafBuffer in
    summary.withUnsafeMutableBufferPointer { summaryBuffer in
      guard var bits = FixedSummaryBitset(words: leafBuffer, summary: summaryBuffer) else {
        Issue.record("valid summary run storage was refused")
        return
      }
      let capacity = bits.capacity
      var exact = capacity == 256
      exact = bits.firstClearRun(length: capacity) == 0 && exact
      exact = bits.firstClearRun(length: capacity, alignment: 64) == 0 && exact
      exact = bits.firstClearRun(length: capacity + 1) == nil && exact
      exact = bits.firstClearRun(length: 0) == nil && exact
      exact = bits.firstClearRun(length: 1, alignment: 0) == nil && exact
      exact = bits.firstClearRun(length: 1, alignment: 3) == nil && exact

      exact = !bits.claimRun(start: -1, length: 1) && exact
      exact = !bits.claimRun(start: 0, length: 0) && exact
      exact = !bits.claimRun(start: capacity - 1, length: 2) && exact
      exact = !bits.clearRun(start: capacity, length: 1) && exact

      // Bits three through 127 cross three leaf-word boundaries while ending
      // exactly at the end of leaf one. The exact mask must not touch bit two
      // or bit 128.
      exact = bits.claimRun(start: 3, length: 125) && exact
      exact = bits.count() == 125 && exact
      exact = bits.contains(3) && bits.contains(64) && bits.contains(127) && exact
      exact = !bits.contains(2) && !bits.contains(128) && exact
      exact = bits.firstClearRun(length: 2) == 0 && exact
      exact = bits.validate() && exact

      // A blocked exact claim is failure-atomic in this serialized bitmap:
      // even its disjoint prefix must remain clear after refusal.
      exact = !bits.claimRun(start: 2, length: 4) && exact
      exact = !bits.contains(2) && exact
      exact = bits.count() == 125 && exact

      exact = bits.clearRun(start: 3, length: 125) && exact
      exact = bits.count() == 0 && bits.countClear() == capacity && exact
      exact = bits.firstClearRun(length: capacity) == 0 && exact
      exact = bits.validate() && exact

      // A run ending at capacity is valid, including its exact full final
      // leaf. Releasing the same geometry restores the tail exactly.
      exact = bits.claimRun(start: 128, length: 128) && exact
      exact = bits.count() == 128 && exact
      exact = bits.firstClear() == 0 && exact
      exact = bits.firstClearRun(length: 129) == nil && exact
      exact = bits.clearRun(start: 128, length: 128) && exact
      exact = bits.count() == 0 && bits.validate() && exact
      #expect(exact)
    }
  }
}

@Test func fixedSummaryBitsetAlignedFirstFitIsLowestFirst() {
  let leafCount = 5
  var leaves = [UInt64](repeating: 0, count: leafCount)
  var summary = [UInt64](
    repeating: 0, count: FixedSummaryBitset.summaryWords(forLeafWords: leafCount))
  leaves.withUnsafeMutableBufferPointer { leafBuffer in
    summary.withUnsafeMutableBufferPointer { summaryBuffer in
      guard var bits = FixedSummaryBitset(words: leafBuffer, summary: summaryBuffer) else {
        Issue.record("valid aligned summary storage was refused")
        return
      }
      var exact = true
      exact = bits.firstClearRun(length: 1, alignment: 512) == 0 && exact

      // Leave clear fragments at bit 16 (length eight), bit 32 (length 31)
      // and bit 64 onward. For length 32 and alignment 32 the middle fragment
      // is too short after alignment, so the first valid candidate is 64.
      exact = bits.claimRun(start: 0, length: 16) && exact
      exact = bits.claimRun(start: 24, length: 8) && exact
      exact = bits.claimRun(start: 63, length: 1) && exact
      exact = bits.firstClearRun(length: 32, alignment: 32) == 64 && exact
      exact = bits.firstClearRun(length: 8, alignment: 16) == 16 && exact
      exact = bits.firstClearRun(length: 31, alignment: 32) == 32 && exact

      exact = bits.claimFirstClearRun(length: 32, alignment: 32) == 64 && exact
      exact = bits.contains(64) && bits.contains(95) && !bits.contains(96) && exact
      exact = bits.firstClearRun(length: 32, alignment: 32) == 96 && exact
      exact = bits.validate() && exact

      // Bit index zero remains aligned for a valid alignment wider than the
      // bitmap; once that bit is occupied no second aligned position exists
      // inside this capacity. Malformed power-of-two geometry is not valid.
      exact = bits.firstClearRun(length: 1, alignment: 512) == nil && exact
      exact = bits.firstClearRun(length: 1, alignment: 6) == nil && exact
      #expect(exact)
    }
  }
}

@Test func fixedSummaryBitsetRunOperationsMatchReferenceUnderChurn() {
  let leafCount = 10
  let capacity = leafCount * 64
  var reference = [UInt64](repeating: 0, count: leafCount)
  var leaves = [UInt64](repeating: 0, count: leafCount)
  var summary = [UInt64](
    repeating: 0, count: FixedSummaryBitset.summaryWords(forLeafWords: leafCount))

  func referenceContains(_ bit: Int) -> Bool {
    reference[bit / 64] & (UInt64(1) << UInt64(bit & 63)) != 0
  }
  func referenceSet(_ bit: Int) {
    reference[bit / 64] |= UInt64(1) << UInt64(bit & 63)
  }
  func referenceClear(_ bit: Int) {
    reference[bit / 64] &= ~(UInt64(1) << UInt64(bit & 63))
  }
  func referenceClaim(start: Int, length: Int) -> Bool {
    guard start >= 0, length > 0, length <= capacity - start else { return false }
    for bit in start..<(start + length) where referenceContains(bit) { return false }
    for bit in start..<(start + length) { referenceSet(bit) }
    return true
  }
  func referenceClearRun(start: Int, length: Int) -> Bool {
    guard start >= 0, length > 0, length <= capacity - start else { return false }
    for bit in start..<(start + length) { referenceClear(bit) }
    return true
  }
  func referenceFirst(length: Int, alignment: Int) -> Int? {
    guard length > 0, length <= capacity, alignment > 0,
      alignment & (alignment - 1) == 0
    else { return nil }
    var start = 0
    while start <= capacity - length {
      if start % alignment == 0 {
        var clear = true
        for bit in start..<(start + length) where referenceContains(bit) {
          clear = false
          break
        }
        if clear { return start }
      }
      start += 1
    }
    return nil
  }
  func referencePopulation() -> Int {
    var total = 0
    for word in reference { total += word.nonzeroBitCount }
    return total
  }

  leaves.withUnsafeMutableBufferPointer { leafBuffer in
    summary.withUnsafeMutableBufferPointer { summaryBuffer in
      guard var bits = FixedSummaryBitset(words: leafBuffer, summary: summaryBuffer) else {
        Issue.record("valid churn summary storage was refused")
        return
      }
      var exact = true
      var state = UInt64(0x9e37_79b9_7f4a_7c15)
      for step in 0..<1_200 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        let length = Int((state >> 17) % 49) + 1
        let start = Int((state >> 33) % UInt64(capacity + 8)) - 4
        switch step % 5 {
        case 0, 1:
          let expected = referenceClaim(start: start, length: length)
          exact = bits.claimRun(start: start, length: length) == expected && exact
        case 2:
          let expected = referenceClearRun(start: start, length: length)
          exact = bits.clearRun(start: start, length: length) == expected && exact
        case 3:
          let alignment = 1 << Int((state >> 49) % 7)
          exact = bits.firstClearRun(length: length, alignment: alignment)
            == referenceFirst(length: length, alignment: alignment) && exact
        default:
          let alignment = 1 << Int((state >> 49) % 7)
          let expected = referenceFirst(length: length, alignment: alignment)
          let claimed = bits.claimFirstClearRun(length: length, alignment: alignment)
          exact = claimed == expected && exact
          if let expected {
            for bit in expected..<(expected + length) { referenceSet(bit) }
          }
        }
        if step % 61 == 0 {
          exact = bits.count() == referencePopulation() && exact
          exact = bits.countClear() == capacity - referencePopulation() && exact
          exact = bits.validate() && exact
        }
      }
      exact = bits.count() == referencePopulation() && exact
      exact = bits.validate() && exact
      #expect(exact)
    }
  }
}

@Test func fixedSummaryBitsetRunsCrossDeepPopulationSubtreeBoundaries() {
  let leafCount = 4_200
  let boundary = 4_096 * 64
  var leaves = [UInt64](repeating: 0, count: leafCount)
  var summary = [UInt64](
    repeating: 0, count: FixedSummaryBitset.summaryWords(forLeafWords: leafCount))
  leaves.withUnsafeMutableBufferPointer { leafBuffer in
    summary.withUnsafeMutableBufferPointer { summaryBuffer in
      guard var bits = FixedSummaryBitset(words: leafBuffer, summary: summaryBuffer) else {
        Issue.record("deep summary storage was refused")
        return
      }
      var exact = true
      // Occupy everything before the deep 64-by-64 leaf-node boundary. The
      // crossing extent is then both visible to first-fit scanning and exact
      // evidence that clear-run state survives population-subtree edges.
      exact = bits.claimRun(start: 0, length: boundary - 32) && exact
      exact = bits.claimRun(start: boundary - 32, length: 96) && exact
      exact = bits.contains(boundary - 32) && bits.contains(boundary) && exact
      exact = bits.contains(boundary + 63) && !bits.contains(boundary + 64) && exact
      exact = bits.validate() && exact
      exact = bits.firstClearRun(length: 96) == boundary + 64 && exact
      exact = bits.clearRun(start: boundary - 32, length: 96) && exact
      exact = bits.claimFirstClearRun(length: 96) == boundary - 32 && exact
      exact = bits.count() == boundary + 64 && bits.validate() && exact
      #expect(exact)
    }
  }
}

/// Benchmark: tree-guided contiguous-run search must skip completely
/// allocated subtrees. Both shapes place the same first clear candidate after
/// 32 allocated leaf words; the larger bitmap adds only bounded tree depth,
/// not width-proportional scanning, unless fragmentation forces leaf detail.
@Test func fixedSummaryBitsetRunSearchDoesNotScanWholeCapacity() {
  let clock = ContinuousClock()
  let probes = 20_000
  var exact = true
  func measure(leafCount: Int) -> Duration {
    var leaves = [UInt64](repeating: 0, count: leafCount)
    var summary = [UInt64](
      repeating: 0, count: FixedSummaryBitset.summaryWords(forLeafWords: leafCount))
    var best: Duration?
    leaves.withUnsafeMutableBufferPointer { leafBuffer in
      summary.withUnsafeMutableBufferPointer { summaryBuffer in
        guard var bits = FixedSummaryBitset(words: leafBuffer, summary: summaryBuffer) else {
          Issue.record("run-search benchmark storage was refused")
          exact = false
          return
        }
        exact = bits.claimRun(start: 0, length: 32 * 64) && exact
        for _ in 0..<5 {
          var hits = 0
          let elapsed = clock.measure {
            for _ in 0..<probes {
              if bits.firstClearRun(length: 64, alignment: 64) == 32 * 64 { hits += 1 }
            }
          }
          exact = hits == probes && exact
          best = best.map { min($0, elapsed) } ?? elapsed
        }
      }
    }
    guard let best else {
      Issue.record("run-search benchmark did not run")
      return .zero
    }
    return best
  }
  let small = measure(leafCount: 64)
  let large = measure(leafCount: 4_096)
  print("summary run search: \(probes) probes in \(small) at 64 leaves, \(large) at 4096 leaves")
  #expect(exact && large < small * 96 + .milliseconds(2))
}

@Test func fixedSummaryBitsetRunsUsePreservedAndRebuiltOwnership() {
  let leafCount = 3
  var leaves = [UInt64](repeating: 0, count: leafCount)
  leaves[0] = 0x0000_0000_0000_00ff
  leaves[1] = UInt64.max
  leaves[2] = 0xf000_0000_0000_0000
  var summary = [UInt64](
    repeating: 0xaa, count: FixedSummaryBitset.summaryWords(forLeafWords: leafCount))
  leaves.withUnsafeMutableBufferPointer { leafBuffer in
    summary.withUnsafeMutableBufferPointer { summaryBuffer in
      guard var bits = FixedSummaryBitset(
        preservingWords: leafBuffer, summary: summaryBuffer)
      else {
        Issue.record("preserved run storage was refused")
        return
      }
      var exact = bits.validate()
      exact = bits.firstClearRun(length: 56) == 8 && exact
      exact = bits.claimFirstClearRun(length: 56) == 8 && exact
      exact = bits.count() == 64 + 8 + 56 + 4 && exact
      exact = bits.firstClearRun(length: 60) == 128 && exact

      // Debug recovery of leaf state is controlled ownership formation too:
      // after rebuilding over the mutated authoritative leaves, run selection
      // must use exactly the repaired trees rather than stale pre-rebuild
      // population lanes.
      leafBuffer[1] = 0
      bits.rebuildSummaryFromLeaves()
      exact = bits.validate() && exact
      exact = bits.firstClearRun(length: 64) == 64 && exact
      exact = bits.claimRun(start: 64, length: 64) && exact
      exact = bits.count() == 64 + 8 + 56 + 4 && exact
      exact = bits.clearRun(start: 64, length: 64) && exact
      exact = bits.count() == 64 + 4 && exact
      exact = bits.validate() && exact
      #expect(exact)
    }
  }
}

@Test func fixedBitsetExactRunClaimsAndReleasesAcrossWords() {
  var raw = [UInt64](repeating: 0, count: 4)
  raw.withUnsafeMutableBufferPointer { words in
    var bits = FixedBitset(words: words)
    let capacity = bits.capacity
    var exact = capacity == 256
    exact = bits.countSet() == 0 && bits.countClear() == capacity && exact
    exact = bits.firstClearRun(length: capacity) == 0 && exact
    exact = bits.firstClearRun(length: capacity, alignment: 64) == 0 && exact
    exact = bits.firstClearRun(length: capacity + 1) == nil && exact
    exact = bits.firstClearRun(length: 0) == nil && exact
    exact = bits.firstClearRun(length: 1, alignment: 0) == nil && exact
    exact = bits.firstClearRun(length: 1, alignment: 3) == nil && exact

    exact = !bits.claimRun(start: -1, length: 1) && exact
    exact = !bits.claimRun(start: 0, length: 0) && exact
    exact = !bits.claimRun(start: capacity - 1, length: 2) && exact
    exact = !bits.clearRun(start: capacity, length: 1) && exact
    exact = !bits.clearRun(start: 0, length: 0) && exact

    // Bits three through 127 cross three leaf-word boundaries while ending
    // exactly at the end of leaf one. The exact mask must not touch bit two
    // or bit 128.
    exact = bits.claimRun(start: 3, length: 125) && exact
    exact = bits.countSet() == 125 && exact
    exact = bits.contains(3) && bits.contains(64) && bits.contains(127) && exact
    exact = !bits.contains(2) && !bits.contains(128) && exact
    exact = bits.firstClearRun(length: 2) == 0 && exact

    // A blocked exact claim is failure-atomic in this serialized bitmap:
    // even its disjoint prefix must remain clear after refusal.
    exact = !bits.claimRun(start: 2, length: 4) && exact
    exact = !bits.contains(2) && exact
    exact = bits.countSet() == 125 && exact

    exact = bits.clearRun(start: 3, length: 125) && exact
    exact = bits.countSet() == 0 && bits.countClear() == capacity && exact
    exact = bits.firstClearRun(length: capacity) == 0 && exact

    // A run ending at capacity is valid, including its exact full final
    // leaf. Releasing the same geometry restores the tail exactly.
    exact = bits.claimRun(start: 128, length: 128) && exact
    exact = bits.countSet() == 128 && exact
    exact = bits.firstClear() == 0 && exact
    exact = bits.firstClearRun(length: 129) == nil && exact
    exact = bits.clearRun(start: 128, length: 128) && exact
    exact = bits.countSet() == 0 && exact
    #expect(exact)
  }
}

@Test func fixedBitsetAlignedFirstFitIsLowestFirst() {
  var raw = [UInt64](repeating: 0, count: 5)
  raw.withUnsafeMutableBufferPointer { words in
    var bits = FixedBitset(words: words)
    var exact = true
    exact = bits.firstClearRun(length: 1, alignment: 512) == 0 && exact

    // Leave clear fragments at bit 16 (length eight), bit 32 (length 31)
    // and bit 64 onward. For length 32 and alignment 32 the middle fragment
    // is too short after alignment, so the first valid candidate is 64.
    exact = bits.claimRun(start: 0, length: 16) && exact
    exact = bits.claimRun(start: 24, length: 8) && exact
    exact = bits.claimRun(start: 63, length: 1) && exact
    exact = bits.firstClearRun(length: 32, alignment: 32) == 64 && exact
    exact = bits.firstClearRun(length: 8, alignment: 16) == 16 && exact
    exact = bits.firstClearRun(length: 31, alignment: 32) == 32 && exact

    exact = bits.claimFirstClearRun(length: 32, alignment: 32) == 64 && exact
    exact = bits.contains(64) && bits.contains(95) && !bits.contains(96) && exact
    exact = bits.firstClearRun(length: 32, alignment: 32) == 96 && exact

    // Bit index zero remains aligned for a valid alignment wider than the
    // bitmap; once that bit is occupied no second aligned position exists
    // inside this capacity. Malformed power-of-two geometry is not valid.
    exact = bits.firstClearRun(length: 1, alignment: 512) == nil && exact
    exact = bits.firstClearRun(length: 1, alignment: 6) == nil && exact

    // Claiming the first fragment moves the next scan to the middle
    // fragment's aligned start; releasing the first fragment reopens exactly
    // that position for the lowest-first scan.
    exact = bits.claimFirstClearRun(length: 8, alignment: 16) == 16 && exact
    exact = bits.firstClearRun(length: 8, alignment: 16) == 32 && exact
    exact = bits.clearRun(start: 16, length: 8) && exact
    exact = bits.firstClearRun(length: 8, alignment: 16) == 16 && exact
    #expect(exact)
  }
}

@Test func fixedBitsetRunOperationsMatchReferenceUnderChurn() {
  let leafCount = 10
  let capacity = leafCount * 64
  var reference = [UInt64](repeating: 0, count: leafCount)
  var raw = [UInt64](repeating: 0, count: leafCount)

  func referenceContains(_ bit: Int) -> Bool {
    reference[bit / 64] & (UInt64(1) << UInt64(bit & 63)) != 0
  }
  func referenceSet(_ bit: Int) {
    reference[bit / 64] |= UInt64(1) << UInt64(bit & 63)
  }
  func referenceClear(_ bit: Int) {
    reference[bit / 64] &= ~(UInt64(1) << UInt64(bit & 63))
  }
  func referenceClaim(start: Int, length: Int) -> Bool {
    guard start >= 0, length > 0, length <= capacity - start else { return false }
    for bit in start..<(start + length) where referenceContains(bit) { return false }
    for bit in start..<(start + length) { referenceSet(bit) }
    return true
  }
  func referenceClearRun(start: Int, length: Int) -> Bool {
    guard start >= 0, length > 0, length <= capacity - start else { return false }
    for bit in start..<(start + length) { referenceClear(bit) }
    return true
  }
  func referenceFirst(length: Int, alignment: Int) -> Int? {
    guard length > 0, length <= capacity, alignment > 0,
      alignment & (alignment - 1) == 0
    else { return nil }
    var start = 0
    while start <= capacity - length {
      if start % alignment == 0 {
        var clear = true
        for bit in start..<(start + length) where referenceContains(bit) {
          clear = false
          break
        }
        if clear { return start }
      }
      start += 1
    }
    return nil
  }
  func referencePopulation() -> Int {
    var total = 0
    for word in reference { total += word.nonzeroBitCount }
    return total
  }

  raw.withUnsafeMutableBufferPointer { words in
    var bits = FixedBitset(words: words)
    var exact = true
    var state: UInt64 = 0x243f_6a88_85a3_08d3
    func draw() -> UInt64 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return state >> 11
    }
    for _ in 0..<2_000 {
      let alignment = 1 << Int(draw() % 5)
      switch draw() % 3 {
      case 0:
        let length = 1 + Int(draw() % 90)
        let start = referenceFirst(length: length, alignment: alignment)
        exact = bits.firstClearRun(length: length, alignment: alignment) == start && exact
        if let start {
          exact = bits.claimFirstClearRun(length: length, alignment: alignment) == start && exact
          for bit in start..<(start + length) { referenceSet(bit) }
        } else {
          exact = bits.claimFirstClearRun(length: length, alignment: alignment) == nil && exact
        }
      case 1:
        let start = Int(draw() % UInt64(capacity))
        let length = 1 + Int(draw() % 70)
        exact = bits.claimRun(start: start, length: length) == referenceClaim(start: start, length: length) && exact
      default:
        let start = Int(draw() % UInt64(capacity))
        let length = 1 + Int(draw() % 70)
        exact = bits.clearRun(start: start, length: length) == referenceClearRun(start: start, length: length) && exact
      }
      exact = bits.countSet() == referencePopulation() && exact
      exact = bits.countClear() == capacity - referencePopulation() && exact
      for bit in 0..<capacity {
        exact = bits.contains(bit) == referenceContains(bit) && exact
      }
    }
    #expect(exact)
  }
}

@Test func fixedBitsetClearAllRestoresExactEmptiness() {
  var raw = [UInt64](repeating: 0, count: 3)
  raw.withUnsafeMutableBufferPointer { words in
    var bits = FixedBitset(words: words)
    var exact = bits.claimRun(start: 5, length: 120)
    exact = bits.claimRun(start: 180, length: 12) && exact
    exact = bits.countSet() == 132 && exact
    bits.clearAll()
    exact = bits.countSet() == 0 && exact
    exact = bits.countClear() == bits.capacity && exact
    exact = bits.firstSet() == nil && exact
    exact = bits.firstClearRun(length: bits.capacity) == 0 && exact
    #expect(exact)
  }
}

/// Benchmark: first-fit run selection prunes fully allocated subtrees through
/// the exact clear-population tree rather than scanning them. With the lower
/// half of the bitmap claimed, the candidate sits at the midpoint, so a scan
/// that walked the allocated prefix leaf by leaf would grow with the capacity
/// ratio between the two shapes; tree pruning keeps the cost at the boundary
/// path and the first clear subtree instead.
@Test func fixedSummaryBitsetRunSearchSkipsAllocatedSubtrees() {
  let clock = ContinuousClock()
  let probes = 5_000
  var exact = true
  func measure(leafCount: Int) -> Duration {
    var leaves = [UInt64](repeating: 0, count: leafCount)
    var summary = [UInt64](
      repeating: 0, count: FixedSummaryBitset.summaryWords(forLeafWords: leafCount))
    var best: Duration?
    leaves.withUnsafeMutableBufferPointer { leafBuffer in
      summary.withUnsafeMutableBufferPointer { summaryBuffer in
        guard var bits = FixedSummaryBitset(words: leafBuffer, summary: summaryBuffer) else {
          Issue.record("subtree-pruning benchmark storage was refused")
          exact = false
          return
        }
        let half = leafCount * 32
        exact = bits.claimRun(start: 0, length: half) && exact
        for _ in 0..<5 {
          var hits = 0
          let elapsed = clock.measure {
            for _ in 0..<probes {
              if bits.firstClearRun(length: 64, alignment: 64) == half { hits += 1 }
            }
          }
          exact = hits == probes && exact
          best = best.map { min($0, elapsed) } ?? elapsed
        }
      }
    }
    guard let best else {
      Issue.record("subtree-pruning benchmark did not run")
      return .zero
    }
    return best
  }

  var bestSmall: Duration?
  var bestLarge: Duration?
  for _ in 0..<5 {
    let small = measure(leafCount: 64)
    let large = measure(leafCount: 16_384)
    bestSmall = bestSmall.map { min($0, small) } ?? small
    bestLarge = bestLarge.map { min($0, large) } ?? large
  }
  let small = bestSmall ?? .zero
  let large = bestLarge ?? .zero
  print(
    "summary run search past a half-allocated prefix: \(probes) probes in \(small) at 64 leaves, \(large) at 16384 leaves")
  // The allocated prefix is 256 times wider in the large shape, so a leaf-by-
  // leaf walk of it would cost far more than this bound; pruning pays only
  // the deeper tree's boundary path.
  #expect(exact && large < small * 24 + .milliseconds(3))
}
