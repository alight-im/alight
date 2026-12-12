import Foundation
import Synchronization
import TarwinABI
import TarwinCallKernel
import TarwinChannelCalls
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCObservers
import TarwinIPCKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import XCTest

/// A machine made of host threads: each test thread is one kernel thread
/// slot, sleeping is a condition wait and the clock is the host's. What the
/// call and channel contexts are given is exactly what a kernel gives them:
/// its `CallMachine` routes a channel's destruction and last close to the
/// channel space.
final class Host: @unchecked Sendable {
  static let userBase: UInt64 = 0x1_0000
  let words: UnsafeMutablePointer<UInt64>
  let wordCount: Int
  let space: UnsafeMutablePointer<KernelObjectSpace>
  let koids: UnsafeMutablePointer<KoidSource>
  let channels: UnsafeMutablePointer<KernelChannelSpace>
  let tasks: UnsafeMutablePointer<KernelTaskSpace>
  /// The pinned process-state slab handed to `tasks`, kept for composition
  /// tests that need the same constant-time process-slot geometry.
  let processStates: UnsafeMutableBufferPointer<ProcessCallState>
  let ports: UnsafeMutablePointer<KernelPortSpace>
  let observers: UnsafeMutablePointer<KernelObserverSpace>
  let timers: UnsafeMutablePointer<KernelTimerSpace>
  /// The kernel's dedicated ring polling, in a host made with polling CPUs.
  let polling: UnsafeMutablePointer<KernelPollSpace>?
  /// The Monotonic clock a timer test drives by hand; zero leaves the
  /// host's clock in charge.
  let manualClock = Atomic<UInt64>(0)
  /// Whether the calling process holds `tessera.power.wake`.
  let wakeEntitled = Atomic<Bool>(false)
  /// The scheduling class every thread of this machine reports for the timer
  /// slack cap; -1 while the machine does not know one (TS-148).
  let schedulingClass = Atomic<Int>(-1)
  let snapshotBox = HostSnapshotBox()
  /// What the timer space asked the CPUs to program: (shard, deadline).
  private(set) var timerPrograms: [(shard: Int, deadline: UInt64)] = []
  let threadCount: Int
  /// The CPUs of a test with synchronous calls: its threads give their CPU
  /// up when they sleep.
  weak var rig: ServiceRig?

