import Foundation
import LibTesseraNative
import LibTesseraTarwin
import Synchronization
import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIPCKernel
import TarwinIPCObservers
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import TarwinSched
import TarwinWorkIntervalKernel
import Testing

// Section 31 rows "Objects and handles", "Events" and "Threads and
// synchronization" against the kernel's own object space: the handle table,
// the event pool, the two wait tables and the read epoch are the kernel's
// (`TarwinCallKernel`), reached through the entry dispatcher. The test
// supplies only what a machine supplies: threads that sleep, a clock, and
// the unprivileged copy.

/// A machine made of host threads. Each LibTessera value made by
/// `tessera(thread:)` is one kernel thread of one process.
final class ObjectKernel: @unchecked Sendable {
  let space: UnsafeMutablePointer<KernelObjectSpace>
  let koids: UnsafeMutablePointer<KoidSource>
  let tasks: UnsafeMutablePointer<KernelTaskSpace>
  /// The kernel's port pool (`TarwinIPCKernel`), over the same object space.
  let ports: UnsafeMutablePointer<KernelPortSpace>
  /// The kernel's timer pool (`TarwinIPCKernel`), over the same object space.
  let timers: UnsafeMutablePointer<KernelTimerSpace>
  /// The kernel's WorkInterval object owner, over the same object space.
  let intervals: UnsafeMutablePointer<KernelWorkIntervalSpace>
  /// The Monotonic clock while it is nonzero; the host's own otherwise.
  let manualClock = Atomic<UInt64>(0)
  /// Whether the process holds `tessera.power.wake`.
  let wakeEntitled = Atomic<Bool>(false)
  /// How often a shard was reported to need its CPU's timer sooner.
  let timerPrograms = Atomic<Int>(0)
  // Made last in `init`, by the kernel's own machine.
  private(set) var process: UnsafeMutablePointer<ProcessCallState>! = nil
  private let condition = NSCondition()
  private var ends: [WaitEnd?]
  private var blocked: [Bool]
  private var deadlines: [UInt64]
  private var owners: [UInt64]
  private var live: Set<UInt32> = []
  private var storage: [UnsafeMutableRawPointer] = []
  // The Memory object owner, as far as ports need one: each object's bytes
  // by koid, and the ranges pinned for port rings by pin.
  private var memories: [UInt64: UnsafeMutableRawBufferPointer] = [:]
  private var ringPins: [UInt64: (memory: UInt64, range: Range<UInt64>)] = [:]
  private var nextRingPin: UInt64 = 1
  private let schedulerLock = NSLock()
  private var scheduledThreads: Set<UInt64> = []
  private var intervalChangeCount = 0
  private var intervalDepartures: [UInt64] = []

