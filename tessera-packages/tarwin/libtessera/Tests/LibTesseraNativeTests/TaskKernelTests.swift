import Foundation
import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import Testing

// Section 31 rows "Processes and jobs" and "Threads and synchronization"
// against the kernel's own task space: the job tree, the process and thread
// objects, each process's handle table and lifecycle are the kernel's
// (`TarwinCallKernel`: `KernelTaskSpace`, `KernelThreadSpace`,
// `KernelTaskContext`), reached through the entry dispatcher and the job,
// process and thread providers. The test supplies what a machine supplies: a
// scheduler that takes a stopped thread off its CPU and reports it, and the
// launch path that creates a process in a job.

/// The scheduler and launch path of a machine with no CPUs of its own.
final class TaskKernel: @unchecked Sendable {
  typealias Process = UnsafeMutablePointer<ProcessCallState>
  let space: UnsafeMutablePointer<KernelObjectSpace>
  let koids: UnsafeMutablePointer<KoidSource>
  let tasks: UnsafeMutablePointer<KernelTaskSpace>
  let threads: UnsafeMutablePointer<KernelThreadSpace>
  private let lock = NSLock()
  private var storage: [UnsafeMutableRawPointer] = []
  private var ends: [WaitEnd?] = Array(repeating: nil, count: 4)
  private var stops: [(thread: UInt64, process: Process, code: Int64)] = []
  private var kickedProcesses: [UInt64] = []
  private var endedProcesses: [UInt64] = []
  private var runnable: [UInt64] = []
  private var owners: [(thread: UInt64, process: Process)] = []
  private var regate: [Process] = []
  private var applied: [(thread: UInt64, policy: ThreadPolicy)] = []
  private var reservations: Set<UInt64> = []
  private var departure: DispatchSemaphore?

