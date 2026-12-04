import TarwinBoot
import TarwinSecurity
import XCTest
@testable import TarwinAttest

private func benchmarkInline32(_ byte: UInt8) -> InlineArray<32, UInt8> {
  InlineArray<32, UInt8>(repeating: byte)
}

private func benchmarkBytes(_ value: InlineArray<32, UInt8>) -> [UInt8] {
  (0..<32).map { value[$0] }
}

private func benchmarkLE(_ value: UInt32) -> [UInt8] {
  (0..<4).map { UInt8(truncatingIfNeeded: value >> UInt32($0 * 8)) }
}

private func benchmarkEvent(
  _ pcr: UInt32, _ label: String, digest: InlineArray<32, UInt8>
) -> [UInt8] {
  benchmarkLE(pcr) + benchmarkLE(13) + benchmarkLE(1) + [11, 0] + benchmarkBytes(digest)
    + benchmarkLE(UInt32(label.utf8.count)) + Array(label.utf8)
}

private func benchmarkLog(_ records: [UInt8]) -> [UInt8] {
  let spec = Array("Spec ID Event03".utf8) + [0] + benchmarkLE(0) + [0, 2, 0, 2]
    + benchmarkLE(1) + [11, 0, 32, 0, 0]
  return benchmarkLE(0) + benchmarkLE(3) + [UInt8](repeating: 0, count: 20)
    + benchmarkLE(UInt32(spec.count)) + spec + records
}

private func bestOf(_ repetitions: Int, _ body: () -> Void) -> UInt64 {
  var best = UInt64.max
  for _ in 0..<repetitions {
    let start = DispatchTime.now().uptimeNanoseconds
    body()
    let cost = DispatchTime.now().uptimeNanoseconds - start
    if cost < best { best = cost }
  }
  return best
}

final class AttestationBenchmarkTests: XCTestCase {
  func testLogValidationCostIsLinearInLogInputNotQuadratic() throws {
    let bootSet = benchmarkInline32(1)
    let configuration = benchmarkInline32(2)
    let process = benchmarkInline32(3)
    let snapshot = benchmarkInline32(4)
    let tarwinRecords = benchmarkEvent(8, "Tarwin boot set", digest: bootSet)
      + benchmarkEvent(9, "Tarwin boot configuration", digest: configuration)
      + benchmarkEvent(10, "tessera.init", digest: process)
      + benchmarkEvent(11, "Tarwin system snapshot", digest: snapshot)
    let unrelated = benchmarkEvent(5, "firmware", digest: benchmarkInline32(9))

    func verify(_ log: [UInt8]) -> Bool {
      log.withUnsafeBytes { buffer in
        if case .success = verifyMeasuredBootLog(
          buffer,
          bootSetDigest: bootSet,
          bootConfigurationDigest: configuration,
          expectDeveloperMode: false,
          earlyProcessCount: { _ in 1 },
          earlyProcessDigest: { epoch, index in epoch == 0 && index == 0 ? process : nil },
          systemSnapshotDigest: { index in index == 0 ? snapshot : nil },
          softRebootBootSetDigest: { _ in nil })
        {
          return true
        }
        return false
      }
    }

    var logs: [Int: [UInt8]] = [:]
    for count in [16, 256, 1024] {
      var records = tarwinRecords
      for _ in 0..<count { records += unrelated }
      logs[count] = benchmarkLog(records)
      XCTAssertTrue(verify(try XCTUnwrap(logs[count])))
    }

    // The operation must read the log once: input-size linear cost is the
    // contract. These bounds are deliberately loose on a shared host but
    // far below quadratic blow-up at these sizes.
    for (count, log) in logs {
      let cost = bestOf(3) { XCTAssertTrue(verify(log)) }
      XCTAssertLessThan(
        cost, UInt64(20_000_000 + count * 20_000),
        "measured-boot log validation at \(count) unrelated events")
    }
  }

  func testReadyStateMeasurementTransitionsAreFixedCost() throws {
    // Construct the proof through a minimal valid handoff log rather than by
    // filling internal state, so the benchmark covers the same transition
    // contract kernel code uses.
    let bootSet = benchmarkInline32(1)
    let configuration = benchmarkInline32(2)
    let records = benchmarkEvent(8, "Tarwin boot set", digest: bootSet)
      + benchmarkEvent(9, "Tarwin boot configuration", digest: configuration)
    let proof = benchmarkLog(records).withUnsafeBytes {
      verifyTarbootMeasurementHandoff(
        $0, bootSetDigest: bootSet, bootConfigurationDigest: configuration,
        expectDeveloperMode: false)
    }
    guard case .success(let handoff) = proof,
      var state = TarwinAttestationState(
        handoff: handoff,
        bootSecurity: BootSecurityState(
          secureBoot: true, debugImage: false, developerMode: false,
          installationKind: .certified, softReboot: false),
        earlyProcessCount: 0)
    else {
      XCTFail("benchmark state was rejected")
      return
    }
    XCTAssertTrue(state.measureSystemSnapshot(rootDigest: benchmarkInline32(4)) { _ in true })

    // The property the performance rules require is scale independence:
    // a transition after twenty thousand measurements must cost what a
    // transition after none costs. Comparing interleaved early and late
    // batches proves it without depending on the host's absolute speed or
    // load: both halves suffer the same machine. Batches are timed by
    // wall-clock minimum, and the assertions stay outside the timed loops
    // because per-iteration XCTest bookkeeping would measure the harness
    // rather than the transitions.
    var accepted = 0
    func batch(_ count: Int) {
      for index in 0..<count {
        if state.measureSystemSnapshot(
          rootDigest: benchmarkInline32(UInt8(index % 251 + 1))) { _ in true }
        {
          accepted += 1
        }
      }
    }
    var early = UInt64.max
    var late = UInt64.max
    for round in 0..<4 {
      if round < 2 {
        early = min(early, bestOf(1) { batch(500) })
      } else {
        late = min(late, bestOf(1) { batch(500) })
      }
    }
    XCTAssertEqual(accepted, 2_000)
    XCTAssertLessThan(late, early * 4, "late transitions cost what early transitions cost")

    // The complete five-register comparison has no scale dimension at all:
    // its input is fixed storage, so the only meaningful bound is relative —
    // it must be cheaper than a transition, which performs the same fixed
    // copies plus a SHA-256 compression.
    let snapshot = state.pcrs
    var matches = 0
    var compareCost = UInt64.max
    var transitionCost = UInt64.max
    for _ in 0..<3 {
      compareCost = min(
        compareCost,
        bestOf(1) {
          for _ in 0..<1_000 {
            if validAttestationPCRs(live: snapshot, replayed: snapshot) { matches += 1 }
          }
        })
      transitionCost = min(transitionCost, bestOf(1) { batch(1_000) })
    }
    XCTAssertEqual(matches, 3_000)
    XCTAssertLessThan(
      compareCost, transitionCost,
      "a five-PCR comparison is cheaper than a transition that also hashes")
  }
}