  private let condition = NSCondition()
  private var ends: [WaitEnd?]
  private var blockedTickets: [SleepTicket?]
  private var deadlines: [UInt64]
  private(set) var destroyed: [UInt64] = []
  private(set) var lastClosed: [UInt64] = []
  private(set) var invalidatedNames: [UInt64] = []
  private(set) var signalChanges = 0
  private(set) var portEvents: [PortQueueEvent] = []
  /// The deadlines the kernel asked its call timer to be programmed for.
  private(set) var callPrograms: [UInt64] = []
  private(set) var cancelledOperations = 0
  private(set) var disarmedOperations = 0
  private var storage: [UnsafeMutableRawPointer] = []
  // The Memory object owner: the bytes of each object by koid, and the
  // ranges pinned for port rings by pin.
  private var memories: [UInt64: UnsafeMutableRawBufferPointer] = [:]
  private var ringPins: [UInt64: (memory: UInt64, range: Range<UInt64>)] = [:]
  private var nextRingPin: UInt64 = 1
  private(set) var ringUnpins = 0
  private let captureLock = NSLock()
  private var capturedPayloads: [Int] = []
  /// Byte counts the memory owner was asked to capture immutably; -1 marks a
  /// capture whose byte payload was deliberately left in user memory.
  func payloadCaptures() -> [Int] {
    captureLock.lock()
    defer { captureLock.unlock() }
    return capturedPayloads
  }
  fileprivate func notePayloadCapture(_ bytes: Range<UInt64>?) {
    captureLock.lock()
    capturedPayloads.append(bytes?.count ?? -1)
    captureLock.unlock()
  }
  /// What the ring backend's calls saw: (process, call number).
  private(set) var ringCalls: [(process: UInt64, call: UInt64)] = []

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
    channels pool: Int, messages: Int = 4, queueBytes: Int = 256, events: Int = 8,
    threads: Int = 8, cpus: Int = 8, userWords: Int = 512, jobs: Int = 4, processes: Int = 8,
    ports portPool: Int = 4, portCapacity: Int = 8, observed: Int = 4,
    timers timerPool: Int = 4, timerShards: Int = 2, timersPerShard: Int? = nil,
    portOwners: Bool = true, pollCPUs: Int = 0, channelTransfers: Bool = false,
    channelStandardMessages: Int? = nil
  ) {
    threadCount = threads
    ends = Array(repeating: nil, count: threads)
    blockedTickets = Array(repeating: nil, count: threads)
    deadlines = Array(repeating: .max, count: threads)
    wordCount = userWords
    words = .allocate(capacity: userWords)
    words.initialize(repeating: 0, count: userWords)
    koids = .allocate(capacity: 1)
    koids.initialize(to: KoidSource())
    space = .allocate(capacity: 1)
    channels = .allocate(capacity: 1)
    tasks = .allocate(capacity: 1)
    ports = .allocate(capacity: 1)
    observers = .allocate(capacity: 1)
    timers = .allocate(capacity: 1)
    polling = pollCPUs == 0 ? nil : .allocate(capacity: 1)
    processStates = UnsafeMutableBufferPointer<ProcessCallState>.allocate(capacity: processes * 2)
    storage.append(UnsafeMutableRawPointer(processStates.baseAddress!))
    func queue() -> UnsafePointer<AddressQueue> {
      let buckets = slab(AddressBucket.self, 64)
      for index in buckets.indices { buckets.initializeElement(at: index, to: AddressBucket()) }
      let sleepers = slab(AddressSleeper.self, threads)
      for index in sleepers.indices { sleepers.initializeElement(at: index, to: AddressSleeper()) }
      let queue = UnsafeMutablePointer<AddressQueue>.allocate(capacity: 1)
      queue.initialize(to: AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096)!)
      return UnsafePointer(queue)
    }
    let readers = slab(EpochReaderSlot.self, cpus)
    for index in readers.indices { readers.initializeElement(at: index, to: EpochReaderSlot()) }
    var index = 1
    while index < events * 2 { index *= 2 }
    space.initialize(
      to: KernelObjectSpace(
        koids: UnsafePointer(koids), readers: readers, addressWaits: queue(), objectWaits: queue(),
        eventSlots: slab(EventSlot.self, events), eventHeaders: slab(ObjectHeader.self, events * 2),
        eventRecords: slab(EventEndpoints.self, events), eventIndex: slab(Int.self, index),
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
        processStates: processStates,
        processOfMember: slab(Int.self, processes))!)
    space.pointee.bind(tasks: tasks)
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
        messages: messages, queueBytes: queueBytes,
        standardMessages: channelStandardMessages, queueLengths: lengths,
        queueStorage: bytes,
        queueGrants: slab(ObjectGrant.self, pool * 2 * messages * 64),
        queueTransfers: channelTransfers ? slab(UInt64.self, pool * 2 * messages) : nil,
        queueOwners: slab(UInt64.self, pool * 2 * messages),
        accounts: ChannelBufferAccounts(storage: slab(ChannelBufferAccount.self, processes * 2))!)!)
    var portBuckets = 1
    while portBuckets < portPool * 2 { portBuckets *= 2 }
    ports.initialize(
      to: KernelPortSpace(
        objects: UnsafePointer(space), koids: UnsafePointer(koids),
        portRecords: slab(PortRecord.self, portPool), portHeaders: slab(ObjectHeader.self, portPool),
        portObjects: slab(PortObject.self, portPool), portIndex: slab(Int.self, portBuckets),
        capacity: portCapacity, portPackets: slab(PortSlot.self, portPool * portCapacity),
        portOwners: portOwners ? slab(PortOwnerEntry.self, portPool * portCapacity) : nil)!)
    var observerBuckets = 1
    while observerBuckets < observed * 2 { observerBuckets *= 2 }
    observers.initialize(
      to: KernelObserverSpace(
        records: slab(ObserverRecord.self, observed),
        lists: slab(SignalObservers.self, observed),
        slots: slab(ObserverSlot.self, observed * KernelObserverSpace.observersPerObject),
        index: slab(ObserverBucket.self, observerBuckets))!)
    var timerBuckets = 1
    while timerBuckets < timerPool * 2 { timerBuckets *= 2 }
    timers.initialize(
      to: KernelTimerSpace(
        objects: UnsafePointer(space), koids: UnsafePointer(koids),
        timerRecords: slab(TimerRecord.self, timerPool),
        timerHeaders: slab(ObjectHeader.self, timerPool),
        timerIndex: slab(Int.self, timerBuckets),
        timerAccounts: slab(TimerProcessAccount.self, processes),
        timerShards: slab(TimerShard.self, timerShards),
        timerTables: slab(TimerTable.self, timerShards),
        perShard: timersPerShard ?? timerPool,
        timerSlots: slab(TimerSlot.self, timerShards * (timersPerShard ?? timerPool)))!)
    polling?.initialize(
      to: KernelPollSpace(
        objects: UnsafePointer(space), tasks: UnsafePointer(tasks), ports: UnsafePointer(ports),
        directory: slab(RingPollDirectory.self, 1),
        processes: slab(RingPollProcessSlot.self, processes * 2),
        portSlots: slab(RingPollPortSlot.self, portPool),
        cpus: slab(Int32.self, pollCPUs), holders: slab(RingPollHolder.self, pollCPUs))!)
  }

  deinit {
    for pointer in storage { pointer.deallocate() }
    words.deallocate()
  }

  /// The production object-lifecycle routing over this host's spaces, which
  /// is what the machine's hooks forward to: the tests then exercise the
  /// routing a kernel composition uses rather than a test duplicate of it.
  var lifecycle: KernelObjectLifecycle {
    KernelObjectLifecycle(
      channels: UnsafePointer(channels), ports: UnsafePointer(ports),
      observers: UnsafePointer(observers), timers: UnsafePointer(timers),
      polling: polling.map { UnsafePointer($0) })
  }

  func process(handles: Int) -> UnsafeMutablePointer<ProcessCallState> {
    let slots = slab(ThreadSlot.self, 4)
    slots.initialize(repeating: ThreadSlot())
    return tasks.pointee.createProcess(
      in: tasks.pointee.rootJob, threads: slots, cells: slab(HandleCell.self, handles), salt: 5,
      machine: Machine(host: self, threadSlot: 0, cpuSlot: 0, objectWait: false))!
  }

  func context(_ process: UnsafeMutablePointer<ProcessCallState>, thread: Int, objectWait: Bool = false)
    -> KernelCallContext<Machine>
  {
    KernelCallContext(
      space: UnsafePointer(space), process: process,
      machine: Machine(host: self, threadSlot: thread, cpuSlot: thread, objectWait: objectWait))
  }

  /// A Memory object of `bytes` zeroed bytes, named in `process` with
  /// `rights`. The host is its owner: it keeps the bytes and pins ranges of
  /// them for port rings.
  func memory(
    bytes: Int, in process: UnsafeMutablePointer<ProcessCallState>,
    rights: UInt64 = TarwinRights.read | TarwinRights.write | TarwinRights.map
  ) -> (name: UInt64, bytes: UnsafeMutableRawBufferPointer) {
    let header = slab(ObjectHeader.self, 1)
    header.initializeElement(
      at: 0,
      to: ObjectHeader(
        source: koids.pointee, ownerJob: process.pointee.job, kind: TarwinKind.memory,
        maximumRights: TarwinRights.defaultCreated | TarwinRights.map)!)
    let pages = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 4096)
    pages.initializeMemory(as: UInt8.self, repeating: 0)
    storage.append(pages.baseAddress!)
    record { $0.memories[header[0].koid] = pages }
    var calls = context(process, thread: 0)
    let name = calls.withWriter { table, lifecycle -> UInt64 in
      guard case .installed(let name) = table.install(UnsafePointer(header.baseAddress!), rights: rights)
      else { return 0 }
      if header[0].release() == .destroy { lifecycle.retire(UnsafePointer(header.baseAddress!)) }
      return name
    }
    return (name, pages)
  }

  /// A bare object of `kind` named in `process` with `rights`. Boot-resource
  /// tests use this when the object payload is irrelevant and the handle-table
  /// evidence is the behavior under test.
  func object(
    kind: UInt32, in process: UnsafeMutablePointer<ProcessCallState>, rights: UInt64,
    maximumRights: UInt64
  ) -> (name: UInt64, koid: UInt64) {
    let header = slab(ObjectHeader.self, 1)
    header.initializeElement(
      at: 0,
      to: ObjectHeader(
        source: koids.pointee, ownerJob: process.pointee.job, kind: kind,
        maximumRights: maximumRights)!)
    let koid = header[0].koid
    var calls = context(process, thread: 0)
    let name = calls.withWriter { table, lifecycle -> UInt64 in
      guard case .installed(let name) = table.install(
        UnsafePointer(header.baseAddress!), rights: rights)
      else { return 0 }
      if header[0].release() == .destroy {
        lifecycle.retire(UnsafePointer(header.baseAddress!))
      }
      return name
    }
    return (name, koid)
  }

  /// The fixed boot-resource population in contiguous resource-kind order,
  /// installed in `process` with its exact boot rights. The object payload is
  /// irrelevant to IPC boot wiring; contiguity matters because production
  /// evidence is built from the resource space's fixed slots.
  func bootResources(
    in process: UnsafeMutablePointer<ProcessCallState>
  ) -> (objects: UnsafeMutableBufferPointer<ObjectHeader>, names: [UInt64]) {
    let headers = slab(ObjectHeader.self, TarwinResourceKind.kindCount)
    var names = [UInt64](repeating: 0, count: TarwinResourceKind.kindCount)
    for index in 0..<TarwinResourceKind.kindCount {
      headers.initializeElement(
        at: index,
        to: ObjectHeader(
          source: koids.pointee, ownerJob: process.pointee.job, kind: TarwinKind.resource,
          maximumRights: ResourceDirectory.maximumRights)!)
    }
    var calls = context(process, thread: 0)
    calls.withWriter { table, lifecycle in
      for index in 0..<TarwinResourceKind.kindCount {
        let header = UnsafePointer(headers.baseAddress!.advanced(by: index))
        if case .installed(let name) = table.install(
          header, rights: ResourceDirectory.maximumRights)
        {
          names[index] = name
        }
        if header.pointee.release() == .destroy { lifecycle.retire(header) }
      }
    }
    return (headers, names)
  }

  /// Times test memory handed a writable response span to kernel composition.
  var writableAccesses = 0

  /// Ranges pinned for port rings and not yet returned.
  var ringPinCount: Int {
    condition.lock()
    defer { condition.unlock() }
    return ringPins.count
  }

  fileprivate func pinRing(memory koid: UInt64, offset: UInt64, length: UInt64) -> PortRingPin {
    condition.lock()
    defer { condition.unlock() }
    guard let pages = memories[koid] else { return .refused(2) }
    guard offset <= UInt64(pages.count), length <= UInt64(pages.count) - offset else {
      return .refused(1)
    }
    let range = offset..<offset + length
    for (_, held) in ringPins where held.memory == koid && held.range.overlaps(range) {
      return .refused(24)
    }
    let pin = nextRingPin
    nextRingPin += 1
    ringPins[pin] = (koid, range)
    return .pinned(
      UnsafeMutableRawBufferPointer(rebasing: pages[Int(offset)..<Int(offset + length)]), pin: pin)
  }

  func sawRingCall(process: UInt64, call: UInt64) {
    record { $0.ringCalls.append((process, call)) }
  }

  fileprivate func unpinRing(_ pin: UInt64) {
    condition.lock()
    if ringPins.removeValue(forKey: pin) == nil { XCTFail("a ring pin was returned twice") }
    ringUnpins += 1
    condition.unlock()
  }

  private let userLock = NSLock()
  /// The test threads share one user memory; a call that reads or writes it
  /// takes this around itself. Nothing of the kernel is serialized by it.
  func withUserLock(_ body: () -> Void) {
    userLock.lock()
    body()
    userLock.unlock()
  }

  func isBlocked(_ thread: Int) -> Bool {
    condition.lock()
    defer { condition.unlock() }
    return blockedTickets[thread] != nil
  }

  func counts() -> (destroyed: [UInt64], lastClosed: [UInt64], invalidated: [UInt64], changes: Int) {
    condition.lock()
    defer { condition.unlock() }
    return (destroyed, lastClosed, invalidatedNames, signalChanges)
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

  func park(_ ticket: SleepTicket, queue: UnsafePointer<AddressQueue>) -> WaitEnd {
    condition.lock()
    while ends[ticket.slot] == nil {
      let deadline = deadlines[ticket.slot]
      let now = DispatchTime.now().uptimeNanoseconds
      if deadline == .max {
        condition.wait()
      } else if now < deadline {
        _ = condition.wait(until: Date(timeIntervalSinceNow: Double(deadline - now) / 1e9))
      } else {
        // The timer: expiry goes through the wait table, which decides
        // whether the deadline or a wake came first.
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

  struct Machine: TimerCallMachine, ChannelCallMachine {
    typealias RingBackend = TarwinIPCKernelTests.RingBackend
    let host: Host
    let threadSlot: Int
    let cpuSlot: Int
    /// Which wait table this thread's call sleeps in; a kernel knows it from
    /// the call it dispatched.
    let objectWait: Bool
    var copy: Copy { Copy(host: host) }
    var userRange: Range<UInt64> { 0x1000..<0x1_0000_0000 }
    func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (Word) -> R) -> R? {
      let word = Word(copy: copy, address: address, width: width)
      guard word.load() != nil else { return nil }
      return body(word)
    }
    func critical<R>(_ body: () -> R) -> R { body() }
    func monotonic() -> UInt64 {
      let manual = host.manualClock.load(ordering: .relaxed)
      return manual != 0 ? manual : DispatchTime.now().uptimeNanoseconds
    }
    var wakeEntitled: Bool { host.wakeEntitled.load(ordering: .relaxed) }
    var callerSchedulingClass: UInt8? {
      let value = host.schedulingClass.load(ordering: .relaxed)
      return value < 0 ? nil : UInt8(truncatingIfNeeded: value)
    }
    func callDeadlineChanged(_ deadline: UInt64) {
      host.record { $0.callPrograms.append(deadline) }
    }
    func timerDeadlineChanged(shard: Int, deadline: UInt64) {
      host.record { $0.timerPrograms.append((shard, deadline)) }
    }
    func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
    func schedule(_ event: AddressChange, deadline: UInt64) {
      host.schedule(event, deadline: deadline)
    }
    func park(_ ticket: SleepTicket) -> WaitEnd {
      if let rig = host.rig, rig.runs(thread) { return rig.park(self, ticket) }
      return host.park(
        ticket,
        queue: objectWait ? host.space.pointee.objectWaits : host.space.pointee.addressWaits)
    }
    /// The owner of every other object here answers version 1 of its topic
    /// with the object's koid.
    func objectInfo(
      _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
      bytesAvailable: UInt64
    ) -> ObjectInfoOutcome {
      guard version == 1 else { return .unsupported }
      guard bytesAvailable >= 8 else { return .bufferTooSmall(8) }
      return copy.storeUserWord(object.pointee.koid, to: address) ? .written(8) : .fault
    }
    func destroy(_ header: UnsafePointer<ObjectHeader>) {
      if host.lifecycle.destroyedObject(header) { return }
      let koid = header.pointee.koid
      host.record { $0.destroyed.append(koid) }
    }
    func lastHandleClosed(koid: UInt64, kind: UInt32) {
      host.lifecycle.lastHandleClosed(koid: koid, kind: kind)
      host.record { $0.lastClosed.append(koid) }
    }
    func invalidated(process: UInt64, name: UInt64) {
      host.lifecycle.invalidatedName(process: process, name: name)
      host.record { $0.invalidatedNames.append(name) }
    }
    func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {
      host.lifecycle.objectSignalsChanged(object)
      host.record { $0.signalChanges += 1 }
    }
    func portEvent(_ event: PortQueueEvent) {
      host.lifecycle.portQueueEvent(event)
      host.record { $0.portEvents.append(event) }
    }
    func cancelOperation(port: UInt64, source: UInt64, operation: PortOperation) {
      host.lifecycle.cancelPortOperation(port: port, source: source, operation: operation)
      host.record { $0.cancelledOperations += 1 }
    }
    func disarmOperation(port: UInt64, source: UInt64, operation: PortOperation) {
      host.lifecycle.disarmPortOperation(port: port, source: source, operation: operation)
      host.record { $0.disarmedOperations += 1 }
    }
    func pinPortRing(memory: UnsafePointer<ObjectHeader>, offset: UInt64, length: UInt64)
      -> PortRingPin
    {
      host.pinRing(memory: memory.pointee.koid, offset: offset, length: length)
    }
    func unpinPortRing(_ pin: UInt64) { host.unpinRing(pin) }
    func ringBackend(_ notifications: KernelPortNotifications<Machine>) -> RingBackend {
      RingBackend(
        observers: UnsafePointer(host.observers), timers: UnsafePointer(host.timers),
        channels: RingRefusedChannels(), calls: RingSumCalls(host: host),
        notifications: notifications)
    }
    // The task half of the machine. No channel test kills, stops or exits
    // anything, so reaching one of these is a failure of the test itself.
    func kick(process: UnsafeMutablePointer<ProcessCallState>) {
      XCTFail("a channel call kicked a process")
    }
    func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
      XCTFail("a channel call stopped a thread")
    }
    func exitCurrentThread(code: Int64) { XCTFail("a channel call exited its thread") }
    func terminated(process: UnsafeMutablePointer<ProcessCallState>) {
      XCTFail("a channel call terminated a process")
    }
    func prepareThread(
      _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
      of process: UnsafeMutablePointer<ProcessCallState>
    ) -> ThreadPreparation {
      XCTFail("a channel call created a thread")
      return .outOfMemory
    }
    func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
      XCTFail("a channel call discarded a thread")
    }
    func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
      XCTFail("a channel call started a thread")
    }
    func apply(
      _ policy: ThreadPolicy, toThread thread: UInt64,
      of process: UnsafeMutablePointer<ProcessCallState>
    ) -> ThreadApplyResult {
      XCTFail("a channel call changed a thread's scheduling")
      return .unsupported
    }
  }
}