  private func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    storage.append(UnsafeMutableRawPointer(buffer.baseAddress!))
    return buffer
  }

  init(rootLimits: JobLimits) {
    let jobs = 8, processes = 8, threadObjects = 16, events = 2, waiters = 4
    koids = .allocate(capacity: 1)
    koids.initialize(to: KoidSource())
    space = .allocate(capacity: 1)
    tasks = .allocate(capacity: 1)
    threads = .allocate(capacity: 1)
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
        space: UnsafePointer(space), rootLimits: rootLimits, jobNodes: nodes, jobMembers: members,
        jobSlots: slab(JobSlot.self, jobs * 2), jobHeaders: slab(ObjectHeader.self, jobs * 2),
        jobOfNode: slab(Int.self, jobs), processSlots: slab(ProcessSlot.self, processes * 2),
        processHeaders: slab(ObjectHeader.self, processes * 2),
        processStates: slab(ProcessCallState.self, processes * 2),
        processOfMember: slab(Int.self, processes))!)
    space.pointee.bind(tasks: tasks)
    threads.initialize(
      to: KernelThreadSpace(
        space: UnsafePointer(space), threadSlots: slab(ThreadPoolSlot.self, threadObjects),
        threadHeaders: slab(ObjectHeader.self, threadObjects),
        threadRecords: slab(ThreadExecution.self, threadObjects))!)
    tasks.pointee.bind(threads: threads)
  }

  deinit {
    for pointer in storage { pointer.deallocate() }
    space.deallocate()
    tasks.deallocate()
    threads.deallocate()
    koids.deallocate()
  }

  static let wide = JobLimits(
    processes: 8, threadsPerProcess: 8, handlesPerProcess: 32, footprint: .max, cpuShare: 100,
    maxQos: 5, jetsamBand: 6, ioRank: 0, entitlements: .max, denials: 0, killOnClose: false)

  private func machine(_ process: Process? = nil) -> Machine {
    Machine(kernel: self, threadSlot: 0, objectWait: false, thread: 0, process: process)
  }

  /// The launch path (Tarwin §11.2 step 1): a process with no thread in the
  /// job `job` names in `parent`'s table (the root job when nil). Nil when
  /// the job does not admit it.
  func launch(
    in job: Handle? = nil, of parent: Process? = nil, entitlements: UInt64 = 0
  ) -> Process? {
    var header = tasks.pointee.rootJob
    if let job, let parent {
      var context = KernelCallContext(
        space: UnsafePointer(space), process: parent, machine: machine(parent))
      guard case .value(let found) = context.withObject(named: job.raw, need: 0, { $0 }) else {
        return nil
      }
      header = found
    }
    let slots = slab(ThreadSlot.self, 8)
    slots.initialize(repeating: ThreadSlot())
    return tasks.pointee.createProcess(
      in: header, threads: slots, cells: slab(HandleCell.self, 32), salt: 5,
      executableEntitlements: entitlements, machine: machine())
  }

  /// Give `holder` the handle a launch completion carries for `process`.
  func handle(to process: Process, in holder: Process) -> Handle {
    let name = holder.pointee.withTable(space: UnsafePointer(space), machine: machine(holder)) {
      table, _ -> UInt64 in
      guard
        case .installed(let name) = table.install(
          process.pointee.header, rights: TarwinRights.defaultCreated)
      else { return 0 }
      return name
    }
    return Handle(raw: name)
  }

  /// LibTessera for the thread `thread` (a thread identifier, or zero for a
  /// call the kernel makes on the process's behalf before it has a thread).
  func tessera(_ process: Process, thread: UInt64 = 0, isa: CallISA = .aarch64)
    -> LibTessera<TaskGate>
  {
    LibTessera(gate: TaskGate(kernel: self, process: process, thread: thread, isa: isa))
  }

  /// What the scheduler would do with `thread` before it next runs user code.
  func gate(_ thread: UInt64, of process: Process) -> ThreadGate {
    tasks.pointee.gate(thread: thread, of: process)
  }

  var kicked: [UInt64] { lock.withLock { kickedProcesses } }
  var ended: [UInt64] { lock.withLock { endedProcesses } }
  var started: [UInt64] { lock.withLock { runnable } }
  var policies: [(thread: UInt64, policy: ThreadPolicy)] { lock.withLock { applied } }

  /// Drives the read epoch until every destroyed object's storage is back.
  func settle() {
    while space.pointee.reclaimer.outstandingCount != 0 { _ = space.pointee.reclaim(limit: 8) }
  }

  /// Runs `body`, which ends in a call that never returns, on a host thread
  /// standing for the kernel thread, and waits for that thread to be taken
  /// off its CPU for good.
  func departs(_ body: @escaping () -> Void) -> Bool {
    struct Body: @unchecked Sendable { let run: () -> Void }
    let gone = DispatchSemaphore(value: 0)
    lock.withLock { departure = gone }
    let job = Body(run: body)
    Thread.detachNewThread { job.run() }
    return gone.wait(timeout: .now() + 20) == .success
  }

  /// The switch path: every thread told to stop leaves its CPU, and the task
  /// space is told once nothing uses its stacks. True when `caller` was one.
  fileprivate func reschedule(caller: UInt64, of process: Process) -> Bool {
    var callerStopped = false
    // A kicked process's threads take the gate again; the ones it turns away
    // for good leave like any stopped thread.
    let kicked: [Process] = lock.withLock {
      defer { regate.removeAll() }
      return regate
    }
    for target in kicked {
      let members = lock.withLock { owners.filter { $0.process == target } }
      for member in members where tasks.pointee.gate(thread: member.thread, of: target) == .stop {
        lock.withLock { stops.append((member.thread, target, 0)) }
      }
    }
    while true {
      let next: (thread: UInt64, process: Process, code: Int64)? = lock.withLock {
        stops.isEmpty ? nil : stops.removeFirst()
      }
      guard let next else { break }
      if tasks.pointee.threadStopped(
        next.thread, of: next.process, code: next.code, machine: machine(next.process)),
        next.thread == caller, next.process == process
      {
        callerStopped = true
      }
    }
    return callerStopped
  }

  fileprivate func leaveIfDeparting() {
    let gone: DispatchSemaphore? = lock.withLock {
      defer { departure = nil }
      return departure
    }
    guard let gone else { return }
    gone.signal()
    Thread.exit()
  }

  fileprivate func schedule(_ event: AddressChange) {
    lock.withLock {
      switch event {
      case .block(let ticket, _, _): ends[ticket.slot] = nil
      case .move: break
      case .ready(let ticket, _, _, let reason): ends[ticket.slot] = reason
      }
    }
  }

  /// No thread sleeps here: a wait that is not satisfied ends at its deadline.
  fileprivate func park(_ ticket: SleepTicket, queue: UnsafePointer<AddressQueue>) -> WaitEnd {
    if lock.withLock({ ends[ticket.slot] }) == nil {
      _ = queue.pointee.finish(ticket, reason: .timeout, change: { self.schedule($0) })
    }
    return lock.withLock {
      defer { ends[ticket.slot] = nil }
      return ends[ticket.slot] ?? .timeout
    }
  }

  struct Machine: CallMachine {
    let kernel: TaskKernel
    let threadSlot: Int
    let objectWait: Bool
    /// The calling thread and its process.
    let thread: UInt64
    let process: Process?
    var cpuSlot: Int { threadSlot }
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
    func park(_ ticket: SleepTicket) -> WaitEnd {
      kernel.park(
        ticket,
        queue: objectWait ? kernel.space.pointee.objectWaits : kernel.space.pointee.addressWaits)
    }
    func objectInfo(
      _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
      bytesAvailable: UInt64
    ) -> ObjectInfoOutcome { .unsupported }
    func destroy(_ header: UnsafePointer<ObjectHeader>) {}
    func lastHandleClosed(koid: UInt64, kind: UInt32) {}
    func invalidated(process: UInt64, name: UInt64) {}
    func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {}
    func kick(process: UnsafeMutablePointer<ProcessCallState>) {
      let koid = process.pointee.koid
      kernel.lock.withLock {
        kernel.kickedProcesses.append(koid)
        kernel.regate.append(process)
      }
    }
    func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
      kernel.lock.withLock { kernel.stops.append((thread, process, 0)) }
    }
    func exitCurrentThread(code: Int64) {
      guard let process else { return }
      kernel.lock.withLock { kernel.stops.append((thread, process, code)) }
    }
    func terminated(process: UnsafeMutablePointer<ProcessCallState>) {
      let koid = process.pointee.koid
      kernel.lock.withLock { kernel.endedProcesses.append(koid) }
    }
    /// The stack and control block are taken as mapped: the memory manager's
    /// side of `Thread.create` is `MemoryKernelTests`' subject.
    func prepareThread(
      _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
      of process: UnsafeMutablePointer<ProcessCallState>
    ) -> ThreadPreparation { .ready }
    func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
      kernel.lock.withLock {
        kernel.runnable.append(thread)
        kernel.owners.append((thread, process))
      }
    }
    /// The scheduler's admission: the realtime class needs a reservation.
    func apply(
      _ policy: ThreadPolicy, toThread thread: UInt64,
      of process: UnsafeMutablePointer<ProcessCallState>
    ) -> ThreadApplyResult {
      kernel.lock.withLock {
        switch policy {
        case .qos(5): guard kernel.reservations.contains(thread) else { return .unsupported }
        case .qos: break
        case .realtime: kernel.reservations.insert(thread)
        }
        kernel.applied.append((thread, policy))
        return .ok
      }
    }
  }
}

