import KCore
import TarwinCallKernel
import TarwinMemoryKernel
import TarwinObject
import XCTest

@testable import TarwinTaskLifecycle

private struct LifecycleTestLock: KernelSleepLockBackend {
  func currentOwnerToken() -> UInt32? { 1 }
  func ownerCanSpin(_ ownerToken: UInt32) -> Bool { false }
  func spinPause() {}
  func wait32(wordAddress: UInt, expected: UInt32, ownerToken: UInt32) -> Bool { true }
  func wait64(wordAddress: UInt, expected: UInt64) -> Bool { true }
  func wake(wordAddress: UInt, count: UInt32) -> UInt32 { 0 }
}

/// Index behavior underneath lifecycle admission. Memory and pressure are
/// never dereferenced here: the measured operation is the population-scaling
/// koid index itself, not unrelated memory-manager work.
final class LifecycleIndexTests: XCTestCase {
  private func withRegistry<Result>(
    capacity: Int, _ body: (inout TaskLifecycleRegistry<LifecycleTestLock>) throws -> Result
  ) rethrows -> Result {
    let memory = UnsafeMutablePointer<KernelMemorySpace<LifecycleTestLock>>.allocate(capacity: 1)
    let pressure = UnsafeMutablePointer<KernelMemoryPressure<LifecycleTestLock>>.allocate(capacity: 1)
    let records = UnsafeMutableBufferPointer<LifecycleProcessRecord>.allocate(capacity: capacity)
    records.initialize(repeating: LifecycleProcessRecord())
    let addressNodes = UnsafeMutableBufferPointer<LifecycleAddressNode>.allocate(capacity: capacity)
    addressNodes.initialize(repeating: LifecycleAddressNode())
    let memorySlotNodes = UnsafeMutableBufferPointer<LifecycleAddressNode>.allocate(capacity: capacity)
    memorySlotNodes.initialize(repeating: LifecycleAddressNode())
    defer {
      memorySlotNodes.deallocate()
      addressNodes.deallocate()
      records.deallocate()
      pressure.deallocate()
      memory.deallocate()
    }
    var registry = TaskLifecycleRegistry(
      memory: memory, pressure: pressure, records: records, addressNodes: addressNodes,
      memorySlotNodes: memorySlotNodes, backend: LifecycleTestLock())!
    return try body(&registry)
  }

  func testIndexReturnsEveryInsertedKoidAndNoStranger() {
    withRegistry(capacity: 512) { registry in
      for slot in 0..<512 {
        let koid = UInt64(0x1_0000 + slot * 137)
        registry.records[slot].koid = koid
        XCTAssertTrue(registry.index.insert(slot))
      }
      for slot in 0..<512 {
        XCTAssertEqual(registry.index.find(UInt64(0x1_0000 + slot * 137)), slot)
      }
      XCTAssertNil(registry.index.find(7))
    }
  }

  func testRemovalDoesNotDisturbUnrelatedKoids() {
    withRegistry(capacity: 256) { registry in
      for slot in 0..<256 {
        let koid = UInt64(0x20_0000 + slot * 91)
        registry.records[slot].koid = koid
        XCTAssertTrue(registry.index.insert(slot))
      }
      for slot in stride(from: 0, to: 256, by: 2) { XCTAssertTrue(registry.index.remove(slot)) }
      for slot in 0..<256 {
        let koid = UInt64(0x20_0000 + slot * 91)
        XCTAssertEqual(registry.index.find(koid), slot % 2 == 0 ? nil : slot)
      }
    }
  }

  func testAddressIndexFindsGenerationedMapsAndNoStranger() {
    withRegistry(capacity: 512) { registry in
      for slot in 0..<512 {
        let map = (UInt64(slot + 1) << 32) | UInt64(slot % 61)
        registry.addressNodes[slot].map = map
        XCTAssertTrue(registry.addressIndex.insert(slot))
      }
      for slot in 0..<512 {
        let map = (UInt64(slot + 1) << 32) | UInt64(slot % 61)
        XCTAssertEqual(registry.addressIndex.find(map), slot)
      }
      XCTAssertNil(registry.addressIndex.find(0xdead_beef))
      XCTAssertTrue(registry.addressIndex.remove(300))
      XCTAssertNil(
        registry.addressIndex.find((UInt64(301) << 32) | UInt64(300 % 61)))
    }
  }

