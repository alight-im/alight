import Foundation
import Synchronization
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
import XCTest

/// One CPU's unit: counters that advance when the test says events
/// happened in user mode or in the kernel.
final class Unit {
  var selections: [CounterSelection?]
  var values: [UInt64]
  var running: [Bool]
  /// Whether this test unit can interrupt on overflow. The default machine
  /// can; tests that need the no-interrupt admission rule can clear it.
  var hasOverflowInterrupt = true
  /// Counter slots whose overflow interrupt is pending in the test machine.
  var overflowPending: UInt64 = 0
  /// Whether this test unit models a statistical profiling extension.
  var hasStatisticalSampling = false
  var detachedSampling: [Bool]
  var samplingPending: UInt64 = 0
  var preciseSamples: [[PreciseSample]]
  init(count: Int) {
    selections = Array(repeating: nil, count: count)
    values = Array(repeating: 0, count: count)
    running = Array(repeating: false, count: count)
    detachedSampling = Array(repeating: false, count: count)
    preciseSamples = Array(repeating: [], count: count)
  }
  var claimed: Int { selections.count { $0 != nil } }
  func run(_ events: UInt64, kernel: Bool) {
    for index in values.indices {
      guard running[index], let selection = selections[index],
        kernel ? selection.kernel : selection.user
      else { continue }
      values[index] &+= events
    }
  }
}

struct UnitHardware: CounterHardware {
  let unit: Unit
  var slots: UInt8 { UInt8(unit.values.count) }
  var overflowInterrupt: Bool { unit.hasOverflowInterrupt }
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
  mutating func overflowed() -> UInt64 {
    let pending = unit.overflowPending
    unit.overflowPending = 0
    return pending
  }
  mutating func release(_ slot: UInt8) { unit.selections[Int(slot)] = nil }

  mutating func detachSampling(
    _ slot: UInt8, _ selection: CounterSelection, remaining: UInt64
  ) -> Bool {
    guard unit.hasStatisticalSampling else { return false }
    unit.detachedSampling[Int(slot)] = true
    return true
  }
  mutating func endSampling(_ slot: UInt8) {
    unit.detachedSampling[Int(slot)] = false
    unit.preciseSamples[Int(slot)].removeAll()
  }
  mutating func sampled() -> UInt64 {
    let pending = unit.samplingPending
    unit.samplingPending = 0
    return pending
  }
  mutating func takeSample(_ slot: UInt8) -> PreciseSample? {
    unit.preciseSamples[Int(slot)].isEmpty
      ? nil : unit.preciseSamples[Int(slot)].removeFirst()
  }
}

/// A machine around the native call context and the counter space, as a
/// kernel composes them: its `CallMachine` routes a PerformanceSession's
/// destruction to the counter space, and each CPU has a unit the test
/// drives.
final class Host: @unchecked Sendable {
  static let userBase: UInt64 = 0x1_0000
  let words: UnsafeMutablePointer<UInt64>
  let wordCount: Int
  let space: UnsafeMutablePointer<KernelObjectSpace>
  let koids: UnsafeMutablePointer<KoidSource>
  let tasks: UnsafeMutablePointer<KernelTaskSpace>
  let resources: UnsafeMutablePointer<ResourceDirectory>
  let counters: UnsafeMutablePointer<KernelCounterSpace>
  let sampleIndex: UnsafeMutablePointer<KernelCounterSampleIndex>
  let units: [Unit]
  let cpus: UnsafeMutablePointer<CpuCounters<UnitHardware>>
  let table: UnsafeMutableRawBufferPointer
  let debug: UnsafePointer<ObjectHeader>
  let probe: UnsafePointer<ObjectHeader>

