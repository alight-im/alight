import Foundation
import KCore
import Testing

private func makeFanoutStorage(
  cpuCount: Int
) -> (slots: UnsafeMutablePointer<KernelRemoteCall>, evidence: UnsafeMutablePointer<UInt64>) {
  let slots = UnsafeMutablePointer<KernelRemoteCall>.allocate(capacity: cpuCount)
  for index in 0..<cpuCount { (slots + index).initialize(to: KernelRemoteCall()) }
  let evidenceWords = KernelRemoteCallFanout.evidenceWordCount(cpuCount: cpuCount)
  let evidence = UnsafeMutablePointer<UInt64>.allocate(capacity: evidenceWords)
  evidence.initialize(repeating: 0, count: evidenceWords)
  return (slots, evidence)
}

private func makeQueues(
  _ count: Int
) -> UnsafeMutablePointer<KernelRemoteCallQueue> {
  let queues = UnsafeMutablePointer<KernelRemoteCallQueue>.allocate(capacity: count)
  for index in 0..<count { (queues + index).initialize(to: KernelRemoteCallQueue()) }
  return queues
}

private func targetBitmap(
  _ cpus: [Int], words: Int
) -> UnsafeMutableBufferPointer<UInt64> {
  let buffer = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: words)
  buffer.initialize(repeating: 0)
  for cpu in cpus { buffer[cpu / 64] |= UInt64(1) << (cpu % 64) }
  return buffer
}

// Swift Testing's generic assertion syntax requires copyable operands.
// Evaluate each kernel-object condition before entering that machinery; the
// recorded value is still an ordinary test expectation.
private func expectKernelCondition(_ condition: Bool) {
  #expect(condition)
}

@Test func fanoutRefusesBadGeometryAndMalformedTargetBitmaps() {
  let cpuCount = 8
  let words = KernelRemoteCallFanout.bitmapWordCount(cpuCount: cpuCount)
  #expect(words == 1)
  #expect(KernelRemoteCallFanout.bitmapWordCount(cpuCount: 0) == 0)
  #expect(KernelRemoteCallFanout.bitmapWordCount(cpuCount: 4097) == 0)
  #expect(KernelRemoteCallFanout.evidenceWordCount(cpuCount: cpuCount) == 2 * words)

  let (slots, evidence) = makeFanoutStorage(cpuCount: cpuCount)
  defer { slots.deallocate(); evidence.deallocate() }
  guard let fanout = KernelRemoteCallFanout(
    slots: UnsafeMutableBufferPointer(start: slots, count: cpuCount),
    evidence: UnsafeMutableBufferPointer(start: evidence, count: 2 * words),
    cpuCount: cpuCount
  ) else {
    Issue.record("fanout refused valid geometry")
    return
  }
  // Too little storage is refused.
  let shortSlots = UnsafeMutableBufferPointer(start: slots, count: cpuCount - 1)
  let shortGeometryRefused = KernelRemoteCallFanout(
    slots: shortSlots,
    evidence: UnsafeMutableBufferPointer(start: evidence, count: 2 * words),
    cpuCount: cpuCount
  ) == nil
  #expect(shortGeometryRefused)

  let queues = makeQueues(cpuCount)
  defer { queues.deallocate() }
  let queueFor: (Int) -> UnsafeMutablePointer<KernelRemoteCallQueue> = { queues + $0 }

  // Wrong bitmap length, tail bits and an empty target set are each refused
  // before mutation: the control word stays idle and nothing is posted.
  let short = targetBitmap([1], words: 0)
  defer { short.deallocate() }
  expectKernelCondition(fanout.begin(routine: 1, argument: 0, targets: .init(short), queue: queueFor) == .malformed)

  let tailBits = targetBitmap([cpuCount], words: words)
  defer { tailBits.deallocate() }
  // cpuCount itself is outside a machine of cpuCount CPUs 0..<cpuCount.
  expectKernelCondition(fanout.begin(routine: 1, argument: 0, targets: .init(tailBits), queue: queueFor) == .malformed)

  let empty = targetBitmap([], words: words)
  defer { empty.deallocate() }
  expectKernelCondition(fanout.begin(routine: 1, argument: 0, targets: .init(empty), queue: queueFor) == .malformed)

  expectKernelCondition(fanout.isIdle())
  for cpu in 0..<cpuCount {
    expectKernelCondition((queues + cpu).pointee.isEmpty())
  }
  expectKernelCondition(fanout.completion() == nil)
  expectKernelCondition(!fanout.finish())
}

