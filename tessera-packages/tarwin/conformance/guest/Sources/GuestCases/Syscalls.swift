import GuestSuite
import TarwinABI
import TarwinCallKernel
import TarwinChannelCalls
import TarwinDiagnosticsKernel
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCKernel
import TarwinIPCObservers
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinKernelRandom
import TarwinRandomCalls
import TarwinRandomCore
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import TarwinTime
import TarwinTimeKernel

// The System calls suite (Tarwin §34.1): every call with valid and invalid
// arguments. The image composes the kernel's own call layer the way a kernel
// does: the dispatcher (`dispatchCall`), the providers of `tarwin-syscall`
// and the kernel call context (`TarwinCallKernel`) over its object space, job
// tree and wait tables. Each call of the train's generated table is entered
// through the dispatcher from the system library's code range.
//
// Which calls the image serves is the composition's own answer
// (`argumentCount(for:)`), never a list kept here: a call no provider claims
// is reported `not-composed`, so the suite's verdict is FAIL until the
// composition serves the whole table.
//
// The image runs privileged and without translation, so the user range is a
// block of its own memory and the copy primitive is a range-checked access;
// the trap entry and the unprivileged accessors are exercised by
// `tarwin-syscall/tests/UserTrapProbe`.

// MARK: The rest of the kernel, as this image has it

/// A launcher process on one processor with two thread slots, room for a few
/// more jobs, processes and threads, and the scheduler's and the memory
/// package's side of the call machine. A thread that parks gives the
/// processor to the other one (`whileParked`), which is what makes a wait
/// with no deadline end; a wait with a deadline ends when the clock, which
/// only moves when asked, reaches it.
private final class CallWorld {
  let userBase: UInt64
  let userBytes: UInt64
  var clock: UInt64 = 16
  var ends: [WaitEnd?] = [nil, nil]
  var deadlines: [UInt64] = [.max, .max]
  var whileParked: (() -> Void)?
  /// Sleeps that really queued and gave up the processor.
  var parks = 0
  /// A sleep nothing could end.
  var stuck = false
  var signalChanges = 0
  /// The scheduler's side: which thread of which process runs on each slot,
  /// and what the kernel told the scheduler.
  var runningThread: [UInt64] = [0, 0]
  var runningProcess: [UInt64] = [0, 0]
  var pointers: [UInt64] = [0, 0]
  var yields = 0
  var kicked: [UInt64] = []
  var stops: [UInt64] = []
  var exits: [Int64] = []
  var started: [UInt64] = []
  var prepared = 0
  var discarded = 0
  var ended = 0
  /// The scheduler's accounting, which only the scheduler moves: the
  /// processor time charged to a thread, a process or a job, by koid, and
  /// when each process's first thread was made runnable.
  var charges: [(koid: UInt64, time: UInt64)] = []
  var starts: [(process: UInt64, at: UInt64)] = []
  func charged(_ koid: UInt64) -> UInt64 {
    var total: UInt64 = 0
    for charge in charges where charge.koid == koid { total &+= charge.time }
    return total
  }
  var applied: ThreadPolicy?
  /// The processor time, in thousandths, real-time reservations may take.
  var realtimeCapacity: UInt64 = 500
  var threadSpace: UnsafeMutablePointer<KernelThreadSpace>
  /// The IPC objects of the kernel: its completion ports, the observers
  /// `Object.waitAsync` arms on other objects, and its timers.
  var ports: UnsafeMutablePointer<KernelPortSpace>
  var observers: UnsafeMutablePointer<KernelObserverSpace>
  var timers: UnsafeMutablePointer<KernelTimerSpace>
  /// The kernel's channels: the pairs `Channel.create` makes and the queues
  /// `Channel.write`, `read` and `peek` work on.
  var channels: UnsafeMutablePointer<KernelChannelSpace>
  /// The kernel's clocks (§17.1) on the counter `clock`, which at this
  /// frequency of one tick a nanosecond is also the Monotonic clock the
  /// waits and timers read; and what the clocks told the timers each time
  /// UTC changed: the UTC the time page showed by then.
  var clockSpace: KernelClockSpace?
  var clocks: KernelClockSpace { clockSpace! }
  var clockChanges: [UInt64?] = []
  /// The kernel's random generator (§10.4, §31) in pinned storage, and the
  /// machine generation it validates against. The image is a non-restorable
  /// debug harness: the seed material is fixed diagnostic bytes, never a
  /// launch input or hardware entropy, the same arrangement the execution
  /// probe uses (decision EX-192).
  var random: UnsafeMutablePointer<KernelRandom>?
  let randomEpoch = RandomEpoch.virtualMachine(low: 1, high: 2)
  /// The registered `Clock`, `Power` and `Launch` resources (§9.4). The
  /// boot path hands a handle to the one service each belongs to.
  var clockResource: UnsafePointer<ObjectHeader>?
  var powerResource: UnsafePointer<ObjectHeader>?
  var launchResource: UnsafePointer<ObjectHeader>?
  /// The object identifier source the object space uses, for the fixture
  /// objects (an executable's node) a scenario adds to a process's table.
  var koidSource: UnsafeMutablePointer<KoidSource>?
  /// Whether the process holds `tessera.power.wake`.
  var wakeEntitled = false
  /// How often the timer space asked a processor to program its timer.
  var timerPrograms = 0
  var space: UnsafeMutablePointer<KernelObjectSpace>
  var tasks: UnsafeMutablePointer<KernelTaskSpace>
  var process: UnsafeMutablePointer<ProcessCallState>?
  /// Every process the launch path made.
  var processes: [UnsafeMutablePointer<ProcessCallState>] = []
  let scratch: UnsafeMutableBufferPointer<UInt64>
  private var storage: [UnsafeMutableRawPointer] = []

  /// The published page `System.info` answers from (LibTessera 20.3).
  var systemInfo: PublishedSystemInfo?
  /// The thread regions the machine reserved for `Thread.spawn`, the ones it
  /// took back, and every launch the kernel had the machine prepare.
  var regions: [ThreadStackRegion] = []
  var regionsReleased = 0
  var launches: [(thread: UInt64, launch: ThreadLaunch)] = []
  /// What the loader/memory machine made for `Process.create`, and what it
  /// took back when no process came of it.
  var imageEntitlements: UInt64 = .max
  var imagesMade: [(executable: UInt64, map: UInt64, stack: UInt64)] = []
  var imagesDiscarded: [UInt64] = []
  var nextImageMap: UInt64 = 1

  /// The kernel's exception lanes and the exchanges in flight (§11.4),
  /// bound into the task space; what the machine was asked to do for the
  /// exception paths, and the answers it gives.
  var exceptions: UnsafeMutablePointer<KernelExceptionSpace>
  /// Whether the calling process's signed note grants `tessera.debug.crash`.
  var crashEntitled = false
  var offerAccepts = true
  var reporterAccepts = true
  var offers = 0
  var crashes = 0
  var reports = 0
  /// The pinned storage `withCallerState` lends the kernel for the calling
  /// thread's registers and backtrace: eight registers, four frames.
  var callerState: UnsafeMutableBufferPointer<UInt64>!

  /// The user block. Its first `dataBytes` are the process's data mapping;
  /// the rest is the part of the address space the machine reserves thread
  /// regions from. A region's stack and control block are charged to
  /// `stackMemory`, the memory the image has for stacks it builds; a guard
  /// costs none.
  static let dataBytes: UInt64 = 8192
  static let regionArena: UInt64 = 256 * 1024
  static let stackMemory: UInt64 = 64 * 1024
  static let defaultStackBytes: UInt64 = 16 * 1024
  static let pageBytes: UInt64 = 4096
  var dataRange: Range<UInt64> { userBase..<userBase + CallWorld.dataBytes }

  /// The kernel's diagnostics rings (LibTessera 20.1): one log ring and one
  /// trace ring for the image's one processor, in pinned regions the logger
  /// and trace services would map, and the shared bitmap of the categories
  /// being recorded. The scenarios read the rings back through the kernel's
  /// own readers over these mappings.
  var diagnostics: UnsafeMutablePointer<KernelDiagnosticsSpace>
  var logMapping = UnsafeMutableRawBufferPointer(start: nil, count: 0)
  var traceMapping = UnsafeMutableRawBufferPointer(start: nil, count: 0)
  var bitmapMapping = UnsafeMutableRawBufferPointer(start: nil, count: 0)
  /// Whether the calling process holds `tessera.trace`, which every signed
  /// note grants unless it is taken away.
  var traceEntitled = true
  /// How often the calls woke the log reader and the trace reader.
  var logWakes = 0
  var traceWakes = 0
  static let logRingBytes = 32_768
  static let traceRingSlots = 64
  static let traceBitmapBytes = 64

  static let threads = 2
  static let cells = 12
  static let events = 8
  static let jobs = 4
  static let processes = 4
  static let threadObjects = 4
  static let portObjects = 4
  static let portCapacity = 4
  static let observed = 4
  static let timerObjects = 4
  static let channelObjects = 4
  /// Messages and bytes one direction of a channel holds.
  static let channelMessages = 4
  static let channelQueueBytes = 512

  func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let bytes = MemoryLayout<T>.stride * count
    let raw = UnsafeMutableRawPointer.allocate(
      byteCount: bytes, alignment: max(MemoryLayout<T>.alignment, 16))
    raw.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
    storage.append(raw)
    return UnsafeMutableBufferPointer(start: raw.assumingMemoryBound(to: T.self), count: count)
  }

  init?(frequency: UInt64 = 1_000_000_000) {
    let block = Int(CallWorld.dataBytes + CallWorld.regionArena)
    let user = UnsafeMutableRawPointer.allocate(byteCount: block, alignment: 4096)
    user.initializeMemory(as: UInt8.self, repeating: 0, count: block)
    userBase = UInt64(UInt(bitPattern: user))
    userBytes = UInt64(block)
    scratch = .allocate(capacity: 16)
    scratch.initialize(repeating: 0)
    space = .allocate(capacity: 1)
    tasks = .allocate(capacity: 1)
    threadSpace = .allocate(capacity: 1)
    ports = .allocate(capacity: 1)
    observers = .allocate(capacity: 1)
    timers = .allocate(capacity: 1)
    channels = .allocate(capacity: 1)
    diagnostics = .allocate(capacity: 1)
    exceptions = .allocate(capacity: 1)
    storage.append(UnsafeMutableRawPointer(exceptions))
    storage.append(UnsafeMutableRawPointer(diagnostics))
    storage.append(UnsafeMutableRawPointer(channels))
    storage.append(UnsafeMutableRawPointer(ports))
    storage.append(UnsafeMutableRawPointer(observers))
    storage.append(UnsafeMutableRawPointer(timers))
    storage.append(UnsafeMutableRawPointer(threadSpace))
    storage.append(user)
    storage.append(UnsafeMutableRawPointer(scratch.baseAddress!))
    storage.append(UnsafeMutableRawPointer(space))
    storage.append(UnsafeMutableRawPointer(tasks))

    let koids = slab(KoidSource.self, 1)
    koids.initializeElement(at: 0, to: KoidSource())
    koidSource = koids.baseAddress!
    func queue() -> UnsafePointer<AddressQueue>? {
      let buckets = slab(AddressBucket.self, 16)
      for index in buckets.indices { buckets.initializeElement(at: index, to: AddressBucket()) }
      let sleepers = slab(AddressSleeper.self, CallWorld.threads)
      for index in sleepers.indices { sleepers.initializeElement(at: index, to: AddressSleeper()) }
      guard let table = AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096) else {
        return nil
      }
      let queue = slab(AddressQueue.self, 1)
      queue.initializeElement(at: 0, to: table)
      return UnsafePointer(queue.baseAddress!)
    }
    let readers = slab(EpochReaderSlot.self, 1)
    readers.initializeElement(at: 0, to: EpochReaderSlot())
    guard let addressWaits = queue(), let objectWaits = queue(),
      let objects = KernelObjectSpace(
        koids: UnsafePointer(koids.baseAddress!), readers: readers, addressWaits: addressWaits,
        objectWaits: objectWaits, eventSlots: slab(EventSlot.self, CallWorld.events),
        eventHeaders: slab(ObjectHeader.self, CallWorld.events * 2),
        eventRecords: slab(EventEndpoints.self, CallWorld.events),
        eventIndex: slab(Int.self, CallWorld.events * 4),
        waitPins: slab(WaitPin.self, CallWorld.threads), pinIndex: slab(Int.self, 4))
    else { return nil }
    space.initialize(to: objects)

    let jobs = CallWorld.jobs
    let processes = CallWorld.processes
    let nodes = slab(JobNode.self, jobs)
    for index in nodes.indices { nodes.initializeElement(at: index, to: JobNode()) }
    let members = slab(JobMember.self, processes)
    for index in members.indices { members.initializeElement(at: index, to: JobMember()) }
    let limits = JobLimits(
      processes: UInt32(processes), threadsPerProcess: UInt32(CallWorld.threads),
      handlesPerProcess: UInt32(CallWorld.cells), footprint: .max, cpuShare: 100, maxQos: 5,
      jetsamBand: 6, ioRank: 0, entitlements: .max, denials: 0, killOnClose: false)
    // The object pools are twice the tree's storage, so creation goes on
    // while destroyed objects wait out the read epoch.
    guard
      let taskSpace = KernelTaskSpace(
        space: UnsafePointer(space), rootLimits: limits, jobNodes: nodes, jobMembers: members,
        jobSlots: slab(JobSlot.self, jobs * 2), jobHeaders: slab(ObjectHeader.self, jobs * 2),
        jobOfNode: slab(Int.self, jobs), processSlots: slab(ProcessSlot.self, processes * 2),
        processHeaders: slab(ObjectHeader.self, processes * 2),
        processStates: slab(ProcessCallState.self, processes * 2),
        processOfMember: slab(Int.self, processes))
    else { return nil }
    tasks.initialize(to: taskSpace)
    space.pointee.bind(tasks: tasks)
    guard
      let threadObjects = KernelThreadSpace(
        space: UnsafePointer(space),
        threadSlots: slab(ThreadPoolSlot.self, CallWorld.threadObjects),
        threadHeaders: slab(ObjectHeader.self, CallWorld.threadObjects),
        threadRecords: slab(ThreadExecution.self, CallWorld.threadObjects))
    else { return nil }
    threadSpace.initialize(to: threadObjects)
    tasks.pointee.bind(threads: threadSpace)
    let exceptionLanes = 4
    var laneBuckets = 1
    while laneBuckets < exceptionLanes * 2 { laneBuckets *= 2 }
    guard
      let exceptionSpace = KernelExceptionSpace(
        space: UnsafePointer(space), lanes: slab(ExceptionLaneSlot.self, exceptionLanes),
        laneIndex: slab(Int.self, laneBuckets),
        exchanges: slab(ExceptionExchangeSlot.self, CallWorld.threads),
        threadIndex: slab(Int.self, 16), handlerIndex: slab(Int.self, 16))
    else { return nil }
    exceptions.initialize(to: exceptionSpace)
    tasks.pointee.bind(exceptions: UnsafePointer(exceptions))
    callerState = slab(UInt64.self, 16)
    let source = UnsafePointer(koids.baseAddress!)
    let portCount = CallWorld.portObjects
    let capacity = CallWorld.portCapacity
    guard
      let portSpace = KernelPortSpace(
        objects: UnsafePointer(space), koids: source,
        portRecords: slab(PortRecord.self, portCount), portHeaders: slab(ObjectHeader.self, portCount),
        portObjects: slab(PortObject.self, portCount), portIndex: slab(Int.self, portCount * 2),
        capacity: capacity, portPackets: slab(PortSlot.self, portCount * capacity),
        portOwners: slab(PortOwnerEntry.self, portCount * capacity))
    else { return nil }
    ports.initialize(to: portSpace)
    let observed = CallWorld.observed
    guard
      let observerSpace = KernelObserverSpace(
        records: slab(ObserverRecord.self, observed), lists: slab(SignalObservers.self, observed),
        slots: slab(ObserverSlot.self, observed * KernelObserverSpace.observersPerObject),
        index: slab(ObserverBucket.self, observed * 2))
    else { return nil }
    observers.initialize(to: observerSpace)
    let timerCount = CallWorld.timerObjects
    guard
      let timerSpace = KernelTimerSpace(
        objects: UnsafePointer(space), koids: source,
        timerRecords: slab(TimerRecord.self, timerCount),
        timerHeaders: slab(ObjectHeader.self, timerCount),
        timerIndex: slab(Int.self, timerCount * 2), timerShards: slab(TimerShard.self, 1),
        timerTables: slab(TimerTable.self, 1), perShard: timerCount,
        timerSlots: slab(TimerSlot.self, timerCount))
    else { return nil }
    timers.initialize(to: timerSpace)
    let pairs = CallWorld.channelObjects
    let messages = CallWorld.channelMessages
    let queueBytes = CallWorld.channelQueueBytes
    let lengths = slab(ChannelSize.self, pairs * 2 * messages)
    lengths.initialize(repeating: ChannelSize())
    let queues = slab(UInt8.self, pairs * 2 * queueBytes)
    guard
      let channelSpace = KernelChannelSpace(
        objects: UnsafePointer(space), koids: source,
        channelSlots: slab(ChannelSlot.self, pairs), channelHeaders: slab(ObjectHeader.self, pairs * 2),
        channelPairs: slab(ChannelPair.self, pairs), channelIndex: slab(Int.self, pairs * 2),
        messages: messages, queueBytes: queueBytes, queueLengths: lengths,
        queueStorage: UnsafeMutableRawBufferPointer(queues),
        queueGrants: slab(ObjectGrant.self, pairs * 2 * messages * 64))
    else { return nil }
    channels.initialize(to: channelSpace)
    // The resources of §9.4 this image has a service for, registered and
    // sealed as at the end of a kernel's boot, and the clocks started at
    // counter zero with no real-time clock to read UTC from.
    let rootJob = tasks.pointee.rootJob.pointee.koid
    let resourceHeaders = slab(ObjectHeader.self, 3)
    for index in resourceHeaders.indices {
      guard
        let header = ObjectHeader(
          source: koids[0], ownerJob: rootJob, kind: TarwinKind.resource,
          maximumRights: ResourceDirectory.maximumRights)
      else { return nil }
      resourceHeaders.initializeElement(at: index, to: header)
    }
    let resourceSlots = slab(ResourceSlot.self, TarwinResourceKind.kindCount)
    for index in resourceSlots.indices { resourceSlots.initializeElement(at: index, to: ResourceSlot()) }
    guard let made = ResourceDirectory(slots: resourceSlots) else { return nil }
    let directory = slab(ResourceDirectory.self, 1)
    directory.initializeElement(at: 0, to: made)
    guard directory[0].register(resourceHeaders[0], kind: .clock) == .created,
      directory[0].register(resourceHeaders[1], kind: .power) == .created,
      directory[0].register(resourceHeaders[2], kind: .launch) == .created
    else { return nil }
    directory[0].seal()
    tasks.pointee.bind(resources: UnsafePointer(directory.baseAddress!))
    clockResource = UnsafePointer(resourceHeaders.baseAddress!)
    powerResource = UnsafePointer(resourceHeaders.baseAddress! + 1)
    launchResource = UnsafePointer(resourceHeaders.baseAddress! + 2)
    let timePage = UnsafeMutableRawBufferPointer.allocate(byteCount: 16384, alignment: 16384)
    timePage.initializeMemory(as: UInt8.self, repeating: 0)
    storage.append(timePage.baseAddress!)
    guard
      let started = KernelClockSpace(
        state: slab(KernelClockState.self, 1).baseAddress!, freshPage: timePage,
        frequency: frequency, counter: 0, clockResource: resourceHeaders[0].koid,
        powerResource: resourceHeaders[1].koid)
    else { return nil }
    clockSpace = started
    // The kernel's random generator, seeded as a kernel seeds it at boot:
    // 64 bytes of boot seed and 32 of hardware entropy. Here both are fixed
    // diagnostic material — the image never restores and its fills are for
    // the wire contract, not for keys.
    var seedMaterial = InlineArray<96, UInt8>(repeating: 0x5a)
    let generator = withUnsafeMutableBytes(of: &seedMaterial) { input in
      KernelRandom(
        policy: .debugQEMU, bootSeed: .init(rebasing: UnsafeRawBufferPointer(input)[..<64]),
        hardware: .init(rebasing: UnsafeRawBufferPointer(input)[64...]), source: .emulatedTPM,
        generation: randomEpoch)
    }
    guard let generator else { return nil }
    let randomSlots = slab(KernelRandom.self, 1)
    randomSlots.initializeElement(at: 0, to: consume generator)
    random = randomSlots.baseAddress
    // What a kernel publishes once at boot: the image's own machine and the
    // limits this composition was given.
    let infoPage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: PublishedSystemInfo.byteCount, alignment: 8)
    storage.append(infoPage.baseAddress!)
    systemInfo = PublishedSystemInfo(
      page: infoPage,
      version: SystemVersionFacts(
        osCalVer: 2_026_111, libTesseraAbi: 2_026_111, buildId: 0x7461_7277_696e_0001,
        debugImage: true, certified: false),
      machine: SystemMachineFacts(
        arch: CallWorld.architecture, pageSize: UInt32(CallWorld.pageBytes), cpuCount: 1,
        performanceCpuCount: 1, memoryTotal: UInt64(block), cacheLineSize: 64, features: 0,
        model: 0),
      kernelVersion: (26, 11, 1),
      device: SystemDeviceFacts(
        deviceClass: 0, dynamicPlatform: 0, formFactor: 0, certified: false, attested: false),
      limits: SystemLimitFacts(
        maxHandles: UInt32(CallWorld.cells), maxChannelMessageBytes: UInt32(queueBytes),
        maxChannelHandles: 64, maxChannelQueueMessages: UInt32(messages),
        maxChannelQueueBytes: UInt64(queueBytes), maxPortUserPackets: UInt32(capacity),
        defaultStackSize: UInt32(CallWorld.defaultStackBytes), maxPathBytes: 0, maxNameBytes: 64,
        maxFileSize: 0, maxMappingBytes: UInt64(block), maxThreads: UInt32(CallWorld.threads),
        maxProcessesInJob: UInt32(processes), maxStreamBuffers: 0, maxLogMessageBytes: 4096))
    if systemInfo == nil { return nil }
    // The diagnostics rings of the image's one processor, pinned as a
    // kernel pins them: the regions the logger and trace services would
    // map, the cursor slabs the kernel keeps outside them and the bitmap.
    guard let logBytes = UserLogLayout.regionBytes(rings: 1, capacity: CallWorld.logRingBytes),
      let traceBytes = UserTraceRingLayout.regionBytes(
        rings: 1, capacity: CallWorld.traceRingSlots)
    else { return nil }
    let logRegion = UnsafeMutableRawBufferPointer.allocate(byteCount: logBytes, alignment: 4096)
    let traceRegion = UnsafeMutableRawBufferPointer.allocate(byteCount: traceBytes, alignment: 4096)
    let bitmapRegion = UnsafeMutableRawBufferPointer.allocate(
      byteCount: CallWorld.traceBitmapBytes, alignment: 8)
    storage.append(logRegion.baseAddress!)
    storage.append(traceRegion.baseAddress!)
    storage.append(bitmapRegion.baseAddress!)
    guard
      let rings = KernelDiagnosticsSpace(
        cpus: 1, logCapacity: CallWorld.logRingBytes, logRegion: logRegion,
        logCursors: slab(UserLogCursor.self, 1), traceCapacity: CallWorld.traceRingSlots,
        traceRegion: traceRegion, traceCursors: slab(UserTraceCursor.self, 1),
        enableRegion: bitmapRegion)
    else { return nil }
    diagnostics.initialize(to: rings)
    logMapping = logRegion
    traceMapping = traceRegion
    bitmapMapping = bitmapRegion
    process = launch(in: tasks.pointee.rootJob, entitlements: 0)
    if process == nil { return nil }
  }

  /// A process in `job`, as a kernel's launch path makes it: the storage of
  /// its threads and handles, and the entitlements of its signed executable.
  func launch(in job: UnsafePointer<ObjectHeader>, entitlements: UInt64)
    -> UnsafeMutablePointer<ProcessCallState>?
  {
    let threads = slab(ThreadSlot.self, CallWorld.threads)
    for index in threads.indices { threads.initializeElement(at: index, to: ThreadSlot()) }
    let made = tasks.pointee.createProcess(
      in: job, threads: threads, cells: slab(HandleCell.self, CallWorld.cells), salt: 7,
      executableEntitlements: entitlements,
      machine: CallGuestMachine(world: self, threadSlot: 0))
    if let made { processes.append(made) }
    return made
  }

  /// The wire value of this machine's architecture (LibTessera 20.3).
  static var architecture: UInt32 {
    #if arch(arm64)
      return 0
    #elseif arch(x86_64)
      return 1
    #else
      return 2
    #endif
  }

  /// The memory side of `Thread.spawn`: the lowest free run of the arena
  /// that holds the guard, the stack and the control block, with the stack
  /// and the block zero-filled.
  func reserve(
    thread: UInt64, process: UInt64, guardBytes: UInt64, stackBytes: UInt64, controlBytes: UInt64
  ) -> ThreadRegion {
    let low = userBase + CallWorld.dataBytes
    let high = userBase + userBytes
    let (partial, first) = guardBytes.addingReportingOverflow(stackBytes)
    let (total, second) = partial.addingReportingOverflow(controlBytes)
    guard !first, !second, total != 0, total <= high - low else { return .invalidArgument }
    var base = low
    var moved = true
    while moved {
      moved = false
      for region in regions where region.base < base + total && base < region.end {
        base = region.end
        moved = true
        if base > high - total { return .invalidArgument }
      }
    }
    var charged = stackBytes + controlBytes
    for region in regions { charged += region.stackBytes + region.controlBytes }
    guard charged <= CallWorld.stackMemory else { return .outOfMemory }
    UnsafeMutableRawPointer(bitPattern: UInt(base + guardBytes))!.initializeMemory(
      as: UInt8.self, repeating: 0, count: Int(stackBytes + controlBytes))
    regions.append(
      ThreadStackRegion(
        thread: thread, process: process, base: base, guardBytes: guardBytes,
        stackBytes: stackBytes, controlBytes: controlBytes))
    return .reserved(base: base)
  }
  /// The thread's region goes back: it was not created, or it has stopped
  /// and nothing uses its stacks.
  func releaseRegion(thread: UInt64) {
    guard let index = regions.firstIndex(where: { $0.thread == thread }) else { return }
    regions.remove(at: index)
    regionsReleased += 1
  }
  /// The anonymous reservation a process image no longer needs. Creation
  /// reserves it before the process and its main thread have koids; once the
  /// thread is prepared the region carries both.
  func releaseImageRegion(_ launch: ThreadLaunch) {
    let base = launch.stackBase - ThreadLaunch.minimumGuardBytes
    guard let index = regions.firstIndex(where: { $0.thread == 0 && $0.base == base }) else {
      return
    }
    regions.remove(at: index)
    regionsReleased += 1
  }
  func releaseRegions(process: UInt64) {
    while let index = regions.firstIndex(where: { $0.process == process }) {
      regions.remove(at: index)
      regionsReleased += 1
    }
  }

  func release() {
    for pointer in storage { pointer.deallocate() }
    storage.removeAll()
  }
}