/// The trap of one thread: the entry dispatcher in front of the job,
/// process, thread, handle and object-wait providers over the kernel's
/// contexts for this call, then the switch path.
struct TaskGate: NativeGate {
  typealias Tasks = KernelTaskContext<TaskKernel.Machine>
  typealias Objects = KernelCallContext<TaskKernel.Machine>
  let kernel: TaskKernel
  let process: TaskKernel.Process
  let thread: UInt64
  let isa: CallISA
  var entries = 0

  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    entries += 1
    let machine = TaskKernel.Machine(
      kernel: kernel, threadSlot: 0, objectWait: number == TarwinCall.objectWait, thread: thread,
      process: process)
    let tasks = Tasks(tasks: kernel.tasks, process: process, thread: thread, machine: machine)
    let objects = Objects(space: UnsafePointer(kernel.space), process: process, machine: machine)
    var provider = CallProviderRouter(
      first: JobControlCalls(context: tasks),
      second: CallProviderRouter(
        first: ProcessControlCalls(context: tasks),
        second: CallProviderRouter(
          first: ProcessCurrentCalls(context: tasks),
          second: CallProviderRouter(
            first: ProcessExitCalls(context: tasks),
            second: CallProviderRouter(
              first: ThreadCurrentCalls(context: tasks),
              second: CallProviderRouter(
                first: ThreadExitCalls(context: tasks),
                second: CallProviderRouter(
                  first: ThreadCreationCalls(context: tasks),
                  second: CallProviderRouter(
                    first: ThreadManagementCalls(context: tasks),
                    second: CallProviderRouter(
                      first: ThreadCalls(context: objects),
                      second: CallProviderRouter(
                        first: HandleCalls(context: objects),
                        second: ObjectWaitCalls(context: objects)))))))))))
    var scratch = [UInt64](repeating: 0, count: 16)
    let outcome = scratch.withUnsafeMutableBufferPointer { scratch in
      dispatchCall(
        isa: isa, savedPC: 0x1010, libraryCode: 0x1000..<0x2000, userRange: machine.userRange,
        number: number, registers: registers, scratch: scratch, provider: &provider)
    }
    // A thread the call stopped never returns to user mode.
    if kernel.reschedule(caller: thread, of: process) { kernel.leaveIfDeparting() }
    guard case .returned(let result) = outcome else { return CallResult(status: 90 | 1 << 32) }
    return result
  }
}

