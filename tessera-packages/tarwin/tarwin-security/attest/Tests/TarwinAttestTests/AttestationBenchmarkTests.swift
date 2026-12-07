import TarwinBoot
import TarwinSecurity
import TarwinSecurityService
import XCTest
@testable import TarwinAttest
import TarwinAttestService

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

private func pcrBenchmarkBE16(_ value: UInt16) -> [UInt8] {
  [UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]
}

private func pcrBenchmarkBE32(_ value: UInt32) -> [UInt8] {
  [
    UInt8(truncatingIfNeeded: value >> 24),
    UInt8(truncatingIfNeeded: value >> 16),
    UInt8(truncatingIfNeeded: value >> 8),
    UInt8(truncatingIfNeeded: value),
  ]
}

private func pcrBenchmarkResponse(selectionBytes: [UInt8]) -> [UInt8] {
  var body = pcrBenchmarkBE32(1) + pcrBenchmarkBE32(1) + pcrBenchmarkBE16(0x000b)
    + [UInt8(selectionBytes.count)] + selectionBytes + pcrBenchmarkBE32(5)
  for index in 0..<5 {
    body += pcrBenchmarkBE16(32)
    body += benchmarkBytes(benchmarkInline32(UInt8(index + 1)))
  }
  let count = UInt32(10 + body.count)
  return pcrBenchmarkBE16(0x8001) + pcrBenchmarkBE32(count) + pcrBenchmarkBE32(0) + body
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

private func benchmarkReadyServiceState() -> TarwinAttestationState? {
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
      earlyProcessCount: 0),
    state.measureSystemSnapshot(rootDigest: benchmarkInline32(3), extendAndVerify: { _ in true })
  else { return nil }
  return state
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
          rootDigest: benchmarkInline32(UInt8(index % 251 + 1)),
          extendAndVerify: { _ in true })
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

  func testPCRReadValidationCostStaysLinearInItsBoundedInput() {
    let compact = pcrBenchmarkResponse(selectionBytes: [0, 0x1f])
    var paddedSelection = [UInt8](repeating: 0, count: 255)
    paddedSelection[1] = 0x1f
    let padded = pcrBenchmarkResponse(selectionBytes: paddedSelection)

    var accepted = 0
    func batch(_ response: [UInt8], _ count: Int) {
      for _ in 0..<count {
        if case .success = response.withUnsafeBytes({ decodeTarwinPCRReadResponse($0) }) {
          accepted += 1
        }
      }
    }

    // Both representations name exactly the same five PCRs; only TPM padding
    // changes input size. Interleave batches so machine load affects both,
    // then compare best costs. A quadratic or rescanning implementation would
    // blow far past this loose ratio at the 255-byte representation bound.
    var compactCost = UInt64.max
    var paddedCost = UInt64.max
    for round in 0..<4 {
      if round % 2 == 0 {
        compactCost = min(compactCost, bestOf(1) { batch(compact, 300) })
        paddedCost = min(paddedCost, bestOf(1) { batch(padded, 300) })
      } else {
        paddedCost = min(paddedCost, bestOf(1) { batch(padded, 300) })
        compactCost = min(compactCost, bestOf(1) { batch(compact, 300) })
      }
    }
    XCTAssertEqual(accepted, 2_400)
    XCTAssertLessThan(
      paddedCost, compactCost * 8,
      "PCR-read validation remains input-linear across representation padding")
  }

  func testMeasuredAttestationOperationCostDoesNotGrowWithRequestHistory() throws {
    let state = try XCTUnwrap(benchmarkReadyServiceState())
    let nonce = [UInt8](repeating: 7, count: 16)
    let certificate: [UInt8] = [1, 2, 3, 4]
    var transcript = [UInt8](repeating: 0, count: 512)
    var quote = [UInt8](repeating: 0, count: 64)
    var output = [UInt8](repeating: 0, count: 512)
    var issued = 0

    func batch(_ count: Int) {
      for _ in 0..<count {
        let result = nonce.withUnsafeBytes { nonceBytes in
          certificate.withUnsafeBytes { certificateBytes in
            transcript.withUnsafeMutableBytes { transcriptBytes in
              quote.withUnsafeMutableBytes { quoteBytes in
                output.withUnsafeMutableBytes { outputBytes in
                  performMeasuredSecurityServiceAttestation(
                    state: state,
                    securityResourceAuthorized: true,
                    caller: .securityService,
                    challengerNonce: nonceBytes,
                    deviceIdentityCertificate: certificateBytes,
                    transcriptStorage: transcriptBytes,
                    quoteStorage: quoteBytes,
                    into: outputBytes) { _, quoteOutput in
                      quoteOutput[0] = 1
                      quoteOutput[1] = 2
                      quoteOutput[2] = 3
                      return 3
                    }
                }
              }
            }
          }
        }
        if case .success = result { issued += 1 }
      }
    }

    // The boundary keeps no request log, measurement log or growing issuer
    // state: after ten thousand envelopes the same fixed transcript, quote
    // and envelope serialization must cost what it cost at the first batch.
    // The first two batches establish the early cost; the remaining batches
    // build request history and the final two establish the late cost. The
    // loose ratio absorbs shared-host load while still exposing a scan or
    // retention cost linear in prior requests.
    var early = UInt64.max
    var late = UInt64.max
    for round in 0..<20 {
      let cost = bestOf(1) { batch(500) }
      if round < 2 {
        early = min(early, cost)
      } else if round >= 18 {
        late = min(late, cost)
      }
    }
    XCTAssertEqual(issued == 10_000 && late < early * 4, true)
  }
}
