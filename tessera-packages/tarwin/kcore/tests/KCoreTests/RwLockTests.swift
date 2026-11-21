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