  func testExhaustedLifecycleGenerationRetiresSlotInsteadOfReusingIt() {
    withRegistry(capacity: 1) { registry in
      registry.records[0].state = LifecycleProcessRecord.live
      registry.records[0].koid = 99
      registry.records[0].generation = .max
      registry.records[0].process = 1
      XCTAssertTrue(registry.index.insert(0))
      // Production reaches this recycling only after admission popped the
      // slot from the free chain: a live slot is never free-chain resident.
      // The harness constructs the live record by hand, so it must reproduce
      // that pop exactly or the retired slot would still be allocated from.
      registry.freeHead = registry.records[0].nextFree

      registry.recycleLocked(0)

      XCTAssertEqual(registry.records[0].generation, UInt32.max)
      XCTAssertEqual(registry.records[0].state, LifecycleProcessRecord.free)
      XCTAssertFalse(registry.isRegistered(LifecycleProcessToken(slot: 0, generation: .max)))

      let process = UnsafeMutablePointer<ProcessCallState>(bitPattern: 1)!
      let standing = ProcessStanding(
        gate: .run, jetsamBand: 0, ioRank: 0, cpuShare: 1, maxQos: 0, footprint: .max)
      if case .failure(.tableFull) = registry.admit(
        koid: 100, process: process, map: nil, standing: standing,
        memoryFootprint: 0, backingFootprint: 0)
      {} else {
        XCTFail("an exhausted lifecycle generation must not become a later process's identity")
      }
    }
  }

  func testRecyclingKeepsAnUndrainedStandingSlotEntryExactlyOnce() {
    withRegistry(capacity: 4) { registry in
      registry.records[2].state = LifecycleProcessRecord.live
      registry.records[2].koid = 99
      registry.records[2].generation = 7
      registry.records[2].process = 1
      registry.records[2].standingQueued = true
      registry.records[2].nextStanding = -1
      registry.standingHead = 2
      registry.standingTail = 2
      XCTAssertTrue(registry.index.insert(2))

      registry.recycleLocked(2)
      XCTAssertTrue(registry.records[2].standingQueued)
      XCTAssertEqual(registry.records[2].state, LifecycleProcessRecord.free)
      XCTAssertEqual(registry.records[2].generation, 8)

      // The preserved entry drains once even across recycling, then the bit
      // clears so a later occupant can queue its own level-state kick.
      registry.records[2].state = LifecycleProcessRecord.live
      registry.records[2].koid = 100
      registry.records[2].process = 1
      let kick = registry.takeStandingKick()
      XCTAssertEqual(kick?.token.slot, 2)
      XCTAssertEqual(kick?.token.generation, 8)
      XCTAssertFalse(registry.records[2].standingQueued)
      XCTAssertNil(registry.takeStandingKick())
    }
  }

