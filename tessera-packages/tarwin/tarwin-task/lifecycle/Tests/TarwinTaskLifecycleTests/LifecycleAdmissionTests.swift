import KCore
import TarwinCallKernel
import TarwinMemoryKernel
import TarwinMM
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import XCTest

@testable import TarwinTaskLifecycle

struct AdmissionLock: KernelSleepLockBackend {
  func currentOwnerToken() -> UInt32? { 1 }
  func ownerCanSpin(_ ownerToken: UInt32) -> Bool { false }
  func spinPause() {}
  func wait32(wordAddress: UInt, expected: UInt32, ownerToken: UInt32) -> Bool { true }
  func wait64(wordAddress: UInt, expected: UInt64) -> Bool { true }
  func wake(wordAddress: UInt, count: UInt32) -> UInt32 { 0 }
}

struct AdmissionCopy: UserCopyPrimitive {
  func loadUserByte(from address: UInt64) -> UInt8? { nil }
  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool { false }
}

struct AdmissionWaitWord: PinnedWaitWord {
  var physical: WaitAddress { WaitAddress(frame: 0, offset: 0) }
  func load() -> UInt64? { nil }
}

final class AdmissionEpochProbe {
  let space: UnsafePointer<KernelObjectSpace>
  var finishInsideTerminated: Bool?
  private var ticket: UInt64?

  init(space: UnsafePointer<KernelObjectSpace>) {
    self.space = space
  }

  func probe() {
    guard let ticket = unsafe space.pointee.reclaimer.domain.beginGracePeriod() else { return }
    self.ticket = ticket
    finishInsideTerminated = unsafe space.pointee.reclaimer.domain.finishGracePeriod(ticket)
  }

  func finishAfterTermination() -> Bool? {
    guard let ticket else { return nil }
    return unsafe space.pointee.reclaimer.domain.finishGracePeriod(ticket)
  }
}

/// A CallMachine sufficient for process construction. None of its event edges
/// runs in these admissions; construction only needs the generic machine type.
private struct AdmissionMachine: CallMachine {
  let epochProbe: AdmissionEpochProbe?

  init(epochProbe: AdmissionEpochProbe? = nil) {
    self.epochProbe = epochProbe
  }
  var copy: AdmissionCopy { AdmissionCopy() }
  var userRange: Range<UInt64> { 0x1000..<0x1_0000_0000 }
  var cpuSlot: Int { 0 }
  var threadSlot: Int { 0 }

