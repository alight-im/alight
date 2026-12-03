// Kernel half of the LibTessera target probe. It holds the storage of the
// kernel's object space (`KernelObjectSpace`: read epoch, event pool, wait
// tables) and one process whose handle table holds one object, and answers
// the process's system calls through the kernel's own trap decoders,
// `dispatchCall`, call providers (handles, events, object waits, object
// properties, wait-on-address, log, time, system information) and call
// context (`TarwinCallKernel`). Nothing here knows which calls the process
// makes.
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall

@_extern(c, "probe_finish") func finishStub(_ line: UnsafePointer<UInt8>, _ failed: UInt64)
func finish(_ line: UnsafePointer<UInt8>, _ failed: UInt64) -> Never {
  finishStub(line, failed)
  while true {}
}
@_extern(c, "probe_user_load8") func userLoad8(_ address: UInt64, _ out: UnsafeMutablePointer<UInt8>) -> UInt64
@_extern(c, "probe_user_store8") func userStore8(_ address: UInt64, _ value: UInt64) -> UInt64
@_extern(c, "probe_user_load64") func userLoad64(_ address: UInt64, _ out: UnsafeMutablePointer<UInt64>) -> UInt64
@_extern(c, "probe_user_store64") func userStore64(_ address: UInt64, _ value: UInt64) -> UInt64
@_extern(c, "probe_kernel_memory") func kernelMemory() -> UnsafeMutableRawPointer
/// Where the process image starts: its header holds LibTessera's code range
/// and the verdict word.
@_extern(c, "probe_image_base") func imageBase() -> UInt64
@_extern(c, "probe_range_begin") func rangeBegin() -> UInt64
@_extern(c, "probe_range_end") func rangeEnd() -> UInt64

/// The architecture's unprivileged accessors (Tarwin §10.3).
struct Unprivileged: UserCopyPrimitive {
  func loadUserByte(from address: UInt64) -> UInt8? {
    var byte: UInt8 = 0
    return userLoad8(address, &byte) == 0 ? byte : nil
  }
  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
    userStore8(address, UInt64(value)) == 0
  }
  func loadUserWord(from address: UInt64) -> UInt64? {
    var word: UInt64 = 0
    return userLoad64(address, &word) == 0 ? word : nil
  }
  func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool {
    userStore64(address, value) == 0
  }
}

/// What the kernel understood of the process's calls: checked at the end
/// against what the process says it asked for.
struct KernelState {
  var calls: UInt64 = 0
  var ticks: UInt64 = 0
  var logRecords = 0
  /// FNV-1a over the level, subsystem, category and message of every
  /// record, each text followed by its length.
  var logDigest = Script.digestSeed
  /// Signal-word changes handed to the observers' side.
  var publications = 0
  /// Objects of other packages whose last handle was closed, or that lost
  /// their last reference.
  var lastClosed = 0
  var destroyed = 0
  let object: UnsafeMutablePointer<ObjectHeader>
  let space: UnsafeMutablePointer<KernelObjectSpace>
  let process: UnsafeMutablePointer<ProcessCallState>
  let scratch: UnsafeMutableBufferPointer<UInt64>
  /// Where an `Object.info` record is put together before it is copied out.
  let record: UnsafeMutableRawBufferPointer
}

/// The probe's kernel memory is one zeroed region the boot code reserves.
/// The state record is at its start; everything else is carved behind it
/// once, at start, and reached through the state record.
enum Layout {
  static let bytes = 32768
  static let stateBytes = 1024
  static let cellCount = 8
  static let scratchWords = 16
  /// As many as the process holds at once, so a later event takes a slot
  /// only after the read epoch gave it back.
  static let eventCount = 2
  static let bucketCount = 4
  static let recordBytes = 16 + 64
  static var state: UnsafeMutablePointer<KernelState> {
    kernelMemory().assumingMemoryBound(to: KernelState.self)
  }
}