/// A reservation of the address space for a thread whose stack the kernel
/// builds: the guard, then the stack, then the thread control block.
private struct ThreadStackRegion {
  var thread: UInt64
  var process: UInt64
  var base: UInt64
  var guardBytes: UInt64
  var stackBytes: UInt64
  var controlBytes: UInt64
  var stack: Range<UInt64> { base + guardBytes..<base + guardBytes + stackBytes }
  var control: Range<UInt64> { stack.upperBound..<stack.upperBound + controlBytes }
  var end: UInt64 { control.upperBound }
}

private struct GuestUserCopy: UserCopyPrimitive {
  let base: UInt64
  let bytes: UInt64
  private func pointer(_ address: UInt64, _ count: UInt64) -> UnsafeMutableRawPointer? {
    guard userBufferInRange(address, count, base, base + bytes) else { return nil }
    return UnsafeMutableRawPointer(bitPattern: UInt(address))
  }
  func loadUserByte(from address: UInt64) -> UInt8? {
    pointer(address, 1)?.load(as: UInt8.self)
  }
  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
    guard let target = pointer(address, 1) else { return false }
    target.storeBytes(of: value, as: UInt8.self)
    return true
  }
  func loadUserWord(from address: UInt64) -> UInt64? {
    pointer(address, 8)?.loadUnaligned(as: UInt64.self)
  }
  func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool {
    guard let target = pointer(address, 8) else { return false }
    target.storeBytes(of: value, as: UInt64.self)
    return true
  }
  func loadUserBytes(from address: UInt64, into destination: UnsafeMutableRawBufferPointer) -> Bool {
    guard let source = pointer(address, UInt64(destination.count)) else { return false }
    destination.copyMemory(from: UnsafeRawBufferPointer(start: source, count: destination.count))
    return true
  }
  func storeUserBytes(_ source: UnsafeRawBufferPointer, to address: UInt64) -> Bool {
    guard let target = pointer(address, UInt64(source.count)) else { return false }
    UnsafeMutableRawBufferPointer(start: target, count: source.count).copyMemory(from: source)
    return true
  }
}

/// A wait word of the process. The image is not translated, so the address
/// is the physical one.
private struct GuestWaitWord: PinnedWaitWord {
  let address: UInt64
  let width: UInt32
  var physical: WaitAddress {
    WaitAddress(frame: address >> 12, offset: UInt32(truncatingIfNeeded: address & 4095))
  }
  func load() -> UInt64? {
    guard let pointer = UnsafeRawPointer(bitPattern: UInt(address)) else { return nil }
    return width == 8
      ? pointer.loadUnaligned(as: UInt64.self) : UInt64(pointer.loadUnaligned(as: UInt32.self))
  }
}

private struct CallGuestMachine: ThreadControlMachine, TaskUsageMachine, TimerCallMachine,
  TimeCallMachine, ThreadSpawnMachine, SystemInfoMachine, DiagnosticsMachine
{
  /// `tessera.trace`, which every signed note grants unless it is taken
  /// away: the image grants it to its processes while the scenario says so.
  var callerMayTrace: Bool { world.traceEntitled }
  /// The logger service's thread is made runnable; the image has none, so
  /// the wake is only recorded.
  func wakeLogReader() { world.logWakes &+= 1 }
  func wakeTraceReader() { world.traceWakes &+= 1 }
  var systemInfo: PublishedSystemInfo { world.systemInfo! }
  var pageBytes: UInt64 { CallWorld.pageBytes }
  var defaultStackBytes: UInt64 { CallWorld.defaultStackBytes }
  func reserveThreadRegion(
    for thread: UInt64, guardBytes: UInt64, stackBytes: UInt64, controlBytes: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadRegion {
    world.reserve(
      thread: thread, process: process.pointee.koid, guardBytes: guardBytes,
      stackBytes: stackBytes, controlBytes: controlBytes)
  }
  func releaseThreadRegion(for thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    world.releaseRegion(thread: thread)
  }
  let world: CallWorld
  let threadSlot: Int
  /// The process of the thread that made the call, where there is one.
  var caller: UnsafeMutablePointer<ProcessCallState>? = nil
  var copy: GuestUserCopy { GuestUserCopy(base: world.userBase, bytes: world.userBytes) }
  var userRange: Range<UInt64> { world.userBase..<world.userBase + world.userBytes }
  var cpuSlot: Int { 0 }
  func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (GuestWaitWord) -> R) -> R? {
    guard userBufferInRange(address, UInt64(width), userRange.lowerBound, userRange.upperBound)
    else { return nil }
    return body(GuestWaitWord(address: address, width: width))
  }
  func critical<R>(_ body: () -> R) -> R { body() }
  func monotonic() -> UInt64 { world.clock }
  func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
  func schedule(_ event: AddressChange, deadline: UInt64) {
    switch event {
    case .block(let ticket, _, _):
      world.ends[ticket.slot] = nil
      world.deadlines[ticket.slot] = deadline
    case .ready(let ticket, _, _, let reason):
      world.ends[ticket.slot] = reason
    case .move: break
    }
  }
  func yield() { world.yields += 1 }
  var threadPointer: UInt64 { world.pointers[threadSlot] }
  func setThreadPointer(_ value: UInt64) { world.pointers[threadSlot] = value }
  func park(_ ticket: SleepTicket) -> WaitEnd {
    let slot = ticket.slot
    if world.ends[slot] == nil {
      world.parks += 1
      // The processor goes to the other thread.
      if let other = world.whileParked {
        world.whileParked = nil
        other()
      }
    }
    if world.ends[slot] == nil, world.deadlines[slot] != .max {
      // Nothing else is runnable: time passes until the timer fires.
      if world.clock < world.deadlines[slot] { world.clock = world.deadlines[slot] }
      world.space.pointee.expire(ticket, machine: self)
    }
    if world.ends[slot] == nil {
      world.stuck = true
      world.space.pointee.interrupt(slot: slot, machine: self)
    }
    let end = world.ends[slot] ?? .cancelled
    world.ends[slot] = nil
    return end
  }
  func objectInfo(
    _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
    bytesAvailable: UInt64
  ) -> ObjectInfoOutcome {
    // Jobs, processes and threads are the task space's; the image has no
    // other object with an info record.
    guard let caller else { return .unsupported }
    return world.tasks.pointee.objectInfo(
      object, version: version, address: address, bytesAvailable: bytesAvailable,
      caller: caller, machine: self) ?? .unsupported
  }
  /// The image's one user mapping is the user block, all of it resident.
  func usage(ofProcess process: UnsafeMutablePointer<ProcessCallState>) -> ProcessUsage {
    let koid = process.pointee.koid
    return ProcessUsage(
      startTime: world.starts.first(where: { $0.process == koid })?.at ?? 0,
      cpuTime: world.charged(koid), residentBytes: world.userBytes, mappedBytes: world.userBytes)
  }
  func cpuTime(
    ofThread thread: UnsafePointer<ObjectHeader>, of process: UnsafeMutablePointer<ProcessCallState>
  ) -> UInt64 { world.charged(thread.pointee.koid) }
  func cpuTime(ofJob job: UnsafePointer<ObjectHeader>) -> UInt64 { world.charged(job.pointee.koid) }
  /// The clocks' side of the machine (§17.1): the counter, the scheduler's
  /// account of the thread on this slot, and the replanning of timers on
  /// UTC deadlines, of which this image has none to move.
  func clockCounter() -> UInt64 { world.clock }
  func cpuTimeOfCurrentThread() -> UInt64 { world.charged(world.runningThread[threadSlot]) }
  func clocksChanged(_ clocks: SystemClocks, counter: UInt64) {
    world.clockChanges.append(clocks.read(counter: counter)?.utc)
  }
  /// An object's last reference went: its owning space takes it back.
  func destroy(_ header: UnsafePointer<ObjectHeader>) {
    if world.channels.pointee.destroy(header) { return }
    if world.ports.pointee.destroy(header) { return }
    _ = world.timers.pointee.destroy(header)
  }
  func lastHandleClosed(koid: UInt64, kind: UInt32) {
    if kind == TarwinKind.port { world.ports.pointee.lastHandleClosed(koid: koid) }
    if kind == TarwinKind.channel { world.channels.pointee.lastHandleClosed(koid: koid) }
  }
  func invalidated(process: UInt64, name: UInt64) {
    world.ports.pointee.invalidated(process: process, name: name)
  }
  func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {
    world.observers.pointee.signalsChanged(koid: object.pointee.koid)
    world.signalChanges += 1
  }
  // The port and timer side of the machine (§16.3, §17.2). The image has no
  // Memory objects, so no handle resolves to one and nothing can be pinned
  // for a port's rings.
  func pinPortRing(memory: UnsafePointer<ObjectHeader>, offset: UInt64, length: UInt64)
    -> PortRingPin
  { .refused(2) }
  func unpinPortRing(_ pin: UInt64) {}
  func ringBackend(_ notifications: KernelPortNotifications<CallGuestMachine>) -> GuestRingBackend {
    GuestRingBackend(machine: self, notifications: notifications)
  }
  func portEvent(_ event: PortQueueEvent) {
    if case .rearm(_, let operation) = event { world.observers.pointee.consumed(operation) }
  }
  func cancelOperation(port: UInt64, source: UInt64, operation: PortOperation) {
    world.observers.pointee.cancelled(operation)
    world.timers.pointee.cancelled(operation)
  }
  func disarmOperation(port: UInt64, source: UInt64, operation: PortOperation) {
    world.observers.pointee.portClosed(operation)
  }
  var wakeEntitled: Bool { world.wakeEntitled }
  func timerDeadlineChanged(shard: Int, deadline: UInt64) { world.timerPrograms += 1 }
  func kick(process: UnsafeMutablePointer<ProcessCallState>) {
    world.kicked.append(process.pointee.koid)
  }
  /// The thread is to stop at its next return to user mode; a sleep it is in
  /// ends now.
  func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    world.stops.append(thread)
    for slot in world.runningThread.indices where world.runningThread[slot] == thread {
      world.space.pointee.interrupt(
        slot: slot, machine: CallGuestMachine(world: world, threadSlot: slot))
    }
  }
  /// The running thread leaves for good: the scheduler takes it off its slot
  /// and tells the task space it has stopped.
  func exitCurrentThread(code: Int64) {
    world.exits.append(code)
    let thread = world.runningThread[threadSlot]
    let owner = world.runningProcess[threadSlot]
    guard thread != 0, let process = world.processes.first(where: { $0.pointee.koid == owner })
    else { return }
    world.runningThread[threadSlot] = 0
    world.runningProcess[threadSlot] = 0
    world.tasks.pointee.threadStopped(thread, of: process, code: code, machine: self)
    world.releaseRegion(thread: thread)
  }
  func terminated(process: UnsafeMutablePointer<ProcessCallState>) {
    world.ended += 1
    world.releaseRegions(process: process.pointee.koid)
  }
  /// The memory package's side of Thread.create: the stack lies in the
  /// process's writable mapping, the guard below it is inaccessible and the
  /// control block is mapped. The image's one writable user mapping is the
  /// data mapping at the start of the user block. A stack the kernel built
  /// (Thread.spawn) is found by its thread instead: the launch must be the
  /// region the machine reserved for it.
  func prepareThread(
    _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadPreparation {
    let koid = thread.pointee.koid
    var regionIndex = world.regions.firstIndex(where: { $0.thread == koid })
    if regionIndex == nil,
      let anonymous = world.regions.firstIndex(where: {
        $0.thread == 0 && $0.stack.lowerBound == launch.stackBase
          && $0.stackBytes == launch.stackSize && $0.control.contains(launch.threadControlBlock)
      })
    {
      // A process image is prepared before the process and its main thread
      // exist. The first launch of that image adopts its reservation, so a
      // failure from here is cleaned up with the process like any other
      // thread's stack.
      world.regions[anonymous].thread = koid
      world.regions[anonymous].process = process.pointee.koid
      regionIndex = anonymous
    }
    if let index = regionIndex {
      let region = world.regions[index]
      guard launch.stackBase == region.stack.lowerBound, launch.stackSize == region.stackBytes,
        region.guardBytes >= ThreadLaunch.minimumGuardBytes,
        region.control.contains(launch.threadControlBlock)
      else { return .invalidArgument }
    } else {
      let mapped = world.dataRange
      guard mapped.contains(launch.stackBase),
        launch.stackSize <= mapped.upperBound - launch.stackBase,
        launch.stackBase >= ThreadLaunch.minimumGuardBytes,
        !mapped.overlaps(launch.stackBase - ThreadLaunch.minimumGuardBytes..<launch.stackBase),
        mapped.contains(launch.threadControlBlock)
      else { return .invalidArgument }
    }
    world.launches.append((koid, launch))
    world.prepared += 1
    return .ready
  }
  func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    world.discarded += 1
  }
  func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    world.started.append(thread)
    let koid = process.pointee.koid
    if !world.starts.contains(where: { $0.process == koid }) {
      world.starts.append((koid, world.clock))
    }
  }
  /// The scheduler's side of a thread policy: a real-time reservation is
  /// admitted while its share of the processor fits what is left for them.
  func apply(
    _ policy: ThreadPolicy, toThread thread: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadApplyResult {
    if case .realtime(let period, let computation, _) = policy {
      let (scaled, overflow) = computation.multipliedReportingOverflow(by: 1000)
      guard !overflow, scaled / period <= world.realtimeCapacity else { return .denied }
    }
    world.applied = policy
    return .ok
  }
}

/// The machine's side of the exception paths (§11.4): what it is asked to
/// carry for a faulting thread is recorded, and its answers are the world's,
/// so a scenario decides which offers and reports the channels take.
extension CallGuestMachine: ExceptionMachine {
  func offerException(
    _ message: borrowing ExceptionMessage, exchange: UInt64, lane: ExceptionDestination,
    to handler: UnsafePointer<ObjectHeader>
  ) -> Bool {
    world.offers &+= 1
    return world.offerAccepts
  }
  func recordCrash(_ message: borrowing ExceptionMessage) {
    world.crashes &+= 1
  }
  func sendCrashReport(
    _ message: borrowing ExceptionMessage, to reporter: UnsafePointer<ObjectHeader>
  ) -> Bool {
    world.reports &+= 1
    return world.reporterAccepts
  }
}

extension CallGuestMachine: CrashReporterMachine {
  /// The signed-note grant is the image's: the world answers for the
  /// process the scenario launched.
  func permitsCrashReporter(of process: UnsafeMutablePointer<ProcessCallState>) -> Bool {
    world.crashEntitled
  }
}

/// The random generator's side of the machine (§10.4): the image has one
/// processor and its calls never sleep inside the generator, so the RNG
/// lock the contract speaks of is the machine's ordinary serialization.
extension CallGuestMachine: KernelRandomCallContext {
  func freshSeed(into output: UnsafeMutableRawBufferPointer) -> RandomEpoch? {
    guard let random = world.random else { return nil }
    let epoch = world.randomEpoch
    return random.pointee.fill(output, generation: epoch) ? epoch : nil
  }
  func copyOut(to address: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    copy.storeUserBytes(bytes, to: address)
  }
}

extension CallGuestMachine: DebugBreakMachine {
  /// The calling thread's user state as it entered the kernel: the pinned
  /// words of the world stand in for the register snapshot and the frame
  /// backtrace the architecture would have collected.
  func withCallerState(
    _ body: (
      _ address: UInt64, _ registers: UnsafeBufferPointer<UInt64>,
      _ backtrace: UnsafeBufferPointer<UInt64>
    ) -> Void
  ) {
    let state = world.callerState!
    state[0] = world.userBase + 64
    let registers = UnsafeBufferPointer(start: state.baseAddress!, count: 8)
    let backtrace = UnsafeBufferPointer(start: state.baseAddress! + 8, count: 4)
    body(world.userBase + 64, registers, backtrace)
  }
}

/// The loader and memory manager's side of `Process.create` (§11.2): an
/// executable image is an entry in the image's user block, a region for the
/// main thread and the pinned per-process storage the task space is handed.
extension CallGuestMachine: ProcessLaunchMachine {
  func prepareProcess(
    executable: UnsafePointer<ObjectHeader>, identity: ProcessIdentity, stackSize: UInt64
  ) -> ProcessPreparation {
    let page = CallWorld.pageBytes
    let asked = stackSize == 0 ? CallWorld.defaultStackBytes : stackSize
    guard asked <= UInt64.max - (page - 1) else { return .invalidArgument }
    let stackBytes = (asked + page - 1) & ~(page - 1)
    let reserved = world.reserve(
      thread: 0, process: 0, guardBytes: ThreadLaunch.minimumGuardBytes,
      stackBytes: stackBytes, controlBytes: page)
    let base: UInt64
    switch reserved {
    case .reserved(let lowest): base = lowest
    case .invalidArgument: return .invalidArgument
    case .outOfMemory: return .outOfMemory
    }
    let stackBase = base + ThreadLaunch.minimumGuardBytes
    guard
      let launch = ThreadLaunch(
        entry: world.userBase + 64, argument: 0, stackBase: stackBase, stackSize: stackBytes,
        threadControlBlock: stackBase + stackBytes)
    else { return .invalidArgument }
    let threads = world.slab(ThreadSlot.self, CallWorld.threads)
    for index in threads.indices { threads.initializeElement(at: index, to: ThreadSlot()) }
    let storage = ProcessStorage(
      threads: threads, cells: world.slab(HandleCell.self, CallWorld.cells))
    let map = world.nextImageMap
    world.nextImageMap &+= 1
    world.imagesMade.append((executable.pointee.koid, map, stackBytes))
    return .ready(
      ProcessImage(
        map: map, launch: launch, executableEntitlements: world.imageEntitlements,
        salt: UInt8(truncatingIfNeeded: map), storage: storage))
  }

  func discardProcess(_ image: ProcessImage) {
    world.imagesDiscarded.append(image.map)
    world.releaseImageRegion(image.launch)
  }
}

/// The owners of what a port's submission ring carries: signal waits and
/// timers go to the kernel's observer and timer spaces. No channel and no
/// asynchronous call of another package is composed, so those are refused
/// the way an owner that does not carry them refuses.
private struct GuestRingBackend: PortRingBackend, PortNotifications {
  let machine: CallGuestMachine
  var notifications: KernelPortNotifications<CallGuestMachine>

  mutating func waitSignal(
    process: UInt64, object: UInt64, mask: UInt32, mode: SignalWaitMode,
    key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> SignalRingArmResult {
    KernelRingSignals(observers: UnsafePointer(machine.world.observers)).waitSignal(
      process: process, object: object, mask: mask, mode: mode, key: key, table: table,
      at: now, port: port, queue: &queue)
  }
  mutating func setTimer(
    process: UInt64, object: UInt64, first: UInt64, period: UInt64, slack: UInt64,
    wake: Bool, key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> TimerArmResult {
    KernelRingTimers(timers: UnsafePointer(machine.world.timers), machine: machine).setTimer(
      process: process, object: object, first: first, period: period, slack: slack,
      wake: wake, key: key, table: table, at: now, port: port, queue: &queue)
  }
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
  mutating func submitCall(
    process: UInt64, call: PortCallSubmission, table: inout HandleTable,
    at now: UInt64, port: UInt64, queue: inout CompletionPort
  ) -> RingCallOutcome { .unsupported(call.call) }
  mutating func portEvent(_ event: PortQueueEvent) { notifications.portEvent(event) }
  mutating func wakeOne(port: UInt64) { notifications.wakeOne(port: port) }
  mutating func scheduleCancel(port: UInt64, source: UInt64, operation: PortOperation) {
    notifications.scheduleCancel(port: port, source: source, operation: operation)
  }
}

/// The completion array of a `Port.wait`, in the user block.
private struct GuestPortMemory: PortWaitUserOutput {
  let userRange: Range<UInt64>
  mutating func withWritableCompletions(
    _ bytes: Range<UInt64>, _ body: (UnsafeMutableRawBufferPointer) -> CallResult
  ) -> CallResult? {
    guard userBufferInRange(
      bytes.lowerBound, UInt64(bytes.count), userRange.lowerBound, userRange.upperBound),
      let start = UnsafeMutableRawPointer(bitPattern: UInt(bytes.lowerBound))
    else { return nil }
    return body(UnsafeMutableRawBufferPointer(start: start, count: bytes.count))
  }
}

/// A channel message's user memory (§16.1). A write's handle names and bytes
/// are copied out of the user block before any lock is taken, so the kernel
/// works on a capture the caller can no longer change; a read's buffers are
/// the user block itself, which this untranslated image never faults on.
private struct GuestChannelMemory: ChannelUserInput, ChannelUserOutput {
  let userRange: Range<UInt64>
  private func inside(_ span: Range<UInt64>) -> Bool {
    span.isEmpty
      || userBufferInRange(
        span.lowerBound, UInt64(span.count), userRange.lowerBound, userRange.upperBound)
  }
  mutating func withCaptured(
    names: Range<UInt64>, bytes: Range<UInt64>?,
    _ body: (UnsafeBufferPointer<UInt64>, UnsafeRawBufferPointer?) -> CallResult
  ) -> CallResult? {
    guard inside(names), names.count % 8 == 0 else { return nil }
    var handles = [UInt64](repeating: 0, count: names.count / 8)
    for index in handles.indices {
      handles[index] = UnsafeRawPointer(bitPattern: UInt(names.lowerBound) + UInt(index * 8))!
        .loadUnaligned(as: UInt64.self)
    }
    var data: [UInt8]? = nil
    if let bytes, inside(bytes) {
      var copy = [UInt8](repeating: 0, count: bytes.count)
      if !bytes.isEmpty {
        copy.withUnsafeMutableBytes {
          $0.copyMemory(
            from: UnsafeRawBufferPointer(
              start: UnsafeRawPointer(bitPattern: UInt(bytes.lowerBound)), count: bytes.count))
        }
      }
      data = copy
    }
    return handles.withUnsafeBufferPointer { handles in
      guard let data else { return body(handles, nil) }
      return data.withUnsafeBytes { body(handles, $0) }
    }
  }
  mutating func withWritable(
    bytes: Range<UInt64>, names: Range<UInt64>,
    _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) -> CallResult
  ) -> CallResult? {
    guard inside(bytes), inside(names), names.count % 8 == 0, !bytes.overlaps(names) else {
      return nil
    }
    let data = UnsafeMutableRawBufferPointer(
      start: bytes.isEmpty ? nil : UnsafeMutableRawPointer(bitPattern: UInt(bytes.lowerBound)),
      count: bytes.count)
    let handles = UnsafeMutableBufferPointer<UInt64>(
      start: names.isEmpty
        ? nil
        : UnsafeMutableRawPointer(bitPattern: UInt(names.lowerBound))?.assumingMemoryBound(
          to: UInt64.self),
      count: names.count / 8)
    return body(data, handles)
  }
}

private typealias CallContext = KernelCallContext<CallGuestMachine>
/// The channel calls' context. The image has no memory manager under its
/// user block, so no payload goes the copy-on-write way of §16.1: every
/// message is copied into its queue.
private typealias ChannelContext = KernelChannelContext<CallGuestMachine, ChannelWriteNoPageTransfers>
private typealias ChannelProviders = Pair<
  ChannelCreateCalls<ChannelContext>,
  Pair<
    ChannelWriteCalls<
      ChannelContext, GuestChannelMemory, KernelRetirement<CallGuestMachine>,
      ChannelWriteNoPageTransfers
    >,
    ChannelReceiveCalls<ChannelContext, GuestChannelMemory>
  >
>
private typealias PortContext = KernelPortContext<CallGuestMachine>
private typealias TimerContext = KernelTimerContext<CallGuestMachine>
private typealias ObserverContext = KernelObserverContext<CallGuestMachine>
/// The providers over the port, observer and timer spaces.
private typealias IPCProviders = Pair<
  PortCalls<PortContext>,
  Pair<
    PortWaitCalls<PortContext, GuestPortMemory, KernelPortWaiter<CallGuestMachine>>,
    Pair<TimerCalls<TimerContext>, WaitAsyncCalls<ObserverContext>>
  >
>
private typealias TaskContext = KernelTaskContext<CallGuestMachine>
private typealias TimeContext = KernelTimeContext<CallGuestMachine>
/// The time calls and the time service's clock calls over the kernel's
/// clocks.
private typealias TimeProviders = Pair<
  TimeCalls<TimeContext>, Pair<TimeDetailsCalls<TimeContext>, ClockCalls<TimeContext>>
>
private typealias Pair<A: CallProvider, B: CallProvider> = CallProviderRouter<A, B>

/// The providers over the object space, and the ones over the task space.
private typealias ObjectProviders = Pair<
  HandleCalls<ChannelContext>,
  Pair<
    EventCalls<CallContext>,
    Pair<
      ObjectWaitCalls<CallContext>,
      Pair<
        ObjectPropertyCalls<CallContext>, Pair<WaitCalls<CallContext>, ThreadCalls<CallContext>>
      >
    >
  >
>
private typealias ProcessProviders = Pair<
  ProcessCurrentCalls<TaskContext>,
  Pair<
    ProcessExitCalls<TaskContext>,
    Pair<
      ProcessControlCalls<TaskContext>,
      Pair<JobControlCalls<TaskContext>, ProcessCreationCalls<TaskContext>>
    >
  >
>
private typealias ThreadProviders = Pair<
  ThreadCurrentCalls<TaskContext>,
  Pair<
    ThreadExitCalls<TaskContext>,
    Pair<
      ThreadCreationCalls<TaskContext>,
      Pair<ThreadManagementCalls<TaskContext>, ThreadControlCalls<TaskContext>>
    >
  >
>

/// The composition: each provider owns its call numbers, and the adapter
/// around them copies an argument block that did not fit in registers.
/// `System.info` and the fused `Thread.spawn`, over the task space.
private typealias SystemProviders = Pair<
  Pair<SystemInfoCalls<TaskContext>, ThreadSpawnCalls<TaskContext>>,
  Pair<CrashReporterCalls<TaskContext>, DebugCalls<TaskContext>>
>

/// `Log.write` and the six trace calls, over the kernel's diagnostics space,
/// and `Random.fill` over the kernel's generator.
private typealias DiagnosticsProviders = Pair<
  LogCalls<KernelDiagnosticsContext<CallGuestMachine>>,
  Pair<TraceCalls<KernelDiagnosticsContext<CallGuestMachine>>, RandomCalls<CallGuestMachine>>
>

private typealias Composition = UserCopyProvider<
  Pair<
    Pair<SystemProviders, ObjectProviders>,
    Pair<
      ProcessProviders,
      Pair<
        ThreadProviders,
        Pair<IPCProviders, Pair<ChannelProviders, Pair<TimeProviders, DiagnosticsProviders>>>
      >
    >
  >, GuestUserCopy
>

private let libraryCode: Range<UInt64> = 0x1000..<0x2000

private struct Calls {
  let world: CallWorld
  let process: UnsafeMutablePointer<ProcessCallState>

