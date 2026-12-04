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

/// Scale benchmark for the composed thread end of a canonical user trace
/// ring. One write validates the fixed operation shape, copies one fixed
/// 256-byte record, reads the shared tail once and publishes the head once;
/// it must not scan the ring or cost more because the ring is large or has
/// carried a long history.
@Test func userTraceThreadWriteCostDoesNotGrowWithRingCapacityOrHistory() {
  func write(_ ring: inout UserTraceThreadRing, _ tick: UInt64) -> UserTraceWriteResult {
    ring.write(
      enabled: true, currentThread: 9, { tick }, .counter, tick, 0,
      3, { UInt8(97 + Int($0)) }, 4, { UInt8(110 + Int($0)) }, 0, { _ in 0 })
  }
  func cost(capacity: UInt64, history: Int) -> Double {
    guard let bytes = UserTraceRingLayout.regionBytes(capacity: capacity) else {
      Issue.record("valid ring geometry was refused")
      return .infinity
    }
    let storage = RingStorage(bytes: bytes)
    guard var ring = UserTraceThreadRing(region: storage.buffer, capacity: capacity, thread: 9),
      let view = UserTraceRingView(mapping: storage.buffer)
    else {
      Issue.record("the composed thread ring did not initialize")
      return .infinity
    }
    var tick: UInt64 = 0
    for _ in 0..<history {
      tick &+= 1
      if write(&ring, tick) != .stored {
        view.releaseTail(view.head())
        if write(&ring, tick) != .stored {
          Issue.record("a released ring stayed full")
          return .infinity
        }
      }
      if view.head() - view.tail() == capacity { view.releaseTail(view.head()) }
    }
    let batch = min(1024, Int(capacity))
    var best = UInt64.max
    for _ in 0..<4 {
      view.releaseTail(view.head())
      let start = userTraceRingBenchmarkNanoseconds()
      for _ in 0..<batch {
        tick &+= 1
        if write(&ring, tick) != .stored { best = 0 }
      }
      let elapsed = userTraceRingBenchmarkNanoseconds() - start
      if best != 0 { best = min(best, elapsed) }
    }
    if best == 0 || best == UInt64.max {
      Issue.record("a ring with a released tail refused writes")
      return .infinity
    }
    return Double(best) / Double(batch)
  }

  let small = cost(capacity: 64, history: 0)
  let large = cost(capacity: 65_536, history: 20_000)
  print("user trace thread write: 64-record ring \(small) ns/write; 65,536-record ring after 20,000 writes \(large) ns/write")
  // Both paths copy the same fixed record and perform the same two atomic
  // cursor operations. The shared-machine allowance distinguishes a scan of
  // capacity or history from noise in an unoptimized test build.
  #expect(large <= small * 8 + 20_000)
}

/// Scale benchmark for the composed service end. A step acquires the head,
/// copies and validates one fixed record, delivers it and publishes one tail;
/// it must not scan prior records or cost more because the ring is large or
/// has carried a long history.
@Test func userTraceServiceStepCostDoesNotGrowWithRingCapacityOrHistory() throws {
  func cost(capacity: UInt64, history: Int) throws -> Double {
    let box = try #require(TestUserTraceRing(capacity: capacity))
    guard var service = UserTraceServiceRing(mapping: box.storage.buffer) else {
      Issue.record("the composed service ring did not initialize")
      return .infinity
    }
    var tick: UInt64 = 0
    for _ in 0..<history {
      tick &+= 1
      #expect(box.write(monotonic: tick) == .stored)
      #expect(service.step(sink: { _, _ in true }) == .progress)
    }
    let batch = min(1024, Int(capacity))
    var best = UInt64.max
    var drained = 0
    for _ in 0..<4 {
      for _ in 0..<batch {
        tick &+= 1
        #expect(box.write(monotonic: tick) == .stored)
      }
      let start = userTraceRingBenchmarkNanoseconds()
      while service.step(sink: { _, _ in true }) == .progress { drained += 1 }
      best = min(best, userTraceRingBenchmarkNanoseconds() - start)
    }
    #expect(drained == batch * 4)
    return Double(best) / Double(batch)
  }

  let small = try cost(capacity: 64, history: 0)
  let large = try cost(capacity: 65_536, history: 20_000)
  print("user trace service step: 64-record ring \(small) ns/record; 65,536-record ring after 20,000 records \(large) ns/record")
  #expect(large <= small * 8 + 20_000)
}