/// Channel operations these object-ring tests do not carry. The production
/// backend composition still routes them through one owner, so an unexpected
/// operation is refused exactly instead of reaching the object adapters.
struct RingRefusedChannels: PortRingChannelBackend {
  mutating func writeChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission,
    key: UInt64, table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome { .failure(2) }
  mutating func readChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission,
    key: UInt64, table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome { .failure(2) }
  mutating func callChannel(
    process: UInt64, object: UInt64, parameterBlock: UInt64, deadline: UInt64,
    key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> RingOperationOutcome { .failure(2) }
}

/// The one asynchronous ring call these tests carry: it finishes at once
/// with the sum of its first two operands. Every other number is unsupported.
struct RingSumCalls: PortRingAsyncCallBackend {
  static let sumCall: UInt64 = 0x51
  static let kind: UInt32 = 9
  let host: Host

  mutating func submitCall(
    process: UInt64, call: PortCallSubmission, table: inout HandleTable,
    at now: UInt64, port: UInt64, queue: inout CompletionPort
  ) -> RingCallOutcome {
    host.sawRingCall(process: process, call: call.call)
    guard call.call == Self.sumCall else { return .unsupported(call.call) }
    return RingCallOutcome(
      kind: Self.kind, outcome: .success(result0: call.operand0 &+ call.operand1))
  }
}

/// The production object-ring backend composition, with the test's channel
/// refusals and sum call injected. Every ring test therefore exercises the
/// same signal/timer routing a kernel machine uses rather than a duplicate
/// test-only adapter.
typealias RingBackend = KernelObjectRingBackend<
  Host.Machine, RingRefusedChannels, RingSumCalls
>

/// User memory for the channel calls: the host's word array stands for the
/// caller's pages, captured and pinned by copying nothing but the names.
struct Memory: ChannelUserInput, ChannelUserOutput {
  let host: Host
  var userRange: Range<UInt64> { Host.userBase..<Host.userBase + UInt64(host.wordCount * 8) }
  private func raw(_ range: Range<UInt64>) -> UnsafeMutableRawBufferPointer {
    // An empty span needs no mapping, wherever it claims to be.
    guard !range.isEmpty else { return UnsafeMutableRawBufferPointer(start: nil, count: 0) }
    return UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(host.words) + Int(range.lowerBound - Host.userBase),
      count: range.count)
  }
  mutating func withCaptured(
    names: Range<UInt64>, bytes: Range<UInt64>?,
    _ body: (UnsafeBufferPointer<UInt64>, UnsafeRawBufferPointer?) -> CallResult
  ) -> CallResult? {
    host.notePayloadCapture(bytes)
    let captured = Array(raw(names).bindMemory(to: UInt64.self))
    let data = bytes.map { Array(raw($0)) }
    return captured.withUnsafeBufferPointer { handles in
      guard let data else { return body(handles, nil) }
      return data.withUnsafeBytes { body(handles, $0) }
    }
  }
  mutating func withWritable(
    bytes: Range<UInt64>, names: Range<UInt64>,
    _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) -> CallResult
  ) -> CallResult? {
    host.writableAccesses += 1
    return body(raw(bytes), raw(names).bindMemory(to: UInt64.self))
  }
}