  func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (AdmissionWaitWord) -> R) -> R? {
    nil
  }
  func critical<R>(_ body: () -> R) -> R { body() }
  func monotonic() -> UInt64 { 0 }
  func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
  func schedule(_ event: AddressChange, deadline: UInt64) {}
  func park(_ ticket: SleepTicket) -> WaitEnd { .cancelled }
  func destroy(_ header: UnsafePointer<ObjectHeader>) {}
  func objectInfo(
    _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
    bytesAvailable: UInt64
  ) -> ObjectInfoOutcome { .unsupported }
  func lastHandleClosed(koid: UInt64, kind: UInt32) {}
  func invalidated(process: UInt64, name: UInt64) {}
  func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {}
  func kick(process: UnsafeMutablePointer<ProcessCallState>) {}
  func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
  func exitCurrentThread(code: Int64) {}
  func terminated(process: UnsafeMutablePointer<ProcessCallState>) { epochProbe?.probe() }
  func prepareThread(
    _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadPreparation { .invalidArgument }
  func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
  func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
  func apply(
    _ policy: ThreadPolicy, toThread thread: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadApplyResult { .unsupported }
}

/// Minimal pinned kernel task/object storage over which a real task space
/// creates real process objects. The memory worker is real but deliberately
/// small: one object, one frame and one address-space slot are enough for
/// lifecycle accounting because these processes have no initial mappings.
/// Keeping the fixture narrow is what lets the test measure the lifecycle/job
/// accounting edge rather than unrelated memory-manager work.
final class AdmissionFixture {
  let koids: UnsafeMutablePointer<KoidSource>
  let objectSpace: UnsafeMutablePointer<KernelObjectSpace>
  let tasks: UnsafeMutablePointer<KernelTaskSpace>
  let memory: UnsafeMutablePointer<KernelMemorySpace<AdmissionLock>>
  let pressure: UnsafeMutablePointer<KernelMemoryPressure<AdmissionLock>>
  private var allocations: [UnsafeMutableRawPointer] = []

  private func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    allocations.append(UnsafeMutableRawPointer(buffer.baseAddress!))
    return buffer
  }

  private func pin<T: ~Copyable>(_ type: T.Type) -> UnsafeMutablePointer<T> {
    let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
    allocations.append(UnsafeMutableRawPointer(pointer))
    return pointer
  }

  init(footprintLimit: UInt64, pressureCapacity: Int, processCapacity: Int = 4) {
    let koidPointer = UnsafeMutablePointer<KoidSource>.allocate(capacity: 1)
    let objectPointer = UnsafeMutablePointer<KernelObjectSpace>.allocate(capacity: 1)
    let taskPointer = UnsafeMutablePointer<KernelTaskSpace>.allocate(capacity: 1)
    let memoryPointer = UnsafeMutablePointer<KernelMemorySpace<AdmissionLock>>.allocate(capacity: 1)
    let pressurePointer = UnsafeMutablePointer<KernelMemoryPressure<AdmissionLock>>.allocate(capacity: 1)
    koids = koidPointer
    objectSpace = objectPointer
    tasks = taskPointer
    memory = memoryPointer
    pressure = pressurePointer
    allocations.append(contentsOf: [
      UnsafeMutableRawPointer(koidPointer), UnsafeMutableRawPointer(objectPointer),
      UnsafeMutableRawPointer(taskPointer), UnsafeMutableRawPointer(memoryPointer),
      UnsafeMutableRawPointer(pressurePointer),
    ])
    koids.initialize(to: KoidSource())

    func queue() -> UnsafePointer<AddressQueue> {
      let buckets = slab(AddressBucket.self, 1)
      buckets.initializeElement(at: 0, to: AddressBucket())
      let sleepers = slab(AddressSleeper.self, 1)
      sleepers.initializeElement(at: 0, to: AddressSleeper())
      let queue = UnsafeMutablePointer<AddressQueue>.allocate(capacity: 1)
      allocations.append(UnsafeMutableRawPointer(queue))
      queue.initialize(to: AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096)!)
      return UnsafePointer(queue)
    }

    let readers = slab(EpochReaderSlot.self, 1)
    readers.initializeElement(at: 0, to: EpochReaderSlot())
    objectSpace.initialize(
      to: KernelObjectSpace(
        koids: UnsafePointer(koids), readers: readers,
        addressWaits: queue(), objectWaits: queue(),
        eventSlots: slab(EventSlot.self, 1), eventHeaders: slab(ObjectHeader.self, 2),
        eventRecords: slab(EventEndpoints.self, 1), eventIndex: slab(Int.self, 1),
        waitPins: slab(WaitPin.self, 1), pinIndex: slab(Int.self, 1))!)

    let rootLimits = JobLimits(
      processes: 16, threadsPerProcess: 8, handlesPerProcess: 16,
      footprint: footprintLimit, cpuShare: 100, maxQos: 5, jetsamBand: 6,
      ioRank: 0, entitlements: .max, denials: 0, killOnClose: false)
    let nodes = slab(JobNode.self, 2)
    nodes.initialize(repeating: JobNode())
    let members = slab(JobMember.self, processCapacity)
    members.initialize(repeating: JobMember())
    tasks.initialize(
      to: KernelTaskSpace(
        space: UnsafePointer(objectSpace), rootLimits: rootLimits,
        jobNodes: nodes, jobMembers: members,
        jobSlots: slab(JobSlot.self, 2), jobHeaders: slab(ObjectHeader.self, 2),
        jobOfNode: slab(Int.self, 2), processSlots: slab(ProcessSlot.self, processCapacity),
        processHeaders: slab(ObjectHeader.self, processCapacity),
        processStates: slab(ProcessCallState.self, processCapacity),
        processOfMember: slab(Int.self, processCapacity))!)
    objectSpace.pointee.bind(tasks: tasks)

    let objectRecords = slab(MemoryObjectRecord.self, 1)
    objectRecords.initialize(repeating: MemoryObjectRecord())
    let entryRecords = slab(MemoryObjectPage.self, 1)
    entryRecords.initialize(repeating: MemoryObjectPage())
    let pageRecords = slab(MemoryPageSlot.self, 1)
    pageRecords.initialize(repeating: MemoryPageSlot())
    let memoryBytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    allocations.append(memoryBytes.baseAddress!)
    memoryBytes.initializeMemory(as: UInt8.self, repeating: 0)
    let memoryIndex = pin(MemoryObjectSpaceIndex.self)
    memoryIndex.initialize(to: MemoryObjectSpaceIndex())
    guard let memoryObjects = MemoryObjectSpace(
      objects: objectRecords, entries: entryRecords, pages: pageRecords,
      bytes: memoryBytes, index: memoryIndex,
      pageCapacity: 1, pageSize: 4096)
    else { preconditionFailure("minimal memory object space must be valid") }
    let bindings = slab(MemoryComposition.Binding.self, 1)
    bindings.initialize(repeating: MemoryComposition.Binding())
    let internalObjects = slab(MemoryComposition.InternalObject.self, 1)
    internalObjects.initialize(repeating: MemoryComposition.InternalObject())
    let composition = pin(MemoryComposition.self)
    composition.initialize(
      to: MemoryComposition(
        objects: consume memoryObjects, bindings: bindings,
        internalObjects: internalObjects))
    let deviceBindings = slab(SharedVirtualBinding.self, 1)
    deviceBindings.initialize(repeating: SharedVirtualBinding())
    let deviceBindingIndex = pin(SharedVirtualAddressingIndex.self)
    deviceBindingIndex.initialize(to: SharedVirtualAddressingIndex())
    memory.initialize(
      to: KernelMemorySpace(
        objects: UnsafePointer(objectSpace), koids: UnsafePointer(koids),
        composition: composition, architecture: .aarch64, userBits: 47,
        backend: AdmissionLock(),
        records: slab(MemoryHeaderRecord.self, 1),
        headers: slab(ObjectHeader.self, 1),
        spaceRecords: slab(AddressSpaceRecord.self, 1),
        spaces: slab(UserAddressSpace.self, 1),
        shares: slab(ObjectMappingRecord.self, 1),
        pairHeads: slab(Int.self, 1), objectHeads: slab(Int.self, 1),
        deviceBindings: deviceBindings,
        deviceBindingIndex: deviceBindingIndex)!)

    let victimSlots = slab(PressureVictimSlot.self, pressureCapacity)
    victimSlots.initialize(repeating: PressureVictimSlot())
    let events = slab(JetsamEvent.self, 1)
    events.initialize(repeating: JetsamEvent())
    let state = pin(KernelMemoryPressureState.self)
    state.initialize(
      to: KernelMemoryPressureState(
        thresholds: MemoryPressureThresholds(warning: 1 << 20, critical: 512 << 10, relief: 1)!,
        victimSlots: victimSlots, events: events))
    let records = slab(PressureProcessRecord.self, pressureCapacity)
    pressure.initialize(
      to: KernelMemoryPressure(
        memory: memory, state: state, records: records, device: .server,
        coldThreshold: 1, backend: AdmissionLock())!)
  }

  deinit {
    for allocation in allocations { allocation.deallocate() }
  }

  func makeProcess(
    threadCapacity: Int = 1, handleCapacity: Int = 1
  ) -> UnsafeMutablePointer<ProcessCallState> {
    let threads = slab(ThreadSlot.self, threadCapacity)
    threads.initialize(repeating: ThreadSlot())
    let cells = slab(HandleCell.self, handleCapacity)
    return tasks.pointee.createProcess(
      in: tasks.pointee.rootJob, threads: threads, cells: cells, salt: 3,
      machine: AdmissionMachine())!
  }

  func withRegistry<Result>(
    capacity: Int = 4, _ body: (inout TaskLifecycleRegistry<AdmissionLock>) throws -> Result
  ) rethrows -> Result {
    let records = slab(LifecycleProcessRecord.self, capacity)
    records.initialize(repeating: LifecycleProcessRecord())
    let addressNodes = slab(LifecycleAddressNode.self, capacity)
    addressNodes.initialize(repeating: LifecycleAddressNode())
    let memorySlotNodes = slab(LifecycleAddressNode.self, capacity)
    memorySlotNodes.initialize(repeating: LifecycleAddressNode())
    var registry = TaskLifecycleRegistry(
      memory: memory, pressure: pressure, records: records,
      addressNodes: addressNodes, memorySlotNodes: memorySlotNodes,
      backend: AdmissionLock())!
    return try body(&registry)
  }
}