  private func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    storage.append(UnsafeMutableRawPointer(buffer.baseAddress!))
    return buffer
  }

  init(
    events: Int = 8, threads: Int = 8, handles: Int = 32, ports portPool: Int = 4,
    portCapacity: Int = 16, timers timerPool: Int = 4, timerShards: Int = 2
  ) {
    ends = Array(repeating: nil, count: threads)
    blocked = Array(repeating: false, count: threads)
    deadlines = Array(repeating: .max, count: threads)
    owners = Array(repeating: 0, count: threads)
    koids = .allocate(capacity: 1)
    koids.initialize(to: KoidSource())
    space = .allocate(capacity: 1)
    tasks = .allocate(capacity: 1)
    ports = .allocate(capacity: 1)
    timers = .allocate(capacity: 1)
    intervals = .allocate(capacity: 1)
    func queue() -> UnsafePointer<AddressQueue> {
      let buckets = slab(AddressBucket.self, 64)
      for index in buckets.indices { buckets.initializeElement(at: index, to: AddressBucket()) }
      let sleepers = slab(AddressSleeper.self, threads)
      for index in sleepers.indices { sleepers.initializeElement(at: index, to: AddressSleeper()) }
      let queue = UnsafeMutablePointer<AddressQueue>.allocate(capacity: 1)
      queue.initialize(to: AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096)!)
      storage.append(UnsafeMutableRawPointer(queue))
      return UnsafePointer(queue)
    }
    let readers = slab(EpochReaderSlot.self, threads)
    for index in readers.indices { readers.initializeElement(at: index, to: EpochReaderSlot()) }
    var index = 1
    while index < events * 2 { index *= 2 }
    space.initialize(
      to: KernelObjectSpace(
        koids: UnsafePointer(koids), readers: readers, addressWaits: queue(), objectWaits: queue(),
        eventSlots: slab(EventSlot.self, events), eventHeaders: slab(ObjectHeader.self, events * 2),
        eventRecords: slab(EventEndpoints.self, events), eventIndex: slab(Int.self, index),
        waitPins: slab(WaitPin.self, threads), pinIndex: slab(Int.self, 16))!)
    // The job tree with its root, and the one process in it.
    let nodes = slab(JobNode.self, 1)
    nodes.initialize(repeating: JobNode())
    let members = slab(JobMember.self, 1)
    members.initialize(repeating: JobMember())
    let limits = JobLimits(
      processes: 1, threadsPerProcess: UInt32(threads), handlesPerProcess: UInt32(handles),
      footprint: .max, cpuShare: 100, maxQos: 5, jetsamBand: 6, ioRank: 0, entitlements: 0,
      denials: 0, killOnClose: false)
    tasks.initialize(
      to: KernelTaskSpace(
        space: UnsafePointer(space), rootLimits: limits, jobNodes: nodes, jobMembers: members,
        jobSlots: slab(JobSlot.self, 1), jobHeaders: slab(ObjectHeader.self, 1),
        jobOfNode: slab(Int.self, 1), processSlots: slab(ProcessSlot.self, 1),
        processHeaders: slab(ObjectHeader.self, 1),
        processStates: slab(ProcessCallState.self, 1), processOfMember: slab(Int.self, 1))!)
    space.pointee.bind(tasks: tasks)
    var portBuckets = 1
    while portBuckets < portPool * 2 { portBuckets *= 2 }
    ports.initialize(
      to: KernelPortSpace(
        objects: UnsafePointer(space), koids: UnsafePointer(koids),
        portRecords: slab(PortRecord.self, portPool), portHeaders: slab(ObjectHeader.self, portPool),
        portObjects: slab(PortObject.self, portPool), portIndex: slab(Int.self, portBuckets),
        capacity: portCapacity, portPackets: slab(PortSlot.self, portPool * portCapacity))!)
    var timerBuckets = 1
    while timerBuckets < timerPool * 2 { timerBuckets *= 2 }
    timers.initialize(
      to: KernelTimerSpace(
        objects: UnsafePointer(space), koids: UnsafePointer(koids),
        timerRecords: slab(TimerRecord.self, timerPool),
        timerHeaders: slab(ObjectHeader.self, timerPool),
        timerIndex: slab(Int.self, timerBuckets),
        timerShards: slab(TimerShard.self, timerShards),
        timerTables: slab(TimerTable.self, timerShards), perShard: timerPool,
        timerSlots: slab(TimerSlot.self, timerShards * timerPool))!)
    intervals.initialize(
      to: KernelWorkIntervalSpace(
        objects: UnsafePointer(space), koids: UnsafePointer(koids),
        records: slab(WorkIntervalRecord.self, 4), headers: slab(ObjectHeader.self, 4),
        members: slab(UInt64.self, 16), indexKeys: slab(UInt64.self, 32),
        indexSlots: slab(Int32.self, 32), membersPerInterval: 4, referenceCapacity: 1_000)!)
    let slots = slab(ThreadSlot.self, threads)
    slots.initialize(repeating: ThreadSlot())
    process = tasks.pointee.createProcess(
      in: tasks.pointee.rootJob, threads: slots, cells: slab(HandleCell.self, handles), salt: 5,
      machine: Machine(kernel: self, threadSlot: 0, objectWait: false))!
  }

  deinit {
    for pointer in storage { pointer.deallocate() }
    space.deallocate()
    tasks.deallocate()
    ports.deallocate()
    timers.deallocate()
    intervals.deallocate()
    koids.deallocate()
  }

  /// LibTessera for the kernel thread in `thread`'s slot.
  func tessera(thread: Int, isa: CallISA = .aarch64) -> LibTessera<ObjectGate> {
    LibTessera(gate: ObjectGate(kernel: self, thread: thread, isa: isa))
  }

  /// A Memory object of `bytes` zeroed bytes named in the process with
  /// `rights`, and those bytes as the process has them mapped. The test is
  /// the object's owner: it keeps the pages and pins ranges of them.
  func memory(bytes: Int, rights: Rights = [.read, .write, .map])
    -> (handle: Handle, pages: UnsafeMutableRawBufferPointer)
  {
    let header = slab(ObjectHeader.self, 1)
    header.initializeElement(
      at: 0,
      to: ObjectHeader(
        source: koids.pointee, ownerJob: process.pointee.job, kind: TarwinKind.memory,
        maximumRights: TarwinRights.defaultCreated | TarwinRights.map)!)
    let pages = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 4096)
    pages.initializeMemory(as: UInt8.self, repeating: 0)
    storage.append(pages.baseAddress!)
    condition.lock()
    memories[header[0].koid] = pages
    condition.unlock()
    var calls = KernelCallContext(
      space: UnsafePointer(space), process: process,
      machine: Machine(kernel: self, threadSlot: 0, objectWait: false))
    let name = calls.withWriter { table, lifecycle -> UInt64 in
      guard
        case .installed(let name) = table.install(
          UnsafePointer(header.baseAddress!), rights: UInt64(rights.rawValue))
      else { return 0 }
      if header[0].release() == .destroy { lifecycle.retire(UnsafePointer(header.baseAddress!)) }
      return name
    }
    return (Handle(raw: name), pages)
  }

  /// Ranges pinned for port rings and not yet returned.
  var ringPinCount: Int {
    condition.lock()
    defer { condition.unlock() }
    return ringPins.count
  }

  func pinRing(memory koid: UInt64, offset: UInt64, length: UInt64) -> PortRingPin {
    condition.lock()
    defer { condition.unlock() }
    guard let pages = memories[koid] else { return .refused(ErrorCode.invalidHandle.rawValue) }
    guard offset <= UInt64(pages.count), length <= UInt64(pages.count) - offset else {
      return .refused(ErrorCode.outOfRange.rawValue)
    }
    let range = offset..<offset + length
    for (_, held) in ringPins where held.memory == koid && held.range.overlaps(range) {
      return .refused(ErrorCode.busy.rawValue)
    }
    let pin = nextRingPin
    nextRingPin += 1
    ringPins[pin] = (koid, range)
    return .pinned(
      UnsafeMutableRawBufferPointer(rebasing: pages[Int(offset)..<Int(offset + length)]), pin: pin)
  }

  func unpinRing(_ pin: UInt64) {
    condition.lock()
    if ringPins.removeValue(forKey: pin) == nil { Issue.record("a ring pin was returned twice") }
    condition.unlock()
  }

  /// Thread identifiers the scheduler would find alive behind an owner word.
  func setLive(_ identifiers: Set<UInt32>) {
    condition.lock()
    live = identifiers
    condition.unlock()
  }

  func isBlocked(_ thread: Int) -> Bool {
    condition.lock()
    defer { condition.unlock() }
    return blocked[thread]
  }

  /// The thread a sleeping thread's scheduling context is donated to.
  func donation(of thread: Int) -> UInt64 {
    condition.lock()
    defer { condition.unlock() }
    return blocked[thread] ? owners[thread] : 0
  }

  /// Drives the read epoch until every closed event's storage is back.
  func liveEvents() -> Int {
    while space.pointee.reclaimer.outstandingCount != 0 { _ = space.pointee.reclaim(limit: 4) }
    return space.pointee.eventCount
  }

  /// A thread object named in the process with the rights a created thread
  /// handle carries. The test's scheduler boundary knows its koid when
  /// `scheduled` is true.
  func workIntervalThread(scheduled: Bool = true) -> (handle: Handle, koid: UInt64) {
    let header = slab(ObjectHeader.self, 1)
    header.initializeElement(
      at: 0,
      to: ObjectHeader(
        source: koids.pointee, ownerJob: process.pointee.job, kind: TarwinKind.thread,
        maximumRights: TarwinRights.defaultCreated)!)
    let koid = header[0].koid
    var calls = KernelCallContext(
      space: UnsafePointer(space), process: process,
      machine: Machine(kernel: self, threadSlot: 0, objectWait: false))
    let name = calls.withWriter { table, lifecycle -> UInt64 in
      guard
        case .installed(let name) = table.install(
          UnsafePointer(header.baseAddress!), rights: TarwinRights.defaultCreated)
      else { return 0 }
      if header[0].release() == .destroy { lifecycle.retire(UnsafePointer(header.baseAddress!)) }
      return name
    }
    if scheduled {
      schedulerLock.lock()
      scheduledThreads.insert(koid)
      schedulerLock.unlock()
    }
    return (Handle(raw: name), koid)
  }

  func settleWorkIntervals() {
    intervals.pointee.settle(machine: Machine(kernel: self, threadSlot: 0, objectWait: false))
    intervals.pointee.reclaim()
  }

  var workIntervalChangeCount: Int {
    schedulerLock.lock()
    defer { schedulerLock.unlock() }
    return intervalChangeCount
  }
  var workIntervalDepartures: [UInt64] {
    schedulerLock.lock()
    defer { schedulerLock.unlock() }
    return intervalDepartures
  }
  fileprivate func noteWorkIntervalChanged() { intervalChangeCount += 1 }
  fileprivate func noteWorkIntervalDeparture(_ thread: UInt64) {
    intervalDepartures.append(thread)
  }

  fileprivate func owner(of word: UInt32) -> UInt64 {
    condition.lock()
    defer { condition.unlock() }
    let identifier = word & OwnerLock.ownerMask
    return live.contains(identifier) ? UInt64(identifier) : 0
  }

  fileprivate func schedule(_ event: AddressChange, deadline: UInt64) {
    condition.lock()
    switch event {
    case .block(let ticket, _, let owner):
      blocked[ticket.slot] = true
      owners[ticket.slot] = owner
      deadlines[ticket.slot] = deadline
      ends[ticket.slot] = nil
    case .move(let ticket, _, _, _, let newOwner):
      owners[ticket.slot] = newOwner
    case .ready(let ticket, _, _, let reason):
      ends[ticket.slot] = reason
      condition.broadcast()
    }
    condition.unlock()
  }

  fileprivate func park(_ ticket: SleepTicket, queue: UnsafePointer<AddressQueue>) -> WaitEnd {
    condition.lock()
    while ends[ticket.slot] == nil {
      let deadline = deadlines[ticket.slot]
      let now = DispatchTime.now().uptimeNanoseconds
      if deadline == .max {
        condition.wait()
      } else if now < deadline {
        _ = condition.wait(until: Date(timeIntervalSinceNow: Double(deadline - now) / 1e9))
      } else {
        // The timer: the wait table decides whether it or a wake came first.
        condition.unlock()
        _ = queue.pointee.finish(
          ticket, reason: .timeout, change: { self.schedule($0, deadline: .max) })
        condition.lock()
      }
    }
    let end = ends[ticket.slot]!
    ends[ticket.slot] = nil
    blocked[ticket.slot] = false
    condition.unlock()
    return end
  }

  /// The process's memory is the test's own: an address is a host address.
  struct Copy: UserCopyPrimitive {
    func loadUserByte(from address: UInt64) -> UInt8? {
      guard address >= 4096, let at = UnsafePointer<UInt8>(bitPattern: UInt(address)) else {
        return nil
      }
      return at.pointee
    }
    func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
      guard address >= 4096, let at = UnsafeMutablePointer<UInt8>(bitPattern: UInt(address))
      else { return false }
      at.pointee = value
      return true
    }
  }

  struct Word: PinnedWaitWord {
    let address: UInt64
    let width: UInt32
    var physical: WaitAddress {
      WaitAddress(frame: address >> 12, offset: UInt32(truncatingIfNeeded: address & 4095))
    }
    func load() -> UInt64? {
      guard address >= 4096, let raw = UnsafeRawPointer(bitPattern: UInt(address)) else {
        return nil
      }
      if width == 8 {
        return raw.assumingMemoryBound(to: Atomic<UInt64>.self).pointee.load(
          ordering: .sequentiallyConsistent)
      }
      return UInt64(
        raw.assumingMemoryBound(to: Atomic<UInt32>.self).pointee.load(
          ordering: .sequentiallyConsistent))
    }
  }

  struct Machine: WorkIntervalMachine {
    let kernel: ObjectKernel
    let threadSlot: Int
    /// Which wait table the dispatched call sleeps in.
    let objectWait: Bool
    var cpuSlot: Int { threadSlot }
    var copy: Copy { Copy() }
    var userRange: Range<UInt64> { 4096..<(1 << 47) }
    func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (Word) -> R) -> R? {
      let word = Word(address: address, width: width)
      guard word.load() != nil else { return nil }
      return body(word)
    }
    func critical<R>(_ body: () -> R) -> R { body() }
    func monotonic() -> UInt64 {
      let manual = kernel.manualClock.load(ordering: .relaxed)
      return manual != 0 ? manual : DispatchTime.now().uptimeNanoseconds
    }
    func liveOwner32(encodedWord: UInt32) -> UInt64 { kernel.owner(of: encodedWord) }
    func schedule(_ event: AddressChange, deadline: UInt64) {
      kernel.schedule(event, deadline: deadline)
    }
    func park(_ ticket: SleepTicket) -> WaitEnd {
      kernel.park(
        ticket,
        queue: objectWait ? kernel.space.pointee.objectWaits : kernel.space.pointee.addressWaits)
    }
    /// The object's owner answers version 1 of its topic with the koid,
    /// the length of the diagnostic name, and the name.
    func objectInfo(
      _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
      bytesAvailable: UInt64
    ) -> ObjectInfoOutcome {
      guard version == 1 else { return .unsupported }
      var record = [UInt8](repeating: 0, count: 80)
      record.withUnsafeMutableBytes { raw in
        raw.storeBytes(of: object.pointee.koid.littleEndian, as: UInt64.self)
        let count = object.pointee.copyDiagnosticName(
          into: UnsafeMutableRawBufferPointer(rebasing: raw[16...]))
        raw.storeBytes(of: UInt64(count).littleEndian, toByteOffset: 8, as: UInt64.self)
      }
      guard bytesAvailable >= UInt64(record.count) else {
        return .bufferTooSmall(UInt64(record.count))
      }
      for (offset, byte) in record.enumerated() {
        guard copy.storeUserByte(byte, to: address + UInt64(offset)) else { return .fault }
      }
      return .written(UInt64(record.count))
    }
    // A port's end goes to the port pool and a timer's to the timer pool,
    // as in the kernel's own machine.
    func destroy(_ header: UnsafePointer<ObjectHeader>) {
      if kernel.ports.pointee.destroy(header) { return }
      if kernel.intervals.pointee.destroy(header) { return }
      _ = kernel.timers.pointee.destroy(header)
    }
    func lastHandleClosed(koid: UInt64, kind: UInt32) {
      if kind == TarwinKind.port { kernel.ports.pointee.lastHandleClosed(koid: koid) }
    }
    func invalidated(process: UInt64, name: UInt64) {}
    func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {}
    // These tests end no process and no thread, and change no job.
    func kick(process: UnsafeMutablePointer<ProcessCallState>) {}
    func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func exitCurrentThread(code: Int64) {}
    func terminated(process: UnsafeMutablePointer<ProcessCallState>) {}
    // No thread space is bound here, so no thread is ever created or changed.
    func prepareThread(
      _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
      of process: UnsafeMutablePointer<ProcessCallState>
    ) -> ThreadPreparation { .outOfMemory }
    func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func apply(
      _ policy: ThreadPolicy, toThread thread: UInt64,
      of process: UnsafeMutablePointer<ProcessCallState>
    ) -> ThreadApplyResult { .unsupported }

    // The scheduler boundary the work-interval object owner needs. The test
    // names the threads the scheduler knows and records that a membership,
    // window or history change reached it.
    func withScheduler<R>(_ body: () -> R) -> R {
      kernel.schedulerLock.lock()
      defer { kernel.schedulerLock.unlock() }
      return body()
    }
    func isScheduled(thread: UInt64) -> Bool { kernel.scheduledThreads.contains(thread) }
    func intervalChanged(_ interval: borrowing WorkInterval, now: UInt64) {
      kernel.noteWorkIntervalChanged()
    }
    func memberLeft(thread: UInt64, now: UInt64) { kernel.noteWorkIntervalDeparture(thread) }
  }
}

