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

  func currentOwnerToken() -> UInt32? { token }
  func ownerCanSpin(_ ownerToken: UInt32) -> Bool { canSpin }
  func spinPause() { pauses += 1 }

  func wait32(wordAddress: UInt, expected: UInt32, ownerToken: UInt32) -> Bool {
    waits.append((wordAddress, expected, ownerToken))
    waitReturns += 1
    if waitReturns == clearOnWaitNumber {
      UnsafeMutablePointer<UInt32>(bitPattern: wordAddress)?.pointee = 0
      return false
    }
    return true
  }

  func wake32(wordAddress: UInt, count: UInt32) -> UInt32 {
    wakeCalls.append((wordAddress, count))
    return count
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
