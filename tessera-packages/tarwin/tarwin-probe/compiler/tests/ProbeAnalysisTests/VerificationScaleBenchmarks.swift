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
