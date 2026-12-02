import KCore
import Testing

private func noPause() {}

@Test func seqLockReadersValidateOnlyQuiescentUnchangedSequences() {
  let lock = KernelSeqLock()
  let first = lock.readBegin(pause: noPause)
  #expect(first == 0)
  let firstValid = lock.readEnd(first)
  #expect(firstValid)

  let overlapping = lock.readBegin(pause: noPause)
  #expect(overlapping == 0)
  let acquired = lock.tryWriteLock()
  #expect(acquired)
  let locked = lock.isWriteLocked()
  #expect(locked)
  let secondWriter = lock.tryWriteLock()
  #expect(!secondWriter)
  lock.writeUnlock()
  let unlocked = lock.isWriteLocked()
  #expect(!unlocked)
  let overlapValid = lock.readEnd(overlapping)
  #expect(!overlapValid)

  let second = lock.readBegin(pause: noPause)
  #expect(second == 2)
  let secondValid = lock.readEnd(second)
  #expect(secondValid)
}

@Test func seqLockReadTransactionsRetryAcrossPublication() {
  let lock = KernelSeqLock()
  var protected = 0
  lock.withWrite(pause: noPause) { protected = 41 }
  let observed = lock.withRead(pause: noPause) { protected }
  #expect(observed == 41)

  let token = lock.readBegin(pause: noPause)
  lock.writeLock(pause: noPause)
  protected = 42
  lock.writeUnlock()
  let tokenValid = lock.readEnd(token)
  #expect(!tokenValid)
  let reread = lock.withRead(pause: noPause) { protected }
  #expect(reread == 42)
}

@Test func seqLockWriterPublicationUsesMonotonicallyAdvancingEvenStates() {
  let lock = KernelSeqLock()
  var tokens: [UInt64] = []
  for _ in 0..<16 {
    lock.writeLock(pause: noPause)
    lock.writeUnlock()
    tokens.append(lock.readBegin(pause: noPause))
  }
  #expect(tokens == (0..<16).map { UInt64($0 + 1) * 2 })
  var validity: [Bool] = []
  for token in tokens {
    validity.append(lock.readEnd(token))
  }
  #expect(validity == (0..<16).map { $0 == 15 })
}
