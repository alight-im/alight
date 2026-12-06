import KCore
import Testing

private final class OrderTestSleepBackend: KernelSleepLockBackend {
  var token: UInt32? = 7

  func currentOwnerToken() -> UInt32? { token }
  func ownerCanSpin(_ ownerToken: UInt32) -> Bool { false }
  func spinPause() {}
  func wait32(wordAddress: UInt, expected: UInt32, ownerToken: UInt32) -> Bool { false }
  func wait64(wordAddress: UInt, expected: UInt64) -> Bool { false }
  func wake(wordAddress: UInt, count: UInt32) -> UInt32 { 0 }
}

private final class OrderTestRwBackend: KernelRwLockBackend {
  var token: UInt32? = 7
  var sharedAcquisitions = 0
  var exclusiveAcquisitions = 0
  var sharedReleases = 0
  var exclusiveReleases = 0

  func currentOwnerToken() -> UInt32? { token }
  func ownerCanSpin(_ ownerToken: UInt32) -> Bool { false }
  func spinPause() {}
  func wait32(wordAddress: UInt, expected: UInt32, ownerToken: UInt32) -> Bool { false }
  func wait64(wordAddress: UInt, expected: UInt64) -> Bool { false }
  func wake(wordAddress: UInt, count: UInt32) -> UInt32 { 0 }

  func rwLockDidAcquire(lockAddress: UInt, ownerToken: UInt32, shared: Bool) {
    if shared { sharedAcquisitions += 1 } else { exclusiveAcquisitions += 1 }
  }

  func rwLockDidRelease(lockAddress: UInt, ownerToken: UInt32, shared: Bool) {
    if shared { sharedReleases += 1 } else { exclusiveReleases += 1 }
  }

  func waitRW(lockAddress: UInt, wordAddress: UInt, expected: UInt64) -> Bool { false }
}

private final class OrderTestInterruptMask: KernelInterruptMask {
  var state: UInt64 = 0
  var maskCount = 0
  var restoreCount = 0
  var pauseCount = 0

  func maskInterrupts() -> UInt64 {
    let token = state
    state += 1
    maskCount += 1
    return token
  }

  func restoreInterrupts(_ token: UInt64) {
    state = token
    restoreCount += 1
  }

  func pauseWhileInterruptsMasked() {
    pauseCount += 1
  }
}

@Test func interruptOrderSerializationSerializesOnlyFixedGraphTransitions() {
  var domain = KernelLockOrderDomain()
  var context = KernelLockOrderContext()
  let mask = OrderTestInterruptMask()
  let serialization = KernelLockOrderInterruptSerialization(mask: mask)

  #expect(
    serialization.lockOrderAcquire(domain: &domain, classID: 5, context: &context) == nil)
  #expect(mask.maskCount == 1)
  #expect(mask.restoreCount == 1)
  #expect(mask.state == 0)
  #expect(context.heldClass(at: 0) == 5)

  #expect(
    serialization.lockOrderRelease(domain: &domain, classID: 5, context: &context) == nil)
  #expect(mask.maskCount == 2)
  #expect(mask.restoreCount == 2)
  #expect(mask.state == 0)
  #expect(context.isEmpty)
}

@Test func orderValidatedRawSpinLockRecordsNestedOrderAndExactReleases() {
  var domain = KernelLockOrderDomain()
  var context = KernelLockOrderContext()
  let order = KernelLockOrderDirectSerialization()
  let outer = KernelOrderValidatedRawSpinLock(lockClass: 11)
  let inner = KernelOrderValidatedRawSpinLock(lockClass: 12)

  outer.lock(pause: {}, orderSerialization: order, orderDomain: &domain, orderContext: &context)
  inner.lock(pause: {}, orderSerialization: order, orderDomain: &domain, orderContext: &context)

  #expect(context.count == 2)
  #expect(context.heldClass(at: 0) == 11)
  #expect(context.heldClass(at: 1) == 12)
  #expect(domain.hasEdge(outer: 11, inner: 12))
  #expect(domain.edgeCount == 1)

  #expect(!inner.tryLock(orderSerialization: order, orderDomain: &domain, orderContext: &context))
  #expect(context.count == 2)
  #expect(domain.edgeCount == 1)

  inner.unlock(orderSerialization: order, orderDomain: &domain, orderContext: &context)
  outer.unlock(orderSerialization: order, orderDomain: &domain, orderContext: &context)
  #expect(context.isEmpty)
  #expect(domain.hasEdge(outer: 11, inner: 12))
}

@Test func orderValidatedTicketSpinLockPreservesFIFOBehaviorThroughValidation() {
  var domain = KernelLockOrderDomain()
  var context = KernelLockOrderContext()
  let order = KernelLockOrderDirectSerialization()
  let first = KernelOrderValidatedTicketSpinLock(lockClass: 21)
  let second = KernelOrderValidatedTicketSpinLock(lockClass: 22)

  let value = first.withCritical(
    pause: {}, orderSerialization: order, orderDomain: &domain, orderContext: &context
  ) {
    second.withCritical(pause: {}, orderSerialization: order, orderDomain: &domain, orderContext: &context) {
      40 + 2
    }
  }

  #expect(value == 42)
  #expect(context.isEmpty)
  #expect(domain.hasEdge(outer: 21, inner: 22))
  #expect(domain.classCount == 2)
}

