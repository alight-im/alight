import Foundation
import KCore
import Testing

/// A hosted wait-on-address scheduler exact enough to exercise the 64-bit
/// generation state machines of `KernelCompletion` and `KernelWaitQueue`
/// under real thread contention. Each distinct word address owns one
/// condition; the compare against the expected value and the queueing happen
/// inside that condition's critical region, and `wake` signals inside the
/// same region, so a wake cannot pass between the compare and the sleep.
/// That is exactly the atomicity contract `KernelSleepLockBackend` documents.
///
/// A wait that exceeds its deadline is test evidence of a lost wake: it is
/// counted and reported as an interruption so a broken implementation cannot
/// leak threads into the rest of the test process, and every test asserts the
/// timeout count is zero. `beforeCompare` is a test hook running inside the
/// condition's critical region immediately before the atomic compare; it
/// stages the exact race windows the state machines are designed against.
private final class Wait64ConcurrencyBackend: KernelSleepLockBackend, @unchecked Sendable {
  private let tableLock = NSLock()
  private var conditions: [UInt: NSCondition] = [:]
  private var tokens: [ObjectIdentifier: UInt32] = [:]
  private var nextToken: UInt32 = 1
  private var timeouts = 0
  private var queued64 = 0

  /// Test hook run inside the word's critical region before the compare.
  /// Keyed by the number of the wait64 call (1-based) so one exact wait in a
  /// staged interleaving can be paused or preceded by a state transition.
  var beforeCompare: ((UInt, UInt64, Int) -> Void)?
  private var wait64Calls = 0

  private func condition(for address: UInt) -> NSCondition {
    tableLock.lock()
    defer { tableLock.unlock() }
    if let existing = conditions[address] { return existing }
    let created = NSCondition()
    conditions[address] = created
    return created
  }

  func currentOwnerToken() -> UInt32? {
    tableLock.lock()
    defer { tableLock.unlock() }
    let thread = ObjectIdentifier(Thread.current)
    if let token = tokens[thread] { return token }
    guard nextToken & 0x8000_0000 == 0 else { return nil }
    let token = nextToken
    nextToken += 1
    tokens[thread] = token
    return token
  }

  func ownerCanSpin(_ ownerToken: UInt32) -> Bool { false }
  func spinPause() {}

  func wait32(wordAddress: UInt, expected: UInt32, ownerToken: UInt32) -> Bool { false }

  func wait64(wordAddress: UInt, expected: UInt64) -> Bool {
    let word = UnsafeMutablePointer<UInt64>(bitPattern: wordAddress)!
    let condition = condition(for: wordAddress)
    condition.lock()
    wait64Calls += 1
    let call = wait64Calls
    if let beforeCompare {
      beforeCompare(wordAddress, expected, call)
    }
    guard word.pointee == expected else {
      condition.unlock()
      return false
    }
    queued64 += 1
    let signalled = condition.wait(until: Date().addingTimeInterval(3))
    queued64 -= 1
    if !signalled {
      tableLock.lock()
      timeouts += 1
      tableLock.unlock()
    }
    condition.unlock()
    // A timeout is interruption evidence, never a slept-through transition.
    return signalled
  }

  func wake(wordAddress: UInt, count: UInt32) -> UInt32 {
    let condition = condition(for: wordAddress)
    condition.lock()
    defer { condition.unlock() }
    if count == UInt32.max {
      condition.broadcast()
      return UInt32(queued64)
    }
    var woken: UInt32 = 0
    while woken < count, woken < queued64 {
      condition.signal()
      woken += 1
    }
    return woken
  }

  func timeoutCount() -> Int {
    tableLock.lock()
    defer { tableLock.unlock() }
    return timeouts
  }

  func queuedWaiters() -> Int {
    tableLock.lock()
    defer { tableLock.unlock() }
    return queued64
  }

  func waitForQueued64(_ target: Int, timeout: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if queuedWaiters() >= target { return true }
      Thread.sleep(forTimeInterval: 0.001)
    }
    return queuedWaiters() >= target
  }
}

private final class CompletionBox<Backend: KernelSleepLockBackend>: @unchecked Sendable {
  let completion: KernelCompletion<Backend>
  init(backend: Backend) { completion = KernelCompletion(backend: backend) }
}

private final class WaitQueueBox<Backend: KernelSleepLockBackend>: @unchecked Sendable {
  let queue: KernelWaitQueue<Backend>
  init(backend: Backend) { queue = KernelWaitQueue(backend: backend) }
}

private final class CompletionOutcomes: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [Int: KernelWaitOutcome] = [:]

  func record(_ outcome: KernelWaitOutcome, at index: Int) {
    lock.lock()
    values[index] = outcome
    lock.unlock()
  }

  func snapshot() -> [Int: KernelWaitOutcome] {
    lock.lock()
    defer { lock.unlock() }
    return values
  }
}