/// A memory owner whose counters live in the value rather than in the
/// shared host. It makes dropped copies visible to composition tests.
struct ValueAccountingMemory: ChannelUserInput, ChannelUserOutput {
  var base: Memory
  var captures = 0
  var writables = 0

  init(host: Host) { base = Memory(host: host) }

  var userRange: Range<UInt64> { base.userRange }

  mutating func withCaptured(
    names: Range<UInt64>, bytes: Range<UInt64>?,
    _ body: (UnsafeBufferPointer<UInt64>, UnsafeRawBufferPointer?) -> CallResult
  ) -> CallResult? {
    captures += 1
    return base.withCaptured(names: names, bytes: bytes, body)
  }

  mutating func withWritable(
    bytes: Range<UInt64>, names: Range<UInt64>,
    _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) -> CallResult
  ) -> CallResult? {
    writables += 1
    return base.withWritable(bytes: bytes, names: names, body)
  }
}

typealias HostUserMemory = Memory

extension CallProvider {
  mutating func call(_ number: UInt64, _ arguments: [UInt64]) -> CallResult {
    arguments.withUnsafeBufferPointer { invoke(number: number, words: $0) }
  }
}

let cancelled = waitCallCompletion(.cancelled).status
let timedOut = waitCallCompletion(.timeout).status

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
    guard done.wait(timeout: .now() + 60) == .success else {
      XCTFail("the thread never returned", file: file, line: line)
      return nil
    }
    return value
  }
}

