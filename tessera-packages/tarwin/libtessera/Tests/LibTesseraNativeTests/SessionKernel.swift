import Foundation
import LibTesseraTarwin
import TarwinABI
import TarwinCallKernel
import TarwinCounterKernel
import TarwinCounters
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import TarwinTrace

// The kernel side of the section 28.3 calls as a process sees it: the
// kernel's entry dispatcher in front of its provider for the four
// performance-session calls (`PerformanceSessionCalls`) over its context for
// them (`KernelCounterContext`), its session objects and their deferred
// destruction (`KernelCounterSpace`), its counter scheduling
// (`TarwinCounters`), its handle calls, object space, task space and sealed
// resource directory (`TarwinCallKernel`).
//
// What stands in for a machine: each CPU's counter unit advances when a test
// says events happened, the test is the context switch and the timer tick,
// and a thread object is a header the test owns (thread creation is
// `TaskKernelTests`' subject). User memory is this process's address space.
// This file does not import LibTesseraNative, whose domain types carry the
// same names as the kernel's.

/// One CPU's counters: they advance when the test says events happened in
/// user mode or in the kernel.
final class CounterUnit {
  var selections: [CounterSelection?]
  var values: [UInt64]
  var running: [Bool]
  init(count: Int) {
    selections = Array(repeating: nil, count: count)
    values = Array(repeating: 0, count: count)
    running = Array(repeating: false, count: count)
  }
  func run(_ events: UInt64, kernel: Bool) {
    for index in values.indices {
      guard running[index], let selection = selections[index],
        kernel ? selection.kernel : selection.user
      else { continue }
      values[index] &+= events
    }
  }
  var runningCount: Int { running.count { $0 } }
  var claimedCount: Int { selections.count { $0 != nil } }
}

struct CounterUnitHardware: CounterHardware {
  let unit: CounterUnit
  var slots: UInt8 { UInt8(unit.values.count) }
  var overflowInterrupt: Bool { false }
  func width(_ slot: UInt8) -> UInt8 { 64 }
  mutating func claim(_ selection: CounterSelection, busy: UInt64) -> UInt8? {
    for index in unit.values.indices where busy & (1 << UInt64(index)) == 0 {
      unit.selections[index] = selection
      return UInt8(index)
    }
    return nil
  }
  mutating func start(_ slot: UInt8, value: UInt64, interrupt: Bool) {
    unit.values[Int(slot)] = value
    unit.running[Int(slot)] = true
  }
  mutating func stop(_ slot: UInt8) { unit.running[Int(slot)] = false }
  func read(_ slot: UInt8) -> UInt64 { unit.values[Int(slot)] }
  mutating func overflowed() -> UInt64 { 0 }
  mutating func release(_ slot: UInt8) { unit.selections[Int(slot)] = nil }
}

final class SessionKernel: @unchecked Sendable {
  typealias Process = UnsafeMutablePointer<ProcessCallState>
  static let cpuCount = 2
  /// The most session objects that exist at once.
  static let sessionPool = 4

  let space: UnsafeMutablePointer<KernelObjectSpace>
  let koids: UnsafeMutablePointer<KoidSource>
  let tasks: UnsafeMutablePointer<KernelTaskSpace>
  let resources: UnsafeMutablePointer<ResourceDirectory>
  let counters: UnsafeMutablePointer<KernelCounterSpace>
  let units: [CounterUnit]
  let cpus: UnsafeMutablePointer<CpuCounters<CounterUnitHardware>>
  private let table: UnsafeMutableRawBufferPointer
  private let debugHeader: UnsafeMutablePointer<ObjectHeader>
  private let probeHeader: UnsafeMutablePointer<ObjectHeader>
  private var storage: [UnsafeMutableRawPointer] = []
  /// Kernel backing and object headers made by the test's sample-ring
  /// memory composition, exposed so behavior tests can inspect the exact
  /// transport the production counter space initialized.
  private(set) var sampleRingRegions: [UnsafeMutableRawBufferPointer] = []
  private(set) var sampleRingHeaders: [UnsafePointer<ObjectHeader>] = []
  private let lock = NSLock()
  private var ends: [WaitEnd?] = Array(repeating: nil, count: 4)
  /// Kernel entries, whatever their outcome.
  var entries = 0
  /// The process whose calls the tests follow.
  private(set) var caller: Process! = nil