  var user: UInt64 { world.userBase }
  var userEnd: UInt64 { world.userBase + world.userBytes }

  /// The thread of this process that runs on `slot`, or zero.
  func running(_ slot: Int) -> UInt64 {
    world.runningProcess[slot] == process.pointee.koid ? world.runningThread[slot] : 0
  }

  func callContext(_ slot: Int) -> CallContext {
    KernelCallContext(
      space: UnsafePointer(world.space), process: process,
      machine: CallGuestMachine(world: world, threadSlot: slot, caller: process))
  }
  func timerContext(_ slot: Int) -> TimerContext {
    TimerContext(
      calls: callContext(slot), timers: UnsafePointer(world.timers),
      ports: UnsafePointer(world.ports))
  }
  func channelContext(_ slot: Int) -> ChannelContext {
    KernelChannelContext(
      calls: callContext(slot), channels: UnsafePointer(world.channels),
      transfers: ChannelWriteNoPageTransfers())
  }
  func observerContext(_ slot: Int) -> ObserverContext {
    ObserverContext(
      calls: callContext(slot), observers: UnsafePointer(world.observers),
      ports: UnsafePointer(world.ports))
  }
  /// What a kernel does on its way out of every call: what the port,
  /// observer and timer spaces were told while locks were held is carried out.
  func settleIPC(_ slot: Int = 0) {
    let ports = PortContext(calls: callContext(slot), ports: UnsafePointer(world.ports))
    let observers = observerContext(slot)
    let timers = timerContext(slot)
    // A channel end released on a path that is not a channel or handle call
    // (a process ending) is closed here, so its peer sees PEER_CLOSED.
    var channels = channelContext(slot)
    var turns = 0
    while turns < 64,
      ports.settle() + observers.settle() + timers.settle() + channels.settle() != 0
    {
      turns &+= 1
    }
  }
  /// The processor's timer interrupt: what is due in its shard fires.
  func timerInterrupt() {
    timerContext(0).fire(shard: 0)
    settleIPC()
  }

  func composition(_ slot: Int) -> Composition {
    let machine = CallGuestMachine(world: world, threadSlot: slot, caller: process)
    let context = KernelCallContext(
      space: UnsafePointer(world.space), process: process, machine: machine)
    let tasks = KernelTaskContext(
      tasks: world.tasks, process: process, thread: running(slot), machine: machine)
    // The handle calls run over the channel context: a close that releases a
    // channel end is carried out before the call returns.
    var channelCalls = channelContext(slot)
    let channelMemory = GuestChannelMemory(userRange: machine.userRange)
    let channels: ChannelProviders = Pair(
      first: ChannelCreateCalls(context: channelCalls),
      second: Pair(
        first: ChannelWriteCalls(
          space: channelCalls, memory: channelMemory, lifecycle: channelCalls.retirement(),
          transfers: ChannelWriteNoPageTransfers()),
        second: ChannelReceiveCalls(space: channelCalls, memory: channelMemory)))
    let objects: ObjectProviders = Pair(
      first: HandleCalls(context: channelCalls),
      second: Pair(
        first: EventCalls(context: context),
        second: Pair(
          first: ObjectWaitCalls(context: context),
          second: Pair(
            first: ObjectPropertyCalls(context: context),
            second: Pair(first: WaitCalls(context: context), second: ThreadCalls(context: context))))))
    let processes: ProcessProviders = Pair(
      first: ProcessCurrentCalls(context: tasks),
      second: Pair(
        first: ProcessExitCalls(context: tasks),
        second: Pair(
          first: ProcessControlCalls(context: tasks),
          second: Pair(
            first: JobControlCalls(context: tasks), second: ProcessCreationCalls(context: tasks)))))
    let threads: ThreadProviders = Pair(
      first: ThreadCurrentCalls(context: tasks),
      second: Pair(
        first: ThreadExitCalls(context: tasks),
        second: Pair(
          first: ThreadCreationCalls(context: tasks),
          second: Pair(
            first: ThreadManagementCalls(context: tasks),
            second: ThreadControlCalls(context: tasks)))))
    let portContext = PortContext(calls: context, ports: UnsafePointer(world.ports))
    let ipc: IPCProviders = Pair(
      first: PortCalls(context: portContext),
      second: Pair(
        first: PortWaitCalls(
          space: portContext, memory: GuestPortMemory(userRange: machine.userRange),
          scheduler: portContext.waiter()),
        second: Pair(
          first: TimerCalls(context: timerContext(slot)),
          second: WaitAsyncCalls(context: observerContext(slot)))))
    let time = TimeContext(task: tasks, clocks: world.clocks)
    let clocks: TimeProviders = Pair(
      first: TimeCalls(clock: time),
      second: Pair(first: TimeDetailsCalls(context: time), second: ClockCalls(context: time)))
    let system: SystemProviders = Pair(
      first: Pair(
        first: SystemInfoCalls(context: tasks), second: ThreadSpawnCalls(context: tasks)),
      second: Pair(
        first: CrashReporterCalls(context: tasks), second: DebugCalls(context: tasks)))
    let diagnosticsContext = KernelDiagnosticsContext(
      diagnostics: UnsafePointer(world.diagnostics), process: process.pointee.koid,
      thread: running(slot), machine: machine)
    let diagnostics: DiagnosticsProviders = Pair(
      first: LogCalls(context: diagnosticsContext),
      second: Pair(
        first: TraceCalls(context: diagnosticsContext), second: RandomCalls(context: machine)))
    return UserCopyProvider(
      domain: Pair(
        first: Pair(first: system, second: objects),
        second: Pair(
          first: processes,
          second: Pair(
            first: threads,
            second: Pair(
              first: ipc,
              second: Pair(first: channels, second: Pair(first: clocks, second: diagnostics)))))),
      primitive: machine.copy, userRange: machine.userRange)
  }

  static var isa: CallISA {
    #if arch(arm64)
      return .aarch64
    #elseif arch(x86_64)
      return .x64
    #else
      return .rv64
    #endif
  }

  /// One system call of thread `thread`, through the dispatcher, from the
  /// system library's code range.
  func dispatch(
    _ number: UInt64, _ registers: CallRegisters, thread: Int = 0,
    savedPC: UInt64 = libraryCode.lowerBound &+ 64
  ) -> DispatchResult {
    var provider = composition(thread)
    let result = dispatchCall(
      isa: Calls.isa, savedPC: savedPC, libraryCode: libraryCode, userRange: user..<userEnd,
      number: number, registers: registers, scratch: world.scratch, provider: &provider)
    settleIPC(thread)
    return result
  }

  /// A call of any argument count, as the system library makes it: the
  /// arguments in registers while they fit, otherwise all but the leading
  /// ones in a block of user memory whose address is the last register.
  func wide(_ number: UInt64, _ arguments: [UInt64], thread: Int = 0, block: UInt64 = 1024)
    -> CallResult
  {
    let capacity = Calls.isa.argumentCount
    var registers = CallRegisters()
    let direct = arguments.count > capacity ? capacity - 1 : arguments.count
    for index in 0..<direct { registers[index] = arguments[index] }
    if direct != arguments.count {
      for index in direct..<arguments.count {
        setWord(block + UInt64(index - direct) * 8, arguments[index])
      }
      registers[direct] = user + block
    }
    switch dispatch(number, registers, thread: thread) {
    case .returned(let result): return result
    default: return CallResult(status: .max)
    }
  }

  func call(
    _ number: UInt64, _ a0: UInt64 = 0, _ a1: UInt64 = 0, _ a2: UInt64 = 0, _ a3: UInt64 = 0,
    _ a4: UInt64 = 0, thread: Int = 0
  ) -> CallResult {
    switch dispatch(number, CallRegisters(a0, a1, a2, a3, a4), thread: thread) {
    case .returned(let result): return result
    default: return CallResult(status: .max)
    }
  }

  /// The status code of a result: zero is success.
  func code(_ result: CallResult) -> UInt32 { UInt32(truncatingIfNeeded: result.status) }
  func ok(_ result: CallResult) -> Bool { result.status == 0 }
  /// The call was refused with `code`.
  func refused(_ result: CallResult, _ code: UInt32) -> Bool {
    result.status != .max && self.code(result) == code
  }

  var handles: Int {
    process.pointee.withTable(
      space: UnsafePointer(world.space), machine: CallGuestMachine(world: world, threadSlot: 0)
    ) { table, _ in table.count }
  }

  func word(_ offset: UInt64) -> UInt64 {
    UnsafeRawPointer(bitPattern: UInt(user + offset))!.loadUnaligned(as: UInt64.self)
  }
  func setWord(_ offset: UInt64, _ value: UInt64) {
    UnsafeMutableRawPointer(bitPattern: UInt(user + offset))!.storeBytes(of: value, as: UInt64.self)
  }
  func setWord32(_ offset: UInt64, _ value: UInt32) {
    UnsafeMutableRawPointer(bitPattern: UInt(user + offset))!.storeBytes(of: value, as: UInt32.self)
  }
  func word32(_ offset: UInt64) -> UInt32 {
    UnsafeRawPointer(bitPattern: UInt(user + offset))!.loadUnaligned(as: UInt32.self)
  }

  /// `bytes` placed in user memory; where, and how many.
  func text(_ bytes: [UInt8]) -> (address: UInt64, count: UInt64) {
    let at: UInt64 = 3328
    for (index, byte) in bytes.enumerated() {
      UnsafeMutableRawPointer(bitPattern: UInt(user + at) + UInt(index))!.storeBytes(
        of: byte, as: UInt8.self)
    }
    return (user + at, UInt64(bytes.count))
  }
  func text(_ string: StaticString) -> (address: UInt64, count: UInt64) {
    text(Array(UnsafeBufferPointer(start: string.utf8Start, count: string.utf8CodeUnitCount)))
  }

  /// The diagnostic name of the object `name` names, as the kernel's
  /// diagnostics read it, is `expected`.
  func named(_ name: UInt64, _ expected: StaticString) -> Bool {
    guard let object = object(name) else { return false }
    var bytes = [UInt8](repeating: 0, count: 64)
    let count = bytes.withUnsafeMutableBytes { object.pointee.copyDiagnosticName(into: $0) }
    let wanted = UnsafeBufferPointer(start: expected.utf8Start, count: expected.utf8CodeUnitCount)
    return Array(bytes[..<Int(count)]) == Array(wanted)
  }

  /// What `Handle.info` says about `name`.
  func info(_ name: UInt64) -> (kind: UInt64, rights: UInt64, koid: UInt64)? {
    let at: UInt64 = 4096
    setWord(at + 24, .max)
    guard ok(call(TarwinCall.handleInfo, name, user + at)), word(at + 24) == 0 else { return nil }
    return (word(at) & 0xffff_ffff, word(at + 8), word(at + 16))
  }

  func event(_ initial: UInt32 = 0) -> UInt64? {
    let made = call(TarwinCall.eventCreate, UInt64(initial))
    return ok(made) && made.first != 0 ? made.first : nil
  }

  /// The signals of `name` among `mask` right now, without sleeping: a wait
  /// whose deadline has passed.
  func signals(_ name: UInt64, _ mask: UInt32) -> UInt32? {
    let waited = call(TarwinCall.objectWait, name, UInt64(mask), 1)
    if ok(waited) { return UInt32(truncatingIfNeeded: waited.first) & mask }
    return refused(waited, 25) ? 0 : nil
  }