/// Every thread asleep on the incomplete word must be woken by the single
/// completion edge and observe the completed state; none may time out.
@Test func kernelCompletionWakeReachesEveryQueuedWaiterUnderContention() {
  let backend = Wait64ConcurrencyBackend()
  let box = CompletionBox(backend: backend)

  let finished = DispatchGroup()
  let outcomes = CompletionOutcomes()
  for index in 0..<4 {
    finished.enter()
    Thread {
      defer { finished.leave() }
      outcomes.record(box.completion.wait(), at: index)
    }.start()
  }

  #expect(backend.waitForQueued64(4, timeout: 2))
  let completed = box.completion.complete()
  #expect(completed)
  #expect(finished.wait(timeout: .now() + .seconds(4)) == .success)
  #expect(backend.timeoutCount() == 0)
  let observed = outcomes.snapshot()
  #expect(observed.count == 4)
  #expect(observed.values.allSatisfy { $0 == .signalled })
}

/// The atomic compare at queue time is what closes the race between a
/// completion published after the waiter's first load but before it reaches
/// the scheduler queue. The hook publishes the completion inside the wait,
/// after the waiter committed to queue but before the compare runs; the wait
/// must then fail the compare and report signalled without ever sleeping.
@Test func kernelCompletionCannotSleepThroughACompletionPublishedBeforeQueueing() {
  let backend = Wait64ConcurrencyBackend()
  let box = CompletionBox(backend: backend)
  final class PublishState: @unchecked Sendable {
    var published = false
  }
  let state = PublishState()
  backend.beforeCompare = { _, _, _ in
    guard !state.published else { return }
    state.published = true
    // The completer's own edge: publish first, wake after. The wake finds no
    // waiter yet, exactly the interleaving the atomic compare must close.
    _ = box.completion.complete()
  }

  let outcome = box.completion.wait()
  #expect(state.published)
  #expect(outcome == .signalled)
  #expect(backend.timeoutCount() == 0)
  let complete = box.completion.isComplete()
  #expect(complete)
}

/// A generation advance between the waiter's sample and its queueing must be
/// observed rather than slept through. The hook advances the queue inside the
/// first wait after the waiter committed to queue but before the compare; the
/// compare must fail and the wait must report signalled immediately.
@Test func kernelWaitQueueCannotSleepThroughAGenerationAdvancedBeforeQueueing() {
  let backend = Wait64ConcurrencyBackend()
  let box = WaitQueueBox(backend: backend)
  final class AdvanceState: @unchecked Sendable {
    var advanced = false
  }
  let state = AdvanceState()
  let sample = box.queue.generation()
  backend.beforeCompare = { _, _, _ in
    guard !state.advanced else { return }
    state.advanced = true
    // Exactly the signaler's ordering: generation first, wake second. The
    // wake reaches nobody because this waiter has not queued yet.
    _ = box.queue.wakeOne()
  }

  let outcome = box.queue.wait(expectedGeneration: sample)
  #expect(state.advanced)
  #expect(outcome == .signalled)
  let generation = box.queue.generation()
  #expect(generation == sample + 1)
  #expect(backend.timeoutCount() == 0)
}

/// Churn: while one signaler advances generations, waiters repeatedly sample
/// and sleep on the moving epoch. The signaler keeps advancing until every
/// waiter has finished its fixed number of waits, so no waiter can be left
/// asleep on the final epoch; every individual wait ends at the next
/// generation advance and no wait may time out.
@Test func kernelWaitQueueChurnNeverLosesAWakeUnderRealContention() {
  let backend = Wait64ConcurrencyBackend()
  let box = WaitQueueBox(backend: backend)

  final class CompletionCount: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func add(_ count: Int = 1) {
      lock.lock()
      value += count
      lock.unlock()
    }
    func read() -> Int {
      lock.lock()
      defer { lock.unlock() }
      return value
    }
  }

  let waitsPerWaiter = 50
  let waiterCount = 3
  let completions = CompletionCount()
  let observedWaits = CompletionCount()
  let finished = DispatchGroup()

  for _ in 0..<waiterCount {
    finished.enter()
    Thread {
      defer { finished.leave() }
      var local = 0
      for _ in 0..<waitsPerWaiter {
        let sample = box.queue.generation()
        _ = box.queue.wait(expectedGeneration: sample)
        local += 1
      }
      observedWaits.add(local)
      completions.add()
    }.start()
  }

  let signallerFinished = DispatchGroup()
  signallerFinished.enter()
  let signaller = Thread {
    defer { signallerFinished.leave() }
    while completions.read() < waiterCount {
      _ = box.queue.wakeAll()
      Thread.sleep(forTimeInterval: 0.0002)
    }
  }
  signaller.start()

  #expect(finished.wait(timeout: .now() + .seconds(6)) == .success)
  #expect(signallerFinished.wait(timeout: .now() + .seconds(2)) == .success)
  #expect(observedWaits.read() == waiterCount * waitsPerWaiter)
  #expect(backend.timeoutCount() == 0)
}