@Test func fanoutPostsExactlyTheNamedTargetsWithExactSignalEvidence() {
  let cpuCount = 4
  let words = KernelRemoteCallFanout.bitmapWordCount(cpuCount: cpuCount)
  let (slots, evidence) = makeFanoutStorage(cpuCount: cpuCount)
  defer { slots.deallocate(); evidence.deallocate() }
  guard let fanout = KernelRemoteCallFanout(
    slots: UnsafeMutableBufferPointer(start: slots, count: cpuCount),
    evidence: UnsafeMutableBufferPointer(start: evidence, count: 2 * words),
    cpuCount: cpuCount
  ) else {
    Issue.record("fanout refused valid geometry")
    return
  }
  let queues = makeQueues(cpuCount)
  defer { queues.deallocate() }
  let queueFor: (Int) -> UnsafeMutablePointer<KernelRemoteCallQueue> = { queues + $0 }

  // Occupy CPU 2's queue with an unrelated foreign call first: the fanout's
  // post still lands, but no signal is required for that CPU because the
  // foreign sender's signal covers the drain.
  let foreign = UnsafeMutablePointer<KernelRemoteCall>.allocate(capacity: 1)
  foreign.initialize(to: KernelRemoteCall())
  defer { foreign.deallocate() }
  expectKernelCondition((queues + 2).pointee.post(foreign, routine: 99, argument: 0) == .queued(interruptTarget: true))

  let targets = targetBitmap([0, 2, 3], words: words)
  defer { targets.deallocate() }
  let outcome = fanout.begin(routine: 7, argument: 42, targets: .init(targets), queue: queueFor)
  #expect(outcome == .begun(targets: 3, posted: 3, signalsRequired: 2))
  expectKernelCondition(!fanout.isIdle())

  // The posted bitmap names exactly the three targets; the signal bitmap
  // names only the two whose queues were empty.
  expectKernelCondition(fanout.postedWord(0) == UInt64(1) | (UInt64(1) << 2) | (UInt64(1) << 3))
  expectKernelCondition(fanout.signalWord(0) == UInt64(1) | (UInt64(1) << 3))
  expectKernelCondition(fanout.postedWord(1) == 0 && fanout.signalWord(1) == 0)
  expectKernelCondition(fanout.postedWord(-1) == 0)

  // Untargeted queues are empty; targeted ones hold the fanout's words.
  expectKernelCondition((queues + 1).pointee.isEmpty())
  var ran: [Int: (UInt64, UInt64)] = [:]
  for cpu in [0, 2, 3] {
    let count = (queues + cpu).pointee.drain { routine, argument in
      ran[cpu, default: (0, 0)] = (routine, argument)
    }
    if cpu == 2 {
      // CPU 2's drain runs the foreign call first, then the fanout's.
      #expect(count == 2)
    } else {
      #expect(count == 1)
    }
    #expect(ran[cpu]?.0 == 7 && ran[cpu]?.1 == 42)
  }
  expectKernelCondition((queues + 1).pointee.isEmpty())

  // Whole-operation completion is exact once every posted slot went idle,
  // and finish releases the fanout.
  expectKernelCondition(fanout.completion()?.completed == 3)
  expectKernelCondition(fanout.completion()?.posted == 3)
  expectKernelCondition(fanout.finish())
  expectKernelCondition(fanout.isIdle())
  expectKernelCondition(fanout.postedWord(0) == 0 && fanout.signalWord(0) == 0)
}

