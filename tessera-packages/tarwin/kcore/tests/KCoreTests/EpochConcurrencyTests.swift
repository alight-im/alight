import Foundation
import KCore
import Testing

/// Multi-processor evidence for the epoch enrollment race the design argues
/// from the seq-cst total order: once `enter` has returned an epoch, the
/// reader's own active slot must make every reclamation scan of that epoch
/// negative, however the writer's advances interleave. A single violation —
/// one scan that reports an object reclaimable while a reader of its epoch
/// is still inside — is the memory-safety failure the domain exists to
/// prevent, so the test fails on the first one rather than counting.
@Test func epochActiveReaderNeverObservesReclaimableOwnEpoch() throws {
  let cpuCount = 4
  let slotStorage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: cpuCount * MemoryLayout<UInt64>.stride,
    alignment: MemoryLayout<UInt64>.alignment)
  defer { slotStorage.deallocate() }
  guard
    let slots = KernelEpochDomain.initializeSlots(slotStorage, cpuCount: cpuCount)
  else {
    Issue.record("slot initialization refused")
    return
  }
  guard let domain = KernelEpochDomain(slots: slots, cpuCount: cpuCount) else {
    Issue.record("domain formation refused")
    return
  }

  final class Shared: @unchecked Sendable {
    let stop = KernelAtomicUInt32(0)
    let violations = KernelAtomicUInt32(0)
    let advances = KernelAtomicUInt64(0)
    let scans = KernelAtomicUInt64(0)
  }
  let shared = Shared()

  // One writer advances the global epoch as fast as the compare-exchange
  // allows and scans a retirement stamp taken just before the advance. Its
  // scans race every reader's enrollment in both directions.
  let writer = Thread {
    while shared.stop.loadRelaxed() == 0 {
      guard let stamp = domain.retirementEpoch() else { return }
      guard domain.advanceEpoch() else { return }
      _ = shared.advances.wrappingAddRelaxed(1)
      _ = domain.canReclaim(retiredAt: stamp)
      _ = shared.scans.wrappingAddRelaxed(1)
    }
  }
  writer.start()

  var readers: [Thread] = []
  for cpu in 0..<cpuCount {
    let thread = Thread {
      var iterations = 0
      while iterations < 20_000, shared.stop.loadRelaxed() == 0 {
        guard let epoch = domain.enter(cpu: cpu) else {
          _ = shared.violations.wrappingAddRelaxed(1)
          return
        }
        // The exact safety invariant: while this enrollment is active the
        // domain must never report this epoch reclaimable, because this very
        // reader is evidence against it. A violation here means a writer
        // could free memory the reader is still using.
        if domain.canReclaim(retiredAt: epoch) {
          _ = shared.violations.wrappingAddRelaxed(1)
        }
        // A nested enrollment inherits the outermost epoch; the invariant
        // must still hold for it after the nested level exits.
        if let nested = domain.enter(cpu: cpu) {
          if nested != epoch, domain.canReclaim(retiredAt: epoch) {
            _ = shared.violations.wrappingAddRelaxed(1)
          }
          _ = domain.exit(cpu: cpu, epoch: nested)
        }
        if domain.canReclaim(retiredAt: epoch) {
          _ = shared.violations.wrappingAddRelaxed(1)
        }
        if !domain.exit(cpu: cpu, epoch: epoch) {
          // The matching enrollment was live; a failed exit means the slot
          // was corrupted underneath the reader.
          _ = shared.violations.wrappingAddRelaxed(1)
          return
        }
        iterations += 1
      }
    }
    thread.start()
    readers.append(thread)
  }

  for thread in readers {
    while !thread.isFinished { usleep(1_000) }
  }
  shared.stop.storeRelaxed(1)
  while !writer.isFinished { usleep(1_000) }

  let violations = shared.violations.loadRelaxed()
  let advances = shared.advances.loadRelaxed()
  #expect(violations == 0)
  // The test is evidence only when the writer genuinely raced the readers:
  // a run with no advances proves nothing about the interleaving.
  #expect(advances > 0)
}

/// Readers that never sleep still cannot be skipped: a retirement stamped
/// while a long-lived reader is active must stay unreclaimable until that
/// reader leaves, across arbitrarily many epoch advances.
@Test func epochLongLivedReaderBlocksReclamationAcrossManyAdvances() throws {
  let cpuCount = 2
  let slotStorage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: cpuCount * MemoryLayout<UInt64>.stride,
    alignment: MemoryLayout<UInt64>.alignment)
  defer { slotStorage.deallocate() }
  guard
    let slots = KernelEpochDomain.initializeSlots(slotStorage, cpuCount: cpuCount)
  else {
    Issue.record("slot initialization refused")
    return
  }
  guard let domain = KernelEpochDomain(slots: slots, cpuCount: cpuCount) else {
    Issue.record("domain formation refused")
    return
  }

  // CPU 0 enters and stays. The object is retired after that enrollment, so
  // the reader legitimately holds data the retirement must wait for.
  guard let epoch = domain.enter(cpu: 0) else {
    Issue.record("enter refused")
    return
  }
  guard let stamp = domain.retirementEpoch() else {
    Issue.record("retirement stamp refused")
    return
  }
  let writer = Thread {
    for _ in 0..<200 {
      _ = domain.advanceEpoch()
    }
  }
  writer.start()
  while !writer.isFinished { usleep(500) }

  let blocked = !domain.canReclaim(retiredAt: stamp)
  #expect(blocked)
  _ = domain.exit(cpu: 0, epoch: epoch)
  // Once the only blocking reader has left and the global epoch has advanced
  // past the stamp, reclamation is exact rather than conservative forever.
  let reclaimable = domain.canReclaim(retiredAt: stamp)
  #expect(reclaimable)
}
