import Synchronization
import TarwinCallKernel
import TarwinGPUDonation
import TarwinGPUKernel
import TarwinGPUMemory
import TarwinMM
import TarwinObject
import TarwinObjectCalls
import TarwinSched
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import TarwinWaitDonation
import XCTest

private struct DeadCopy: UserCopyPrimitive {
  func loadUserByte(from address: UInt64) -> UInt8? { fatalError() }
  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool { fatalError() }
  func loadUserBytes(from address: UInt64, into destination: UnsafeMutableRawBufferPointer) -> Bool {
    fatalError()
  }
  func storeUserBytes(_ source: UnsafeRawBufferPointer, to address: UInt64) -> Bool { fatalError() }
}

private struct DeadWord: PinnedWaitWord {
  var physical: WaitAddress { fatalError() }
  func load() -> UInt64? { fatalError() }
}

/// The scheduler side the test graph sees: every thread exists at the same
/// low class and loans are recorded exactly as `DonationScheduler` receives
/// them.
private final class Ledger: DonationScheduler {
  var classes: [UInt8]
  var lent: [UInt8]

  init(threads: Int, qos: UInt8) {
    classes = Array(repeating: qos, count: threads + 1)
    lent = Array(repeating: 0, count: threads + 1)
  }

  func baseClass(of thread: UInt64) -> UInt8? {
    let qos = classes[Int(thread)]
    return qos == 0 ? nil : qos
  }

  func lend(_ thread: UInt64, class inherited: UInt8?) {
    lent[Int(thread)] = inherited ?? 0
  }
}

private struct FenceSignalRecord {
  var count = 0
  var firstCpu: UInt64 = 0, firstFence: UInt64 = 0, firstValue: UInt64 = 0
  var secondCpu: UInt64 = 0, secondFence: UInt64 = 0, secondValue: UInt64 = 0
}

private func recordFenceSignal(
  _ context: UnsafeMutableRawPointer, _ cpu: UInt64, _ fence: UInt64, _ value: UInt64
) {
  let record = context.assumingMemoryBound(to: FenceSignalRecord.self)
  if record.pointee.count == 0 {
    record.pointee.firstCpu = cpu
    record.pointee.firstFence = fence
    record.pointee.firstValue = value
  } else if record.pointee.count == 1 {
    record.pointee.secondCpu = cpu
    record.pointee.secondFence = fence
    record.pointee.secondValue = value
  }
  record.pointee.count += 1
}

/// The pinned graph, donation table, pin table, memory composition and trace
/// edge a kernel image holds. The machine values are cheap references into
/// this rig, exactly as call-machine values are references into a kernel image.
private final class ServiceRig {
  let harness: Harness
  let graph: WaitDonation
  let fences: FenceDonation
  let scheduler: Ledger
  let signalRecord: UnsafeMutablePointer<FenceSignalRecord>
  let signalTrace: GpuFenceSignalTraceEdge
  private let frees: [() -> Void]

  init() {
    harness = Harness(objects: 4, frames: 16, pins: 4)
    scheduler = Ledger(threads: 8, qos: SchedClass.background)
    var frees: [() -> Void] = []
    func buffer<T: ~Copyable>(_ count: Int, _ make: () -> T) -> UnsafeMutableBufferPointer<T> {
      let memory = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
      for index in 0..<count { (memory.baseAddress! + index).initialize(to: make()) }
      frees.append { memory.deallocate() }
      return memory
    }
    func power(_ count: Int) -> Int {
      var index = 1
      while index < count { index <<= 1 }
      return index
    }
    let graphState = UnsafeMutablePointer<WaitDonationState>.allocate(capacity: 1)
    frees.append { graphState.deallocate() }
    graph = WaitDonation(
      state: graphState, edges: buffer(8) { WaitPropagationSlot() },
      waiterIndex: buffer(power(8)) { -1 }, ownerIndex: buffer(power(8)) { -1 },
      threads: buffer(8) { UInt64(0) })!
    let fenceState = UnsafeMutablePointer<FenceDonationState>.allocate(capacity: 1)
    frees.append { fenceState.deallocate() }
    fences = FenceDonation(
      state: fenceState, entries: buffer(8) { FenceDonationEntry() },
      groups: buffer(4) { FenceDonationGroup() }, workers: buffer(8) { FenceDonationWorker() },
      entryIndex: buffer(power(8)) { -1 }, groupIndex: buffer(power(4)) { -1 },
      workerIndex: buffer(power(8)) { -1 })!
    signalRecord = UnsafeMutablePointer<FenceSignalRecord>.allocate(capacity: 1)
    signalRecord.initialize(to: FenceSignalRecord())
    frees.append { signalRecord.deallocate() }
    signalTrace = GpuFenceSignalTraceEdge(
      context: UnsafeMutableRawPointer(signalRecord), report: recordFenceSignal)
    self.frees = frees
  }

