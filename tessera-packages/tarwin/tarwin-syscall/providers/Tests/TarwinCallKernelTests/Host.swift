import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall

/// A machine made of host threads: each test thread is one kernel thread
/// slot, sleeping is a condition wait and the clock is the host's. What the
/// call context is given is exactly what a kernel gives it.
final class Host: @unchecked Sendable {
  static let userBase: UInt64 = 0x1_0000
  let words: UnsafeMutablePointer<UInt64>
  let wordCount: Int
  let space: UnsafeMutablePointer<KernelObjectSpace>
  let koids: UnsafeMutablePointer<KoidSource>
  let tasks: UnsafeMutablePointer<KernelTaskSpace>
  let threadCount: Int

  private let condition = NSCondition()
  private var ends: [WaitEnd?]
  private var blockedTickets: [SleepTicket?]
  private var deadlines: [UInt64]
  /// The scheduler's mark that a slot's thread must stop, and which slot a
  /// thread runs on.
  private var stopping: [Bool]
  private var slotOfThread: [UInt64: Int] = [:]
  private var threadPointers: [UInt64]
  private(set) var yields = 0
  /// For measuring: the timer (`.timeout`) or a stop (`.cancelled`) arrives
  /// the moment a thread parks, so a sleep costs no host sleep.
  var endsSleepsAtOnce: WaitEnd?
  private(set) var destroyed: [UInt64] = []
  private(set) var lastClosed: [UInt64] = []
  private(set) var invalidatedNames: [UInt64] = []
  private(set) var signalChanges = 0
  private(set) var kicked: [UInt64] = []
  private var usages: [UInt64: ProcessUsage] = [:]
  /// The counter the clocks run on, the running thread's CPU time, and
  /// every replanning the clocks asked of the timers (UTC at that moment).
  var counter: UInt64 = 0
  var currentThreadCpu: UInt64 = 0
  var replans: [UInt64?] = []
  private var cpuTimes: [UInt64: UInt64] = [:]
  private(set) var stops: [(thread: UInt64, process: UInt64)] = []
  private(set) var exits: [Int64] = []
  private(set) var releasedMaps: [UInt64] = []
  /// The observable order of process memory-release hooks and terminal
  /// object-signal publications. `memoryRelease` distinguishes the two event
  /// kinds; both carry the process koid.
  private(set) var terminationOrder: [(memoryRelease: Bool, koid: UInt64)] = []
  /// When true, the machine teardown probe enters the process table through
  /// the ordinary writer interface; this proves the hook's no-process-lock
  /// composition environment. The result is whether the already drained
  /// table was empty.
  var probeTerminationTableAccess = false
  private(set) var terminationTableEmpty: [Bool] = []
  /// The writable user mappings a thread's stack and control block may lie
  /// in; everything else is inaccessible.
  var writable: [Range<UInt64>] = [0x6000_0000..<0x6001_0000, 0x7400_0000..<0x7800_0000]
  /// Backing for the writable mappings above the flat word array, one 4 KiB
  /// page at a time as it is first touched. A fresh page reads as the
  /// fixture process's runtime left it before the call: zero everywhere,
  /// except that the first word of each 64-byte aligned slot is the slot's
  /// own address, so any aligned initial thread control block the provider
  /// copies out carries its valid self pointer and zero reserved words
  /// (TVISA §19, decision EX-210). A test overwrites whatever bytes it
  /// needs different; bytes outside every writable mapping do not exist.
  /// The lock is the backing store's own: copying user memory happens under
  /// kernel locks the host order does not know, so it must not synchronize
  /// with the host condition.
  private var sparsePages: [UInt64: UnsafeMutableRawPointer] = [:]
  private let sparseLock = NSLock()
  /// The kernel has no memory left for a thread's stacks.
  var stacksExhausted = false
  private(set) var prepared: [(thread: UInt64, shadow: UInt64)] = []
  private(set) var discarded: [UInt64] = []
  private(set) var started: [UInt64] = []
  private(set) var policies: [(thread: UInt64, policy: ThreadPolicy)] = []
  private var reservations: Set<UInt64> = []
  /// The reservations of threads whose stacks the kernel built, by thread:
  /// the whole reservation, guard first. `regionRefusal` is what the address
  /// space answers the next reservation with instead.
  private(set) var regions: [UInt64: (guardBytes: UInt64, stack: Range<UInt64>, control: Range<UInt64>)] = [:]
  private(set) var releasedRegions: [UInt64] = []
  var regionRefusal: ThreadRegion?
  private var nextRegion: UInt64 = 0x9000_0000
  /// What the machine answers the next `prepareProcess` with instead of an
  /// image, and the storage an image is given.
  var imageRefusal: ProcessPreparation?
  var imageHandles = 8
  var imageEntitlements: UInt64 = 0
  /// The LibTessera system-call range the loader recorded for the next
  /// image, or nil when the machine records none.
  var imageSystemCallRange: Range<UInt64>? = 0x40_0000..<0x41_0000
  private(set) var images: [(executable: UInt64, identity: ProcessIdentity, stack: UInt64, map: UInt64)] = []
  private(set) var discardedImages: [UInt64] = []
  private var nextMap: UInt64 = 0x100
  private var nextSalt: UInt8 = 1
  let threadSpace: UnsafeMutablePointer<KernelThreadSpace>
  /// The exception lanes, when the host was made with some.
  let exceptions: UnsafeMutablePointer<KernelExceptionSpace>?
  /// Every exception message a handler was offered, in order.
  private(set) var offers:
    [(lane: ExceptionDestination, exchange: UInt64, handler: UInt64, address: UInt64)] = []
  /// Every crash the crash handler recorded.
  private var threadObjects: [UInt64: UnsafePointer<ObjectHeader>] = [:]
  private(set) var crashes: [(thread: UInt64, address: UInt64, code: UInt16?, process: UInt64)] = []
  /// Every crash report written to a process's reporter, in order, with how
  /// many crashes the crash handler had recorded by then.
  private(set) var reports: [(reporter: UInt64, thread: UInt64, address: UInt64, recorded: Int)] = []
  /// Every MemoryError report and system crash record, in order. `lanes` is
  /// the exception space's lane count observed while the report was written:
  /// evidence that settlement had not already removed the reporter lane.
  private(set) var memoryReports: [(reporter: UInt64, thread: UInt64, page: UInt64, recorded: Int, lanes: Int)] = []
  private(set) var memoryCrashes: [(thread: UInt64, process: UInt64, page: UInt64)] = []
  /// How many MemoryError system crash records existed whenever each process
  /// reached machine teardown; memory-error evidence must precede settlement.
  private(set) var memoryCrashesBeforeTermination: [Int] = []
  /// What the signed note of every process answers for `tessera.debug.crash`.
  var crashReportsEntitled = true
  /// The cause of each exception message offered, in order.
  var offeredCauses: [ExceptionCause] = []
  /// Where `Debug.break` reports the calling thread to be.
  var callerAddress: UInt64 = 0x40_2000
  /// The page `System.info` answers from, once a test publishes one.
  var publishedInfo: PublishedSystemInfo?
  /// False when a reporter's channel cannot take a report.
  var reporterAccepts = true
  /// Test observation point inside a MemoryError reporter write, before the
  /// write's outcome is recorded. The production machine has no such hook.
  var onMemoryErrorReport: ((MemoryErrorCrashEvidence, UnsafePointer<ObjectHeader>) -> Void)?
  /// The handler's side of an offer: false refuses the message. Runs on the
  /// faulting thread, with no host lock held, so it may answer at once.
  var onOffer: ((_ lane: ExceptionDestination, _ exchange: UInt64, _ handler: UInt64) -> Bool)?
  /// Every request handed to the Presence service, with the argument words
  /// that went beside it, and what the service answers the next one with.
  private(set) var presenceRequests: [(request: PresenceForward, words: [UInt64])] = []
  var presenceAnswer = PresenceOutcome.submitted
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
    events: Int, threads: Int = 8, cpus: Int = 8, userWords: Int = 512, jobs: Int = 16,
    processes: Int = 16, rootLimits: JobLimits = Host.wide, threadObjects: Int = 16,
    lanes: Int = 16, firstExceptionSerial: UInt64 = 1
  ) {
    exceptions = lanes > 0 ? .allocate(capacity: 1) : nil
    threadSpace = .allocate(capacity: 1)
    threadCount = threads
    ends = Array(repeating: nil, count: threads)
    blockedTickets = Array(repeating: nil, count: threads)
    deadlines = Array(repeating: .max, count: threads)
    stopping = Array(repeating: false, count: threads)
    threadPointers = Array(repeating: 0, count: threads)
    wordCount = userWords
    words = .allocate(capacity: userWords)
    words.initialize(repeating: 0, count: userWords)
    koids = .allocate(capacity: 1)
    koids.initialize(to: KoidSource())
    space = .allocate(capacity: 1)
    tasks = .allocate(capacity: 1)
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
        space: UnsafePointer(space), rootLimits: rootLimits, jobNodes: nodes, jobMembers: members,
        jobSlots: slab(JobSlot.self, jobs * 2), jobHeaders: slab(ObjectHeader.self, jobs * 2),
        jobOfNode: slab(Int.self, jobs), processSlots: slab(ProcessSlot.self, processes * 2),
        processHeaders: slab(ObjectHeader.self, processes * 2),
        processStates: slab(ProcessCallState.self, processes * 2),
        processOfMember: slab(Int.self, processes))!)
    space.pointee.bind(tasks: tasks)
    threadSpace.initialize(
      to: KernelThreadSpace(
        space: UnsafePointer(space), threadSlots: slab(ThreadPoolSlot.self, threadObjects),
        threadHeaders: slab(ObjectHeader.self, threadObjects),
        threadRecords: slab(ThreadExecution.self, threadObjects))!)
    tasks.pointee.bind(threads: threadSpace)
    if let exceptions {
      var buckets = 1
      while buckets < lanes * 2 { buckets *= 2 }
      exceptions.initialize(
        to: KernelExceptionSpace(
          space: UnsafePointer(space), lanes: slab(ExceptionLaneSlot.self, lanes),
          laneIndex: slab(Int.self, buckets),
          exchanges: slab(ExceptionExchangeSlot.self, threads),
          threadIndex: slab(Int.self, 16), handlerIndex: slab(Int.self, 16),
          firstSerial: firstExceptionSerial)!)
      tasks.pointee.bind(exceptions: UnsafePointer(exceptions))
    }
  }

  deinit {
    for pointer in storage { pointer.deallocate() }
    for page in sparsePages.values { page.deallocate() }
    words.deallocate()
  }

  /// The 4 KiB page backing `pageBase`, materialized on first use as the
  /// runtime-initialized memory the property comment describes. The
  /// byte-level mapping check is the caller's; a page is backing storage only.
  private func sparsePage(_ pageBase: UInt64) -> UnsafeMutableRawPointer {
    sparseLock.lock()
    defer { sparseLock.unlock() }
    if let page = sparsePages[pageBase] { return page }
    let page = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
    page.initializeMemory(as: UInt8.self, repeating: 0, count: 4096)
    for slot in stride(from: 0, to: 4096, by: 64) {
      var selfAddress = pageBase &+ UInt64(slot)
      withUnsafeBytes(of: &selfAddress) { bytes in
        (page + slot).copyMemory(from: bytes.baseAddress!, byteCount: 8)
      }
    }
    sparsePages[pageBase] = page
    return page
  }

  /// One byte of the sparse writable mappings, or nil where nothing is mapped.
  fileprivate func sparseLoad(_ address: UInt64) -> UInt8? {
    guard writable.contains(where: { $0.contains(address) }) else { return nil }
    return sparsePage(address & ~4095).load(fromByteOffset: Int(address & 4095), as: UInt8.self)
  }

  /// Write one byte into the sparse writable mappings; false where nothing is mapped.
  fileprivate func sparseStore(_ value: UInt8, to address: UInt64) -> Bool {
    guard writable.contains(where: { $0.contains(address) }) else { return false }
    sparsePage(address & ~4095).storeBytes(of: value, toByteOffset: Int(address & 4095), as: UInt8.self)
    return true
  }

  /// A process in `job` (the root when nil), as a kernel's launch path makes it.
  func process(
    handles: Int, in job: UnsafePointer<ObjectHeader>? = nil, threads: Int = 4,
    entitlements: UInt64 = 0, initialMap: UInt64? = nil
  ) -> UnsafeMutablePointer<ProcessCallState> {
    let slots = slab(ThreadSlot.self, threads)
    slots.initialize(repeating: ThreadSlot())
    return tasks.pointee.createProcess(
      in: job ?? tasks.pointee.rootJob, threads: slots, cells: slab(HandleCell.self, handles),
      salt: 5, initialMap: initialMap, executableEntitlements: entitlements, machine: machine(0))!
  }

  /// A thread admitted to `process` and started; returns its koid.
  func thread(in process: UnsafeMutablePointer<ProcessCallState>) -> UInt64 {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(
        source: koids.pointee, ownerJob: process.pointee.job, kind: TarwinKind.thread,
        maximumRights: TarwinObjectRights.threadCreated)!)
    let record = UnsafeMutablePointer<ThreadExecution>.allocate(capacity: 1)
    record.initialize(
      to: ThreadExecution(
        header: UnsafePointer(header), process: process.pointee.member,
        job: process.pointee.jobKey)!)
    record.pointee.armLaunch(
      ThreadLaunch(
        entry: 0x40_0000, argument: 0, stackBase: 0x7000_0000, stackSize: 1 << 20,
        threadControlBlock: 0x6000_0000)!)
    let admitted = tasks.pointee.join(record, to: process, qos: 2, realtimeEntitled: false)
    precondition(admitted == .added)
    // The creator's reference ends; the process keeps the thread object.
    _ = header.pointee.release()
    precondition(tasks.pointee.start(thread: header.pointee.koid, of: process))
    condition.lock()
    threadObjects[header.pointee.koid] = UnsafePointer(header)
    condition.unlock()
    return header.pointee.koid
  }

  /// The object of a thread `thread(in:)` made.
  func threadObject(_ koid: UInt64) -> UnsafePointer<ObjectHeader> {
    condition.lock()
    defer { condition.unlock() }
    return threadObjects[koid]!
  }

  func resetExceptionEvents() {
    condition.lock()
    offers.removeAll()
    crashes.removeAll()
    reports.removeAll()
    condition.unlock()
  }

  /// The exception messages offered and the crashes recorded so far.
  func exceptionEvents() -> (
    offers: [(lane: ExceptionDestination, exchange: UInt64, handler: UInt64, address: UInt64)],
    crashes: [(thread: UInt64, address: UInt64, code: UInt16?, process: UInt64)]
  ) {
    condition.lock()
    defer { condition.unlock() }
    return (offers, crashes)
  }

  func crashReports() -> [(reporter: UInt64, thread: UInt64, address: UInt64, recorded: Int)] {
    condition.lock()
    defer { condition.unlock() }
    return reports
  }

  func memoryErrorEvents() -> (
    reports: [(reporter: UInt64, thread: UInt64, page: UInt64, recorded: Int, lanes: Int)],
    crashes: [(thread: UInt64, process: UInt64, page: UInt64)]
  ) {
    condition.lock()
    defer { condition.unlock() }
    return (memoryReports, memoryCrashes)
  }

  func machine(_ thread: Int) -> Machine {
    Machine(host: self, threadSlot: thread, cpuSlot: thread)
  }

  /// The scheduler's knowledge that thread `koid` runs on wait slot `slot`.
  func run(_ koid: UInt64, on slot: Int) {
    condition.lock()
    slotOfThread[koid] = slot
    stopping[slot] = false
    condition.unlock()
  }

  /// `CallMachine.stop`: mark the thread, then end the sleep it may be in.
  fileprivate func stop(_ thread: UInt64, of process: UInt64) {
    condition.lock()
    stops.append((thread, process))
    let slot = slotOfThread[thread]
    if let slot { stopping[slot] = true }
    condition.unlock()
    if let slot { space.pointee.interrupt(slot: slot, machine: machine(slot)) }
  }

  fileprivate func threadPointer(_ slot: Int) -> UInt64 {
    condition.lock()
    defer { condition.unlock() }
    return threadPointers[slot]
  }

  /// A late timer: the deadline event of a sleep that may be over.
  func fire(_ ticket: SleepTicket) -> Bool {
    space.pointee.expire(ticket, machine: machine(ticket.slot))
  }

  func blockedTicket(_ thread: Int) -> SleepTicket? {
    condition.lock()
    defer { condition.unlock() }
    return blockedTickets[thread]
  }

  func taskContext(_ process: UnsafeMutablePointer<ProcessCallState>, thread: UInt64 = 0, slot: Int = 0)
    -> KernelTaskContext<Machine>
  {
    KernelTaskContext(tasks: tasks, process: process, thread: thread, machine: machine(slot))
  }

  func context(_ process: UnsafeMutablePointer<ProcessCallState>, thread: Int)
    -> KernelCallContext<Machine>
  {
    var machine = machine(thread)
    machine.caller = process
    return KernelCallContext(space: UnsafePointer(space), process: process, machine: machine)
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

  func mapsReleased() -> [UInt64] {
    condition.lock()
    defer { condition.unlock() }
    return releasedMaps
  }

  func threadEvents() -> (
    prepared: [(thread: UInt64, shadow: UInt64)], discarded: [UInt64], started: [UInt64],
    policies: [(thread: UInt64, policy: ThreadPolicy)]
  ) {
    condition.lock()
    defer { condition.unlock() }
    return (prepared, discarded, started, policies)
  }

  fileprivate func prepare(_ thread: UInt64, _ launch: ThreadLaunch) -> ThreadPreparation {
    condition.lock()
    defer { condition.unlock() }
    let stack = launch.stackBase..<launch.stackBase + launch.stackSize
    let guardStart = launch.stackBase - min(launch.stackBase, ThreadLaunch.minimumGuardBytes)
    // A stack the kernel built is found by its thread; one the caller mapped
    // is looked for among the caller's mappings.
    if let region = regions[thread] {
      guard region.stack == stack, region.guardBytes >= ThreadLaunch.minimumGuardBytes,
        region.control.contains(launch.threadControlBlock)
      else { return .invalidArgument }
    } else {
      guard mapped(stack, guardStart, launch) else { return .invalidArgument }
    }
    guard !stacksExhausted else { return .outOfMemory }
    prepared.append((thread, launch.shadowBytes))
    return .ready
  }

  private func mapped(_ stack: Range<UInt64>, _ guardStart: UInt64, _ launch: ThreadLaunch) -> Bool {
    guard launch.threadControlBlock & 63 == 0,
      launch.threadControlBlock <= UInt64.max - 64
    else { return false }
    let control = launch.threadControlBlock..<(launch.threadControlBlock + 64)
    let guardRegion = guardStart..<launch.stackBase
    guard writable.contains(where: { $0.contains(stack.lowerBound) && $0.upperBound >= stack.upperBound }),
      launch.stackBase >= ThreadLaunch.minimumGuardBytes,
      !writable.contains(where: { $0.overlaps(guardRegion) }),
      !control.overlaps(guardRegion), !control.overlaps(stack),
      writable.contains(where: {
        $0.contains(control.lowerBound) && $0.upperBound >= control.upperBound
      })
    else { return false }
    return true
  }

  fileprivate func reserve(_ thread: UInt64, _ guardBytes: UInt64, _ stack: UInt64, _ control: UInt64)
    -> ThreadRegion
  {
    condition.lock()
    defer { condition.unlock() }
    if let regionRefusal { return regionRefusal }
    let base = nextRegion
    nextRegion += guardBytes + stack + control
    let low = base + guardBytes
    regions[thread] = (guardBytes, low..<low + stack, low + stack..<low + stack + control)
    return .reserved(base: base)
  }

  fileprivate func release(region thread: UInt64) {
    condition.lock()
    defer { condition.unlock() }
    guard regions.removeValue(forKey: thread) != nil else { return }
    releasedRegions.append(thread)
  }

  func regionEvents() -> (
    live: [UInt64: (guardBytes: UInt64, stack: Range<UInt64>, control: Range<UInt64>)],
    released: [UInt64]
  ) {
    condition.lock()
    defer { condition.unlock() }
    return (regions, releasedRegions)
  }

  func imageEvents() -> (
    made: [(executable: UInt64, identity: ProcessIdentity, stack: UInt64, map: UInt64)],
    discarded: [UInt64]
  ) {
    condition.lock()
    defer { condition.unlock() }
    return (images, discardedImages)
  }

  /// The loader: every node is an executable whose main thread's stack lies
  /// in the writable mapping.
  fileprivate func image(_ executable: UInt64, _ identity: ProcessIdentity, _ stack: UInt64)
    -> ProcessPreparation
  {
    condition.lock()
    defer { condition.unlock() }
    if let imageRefusal { return imageRefusal }
    let size = stack == 0 ? 1 << 20 : stack
    guard
      let launch = ThreadLaunch(
        entry: 0x40_0000, argument: 0, stackBase: 0x7400_0000, stackSize: size,
        threadControlBlock: 0x6000_0100)
    else { return .invalidArgument }
    let slots = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 2)
    slots.initialize(repeating: ThreadSlot())
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: imageHandles)
    nextMap += 1
    nextSalt &+= 1
    images.append((executable, identity, stack, nextMap))
    return .ready(
      ProcessImage(
        map: nextMap, launch: launch, executableEntitlements: imageEntitlements, salt: nextSalt,
        systemCallRange: imageSystemCallRange,
        storage: ProcessStorage(threads: slots, cells: cells)))
  }

  fileprivate func discard(_ image: ProcessImage) {
    image.storage.threads.deallocate()
    image.storage.cells.deallocate()
    record { $0.discardedImages.append(image.map) }
  }

  fileprivate func apply(_ policy: ThreadPolicy, _ thread: UInt64) -> ThreadApplyResult {
    condition.lock()
    defer { condition.unlock() }
    switch policy {
    case .qos(5): guard reservations.contains(thread) else { return .unsupported }
    case .qos: break
    case .realtime(let period, let computation, let constraint):
      // The scheduler's admission: a reservation that cannot be met.
      guard computation <= constraint, constraint <= period else { return .denied }
      reservations.insert(thread)
    }
    policies.append((thread, policy))
    return .ok
  }

  func taskEvents() -> (kicked: [UInt64], stops: [(thread: UInt64, process: UInt64)], exits: [Int64]) {
    condition.lock()
    defer { condition.unlock() }
    return (kicked, stops, exits)
  }

  /// What the scheduler and the memory package report: a process's usage
  /// and the CPU time of a thread or a job, by koid.
  func report(usage: ProcessUsage, ofProcess koid: UInt64) {
    record { $0.usages[koid] = usage }
  }

  func report(cpuTime: UInt64, of koid: UInt64) {
    record { $0.cpuTimes[koid] = cpuTime }
  }

  fileprivate func usage(ofProcess koid: UInt64) -> ProcessUsage {
    condition.lock()
    defer { condition.unlock() }
    return usages[koid] ?? ProcessUsage(startTime: 0, cpuTime: 0, residentBytes: 0, mappedBytes: 0)
  }

  fileprivate func cpuTime(of koid: UInt64) -> UInt64 {
    condition.lock()
    defer { condition.unlock() }
    return cpuTimes[koid] ?? 0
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

  fileprivate func park(_ ticket: SleepTicket) -> WaitEnd {
    condition.lock()
    while ends[ticket.slot] == nil {
      let deadline = deadlines[ticket.slot]
      let now = DispatchTime.now().uptimeNanoseconds
      if stopping[ticket.slot] || endsSleepsAtOnce == .cancelled {
        // A thread told to stop does not sleep.
        condition.unlock()
        space.pointee.interrupt(slot: ticket.slot, machine: machine(ticket.slot))
        condition.lock()
      } else if endsSleepsAtOnce == .timeout {
        condition.unlock()
        space.pointee.expire(ticket, machine: machine(ticket.slot))
        condition.lock()
      } else if deadline == .max {
        condition.wait()
      } else if now < deadline {
        _ = condition.wait(until: Date(timeIntervalSinceNow: Double(deadline - now) / 1e9))
      } else {
        // The timer: expiry goes through the wait table, which decides
        // whether the deadline or a wake came first.
        condition.unlock()
        space.pointee.expire(ticket, machine: machine(ticket.slot))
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
    /// One byte of the process's memory: the flat array below, the sparse
    /// runtime-initialized writable mappings above it.
    private func byte(at address: UInt64) -> UInt8? {
      if let at = index(address, 1) {
        return UnsafeRawPointer(host.words).load(fromByteOffset: at, as: UInt8.self)
      }
      return host.sparseLoad(address)
    }
    private func putByte(_ value: UInt8, at address: UInt64) -> Bool {
      if let at = index(address, 1) {
        UnsafeMutableRawPointer(host.words).storeBytes(of: value, toByteOffset: at, as: UInt8.self)
        return true
      }
      return host.sparseStore(value, to: address)
    }
    func loadUserByte(from address: UInt64) -> UInt8? {
      byte(at: address)
    }
    func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
      putByte(value, at: address)
    }
    func loadUserWord(from address: UInt64) -> UInt64? {
      if let at = index(address, 8) {
        return UnsafeRawPointer(host.words).loadUnaligned(fromByteOffset: at, as: UInt64.self)
      }
      var value: UInt64 = 0
      for offset: UInt64 in 0..<8 {
        guard let byte = byte(at: address &+ offset) else { return nil }
        value |= UInt64(byte) << (offset * 8)
      }
      return value
    }
    func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool {
      if let at = index(address, 8) {
        UnsafeMutableRawPointer(host.words).storeBytes(of: value, toByteOffset: at, as: UInt64.self)
        return true
      }
      for offset: UInt64 in 0..<8 {
        guard putByte(UInt8(truncatingIfNeeded: value >> (offset * 8)), at: address &+ offset)
        else { return false }
      }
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

  struct Machine: ThreadControlMachine {
    let host: Host
    let threadSlot: Int
    let cpuSlot: Int
    /// The process the calling thread runs in, which a kernel's machine
    /// reads from its CPU's current thread.
    var caller: UnsafeMutablePointer<ProcessCallState>? = nil
    func yield() { host.record { $0.yields += 1 } }
    var threadPointer: UInt64 { host.threadPointer(threadSlot) }
    func setThreadPointer(_ value: UInt64) { host.record { $0.threadPointers[threadSlot] = value } }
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
      host.park(ticket)
    }
    /// Jobs, processes and threads answer with the task space's records; the
    /// owner of every other object here answers version 1 of its topic with
    /// the object's koid.
    func objectInfo(
      _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
      bytesAvailable: UInt64
    ) -> ObjectInfoOutcome {
      if let caller,
        let outcome = host.tasks.pointee.objectInfo(
          object, version: version, address: address, bytesAvailable: bytesAvailable,
          caller: caller, machine: self)
      {
        return outcome
      }
      guard version == 1 else { return .unsupported }
      guard bytesAvailable >= 8 else { return .bufferTooSmall(8) }
      return copy.storeUserWord(object.pointee.koid, to: address) ? .written(8) : .fault
    }
    func destroy(_ header: UnsafePointer<ObjectHeader>) {
      let koid = header.pointee.koid
      host.record { $0.destroyed.append(koid) }
    }
    func lastHandleClosed(koid: UInt64, kind: UInt32) { host.record { $0.lastClosed.append(koid) } }
    func invalidated(process: UInt64, name: UInt64) {
      host.record { $0.invalidatedNames.append(name) }
    }
    func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {
      let koid = object.pointee.koid
      let terminal = object.pointee.kind == TarwinKind.process
        && object.pointee.signals & TarwinSignal.terminated != 0
      host.record {
        $0.signalChanges += 1
        if terminal { $0.terminationOrder.append((memoryRelease: false, koid: koid)) }
      }
    }
    func kick(process: UnsafeMutablePointer<ProcessCallState>) {
      let koid = process.pointee.koid
      host.record { $0.kicked.append(koid) }
    }
    func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
      host.stop(thread, of: process.pointee.koid)
    }
    func exitCurrentThread(code: Int64) { host.record { $0.exits.append(code) } }
    func terminated(process: UnsafeMutablePointer<ProcessCallState>) {
      let map = process.pointee.initialMap ?? 0
      let koid = process.pointee.koid
      var tableEmpty: Bool? = nil
      if host.probeTerminationTableAccess {
        tableEmpty = process.pointee.withTable(space: UnsafePointer(host.space), machine: self) {
          table, _ in table.count == 0
        }
      }
      host.record {
        $0.releasedMaps.append(map)
        $0.terminationOrder.append((memoryRelease: true, koid: koid))
        if let tableEmpty { $0.terminationTableEmpty.append(tableEmpty) }
        $0.memoryCrashesBeforeTermination.append($0.memoryCrashes.count)
      }
    }
    func prepareThread(
      _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
      of process: UnsafeMutablePointer<ProcessCallState>
    ) -> ThreadPreparation { host.prepare(thread.pointee.koid, launch) }
    func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
      host.record { $0.discarded.append(thread) }
    }
    func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
      host.record { $0.started.append(thread) }
    }
    func apply(
      _ policy: ThreadPolicy, toThread thread: UInt64,
      of process: UnsafeMutablePointer<ProcessCallState>
    ) -> ThreadApplyResult { host.apply(policy, thread) }
  }
}

