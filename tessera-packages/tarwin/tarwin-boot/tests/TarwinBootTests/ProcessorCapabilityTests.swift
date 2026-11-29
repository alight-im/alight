import TarwinBoot
import Testing

private func publishFailure(
  _ result: Result<Void, ProcessorCapabilityReductionFailure>?
) -> ProcessorCapabilityReductionFailure? {
  guard case .failure(let failure) = result else { return nil }
  return failure
}

private func bitsetEvidence(
  _ bits: [Int], physical: UInt8 = 48, virtual: UInt8 = 48
) -> BitsetCapabilityEvidence {
  var features = MachineFeatureWords()
  for bit in bits { features.insert(bit: bit) }
  return BitsetCapabilityEvidence(
    features: features, physicalAddressBits: physical, virtualAddressBits: virtual)
}

private func withReduction<R>(
  population: Int,
  scratch scratchCount: Int? = nil,
  _ body: (inout ProcessorCapabilityReduction<BitsetCapabilityEvidence>) -> R
) -> R? {
  var states = [UInt8](repeating: 0xff, count: scratchCount ?? population)
  return states.withUnsafeMutableBufferPointer { state in
    guard case .success(var reduction) = ProcessorCapabilityReduction<BitsetCapabilityEvidence>
      .admit(population: population, states: state)
    else { return nil }
    return body(&reduction)
  }
}

@Test func featureWordsInsertAndContainExactBits() {
  var words = MachineFeatureWords()
  let inserted = [words.insert(bit: 0), words.insert(bit: 63), words.insert(bit: 64),
    words.insert(bit: 255)]
  #expect(inserted == [true, true, true, true])
  #expect(words.contains(bit: 0) && words.contains(bit: 63))
  #expect(words.contains(bit: 64) && words.contains(bit: 255))
  #expect(!words.contains(bit: 1) && !words.contains(bit: 128))
}

@Test func featureWordsRefuseUnrepresentablePositions() {
  var words = MachineFeatureWords()
  let negative = words.insert(bit: -1)
  let beyond = words.insert(bit: 256)
  #expect(!negative && !beyond)
  #expect(!words.contains(bit: 256))
}

@Test func bitsetIntersectionKeepsOnlyCommonBitsAndNarrowsWidths() {
  let wider = bitsetEvidence([1, 2, 3, 200], physical: 52, virtual: 57)
  let narrower = bitsetEvidence([2, 3, 4], physical: 48, virtual: 48)
  let intersection = wider.intersected(with: narrower)
  #expect(!intersection.features.contains(bit: 1))
  #expect(intersection.features.contains(bit: 2) && intersection.features.contains(bit: 3))
  #expect(!intersection.features.contains(bit: 4))
  #expect(!intersection.features.contains(bit: 200))
  #expect(intersection.physicalAddressBits == 48)
  #expect(intersection.virtualAddressBits == 48)
}

@Test func admissionRefusesAnEmptyPopulation() {
  var states = [UInt8](repeating: 0, count: 1)
  let failure: ProcessorCapabilityAdmissionFailure? = states.withUnsafeMutableBufferPointer {
    state in
    switch ProcessorCapabilityReduction<BitsetCapabilityEvidence>.admit(
      population: 0, states: state)
    {
    case .success: return nil
    case .failure(let failure): return failure
    }
  }
  #expect(failure == .emptyPopulation)
}

@Test func admissionRefusesPopulationsBeyondTheTarwinLimit() {
  var states = [UInt8](repeating: 0, count: 1)
  let failure: ProcessorCapabilityAdmissionFailure? = states.withUnsafeMutableBufferPointer {
    state in
    switch ProcessorCapabilityReduction<BitsetCapabilityEvidence>.admit(
      population: FirmwareProcessor.maximumCount + 1, states: state)
    {
    case .success: return nil
    case .failure(let failure): return failure
    }
  }
  #expect(failure == .populationExceedsTarwinLimit)
}