/// Take room for `count` values of `type` from the kernel memory.
func carve<T: ~Copyable>(_ cursor: inout Int, _ type: T.Type, _ count: Int)
  -> UnsafeMutableBufferPointer<T>
{
  let base = Int(bitPattern: kernelMemory())
  let mask = MemoryLayout<T>.alignment - 1
  let start = (base + cursor + mask) & ~mask
  cursor = start - base + MemoryLayout<T>.stride * count
  guard cursor <= Layout.bytes else { fail("LIBTESSERA-PROBE-FAILED kernel memory layout\n") }
  return UnsafeMutableBufferPointer(
    start: UnsafeMutableRawPointer(bitPattern: start)!.assumingMemoryBound(to: T.self), count: count)
}

/// A wait word of the process, reached only through the unprivileged
/// accessors. The probe's memory is identity mapped, so the address is the
/// physical one.
struct WaitWord: PinnedWaitWord {
  let address: UInt64
  let width: UInt32
  var physical: WaitAddress {
    WaitAddress(frame: address >> 12, offset: UInt32(truncatingIfNeeded: address & 4095))
  }
  func load() -> UInt64? {
    var value: UInt64 = 0
    for index in 0..<UInt64(width) {
      var byte: UInt8 = 0
      guard userLoad8(address + index, &byte) == 0 else { return nil }
      value |= UInt64(byte) << (index * 8)
    }
    return value
  }
}

/// The rest of the kernel as this probe has it: the architecture's
/// unprivileged accessors, an identity-mapped address space, one CPU, and a
/// scheduler with one thread and no timer, so nothing may ever be put to
/// sleep: a wait either completes at once or is refused.
struct ProbeMachine: CallMachine {
  var copy: Unprivileged { Unprivileged() }
  var userRange: Range<UInt64> { rangeBegin()..<rangeEnd() }
  var cpuSlot: Int { 0 }
  var threadSlot: Int { 0 }
  func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (WaitWord) -> R) -> R? {
    let word = WaitWord(address: address, width: width)
    guard word.load() != nil else { return nil }
    return body(word)
  }
  func critical<R>(_ body: () -> R) -> R { body() }
  /// The clock the process reads through `Time.read`: it moves only when
  /// read, so a deadline at or before the last reading has passed.
  func monotonic() -> UInt64 { Layout.state.pointee.ticks }
  /// No other thread exists to own a lock word.
  func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
  func schedule(_ event: AddressChange, deadline: UInt64) {
    fail("LIBTESSERA-PROBE-FAILED a wait would have slept\n")
  }
  func park(_ ticket: SleepTicket) -> WaitEnd {
    fail("LIBTESSERA-PROBE-FAILED a wait would have slept\n")
  }
  /// Version 1 of an object's record: its koid, the length of its
  /// diagnostic name, and the name.
  func objectInfo(
    _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
    bytesAvailable: UInt64
  ) -> ObjectInfoOutcome {
    guard version == 1 else { return .unsupported }
    let record = Layout.state.pointee.record
    guard bytesAvailable >= UInt64(record.count) else {
      return .bufferTooSmall(UInt64(record.count))
    }
    for index in record.indices { record[index] = 0 }
    record.storeBytes(of: object.pointee.koid.littleEndian, as: UInt64.self)
    let count = object.pointee.copyDiagnosticName(
      into: UnsafeMutableRawBufferPointer(rebasing: record[16...]))
    record.storeBytes(of: UInt64(count).littleEndian, toByteOffset: 8, as: UInt64.self)
    guard
      copyBytesToUser(
        to: address, from: UnsafeRawBufferPointer(record), range: userRange, primitive: copy)
    else { return .fault }
    return .written(UInt64(record.count))
  }
  func destroy(_ header: UnsafePointer<ObjectHeader>) { Layout.state.pointee.destroyed += 1 }
  func lastHandleClosed(koid: UInt64, kind: UInt32) { Layout.state.pointee.lastClosed += 1 }
  func invalidated(process: UInt64, name: UInt64) {}
  func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {
    Layout.state.pointee.publications += 1
  }
  // The probe's one process has one thread that never leaves the CPU, and
  // nothing in it ends a process: there is no thread to kick or to stop.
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
}