  /// Fill the handle table to its limit with handles of one event; the
  /// names made.
  func exhaustHandles() -> [UInt64] {
    guard let first = event() else { return [] }
    var names = [first]
    while names.count < 4096 {
      let made = call(TarwinCall.handleDuplicate, first, TarwinRights.wait | TarwinRights.duplicate)
      guard ok(made) else { break }
      names.append(made.first)
    }
    return names
  }
  /// Let the read epoch turn, so what the closed handles released is free.
  /// The object space and the port, timer and channel spaces take their
  /// grace periods from one epoch, one at a time, and releasing one object
  /// can release others (a channel end that goes takes the handles still
  /// queued for it along): each is driven in turn until none of them has
  /// anything left waiting on the epoch.
  func settle() {
    var turns = 0
    repeat {
      world.space.pointee.reclaim(limit: CallWorld.events)
      settleIPC()
      _ = world.ports.pointee.reclaim()
      _ = world.timers.pointee.reclaim()
      _ = world.channels.pointee.reclaim()
      turns &+= 1
    } while turns < 64
      && (world.space.pointee.reclaimer.outstandingCount != 0
        || world.ports.pointee.retiredCount != 0 || world.timers.pointee.retiredCount != 0
        || world.channels.pointee.retiredCount != 0)
  }
  func close(_ names: [UInt64]) -> Bool {
    var closed = true
    for name in names where !ok(call(TarwinCall.handleClose, name)) { closed = false }
    return closed
  }
}

// MARK: Each call with valid arguments

private let user0 = TarwinSignal.user0
private let user1 = TarwinSignal.user0 << 1

/// A thread sleeps in a wait on the word at `offset` until the other thread
/// changes the word and wakes it.
private func sleepsUntilWoken(_ k: Calls, wide: Bool, _ other: @escaping (UInt64) -> Bool) -> Bool {
  let address = k.user + 256
  k.setWord(256, 7)
  var otherHeld = false
  let parksBefore = k.world.parks
  k.world.whileParked = {
    k.setWord(256, 8)
    otherHeld = other(address)
  }
  let waited = k.call(wide ? TarwinCall.syncWait64 : TarwinCall.syncWait32, address, 7, .max)
  k.world.whileParked = nil
  return k.ok(waited) && otherHeld && k.world.parks == parksBefore + 1 && !k.world.stuck
}

private func validExecuted(_ k: Calls, _ number: UInt64) -> Bool? {
  switch number {
  case TarwinCall.eventCreate:
    guard let name = k.event(user0), let made = k.info(name) else { return false }
    return made.kind == UInt64(TarwinKind.event) && made.koid != 0
      && k.signals(name, user0 | user1) == user0 && k.close([name])
  case TarwinCall.eventPairCreate:
    let pair = k.call(TarwinCall.eventPairCreate)
    guard k.ok(pair), pair.first != 0, pair.second != 0, pair.first != pair.second,
      let a = k.info(pair.first), let b = k.info(pair.second)
    else { return false }
    return a.kind == UInt64(TarwinKind.eventPair) && b.kind == UInt64(TarwinKind.eventPair)
      && a.koid != b.koid && k.close([pair.first, pair.second])
  case TarwinCall.objectSignal:
    guard let name = k.event(user1) else { return false }
    let changes = k.world.signalChanges
    let signalled = k.call(TarwinCall.objectSignal, name, UInt64(user0), UInt64(user1))
    return k.ok(signalled) && k.signals(name, user0 | user1) == user0
      && k.world.signalChanges > changes && k.close([name])
  case TarwinCall.objectSetName:
    // The name is the object's, whichever handle reads it, and a later name
    // replaces it.
    guard let name = k.event(), let second = k.narrowed(name) else { return false }
    let first = k.text("first")
    let named = k.ok(k.call(TarwinCall.objectSetName, name, first.address, first.count))
      && k.named(second, "first")
    let next = k.text("renamed")
    let renamed = k.ok(k.call(TarwinCall.objectSetName, name, next.address, next.count))
      && k.named(second, "renamed")
    let cleared = k.ok(k.call(TarwinCall.objectSetName, name, next.address, 0))
      && k.named(second, "")
    return k.close([name, second]) && named && renamed && cleared
  case TarwinCall.objectInfo:
    return taskInfoExecuted()
  case TarwinCall.objectWait:
    // Signals already up answer at once; otherwise the thread sleeps until
    // another thread raises one of them, or until its deadline.
    guard let name = k.event(user0) else { return false }
    let now = k.call(TarwinCall.objectWait, name, UInt64(user0 | user1), .max)
    guard k.ok(now), UInt32(truncatingIfNeeded: now.first) & (user0 | user1) == user0 else {
      return false
    }
    var raised = false
    let parks = k.world.parks
    k.world.whileParked = {
      raised = k.ok(k.call(TarwinCall.objectSignal, name, UInt64(user1), 0, thread: 1))
    }
    let slept = k.call(TarwinCall.objectWait, name, UInt64(user1), .max)
    k.world.whileParked = nil
    guard k.ok(slept), raised, UInt32(truncatingIfNeeded: slept.first) & user1 != 0,
      k.world.parks == parks + 1, !k.world.stuck,
      k.ok(k.call(TarwinCall.objectSignal, name, 0, UInt64(user0 | user1)))
    else { return false }
    let deadline = k.world.clock + 1000
    let timed = k.call(TarwinCall.objectWait, name, UInt64(user0), deadline)
    return k.refused(timed, 25) && k.world.clock >= deadline && k.world.parks == parks + 2
      && !k.world.stuck && k.close([name])
  case TarwinCall.handleClose:
    guard let name = k.event() else { return false }
    let before = k.handles
    return k.ok(k.call(TarwinCall.handleClose, name)) && k.handles == before - 1
      && k.info(name) == nil
  case TarwinCall.handleCloseMany:
    guard let a = k.event(), let b = k.event(), let kept = k.event() else { return false }
    let before = k.handles
    k.setWord(512, a)
    k.setWord(520, b)
    return k.ok(k.call(TarwinCall.handleCloseMany, k.user + 512, 2)) && k.handles == before - 2
      && k.info(a) == nil && k.info(b) == nil && k.info(kept) != nil
      && k.ok(k.call(TarwinCall.handleCloseMany, k.user + 512, 0)) && k.close([kept])
  case TarwinCall.handleDuplicate:
    guard let name = k.event(user0), let original = k.info(name) else { return false }
    let rights = TarwinRights.wait | TarwinRights.inspect
    let made = k.call(TarwinCall.handleDuplicate, name, rights)
    guard k.ok(made), made.first != 0, made.first != name, let copy = k.info(made.first),
      let still = k.info(name)
    else { return false }
    // The copy names the same object with the rights asked for; the original
    // is untouched, and the object outlives it.
    return copy.koid == original.koid && copy.rights == rights && still.rights == original.rights
      && k.close([name]) && k.signals(made.first, user0) == user0 && k.close([made.first])
  case TarwinCall.handleReplace:
    guard let name = k.event(user0), let original = k.info(name) else { return false }
    let before = k.handles
    let rights = TarwinRights.wait | TarwinRights.inspect
    let made = k.call(TarwinCall.handleReplace, name, rights)
    guard k.ok(made), made.first != 0, let replaced = k.info(made.first) else { return false }
    return replaced.koid == original.koid && replaced.rights == rights && k.info(name) == nil
      && k.handles == before && k.close([made.first])
  case TarwinCall.handleInfo:
    guard let name = k.event(), let first = k.info(name), let again = k.info(name) else {
      return false
    }
    return first.kind == UInt64(TarwinKind.event) && first.koid != 0
      && first.rights & TarwinRights.wait != 0 && first.koid == again.koid
      && first.rights == again.rights && k.close([name])
  case TarwinCall.syncWait32:
    return sleepsUntilWoken(k, wide: false) { address in
      k.call(TarwinCall.syncWake, address, 1, thread: 1).first == 1
    }
  case TarwinCall.syncWait64:
    guard
      sleepsUntilWoken(k, wide: true, { address in
        k.call(TarwinCall.syncWake, address, 1, thread: 1).first == 1
      })
    else { return false }
    // With a deadline and nobody to wake it, the sleep ends at the deadline.
    k.setWord(256, 7)
    let deadline = k.world.clock + 1000
    let parks = k.world.parks
    let timed = k.call(TarwinCall.syncWait64, k.user + 256, 7, deadline)
    return k.refused(timed, 25) && k.world.clock >= deadline && k.world.parks == parks + 1
      && !k.world.stuck
  case TarwinCall.syncWake:
    // Nobody waits: nobody is woken. One waiter: exactly one is woken, and a
    // second wake finds nobody.
    let idle = k.call(TarwinCall.syncWake, k.user + 256, 8)
    guard k.ok(idle), idle.first == 0 else { return false }
    return sleepsUntilWoken(k, wide: false) { address in
      let woken = k.call(TarwinCall.syncWake, address, 8, thread: 1)
      let again = k.call(TarwinCall.syncWake, address, 8, thread: 1)
      return k.ok(woken) && woken.first == 1 && k.ok(again) && again.first == 0
    }
  case TarwinCall.syncRequeue:
    // The sleeper is moved to a second word: a wake on the first finds
    // nobody, a wake on the second finds it.
    k.setWord(264, 0)
    return sleepsUntilWoken(k, wide: false) { address in
      let target = address + 8
      let moved = k.call(TarwinCall.syncRequeue, address, 0, target, 1, thread: 1)
      let first = k.call(TarwinCall.syncWake, address, 8, thread: 1)
      let second = k.call(TarwinCall.syncWake, target, 8, thread: 1)
      return k.ok(moved) && moved.first == 0 && k.ok(first) && first.first == 0 && k.ok(second)
        && second.first == 1
    }
  case TarwinCall.randomFill:
    // A 32-byte seed lands in the caller's buffer and the machine's
    // generation comes back in the value registers; the next fill is a
    // different seed (LibTessera §7.5, decision LT-005).
    let at: UInt64 = 768
    for offset in stride(from: at, to: at + 32, by: 8) { k.setWord(offset, 0xa7a7_a7a7_a7a7_a7a7) }
    let generation = k.world.randomEpoch.wireWords
    let first = k.call(TarwinCall.randomFill, k.user + at)
    guard k.ok(first), first.first == generation.low, first.second == generation.high else {
      return false
    }
    var seed: [UInt64] = []
    for offset in stride(from: at, to: at + 32, by: 8) { seed.append(k.word(offset)) }
    guard seed.contains(where: { $0 != 0xa7a7_a7a7_a7a7_a7a7 }) else { return false }
    let second = k.call(TarwinCall.randomFill, k.user + at)
    guard k.ok(second) else { return false }
    var again: [UInt64] = []
    for offset in stride(from: at, to: at + 32, by: 8) { again.append(k.word(offset)) }
    return again != seed
  case TarwinCall.processCurrent:
    let before = k.handles
    let made = k.call(TarwinCall.processCurrent)
    guard k.ok(made), made.first != 0, let named = k.info(made.first) else { return false }
    return named.kind == UInt64(TarwinKind.process) && named.koid == k.process.pointee.koid
      && k.handles == before + 1 && k.close([made.first])
  default:
    return taskCallExecuted(k, number)
  }
}

/// Object.info of a job, a process and a thread: each record names its
/// object and what it belongs to, and follows what the other calls did.
private func taskInfoExecuted() -> Bool {
  let at: UInt64 = 3072
  let job = scene { k in
    guard let made = k.job(processes: 2), let root = k.info(made.root), let named = k.info(made.name)
    else { return false }
    let topic = UInt64(TarwinKind.job)
    let empty = k.call(TarwinCall.objectInfo, made.name, topic, 1, k.user + at, 256)
    guard k.ok(empty), k.word(at) == named.koid, k.word(at + 8) == root.koid,
      k.word32(at + 16) == 0, k.word32(at + 20) == 0
    else { return false }
    let active = k.word32(at + 24)
    guard k.member(in: made.object) != nil else { return false }
    k.world.charges.append((named.koid, 900))
    let filled = k.call(TarwinCall.objectInfo, made.name, topic, 1, k.user + at, empty.first)
    guard k.ok(filled), filled.first == empty.first, k.word32(at + 16) == 1, k.word(at + 40) == 900
    else { return false }
    // The root job has no parent and holds the new job.
    guard k.ok(k.call(TarwinCall.objectInfo, made.root, topic, 1, k.user + at, 256)),
      k.word(at) == root.koid, k.word(at + 8) == 0, k.word32(at + 20) == 1,
      k.ok(k.call(TarwinCall.jobKill, made.name)),
      k.ok(k.call(TarwinCall.objectInfo, made.name, topic, 1, k.user + at, 256))
    else { return false }
    return k.word32(at + 24) != active
  }
  let process = scene { k in
    guard let subject = k.member(), let root = k.info(k.install(k.world.tasks.pointee.rootJob) ?? 0)
    else { return false }
    let own = subject.call(TarwinCall.processCurrent)
    let topic = UInt64(TarwinKind.process)
    let before = subject.call(TarwinCall.objectInfo, own.first, topic, 1, k.user + at, 256)
    guard subject.ok(own), subject.ok(before), k.word(at) == subject.koid,
      k.word(at + 8) == root.koid, k.word32(at + 60) == UInt32(subject.handles), k.word(at + 40) == 0
    else { return false }
    let state = k.word32(at + 24)
    let threads = k.word32(at + 56)
    k.world.clock = 64
    guard let thread = subject.thread(on: 1) else { return false }
    k.world.charges.append((subject.koid, 300))
    guard subject.ok(subject.call(TarwinCall.objectInfo, own.first, topic, 1, k.user + at, 256)),
      k.word32(at + 56) == threads + 1, k.word32(at + 60) == UInt32(subject.handles),
      k.word(at + 40) == 64, k.word(at + 48) == 300, k.word(at + 72) == k.world.userBytes
    else { return false }
    let running = k.word32(at + 24)
    // The process ends; the process that watches it reads how.
    guard let watched = k.install(subject.process.pointee.header),
      case .stopCaller = subject.dispatch(TarwinCall.processExit, CallRegisters(9), thread: 1),
      subject.leave(thread.koid, code: 9), subject.terminated,
      k.ok(k.call(TarwinCall.objectInfo, watched, topic, 1, k.user + at, before.first))
    else { return false }
    return running != state && k.word(at) == subject.koid && k.word32(at + 24) != running
      && k.word32(at + 24) != state && Int64(bitPattern: k.word(at + 32)) == 9
      && k.word32(at + 56) == threads && k.word32(at + 60) == 0
  }
  let thread = scene { k in
    guard let made = k.created(), let second = k.thread(on: 1) else { return false }
    let topic = UInt64(TarwinKind.thread)
    let held = k.call(TarwinCall.objectInfo, made.name, topic, 1, k.user + at, 256)
    guard k.ok(held), k.word(at) == made.koid, k.word(at + 8) == k.koid, k.word(at + 32) == 0 else {
      return false
    }
    let created = k.word32(at + 16)
    k.world.charges.append((made.koid, 70))
    guard k.ok(k.call(TarwinCall.threadStart, made.name)),
      k.ok(k.call(TarwinCall.threadSetQos, made.name, 2)),
      k.ok(k.call(TarwinCall.objectInfo, made.name, topic, 1, k.user + at, held.first)),
      k.word32(at + 16) != created, k.word32(at + 20) == 2, k.word(at + 32) == 70
    else { return false }
    let running = k.word32(at + 16)
    // The other thread's record is its own.
    guard k.ok(k.call(TarwinCall.objectInfo, second.name, topic, 1, k.user + at, 256)),
      k.word(at) == second.koid, k.word(at + 32) == 0,
      k.ok(k.call(TarwinCall.threadKill, made.name)), k.leave(made.koid),
      k.ok(k.call(TarwinCall.objectInfo, made.name, topic, 1, k.user + at, 256))
    else { return false }
    return k.word(at) == made.koid && k.word32(at + 16) != running && k.word32(at + 16) != created
  }
  return job && process && thread
}

// MARK: Each call with invalid arguments

private func invalidRejected(_ k: Calls, _ number: UInt64) -> Bool? {
  let outside = k.userEnd
  let noName: UInt64 = 0x7fff_fff0
  let wide: UInt64 = 1 << 32
  switch number {
  case TarwinCall.eventCreate:
    let before = k.handles
    let reserved = UInt64(~EventEndpoints.writableSignals & (~EventEndpoints.writableSignals &+ 1))
    return reserved != 0 && k.refused(k.call(TarwinCall.eventCreate, reserved), 1)
      && k.refused(k.call(TarwinCall.eventCreate, wide | UInt64(user0)), 1)
      && k.handles == before && k.world.space.pointee.eventCount == 0
  case TarwinCall.eventPairCreate, TarwinCall.processCurrent:
    // A call without arguments has none to get wrong; what it must refuse is
    // a handle it has no room to install.
    let names = k.exhaustHandles()
    let before = k.handles
    let refused = k.refused(k.call(number), 33)
    return !names.isEmpty && refused && k.handles == before && k.close(names)
  case TarwinCall.objectSignal:
    guard let name = k.event(user0) else { return false }
    let reserved = UInt64(~EventEndpoints.writableSignals & (~EventEndpoints.writableSignals &+ 1))
    let readOnly = k.call(TarwinCall.handleDuplicate, name, TarwinRights.wait | TarwinRights.inspect)
    return k.refused(k.call(TarwinCall.objectSignal, noName, UInt64(user1), 0), 2)
      && k.refused(k.call(TarwinCall.objectSignal, name, reserved, 0), 1)
      && k.refused(k.call(TarwinCall.objectSignal, name, wide, 0), 1)
      && k.refused(k.call(TarwinCall.objectSignal, name, 0, wide), 1)
      && k.ok(readOnly) && k.refused(k.call(TarwinCall.objectSignal, readOnly.first, UInt64(user1), 0), 4)
      && k.signals(name, user0 | user1) == user0 && k.close([name, readOnly.first])
  case TarwinCall.objectWait:
    guard let name = k.event(user0) else { return false }
    let blind = k.call(TarwinCall.handleDuplicate, name, TarwinRights.inspect)
    let parks = k.world.parks
    return k.refused(k.call(TarwinCall.objectWait, noName, UInt64(user0), .max), 2)
      && k.refused(k.call(TarwinCall.objectWait, name, 0, .max), 1)
      && k.refused(k.call(TarwinCall.objectWait, name, wide, .max), 1)
      && k.ok(blind) && k.refused(k.call(TarwinCall.objectWait, blind.first, UInt64(user0), .max), 4)
      && k.world.parks == parks && k.close([name, blind.first])
  case TarwinCall.handleClose:
    guard let name = k.event() else { return false }
    let before = k.handles
    return k.refused(k.call(TarwinCall.handleClose, noName), 2)
      && k.refused(k.call(TarwinCall.handleClose, 0), 2) && k.handles == before
      && k.close([name]) && k.refused(k.call(TarwinCall.handleClose, name), 2)
  case TarwinCall.handleCloseMany:
    guard let name = k.event(), let other = k.event() else { return false }
    let before = k.handles
    k.setWord(512, name)
    k.setWord(520, noName)
    // An array outside the user range, one that runs off its end, and a
    // count no table can hold close nothing; a stale name in the array is
    // reported after the live ones are closed.
    return k.refused(k.call(TarwinCall.handleCloseMany, outside, 1), 1)
      && k.refused(k.call(TarwinCall.handleCloseMany, outside - 8, 2), 1)
      && k.refused(k.call(TarwinCall.handleCloseMany, k.user + 512, wide), 1)
      && k.handles == before
      && k.refused(k.call(TarwinCall.handleCloseMany, k.user + 512, 2), 2)
      && k.info(name) == nil && k.info(other) != nil && k.close([other])
  case TarwinCall.handleDuplicate, TarwinCall.handleReplace:
    guard let name = k.event() else { return false }
    let narrow = k.call(TarwinCall.handleDuplicate, name, TarwinRights.wait | TarwinRights.inspect)
    guard k.ok(narrow) else { return false }
    let before = k.handles
    // No such handle; rights the handle does not hold; a handle that may not
    // be duplicated.
    let escalated = k.call(number, narrow.first, TarwinRights.wait | TarwinRights.signal)
    let unknown = k.call(number, noName, TarwinRights.wait)
    return k.refused(unknown, 2) && escalated.status != 0 && escalated.status != .max
      && k.handles == before && k.info(narrow.first)?.rights == TarwinRights.wait | TarwinRights.inspect
      && k.close([name, narrow.first])
  case TarwinCall.randomFill:
    // A buffer outside the user range, one that begins inside and runs off
    // its end, and the null address are refused before the generator runs.
    return k.refused(k.call(TarwinCall.randomFill, outside), 1)
      && k.refused(k.call(TarwinCall.randomFill, outside - 16), 1)
      && k.refused(k.call(TarwinCall.randomFill, 0), 1)
  case TarwinCall.handleInfo:
    guard let name = k.event() else { return false }
    k.setWord(4096, 0x5a5a)
    return k.refused(k.call(TarwinCall.handleInfo, noName, k.user + 4096), 2)
      && k.refused(k.call(TarwinCall.handleInfo, name, outside), 1)
      && k.refused(k.call(TarwinCall.handleInfo, name, outside - 16), 1)
      && k.refused(k.call(TarwinCall.handleInfo, name, 0), 1) && k.word(4096) == 0x5a5a
      && k.close([name])
  case TarwinCall.syncWait32, TarwinCall.syncWait64:
    let address = k.user + 256
    k.setWord(256, 7)
    let parks = k.world.parks
    let width: UInt64 = number == TarwinCall.syncWait64 ? 8 : 4
    var held = k.refused(k.call(number, 0, 7, .max), 1)
      && k.refused(k.call(number, address + 1, 7, .max), 1)
      && k.refused(k.call(number, outside, 7, .max), 1)
      && k.refused(k.call(number, k.user - width, 7, .max), 1)
    if number == TarwinCall.syncWait32 {
      held = held && k.refused(k.call(number, address, wide | 7, .max), 1)
    }
    // A word that no longer holds the expected value is not slept on.
    let stale = k.call(number, address, 6, .max)
    return held && stale.status != 0 && stale.status != .max && k.world.parks == parks
      && k.word(256) == 7
  case TarwinCall.syncWake:
    let address = k.user + 256
    return k.refused(k.call(number, 0, 1), 1) && k.refused(k.call(number, address + 2, 1), 1)
      && k.refused(k.call(number, outside, 1), 1) && k.refused(k.call(number, address, wide), 1)
  case TarwinCall.syncRequeue:
    let address = k.user + 256
    let target = address + 8
    return k.refused(k.call(number, 0, 1, target, 1), 1)
      && k.refused(k.call(number, address, 1, 0, 1), 1)
      && k.refused(k.call(number, address + 2, 1, target, 1), 1)
      && k.refused(k.call(number, address, 1, target + 2, 1), 1)
      && k.refused(k.call(number, outside, 1, target, 1), 1)
      && k.refused(k.call(number, address, 1, outside, 1), 1)
      && k.refused(k.call(number, address, wide, target, 1), 1)
      && k.refused(k.call(number, address, 1, target, wide), 1)
  case TarwinCall.objectSetName:
    guard let name = k.event(), let plain = k.narrowed(name) else { return false }
    let text = k.text("named")
    let held = k.ok(k.call(TarwinCall.objectSetName, name, text.address, text.count))
      && k.named(name, "named")
      && k.refused(k.call(TarwinCall.objectSetName, noName, text.address, text.count), 2)
      && k.refused(k.call(TarwinCall.objectSetName, plain, text.address, text.count), 4)
      && k.refused(k.call(TarwinCall.objectSetName, name, outside, text.count), 1)
      && k.refused(k.call(TarwinCall.objectSetName, name, 0, text.count), 1)
      && k.refused(k.call(TarwinCall.objectSetName, name, text.address, k.world.userBytes), 1)
      && k.refused(k.call(TarwinCall.objectSetName, name, k.text([0xc3, 0x28]).address, 2), 1)
      && k.named(name, "named")
    return k.close([name, plain]) && held
  case TarwinCall.objectInfo:
    return scene { k in
      guard let job = k.job(processes: 1), let event = k.event() else { return false }
      let blind = k.call(TarwinCall.handleDuplicate, job.name, TarwinRights.wait)
      let topic = UInt64(TarwinKind.job)
      let at: UInt64 = 3072
      let out = k.user + at
      let written = k.call(number, job.name, topic, 1, out, 256)
      guard k.ok(written), written.first != 0, k.ok(blind) else { return false }
      for offset in stride(from: at, to: at + 256, by: 8) { k.setWord(offset, 0) }
      let short = k.call(number, job.name, topic, 1, out, written.first - 1)
      let held = k.refused(short, 7) && short.detail == written.first
        && k.refused(k.call(number, noName, topic, 1, out, 256), 2)
        && k.refused(k.call(number, blind.first, topic, 1, out, 256), 4)
        && k.refused(k.call(number, job.name, UInt64(TarwinKind.process), 1, out, 256), 10)
        && k.refused(k.call(number, job.name, topic, 2, out, 256), 10)
        && k.refused(k.call(number, job.name, topic, 0, out, 256), 10)
        && k.refused(k.call(number, job.name, wide | topic, 1, out, 256), 1)
        && k.refused(k.call(number, job.name, topic, wide | 1, out, 256), 1)
        && k.refused(k.call(number, job.name, topic, 1, outside, 256), 1)
        && k.refused(k.call(number, job.name, topic, 1, outside - 8, 256), 1)
        && k.refused(k.call(number, job.name, topic, 1, 0, 256), 1)
        // An object whose type has no record in this image.
        && k.refused(k.call(number, event, UInt64(TarwinKind.event), 1, out, 256), 10)
      for offset in stride(from: at, to: at + 256, by: 8) where k.word(offset) != 0 { return false }
      return held
    }
  default:
    return taskCallRejected(k, number)
  }
}

// MARK: The job, process and thread calls

/// The handles and fixture object of one `Process.create` scenario.
private struct ProcessFixture {
  var launch, job, root, node, bootstrap, peer, options: UInt64
  var nodeObject: UnsafePointer<ObjectHeader>
}

extension Calls {
  var machine: CallGuestMachine { CallGuestMachine(world: world, threadSlot: 0) }

  /// Give this process a handle to `object`, as a launch path installs the
  /// first handles of a process.
  func install(_ object: UnsafePointer<ObjectHeader>, rights: UInt64 = TarwinRights.defaultCreated)
    -> UInt64?
  {
    process.pointee.withTable(space: UnsafePointer(world.space), machine: machine) { table, _ in
      if case .installed(let name) = table.install(object, rights: rights) { return name }
      return nil
    }
  }

  /// The object a handle of this process names.
  func object(_ name: UInt64) -> UnsafePointer<ObjectHeader>? {
    var context = KernelCallContext(
      space: UnsafePointer(world.space), process: process, machine: machine)
    if case .value(let header) = context.withObject(named: name, need: 0, { $0 }) {
      return header
    }
    return nil
  }

  /// A fixture object the kernel did not make through one of the composed
  /// calls: an executable's node in the process-creation scenarios.
  func rawObject(_ kind: UInt32) -> UnsafePointer<ObjectHeader>? {
    guard let source = world.koidSource else { return nil }
    let buffer = world.slab(ObjectHeader.self, 1)
    guard
      let header = ObjectHeader(
        source: source.pointee, ownerJob: world.tasks.pointee.rootJob.pointee.koid,
        kind: kind, maximumRights: TarwinRights.genericMask)
    else { return nil }
    buffer.initializeElement(at: 0, to: header)
    return UnsafePointer(buffer.baseAddress!)
  }

  /// The Launcher's fixture for `Process.create`: the registered resource,
  /// a job, an executable node, the child end of a bootstrap channel and
  /// the options record in user memory. `peer` stays the Launcher's end.
  func processFixture(stack: UInt64 = 4096, entitlements: UInt64 = 0) -> ProcessFixture? {
    guard let launchObject = world.launchResource, let launch = install(launchObject),
      let job = job(processes: 2), let nodeObject = rawObject(TarwinKind.node),
      let node = install(nodeObject, rights: TarwinRights.read | TarwinRights.execute),
      let ends = channel()
    else { return nil }
    let at: UInt64 = 2048
    setWord(at, node)
    setWord(at + 8, ends.a)
    setWord(at + 16, 0xA11)
    setWord(at + 24, 0x7EA)
    setWord(at + 32, entitlements)
    setWord(at + 40, stack)
    setWord(at + 48, UInt64(3) << 32 | 2)
    setWord(at + 56, 0)
    return ProcessFixture(
      launch: launch, job: job.name, root: job.root, node: node, bootstrap: ends.a,
      peer: ends.b, options: user + at, nodeObject: nodeObject)
  }

  /// Every handle of a process fixture that a refused creation left in the
  /// Launcher's table. After a successful creation `bootstrap` is the
  /// child's initial handle instead and is not the Launcher's to close.
  func closeFixture(_ fixture: ProcessFixture, created: UInt64? = nil) -> Bool {
    var names = [fixture.launch, fixture.job, fixture.root, fixture.node, fixture.peer]
    if created == nil { names.append(fixture.bootstrap) }
    if let created { names.append(created) }
    return close(names)
  }

  /// Another process, in `job` or in the root job, and the calls it makes.
  func member(in job: UnsafePointer<ObjectHeader>? = nil, entitlements: UInt64 = 0) -> Calls? {
    guard let made = world.launch(in: job ?? world.tasks.pointee.rootJob, entitlements: entitlements)
    else { return nil }
    return Calls(world: world, process: made)
  }

  /// Thread.create. Left alone, the stack is the first part of the user
  /// block, so the guard below it is outside every user mapping, and the
  /// control block lies further up the block.
  func create(
    entry: UInt64 = 0x40_0000, stack: UInt64? = nil, size: UInt64 = 2048, block: UInt64? = nil
  ) -> CallResult {
    call(TarwinCall.threadCreate, entry, 7, stack ?? user, size, block ?? user + 6144)
  }

  /// Thread.spawn, with its options and the thread's name in user memory.
  /// `nameAt` and `nameCount` replace where the options say the name is.
  func spawn(
    entry: UInt64 = 0x40_0000, argument: UInt64 = 7, stack: UInt64 = 0, guardSize: UInt64 = 0,
    qos: UInt32 = 2, flags: UInt32 = 0, name: [UInt8] = Array("worker".utf8),
    nameAt: UInt64? = nil, nameCount: UInt64? = nil, options: UInt64? = nil
  ) -> CallResult {
    let at: UInt64 = 2560
    let text = self.text(name)
    setWord(at, stack)
    setWord(at + 8, guardSize)
    setWord32(at + 16, qos)
    setWord32(at + 20, flags)
    setWord(at + 24, nameAt ?? text.address)
    setWord(at + 32, nameCount ?? text.count)
    return call(TarwinCall.threadSpawn, entry, argument, options ?? user + at)
  }

  /// `count` bytes of user memory at `offset` all hold `byte`.
  func filled(_ offset: UInt64, _ count: UInt64, with byte: UInt8) -> Bool {
    let bytes = UnsafeRawBufferPointer(
      start: UnsafeRawPointer(bitPattern: UInt(user + offset)), count: Int(count))
    for each in bytes where each != byte { return false }
    return true
  }
  func fill(_ offset: UInt64, _ count: UInt64, with byte: UInt8) {
    UnsafeMutableRawPointer(bitPattern: UInt(user + offset))!.initializeMemory(
      as: UInt8.self, repeating: byte, count: Int(count))
  }

  /// `bytes` placed in user memory at `at`; the user address and how many.
  func placed(_ bytes: [UInt8], at: UInt64) -> (address: UInt64, count: UInt64) {
    for (index, byte) in bytes.enumerated() {
      UnsafeMutableRawPointer(bitPattern: UInt(user + at) + UInt(index))!.storeBytes(
        of: byte, as: UInt8.self)
    }
    return (user + at, UInt64(bytes.count))
  }

  /// `Log.write` as the system library makes it: seven words, so all but
  /// the leading ones in a block of user memory.
  func log(
    _ level: UInt64, subsystem: (address: UInt64, count: UInt64),
    category: (address: UInt64, count: UInt64), message: (address: UInt64, count: UInt64)
  ) -> CallResult {
    wide(
      TarwinCall.logWrite,
      [
        level, subsystem.address, subsystem.count, category.address, category.count,
        message.address, message.count,
      ])
  }

  /// The trace service starts or stops recording `category`: its bit of the
  /// shared bitmap by the rule LibTessera and the kernel share (LT-037).
  func record(_ category: [UInt8], _ on: Bool = true) {
    let region = world.bitmapMapping
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in category {
      hash ^= UInt64(byte)
      hash = hash &* 0x0000_0100_0000_01b3
    }
    let bit = Int((hash ^ (hash >> 32)) & UInt64(region.count * 8 - 1))
    guard let base = region.baseAddress else { return }
    var word = UInt64(littleEndian: base.load(fromByteOffset: bit / 64 * 8, as: UInt64.self))
    if on { word |= 1 << UInt64(bit % 64) } else { word &= ~(1 << UInt64(bit % 64)) }
    base.storeBytes(of: word.littleEndian, toByteOffset: bit / 64 * 8, as: UInt64.self)
  }

  /// A thread that was created and not started.
  func created() -> (name: UInt64, koid: UInt64)? {
    let made = create()
    guard ok(made), made.first != 0, let named = info(made.first) else { return nil }
    return (made.first, named.koid)
  }

  /// A started thread of this process, which the scheduler runs on `slot`.
  func thread(on slot: Int) -> (name: UInt64, koid: UInt64)? {
    guard let made = created(), ok(call(TarwinCall.threadStart, made.name)) else { return nil }
    world.runningThread[slot] = made.koid
    world.runningProcess[slot] = process.pointee.koid
    return made
  }

  /// What the scheduler does with `thread` before it runs user code.
  func gate(_ thread: UInt64) -> ThreadGate {
    world.tasks.pointee.gate(thread: thread, of: process)
  }

  /// The return to user mode of a thread that was told to stop: the
  /// scheduler takes it off its slot and reports it stopped.
  func leave(_ thread: UInt64, code: Int64 = 0) -> Bool {
    guard gate(thread) == .stop else { return false }
    for slot in world.runningThread.indices where world.runningThread[slot] == thread {
      world.runningThread[slot] = 0
      world.runningProcess[slot] = 0
    }
    let stopped = world.tasks.pointee.threadStopped(
      thread, of: process, code: code, machine: machine)
    world.releaseRegion(thread: thread)
    return stopped
  }

  /// This process's object signals TERMINATED.
  var terminated: Bool { process.pointee.header.pointee.signals & TarwinSignal.terminated != 0 }
  var koid: UInt64 { process.pointee.koid }

  /// A job policy in user memory that states a process limit and inherits
  /// the rest; its address.
  func policy(processes: UInt32, reserved: UInt64 = 0, maxQos: UInt64 = 5) -> UInt64 {
    setWord(512, UInt64(processes))
    setWord(520, 0)
    setWord(528, 0)
    setWord(536, maxQos << 32)
    setWord(544, 0)
    setWord(552, 0)
    setWord(560, 0)
    setWord(568, reserved)
    return user + 512
  }

  /// A job under the root job; its handle and object, and the root's handle.
  func job(processes: UInt32) -> (name: UInt64, object: UnsafePointer<ObjectHeader>, root: UInt64)? {
    guard let root = install(world.tasks.pointee.rootJob) else { return nil }
    let made = call(TarwinCall.jobCreate, root, policy(processes: processes))
    guard ok(made), made.first != 0, let header = object(made.first) else { return nil }
    return (made.first, header, root)
  }

  /// A handle to the same object that may be waited on and inspected, and
  /// nothing else.
  func narrowed(_ name: UInt64) -> UInt64? {
    let made = call(TarwinCall.handleDuplicate, name, TarwinRights.wait | TarwinRights.inspect)
    return ok(made) ? made.first : nil
  }

