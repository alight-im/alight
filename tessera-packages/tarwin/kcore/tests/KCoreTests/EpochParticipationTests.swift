import Foundation
import KCore
import Testing

private func withParticipatingEpochDomain<R>(
  _ cpuCount: Int,
  _ body: (
    borrowing KernelEpochDomain,
    UnsafeMutableBufferPointer<KernelAtomicUInt64>,
    UnsafeMutableBufferPointer<KernelAtomicUInt64>
  ) -> R
) -> R? {
  guard cpuCount > 0 else { return nil }
  let slotStorage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: cpuCount * MemoryLayout<UInt64>.stride,
    alignment: MemoryLayout<UInt64>.alignment)
  defer { slotStorage.deallocate() }
  guard let slots = KernelEpochDomain.initializeSlots(slotStorage, cpuCount: cpuCount)
  else { return nil }

  let participationBytes = KernelEpochDomain.participationWordCount(cpuCount: cpuCount)
    * MemoryLayout<UInt64>.stride
  guard participationBytes != 0 else { return nil }
  let participationStorage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: participationBytes, alignment: MemoryLayout<UInt64>.alignment)
  defer { participationStorage.deallocate() }
  guard
    let participation = KernelEpochDomain.initializeParticipationWords(
      participationStorage, cpuCount: cpuCount)
  else { return nil }
  let result: R
  do {
    guard
      let domain = KernelEpochDomain(
        slots: slots, participationWords: participation, cpuCount: cpuCount)
    else { return nil }
    result = body(domain, slots, participation)
  }
  KernelEpochDomain.deinitializeParticipationWords(participation)
  KernelEpochDomain.deinitializeSlots(slots)
  return result
}

@Test func epochParticipationGeometryAndPublicationAreExact() throws {
  #expect(KernelEpochDomain.participationBitmapWordCount(cpuCount: 1) == 1)
  #expect(KernelEpochDomain.participationBitmapWordCount(cpuCount: 64) == 1)
  #expect(KernelEpochDomain.participationBitmapWordCount(cpuCount: 65) == 2)
  #expect(KernelEpochDomain.participationBitmapWordCount(cpuCount: 4096) == 64)
  #expect(KernelEpochDomain.participationWordCount(cpuCount: 4096) == 192)
  #expect(KernelEpochDomain.participationWordCount(cpuCount: 0) == 0)
  #expect(KernelEpochDomain.participationWordCount(cpuCount: 4097) == 0)

  let result = withParticipatingEpochDomain(3) { domain, _, _ in
    let hasParticipation = domain.hasCPUParticipation()
    #expect(hasParticipation)
    let initiallyAdmitted = domain.cpuAdmitsEpochEntries(0)
    #expect(!initiallyAdmitted)
    let initiallyScanned = domain.cpuIsEpochScanned(0)
    #expect(!initiallyScanned)
    let unpublishedEnter = domain.enter(cpu: 0)
    #expect(unpublishedEnter == nil)

    let outOfRange = domain.publishCPU(3)
    #expect(outOfRange == .invalid)
    let negative = domain.publishCPU(-1)
    #expect(negative == .invalid)
    let published = domain.publishCPU(0)
    #expect(published == .published)
    let duplicate = domain.publishCPU(0)
    #expect(duplicate == .alreadyPublished)
    let admitted = domain.cpuAdmitsEpochEntries(0)
    #expect(admitted)
    let scanned = domain.cpuIsEpochScanned(0)
    #expect(scanned)

    let epoch = domain.enter(cpu: 0)
    #expect(epoch == 0)
    let exited = domain.exit(cpu: 0, epoch: 0)
    #expect(exited)
    return true
  }
  #expect(result == true)
}