  private func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    storage.append(UnsafeMutableRawPointer(buffer.baseAddress!))
    return buffer
  }

  init() {
    let jobs = 2, processes = 4, events = 2, waiters = 4
    koids = .allocate(capacity: 1)
    koids.initialize(to: KoidSource())
    space = .allocate(capacity: 1)
    tasks = .allocate(capacity: 1)
    resources = .allocate(capacity: 1)
    counters = .allocate(capacity: 1)
    debugHeader = .allocate(capacity: 1)
    probeHeader = .allocate(capacity: 1)
    table = .allocate(byteCount: Int(CounterSessions.regionBytes(capacity: 16)!), alignment: 64)
    units = (0..<SessionKernel.cpuCount).map { _ in CounterUnit(count: 4) }
    cpus = .allocate(capacity: SessionKernel.cpuCount)
    func queue() -> UnsafePointer<AddressQueue> {
      let buckets = slab(AddressBucket.self, 16)
      for index in buckets.indices { buckets.initializeElement(at: index, to: AddressBucket()) }
      let sleepers = slab(AddressSleeper.self, waiters)
      for index in sleepers.indices { sleepers.initializeElement(at: index, to: AddressSleeper()) }
      let queue = UnsafeMutablePointer<AddressQueue>.allocate(capacity: 1)
      queue.initialize(to: AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096)!)
      storage.append(UnsafeMutableRawPointer(queue))
      return UnsafePointer(queue)
    }
    let readers = slab(EpochReaderSlot.self, waiters)
    for index in readers.indices { readers.initializeElement(at: index, to: EpochReaderSlot()) }
    space.initialize(
      to: KernelObjectSpace(
        koids: UnsafePointer(koids), readers: readers, addressWaits: queue(), objectWaits: queue(),
        eventSlots: slab(EventSlot.self, events), eventHeaders: slab(ObjectHeader.self, events * 2),
        eventRecords: slab(EventEndpoints.self, events), eventIndex: slab(Int.self, 4),
        waitPins: slab(WaitPin.self, waiters), pinIndex: slab(Int.self, 16))!)
    let nodes = slab(JobNode.self, jobs)
    nodes.initialize(repeating: JobNode())
    let members = slab(JobMember.self, processes)
    members.initialize(repeating: JobMember())
    tasks.initialize(
      to: KernelTaskSpace(
        space: UnsafePointer(space), rootLimits: TaskKernel.wide, jobNodes: nodes,
        jobMembers: members, jobSlots: slab(JobSlot.self, jobs * 2),
        jobHeaders: slab(ObjectHeader.self, jobs * 2), jobOfNode: slab(Int.self, jobs),
        processSlots: slab(ProcessSlot.self, processes * 2),
        processHeaders: slab(ObjectHeader.self, processes * 2),
        processStates: slab(ProcessCallState.self, processes * 2),
        processOfMember: slab(Int.self, processes))!)
    space.pointee.bind(tasks: tasks)

    // The resource registry as boot leaves it: the Debug resource and one
    // other registered, then sealed.
    let slots = slab(ResourceSlot.self, TarwinResourceKind.kindCount)
    slots.initialize(repeating: ResourceSlot())
    resources.initialize(to: ResourceDirectory(slots: slots)!)
    for (header, kind) in [(debugHeader, TarwinResourceKind.debug), (probeHeader, .probe)] {
      header.initialize(
        to: ObjectHeader(
          source: koids.pointee, ownerJob: 1, kind: TarwinKind.resource,
          maximumRights: ResourceDirectory.maximumRights)!)
      precondition(resources.pointee.register(header.pointee, kind: kind) == .created)
      storage.append(UnsafeMutableRawPointer(header))
    }
    resources.pointee.seal()

    let sessions = CounterSessions(region: table, capacity: 16)!
    for cpu in 0..<SessionKernel.cpuCount {
      (cpus + cpu).initialize(
        to: CpuCounters(hardware: CounterUnitHardware(unit: units[cpu]), sessions: sessions))
    }
    counters.initialize(
      to: KernelCounterSpace(
        objects: UnsafePointer(space), koids: UnsafePointer(koids),
        resources: UnsafePointer(resources),
        records: slab(PerformanceSessionRecord.self, SessionKernel.sessionPool),
        headers: slab(ObjectHeader.self, SessionKernel.sessionPool))!)
    caller = launch()
  }

  deinit {
    for pointer in storage { pointer.deallocate() }
    table.deallocate()
    cpus.deallocate()
    space.deallocate()
    tasks.deallocate()
    resources.deallocate()
    counters.deallocate()
    koids.deallocate()
  }

  fileprivate func machine(cpu: Int = 0) -> Machine { Machine(kernel: self, cpuSlot: cpu) }

  /// A process in the root job.
  func launch() -> Process {
    let slots = slab(ThreadSlot.self, 4)
    slots.initialize(repeating: ThreadSlot())
    return tasks.pointee.createProcess(
      in: tasks.pointee.rootJob, threads: slots, cells: slab(HandleCell.self, 32), salt: 5,
      machine: machine())!
  }

  private func install(_ header: UnsafePointer<ObjectHeader>, rights: UInt64, in holder: Process)
    -> UInt64
  {
    holder.pointee.withTable(space: UnsafePointer(space), machine: machine()) { table, _ in
      guard case .installed(let name) = table.install(header, rights: rights) else { return 0 }
      return name
    }
  }

  private func object(_ kind: UInt32, rights: UInt64 = TarwinRights.defaultCreated)
    -> UnsafePointer<ObjectHeader>
  {
    object(kind, rights: rights, ownerJob: 1)
  }

  private func object(_ kind: UInt32, rights: UInt64, ownerJob: UInt64)
    -> UnsafePointer<ObjectHeader>
  {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(source: koids.pointee, ownerJob: ownerJob, kind: kind, maximumRights: rights)!)
    storage.append(UnsafeMutableRawPointer(header))
    return UnsafePointer(header)
  }

  /// One Memory object and its aligned backing, standing in for the memory
  /// composition the production kernel plugs into `KernelCounterContext`.
  /// The counter space owns canonical ring initialization; this composition
  /// proves object shape, backing lifetime and owner job attribution only.
  func makeSampleRing(ownerJob: UInt64, capacity: UInt64) -> CounterSampleRingAllocation? {
    guard let bytes = PerformanceSampleRingLayout.regionBytes(capacity: capacity) else { return nil }
    let region = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(bytes), alignment: 4096)
    region.initializeMemory(as: UInt8.self, repeating: 0)
    storage.append(region.baseAddress!)
    let header = object(
      TarwinKind.memory, rights: TarwinRights.defaultCreated | TarwinRights.map,
      ownerJob: ownerJob)
    sampleRingRegions.append(region)
    sampleRingHeaders.append(header)
    return CounterSampleRingAllocation(header: header, region: region, capacity: capacity)
  }

  /// A handle of the caller to `process` (itself when nil): the one a
  /// launch leaves its launcher, or one that may only watch.
  func processHandle(_ process: Process? = nil, manage: Bool = true) -> (
    handle: UInt64, koid: UInt64
  ) {
    let target = process ?? caller!
    let rights =
      manage ? TarwinRights.defaultCreated : TarwinRights.inspect | TarwinRights.wait
    return (install(target.pointee.header, rights: rights, in: caller), target.pointee.koid)
  }

  /// A handle of the caller to a new thread of its own, as `Thread.create`
  /// leaves it.
  func thread() -> (handle: UInt64, koid: UInt64) {
    let header = object(TarwinKind.thread)
    let rights =
      TarwinRights.wait | TarwinRights.inspect | TarwinRights.manage | TarwinRights.setProperty
      | TarwinRights.duplicate
    return (install(header, rights: rights, in: caller), header.pointee.koid)
  }

  /// The caller's handle to a resource boot registered.
  func debugResource(rights: UInt64 = TarwinRights.inspect) -> UInt64 {
    install(UnsafePointer(debugHeader), rights: rights, in: caller)
  }
  func probeResource() -> UInt64 {
    install(UnsafePointer(probeHeader), rights: TarwinRights.inspect, in: caller)
  }
  /// A resource-typed object that boot never registered.
  func counterfeitResource() -> UInt64 {
    install(
      object(TarwinKind.resource, rights: ResourceDirectory.maximumRights),
      rights: TarwinRights.inspect, in: caller)
  }

  /// The handle `receiver` holds after `sender` sent it `name` over a
  /// channel.
  func transfer(_ name: UInt64, from sender: Process, to receiver: Process) -> UInt64 {
    var context = KernelCallContext(
      space: UnsafePointer(space), process: sender, machine: machine())
    var header: UnsafePointer<ObjectHeader>? = nil
    _ = context.withObject(named: name, need: 0) { header = $0 }
    return install(header!, rights: KernelCounterSpace.sessionRights, in: receiver)
  }

  /// The context switch on `cpu`.
  func switched(thread: UInt64, process: UInt64, on cpu: Int = 0) {
    (cpus + cpu).pointee.switched(thread: thread, process: process)
  }
  /// `events` events of every kind happen on `cpu`.
  func run(_ events: UInt64, kernel: Bool = false, on cpu: Int = 0) {
    units[cpu].run(events, kernel: kernel)
  }
  /// The timer tick on every CPU.
  func tick() {
    for cpu in units.indices { (cpus + cpu).pointee.reap() }
    counters.pointee.settle(machine: machine())
    counters.pointee.reclaim()
  }

  var sessionCount: Int { counters.pointee.sessionCount }
  var runningCounters: Int { units.reduce(0) { $0 + $1.runningCount } }
  var claimedCounters: Int { units.reduce(0) { $0 + $1.claimedCount } }
  /// The raw event numbers the units were asked to count.
  var rawEvents: [UInt64] { units.flatMap { $0.selections.compactMap { $0 }.map(\.raw) } }

  fileprivate func schedule(_ event: AddressChange) {
    lock.withLock {
      switch event {
      case .block(let ticket, _, _): ends[ticket.slot] = nil
      case .move: break
      case .ready(let ticket, _, _, let reason): ends[ticket.slot] = reason
      }
    }
  }

  struct Machine: CounterCallMachine {
    let kernel: SessionKernel
    let cpuSlot: Int
    var threadSlot: Int { cpuSlot }
    var copy: ObjectKernel.Copy { ObjectKernel.Copy() }
    var userRange: Range<UInt64> { 4096..<(1 << 47) }
    func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (ObjectKernel.Word) -> R) -> R?
    {
      let word = ObjectKernel.Word(address: address, width: width)
      guard word.load() != nil else { return nil }
      return body(word)
    }
    func critical<R>(_ body: () -> R) -> R { body() }
    func monotonic() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
    func schedule(_ event: AddressChange, deadline: UInt64) { kernel.schedule(event) }
    /// No call here sleeps: a wait that is not satisfied ends at once.
    func park(_ ticket: SleepTicket) -> WaitEnd {
      _ = kernel.space.pointee.addressWaits.pointee.finish(
        ticket, reason: .timeout, change: { kernel.schedule($0) })
      return .timeout
    }
    func objectInfo(
      _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
      bytesAvailable: UInt64
    ) -> ObjectInfoOutcome { .unsupported }
    /// A session's last reference went: the counter space queues its end.
    func destroy(_ header: UnsafePointer<ObjectHeader>) {
      _ = kernel.counters.pointee.destroy(header)
    }
    func lastHandleClosed(koid: UInt64, kind: UInt32) {}
    func invalidated(process: UInt64, name: UInt64) {}
    func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {}
    func withCpuCounters<R>(_ body: (inout CpuCounters<CounterUnitHardware>) -> R) -> R {
      body(&(kernel.cpus + cpuSlot).pointee)
    }
    /// The remote call to every other CPU.
    func reapCountersElsewhere() {
      for cpu in kernel.units.indices where cpu != cpuSlot { (kernel.cpus + cpu).pointee.reap() }
    }
    // The task half: no call routed here creates, stops or reclasses a thread.
    func kick(process: UnsafeMutablePointer<ProcessCallState>) {}
    func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func exitCurrentThread(code: Int64) {}
    func terminated(process: UnsafeMutablePointer<ProcessCallState>) {}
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
  }
}