  /// The call entered from outside the system library ends the caller and
  /// runs nothing.
  func refusedOrigin(_ number: UInt64, _ a0: UInt64 = 0) -> Bool {
    if case .terminateBadOrigin = dispatch(
      number, CallRegisters(a0), savedPC: libraryCode.upperBound &+ 64)
    {
      return true
    }
    return false
  }
}

/// A kernel of its own for one scenario: what the scenario ends (a thread, a
/// process, a job) is not there for the next one.
private func scene(frequency: UInt64 = 1_000_000_000, _ body: (Calls) -> Bool) -> Bool {
  guard let world = CallWorld(frequency: frequency), let process = world.process else {
    return false
  }
  let held = body(Calls(world: world, process: process))
  world.whileParked = nil
  let quiet = !world.stuck
  world.release()
  return held && quiet
}

private func signalled(_ object: UnsafePointer<ObjectHeader>, _ signal: UInt32) -> Bool {
  object.pointee.signals & signal != 0
}

/// Where the scenarios have `System.info` and `Object.info` write a record.
private let recordAt: UInt64 = 4352

private func taskCallExecuted(_ shared: Calls, _ number: UInt64) -> Bool? {
  let threadKind = UInt64(TarwinKind.thread)
  switch number {
  case TarwinCall.systemInfo:
    // Every topic is the record the kernel published at boot, whole and
    // nothing past it; the Session topic is the caller's own.
    return scene { k in
      guard let published = k.world.systemInfo, let other = k.member() else { return false }
      let at = recordAt
      var topic: UInt32 = 0
      while topic < 6 {
        let size = systemInfoTopicSize(topic)
        for room in [size, size + 8] {
          k.fill(at, size + 16, with: 0xc3)
          let answer = k.call(number, UInt64(topic), 1, k.user + at, room)
          guard k.ok(answer), answer.first == size, k.filled(at + size, 16, with: 0xc3) else {
            return false
          }
          if topic < 5 {
            var expected = [UInt8](repeating: 0, count: Int(size))
            guard expected.withUnsafeMutableBytes({ published.copy(topic: topic, into: $0) }) else {
              return false
            }
            for index in expected.indices
            where expected[index]
              != UnsafeRawPointer(bitPattern: UInt(k.user + at) + UInt(index))!.load(as: UInt8.self)
            {
              return false
            }
          }
        }
        topic += 1
      }
      // What the records say is what the rest of the kernel does: the
      // machine's architecture and page size, the stack a thread is given
      // when it asks for none, and each process's own identity.
      guard k.ok(k.call(number, 1, 1, k.user + at, 64)),
        k.word32(at) == CallWorld.architecture, UInt64(k.word32(at + 4)) == CallWorld.pageBytes,
        k.ok(k.call(number, 4, 1, k.user + at, 96))
      else { return false }
      let defaultStack = UInt64(k.word32(at + 28))
      guard k.ok(k.spawn(flags: 1)), let region = k.world.regions.first,
        region.stackBytes == defaultStack,
        k.ok(k.call(number, 5, 1, k.user + at, 32)), k.word(at + 8) == k.koid,
        k.ok(other.call(number, 5, 1, k.user + at, 32)), k.word(at + 8) == other.koid,
        other.koid != k.koid
      else { return false }
      return true
    }
  case TarwinCall.threadSpawn:
    // The kernel builds the stack: a guard, a zero-filled stack and control
    // block in the process's address space, and a thread that is named,
    // runnable and in the class asked for when the call returns.
    return scene { k in
      let before = k.handles
      k.fill(CallWorld.dataBytes, CallWorld.regionArena, with: 0xa5)
      let made = k.spawn(argument: 9, qos: 3)
      guard k.ok(made), made.first != 0, let named = k.info(made.first),
        named.kind == threadKind, k.handles == before + 1, k.named(made.first, "worker"),
        k.world.started == [named.koid], k.gate(named.koid) == .dispatch,
        k.world.regions.count == 1, let region = k.world.regions.first,
        region.thread == named.koid, let launch = k.world.launches.last?.launch,
        k.world.launches.count == 1
      else { return false }
      let page = CallWorld.pageBytes
      guard region.base >= k.user + CallWorld.dataBytes, region.end <= k.userEnd,
        region.guardBytes >= ThreadLaunch.minimumGuardBytes, region.stackBytes != 0,
        region.base % page == 0, region.guardBytes % page == 0, region.stackBytes % page == 0,
        launch.entry == 0x40_0000, launch.argument == 9,
        launch.stackBase == region.stack.lowerBound, launch.stackSize == region.stackBytes,
        region.control.contains(launch.threadControlBlock),
        k.filled(
          region.stack.lowerBound - k.user, region.stackBytes + region.controlBytes, with: 0),
        k.ok(
          k.call(
            TarwinCall.objectInfo, made.first, threadKind, 1, k.user + recordAt, 256)),
        k.word(recordAt) == named.koid, k.word32(recordAt + 20) == 3
      else { return false }
      // A detached thread with a stack and a guard of its own choosing: no
      // handle, both sizes rounded up to pages, a region apart from the
      // first one.
      let detached = k.spawn(stack: 5000, guardSize: 100_000, qos: 1, flags: 1)
      guard k.ok(detached), detached.first == 0, k.handles == before + 1,
        k.world.threadSpace.pointee.threadCount == 2, k.world.regions.count == 2,
        k.world.started.count == 2, let second = k.world.regions.last,
        second.thread == k.world.started[1], second.stackBytes >= 5000,
        second.stackBytes < 5000 + page, second.stackBytes % page == 0,
        second.guardBytes >= 100_000, second.guardBytes % page == 0,
        second.base >= region.end || second.end <= region.base, second.end <= k.userEnd
      else { return false }
      // The region is the thread's: it goes back when the thread has
      // stopped, and the other thread keeps its own.
      guard k.ok(k.call(TarwinCall.threadKill, made.first)), k.leave(named.koid),
        k.world.regions.count == 1, k.world.regions[0].thread == second.thread,
        k.world.regionsReleased == 1
      else { return false }
      return k.close([made.first])
    }
  case TarwinCall.processCreate:
    // The Launcher makes a process around its bootstrap channel: the image
    // and the suspended main thread are prepared, the process handle and
    // identifier come back, and the bootstrap name leaves the Launcher's
    // table for the child's initial handle.
    return scene { k in
      guard let fixture = k.processFixture() else { return false }
      let made = k.call(number, fixture.launch, fixture.job, fixture.options)
      guard k.ok(made), made.first != 0, made.second != 0, let process = k.info(made.first),
        process.kind == UInt64(TarwinKind.process), process.koid == made.second,
        k.world.imagesMade.count == 1, k.world.imagesMade[0].executable == fixture.nodeObject.pointee.koid,
        k.world.imagesMade[0].stack == 4096, k.world.imagesDiscarded.isEmpty,
        k.world.prepared == 1, k.world.launches.count == 1, k.world.started.isEmpty,
        k.info(fixture.bootstrap) == nil
      else { return false }
      return k.closeFixture(fixture, created: made.first)
    }
  case TarwinCall.processStart:
    // The suspended main thread of a process the Launcher created runs;
    // starting it again is not another start.
    return scene { k in
      guard let fixture = k.processFixture() else { return false }
      let made = k.call(TarwinCall.processCreate, fixture.launch, fixture.job, fixture.options)
      guard k.ok(made), let launch = k.world.launches.last, k.world.started.isEmpty else {
        return false
      }
      guard k.ok(k.call(number, made.first)), k.world.started == [launch.thread],
        k.refused(k.call(number, made.first), 23), k.world.started == [launch.thread]
      else { return false }
      return k.closeFixture(fixture, created: made.first)
    }
  case TarwinCall.crashSetReporter:
    // The channel the process names, held with Write, is registered as its
    // crash reporter; registering again replaces the registration instead
    // of adding a second lane.
    return scene { k in
      guard let ends = k.channel() else { return false }
      k.world.crashEntitled = true
      guard k.world.exceptions.pointee.laneCount == 0,
        k.ok(k.call(number, ends.a)), k.world.exceptions.pointee.laneCount == 1,
        k.ok(k.call(number, ends.b)), k.world.exceptions.pointee.laneCount == 1
      else { return false }
      return k.close([ends.a, ends.b]) && k.world.offers == 0 && k.world.crashes == 0
        && k.world.reports == 0
    }
  case TarwinCall.debugIsAttached:
    // No lane is bound for the thread or its process: nothing debugs it.
    return scene { k in
      let asked = k.call(number)
      return k.ok(asked) && asked.first == 0
    }
  case TarwinCall.debugBreak:
    // With no debugger attached the call does nothing: nothing is offered,
    // recorded or reported, and the thread runs on.
    return scene { k in
      guard k.ok(k.call(number)) else { return false }
      return k.world.offers == 0 && k.world.crashes == 0 && k.world.reports == 0
        && k.world.exits.isEmpty && k.world.stops.isEmpty
    }
  case TarwinCall.threadCreate:
    // The thread exists, with its stacks made, and does not run.
    return scene { k in
      let before = k.handles
      let made = k.create()
      guard k.ok(made), made.first != 0, let named = k.info(made.first) else { return false }
      return named.kind == threadKind && named.koid != 0 && k.handles == before + 1
        && k.world.threadSpace.pointee.threadCount == 1 && k.world.prepared == 1
        && k.world.started.isEmpty && k.gate(named.koid) == .hold
    }
  case TarwinCall.threadStart:
    return scene { k in
      guard let made = k.created(), k.gate(made.koid) == .hold else { return false }
      return k.ok(k.call(TarwinCall.threadStart, made.name)) && k.world.started == [made.koid]
        && k.gate(made.koid) == .dispatch
    }
  case TarwinCall.threadId:
    return scene { k in
      guard let first = k.created(), let second = k.created() else { return false }
      let a = k.call(TarwinCall.threadId, first.name)
      let b = k.call(TarwinCall.threadId, second.name)
      return k.ok(a) && k.ok(b) && a.first == first.koid && b.first == second.koid
        && a.first != b.first && a.first != 0
    }
  case TarwinCall.threadCurrent:
    // Each thread is given a handle to itself, the same one each time.
    return scene { k in
      guard let first = k.thread(on: 0), let second = k.thread(on: 1) else { return false }
      let me = k.call(TarwinCall.threadCurrent)
      let other = k.call(TarwinCall.threadCurrent, thread: 1)
      guard k.ok(me), k.ok(other), let mine = k.info(me.first), let theirs = k.info(other.first)
      else { return false }
      return mine.kind == threadKind && mine.koid == first.koid && theirs.koid == second.koid
        && k.call(TarwinCall.threadCurrent).first == me.first
    }
  case TarwinCall.threadSetQos:
    return scene { k in
      guard let thread = k.thread(on: 0) else { return false }
      return k.ok(k.call(TarwinCall.threadSetQos, thread.name, 1)) && k.world.applied == .qos(1)
        && k.ok(k.call(TarwinCall.threadSetQos, thread.name, 4)) && k.world.applied == .qos(4)
    }
  case TarwinCall.threadSetRealtime:
    // A process whose executable holds the real-time entitlement reserves
    // processor time for its thread.
    return scene { k in
      guard let entitled = k.member(entitlements: TarwinEntitlement.schedulingRealtime),
        let thread = entitled.thread(on: 0)
      else { return false }
      let reserved = entitled.call(TarwinCall.threadSetRealtime, thread.name, 1000, 100, 500)
      return k.ok(reserved)
        && k.world.applied == .realtime(period: 1000, computation: 100, constraint: 500)
    }
  case TarwinCall.threadKill:
    // A thread asleep with a far deadline is killed by the other thread: its
    // sleep ends at once, it stops at its return to user mode, and its
    // object signals TERMINATED while the process goes on.
    return scene { k in
      guard let sleeper = k.thread(on: 0), k.thread(on: 1) != nil,
        let object = k.object(sleeper.name)
      else { return false }
      let deadline = k.world.clock + 1_000_000
      var killed = false
      k.world.whileParked = {
        killed = k.ok(k.call(TarwinCall.threadKill, sleeper.name, thread: 1))
      }
      let slept = k.call(TarwinCall.threadSleep, deadline)
      return killed && k.refused(slept, 26) && k.world.clock < deadline
        && k.world.stops == [sleeper.koid] && k.gate(sleeper.koid) == .stop
        && !signalled(object, TarwinSignal.terminated) && k.leave(sleeper.koid)
        && signalled(object, TarwinSignal.terminated) && !k.terminated
    }
  case TarwinCall.threadYield:
    return scene { k in
      guard k.thread(on: 0) != nil else { return false }
      let before = k.world.yields
      return k.ok(k.call(TarwinCall.threadYield)) && k.world.yields == before + 1
    }
  case TarwinCall.threadSleep:
    // The thread gives up the processor until its deadline; a deadline that
    // has passed costs no sleep.
    return scene { k in
      guard k.thread(on: 0) != nil else { return false }
      let parks = k.world.parks
      let deadline = k.world.clock + 1000
      guard k.ok(k.call(TarwinCall.threadSleep, deadline)), k.world.clock >= deadline,
        k.world.parks == parks + 1
      else { return false }
      let now = k.world.clock
      return k.ok(k.call(TarwinCall.threadSleep, 1)) && k.world.clock == now
    }
  case TarwinCall.threadTlsBase, TarwinCall.threadSetTlsBase:
    // The thread pointer is the thread's own: what one thread sets, it reads
    // back, and the other thread's is untouched.
    return scene { k in
      guard k.thread(on: 0) != nil, k.thread(on: 1) != nil else { return false }
      let block = k.user + 1024
      let fresh = k.call(TarwinCall.threadTlsBase)
      guard k.ok(fresh), fresh.first == 0, k.ok(k.call(TarwinCall.threadSetTlsBase, block)) else {
        return false
      }
      let mine = k.call(TarwinCall.threadTlsBase)
      let theirs = k.call(TarwinCall.threadTlsBase, thread: 1)
      return k.ok(mine) && mine.first == block && k.ok(theirs) && theirs.first == 0
        && k.ok(k.call(TarwinCall.threadSetTlsBase, 0))
        && k.call(TarwinCall.threadTlsBase).first == 0
    }
  case TarwinCall.threadExit:
    // The only thread of a process leaves: it has stopped with its code,
    // and its process terminates; the process watching is untouched.
    return scene { k in
      guard let leaving = k.member(), let thread = leaving.thread(on: 0) else { return false }
      _ = leaving.call(TarwinCall.threadExit, 9)
      return k.world.exits == [9] && leaving.running(0) == 0
        && leaving.gate(thread.koid) == .stop && leaving.terminated && k.world.ended == 1
        && !k.terminated
    }
  case TarwinCall.processExit:
    // Every thread of the caller is told to stop; the process terminates
    // when the last one has, and no other process is touched.
    return scene { k in
      guard let leaving = k.member(), let first = leaving.thread(on: 0),
        let second = leaving.thread(on: 1), leaving.event() != nil
      else { return false }
      guard case .stopCaller = leaving.dispatch(TarwinCall.processExit, CallRegisters(3)) else {
        return false
      }
      guard k.world.stops.contains(first.koid), k.world.stops.contains(second.koid),
        leaving.gate(first.koid) == .stop, leaving.gate(second.koid) == .stop,
        leaving.leave(first.koid, code: 3), !leaving.terminated, k.world.ended == 0,
        leaving.leave(second.koid, code: 3), leaving.terminated, k.world.ended == 1
      else { return false }
      // What it held is closed.
      k.settle()
      guard leaving.handles == 0, k.world.space.pointee.eventCount == 0, !k.terminated,
        let name = k.event()
      else { return false }
      return k.close([name])
    }
  case TarwinCall.processKill:
    return scene { k in
      guard let target = k.member(), let idle = k.member(),
        let name = k.install(target.process.pointee.header),
        let idleName = k.install(idle.process.pointee.header), let thread = target.thread(on: 0)
      else { return false }
      // A process with a thread terminates once the thread has stopped; one
      // with none terminates at once; killing a terminated process changes
      // nothing.
      return k.ok(k.call(TarwinCall.processKill, name)) && k.world.stops == [thread.koid]
        && target.gate(thread.koid) == .stop && !target.terminated
        && target.leave(thread.koid) && target.terminated
        && k.ok(k.call(TarwinCall.processKill, idleName)) && idle.terminated
        && k.ok(k.call(TarwinCall.processKill, name)) && k.world.ended == 2 && !k.terminated
    }
  case TarwinCall.processSuspend, TarwinCall.processResume:
    // A suspended process's threads are held at the gate until it is
    // resumed, and the scheduler is told both times.
    return scene { k in
      guard let target = k.member(), let name = k.install(target.process.pointee.header),
        let thread = target.thread(on: 0), let own = k.thread(on: 1),
        target.gate(thread.koid) == .dispatch
      else { return false }
      guard k.ok(k.call(TarwinCall.processSuspend, name)), target.gate(thread.koid) == .hold,
        k.world.kicked == [target.koid], k.gate(own.koid) == .dispatch
      else { return false }
      return k.ok(k.call(TarwinCall.processResume, name)) && target.gate(thread.koid) == .dispatch
        && k.world.kicked == [target.koid, target.koid] && k.world.stops.isEmpty
    }
  case TarwinCall.jobCreate:
    // The job is a new object under its parent, and its policy binds: it
    // admits the one process it allows.
    return scene { k in
      let before = k.handles
      guard let job = k.job(processes: 1), let named = k.info(job.name) else { return false }
      return named.kind == UInt64(TarwinKind.job) && named.koid != 0
        && k.handles == before + 2 && k.world.tasks.pointee.jobCount == 2
        && k.member(in: job.object) != nil && k.member(in: job.object) == nil
    }
  case TarwinCall.jobSetPolicy:
    // Narrowing a job's policy tells the processes beneath it and binds from
    // then on; stating the policy it has tells nobody.
    return scene { k in
      guard let job = k.job(processes: 2), let inside = k.member(in: job.object),
        k.ok(k.call(TarwinCall.jobSetPolicy, job.name, k.policy(processes: 1))),
        k.world.kicked == [inside.koid]
      else { return false }
      return k.member(in: job.object) == nil
        && k.ok(k.call(TarwinCall.jobSetPolicy, job.name, k.policy(processes: 1)))
        && k.world.kicked == [inside.koid]
    }
  case TarwinCall.jobKill:
    // Every thread beneath the job is to stop and no other; the job admits
    // nothing more, and signals TERMINATED once its processes have ended.
    return scene { k in
      guard let job = k.job(processes: 2), let inside = k.member(in: job.object),
        let outside = k.member(), let thread = inside.thread(on: 0),
        let other = outside.thread(on: 1)
      else { return false }
      return k.ok(k.call(TarwinCall.jobKill, job.name)) && k.world.kicked == [inside.koid]
        && inside.gate(thread.koid) == .stop && outside.gate(other.koid) == .dispatch
        && k.member(in: job.object) == nil && !signalled(job.object, TarwinSignal.terminated)
        && inside.leave(thread.koid) && inside.terminated
        && signalled(job.object, TarwinSignal.terminated) && !outside.terminated && !k.terminated
    }
  case TarwinCall.jobFreeze, TarwinCall.jobThaw:
    // A frozen job's threads are held at the gate until the thaw, and the
    // scheduler is told both times; a process outside the job runs on.
    return scene { k in
      guard let job = k.job(processes: 2), let inside = k.member(in: job.object),
        let outside = k.member(), let thread = inside.thread(on: 0),
        let other = outside.thread(on: 1)
      else { return false }
      guard k.ok(k.call(TarwinCall.jobFreeze, job.name)), inside.gate(thread.koid) == .hold,
        outside.gate(other.koid) == .dispatch, k.world.kicked == [inside.koid]
      else { return false }
      return k.ok(k.call(TarwinCall.jobThaw, job.name)) && inside.gate(thread.koid) == .dispatch
        && k.world.kicked == [inside.koid, inside.koid] && k.world.stops.isEmpty
    }
  default:
    return ipcCallExecuted(shared, number)
  }
}

private func taskCallRejected(_ shared: Calls, _ number: UInt64) -> Bool? {
  let noName: UInt64 = 0x7fff_fff0
  let wide: UInt64 = 1 << 32
  switch number {
  case TarwinCall.systemInfo:
    return scene { k in
      let at = recordAt
      let address = k.user + at
      k.fill(at, 128, with: 0xc3)
      // A topic or a version there is none of, and a buffer outside the
      // process.
      guard k.refused(k.call(number, 6, 1, address, 96), 1),
        k.refused(k.call(number, wide | 1, 1, address, 96), 1),
        k.refused(k.call(number, 1, 0, address, 96), 1),
        k.refused(k.call(number, 1, 2, address, 96), 1),
        k.refused(k.call(number, 1, wide | 1, address, 96), 1),
        k.refused(k.call(number, 1, 1, 0, 64), 1),
        k.refused(k.call(number, 1, 1, k.userEnd, 64), 1),
        k.refused(k.call(number, 1, 1, k.userEnd - 8, 64), 1),
        k.refused(k.call(number, 1, 1, k.user - 8, 64), 1)
      else { return false }
      // A buffer too small for the record is told the size and gets none of
      // it.
      var topic: UInt32 = 0
      while topic < 6 {
        let size = systemInfoTopicSize(topic)
        let short = k.call(number, UInt64(topic), 1, address, size - 1)
        let none = k.call(number, UInt64(topic), 1, address, 0)
        guard k.refused(short, 7), short.detail == size, k.refused(none, 7), none.detail == size
        else { return false }
        topic += 1
      }
      return k.filled(at, 128, with: 0xc3)
    }
  case TarwinCall.threadSpawn:
    return scene { k in
      guard let job = k.job(processes: 1),
        k.ok(
          k.call(TarwinCall.jobSetPolicy, job.name, k.policy(processes: 1, maxQos: 2))),
        let capped = k.member(in: job.object),
        let entitled = k.member(entitlements: TarwinEntitlement.schedulingRealtime)
      else { return false }
      let before = k.handles
      /// Nothing was made: no thread, no handle, no region kept.
      func nothing() -> Bool {
        k.settle()
        return k.handles == before && k.world.regions.isEmpty && k.world.started.isEmpty
          && k.world.threadSpace.pointee.threadCount == 0
      }
      // No entry; options that are not the process's memory; a class or a
      // flag there is none of; a name that is too long, not the process's
      // memory or not UTF-8.
      guard k.refused(k.spawn(entry: 0), 1), k.refused(k.spawn(options: 0), 1),
        k.refused(k.spawn(options: k.userEnd), 1), k.refused(k.spawn(options: k.userEnd - 8), 1),
        k.refused(k.spawn(options: k.user - 40), 1), k.refused(k.spawn(qos: 6), 1),
        k.refused(k.spawn(flags: 2), 1), k.refused(k.spawn(nameCount: 65), 1),
        k.refused(k.spawn(nameAt: k.userEnd), 1), k.refused(k.spawn(nameAt: k.user - 8), 1),
        k.refused(k.spawn(name: [0x77, 0xff, 0xfe]), 1), nothing()
      else { return false }
      // A stack or a guard the address space cannot hold, sizes that do not
      // add up, and a stack that fits the address space but not what is
      // free of it.
      let arena = CallWorld.regionArena
      guard k.refused(k.spawn(stack: k.world.userBytes), 1),
        k.refused(k.spawn(guardSize: k.world.userBytes), 1),
        k.refused(k.spawn(stack: .max), 1), k.refused(k.spawn(guardSize: .max), 1),
        k.refused(k.spawn(stack: .max - 4096, guardSize: 8192), 1),
        k.refused(k.spawn(stack: arena - ThreadLaunch.minimumGuardBytes), 1), nothing(),
        k.world.launches.isEmpty
      else { return false }
      // More stack than the machine has memory for.
      guard k.refused(k.spawn(stack: CallWorld.stackMemory), 30), nothing() else { return false }
      // The deadline class is for a process entitled to real-time
      // scheduling, and even that one's new thread holds no reservation to
      // run under; a class above the job's ceiling.
      guard k.refused(k.spawn(qos: 5), 5), entitled.refused(entitled.spawn(qos: 5), 10),
        capped.refused(capped.spawn(qos: 3), 4), nothing(), k.world.launches.isEmpty
      else { return false }
      // One thread more than the job allows a process: its region is given
      // back.
      let released = k.world.regionsReleased
      guard k.ok(k.spawn()), k.ok(k.spawn(flags: 1)), k.refused(k.spawn(), 32) else {
        return false
      }
      k.settle()
      return k.handles == before + 1 && k.world.regions.count == 2
        && k.world.regionsReleased == released + 1
        && k.world.threadSpace.pointee.threadCount == 2 && k.world.started.count == 2
    }
  case TarwinCall.processCreate:
    return scene { k in
      guard let fixture = k.processFixture(), let event = k.event(),
        let wrongResourceObject = k.world.clockResource,
        let wrongResource = k.install(wrongResourceObject),
        let readOnlyNode = k.install(fixture.nodeObject, rights: TarwinRights.read),
        let narrowJob = k.narrowed(fixture.job), let narrowBootstrap = k.narrowed(fixture.bootstrap)
      else { return false }
      // Resource, job, executable and bootstrap handles are resolved to
      // exactly their types and rights; malformed options are refused before
      // the loader is asked for an image.
      guard k.refused(k.call(number, noName, fixture.job, fixture.options), 2),
        k.refused(k.call(number, fixture.job, fixture.job, fixture.options), 3),
        k.refused(k.call(number, wrongResource, fixture.job, fixture.options), 4),
        k.refused(k.call(number, fixture.launch, noName, fixture.options), 2),
        k.refused(k.call(number, fixture.launch, fixture.node, fixture.options), 3),
        k.refused(k.call(number, fixture.launch, narrowJob, fixture.options), 4),
        k.refused(k.call(number, fixture.launch, fixture.job, k.userEnd - 8), 1),
        k.refused(k.call(number, fixture.launch, fixture.job, k.userEnd), 1)
      else { return false }
      k.setWord(2048, event)
      let wrongExecutable = k.call(number, fixture.launch, fixture.job, fixture.options)
      k.setWord(2048, readOnlyNode)
      let unreadableExecutable = k.call(number, fixture.launch, fixture.job, fixture.options)
      k.setWord(2048, fixture.node)
      k.setWord(2056, event)
      let wrongBootstrap = k.call(number, fixture.launch, fixture.job, fixture.options)
      k.setWord(2056, narrowBootstrap)
      let untransferableBootstrap = k.call(number, fixture.launch, fixture.job, fixture.options)
      k.setWord(2056, fixture.bootstrap)
      k.setWord(2104, 1)
      let reserved = k.call(number, fixture.launch, fixture.job, fixture.options)
      k.setWord(2104, 0)
      k.setWord(2096, UInt64(4) << 32 | 2)
      let flags = k.call(number, fixture.launch, fixture.job, fixture.options)
      k.setWord(2096, UInt64(3) << 32 | 2)
      guard k.refused(wrongExecutable, 3), k.refused(unreadableExecutable, 4),
        k.refused(wrongBootstrap, 3), k.refused(untransferableBootstrap, 4),
        k.refused(reserved, 1), k.refused(flags, 1), k.world.imagesMade.isEmpty,
        k.world.imagesDiscarded.isEmpty, k.world.prepared == 0
      else { return false }
      return k.closeFixture(fixture)
        && k.close([event, wrongResource, readOnlyNode, narrowJob, narrowBootstrap])
    }
  case TarwinCall.processStart:
    return scene { k in
      guard let fixture = k.processFixture(), let event = k.event() else { return false }
      let made = k.call(TarwinCall.processCreate, fixture.launch, fixture.job, fixture.options)
      guard k.ok(made), let narrow = k.narrowed(made.first) else { return false }
      guard k.refused(k.call(number, noName), 2), k.refused(k.call(number, 0), 2),
        k.refused(k.call(number, event), 3), k.refused(k.call(number, fixture.job), 3),
        k.refused(k.call(number, narrow), 4), k.world.started.isEmpty
      else { return false }
      return k.closeFixture(fixture, created: made.first) && k.close([event, narrow])
    }
  case TarwinCall.crashSetReporter:
    return scene { k in
      guard let ends = k.channel(), let event = k.event(), let narrow = k.narrowed(ends.a)
      else { return false }
      // The handle is resolved before the entitlement is asked: a process
      // without the grant is still told what its handle is, and only a
      // channel held with Write can register at all.
      k.world.crashEntitled = false
      guard k.refused(k.call(number, noName), 2), k.refused(k.call(number, 0), 2),
        k.refused(k.call(number, event), 3), k.refused(k.call(number, narrow), 4),
        k.refused(k.call(number, ends.a), 5), k.world.exceptions.pointee.laneCount == 0
      else { return false }
      // The entitled process is refused the same ways, and nothing
      // registers either way.
      k.world.crashEntitled = true
      guard k.refused(k.call(number, noName), 2), k.refused(k.call(number, event), 3),
        k.refused(k.call(number, narrow), 4), k.world.exceptions.pointee.laneCount == 0
      else { return false }
      return k.close([ends.a, ends.b, event, narrow]) && k.world.offers == 0
        && k.world.crashes == 0 && k.world.reports == 0
    }
  case TarwinCall.debugIsAttached, TarwinCall.debugBreak:
    // Neither call takes an argument to refuse; entered from outside the
    // system library it is not the call, and runs nothing.
    return scene { k in
      k.refusedOrigin(number) && k.world.offers == 0 && k.world.crashes == 0
        && k.world.reports == 0
    }
  case TarwinCall.threadCreate:
    return scene { k in
      let before = k.handles
      // No entry, no stack, no control block; a stack with mapped memory
      // where its guard must be, one that runs past its mapping and one
      // that is not mapped; a control block that is not mapped.
      let refused = k.refused(k.create(entry: 0), 1) && k.refused(k.create(size: 0), 1)
        && k.refused(k.create(block: 0), 1) && k.refused(k.create(stack: k.user + 4096), 1)
        && k.refused(k.create(size: k.world.userBytes + 4096), 1)
        && k.refused(k.create(stack: k.userEnd), 1) && k.refused(k.create(block: k.userEnd), 1)
      k.settle()
      guard refused, k.handles == before, k.world.prepared == 0,
        k.world.threadSpace.pointee.threadCount == 0
      else { return false }
      // One thread more than the job allows a process: its stacks are given
      // back.
      guard k.created() != nil, k.created() != nil, k.refused(k.create(), 32) else { return false }
      k.settle()
      return k.world.discarded == 1 && k.handles == before + 2
        && k.world.threadSpace.pointee.threadCount == 2
    }
  case TarwinCall.threadStart:
    return scene { k in
      guard let made = k.created(), let event = k.event(), let narrow = k.narrowed(made.name)
      else { return false }
      guard k.refused(k.call(number, noName), 2), k.refused(k.call(number, 0), 2),
        k.refused(k.call(number, event), 3), k.refused(k.call(number, narrow), 4),
        k.world.started.isEmpty, k.gate(made.koid) == .hold
      else { return false }
      // A thread starts once.
      return k.ok(k.call(number, made.name)) && k.refused(k.call(number, made.name), 23)
        && k.world.started == [made.koid]
    }
  case TarwinCall.threadId:
    return scene { k in
      guard let made = k.created(), let event = k.event() else { return false }
      return k.refused(k.call(number, noName), 2) && k.refused(k.call(number, 0), 2)
        && k.refused(k.call(number, event), 3) && k.close([made.name])
        && k.refused(k.call(number, made.name), 2)
    }
  case TarwinCall.threadCurrent:
    // A caller the kernel knows no thread for, and a thread whose process
    // has no room for the handle.
    return scene { k in
      guard k.refused(k.call(number), 23), k.thread(on: 0) != nil else { return false }
      let names = k.exhaustHandles()
      let before = k.handles
      return !names.isEmpty && k.refused(k.call(number), 33) && k.handles == before
    }
  case TarwinCall.threadSetQos:
    return scene { k in
      guard let thread = k.thread(on: 0), let event = k.event(), let narrow = k.narrowed(thread.name)
      else { return false }
      // The deadline class is for a process entitled to real-time
      // scheduling.
      return k.refused(k.call(number, noName, 1), 2) && k.refused(k.call(number, event, 1), 3)
        && k.refused(k.call(number, narrow, 1), 4) && k.refused(k.call(number, thread.name, 6), 1)
        && k.refused(k.call(number, thread.name, wide | 1), 1)
        && k.refused(k.call(number, thread.name, 5), 5) && k.world.applied == nil
    }
  case TarwinCall.threadSetRealtime:
    return scene { k in
      guard let thread = k.thread(on: 0), let event = k.event(),
        let entitled = k.member(entitlements: TarwinEntitlement.schedulingRealtime),
        let theirs = entitled.thread(on: 1), let narrow = entitled.narrowed(theirs.name)
      else { return false }
      // No period, more computation than its constraint, a constraint past
      // the period; a process without the entitlement; a reservation the
      // processor cannot carry.
      return k.refused(k.call(number, noName, 1000, 100, 500), 2)
        && k.refused(k.call(number, event, 1000, 100, 500), 3)
        && k.refused(k.call(number, thread.name, 0, 0, 0), 1)
        && k.refused(k.call(number, thread.name, 1000, 600, 500), 1)
        && k.refused(k.call(number, thread.name, 1000, 100, 2000), 1)
        && k.refused(k.call(number, thread.name, 1000, 100, 500), 5)
        && k.refused(entitled.call(number, narrow, 1000, 100, 500, thread: 1), 4)
        && k.refused(entitled.call(number, theirs.name, 1000, 1000, 1000, thread: 1), 4)
        && k.world.applied == nil
    }
  case TarwinCall.threadKill:
    return scene { k in
      guard let thread = k.thread(on: 0), let waiting = k.created(), let event = k.event(),
        let narrow = k.narrowed(thread.name)
      else { return false }
      // A thread that was never started has nothing to stop.
      return k.refused(k.call(number, noName), 2) && k.refused(k.call(number, event), 3)
        && k.refused(k.call(number, narrow), 4) && k.refused(k.call(number, waiting.name), 23)
        && k.world.stops.isEmpty && k.gate(thread.koid) == .dispatch
        && k.gate(waiting.koid) == .hold
    }
  case TarwinCall.threadSetTlsBase:
    return scene { k in
      guard k.thread(on: 0) != nil, k.ok(k.call(number, k.user + 1024)) else { return false }
      return k.refused(k.call(number, k.userEnd), 1) && k.refused(k.call(number, k.user - 8), 1)
        && k.refused(k.call(number, .max), 1)
        && k.call(TarwinCall.threadTlsBase).first == k.user + 1024
    }
  case TarwinCall.threadYield, TarwinCall.threadTlsBase, TarwinCall.threadSleep:
    // These take no argument that can be wrong and make no handle; what they
    // refuse is an entry from outside the system library.
    return scene { k in
      guard k.thread(on: 0) != nil, k.ok(k.call(TarwinCall.threadSetTlsBase, k.user + 1024)) else {
        return false
      }
      let parks = k.world.parks
      let now = k.world.clock
      return k.refusedOrigin(number, now + 1000) && k.world.yields == 0 && k.world.parks == parks
        && k.world.clock == now && k.world.pointers[0] == k.user + 1024
    }
  case TarwinCall.threadExit, TarwinCall.processExit:
    // Every exit code is valid; an exit entered from outside the system
    // library is not the call, and exits nothing by itself.
    return scene { k in
      guard let leaving = k.member(), let thread = leaving.thread(on: 0) else { return false }
      return leaving.refusedOrigin(number, 9) && k.world.exits.isEmpty && k.world.stops.isEmpty
        && leaving.gate(thread.koid) == .dispatch && !leaving.terminated && k.world.ended == 0
    }
  case TarwinCall.processKill, TarwinCall.processSuspend, TarwinCall.processResume:
    return scene { k in
      guard let target = k.member(), let ended = k.member(),
        let name = k.install(target.process.pointee.header),
        let endedName = k.install(ended.process.pointee.header),
        let thread = target.thread(on: 0), let event = k.event(), let narrow = k.narrowed(name),
        let root = k.install(k.world.tasks.pointee.rootJob),
        k.ok(k.call(TarwinCall.processKill, endedName)), ended.terminated
      else { return false }
      let kicks = k.world.kicked.count
      guard k.refused(k.call(number, noName), 2), k.refused(k.call(number, 0), 2),
        k.refused(k.call(number, event), 3), k.refused(k.call(number, root), 3),
        k.refused(k.call(number, narrow), 4)
      else { return false }
      // A terminated process is neither suspended nor resumed.
      if number != TarwinCall.processKill, !k.refused(k.call(number, endedName), 23) {
        return false
      }
      return k.world.stops.isEmpty && k.world.kicked.count == kicks
        && target.gate(thread.koid) == .dispatch && !target.terminated
    }
  case TarwinCall.jobCreate, TarwinCall.jobSetPolicy:
    return scene { k in
      guard let job = k.job(processes: 2), let event = k.event(), let narrow = k.narrowed(job.name),
        let inside = k.member(in: job.object),
        let process = k.install(inside.process.pointee.header)
      else { return false }
      let before = k.handles
      let good = k.policy(processes: 1)
      guard k.refused(k.call(number, noName, good), 2), k.refused(k.call(number, event, good), 3),
        k.refused(k.call(number, process, good), 3), k.refused(k.call(number, narrow, good), 4),
        k.refused(k.call(number, job.name, 0), 1), k.refused(k.call(number, job.name, good + 4), 1),
        k.refused(k.call(number, job.name, k.userEnd), 1),
        k.refused(k.call(number, job.name, k.userEnd - 32), 1)
      else { return false }
      // A reserved field that is not zero, and a policy wider than the
      // job's own.
      guard k.refused(k.call(number, job.name, k.policy(processes: 1, reserved: 1)), 1),
        k.refused(k.call(number, job.name, k.policy(processes: 3)), 4)
      else { return false }
      k.settle()
      return k.handles == before && k.world.tasks.pointee.jobCount == 2
        && k.world.kicked.isEmpty && k.member(in: job.object) != nil
    }
  case TarwinCall.jobKill, TarwinCall.jobFreeze, TarwinCall.jobThaw:
    return scene { k in
      guard let job = k.job(processes: 2), let event = k.event(), let narrow = k.narrowed(job.name),
        let inside = k.member(in: job.object),
        let process = k.install(inside.process.pointee.header),
        let thread = inside.thread(on: 0)
      else { return false }
      return k.refused(k.call(number, noName), 2) && k.refused(k.call(number, 0), 2)
        && k.refused(k.call(number, event), 3) && k.refused(k.call(number, process), 3)
        && k.refused(k.call(number, narrow), 4) && k.world.kicked.isEmpty
        && k.world.stops.isEmpty && inside.gate(thread.koid) == .dispatch
        && !signalled(job.object, TarwinSignal.terminated)
    }
  default:
    return ipcCallRejected(shared, number)
  }
}

// MARK: Ports, signal observers and timers

/// The completions `port` holds now, written at `offset` of the user block;
/// nil when the wait was refused for another reason than an empty port.
private func completions(_ k: Calls, _ port: UInt64, at offset: UInt64 = 2048) -> UInt64? {
  let waited = k.call(TarwinCall.portWait, port, k.user + offset, 4, 0)
  if k.ok(waited) { return waited.first }
  return k.refused(waited, 25) ? 0 : nil
}

/// The port holds exactly one completion, the Cancelled one of the
/// operation armed under `key` (§16.3: a withdrawn operation completes).
private func cancelledCompletion(_ k: Calls, _ port: UInt64, key: UInt64) -> Bool {
  let at: UInt64 = 2048
  k.setWord(at, 0)
  k.setWord(at + 8, 0)
  return completions(k, port, at: at) == 1 && k.word(at) == key
    && UInt32(truncatingIfNeeded: k.word(at + 8)) == 26 && completions(k, port, at: at) == 0
}

private func port(_ k: Calls) -> UInt64? {
  let made = k.call(TarwinCall.portCreate, 0)
  return k.ok(made) && made.first != 0 ? made.first : nil
}

private func timer(_ k: Calls) -> UInt64? {
  let made = k.call(TarwinCall.timerCreate, 0)
  return k.ok(made) && made.first != 0 ? made.first : nil
}

private func ipcCallExecuted(_ k: Calls, _ number: UInt64) -> Bool? {
  let completion: UInt64 = 2048
  switch number {
  case TarwinCall.portCreate:
    let ports = k.world.ports.pointee.portCount
    guard let name = port(k), let info = k.info(name) else { return false }
    return info.kind == UInt64(TarwinKind.port) && k.world.ports.pointee.portCount == ports + 1
      && completions(k, name) == 0 && k.close([name])
  case TarwinCall.portPost, TarwinCall.portWait:
    // A posted packet is what the next wait takes, once.
    guard let name = port(k) else { return false }
    let packet: UInt64 = 512
    for index in 0..<8 as Range<UInt64> { k.setWord(packet + index * 8, 0) }
    k.setWord(packet, 0x51)
    k.setWord(packet + 32, 0x77)
    k.setWord(completion, 0)
    guard k.ok(k.call(TarwinCall.portPost, name, k.user + packet)) else { return false }
    return completions(k, name) == 1 && k.word(completion) == 0x51
      && k.word(completion + 32) == 0x77 && completions(k, name) == 0 && k.close([name])
  case TarwinCall.portCancel:
    // The armed observer is withdrawn: the signal it waited for no longer
    // completes on the port.
    guard let name = port(k), let event = k.event() else { return false }
    guard k.ok(k.wide(TarwinCall.objectWaitAsync, [event, UInt64(user0), 0, name, 0x33])) else {
      return false
    }
    let cancelled = k.call(TarwinCall.portCancel, name, 0x33)
    return k.ok(cancelled) && cancelled.first == 1 && cancelledCompletion(k, name, key: 0x33)
      && k.ok(k.call(TarwinCall.objectSignal, event, UInt64(user0), 0))
      && completions(k, name) == 0 && k.close([event, name])
  case TarwinCall.objectWaitAsync:
    // The signal completes on the port under the key it was armed with,
    // and a one-shot observer completes once.
    guard let name = port(k), let event = k.event() else { return false }
    guard k.ok(k.wide(TarwinCall.objectWaitAsync, [event, UInt64(user0), 0, name, 0x44])),
      completions(k, name) == 0
    else { return false }
    k.setWord(completion, 0)
    guard k.ok(k.call(TarwinCall.objectSignal, event, UInt64(user0), 0)),
      completions(k, name) == 1, k.word(completion) == 0x44
    else { return false }
    return k.ok(k.call(TarwinCall.objectSignal, event, 0, UInt64(user0)))
      && k.ok(k.call(TarwinCall.objectSignal, event, UInt64(user0), 0))
      && completions(k, name) == 0 && k.close([event, name])
  case TarwinCall.timerCreate:
    let timers = k.world.timers.pointee.timerCount
    guard let name = timer(k), let info = k.info(name) else { return false }
    return info.kind == UInt64(TarwinKind.timer) && k.world.timers.pointee.timerCount == timers + 1
      && k.close([name])
  case TarwinCall.timerSet:
    // Nothing completes before the deadline; at the deadline, once.
    guard let name = port(k), let clock = timer(k) else { return false }
    let deadline = k.world.clock + 1000
    guard k.ok(k.wide(TarwinCall.timerSet, [clock, deadline, 0, 0, name, 0x55])) else {
      return false
    }
    k.world.clock = deadline - 1
    k.timerInterrupt()
    guard completions(k, name) == 0 else { return false }
    k.world.clock = deadline
    k.timerInterrupt()
    k.setWord(completion, 0)
    guard completions(k, name) == 1, k.word(completion) == 0x55 else { return false }
    k.world.clock = deadline + 5000
    k.timerInterrupt()
    return completions(k, name) == 0 && k.close([clock, name])
  case TarwinCall.timerSetPeriodic:
    // A periodic timer completes again after each period.
    guard let name = port(k), let clock = timer(k) else { return false }
    let first = k.world.clock + 1000
    guard k.ok(k.wide(TarwinCall.timerSetPeriodic, [clock, first, 500, 0, 0, name, 0x66])) else {
      return false
    }
    k.world.clock = first
    k.timerInterrupt()
    k.setWord(completion, 0)
    guard completions(k, name) == 1, k.word(completion) == 0x66 else { return false }
    k.world.clock = first + 500
    k.timerInterrupt()
    guard completions(k, name) == 1 else { return false }
    let cancelled = k.call(TarwinCall.timerCancel, clock)
    guard k.ok(cancelled), cancelled.first == 1, cancelledCompletion(k, name, key: 0x66) else {
      return false
    }
    k.world.clock = first + 5000
    k.timerInterrupt()
    return completions(k, name) == 0
      && k.close([clock, name])
  case TarwinCall.timerCancel:
    // A cancelled arming never completes; cancelling an idle timer says so.
    guard let name = port(k), let clock = timer(k) else { return false }
    let deadline = k.world.clock + 1000
    let idle = k.call(TarwinCall.timerCancel, clock)
    guard k.ok(idle), idle.first == 0,
      k.ok(k.wide(TarwinCall.timerSet, [clock, deadline, 0, 0, name, 0x77]))
    else { return false }
    let cancelled = k.call(TarwinCall.timerCancel, clock)
    guard k.ok(cancelled), cancelled.first == 1, cancelledCompletion(k, name, key: 0x77) else {
      return false
    }
    k.world.clock = deadline + 1
    k.timerInterrupt()
    return completions(k, name) == 0
      && k.close([clock, name])
  default:
    return channelCallExecuted(k, number)
  }
}

private func ipcCallRejected(_ k: Calls, _ number: UInt64) -> Bool? {
  let noName: UInt64 = 0x7fff_fff0
  let outside = k.userEnd
  switch number {
  case TarwinCall.portCreate:
    // A ring request that is misaligned, outside the caller's memory or
    // names no Memory object makes no port; neither does a full table.
    let request: UInt64 = 512
    for index in 0..<6 as Range<UInt64> { k.setWord(request + index * 8, 0) }
    k.setWord(request, noName)
    k.setWord(request + 16, 4096)
    k.setWord(request + 24, 4)
    k.setWord(request + 32, 64)
    let unnamed = k.call(TarwinCall.portCreate, k.user + request)
    guard k.refused(k.call(TarwinCall.portCreate, k.user + request + 4), 1),
      k.refused(k.call(TarwinCall.portCreate, outside), 1),
      unnamed.status != 0, unnamed.status != .max
    else { return false }
    let filled = k.exhaustHandles()
    let full = k.call(TarwinCall.portCreate, 0)
    return k.refused(full, 33) && k.close(filled)
  case TarwinCall.portPost:
    guard let name = port(k), let event = k.event() else { return false }
    let blind = k.call(TarwinCall.handleDuplicate, name, TarwinRights.wait)
    return k.refused(k.call(TarwinCall.portPost, noName, k.user + 512), 2)
      && k.refused(k.call(TarwinCall.portPost, event, k.user + 512), 3)
      && k.ok(blind) && k.refused(k.call(TarwinCall.portPost, blind.first, k.user + 512), 4)
      && k.refused(k.call(TarwinCall.portPost, name, outside), 1)
      && k.refused(k.call(TarwinCall.portPost, name, outside - 8), 1)
      && completions(k, name) == 0 && k.close([blind.first, event, name])
  case TarwinCall.portWait:
    guard let name = port(k), let event = k.event() else { return false }
    let blind = k.call(TarwinCall.handleDuplicate, name, TarwinRights.write)
    let parks = k.world.parks
    return k.refused(k.call(TarwinCall.portWait, noName, k.user + 2048, 4, 0), 2)
      && k.refused(k.call(TarwinCall.portWait, event, k.user + 2048, 4, 0), 3)
      && k.ok(blind) && k.refused(k.call(TarwinCall.portWait, blind.first, k.user + 2048, 4, 0), 4)
      && k.refused(k.call(TarwinCall.portWait, name, k.user + 2048, 0, 0), 1)
      && k.refused(k.call(TarwinCall.portWait, name, k.user + 2048, 1 << 32, 0), 1)
      && k.refused(k.call(TarwinCall.portWait, name, outside - 32, 4, 0), 1)
      && k.refused(k.call(TarwinCall.portWait, name, k.user + 2048, 4, 0), 25)
      && k.world.parks == parks && k.close([blind.first, event, name])
  case TarwinCall.portCancel:
    guard let name = port(k), let event = k.event() else { return false }
    let nothing = k.call(TarwinCall.portCancel, name, 0x99)
    return k.refused(k.call(TarwinCall.portCancel, noName, 1), 2)
      && k.refused(k.call(TarwinCall.portCancel, event, 1), 3)
      && k.ok(nothing) && nothing.first == 0 && k.close([event, name])
  case TarwinCall.objectWaitAsync:
    guard let name = port(k), let event = k.event() else { return false }
    let mask = UInt64(user0)
    let blind = k.call(TarwinCall.handleDuplicate, event, TarwinRights.inspect)
    guard
      k.refused(k.wide(TarwinCall.objectWaitAsync, [event, 0, 0, name, 1]), 1),
      k.refused(k.wide(TarwinCall.objectWaitAsync, [event, 1 << 32, 0, name, 1]), 1),
      k.refused(k.wide(TarwinCall.objectWaitAsync, [event, mask, 9, name, 1]), 1),
      k.refused(k.wide(TarwinCall.objectWaitAsync, [noName, mask, 0, name, 1]), 2),
      k.refused(k.wide(TarwinCall.objectWaitAsync, [event, mask, 0, noName, 1]), 2),
      k.refused(k.wide(TarwinCall.objectWaitAsync, [event, mask, 0, event, 1]), 3),
      k.ok(blind),
      k.refused(k.wide(TarwinCall.objectWaitAsync, [blind.first, mask, 0, name, 1]), 4)
    else { return false }
    // Nothing was armed: the signal completes nowhere.
    return k.ok(k.call(TarwinCall.objectSignal, event, mask, 0)) && completions(k, name) == 0
      && k.world.observers.pointee.observedCount == 0 && k.close([blind.first, event, name])
  case TarwinCall.timerCreate:
    guard k.refused(k.call(TarwinCall.timerCreate, 2), 1),
      k.refused(k.call(TarwinCall.timerCreate, .max), 1)
    else { return false }
    let filled = k.exhaustHandles()
    let full = k.call(TarwinCall.timerCreate, 0)
    return k.refused(full, 33) && k.close(filled)
  case TarwinCall.timerSet:
    guard let name = port(k), let clock = timer(k), let event = k.event() else { return false }
    let deadline = k.world.clock + 1000
    let programs = k.world.timerPrograms
    guard
      k.refused(k.wide(TarwinCall.timerSet, [clock, deadline, 0, 2, name, 1]), 1),
      k.refused(k.wide(TarwinCall.timerSet, [noName, deadline, 0, 0, name, 1]), 2),
      k.refused(k.wide(TarwinCall.timerSet, [event, deadline, 0, 0, name, 1]), 3),
      k.refused(k.wide(TarwinCall.timerSet, [clock, deadline, 0, 0, noName, 1]), 2),
      k.refused(k.wide(TarwinCall.timerSet, [clock, deadline, 0, 0, event, 1]), 3),
      // A wake source needs tessera.power.wake (§17.2 rule 2).
      k.refused(k.wide(TarwinCall.timerSet, [clock, deadline, 0, 1, name, 1]), 5)
    else { return false }
    k.world.clock = deadline + 1
    k.timerInterrupt()
    return completions(k, name) == 0 && k.world.timerPrograms == programs
      && k.close([event, clock, name])
  case TarwinCall.timerSetPeriodic:
    guard let name = port(k), let clock = timer(k), let event = k.event() else { return false }
    let first = k.world.clock + 1000
    guard
      k.refused(k.wide(TarwinCall.timerSetPeriodic, [clock, first, 0, 0, 0, name, 1]), 1),
      k.refused(k.wide(TarwinCall.timerSetPeriodic, [clock, first, 500, 0, 2, name, 1]), 1),
      k.refused(k.wide(TarwinCall.timerSetPeriodic, [noName, first, 500, 0, 0, name, 1]), 2),
      k.refused(k.wide(TarwinCall.timerSetPeriodic, [event, first, 500, 0, 0, name, 1]), 3),
      k.refused(k.wide(TarwinCall.timerSetPeriodic, [clock, first, 500, 0, 0, noName, 1]), 2),
      k.refused(k.wide(TarwinCall.timerSetPeriodic, [clock, first, 500, 0, 1, name, 1]), 5)
    else { return false }
    // The argument block of a call too wide for the registers must lie in
    // the caller's memory (§10.2).
    var registers = CallRegisters()
    registers[0] = clock
    registers[Calls.isa.argumentCount - 1] = outside
    var blockRefused = Calls.isa.argumentCount >= 7
    if !blockRefused, case .returned(let result) = k.dispatch(TarwinCall.timerSetPeriodic, registers) {
      blockRefused = k.refused(result, 1)
    }
    k.world.clock = first + 1
    k.timerInterrupt()
    return blockRefused && completions(k, name) == 0 && k.close([event, clock, name])
  case TarwinCall.timerCancel:
    guard let clock = timer(k), let event = k.event() else { return false }
    let blind = k.call(TarwinCall.handleDuplicate, clock, TarwinRights.inspect)
    return k.refused(k.call(TarwinCall.timerCancel, noName), 2)
      && k.refused(k.call(TarwinCall.timerCancel, event), 3)
      && k.ok(blind) && k.refused(k.call(TarwinCall.timerCancel, blind.first), 4)
      && k.close([blind.first, event, clock])
  default:
    return channelCallRejected(k, number)
  }
}

// MARK: Channels

// Where a scenario keeps a message in the user block: what it writes, the
// handle names it sends, what it reads and the names it is given.
private let messageOut: UInt64 = 4608
private let namesOut: UInt64 = 4864
private let messageIn: UInt64 = 5120
private let namesIn: UInt64 = 5632
private let readable = TarwinSignal.readable
private let writable = TarwinSignal.writable
private let peerClosed = TarwinSignal.peerClosed

extension Calls {
  func byte(_ offset: UInt64) -> UInt8 {
    UnsafeRawPointer(bitPattern: UInt(user + offset))!.load(as: UInt8.self)
  }
  func setByte(_ offset: UInt64, _ value: UInt8) {
    UnsafeMutableRawPointer(bitPattern: UInt(user + offset))!.storeBytes(of: value, as: UInt8.self)
  }

