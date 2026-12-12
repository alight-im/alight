import KCore
import TarwinCallKernel
import TarwinIPC
import TarwinIoCompletion
import TarwinLaunchKernel
import TarwinMemoryKernel
import TarwinMM
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyscall
import XCTest

@testable import TarwinTaskLifecycle

private struct WorkerPorts: IoPorts {
  mutating func retainPort(_ port: UInt64) -> Bool { false }
  mutating func withLockedPort(_ port: UInt64, _ visit: (inout CompletionPort) -> Void) {}
  mutating func wakePort(_ port: UInt64, count: Int) {}
  mutating func releasePort(_ port: UInt64) {}
}

/// The machine beneath the lifecycle wrapper in worker tests. Every edge is
/// an empty proof obligation except the ones the composition never reaches:
/// the processes here own no threads, no handles and no address space, so the
/// base scheduler, memory and architecture halves have no work to forward.
private struct WorkerBaseMachine: MemoryCallMachine {
  typealias MemoryLock = AdmissionLock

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
  func terminated(process: UnsafeMutablePointer<ProcessCallState>) {}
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
  func entitlements(of process: UnsafeMutablePointer<ProcessCallState>) -> UInt64 { 0 }
  func placementEntropy() -> UInt64? { 0 }
  func acquireFileBacking(_ header: UnsafePointer<ObjectHeader>) -> MemoryFileBacking? { nil }
  func releaseFileBacking(_ backing: MemoryFileBacking) {}
  var translations: NoAddressTranslations { NoAddressTranslations() }
  func addressSpaceReleased(_ storage: AddressSpaceStorage, slot: Int) {}
  func invalidateDeviceTranslations(device: UInt64, pasid: UInt32, base: UInt64, size: UInt64) -> Bool {
    false
  }
}

extension WorkerBaseMachine: LaunchCallMachine {
  func ports() -> WorkerPorts { WorkerPorts() }
  func permitsLaunch(of process: UnsafeMutablePointer<ProcessCallState>) -> Bool { true }
  func launchRequested() {}
}

private struct WorkerRemovalProbe: LifecyclePolicyConsumer {
  var removed: [UInt64] = []
  mutating func apply(_ policy: LifecycleProcessPolicy, process: UInt64) {}
  mutating func remove(process: UInt64) { removed.append(process) }
}

