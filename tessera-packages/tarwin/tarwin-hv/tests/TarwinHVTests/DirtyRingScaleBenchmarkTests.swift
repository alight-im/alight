import Testing

@testable import TarwinHV

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func dirtyRingNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// §1.3 scale evidence for HV-011's producer/consumer operations: publishing
/// one page and consuming one page are ring-index operations. Their cost is
/// independent of the number of dirty pages already passed through the ring,
/// so a long migration or snapshot does not make every younger write fault
/// slower. The benchmark keeps the ring near capacity and alternately
/// publishes and drains one entry, exercising wraparound as well as the empty
/// frontier path.
@Test func dirtyRingPublishAndDrainCostDoesNotGrowWithHistory() {
  let entries = 128
  let storage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: entries * 2)
  storage.initialize(repeating: 0)
  defer {
    storage.deinitialize()
    storage.deallocate()
  }
  guard var ring = DirtyRing(storage: storage, pages: 1 << 20) else {
    Issue.record("scale-shape dirty ring rejected")
    return
  }

  // Start with the ring nearly full so every iteration must make room before
  // publishing. This is the operationally important steady state, not the
  // unrealistically cheap case of an almost empty ring.
  let initiallyPublished = ring.publish(firstPage: 0, count: UInt64(entries - 1))
  #expect(initiallyPublished)
  var consumed: UInt64 = 0
  let initiallyDrained = ring.drain(limit: 1) { page, sequence in
    consumed = consumed &+ page &+ sequence
    return true
  }
  #expect(initiallyDrained)

  let iterations = 6_000
  let batch = 600
  var batchTimes: [UInt64] = []
  var failures = 0
  var checksum = consumed
  var pageCursor: UInt64 = 97
  var start = dirtyRingNanoseconds()

  for iteration in 0..<iterations {
    pageCursor = (pageCursor &+ 61) & ((1 << 20) - 1)
    if !ring.publish(firstPage: pageCursor, count: 1) { failures += 1 }
    var accepted = false
    let drained = ring.drain(limit: 1, emit: { page, sequence in
      accepted = true
      checksum = checksum &+ page &+ sequence
      return true
    })
    if !drained { failures += 1 }
    if !accepted { failures += 1 }
    if (iteration + 1) % batch == 0 {
      let end = dirtyRingNanoseconds()
      batchTimes.append(end - start)
      start = end
    }
  }

  #expect(failures == 0)
  #expect(checksum != 0 && ring.used == UInt64(entries - 2))
  print("dirty-ring publish+drain batch times (ns per \(batch)): \(batchTimes)")
  let halves = batchTimes.count / 2
  let early = batchTimes[..<halves].sorted()[halves / 2]
  let late = batchTimes[halves...].sorted()[halves / 2]
  // Later batches must not cost more as migration history grows. The floor
  // absorbs scheduler noise on a shared build machine; the ratio is the scale
  // property being proved.
  #expect(late <= max(early * 3, 150_000))
}
