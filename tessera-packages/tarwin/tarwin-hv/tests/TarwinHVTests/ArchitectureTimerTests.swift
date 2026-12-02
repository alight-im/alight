import Testing

@testable import TarwinHV

private func drive(
  _ timer: inout ArmVirtualTimer, at time: UInt64, accepting: Bool = true,
  _ lines: inout [Bool]
) -> Bool {
  timer.update(at: time) {
    lines.append($0)
    return accepting
  }
}
private func armOffset(
  _ timer: inout ArmVirtualTimer, _ value: UInt64, at time: UInt64,
  _ signal: (Bool) -> Bool
) -> Bool { timer.writeOffset(value, at: time, signal: signal) }
private func armCompare(
  _ timer: inout ArmVirtualTimer, _ value: UInt64, at time: UInt64,
  _ signal: (Bool) -> Bool
) -> Bool { timer.writeCompare(value, at: time, signal: signal) }
private func armControl(
  _ timer: inout ArmVirtualTimer, _ value: UInt64, at time: UInt64,
  _ signal: (Bool) -> Bool
) -> Bool { timer.writeControl(value, at: time, signal: signal) }
private func armTval(
  _ timer: inout ArmVirtualTimer, _ value: UInt32, at time: UInt64,
  _ signal: (Bool) -> Bool
) -> Bool { timer.writeTimerValue(value, at: time, signal: signal) }
private func rvDrive(
  _ timer: inout RVVirtualTimer, at time: UInt64, _ signal: (Bool) -> Bool
) -> Bool { timer.update(at: time, signal: signal) }
private func rvCompare(
  _ timer: inout RVVirtualTimer, _ value: UInt64, at time: UInt64,
  _ signal: (Bool) -> Bool
) -> Bool { timer.writeCompare(value, at: time, signal: signal) }
private func rvDelta(
  _ timer: inout RVVirtualTimer, _ value: UInt64, at time: UInt64,
  _ signal: (Bool) -> Bool
) -> Bool { timer.writeTimeDelta(value, at: time, signal: signal) }

@Test func armVirtualCounterUsesWrappingOffsetAndUnsignedCompare() {
  var timer = ArmVirtualTimer()
  #expect(timer.virtualCount(at: 100) == 100)
  var lines: [Bool] = []
  #expect(armOffset(&timer, 150, at: 100) { lines.append($0); return true })
  #expect(timer.virtualCount(at: 100) == UInt64.max - 49)
  #expect(timer.readOffset() == 150)
  #expect(lines.isEmpty)

  #expect(armCompare(&timer, UInt64.max - 40, at: 100) { lines.append($0); return true })
  #expect(!timer.conditionMet(at: 100) && timer.readControl(at: 100) == 0)
  #expect(armControl(&timer, 1, at: 100) { lines.append($0); return true })
  #expect(drive(&timer, at: 101, &lines) && lines.isEmpty)
  // Nine virtual ticks after max - 49 reaches max - 40.
  #expect(drive(&timer, at: 110, &lines) && lines == [true])
  #expect(timer.readControl(at: 110) == 5)
}

@Test func armVirtualTimerTvalSignExtendsAndReadsWrappingLow32Bits() {
  var timer = ArmVirtualTimer()
  var lines: [Bool] = []
  func signal(_ level: Bool) -> Bool {
    lines.append(level)
    return true
  }
  #expect(armCompare(&timer, 200, at: 100, signal))
  #expect(timer.readTimerValue(at: 100) == 100)
  #expect(armTval(&timer, 10, at: 100, signal))
  #expect(timer.readCompare() == 110 && timer.readTimerValue(at: 100) == 10)
  #expect(armTval(&timer, UInt32(bitPattern: -15), at: 100, signal))
  #expect(timer.readCompare() == 85 && timer.readTimerValue(at: 100) == UInt32(bitPattern: -15))
  #expect(lines.isEmpty)
}

@Test func armVirtualTimerMaskAndEnableDriveALevelSignal() {
  var timer = ArmVirtualTimer()
  var lines: [Bool] = []
  func signal(_ level: Bool) -> Bool {
    lines.append(level)
    return true
  }
  #expect(armCompare(&timer, 50, at: 0, signal))
  #expect(armControl(&timer, 1 | 2, at: 0, signal))
  #expect(drive(&timer, at: 100, &lines) && lines.isEmpty)
  // Clearing the mask exposes an already true level.
  #expect(armControl(&timer, 1, at: 100, signal))
  #expect(lines == [true])
  // Masking retracts the level; rewriting the read-only ISTATUS bit has no effect.
  #expect(armControl(&timer, 1 | 2 | 4, at: 100, signal))
  #expect(lines == [true, false] && timer.masked)
  #expect(timer.readControl(at: 100) == 7)
  // Disabling also retracts it. Enabling and unmasking reasserts without a new compare write.
  #expect(armControl(&timer, 2, at: 100, signal))
  #expect(armControl(&timer, 1, at: 100, signal))
  #expect(lines == [true, false, true])
}

@Test func armVirtualTimerFailedSignalCommitsNoRegisterTransition() {
  var timer = ArmVirtualTimer()
  var calls = 0
  func reject(_ level: Bool) -> Bool {
    calls += 1
    return false
  }

  // Enabling the reset compare at zero would assert; rejection leaves even the
  // control write uncommitted.
  #expect(!armControl(&timer, 1, at: 0, reject))
  #expect(!timer.enabled && calls == 1)

  // With a future compare, enabling is quiet. Moving that compare into the
  // past would assert; rejection preserves both the old compare and line.
  var lines: [Bool] = []
  #expect(armCompare(&timer, 100, at: 0) { lines.append($0); return true })
  #expect(armControl(&timer, 1, at: 0) { lines.append($0); return true })
  #expect(lines.isEmpty)
  #expect(!armCompare(&timer, 10, at: 20, reject))
  #expect(timer.compare == 100 && !timer.asserted && calls == 2)

  #expect(armCompare(&timer, 10, at: 20) { lines.append($0); return true })
  #expect(lines == [true])
  // A failed deassertion leaves both the mask write and the old line state intact.
  #expect(!armControl(&timer, 1 | 2, at: 20, reject))
  #expect(!timer.masked && timer.asserted)
}