@Test func fanoutRefusesConcurrentBeginAndFinishBeforeCompletion() {
  let cpuCount = 4
  let words = KernelRemoteCallFanout.bitmapWordCount(cpuCount: cpuCount)
  let (slots, evidence) = makeFanoutStorage(cpuCount: cpuCount)
  defer { slots.deallocate(); evidence.deallocate() }
  guard let fanout = KernelRemoteCallFanout(
    slots: UnsafeMutableBufferPointer(start: slots, count: cpuCount),
    evidence: UnsafeMutableBufferPointer(start: evidence, count: 2 * words),
    cpuCount: cpuCount
  ) else {
    Issue.record("fanout refused valid geometry")
    return
  }
  let queues = makeQueues(cpuCount)
  defer { queues.deallocate() }
  let queueFor: (Int) -> UnsafeMutablePointer<KernelRemoteCallQueue> = { queues + $0 }

  let first = targetBitmap([1, 3], words: words)
  defer { first.deallocate() }
  expectKernelCondition(fanout.begin(routine: 1, argument: 0, targets: .init(first), queue: queueFor)
    == .begun(targets: 2, posted: 2, signalsRequired: 2))

  // A second begin while the operation is active is refused whole.
  let second = targetBitmap([0], words: words)
  defer { second.deallocate() }
  expectKernelCondition(fanout.begin(routine: 2, argument: 0, targets: .init(second), queue: queueFor) == .busy)
  expectKernelCondition((queues + 0).pointee.isEmpty())

  // Completion is partial while one target owes the routine, and finish is
  // refused without mutation.
  _ = (queues + 1).pointee.drain { _, _ in }
  expectKernelCondition(fanout.completion()?.completed == 1)
  expectKernelCondition(!fanout.finish())
  expectKernelCondition(!fanout.isIdle())
  // The busy refusal above is still exact after the failed finish.
  expectKernelCondition(fanout.begin(routine: 2, argument: 0, targets: .init(second), queue: queueFor) == .busy)

  _ = (queues + 3).pointee.drain { _, _ in }
  expectKernelCondition(fanout.finish())

  // After release the next operation begins normally, even naming a CPU
  // that the earlier refused operation would have named.
  expectKernelCondition(fanout.begin(routine: 2, argument: 0, targets: .init(second), queue: queueFor)
    == .begun(targets: 1, posted: 1, signalsRequired: 1))
  _ = (queues + 0).pointee.drain { _, _ in }
  expectKernelCondition(fanout.finish())
}

@Test func fanoutReuseAcrossGenerationsKeepsExactEvidence() {
  let cpuCount = 3
  let words = KernelRemoteCallFanout.bitmapWordCount(cpuCount: cpuCount)
  let (slots, evidence) = makeFanoutStorage(cpuCount: cpuCount)
  defer { slots.deallocate(); evidence.deallocate() }
  guard let fanout = KernelRemoteCallFanout(
    slots: UnsafeMutableBufferPointer(start: slots, count: cpuCount),
    evidence: UnsafeMutableBufferPointer(start: evidence, count: 2 * words),
    cpuCount: cpuCount
  ) else {
    Issue.record("fanout refused valid geometry")
    return
  }
  let queues = makeQueues(cpuCount)
  defer { queues.deallocate() }
  let queueFor: (Int) -> UnsafeMutablePointer<KernelRemoteCallQueue> = { queues + $0 }

  var totals: [UInt64] = [0, 0, 0]
  for round: UInt64 in 0..<200 {
    let targets = targetBitmap([0, 1, 2].filter { (Int(round) + $0) % 2 == 0 || $0 == 2 }, words: words)
    let outcome = fanout.begin(routine: round, argument: round &+ 1, targets: .init(targets), queue: queueFor)
    targets.deallocate()
    guard case .begun(_, let posted, _) = outcome else {
      Issue.record("fanout reuse round refused")
      return
    }
    var drained = 0
    while drained < posted {
      for cpu in 0..<cpuCount {
        let count = (queues + cpu).pointee.drain { routine, argument in
          if argument != routine &+ 1 { Issue.record("fanout delivered wrong words") }
          totals[cpu] &+= 1
        }
        drained += count
      }
    }
    expectKernelCondition(fanout.finish())
  }
  // CPU 2 is named in every round; the others alternate in and out.
  #expect(totals[2] == 200)
  #expect(totals[0] + totals[1] == 200)
}

