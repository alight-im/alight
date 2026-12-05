import XCTest

@testable import TarwinSyscallFuzz

private func structuralInput(
  isa: UInt8 = 1, origin: UInt8 = 1, number: UInt8 = 0, arity: UInt8 = 2,
  scratch: UInt8 = 0, tail: UInt8 = 0, outcome: UInt8 = 0, terminalVariant: UInt8 = 0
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
    engine.run(iterations: 2_000)
    XCTAssertGreaterThan(engine.coverageEdgeCount, 20)
    XCTAssertGreaterThan(engine.corpusEntryCount, 0)
    XCTAssertGreaterThan(engine.executions, 2_000)
    XCTAssertEqual(engine.counterexamples, 0)
    XCTAssertTrue(engine.failures.isEmpty)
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
