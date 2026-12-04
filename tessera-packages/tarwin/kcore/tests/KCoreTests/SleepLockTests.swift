import KCore
import Testing

private final class FakeSleepLockBackend: KernelSleepLockBackend, @unchecked Sendable {
  var token: UInt32? = 7
  var canSpin = false
  var pauses = 0
  var waits: [(address: UInt, expected: UInt32, owner: UInt32)] = []
  var wakeCalls: [(address: UInt, count: UInt32)] = []
  var waitReturns = 0
  var clearOnWaitNumber = 1
  var clearOnWaitPreservesWaiters = false
  var waits64: [(address: UInt, expected: UInt64)] = []
  var wait64Returns = 0
  var completeOnWait64Number = 0
  var incrementOnWait64Number = 0
  var interruptWait64 = false

  func currentOwnerToken() -> UInt32? { token }
  func ownerCanSpin(_ ownerToken: UInt32) -> Bool { canSpin }
  func spinPause() { pauses += 1 }

  func wait32(wordAddress: UInt, expected: UInt32, ownerToken: UInt32) -> Bool {
    waits.append((wordAddress, expected, ownerToken))
    waitReturns += 1
    if waitReturns == clearOnWaitNumber {
      UnsafeMutablePointer<UInt32>(bitPattern: wordAddress)?.pointee =
        clearOnWaitPreservesWaiters ? 0x8000_0000 : 0
      return false
    }
    return true
  }

  func wait64(wordAddress: UInt, expected: UInt64) -> Bool {
    waits64.append((wordAddress, expected))
    wait64Returns += 1
    if wait64Returns == completeOnWait64Number {
      UnsafeMutablePointer<UInt64>(bitPattern: wordAddress)?.pointee = 1
      return false
    }
    if wait64Returns == incrementOnWait64Number {
      UnsafeMutablePointer<UInt64>(bitPattern: wordAddress)?.pointee &+= 1
      return true
    }
    return !interruptWait64
  }

  func wake(wordAddress: UInt, count: UInt32) -> UInt32 {
    wakeCalls.append((wordAddress, count))
    return 0
  }
}

@Test func kernelMutexUncontendedLockTryLockAndUnlockUseOwnerWord() {
  let backend = FakeSleepLockBackend()
  let mutex = KernelMutex(backend: backend)
  func tryMutex() -> Bool { mutex.tryLock() }
  #expect(tryMutex())
  #expect(!tryMutex())
  #expect(backend.waits.isEmpty)
  #expect(backend.pauses == 0)
  mutex.unlock()
  #expect(backend.wakeCalls.isEmpty)
  let withValue = mutex.withLock({ 40 + 2 })
  #expect(withValue == 42)
  #expect(backend.wakeCalls.isEmpty)
}

@Test func kernelMutexPublishesWaitersBitAndRetriesSpuriousWakeups() {
  let backend = FakeSleepLockBackend()
  backend.clearOnWaitNumber = 2
  let mutex = KernelMutex(backend: backend)
  func lockMutex() -> Bool { mutex.lock() }
  #expect(lockMutex())

  backend.token = 9
  #expect(lockMutex())
  #expect(backend.waits.count == 2)
  #expect(backend.waits[0].expected == 0x8000_0007)
  #expect(backend.waits[0].owner == 7)
  #expect(backend.waits[1].expected == 0x8000_0007)
  #expect(backend.waits[0].address == backend.waits[1].address)
  #expect(backend.pauses == 0)
  mutex.unlock()
}

@Test func kernelMutexAcquisitionKeepsWaiterDemandVisibleToUnlock() {
  let backend = FakeSleepLockBackend()
  backend.clearOnWaitPreservesWaiters = true
  let mutex = KernelMutex(backend: backend)
  func lockMutex() -> Bool { mutex.lock() }
  #expect(lockMutex())

  backend.token = 9
  #expect(lockMutex())
  #expect(backend.waits.count == 1)
  mutex.unlock()
  // The first waiter acquired while another waiter could still be queued.
  // Clearing the demand bit in the acquisition word would make this unlock
  // wake nobody and strand that waiter.
  #expect(backend.wakeCalls.count == 1)
  #expect(backend.wakeCalls[0].count == 1)
}

@Test func kernelMutexAdaptiveSpinIsBoundedByOwnerRunnability() {
  let backend = FakeSleepLockBackend()
  backend.canSpin = true
  let mutex = KernelMutex(backend: backend)
  func lockMutex() -> Bool { mutex.lock() }
  #expect(lockMutex())

  backend.token = 9
  #expect(lockMutex())
  #expect(backend.pauses == 64)
  #expect(backend.waits.count == 1)
  #expect(backend.waits[0].owner == 7)

  #expect(KernelMutex<FakeSleepLockBackend>.validOwnerToken(1))
  #expect(KernelMutex<FakeSleepLockBackend>.validOwnerToken(0x7fff_ffff))
  #expect(!KernelMutex<FakeSleepLockBackend>.validOwnerToken(0))
  #expect(!KernelMutex<FakeSleepLockBackend>.validOwnerToken(0x8000_0000))
}