/// The trap of one thread: the entry dispatcher in front of the handle,
/// event, object-wait, object-property and wait-on-address providers, composed over the
/// kernel's call context for this call.
struct ObjectGate: NativeGate {
  typealias Context = KernelCallContext<ObjectKernel.Machine>
  let kernel: ObjectKernel
  let thread: Int
  let isa: CallISA
  var entries = 0

  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    entries += 1
    let context = Context(
      space: UnsafePointer(kernel.space), process: kernel.process,
      machine: ObjectKernel.Machine(
        kernel: kernel, threadSlot: thread, objectWait: number == TarwinCall.objectWait))
    var provider = CallProviderRouter(
      first: HandleCalls(context: context),
      second: CallProviderRouter(
        first: EventCalls(context: context),
        second: CallProviderRouter(
          first: ObjectWaitCalls(context: context),
          second: CallProviderRouter(
            first: ObjectPropertyCalls(context: context),
          second: CallProviderRouter(
            first: WaitCalls(context: context),
            second: WorkIntervalCalls(
              context: KernelWorkIntervalContext(
                calls: context, space: UnsafePointer(kernel.intervals))))))))
    var scratch = [UInt64](repeating: 0, count: 16)
    let outcome = scratch.withUnsafeMutableBufferPointer { scratch in
      dispatchCall(
        isa: isa, savedPC: 0x1010, libraryCode: 0x1000..<0x2000,
        userRange: context.machine.userRange, number: number, registers: registers,
        scratch: scratch, provider: &provider)
    }
    guard case .returned(let result) = outcome else { return CallResult(status: 90 | 1 << 32) }
    return result
  }
}

