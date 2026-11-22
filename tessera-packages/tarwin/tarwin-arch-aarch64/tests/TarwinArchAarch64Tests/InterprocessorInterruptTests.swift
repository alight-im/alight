import TarwinArchAarch64
import Testing

private func policy(bits: UInt8) -> ArmGICPseudoNMIPolicy {
  armGICTarwinPseudoNMIPolicy(space: ArmGICPrioritySpace(implementedBits: bits)!)!
}

@Test func kernelIPIsUseDistinctSGIsAndRejectEveryOtherInterrupt() {
  #expect(ArmKernelIPI.reschedule.interruptID == 0)
  #expect(ArmKernelIPI.remoteCall.interruptID == 1)
  #expect(ArmKernelIPI.stop.interruptID == 2)
  #expect(ArmKernelIPI(acknowledged: 0) == .reschedule)
  #expect(ArmKernelIPI(acknowledged: 1) == .remoteCall)
  #expect(ArmKernelIPI(acknowledged: 2) == .stop)
  for id in [3, 15, 16, 27, 32, 256, 1023, 8192, UInt32.max] as [UInt32] {
    #expect(ArmKernelIPI(acknowledged: id) == nil)
  }
}

@Test func stopIPISurvivesTheOrdinaryInterruptMaskAtEveryPriorityWidth() {
  for bits in 4...8 as ClosedRange<UInt8> {
    let space = ArmGICPrioritySpace(implementedBits: bits)!
    let policy = policy(bits: bits)
    let stop = ArmKernelIPI.stop.priority(in: policy)
    #expect(space.canonicalPriority(stop) != nil)
    #expect(!space.masks(priority: stop, priorityMask: policy.maskOrdinaryInterruptsPMR))
    #expect(ArmKernelIPI.stop.deliveredWhileOrdinaryInterruptsMasked)
    for ipi in [ArmKernelIPI.reschedule, .remoteCall] {
      let priority = ipi.priority(in: policy)
      #expect(space.masks(priority: priority, priorityMask: policy.maskOrdinaryInterruptsPMR))
      #expect(!space.masks(priority: priority, priorityMask: policy.interruptsOnPMR))
      #expect(!ipi.deliveredWhileOrdinaryInterruptsMasked)
      #expect(stop < priority)
    }
  }
}

@Test func kernelIPISendValuesEncodeTheAssignedSGI() {
  let cpu = ArmGICAffinity(aff0: 3, aff1: 1, aff2: 0, aff3: 0)!
  #expect(
    ArmKernelIPI.reschedule.sendValue(to: cpu, rangeSelectorsSupported: false)
      == UInt64(1) << 3 | UInt64(1) << 16)
  #expect(
    ArmKernelIPI.remoteCall.sendValue(to: cpu, rangeSelectorsSupported: false)
      == UInt64(1) << 3 | UInt64(1) << 16 | UInt64(1) << 24)
  #expect(
    ArmKernelIPI.remoteCall.sendValue(
      toCluster: cpu, targetList: 0b1010, rangeSelectorsSupported: false)
      == 0b1010 | UInt64(1) << 16 | UInt64(1) << 24)
  // A target above Aff0 15 needs range-selector support on both sides.
  let far = ArmGICAffinity(aff0: 17, aff1: 0, aff2: 0, aff3: 0)!
  #expect(ArmKernelIPI.stop.sendValue(to: far, rangeSelectorsSupported: false) == nil)
  #expect(
    ArmKernelIPI.stop.sendValue(to: far, rangeSelectorsSupported: true)
      == UInt64(1) << 1 | UInt64(2) << 24 | UInt64(1) << 44)
  #expect(
    ArmKernelIPI.remoteCall.sendValue(
      toCluster: cpu, targetList: 0, rangeSelectorsSupported: true) == nil)
  // Only stop is broadcast.
  #expect(ArmKernelIPI.stop.broadcastValue == UInt64(2) << 24 | UInt64(1) << 40)
  #expect(ArmKernelIPI.reschedule.broadcastValue == nil)
  #expect(ArmKernelIPI.remoteCall.broadcastValue == nil)
}

@Test func redistributorPlanDisablesBeforeConfiguringAndEnablesLast() {
  let policy = policy(bits: 5)
  let plan = ArmKernelIPIRedistributorPlan(policy: policy, currentGroup: 0xabcd_0000)
  var writes: [ArmGICRedistributorWrite] = []
  for index in 0..<ArmKernelIPIRedistributorPlan.writeCount {
    writes.append(plan.write(at: index)!)
  }
  #expect(plan.write(at: ArmKernelIPIRedistributorPlan.writeCount) == nil)
  #expect(plan.write(at: -1) == nil)
  #expect(
    writes == [
      // GICR_ICENABLER0: every SGI off before any reconfiguration.
      ArmGICRedistributorWrite(offset: 0x180, value: 0xffff, width: .word),
      // GICR_IGROUPR0: the three kernel SGIs in Group 1, PPI bits untouched.
      ArmGICRedistributorWrite(offset: 0x080, value: 0xabcd_0007, width: .word),
      // GICR_IPRIORITYR bytes 0...2.
      ArmGICRedistributorWrite(offset: 0x400, value: 0xa0, width: .byte),
      ArmGICRedistributorWrite(offset: 0x401, value: 0xa0, width: .byte),
      ArmGICRedistributorWrite(offset: 0x402, value: 0x10, width: .byte),
      // GICR_ICPENDR0: nothing stale is delivered at enable.
      ArmGICRedistributorWrite(offset: 0x280, value: 0xffff, width: .word),
      // GICR_ISENABLER0: exactly the kernel SGIs.
      ArmGICRedistributorWrite(offset: 0x100, value: 0x7, width: .word),
    ])
}

/// Sending an IPI is on the wake-up and shootdown paths. Composing the
/// register value is constant work per target, independent of CPU count.
@Test func ipiSendValueCompositionIsConstantPerTarget() {
  let clock = ContinuousClock()
  var sum: UInt64 = 0
  let elapsed = clock.measure {
    for index in 0..<1_000_000 as Range<UInt64> {
      let cpu = ArmGICAffinity(
        aff0: UInt8(index & 15), aff1: UInt8(index >> 4 & 0xff), aff2: UInt8(index >> 12 & 0xff),
        aff3: 0)!
      sum &+= ArmKernelIPI.reschedule.sendValue(to: cpu, rangeSelectorsSupported: false)!
    }
  }
  #expect(sum != 0)
  print("kernel IPI send value: 1000000 compositions in \(elapsed)")
  #expect(elapsed < .seconds(10))
}