typealias ObjectContext = KernelCallContext<ProbeMachine>

/// The log, the clock and the system's description of itself.
struct ServiceContext: LogCallContext, TimeCallClock, SystemInfoContext {
  var userRange: Range<UInt64> { rangeBegin()..<rangeEnd() }
  mutating func readBytes(from address: UInt64, into destination: UnsafeMutableRawBufferPointer)
    -> Bool
  {
    copyBytesFromUser(from: address, into: destination, range: userRange, primitive: Unprivileged())
  }
  mutating func writeBytes(to address: UInt64, from source: UnsafeRawBufferPointer) -> Bool {
    copyBytesToUser(to: address, from: source, range: userRange, primitive: Unprivileged())
  }

  mutating func appendRecord(
    level: UInt32, subsystem: UnsafeRawBufferPointer, category: UnsafeRawBufferPointer,
    message: UnsafeRawBufferPointer
  ) {
    let state = Layout.state
    var digest = state.pointee.logDigest
    Script.mix(level: level, into: &digest)
    Script.mix(subsystem, into: &digest)
    Script.mix(category, into: &digest)
    Script.mix(message, into: &digest)
    state.pointee.logDigest = digest
    state.pointee.logRecords += 1
  }

  /// Monotonic and boot time advance by one tick per read; no other clock
  /// exists in this composition.
  func read(clock: UInt32) -> UInt64? {
    guard clock <= 1 else { return nil }
    Layout.state.pointee.ticks += Published.tick
    return Layout.state.pointee.ticks
  }

  mutating func copyInfo(topic: UInt32, version _: UInt32, into: UnsafeMutableRawBufferPointer) {
    for index in into.indices { into[index] = 0 }
    guard topic == 0, into.count >= 32 else { return }
    into.storeBytes(of: Published.osCalVer.littleEndian, toByteOffset: 0, as: UInt32.self)
    into.storeBytes(of: Published.libTesseraAbi.littleEndian, toByteOffset: 4, as: UInt32.self)
    into.storeBytes(of: Published.buildId.littleEndian, toByteOffset: 8, as: UInt64.self)
  }
}

/// The composition: each provider owns its own call numbers, and the one
/// adapter around them copies an argument block that did not fit in
/// registers through the unprivileged accessors.
typealias Router = CallProviderRouter
typealias Composition = UserCopyProvider<
  Router<
    HandleCalls<ObjectContext>,
    Router<
      EventCalls<ObjectContext>,
      Router<
        ObjectWaitCalls<ObjectContext>,
        Router<
          ObjectPropertyCalls<ObjectContext>,
          Router<
            WaitCalls<ObjectContext>,
            Router<
              LogCalls<ServiceContext>,
              Router<TimeCalls<ServiceContext>, SystemInfoCalls<ServiceContext>>
            >
          >
        >
      >
    >
  >, Unprivileged
>

func composition() -> Composition {
  let state = Layout.state
  let context = KernelCallContext(
    space: UnsafePointer(state.pointee.space), process: state.pointee.process,
    machine: ProbeMachine())
  return UserCopyProvider(
    domain: Router(
      first: HandleCalls(context: context),
      second: Router(
        first: EventCalls(context: context),
        second: Router(
          first: ObjectWaitCalls(context: context),
          second: Router(
            first: ObjectPropertyCalls(context: context),
            second: Router(
              first: WaitCalls(context: context),
              second: Router(
                first: LogCalls(context: ServiceContext()),
                second: Router(
                  first: TimeCalls(clock: ServiceContext()),
                  second: SystemInfoCalls(context: ServiceContext())))))))),
    primitive: Unprivileged(), userRange: rangeBegin()..<rangeEnd())
}

func fail(_ line: StaticString) -> Never { finish(line.utf8Start, 1) }