/// Runs `body` on its own host thread and waits for what it returns.
final class Running<T>: @unchecked Sendable {
  private let done = DispatchSemaphore(value: 0)
  private var value: T?
  private struct Body: @unchecked Sendable { let run: () -> T }
  init(_ body: @escaping () -> T) {
    let job = Body(run: body)
    Thread.detachNewThread {
      self.value = job.run()
      self.done.signal()
    }
  }
  func result(sourceLocation: SourceLocation = #_sourceLocation) -> T? {
    guard done.wait(timeout: .now() + 20) == .success else {
      Issue.record("the thread never returned", sourceLocation: sourceLocation)
      return nil
    }
    return value
  }
}

func eventually(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) {
  let limit = Date(timeIntervalSinceNow: 20)
  while !condition() {
    guard Date() < limit else {
      Issue.record("never happened", sourceLocation: sourceLocation)
      return
    }
    usleep(200)
  }
}

/// The error `body` is refused with, or nil when it was accepted.
func refusal(_ body: () throws -> Void) -> ErrorCode? {
  do {
    try body()
    return nil
  } catch let error as TesseraError {
    return error.code
  } catch {
    Issue.record("not a Tessera error: \(error)")
    return nil
  }
}

private var everyISA: [CallISA] { [.aarch64, .x64, .rv64] }

