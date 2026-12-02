import Testing

@testable import TarwinHV

private func twoCpuGic() -> VGicv3 {
  var gic = VGicv3(cpuCount: 2) { cpu in cpu == 0 ? 0x0001_01 : 0x0002_01 }!
  _ = gic.setAffinityRouting(true)
  gic.setDistributorEnabled(true)
  _ = gic.setRedistributorEnabled(0, true)
  _ = gic.setRedistributorEnabled(1, true)
  _ = gic.setGroupEnables(0, group0: true, group1: true)
  _ = gic.setGroupEnables(1, group0: true, group1: true)
  return gic
}

@Test func vgicExactAffinityDeliversOnlyToTheRoutedCpuAndTracksItsOwner() throws {
  var gic = twoCpuGic()
  let configured = gic.configureSPI(37, edgeTriggered: true)
  let routed = gic.setSPIRoute(37, 0x0002_01)
  let enabled = gic.setSPIEnabled(37, true)
  let signaled = gic.signalSPI(37, asserted: true)
  #expect(configured && routed && enabled && signaled)

  #expect(gic.highestInterrupt(for: 0) == nil)
  let candidate = try #require(gic.highestInterrupt(for: 1))
  #expect(candidate.id == 37 && candidate.cpu == 1 && candidate.priority == 0x80)

  var writes = 0
  let injected = gic.activateForInjection(1, count: 4, empty: 2) { slot, value in
    writes += 1
    return slot == 1 && value & 0x3ff == 37
  }
  #expect(try #require(injected).id == 37)
  #expect(writes == 1)
  #expect(gic.spiIsActive(37) == true)
  let wrongCpuEnd = gic.endOfInterrupt(0, 37)
  let ownerEnd = gic.endOfInterrupt(1, 37)
  #expect(!wrongCpuEnd && ownerEnd)
  #expect(gic.highestInterrupt(for: 1) == nil)
}

@Test func vgicFailedListRegisterWriteConsumesNoPendingInterrupt() throws {
  var gic = twoCpuGic()
  _ = gic.configureSPI(40, edgeTriggered: true)
  _ = gic.setSPIRoute(40, 0x0001_01)
  _ = gic.setSPIEnabled(40, true)
  _ = gic.signalSPI(40, asserted: true)
  #expect(gic.highestInterrupt(for: 0)?.id == 40)
  let failed = gic.activateForInjection(0, count: 1, empty: 1) { _, _ in false }
  #expect(failed == nil)
  #expect(gic.highestInterrupt(for: 0)?.id == 40)
  let ended = gic.endOfInterrupt(0, 40)
  #expect(!ended)
}

@Test func vgicLevelInputCannotBeClearedLowAndRependsAfterEoi() throws {
  var gic = twoCpuGic()
  _ = gic.configureSPI(52, edgeTriggered: false)
  _ = gic.setSPIRoute(52, 0x0001_01)
  _ = gic.setSPIEnabled(52, true)
  _ = gic.signalSPI(52, asserted: true)
  let clearLow = gic.writeSPIPending(52, false)
  #expect(!clearLow)

  _ = gic.activateForInjection(0, count: 1, empty: 1) { _, _ in true }
  #expect(gic.highestInterrupt(for: 0) == nil)
  let ended = gic.endOfInterrupt(0, 52)
  #expect(ended)
  #expect(gic.highestInterrupt(for: 0)?.id == 52)

  let deasserted = gic.signalSPI(52, asserted: false)
  #expect(deasserted)
  #expect(gic.highestInterrupt(for: 0) == nil)
  let forceHigh = gic.writeSPIPending(52, true)
  #expect(!forceHigh)
}

@Test func vgicPriorityMaskRunningPriorityAndPreemptionAreNumericallyOrdered() throws {
  var gic = twoCpuGic()
  for (id, priority) in [(UInt32(70), UInt8(0x90)), (UInt32(71), UInt8(0x40))] {
    _ = gic.configureSPI(id, edgeTriggered: true)
    _ = gic.setSPIRoute(id, 0x0001_01)
    _ = gic.setSPIEnabled(id, true)
    _ = gic.setSPIPriority(id, priority)
    _ = gic.signalSPI(id, asserted: true)
  }
  #expect(gic.highestInterrupt(for: 0)?.id == 71)
  _ = gic.setPriorityMask(0, 0x50)
  #expect(gic.highestInterrupt(for: 0)?.id == 71)
  _ = gic.setPriorityMask(0, 0x40)
  #expect(gic.highestInterrupt(for: 0) == nil)

  _ = gic.setPriorityMask(0, 0xff)
  _ = gic.activateForInjection(0, count: 2, empty: 1) { _, _ in true }
  // 0x90 cannot preempt active 0x40, but a still-pending lower-priority line
  // becomes visible after the active interrupt ends.
  #expect(gic.highestInterrupt(for: 0) == nil)
  let ended = gic.endOfInterrupt(0, 71)
  #expect(ended)
  #expect(gic.highestInterrupt(for: 0)?.id == 70)
}

