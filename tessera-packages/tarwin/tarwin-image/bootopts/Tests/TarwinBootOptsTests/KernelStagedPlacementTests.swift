import Tarboot
import TarwinBootOpts
import TarwinImage
import Testing

private func spans(_ values: [(UInt64, UInt64)]) -> [KernelPhysicalMemorySpan] {
  values.map { KernelPhysicalMemorySpan(base: $0.0, length: $0.1) }
}

private func spanAt(_ values: [KernelPhysicalMemorySpan]) -> (UInt64) -> KernelPhysicalMemorySpan? {
  { index in index < UInt64(values.count) ? values[Int(index)] : nil }
}

private func geometry(bytes: UInt64 = 8192, alignment: UInt64 = 4096) -> KernelImagePlacementGeometry {
  KernelImagePlacementGeometry(architecture: .x64, bytes: bytes, alignment: alignment)!
}

@Suite struct KernelStagedPlacementTests {
  @Test func physicalPositionsAreWeightedByAlignedStartNotByDescriptor() {
    let banks = spans([(0x1_0000, 0x7000), (0x1_7000, 0x7000)])
    let exclusions = spans([(0x1_4000, 0x4000)])
    let bankAt = spanAt(banks)
    let exclusionAt = spanAt(exclusions)
    // Adjacent banks coalesce; eight free positions remain (a power of two,
    // so every word is accepted): three below the exclusion and five above.
    for rank: UInt64 in 0..<8 {
      switch chooseKernelPhysicalPlacement(
        geometry: geometry(), randomWord: rank,
        bankCount: UInt64(banks.count), bankAt: bankAt,
        exclusionCount: UInt64(exclusions.count), exclusionAt: exclusionAt)
      {
      case .placement(let base):
        let expected = rank < 3 ? 0x1_0000 + rank * 0x1000 : 0x1_8000 + (rank - 3) * 0x1000
        #expect(base == expected)
      default:
        Issue.record("a small in-range rank did not select a physical placement")
      }
    }
  }

  @Test func adjacentBanksAreOneContiguousPhysicalExtent() {
    let banks = spans([(0x1_0000, 0x1000), (0x1_1000, 0x1000)])
    let exclusions = spans([])
    switch chooseKernelPhysicalPlacement(
      geometry: geometry(), randomWord: 0,
      bankCount: UInt64(banks.count), bankAt: spanAt(banks),
      exclusionCount: 0, exclusionAt: spanAt(exclusions))
    {
    case .placement(let base): #expect(base == 0x1_0000)
    default: Issue.record("the placement crossing adjacent memory banks was omitted")
    }
  }

  @Test func contiguousRangePositionsAgreeWithTarbootsPhysicalSampler() {
    let bootBanks = spans([(0x1_1000, 0x2_0000), (0x3_1000, 0x1_0000)])
    let bootExclusions = spans([(0x1_2345, 0x2345)])
    let socBanks = bootBanks.map { SoCMemorySpan(base: $0.base, length: $0.length) }
    let socExclusions = bootExclusions.map { SoCMemorySpan(base: $0.base, length: $0.length) }
    let empty: [SoCMemorySpan] = []
    var cuts = [UInt64](repeating: 0, count: 2 * (socExclusions.count + 1))
    let geometry = geometry(bytes: 4096, alignment: 8192)

    for word in UInt64(0)..<32 {
      let kernelSide = chooseKernelPhysicalPlacement(
        geometry: geometry, randomWord: word,
        bankCount: UInt64(bootBanks.count), bankAt: spanAt(bootBanks),
        exclusionCount: UInt64(bootExclusions.count), exclusionAt: spanAt(bootExclusions))
      let tarbootSide = socBanks.withUnsafeBufferPointer { banks in
        socExclusions.withUnsafeBufferPointer { reservations in
          empty.withUnsafeBufferPointer { pinned in
            cuts.withUnsafeMutableBufferPointer { scratch in
              chooseSoCPhysicalPlacement(
                memoryBanks: banks, reservations: reservations, pinned: pinned,
                pageSize: 4096, bytes: geometry.bytes, alignment: geometry.alignment,
                randomWord: word, cuts: scratch)
            }
          }
        }
      }
      switch (kernelSide, tarbootSide) {
      case (.placement(let kernelBase), .placement(let tarbootBase)?):
        #expect(kernelBase == tarbootBase)
      case (.redraw, .drawAgain?), (.unavailable, .unavailable?):
        break
      default:
        Issue.record("placement samplers disagree for word \(word): \(kernelSide) vs \(String(describing: tarbootSide))")
      }
    }
  }