@Test func aHandleCarriesOnlyTheRightsItWasGiven() throws {
  for isa in everyISA {
    let kernel = ObjectKernel()
    var tessera = kernel.tessera(thread: 0, isa: isa)
    let event = try tessera.eventCreate()
    let whole = try tessera.handleInfo(event)
    #expect(whole.type == .event)
    #expect(whole.rights.isSuperset(of: [.duplicate, .signal, .wait]))
    #expect(whole.objectId != 0)

    // A duplicate names the same object with no more than was asked for.
    let waitOnly = try tessera.handleDuplicate(event, rights: [.wait])
    #expect(waitOnly != event)
    let reduced = try tessera.handleInfo(waitOnly)
    #expect(reduced.objectId == whole.objectId)
    #expect(reduced.rights == [.wait])
    #expect(try tessera.handleInfo(tessera.handleDuplicate(event, rights: .same)).rights == whole.rights)

    // Rights are enforced by the kernel, and never grow back.
    #expect(refusal { try tessera.objectSignal(waitOnly, set: .signaled, clear: []) } == .accessDenied)
    #expect(refusal { _ = try tessera.handleDuplicate(waitOnly, rights: [.wait]) } == .accessDenied)
    #expect(refusal { _ = try tessera.handleReplace(waitOnly, rights: [.wait, .signal]) } == .accessDenied)
    try tessera.objectSignal(event, set: .signaled, clear: [])
    #expect(try tessera.objectWait(waitOnly, signals: .signaled, deadline: Deadline.never).contains(.signaled))

    // Replace kills the old name in the same step.
    let replaced = try tessera.handleReplace(event, rights: [.signal])
    #expect(refusal { _ = try tessera.handleInfo(event) } == .invalidHandle)
    #expect(try tessera.handleInfo(replaced).rights == [.signal])
    #expect(refusal { _ = try tessera.objectWait(replaced, signals: .signaled, deadline: 1) } == .accessDenied)

    // A closed name is dead, and closing it again says so.
    try tessera.handleClose(replaced)
    #expect(refusal { try tessera.handleClose(replaced) } == .invalidHandle)
    #expect(refusal { try tessera.objectSignal(replaced, set: .signaled, clear: []) } == .invalidHandle)
  }
}