extension Host.Machine: ExceptionMachine {
  func offerException(
    _ message: borrowing ExceptionMessage, exchange: UInt64, lane: ExceptionDestination,
    to handler: UnsafePointer<ObjectHeader>
  ) -> Bool {
    let koid = handler.pointee.koid
    let address = message.faultingAddress
    let cause = message.cause
    host.record {
      $0.offers.append((lane, exchange, koid, address))
      $0.offeredCauses.append(cause)
    }
    return host.onOffer?(lane, exchange, koid) ?? true
  }
  func recordCrash(_ message: borrowing ExceptionMessage) {
    let entry = (thread: message.threadKoid, address: message.faultingAddress, code: message.tirRuntimeCode, process: message.processKoid)
    host.record { $0.crashes.append(entry) }
  }

  func recordCrash(
    _ message: borrowing ExceptionMessage,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) {
    let entry = (thread: message.threadKoid, address: message.faultingAddress, code: message.tirRuntimeCode, process: process.pointee.koid)
    host.record { $0.crashes.append(entry) }
  }
  func sendCrashReport(
    _ message: borrowing ExceptionMessage, to reporter: UnsafePointer<ObjectHeader>
  ) -> Bool {
    let entry = (reporter.pointee.koid, message.threadKoid, message.faultingAddress)
    var accepted = true
    host.record {
      $0.reports.append((entry.0, entry.1, entry.2, $0.crashes.count))
      accepted = $0.reporterAccepts
    }
    return accepted
  }
}