@Test func epochParticipationStorageGeometryAndLegacyShapeFailExactly() throws {
  let cpuCount = 65
  let participationBytes = KernelEpochDomain.participationWordCount(cpuCount: cpuCount)
    * MemoryLayout<UInt64>.stride

  let shortStorage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: participationBytes - MemoryLayout<UInt64>.stride,
    alignment: MemoryLayout<UInt64>.alignment)
  defer { shortStorage.deallocate() }
  let shortWords = KernelEpochDomain.initializeParticipationWords(
    shortStorage, cpuCount: cpuCount)
  #expect(shortWords == nil)

  let unalignedStorage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: participationBytes + 1, alignment: MemoryLayout<UInt64>.alignment)
  defer { unalignedStorage.deallocate() }
  if let base = unalignedStorage.baseAddress {
    let unaligned = UnsafeMutableRawBufferPointer(
      start: base.advanced(by: 1), count: participationBytes)
    let unalignedWords = KernelEpochDomain.initializeParticipationWords(
      unaligned, cpuCount: cpuCount)
    #expect(unalignedWords == nil)
  } else {
    Issue.record("storage allocation had no base")
  }

  let slotStorage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: cpuCount * MemoryLayout<UInt64>.stride,
    alignment: MemoryLayout<UInt64>.alignment)
  defer { slotStorage.deallocate() }
  guard let slots = KernelEpochDomain.initializeSlots(slotStorage, cpuCount: cpuCount)
  else {
    Issue.record("slot initialization refused")
    return
  }
  let exactStorage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: participationBytes, alignment: MemoryLayout<UInt64>.alignment)
  defer { exactStorage.deallocate() }
  guard
    let exactWords = KernelEpochDomain.initializeParticipationWords(
      exactStorage, cpuCount: cpuCount)
  else {
    Issue.record("exact participation storage refused")
    return
  }
  #expect(exactWords.count == 6)

  let shortView = UnsafeMutableBufferPointer(
    start: exactWords.baseAddress, count: exactWords.count - 1)
  let shortDomainRefused: Bool
  if let shortDomain = KernelEpochDomain(
    slots: slots, participationWords: shortView, cpuCount: cpuCount)
  {
    _ = shortDomain.hasCPUParticipation()
    shortDomainRefused = false
  } else {
    shortDomainRefused = true
  }
  #expect(shortDomainRefused)

  if let legacy = KernelEpochDomain(slots: slots, cpuCount: cpuCount) {
    let hasParticipation = legacy.hasCPUParticipation()
    #expect(!hasParticipation)
    let publish = legacy.publishCPU(0)
    #expect(publish == .invalid)
    let entered = legacy.enter(cpu: cpuCount - 1)
    #expect(entered == 0)
    let exited = legacy.exit(cpu: cpuCount - 1, epoch: 0)
    #expect(exited)
  } else {
    Issue.record("legacy domain formation refused")
  }

  KernelEpochDomain.deinitializeParticipationWords(exactWords)
  KernelEpochDomain.deinitializeSlots(slots)
}

@Test func epochParticipationScansHighWordBoundaryAndMachineLimit() throws {
  let result = withParticipatingEpochDomain(4096) { domain, _, _ in
    let published63 = domain.publishCPU(63)
    #expect(published63 == .published)
    let published64 = domain.publishCPU(64)
    #expect(published64 == .published)
    let published4095 = domain.publishCPU(4095)
    #expect(published4095 == .published)
    let advanced = domain.advanceEpoch()
    #expect(advanced)

    guard let epoch63 = domain.enter(cpu: 63),
      let epoch64 = domain.enter(cpu: 64),
      let epoch4095 = domain.enter(cpu: 4095)
    else {
      Issue.record("enter on a boundary CPU refused")
      return false
    }
    let activeReclaimable = domain.canReclaim(retiredAt: 0)
    #expect(!activeReclaimable)
    let exit63 = domain.exit(cpu: 63, epoch: epoch63)
    #expect(exit63)
    let exit64 = domain.exit(cpu: 64, epoch: epoch64)
    #expect(exit64)
    let stillBlockedByHighCPU = domain.canReclaim(retiredAt: 0)
    #expect(!stillBlockedByHighCPU)
    let exit4095 = domain.exit(cpu: 4095, epoch: epoch4095)
    #expect(exit4095)
    let reclaimable = domain.canReclaim(retiredAt: 0)
    #expect(reclaimable)
    return true
  }
  #expect(result == true)
}