  func testRecyclingCannotReattributeAFootprintViolation() {
    withRegistry(capacity: 4) { registry in
      registry.records[2].state = LifecycleProcessRecord.live
      registry.records[2].koid = 99
      registry.records[2].generation = 7
      registry.records[2].process = 1
      registry.records[2].footprint = 500
      registry.records[2].footprintViolationQueued = true
      registry.records[2].footprintViolationGeneration = 7
      registry.records[2].nextFootprintViolation = -1
      registry.footprintViolationHead = 2
      registry.footprintViolationTail = 2

      registry.recycleLocked(2)
      XCTAssertTrue(registry.records[2].footprintViolationQueued)
      XCTAssertEqual(registry.records[2].generation, 8)

      // A stale entry drains once and is discarded rather than reattributed.
      XCTAssertNil(registry.takeFootprintViolation())
      XCTAssertFalse(registry.records[2].footprintViolationQueued)

      // Recreate the undrained-stale-edge state directly. Before it drains,
      // the next occupant may itself violate a job ceiling. Queueing
      // reattributes the one chain entry to the live generation: the dead
      // process no longer needs enforcement and the live one must not be lost.
      registry.records[2].footprintViolationQueued = true
      registry.records[2].footprintViolationGeneration = 7
      registry.records[2].nextFootprintViolation = -1
      registry.footprintViolationHead = 2
      registry.footprintViolationTail = 2
      registry.records[2].state = LifecycleProcessRecord.live
      registry.records[2].generation = 8
      registry.records[2].process = 1
      registry.queueFootprintViolation(slot: 2, generation: 8)
      let liveViolation = registry.takeFootprintViolation()
      XCTAssertEqual(liveViolation?.token.generation, 8)
      XCTAssertFalse(registry.records[2].footprintViolationQueued)
      XCTAssertNil(registry.takeFootprintViolation())

      registry.records[2].state = LifecycleProcessRecord.live
      registry.records[2].koid = 100
      registry.records[2].process = 1
      registry.records[2].footprint = 600
      registry.records[2].footprintViolationQueued = true
      registry.records[2].footprintViolationGeneration = 8
      registry.footprintViolationHead = 2
      registry.footprintViolationTail = 2
      let violation = registry.takeFootprintViolation()
      XCTAssertEqual(violation?.token.slot, 2)
      XCTAssertEqual(violation?.token.generation, 8)
      XCTAssertEqual(violation?.koid, 100)
      XCTAssertEqual(violation?.footprint, 600)
    }
  }

  func testRearmedStandingWorkCannotPassAlreadyQueuedKicks() {
    withRegistry(capacity: 4) { registry in
      for (slot, koid) in [(1, UInt64(811)), (2, UInt64(812))] {
        registry.records[slot].state = LifecycleProcessRecord.live
        registry.records[slot].koid = koid
        registry.records[slot].generation = UInt32(slot)
        registry.records[slot].process = 1
      }
      registry.gate.lock()
      registry.queueStandingLocked(slot: 1)
      registry.queueStandingLocked(slot: 2)
      registry.gate.unlock()

      XCTAssertEqual(registry.takeStandingKick()?.token.slot, 1)

      // A kick rearmed while the first process is being applied is newer level
      // work. It belongs behind the second process that was already waiting,
      // not at the head of the worker's bounded pass.
      registry.gate.lock()
      registry.queueStandingLocked(slot: 1)
      registry.gate.unlock()
      XCTAssertEqual(registry.takeStandingKick()?.token.slot, 2)
      XCTAssertEqual(registry.takeStandingKick()?.token.slot, 1)
      XCTAssertNil(registry.takeStandingKick())
    }
  }

  func testRequeuedFootprintViolationCannotPassAlreadyQueuedWork() {
    withRegistry(capacity: 4) { registry in
      for (slot, generation) in [(1, UInt32(3)), (2, UInt32(5))] {
        registry.records[slot].state = LifecycleProcessRecord.live
        registry.records[slot].koid = UInt64(820 + slot)
        registry.records[slot].generation = generation
        registry.records[slot].process = 1
      }
      registry.queueFootprintViolation(slot: 1, generation: 3)
      registry.queueFootprintViolation(slot: 2, generation: 5)

      XCTAssertEqual(registry.takeFootprintViolation()?.token.slot, 1)
      registry.queueFootprintViolation(slot: 1, generation: 3)
      XCTAssertEqual(registry.takeFootprintViolation()?.token.slot, 2)
      XCTAssertEqual(registry.takeFootprintViolation()?.token.slot, 1)
      XCTAssertNil(registry.takeFootprintViolation())
    }
  }

  func testAddressLookupBenchmarkWithLargeUnrelatedPopulation() {
    withRegistry(capacity: 16_384) { registry in
      for slot in 0..<16_384 {
        let map = (UInt64(slot + 1) << 32) | UInt64((slot * 37) % 251)
        registry.addressNodes[slot].map = map
        XCTAssertTrue(registry.addressIndex.insert(slot))
      }
      var keys: [UInt64] = []
      for i in 0..<1_024 {
        let slot = (i * 16 + 3) % 16_384
        keys.append((UInt64(slot + 1) << 32) | UInt64((slot * 37) % 251))
      }
      measureKernelOperations {
        var sum = 0
        for key in keys { sum &+= registry.addressIndex.find(key) ?? -1 }
        XCTAssertNotEqual(sum, Int.min)
      }
    }
  }

