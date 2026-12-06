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

  do {
    let observed = serialization.lockOrderAcquire(domain: &domain, classID: 5, context: &context) == nil
    #expect(observed)
  }
  #expect(mask.maskCount == 1)
  #expect(mask.restoreCount == 1)
  #expect(mask.state == 0)
  do {
    let observed = context.heldClass(at: 0) == 5
    #expect(observed)
  }

  do {
    let observed = serialization.lockOrderRelease(domain: &domain, classID: 5, context: &context) == nil
    #expect(observed)
  }
  #expect(mask.maskCount == 2)
  #expect(mask.restoreCount == 2)
  #expect(mask.state == 0)
  do {
    let observed = context.isEmpty
    #expect(observed)
  }
}

@Test func orderValidatedRawSpinLockRecordsNestedOrderAndExactReleases() {
  var domain = KernelLockOrderDomain()
  var context = KernelLockOrderContext()
  let order = KernelLockOrderDirectSerialization()
  let outer = KernelOrderValidatedRawSpinLock(lockClass: 11)
  let inner = KernelOrderValidatedRawSpinLock(lockClass: 12)

  outer.lock(pause: {}, orderSerialization: order, orderDomain: &domain, orderContext: &context)
  inner.lock(pause: {}, orderSerialization: order, orderDomain: &domain, orderContext: &context)

  do {
    let observed = context.count == 2
    #expect(observed)
  }
  do {
    let observed = context.heldClass(at: 0) == 11
    #expect(observed)
  }
  do {
    let observed = context.heldClass(at: 1) == 12
    #expect(observed)
  }
  do {
    let observed = domain.hasEdge(outer: 11, inner: 12) == true
    #expect(observed)
  }
  do {
    let observed = domain.edgeCount == 1
    #expect(observed)
  }

  do {
    let observed = !inner.tryLock(orderSerialization: order, orderDomain: &domain, orderContext: &context)
    #expect(observed)
  }
  do {
    let observed = context.count == 2
    #expect(observed)
  }
  do {
    let observed = domain.edgeCount == 1
    #expect(observed)
  }

  inner.unlock(orderSerialization: order, orderDomain: &domain, orderContext: &context)
  outer.unlock(orderSerialization: order, orderDomain: &domain, orderContext: &context)
  do {
    let observed = context.isEmpty
    #expect(observed)
  }
  do {
    let observed = domain.hasEdge(outer: 11, inner: 12) == true
    #expect(observed)
  }
}

@Test func orderValidatedTicketSpinLockPreservesFIFOBehaviorThroughValidation() {
  var domain = KernelLockOrderDomain()
  var context = KernelLockOrderContext()
  let order = KernelLockOrderDirectSerialization()
  let first = KernelOrderValidatedTicketSpinLock(lockClass: 21)
  let second = KernelOrderValidatedTicketSpinLock(lockClass: 22)

  first.lock(pause: {}, orderSerialization: order, orderDomain: &domain, orderContext: &context)
  let value = second.withCritical(
    pause: {}, orderSerialization: order, orderDomain: &domain, orderContext: &context
  ) {
    40 + 2
  }
  first.unlock(orderSerialization: order, orderDomain: &domain, orderContext: &context)

  #expect(value == 42)
  do {
    let observed = context.isEmpty
    #expect(observed)
  }
  do {
    let observed = domain.hasEdge(outer: 21, inner: 22) == true
    #expect(observed)
  }
  do {
    let observed = domain.classCount == 2
    #expect(observed)
  }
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
  do {
    let observed = context.heldClass(at: 0) == 31
    #expect(observed)
  }

  let ticketToken = ticket.lock(pause: {}, orderSerialization: order, orderDomain: &domain, orderContext: &context)
  #expect(ticketToken == 0)
  #expect(ticketMask.state == 1)
  do {
    let observed = domain.hasEdge(outer: 31, inner: 32) == true
    #expect(observed)
  }

  ticket.unlock(ticketToken, orderSerialization: order, orderDomain: &domain, orderContext: &context)
  raw.unlock(rawToken, orderSerialization: order, orderDomain: &domain, orderContext: &context)
  do {
    let observed = context.isEmpty
    #expect(observed)
  }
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
  do {
    let observed = context.isEmpty
    #expect(observed)
  }
  do {
    let observed = domain.classCount == 0
    #expect(observed)
  }

  lock.writeLock(pause: {}, orderSerialization: order, orderDomain: &domain, orderContext: &context)
  protected = 42
  do {
    let observed = lock.isWriteLocked()
    #expect(observed)
  }
  do {
    let observed = context.heldClass(at: 0) == 41
    #expect(observed)
  }
  lock.writeUnlock(orderSerialization: order, orderDomain: &domain, orderContext: &context)

  do {
    let observed = lock.withRead(pause: {}) { protected } == 42
    #expect(observed)
  }
  do {
    let observed = context.isEmpty
    #expect(observed)
  }
  do {
    let observed = domain.classCount == 1
    #expect(observed)
  }
  do {
    let observed = domain.edgeCount == 0
    #expect(observed)
  }
}