@Test func epochWithdrawalKeepsActiveReaderScannedUntilIdle() throws {
  let result = withParticipatingEpochDomain(2) { domain, _, _ in
    let published0 = domain.publishCPU(0)
    #expect(published0 == .published)
    let published1 = domain.publishCPU(1)
    #expect(published1 == .published)
    guard let epoch = domain.enter(cpu: 1) else {
      Issue.record("participating enter refused")
      return false
    }
    let advanced = domain.advanceEpoch()
    #expect(advanced)
    let started = domain.beginCPUWithdrawal(1)
    #expect(started == .started)
    let repeatedStart = domain.beginCPUWithdrawal(1)
    #expect(repeatedStart == .alreadyWithdrawing)
    let admittedWhileWithdrawing = domain.cpuAdmitsEpochEntries(1)
    #expect(!admittedWhileWithdrawing)
    let scannedWhileWithdrawing = domain.cpuIsEpochScanned(1)
    #expect(scannedWhileWithdrawing)
    let finishActive = domain.finishCPUWithdrawalIfIdle(1)
    #expect(finishActive == .cpuNotIdle)
    let scannedAfterRefusal = domain.cpuIsEpochScanned(1)
    #expect(scannedAfterRefusal)
    let blockedReclaim = domain.canReclaim(retiredAt: 0)
    #expect(!blockedReclaim)

    // A nested reader of the already active slot remains valid while the
    // withdrawal waits; admission closes only new outermost enrollments.
    let nested = domain.enter(cpu: 1)
    #expect(nested == epoch)
    let nestedExit = domain.exit(cpu: 1, epoch: epoch)
    #expect(nestedExit)
    let finishNestedActive = domain.finishCPUWithdrawalIfIdle(1)
    #expect(finishNestedActive == .cpuNotIdle)

    let outerExit = domain.exit(cpu: 1, epoch: epoch)
    #expect(outerExit)
    let finishIdle = domain.finishCPUWithdrawalIfIdle(1)
    #expect(finishIdle == .finished)
    let scannedAfterFinish = domain.cpuIsEpochScanned(1)
    #expect(!scannedAfterFinish)
    let reclaimable = domain.canReclaim(retiredAt: 0)
    #expect(reclaimable)
    let republished = domain.publishCPU(1)
    #expect(republished == .published)
    return true
  }
  #expect(result == true)
}

@Test func epochWithdrawalBitCoversTransientScanMembershipTransition() throws {
  let result = withParticipatingEpochDomain(2) { domain, _, participation in
    let published = domain.publishCPU(1)
    #expect(published == .published)
    guard let epoch = domain.enter(cpu: 1) else {
      Issue.record("participating enter refused")
      return false
    }
    let advanced = domain.advanceEpoch()
    #expect(advanced)
    let started = domain.beginCPUWithdrawal(1)
    #expect(started == .started)

    // Model the interior of the final withdrawal transition: scan membership
    // is clear while the withdrawal bit remains published. The scanner must
    // still visit this CPU rather than miss its active reader in that window.
    let scanMask = UInt64(1) << 1
    _ = participation[0].bitwiseAndSeqCst(~scanMask)
    let scanned = domain.cpuIsEpochScanned(1)
    #expect(!scanned)
    let reclaimable = domain.canReclaim(retiredAt: 0)
    #expect(!reclaimable)

    _ = participation[0].bitwiseOrSeqCst(scanMask)
    let exited = domain.exit(cpu: 1, epoch: epoch)
    #expect(exited)
    let finished = domain.finishCPUWithdrawalIfIdle(1)
    #expect(finished == .finished)
    return true
  }
  #expect(result == true)
}

