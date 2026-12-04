import Foundation
import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import TarwinCallKernel
import TarwinChannelCalls
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCKernel
import TarwinIPCObservers
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSched
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import Testing

// What the synchronous calls of section 16.4 run on in `ServiceKernelTests`:
// the kernel's object space, job tree, channel pool, service space, message
// areas and its context for the three calls (`KernelServiceContext`), and one
// production scheduler state (`BootstrapCPU`) per CPU. The machine under them
// is host threads: a kernel thread is a host thread bound to one CPU, and it
// executes only while its CPU's scheduler state runs it.

/// Two processes, a client and a server, on a kernel with synchronous calls.
final class ServiceKernel: @unchecked Sendable {
  typealias Process = UnsafeMutablePointer<ProcessCallState>
  typealias Services = KernelServiceContext<
    Machine, ChannelKernel.Memory, ServiceKernel.NoTransfers
  >
  static let threads = 8
  static let userRange: Range<UInt64> = 4096..<(1 << 47)

  let space: UnsafeMutablePointer<KernelObjectSpace>
  let koids: UnsafeMutablePointer<KoidSource>
  let tasks: UnsafeMutablePointer<KernelTaskSpace>
  let channels: UnsafeMutablePointer<KernelChannelSpace>
  let services: UnsafeMutablePointer<KernelServiceSpace<BootstrapCPU>>
  let cpus: UnsafeMutablePointer<BootstrapCPU>
  private(set) var areas: KernelServiceAreas! = nil
  private let graph: UnsafeMutablePointer<WaitPropagation>
  private let tables: UnsafeMutablePointer<KernelServiceTables>
  private(set) var client: Process! = nil
  private(set) var server: Process! = nil
  private var storage: [UnsafeMutableRawPointer] = []

  // Sleeping in a wait table, as the scheduler's sleep and wake.
  private let condition = NSCondition()
  private var ends: [WaitEnd?]
  private var blocked: [Bool]
  private var deadlines: [UInt64]

  // The CPUs. `holder` is the thread executing on each, 0 for none.
  private let gate = NSCondition()
  private var holder: [UInt64]
  private var cpuOf: [UInt64: Int] = [:]
  private enum Interrupt { case create(UInt64, UInt8), wake(UInt64) }
  private var interrupts: [[Interrupt]]
  private let flags = NSLock()
  private var work: [Bool]
  private let propagation = NSLock()
  private var base: [UInt64: UInt8] = [:]
  private var inherited: [UInt64: UInt8] = [:]
  private var trace: [[UInt64]]