  @Test func physicalLoadAlignmentIsIndependentOfVirtualPositionSpacing() {
    // A link may require a stricter physical load alignment than the 2 MiB
    // distance between virtual positions. That requirement constrains the
    // physical starts; it is not a property of the virtual position set.
    let largeAlignment: UInt64 = 1 << 30
    let geometry = geometry(bytes: 4096, alignment: largeAlignment)
    let banks = spans([(largeAlignment, 2 * largeAlignment)])
    switch chooseKernelPhysicalPlacement(
      geometry: geometry, randomWord: 1,
      bankCount: UInt64(banks.count), bankAt: spanAt(banks),
      exclusionCount: 0, exclusionAt: spanAt([]))
    {
    case .placement(let base): #expect(base == 2 * largeAlignment)
    default: Issue.record("a strict load alignment was tied to virtual position spacing")
    }
  }

  @Test func rejectionTailRedrawsAndAcceptedRanksAreUniform() {
    let banks = spans([(0x2_0000, 0x3000)])
    let exclusions = spans([])
    func draw(_ word: UInt64) -> KernelPhysicalPlacementDraw {
      chooseKernelPhysicalPlacement(
        geometry: geometry(bytes: 4096), randomWord: word,
        bankCount: UInt64(banks.count), bankAt: spanAt(banks),
        exclusionCount: 0, exclusionAt: spanAt(exclusions))
    }
    // Three positions have a one-word rejection tail: 2^64 mod 3 is 1.
    #expect(draw(0) == .redraw)
    #expect(draw(1) == .placement(0x2_1000))
    #expect(draw(2) == .placement(0x2_2000))
    #expect(draw(3) == .placement(0x2_0000))
  }