@Test func anObjectIsNamedAndDescribedThroughItsHandle() throws {
  for isa in everyISA {
    let kernel = ObjectKernel()
    var tessera = kernel.tessera(thread: 0, isa: isa)
    let event = try tessera.eventCreate()
    let topic = try tessera.handleInfo(event).type.rawValue
    let text = Array("worker".utf8)
    try text.withUnsafeBytes { try tessera.objectSetName(event, name: $0) }

    var record = [UInt8](repeating: 0, count: 256)
    let written = try record.withUnsafeMutableBytes {
      try tessera.objectInfo(event, topic: topic, version: 1, out: $0)
    }
    func word(_ offset: Int) -> UInt64 {
      record.withUnsafeBytes {
        UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
      }
    }
    // The record is the object's: its identifier, and the name just set.
    #expect(word(0) == (try tessera.handleInfo(event).objectId))
    #expect(Array(record[16..<16 + Int(word(8))]) == text)

    // A buffer too small says how large the record is and writes nothing.
    var small = [UInt8](repeating: 0, count: 8)
    do {
      _ = try small.withUnsafeMutableBytes {
        try tessera.objectInfo(event, topic: topic, version: 1, out: $0)
      }
      Issue.record("a record was written into too small a buffer")
    } catch let error as TesseraError {
      #expect(error.code == .bufferTooSmall)
      #expect(error.detail == written)
    }
    #expect(small.allSatisfy { $0 == 0 })

    // Another type's topic, and a version nobody produces, are unsupported.
    record.withUnsafeMutableBytes { out in
      #expect(refusal { _ = try tessera.objectInfo(event, topic: topic + 1, version: 1, out: out) } == .unsupported)
      #expect(refusal { _ = try tessera.objectInfo(event, topic: topic, version: 9, out: out) } == .unsupported)
    }
    // Describing needs Inspect and naming needs SetProperty.
    let waitOnly = try tessera.handleDuplicate(event, rights: [.wait])
    record.withUnsafeMutableBytes { out in
      #expect(refusal { _ = try tessera.objectInfo(waitOnly, topic: topic, version: 1, out: out) } == .accessDenied)
    }
    text.withUnsafeBytes { name in
      #expect(refusal { try tessera.objectSetName(waitOnly, name: name) } == .accessDenied)
    }
    // A name longer than the limit never enters the kernel.
    let entries = tessera.gate.entries
    let long = [UInt8](repeating: 0x61, count: 200)
    long.withUnsafeBytes { name in
      #expect(refusal { try tessera.objectSetName(event, name: name) } == .nameTooLong)
    }
    #expect(tessera.gate.entries == entries)
  }
}

@Test func closingManyHandlesClosesEveryValidOne() throws {
  for isa in everyISA {
    let kernel = ObjectKernel()
    var tessera = kernel.tessera(thread: 0, isa: isa)
    let first = try tessera.eventCreate()
    let second = try tessera.eventCreate()
    let third = try tessera.eventCreate()
    #expect(kernel.liveEvents() == 3)
    try [first, second].withUnsafeBufferPointer { try tessera.handleCloseMany($0) }
    #expect(refusal { _ = try tessera.handleInfo(first) } == .invalidHandle)
    #expect(refusal { _ = try tessera.handleInfo(second) } == .invalidHandle)
    // One dead name does not keep the live ones open.
    let mixed = [first, third]
    #expect(refusal { try mixed.withUnsafeBufferPointer { try tessera.handleCloseMany($0) } } == .invalidHandle)
    #expect(refusal { _ = try tessera.handleInfo(third) } == .invalidHandle)
    #expect(kernel.liveEvents() == 0)
  }
}