/// Build the kernel's object space and the process's handle table, and
/// return the process's first handle name.
@_cdecl("probe_kernel_start")
public func kernelStart() -> UInt64 {
  guard MemoryLayout<KernelState>.size <= Layout.stateBytes else {
    fail("LIBTESSERA-PROBE-FAILED kernel memory layout\n")
  }
  var cursor = Layout.stateBytes
  let koids = carve(&cursor, KoidSource.self, 1)
  koids.initializeElement(at: 0, to: KoidSource())

  // Object waits and address waits are separate key spaces, so separate
  // tables; one thread, so one sleeper slot in each.
  func waitTable() -> UnsafePointer<AddressQueue> {
    let buckets = carve(&cursor, AddressBucket.self, Layout.bucketCount)
    for index in buckets.indices { buckets.initializeElement(at: index, to: AddressBucket()) }
    let sleepers = carve(&cursor, AddressSleeper.self, 1)
    sleepers.initializeElement(at: 0, to: AddressSleeper())
    let queue = carve(&cursor, AddressQueue.self, 1)
    guard let table = AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096) else {
      fail("LIBTESSERA-PROBE-FAILED wait tables\n")
    }
    queue.initializeElement(at: 0, to: table)
    return UnsafePointer(queue.baseAddress!)
  }
  let objectWaits = waitTable()
  let addressWaits = waitTable()

  let readers = carve(&cursor, EpochReaderSlot.self, 1)
  readers.initializeElement(at: 0, to: EpochReaderSlot())
  let space = carve(&cursor, KernelObjectSpace.self, 1)
  guard
    let objects = KernelObjectSpace(
      koids: UnsafePointer(koids.baseAddress!), readers: readers, addressWaits: addressWaits,
      objectWaits: objectWaits,
      eventSlots: carve(&cursor, EventSlot.self, Layout.eventCount),
      eventHeaders: carve(&cursor, ObjectHeader.self, Layout.eventCount * 2),
      eventRecords: carve(&cursor, EventEndpoints.self, Layout.eventCount),
      eventIndex: carve(&cursor, Int.self, Layout.eventCount * 4),
      waitPins: carve(&cursor, WaitPin.self, 1), pinIndex: carve(&cursor, Int.self, 1))
  else { fail("LIBTESSERA-PROBE-FAILED object space\n") }
  space.initializeElement(at: 0, to: objects)

  // The job tree with its root, and the one process in it.
  let nodes = carve(&cursor, JobNode.self, 1)
  nodes.initializeElement(at: 0, to: JobNode())
  let members = carve(&cursor, JobMember.self, 1)
  members.initializeElement(at: 0, to: JobMember())
  let limits = JobLimits(
    processes: 1, threadsPerProcess: 1, handlesPerProcess: UInt32(Layout.cellCount),
    footprint: .max, cpuShare: 100, maxQos: 5, jetsamBand: 6, ioRank: 0, entitlements: 0,
    denials: 0, killOnClose: false)
  let tasks = carve(&cursor, KernelTaskSpace.self, 1)
  guard
    let taskSpace = KernelTaskSpace(
      space: UnsafePointer(space.baseAddress!), rootLimits: limits, jobNodes: nodes,
      jobMembers: members, jobSlots: carve(&cursor, JobSlot.self, 1),
      jobHeaders: carve(&cursor, ObjectHeader.self, 1), jobOfNode: carve(&cursor, Int.self, 1),
      processSlots: carve(&cursor, ProcessSlot.self, 1),
      processHeaders: carve(&cursor, ObjectHeader.self, 1),
      processStates: carve(&cursor, ProcessCallState.self, 1),
      processOfMember: carve(&cursor, Int.self, 1))
  else { fail("LIBTESSERA-PROBE-FAILED task space\n") }
  tasks.initializeElement(at: 0, to: taskSpace)
  space[0].bind(tasks: tasks.baseAddress!)
  let threads = carve(&cursor, ThreadSlot.self, 1)
  threads.initializeElement(at: 0, to: ThreadSlot())
  guard
    let process = tasks[0].createProcess(
      in: tasks[0].rootJob, threads: threads,
      cells: carve(&cursor, HandleCell.self, Layout.cellCount), salt: 7, machine: ProbeMachine())
  else { fail("LIBTESSERA-PROBE-FAILED process\n") }

  // Its first object, owned by another part of the kernel.
  let object = carve(&cursor, ObjectHeader.self, 1)
  guard
    let header = ObjectHeader(
      source: koids[0], ownerJob: process.pointee.job, kind: TarwinKind.node,
      maximumRights: TarwinRights.defaultCreated)
  else { fail("LIBTESSERA-PROBE-FAILED kernel objects\n") }
  object.initializeElement(at: 0, to: header)
  Layout.state.initialize(
    to: KernelState(
      object: object.baseAddress!, space: space.baseAddress!, process: process,
      scratch: carve(&cursor, UInt64.self, Layout.scratchWords),
      record: UnsafeMutableRawBufferPointer(carve(&cursor, UInt8.self, Layout.recordBytes))))

  let installed = process.pointee.withTable(
    space: UnsafePointer(space.baseAddress!), machine: ProbeMachine()
  ) { table, _ in
    table.install(UnsafePointer(object.baseAddress!), rights: TarwinRights.defaultCreated)
  }
  guard case .installed(let name) = installed else {
    fail("LIBTESSERA-PROBE-FAILED first handle\n")
  }
  return name
}

