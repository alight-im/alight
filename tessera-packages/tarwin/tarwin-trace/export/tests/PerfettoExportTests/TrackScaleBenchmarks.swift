import Testing

@testable import PerfettoExport

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func trackBenchmarkNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Scale benchmark for service-side counter interning. A counter event's
/// repeated track resolution is one hash lookup; it must not scan the counters
/// already interned or become slower as export history grows.
@Test func counterTrackLookupCostDoesNotGrowWithInternedCountOrHistory() throws {
  func cost(interned: Int, history: Int) throws -> Double {
    var table = try #require(PerfettoTrackAllocator(counterCapacity: interned))
    var keys: [(String, String)] = []
    keys.reserveCapacity(interned)
    for index in 0..<interned {
      let key = ("category\(index % 17)", "counter\(index)")
      keys.append(key)
      let resolved = table.counterTrack(category: key.0, name: key.1)
      #expect(resolved?.uuid != nil)
      if resolved?.declaration != nil {
        _ = table.acceptCounterDeclaration(category: key.0, name: key.1)
      }
    }
    var missing = 0
    for iteration in 0..<history {
      let key = keys[iteration % interned]
      if table.counterTrack(category: key.0, name: key.1)?.uuid == nil { missing += 1 }
    }
    #expect(missing == 0)
    let batch = 20_000
    var best = UInt64.max
    for _ in 0..<5 {
      let start = trackBenchmarkNanoseconds()
      for iteration in 0..<batch {
        let key = keys[iteration % interned]
        if table.counterTrack(category: key.0, name: key.1)?.uuid == nil { missing += 1 }
      }
      best = min(best, trackBenchmarkNanoseconds() - start)
    }
    #expect(missing == 0)
    return Double(best) / Double(batch)
  }

  let small = try cost(interned: 8, history: 0)
  let large = try cost(interned: 4096, history: 100_000)
  print("counter track lookup: 8 interned \(small) ns; 4096 after 100,000 lookups \(large) ns")
  // Shared test machines run this unoptimized. The allowance still rejects a
  // scan of the interned table or a lookup-history scan, both of which diverge
  // by orders of magnitude at 4,096 counters.
  #expect(large <= small * 8 + 2_000)
}