@Test func fanoutWordBoundaryGeometryIsExact() {
  for cpuCount in [64, 65, 130, 4096] {
    let words = KernelRemoteCallFanout.bitmapWordCount(cpuCount: cpuCount)
    #expect(words == (cpuCount - 1) / 64 + 1)
    let (slots, evidence) = makeFanoutStorage(cpuCount: cpuCount)
    defer { slots.deallocate(); evidence.deallocate() }
    guard let fanout = KernelRemoteCallFanout(
      slots: UnsafeMutableBufferPointer(start: slots, count: cpuCount),
      evidence: UnsafeMutableBufferPointer(start: evidence, count: 2 * words),
      cpuCount: cpuCount
    ) else {
      Issue.record("fanout refused valid geometry")
      return
    }
    let queues = makeQueues(cpuCount)
    defer { queues.deallocate() }
    let queueFor: (Int) -> UnsafeMutablePointer<KernelRemoteCallQueue> = { queues + $0 }

    // The highest CPU of the machine is a valid target; one past it is not.
    let highest = targetBitmap([cpuCount - 1], words: words)
    defer { highest.deallocate() }
    let accepted = fanout.begin(routine: 1, argument: 0, targets: .init(highest), queue: queueFor)
    #expect(accepted == .begun(targets: 1, posted: 1, signalsRequired: 1))
    expectKernelCondition(fanout.postedWord(words - 1) == UInt64(1) << ((cpuCount - 1) % 64))
    _ = (queues + cpuCount - 1).pointee.drain { _, _ in }
    expectKernelCondition(fanout.finish())

    // One past the machine is a tail-bit refusal where the final word is
    // partial; for an exact word multiple the bit is not representable in
    // the machine's bitmap width at all.
    if cpuCount % 64 != 0 {
      let beyond = targetBitmap([cpuCount], words: words)
      defer { beyond.deallocate() }
      expectKernelCondition(fanout.begin(routine: 1, argument: 0, targets: .init(beyond), queue: queueFor) == .malformed)
      expectKernelCondition(fanout.isIdle())
    }

    // A target set spanning word boundaries posts exactly its members.
    var spread: [Int] = []
    for cpu in [0, 63, 64, cpuCount - 1] where cpu < cpuCount && !spread.contains(cpu) {
      spread.append(cpu)
    }
    let spreadBitmap = targetBitmap(spread, words: words)
    defer { spreadBitmap.deallocate() }
    guard case .begun(let targets, let posted, _) = fanout.begin(
      routine: 2, argument: 0, targets: .init(spreadBitmap), queue: queueFor
    ) else {
      Issue.record("spread begin refused")
      return
    }
    #expect(targets == spread.count && posted == spread.count)
    for cpu in spread {
      var ran = 0
      _ = (queues + cpu).pointee.drain { _, _ in ran += 1 }
      #expect(ran == 1)
    }
    // No neighbour of a word boundary ran without being named.
    for cpu in [1, 62, 65] where cpu < cpuCount && !spread.contains(cpu) {
      expectKernelCondition((queues + cpu).pointee.isEmpty())
    }
    expectKernelCondition(fanout.finish())
  }
}

private final class FanoutHarness: @unchecked Sendable {
  let cpuCount: Int
  let slots: UnsafeMutablePointer<KernelRemoteCall>
  let evidence: UnsafeMutablePointer<UInt64>
  let queues: UnsafeMutablePointer<KernelRemoteCallQueue>
  let fanout: KernelRemoteCallFanout
  let drainStop = KernelAtomicUInt64(0)
  let routinesRun: UnsafeMutablePointer<KernelAtomicUInt64>

