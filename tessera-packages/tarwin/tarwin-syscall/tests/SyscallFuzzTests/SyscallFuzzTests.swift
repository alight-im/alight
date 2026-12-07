import TarwinSyscall
import XCTest

@testable import TarwinSyscallFuzz

private func structuralInput(
  isa: UInt8 = 1, origin: UInt8 = 1, number: UInt8 = 0, arity: UInt8 = 2,
  scratch: UInt8 = 0, tail: UInt8 = 0, outcome: UInt8 = 0, terminalVariant: UInt8 = 0,
  catalogueIndex: Int = 0
) -> SyscallFuzzInput {
  var bytes = [UInt8](repeating: 0, count: SyscallFuzzInput.byteCount)
  bytes[0] = isa
  bytes[1] = origin
  bytes[2] = number
  bytes[3] = arity
  bytes[4] = scratch
  bytes[5] = tail
  bytes[7] = outcome
  bytes[9] = terminalVariant
  bytes[14] = UInt8(truncatingIfNeeded: catalogueIndex)
  bytes[15] = UInt8(truncatingIfNeeded: catalogueIndex >> 8)
  return SyscallFuzzInput(bytes: bytes)
}

final class SyscallFuzzTests: XCTestCase {
  func testValidRegisterCallReachesProviderAndPreservesState() {
    let evaluation = evaluateSyscallFuzzInput(structuralInput())
    XCTAssertEqual(evaluation.outcome, .resumed)
    XCTAssertTrue(evaluation.providerInvoked)
    XCTAssertEqual(evaluation.copyCalls, 0)
    XCTAssertFalse(evaluation.counterexample)
    XCTAssertTrue(evaluation.failures.isEmpty)
  }

  func testBadOriginAndUnassignedNumbersNeverReachProvider() {
    for input in [
      structuralInput(origin: 3),
      structuralInput(origin: 4),
      structuralInput(number: 3),
      structuralInput(number: 5),
    ] {
      let evaluation = evaluateSyscallFuzzInput(input)
      XCTAssertFalse(evaluation.providerInvoked)
      XCTAssertFalse(evaluation.counterexample)
    }
    XCTAssertEqual(
      evaluateSyscallFuzzInput(structuralInput(origin: 3)).outcome, .terminated)
  }

  func testAssignedNumberWithoutProviderIsRejectedBeforeProvider() {
    let evaluation = evaluateSyscallFuzzInput(structuralInput(number: 2))
    XCTAssertFalse(evaluation.providerInvoked)
    XCTAssertEqual(evaluation.resultStatus, 10 | (1 << 32))
    XCTAssertFalse(evaluation.counterexample)
  }

  /// The call-number mutation population can select the generated catalogue's
  /// sparse private banks exactly. Both implementation presence and absence
  /// must still follow the dispatcher's ownership gates.
  func testCatalogueMutationPopulationReachesSparsePrivateBanks() {
    let lastIndex = TarwinCallInventory.count - 1
    let implemented = evaluateSyscallFuzzInput(
      structuralInput(number: 6, catalogueIndex: lastIndex))
    XCTAssertTrue(implemented.providerInvoked)
    XCTAssertTrue(implemented.coverageEdges.contains("number.catalogue-provider"))
    XCTAssertFalse(implemented.counterexample)

    let unimplemented = evaluateSyscallFuzzInput(
      structuralInput(number: 7, catalogueIndex: lastIndex))
    XCTAssertFalse(unimplemented.providerInvoked)
    XCTAssertEqual(unimplemented.resultStatus, 10 | (1 << 32))
    XCTAssertTrue(unimplemented.coverageEdges.contains("number.catalogue-no-provider"))
    XCTAssertFalse(unimplemented.counterexample)
  }

  /// The seeds themselves, not only a hand-written input, carry both sides
  /// of generated-catalogue ownership at the sparse high end.
  func testSeedCorpusCoversCatalogueOwnershipModes() {
    var edges: Set<String> = []
    for input in SyscallFuzzEngine.seedCorpus() {
      edges.formUnion(evaluateSyscallFuzzInput(input).coverageEdges)
    }
    XCTAssertTrue(edges.contains("number.catalogue-provider"))
    XCTAssertTrue(edges.contains("number.catalogue-no-provider"))
  }

  func testArgumentBlockCopyAndFaultAreAtomicDispatchGates() {
    let copied = evaluateSyscallFuzzInput(structuralInput(arity: 3, tail: 0))
    XCTAssertEqual(copied.copyCalls, 1)
    XCTAssertTrue(copied.providerInvoked)
    XCTAssertFalse(copied.counterexample)

    for tail: UInt8 in [1, 2, 3, 6, 7] {
      let evaluation = evaluateSyscallFuzzInput(structuralInput(arity: 3, tail: tail))
      XCTAssertFalse(evaluation.providerInvoked)
      XCTAssertFalse(evaluation.counterexample)
    }
  }

  func testSuccessfulProcessExitStopsCallerInsteadOfReturning() {
    let evaluation = evaluateSyscallFuzzInput(structuralInput(number: 1, outcome: 0))
    XCTAssertEqual(evaluation.outcome, .stopped)
    XCTAssertTrue(evaluation.providerInvoked)
    XCTAssertFalse(evaluation.counterexample)
  }

