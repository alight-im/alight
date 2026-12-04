import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

@testable import TarwinTrace

private func userTraceRingBenchmarkNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Scale benchmark for the §28.2 service drain of a canonical per-thread user
/// trace ring. Each step validates one fixed 256-byte record, delivers it and
/// publishes one tail; it must not scan prior records or cost more because the
/// ring has carried a long history or uses the largest §32 capacity.
@Test func userTraceDrainCostDoesNotGrowWithRingCapacityOrHistory() throws {
  func cost(capacity: UInt64, history: Int) throws -> Double {
    let box = try #require(TestUserTraceRing(capacity: capacity))
    var tick: UInt64 = 0
    func fill(_ count: Int) -> Bool {
      for _ in 0..<count {
        tick += 1
        if box.write(monotonic: tick) != .stored { return false }
      }
      return true
    }
    // Carry history through the ring first, with the service keeping up, so
    // the measured drain sees wrapped cursors rather than a fresh ring.
    for _ in 0..<history {
      tick += 1
      #expect(box.write(monotonic: tick) == .stored)
      #expect(box.takeOne().result == .progress)
    }
    let batch = min(1024, Int(capacity))
    var best = UInt64.max
    var drained = 0
    for _ in 0..<4 {
      #expect(fill(batch))
      let start = userTraceRingBenchmarkNanoseconds()
      while box.takeOne().result == .progress { drained += 1 }
      best = min(best, userTraceRingBenchmarkNanoseconds() - start)
    }
    #expect(drained == batch * 4)
    return Double(best) / Double(batch)
  }

  let small = try cost(capacity: 64, history: 0)
  let large = try cost(capacity: 65_536, history: 20_000)
  print("user trace drain: 64-record ring \(small) ns/record; 65,536-record ring after 20,000 records \(large) ns/record")
  // The two paths execute the same fixed-record parser and one tail store.
  // This shared-machine allowance distinguishes a scan or quadratic cursor
  // from noise in an unoptimized test build.
  #expect(large <= small * 8 + 20_000)
}