func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
  let limit = Date(timeIntervalSinceNow: 20)
  while !condition() {
    guard Date() < limit else { return XCTFail("never happened", file: file, line: line) }
    usleep(200)
  }
}

/// Test copy-on-write transfers over the host's user memory. Capturing is a
/// snapshot copy here; the kernel-facing behavior under test is which bytes
/// the memory owner is asked to copy before this boundary is even invoked.
final class HostSnapshotBox: @unchecked Sendable {
  var next: UInt64 = 1
  var snapshots: [UInt64: [UInt8]] = [:]
  var events: [String] = []
  var prepared: (address: UInt64, byteCount: Int, result: ChannelCaptureResult, consumed: Bool)?
}

struct HostSnapshotTransfers: ChannelPageTransfers {
  let host: Host
  let box: HostSnapshotBox
  init(host: Host) {
    self.host = host
    box = host.snapshotBox
  }
  var pageSize: UInt64 { 4096 }

  private mutating func captureNow(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    let upper = Host.userBase + UInt64(host.wordCount * 8)
    guard address >= Host.userBase, address <= upper, byteCount >= 0,
      UInt64(byteCount) <= upper - address
    else { return .invalidUser }
    let start = UnsafeRawPointer(host.words) + Int(address - Host.userBase)
    let token = box.next
    box.next += 1
    box.snapshots[token] = Array(UnsafeRawBufferPointer(start: start, count: byteCount))
    return .captured(token)
  }

