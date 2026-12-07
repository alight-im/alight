import TarwinObject
import XCTest

@testable import TarwinGPU

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func nanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_MONOTONIC, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

/// Cheapest batch of `batch` session cycles on the last context slot, with
/// `open` other sessions held.
private func cycleCost(open population: Int, batch: Int = 2000, batches: Int = 8) -> UInt64? {
  guard let performance = TarwinEntitlement.kmetal(6), let render = TarwinEntitlement.kmetal(0)
  else { return nil }
  var best: UInt64?
  counterFixture(entitlements: render | performance, contexts: 1025) {
    client, tree, _, _, adapter, contexts in
    counterSlots(1025) { storage in
      guard var counters = GpuCounterRegistry(slots: storage),
        let capability = GpuCounterCapability(adapter: adapter, contextSets: 1, adapterSets: 3)
      else { return }
      var last: GpuContextProof?
      for index in 0..<1025 {
        guard
          let context = contexts.create(
            client: client, tree: tree, adapter: adapter,
            operations: GpuOperationClass.render | GpuOperationClass.performance)
        else { return }
        if index < population {
          guard
            counters.open(
              context: context, capability: capability, scope: .adapter, sets: 3,
              adapterWideAuthority: true, client: client, tree: tree) != nil
          else { return }
        }
        last = context
      }
      guard let context = last else { return }
      for _ in 0..<batches {
        let start = nanoseconds()
        for _ in 0..<batch {
          guard
            let session = counters.open(
              context: context, capability: capability, scope: .context, sets: 1,
              adapterWideAuthority: true, client: client, tree: tree),
            counters.proof(
              for: session.session, context: context, sets: 1,
              adapterWideAuthority: true, client: client, tree: tree) != nil,
            counters.endContext(context.context, isolated: { true })
          else { return best = nil }
        }
        let elapsed = nanoseconds() - start
        best = min(best ?? elapsed, elapsed)
      }
    }
  }
  return best
}

/// A counter read sits on a profiler's sampling path and the end of a
/// context on every context teardown. Neither may cost more as sessions
/// accumulate or as other contexts hold sessions.
final class GpuObservabilityScaleBenchmarkTests: XCTestCase {
  func testSessionCycleCostDoesNotGrowWithOpenSessions() {
    guard let few = cycleCost(open: 1), let many = cycleCost(open: 1024) else {
      return XCTFail("cycle failed")
    }
    print("gpu counter open+read+end: \(few / 2000) ns with 1 session, \(many / 2000) with 1024")
    XCTAssertLessThanOrEqual(many, few * 3, "counter cycle grew from \(few) to \(many) ns")
  }
}
