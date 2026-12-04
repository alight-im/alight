import TarwinTime
import Testing

// Tarwin §34 massive-scale conformance over §32's timer population: 65,536
// armed timers in one process queue, drained in exact deadline order, with
// cancellation exact at full population. Host component evidence; the
// on-target acceptance keys still require execution on Tarwin.

private func monotonicNow(_ ns: UInt64) -> SystemTime {
  SystemTime(monotonic: ns, boot: ns, utc: nil)
}

@Test func maximumTimerPopulationDrainsInExactDeadlineOrder() {
  let slotCount = 65_536
  var slotStorage = [TimerSlot](repeating: TimerSlot(), count: slotCount)
  slotStorage.withUnsafeMutableBufferPointer { storage in
    guard
      var queue = OneShotTimers(
        storage: storage, identity: 7, domain: .monotonic, wakesSystem: false)
    else {
      Issue.record("maximum timer queue refused")
      return
    }
    // Arm the full population. Deadlines are a bijective permutation of one
    // nanosecond strides so every expiry order comparison is exact: cookie
    // i carries deadline base + perm(i), perm an odd-multiplier permutation.
    let base: UInt64 = 1_000_000_000
    var deadlineOf = [UInt64](repeating: 0, count: slotCount + 1)
    var armed = 0
    for i in 0..<slotCount {
      let perm = UInt64((i &* 8191 &+ 3) & 0xffff)
      let deadline = base &+ perm
      guard
        queue.arm(
          deadline: deadline, at: monotonicNow(0), tolerance: .strict,
          cookie: UInt64(i + 1)) != nil
      else { break }
      deadlineOf[i + 1] = deadline
      armed += 1
    }
    #expect(armed == slotCount)
    // The full population refuses one more arm rather than evicting.
    let overflowArm = queue.arm(
      deadline: base, at: monotonicNow(0), tolerance: .strict, cookie: UInt64.max)
    #expect(overflowArm == nil)

    // Drain everything at once far past the last deadline: cookies must come
    // out in strictly increasing deadline order, each exactly once.
    let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: slotCount)
    output.initialize(repeating: 0)
    let drained = queue.takeDueBatch(at: monotonicNow(base &+ 70_000), into: output)
    #expect(drained == slotCount)
    var seen = [Bool](repeating: false, count: slotCount + 1)
    var previousDeadline: UInt64 = 0
    var ordered = true
    for position in 0..<drained {
      let cookie = Int(output[position])
      if cookie < 1 || cookie > slotCount || seen[cookie] {
        ordered = false
        continue
      }
      seen[cookie] = true
      let deadline = deadlineOf[cookie]
      if deadline < previousDeadline { ordered = false }
      previousDeadline = deadline
    }
    #expect(ordered)
    output.deinitialize()
    output.deallocate()
    // A drained queue is empty: nothing more is due.
    let afterDrain = queue.takeDue(at: monotonicNow(base &+ 70_000))
    #expect(afterDrain == nil)
  }
}

@Test func timerCancellationAtFullPopulationIsExactPerKey() {
  let slotCount = 65_536
  var slotStorage = [TimerSlot](repeating: TimerSlot(), count: slotCount)
  slotStorage.withUnsafeMutableBufferPointer { storage in
    guard
      var queue = OneShotTimers(
        storage: storage, identity: 8, domain: .monotonic, wakesSystem: false)
    else {
      Issue.record("maximum timer queue refused")
      return
    }
    let base: UInt64 = 1_000_000_000
    var keys = [TimerKey?](repeating: nil, count: slotCount + 1)
    var armed = 0
    for i in 0..<slotCount {
      let deadline = base &+ UInt64(i)
      guard
        let key = queue.arm(
          deadline: deadline, at: monotonicNow(0), tolerance: .strict, cookie: UInt64(i + 1))
      else { break }
      keys[i + 1] = key
      armed += 1
    }
    #expect(armed == slotCount)
    // Cancel every second timer at full population. A cancel of a live key
    // is exact; cancelling it again finds nothing.
    var cancelled = 0
    for i in stride(from: 0, through: slotCount - 1, by: 2) {
      if let key = keys[i + 1], queue.cancel(key) { cancelled += 1 }
    }
    // (cancel returns plain Bool; no expectation inside the loop)
    #expect(cancelled == slotCount / 2)
    if let first = keys[1] {
      let cancelledAgain = queue.cancel(first)
      #expect(!cancelledAgain)
    }
    // The survivors fire in deadline order, each exactly once: only the odd
    // cookies remain.
    let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: slotCount)
    output.initialize(repeating: 0)
    let drained = queue.takeDueBatch(at: monotonicNow(base &+ 70_000), into: output)
    #expect(drained == slotCount / 2)
    var monotone = true
    var previous: UInt64 = 0
    var allSurvivors = true
    for position in 0..<drained {
      let cookie = output[position]
      if cookie % 2 != 0 { allSurvivors = false }  // even cookies were cancelled
      if cookie <= previous { monotone = false }
      previous = cookie
    }
    // Cookies were armed in deadline order, so survivor cookies are monotone.
    #expect(monotone)
    // Even-indexed timers (cookies 2, 4, …) carried even cookies? No —
    // cookie i+1 is even exactly when i is odd, and cancellation removed
    // even i. Survivors have even cookies; cancelled had odd cookies.
    #expect(allSurvivors)
    output.deinitialize()
    output.deallocate()
  }
}

@Test func timerArmCancelChurnAtScaleKeepsTheHeapExact() {
  let slotCount = 4_096
  var slotStorage = [TimerSlot](repeating: TimerSlot(), count: slotCount)
  slotStorage.withUnsafeMutableBufferPointer { storage in
    guard
      var queue = OneShotTimers(
        storage: storage, identity: 9, domain: .monotonic, wakesSystem: false)
    else {
      Issue.record("timer queue refused")
      return
    }
    // Repeatedly fill the queue with randomized deadlines, cancel a strided
    // subset and drain the rest, verifying ordered exactness every round.
    var round = 0
    while round < 25 {
      let base = UInt64(round) &* 1_000_000 &+ 1_000_000
      var keys = [TimerKey?](repeating: nil, count: slotCount + 1)
      var deadlineOf = [UInt64](repeating: 0, count: slotCount + 1)
      for i in 0..<slotCount {
        let perm = UInt64((i &* 2047 &+ 11) & 0xfff)
        let deadline = base &+ perm
        guard
          let key = queue.arm(
            deadline: deadline, at: monotonicNow(0), tolerance: .strict,
            cookie: UInt64(i + 1))
        else { Issue.record("churn arm refused"); return }
        keys[i + 1] = key
        deadlineOf[i + 1] = deadline
      }
      var cancelFailures = 0
      for i in stride(from: 0, through: slotCount - 1, by: 3) {
        if let key = keys[i + 1] {
          if !queue.cancel(key) { cancelFailures += 1 }
          keys[i + 1] = nil
        }
      }
      #expect(cancelFailures == 0)
      var expectOrdered = true
      var previousDeadline: UInt64 = 0
      while let cookie = queue.takeDue(at: monotonicNow(base &+ 4_096)) {
        let deadline = deadlineOf[Int(cookie)]
        if deadline < previousDeadline { expectOrdered = false }
        previousDeadline = deadline
      }
      #expect(expectOrdered)
      round += 1
    }
  }
}