/// The verdict word the process left in its image header.
func processVerdict() -> UInt64 {
  var word: UInt64 = 0
  guard userLoad64(imageBase() + 24, &word) == 0 else {
    fail("LIBTESSERA-PROBE-FAILED image header unreadable\n")
  }
  return word
}

let userPassVerdict: UInt64 = 0x5441_5257_494e_4f4b

/// The process ended on a system-call instruction outside LibTessera
/// (`TARWIN-S0001`), the probe's planned last step. The verdict it left and
/// the kernel's own record of its calls must agree.
func processTerminatedForOrigin() -> Never {
  let state = Layout.state
  let verdict = processVerdict()
  // A failed check left its number; a pass left the pass word plus the
  // number of times LibTessera entered the kernel.
  guard verdict >= userPassVerdict else {
    let line: StaticString = "LIBTESSERA-PROBE-FAILED process check ??\n"
    let text = UnsafeMutableRawPointer(Layout.state.pointee.scratch.baseAddress!).assumingMemoryBound(
      to: UInt8.self)
    for index in 0...line.utf8CodeUnitCount { text[index] = line.utf8Start[index] }
    if verdict < 100 {
      text[line.utf8CodeUnitCount - 3] = 0x30 + UInt8(verdict / 10)
      text[line.utf8CodeUnitCount - 2] = 0x30 + UInt8(verdict % 10)
    }
    finish(text, 1)
  }
  // Every handle the process held is closed. The node, another part of the
  // kernel's object, lost its last handle once and was reported to its
  // owner; the kernel still holds it, so it was not destroyed.
  let handlesLeft = state.pointee.process.pointee.withTable(
    space: UnsafePointer(state.pointee.space), machine: ProbeMachine()
  ) { table, _ in table.count }
  guard state.pointee.lastClosed == 1, state.pointee.destroyed == 0,
    state.pointee.object.pointee.handleReferenceCount == 0, handlesLeft == 0
  else { fail("LIBTESSERA-PROBE-FAILED handles after the calls\n") }
  // The events' last references went with their handles, so every slot of
  // the pool comes back once the read epoch has turned; their signal words
  // changed on the way.
  let space = state.pointee.space
  var turns = 0
  while space.pointee.reclaimer.outstandingCount != 0, turns < 8 {
    space.pointee.reclaim(limit: Layout.eventCount)
    turns += 1
  }
  guard space.pointee.eventCount == 0, state.pointee.publications > 0 else {
    fail("LIBTESSERA-PROBE-FAILED event state after the calls\n")
  }
  // The process counted the calls LibTessera had to enter the kernel for;
  // the ones LibTessera answers itself must not have arrived here. The
  // last entry is the one that ended the process.
  guard state.pointee.calls == verdict - userPassVerdict + 1 else {
    fail("LIBTESSERA-PROBE-FAILED kernel entries differ\n")
  }
  // The log holds exactly the records the process wrote, byte for byte, and
  // the clock was read exactly as often as the process read it.
  guard state.pointee.logRecords == 2, state.pointee.logDigest == Script.expectedDigest()
  else { fail("LIBTESSERA-PROBE-FAILED log records differ\n") }
  guard state.pointee.ticks == Script.clockReads * Published.tick else {
    fail("LIBTESSERA-PROBE-FAILED clock reads differ\n")
  }
  finish(passLine.utf8Start, 0)
}