@Test func epochWithdrawalRejectsRacingUnreturnedEnrollmentBeforeAccess() throws {
  let result = withParticipatingEpochDomain(1) { domain, slots, _ in
    let published = domain.publishCPU(0)
    #expect(published == .published)
    let started = domain.beginCPUWithdrawal(0)
    #expect(started == .started)
    let finished = domain.finishCPUWithdrawalIfIdle(0)
    #expect(finished == .finished)
    let scanned = domain.cpuIsEpochScanned(0)
    #expect(!scanned)

    // Model the narrow race the protocol exists for: admission was observed
    // before withdrawal, but the enrollment's transitional publication became
    // visible only after scan membership was removed. The enrollment may not
    // return a protecting epoch in that state; it must withdraw its unreturned
    // reservation before any caller can touch protected data.
    let transitionalAtZero = (UInt64(1) << 63) | (UInt64(255) << 55)
    slots[0].storeSeqCst(transitionalAtZero)
    let racedEnter = domain.enter(cpu: 0)
    #expect(racedEnter == nil)
    let depth = domain.readerNestingDepth(cpu: 0)
    #expect(depth == 0)
    return true
  }
  #expect(result == true)
}

@Test func epochParticipatingScanVisitsOnlyScannedProcessors() throws {
  let result = withParticipatingEpochDomain(4) { domain, slots, _ in
    let published = domain.publishCPU(2)
    #expect(published == .published)
    let advanced = domain.advanceEpoch()
    #expect(advanced)

    // CPUs 0, 1 and 3 are outside the scan set. Even transitional residue in
    // their slots is not epoch evidence, because the participation contract
    // forbids them from entering; CPU 2 is the only slot a scan may visit.
    let transitionalAtZero = (UInt64(1) << 63) | (UInt64(255) << 55)
    slots[0].storeSeqCst(transitionalAtZero)
    slots[3].storeSeqCst(transitionalAtZero)
    let initiallyReclaimable = domain.canReclaim(retiredAt: 0)
    #expect(initiallyReclaimable)

    guard let epoch = domain.enter(cpu: 2) else {
      Issue.record("enter on scanned CPU refused")
      return false
    }
    let activeReclaimable = domain.canReclaim(retiredAt: 0)
    #expect(!activeReclaimable)
    let exited = domain.exit(cpu: 2, epoch: epoch)
    #expect(exited)
    return true
  }
  #expect(result == true)
}