@Test func anEventPairSignalsItsPeerAndLearnsOfItsClose() throws {
  for isa in everyISA {
    let kernel = ObjectKernel()
    var tessera = kernel.tessera(thread: 0, isa: isa)
    let (near, far) = try tessera.eventPairCreate()
    #expect(try tessera.handleInfo(near).type == .eventPair)
    #expect(try tessera.handleInfo(near).objectId != tessera.handleInfo(far).objectId)

    // A signal raised through one end is seen on the other, not on itself.
    let user = Signals(rawValue: 1 << 24)
    try tessera.objectSignal(near, set: user, clear: [])
    #expect(try tessera.objectWait(far, signals: user, deadline: Deadline.never).contains(user))
    #expect(refusal { _ = try tessera.objectWait(near, signals: user, deadline: 1) } == .timeout)
    try tessera.objectSignal(near, set: [], clear: user)
    #expect(refusal { _ = try tessera.objectWait(far, signals: user, deadline: 1) } == .timeout)

    // A thread asleep on one end wakes when the other end's last handle goes.
    let sleeper = Running { () -> Signals? in
      var other = kernel.tessera(thread: 1, isa: isa)
      return try? other.objectWait(far, signals: .peerClosed, deadline: Deadline.never)
    }
    eventually { kernel.isBlocked(1) }
    try tessera.handleClose(near)
    #expect(sleeper.result()??.contains(.peerClosed) == true)
    #expect(refusal { try tessera.objectSignal(far, set: user, clear: []) } == .peerClosed)
    try tessera.handleClose(far)
    #expect(kernel.liveEvents() == 0)
  }
}

@Test func aWaitSleepsUntilSignalledTimesOutOrLosesItsHandle() throws {
  let kernel = ObjectKernel()
  var tessera = kernel.tessera(thread: 0)
  let event = try tessera.eventCreate()
  let user = Signals(rawValue: 1 << 25)

  // Only the waiter whose signal arrives is woken, with what it waited for.
  let first = Running { () -> Signals? in
    var other = kernel.tessera(thread: 1)
    return try? other.objectWait(event, signals: .signaled, deadline: Deadline.never)
  }
  let second = Running { () -> Signals? in
    var other = kernel.tessera(thread: 2)
    return try? other.objectWait(event, signals: user, deadline: Deadline.never)
  }
  eventually { kernel.isBlocked(1) && kernel.isBlocked(2) }
  try tessera.objectSignal(event, set: .signaled, clear: [])
  #expect(first.result()??.contains(.signaled) == true)
  #expect(kernel.isBlocked(2))
  try tessera.objectSignal(event, set: user, clear: [])
  #expect(second.result()??.contains(user) == true)

  // An event created signalled needs no sleep at all.
  let ready = try tessera.eventCreate(initial: .signaled)
  #expect(try tessera.objectWait(ready, signals: .signaled, deadline: Deadline.poll).contains(.signaled))

  // A deadline that arrives ends the sleep, no earlier than asked.
  try tessera.objectSignal(event, set: [], clear: [.signaled, user])
  let deadline = DispatchTime.now().uptimeNanoseconds + 20_000_000
  #expect(refusal { _ = try tessera.objectWait(event, signals: .signaled, deadline: deadline) } == .timeout)
  #expect(DispatchTime.now().uptimeNanoseconds >= deadline)

  // Closing the name a thread sleeps through cancels that sleep.
  let cancelled = Running { () -> ErrorCode? in
    var other = kernel.tessera(thread: 3)
    return refusal { _ = try other.objectWait(event, signals: .signaled, deadline: Deadline.never) }
  }
  eventually { kernel.isBlocked(3) }
  try tessera.handleClose(event)
  #expect(cancelled.result() == .cancelled)
  try tessera.handleClose(ready)
  #expect(kernel.liveEvents() == 0)
}