/// The test memory composition's no-capture creation entry point.
func sessionKernelSampleRing(
  _ context: UnsafeRawPointer?, _ ownerJob: UInt64, _ capacity: UInt64
) -> CounterSampleRingAllocation? {
  guard let context else { return nil }
  let kernel = Unmanaged<SessionKernel>.fromOpaque(context).takeUnretainedValue()
  return kernel.makeSampleRing(ownerJob: ownerJob, capacity: capacity)
}

/// The trap of one thread of `process` running on `cpu`: the entry
/// dispatcher in front of the kernel's performance-session and handle
/// providers. After a close the kernel settles the counter space, as its
/// close path does.
struct SessionGate: NativeGate {
  let isa: CallISA
  let kernel: SessionKernel
  let process: SessionKernel.Process
  var cpu = 0

  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    kernel.entries += 1
    let machine = kernel.machine(cpu: cpu)
    let calls = KernelCallContext(
      space: UnsafePointer(kernel.space), process: process, machine: machine)
    let sampleRingProvider = CounterSampleRingProvider(
      context: Unmanaged.passUnretained(kernel).toOpaque(), create: sessionKernelSampleRing)
    var provider = CallProviderRouter(
      first: PerformanceSessionCalls(
        context: KernelCounterContext(
          calls: calls, space: UnsafePointer(kernel.counters),
          sampleRingProvider: sampleRingProvider)),
      second: HandleCalls(context: calls))
    var scratch = [UInt64](repeating: 0, count: 16)
    let outcome = scratch.withUnsafeMutableBufferPointer { scratch in
      dispatchCall(
        isa: isa, savedPC: 0x1010, libraryCode: 0x1000..<0x2000, userRange: machine.userRange,
        number: number, registers: registers, scratch: scratch, provider: &provider)
    }
    if number == TarwinCall.handleClose { kernel.counters.pointee.settle(machine: machine) }
    guard case .returned(let result) = outcome else { return CallResult(status: 90 | 1 << 32) }
    return result
  }
}