@Test func kernelMutexRejectsInvalidSchedulerOwnerToken() {
  let backend = FakeSleepLockBackend()
  backend.token = nil
  let missing = KernelMutex(backend: backend)
  func lockMissing() -> Bool { missing.lock() }
  func tryMissing() -> Bool { missing.tryLock() }
  #expect(!lockMissing())
  #expect(!tryMissing())

  backend.token = 0x8000_0001
  let outOfRange = KernelMutex(backend: backend)
  func lockOutOfRange() -> Bool { outOfRange.lock() }
  func tryOutOfRange() -> Bool { outOfRange.tryLock() }
  #expect(!lockOutOfRange())
  #expect(!tryOutOfRange())
}

@Test func kernelCompletionCompletesOnceWithoutWakeWorkWhenNoWaiterExists() {
  let backend = FakeSleepLockBackend()
  let completion = KernelCompletion(backend: backend)
  func isComplete() -> Bool { completion.isComplete() }
  func completeIt() -> Bool { completion.complete() }
  #expect(!isComplete())
  #expect(completeIt())
  #expect(isComplete())
  #expect(!completeIt())
  #expect(backend.wakeCalls.isEmpty)
  func waitForIt() -> KernelWaitOutcome { completion.wait() }
  #expect(waitForIt() == .signalled)
  #expect(backend.waits64.isEmpty)
}

@Test func kernelCompletionWaitUsesAtomicIncompleteWordAndObservesRacingCompletion() {
  let backend = FakeSleepLockBackend()
  backend.completeOnWait64Number = 1
  let completion = KernelCompletion(backend: backend)
  func waitForIt() -> KernelWaitOutcome { completion.wait() }
  #expect(waitForIt() == .signalled)
  #expect(backend.waits64.count == 1)
  #expect(backend.waits64[0].expected == 0)
}

@Test func kernelCompletionReportsSchedulerInterruptionWhileIncomplete() {
  let backend = FakeSleepLockBackend()
  backend.interruptWait64 = true
  let completion = KernelCompletion(backend: backend)
  func waitForIt() -> KernelWaitOutcome { completion.wait() }
  func isComplete() -> Bool { completion.isComplete() }
  #expect(waitForIt() == .interrupted)
  #expect(!isComplete())
}

@Test func kernelWaitQueueAdvancesGenerationEvenWithoutWaiters() {
  let backend = FakeSleepLockBackend()
  let queue = KernelWaitQueue(backend: backend)
  func generation() -> UInt64 { queue.generation() }
  func wakeOne() -> UInt32 { queue.wakeOne() }
  func wakeAll() -> UInt32 { queue.wakeAll() }
  func waitForGeneration(_ generation: UInt64) -> KernelWaitOutcome {
    queue.wait(expectedGeneration: generation)
  }
  #expect(generation() == 0)
  #expect(wakeOne() == 0)
  #expect(generation() == 1)
  #expect(backend.wakeCalls.isEmpty)
  #expect(wakeAll() == 0)
  #expect(generation() == 2)
  #expect(backend.wakeCalls.isEmpty)
  #expect(waitForGeneration(1) == .signalled)
  #expect(backend.waits64.isEmpty)
}

@Test func kernelWaitQueueWaitsOnExactGenerationAndWakeIsOnlyReevaluationEvidence() {
  let backend = FakeSleepLockBackend()
  backend.incrementOnWait64Number = 1
  let queue = KernelWaitQueue(backend: backend)
  func waitForGenerationZero() -> KernelWaitOutcome { queue.wait(expectedGeneration: 0) }
  func generation() -> UInt64 { queue.generation() }
  #expect(waitForGenerationZero() == .signalled)
  #expect(backend.waits64.count == 1)
  #expect(backend.waits64[0].expected == 0)
  #expect(generation() == 1)
}

@Test func kernelWaitQueueReportsInterruptionOnlyWhenGenerationIsUnchanged() {
  let backend = FakeSleepLockBackend()
  backend.interruptWait64 = true
  let queue = KernelWaitQueue(backend: backend)
  func waitForGenerationZero() -> KernelWaitOutcome { queue.wait(expectedGeneration: 0) }
  func generation() -> UInt64 { queue.generation() }
  #expect(waitForGenerationZero() == .interrupted)
  #expect(generation() == 0)
}