  func testFootprintViolationQueueBenchmarkWithLargeUnrelatedPopulation() {
    withRegistry(capacity: 16_384) { registry in
      for slot in 0..<16_384 {
        registry.records[slot].state = LifecycleProcessRecord.live
        registry.records[slot].koid = UInt64(0x60_0000 + slot * 173)
        registry.records[slot].process = 1
        registry.records[slot].generation = 1
        XCTAssertTrue(registry.index.insert(slot))
      }
      measureKernelOperations {
        for _ in 0..<1_024 {
          registry.queueFootprintViolation(slot: 3, generation: 1)
          XCTAssertNotNil(registry.takeFootprintViolation())
        }
      }
    }
  }

  private func withProjection<Result>(
    capacity: Int, _ body: (inout LifecyclePolicyProjection) throws -> Result
  ) rethrows -> Result {
    let records = UnsafeMutableBufferPointer<LifecyclePolicyProjectionRecord>.allocate(
      capacity: capacity)
    records.initialize(repeating: LifecyclePolicyProjectionRecord())
    defer {
      records.deinitialize()
      records.deallocate()
    }
    var projection = LifecyclePolicyProjection(records: records)!
    return try body(&projection)
  }

  private final class TerminationOrderProbe: LifecyclePolicyConsumer {
    let records: UnsafeMutableBufferPointer<LifecycleProcessRecord>
    let slot: Int
    var removedProcesses: [UInt64] = []
    var statesDuringRemoval: [UInt8] = []

    init(records: UnsafeMutableBufferPointer<LifecycleProcessRecord>, slot: Int) {
      self.records = records
      self.slot = slot
    }

    func apply(_ policy: LifecycleProcessPolicy, process: UInt64) {}

    func remove(process: UInt64) {
      removedProcesses.append(process)
      statesDuringRemoval.append(records[slot].state)
    }
  }

  private func policy(_ value: UInt8) -> LifecycleProcessPolicy {
    LifecycleProcessPolicy(
      ioRank: value, cpuShare: UInt32(value) * 11, maxQos: value / 2, frozen: false)
  }

  private func admitTestRecord(
    _ registry: inout TaskLifecycleRegistry<LifecycleTestLock>,
    slot: Int, koid: UInt64, generation: UInt32
  ) -> LifecycleProcessToken {
    registry.records[slot].state = LifecycleProcessRecord.live
    registry.records[slot].generation = generation
    registry.records[slot].koid = koid
    registry.records[slot].process = 1
    XCTAssertTrue(registry.index.insert(slot))
    return LifecycleProcessToken(slot: slot, generation: generation)
  }