  init?(cpuCount: Int) {
    self.cpuCount = cpuCount
    slots = UnsafeMutablePointer<KernelRemoteCall>.allocate(capacity: cpuCount)
    for index in 0..<cpuCount { (slots + index).initialize(to: KernelRemoteCall()) }
    let evidenceWords = KernelRemoteCallFanout.evidenceWordCount(cpuCount: cpuCount)
    evidence = UnsafeMutablePointer<UInt64>.allocate(capacity: evidenceWords)
    evidence.initialize(repeating: 0, count: evidenceWords)
    queues = UnsafeMutablePointer<KernelRemoteCallQueue>.allocate(capacity: cpuCount)
    for index in 0..<cpuCount { (queues + index).initialize(to: KernelRemoteCallQueue()) }
    routinesRun = UnsafeMutablePointer<KernelAtomicUInt64>.allocate(capacity: cpuCount)
    for index in 0..<cpuCount { (routinesRun + index).initialize(to: KernelAtomicUInt64(0)) }
    guard let fanout = KernelRemoteCallFanout(
      slots: UnsafeMutableBufferPointer(start: slots, count: cpuCount),
      evidence: UnsafeMutableBufferPointer(start: evidence, count: evidenceWords),
      cpuCount: cpuCount
    ) else { return nil }
    self.fanout = fanout
  }

  func destroy() {
    slots.deallocate()
    evidence.deallocate()
    queues.deallocate()
    routinesRun.deallocate()
  }
}

/// Initiators on several threads compete for one fanout while target threads
/// drain their queues. Every accepted operation must run its routine exactly
/// once per posted target, no initiator may be left owning the fanout and
/// the exact per-target totals must match the operations each initiator
/// finished.
@Test func fanoutUnderConcurrentInitiatorsRunsEveryOperationExactlyOnce() {
  let cpuCount = 8
  let rounds = 400
  guard let harness = FanoutHarness(cpuCount: cpuCount) else {
    Issue.record("harness geometry refused")
    return
  }
  defer { harness.destroy() }
  nonisolated(unsafe) let shared = harness

  var drainers: [Thread] = []
  for cpu in 0..<cpuCount {
    let thread = Thread {
      let queue = shared.queues + cpu
      while shared.drainStop.loadAcquire() == 0 {
        _ = queue.pointee.drain { _, _ in
          _ = (shared.routinesRun + cpu).pointee.wrappingAddRelaxed(1)
        }
      }
      // Final drain after the stop signal so no accepted post is left.
      _ = queue.pointee.drain { _, _ in
        _ = (shared.routinesRun + cpu).pointee.wrappingAddRelaxed(1)
      }
    }
    thread.stackSize = 1 << 20
    thread.start()
    drainers.append(thread)
  }

  let words = KernelRemoteCallFanout.bitmapWordCount(cpuCount: cpuCount)
  let finished = UnsafeMutablePointer<KernelAtomicUInt64>.allocate(capacity: cpuCount)
  for index in 0..<cpuCount { (finished + index).initialize(to: KernelAtomicUInt64(0)) }
  defer { finished.deallocate() }
  nonisolated(unsafe) let finishedShared = finished

  var initiators: [Thread] = []
  for initiator in 0..<3 {
    let thread = Thread {
      var completed = 0
      var attempts = 0
      while completed < rounds {
        attempts += 1
        // Each initiator targets a rotating exact set: itself mod cpuCount
        // plus the two neighbours, so every CPU is targeted by someone.
        let base = (initiator + attempts) % cpuCount
        let cpus = [base, (base + 1) % cpuCount, (base + 3) % cpuCount]
        let bitmap = targetBitmap(cpus, words: words)
        let outcome = shared.fanout.begin(
          routine: UInt64(initiator), argument: UInt64(attempts),
          targets: .init(bitmap),
          queue: { shared.queues + $0 }
        )
        bitmap.deallocate()
        guard case .begun(_, let posted, _) = outcome else { continue }
        // Spin on finish; drainer threads make progress independently.
        var spins = 0
        while !shared.fanout.finish() {
          spins += 1
          if spins > 500_000 {
            Issue.record("fanout operation never completed")
            break
          }
        }
        if spins <= 500_000 {
          completed += 1
          for cpu in cpus { _ = (finishedShared + cpu).pointee.wrappingAddRelaxed(1) }
        }
      }
    }
    thread.stackSize = 1 << 20
    thread.start()
    initiators.append(thread)
  }
  for thread in initiators {
    while !thread.isFinished { Thread.sleep(forTimeInterval: 0.005) }
  }
  shared.drainStop.storeRelease(1)
  for thread in drainers {
    while !thread.isFinished { Thread.sleep(forTimeInterval: 0.005) }
  }

  var runTotal: UInt64 = 0
  var finishedTotal: UInt64 = 0
  for cpu in 0..<cpuCount {
    runTotal &+= (shared.routinesRun + cpu).pointee.loadAcquire()
    finishedTotal &+= (finishedShared + cpu).pointee.loadAcquire()
  }
  // Exactly-once: every routine a target ran belongs to an operation an
  // initiator finished, and the fanout ends idle with empty queues.
  #expect(runTotal == finishedTotal)
  #expect(runTotal == UInt64(3 * rounds * 3))
  expectKernelCondition(shared.fanout.isIdle())
  for cpu in 0..<cpuCount {
    expectKernelCondition((shared.queues + cpu).pointee.isEmpty())
  }
}