@Test func orderValidatedInterruptSpinLocksKeepTokenDisciplineAndOrderEvidence() {
  var domain = KernelLockOrderDomain()
  var context = KernelLockOrderContext()
  let order = KernelLockOrderDirectSerialization()
  let rawMask = OrderTestInterruptMask()
  let ticketMask = OrderTestInterruptMask()
  let raw = KernelOrderValidatedInterruptMaskingSpinLock(mask: rawMask, lockClass: 31)
  let ticket = KernelOrderValidatedInterruptMaskingTicketSpinLock(mask: ticketMask, lockClass: 32)

  guard let rawToken = raw.tryLock(orderSerialization: order, orderDomain: &domain, orderContext: &context) else {
    Issue.record("raw interrupt-masking try acquisition failed")
    return
  }
  #expect(rawToken == 0)
  #expect(rawMask.state == 1)
  #expect(context.heldClass(at: 0) == 31)

  let ticketToken = ticket.lock(pause: {}, orderSerialization: order, orderDomain: &domain, orderContext: &context)
  #expect(ticketToken == 0)
  #expect(ticketMask.state == 1)
  #expect(domain.hasEdge(outer: 31, inner: 32))

  ticket.unlock(ticketToken, orderSerialization: order, orderDomain: &domain, orderContext: &context)
  raw.unlock(rawToken, orderSerialization: order, orderDomain: &domain, orderContext: &context)
  #expect(context.isEmpty)
  #expect(rawMask.state == 0)
  #expect(ticketMask.state == 0)
  #expect(rawMask.restoreCount == 1)
  #expect(ticketMask.restoreCount == 1)
}

@Test func orderValidatedSeqLockValidatesOnlyWriterExclusion() {
  var domain = KernelLockOrderDomain()
  var context = KernelLockOrderContext()
  let order = KernelLockOrderDirectSerialization()
  let lock = KernelOrderValidatedSeqLock(lockClass: 41)
  var protected = 10

  let read = lock.withRead(pause: {}) { protected + 1 }
  #expect(read == 11)
  #expect(context.isEmpty)
  #expect(domain.classCount == 0)

  lock.writeLock(pause: {}, orderSerialization: order, orderDomain: &domain, orderContext: &context)
  protected = 42
  #expect(lock.isWriteLocked())
  #expect(context.heldClass(at: 0) == 41)
  lock.writeUnlock(orderSerialization: order, orderDomain: &domain, orderContext: &context)

  #expect(lock.withRead(pause: {}) { protected } == 42)
  #expect(context.isEmpty)
  #expect(domain.classCount == 1)
  #expect(domain.edgeCount == 0)
}

@Test func orderValidatedMutexRecordsSuccessfulOwnershipAndBacksOutRefusal() {
  let backend = OrderTestSleepBackend()
  var domain = KernelLockOrderDomain()
  var context = KernelLockOrderContext()
  let order = KernelLockOrderDirectSerialization()
  let lock = KernelOrderValidatedMutex(backend: backend, lockClass: 51)

  #expect(lock.lock(orderSerialization: order, orderDomain: &domain, orderContext: &context))
  #expect(lock.isHeldByCurrentThread())
  #expect(context.heldClass(at: 0) == 51)
  lock.unlock(orderSerialization: order, orderDomain: &domain, orderContext: &context)
  #expect(context.isEmpty)

  backend.token = nil
  #expect(!lock.lock(orderSerialization: order, orderDomain: &domain, orderContext: &context))
  #expect(context.isEmpty)
  #expect(domain.classCount == 1)
}

@Test func orderValidatedRwLockTracksSharedAndExclusiveOwnershipAsOneClass() {
  let backend = OrderTestRwBackend()
  var domain = KernelLockOrderDomain()
  var context = KernelLockOrderContext()
  let order = KernelLockOrderDirectSerialization()
  let lock = KernelOrderValidatedRwLock(backend: backend, lockClass: 61)

  #expect(lock.lockShared(orderSerialization: order, orderDomain: &domain, orderContext: &context))
  #expect(context.heldClass(at: 0) == 61)
  lock.unlockShared(orderSerialization: order, orderDomain: &domain, orderContext: &context)
  #expect(context.isEmpty)

  #expect(lock.lockExclusive(orderSerialization: order, orderDomain: &domain, orderContext: &context))
  #expect(context.heldClass(at: 0) == 61)
  lock.unlockExclusive(orderSerialization: order, orderDomain: &domain, orderContext: &context)
  #expect(context.isEmpty)
  #expect(backend.sharedAcquisitions == 1)
  #expect(backend.exclusiveAcquisitions == 1)
  #expect(backend.sharedReleases == 1)
  #expect(backend.exclusiveReleases == 1)
  #expect(domain.classCount == 1)
  #expect(domain.edgeCount == 0)

  backend.token = nil
  #expect(!lock.lockShared(orderSerialization: order, orderDomain: &domain, orderContext: &context))
  #expect(context.isEmpty)
}