  private func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    storage.append(UnsafeMutableRawPointer(buffer.baseAddress!))
    return buffer
  }

  init(cpus count: Int = 1, channels pool: Int = 8, handles: Int = 16) {
    let threads = Self.threads
    ends = Array(repeating: nil, count: threads)
    blocked = Array(repeating: false, count: threads)
    deadlines = Array(repeating: .max, count: threads)
    holder = Array(repeating: 0, count: count)
    interrupts = Array(repeating: [], count: count)
    work = Array(repeating: false, count: count)
    trace = Array(repeating: [], count: count)
    koids = .allocate(capacity: 1)
    koids.initialize(to: KoidSource())
    space = .allocate(capacity: 1)
    tasks = .allocate(capacity: 1)
    channels = .allocate(capacity: 1)
    services = .allocate(capacity: 1)
    graph = .allocate(capacity: 1)
    tables = .allocate(capacity: 1)
    cpus = .allocate(capacity: count)
    for index in 0..<count {
      (cpus + index).initialize(to: BootstrapCPU(now: 0, identity: UInt64(index + 1)))
    }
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
    space.initialize(
      to: KernelObjectSpace(
        koids: UnsafePointer(koids), readers: readers, addressWaits: queue(), objectWaits: queue(),
        eventSlots: slab(EventSlot.self, 2), eventHeaders: slab(ObjectHeader.self, 4),
        eventRecords: slab(EventEndpoints.self, 2), eventIndex: slab(Int.self, 4),
        waitPins: slab(WaitPin.self, threads), pinIndex: slab(Int.self, 16))!)
    let nodes = slab(JobNode.self, 1)
    nodes.initialize(repeating: JobNode())
    let members = slab(JobMember.self, 2)
    members.initialize(repeating: JobMember())
    let limits = JobLimits(
      processes: 2, threadsPerProcess: UInt32(threads), handlesPerProcess: UInt32(handles),
      footprint: .max, cpuShare: 100, maxQos: 5, jetsamBand: 6, ioRank: 0, entitlements: 0,
      denials: 0, killOnClose: false)
    tasks.initialize(
      to: KernelTaskSpace(
        space: UnsafePointer(space), rootLimits: limits, jobNodes: nodes, jobMembers: members,
        jobSlots: slab(JobSlot.self, 2), jobHeaders: slab(ObjectHeader.self, 2),
        jobOfNode: slab(Int.self, 1), processSlots: slab(ProcessSlot.self, 4),
        processHeaders: slab(ObjectHeader.self, 4),
        processStates: slab(ProcessCallState.self, 4), processOfMember: slab(Int.self, 2))!)
    space.pointee.bind(tasks: tasks)
    let messages = 4
    let queueBytes = 1024
    var buckets = 1
    while buckets < pool * 2 { buckets *= 2 }
    let lengths = slab(ChannelSize.self, pool * 2 * messages)
    lengths.initialize(repeating: ChannelSize())
    let bytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: pool * 2 * queueBytes, alignment: 16)
    storage.append(bytes.baseAddress!)
    channels.initialize(
      to: KernelChannelSpace(
        objects: UnsafePointer(space), koids: UnsafePointer(koids),
        channelSlots: slab(ChannelSlot.self, pool), channelHeaders: slab(ObjectHeader.self, pool * 2),
        channelPairs: slab(ChannelPair.self, pool), channelIndex: slab(Int.self, buckets),
        messages: messages, queueBytes: queueBytes, queueLengths: lengths, queueStorage: bytes,
        queueGrants: slab(ObjectGrant.self, pool * 2 * messages * 64),
        queueOwners: slab(UInt64.self, pool * 2 * messages),
        accounts: ChannelBufferAccounts(storage: slab(ChannelBufferAccount.self, 4))!)!)
    // One message area per thread slot: 128 bytes and four handles.
    let areaBytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: threads * 128, alignment: 8)
    storage.append(areaBytes.baseAddress!)
    areas = KernelServiceAreas(
      threads: slab(KernelServiceThread.self, threads), bytes: areaBytes,
      names: slab(UInt64.self, threads * 4),
      grants: slab(ObjectGrant.self, threads * 4))!
    let edges = slab(WaitPropagationSlot.self, 64)
    edges.initialize(repeating: WaitPropagationSlot())
    graph.initialize(
      to: WaitPropagation(
        storage: edges, waiterIndex: slab(Int.self, 64), ownerIndex: slab(Int.self, 64)))
    let bindings = 8
    services.initialize(
      to: KernelServiceSpace(
        channels: UnsafePointer(channels), koids: UnsafePointer(koids), tables: tables,
        locals: slab(KernelServiceLocal<BootstrapCPU>.self, count),
        workHeads: slab(Int.self, count),
        bindingSlots: slab(ServiceBindingSlot.self, bindings),
        bindingObjects: slab(ServiceBindingObjectStorage.self, bindings),
        work: slab(KernelServiceWork.self, bindings),
        parkSlots: slab(ServiceParkSlot.self, bindings),
        servingSlots: slab(ServiceParkSlot.self, bindings),
        queuedSlots: slab(QueuedServiceWaitSlot.self, 8),
        waiterSlots: slab(ServiceWaiterSlot<BootstrapCPU>.self, count * 4),
        activeSlots: slab(ActiveServiceCallSlot<BootstrapCPU>.self, count * 4))!)
    func process() -> Process {
      let slots = slab(ThreadSlot.self, 4)
      slots.initialize(repeating: ThreadSlot())
      return tasks.pointee.createProcess(
        in: tasks.pointee.rootJob, threads: slots, cells: slab(HandleCell.self, handles), salt: 5,
        machine: Machine(kernel: self, threadSlot: 0, objectWait: false))!
    }
    client = process()
    server = process()
  }

  deinit {
    for pointer in storage { pointer.deallocate() }
    space.deallocate()
    tasks.deallocate()
    channels.deallocate()
    services.deallocate()
    graph.deallocate()
    tables.deallocate()
    cpus.deallocate()
    koids.deallocate()
  }

  private func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

  private func context(_ process: Process) -> KernelCallContext<Machine> {
    KernelCallContext(
      space: UnsafePointer(space), process: process,
      machine: Machine(kernel: self, threadSlot: Self.threads - 1, objectWait: false))
  }

  /// A kernel channel with end A named in `first` and end B in `second`.
  /// Called before the threads that use it run.
  func channel(_ first: Process? = nil, _ second: Process? = nil, rights: UInt64? = nil)
    -> (a: Handle, b: Handle, endB: UnsafePointer<ObjectHeader>)
  {
    let all = TarwinRights.read | TarwinRights.write | TarwinRights.wait | TarwinRights.transfer
      | TarwinRights.duplicate
    let slot = channels.pointee.create(ownerJob: 1)!
    let ends = channels.pointee.ends(of: slot)
    func install(_ header: UnsafePointer<ObjectHeader>, _ process: Process) -> Handle {
      var calls = context(process)
      return calls.withWriter { table, _ in
        guard
          case .installed(let name) = table.install(
            header, rights: rights ?? all)
        else {
          Issue.record("a handle table was full")
          return Handle.invalid
        }
        return Handle(raw: name)
      }
    }
    let a = install(ends.a, first ?? client)
    let b = install(ends.b, second ?? server)
    channels.pointee.publish(slot, retire: { _ in Issue.record("an installed end was destroyed") })
    return (a, b, ends.b)
  }

  /// The koid of the channel end `handle` names in `process`.
  func koid(of handle: Handle, in process: Process) -> UInt64? {
    var calls = context(process)
    return calls.withWriter { table, lifecycle -> UInt64? in
      guard
        case .found(let grant) = table.reader.pinWithinEpoch(
          handle.raw, kind: TarwinKind.channel, need: 0)
      else { return nil }
      let koid = grant.header.pointee.koid
      grant.drop { lifecycle.retire($0) }
      return koid
    }
  }

  /// LibTessera for the kernel thread in `slot`, a thread of `process`.
  func tessera(_ process: Process, slot: Int, isa: CallISA) -> LibTessera<ServiceGate> {
    LibTessera(gate: ServiceGate(kernel: self, process: process, slot: slot, isa: isa))
  }

  // MARK: What a test reads

  /// The threads CPU `cpu` ran, in order, one entry per change.
  func ran(on cpu: Int) -> [UInt64] {
    gate.lock()
    defer { gate.unlock() }
    return trace[cpu]
  }

  /// Whether the thread in `slot` sleeps in a wait table.
  func isBlocked(_ slot: Int) -> Bool {
    condition.lock()
    defer { condition.unlock() }
    return blocked[slot]
  }

  /// The class the scheduler was last told the thread in `slot` inherits.
  func inheritedClass(of slot: Int) -> UInt8? {
    propagation.lock()
    defer { propagation.unlock() }
    return inherited[UInt64(slot + 1)]
  }

  /// Receivers parked on `cpu` for the service bound to `endpoint`.
  func parked(_ endpoint: UnsafePointer<ObjectHeader>, on cpu: Int) -> UInt32 {
    channels.pointee.withPair(endpoint) { pair in
      services.pointee.parked(endpoint: endpoint, pair: pair, cpu: UInt32(cpu))
    } ?? 0
  }

  // MARK: The CPUs. Everything below runs under `gate` unless it says so.

  private func drop(_ header: UnsafePointer<ObjectHeader>) {
    if header.pointee.release() == .destroy { _ = channels.pointee.destroy(header) }
  }

  private func takeWork(_ cpu: Int) -> Bool {
    flags.lock()
    defer { flags.unlock() }
    let had = work[cpu]
    work[cpu] = false
    return had
  }

  private func due(_ cpu: Int) -> Bool {
    flags.lock()
    let pending = work[cpu]
    flags.unlock()
    if pending || !interrupts[cpu].isEmpty { return true }
    return services.pointee.nextDeadline(on: UInt32(cpu)).map { $0 <= now() } ?? false
  }

  /// Take the CPU's pending interrupts: a thread made or woken, the service
  /// notification, the timer. The caller executes on `cpu` or it is idle.
  private func interrupt(_ cpu: Int) {
    for entry in interrupts[cpu] {
      switch entry {
      case .create(let thread, let qos):
        let created = cpus[cpu].create(id: thread, qos: qos)
        let woken = cpus[cpu].wake(thread, now: now())
        #expect(created && woken)
      case .wake(let thread): _ = cpus[cpu].wake(thread, now: now())
      }
    }
    interrupts[cpu] = []
    if takeWork(cpu) {
      services.pointee.runWork(
        cpu: &cpus[cpu], on: UInt32(cpu), now: now(), retire: { self.drop($0) },
        notify: { self.notify($0) })
    }
    if let deadline = services.pointee.nextDeadline(on: UInt32(cpu)), deadline <= now() {
      _ = services.pointee.expire(cpu: &cpus[cpu], on: UInt32(cpu), now: now())
    }
  }

  /// The CPU's thread stopped executing: run what its scheduler state runs,
  /// or the next thread it selects.
  private func dispatch(_ cpu: Int) {
    interrupt(cpu)
    var next = cpus[cpu].running
    if next == 0 { next = cpus[cpu].select(now: now(), yield: true) }
    holder[cpu] = next
    if next != 0, trace[cpu].last != next { trace[cpu].append(next) }
    gate.broadcast()
  }

  /// Wait until `thread` executes on `cpu`. A receiver still parked when
  /// `deadline` passes is withdrawn by its idle CPU's timer.
  private func waitForCPU(_ thread: UInt64, _ cpu: Int, deadline: UInt64 = .max) -> ServiceResume {
    var resume = ServiceResume.resumed
    while holder[cpu] != thread {
      if holder[cpu] == 0 {
        if due(cpu) {
          dispatch(cpu)
          continue
        }
        if deadline != .max, now() >= deadline {
          if services.pointee.withdraw(thread: thread, cpu: &cpus[cpu], on: UInt32(cpu), now: now())
          {
            resume = .timeout
          }
          dispatch(cpu)
          continue
        }
      }
      _ = gate.wait(until: Date(timeIntervalSinceNow: 0.001))
    }
    return resume
  }

  /// Run `body` as the kernel thread in `slot` on `cpu`, from the moment the
  /// CPU first runs it until it exits.
  func thread<T>(_ slot: Int, on cpu: Int = 0, qos: UInt8, _ body: @escaping () -> T) -> Running<T>
  {
    let id = UInt64(slot + 1)
    gate.lock()
    cpuOf[id] = cpu
    propagation.lock()
    base[id] = qos
    propagation.unlock()
    interrupts[cpu].append(.create(id, qos))
    gate.unlock()
    return Running {
      self.gate.lock()
      if self.holder[cpu] == 0 { self.dispatch(cpu) }
      _ = self.waitForCPU(id, cpu)
      self.gate.unlock()
      let value = body()
      self.gate.lock()
      self.interrupt(cpu)
      let slept = self.cpus[cpu].sleepRunning(now: self.now())
      #expect(slept)
      self.holder[cpu] = 0
      self.dispatch(cpu)
      self.gate.unlock()
      return value
    }
  }

  // MARK: The machine's side

  fileprivate func onCPU<R>(
    _ thread: UInt64, deadline: UInt64, _ body: (inout BootstrapCPU, UInt32) -> R
  ) -> (R, ServiceResume) {
    gate.lock()
    let cpu = cpuOf[thread]!
    precondition(holder[cpu] == thread, "a thread ran kernel code off its CPU")
    // Entering the kernel is a preemption point: a ready thread the
    // scheduler prefers runs first, unless this one runs on a lent context.
    interrupt(cpu)
    if cpus[cpu].charging == thread, cpus[cpu].select(now: now()) != thread {
      holder[cpu] = 0
      dispatch(cpu)
      _ = waitForCPU(thread, cpu)
    }
    gate.unlock()
    // Preemption is off: nothing else touches this CPU's state.
    let result = body(&cpus[cpu], UInt32(cpu))
    gate.lock()
    defer { gate.unlock() }
    interrupt(cpu)
    guard cpus[cpu].running != thread else { return (result, .resumed) }
    holder[cpu] = 0
    dispatch(cpu)
    return (result, waitForCPU(thread, cpu, deadline: deadline))
  }

  /// May run under a channel's lock: it only records the interrupt.
  fileprivate func notify(_ cpu: UInt32) {
    flags.lock()
    work[Int(cpu)] = true
    flags.unlock()
  }

  fileprivate func withPropagation<R>(
    _ body: (inout WaitPropagation, (UInt64) -> UInt8?, (UInt64, UInt8) -> Bool) -> R
  ) -> R {
    propagation.lock()
    defer { propagation.unlock() }
    return body(
      &graph.pointee, { self.base[$0] },
      {
        self.inherited[$0] = $1
        return true
      })
  }

  fileprivate func schedule(_ event: AddressChange, deadline: UInt64) {
    condition.lock()
    switch event {
    case .block(let ticket, _, _):
      blocked[ticket.slot] = true
      deadlines[ticket.slot] = deadline
      ends[ticket.slot] = nil
    case .move: break
    case .ready(let ticket, _, _, let reason):
      ends[ticket.slot] = reason
      condition.broadcast()
    }
    condition.unlock()
  }

  /// A thread sleeps in the object wait table: it gives its CPU up, and
  /// takes it back when the scheduler runs it after the wake.
  fileprivate func park(_ thread: UInt64, _ ticket: SleepTicket) -> WaitEnd {
    gate.lock()
    let cpu = cpuOf[thread]!
    interrupt(cpu)
    let slept = cpus[cpu].sleepRunning(now: now())
    #expect(slept)
    holder[cpu] = 0
    dispatch(cpu)
    gate.unlock()
    condition.lock()
    while ends[ticket.slot] == nil {
      let deadline = deadlines[ticket.slot]
      let now = self.now()
      if deadline == .max {
        condition.wait()
      } else if now < deadline {
        _ = condition.wait(until: Date(timeIntervalSinceNow: Double(deadline - now) / 1e9))
      } else {
        // The timer: the wait table decides whether it or a wake came first.
        condition.unlock()
        _ = space.pointee.objectWaits.pointee.finish(
          ticket, reason: .timeout, change: { self.schedule($0, deadline: .max) })
        condition.lock()
      }
    }
    let end = ends[ticket.slot]!
    ends[ticket.slot] = nil
    blocked[ticket.slot] = false
    condition.unlock()
    gate.lock()
    interrupts[cpu].append(.wake(thread))
    if holder[cpu] == 0 { dispatch(cpu) }
    _ = waitForCPU(thread, cpu)
    gate.unlock()
    return end
  }

  /// No message here is large enough to move by page transfer.
  struct NoTransfers: ChannelPageTransfers {
    var pageSize: UInt64 { 4096 }
    mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
      .internalFailure
    }
    mutating func readCopyOnWrite(
      _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
    ) -> Bool { false }
    mutating func releaseCopyOnWrite(_ token: UInt64) {}
  }

  struct Word: PinnedWaitWord {
    var physical: WaitAddress { WaitAddress(frame: 0, offset: 0) }
    func load() -> UInt64? { nil }
  }

  struct Machine: ServiceCallMachine {
    typealias CPU = BootstrapCPU
    let kernel: ServiceKernel
    let threadSlot: Int
    let objectWait: Bool
    var cpuSlot: Int { threadSlot }
    var thread: UInt64 { UInt64(threadSlot + 1) }
    var copy: ObjectKernel.Copy { ObjectKernel.Copy() }
    var userRange: Range<UInt64> { ServiceKernel.userRange }
    // No call here waits on an address.
    func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (Word) -> R) -> R? { nil }
    func critical<R>(_ body: () -> R) -> R { body() }
    func monotonic() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
    func schedule(_ event: AddressChange, deadline: UInt64) {
      kernel.schedule(event, deadline: deadline)
    }
    func park(_ ticket: SleepTicket) -> WaitEnd { kernel.park(thread, ticket) }
    func onCPU<R>(deadline: UInt64, _ body: (inout BootstrapCPU, UInt32) -> R)
      -> (R, ServiceResume)
    { kernel.onCPU(thread, deadline: deadline, body) }
    func withPropagation<R>(
      _ body: (inout WaitPropagation, (UInt64) -> UInt8?, (UInt64, UInt8) -> Bool) -> R
    ) -> R { kernel.withPropagation(body) }
    func notifyService(cpu: UInt32) { kernel.notify(cpu) }
    func objectInfo(
      _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
      bytesAvailable: UInt64
    ) -> ObjectInfoOutcome { .unsupported }
    // A channel's end and its last close go to the channel pool, as in the
    // kernel's own machine.
    func destroy(_ header: UnsafePointer<ObjectHeader>) {
      _ = kernel.channels.pointee.destroy(header)
    }
    func lastHandleClosed(koid: UInt64, kind: UInt32) {
      if kind == TarwinKind.channel { kernel.channels.pointee.lastHandleClosed(koid: koid) }
    }
    func invalidated(process: UInt64, name: UInt64) {}
    func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {}
    // These tests end no process and make no thread object.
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

