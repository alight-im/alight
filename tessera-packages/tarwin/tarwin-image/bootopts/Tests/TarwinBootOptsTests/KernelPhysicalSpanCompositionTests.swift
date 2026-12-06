import TarwinBoot
import TarwinBootOpts
import TarwinImage
import Testing

private func span(_ base: UInt64, _ length: UInt64) -> KernelPhysicalMemorySpan {
  KernelPhysicalMemorySpan(base: base, length: length)
}

private func indexed<T>(_ values: [T]) -> (UInt64) -> T? {
  { index in index < UInt64(values.count) ? values[Int(index)] : nil }
}

private func merged(
  _ first: [KernelPhysicalMemorySpan], _ second: [KernelPhysicalMemorySpan]
) -> [KernelPhysicalMemorySpan] {
  var storage = [KernelPhysicalMemorySpan](
    repeating: span(0, 0), count: first.count + second.count)
  let result = mergeKernelPhysicalSpans(
    firstCount: UInt64(first.count), firstAt: indexed(first),
    secondCount: UInt64(second.count), secondAt: indexed(second)
  ) { index, value in
    guard index < UInt64(storage.count) else { return false }
    storage[Int(index)] = value
    return true
  }
  guard case .success(let count) = result else {
    Issue.record("merge unexpectedly failed: \(result)")
    return []
  }
  return Array(storage.prefix(Int(count)))
}

private func subtracted(
  _ banks: [KernelPhysicalMemorySpan], _ exclusions: [KernelPhysicalMemorySpan]
) -> [KernelPhysicalMemorySpan] {
  var storage = [KernelPhysicalMemorySpan](
    repeating: span(0, 0), count: banks.count + exclusions.count + 1)
  let result = subtractKernelPhysicalSpans(
    bankCount: UInt64(banks.count), bankAt: indexed(banks),
    exclusionCount: UInt64(exclusions.count), exclusionAt: indexed(exclusions)
  ) { index, value in
    guard index < UInt64(storage.count) else { return false }
    storage[Int(index)] = value
    return true
  }
  guard case .success(let count) = result else {
    Issue.record("subtraction unexpectedly failed: \(result)")
    return []
  }
  return Array(storage.prefix(Int(count)))
}

/// A deliberately simple byte-at-a-time oracle over small inputs. It knows
/// nothing about the production scan's cursors, so agreement is behavioral
/// parity rather than restating one implementation.
private func oracleSubtract(
  _ banks: [KernelPhysicalMemorySpan], _ exclusions: [KernelPhysicalMemorySpan]
) -> [KernelPhysicalMemorySpan] {
  guard let lower = (banks + exclusions).map(\.base).min(),
    let upper = (banks + exclusions).map(\.end).max(), upper > lower, upper - lower <= 4096
  else { return [] }
  var free = [Bool](repeating: false, count: Int(upper - lower))
  for bank in banks {
    for address in bank.base..<bank.end { free[Int(address - lower)] = true }
  }
  for exclusion in exclusions {
    for address in exclusion.base..<exclusion.end { free[Int(address - lower)] = false }
  }
  var result: [KernelPhysicalMemorySpan] = []
  var index = 0
  while index < free.count {
    guard free[index] else {
      index += 1
      continue
    }
    let start = index
    while index < free.count && free[index] { index += 1 }
    result.append(span(lower + UInt64(start), UInt64(index - start)))
  }
  return result
}

private func validateEvidence(
  _ info: BootInfo, _ regions: [PhysicalRegion]
) -> Result<KernelHandoffAdmission, KernelHandoffRejection> {
  validateKernelHandoffStructure(
    info: info, geometry: testGeometry(), blockAddress: testBlockAddress,
    regionCount: UInt64(regions.count), regionAt: indexed(regions))
}