let passLine: StaticString = "LIBTESSERA-PROBE-PASSED\n"

/// LibTessera's executable range, as the loader would record it (§10.1).
func libraryCode() -> Range<UInt64> {
  var begin: UInt64 = 0
  var end: UInt64 = 0
  guard userLoad64(imageBase() + 8, &begin) == 0, userLoad64(imageBase() + 16, &end) == 0,
    begin < end
  else { fail("LIBTESSERA-PROBE-FAILED image header\n") }
  return begin..<end
}

/// One synchronous trap from the process. Returns only to resume it.
@_cdecl("probe_trap")
public func trap(
  _ frame: UnsafeMutablePointer<UInt64>, _ cause: UInt64, _ status: UInt64, _ pc: UInt64
) {
  var provider = composition()
  let range = rangeBegin()..<rangeEnd()
  Layout.state.pointee.calls += 1
  #if arch(arm64)
    let gprs = UnsafeMutableBufferPointer(start: frame, count: 31)
    switch dispatchArm64EL0(
      esr: cause, spsr: status, elr: pc, gprs: gprs, libraryCode: libraryCode(),
      userRange: range, scratch: Layout.state.pointee.scratch, provider: &provider)
    {
    case .resumeEL0: return
    case .terminateBadOrigin: processTerminatedForOrigin()
    case .stopCaller: fail("LIBTESSERA-PROBE-FAILED unexpected process exit\n")
    case .otherSynchronousException: fail("LIBTESSERA-PROBE-FAILED process fault\n")
    case .invalidKernelFrame: fail("LIBTESSERA-PROBE-FAILED kernel frame\n")
    }
  #elseif arch(riscv64)
    let gprs = UnsafeMutableBufferPointer(start: frame, count: 32)
    switch dispatchRv64EL0(
      scause: cause, sstatus: status, sepc: pc, gprs: gprs, libraryCode: libraryCode(),
      userRange: range, scratch: Layout.state.pointee.scratch, provider: &provider)
    {
    case .resumeUser: return
    case .terminateBadOrigin: processTerminatedForOrigin()
    case .stopCaller: fail("LIBTESSERA-PROBE-FAILED unexpected process exit\n")
    case .otherSynchronousException: fail("LIBTESSERA-PROBE-FAILED process fault\n")
    case .invalidKernelFrame: fail("LIBTESSERA-PROBE-FAILED kernel frame\n")
    }
  #elseif arch(x86_64)
    let saved = UnsafeMutableRawPointer(frame).assumingMemoryBound(to: X64SyscallFrame.self)
    switch dispatchX64Syscall(
      frame: &saved.pointee, libraryCode: libraryCode(), userRange: range,
      scratch: Layout.state.pointee.scratch, provider: &provider)
    {
    case .resumeUser: return
    case .terminateBadOrigin: processTerminatedForOrigin()
    case .stopCaller: fail("LIBTESSERA-PROBE-FAILED unexpected process exit\n")
    }
  #endif
}