/// The kernel's providers for the synchronous calls and for handles, each
/// over the service context, behind the composition's copy of an argument
/// block. The process's memory is the test's own.
struct ServiceProvider: CallProvider {
  var calls: BlockingChannelCalls<ServiceKernel.Services>
  var receives: ServiceReceiveCalls<ServiceKernel.Services>
  var replies: ServiceReplyCalls<ServiceKernel.Services>
  var handles: HandleCalls<ServiceKernel.Services>

  func argumentCount(for number: UInt64) -> UInt32? {
    calls.argumentCount(for: number) ?? receives.argumentCount(for: number)
      ?? replies.argumentCount(for: number) ?? handles.argumentCount(for: number)
  }
  func copyUserWords(from address: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard let from = UnsafePointer<UInt64>(bitPattern: UInt(address)) else { return false }
    for index in into.indices { into[index] = from[index] }
    return true
  }
  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    if calls.argumentCount(for: number) != nil {
      return calls.invoke(number: number, words: words)
    }
    if receives.argumentCount(for: number) != nil {
      return receives.invoke(number: number, words: words)
    }
    if replies.argumentCount(for: number) != nil {
      return replies.invoke(number: number, words: words)
    }
    return handles.invoke(number: number, words: words)
  }
}

/// The trap of one kernel thread: the entry dispatcher in front of the
/// providers, over the kernel's service context for this call.
struct ServiceGate: NativeGate {
  let kernel: ServiceKernel
  let process: ServiceKernel.Process
  let slot: Int
  let isa: CallISA
  var entries = 0

  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    entries += 1
    let context = ServiceKernel.Services(
      calls: KernelCallContext(
        space: UnsafePointer(kernel.space), process: process,
        machine: ServiceKernel.Machine(kernel: kernel, threadSlot: slot, objectWait: true)),
      services: UnsafePointer(kernel.services), areas: kernel.areas,
      memory: ChannelKernel.Memory(), transfers: ServiceKernel.NoTransfers())
    var provider = ServiceProvider(
      calls: BlockingChannelCalls(context: context),
      receives: ServiceReceiveCalls(context: context),
      replies: ServiceReplyCalls(context: context), handles: HandleCalls(context: context))
    var scratch = [UInt64](repeating: 0, count: 16)
    let outcome = scratch.withUnsafeMutableBufferPointer { scratch in
      dispatchCall(
        isa: isa, savedPC: 0x1010, libraryCode: 0x1000..<0x2000,
        userRange: ServiceKernel.userRange, number: number, registers: registers,
        scratch: scratch, provider: &provider)
    }
    guard case .returned(let result) = outcome else { return CallResult(status: 90 | 1 << 32) }
    return result
  }
}