  func testTerminationPublicationRemovesPolicyInDeathOrderBeforeRecycling() {
    withRegistry(capacity: 4) { registry in
      withProjection(capacity: 4) { projection in
        let first = admitTestRecord(&registry, slot: 1, koid: 501, generation: 3)
        let second = admitTestRecord(&registry, slot: 2, koid: 502, generation: 9)
        projection.apply(policy(4), process: 501)
        projection.apply(policy(5), process: 502)

        XCTAssertTrue(registry.terminated(first))
        XCTAssertTrue(registry.terminated(second))
        XCTAssertEqual(registry.records[1].state, LifecycleProcessRecord.retired)
        XCTAssertEqual(registry.records[2].state, LifecycleProcessRecord.retired)
        XCTAssertTrue(registry.records[1].terminationQueued)
        XCTAssertTrue(registry.records[2].terminationQueued)
        XCTAssertEqual(registry.records[1].generation, 3)
        XCTAssertEqual(registry.records[2].generation, 9)
        XCTAssertEqual(projection.policy(forProcess: 501), policy(4))

        var probe = TerminationOrderProbe(records: registry.records, slot: 1)
        let firstDrain = registry.drainTerminations(maximum: 1, consumer: &probe)
        XCTAssertEqual(firstDrain.popped, 1)
        XCTAssertTrue(firstDrain.remaining)
        XCTAssertEqual(probe.removedProcesses, [501])
        XCTAssertEqual(probe.statesDuringRemoval, [LifecycleProcessRecord.retired])
        XCTAssertEqual(projection.policy(forProcess: 501), policy(4))
        XCTAssertEqual(projection.policy(forProcess: 502), policy(5))
        XCTAssertEqual(registry.records[1].state, LifecycleProcessRecord.free)
        XCTAssertEqual(registry.records[1].generation, 4)
        XCTAssertEqual(registry.records[2].state, LifecycleProcessRecord.retired)

        let secondDrain = registry.drainTerminations(maximum: 8, consumer: &projection)
        XCTAssertEqual(secondDrain.popped, 1)
        XCTAssertFalse(secondDrain.remaining)
        XCTAssertNil(projection.policy(forProcess: 502))
        XCTAssertEqual(registry.records[2].state, LifecycleProcessRecord.free)
        XCTAssertEqual(registry.records[2].generation, 10)
        XCTAssertFalse(registry.terminated(second))
      }
    }
  }

  func testTerminationPublicationWaitsForMemoryTeardownBeforeRecycling() {
    withRegistry(capacity: 4) { registry in
      withProjection(capacity: 4) { projection in
        let token = admitTestRecord(&registry, slot: 2, koid: 601, generation: 7)
        registry.records[2].hasMap = true
        registry.records[2].map = 0x9000_0000
        registry.records[2].memoryReleaseQueued = true
        registry.records[2].addressIndexState = LifecycleProcessRecord.addressMemorySlot
        registry.memorySlotNodes[2].map = 42
        XCTAssertTrue(registry.memorySlotIndex.insert(2))
        projection.apply(policy(6), process: 601)

        XCTAssertTrue(registry.retire(token))
        XCTAssertEqual(registry.records[2].state, LifecycleProcessRecord.retired)
        XCTAssertTrue(registry.records[2].terminationQueued)
        XCTAssertTrue(registry.addressSpaceReleased(slot: 42))
        XCTAssertEqual(registry.records[2].state, LifecycleProcessRecord.retired)
        XCTAssertEqual(registry.records[2].generation, 7)

        let drain = registry.drainTerminations(maximum: 1, consumer: &projection)
        XCTAssertEqual(drain.popped, 1)
        XCTAssertNil(projection.policy(forProcess: 601))
        XCTAssertEqual(registry.records[2].state, LifecycleProcessRecord.free)
        XCTAssertEqual(registry.records[2].generation, 8)
      }
    }
  }

  func testRetiredMemoryTeardownIsVisibleUntilCompletion() {
    withRegistry(capacity: 2) { registry in
      let slot = 1
      registry.records[slot].state = LifecycleProcessRecord.live
      registry.records[slot].koid = 91
      registry.records[slot].generation = 4
      registry.records[slot].process = 1
      registry.records[slot].hasMap = true
      registry.records[slot].map = 0x9100_0000
      registry.records[slot].memoryReleaseQueued = true
      registry.records[slot].addressIndexState = LifecycleProcessRecord.addressMemorySlot
      registry.memorySlotNodes[slot].map = 42
      XCTAssertTrue(registry.index.insert(slot))
      XCTAssertTrue(registry.memorySlotIndex.insert(slot))
      let token = LifecycleProcessToken(slot: slot, generation: 4)

      XCTAssertFalse(registry.hasMemoryTeardowns())
      XCTAssertTrue(registry.retire(token))
      XCTAssertTrue(registry.hasMemoryTeardowns())
      XCTAssertTrue(registry.records[slot].memoryTeardownPending)

      XCTAssertTrue(registry.addressSpaceReleased(slot: 42))
      XCTAssertFalse(registry.hasMemoryTeardowns())
      XCTAssertFalse(registry.records[slot].memoryTeardownPending)
    }
  }