  @Test func malformedMemoryEvidenceFailsClosed() {
    let overlapping = spans([(0x1_0000, 0x2000), (0x1_1000, 0x2000)])
    let empty = spans([])
    let valid = spans([(0x1_0000, 0x4000)])
    #expect(
      chooseKernelPhysicalPlacement(
        geometry: geometry(), randomWord: 0,
        bankCount: UInt64(overlapping.count), bankAt: spanAt(overlapping),
        exclusionCount: 0, exclusionAt: spanAt(empty)) == .malformedInput)
    #expect(
      chooseKernelPhysicalPlacement(
        geometry: geometry(), randomWord: 0,
        bankCount: 0, bankAt: spanAt(empty),
        exclusionCount: 0, exclusionAt: spanAt(empty)) == .malformedInput)
    #expect(
      chooseKernelPhysicalPlacement(
        geometry: geometry(bytes: 0x1_0000), randomWord: 0,
        bankCount: UInt64(valid.count), bankAt: spanAt(valid),
        exclusionCount: 0, exclusionAt: spanAt(empty)) == .unavailable)
    let unrepresentableEnd = [
      KernelPhysicalMemorySpan(base: 0x1000, length: UInt64.max - 0x1000 + 1)
    ]
    #expect(
      chooseKernelPhysicalPlacement(
        geometry: geometry(), randomWord: 0,
        bankCount: 1, bankAt: spanAt(unrepresentableEnd),
        exclusionCount: 0, exclusionAt: spanAt(empty)) == .malformedInput)
  }

  @Test func stagedPlacementDrawsVirtualAndPhysicalFromSeparateFreshWords() throws {
    let banks = spans([(0x4_0000, 0x1_0000)])
    let exclusions = spans([(0x4_0000, 0x2000)])
    var words: [UInt64] = [0x1f_0003, 2]
    let result = stageKernelImagePlacement(
      geometry: geometry(bytes: 4096),
      bankCount: UInt64(banks.count), bankAt: spanAt(banks),
      exclusionCount: UInt64(exclusions.count), exclusionAt: spanAt(exclusions),
      nextWord: { words.isEmpty ? nil : words.removeFirst() })
    switch result {
    case .success(let placement):
      let index = 0x1f_0003 & (kernelImagePositionCount - 1)
      #expect(placement.virtualBase == kernelImagePosition(.x64, index: index))
      // The exclusion leaves the contiguous free range 0x42000..<0x50000;
      // rank 2 is its third page-aligned start.
      #expect(placement.physicalBase == 0x4_4000)
      #expect(words.isEmpty)
    case .failure:
      Issue.record("a valid memory inventory failed staged placement")
    }
  }

  @Test func physicalPlacementCostStaysLinearInTheMemoryEvidence() {
    var banks: [KernelPhysicalMemorySpan] = []
    var exclusions: [KernelPhysicalMemorySpan] = []
    for index in 0..<512 {
      let base = UInt64(0x10_0000 + index * 0x4000)
      banks.append(KernelPhysicalMemorySpan(base: base, length: 0x2000))
      exclusions.append(KernelPhysicalMemorySpan(base: base + 0x1000, length: 0x1000))
    }
    var bankReads = 0
    var exclusionReads = 0
    let bankAt: (UInt64) -> KernelPhysicalMemorySpan? = { index in
      bankReads += 1
      return index < UInt64(banks.count) ? banks[Int(index)] : nil
    }
    let exclusionAt: (UInt64) -> KernelPhysicalMemorySpan? = { index in
      exclusionReads += 1
      return index < UInt64(exclusions.count) ? exclusions[Int(index)] : nil
    }
    let draw = chooseKernelPhysicalPlacement(
      geometry: geometry(bytes: 4096), randomWord: 0,
      bankCount: UInt64(banks.count), bankAt: bankAt,
      exclusionCount: UInt64(exclusions.count), exclusionAt: exclusionAt)
    if case .malformedInput = draw { Issue.record("large normalized inventory is malformed") }
    // Validation, one counting pass and one selection pass are all linear.
    // The generous factor absorbs boundary lookahead but excludes quadratic
    // behavior as the memory inventory grows.
    #expect(bankReads + exclusionReads <= 8 * (banks.count + exclusions.count))
  }

  @Test func stagedPlacementDiscardsRejectedWordsAndFailsClosedWhenEntropyStops() {
    let banks = spans([(0x2_0000, 0x3000)])
    let exclusions = spans([])
    var words: [UInt64] = [0, 0, 1]
    let result = stageKernelImagePlacement(
      geometry: geometry(bytes: 4096),
      bankCount: UInt64(banks.count), bankAt: spanAt(banks),
      exclusionCount: 0, exclusionAt: spanAt(exclusions),
      nextWord: { words.isEmpty ? nil : words.removeFirst() })
    // The first word is the virtual draw. The second is physical rejection
    // word zero for three positions; the third selects physical rank one.
    if case .success(let placement) = result {
      #expect(placement.physicalBase == 0x2_1000)
    } else {
      Issue.record("one rejected physical word exhausted the draw")
    }

    var stopping: [UInt64] = [0]
    let stopped = stageKernelImagePlacement(
      geometry: geometry(bytes: 4096),
      bankCount: UInt64(banks.count), bankAt: spanAt(banks),
      exclusionCount: 0, exclusionAt: spanAt(exclusions),
      nextWord: { stopping.isEmpty ? nil : stopping.removeFirst() })
    #expect(stopped == .failure(.entropyUnavailable))
  }
}
