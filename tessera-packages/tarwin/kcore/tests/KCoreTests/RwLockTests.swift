import Foundation
import KCore
import Testing

private final class FakeRwLockBackend: KernelRwLockBackend, @unchecked Sendable {
  var token: UInt32? = 7
  var waitsRW: [(lock: UInt, word: UInt, expected: UInt64, stateBefore: UInt64)] = []
  var acquisitions: [(lock: UInt, owner: UInt32, shared: Bool)] = []
  var releases: [(lock: UInt, owner: UInt32, shared: Bool)] = []
  var wakeCalls: [(address: UInt, count: UInt32)] = []
  var waitRWReturns = 0
  var mutateOnWaitRW: [(UInt, UInt) -> Void] = []

  func currentOwnerToken() -> UInt32? { token }
  func ownerCanSpin(_ ownerToken: UInt32) -> Bool { false }
  func spinPause() {}
  func wait32(wordAddress: UInt, expected: UInt32, ownerToken: UInt32) -> Bool { false }
  func wait64(wordAddress: UInt, expected: UInt64) -> Bool { false }

  func wake(wordAddress: UInt, count: UInt32) -> UInt32 {
    wakeCalls.append((wordAddress, count))
    return 0
  }

  func rwLockDidAcquire(lockAddress: UInt, ownerToken: UInt32, shared: Bool) {
    acquisitions.append((lockAddress, ownerToken, shared))
  }

  func rwLockDidRelease(lockAddress: UInt, ownerToken: UInt32, shared: Bool) {
    releases.append((lockAddress, ownerToken, shared))
  }

  func waitRW(lockAddress: UInt, wordAddress: UInt, expected: UInt64) -> Bool {
    let stateBefore = UnsafeMutablePointer<UInt64>(bitPattern: lockAddress)?.pointee ?? 0
    waitsRW.append((lockAddress, wordAddress, expected, stateBefore))
    waitRWReturns += 1
    if !mutateOnWaitRW.isEmpty {
      let mutate = mutateOnWaitRW.removeFirst()
      mutate(lockAddress, wordAddress)
      return true
    }
    return false
  }
}

private func addWriterGeneration(_ lock: UInt, _ word: UInt) {
  UnsafeMutablePointer<UInt64>(bitPattern: lock)?.pointee -= 1
  UnsafeMutablePointer<UInt64>(bitPattern: word)?.pointee &+= 1
}

@Test func kernelRwLockUncontendedSharedOwnersRegisterAndReleaseInPairs() {
  let backend = FakeRwLockBackend()
  let lock = KernelRwLock(backend: backend)
  func lockShared() -> Bool { lock.lockShared() }
  func tryShared() -> Bool { lock.tryLockShared() }
  #expect(lockShared())
  backend.token = 8
  #expect(tryShared())
  #expect(backend.waitsRW.isEmpty)

  lock.unlockShared()
  backend.token = 7
  lock.unlockShared()
  #expect(backend.acquisitions.count == 2)
  #expect(backend.acquisitions.allSatisfy { $0.shared })
  #expect(backend.releases.count == 2)
  #expect(backend.releases.allSatisfy { $0.shared })
  #expect(backend.releases.map(\.owner).sorted() == [7, 8])
  #expect(backend.wakeCalls.isEmpty)
}

@Test func kernelRwLockUncontendedExclusiveOwnershipExcludesNewOwners() {
  let backend = FakeRwLockBackend()
  let lock = KernelRwLock(backend: backend)
  func lockExclusive() -> Bool { lock.lockExclusive() }
  func tryExclusive() -> Bool { lock.tryLockExclusive() }
  func tryShared() -> Bool { lock.tryLockShared() }
  #expect(lockExclusive())
  backend.token = 8
  #expect(!tryExclusive())
  #expect(!tryShared())
  backend.token = 7
  lock.unlockExclusive()

  #expect(backend.acquisitions.count == 1)
  #expect(backend.acquisitions[0].owner == 7)
  #expect(!backend.acquisitions[0].shared)
  #expect(backend.releases.count == 1)
  #expect(!backend.releases[0].shared)
  #expect(backend.waitsRW.isEmpty)
}