extension Host.Machine: MemoryErrorMachine {
  func recordMemoryErrorCrash(
    _ evidence: borrowing MemoryErrorCrashEvidence,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) {
    let entry = (evidence.threadKoid, evidence.processKoid, evidence.retiredPage)
    host.record { $0.memoryCrashes.append(entry) }
  }

  func sendMemoryErrorReport(
    _ evidence: borrowing MemoryErrorCrashEvidence, to reporter: UnsafePointer<ObjectHeader>
  ) -> Bool {
    let entry = (reporter.pointee.koid, evidence.threadKoid, evidence.retiredPage)
    var accepted = true
    host.onMemoryErrorReport?(evidence, reporter)
    let lanes = host.exceptions?.pointee.laneCount ?? 0
    host.record {
      $0.memoryReports.append((entry.0, entry.1, entry.2, $0.memoryCrashes.count, lanes))
      accepted = $0.reporterAccepts
    }
    return accepted
  }
}

extension Host.Machine: CrashReporterMachine {
  func permitsCrashReporter(of process: UnsafeMutablePointer<ProcessCallState>) -> Bool {
    var entitled = false
    host.record { entitled = $0.crashReportsEntitled }
    return entitled
  }
}

extension Host.Machine: SystemInfoMachine {
  var systemInfo: PublishedSystemInfo { host.publishedInfo! }
}

