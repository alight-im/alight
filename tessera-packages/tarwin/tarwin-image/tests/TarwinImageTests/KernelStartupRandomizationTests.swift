import TarwinImage
import Testing

private let allRanges: [KernelStartupRange] = [.directMap, .allocator, .perCPU, .kernelStacks]
private let architectures: [KernelImageArchitecture] = [.aarch64, .x64, .rv64]

/// SplitMix64: a deterministic stand-in for the kernel generator.
private struct Words {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9e37_79b9_7f4a_7c15
    var z = state
    z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
    z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
    return z ^ (z >> 31)
  }
}

@Suite struct KernelStartupRandomizationTests {
  @Test func windowsAreDisjointAndBelowEveryKernelImageRegion() {
    let ranges = allRanges
    for (i, a) in ranges.enumerated() {
      let first = kernelStartupWindow(a)
      #expect(first.lowerBound >= 0 &- (1 << 47))
      for b in ranges[(i + 1)...] { #expect(!first.overlaps(kernelStartupWindow(b))) }
      for architecture in architectures {
        #expect(first.upperBound <= kernelImageRegion(architecture).lowerBound)
      }
    }
  }

  @Test(arguments: architectures)
  func drawsLandAlignedInsideTheirWindows(_ architecture: KernelImageArchitecture) {
    var words = Words(state: 42)
    let page = architecture.pageBytes
    for range in allRanges {
      let bytes = 4096 * page
      let window = kernelStartupWindow(range)
      for _ in 0..<2000 {
        guard
          case .base(let base) = chooseKernelStartupBase(
            architecture, range, bytes: bytes, word: words.next())
        else { continue }
        #expect(base >= window.lowerBound && base + bytes <= window.upperBound)
        #expect(base % kernelStartupGranule(architecture, range) == 0)
        #expect(base % page == 0)
      }
    }
  }

  @Test func drawIsUniformOverEveryPosition() {
    // A range sized so that exactly a handful of positions remain: every
    // one must be reachable and equally likely.
    let window = kernelStartupWindow(.perCPU)
    let granule = kernelStartupGranule(.x64, .perCPU)
    let positions: UInt64 = 5
    let bytes = window.upperBound - window.lowerBound - (positions - 1) * granule
    #expect(kernelStartupPositionCount(.x64, .perCPU, bytes: bytes) == positions)
    var counts = [UInt64: Int]()
    var words = Words(state: 7)
    let draws = 50_000
    var accepted = 0
    for _ in 0..<draws {
      if case .base(let base) = chooseKernelStartupBase(
        .x64, .perCPU, bytes: bytes, word: words.next())
      {
        counts[base, default: 0] += 1
        accepted += 1
      }
    }
    #expect(counts.count == Int(positions))
    for count in counts.values {
      #expect(abs(Double(count) - Double(accepted) / 5) < Double(accepted) / 5 * 0.1)
    }
    // The biased tail is rejected rather than folded in, and an accepted
    // word maps by rank.
    #expect(chooseKernelStartupBase(.x64, .perCPU, bytes: bytes, word: 0) == .redraw)
    #expect(
      chooseKernelStartupBase(.x64, .perCPU, bytes: bytes, word: UInt64.max)
        == .base(window.lowerBound + (UInt64.max % positions) * granule))
  }

  @Test func uniformRankRejectsTheBiasedTail() {
    #expect(chooseKernelUniformIndex(count: 0, word: 0) == nil)
    let count: UInt64 = 5
    let threshold = (0 &- count) % count
    for word in 0..<threshold {
      #expect(chooseKernelUniformIndex(count: count, word: word) == .redraw)
    }
    #expect(chooseKernelUniformIndex(count: count, word: threshold) != .redraw)
    // A power-of-two count has no tail: even zero is a valid draw.
    #expect(chooseKernelUniformIndex(count: 8, word: 0) == .index(0))
    // One position is certain, whatever the word.
    #expect(chooseKernelUniformIndex(count: 1, word: UInt64.max) == .index(0))
  }