private func code(_ body: () throws -> Void) -> ErrorCode? {
  do {
    try body()
    return nil
  } catch let error as TesseraError {
    return error.code
  } catch {
    return .internal
  }
}

private func policy(
  processes: UInt32, threads: UInt32 = 0, handles: UInt32 = 0, maxQos: Qos = .userInteractive,
  flags: JobPolicy.Flags = []
) -> JobPolicy {
  var policy = JobPolicy()
  policy.maxProcesses = processes
  policy.maxThreads = threads
  policy.maxHandlesPerProcess = handles
  policy.maxQos = maxQos.rawValue
  policy.flags = flags
  return policy
}

extension LibTessera where G == TaskGate {
  /// A thread created and started through the train-private pair, with its
  /// handle and identifier.
  fileprivate mutating func runningThread() throws -> (handle: Handle, id: UInt64) {
    let handle = try threadCreate(
      entry: 0x40_0000, argument: 7, stackBase: 0x7000_0000, stackSize: 1 << 20,
      threadControlBlock: 0x6000_0000)
    try threadStart(handle)
    return (handle, try threadId(handle))
  }

  // What a handle names, asked without disturbing the caller's own value.
  fileprivate func hasTerminated(_ handle: Handle) -> Bool {
    var copy = self
    return (try? copy.objectWait(handle, signals: .terminated, deadline: 0))?.contains(.terminated)
      ?? false
  }
  fileprivate func kind(_ handle: Handle) -> ObjectType? {
    var copy = self
    return try? copy.handleInfo(handle).type
  }
  fileprivate func koid(_ handle: Handle) -> UInt64? {
    var copy = self
    return try? copy.handleInfo(handle).objectId
  }
  fileprivate func identifier(_ thread: Handle) -> UInt64? {
    var copy = self
    return try? copy.threadId(thread)
  }
}