  func testUnqueuedMemoryTeardownKeepsRetiredGenerationOwned() {
    withRegistry(capacity: 4) { registry in
      let slot = 2
      registry.records[slot].state = LifecycleProcessRecord.live
      registry.records[slot].koid = 88
      registry.records[slot].generation = 5
      registry.records[slot].process = 1
      registry.records[slot].hasMap = true
      registry.records[slot].map = 0x5000_0001
      // This is the state left when the memory manager refuses the release
      // edge: the process still owns the map, but no completion can arrive.
      registry.records[slot].memoryReleaseQueued = false
      registry.records[slot].addressIndexState = LifecycleProcessRecord.addressNone
      XCTAssertTrue(registry.index.insert(slot))
      let token = LifecycleProcessToken(slot: slot, generation: 5)

      XCTAssertTrue(registry.retire(token))
      XCTAssertEqual(registry.records[slot].state, LifecycleProcessRecord.retired)
      XCTAssertEqual(registry.records[slot].generation, 5)
      XCTAssertFalse(registry.memoryTeardownComplete(of: token))

      withProjection(capacity: 1) { projection in
        let drain = registry.drainTerminations(maximum: 1, consumer: &projection)
        XCTAssertEqual(drain.popped, 1)
      }
      XCTAssertEqual(registry.records[slot].state, LifecycleProcessRecord.retired)
      XCTAssertEqual(registry.records[slot].generation, 5)
      XCTAssertTrue(registry.records[slot].hasMap)
      XCTAssertFalse(registry.memoryTeardownComplete(of: token))
    }
  }

  func testMemoryReleaseRetryDrainIsBoundedAndDoesNotStarveQueuedWork() {
    withRegistry(capacity: 4) { registry in
      _ = admitTestRecord(&registry, slot: 1, koid: 701, generation: 3)
      _ = admitTestRecord(&registry, slot: 2, koid: 702, generation: 5)
      for (slot, map) in [(1, UInt64(0x7100_0001)), (2, UInt64(0x7200_0001))] {
        registry.records[slot].hasMap = true
        registry.records[slot].map = map
      }
      XCTAssertTrue(registry.queueMemoryReleaseRetry(slot: 1, generation: 3))
      XCTAssertTrue(registry.queueMemoryReleaseRetry(slot: 2, generation: 5))

      var attempts: [Int] = []
      var drain = registry.drainMemoryReleaseRetries(maximum: 1) { token in
        attempts.append(token.slot)
        return false
      }
      XCTAssertEqual(attempts, [1])
      XCTAssertEqual(drain.popped, 1)
      XCTAssertEqual(drain.releaseQueued, 0)
      XCTAssertEqual(drain.stillPending, 1)
      XCTAssertTrue(drain.remaining)

      // The first refusal went behind the already queued second process when
      // the first pass ended. Detaching the batch is what keeps a refusing
      // process from consuming every bounded retry slot ahead of that work.
      attempts.removeAll()
      drain = registry.drainMemoryReleaseRetries(maximum: 2) { token in
        attempts.append(token.slot)
        return token.slot == 2
      }
      XCTAssertEqual(attempts, [2, 1])
      XCTAssertEqual(drain.popped, 2)
      XCTAssertEqual(drain.releaseQueued, 1)
      XCTAssertEqual(drain.stillPending, 1)
      XCTAssertTrue(drain.remaining)

      attempts.removeAll()
      drain = registry.drainMemoryReleaseRetries(maximum: 2) { token in
        attempts.append(token.slot)
        return true
      }
      XCTAssertEqual(attempts, [1])
      XCTAssertEqual(drain.popped, 1)
      XCTAssertEqual(drain.releaseQueued, 1)
      XCTAssertEqual(drain.stillPending, 0)
      XCTAssertFalse(drain.remaining)
    }
  }