private var lifecycleRecordCharge: UInt64 {
  UInt64(
    MemoryLayout<LifecycleProcessRecord>.stride
      + 2 * MemoryLayout<LifecycleAddressNode>.stride)
}

private var pressureRecordCharge: UInt64 {
  UInt64(MemoryLayout<PressureProcessRecord>.stride + MemoryLayout<PressureVictimSlot>.stride)
}

private var policyProjectionCharge: UInt64 {
  UInt64(MemoryLayout<LifecyclePolicyProjectionRecord>.stride)
}

private var taskProcessCharge: UInt64 {
  UInt64(
    MemoryLayout<ObjectHeader>.stride + MemoryLayout<ProcessSlot>.stride
      + MemoryLayout<ProcessCallState>.stride + MemoryLayout<Int>.stride)
}

private var processRegistrationCharge: UInt64 {
  lifecycleRecordCharge + pressureRecordCharge + policyProjectionCharge + taskProcessCharge
}

private func backingStorageCharge(threadCapacity: Int, handleCapacity: Int) -> UInt64 {
  UInt64(threadCapacity * MemoryLayout<ThreadSlot>.stride)
    + UInt64(handleCapacity * MemoryLayout<HandleCell>.stride)
}

private var unitBackingStorageCharge: UInt64 {
  backingStorageCharge(threadCapacity: 1, handleCapacity: 1)
}