private var taskISAs: [CallISA] { [.aarch64, .x64, .rv64] }

@Test func aJobIsCreatedUnderItsParentAndOnlyTighter() throws {
  for isa in taskISAs {
    let kernel = TaskKernel(rootLimits: TaskKernel.wide)
    let launcher = try #require(kernel.launch())
    var tessera = kernel.tessera(launcher, isa: isa)
    let root = kernel.rootHandle(in: launcher)
    let before = kernel.tasks.pointee.jobCount

    let child = try tessera.jobCreate(parent: root, policy: policy(processes: 2, maxQos: .utility))
    #expect(tessera.kind(child) == ObjectType.job)
    #expect(kernel.tasks.pointee.jobCount == before + 1)

    // A child's policy may not exceed its parent's on any axis.
    #expect(
      code { _ = try tessera.jobCreate(parent: child, policy: policy(processes: 3, maxQos: .utility)) }
        == .accessDenied)
    #expect(
      code {
        _ = try tessera.jobCreate(parent: child, policy: policy(processes: 1, maxQos: .userInitiated))
      } == .accessDenied)
    #expect(kernel.tasks.pointee.jobCount == before + 1)
    let grandchild = try tessera.jobCreate(
      parent: child, policy: policy(processes: 1, maxQos: .background))

    // The job admits what its policy says and no more.
    #expect(kernel.launch(in: grandchild, of: launcher) != nil)
    #expect(kernel.launch(in: grandchild, of: launcher) == nil)
    #expect(kernel.launch(in: child, of: launcher) != nil)
    #expect(kernel.launch(in: child, of: launcher) == nil)

    // Setting a policy only tightens.
    #expect(
      code { try tessera.jobSetPolicy(child, policy: policy(processes: 4, maxQos: .utility)) }
        == .accessDenied)
    try tessera.jobSetPolicy(child, policy: policy(processes: 2, maxQos: .background))
    #expect(
      code { try tessera.jobSetPolicy(child, policy: policy(processes: 2, maxQos: .utility)) }
        == .accessDenied)

    // Managing a job takes Manage, and a job handle.
    let inspectOnly = try tessera.handleDuplicate(child, rights: .inspect)
    #expect(code { try tessera.jobKill(inspectOnly) } == .accessDenied)
    #expect(
      code { _ = try tessera.jobCreate(parent: inspectOnly, policy: policy(processes: 1)) }
        == .accessDenied)
    let own = tessera.processCurrent()
    #expect(code { try tessera.jobKill(own) } == .wrongType)
    #expect(code { try tessera.jobFreeze(Handle(raw: 0x7777)) } == .invalidHandle)
  }
}

@Test func killingAJobEndsEveryProcessBeneathIt() throws {
  let kernel = TaskKernel(rootLimits: TaskKernel.wide)
  let launcher = try #require(kernel.launch())
  var tessera = kernel.tessera(launcher)
  let root = kernel.rootHandle(in: launcher)
  let outer = try tessera.jobCreate(parent: root, policy: policy(processes: 4))
  let inner = try tessera.jobCreate(parent: outer, policy: policy(processes: 2))
  let first = try #require(kernel.launch(in: outer, of: launcher))
  let second = try #require(kernel.launch(in: inner, of: launcher))
  let firstHandle = kernel.handle(to: first, in: launcher)
  let secondHandle = kernel.handle(to: second, in: launcher)
  var inFirst = kernel.tessera(first)
  var inSecond = kernel.tessera(second)
  let a = try inFirst.runningThread()
  let b = try inSecond.runningThread()
  #expect(kernel.gate(a.id, of: first) == .dispatch)
  #expect(!tessera.hasTerminated(firstHandle))
  #expect(!tessera.hasTerminated(outer))

  try tessera.jobKill(outer)

  // Both processes, the one in the nested job included, are gone, and the
  // jobs they emptied for good say so.
  #expect(tessera.hasTerminated(firstHandle))
  #expect(tessera.hasTerminated(secondHandle))
  #expect(tessera.hasTerminated(outer))
  #expect(tessera.hasTerminated(inner))
  #expect(Set(kernel.ended) == [first.pointee.koid, second.pointee.koid])
  // A killed job admits nothing, and the launcher itself is untouched.
  #expect(kernel.launch(in: outer, of: launcher) == nil)
  let own = tessera.processCurrent()
  #expect(!tessera.hasTerminated(own))
  #expect(kernel.gate(a.id, of: first) != .dispatch)
  #expect(kernel.gate(b.id, of: second) != .dispatch)
}

