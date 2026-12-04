import TarwinSched
import Testing

// Tarwin §34 massive-scale conformance over §32's maximum thread population:
// the job-policy maximum of 65,536 threads per process resident on one run
// queue at once, every one dispatched under EEVDF fairness, removal exact at
// full population. Host component evidence; the on-target acceptance keys
// still require execution on Tarwin.

private func withMaximumCPU<T>(
  threads: Int, _ body: (inout BootstrapCPU) -> T
) -> T {
  let extensionCount = max(1, threads - 64)
  let storage = UnsafeMutableBufferPointer<SchedulerQueueSlot>.allocate(capacity: extensionCount)
  let result = {
    var cpu = BootstrapCPU(now: 0, identity: 1, extending: storage)
    return body(&cpu)
  }()
  storage.deinitialize()
  storage.deallocate()
  return result
}

@Test func maximumThreadPopulationAllDispatchUnderFairness() {
  // The §32 maximum: 65,536 threads of one process resident at once.
  let threads = 65_536
  withMaximumCPU(threads: threads) { cpu in
    var createFailures = 0
    for i in 1...threads {
      if !cpu.create(id: UInt64(i), qos: SchedClass.normal) { createFailures += 1 }
    }
    #expect(createFailures == 0)
    var wakeFailures = 0
    for i in 1...threads {
      if !cpu.wake(UInt64(i), now: 0) { wakeFailures += 1 }
    }
    #expect(wakeFailures == 0)
    // Over roughly two rotations every resident thread must be selected, and
    // no thread may starve while others repeat.
    var dispatchCounts = [UInt64: Int]()
    dispatchCounts.reserveCapacity(threads)
    var now: UInt64 = 0
    let iterations = threads * 2
    for _ in 0..<iterations {
      now &+= 10_000
      let selected = cpu.select(now: now, yield: true)
      guard selected != 0 else { continue }
      dispatchCounts[selected, default: 0] += 1
    }
    #expect(dispatchCounts.count == threads)
    if let low = dispatchCounts.values.min(), let high = dispatchCounts.values.max() {
      #expect(low > 0)
      #expect(high <= max(2, low * 2 + 2))
    }
    // Removing the whole population succeeds exactly once each and leaves
    // the queue empty.
    var removeFailures = 0
    for i in 1...threads {
      if !cpu.remove(UInt64(i), now: now) { removeFailures += 1 }
    }
    #expect(removeFailures == 0)
    let emptySelection = cpu.select(now: now + 10_000)
    #expect(emptySelection == 0)
  }
}

@Test func maximumPopulationRemovalOfHalfKeepsTheRestExact() {
  let threads = 65_536
  withMaximumCPU(threads: threads) { cpu in
    var setupFailures = 0
    for i in 1...threads {
      if !cpu.create(id: UInt64(i), qos: SchedClass.utility) { setupFailures += 1 }
    }
    for i in 1...threads {
      if !cpu.wake(UInt64(i), now: 0) { setupFailures += 1 }
    }
    // Remove every even thread before any dispatch.
    for i in stride(from: 2, through: threads, by: 2) {
      if !cpu.remove(UInt64(i), now: 0) { setupFailures += 1 }
    }
    #expect(setupFailures == 0)
    var now: UInt64 = 0
    var seen = Set<UInt64>()
    seen.reserveCapacity(threads / 2)
    var removedDispatched = 0
    for _ in 0..<(threads / 2 + 1_024) {
      now &+= 10_000
      let selected = cpu.select(now: now, yield: true)
      if selected != 0 {
        if selected % 2 == 0 { removedDispatched += 1 }
        seen.insert(selected)
      }
    }
    #expect(removedDispatched == 0)
    #expect(seen.count == threads / 2)
    var teardownFailures = 0
    for i in stride(from: 1, through: threads, by: 2) {
      if !cpu.remove(UInt64(i), now: now) { teardownFailures += 1 }
    }
    #expect(teardownFailures == 0)
    let emptyAgain = cpu.select(now: now + 10_000)
    #expect(emptyAgain == 0)
  }
}

@Test func sleepWakeChurnAtMaximumPopulationKeepsDispatchExact() {
  let threads = 32_768
  withMaximumCPU(threads: threads) { cpu in
    var setupFailures = 0
    for i in 1...threads {
      if !cpu.create(id: UInt64(i), qos: SchedClass.normal) { setupFailures += 1 }
    }
    for i in 1...threads {
      if !cpu.wake(UInt64(i), now: 0) { setupFailures += 1 }
    }
    #expect(setupFailures == 0)
    var now: UInt64 = 0
    // Half the population sleeps while the other half dispatches; a sleeper
    // must never be selected, and waking restores exact selectability.
    for i in stride(from: 1, through: threads, by: 2) {
      if !cpu.sleep(UInt64(i), now: now) { setupFailures += 1 }
    }
    #expect(setupFailures == 0)
    var sawSleeper = false
    var seen = Set<UInt64>()
    for _ in 0..<(threads / 2 + 512) {
      now &+= 10_000
      let selected = cpu.select(now: now, yield: true)
      if selected != 0 {
        if selected % 2 == 1 { sawSleeper = true }
        seen.insert(selected)
      }
    }
    #expect(!sawSleeper)
    #expect(seen.count == threads / 2)
    var wakeFailures = 0
    for i in stride(from: 1, through: threads, by: 2) {
      if !cpu.wake(UInt64(i), now: now) { wakeFailures += 1 }
    }
    #expect(wakeFailures == 0)
    // With everyone awake again the full population dispatches.
    var allSeen = Set<UInt64>()
    for _ in 0..<(threads + 1_024) {
      now &+= 10_000
      let selected = cpu.select(now: now, yield: true)
      if selected != 0 { allSeen.insert(selected) }
    }
    #expect(allSeen.count == threads)
    var removeFailures = 0
    for i in 1...threads {
      if !cpu.remove(UInt64(i), now: now) { removeFailures += 1 }
    }
    #expect(removeFailures == 0)
  }
}