private var memberRegistryCharge: UInt64 {
  UInt64(MemoryLayout<JobMember>.stride)
}

private func lifecycleCharge(image memory: UInt64) -> UInt64 {
  memory + processRegistrationCharge + unitBackingStorageCharge
}

final class LifecycleAdmissionTests: XCTestCase {
  func testInitialImageFootprintConsumesTheJobCeilingAtAdmission() {
    let lifecycle = lifecycleCharge(image: 4_000)
    let member = memberRegistryCharge
    // Two admitted processes exactly fill the ceiling; the third may occupy
    // its member slot and fixed creation backing but cannot then admit image
    // plus lifecycle memory.
    let fixture = AdmissionFixture(
      footprintLimit: 2 * (member + lifecycle) + member + taskProcessCharge
        + unitBackingStorageCharge,
      pressureCapacity: 4)
    fixture.withRegistry { registry in
      let first = fixture.makeProcess()
      switch registry.admitCreated(process: first, tasks: fixture.tasks, initialMemoryFootprint: 4_000) {
      case .success: break
      case .failure(let failure): XCTFail("first admission failed: \(failure)")
      }
      let second = fixture.makeProcess()
      switch registry.admitCreated(process: second, tasks: fixture.tasks, initialMemoryFootprint: 4_000) {
      case .success: break
      case .failure(let failure): XCTFail("second admission failed: \(failure)")
      }
      let third = fixture.makeProcess()
      switch registry.admitCreated(process: third, tasks: fixture.tasks, initialMemoryFootprint: 4_000) {
      case .success:
        XCTFail("memory beyond the job ceiling was admitted")
      case .failure(let failure):
        XCTAssertEqual(failure, .jobMemoryLimit)
      }
    }
  }