@Test func aFrozenJobHoldsItsThreadsUntilItIsThawed() throws {
  let kernel = TaskKernel(rootLimits: TaskKernel.wide)
  let launcher = try #require(kernel.launch())
  var tessera = kernel.tessera(launcher)
  let job = try tessera.jobCreate(parent: kernel.rootHandle(in: launcher), policy: policy(processes: 2))
  let child = try #require(kernel.launch(in: job, of: launcher))
  var inChild = kernel.tessera(child)
  let thread = try inChild.runningThread()
  #expect(kernel.gate(thread.id, of: child) == .dispatch)

  try tessera.jobFreeze(job)
  #expect(kernel.gate(thread.id, of: child) == .hold)
  #expect(kernel.kicked.contains(child.pointee.koid))
  // Freezing a frozen job changes nothing.
  try tessera.jobFreeze(job)
  #expect(kernel.gate(thread.id, of: child) == .hold)

  try tessera.jobThaw(job)
  #expect(kernel.gate(thread.id, of: child) == .dispatch)
  try tessera.jobThaw(job)
  #expect(kernel.gate(thread.id, of: child) == .dispatch)
  #expect(!tessera.hasTerminated(kernel.handle(to: child, in: launcher)))
}

@Test func aProcessIsSuspendedResumedAndKilledThroughItsHandle() throws {
  for isa in taskISAs {
    let kernel = TaskKernel(rootLimits: TaskKernel.wide)
    let launcher = try #require(kernel.launch())
    var tessera = kernel.tessera(launcher, isa: isa)
    let child = try #require(kernel.launch())
    let handle = kernel.handle(to: child, in: launcher)
    var inChild = kernel.tessera(child, isa: isa)
    let thread = try inChild.runningThread()

    try tessera.processSuspend(handle)
    #expect(kernel.gate(thread.id, of: child) == .hold)
    try tessera.processResume(handle)
    #expect(kernel.gate(thread.id, of: child) == .dispatch)

    // Without Manage the process is out of reach.
    let waitOnly = try tessera.handleDuplicate(handle, rights: .wait)
    #expect(code { try tessera.processKill(waitOnly) } == .accessDenied)
    #expect(code { try tessera.processSuspend(waitOnly) } == .accessDenied)
    #expect(!tessera.hasTerminated(waitOnly))

    try tessera.processKill(handle)
    #expect(tessera.hasTerminated(waitOnly))
    #expect(kernel.ended == [child.pointee.koid])
    // Killing what is already dead is not an error; its handle stays valid.
    try tessera.processKill(handle)
    #expect(tessera.kind(handle) == ObjectType.process)
  }
}