  private let condition = NSCondition()
  private var ends: [WaitEnd?]
  private var blockedTickets: [SleepTicket?]
  private var deadlines: [UInt64]
  private var storage: [UnsafeMutableRawPointer] = []
  private(set) var destroyedElsewhere = 0
  private(set) var destroyedMemoryObjects = 0
  private(set) var remoteReaps = 0
  private(set) var sampleRingRegions: [UnsafeMutableRawBufferPointer] = []
  private(set) var sampleRingHeaders: [UnsafePointer<ObjectHeader>] = []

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
    sessions pool: Int = 8, started: UInt64 = 64, cpuCount: Int = 2, unitCounters: Int = 4,
    threads: Int = 8, userWords: Int = 64, processes: Int = 8
  ) {
    ends = Array(repeating: nil, count: threads)
    blockedTickets = Array(repeating: nil, count: threads)
    deadlines = Array(repeating: .max, count: threads)
    wordCount = userWords
    words = .allocate(capacity: userWords)
    words.initialize(repeating: 0, count: userWords)
    koids = .allocate(capacity: 1)
    koids.initialize(to: KoidSource())
    space = .allocate(capacity: 1)
    tasks = .allocate(capacity: 1)
    resources = .allocate(capacity: 1)
    counters = .allocate(capacity: 1)
    sampleIndex = .allocate(capacity: 1)
    let debugHeader = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    let probeHeader = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    debug = UnsafePointer(debugHeader)
    probe = UnsafePointer(probeHeader)
    table = .allocate(
      byteCount: Int(CounterSessions.regionBytes(capacity: started)!), alignment: 64)
    units = (0..<cpuCount).map { _ in Unit(count: unitCounters) }
    cpus = .allocate(capacity: cpuCount)
    let jobs = 4
    let events = 8
    func queue() -> UnsafePointer<AddressQueue> {
      let buckets = slab(AddressBucket.self, 64)
      for index in buckets.indices { buckets.initializeElement(at: index, to: AddressBucket()) }
      let sleepers = slab(AddressSleeper.self, threads)
      for index in sleepers.indices { sleepers.initializeElement(at: index, to: AddressSleeper()) }
      let queue = UnsafeMutablePointer<AddressQueue>.allocate(capacity: 1)
      queue.initialize(to: AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096)!)
      return UnsafePointer(queue)
    }
    let readers = slab(EpochReaderSlot.self, max(cpuCount, threads))
    for index in readers.indices { readers.initializeElement(at: index, to: EpochReaderSlot()) }
    space.initialize(
      to: KernelObjectSpace(
        koids: UnsafePointer(koids), readers: readers, addressWaits: queue(), objectWaits: queue(),
        eventSlots: slab(EventSlot.self, events), eventHeaders: slab(ObjectHeader.self, events * 2),
        eventRecords: slab(EventEndpoints.self, events), eventIndex: slab(Int.self, 16),
        waitPins: slab(WaitPin.self, threads), pinIndex: slab(Int.self, 16))!)
    let nodes = slab(JobNode.self, jobs)
    nodes.initialize(repeating: JobNode())
    let members = slab(JobMember.self, processes)
    members.initialize(repeating: JobMember())
    tasks.initialize(
      to: KernelTaskSpace(
        space: UnsafePointer(space), rootLimits: Host.wide, jobNodes: nodes, jobMembers: members,
        jobSlots: slab(JobSlot.self, jobs * 2), jobHeaders: slab(ObjectHeader.self, jobs * 2),
        jobOfNode: slab(Int.self, jobs), processSlots: slab(ProcessSlot.self, processes * 2),
        processHeaders: slab(ObjectHeader.self, processes * 2),
        processStates: slab(ProcessCallState.self, processes * 2),
        processOfMember: slab(Int.self, processes))!)
    space.pointee.bind(tasks: tasks)

    // The resource registry, sealed as at the end of boot, with the Debug
    // resource and one other.
    let slots = slab(ResourceSlot.self, TarwinResourceKind.kindCount)
    slots.initialize(repeating: ResourceSlot())
    resources.initialize(to: ResourceDirectory(slots: slots)!)
    for (header, kind) in [(debugHeader, TarwinResourceKind.debug), (probeHeader, .probe)] {
      header.initialize(
        to: ObjectHeader(
          source: koids.pointee, ownerJob: 1, kind: TarwinKind.resource,
          maximumRights: ResourceDirectory.maximumRights)!)
      precondition(resources.pointee.register(header.pointee, kind: kind) == .created)
    }
    resources.pointee.seal()

    let sessions = CounterSessions(region: table, capacity: started)!
    for cpu in 0..<cpuCount {
      (cpus + cpu).initialize(
        to: CpuCounters(hardware: UnitHardware(unit: units[cpu]), sessions: sessions))
    }
    let sampleEntries = slab(KernelCounterSampleIndexEntry.self, Int(started))
    sampleIndex.initialize(to: KernelCounterSampleIndex(entries: sampleEntries)!)
    counters.initialize(
      to: KernelCounterSpace(
        objects: UnsafePointer(space), koids: UnsafePointer(koids),
        resources: UnsafePointer(resources),
        records: slab(PerformanceSessionRecord.self, pool),
        headers: slab(ObjectHeader.self, pool), sampleIndex: UnsafePointer(sampleIndex))!)
    storage.append(UnsafeMutableRawPointer(sampleIndex))
    storage.append(UnsafeMutableRawPointer(mutating: debug))
    storage.append(UnsafeMutableRawPointer(mutating: probe))
  }

  deinit {
    for pointer in storage { pointer.deallocate() }
    words.deallocate()
    table.deallocate()
    cpus.deallocate()
  }

  func machine(cpu: Int = 0) -> Machine { Machine(host: self, threadSlot: cpu, cpuSlot: cpu) }

  /// An object of `kind` the host owns; the caller installs handles to it.
  func object(
    _ kind: UInt32, rights: UInt64 = TarwinRights.defaultCreated, ownerJob: UInt64 = 1
  ) -> UnsafePointer<ObjectHeader> {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(source: koids.pointee, ownerJob: ownerJob, kind: kind, maximumRights: rights)!)
    storage.append(UnsafeMutableRawPointer(header))
    return UnsafePointer(header)
  }

  /// One test Memory object and aligned backing for the sample-ring
  /// provider, standing in for the memory composition the kernel plugs in.
  func makeSampleRing(ownerJob: UInt64, capacity: UInt64) -> CounterSampleRingAllocation? {
    guard let bytes = PerformanceSampleRingLayout.regionBytes(capacity: capacity) else { return nil }
    let region = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(bytes), alignment: 4096)
    storage.append(region.baseAddress!)
    let header = object(
      TarwinKind.memory, rights: TarwinRights.defaultCreated | TarwinRights.map,
      ownerJob: ownerJob)
    sampleRingRegions.append(region)
    sampleRingHeaders.append(header)
    return CounterSampleRingAllocation(header: header, region: region, capacity: capacity)
  }

  func process(handles: Int) -> UnsafeMutablePointer<ProcessCallState> {
    let slots = slab(ThreadSlot.self, 4)
    slots.initialize(repeating: ThreadSlot())
    return tasks.pointee.createProcess(
      in: tasks.pointee.rootJob, threads: slots, cells: slab(HandleCell.self, handles), salt: 5,
      machine: machine())!
  }

  /// The context switch on `cpu`.
  func run(thread: UInt64, process: UInt64, on cpu: Int) {
    (cpus + cpu).pointee.switched(thread: thread, process: process)
  }
  /// `count` events of every kind happen on `cpu`.
  func events(_ count: UInt64, kernel: Bool = false, on cpu: Int) {
    units[cpu].run(count, kernel: kernel)
  }
  /// The timer tick on every CPU.
  func tick() {
    for cpu in units.indices { (cpus + cpu).pointee.reap() }
    counters.pointee.settle(machine: machine())
    counters.pointee.reclaim()
  }
  var claimedCounters: Int { units.reduce(0) { $0 + $1.claimed } }

  func read<T>(_ body: (Host) -> T) -> T {
    condition.lock()
    defer { condition.unlock() }
    return body(self)
  }
  fileprivate func record(_ body: (Host) -> Void) {
    condition.lock()
    body(self)
    condition.unlock()
  }

  fileprivate func schedule(_ event: AddressChange, deadline: UInt64) {
    condition.lock()
    switch event {
    case .block(let ticket, _, _):
      blockedTickets[ticket.slot] = ticket
      deadlines[ticket.slot] = deadline
      ends[ticket.slot] = nil
    case .ready(let ticket, _, _, let reason):
      ends[ticket.slot] = reason
      condition.broadcast()
    case .move: break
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
        condition.unlock()
        _ = queue.pointee.finish(
          ticket, reason: .timeout, change: { self.schedule($0, deadline: .max) })
        condition.lock()
      }
    }
    let end = ends[ticket.slot]!
    ends[ticket.slot] = nil
    blockedTickets[ticket.slot] = nil
    condition.unlock()
    return end
  }

  struct Copy: UserCopyPrimitive {
    let host: Host
    private func index(_ address: UInt64, _ bytes: UInt64) -> Int? {
      guard address >= Host.userBase, address - Host.userBase + bytes <= UInt64(host.wordCount * 8)
      else { return nil }
      return Int(address - Host.userBase)
    }
    func loadUserByte(from address: UInt64) -> UInt8? {
      index(address, 1).map { UnsafeRawPointer(host.words).load(fromByteOffset: $0, as: UInt8.self) }
    }
    func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
      guard let at = index(address, 1) else { return false }
      UnsafeMutableRawPointer(host.words).storeBytes(of: value, toByteOffset: at, as: UInt8.self)
      return true
    }
    func loadUserWord(from address: UInt64) -> UInt64? {
      index(address, 8).map {
        UnsafeRawPointer(host.words).loadUnaligned(fromByteOffset: $0, as: UInt64.self)
      }
    }
    func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool {
      guard let at = index(address, 8) else { return false }
      UnsafeMutableRawPointer(host.words).storeBytes(of: value, toByteOffset: at, as: UInt64.self)
      return true
    }
  }

  struct Word: PinnedWaitWord {
    let copy: Copy
    let address: UInt64
    let width: UInt32
    var physical: WaitAddress {
      WaitAddress(frame: address >> 12, offset: UInt32(truncatingIfNeeded: address & 4095))
    }
    func load() -> UInt64? {
      var value: UInt64 = 0
      for index in 0..<UInt64(width) {
        guard let byte = copy.loadUserByte(from: address + index) else { return nil }
        value |= UInt64(byte) << (index * 8)
      }
      return value
    }
  }


  struct Machine: CounterCallMachine {
    let host: Host
    let threadSlot: Int
    let cpuSlot: Int
    var copy: Copy { Copy(host: host) }
    var userRange: Range<UInt64> { 0x1000..<0x1_0000_0000 }
    func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (Word) -> R) -> R? {
      let word = Word(copy: copy, address: address, width: width)
      guard word.load() != nil else { return nil }
      return body(word)
    }
    func critical<R>(_ body: () -> R) -> R { body() }
    func monotonic() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
    func schedule(_ event: AddressChange, deadline: UInt64) {
      host.schedule(event, deadline: deadline)
    }
    func park(_ ticket: SleepTicket) -> WaitEnd {
      host.park(ticket, queue: host.space.pointee.addressWaits)
    }
    func objectInfo(
      _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
      bytesAvailable: UInt64
    ) -> ObjectInfoOutcome { .unsupported }
    func destroy(_ header: UnsafePointer<ObjectHeader>) {
      if host.counters.pointee.destroy(header) { return }
      if header.pointee.kind == TarwinKind.memory {
        host.record { $0.destroyedMemoryObjects += 1 }
        return
      }
      host.record { $0.destroyedElsewhere += 1 }
    }
    func lastHandleClosed(koid: UInt64, kind: UInt32) {}
    func invalidated(process: UInt64, name: UInt64) {}
    func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {}
    // The counter half.
    func withCpuCounters<R>(_ body: (inout CpuCounters<UnitHardware>) -> R) -> R {
      body(&(host.cpus + cpuSlot).pointee)
    }
    func reapCountersElsewhere() {
      for cpu in host.units.indices where cpu != cpuSlot { (host.cpus + cpu).pointee.reap() }
      host.record { $0.remoteReaps += 1 }
    }
    // The task half: these tests run no thread calls.
    func kick(process: UnsafeMutablePointer<ProcessCallState>) {}
    func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func exitCurrentThread(code: Int64) { XCTFail("a counter call exited its thread") }
    func terminated(process: UnsafeMutablePointer<ProcessCallState>) {}
    func prepareThread(
      _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
      of process: UnsafeMutablePointer<ProcessCallState>
    ) -> ThreadPreparation {
      XCTFail("a counter call created a thread")
      return .outOfMemory
    }
    func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func apply(
      _ policy: ThreadPolicy, toThread thread: UInt64,
      of process: UnsafeMutablePointer<ProcessCallState>
    ) -> ThreadApplyResult { .unsupported }
  }
}