  deinit { for free in frees { free() } }
}

/// The smallest machine needed to exercise the production default witnesses.
/// Every unrelated hook fatal-errors: these tests prove composition, not the
/// rest of the call layer.
private final class ServiceMachine: GpuFenceTraceServiceMachine {
  typealias Copy = DeadCopy
  typealias Word = DeadWord
  typealias GpuFenceScheduler = Ledger

  let rig: ServiceRig
  init(rig: ServiceRig) { self.rig = rig }

  var copy: DeadCopy { DeadCopy() }
  var userRange: Range<UInt64> { 0..<0x8000 }
  var cpu = 0
  var cpuSlot: Int { cpu }
  var threadSlot: Int { 0 }
  var waitPriority: UInt32 { UInt32(SchedClass.background) }

  var gpuFenceDonation: FenceDonation { rig.fences }
  var gpuFenceScheduler: Ledger { rig.scheduler }
  var gpuFenceWordPins: FenceWordPins { rig.harness.pins }
  var gpuFenceWorkerThread: UInt64 { 1 }
  var gpuFenceSignalTrace: GpuFenceSignalTraceEdge { rig.signalTrace }

  func withGpuFenceWaitDonation<R>(_ body: (borrowing WaitDonation) -> R) -> R {
    body(rig.graph)
  }

  func withGpuFenceMemoryComposition<R>(_ body: (borrowing MemoryComposition) -> R) -> R {
    body(rig.harness.memory)
  }

  func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (DeadWord) -> R) -> R? {
    fatalError()
  }
  func critical<R>(_ body: () -> R) -> R { body() }
  func monotonic() -> UInt64 { fatalError() }
  func liveOwner32(encodedWord: UInt32) -> UInt64 { fatalError() }
  func schedule(_ event: AddressChange, deadline: UInt64) { fatalError() }
  func park(_ ticket: SleepTicket) -> WaitEnd { fatalError() }
  func destroy(_ header: UnsafePointer<ObjectHeader>) { fatalError() }
  func objectInfo(
    _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
    bytesAvailable: UInt64
  ) -> ObjectInfoOutcome { fatalError() }
  func lastHandleClosed(koid: UInt64, kind: UInt32) { fatalError() }
  func invalidated(process: UInt64, name: UInt64) { fatalError() }
  func signalsChanged(_ object: UnsafePointer<ObjectHeader>) { fatalError() }
  func kick(process: UnsafeMutablePointer<ProcessCallState>) { fatalError() }
  func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) { fatalError() }
  func exitCurrentThread(code: Int64) { fatalError() }
  func terminated(process: UnsafeMutablePointer<ProcessCallState>) { fatalError() }
  func prepareThread(
    _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadPreparation { fatalError() }
  func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    fatalError()
  }
  func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) { fatalError() }
  func apply(
    _ policy: ThreadPolicy, toThread thread: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadApplyResult { fatalError() }
}

/// The production machine composition joins the two halves a kernel would
/// otherwise have to restate: donation and worker registration from
/// gpu-donation, and word pinning through the real memory manager.
final class FenceMachineServicesTests: XCTestCase {
  func testRegistrationDonationAndRemovalUseTheSharedGraphAndTable() {
    let rig = ServiceRig()
    let machine = ServiceMachine(rig: rig)

    XCTAssertEqual(machine.completionThread(group: 9, register: true), 0)
    XCTAssertEqual(machine.completionThread(group: 10, register: true), 22)
    XCTAssertEqual(rig.scheduler.lent[1], 0)

    machine.donate(fence: 100, group: 9, priority: UInt32(SchedClass.interactive))
    XCTAssertEqual(rig.scheduler.lent[1], SchedClass.interactive)

    XCTAssertTrue(
      rig.graph.begin(
        .mutex, waiter: 1, owner: 2, scheduler: machine.gpuFenceLendingScheduler))
    XCTAssertEqual(rig.scheduler.lent[2], SchedClass.interactive,
      "the fence floor crosses the completion thread's own wait")
    XCTAssertTrue(
      rig.graph.end(.mutex, waiter: 1, owner: 2, scheduler: machine.gpuFenceLendingScheduler))
    XCTAssertEqual(rig.scheduler.lent[2], 0)

    XCTAssertEqual(machine.completionThread(group: 0, register: false), 0)
    XCTAssertEqual(rig.scheduler.lent[1], 0)
    XCTAssertEqual(machine.completionThread(group: 9, register: true), 0)
    XCTAssertEqual(rig.scheduler.lent[1], SchedClass.interactive,
      "the fence floor survived the earlier worker's removal")
  }