  /// Channel.create: the names of the two ends.
  func channel() -> (a: UInt64, b: UInt64)? {
    let made = call(TarwinCall.channelCreate)
    guard ok(made), made.first != 0, made.second != 0, made.first != made.second else {
      return nil
    }
    return (made.first, made.second)
  }

  /// Channel.write of `count` bytes that start at `seed` and count upward,
  /// with `handles`.
  func write(
    _ end: UInt64, seed: UInt8, count: UInt64, handles: [UInt64] = [], thread: Int = 0
  ) -> CallResult {
    for index in 0..<count {
      setByte(messageOut + index, seed &+ UInt8(truncatingIfNeeded: index))
    }
    for (index, name) in handles.enumerated() { setWord(namesOut + UInt64(index) * 8, name) }
    return call(
      TarwinCall.channelWrite, end, user + messageOut, count, user + namesOut,
      UInt64(handles.count), thread: thread)
  }

  /// Channel.read into a buffer that was filled with a marker first.
  func read(_ end: UInt64, capacity: UInt64 = 256, names: UInt64 = 4) -> CallResult {
    for index in 0..<512 as Range<UInt64> { setByte(messageIn + index, 0xee) }
    for index in 0..<8 as Range<UInt64> { setWord(namesIn + index * 8, 0) }
    return call(TarwinCall.channelRead, end, user + messageIn, capacity, user + namesIn, names)
  }