@Test func aSleepOnAnAddressEndsWithAWakeARequeueOrItsDeadline() throws {
  let kernel = ObjectKernel()
  var tessera = kernel.tessera(thread: 0)
  let words = UnsafeMutablePointer<Atomic<UInt32>>.allocate(capacity: 2)
  defer { words.deallocate() }
  words.initialize(to: Atomic(7))
  (words + 1).initialize(to: Atomic(0))
  let source = UInt64(UInt(bitPattern: words))
  let target = UInt64(UInt(bitPattern: words + 1))

  func sleeper(_ thread: Int) -> Running<ErrorCode?> {
    Running {
      var other = kernel.tessera(thread: thread)
      return refusal { try other.syncWait32(words, expected: 7, deadline: Deadline.never) }
    }
  }
  let sleepers = [sleeper(1), sleeper(2), sleeper(3)]
  eventually { kernel.isBlocked(1) && kernel.isBlocked(2) && kernel.isBlocked(3) }

  // One is woken, one moves to the other word without waking, one stays.
  #expect(try tessera.syncRequeue(address: source, wakeCount: 1, target: target, requeueCount: 1) == 1)
  eventually { [1, 2, 3].filter(kernel.isBlocked).count == 2 }
  #expect(try tessera.syncWake(address: target, count: .max) == 1)
  eventually { [1, 2, 3].filter(kernel.isBlocked).count == 1 }
  #expect(try tessera.syncWake(address: source, count: .max) == 1)
  for sleeper in sleepers { #expect(sleeper.result() == .some(nil)) }
  #expect(try tessera.syncWake(address: source, count: .max) == 0)

  // The deadline ends a sleep nobody wakes.
  let deadline = DispatchTime.now().uptimeNanoseconds + 20_000_000
  #expect(refusal { try tessera.syncWait32(words, expected: 7, deadline: deadline) } == .timeout)
  #expect(DispatchTime.now().uptimeNanoseconds >= deadline)

  // A 64-bit word sleeps and wakes the same way.
  let wide = UnsafeMutablePointer<Atomic<UInt64>>.allocate(capacity: 1)
  defer { wide.deallocate() }
  wide.initialize(to: Atomic(1 << 40))
  let wideSleeper = Running { () -> ErrorCode? in
    var other = kernel.tessera(thread: 4)
    return refusal { try other.syncWait64(wide, expected: 1 << 40, deadline: Deadline.never) }
  }
  eventually { kernel.isBlocked(4) }
  #expect(try tessera.syncWake(address: UInt64(UInt(bitPattern: wide)), count: 1) == 1)
  #expect(wideSleeper.result() == .some(nil))
}

@Test func aContendedOwnerLockDonatesToItsOwnerAndHandsOver() throws {
  let kernel = ObjectKernel()
  kernel.setLive([11, 12, 13])
  var owner = kernel.tessera(thread: 0)
  let word = UnsafeMutablePointer<Atomic<UInt32>>.allocate(capacity: 1)
  defer { word.deallocate() }
  word.initialize(to: Atomic(0))
  let counter = UnsafeMutablePointer<Int>.allocate(capacity: 1)
  defer { counter.deallocate() }
  counter.initialize(to: 0)

  try OwnerLock.lock(word, thread: 11, kernel: &owner)
  #expect(owner.gate.entries == 0)
  let waiter = Running { () -> ErrorCode? in
    var other = kernel.tessera(thread: 1)
    return refusal {
      try OwnerLock.lock(word, thread: 12, kernel: &other)
      counter.pointee += 1
      try OwnerLock.unlock(word, thread: 12, kernel: &other)
    }
  }
  // The waiter sleeps in the kernel, which reads the owner from the word
  // and donates to it (section 15.2).
  eventually { kernel.isBlocked(1) }
  #expect(kernel.donation(of: 1) == 11)
  #expect(counter.pointee == 0)
  try OwnerLock.unlock(word, thread: 11, kernel: &owner)
  #expect(waiter.result() == .some(nil))
  #expect(counter.pointee == 1)
  #expect(word.pointee.load(ordering: .sequentiallyConsistent) == 0)

  // Under contention every increment happens with the lock held.
  let rounds = 2_000
  let workers = (0..<3).map { index in
    Running { () -> ErrorCode? in
      var mine = kernel.tessera(thread: 2 + index)
      let identifier = UInt32(11 + index)
      return refusal {
        for _ in 0..<rounds {
          try OwnerLock.lock(word, thread: identifier, kernel: &mine)
          counter.pointee += 1
          try OwnerLock.unlock(word, thread: identifier, kernel: &mine)
        }
      }
    }
  }
  for worker in workers { #expect(worker.result() == .some(nil)) }
  #expect(counter.pointee == 1 + 3 * rounds)
  #expect(word.pointee.load(ordering: .sequentiallyConsistent) == 0)
}

@Test func workIntervalCallsReachTheKernelObjectOwner() throws {
  for isa in everyISA {
    let kernel = ObjectKernel()
    var tessera = kernel.tessera(thread: 0, isa: isa)
    let interval = try tessera.workIntervalCreate()
    #expect(try tessera.handleInfo(interval).type == .workInterval)
    #expect(try tessera.handleInfo(interval).rights.isSuperset(of: [.write, .manage]))

    let thread = kernel.workIntervalThread()
    try tessera.workIntervalJoin(interval, thread: thread.handle)
    #expect(kernel.workIntervalChangeCount == 1)
    #expect(refusal { try tessera.workIntervalJoin(interval, thread: thread.handle) } == .badState)

    let writeOnly = try tessera.handleDuplicate(interval, rights: [.write])
    #expect(refusal { try tessera.workIntervalJoin(writeOnly, thread: thread.handle) }
      == .accessDenied)
    try tessera.handleClose(writeOnly)

    kernel.manualClock.store(100, ordering: .relaxed)
    #expect(refusal { _ = try tessera.workIntervalBegin(interval, start: 200, deadline: 200) }
      == .invalidArgument)
    let epoch = try tessera.workIntervalBegin(interval, start: 110, deadline: 240)
    #expect(epoch != 0)
    #expect(refusal { _ = try tessera.workIntervalBegin(interval, start: 120, deadline: 240) }
      == .badState)
    #expect(refusal { try tessera.workIntervalComplete(interval, epoch: epoch + 1) }
      == .invalidArgument)

    kernel.manualClock.store(180, ordering: .relaxed)
    try tessera.workIntervalComplete(interval, epoch: epoch)
    try tessera.workIntervalLeave(interval, thread: thread.handle)
    #expect(kernel.workIntervalDepartures == [thread.koid])
    #expect(refusal { try tessera.workIntervalLeave(interval, thread: thread.handle) } == .notFound)

    try tessera.handleClose(thread.handle)
    try tessera.handleClose(interval)
    kernel.settleWorkIntervals()
    #expect(kernel.intervals.pointee.intervalCount == 0)
  }
}
