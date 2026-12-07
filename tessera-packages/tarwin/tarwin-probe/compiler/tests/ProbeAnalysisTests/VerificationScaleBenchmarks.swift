import TarwinProbe
import Testing

@testable import ProbeAnalysis

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func verificationBenchmarkNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func chainTerms(_ count: Int) -> [ProbeTerm] {
  var terms: [ProbeTerm] = [.definedScalar]
  terms.reserveCapacity(count)
  var index = 1
  while index < count {
    terms.append(.sequence(Edges(a: index - 1, b: 0)))
    index += 1
  }
  return terms
}

private func bestVerificationTime(_ terms: [ProbeTerm], rounds: Int) -> UInt64 {
  var best = UInt64.max
  for _ in 0..<rounds {
    let start = verificationBenchmarkNanoseconds()
    let result = worstCase(terms, .tracepoint)
    let elapsed = verificationBenchmarkNanoseconds() - start
    switch result {
    case .success(let cost):
      _ = cost
    case .failure(let failure):
      Issue.record("verification failed during scale benchmark: \(failure)")
    }
    best = min(best, elapsed)
  }
  return best
}

/// Scale benchmark for §27.2 static verification. Verification necessarily
/// reads every structured term once, so total time may grow linearly with the
/// input module, but the per-term cost must not grow: a quadratic graph or
/// cost-table lookup would make large probes disproportionately expensive.
@Test func probeVerificationCostPerTermDoesNotGrowWithModuleSize() {
  let smallCount = 20_000
  let largeCount = 160_000
  let small = chainTerms(smallCount)
  let large = chainTerms(largeCount)
  let smallTime = bestVerificationTime(small, rounds: 5)
  let largeTime = bestVerificationTime(large, rounds: 5)
  let smallPerTerm = Double(smallTime) / Double(smallCount)
  let largePerTerm = Double(largeTime) / Double(largeCount)
  print(
    "probe verification: \(smallPerTerm) ns/term at \(smallCount), "
      + "\(largePerTerm) ns/term at \(largeCount)")
  #expect(smallTime > 0 && largeTime > 0)
  #expect(largePerTerm <= smallPerTerm * 5)
  #expect(largePerTerm < 20_000)
}

/// Scale benchmark for the compile-input binding added before signing. The
/// operation necessarily reads every evidence/code byte once; its cost per
/// byte must remain flat rather than re-scanning input or quadratically expanding
/// chunk state as probe images grow.
@Test func probeCompileBindingCostPerByteDoesNotGrowWithImageSize() throws {
  let terms: [ProbeTerm] = [.definedScalar]
  guard let artifactLength = ProbeVerificationArtifactLayout.bytes(terms: 1) else {
    Issue.record("artifact length")
    return
  }
  var artifact = [UInt8](repeating: 0, count: Int(artifactLength))
  guard writeProbeVerificationArtifact(terms, write: { index, byte in
    artifact[Int(index)] = byte
    return true
  }) else {
    Issue.record("artifact emission")
    return
  }
  let smallCode = [UInt8](repeating: 0x90, count: 16 * 1024)
  let largeCode = [UInt8](repeating: 0x90, count: 256 * 1024)

  func bestTime(code: [UInt8], rounds: Int) -> UInt64 {
    var best = UInt64.max
    for _ in 0..<rounds {
      let start = verificationBenchmarkNanoseconds()
      let binding = probeCompileBindingDigest(
        artifactLength: artifactLength, artifactByte: { artifact[Int($0)] },
        hook: .tracepoint, hookIdentifier: 77,
        maps: [], architecture: .x64, train: ProbeTrainVersion(year: 26, month: 11, week: 1),
        hardening: ProbeHardeningPolicy.minimumWord(for: .x64), stackBytes: 128,
        codeBytes: UInt64(code.count), codeByte: { code[Int($0)] }, entryOffset: 3)
      let elapsed = verificationBenchmarkNanoseconds() - start
      #expect(binding != nil)
      best = min(best, elapsed)
    }
    return best
  }

  let smallTime = bestTime(code: smallCode, rounds: 5)
  let largeTime = bestTime(code: largeCode, rounds: 5)
  let smallPerByte = Double(smallTime) / Double(smallCode.count)
  let largePerByte = Double(largeTime) / Double(largeCode.count)
  print(
    "probe compile binding: \(smallPerByte) ns/byte at \(smallCode.count), "
      + "\(largePerByte) ns/byte at \(largeCode.count)")
  #expect(smallTime > 0 && largeTime > 0)
  #expect(largePerByte <= smallPerByte * 5)
  #expect(largePerByte < 1_000)
}