@Test func processCurrentAndThreadCurrentAreBorrowedHandlesOfTheCaller() throws {
  let kernel = TaskKernel(rootLimits: TaskKernel.wide)
  let process = try #require(kernel.launch())
  var boot = kernel.tessera(process)
  let thread = try boot.runningThread()
  var tessera = kernel.tessera(process, thread: thread.id)

  let own = tessera.processCurrent()
  #expect(tessera.kind(own) == ObjectType.process)
  #expect(tessera.koid(own) == process.pointee.koid)
  // Asking again names the same handle: nothing accumulates in the table.
  let again = tessera.processCurrent()
  #expect(again == own)

  let current = tessera.threadCurrent()
  #expect(tessera.kind(current) == ObjectType.thread)
  #expect(tessera.identifier(current) == thread.id)
  let sameThread = tessera.threadCurrent()
  #expect(sameThread == current)
  #expect(tessera.identifier(thread.handle) == thread.id)
  #expect(code { _ = try tessera.threadId(own) } == .wrongType)
}

@Test func aThreadRunsOnlyOnceStartedAndStopsWhenKilled() throws {
  for isa in taskISAs {
    let kernel = TaskKernel(rootLimits: TaskKernel.wide)
    let process = try #require(kernel.launch())
    var tessera = kernel.tessera(process, isa: isa)
    let keeper = try tessera.runningThread()

    let created = try tessera.threadCreate(
      entry: 0x40_0000, argument: 1, stackBase: 0x7000_0000, stackSize: 1 << 20,
      threadControlBlock: 0x6000_0000)
    let id = try tessera.threadId(created)
    #expect(kernel.threads.pointee.threadCount == 2)
    // Created is not runnable, and cannot be killed before it ever ran.
    #expect(!kernel.started.contains(id))
    #expect(kernel.gate(id, of: process) != .dispatch)
    #expect(code { try tessera.threadKill(created) } == .badState)

    try tessera.threadStart(created)
    #expect(kernel.started.contains(id))
    #expect(kernel.gate(id, of: process) == .dispatch)
    #expect(code { try tessera.threadStart(created) } == .badState)
    #expect(!tessera.hasTerminated(created))

    try tessera.threadKill(created)
    #expect(tessera.hasTerminated(created))
    #expect(code { try tessera.threadKill(created) } == .badState)
    #expect(code { try tessera.threadSetQos(created, qos: .utility) } == .badState)
    // The process outlives one of its threads.
    #expect(kernel.ended.isEmpty)
    #expect(kernel.gate(keeper.id, of: process) == .dispatch)

    // The thread's storage returns once its last handle is closed.
    try tessera.handleClose(created)
    kernel.settle()
    #expect(kernel.threads.pointee.threadCount == 1)
  }
}

@Test func aThreadsSchedulingFollowsTheJobCeilingAndTheRealtimeEntitlement() throws {
  let kernel = TaskKernel(rootLimits: TaskKernel.wide)
  let launcher = try #require(kernel.launch())
  var manager = kernel.tessera(launcher)
  let capped = try manager.jobCreate(
    parent: kernel.rootHandle(in: launcher), policy: policy(processes: 1, maxQos: .utility))

  // A job's ceiling bounds the class a thread may ask for.
  let bounded = try #require(kernel.launch(in: capped, of: launcher))
  var inBounded = kernel.tessera(bounded)
  let low = try inBounded.runningThread()
  try inBounded.threadSetQos(low.handle, qos: .background)
  #expect(code { try inBounded.threadSetQos(low.handle, qos: .userInitiated) } == .accessDenied)
  #expect(kernel.policies.last?.thread == low.id)
  #expect(kernel.policies.last?.policy == .qos(UInt8(Qos.background.rawValue)))

  // A deadline reservation takes the entitlement.
  let reservation = RealtimePolicy(period: 10_000_000, computation: 1_000_000, constraint: 5_000_000)
  let plain = try #require(kernel.launch())
  var inPlain = kernel.tessera(plain)
  let ordinary = try inPlain.runningThread()
  #expect(code { try inPlain.threadSetRealtime(ordinary.handle, policy: reservation) } == .notEntitled)

  let entitled = try #require(kernel.launch(entitlements: TarwinEntitlement.schedulingRealtime))
  var inEntitled = kernel.tessera(entitled)
  let audio = try inEntitled.runningThread()
  // The realtime class without a reservation is not something to apply.
  #expect(code { try inEntitled.threadSetQos(audio.handle, qos: .realtime) } == .unsupported)
  try inEntitled.threadSetRealtime(audio.handle, policy: reservation)
  #expect(
    kernel.policies.last?.policy
      == .realtime(
        period: reservation.period, computation: reservation.computation,
        constraint: reservation.constraint))
  try inEntitled.threadSetQos(audio.handle, qos: .realtime)

  // A reservation that can never be met is refused before the kernel.
  let entries = inEntitled.gate.entries
  let impossible = RealtimePolicy(period: 1_000, computation: 2_000, constraint: 3_000)
  #expect(code { try inEntitled.threadSetRealtime(audio.handle, policy: impossible) } == .invalidArgument)
  #expect(inEntitled.gate.entries == entries)
}