@Test func kernelRwLockWriterJoinsSemanticWaitingSetBeforeSleeping() {
  let backend = FakeRwLockBackend()
  backend.mutateOnWaitRW.append(addWriterGeneration)
  let lock = KernelRwLock(backend: backend)
  func lockShared() -> Bool { lock.lockShared() }
  func lockExclusive() -> Bool { lock.lockExclusive() }
  #expect(lockShared())

  backend.token = 9
  #expect(lockExclusive())
  #expect(backend.waitsRW.count == 1)
  let wait = backend.waitsRW[0]
  #expect(wait.expected == 0)
  #expect(wait.stateBefore & 0xffff_ffff == 1)
  #expect((wait.stateBefore >> 32) & 0x7fff_ffff == 1)
  #expect(wait.stateBefore & (UInt64(1) << 63) == 0)
  #expect(backend.acquisitions.map(\.owner) == [7, 9])
  #expect(backend.acquisitions.map(\.shared) == [true, false])
  lock.unlockExclusive()
}

@Test func kernelRwLockSharedOwnerWaitsBehindActiveWriterUntilGenerationAdvance() {
  let backend = FakeRwLockBackend()
  backend.token = 9
  let lock = KernelRwLock(backend: backend)
  func lockExclusive() -> Bool { lock.lockExclusive() }
  func lockShared() -> Bool { lock.lockShared() }
  #expect(lockExclusive())

  backend.token = 7
  backend.mutateOnWaitRW.append { lockAddress, wordAddress in
    UnsafeMutablePointer<UInt64>(bitPattern: lockAddress)?.pointee &= ~(UInt64(1) << 63)
    UnsafeMutablePointer<UInt64>(bitPattern: wordAddress)?.pointee &+= 1
  }
  #expect(lockShared())
  #expect(backend.waitsRW.count == 1)
  #expect(backend.waitsRW[0].stateBefore & (UInt64(1) << 63) != 0)
  #expect(backend.waitsRW[0].expected == 0)
  #expect(backend.acquisitions.map(\.shared) == [false, true])
  lock.unlockShared()
}

@Test func kernelRwLockLockAcquisitionRetriesBackendInterruption() {
  let backend = FakeRwLockBackend()
  let lock = KernelRwLock(backend: backend)
  func lockShared() -> Bool { lock.lockShared() }
  func lockExclusive() -> Bool { lock.lockExclusive() }
  #expect(lockShared())
  backend.token = 9
  backend.mutateOnWaitRW.append { _, _ in }
  backend.mutateOnWaitRW.append(addWriterGeneration)
  #expect(lockExclusive())
  #expect(backend.waitsRW.count == 2)
  lock.unlockExclusive()
}

/// A hosted wait-on-address scheduler for the reader-writer lock, keyed by
/// word address the way the kernel's wait tables are: a wake on one
/// generation word can never be consumed by a waiter of the other. Each
/// word's NSCondition makes the compare-and-queue step atomic with the wake,
/// which is the backend contract the lock's generation protocol depends on.
/// A wait that outlives its deadline is test evidence of a missed wake; it
/// broadcasts only so a broken chain cannot leak threads into the rest of
/// the test process.
private final class ConditionRwLockBackend: KernelRwLockBackend, @unchecked Sendable {
  private let tableLock = NSLock()
  private var conditions: [UInt: NSCondition] = [:]
  private var queuedPerWord: [UInt: Int] = [:]
  private var tokens: [ObjectIdentifier: UInt32] = [:]
  private var nextToken: UInt32 = 1
  private var timeouts = 0
  private var sharedAcquisitions = 0
  private var exclusiveAcquisitions = 0
  private var sharedReleases = 0
  private var exclusiveReleases = 0
  private var criticalReaders = 0
  private var criticalWriter = false
  private var overlapViolations = 0
  private var criticalEntries: [Bool] = []

  private func locked<R>(_ body: () -> R) -> R {
    tableLock.lock()
    defer { tableLock.unlock() }
    return body()
  }

  private func condition(for word: UInt) -> NSCondition {
    if let existing = conditions[word] { return existing }
    let created = NSCondition()
    conditions[word] = created
    return created
  }

  func currentOwnerToken() -> UInt32? {
    locked {
      let thread = ObjectIdentifier(Thread.current)
      if let token = tokens[thread] { return token }
      guard nextToken & 0x8000_0000 == 0 else { return nil }
      let token = nextToken
      nextToken += 1
      tokens[thread] = token
      return token
    }
  }

  func ownerCanSpin(_ ownerToken: UInt32) -> Bool { false }
  func spinPause() {}
  func wait32(wordAddress: UInt, expected: UInt32, ownerToken: UInt32) -> Bool { false }
  func wait64(wordAddress: UInt, expected: UInt64) -> Bool { false }

