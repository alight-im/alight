import TarwinKMetal
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func logNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_MONOTONIC, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

/// The mixed enabled/sampled/disabled fast-path cost with `ruleCount`
/// ordered rules. The matching rule is deliberately last: an implementation
/// that scanned the list on the fast path would pay the whole rule count.
private func kMetalLogFastPathCost(ruleCount: Int, iterations: Int) -> UInt64? {
  let rules = UnsafeMutableBufferPointer<KMetalLogRuleSlot>.allocate(capacity: ruleCount)
  let points = UnsafeMutableBufferPointer<KMetalLogPointSlot>.allocate(capacity: 3)
  let decisions = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 3)
  rules.initialize(repeating: KMetalLogRuleSlot())
  points.initialize(repeating: KMetalLogPointSlot())
  decisions.initialize(repeating: 0)
  defer {
    rules.deinitialize()
    rules.deallocate()
    points.deinitialize()
    points.deallocate()
    decisions.deinitialize()
    decisions.deallocate()
  }
  guard var control = KMetalLogControl(rules: rules, points: points, decisions: decisions),
    let enabled = KMetalLogTriple(subsystem: 1, category: 1, level: .info),
    let sampled = KMetalLogTriple(subsystem: 1, category: 2, level: .debug),
    let unmatched = KMetalLogTriple(subsystem: 1, category: 3, level: .fault)
  else { return nil }
  guard control.registerPoint(0, triple: enabled),
    control.registerPoint(1, triple: sampled),
    control.registerPoint(2, triple: unmatched),
    control.setRule(ruleCount - 1, rule: KMetalLogRule(triple: enabled, action: .enable)),
    control.setRule(ruleCount - 2, rule: KMetalLogRule(triple: sampled, action: .sample))
  else { return nil }
  var admitted = 0
  var best = UInt64.max
  for _ in 0..<8 {
    let start = logNanoseconds()
    for _ in 0..<iterations {
      if control.shouldLog(0) { admitted &+= 1 }
      if control.shouldLog(1) { admitted &+= 1 }
      if control.shouldLog(2) { admitted &+= 1 }
    }
    best = min(best, logNanoseconds() - start)
  }
  guard admitted != 0 else { return nil }
  return best
}

/// A disabled or admitted log check sits before every driver record. It may
/// not scan the ordered control list or grow with logging history.
final class KMetalLogScaleBenchmarkTests: XCTestCase {
  func testFastPathCostDoesNotGrowWithRuleCountOrHistory() {
    let iterations = 40_000
    guard let few = kMetalLogFastPathCost(ruleCount: 4, iterations: iterations),
      let many = kMetalLogFastPathCost(ruleCount: 1024, iterations: iterations)
    else { return XCTFail("log benchmark setup refused") }
    print(
      "kmetal log fast path: \(Double(few) / Double(iterations * 3)) ns with 4 rules, "
        + "\(Double(many) / Double(iterations * 3)) with 1024")
    XCTAssertLessThanOrEqual(many, few * 3, "log fast path grew from \(few) to \(many) ns")
  }
}