  func testWorkerExitAndGroupTeardownWithdrawFloorsThroughTheSharedGraph() {
    let rig = ServiceRig()
    let machine = ServiceMachine(rig: rig)

    XCTAssertEqual(machine.completionThread(group: 9, register: true), 0)
    machine.donate(fence: 100, group: 9, priority: UInt32(SchedClass.interactive))
    XCTAssertEqual(rig.scheduler.lent[1], SchedClass.interactive)

    machine.gpuFenceWorkerExiting(1)
    XCTAssertEqual(rig.scheduler.lent[1], 0)
    XCTAssertEqual(rig.fences.floor(of: 1), 0)
    // Exit cleanup is unconditional: an unregistered or already removed
    // worker is a no-op rather than a termination-time error.
    machine.gpuFenceWorkerExiting(1)
    XCTAssertEqual(rig.scheduler.lent[1], 0)

    XCTAssertEqual(machine.completionThread(group: 9, register: true), 0)
    XCTAssertEqual(rig.scheduler.lent[1], SchedClass.interactive,
      "the fence's unchanged donation is applied to the replacement worker")
    machine.fenceGroupTerminated(group: 9)
    XCTAssertEqual(rig.scheduler.lent[1], 0)
    XCTAssertEqual(rig.fences.floor(of: 1), 0)
    machine.fenceGroupTerminated(group: 9)
    XCTAssertEqual(rig.scheduler.lent[1], 0)
  }

  func testThePinWitnessUsesTheHeaderKoidAndTheRealMemoryComposition() throws {
    let rig = ServiceRig()
    let machine = ServiceMachine(rig: rig)
    let koids = UnsafeMutablePointer<KoidSource>.allocate(capacity: 1)
    koids.initialize(to: KoidSource())
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(
        source: koids.pointee, ownerJob: 1, kind: TarwinKind.memory,
        maximumRights: TarwinRights.defaultCreated | TarwinRights.map)!)
    defer {
      header.deallocate()
      koids.deallocate()
    }

    let object = rig.harness.object(koid: header.pointee.koid)
    XCTAssertTrue(rig.harness.write(object, 8, 41))
    let result = machine.pinFenceWord(memory: UnsafePointer(header), offset: 8)
    guard case .pinned(let word, let pin) = result else { return XCTFail("the machine refused a writable object") }
    XCTAssertEqual(word.pointee.load(ordering: .relaxed), 41)
    word.pointee.store(42, ordering: .relaxed)
    XCTAssertEqual(rig.harness.read(object, 8), 42)
    XCTAssertFalse(rig.harness.memory.destroyObject(object))

    machine.unpinFenceWord(pin)
    XCTAssertTrue(rig.harness.pins.needsDrain)
    XCTAssertEqual(rig.harness.pins.drain(memory: rig.harness.memory), 1)
    XCTAssertTrue(rig.harness.memory.destroyObject(object))
  }

  func testThePinWitnessKeepsTheTablesRefusalExact() throws {
    let rig = ServiceRig()
    let machine = ServiceMachine(rig: rig)
    let koids = UnsafeMutablePointer<KoidSource>.allocate(capacity: 1)
    koids.initialize(to: KoidSource())
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(
        source: koids.pointee, ownerJob: 1, kind: TarwinKind.memory,
        maximumRights: TarwinRights.defaultCreated | TarwinRights.map)!)
    defer {
      header.deallocate()
      koids.deallocate()
    }

    // No Memory object is bound to the header's koid: the call-layer proof
    // must not become memory-manager evidence by itself.
    guard case .refused(let code) = machine.pinFenceWord(memory: UnsafePointer(header), offset: 0)
    else { return XCTFail("an unbound object was pinned") }
    XCTAssertEqual(code, FenceWordPins.invalid)
    XCTAssertEqual(rig.harness.pins.liveCount, 0)
  }

  func testTheTraceWitnessReportsTheExactSuccessfulSignalOnTheCallingCPU() {
    let rig = ServiceRig()
    let machine = ServiceMachine(rig: rig)

    machine.cpu = 2
    machine.fenceSignaled(fence: 77, value: 41)
    machine.cpu = 3
    machine.fenceSignaled(fence: 78, value: 42)

    XCTAssertEqual(rig.signalRecord.pointee.count, 2)
    XCTAssertEqual(rig.signalRecord.pointee.firstCpu, 2)
    XCTAssertEqual(rig.signalRecord.pointee.firstFence, 77)
    XCTAssertEqual(rig.signalRecord.pointee.firstValue, 41)
    XCTAssertEqual(rig.signalRecord.pointee.secondCpu, 3)
    XCTAssertEqual(rig.signalRecord.pointee.secondFence, 78)
    XCTAssertEqual(rig.signalRecord.pointee.secondValue, 42)
  }
}