  func testSuccessfulThreadExitStopsCallerInsteadOfReturning() {
    let evaluation = evaluateSyscallFuzzInput(
      structuralInput(number: 1, outcome: 0, terminalVariant: 1))
    XCTAssertEqual(evaluation.outcome, .stopped)
    XCTAssertTrue(evaluation.providerInvoked)
    XCTAssertFalse(evaluation.counterexample)
    XCTAssertTrue(evaluation.coverageEdges.contains("number.thread-exit"))
  }

  func testRefusedTerminalExitReturnsRatherThanStopping() {
    for variant: UInt8 in [0, 1] {
      let evaluation = evaluateSyscallFuzzInput(
        structuralInput(number: 1, outcome: 1, terminalVariant: variant))
      XCTAssertEqual(evaluation.outcome, .resumed)
      XCTAssertFalse(evaluation.counterexample)
    }
  }

  func testEngineBuildsCoverageCorpusWithoutCounterexamples() {
    var engine = SyscallFuzzEngine(seed: 7)
    let seededCorpus = engine.corpusEntryCount
    let seededEdges = engine.coverageEdgeCount
    engine.run(iterations: 2_000)
    XCTAssertGreaterThan(engine.coverageEdgeCount, seededEdges)
    XCTAssertGreaterThan(engine.corpusEntryCount, seededCorpus)
    XCTAssertGreaterThan(engine.executions, 2_000)
    XCTAssertEqual(engine.counterexamples, 0)
    XCTAssertTrue(engine.failures.isEmpty)
  }

  func testRestoreCorpusReplaysEvidenceThroughTheDispatcherOracle() throws {
    let seeded = SyscallFuzzEngine(seed: 11)
    var discovered: SyscallFuzzInput? = nil
    var state: UInt64 = 0x243f_6a88_85a3_08d3
    for index in 0..<4_096 where discovered == nil {
      var bytes = [UInt8](repeating: 0, count: SyscallFuzzInput.byteCount)
      for byte in bytes.indices {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        bytes[byte] = UInt8(truncatingIfNeeded: state >> 56) &+ UInt8(truncatingIfNeeded: index)
      }
      let candidate = SyscallFuzzInput(bytes: bytes)
      if !evaluateSyscallFuzzInput(candidate).coverageEdges.isSubset(of: seeded.knownEdges) {
        discovered = candidate
      }
    }
    let input = try XCTUnwrap(discovered, "the structural seed corpus already covers every probe")

    var engine = SyscallFuzzEngine(seed: 11)
    let corpusCount = engine.corpusEntryCount
    let executions = engine.executions
    engine.restoreCorpus([input])

    XCTAssertTrue(evaluateSyscallFuzzInput(input).coverageEdges.isSubset(of: engine.knownEdges))
    XCTAssertTrue(engine.corpus.contains(input))
    XCTAssertEqual(engine.corpusEntryCount, corpusCount + 1)
    XCTAssertEqual(engine.executions, executions + 1)
  }

  func testRestoreCorpusDoesNotDuplicateCoverageAlreadyEarned() {
    var engine = SyscallFuzzEngine(seed: 13)
    let input = engine.corpus[0]
    let corpusCount = engine.corpusEntryCount
    let edgeCount = engine.coverageEdgeCount
    let executions = engine.executions

    engine.restoreCorpus([input, input])

    XCTAssertEqual(engine.corpusEntryCount, corpusCount)
    XCTAssertEqual(engine.coverageEdgeCount, edgeCount)
    XCTAssertEqual(engine.executions, executions + 2)
    XCTAssertEqual(engine.corpus.filter { $0 == input }.count, 1)
  }

  func testRestoreCorpusAtScaleKeepsEvidenceBounded() {
    var engine = SyscallFuzzEngine(seed: 17)
    var inputs: [SyscallFuzzInput] = []
    var state: UInt64 = 0x853c_49e6_748f_ea9b
    for index in 0..<2_048 {
      // Deterministic LCG bytes exercise many structural combinations without
      // making the scale test depend on process randomness.
      var bytes = [UInt8](repeating: 0, count: SyscallFuzzInput.byteCount)
      for byte in bytes.indices {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        bytes[byte] = UInt8(truncatingIfNeeded: state >> 56) &+ UInt8(truncatingIfNeeded: index)
      }
      inputs.append(SyscallFuzzInput(bytes: bytes))
    }
    let executions = engine.executions

    engine.restoreCorpus(inputs)
    let reached = engine.corpusEntryCount
    engine.restoreCorpus(inputs)

    XCTAssertEqual(engine.executions, executions + 2 * inputs.count)
    XCTAssertEqual(engine.corpusEntryCount, reached)
    XCTAssertEqual(Set(engine.corpus).count, engine.corpus.count)
  }