  mutating func prepareChannelCapture(address: UInt64, byteCount: Int) {
    let result = captureNow(address: address, byteCount: byteCount)
    box.prepared = (address, byteCount, result, false)
    box.events.append("prepare")
  }

  mutating func finishChannelCapture() {
    if let prepared = box.prepared, !prepared.consumed,
      case .captured(let token) = prepared.result
    {
      box.snapshots.removeValue(forKey: token)
    }
    box.prepared = nil
    box.events.append("finish")
  }

  mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    box.events.append("capture")
    if var prepared = box.prepared, !prepared.consumed,
      prepared.address == address, prepared.byteCount == byteCount
    {
      prepared.consumed = true
      box.prepared = prepared
      return prepared.result
    }
    return captureNow(address: address, byteCount: byteCount)
  }

  mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let snapshot = box.snapshots[token], snapshot.count >= byteCount,
      output.count >= byteCount
    else { return false }
    for index in 0..<byteCount { output[index] = snapshot[index] }
    return true
  }

  mutating func releaseCopyOnWrite(_ token: UInt64) {
    box.snapshots.removeValue(forKey: token)
  }
}

/// `HostSnapshotTransfers` with deliberately value-local accounting. The
/// snapshots themselves remain in the host's shared box, exactly as the
/// production owner keeps its capture storage in the memory manager; the
/// counters do not. A test can therefore distinguish an operation that
/// really ran in a copy of the owner from a context that preserved the one
/// owner value across its routing and close settlement.
struct ValueAccountingTransfers: ChannelPageTransfers {
  var base: HostSnapshotTransfers
  var prepares = 0
  var finishes = 0
  var captures = 0
  var reads = 0
  var serializedReads = 0
  var settlementEntries = 0
  var settlementDepth = 0
  var settlementRefusals = 0
  var refusesSettlement = false
  var releases: [UInt64] = []

  init(host: Host) {
    base = HostSnapshotTransfers(host: host)
  }

  var pageSize: UInt64 { base.pageSize }

  mutating func prepareChannelCapture(address: UInt64, byteCount: Int) {
    prepares += 1
    base.prepareChannelCapture(address: address, byteCount: byteCount)
  }

  mutating func finishChannelCapture() {
    finishes += 1
    base.finishChannelCapture()
  }

  mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    captures += 1
    return base.captureCopyOnWrite(address: address, byteCount: byteCount)
  }

  mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    reads += 1
    if settlementDepth != 0 { serializedReads += 1 }
    return base.readCopyOnWrite(token, byteCount: byteCount, into: output)
  }

  mutating func releaseCopyOnWrite(_ token: UInt64) {
    releases.append(token)
    base.releaseCopyOnWrite(token)
  }

  mutating func channelSettlementSerialized<R>(_ body: (inout Self) -> R) -> R? {
    if refusesSettlement {
      settlementRefusals += 1
      return nil
    }
    settlementEntries += 1
    settlementDepth += 1
    let result = body(&self)
    settlementDepth -= 1
    return result
  }
}
