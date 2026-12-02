import KCore
import Testing

private final class RecordedInterruptMask: KernelInterruptMask {
  private(set) var state: UInt64 = 0
  private(set) var maskCount = 0
  private(set) var restoreCount = 0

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
}

@Test func interruptMaskingSpinLockRestoresExactNestedTokenOnSuccessAndFailure() {
  let mask = RecordedInterruptMask()
  let lock = InterruptMaskingSpinLock(mask: mask)

  guard let first = lock.tryLock() else {
    Issue.record("initial interrupt-masking lock acquisition failed")
    return
  }
  #expect(first == 0)
  #expect(mask.state == 1)
  #expect(mask.maskCount == 1)

  #expect(lock.tryLock() == nil)
  #expect(mask.maskCount == 2)
  #expect(mask.restoreCount == 1)
  #expect(mask.state == 1)

  lock.unlock(first)
  #expect(mask.state == 0)
  #expect(mask.restoreCount == 2)

  let value = lock.withCritical(pause: {}) { 37 + 5 }
  #expect(value == 42)
  #expect(mask.state == 0)
  #expect(mask.maskCount == 3)
  #expect(mask.restoreCount == 3)
}

@Test func interruptMaskingTicketSpinLockMasksBeforeAcquisitionAndRestoresAfterRelease() {
  let mask = RecordedInterruptMask()
  let lock = InterruptMaskingTicketSpinLock(mask: mask)

  let token = lock.lock(pause: {})
  #expect(token == 0)
  #expect(mask.state == 1)
  #expect(lock.tryLock() == nil)
  #expect(mask.state == 1)
  lock.unlock(token)
  #expect(mask.state == 0)

  let value = lock.withCritical(pause: {}) { 20 + 2 }
  #expect(value == 22)
  #expect(mask.state == 0)
  #expect(mask.maskCount == 3)
  #expect(mask.restoreCount == 3)
}