  func testSnapshotRoundTripPreservesExactEvidenceInputOrder() throws {
    var engine = SyscallFuzzEngine(seed: 19)
    engine.run(iterations: 1_000)
    let text = SyscallFuzzSnapshot.document(
      engine: engine, collection: "collection", arch: "x64", build: "build", run: "run",
      active: true)

    let restored = try SyscallFuzzSnapshot.restoreInputs(
      from: text, collection: "collection", arch: "x64")

    XCTAssertEqual(restored, engine.corpus + engine.counterexampleInputs)
  }

  func testSnapshotRestoreRejectsForeignIdentityAndTamperedEvidence() {
    var engine = SyscallFuzzEngine(seed: 23)
    engine.run(iterations: 100)
    let text = SyscallFuzzSnapshot.document(
      engine: engine, collection: "collection", arch: "x64", build: "build", run: "run",
      active: false)

    XCTAssertThrowsError(
      try SyscallFuzzSnapshot.restoreInputs(from: text, collection: "other", arch: "x64"))
    XCTAssertThrowsError(
      try SyscallFuzzSnapshot.restoreInputs(from: text, collection: "collection", arch: "rv64"))
    XCTAssertThrowsError(
      try SyscallFuzzSnapshot.restoreInputs(
        from: text + "corpus\tbroken\t00\n", collection: "collection", arch: "x64"))
    XCTAssertThrowsError(
      try SyscallFuzzSnapshot.restoreInputs(
        from: String(text.drop(while: { $0 != "\n" })), collection: "collection", arch: "x64"))

    var lines = text.split(separator: "\n").map(String.init)
    guard let firstCorpus = lines.firstIndex(where: { $0.hasPrefix("corpus\t") }) else {
      return XCTFail("a run that earned no corpus cannot exercise restore ordering")
    }
    var corpusFields = lines[firstCorpus].split(separator: "\t").map(String.init)
    corpusFields[1] = "9"
    lines[firstCorpus] = corpusFields.joined(separator: "\t")
    XCTAssertThrowsError(
      try SyscallFuzzSnapshot.restoreInputs(
        from: lines.joined(separator: "\n") + "\n", collection: "collection", arch: "x64"))

    corpusFields[1] = "0"
    corpusFields[2] = "AA" + String(corpusFields[2].dropFirst(2))
    lines[firstCorpus] = corpusFields.joined(separator: "\t")
    XCTAssertThrowsError(
      try SyscallFuzzSnapshot.restoreInputs(
        from: lines.joined(separator: "\n") + "\n", collection: "collection", arch: "x64"))

    let withoutMutationEvidence = text.split(separator: "\n")
      .filter { !$0.hasPrefix("mutation\t") }
      .joined(separator: "\n") + "\n"
    XCTAssertThrowsError(
      try SyscallFuzzSnapshot.restoreInputs(
        from: withoutMutationEvidence, collection: "collection", arch: "x64"))

    let zero = String(repeating: "0", count: SyscallFuzzInput.byteCount * 2)
    var overBounded = text
    for index in 0...SyscallFuzzEngine.maximumCounterexampleEntries {
      overBounded += "counterexample\t\(index)\t\(zero)\n"
    }
    XCTAssertThrowsError(
      try SyscallFuzzSnapshot.restoreInputs(
        from: overBounded, collection: "collection", arch: "x64"))
  }

  func testSnapshotHexEncodingRoundTripsEveryBytePosition() throws {
    var bytes = [UInt8](repeating: 0, count: SyscallFuzzInput.byteCount)
    for index in bytes.indices { bytes[index] = UInt8(truncatingIfNeeded: index * 37 + 11) }
    let input = SyscallFuzzInput(bytes: bytes)

    let decoded = try XCTUnwrap(
      SyscallFuzzSnapshot.input(fromHex: SyscallFuzzSnapshot.hexadecimal(for: input)))

    XCTAssertEqual(decoded, input)
    XCTAssertNil(SyscallFuzzSnapshot.input(fromHex: String(repeating: "0", count: 2)))
    XCTAssertNil(
      SyscallFuzzSnapshot.input(
        fromHex: String(repeating: "0", count: SyscallFuzzInput.byteCount * 2 - 1) + "z"))
  }

  func testHealthPrefixCarriesTheSealedContinuousFuzzContract() {
    let engine = SyscallFuzzEngine(seed: 3)
    let text = engine.healthPrefix(
      collection: "collection", arch: "x64", build: "build", run: "run", active: true)
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    XCTAssertEqual(lines.first, "tarwin-fuzz-health\tv1\t26.11.1")
    XCTAssertTrue(lines.contains("key\tsyscall.continuous-fuzz"))
    XCTAssertTrue(lines.contains("method\tcoverage-guided"))
    XCTAssertTrue(lines.contains("surface\tsystem-call-entry"))
    XCTAssertTrue(lines.contains("inputs\tvalid-and-invalid"))
    XCTAssertTrue(lines.contains("active\ttrue"))
    for mutation in SyscallFuzzMutation.allCases {
      XCTAssertTrue(lines.contains("mutation\t\(mutation.rawValue)\tenabled"))
    }
    XCTAssertEqual(lines.dropLast().last, "end\ttarwin-fuzz-health")
  }
}