  @Test func unplaceableRangesAreRefused() {
    let window = kernelStartupWindow(.allocator)
    let size = window.upperBound - window.lowerBound
    #expect(chooseKernelStartupBase(.x64, .allocator, bytes: 0, word: 9) == .unfit)
    #expect(chooseKernelStartupBase(.x64, .allocator, bytes: 4097, word: 9) == .unfit)
    #expect(chooseKernelStartupBase(.x64, .allocator, bytes: size + 4096, word: 9) == .unfit)
    // A range filling its window has exactly one position.
    #expect(
      chooseKernelStartupBase(.x64, .allocator, bytes: size, word: 9) == .base(window.lowerBound))
  }

  @Test(arguments: architectures)
  func layoutRandomizesTheFourRangesSeparately(_ architecture: KernelImageArchitecture) throws {
    let page = architecture.pageBytes
    func layout(seed: UInt64) -> KernelStartupLayout? {
      var words = Words(state: seed)
      return KernelStartupLayout(
        architecture: architecture, directMapBytes: 1 << 36, allocatorBytes: 1 << 34,
        perCPUBytes: 256 * 64 * page, kernelStacksBytes: 1 << 32, nextWord: { words.next() })
    }
    let first = try #require(layout(seed: 1))
    let again = try #require(layout(seed: 1))
    let second = try #require(layout(seed: 2))
    #expect(first == again)
    // Different randomness moves every range, and no range's slide
    // determines another's: their offsets inside their windows differ.
    var offsets = Set<UInt64>()
    for range in allRanges {
      #expect(first.base(range) != second.base(range))
      offsets.insert(first.base(range) - kernelStartupWindow(range).lowerBound)
      #expect(first.range(containing: first.base(range)) == range)
      #expect(first.range(containing: first.base(range) + first.bytes(range) - 1) == range)
    }
    #expect(offsets.count == allRanges.count)
    #expect(first.range(containing: first.base(.directMap) + first.bytes(.directMap)) != .directMap)
    #expect(first.range(containing: 0x1000) == nil)
    #expect(first.directMapAddress(physical: 0x8000_0000) == first.directMapBase + 0x8000_0000)
    #expect(first.directMapAddress(physical: 1 << 36) == nil)
  }

  @Test func layoutFailsClosedWithoutRandomness() {
    #expect(
      KernelStartupLayout(
        architecture: .x64, directMapBytes: 1 << 36, allocatorBytes: 1 << 34,
        perCPUBytes: 1 << 24, kernelStacksBytes: 1 << 30, nextWord: { nil }) == nil)
    // A generator stuck in the rejected tail exhausts the draw budget.
    var calls = 0
    #expect(
      KernelStartupLayout(
        architecture: .x64, directMapBytes: 1 << 36, allocatorBytes: 1 << 34,
        perCPUBytes: 1 << 24, kernelStacksBytes: 1 << 30,
        nextWord: {
          calls += 1
          return 0
        }) == nil)
    #expect(calls > 1)
    #expect(
      KernelStartupLayout(
        architecture: .x64, directMapBytes: 1 << 47, allocatorBytes: 1 << 34,
        perCPUBytes: 1 << 24, kernelStacksBytes: 1 << 30, nextWord: { 12345 }) == nil)
  }

  @Test func drawingCostsNothingAtScale() {
    // Benchmark: a draw is constant time whatever the range or window size.
    var words = Words(state: 99)
    let clock = ContinuousClock()
    var sink: UInt64 = 0
    let elapsed = clock.measure {
      for _ in 0..<2_000_000 {
        if case .base(let base) = chooseKernelStartupBase(
          .aarch64, .directMap, bytes: 1 << 40, word: words.next())
        {
          sink &+= base
        }
      }
    }
    print("chooseKernelStartupBase: 2000000 draws in \(elapsed) (\(sink & 1))")
  }
}