@Test func vgicPrivateInterruptsStayOnTheirOwnCpu() throws {
  var gic = twoCpuGic()
  _ = gic.setPrivateEnabled(0, 5, true)
  _ = gic.receiveSGI(0, 5)
  #expect(gic.highestInterrupt(for: 0)?.id == 5)
  #expect(gic.highestInterrupt(for: 1) == nil)

  _ = gic.configurePPI(0, 27, edgeTriggered: false)
  _ = gic.setPrivateEnabled(0, 27, true)
  _ = gic.setPrivatePriority(0, 27, 0x20)
  _ = gic.signalPPI(0, 27, asserted: true)
  #expect(gic.highestInterrupt(for: 0)?.id == 27)
  _ = gic.activateForInjection(0, count: 2, empty: 3) { _, _ in true }
  let ended = gic.endOfInterrupt(0, 27)
  #expect(ended)
  #expect(gic.highestInterrupt(for: 0)?.id == 27)
  _ = gic.signalPPI(0, 27, asserted: false)
  #expect(gic.highestInterrupt(for: 0)?.id == 5)
}

@Test func vgicOneOfNChoosesOneParticipantAndLiveRoutesCannotBeRekeyed() throws {
  var gic = twoCpuGic()
  _ = gic.configureSPI(99, edgeTriggered: true)
  _ = gic.setSPIRoute(99, 0x8000_0000)
  _ = gic.setSPIEnabled(99, true)
  _ = gic.setCpuParticipating(0, true)
  _ = gic.setCpuParticipating(1, true)
  _ = gic.signalSPI(99, asserted: true)
  #expect(gic.highestInterrupt(for: 0)?.id == 99)
  #expect(gic.highestInterrupt(for: 1) == nil)

  let rekeyWhilePending = gic.setAffinityRouting(false)
  #expect(!rekeyWhilePending)
  _ = gic.activateForInjection(0, count: 1, empty: 1) { _, _ in true }
  _ = gic.endOfInterrupt(0, 99)
  let clear = gic.writeSPIPending(99, false)
  #expect(clear)
  let rekeyWhenQuiescent = gic.setAffinityRouting(false)
  #expect(rekeyWhenQuiescent)
}

@Test func vgicItsLpiUsesExactTupleThroughAcknowledgeAndEndOfInterrupt() throws {
  var gic = twoCpuGic()
  let mappedDevice = gic.its.mapDevice(3, eventBits: 1)
  let mappedCollection = gic.its.mapCollection(4, cpu: 1)
  let mappedInterrupt = gic.its.mapInterrupt(device: 3, event: 1, collection: 4, intid: 8192)
  let enabled = gic.its.setInterruptEnabled(device: 3, event: 1, true)
  let posted = gic.its.postInterrupt(device: 3, event: 1)
  #expect(mappedDevice && mappedCollection && mappedInterrupt && enabled && posted)

  #expect(gic.highestInterrupt(for: 0) == nil)
  let candidate = try #require(gic.highestInterrupt(for: 1))
  #expect(candidate.id == 8192 && candidate.group1)
  #expect(candidate.source == .its(device: 3, event: 1, collection: 4))
  let failed = gic.activateForInjection(1, count: 1, empty: 1) { _, _ in false }
  #expect(failed == nil)
  #expect(gic.highestInterrupt(for: 1)?.id == 8192)
  let injected = gic.activateForInjection(1, count: 1, empty: 1) { slot, value in
    slot == 0 && value & 0xffff_ffff == 8192
  }
  #expect(injected?.id == 8192)
  #expect(gic.highestInterrupt(for: 1) == nil)
  let duplicate = gic.its.acknowledge(
    VGicItsTranslation(
      device: 3, event: 1, collection: 4, intid: 8192, cpu: 1, priority: 0x80))
  #expect(!duplicate)
  let ended = gic.endOfInterrupt(1, 8192)
  #expect(ended)
  #expect(gic.highestInterrupt(for: 1) == nil)
}