  func testDuplicateAdmissionKeepsTheLiveProcessCharge() {
    let lifecycle = lifecycleCharge(image: 6_000)
    let member = memberRegistryCharge
    // After the first admission there is room for a second process's member
    // slot and fixed creation backing, but not for its image and lifecycle
    // registration as well.
    let fixture = AdmissionFixture(
      footprintLimit: member + lifecycle + member + taskProcessCharge
        + unitBackingStorageCharge,
      pressureCapacity: 3)
    fixture.withRegistry { registry in
      let first = fixture.makeProcess()
      switch registry.admitCreated(process: first, tasks: fixture.tasks, initialMemoryFootprint: 6_000) {
      case .success: break
      case .failure(let failure): XCTFail("first admission failed: \(failure)")
      }

      switch registry.admitCreated(process: first, tasks: fixture.tasks, initialMemoryFootprint: 6_000) {
      case .success:
        XCTFail("a duplicate lifecycle admission succeeded")
      case .failure(let failure):
        XCTAssertEqual(failure, .duplicate)
      }

      // The failed duplicate must not roll back the live process's charge:
      // with it intact, a second 6000-byte image and registration cannot fit
      // beneath the ceiling even though its member slot can.
      let second = fixture.makeProcess()
      switch registry.admitCreated(process: second, tasks: fixture.tasks, initialMemoryFootprint: 6_000) {
      case .success:
        XCTFail("memory beyond the job ceiling was admitted")
      case .failure(let failure):
        XCTAssertEqual(failure, .jobMemoryLimit)
      }
    }
  }

  func testRefusedLifecycleAdmissionRollsBackTheInitialJobCharge() {
    let lifecycle = lifecycleCharge(image: 4_000)
    let member = memberRegistryCharge
    // Correct rollback leaves the first process's image/lifecycle charge,
    // two member slots and the second process's fixed creation backing
    // committed, so the third image/lifecycle charge exactly fits before
    // pressure refuses. Without rollback the third charge cannot fit and the
    // failure is jobMemoryLimit instead.
    let fixture = AdmissionFixture(
      footprintLimit: 3 * member + 2 * lifecycle + taskProcessCharge
        + unitBackingStorageCharge,
      pressureCapacity: 1)
    fixture.withRegistry { registry in
      let first = fixture.makeProcess()
      switch registry.admitCreated(process: first, tasks: fixture.tasks, initialMemoryFootprint: 4_000) {
      case .success: break
      case .failure(let failure): XCTFail("first admission failed: \(failure)")
      }

      // The only pressure record is occupied, so lifecycle admission fails
      // after the initial job-memory charge has been proved admissible. Its
      // rollback, not pressure capacity, decides which failure the next
      // process meets.
      let second = fixture.makeProcess()
      switch registry.admitCreated(process: second, tasks: fixture.tasks, initialMemoryFootprint: 4_000) {
      case .success:
        XCTFail("admission unexpectedly succeeded with no pressure record")
      case .failure(let failure):
        XCTAssertEqual(failure, .pressureFull)
      }

      let third = fixture.makeProcess()
      switch registry.admitCreated(process: third, tasks: fixture.tasks, initialMemoryFootprint: 4_000) {
      case .success:
        XCTFail("admission unexpectedly succeeded with no pressure record")
      case .failure(let failure):
        XCTAssertEqual(failure, .pressureFull, "a rolled-back charge still consumes the ceiling")
      }
    }
  }

  func testLifecycleRegistrationStorageIsPartOfPublishedFootprint() {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    fixture.withRegistry { registry in
      let process = fixture.makeProcess(threadCapacity: 3, handleCapacity: 5)
      let backing = backingStorageCharge(threadCapacity: 3, handleCapacity: 5)
      XCTAssertEqual(process.pointee.member.fixedFootprint, backing + taskProcessCharge)
      switch registry.admitCreated(process: process, tasks: fixture.tasks, initialMemoryFootprint: 0) {
      case .success(let token):
        let application = registry.setExternalFootprint(
          of: token, to: 0, tasks: fixture.tasks, machine: AdmissionMachine())
        let expected = processRegistrationCharge + backing
        XCTAssertEqual(application?.memoryBytes, 0)
        XCTAssertEqual(application?.externalBytes, 0)
        XCTAssertEqual(application?.totalBytes, expected)
        XCTAssertEqual(application?.pressureApplied, true)
        XCTAssertEqual(application?.jobAccountingApplied, true)
        let pressureToken = registry.records[token.slot].pressure
        XCTAssertNotNil(pressureToken)
        if let pressureToken {
          XCTAssertEqual(fixture.pressure.pointee.stated(pressureToken)?.bytes, expected)
        }
      case .failure(let failure):
        XCTFail("zero-image admission failed: \(failure)")
      }
    }
  }