@Test func rvVirtualTimerUsesUnsignedVstimecmpAndWrappingDelta() {
  var timer = RVVirtualTimer(timeDelta: 10, compare: 120)
  #expect(timer.virtualTime(at: 100) == 110 && !timer.conditionMet(at: 100))
  #expect(timer.conditionMet(at: 110))
  var lines: [Bool] = []
  #expect(rvDrive(&timer, at: 110) { lines.append($0); return true })
  #expect(lines == [true] && timer.asserted)

  // Moving the compare into the virtual future retracts the posted level.
  #expect(rvCompare(&timer, 200, at: 110) { lines.append($0); return true })
  #expect(lines == [true, false] && !timer.asserted)

  // htimedelta wraps modulo 2^64. Host 100 with delta max-9 is virtual 90.
  #expect(rvDelta(&timer, UInt64.max - 9, at: 100) { lines.append($0); return true })
  #expect(timer.virtualTime(at: 100) == 90)
  #expect(lines == [true, false])
}

@Test func rvVirtualTimerWrapAtMaximumDeassertsOnNextTick() {
  var timer = RVVirtualTimer(compare: .max)
  var lines: [Bool] = []
  #expect(rvDrive(&timer, at: .max - 1) { lines.append($0); return true })
  #expect(lines.isEmpty)
  #expect(rvDrive(&timer, at: .max) { lines.append($0); return true })
  #expect(lines == [true])
  #expect(rvDrive(&timer, at: 0) { lines.append($0); return true })
  #expect(lines == [true, false])
}

@Test func rvVirtualTimerFailedSignalLeavesCompareAndLineUncommitted() {
  var timer = RVVirtualTimer(compare: 100)
  var lines: [Bool] = []
  #expect(rvDrive(&timer, at: 100) { lines.append($0); return true })
  #expect(lines == [true] && timer.asserted)
  #expect(!rvCompare(&timer, 200, at: 100) { _ in false })
  #expect(timer.compare == 100 && timer.asserted)
  #expect(rvCompare(&timer, 200, at: 100) { lines.append($0); return true })
  #expect(lines == [true, false] && timer.compare == 200)
}

private func armTimerRoutingGic() -> VGicv3 {
  var gic = VGicv3(cpuCount: 2) { cpu in cpu == 0 ? 0x0001_01 : 0x0002_01 }!
  _ = gic.setAffinityRouting(true)
  gic.setDistributorEnabled(true)
  _ = gic.setRedistributorEnabled(0, true)
  _ = gic.setRedistributorEnabled(1, true)
  _ = gic.setGroupEnables(0, group0: true, group1: true)
  _ = gic.setGroupEnables(1, group0: true, group1: true)
  return gic
}

@Test func armVirtualTimerVgicBindingRoutesTheArchitecturalLevel() throws {
  var gic = armTimerRoutingGic()
  let binding = try #require(ArmVirtualTimerVgicBinding(cpu: 1, vgic: &gic))
  var timer = ArmVirtualTimer()
  let lineEnabled = gic.setPrivateEnabled(1, ArmVirtualTimer.interruptID, true)
  #expect(lineEnabled)

  #expect(binding.writeCompare(&timer, 100, at: 0, vgic: &gic))
  #expect(binding.writeControl(&timer, 1, at: 0, vgic: &gic))
  #expect(gic.highestInterrupt(for: 1) == nil)
  #expect(binding.update(&timer, at: 100, vgic: &gic))

  let candidate = try #require(gic.highestInterrupt(for: 1))
  #expect(candidate.id == ArmVirtualTimer.interruptID && candidate.cpu == 1)
  #expect(gic.highestInterrupt(for: 0) == nil)

  var listWrites = 0
  let injected = gic.activateForInjection(1, count: 2, empty: 3) { _, _ in
    listWrites += 1
    return true
  }
  #expect(injected?.id == ArmVirtualTimer.interruptID && listWrites == 1)
  let timerEnded = gic.endOfInterrupt(1, ArmVirtualTimer.interruptID)
  #expect(timerEnded)
  // The timer input is still high, so the level-triggered PPI is pending
  // again immediately after deactivation rather than waiting for another edge.
  #expect(gic.highestInterrupt(for: 1)?.id == ArmVirtualTimer.interruptID)

  #expect(binding.writeCompare(&timer, 200, at: 100, vgic: &gic))
  #expect(!timer.asserted)
  #expect(gic.highestInterrupt(for: 1) == nil)
}

@Test func armVirtualTimerVgicBindingAdmissionRefusesInvalidOrLiveLines() {
  var gic = armTimerRoutingGic()
  #expect(ArmVirtualTimerVgicBinding(cpu: -1, vgic: &gic) == nil)
  #expect(ArmVirtualTimerVgicBinding(cpu: 2, vgic: &gic) == nil)

  // The redistributor's reset configuration is edge-triggered. Once a line is
  // live, changing it to the timer's level semantics could manufacture or drop
  // an interrupt, so admission fails closed instead of rebinding in place.
  let liveSignal = gic.signalPPI(1, ArmVirtualTimer.interruptID, asserted: true)
  #expect(liveSignal)
  #expect(ArmVirtualTimerVgicBinding(cpu: 1, vgic: &gic) == nil)
}
