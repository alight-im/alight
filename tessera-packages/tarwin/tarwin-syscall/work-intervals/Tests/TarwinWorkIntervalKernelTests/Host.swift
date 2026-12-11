import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSched
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import TarwinWorkIntervalKernel
import XCTest

/// Run `body` on its own thread and wait for its result.
final class Running<T>: @unchecked Sendable {
  private let done = DispatchSemaphore(value: 0)
  private var value: T?
  private struct Body: @unchecked Sendable { let run: () -> T }
  /// The body shares kernel storage with the test thread on purpose: that
  /// sharing is what the kernel's own locks and epochs serialize.
  init(_ body: @escaping () -> T) {
    let job = Body(run: body)
    Thread.detachNewThread {
      self.value = job.run()
      self.done.signal()
    }
  }
  func result(file: StaticString = #filePath, line: UInt = #line) -> T? {
    guard done.wait(timeout: .now() + 20) == .success else {
      XCTFail("the thread never returned", file: file, line: line)
      return nil
    }
    return value
  }
}

/// A kernel around the work-interval space, for the calls of one process:
/// the object and task spaces are real, and the machine is the boundary a
/// kernel composition supplies. The scheduler is a deterministic model the
/// test drives by advancing `clock` and naming the threads it knows.
final class Host: @unchecked Sendable {
  let space: UnsafeMutablePointer<KernelObjectSpace>
  let koids: UnsafeMutablePointer<KoidSource>
  let tasks: UnsafeMutablePointer<KernelTaskSpace>
  let intervals: UnsafeMutablePointer<KernelWorkIntervalSpace>
  let membersPerInterval: Int
  var clock: UInt64 = 1_000
  var scheduled = Set<UInt64>()
  var changes: [(members: [UInt64], boosted: [UInt64])] = []
  var departures: [UInt64] = []
  private(set) var destroyedElsewhere = 0
  private let schedulerLock = NSLock()
  private var storage: [UnsafeMutableRawPointer] = []