extension Host.Machine: ThreadSpawnMachine {
  var pageBytes: UInt64 { 4096 }
  var defaultStackBytes: UInt64 { 512 * 1024 }
  func reserveThreadRegion(
    for thread: UInt64, guardBytes: UInt64, stackBytes: UInt64, controlBytes: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadRegion { host.reserve(thread, guardBytes, stackBytes, controlBytes) }
  func releaseThreadRegion(for thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    host.release(region: thread)
  }
}

extension Host.Machine: ProcessLaunchMachine {
  func prepareProcess(
    executable: UnsafePointer<ObjectHeader>, identity: ProcessIdentity, stackSize: UInt64
  ) -> ProcessPreparation { host.image(executable.pointee.koid, identity, stackSize) }
  func discardProcess(_ image: ProcessImage) { host.discard(image) }
}

extension CallProvider {
  mutating func call(_ number: UInt64, _ arguments: [UInt64]) -> CallResult {
    arguments.withUnsafeBufferPointer { invoke(number: number, words: $0) }
  }
}

let cancelled = waitCallCompletion(.cancelled).status
let timedOut = waitCallCompletion(.timeout).status

extension Host.Machine: TaskUsageMachine {
  func usage(ofProcess process: UnsafeMutablePointer<ProcessCallState>) -> ProcessUsage {
    host.usage(ofProcess: process.pointee.koid)
  }
  func cpuTime(
    ofThread thread: UnsafePointer<ObjectHeader>, of process: UnsafeMutablePointer<ProcessCallState>
  ) -> UInt64 { host.cpuTime(of: thread.pointee.koid) }
  func cpuTime(ofJob job: UnsafePointer<ObjectHeader>) -> UInt64 { host.cpuTime(of: job.pointee.koid) }
}

extension Host.Machine: DebugBreakMachine {
  func withCallerState(
    _ body: (UInt64, UnsafeBufferPointer<UInt64>, UnsafeBufferPointer<UInt64>) -> Void
  ) {
    var address: UInt64 = 0
    host.record { address = $0.callerAddress }
    let registers: [UInt64] = [address, 7, 9]
    let frames: [UInt64] = [address, 0x40_0010]
    registers.withUnsafeBufferPointer { registers in
      frames.withUnsafeBufferPointer { frames in body(address, registers, frames) }
    }
  }
}

extension Host.Machine: PresenceCallMachine {
  func forwardPresence(_ request: PresenceForward, words: UnsafeBufferPointer<UInt64>)
    -> PresenceOutcome
  {
    var answer = PresenceOutcome.submitted
    host.record {
      answer = $0.presenceAnswer
      if answer == .submitted { $0.presenceRequests.append((request, Array(words))) }
    }
    return answer
  }
}

extension Host {
  func forwardedPresence() -> [(request: PresenceForward, words: [UInt64])] {
    var requests: [(request: PresenceForward, words: [UInt64])] = []
    record { requests = $0.presenceRequests }
    return requests
  }
}