@Test func orderValidatedMutexRecordsSuccessfulOwnershipAndBacksOutRefusal() {
  let backend = OrderTestSleepBackend()
  var domain = KernelLockOrderDomain()
  var context = KernelLockOrderContext()
  let order = KernelLockOrderDirectSerialization()
  let lock = KernelOrderValidatedMutex(backend: backend, lockClass: 51)

  do {
    let observed = lock.lock(orderSerialization: order, orderDomain: &domain, orderContext: &context)
    #expect(observed)
  }
  do {
    let observed = lock.isHeldByCurrentThread()
    #expect(observed)
  }
  do {
    let observed = context.heldClass(at: 0) == 51
    #expect(observed)
  }
  lock.unlock(orderSerialization: order, orderDomain: &domain, orderContext: &context)
  do {
    let observed = context.isEmpty
    #expect(observed)
  }

  backend.token = nil
  do {
    let observed = !lock.lock(orderSerialization: order, orderDomain: &domain, orderContext: &context)
    #expect(observed)
  }
  do {
    let observed = context.isEmpty
    #expect(observed)
  }
  do {
    let observed = domain.classCount == 1
    #expect(observed)
  }
}

@Test func orderValidatedRwLockTracksSharedAndExclusiveOwnershipAsOneClass() {
  let backend = OrderTestRwBackend()
  var domain = KernelLockOrderDomain()
  var context = KernelLockOrderContext()
  let order = KernelLockOrderDirectSerialization()
  let lock = KernelOrderValidatedRwLock(backend: backend, lockClass: 61)

  do {
    let observed = lock.lockShared(orderSerialization: order, orderDomain: &domain, orderContext: &context)
    #expect(observed)
  }
  do {
    let observed = context.heldClass(at: 0) == 61
    #expect(observed)
  }
  lock.unlockShared(orderSerialization: order, orderDomain: &domain, orderContext: &context)
  do {
    let observed = context.isEmpty
    #expect(observed)
  }

  do {
    let observed = lock.lockExclusive(orderSerialization: order, orderDomain: &domain, orderContext: &context)
    #expect(observed)
  }
  do {
    let observed = context.heldClass(at: 0) == 61
    #expect(observed)
  }
  lock.unlockExclusive(orderSerialization: order, orderDomain: &domain, orderContext: &context)
  do {
    let observed = context.isEmpty
    #expect(observed)
  }
  #expect(backend.sharedAcquisitions == 1)
  #expect(backend.exclusiveAcquisitions == 1)
  #expect(backend.sharedReleases == 1)
  #expect(backend.exclusiveReleases == 1)
  do {
    let observed = domain.classCount == 1
    #expect(observed)
  }
  do {
    let observed = domain.edgeCount == 0
    #expect(observed)
  }

  backend.token = nil
  do {
    let observed = !lock.lockShared(orderSerialization: order, orderDomain: &domain, orderContext: &context)
    #expect(observed)
  }
  do {
    let observed = context.isEmpty
    #expect(observed)
  }
}