/// The test memory composition's no-capture creation entry point.
func hostSampleRing(
  _ context: UnsafeRawPointer?, _ ownerJob: UInt64, _ capacity: UInt64
) -> CounterSampleRingAllocation? {
  guard let context else { return nil }
  let host = Unmanaged<Host>.fromOpaque(context).takeUnretainedValue()
  return host.makeSampleRing(ownerJob: ownerJob, capacity: capacity)
}

extension CallProvider {
  mutating func call(_ number: UInt64, _ arguments: [UInt64]) -> CallResult {
    arguments.withUnsafeBufferPointer { invoke(number: number, words: $0) }
  }
}

/// One process as its threads see the kernel: the performance-session
/// calls and the generic handle calls over one call context, on one CPU.
struct Client {
  let host: Host
  let process: UnsafeMutablePointer<ProcessCallState>
  var calls: KernelCallContext<Host.Machine>
  var sessions: PerformanceSessionCalls<KernelCounterContext<Host.Machine>>
  var handles: HandleCalls<KernelCallContext<Host.Machine>>
  var koid: UInt64 { process.pointee.koid }

  init(_ host: Host, handles count: Int = 32, cpu: Int = 0) {
    self.init(host, process: host.process(handles: count), cpu: cpu)
  }
  /// Another thread of the same process, on another CPU.
  init(_ host: Host, process: UnsafeMutablePointer<ProcessCallState>, cpu: Int) {
    self.host = host
    self.process = process
    calls = KernelCallContext(
      space: UnsafePointer(host.space), process: process, machine: host.machine(cpu: cpu))
    let provider = CounterSampleRingProvider(
      context: Unmanaged.passUnretained(host).toOpaque(), create: hostSampleRing)
    sessions = PerformanceSessionCalls(
      context: KernelCounterContext(
        calls: calls, space: UnsafePointer(host.counters), sampleRingProvider: provider))
    handles = HandleCalls(context: calls)
  }