  /// The last read delivered exactly the `count` bytes written from `seed`
  /// and `handles` names, and wrote nothing after them.
  func delivered(_ result: CallResult, seed: UInt8, count: UInt64, handles: UInt64 = 0) -> Bool {
    guard ok(result), result.first == count, result.second == handles else { return false }
    for index in 0..<count
    where byte(messageIn + index) != seed &+ UInt8(truncatingIfNeeded: index) {
      return false
    }
    for index in count..<512 where byte(messageIn + index) != 0xee { return false }
    for index in handles..<8 where word(namesIn + index * 8) != 0 { return false }
    return true
  }

  /// Nothing was written by the last read.
  var untouched: Bool {
    for index in 0..<512 as Range<UInt64> where byte(messageIn + index) != 0xee { return false }
    for index in 0..<8 as Range<UInt64> where word(namesIn + index * 8) != 0 { return false }
    return true
  }

  /// The size of the message at the head of `end`'s queue, as Channel.peek
  /// reports it; nil when peek was refused.
  func head(_ end: UInt64) -> (bytes: UInt64, handles: UInt64)? {
    let peeked = call(TarwinCall.channelPeek, end)
    return ok(peeked) ? (peeked.first, peeked.second) : nil
  }

  /// `end` has no message and its peer is open.
  func empty(_ end: UInt64) -> Bool { refused(call(TarwinCall.channelPeek, end), 24) }
}

private func channelCallExecuted(_ k: Calls, _ number: UInt64) -> Bool? {
  switch number {
  case TarwinCall.channelCreate:
    // Two ends of one new channel, each with the rights the kernel gives a
    // new end; what one end writes the other reads, in both directions.
    let before = k.world.channels.pointee.channelCount
    guard let ends = k.channel(), let a = k.info(ends.a), let b = k.info(ends.b) else {
      return false
    }
    let made = a.kind == UInt64(TarwinKind.channel) && b.kind == UInt64(TarwinKind.channel)
      && a.koid != 0 && b.koid != 0 && a.koid != b.koid
      && a.rights == KernelChannelSpace.initialRights && b.rights == a.rights
      && k.world.channels.pointee.channelCount == before + 1 && k.empty(ends.a) && k.empty(ends.b)
    let carried = k.ok(k.write(ends.a, seed: 1, count: 5))
      && k.delivered(k.read(ends.b), seed: 1, count: 5)
      && k.ok(k.write(ends.b, seed: 9, count: 3))
      && k.delivered(k.read(ends.a), seed: 9, count: 3)
    guard k.close([ends.a, ends.b]) else { return false }
    k.settle()
    return made && carried && k.world.channels.pointee.channelCount == before
  case TarwinCall.channelWrite:
    guard let ends = k.channel(), let event = k.event(user0), let sent = k.info(event) else {
      return false
    }
    // A thread asleep on the other end is woken by the write, which carries
    // a handle away with it: the sender's name is gone, the receiver gets a
    // name of its own for the same object.
    var written = false
    let parks = k.world.parks
    let before = k.handles
    k.world.whileParked = {
      written = k.ok(k.write(ends.a, seed: 40, count: 24, handles: [event], thread: 1))
    }
    let woken = k.call(TarwinCall.objectWait, ends.b, UInt64(readable), .max)
    k.world.whileParked = nil
    guard k.ok(woken), written, UInt32(truncatingIfNeeded: woken.first) & readable != 0,
      k.world.parks == parks + 1, !k.world.stuck, k.info(event) == nil, k.handles == before - 1,
      let head = k.head(ends.b), head.bytes == 24, head.handles == 1
    else { return false }
    let first = k.read(ends.b)
    let moved = k.word(namesIn)
    guard k.delivered(first, seed: 40, count: 24, handles: 1), moved != 0,
      let arrived = k.info(moved), arrived.koid == sent.koid, arrived.rights == sent.rights,
      k.signals(moved, user0) == user0, k.handles == before, k.close([moved])
    else { return false }
    // A queue takes as many messages as it holds and no more; the refused
    // write is admitted once a message was read, and the messages come out
    // in the order and with the boundaries they went in with.
    var queued: UInt64 = 0
    while queued < 64, k.ok(k.write(ends.a, seed: UInt8(queued), count: queued + 1)) {
      queued += 1
    }
    guard queued == UInt64(k.world.channels.pointee.messages),
      k.refused(k.write(ends.a, seed: 0, count: 1), 24),
      k.signals(ends.a, writable) == 0,
      k.delivered(k.read(ends.b), seed: 0, count: 1),
      k.signals(ends.a, writable) == writable,
      k.ok(k.write(ends.a, seed: UInt8(queued), count: queued + 1))
    else { return false }
    for index in 1...queued where !k.delivered(k.read(ends.b), seed: UInt8(index), count: index + 1)
    {
      return false
    }
    return k.empty(ends.b) && k.signals(ends.b, readable) == 0 && k.close([ends.a, ends.b])
  case TarwinCall.channelRead:
    guard let ends = k.channel(), let event = k.event() else { return false }
    let before = k.handles
    guard k.ok(k.write(ends.a, seed: 7, count: 100, handles: [event])),
      k.ok(k.write(ends.a, seed: 70, count: 9))
    else { return false }
    // A buffer too small for the bytes, or with too little room for the
    // names, takes nothing: the call says how much the message needs and
    // the message, with its handle, is still at the head.
    let short = k.read(ends.b, capacity: 99)
    guard k.refused(short, 7), short.detail == 100, k.untouched,
      k.refused(k.read(ends.b, capacity: 256, names: 0), 7), k.untouched,
      k.handles == before - 1, let head = k.head(ends.b), head.bytes == 100, head.handles == 1
    else { return false }
    let whole = k.read(ends.b, capacity: 100, names: 1)
    let moved = k.word(namesIn)
    guard k.delivered(whole, seed: 7, count: 100, handles: 1), moved != 0,
      k.info(moved)?.kind == UInt64(TarwinKind.event), k.handles == before,
      k.delivered(k.read(ends.b), seed: 70, count: 9)
    else { return false }
    // An empty queue makes the reader wait rather than giving it anything.
    guard k.refused(k.read(ends.b), 24), k.untouched, k.signals(ends.b, readable) == 0 else {
      return false
    }
    // What was written before the writer's end closed is still read; after
    // it the reader is told the peer is gone.
    guard k.ok(k.write(ends.a, seed: 3, count: 12)), k.close([ends.a]),
      k.signals(ends.b, peerClosed) == peerClosed,
      k.delivered(k.read(ends.b), seed: 3, count: 12)
    else { return false }
    return k.refused(k.read(ends.b), 27) && k.untouched && k.close([ends.b, moved])
  case TarwinCall.channelPeek:
    // The size of the next message, as often as asked, and the message
    // stays.
    guard let ends = k.channel(), let event = k.event(), k.empty(ends.b),
      k.ok(k.write(ends.a, seed: 5, count: 7, handles: [event])),
      k.ok(k.write(ends.a, seed: 50, count: 33)),
      let first = k.head(ends.b), let again = k.head(ends.b)
    else { return false }
    let whole = k.read(ends.b)
    let moved = k.word(namesIn)
    return first.bytes == 7 && first.handles == 1 && again.bytes == 7 && again.handles == 1
      && k.delivered(whole, seed: 5, count: 7, handles: 1)
      && k.head(ends.b)?.bytes == 33 && k.head(ends.b)?.handles == 0
      && k.delivered(k.read(ends.b), seed: 50, count: 33) && k.empty(ends.b)
      && k.close([moved, ends.a, ends.b])
  default:
    return timeCallExecuted(k, number)
  }
}

private func channelCallRejected(_ k: Calls, _ number: UInt64) -> Bool? {
  let noName: UInt64 = 0x7fff_fff0
  let outside = k.userEnd
  switch number {
  case TarwinCall.channelCreate:
    // A call without arguments must refuse the handles it has no room for,
    // both of them: with room for one end only, no end is installed and no
    // channel is left behind.
    let names = k.exhaustHandles()
    guard names.count > 1 else { return false }
    let channels = k.world.channels.pointee.channelCount
    let full = k.handles
    let none = k.refused(k.call(TarwinCall.channelCreate), 33) && k.handles == full
    guard k.close([names[names.count - 1]]) else { return false }
    let one = k.refused(k.call(TarwinCall.channelCreate), 33) && k.handles == full - 1
    guard k.close(Array(names.dropLast())) else { return false }
    k.settle()
    return none && one && k.world.channels.pointee.channelCount == channels
  case TarwinCall.channelWrite:
    guard let ends = k.channel(), let event = k.event(), let kept = k.narrowed(event) else {
      return false
    }
    let readOnly = k.call(
      TarwinCall.handleDuplicate, ends.a, TarwinRights.read | TarwinRights.wait)
    let before = k.handles
    let bytes = k.user + messageOut
    let names = k.user + namesOut
    let write = TarwinCall.channelWrite
    k.setWord(namesOut, event)
    k.setWord(namesOut + 8, event)
    let unnamed = k.refused(k.call(write, noName, bytes, 8, names, 0), 2)
      && k.refused(k.call(write, event, bytes, 8, names, 0), 3)
      && k.ok(readOnly) && k.refused(k.call(write, readOnly.first, bytes, 8, names, 0), 4)
    let sized = k.refused(k.call(write, ends.a, bytes, 65537, names, 0), 6)
      && k.refused(k.call(write, ends.a, bytes, 8, names, 65), 6)
    let placed = k.refused(k.call(write, ends.a, outside, 8, names, 0), 1)
      && k.refused(k.call(write, ends.a, outside - 4, 8, names, 0), 1)
      && k.refused(k.call(write, ends.a, 0, 8, names, 0), 1)
      && k.refused(k.call(write, ends.a, bytes, 8, names + 4, 1), 1)
      && k.refused(k.call(write, ends.a, bytes, 8, outside, 1), 1)
      && k.refused(k.call(write, ends.a, bytes, 8, 0, 1), 1)
    // A handle list that names nothing, names a handle that may not be
    // transferred or names one handle twice moves no handle.
    let twice = k.call(write, ends.a, bytes, 8, names, 2)
    k.setWord(namesOut, noName)
    let missing = k.refused(k.call(write, ends.a, bytes, 8, names, 1), 2)
    k.setWord(namesOut, kept)
    let fixed = k.refused(k.call(write, ends.a, bytes, 8, names, 1), 4)
    return unnamed && sized && placed && twice.status != 0 && twice.status != .max && missing
      && fixed && k.empty(ends.b) && k.signals(ends.b, readable) == 0 && k.handles == before
      && k.info(event) != nil && k.info(kept) != nil
      && k.close([readOnly.first, kept, event, ends.a, ends.b])
  case TarwinCall.channelRead:
    guard let ends = k.channel(), let event = k.event(),
      k.ok(k.write(ends.a, seed: 11, count: 16))
    else { return false }
    let writeOnly = k.call(
      TarwinCall.handleDuplicate, ends.b, TarwinRights.write | TarwinRights.wait)
    let bytes = k.user + messageIn
    let names = k.user + namesIn
    let read = TarwinCall.channelRead
    // Fill the buffers with the marker `untouched` looks for; the event is
    // no channel, so this reads nothing.
    _ = k.read(event, capacity: 0, names: 0)
    let unnamed = k.refused(k.call(read, noName, bytes, 256, names, 4), 2)
      && k.refused(k.call(read, event, bytes, 256, names, 4), 3)
      && k.ok(writeOnly) && k.refused(k.call(read, writeOnly.first, bytes, 256, names, 4), 4)
    let placed = k.refused(k.call(read, ends.b, outside, 256, names, 4), 1)
      && k.refused(k.call(read, ends.b, outside - 8, 256, names, 4), 1)
      && k.refused(k.call(read, ends.b, 0, 256, names, 4), 1)
      && k.refused(k.call(read, ends.b, bytes, 256, names + 4, 4), 1)
      && k.refused(k.call(read, ends.b, bytes, 256, outside, 4), 1)
      && k.refused(k.call(read, ends.b, bytes, 256, 0, 4), 1)
      // The names would be written over the bytes.
      && k.refused(k.call(read, ends.b, bytes, 256, bytes + 64, 4), 1)
    // Every refusal left the buffers and the message as they were.
    return unnamed && placed && k.untouched && k.head(ends.b)?.bytes == 16
      && k.delivered(k.read(ends.b), seed: 11, count: 16)
      && k.close([writeOnly.first, event, ends.a, ends.b])
  case TarwinCall.channelPeek:
    guard let ends = k.channel(), let event = k.event(),
      k.ok(k.write(ends.a, seed: 21, count: 6))
    else { return false }
    let writeOnly = k.call(
      TarwinCall.handleDuplicate, ends.b, TarwinRights.write | TarwinRights.wait)
    let peek = TarwinCall.channelPeek
    return k.refused(k.call(peek, noName), 2) && k.refused(k.call(peek, event), 3)
      && k.ok(writeOnly) && k.refused(k.call(peek, writeOnly.first), 4)
      && k.delivered(k.read(ends.b), seed: 21, count: 6)
      && k.close([writeOnly.first, event, ends.a, ends.b])
  default:
    return timeCallRejected(k, number)
  }
}

// MARK: Time and clocks

// Each scenario has a kernel of its own, because it sets the kernel's UTC.
// The time service is the process the boot path gave the `Clock` resource.

private let detailsAt: UInt64 = 3072
private let nanosecondsInSecond: UInt64 = 1_000_000_000
/// A UTC to step to: some instant in 2027, in nanoseconds since 1970.
private let someUTC: UInt64 = 1_800_000_000 * nanosecondsInSecond

extension Calls {
  /// A handle to a kernel resource, as the boot path installs it in the
  /// service the resource belongs to.
  func grant(
    _ resource: UnsafePointer<ObjectHeader>?, rights: UInt64 = ResourceDirectory.maximumRights
  ) -> UInt64? {
    guard let resource else { return nil }
    return process.pointee.withTable(space: UnsafePointer(world.space), machine: machine) {
      table, _ in
      if case .installed(let name) = table.install(resource, rights: rights) { return name }
      return nil
    }
  }

  /// `Time.read`, or nil when the clock is unavailable or refused.
  func now(_ clock: UInt64, thread: Int = 0) -> UInt64? {
    let read = call(TarwinCall.timeRead, clock, thread: thread)
    return ok(read) ? read.first : nil
  }

  /// The counter runs on.
  func pass(_ ticks: UInt64) { world.clock &+= ticks }

  /// `Time.realtimeDetails` into the user block.
  func details() -> (offset: UInt64, synchronised: UInt64, lastSet: UInt64, bound: UInt64)? {
    for index in 0..<4 as Range<UInt64> { setWord(detailsAt + index * 8, 0x5a5a_5a5a_5a5a_5a5a) }
    guard ok(call(TarwinCall.timeRealtimeDetails, user + detailsAt)) else { return nil }
    return (word(detailsAt), word(detailsAt + 8), word(detailsAt + 16), word(detailsAt + 24))
  }