/// Completion-scan and begin cost for a fixed small target set must not
/// follow the machine's CPU count: the scan reads only the evidence bitmap
/// width plus posted slots, and posting touches only the named targets.
@Test func fanoutCostFollowsTargetsNotMachineWidth() {
  let clock = ContinuousClock()
  func cost(cpuCount: Int, rounds: Int) -> Double {
    let words = KernelRemoteCallFanout.bitmapWordCount(cpuCount: cpuCount)
    let (slots, evidence) = makeFanoutStorage(cpuCount: cpuCount)
    defer { slots.deallocate(); evidence.deallocate() }
    guard let fanout = KernelRemoteCallFanout(
      slots: UnsafeMutableBufferPointer(start: slots, count: cpuCount),
      evidence: UnsafeMutableBufferPointer(start: evidence, count: 2 * words),
      cpuCount: cpuCount
    ) else {
      Issue.record("fanout refused valid geometry")
      return .infinity
    }
    let queues = makeQueues(cpuCount)
    defer { queues.deallocate() }
    let queueFor: (Int) -> UnsafeMutablePointer<KernelRemoteCallQueue> = { queues + $0 }
    let targets = targetBitmap([0, cpuCount / 2], words: words)
    defer { targets.deallocate() }
    var best = Double.infinity
    for _ in 0..<5 {
      let elapsed = clock.measure {
        for _ in 0..<rounds {
          guard case .begun = fanout.begin(
            routine: 1, argument: 0, targets: .init(targets), queue: queueFor
          ) else {
            Issue.record("fanout scale begin refused")
            return
          }
          _ = fanout.completion()
          for cpu in [0, cpuCount / 2] {
            _ = (queues + cpu).pointee.drain { _, _ in }
          }
          if !fanout.finish() {
            Issue.record("fanout scale finish refused")
            return
          }
        }
      }
      best = min(best, Double(elapsed.components.seconds) * 1e9
        + Double(elapsed.components.attoseconds) / 1e9)
    }
    return best / Double(rounds)
  }

  let small = cost(cpuCount: 8, rounds: 20_000)
  let large = cost(cpuCount: 4_096, rounds: 2_000)
  print("fanout begin+complete+finish: \(small) ns on 8 CPUs, \(large) ns on 4096 CPUs")
  // The 4096-CPU machine scans a 64-word evidence bitmap against the
  // 8-CPU machine's single word, so a bounded constant factor is allowed;
  // cost following the 512-fold machine-width ratio is not.
  #expect(large < small * 30 + 400)
}