  private func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    storage.append(UnsafeMutableRawPointer(buffer.baseAddress!))
    return buffer
  }

  static let wide = JobLimits(
    processes: 1 << 20, threadsPerProcess: 4096, handlesPerProcess: 1 << 20, footprint: .max,
    cpuShare: 100, maxQos: 5, jetsamBand: 6, ioRank: 0, entitlements: .max, denials: 0,
    killOnClose: false)

  init(
    intervals pool: Int = 8, membersPerInterval: Int = 8, threads: Int = 8, processes: Int = 4,
    rootLimits: JobLimits = Host.wide
  ) {
    self.membersPerInterval = membersPerInterval
    koids = .allocate(capacity: 1)
    koids.initialize(to: KoidSource())
    space = .allocate(capacity: 1)
    tasks = .allocate(capacity: 1)
    intervals = .allocate(capacity: 1)
    func queue() -> UnsafePointer<AddressQueue> {
      let buckets = slab(AddressBucket.self, 64)
      for index in buckets.indices { buckets.initializeElement(at: index, to: AddressBucket()) }
      let sleepers = slab(AddressSleeper.self, threads)
      for index in sleepers.indices { sleepers.initializeElement(at: index, to: AddressSleeper()) }
      let queue = UnsafeMutablePointer<AddressQueue>.allocate(capacity: 1)
      queue.initialize(to: AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096)!)
      return UnsafePointer(queue)
    }
    let readers = slab(EpochReaderSlot.self, max(2, threads))
    for index in readers.indices { readers.initializeElement(at: index, to: EpochReaderSlot()) }
    space.initialize(
      to: KernelObjectSpace(
        koids: UnsafePointer(koids), readers: readers, addressWaits: queue(), objectWaits: queue(),
        eventSlots: slab(EventSlot.self, 2), eventHeaders: slab(ObjectHeader.self, 4),
        eventRecords: slab(EventEndpoints.self, 2), eventIndex: slab(Int.self, 4),
        waitPins: slab(WaitPin.self, threads), pinIndex: slab(Int.self, 16))!)
    let jobs = 4
    let nodes = slab(JobNode.self, jobs)
    nodes.initialize(repeating: JobNode())
    let members = slab(JobMember.self, processes)
    members.initialize(repeating: JobMember())
    tasks.initialize(
      to: KernelTaskSpace(
        space: UnsafePointer(space), rootLimits: rootLimits, jobNodes: nodes, jobMembers: members,
        jobSlots: slab(JobSlot.self, jobs * 2), jobHeaders: slab(ObjectHeader.self, jobs * 2),
        jobOfNode: slab(Int.self, jobs), processSlots: slab(ProcessSlot.self, processes * 2),
        processHeaders: slab(ObjectHeader.self, processes * 2),
        processStates: slab(ProcessCallState.self, processes * 2),
        processOfMember: slab(Int.self, processes))!)
    space.pointee.bind(tasks: tasks)

    let memberWords = pool * membersPerInterval
    var indexWords = 1
    while indexWords < memberWords * 2 { indexWords <<= 1 }
    intervals.initialize(
      to: KernelWorkIntervalSpace(
        objects: UnsafePointer(space), koids: UnsafePointer(koids),
        records: slab(WorkIntervalRecord.self, pool), headers: slab(ObjectHeader.self, pool),
        members: slab(UInt64.self, memberWords), indexKeys: slab(UInt64.self, indexWords),
        indexSlots: slab(Int32.self, indexWords), membersPerInterval: membersPerInterval,
        referenceCapacity: 1_000)!)
  }

  deinit {
    for pointer in storage { pointer.deallocate() }
  }

  func machine(threadSlot: Int = 0) -> Machine { Machine(host: self, threadSlot: threadSlot) }

  /// An object of `kind` the host owns; the caller installs handles to it.
  func object(_ kind: UInt32, rights: UInt64 = TarwinRights.defaultCreated) -> UnsafePointer<ObjectHeader> {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(source: koids.pointee, ownerJob: 1, kind: kind, maximumRights: rights)!)
    storage.append(UnsafeMutableRawPointer(header))
    return UnsafePointer(header)
  }

  func process(handles: Int) -> UnsafeMutablePointer<ProcessCallState> {
    let slots = slab(ThreadSlot.self, 4)
    slots.initialize(repeating: ThreadSlot())
    return tasks.pointee.createProcess(
      in: tasks.pointee.rootJob, threads: slots, cells: slab(HandleCell.self, handles), salt: 5,
      machine: machine())!
  }

  /// Drive the deferred destruction and epoch reclamation of intervals.
  func settle() {
    intervals.pointee.settle(machine: machine())
    intervals.pointee.reclaim()
  }

  /// Run `body` on the group of `thread`, under the scheduler lock as the
  /// scheduler does.
  func withInterval<R>(_ thread: UInt64, _ body: (borrowing WorkInterval) -> R) -> R? {
    machine().withScheduler {
      intervals.pointee.withInterval(ofThread: thread, body)
    }
  }

  func charge(thread: UInt64, from: UInt64, to: UInt64, capacity: UInt32 = 1_000)
    -> WorkIntervalCharge
  {
    machine().withScheduler {
      intervals.pointee.charge(thread: thread, from: from, to: to, capacity: capacity)
    }
  }

  fileprivate func noteDestroyedElsewhere() { destroyedElsewhere += 1 }
  fileprivate func noteChange(_ interval: borrowing WorkInterval, now: UInt64) {
    var members: [UInt64] = []
    var boosted: [UInt64] = []
    interval.forEachMember { thread in
      members.append(thread)
      if interval.boostNeeded(thread, now: now) { boosted.append(thread) }
    }
    changes.append((members, boosted))
  }

  struct Copy: UserCopyPrimitive {
    func loadUserByte(from address: UInt64) -> UInt8? { nil }
    func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool { false }
    func loadUserWord(from address: UInt64) -> UInt64? { nil }
    func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool { false }
  }

  struct Word: PinnedWaitWord {
    var physical: WaitAddress { WaitAddress(frame: 0, offset: 0) }
    func load() -> UInt64? { nil }
  }

  struct Machine: WorkIntervalMachine {
    let host: Host
    let threadSlot: Int
    var copy: Copy { Copy() }
    var userRange: Range<UInt64> { 0x1000..<0x1_0000_0000 }
    var cpuSlot: Int { 0 }
    func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (Word) -> R) -> R? { nil }
    func critical<R>(_ body: () -> R) -> R { body() }
    func monotonic() -> UInt64 { host.clock }
    func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
    func schedule(_ event: AddressChange, deadline: UInt64) {}
    func park(_ ticket: SleepTicket) -> WaitEnd { .timeout }
    func destroy(_ header: UnsafePointer<ObjectHeader>) {
      if host.intervals.pointee.destroy(header) { return }
      host.noteDestroyedElsewhere()
    }
    func objectInfo(
      _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
      bytesAvailable: UInt64
    ) -> ObjectInfoOutcome { .unsupported }
    func lastHandleClosed(koid: UInt64, kind: UInt32) {}
    func invalidated(process: UInt64, name: UInt64) {}
    func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {}
    func kick(process: UnsafeMutablePointer<ProcessCallState>) {}
    func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func exitCurrentThread(code: Int64) { XCTFail("a work-interval call exited its thread") }
    func terminated(process: UnsafeMutablePointer<ProcessCallState>) {}
    func prepareThread(
      _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
      of process: UnsafeMutablePointer<ProcessCallState>
    ) -> ThreadPreparation {
      XCTFail("a work-interval call created a thread")
      return .outOfMemory
    }
    func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func apply(
      _ policy: ThreadPolicy, toThread thread: UInt64,
      of process: UnsafeMutablePointer<ProcessCallState>
    ) -> ThreadApplyResult { .unsupported }

    // The scheduler half. `intervalChanged` and `memberLeft` are already
    // under this lock; the lock is not recursive, so they only record.
    func withScheduler<R>(_ body: () -> R) -> R {
      host.schedulerLock.lock()
      defer { host.schedulerLock.unlock() }
      return body()
    }
    func isScheduled(thread: UInt64) -> Bool { host.scheduled.contains(thread) }
    func intervalChanged(_ interval: borrowing WorkInterval, now: UInt64) {
      host.noteChange(interval, now: now)
    }
    func memberLeft(thread: UInt64, now: UInt64) { host.departures.append(thread) }
  }
}

