import TarwinBlockQos
import TarwinBlockQosKernel
import TarwinCallKernel
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import XCTest

private struct ConsumerCopy: UserCopyPrimitive {
  func loadUserByte(from address: UInt64) -> UInt8? { nil }
  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool { false }
}

private struct ConsumerWaitWord: PinnedWaitWord {
  var physical: WaitAddress { WaitAddress(frame: 0, offset: 0) }
  func load() -> UInt64? { nil }
}

/// A CallMachine sufficient for process construction. None of its event
/// edges runs in these admissions: construction only needs the generic
/// machine type, and the standing consumer under test takes no machine.
private struct ConsumerMachine: CallMachine {
  var copy: ConsumerCopy { ConsumerCopy() }
  var userRange: Range<UInt64> { 0x1000..<0x1_0000_0000 }
  var cpuSlot: Int { 0 }
  var threadSlot: Int { 0 }

  func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (ConsumerWaitWord) -> R) -> R? {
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
}

/// Minimal pinned kernel object/task storage over which a real task space
/// creates real process objects, so the lifecycle-kick consumer reads its
/// standing from the production job tree rather than a test double.
private final class ConsumerFixture {
  let koids: UnsafeMutablePointer<KoidSource>
  let objectSpace: UnsafeMutablePointer<KernelObjectSpace>
  let tasks: UnsafeMutablePointer<KernelTaskSpace>
  private var allocations: [UnsafeMutableRawPointer] = []

  private func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    allocations.append(UnsafeMutableRawPointer(buffer.baseAddress!))
    return buffer
  }

  init(ioRank: UInt8, processCapacity: Int = 4) {
    let koidPointer = UnsafeMutablePointer<KoidSource>.allocate(capacity: 1)
    let objectPointer = UnsafeMutablePointer<KernelObjectSpace>.allocate(capacity: 1)
    let taskPointer = UnsafeMutablePointer<KernelTaskSpace>.allocate(capacity: 1)
    koids = koidPointer
    objectSpace = objectPointer
    tasks = taskPointer
    allocations.append(contentsOf: [
      UnsafeMutableRawPointer(koidPointer), UnsafeMutableRawPointer(objectPointer),
      UnsafeMutableRawPointer(taskPointer),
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
      footprint: .max, cpuShare: 100, maxQos: 5, jetsamBand: 6,
      ioRank: ioRank, entitlements: .max, denials: 0, killOnClose: false)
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
  }

  deinit {
    for allocation in allocations { allocation.deallocate() }
  }

  func makeProcess() -> UnsafeMutablePointer<ProcessCallState>? {
    let threads = slab(ThreadSlot.self, 1)
    threads.initialize(repeating: ThreadSlot())
    let cells = slab(HandleCell.self, 1)
    return tasks.pointee.createProcess(
      in: tasks.pointee.rootJob, threads: threads, cells: cells, salt: 3,
      machine: ConsumerMachine())
  }
}

private struct ConsumerExecutionContext: BlockQosExecutionContext {
  var report: BlockQosExecutionReport?

  mutating func executionReport() -> BlockQosExecutionReport? { report }
}

private final class ConsumerCeilingStorage {
  let slots: UnsafeMutableBufferPointer<BlockQosCeilingSlot>
  let buckets: UnsafeMutableBufferPointer<Int32>

  init(capacity: Int) {
    slots = .allocate(capacity: capacity)
    for index in slots.indices {
      unsafe slots.baseAddress!.advanced(by: index).initialize(to: BlockQosCeilingSlot())
    }
    buckets = .allocate(capacity: capacity)
    buckets.initialize(repeating: -1)
  }

  deinit {
    slots.deinitialize()
    slots.deallocate()
    buckets.deinitialize()
    buckets.deallocate()
  }
}

final class StandingConsumerTests: XCTestCase {
  /// The lifecycle-kick consumer is the production path a queued
  /// `CallMachine.kick` runs: it rereads the process's standing from the
  /// live task space outside the job-tree lock and publishes exactly that
  /// ceiling. If it invented a default or read a stale rank, mediated
  /// client work would be stamped against a ceiling the job tree never
  /// published.
  func testStandingConsumerPublishesTheLiveTaskSpaceCeiling() throws {
    let fixture = ConsumerFixture(ioRank: BlockThreadClass.utility)
    let process = try XCTUnwrap(fixture.makeProcess())
    let koid = unsafe process.pointee.koid

    let storage = ConsumerCeilingStorage(capacity: 4)
    guard let ceilings = BlockQosProcessCeilings(
      slots: storage.slots, buckets: storage.buckets)
    else {
      XCTFail("process-ceiling projection rejected valid storage")
      return
    }
    let execution = BlockQosExecutionReport(
      effectiveClass: BlockThreadClass.initiated, process: koid)
    var threading = BlockQosProcessThreading(
      context: ConsumerExecutionContext(report: execution), ceilings: ceilings)

    XCTAssertNil(threading.threadReport())
    XCTAssertTrue(unsafe threading.applyStanding(of: process, tasks: fixture.tasks))
    guard let report = threading.threadReport() else {
      XCTFail("the kick consumer's publication did not reach the projection")
      return
    }
    XCTAssertEqual(report.ioCeiling, BlockThreadClass.utility)
    XCTAssertEqual(report.effectiveClass, BlockThreadClass.initiated)
  }

  /// Fixed projection storage fails closed: when every slot is taken by a
  /// live generation, the kick consumer reports the refusal rather than
  /// dropping the publication silently or evicting another process, so the
  /// lifecycle owner keeps its exact teardown contract.
  func testStandingConsumerFailsClosedWhenProjectionStorageIsFull() throws {
    let fixture = ConsumerFixture(ioRank: BlockThreadClass.utility)
    let process = try XCTUnwrap(fixture.makeProcess())

    let storage = ConsumerCeilingStorage(capacity: 1)
    guard let ceilings = BlockQosProcessCeilings(
      slots: storage.slots, buckets: storage.buckets)
    else {
      XCTFail("process-ceiling projection rejected valid storage")
      return
    }
    var threading = BlockQosProcessThreading(
      context: ConsumerExecutionContext(report: nil), ceilings: ceilings)
    XCTAssertTrue(threading.apply(ioCeiling: BlockThreadClass.interactive, process: 1 << 20))

    XCTAssertFalse(unsafe threading.applyStanding(of: process, tasks: fixture.tasks))
    XCTAssertTrue(threading.didOverflow)
    XCTAssertNil(threading.threadReport())
  }
}