  mutating func install(_ header: UnsafePointer<ObjectHeader>, rights: UInt64) -> UInt64 {
    calls.withWriter { table, _ in
      guard case .installed(let name) = table.install(header, rights: rights) else { return 0 }
      return name
    }
  }
  /// A handle to a new thread of this process, as Thread.spawn leaves it.
  mutating func thread() -> (name: UInt64, koid: UInt64) {
    let header = host.object(TarwinKind.thread)
    let rights =
      TarwinRights.wait | TarwinRights.inspect | TarwinRights.manage | TarwinRights.setProperty
      | TarwinRights.duplicate
    return (install(header, rights: rights), header.pointee.koid)
  }
  /// The session handle another process was sent.
  mutating func receive(_ name: UInt64, from other: inout Client, rights: UInt64) -> UInt64 {
    var header: UnsafePointer<ObjectHeader>? = nil
    _ = other.calls.withObject(named: name, need: 0) { header = $0 }
    return install(header!, rights: rights)
  }
  mutating func create(scope: UInt64, target: UInt64) -> CallResult {
    sessions.call(TarwinCall.performanceSessionCreate, [scope, target])
  }
  mutating func start(_ session: UInt64, _ selection: CounterSelection) -> UInt64 {
    sessions.call(
      TarwinCall.performanceSessionStart,
      [session, selection.word, selection.raw, selection.period]
    ).status
  }
  mutating func read(_ session: UInt64) -> CallResult {
    sessions.call(TarwinCall.performanceSessionRead, [session])
  }
  mutating func stop(_ session: UInt64) -> UInt64 {
    sessions.call(TarwinCall.performanceSessionStop, [session]).status
  }
  mutating func close(_ name: UInt64, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(handles.call(TarwinCall.handleClose, [name]).status, 0, file: file, line: line)
    host.counters.pointee.settle(machine: host.machine())
  }
}

func status(_ code: UInt64) -> UInt64 { code == 0 ? 0 : code | 1 << 32 }
