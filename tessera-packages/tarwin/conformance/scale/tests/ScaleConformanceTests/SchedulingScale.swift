import TarwinSched
import Testing

// Tarwin §34 massive-scale conformance over §32's thread populations: a run
// queue hosting the per-process default of 8,192 threads, every resident
// thread dispatched under EEVDF fairness, removal and sleep/wake churn exact
// at full population. Host component evidence; the on-target acceptance keys
// still require execution on Tarwin.

private func withWideCPU<T>(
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

@Test func thousandsOfThreadsAllDispatchUnderFairness() {
  let threads = 8_192
  withWideCPU(threads: threads) { cpu in
    var setupFailures = 0
    for i in 1...threads {
      if !cpu.create(id: UInt64(i), qos: SchedClass.normal) { setupFailures += 1 }
    }
    for i in 1...threads {
      if !cpu.wake(UInt64(i), now: 0) { setupFailures += 1 }
    }
    #expect(setupFailures == 0)
    // EEVDF with uniform weights: over a few rotations every resident thread
    // must be selected, and no thread may starve while others repeat.
    var dispatchCounts = [UInt64: Int]()
    var now: UInt64 = 0
    let iterations = threads * 3
    for _ in 0..<iterations {
      now &+= 10_000
      let selected = cpu.select(now: now, yield: true)
      guard selected != 0 else { continue }
      dispatchCounts[selected, default: 0] += 1
    }
    #expect(dispatchCounts.count == threads)
    // No thread dominates: with uniform weights the most-dispatched thread
    // may not run twice what the least-dispatched did over three rotations.
    if let low = dispatchCounts.values.min(), let high = dispatchCounts.values.max() {
      #expect(low > 0)
      #expect(high <= max(2, low * 2 + 2))
    }
    // Cleanup: removing every resident must succeed exactly once each.
    var removeFailures = 0
    for i in 1...threads {
      if !cpu.remove(UInt64(i), now: now) { removeFailures += 1 }
    }
    #expect(removeFailures == 0)
    let emptySelection = cpu.select(now: now + 10_000)
    #expect(emptySelection == 0)
  }
}

@Test func threadRemovalAtScaleNeverDispatchesTheRemoved() {
  let threads = 4_096
  withWideCPU(threads: threads) { cpu in
    var setupFailures = 0
    for i in 1...threads {
      if !cpu.create(id: UInt64(i), qos: SchedClass.utility) { setupFailures += 1 }
    }
    for i in 1...threads {
      if !cpu.wake(UInt64(i), now: 0) { setupFailures += 1 }
    }
    // Remove every odd thread before any dispatch: they must never run.
    for i in stride(from: 1, through: threads, by: 2) {
      if !cpu.remove(UInt64(i), now: 0) { setupFailures += 1 }
    }
    #expect(setupFailures == 0)
    var now: UInt64 = 0
    var seen = Set<UInt64>()
    for _ in 0..<(threads * 2) {
      now &+= 10_000
      let selected = cpu.select(now: now, yield: true)
      if selected != 0 {
        if selected % 2 != 0 { Issue.record("removed thread dispatched") }
        seen.insert(selected)
      }
    }
    #expect(seen.count == threads / 2)
    var teardownFailures = 0
    for i in stride(from: 2, through: threads, by: 2) {
      if !cpu.remove(UInt64(i), now: now) { teardownFailures += 1 }
    }
    #expect(teardownFailures == 0)
  }
}

@Test func sleepWakeChurnAtScaleKeepsDispatchExact() {
  let threads = 2_048
  withWideCPU(threads: threads) { cpu in
    var setupFailures = 0
    for i in 1...threads {
      if !cpu.create(id: UInt64(i), qos: SchedClass.normal) { setupFailures += 1 }
    }
    for i in 1...threads {
      if !cpu.wake(UInt64(i), now: 0) { setupFailures += 1 }
    }
    #expect(setupFailures == 0)
    var now: UInt64 = 0
    // Churn: dispatch, then put a strided subset to sleep and wake it again
    // over many rounds. A sleeping thread must never be selected; a woken
    // one must become selectable again.
    var round = 0
    while round < 20 {
      var sleepFailures = 0
      for i in stride(from: 1, through: threads, by: 7) {
        if !cpu.sleep(UInt64(i), now: now) { sleepFailures += 1 }
      }
      #expect(sleepFailures == 0)
      var sawSleeper = false
      for _ in 0..<256 {
        now &+= 10_000
        let selected = cpu.select(now: now, yield: true)
        if selected != 0 && selected % 7 == 1 { sawSleeper = true }
      }
      #expect(!sawSleeper)
      var wakeFailures = 0
      for i in stride(from: 1, through: threads, by: 7) {
        if !cpu.wake(UInt64(i), now: now) { wakeFailures += 1 }
      }
      #expect(wakeFailures == 0)
      round += 1
    }
    var removeFailures = 0
    for i in 1...threads {
      if !cpu.remove(UInt64(i), now: now) { removeFailures += 1 }
    }
    #expect(removeFailures == 0)
  }
}

@Test func mixedClassesAtScalePreserveClassPrecedence() {
  let backgroundThreads = 2_048
  withWideCPU(threads: backgroundThreads + 64) { cpu in
    var setupFailures = 0
    for i in 1...backgroundThreads {
      if !cpu.create(id: UInt64(i), qos: SchedClass.background) { setupFailures += 1 }
    }
    for i in 1...backgroundThreads {
      if !cpu.wake(UInt64(i), now: 0) { setupFailures += 1 }
    }
    // One interactive thread against thousands of background threads: while
    // it is runnable, precedence must select it over the entire crowd.
    if !cpu.create(id: 999_999, qos: SchedClass.interactive) { setupFailures += 1 }
    if !cpu.wake(999_999, now: 0) { setupFailures += 1 }
    #expect(setupFailures == 0)
    var now: UInt64 = 10_000
    let first = cpu.select(now: now)
    #expect(first == 999_999)
    // After it sleeps, the background crowd dispatches again.
    let slept = cpu.sleep(999_999, now: now)
    #expect(slept)
    now &+= 10_000
    let crowd = cpu.select(now: now, yield: true)
    #expect(crowd != 0)
    #expect(crowd != 999_999)
    var removeFailures = 0
    for i in 1...backgroundThreads {
      if !cpu.remove(UInt64(i), now: now) { removeFailures += 1 }
    }
    if !cpu.remove(999_999, now: now) { removeFailures += 1 }
    #expect(removeFailures == 0)
  }
}