extension CallProvider {
  mutating func call(_ number: UInt64, _ arguments: [UInt64]) -> CallResult {
    arguments.withUnsafeBufferPointer { invoke(number: number, words: $0) }
  }
}

/// One process as its threads see the kernel: the work-interval calls and
/// the generic handle calls over one call context.
struct Client {
  let host: Host
  let process: UnsafeMutablePointer<ProcessCallState>
  var calls: KernelCallContext<Host.Machine>
  var intervals: WorkIntervalCalls<Host.Machine>
  var handles: HandleCalls<KernelCallContext<Host.Machine>>
  var koid: UInt64 { process.pointee.koid }

  init(_ host: Host, handles count: Int = 64) {
    self.host = host
    process = host.process(handles: count)
    calls = KernelCallContext(
      space: UnsafePointer(host.space), process: process, machine: host.machine())
    intervals = WorkIntervalCalls(
      context: KernelWorkIntervalContext(calls: calls, space: UnsafePointer(host.intervals)))
    handles = HandleCalls(context: calls)
  }

  mutating func install(_ header: UnsafePointer<ObjectHeader>, rights: UInt64) -> UInt64 {
    calls.withWriter { table, _ in
      guard case .installed(let name) = table.install(header, rights: rights) else { return 0 }
      return name
    }
  }

  /// A handle to a new thread object of this process, as Thread.create leaves it.
  mutating func thread(scheduled: Bool = true) -> (name: UInt64, koid: UInt64) {
    let header = host.object(TarwinKind.thread)
    let rights =
      TarwinRights.wait | TarwinRights.inspect | TarwinRights.manage | TarwinRights.setProperty
      | TarwinRights.duplicate
    let name = install(header, rights: rights)
    if scheduled { host.scheduled.insert(header.pointee.koid) }
    return (name, header.pointee.koid)
  }

  /// Whether `name` is a handle to an object of `kind` with every right in `need`.
  mutating func holds(_ name: UInt64, _ kind: UInt32, _ need: UInt64) -> Bool {
    switch calls.withObject(named: name, need: need, { $0.pointee.kind }) {
    case .value(let found): return found == kind
    default: return false
    }
  }

  mutating func create() -> CallResult {
    intervals.call(TarwinCall.workIntervalCreate, [])
  }
  mutating func join(_ interval: UInt64, _ thread: UInt64) -> UInt64 {
    intervals.call(TarwinCall.workIntervalJoin, [interval, thread]).status
  }
  mutating func leave(_ interval: UInt64, _ thread: UInt64) -> UInt64 {
    intervals.call(TarwinCall.workIntervalLeave, [interval, thread]).status
  }
  mutating func begin(_ interval: UInt64, start: UInt64, deadline: UInt64) -> CallResult {
    intervals.call(TarwinCall.workIntervalBegin, [interval, start, deadline])
  }
  mutating func complete(_ interval: UInt64, epoch: UInt64) -> UInt64 {
    intervals.call(TarwinCall.workIntervalComplete, [interval, epoch]).status
  }
  mutating func duplicate(_ name: UInt64, rights: UInt64) -> UInt64 {
    handles.call(TarwinCall.handleDuplicate, [name, rights]).first
  }
  mutating func close(_ name: UInt64, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(handles.call(TarwinCall.handleClose, [name]).status, 0, file: file, line: line)
    host.settle()
  }
}

func status(_ code: UInt64) -> UInt64 { code == 0 ? 0 : code | 1 << 32 }