  func wake(wordAddress: UInt, count: UInt32) -> UInt32 {
    let queueCondition: NSCondition = locked { condition(for: wordAddress) }
    queueCondition.lock()
    let queued = locked { queuedPerWord[wordAddress] ?? 0 }
    var woken: UInt32 = 0
    if count == UInt32.max {
      queueCondition.broadcast()
      woken = UInt32(queued)
    } else {
      while woken < count && woken < queued {
        queueCondition.signal()
        woken += 1
      }
    }
    queueCondition.unlock()
    return woken
  }

  func rwLockDidAcquire(lockAddress: UInt, ownerToken: UInt32, shared: Bool) {
    locked {
      if shared {
        sharedAcquisitions += 1
      } else {
        exclusiveAcquisitions += 1
      }
    }
  }

  func rwLockDidRelease(lockAddress: UInt, ownerToken: UInt32, shared: Bool) {
    locked {
      if shared {
        sharedReleases += 1
      } else {
        exclusiveReleases += 1
      }
    }
  }

  /// Enter the ownership interval the lock is expected to exclude. This is
  /// deliberately separate from priority-inheritance registration: release
  /// registration is conservative and may overlap the next owner, while the
  /// state word must never let two incompatible critical intervals overlap.
  func enterCritical(shared: Bool) {
    locked {
      if shared {
        if criticalWriter { overlapViolations += 1 }
        criticalReaders += 1
      } else {
        if criticalWriter || criticalReaders != 0 { overlapViolations += 1 }
        criticalWriter = true
      }
      criticalEntries.append(shared)
    }
  }

  func leaveCritical(shared: Bool) {
    locked {
      if shared {
        criticalReaders -= 1
      } else {
        criticalWriter = false
      }
    }
  }

  func waitRW(lockAddress: UInt, wordAddress: UInt, expected: UInt64) -> Bool {
    let queueCondition: NSCondition = locked { condition(for: wordAddress) }
    let word = UnsafeMutablePointer<UInt64>(bitPattern: wordAddress)!
    queueCondition.lock()
    guard word.pointee == expected else {
      queueCondition.unlock()
      return false
    }
    locked { queuedPerWord[wordAddress, default: 0] += 1 }
    let signalled = queueCondition.wait(until: Date().addingTimeInterval(2))
    locked { queuedPerWord[wordAddress, default: 1] -= 1 }
    if !signalled {
      locked { timeouts += 1 }
      queueCondition.broadcast()
    }
    queueCondition.unlock()
    return true
  }

  func queuedCount() -> Int {
    locked { queuedPerWord.values.reduce(0, +) }
  }

  func waitForQueued(_ target: Int, timeout: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if queuedCount() >= target { return true }
      Thread.sleep(forTimeInterval: 0.001)
    }
    return queuedCount() >= target
  }

  func timeoutCount() -> Int { locked { timeouts } }
  func overlapCount() -> Int { locked { overlapViolations } }
  func criticalEntryOrder() -> [Bool] { locked { criticalEntries } }

  func pairing() -> (shared: Bool, exclusive: Bool) {
    locked {
      (shared: sharedAcquisitions == sharedReleases,
        exclusive: exclusiveAcquisitions == exclusiveReleases)
    }
  }
}

private final class RwLockBox<Backend: KernelRwLockBackend>: @unchecked Sendable {
  let lock: KernelRwLock<Backend>
  init(backend: Backend) { lock = KernelRwLock(backend: backend) }
}

/// Release a group of hosted threads into one lock-acquisition burst. The
/// gate is test synchronization only; the lock under test receives no help
/// from it after the burst begins.
private final class RwLockThreadGate: @unchecked Sendable {
  private let condition = NSCondition()
  private let target: Int
  private var arrived = 0
  private var open = false

  init(target: Int) { self.target = target }

  func arrive() {
    condition.lock()
    arrived += 1
    if arrived == target {
      open = true
      condition.broadcast()
    }
    while !open { condition.wait() }
    condition.unlock()
  }
}

private func joinAll(_ threads: [Thread]) {
  for thread in threads {
    while !thread.isFinished { Thread.sleep(forTimeInterval: 0.001) }
  }
}