@Test func theLastThreadsExitEndsTheProcess() throws {
  let kernel = TaskKernel(rootLimits: TaskKernel.wide)
  let launcher = try #require(kernel.launch())
  var watcher = kernel.tessera(launcher)
  let process = try #require(kernel.launch())
  let handle = kernel.handle(to: process, in: launcher)
  var boot = kernel.tessera(process)
  let first = try boot.runningThread()
  let second = try boot.runningThread()

  // One thread leaves: it is gone, the process is not.
  #expect(
    kernel.departs {
      var tessera = kernel.tessera(process, thread: first.id)
      tessera.threadExit(code: 3)
    })
  #expect(boot.hasTerminated(first.handle))
  #expect(!boot.hasTerminated(second.handle))
  #expect(!watcher.hasTerminated(handle))
  #expect(kernel.gate(second.id, of: process) == .dispatch)

  // The last one leaves: the process terminates with it.
  #expect(
    kernel.departs {
      var tessera = kernel.tessera(process, thread: second.id)
      tessera.threadExit(code: 4)
    })
  #expect(watcher.hasTerminated(handle))
  #expect(kernel.ended == [process.pointee.koid])
}

@Test func processExitStopsEveryThreadOfTheProcess() throws {
  let kernel = TaskKernel(rootLimits: TaskKernel.wide)
  let launcher = try #require(kernel.launch())
  var watcher = kernel.tessera(launcher)
  let process = try #require(kernel.launch())
  let handle = kernel.handle(to: process, in: launcher)
  let bystander = try #require(kernel.launch())
  let bystanderHandle = kernel.handle(to: bystander, in: launcher)
  var boot = kernel.tessera(process)
  let first = try boot.runningThread()
  let second = try boot.runningThread()
  var other = kernel.tessera(bystander)
  let unrelated = try other.runningThread()
  // The watcher keeps its own view of the threads' fate through the process.
  #expect(!watcher.hasTerminated(handle))

  #expect(
    kernel.departs {
      var tessera = kernel.tessera(process, thread: first.id)
      tessera.processExit(code: 9)
    })

  #expect(watcher.hasTerminated(handle))
  #expect(kernel.ended == [process.pointee.koid])
  #expect(kernel.gate(second.id, of: process) != .dispatch)
  // Another process is not touched.
  #expect(!watcher.hasTerminated(bystanderHandle))
  #expect(kernel.gate(unrelated.id, of: bystander) == .dispatch)
}

extension TaskKernel {
  /// Give `holder` a handle to the root job, as the first process is given.
  func rootHandle(in holder: Process) -> Handle {
    let name = holder.pointee.withTable(
      space: UnsafePointer(space),
      machine: Machine(kernel: self, threadSlot: 0, objectWait: false, thread: 0, process: holder)
    ) { table, _ -> UInt64 in
      guard
        case .installed(let name) = table.install(
          tasks.pointee.rootJob, rights: TarwinRights.defaultCreated)
      else { return 0 }
      return name
    }
    return Handle(raw: name)
  }
}