final class LifecycleWorkerTests: XCTestCase {
  /// A footprint violation that still cannot enter job accounting terminates
  /// its process in the violation drain, which runs after the round's
  /// termination drain. The death publication that termination links must
  /// still reach the policy consumer before the worker reports idle: the
  /// end-of-round queue state, not the moment each drain finished, decides
  /// whether another round is needed.
  func testFootprintTerminationPublicationDrainsBeforeIdle() {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 1)
    fixture.withRegistry { registry in
      withUnsafeMutablePointer(to: &registry) { registryPointer in
        let process = fixture.makeProcess()
        var admitted: LifecycleProcessToken?
        switch registryPointer.pointee.admitCreated(process: process, tasks: fixture.tasks, initialMemoryFootprint: 0) {
        case .success(let token): admitted = token
        case .failure(let failure): XCTFail("admission failed: \(failure)")
        }
        guard let token = admitted else { return }

        let machine = LifecycleMachine(
          base: WorkerBaseMachine(), registry: registryPointer, tasks: fixture.tasks)
        let launchFixture = EmptyLaunchSpaceFixture()
        let outer = LifecycleLaunchTerminationMachine(
          lifecycle: machine, launches: launchFixture.launches)

        // No process in this composition owns an address space, so the real
        // memory fixture has no pending teardown. The worker's queue
        // composition under test never reaches the memory manager at all.

        // Publish an external footprint the job ceiling cannot admit. The
        // refusal queues the violation through the real accounting edge.
        let publication = registryPointer.pointee.setExternalFootprint(
          of: token, to: 1 << 30, tasks: fixture.tasks, machine: outer)
        XCTAssertEqual(publication?.jobAccountingApplied, false)

        var worker = LifecycleWorker(
          registry: registryPointer, tasks: fixture.tasks,
          memory: UnsafePointer(fixture.memory), machine: outer)
        var probe = WorkerRemovalProbe()
        let report = worker.runUntilIdle(maximum: 8, maximumRounds: 8, consumer: &probe)

        // The footprint drain terminates the process after the round's
        // termination drain has already run; the death publication it links
        // is exact remaining work and a later round must drain it rather
        // than leaving the dead process's policy published. Building the
        // worker over the complete outer machine also makes this over-limit
        // termination settle launches before lifecycle teardown.
        XCTAssertEqual(probe.removed, [process.pointee.koid])
        XCTAssertEqual(process.pointee.launchTermination.load(ordering: .acquiring), 1)
        XCTAssertFalse(report.hasRemainingWork)
        withExtendedLifetime(launchFixture) {}
      }
    }
  }

  /// A footprint violation is enforcement for level state, not an event that
  /// may kill with an older value. If another publication passes while the
  /// worker's retry is in job accounting, the worker must discard that stale
  /// verdict, leave the process alive and enforce the newest footprint.
  func testSupersededFootprintViolationRetriesCurrentFootprintWithoutJetsam() {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 1)
    fixture.withRegistry { registry in
      withUnsafeMutablePointer(to: &registry) { registryPointer in
        let process = fixture.makeProcess()
        var admitted: LifecycleProcessToken?
        switch registryPointer.pointee.admitCreated(process: process, tasks: fixture.tasks, initialMemoryFootprint: 0) {
        case .success(let token): admitted = token
        case .failure(let failure): XCTFail("admission failed: \(failure)")
        }
        guard let token = admitted else { return }
        let machine = LifecycleMachine(
          base: WorkerBaseMachine(), registry: registryPointer, tasks: fixture.tasks)

        registryPointer.pointee.gate.lock()
        let baselineFootprint = registryPointer.pointee.records[token.slot].footprint
        registryPointer.pointee.gate.unlock()
        let publication = registryPointer.pointee.setExternalFootprint(
          of: token, to: 1 << 30, tasks: fixture.tasks, machine: machine)
        XCTAssertEqual(publication?.jobAccountingApplied, false)

        let superseded = registryPointer.pointee.drainFootprintViolations(
          tasks: fixture.tasks, maximum: 1, machine: machine,
          observingAccounting: {
            registryPointer.pointee.gate.lock()
            registryPointer.pointee.records[token.slot].externalFootprint = 0
            registryPointer.pointee.records[token.slot].footprint = baselineFootprint
            registryPointer.pointee.records[token.slot].footprintPublication &+= 1
            registryPointer.pointee.gate.unlock()
          })
        XCTAssertEqual(superseded.popped, 1)
        XCTAssertEqual(superseded.superseded, 1)
        XCTAssertEqual(superseded.terminationRequested, 0)
        XCTAssertTrue(superseded.remaining)

        registryPointer.pointee.gate.lock()
        XCTAssertEqual(registryPointer.pointee.records[token.slot].state, LifecycleProcessRecord.live)
        registryPointer.pointee.gate.unlock()

        let current = registryPointer.pointee.drainFootprintViolations(
          tasks: fixture.tasks, maximum: 1, machine: machine, observingAccounting: nil)
        XCTAssertEqual(current.popped, 1)
        XCTAssertEqual(current.resolved, 1)
        XCTAssertEqual(current.terminationRequested, 0)
        XCTAssertFalse(current.remaining)
        registryPointer.pointee.gate.lock()
        XCTAssertEqual(registryPointer.pointee.records[token.slot].state, LifecycleProcessRecord.live)
        registryPointer.pointee.gate.unlock()
      }
    }
  }

  /// A successfully queued address-space teardown is not in the retry chain,
  /// yet it is still lifecycle-owned memory until the completion edge. The
  /// worker must not call the round idle merely because every drain chain is
  /// empty while that memory remains owned by the dead generation.
  func testQueuedMemoryTeardownKeepsWorkerBusyUntilCompletion() {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 1)
    fixture.withRegistry { registry in
      withUnsafeMutablePointer(to: &registry) { registryPointer in
        let process = fixture.makeProcess()
        var admitted: LifecycleProcessToken?
        switch registryPointer.pointee.admitCreated(process: process, tasks: fixture.tasks, initialMemoryFootprint: 0) {
        case .success(let token): admitted = token
        case .failure(let failure): XCTFail("admission failed: \(failure)")
        }
        guard let token = admitted else { return }

        // Give the exact generation a queued teardown completion key, then
        // retire it. The memory manager itself is outside this worker test;
        // the completion injection below is the same registry edge it uses.
        registryPointer.pointee.records[token.slot].hasMap = true
        registryPointer.pointee.records[token.slot].map = 0x9100_0000
        registryPointer.pointee.records[token.slot].memoryReleaseQueued = true
        registryPointer.pointee.records[token.slot].addressIndexState = LifecycleProcessRecord.addressMemorySlot
        registryPointer.pointee.memorySlotNodes[token.slot].map = 42
        XCTAssertTrue(registryPointer.pointee.memorySlotIndex.insert(token.slot))
        XCTAssertTrue(registryPointer.pointee.retire(token))

        let machine = LifecycleMachine(
          base: WorkerBaseMachine(), registry: registryPointer, tasks: fixture.tasks)
        var worker = LifecycleWorker(
          registry: registryPointer, tasks: fixture.tasks,
          memory: UnsafePointer(fixture.memory), machine: machine)
        var probe = WorkerRemovalProbe()
        let pending = worker.run(maximum: 8, consumer: &probe)

        XCTAssertEqual(probe.removed, [process.pointee.koid])
        XCTAssertFalse(pending.terminations.remaining)
        XCTAssertFalse(pending.memoryReleaseRetries.remaining)
        XCTAssertTrue(pending.memoryTeardownsRemaining)
        XCTAssertTrue(pending.hasRemainingWork)

        XCTAssertTrue(registryPointer.pointee.addressSpaceReleased(slot: 42))
        let complete = worker.run(maximum: 8, consumer: &probe)
        XCTAssertFalse(complete.memoryTeardownsRemaining)
        XCTAssertFalse(complete.hasRemainingWork)
      }
    }
  }
}