@Test func kernelRwLockWriterWakeChainReachesEveryQueuedWriter() {
  let backend = ConditionRwLockBackend()
  let box = RwLockBox(backend: backend)
  func lockExclusive() -> Bool { box.lock.lockExclusive() }
  #expect(lockExclusive())

  let writerCount = 4
  var threads: [Thread] = []
  for _ in 0..<writerCount {
    let thread = Thread {
      guard box.lock.lockExclusive() else { return }
      box.lock.unlockExclusive()
    }
    thread.start()
    threads.append(thread)
  }
  #expect(backend.waitForQueued(writerCount, timeout: 5))
  box.lock.unlockExclusive()
  joinAll(threads)

  #expect(backend.timeoutCount() == 0)
  let pairing = backend.pairing()
  #expect(pairing.exclusive)
}

@Test func kernelRwLockQueuedReadersAllWakeWhenTheLastWriterLeaves() {
  let backend = ConditionRwLockBackend()
  let box = RwLockBox(backend: backend)
  func lockExclusive() -> Bool { box.lock.lockExclusive() }
  #expect(lockExclusive())

  let readerCount = 3
  var threads: [Thread] = []
  for _ in 0..<readerCount {
    let thread = Thread {
      guard box.lock.lockShared() else { return }
      box.lock.unlockShared()
    }
    thread.start()
    threads.append(thread)
  }
  #expect(backend.waitForQueued(readerCount, timeout: 5))
  box.lock.unlockExclusive()
  joinAll(threads)

  #expect(backend.timeoutCount() == 0)
  let pairing = backend.pairing()
  #expect(pairing.shared)
}

@Test func kernelRwLockQueuedWriterExcludesNewReadersUntilItRuns() {
  let backend = ConditionRwLockBackend()
  let box = RwLockBox(backend: backend)
  func lockShared() -> Bool { box.lock.lockShared() }
  #expect(lockShared())

  let writer = Thread {
    guard box.lock.lockExclusive() else { return }
    backend.enterCritical(shared: false)
    backend.leaveCritical(shared: false)
    box.lock.unlockExclusive()
  }
  writer.start()
  #expect(backend.waitForQueued(1, timeout: 5))

  let reader = Thread {
    guard box.lock.lockShared() else { return }
    backend.enterCritical(shared: true)
    backend.leaveCritical(shared: true)
    box.lock.unlockShared()
  }
  reader.start()
  #expect(backend.waitForQueued(2, timeout: 5))

  box.lock.unlockShared()
  joinAll([writer, reader])

  #expect(backend.timeoutCount() == 0)
  #expect(backend.criticalEntryOrder() == [false, true])
}

@Test func kernelRwLockExclusiveHandoffChurnRetiresEveryOwnerCleanly() {
  let backend = ConditionRwLockBackend()
  let box = RwLockBox(backend: backend)
  let writerCount = 6
  let iterations = 300
  let gate = RwLockThreadGate(target: writerCount)

  var threads: [Thread] = []
  for _ in 0..<writerCount {
    let thread = Thread {
      gate.arrive()
      for _ in 0..<iterations {
        guard box.lock.lockExclusive() else { continue }
        // Keep the exclusive interval empty: this test's behavior is the
        // ownership handoff itself, where the auxiliary owner token must be
        // retired before the state word admits a successor.
        box.lock.unlockExclusive()
      }
    }
    thread.start()
    threads.append(thread)
  }
  joinAll(threads)

  #expect(backend.timeoutCount() == 0)
  let pairing = backend.pairing()
  #expect(pairing.exclusive)
}

@Test func kernelRwLockChurnNeverOverlapsSharedAndExclusiveOwnership() {
  let backend = ConditionRwLockBackend()
  let box = RwLockBox(backend: backend)
  let iterations = 100

  var threads: [Thread] = []
  for index in 0..<5 {
    let writer = index < 2
    let thread = Thread {
      for _ in 0..<iterations {
        if writer {
          guard box.lock.lockExclusive() else { continue }
          backend.enterCritical(shared: false)
          backend.leaveCritical(shared: false)
          box.lock.unlockExclusive()
        } else {
          guard box.lock.lockShared() else { continue }
          backend.enterCritical(shared: true)
          backend.leaveCritical(shared: true)
          box.lock.unlockShared()
        }
      }
    }
    thread.start()
    threads.append(thread)
  }
  joinAll(threads)

  #expect(backend.timeoutCount() == 0)
  #expect(backend.overlapCount() == 0)
  let pairing = backend.pairing()
  #expect(pairing.shared)
  #expect(pairing.exclusive)
}
