import Foundation
import KCore
import Testing

private func makeCalls(_ count: Int) -> UnsafeMutablePointer<KernelRemoteCall> {
  let calls = UnsafeMutablePointer<KernelRemoteCall>.allocate(capacity: count)
  for index in 0..<count { (calls + index).initialize(to: KernelRemoteCall()) }
  return calls
}

private func idle(_ call: UnsafeMutablePointer<KernelRemoteCall>) -> Bool { call.pointee.isIdle() }

@Test func remoteCallsRunOldestFirstAndOnlyTheFirstPostAsksForAnInterrupt() {
  let queue = KernelRemoteCallQueue()
  let calls = makeCalls(4)
  defer { calls.deallocate() }
  let startsEmpty = queue.isEmpty()
  #expect(startsEmpty)
  let nothing = queue.drain { _, _ in Issue.record("empty queue ran a call") }
  #expect(nothing == 0)

  for index in 0..<4 {
    let posted = queue.post(calls + index, routine: UInt64(10 + index), argument: UInt64(index))
    #expect(posted == .queued(interruptTarget: index == 0))
    #expect(!idle(calls + index))
  }
  let occupied = !queue.isEmpty()
  #expect(occupied)
  // A posted request cannot be posted again, here or on any queue.
  let again = queue.post(calls + 2, routine: 99, argument: 99)
  #expect(again == .busy)

  var order: [UInt64] = []
  let ran = queue.drain { routine, argument in
    if routine != 10 + argument { Issue.record("wrong words") }
    order.append(argument)
  }
  #expect(ran == 4)
  #expect(order == [0, 1, 2, 3])
  let drained = queue.isEmpty()
  #expect(drained)
  for index in 0..<4 { #expect(idle(calls + index)) }

  // Reuse after completion, and the interrupt request starts again.
  let reposted = queue.post(calls + 3, routine: 1, argument: 2)
  #expect(reposted == .queued(interruptTarget: true))
  var words: [UInt64] = []
  let reran = queue.drain { routine, argument in words += [routine, argument] }
  #expect(reran == 1 && words == [1, 2])
}

@Test func remoteCallIsBusyUntilItsRoutineReturnedAndARoutineMayPostAgain() {
  let queue = KernelRemoteCallQueue()
  let calls = makeCalls(2)
  defer { calls.deallocate() }
  let first = queue.post(calls, routine: 1, argument: 0)
  #expect(first == .queued(interruptTarget: true))
  var inner = 0
  var wrong = 0
  let ran = queue.drain { routine, _ in
    // The running request is still the sender's to wait on.
    if idle(calls) { wrong += 1 }
    if queue.post(calls, routine: 7, argument: 0) != .busy { wrong += 1 }
    // A routine posting to its own queue sees it empty: the drain in
    // progress has detached it and does not run the new request.
    if queue.post(calls + 1, routine: 2, argument: 0) != .queued(interruptTarget: true) {
      wrong += 1
    }
    inner += 1
  }
  #expect(ran == 1 && inner == 1 && wrong == 0)
  #expect(idle(calls))
  #expect(!idle(calls + 1))
  var routines: [UInt64] = []
  let second = queue.drain { routine, _ in routines.append(routine) }
  #expect(second == 1 && routines == [2])
}

private final class Shared: @unchecked Sendable {
  let queue = KernelRemoteCallQueue()
  let interrupts = KernelAtomicUInt64(0)
  let finishedSenders = KernelAtomicUInt64(0)
}

/// Senders on other threads post and wait; the target drains only when a
/// post asked for an interrupt, as its handler would. Every call running
/// exactly once, each sender's calls in its order, with no sender left
/// waiting, shows that no interrupt request is lost.
@Test func remoteCallsFromManySendersAllRunWithoutALostInterrupt() {
  let senders = 4
  let perSender = 20_000
  let shared = Shared()
  let calls = makeCalls(senders)
  defer { calls.deallocate() }
  nonisolated(unsafe) let pinned = calls

  var threads: [Thread] = []
  for sender in 0..<senders {
    let thread = Thread {
      let call = pinned + sender
      for sequence in 0..<perSender {
        switch shared.queue.post(call, routine: UInt64(sender), argument: UInt64(sequence)) {
        case .busy:
          Issue.record("idle call reported busy")
        case .queued(let interruptTarget):
          if interruptTarget { _ = shared.interrupts.wrappingAddSeqCst(1) }
        }
        while !idle(call) { sched_yield() }
      }
      _ = shared.finishedSenders.wrappingAddSeqCst(1)
    }
    thread.start()
    threads.append(thread)
  }

  var next = [UInt64](repeating: 0, count: senders)
  var ran = 0
  var served: UInt64 = 0
  let deadline = Date().addingTimeInterval(120)
  while ran < senders * perSender {
    let raised = shared.interrupts.loadRelaxed()
    if raised == served {
      if Date() > deadline { break }
      sched_yield()
      continue
    }
    served = raised
    ran += shared.queue.drain { routine, argument in
      let sender = Int(routine)
      if next[sender] != argument { Issue.record("sender \(sender) ran out of order") }
      next[sender] = argument + 1
    }
  }
  #expect(ran == senders * perSender)
  while shared.finishedSenders.loadRelaxed() != UInt64(senders), Date() < deadline { sched_yield() }
  #expect(shared.finishedSenders.loadRelaxed() == UInt64(senders))
  let empty = shared.queue.isEmpty()
  #expect(empty)
}

/// Benchmark: the cost of one remote call (post and its share of the drain)
/// does not grow with how many calls are queued.
@Test func remoteCallCostPerCallDoesNotFollowQueueLength() {
  let clock = ContinuousClock()
  func nanosecondsPerCall(batch: Int, total: Int) -> Double {
    let queue = KernelRemoteCallQueue()
    let calls = makeCalls(batch)
    defer { calls.deallocate() }
    var best = Double.infinity
    for _ in 0..<5 {
      var ran = 0
      let elapsed = clock.measure {
        for _ in 0..<(total / batch) {
          for index in 0..<batch { _ = queue.post(calls + index, routine: 1, argument: 2) }
          ran += queue.drain { _, _ in }
        }
      }
      #expect(ran == total)
      let nanoseconds =
        Double(elapsed.components.seconds) * 1e9 + Double(elapsed.components.attoseconds) / 1e9
      best = min(best, nanoseconds / Double(total))
    }
    return best
  }
  let small = nanosecondsPerCall(batch: 4, total: 1 << 20)
  let large = nanosecondsPerCall(batch: 1 << 16, total: 1 << 20)
  print("remote call: \(small) ns per call at 4 queued, \(large) ns at 65536 queued")
  // Cache misses on 65,536 distinct requests are allowed for; a cost that
  // followed queue length would be thousands of times larger.
  #expect(large < small * 12 + 200)
}