@Test func admissionNamesInsufficientScratchExactly() {
  var states = [UInt8](repeating: 0, count: 2)
  let failure: ProcessorCapabilityAdmissionFailure? = states.withUnsafeMutableBufferPointer {
    state in
    switch ProcessorCapabilityReduction<BitsetCapabilityEvidence>.admit(
      population: 4, states: state)
    {
    case .success: return nil
    case .failure(let failure): return failure
    }
  }
  #expect(failure == .stateScratchTooSmall(required: 4, provided: 2))
}

@Test func theAnswerIsRefusedWithExactMissingEvidenceUntilComplete() {
  let outcome = withReduction(population: 3) { reduction in
    _ = reduction.publish(inventoryIndex: 0, evidence: bitsetEvidence([1]))
    _ = reduction.publish(inventoryIndex: 2, evidence: bitsetEvidence([1]))
    return reduction.machineEvidence()
  }
  #expect(
    outcome == .failure(.incompleteEvidence(firstMissingInventoryIndex: 1, remaining: 1)))
}

@Test func theCompletedAnswerIsTheIntersectionOfEveryReport() {
  let outcome = withReduction(population: 3) { reduction in
    _ = reduction.publish(inventoryIndex: 2, evidence: bitsetEvidence([1, 2], physical: 52))
    _ = reduction.publish(inventoryIndex: 0, evidence: bitsetEvidence([2, 3], physical: 48))
    _ = reduction.publish(inventoryIndex: 1, evidence: bitsetEvidence([2, 4], physical: 50))
    return reduction.machineEvidence()
  }
  guard case .success(let evidence)?? = outcome else {
    #expect(Bool(false))
    return
  }
  #expect(evidence.features.contains(bit: 2))
  #expect(!evidence.features.contains(bit: 1))
  #expect(!evidence.features.contains(bit: 3))
  #expect(!evidence.features.contains(bit: 4))
  #expect(evidence.physicalAddressBits == 48)
}

@Test func reportsOutsideTheInventoryAreRefusedBeforeState() {
  let outcome = withReduction(population: 2) { reduction in
    reduction.publish(inventoryIndex: 2, evidence: bitsetEvidence([1]))
  }
  #expect(publishFailure(outcome) == .unknownInventoryIndex(2))
}

@Test func aSecondReportForOneEntryIsNeverACorrection() {
  let outcome = withReduction(population: 2) { reduction in
    _ = reduction.publish(inventoryIndex: 0, evidence: bitsetEvidence([1, 2]))
    return reduction.publish(inventoryIndex: 0, evidence: bitsetEvidence([1]))
  }
  #expect(publishFailure(outcome) == .evidenceAlreadyPublished(inventoryIndex: 0))
}

@Test func corruptedScratchIsCorruptionEvidenceNotATransition() {
  var states = [UInt8](repeating: 0, count: 2)
  let outcome = states.withUnsafeMutableBufferPointer { state
    -> Result<Void, ProcessorCapabilityReductionFailure>? in
    guard case .success(var reduction) = ProcessorCapabilityReduction<BitsetCapabilityEvidence>
      .admit(population: 2, states: state)
    else { return nil }
    state[1] = 0xee
    return reduction.publish(inventoryIndex: 1, evidence: bitsetEvidence([1]))
  }
  #expect(publishFailure(outcome) == .evidenceCorrupted(inventoryIndex: 1))
}

@Test func theCompletedAnswerReadsBackAsTheSameEvidence() {
  let outcome = withReduction(population: 1) { reduction in
    _ = reduction.publish(inventoryIndex: 0, evidence: bitsetEvidence([7], physical: 40))
    let first = reduction.machineEvidence()
    let second = reduction.machineEvidence()
    switch (first, second) {
    case (.success(let one), .success(let two)): return one == two
    default: return false
    }
  }
  #expect(outcome == true)
}