  func testMemoryReleaseRetryCannotBeReattributedToRecycledGeneration() {
    withRegistry(capacity: 2) { registry in
      _ = admitTestRecord(&registry, slot: 1, koid: 703, generation: 7)
      registry.records[1].hasMap = true
      registry.records[1].map = 0x7300_0001
      XCTAssertTrue(registry.queueMemoryReleaseRetry(slot: 1, generation: 7))

      // A genuinely pending retry pins the record through `hasMap`. This is
      // the other possible state: an independent retry succeeded, teardown
      // completed, and the now-stale chain entry survived recycling because
      // removing it would require a population scan.
      registry.records[1].hasMap = false
      registry.records[1].map = 0
      registry.recycleLocked(1)
      XCTAssertEqual(registry.records[1].generation, 8)
      XCTAssertTrue(registry.records[1].memoryReleaseRetryQueued)

      registry.records[1].state = LifecycleProcessRecord.live
      registry.records[1].koid = 704
      registry.records[1].process = 1
      registry.records[1].hasMap = true
      registry.records[1].map = 0x7400_0001
      var attempts: [Int] = []
      let drain = registry.drainMemoryReleaseRetries(maximum: 4) { token in
        attempts.append(token.slot)
        return true
      }
      XCTAssertEqual(attempts, [])
      XCTAssertEqual(drain.popped, 0)
      XCTAssertFalse(drain.remaining)
      XCTAssertTrue(registry.records[1].hasMap)
      XCTAssertEqual(registry.records[1].map, 0x7400_0001)
    }
  }

  func testTerminationDrainBenchmarkWithLargeUnrelatedPopulation() {
    withRegistry(capacity: 16_384) { registry in
      withProjection(capacity: 16_384) { projection in
        for index in 0..<16_384 {
          projection.apply(
            LifecycleProcessPolicy(
              ioRank: UInt8(index % 61), cpuShare: 1, maxQos: 0, frozen: false),
            process: UInt64(0x200_0000 + index * 37))
        }
        measureKernelOperations {
          for slot in 0..<512 {
            registry.records[slot].state = LifecycleProcessRecord.live
            registry.records[slot].generation = 1
            registry.records[slot].koid = UInt64(0x300_0000 + slot * 17)
            registry.records[slot].process = 1
            XCTAssertTrue(registry.index.insert(slot))
            XCTAssertTrue(
              registry.terminated(LifecycleProcessToken(slot: slot, generation: 1)))
          }
          let drain = registry.drainTerminations(maximum: 512, consumer: &projection)
          XCTAssertEqual(drain.popped, 512)
          XCTAssertFalse(drain.remaining)
        }
      }
    }
  }

  func testRetirementWaitsForMemoryTeardownCompletion() {
    withRegistry(capacity: 4) { registry in
      let slot = 2
      registry.records[slot].state = LifecycleProcessRecord.live
      registry.records[slot].koid = 99
      registry.records[slot].generation = 7
      registry.records[slot].process = 1
      registry.records[slot].hasMap = true
      registry.records[slot].map = 0x9000_0000
      registry.records[slot].memoryReleaseQueued = true
      registry.records[slot].addressIndexState = LifecycleProcessRecord.addressMemorySlot
      registry.memorySlotNodes[slot].map = 42
      XCTAssertTrue(registry.index.insert(slot))
      XCTAssertTrue(registry.memorySlotIndex.insert(slot))
      let token = LifecycleProcessToken(slot: slot, generation: 7)

      XCTAssertTrue(registry.retire(token))
      XCTAssertEqual(registry.records[slot].state, LifecycleProcessRecord.retired)
      XCTAssertEqual(registry.records[slot].generation, 7)
      XCTAssertFalse(registry.memoryTeardownComplete(of: token))
      XCTAssertFalse(registry.retire(token))

      XCTAssertTrue(registry.addressSpaceReleased(slot: 42))
      XCTAssertEqual(registry.records[slot].state, LifecycleProcessRecord.retired)
      XCTAssertEqual(registry.records[slot].generation, 7)
      XCTAssertNil(registry.memorySlotIndex.find(42))
      XCTAssertTrue(registry.memoryTeardownComplete(of: token))

      withProjection(capacity: 1) { projection in
        let drain = registry.drainTerminations(maximum: 1, consumer: &projection)
        XCTAssertEqual(drain.popped, 1)
      }
      XCTAssertEqual(registry.records[slot].state, LifecycleProcessRecord.free)
      XCTAssertEqual(registry.records[slot].generation, 8)
    }
  }