@Suite struct KernelPhysicalSpanCompositionTests {
  @Test func unionCoalescesOverlapAndAdjacencyWithoutReorderingEvidence() {
    let first = [span(0x1000, 0x800), span(0x3000, 0x1000)]
    let second = [span(0x1800, 0x1000), span(0x2800, 0x800), span(0x5000, 0x100)]
    #expect(merged(first, second) == [span(0x1000, 0x3000), span(0x5000, 0x100)])
  }

  @Test func subtractionHandlesCrossBankPrefixInteriorAndWholeBankCuts() {
    let banks = [span(0x1000, 0x1000), span(0x2000, 0x1000), span(0x4000, 0x800)]
    let exclusions = [span(0x1800, 0x900), span(0x2100, 0x700), span(0x4000, 0x800)]
    #expect(subtracted(banks, exclusions) == [span(0x1000, 0x800), span(0x2800, 0x800)])
    #expect(
      subtracted([span(0x5000, 0x100), span(0x5100, 0x100)], []) == [span(0x5000, 0x200)])
  }

  @Test func subtractionAgreesWithAnIndependentByteOracleAcrossGeneratedEvidence() {
    var state: UInt64 = 0x853c_49e6_748f_ea9b
    func next(_ bound: UInt64) -> UInt64 {
      state = state &* 6364136223846793005 &+ 1442695040888963407
      return (state >> 32) % bound
    }
    func generated(count: Int, start: UInt64, spacing: UInt64) -> [KernelPhysicalMemorySpan] {
      var base = start + next(spacing)
      var result: [KernelPhysicalMemorySpan] = []
      for _ in 0..<count {
        let length = 1 + next(9)
        result.append(span(base, length))
        base += length + 1 + next(5)
      }
      return result
    }

    for _ in 0..<32 {
      let banks = generated(count: 2 + Int(next(3)), start: 8, spacing: 5)
      let exclusions = generated(count: 1 + Int(next(4)), start: 4, spacing: 7)
      #expect(subtracted(banks, exclusions) == oracleSubtract(banks, exclusions))
    }
  }

  @Test func malformedInputAndFixedOutputExhaustionFailClosed() {
    let unsorted = [span(0x2000, 1), span(0x1000, 1)]
    let result = mergeKernelPhysicalSpans(
      firstCount: UInt64(unsorted.count), firstAt: indexed(unsorted),
      secondCount: 0, secondAt: { _ in nil }
    ) { _, _ in true }
    #expect(result == .failure(.malformedInput))

    let exhausted = subtractKernelPhysicalSpans(
      bankCount: 1, bankAt: { _ in span(0x1000, 0x1000) },
      exclusionCount: 0, exclusionAt: { _ in nil }
    ) { _, _ in false }
    #expect(exhausted == .failure(.outputCapacityExhausted))
  }

  @Test func compositionScalesLinearlyAcrossLargeSplitInventories() {
    var banks: [KernelPhysicalMemorySpan] = []
    var exclusions: [KernelPhysicalMemorySpan] = []
    for index in 0..<512 {
      let base = UInt64(index) * 0x200
      banks.append(span(base, 0x100))
      if index % 2 == 0 { exclusions.append(span(base + 0x20, 0x20)) }
    }
    var bankReads = 0
    var exclusionReads = 0
    var outputCount: UInt64 = 0
    let result = subtractKernelPhysicalSpans(
      bankCount: UInt64(banks.count),
      bankAt: { index in
        bankReads += 1
        return indexed(banks)(index)
      },
      exclusionCount: UInt64(exclusions.count),
      exclusionAt: { index in
        exclusionReads += 1
        return indexed(exclusions)(index)
      }
    ) { _, _ in
      outputCount += 1
      return true
    }
    guard case .success = result else {
      Issue.record("large normalized inventory rejected")
      return
    }
    #expect(outputCount == 768)
    #expect(bankReads <= 2048)
    #expect(exclusionReads <= 2048)
  }

  @Test func handoffExclusionsAreSortedExactAndReadyForAPlacementDraw() {
    var info = handoffInfo()
    info.mapCount = 4
    guard case .success(let inventory) = kernelHandoffExclusionInventory(
      info: info, geometry: testGeometry(), blockAddress: testBlockAddress)
    else {
      Issue.record("valid handoff placement evidence rejected")
      return
    }
    #expect(UInt64(inventory.count) == 5)
    #expect(inventory.span(at: 0) == span(testBlockAddress, 4096))
    #expect(inventory.span(at: 1) == span(info.mapAddress, 128))
    #expect(inventory.span(at: 2) == span(info.deviceTree, kernelHandoffDeviceTreeHeaderBytes))
    #expect(inventory.span(at: 3) == span(info.bootSet, info.bootSetSize))
    #expect(inventory.span(at: 4) == span(info.kernelPhysical, testImageBytes))

    let bank = [span(0x1_0000, 0x8_0000)]
    for word in 0..<64 {
      let draw = chooseKernelPhysicalPlacement(
        geometry: testGeometry(), randomWord: UInt64(word),
        bankCount: 1, bankAt: indexed(bank),
        exclusionCount: UInt64(inventory.count), exclusionAt: { inventory.span(at: $0) })
      guard case .placement(let base) = draw else { continue }
      for index in 0..<UInt64(inventory.count) {
        let excluded = inventory.span(at: index)!
        #expect(base + testImageBytes <= excluded.base || excluded.end <= base)
      }
    }
  }

  @Test func memoryMapEvidenceSuppliesThePanicExtentWithoutATranscription() {
    var info = handoffInfo()
    info.mapCount = 5
    info.panicRecord = 0x7_0000
    let regions = handoffRegions(panic: true)
    guard case .success(let inventory) = kernelHandoffExclusionInventory(
      info: info, geometry: testGeometry(), blockAddress: testBlockAddress,
      regionCount: UInt64(regions.count), regionAt: indexed(regions))
    else {
      Issue.record("valid panic-record memory evidence rejected")
      return
    }
    #expect(inventory.span(at: UInt64(inventory.count - 1)) == span(info.panicRecord, 0x1000))

    var reordered = regions
    reordered.swapAt(0, 1)
    #expect(
      kernelHandoffExclusionInventory(
        info: info, geometry: testGeometry(), blockAddress: testBlockAddress,
        regionCount: UInt64(reordered.count), regionAt: indexed(reordered))
        == .failure(.malformedMemoryMap))
  }

  @Test func exclusionEvidenceAgreesWithDepthValidationOnOwnershipCorruption() {
    var info = handoffInfo()
    info.mapCount = 4
    if case .failure(let rejection) = validateEvidence(info, handoffRegions()) {
      Issue.record("valid handoff rejected before exclusion parity check: \(rejection)")
    }

    info.deviceTree = info.mapAddress + 0x40
    #expect(validateEvidence(info, handoffRegions()) == .failure(.overlappingHandoffExtents))
    #expect(
      kernelHandoffExclusionInventory(
        info: info, geometry: testGeometry(), blockAddress: testBlockAddress)
        == .failure(.overlappingHandoffExtents))
  }

  @Test func overlappingOrMalformedHandoffEvidenceCannotBecomeExclusions() {
    var info = handoffInfo()
    info.mapCount = 4
    info.deviceTree = info.mapAddress + 0x40
    #expect(
      kernelHandoffExclusionInventory(
        info: info, geometry: testGeometry(), blockAddress: testBlockAddress)
        == .failure(.overlappingHandoffExtents))

    info = handoffInfo()
    info.mapCount = 4
    info.rsdp = 0x6_0001
    info.uefiTable = 0x6_1000
    #expect(
      kernelHandoffExclusionInventory(
        info: info, geometry: testGeometry(), blockAddress: testBlockAddress)
        == .failure(.malformedFirmwareTable))
  }
}
