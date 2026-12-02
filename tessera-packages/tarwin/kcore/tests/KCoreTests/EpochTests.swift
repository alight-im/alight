import KCore
import Testing

private func withEpochDomain<R>(
  _ cpuCount: Int,
  _ body: (borrowing KernelEpochDomain, UnsafeMutableBufferPointer<KernelAtomicUInt64>) -> R
) -> R? {
  guard cpuCount > 0 else { return nil }
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: cpuCount * MemoryLayout<UInt64>.size, alignment: MemoryLayout<UInt64>.alignment)
  defer { storage.deallocate() }
  guard let slots = KernelEpochDomain.initializeSlots(storage, cpuCount: cpuCount) else { return nil }
  defer { KernelEpochDomain.deinitializeSlots(slots) }
  guard let domain = KernelEpochDomain(slots: slots, cpuCount: cpuCount) else { return nil }
  return body(domain, slots)
}

@Test func epochReclaimWaitsForAdvanceAndEveryReaderToLeave() throws {
  let result = withEpochDomain(2) { domain, _ in
    let retired = domain.retirementEpoch()
    #expect(retired == 0)
    let beforeAdvance = domain.canReclaim(retiredAt: 0)
    #expect(!beforeAdvance)

    let reader = domain.enter(cpu: 0)
    #expect(reader == 0)
    let advanced = domain.advanceEpoch()
    #expect(advanced)
    let oldReaderBlocks = domain.canReclaim(retiredAt: 0)
    #expect(!oldReaderBlocks)

    let newer = domain.enter(cpu: 1)
    #expect(newer == 1)
    let wrongExit = domain.exit(cpu: 0, epoch: 1)
    #expect(!wrongExit)
    let exited = domain.exit(cpu: 0, epoch: 0)
    #expect(exited)
    let newerDoesNotBlock = domain.canReclaim(retiredAt: 0)
    #expect(newerDoesNotBlock)

    let newerExit = domain.exit(cpu: 1, epoch: 1)
    #expect(newerExit)
    return true
  }
  #expect(result == true)
}

@Test func epochSlotsAreIndependentAndMismatchedExitFailsClosed() throws {
  let result = withEpochDomain(3) { domain, _ in
    let first = domain.enter(cpu: 0)
    let second = domain.enter(cpu: 2)
    #expect(first == 0)
    #expect(second == 0)
    let cpu0State = domain.readerEpoch(cpu: 0)
    let cpu1State = domain.readerEpoch(cpu: 1)
    let cpu2State = domain.readerEpoch(cpu: 2)
    #expect(cpu0State! == 0)
    #expect(cpu1State! == nil)
    #expect(cpu2State! == 0)

    let wrongCPU = domain.exit(cpu: 1, epoch: 0)
    #expect(!wrongCPU)
    let stillActive = domain.readerEpoch(cpu: 0)
    #expect(stillActive! == 0)
    let exit0 = domain.exit(cpu: 0, epoch: 0)
    let exit2 = domain.exit(cpu: 2, epoch: 0)
    #expect(exit0)
    #expect(exit2)
    return true
  }
  #expect(result == true)
}

@Test func epochReaderClosureAndInvalidInputsFailClosed() throws {
  let result = withEpochDomain(1) { domain, _ in
    let invalid = domain.enter(cpu: 1)
    #expect(invalid == nil)
    let invalidNegative = domain.enter(cpu: -1)
    #expect(invalidNegative == nil)
    let observed = domain.withReader(cpu: 0) { UInt64(73) }
    #expect(observed == 73)
    let inactive = domain.readerEpoch(cpu: 0)
    #expect(inactive! == nil)
    let unknown = domain.readerEpoch(cpu: 4)
    #expect(unknown == nil)
    return true
  }
  #expect(result == true)

  let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 3, alignment: 1)
  defer { raw.deallocate() }
  let badSlots = KernelEpochDomain.initializeSlots(raw, cpuCount: 1)
  #expect(badSlots?.baseAddress == nil)
}

@Test func epochAdvanceCanLeaveObjectsReclaimableOnlyInPublicationOrder() throws {
  let result = withEpochDomain(2) { domain, _ in
    let firstRetirement = domain.retirementEpoch()
    #expect(firstRetirement == 0)
    let advancedNow = domain.advanceEpoch()
    #expect(advancedNow)
    let secondRetirement = domain.retirementEpoch()
    #expect(secondRetirement == 1)
    let firstReady = domain.canReclaim(retiredAt: 0)
    let secondReady = domain.canReclaim(retiredAt: 1)
    #expect(firstReady)
    #expect(!secondReady)
    let advancedAgain = domain.advanceEpoch()
    #expect(advancedAgain)
    let secondReadyAfterAdvance = domain.canReclaim(retiredAt: 1)
    #expect(secondReadyAfterAdvance)
    return true
  }
  #expect(result == true)
}

@Test func epochNestedReadersPreserveOutermostEpochUntilLastExit() throws {
  let result = withEpochDomain(1) { domain, _ in
    let outer = domain.enter(cpu: 0)
    #expect(outer == 0)
    let advanced = domain.advanceEpoch()
    #expect(advanced)
    let inner = domain.enter(cpu: 0)
    #expect(inner == 0)
    let nestedDepth = domain.readerNestingDepth(cpu: 0)
    #expect(nestedDepth == 2)
    let innerExit = domain.exit(cpu: 0, epoch: 0)
    #expect(innerExit)
    let stillNestedDepth = domain.readerNestingDepth(cpu: 0)
    #expect(stillNestedDepth == 1)
    let blocksWhileOuterActive = domain.canReclaim(retiredAt: 0)
    #expect(!blocksWhileOuterActive)
    let outerExit = domain.exit(cpu: 0, epoch: 0)
    #expect(outerExit)
    let inactiveDepth = domain.readerNestingDepth(cpu: 0)
    #expect(inactiveDepth == 0)
    let clearAfterOuterExit = domain.canReclaim(retiredAt: 0)
    #expect(clearAfterOuterExit)
    return true
  }
  #expect(result == true)
}

@Test func epochTransitionalEnrollmentCannotBeInheritedBeforeValidation() throws {
  let result = withEpochDomain(1) { domain, slots in
    // The encoding is the architecture-independent slot contract documented
    // by KernelEpochDomain: active bit 63, depth in bits 62...55, epoch low.
    let transitionalAtZero = (UInt64(1) << 63) | (UInt64(255) << 55)
    slots[0].storeSeqCst(transitionalAtZero)

    let completed = domain.enter(cpu: 0)
    #expect(completed == 0)
    #expect(domain.readerNestingDepth(cpu: 0) == 1)
    let initialExit = domain.exit(cpu: 0, epoch: 0)
    #expect(initialExit)

    let advanced = domain.advanceEpoch()
    #expect(advanced)
    let obsoleteTransition = (UInt64(1) << 63) | (UInt64(255) << 55)
    slots[0].storeSeqCst(obsoleteTransition)
    let blockedByTransition = domain.canReclaim(retiredAt: 0)
    #expect(!blockedByTransition)

    let refreshed = domain.enter(cpu: 0)
    #expect(refreshed == 1)
    #expect(domain.readerEpoch(cpu: 0)! == 1)
    let refreshedExit = domain.exit(cpu: 0, epoch: 1)
    #expect(refreshedExit)
    return true
  }
  #expect(result == true)
}