  func testMemoryFootprintAccountingRunsInsideTheObjectReadEpoch() {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 1)
    fixture.withRegistry { registry in
      let process = fixture.makeProcess()
      guard let standing = fixture.tasks.pointee.standing(of: process) else {
        XCTFail("the created process has no standing")
        return
      }
      let map: UInt64 = 0x5a000
      var admitted: LifecycleProcessToken?
      switch registry.admit(
        koid: process.pointee.koid, process: process, map: map, standing: standing,
        memoryFootprint: 0, backingFootprint: process.pointee.member.fixedFootprint)
      {
      case .success(let token): admitted = token
      case .failure(let failure): XCTFail("admission failed: \(failure)")
      }
      guard admitted != nil else { return }

      let space = UnsafePointer(fixture.objectSpace)
      var ticket: UInt64?
      var finishInsideAccounting: Bool?
      let application = registry.memoryFootprintChanged(
        slot: 7, addressSpace: map, bytes: 128, tasks: fixture.tasks,
        machine: AdmissionMachine(),
        observingAccounting: {
          guard let started = space.pointee.reclaimer.domain.beginGracePeriod() else { return }
          ticket = started
          finishInsideAccounting = space.pointee.reclaimer.domain.finishGracePeriod(started)
        })

      XCTAssertEqual(application?.memorySlotMatched, true)
      XCTAssertEqual(application?.jobAccountingApplied, true)
      XCTAssertEqual(finishInsideAccounting, false)
      if let ticket {
        XCTAssertTrue(space.pointee.reclaimer.domain.finishGracePeriod(ticket))
      } else {
        XCTFail("the accounting probe did not start a grace period")
      }
    }
  }

  func testExternalFootprintAccountingRunsInsideTheObjectReadEpoch() {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 1)
    fixture.withRegistry { registry in
      let process = fixture.makeProcess()
      var admitted: LifecycleProcessToken?
      switch registry.admitCreated(process: process, tasks: fixture.tasks, initialMemoryFootprint: 0) {
      case .success(let token): admitted = token
      case .failure(let failure): XCTFail("admission failed: \(failure)")
      }
      guard let token = admitted else { return }

      let space = UnsafePointer(fixture.objectSpace)
      var ticket: UInt64?
      var finishInsideAccounting: Bool?
      let application = registry.setExternalFootprint(
        of: token, to: 128, tasks: fixture.tasks, machine: AdmissionMachine(),
        observingAccounting: {
          guard let started = space.pointee.reclaimer.domain.beginGracePeriod() else { return }
          ticket = started
          finishInsideAccounting = space.pointee.reclaimer.domain.finishGracePeriod(started)
        })

      XCTAssertEqual(application?.jobAccountingApplied, true)
      XCTAssertEqual(finishInsideAccounting, false)
      if let ticket {
        XCTAssertTrue(space.pointee.reclaimer.domain.finishGracePeriod(ticket))
      } else {
        XCTFail("the accounting probe did not start a grace period")
      }
    }
  }

  func testMemoryTerminationRunsInsideTheObjectReadEpoch() {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 1)
    fixture.withRegistry { registry in
      let process = fixture.makeProcess()
      switch registry.admitCreated(process: process, tasks: fixture.tasks, initialMemoryFootprint: 0) {
      case .success: break
      case .failure(let failure): XCTFail("admission failed: \(failure)")
      }
      let probe = AdmissionEpochProbe(space: UnsafePointer(fixture.objectSpace))
      let machine = AdmissionMachine(epochProbe: probe)
      XCTAssertTrue(
        registry.terminateForMemory(
          process.pointee.koid, reason: .memoryPressure, tasks: fixture.tasks, machine: machine))

      // `terminated` runs before the task space drops its kernel reference.
      // Starting and finishing a grace period there can complete only when no
      // reader is active; failure is the exact evidence that lookup plus
      // attribution are still inside the epoch that blocks process-slot reuse.
      XCTAssertEqual(probe.finishInsideTerminated, false)
      XCTAssertEqual(probe.finishAfterTermination(), true)
    }
  }

  func testJobKillTerminationRunsInsideTheObjectReadEpoch() {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 1)
    fixture.withRegistry { registry in
      let process = fixture.makeProcess()
      var admitted: LifecycleProcessToken?
      switch registry.admitCreated(process: process, tasks: fixture.tasks, initialMemoryFootprint: 0) {
      case .success(let token): admitted = token
      case .failure(let failure): XCTFail("admission failed: \(failure)")
      }
      guard let token = admitted else { return }
      let probe = AdmissionEpochProbe(space: UnsafePointer(fixture.objectSpace))
      let machine = AdmissionMachine(epochProbe: probe)
      let application = LifecycleStandingApplication(
        process: process.pointee.koid, previous: nil,
        current: ProcessStanding(
          gate: .terminate, jetsamBand: 0, ioRank: 0, cpuShare: 0, maxQos: 0, footprint: 0),
        memoryMarkApplied: false, pressureBandApplied: false)
      XCTAssertTrue(
        registry.terminateForTerminalStanding(
          application, token: token, tasks: fixture.tasks, machine: machine))

      // As with the jetsam claimant, `terminated` runs before the task space
      // drops its kernel reference: a grace period that cannot finish there
      // is the exact evidence that the job-kill claimant's lookup plus
      // attribution are inside the epoch that blocks process-slot reuse.
      XCTAssertEqual(probe.finishInsideTerminated, false)
      XCTAssertEqual(probe.finishAfterTermination(), true)
    }
  }

  func testDeferredProcessAccessRunsInsideObjectReadEpoch() {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 1)
    fixture.withRegistry { registry in
      let process = fixture.makeProcess()
      var admitted: LifecycleProcessToken?
      switch registry.admitCreated(process: process, tasks: fixture.tasks, initialMemoryFootprint: 0) {
      case .success(let token): admitted = token
      case .failure(let failure): XCTFail("admission failed: \(failure)")
      }
      guard let token = admitted else { return }

      let space = UnsafePointer(fixture.objectSpace)
      var ticket: UInt64?
      var finishInsideAccess: Bool?
      var bodyRan = false
      let accessed: Bool? = registry.withLiveProcessInEpoch(
        token: token, process: process, tasks: fixture.tasks, machine: AdmissionMachine()
      ) { processInEpoch in
        bodyRan = true
        guard processInEpoch == process, let started = space.pointee.reclaimer.domain.beginGracePeriod() else { return false }
        ticket = started
        finishInsideAccess = space.pointee.reclaimer.domain.finishGracePeriod(started)
        return true
      }

      XCTAssertTrue(bodyRan)
      XCTAssertEqual(accessed, true)
      XCTAssertEqual(finishInsideAccess, false)
      if let ticket {
        XCTAssertTrue(space.pointee.reclaimer.domain.finishGracePeriod(ticket))
      } else {
        XCTFail("the epoch probe did not start a grace period")
      }
    }
  }

  func testDeferredProcessAccessRejectsARetiredGeneration() {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 1)
    fixture.withRegistry { registry in
      let process = fixture.makeProcess()
      var admitted: LifecycleProcessToken?
      switch registry.admitCreated(process: process, tasks: fixture.tasks, initialMemoryFootprint: 0) {
      case .success(let token): admitted = token
      case .failure(let failure): XCTFail("admission failed: \(failure)")
      }
      guard let token = admitted else { return }
      XCTAssertTrue(registry.retire(token))

      var bodyRan = false
      let accessed: Bool? = registry.withLiveProcessInEpoch(
        token: token, process: process, tasks: fixture.tasks, machine: AdmissionMachine()
      ) { _ in
        bodyRan = true
        return true
      }
      XCTAssertNil(accessed)
      XCTAssertFalse(bodyRan)
    }
  }
}