  func testMemoryCompletionBeforeRetirementDoesNotRecycleEarly() {
    withRegistry(capacity: 4) { registry in
      let slot = 1
      registry.records[slot].state = LifecycleProcessRecord.live
      registry.records[slot].koid = 77
      registry.records[slot].generation = 3
      registry.records[slot].process = 1
      registry.records[slot].hasMap = true
      registry.records[slot].memoryReleaseQueued = true
      registry.records[slot].addressIndexState = LifecycleProcessRecord.addressMemorySlot
      registry.memorySlotNodes[slot].map = 19
      XCTAssertTrue(registry.index.insert(slot))
      XCTAssertTrue(registry.memorySlotIndex.insert(slot))
      let token = LifecycleProcessToken(slot: slot, generation: 3)

      XCTAssertTrue(registry.addressSpaceReleased(slot: 19))
      XCTAssertEqual(registry.records[slot].state, LifecycleProcessRecord.live)
      XCTAssertEqual(registry.records[slot].generation, 3)
      XCTAssertFalse(registry.memoryTeardownComplete(of: token))
      XCTAssertFalse(registry.hasMemoryTeardowns())

      XCTAssertTrue(registry.retire(token))
      XCTAssertEqual(registry.records[slot].state, LifecycleProcessRecord.retired)
      XCTAssertEqual(registry.records[slot].generation, 3)
      XCTAssertTrue(registry.memoryTeardownComplete(of: token))
      XCTAssertFalse(registry.hasMemoryTeardowns())

      withProjection(capacity: 1) { projection in
        let drain = registry.drainTerminations(maximum: 1, consumer: &projection)
        XCTAssertEqual(drain.popped, 1)
      }
      XCTAssertEqual(registry.records[slot].state, LifecycleProcessRecord.free)
      XCTAssertEqual(registry.records[slot].generation, 4)
    }
  }

  func testTeardownCompletionBenchmarkWithLargeUnrelatedPopulation() {
    withRegistry(capacity: 16_384) { registry in
      for slot in 0..<16_383 {
        registry.records[slot].state = LifecycleProcessRecord.retired
        registry.records[slot].generation = 1
        registry.records[slot].koid = UInt64(0x80_0000 + slot * 101)
        registry.memorySlotNodes[slot].map = UInt64(slot)
        XCTAssertTrue(registry.index.insert(slot))
        XCTAssertTrue(registry.memorySlotIndex.insert(slot))
      }
      let target = 16_383
      measureKernelOperations {
        for _ in 0..<1_024 {
          registry.records[target].state = LifecycleProcessRecord.retired
          registry.records[target].pressureRetired = true
          registry.records[target].generation = 1
          registry.records[target].koid = 0x90_0000
          registry.records[target].hasMap = true
          registry.records[target].memoryReleaseQueued = true
          registry.records[target].addressIndexState = LifecycleProcessRecord.addressMemorySlot
          registry.memorySlotNodes[target].map = 20_000
          XCTAssertTrue(registry.index.insert(target))
          XCTAssertTrue(registry.memorySlotIndex.insert(target))
          XCTAssertTrue(registry.addressSpaceReleased(slot: 20_000))
        }
      }
    }
  }

  func testKoidLookupBenchmarkWithLargeUnrelatedPopulation() {
    withRegistry(capacity: 16_384) { registry in
      for slot in 0..<16_384 {
        let koid = UInt64(0x40_0000 + slot * 167)
        registry.records[slot].koid = koid
        XCTAssertTrue(registry.index.insert(slot))
      }
      var keys: [UInt64] = []
      for i in 0..<1_024 {
        let slot = (i * 16 + 3) % 16_384
        keys.append(UInt64(0x40_0000 + slot * 167))
      }
      measureKernelOperations {
        var sum = 0
        for key in keys { sum &+= registry.index.find(key) ?? -1 }
        XCTAssertNotEqual(sum, Int.min)
      }
    }
  }
}