@Test func epochWithdrawalRaceKeepsActiveReadersVisible() throws {
  let cpuCount = 1
  let slotStorage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: cpuCount * MemoryLayout<UInt64>.stride,
    alignment: MemoryLayout<UInt64>.alignment)
  defer { slotStorage.deallocate() }
  guard let slots = KernelEpochDomain.initializeSlots(slotStorage, cpuCount: cpuCount)
  else {
    Issue.record("slot initialization refused")
    return
  }

  let participationBytes = KernelEpochDomain.participationWordCount(cpuCount: cpuCount)
    * MemoryLayout<UInt64>.stride
  let participationStorage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: participationBytes, alignment: MemoryLayout<UInt64>.alignment)
  defer { participationStorage.deallocate() }
  guard
    let participation = KernelEpochDomain.initializeParticipationWords(
      participationStorage, cpuCount: cpuCount)
  else {
    Issue.record("participation initialization refused")
    return
  }
  guard
    let domain = KernelEpochDomain(
      slots: slots, participationWords: participation, cpuCount: cpuCount)
  else {
    Issue.record("domain formation refused")
    return
  }
  defer {
    KernelEpochDomain.deinitializeParticipationWords(participation)
    KernelEpochDomain.deinitializeSlots(slots)
  }

  let published = domain.publishCPU(0)
  #expect(published == .published)

  final class Shared: @unchecked Sendable {
    let stop = KernelAtomicUInt32(0)
    let admissionClosing = KernelAtomicUInt32(0)
    let violations = KernelAtomicUInt32(0)
    let advances = KernelAtomicUInt64(0)
    let readerIterations = KernelAtomicUInt64(0)
  }
  let shared = Shared()

  let writer = Thread {
    while shared.stop.loadRelaxed() == 0 {
      guard let stamp = domain.retirementEpoch(), domain.advanceEpoch() else { return }
      _ = domain.canReclaim(retiredAt: stamp)
      _ = shared.advances.wrappingAddRelaxed(1)
    }
  }
  let reader = Thread {
    var iterations = 0
    while iterations < 200_000, shared.stop.loadRelaxed() == 0 {
      guard let epoch = domain.enter(cpu: 0) else {
        // Admission closure legitimately refuses later outermost entries.
        // Before it, an enter failure is corruption or exhaustion evidence.
        if shared.admissionClosing.loadRelaxed() == 0 {
          _ = shared.violations.wrappingAddRelaxed(1)
        }
        return
      }
      // Keep the enrollment live long enough for the writer and withdrawal
      // scan to overlap it rather than measuring only empty critical sections.
      usleep(1)
      if domain.canReclaim(retiredAt: epoch) {
        _ = shared.violations.wrappingAddRelaxed(1)
      }
      if !domain.exit(cpu: 0, epoch: epoch) {
        _ = shared.violations.wrappingAddRelaxed(1)
        return
      }
      iterations += 1
      _ = shared.readerIterations.wrappingAddRelaxed(1)
    }
  }
  writer.start()
  reader.start()
  var warmup = 0
  while (shared.readerIterations.loadRelaxed() == 0
    || shared.advances.loadRelaxed() == 0), warmup < 10_000
  {
    warmup += 1
    usleep(100)
  }
  #expect(shared.readerIterations.loadRelaxed() > 0)
  #expect(shared.advances.loadRelaxed() > 0)

  shared.admissionClosing.storeRelaxed(1)
  let started = domain.beginCPUWithdrawal(0)
  #expect(started == .started)

  var finish = domain.finishCPUWithdrawalIfIdle(0)
  var finishAttempts = 0
  while finish == .cpuNotIdle, finishAttempts < 100_000 {
    finishAttempts += 1
    usleep(1)
    finish = domain.finishCPUWithdrawalIfIdle(0)
  }
  #expect(finish == .finished)

  while !reader.isFinished { usleep(100) }
  shared.stop.storeRelaxed(1)
  while !writer.isFinished { usleep(100) }

  let violations = shared.violations.loadRelaxed()
  #expect(violations == 0)
  let advances = shared.advances.loadRelaxed()
  #expect(advances > 0)
  let readerIterations = shared.readerIterations.loadRelaxed()
  #expect(readerIterations > 0)
}

@Test func epochParticipationWithdrawalAndRepublishCyclePreservesAdmissionOrder() throws {
  let result = withParticipatingEpochDomain(2) { domain, _, _ in
    let finishBeforePublication = domain.finishCPUWithdrawalIfIdle(0)
    #expect(finishBeforePublication == .notWithdrawing)
    let withdrawBeforePublication = domain.beginCPUWithdrawal(0)
    #expect(withdrawBeforePublication == .notParticipating)
    let published = domain.publishCPU(0)
    #expect(published == .published)
    let started = domain.beginCPUWithdrawal(0)
    #expect(started == .started)
    let publishDuringWithdrawal = domain.publishCPU(0)
    #expect(publishDuringWithdrawal == .withdrawalInProgress)
    let enterDuringWithdrawal = domain.enter(cpu: 0)
    #expect(enterDuringWithdrawal == nil)
    let finished = domain.finishCPUWithdrawalIfIdle(0)
    #expect(finished == .finished)
    let enterAfterWithdrawal = domain.enter(cpu: 0)
    #expect(enterAfterWithdrawal == nil)
    let republished = domain.publishCPU(0)
    #expect(republished == .published)
    if let epoch = domain.enter(cpu: 0) {
      let exited = domain.exit(cpu: 0, epoch: epoch)
      #expect(exited)
    } else {
      Issue.record("republished CPU could not enter")
      return false
    }
    return true
  }
  #expect(result == true)
}