  /// The power path's side of a suspend: the clocks stop, the machine
  /// sleeps for `slept` nanoseconds while its counter does what it likes,
  /// and the clocks go on.
  func sleepSystem(for slept: UInt64) -> Bool {
    guard let power = world.powerResource?.pointee.koid,
      world.clocks.update(.suspend, authorizedBy: power, machine: machine)
    else { return false }
    let stopped = now(0) == nil && now(1) == nil && now(2) == nil
    world.clock &+= 12345
    return world.clocks.update(.resume(sleptNS: slept), authorizedBy: power, machine: machine)
      && stopped
  }
}

private func timeCallExecuted(_ shared: Calls, _ number: UInt64) -> Bool? {
  switch number {
  case TarwinCall.timeRead:
    return scene { k in
      guard let clock = k.grant(k.world.clockResource), let thread = k.thread(on: 0),
        let monotonic = k.now(0), let boot = k.now(1)
      else { return false }
      // Monotonic and Boottime follow the counter, and Monotonic is the
      // clock a sleep's deadline is on.
      k.pass(5000)
      guard k.now(0) == monotonic + 5000, k.now(1) == boot + 5000 else { return false }
      let deadline = monotonic + 9000
      guard k.ok(k.call(TarwinCall.threadSleep, deadline)), let woke = k.now(0), woke >= deadline
      else { return false }
      // Realtime is unavailable, never zero, until the time service set it;
      // then it runs with the counter.
      guard k.refused(k.call(TarwinCall.timeRead, 2), 23),
        k.ok(k.call(TarwinCall.clockStep, clock, someUTC, 0, 1)), k.now(2) == someUTC
      else { return false }
      k.pass(900)
      guard k.now(2) == someUTC + 900 else { return false }
      // Time asleep counts on Boottime and Realtime and not on Monotonic.
      guard let awake = k.now(0), let before = k.now(1), k.sleepSystem(for: 3_000_000),
        k.now(0) == awake, k.now(1) == before + 3_000_000,
        k.now(2) == someUTC + 900 + 3_000_000
      else { return false }
      // The CPU clocks are the scheduler's accounts of the caller.
      let process = k.process.pointee.koid
      guard k.now(3) == 0, k.now(4) == 0 else { return false }
      k.world.charges.append((process, 77))
      k.world.charges.append((thread.koid, 33))
      guard k.now(3) == 77, k.now(4) == 33, k.now(4, thread: 1) == 0 else { return false }
      k.world.charges.append((thread.koid, 5))
      return k.now(4) == 38 && k.now(3) == 77
    }
  case TarwinCall.timeResolution:
    // A counter of 24 MHz: no clock moves in steps larger than the
    // resolution it reports, and 24 ticks are one microsecond.
    return scene(frequency: 24_000_000) { k in
      var resolutions: [UInt64] = []
      for clock in 0...4 as ClosedRange<UInt64> {
        let asked = k.call(TarwinCall.timeResolution, clock)
        guard k.ok(asked), asked.first != 0 else { return false }
        resolutions.append(asked.first)
      }
      for clock in 0...1 as ClosedRange<UInt64> {
        guard let start = k.now(clock) else { return false }
        var last = start
        var moved = false
        for _ in 0..<24 {
          k.pass(1)
          guard let next = k.now(clock), next >= last, next - last <= resolutions[Int(clock)]
          else { return false }
          if next != last { moved = true }
          last = next
        }
        guard moved, last - start == 1000 else { return false }
      }
      return true
    }
  case TarwinCall.timeRealtimeDetails:
    return scene { k in
      guard let clock = k.grant(k.world.clockResource) else { return false }
      k.pass(4000)
      guard let set = k.now(0), k.ok(k.call(TarwinCall.clockStep, clock, someUTC, 250, 1)) else {
        return false
      }
      k.pass(6000)
      // The offset is what turns Monotonic into Realtime; the rest is what
      // the time service said of its source when it last set the clock.
      guard let told = k.details(), let monotonic = k.now(0), let utc = k.now(2),
        utc == someUTC + 6000, monotonic &+ told.offset == utc, told.synchronised & 0xff == 1,
        told.lastSet == set, told.bound == 250
      else { return false }
      // A time set by hand is not synchronised.
      k.pass(10)
      guard let later = k.now(0), k.ok(k.call(TarwinCall.clockStep, clock, someUTC, 7, 0)),
        let byHand = k.details()
      else { return false }
      return byHand.synchronised & 0xff == 0 && byHand.lastSet == later && byHand.bound == 7
        && later &+ byHand.offset == someUTC
    }
  case TarwinCall.clockStep:
    return scene { k in
      guard let clock = k.grant(k.world.clockResource), k.now(2) == nil, k.details() == nil,
        let monotonic = k.now(0)
      else { return false }
      guard k.ok(k.call(TarwinCall.clockStep, clock, someUTC, 0, 1)), k.now(2) == someUTC,
        k.world.clockChanges.count == 1, k.world.clockChanges[0] == someUTC
      else { return false }
      // UTC is set at once, backwards too; the timers are told each time
      // with the new UTC already published; Monotonic never moves for it.
      k.pass(40)
      let earlier = someUTC - 3600 * nanosecondsInSecond
      return k.ok(k.call(TarwinCall.clockStep, clock, earlier, 0, 1)) && k.now(2) == earlier
        && k.world.clockChanges.count == 2 && k.world.clockChanges[1] == earlier
        && k.now(0) == monotonic + 40
    }
  case TarwinCall.clockSlew:
    return scene { k in
      guard let clock = k.grant(k.world.clockResource),
        k.ok(k.call(TarwinCall.clockStep, clock, someUTC, 0, 0))
      else { return false }
      k.pass(100)
      // UTC gains the correction without a jump: nothing at the instant of
      // the call, all of it later, and never more.
      guard let before = k.now(2), k.ok(k.call(TarwinCall.clockSlew, clock, 1000, 5, 1)),
        k.now(2) == before
      else { return false }
      var last = before
      var elapsed: UInt64 = 0
      var gained: UInt64 = 0
      for _ in 0..<64 {
        k.pass(100_000)
        elapsed += 100_000
        guard let utc = k.now(2), utc > last, utc >= before + elapsed else { return false }
        let gain = utc - before - elapsed
        guard gain >= gained, gain <= 1000 else { return false }
        gained = gain
        last = utc
      }
      guard gained == 1000, let told = k.details(), told.synchronised & 0xff == 1, told.bound == 5
      else { return false }
      // A correction backwards slows UTC down and never turns it back.
      guard let fast = k.now(2), k.ok(k.call(TarwinCall.clockSlew, clock, UInt64(bitPattern: -1000), 5, 1))
      else { return false }
      last = fast
      elapsed = 0
      var lost: UInt64 = 0
      for _ in 0..<64 {
        k.pass(100_000)
        elapsed += 100_000
        guard let utc = k.now(2), utc > last, utc <= fast + elapsed else { return false }
        let loss = fast + elapsed - utc
        guard loss >= lost, loss <= 1000 else { return false }
        lost = loss
        last = utc
      }
      return lost == 1000 && k.world.clockChanges.count == 3
    }
  case TarwinCall.clockLeap:
    return scene { k in
      guard let clock = k.grant(k.world.clockResource),
        k.ok(k.call(TarwinCall.clockStep, clock, someUTC, 0, 1)), let boot = k.now(1)
      else { return false }
      let day: UInt64 = 86_400 * nanosecondsInSecond
      let start = boot + 2_000_000
      // An inserted second: UTC runs true until the smear starts, then
      // loses one second over the next 24 hours, with no step, and no more.
      guard k.ok(k.call(TarwinCall.clockLeap, clock, 0, start)) else { return false }
      k.pass(2_000_000)
      guard k.now(2) == someUTC + 2_000_000 else { return false }
      k.pass(day / 2)
      guard let half = k.now(2) else { return false }
      let halfLost = someUTC + 2_000_000 + day / 2 - half
      k.pass(day / 2)
      guard halfLost > 0, halfLost < nanosecondsInSecond,
        k.now(2) == someUTC + 2_000_000 + day - nanosecondsInSecond
      else { return false }
      k.pass(3600 * nanosecondsInSecond)
      guard let after = k.now(2),
        after == someUTC + 2_000_000 + day + 3600 * nanosecondsInSecond - nanosecondsInSecond,
        let again = k.now(1)
      else { return false }
      // A deleted second gains it back the same way.
      guard k.ok(k.call(TarwinCall.clockLeap, clock, 1, again)) else { return false }
      k.pass(day)
      return k.now(2) == after + day + nanosecondsInSecond
    }
  default:
    return diagnosticsCallExecuted(shared, number)
  }
}

private func timeCallRejected(_ shared: Calls, _ number: UInt64) -> Bool? {
  let noName: UInt64 = 0x7fff_fff0
  switch number {
  case TarwinCall.timeRead, TarwinCall.timeResolution:
    // There are five clocks; a selector is one of them and nothing wider.
    return scene { k in
      k.refused(k.call(number, 5), 1) && k.refused(k.call(number, .max), 1)
        && k.refused(k.call(number, 1 << 32), 1) && k.refused(k.call(number, 1 << 32 | 2), 1)
    }
  case TarwinCall.timeRealtimeDetails:
    return scene { k in
      guard let clock = k.grant(k.world.clockResource) else { return false }
      let call = TarwinCall.timeRealtimeDetails
      // While UTC is unset there is nothing to report, and nothing is
      // written.
      k.setWord(detailsAt, 0x1111)
      guard k.refused(k.call(call, k.user + detailsAt), 23), k.word(detailsAt) == 0x1111,
        k.ok(k.call(TarwinCall.clockStep, clock, someUTC, 0, 1))
      else { return false }
      // The record must lie in the caller's memory, all of it.
      let last = k.userEnd - 8
      let kept = k.word(last - k.user)
      return k.refused(k.call(call, 0), 1) && k.refused(k.call(call, k.userEnd), 1)
        && k.refused(k.call(call, k.userEnd - 8), 1) && k.refused(k.call(call, k.user - 8), 1)
        && k.refused(k.call(call, .max - 7), 1) && k.word(last - k.user) == kept
        && k.word(detailsAt) == 0x1111 && k.details() != nil
    }
  case TarwinCall.clockStep, TarwinCall.clockSlew, TarwinCall.clockLeap:
    return scene { k in
      // Only the registered Clock resource, held with Inspect, sets the
      // clock: no other object, no other resource, and not its bare name.
      guard let clock = k.grant(k.world.clockResource),
        let power = k.grant(k.world.powerResource),
        let blind = k.grant(k.world.clockResource, rights: TarwinRights.transfer),
        let event = k.event()
      else { return false }
      let leap = number == TarwinCall.clockLeap
      // What a valid call would carry besides the handle.
      func attempt(_ name: UInt64, _ second: UInt64? = nil, _ last: UInt64? = nil) -> CallResult {
        leap
          ? k.call(number, name, second ?? 0, last ?? (k.world.clock + 1_000_000))
          : k.call(
            number, name, second ?? (number == TarwinCall.clockStep ? someUTC : 1000), 0,
            last ?? 1)
      }
      func unauthorized() -> Bool {
        k.refused(attempt(noName), 2) && k.refused(attempt(event), 3)
          && k.refused(attempt(power), 4) && k.refused(attempt(blind), 4)
          && k.refused(attempt(k.world.clockResource!.pointee.koid), 2)
      }
      // The source of a time is by hand or trusted, a leap an insertion or
      // a deletion; nothing else, and nothing wider.
      func malformed() -> Bool {
        leap
          ? k.refused(attempt(clock, 2), 1) && k.refused(attempt(clock, 1 << 32), 1)
          : k.refused(attempt(clock, nil, 2), 1) && k.refused(attempt(clock, nil, 1 << 32), 1)
      }
      guard unauthorized(), malformed(), k.now(2) == nil, k.world.clockChanges.isEmpty else {
        return false
      }
      // There is no UTC to correct or to smear before it was set.
      if number != TarwinCall.clockStep {
        guard k.refused(attempt(clock), 23), k.now(2) == nil, k.world.clockChanges.isEmpty,
          k.ok(k.call(TarwinCall.clockStep, clock, someUTC, 9, 0))
        else { return false }
      } else {
        guard k.ok(attempt(clock)) else { return false }
      }
      k.pass(500)
      // With UTC running, every refusal leaves it, what is reported of its
      // source and the timers alone.
      guard let told = k.details(), unauthorized(), malformed() else { return false }
      if leap {
        // A smear starts now or later, and one at a time.
        guard let boot = k.now(1), k.refused(attempt(clock, 0, boot - 1), 23),
          k.refused(attempt(clock, 0, .max - 5), 23)
        else { return false }
      }
      guard k.now(2) == someUTC + 500, k.world.clockChanges.count == 1, let still = k.details(),
        still.offset == told.offset, still.synchronised == told.synchronised,
        still.lastSet == told.lastSet, still.bound == told.bound
      else { return false }
      if leap {
        guard let boot = k.now(1), k.ok(attempt(clock, 0, boot + 1000)),
          k.refused(attempt(clock, 1, boot + 2000), 23),
          k.refused(attempt(clock, 0, boot + 86_400 * nanosecondsInSecond), 23)
        else { return false }
        k.pass(1000)
        guard k.now(2) == someUTC + 1500 else { return false }
      }
      return true
    }
  default:
    return diagnosticsCallRejected(shared, number)
  }
}

// MARK: Diagnostics calls

/// Where the diagnostics scenarios place their fields in user memory: the
/// high end of the user block, past every thread region these scenarios
/// have. Subsystem at +0, category at +64, name at +128, arguments or the
/// message at +256.
private let diagnosticsAt: UInt64 = 192 * 1024

/// The bytes of a copied-out log record field.
private func field(_ scratch: UnsafeRawBufferPointer, _ range: Range<Int>) -> [UInt8] {
  guard range.lowerBound >= 0, range.upperBound <= scratch.count else { return [] }
  return Array(scratch[range])
}

/// One slot copied out of a trace ring, parsed: the kernel's attribution,
/// the record's counts and scalars, and the payload after them.
private func traceSlot(_ slot: UnsafeRawBufferPointer) -> (
  process: UInt64, thread: UInt64, kind: UInt64, categoryCount: Int, nameCount: Int,
  phase: UInt64, argsCount: Int, monotonic: UInt64, value: UInt64, payload: [UInt8]
)? {
  guard slot.count >= UserTraceRingLayout.slotBytes else { return nil }
  let record = UserTraceRingLayout.attributionBytes
  let first = UInt64(littleEndian: slot.load(fromByteOffset: record, as: UInt64.self))
  guard first & 0xff == 1 else { return nil }
  let category = Int((first >> 24) & 0xff)
  let name = Int((first >> 32) & 0xff)
  let args = Int((first >> 48) & 0xffff)
  let start = record + UserTraceRingLayout.payloadOffset
  guard start + category + name + args <= slot.count else { return nil }
  return (
    process: UInt64(littleEndian: slot.load(fromByteOffset: 0, as: UInt64.self)),
    thread: UInt64(littleEndian: slot.load(fromByteOffset: 8, as: UInt64.self)),
    kind: (first >> 8) & 0xff,
    categoryCount: category, nameCount: name,
    phase: (first >> 40) & 0xff, argsCount: args,
    monotonic: UInt64(littleEndian: slot.load(fromByteOffset: record + 8, as: UInt64.self)),
    value: UInt64(littleEndian: slot.load(fromByteOffset: record + 16, as: UInt64.self)),
    payload: Array(slot[start..<start + category + name + args])
  )
}

/// The payload of a trace event is exactly `segments` end to end.
private func payloadIs(_ payload: [UInt8], _ segments: [[UInt8]]) -> Bool {
  var at = 0
  for segment in segments {
    guard at + segment.count <= payload.count else { return false }
    for (index, byte) in segment.enumerated() where payload[at + index] != byte { return false }
    at += segment.count
  }
  return at == payload.count
}

private func diagnosticsCallExecuted(_ shared: Calls, _ number: UInt64) -> Bool? {
  let at = diagnosticsAt
  switch number {
  case TarwinCall.logWrite:
    // The record the kernel stamps — the level, the Monotonic time and the
    // calling process and thread, none of which the caller chooses — read
    // back through the logger's own reader. Empty fields and the longest
    // ones are records too. A full ring drops its oldest records, never
    // the newest, and a reader that said it was about to sleep is woken by
    // a record published after.
    return scene { k in
      guard let made = k.thread(on: 0),
        let reader = UserLogReader(mapping: k.world.logMapping), reader.rings == 1
      else { return false }
      let scratch = UnsafeMutableRawBufferPointer.allocate(
        byteCount: UserLogLayout.maximumRecordBytes, alignment: 8)
      defer { scratch.deallocate() }
      let subsystem = k.placed(Array("com.tessera.test".utf8), at: at)
      let category = k.placed(Array("boot".utf8), at: at + 64)
      let message = k.placed(Array("the machine is up".utf8), at: at + 256)
      let stamp = k.world.clock
      guard k.ok(k.log(3, subsystem: subsystem, category: category, message: message))
      else { return false }
      var position: UInt64 = 0
      let raw = UnsafeRawBufferPointer(scratch)
      guard let first = reader.next(ring: 0, position: &position, into: scratch),
        first.level == 3, first.sequence == 0, first.monotonicNanos == stamp,
        first.process == k.koid, first.thread == made.koid,
        field(raw, first.subsystem) == Array("com.tessera.test".utf8),
        field(raw, first.category) == Array("boot".utf8),
        field(raw, first.message) == Array("the machine is up".utf8),
        reader.next(ring: 0, position: &position, into: scratch) == nil
      else { return false }
      // Empty fields, and the longest ones.
      let longSubsystem = k.placed([UInt8](repeating: 97, count: 64), at: at)
      let longCategory = k.placed([UInt8](repeating: 98, count: 64), at: at + 64)
      let longMessage = k.placed([UInt8](repeating: 99, count: 4096), at: at + 256)
      guard k.ok(k.log(0, subsystem: (k.user + at, 0), category: (k.user + at, 0), message: (k.user + at, 0))),
        k.ok(k.log(6, subsystem: longSubsystem, category: longCategory, message: longMessage)),
        let empty = reader.next(ring: 0, position: &position, into: scratch),
        empty.level == 0, empty.subsystem.isEmpty, empty.category.isEmpty, empty.message.isEmpty,
        let full = reader.next(ring: 0, position: &position, into: scratch),
        full.level == 6, full.monotonicNanos == stamp,
        field(raw, full.subsystem) == [UInt8](repeating: 97, count: 64),
        field(raw, full.category) == [UInt8](repeating: 98, count: 64),
        field(raw, full.message) == [UInt8](repeating: 99, count: 4096)
      else { return false }
      // A reader that said it was about to sleep is woken by the record
      // published after; one that did not is not.
      let wakes = k.world.logWakes
      guard k.ok(k.log(1, subsystem: (k.user + at, 0), category: (k.user + at, 0), message: message)),
        k.world.logWakes == wakes
      else { return false }
      reader.announceWaiting()
      guard k.ok(k.log(1, subsystem: (k.user + at, 0), category: (k.user + at, 0), message: message)),
        k.world.logWakes == wakes + 1
      else { return false }
      // A full ring drops its oldest records and never the newest: write
      // past the capacity and the records that remain are the latest ones,
      // in order, ending with the last write.
      var writes: UInt64 = 5
      while writes < 705 {
        guard k.ok(k.log(2, subsystem: (k.user + at, 0), category: (k.user + at, 0), message: message)) else {
          return false
        }
        writes &+= 1
      }
      var scan: UInt64 = 0
      var seen: UInt64 = 0
      var firstSequence: UInt64 = 0
      var lastSequence: UInt64 = 0
      while let record = reader.next(ring: 0, position: &scan, into: scratch) {
        if seen == 0 { firstSequence = record.sequence }
        guard record.sequence == firstSequence &+ seen else { return false }
        lastSequence = record.sequence
        seen &+= 1
      }
      return seen > 0 && firstSequence > 0 && lastSequence == writes - 1
    }
  case TarwinCall.traceEnabled:
    // A category is enabled while the service records it and the calling
    // process holds tessera.trace, and not otherwise; an empty name is no
    // category and costs the trap alone.
    return scene { k in
      let cat = k.placed(Array("io".utf8), at: at)
      let off = k.call(number, cat.address, cat.count)
      guard k.ok(off), off.first == 0 else { return false }
      k.record(Array("io".utf8))
      let on = k.call(number, cat.address, cat.count)
      guard k.ok(on), on.first == 1 else { return false }
      k.world.traceEntitled = false
      let blind = k.call(number, cat.address, cat.count)
      k.world.traceEntitled = true
      guard k.ok(blind), blind.first == 0 else { return false }
      k.record(Array("io".utf8), false)
      let again = k.call(number, cat.address, cat.count)
      let empty = k.call(number, cat.address, 0)
      return k.ok(again) && again.first == 0 && k.ok(empty) && empty.first == 0
    }
  case TarwinCall.traceBegin, TarwinCall.traceInstant:
    // An event of a recorded category lies in the ring whole: the kernel's
    // attribution of it, its Monotonic stamp, its kind and every byte of
    // its fields. One of a category nobody records, or one the process may
    // not write, costs the copies and writes nothing; one without a name
    // is counted lost. A reader that said it was about to sleep is woken.
    return scene { k in
      guard let made = k.thread(on: 0),
        let reader = UserTraceReader(mapping: k.world.traceMapping), reader.rings == 1
      else { return false }
      let slot = UnsafeMutableRawBufferPointer.allocate(
        byteCount: UserTraceRingLayout.slotBytes, alignment: 8)
      defer { slot.deallocate() }
      let raw = UnsafeRawBufferPointer(slot)
      let categoryText = Array("io".utf8)
      let cat = k.placed(categoryText, at: at)
      let name = k.placed(Array("read".utf8), at: at + 128)
      let args = k.placed([1, 2, 3, 4], at: at + 256)
      k.record(categoryText)
      let kind: UInt64 = number == TarwinCall.traceBegin ? 1 : 3
      let stamp = k.world.clock
      guard k.ok(k.wide(number, [cat.address, cat.count, name.address, name.count, args.address, args.count])),
        reader.take(ring: 0, into: slot),
        let event = traceSlot(raw)
      else { return false }
      guard event.process == k.koid, event.thread == made.koid, event.kind == kind,
        event.monotonic == stamp, event.categoryCount == categoryText.count,
        event.nameCount == 4, event.argsCount == 4,
        payloadIs(event.payload, [categoryText, Array("read".utf8), [1, 2, 3, 4]]),
        !reader.take(ring: 0, into: slot)
      else { return false }
      // A category nobody records, and one the process may not write.
      let unrecorded = k.placed(Array("off".utf8), at: at + 64)
      guard k.ok(k.wide(number, [unrecorded.address, unrecorded.count, name.address, name.count, args.address, args.count])),
        !reader.take(ring: 0, into: slot)
      else { return false }
      k.world.traceEntitled = false
      let blind = k.wide(number, [cat.address, cat.count, name.address, name.count, args.address, args.count])
      k.world.traceEntitled = true
      guard k.ok(blind), !reader.take(ring: 0, into: slot) else { return false }
      // An event without a name is counted lost, not written.
      let lost = reader.lost(ofRing: 0)
      guard k.ok(k.wide(number, [cat.address, cat.count, name.address, 0, args.address, args.count])),
        reader.lost(ofRing: 0) == lost + 1, !reader.take(ring: 0, into: slot)
      else { return false }
      // A reader that said it was about to sleep is woken by the event
      // published after.
      let wakes = k.world.traceWakes
      guard k.ok(k.wide(number, [cat.address, cat.count, name.address, name.count, args.address, args.count])),
        k.world.traceWakes == wakes
      else { return false }
      reader.announceWaiting()
      guard k.ok(k.wide(number, [cat.address, cat.count, name.address, name.count, args.address, args.count])),
        k.world.traceWakes == wakes + 1, reader.take(ring: 0, into: slot)
      else { return false }
      return true
    }
  case TarwinCall.traceEnd:
    // The end of a span names its category and nothing more.
    return scene { k in
      guard let reader = UserTraceReader(mapping: k.world.traceMapping) else { return false }
      let slot = UnsafeMutableRawBufferPointer.allocate(
        byteCount: UserTraceRingLayout.slotBytes, alignment: 8)
      defer { slot.deallocate() }
      let raw = UnsafeRawBufferPointer(slot)
      let categoryText = Array("io".utf8)
      let cat = k.placed(categoryText, at: at)
      k.record(categoryText)
      guard k.ok(k.call(number, cat.address, cat.count)),
        reader.take(ring: 0, into: slot), let event = traceSlot(raw),
        event.kind == 2, event.categoryCount == categoryText.count, event.nameCount == 0,
        event.argsCount == 0, event.payload == categoryText,
        !reader.take(ring: 0, into: slot)
      else { return false }
      let unrecorded = k.placed(Array("off".utf8), at: at + 64)
      return k.ok(k.call(number, unrecorded.address, unrecorded.count))
        && !reader.take(ring: 0, into: slot)
    }
  case TarwinCall.traceCounter:
    // A counter carries its value as the caller gave it, sign and all.
    return scene { k in
      guard let reader = UserTraceReader(mapping: k.world.traceMapping) else { return false }
      let slot = UnsafeMutableRawBufferPointer.allocate(
        byteCount: UserTraceRingLayout.slotBytes, alignment: 8)
      defer { slot.deallocate() }
      let raw = UnsafeRawBufferPointer(slot)
      let categoryText = Array("io".utf8)
      let cat = k.placed(categoryText, at: at)
      let name = k.placed(Array("depth".utf8), at: at + 128)
      k.record(categoryText)
      let value = UInt64(bitPattern: -7)
      guard k.ok(k.wide(number, [cat.address, cat.count, name.address, name.count, value])),
        reader.take(ring: 0, into: slot), let event = traceSlot(raw),
        event.kind == 4, event.value == value, event.nameCount == 5, event.argsCount == 0,
        payloadIs(event.payload, [categoryText, Array("depth".utf8)])
      else { return false }
      return true
    }
  case TarwinCall.traceFlow:
    // A flow carries its identifier and each of the three phases.
    return scene { k in
      guard let reader = UserTraceReader(mapping: k.world.traceMapping) else { return false }
      let slot = UnsafeMutableRawBufferPointer.allocate(
        byteCount: UserTraceRingLayout.slotBytes, alignment: 8)
      defer { slot.deallocate() }
      let raw = UnsafeRawBufferPointer(slot)
      let categoryText = Array("io".utf8)
      let cat = k.placed(categoryText, at: at)
      let name = k.placed(Array("request".utf8), at: at + 128)
      k.record(categoryText)
      var phase: UInt64 = 0
      while phase <= 2 {
        guard k.ok(k.wide(number, [cat.address, cat.count, name.address, name.count, 0xfeed, phase])),
          reader.take(ring: 0, into: slot), let event = traceSlot(raw),
          event.kind == 5, event.value == 0xfeed, event.phase == phase,
          payloadIs(event.payload, [categoryText, Array("request".utf8)])
        else { return false }
        phase &+= 1
      }
      return !reader.take(ring: 0, into: slot)
    }
  default:
    return nil
  }
}

private func diagnosticsCallRejected(_ shared: Calls, _ number: UInt64) -> Bool? {
  let at = diagnosticsAt
  switch number {
  case TarwinCall.logWrite:
    // A level there is none of, a field longer than its cap and a buffer
    // outside the process are refused and write nothing.
    return scene { k in
      guard let reader = UserLogReader(mapping: k.world.logMapping) else { return false }
      let scratch = UnsafeMutableRawBufferPointer.allocate(
        byteCount: UserLogLayout.maximumRecordBytes, alignment: 8)
      defer { scratch.deallocate() }
      let subsystem = k.placed(Array("sub".utf8), at: at)
      let category = k.placed(Array("cat".utf8), at: at + 64)
      let message = k.placed(Array("hello".utf8), at: at + 256)
      var position: UInt64 = 0
      guard k.refused(k.log(7, subsystem: subsystem, category: category, message: message), 1),
        k.refused(k.log(1 << 32 | 1, subsystem: subsystem, category: category, message: message), 1),
        k.refused(k.log(1, subsystem: (subsystem.address, 65), category: category, message: message), 1),
        k.refused(k.log(1, subsystem: subsystem, category: (category.address, 65), message: message), 1),
        k.refused(k.log(1, subsystem: subsystem, category: category, message: (message.address, 4097)), 1),
        k.refused(k.log(1, subsystem: (k.userEnd, 1), category: category, message: message), 1),
        k.refused(k.log(1, subsystem: (k.userEnd - 2, 4), category: category, message: message), 1),
        k.refused(k.log(1, subsystem: subsystem, category: category, message: (0, 1)), 1)
      else { return false }
      return reader.next(ring: 0, position: &position, into: scratch) == nil
    }
  case TarwinCall.traceEnabled, TarwinCall.traceEnd:
    // A category longer than its cap or outside the process is refused.
    return scene { k in
      let cat = k.placed(Array("io".utf8), at: at)
      return k.refused(k.call(number, cat.address, 65), 1)
        && k.refused(k.call(number, k.userEnd, 4), 1)
        && k.refused(k.call(number, k.userEnd - 1, 4), 1)
        && k.refused(k.call(number, 0, 4), 1)
    }
  case TarwinCall.traceBegin, TarwinCall.traceInstant:
    // A name or a payload longer than its cap, and any field outside the
    // process, is refused.
    return scene { k in
      let cat = k.placed(Array("io".utf8), at: at)
      let name = k.placed(Array("read".utf8), at: at + 128)
      let args = k.placed([1, 2], at: at + 256)
      return k.refused(k.wide(number, [cat.address, cat.count, name.address, 129, args.address, 2]), 1)
        && k.refused(k.wide(number, [cat.address, cat.count, name.address, name.count, args.address, 4097]), 1)
        && k.refused(k.wide(number, [cat.address, cat.count, k.userEnd, 4, args.address, 2]), 1)
        && k.refused(k.wide(number, [cat.address, cat.count, name.address, name.count, k.userEnd - 1, 2]), 1)
        && k.refused(k.wide(number, [k.userEnd, 2, name.address, name.count, args.address, 2]), 1)
    }
  case TarwinCall.traceCounter:
    return scene { k in
      let cat = k.placed(Array("io".utf8), at: at)
      let name = k.placed(Array("depth".utf8), at: at + 128)
      return k.refused(k.wide(number, [cat.address, cat.count, name.address, 129, 7]), 1)
        && k.refused(k.wide(number, [cat.address, 65, name.address, name.count, 7]), 1)
        && k.refused(k.wide(number, [cat.address, cat.count, k.userEnd - 2, 5, 7]), 1)
    }
  case TarwinCall.traceFlow:
    // A phase there is none of is refused, as is one wider than its field.
    return scene { k in
      let cat = k.placed(Array("io".utf8), at: at)
      let name = k.placed(Array("request".utf8), at: at + 128)
      return k.refused(k.wide(number, [cat.address, cat.count, name.address, name.count, 1, 3]), 1)
        && k.refused(k.wide(number, [cat.address, cat.count, name.address, name.count, 1, 1 << 32]), 1)
        && k.refused(k.wide(number, [cat.address, cat.count, name.address, name.count, 1, 1 << 32 | 2]), 1)
        && k.refused(k.wide(number, [cat.address, cat.count, name.address, 129, 1, 0]), 1)
    }
  default:
    return nil
  }
}

// MARK: The cases

private func callRow(
  _ capture: inout Capture, _ number: UInt64, _ symbol: StaticString, _ outcome: StaticString
) {
  capture.text("call\t")
  capture.decimal(number)
  capture.byte(9)
  capture.text(symbol)
  capture.byte(9)
  capture.text(outcome)
  capture.byte(10)
}

private func systemCalls(_ context: inout CaseContext, valid: Bool) {
  guard let world = CallWorld(), let process = world.process else {
    context.fail("the call kernel's object space, job tree and process were composed")
    return
  }
  let k = Calls(world: world, process: process)
  let composition = k.composition(0)
  context.capture.text("tarwin-syscall-coverage\tv1\t26.11.1\n")
  context.capture.row("collection", context.collection)
  context.capture.row("key", context.key)
  context.capture.row("arch", context.architecture)
  context.capture.row("build", context.build)
  var healthy = true
  var composed: UInt64 = 0
  var reached: UInt64 = 0
  var tableHeld = true
  var leaked = false
  for entry in guestCallTable {
    if !TarwinCall.isAssigned(entry.number) { tableHeld = false }
    let outcome: StaticString
    if composition.argumentCount(for: entry.number) == nil {
      // The dispatcher's own answer for a call nothing serves.
      let answer = k.call(entry.number)
      if !k.refused(answer, 10) { tableHeld = false }
      healthy = false
      outcome = "not-composed"
    } else {
      composed &+= 1
      let handlesBefore = k.handles
      let held = valid ? validExecuted(k, entry.number) : invalidRejected(k, entry.number)
      if k.handles != handlesBefore { leaked = true }
      k.settle()
      switch held {
      case .some(true):
        reached &+= 1
        outcome = valid ? "valid-executed" : "invalid-rejected"
      case .some(false):
        healthy = false
        outcome = valid ? "valid-failed" : "invalid-accepted"
      case .none:
        healthy = false
        outcome = "no-scenario"
      }
    }
    callRow(&context.capture, entry.number, entry.symbol, outcome)
  }
  context.capture.text("end\ttarwin-syscall-coverage\n")
  context.capture.note("calls of the train", UInt64(guestCallTable.count))
  context.capture.note("calls the image composes", composed)
  context.capture.note("calls that reached their outcome", reached)
  context.expect(tableHeld, "every call nothing serves is assigned and answered NotSupported")
  context.expect(composed == reached, "every composed call reached its outcome")
  context.expect(!leaked, "no call left a handle behind")

  // The entry rules every call shares (§10.1, §10.2).
  var unassigned: UInt64 = 136
  while TarwinCall.isAssigned(unassigned) { unassigned &+= 1 }
  context.expect(
    k.refused(k.call(unassigned), 10) && k.refused(k.call(0), 10)
      && k.refused(k.call(.max), 10),
    "a number outside the table is answered NotSupported")
  var originRefused = false
  if case .terminateBadOrigin = k.dispatch(
    TarwinCall.eventCreate, CallRegisters(), savedPC: libraryCode.upperBound &+ 64)
  {
    originRefused = true
  }
  context.expect(
    originRefused && k.handles == 0,
    "a call from outside the system library terminates the caller and runs nothing")

  // Everything the calls made is gone again.
  k.settle()
  k.settle()
  context.expect(
    k.handles == 0 && world.space.pointee.eventCount == 0,
    "the handle table and the event pool are empty after the calls")
  context.expect(
    world.ports.pointee.portCount == 0 && world.timers.pointee.timerCount == 0
      && world.observers.pointee.observedCount == 0 && world.channels.pointee.channelCount == 0
      && world.channels.pointee.pendingCount == 0,
    "no port, timer, signal observer or channel outlives the calls")
  world.release()
  if !healthy { context.markFailed() }
}

func systemCallCases() -> [GuestCase] {
  [
    GuestCase("syscall.valid-index") { context in systemCalls(&context, valid: true) },
    GuestCase("syscall.invalid-index") { context in systemCalls(&context, valid: false) },
  ]
}
