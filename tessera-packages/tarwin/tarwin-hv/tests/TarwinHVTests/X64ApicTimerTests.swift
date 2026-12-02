import Testing

@testable import TarwinHV

private func lvt(_ vector: UInt32, _ mode: UInt32, _ masked: Bool = false) -> UInt32 {
  vector | (masked ? 1 << 16 : 0) | mode << 17
}
private func writeLvt(_ timer: inout X64ApicTimer, _ value: UInt32) -> Bool {
  timer.writeLvt(value)
}
private func advance(
  _ timer: inout X64ApicTimer, _ cycles: UInt64, _ tsc: UInt64,
  _ signal: (UInt8) -> Bool
) -> Bool {
  timer.update(elapsedBusCycles: cycles, tsc: tsc, signal: signal)
}

@Test func apicTimerDivideEncodingIsArchitectural() {
  var timer = X64ApicTimer()
  let cases: [(UInt32, UInt64)] = [
    (0, 2), (1, 4), (2, 8), (3, 16), (8, 32), (9, 64), (10, 128), (11, 1),
  ]
  for (encoding, divisor) in cases {
    timer.writeDivide(encoding)
    #expect(timer.divisor == divisor && timer.encodedDivide == encoding)
  }
}

@Test func apicTimerOneShotUsesExactDivideAndSignalsOnce() {
  var timer = X64ApicTimer()
  let wrote = writeLvt(&timer, lvt(0x40, 0))
  #expect(wrote)
  timer.writeDivide(0xb)  // divide by one
  #expect(timer.divisor == 1 && timer.readLvt() == 0x40)
  timer.writeInitialCount(5)
  var fired: [UInt8] = []
  let first = advance(&timer, 4, 0) { fired.append($0); return true }
  #expect(first && timer.currentCount == 1 && fired.isEmpty)
  let second = advance(&timer, 1, 0) { fired.append($0); return true }
  #expect(second && timer.currentCount == 0 && fired == [0x40])
  let later = advance(&timer, 100, 0) { fired.append($0); return true }
  #expect(later && fired == [0x40])
}

@Test func apicTimerDivideAccumulatesSubTickRemainderWithoutDrift() {
  var timer = X64ApicTimer()
  let wrote = writeLvt(&timer, lvt(0x41, 0))
  #expect(wrote)
  timer.writeDivide(0)  // divide by two
  timer.writeInitialCount(3)
  var fired = 0
  func update(_ cycles: UInt64) -> Bool {
    advance(&timer, cycles, 0) { _ in fired += 1; return true }
  }
  #expect(update(1) && timer.currentCount == 3)
  #expect(update(1) && timer.currentCount == 2)
  #expect(update(1) && timer.currentCount == 2)
  #expect(update(1) && timer.currentCount == 1)
  #expect(update(2) && timer.currentCount == 0 && fired == 1)
}

@Test func apicTimerPeriodicReloadsAndCoalescesOnlyDelivery() {
  var timer = X64ApicTimer()
  let wrote = writeLvt(&timer, lvt(0x42, 1))
  #expect(wrote)
  timer.writeDivide(0xb)
  timer.writeInitialCount(5)
  var fired: [UInt8] = []
  func update(_ cycles: UInt64) -> Bool {
    advance(&timer, cycles, 0) { fired.append($0); return true }
  }
  #expect(update(6) && fired == [0x42] && timer.currentCount == 4)
  #expect(update(4) && fired == [0x42, 0x42] && timer.currentCount == 5)
  #expect(update(7) && fired == [0x42, 0x42, 0x42] && timer.currentCount == 3)
  // Fifteen further ticks cross three periods. They are one pending vector in
  // the local APIC, not three independent interrupt objects.
  #expect(update(15) && fired.count == 4 && timer.currentCount == 3)
}

@Test func apicTimerMaskAndInvalidVectorDoNotStopTheCountdown() {
  var timer = X64ApicTimer()
  var wrote = writeLvt(&timer, lvt(0x43, 0, true))
  #expect(wrote)
  timer.writeDivide(0xb)
  timer.writeInitialCount(2)
  var fired = 0
  var advanced = advance(&timer, 2, 0) { _ in fired += 1; return true }
  #expect(advanced && timer.currentCount == 0 && fired == 0)
  // Unmasking after the one-shot edge does not recreate a lost edge.
  wrote = writeLvt(&timer, lvt(0x43, 0))
  #expect(wrote)
  advanced = advance(&timer, 10, 0) { _ in fired += 1; return true }
  #expect(advanced && fired == 0)

  // Low architectural vectors are admitted while software initializes the LVT
  // but are not deliverable; time itself must not stop or rewind.
  wrote = writeLvt(&timer, lvt(2, 0))
  #expect(wrote)
  timer.writeInitialCount(1)
  advanced = advance(&timer, 1, 0) { _ in fired += 1; return true }
  #expect(advanced && timer.currentCount == 0 && fired == 0)
}

@Test func apicTimerTscDeadlineIsOneShotAndRearmingIsExplicit() {
  var timer = X64ApicTimer()
  let wrote = writeLvt(&timer, lvt(0x44, 2))
  #expect(wrote)
  timer.writeDeadline(100)
  var fired: [UInt8] = []
  func update(_ tsc: UInt64) -> Bool {
    advance(&timer, 0, tsc) { fired.append($0); return true }
  }
  #expect(update(99) && fired.isEmpty)
  #expect(update(100) && fired == [0x44])
  #expect(update(200) && fired == [0x44])
  timer.writeDeadline(50)
  #expect(update(200) && fired == [0x44, 0x44])
  timer.writeDeadline(0)
  #expect(update(.max) && fired == [0x44, 0x44])
}

@Test func apicTimerFailedSignalLeavesTheWholeTransitionUncommitted() {
  var timer = X64ApicTimer()
  let wrote = writeLvt(&timer, lvt(0x45, 0))
  #expect(wrote)
  timer.writeDivide(0xb)
  timer.writeInitialCount(2)
  var accept = false
  let rejectedUpdate = advance(&timer, 2, 0) { _ in accept }
  #expect(!rejectedUpdate)
  #expect(timer.currentCount == 2)
  accept = true
  var vector: UInt8 = 0
  let acceptedUpdate = advance(&timer, 2, 0) { vector = $0; return accept }
  #expect(acceptedUpdate)
  #expect(timer.currentCount == 0 && vector == 0x45)
  let reservedMode = writeLvt(&timer, lvt(0x45, 3))
  #expect(!reservedMode)
  #expect(timer.mode == .oneShot)
}

@Test func apicTimerDeliveryComposesWithLocalApicPriorityState() {
  var timer = X64ApicTimer()
  var apic = LocalApic(tpr: 0)
  let wrote = writeLvt(&timer, lvt(0x60, 0))
  #expect(wrote)
  timer.writeDivide(0xb)
  timer.writeInitialCount(1)
  let advanced = advance(&timer, 1, 0) { apic.raise(UInt64($0)) }
  #expect(advanced)
  #expect(apic.acknowledge() == 0x60)
  #expect(apic.endOfInterrupt() == 0x60)
}
