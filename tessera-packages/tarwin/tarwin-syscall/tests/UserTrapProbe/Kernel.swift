// Kernel half of the user-trap probe. It owns the storage of the kernel's
// object space, one process's handle table holding one object and the kernel
// side of the namespace boundary, and answers the process's system calls
// through the package's own trap decoder, dispatcher, providers and kernel
// call context (`TarwinCallKernel`), composed the way a kernel composes them.
// Nothing here knows which calls the process will make.
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import TarwinSyscallExact
import TarwinUserCopy

@_extern(c, "probe_finish") func finishStub(_ line: UnsafePointer<UInt8>, _ failed: UInt64)
func finish(_ line: UnsafePointer<UInt8>, _ failed: UInt64) -> Never {
  finishStub(line, failed)
  while true {}
}
@_extern(c, "probe_kernel_memory") func kernelMemory() -> UnsafeMutableRawPointer
/// Where the process image starts: its header holds LibTessera's code range
/// and the verdict word.
@_extern(c, "probe_image_base") func imageBase() -> UInt64
/// The address range user mappings may occupy. It is wider than what the
/// process has mapped, and in this identity-mapped probe it even contains the
/// kernel's own pages, so only the unprivileged access itself stands between
/// a system-call argument and memory the process may not touch.
@_extern(c, "probe_range_begin") func rangeBegin() -> UInt64
@_extern(c, "probe_range_end") func rangeEnd() -> UInt64

/// The architecture's unprivileged accessors (Tarwin §10.3): the copy
/// routines of this target's `tarwin-arch-*` package, joined to the call
/// layer's boundary by `TarwinUserCopy`. The probe has no accessor of its own.
typealias Unprivileged = ArchUserCopy
func unprivileged() -> Unprivileged { ArchUserCopy(range: rangeBegin()..<rangeEnd()) }

/// A fault taken in privileged code at `programCounter`. The boot code asks
/// before it treats the fault as the kernel's own: the answer is the address
/// to resume at when the instruction is one of the copy routines' user
/// accesses, and zero for every other instruction.
@_cdecl("probe_copy_fixup")
public func copyFixup(_ programCounter: UInt64) -> UInt64 {
  ArchUserCopyFaults()?.fixup(for: programCounter) ?? 0
}

/// What the namespace boundary was last asked to forward to its service.
struct Forwarded {
  var count = 0
  var number: UInt64 = 0
  var words: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) =
    (0, 0, 0, 0, 0, 0, 0, 0, 0)
}

/// The probe's own record of what the call context told the rest of the
/// kernel, beside the pinned storage the context works on.
struct KernelState {
  var calls = 0
  /// Signal-word changes handed to the observers' side.
  var publications = 0
  /// Objects of other packages: last handle closed, last reference gone.
  var lastClosed = 0
  var destroyed = 0
  /// Handle names that stopped naming their object.
  var invalidated = 0
  var forwarded = Forwarded()
  var firstName: UInt64 = 0
  let object: UnsafeMutablePointer<ObjectHeader>
  let space: UnsafeMutablePointer<KernelObjectSpace>
  let process: UnsafeMutablePointer<ProcessCallState>
  let scratch: UnsafeMutableBufferPointer<UInt64>
}

/// The probe's kernel memory is one zeroed region the boot code reserves.
/// The state record is at its start; everything else is carved behind it
/// once, at start, and reached through the state record.
enum Layout {
  static let bytes = 32768
  static let stateBytes = 1024
  static let cellCount = 8
  static let scratchWords = 16
  /// More than the process makes at once, so a slot is reused only through
  /// the read epoch.
  static let eventCount = 2
  static let bucketCount = 4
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
  guard cursor <= Layout.bytes else { fail("USER-TRAP-PROBE-FAILED kernel memory layout\n") }
  return UnsafeMutableBufferPointer(
    start: UnsafeMutableRawPointer(bitPattern: start)!.assumingMemoryBound(to: T.self), count: count)
}

func callError(_ code: UInt32) -> CallResult { CallResult(status: syscallStatus(code, 1)) }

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
      guard let byte = unprivileged().loadUserByte(from: address + index) else { return nil }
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
  var copy: Unprivileged { unprivileged() }
  var userRange: Range<UInt64> { rangeBegin()..<rangeEnd() }
  var cpuSlot: Int { 0 }
  var threadSlot: Int { 0 }
  func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (WaitWord) -> R) -> R? {
    let word = WaitWord(address: address, width: width)
    guard word.load() != nil else { return nil }
    return body(word)
  }
  func critical<R>(_ body: () -> R) -> R { body() }
  /// Time stands at one tick: a deadline of 1 has passed, a later one has not.
  func monotonic() -> UInt64 { 1 }
  func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
  func schedule(_ event: AddressChange, deadline: UInt64) {
    fail("USER-TRAP-PROBE-FAILED a wait would have slept\n")
  }
  func park(_ ticket: SleepTicket) -> WaitEnd {
    fail("USER-TRAP-PROBE-FAILED a wait would have slept\n")
  }
  /// No object of this probe has an info record.
  func objectInfo(
    _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
    bytesAvailable: UInt64
  ) -> ObjectInfoOutcome { .unsupported }
  func destroy(_ header: UnsafePointer<ObjectHeader>) { Layout.state.pointee.destroyed += 1 }
  func lastHandleClosed(koid: UInt64, kind: UInt32) { Layout.state.pointee.lastClosed += 1 }
  func invalidated(process: UInt64, name: UInt64) { Layout.state.pointee.invalidated += 1 }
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

typealias ProcessContext = KernelCallContext<ProbeMachine>

/// The kernel side of the namespace boundary. It proves the handles, then
/// records what it would send to the Namespace service; there is no service.
struct NamespaceBoundary: NamespaceContext {
  mutating func preflight(handle: UInt64, kind: UInt64, need: UInt64, port: UInt64)
    -> NamespaceOutcome?
  {
    let state = Layout.state
    func prove(_ name: UInt64, _ kind: UInt32, _ need: UInt64) -> NamespaceOutcome? {
      state.pointee.process.pointee.withTable(
        space: UnsafePointer(state.pointee.space), machine: ProbeMachine()
      ) { table, retirement -> NamespaceOutcome? in
        switch table.reader.pinWithinEpoch(name, kind: kind, need: need) {
        case .invalidHandle: return .invalidHandle
        case .wrongType: return .wrongType
        case .accessDenied: return .accessDenied
        case .found(let grant):
          grant.drop { retirement.retire($0) }
          return nil
        }
      }
    }
    if kind != 0, let failure = prove(handle, UInt32(truncatingIfNeeded: kind), need) {
      return failure
    }
    if port != 0 { return prove(port, TarwinKind.port, TarwinRights.write) }
    return nil
  }
  mutating func forward(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> NamespaceOutcome {
    let state = Layout.state
    state.pointee.forwarded.count += 1
    state.pointee.forwarded.number = number
    withUnsafeMutableBytes(of: &state.pointee.forwarded.words) { bytes in
      let slots = bytes.bindMemory(to: UInt64.self)
      for index in slots.indices { slots[index] = index < words.count ? words[index] : 0 }
    }
    return .submitted
  }
  mutating func watch(node: UInt64, mask: UInt64) -> (NamespaceOutcome?, UInt64) {
    (.unsupported, 0)
  }
  mutating func watchRead(watch: UInt64, out: UInt64, outBytes: UInt64)
    -> (NamespaceOutcome?, UInt64)
  {
    (.unsupported, 0)
  }
  mutating func spanInRange(_ address: UInt64, _ count: UInt64) -> Bool {
    userBufferInRange(address, count, rangeBegin(), rangeEnd())
  }
}

/// The composition: each provider owns its own call numbers, and the one
/// adapter around them copies an argument block that did not fit in registers.
typealias Composition = UserCopyProvider<
  CallProviderRouter<
    HandleCalls<ProcessContext>,
    CallProviderRouter<
      EventCalls<ProcessContext>,
      CallProviderRouter<
        NamespaceCalls<NamespaceBoundary>,
        CallProviderRouter<ObjectWaitCalls<ProcessContext>, WaitCalls<ProcessContext>>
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
    domain: CallProviderRouter(
      first: HandleCalls(context: context),
      second: CallProviderRouter(
        first: EventCalls(context: context),
        second: CallProviderRouter(
          first: NamespaceCalls(context: NamespaceBoundary()),
          second: CallProviderRouter(
            first: ObjectWaitCalls(context: context), second: WaitCalls(context: context))))),
    primitive: unprivileged(), userRange: rangeBegin()..<rangeEnd())
}

func fail(_ line: StaticString) -> Never { finish(line.utf8Start, 1) }

/// Build the kernel's object space and the process's handle table, and
/// return the process's first handle name.
@_cdecl("probe_kernel_start")
public func kernelStart() -> UInt64 {
  guard MemoryLayout<KernelState>.size <= Layout.stateBytes else {
    fail("USER-TRAP-PROBE-FAILED kernel memory layout\n")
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
      fail("USER-TRAP-PROBE-FAILED wait tables\n")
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
  else { fail("USER-TRAP-PROBE-FAILED object space\n") }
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
  else { fail("USER-TRAP-PROBE-FAILED task space\n") }
  tasks.initializeElement(at: 0, to: taskSpace)
  space[0].bind(tasks: tasks.baseAddress!)
  let threads = carve(&cursor, ThreadSlot.self, 1)
  threads.initializeElement(at: 0, to: ThreadSlot())
  guard
    let process = tasks[0].createProcess(
      in: tasks[0].rootJob, threads: threads,
      cells: carve(&cursor, HandleCell.self, Layout.cellCount), salt: 7, machine: ProbeMachine())
  else { fail("USER-TRAP-PROBE-FAILED process\n") }

  // Tarwin §10.1: the process carries the range the loader recorded, and the
  // trap entry below reads it from the process, never from anywhere else.
  guard process.pointee.recordSystemCallRange(libraryCode()) else {
    fail("USER-TRAP-PROBE-FAILED system-call range\n")
  }

  // Its first object: a directory it may rename entries in.
  let nodeRights = TarwinRights.defaultCreated | TarwinRights.create | TarwinRights.delete
  let object = carve(&cursor, ObjectHeader.self, 1)
  guard
    let header = ObjectHeader(
      source: koids[0], ownerJob: process.pointee.job, kind: TarwinKind.node,
      maximumRights: nodeRights)
  else { fail("USER-TRAP-PROBE-FAILED kernel objects\n") }
  object.initializeElement(at: 0, to: header)
  Layout.state.initialize(
    to: KernelState(
      object: object.baseAddress!, space: space.baseAddress!, process: process,
      scratch: carve(&cursor, UInt64.self, Layout.scratchWords)))

  let installed = process.pointee.withTable(
    space: UnsafePointer(space.baseAddress!), machine: ProbeMachine()
  ) { table, _ in
    table.install(UnsafePointer(object.baseAddress!), rights: nodeRights)
  }
  guard case .installed(let name) = installed else {
    fail("USER-TRAP-PROBE-FAILED first handle\n")
  }
  Layout.state.pointee.firstName = name
  return name
}

/// The process ended on a system-call instruction outside LibTessera
/// (`TARWIN-S0001`). That is the probe's planned last step: the verdict the
/// process left behind and the kernel's own record must agree.
func processTerminatedForOrigin() -> Never {
  let state = Layout.state
  guard let verdict = unprivileged().loadUserWord(from: imageBase() + 24) else {
    fail("USER-TRAP-PROBE-FAILED verdict unreadable\n")
  }
  guard verdict == userPassVerdict else {
    // Name the process's failed check, in decimal, in the line.
    let line: StaticString = "USER-TRAP-PROBE-FAILED process check ??\n"
    let text = UnsafeMutableRawPointer(Layout.state.pointee.scratch.baseAddress!).assumingMemoryBound(
      to: UInt8.self)
    for index in 0...line.utf8CodeUnitCount { text[index] = line.utf8Start[index] }
    if verdict < 100 {
      text[line.utf8CodeUnitCount - 3] = 0x30 + UInt8(verdict / 10)
      text[line.utf8CodeUnitCount - 2] = 0x30 + UInt8(verdict % 10)
    }
    finish(text, 1)
  }
  // Every handle the process held is closed. The directory, another
  // package's object, lost its last handle once and was reported to its
  // owner; the kernel still holds it, so it was not destroyed.
  let handlesLeft = state.pointee.process.pointee.withTable(
    space: UnsafePointer(state.pointee.space), machine: ProbeMachine()
  ) { table, _ in table.count }
  guard state.pointee.lastClosed == 1, state.pointee.destroyed == 0,
    state.pointee.object.pointee.handleReferenceCount == 0, state.pointee.calls > 0,
    state.pointee.invalidated > 0, handlesLeft == 0
  else { fail("USER-TRAP-PROBE-FAILED kernel state after the calls\n") }
  // The events' last references went with their handles, so every slot of
  // the pool comes back once the read epoch has turned; their signal words
  // changed on the way (the process saw each change through Object.wait; a
  // refused Object.signal changes nothing).
  let space = state.pointee.space
  var turns = 0
  while space.pointee.reclaimer.outstandingCount != 0, turns < 8 {
    space.pointee.reclaim(limit: Layout.eventCount)
    turns += 1
  }
  guard space.pointee.eventCount == 0, state.pointee.publications > 0 else {
    fail("USER-TRAP-PROBE-FAILED event state after the calls\n")
  }
  // Exactly one Node.rename passed every check. Its nine arguments did not
  // fit in registers, so the last ones came through the argument block; the
  // ninth is the process's checksum of the others (see User.swift), which
  // holds only when every word arrived in its own position.
  let sent = state.pointee.forwarded
  let w = sent.words
  guard sent.count == 1, sent.number == TarwinCall.nodeRename,
    w.0 == state.pointee.firstName, w.3 == state.pointee.firstName, w.7 == 0,
    w.8 == renameChecksum(w.1, w.2, w.4, w.5, w.6)
  else { fail("USER-TRAP-PROBE-FAILED the argument block arrived wrong\n") }
  finish(passLine.utf8Start, 0)
}

/// The ninth argument the process gives Node.rename: a mix of the path
/// addresses, lengths and flags in which no two of them can be exchanged.
func renameChecksum(_ from: UInt64, _ fromBytes: UInt64, _ to: UInt64, _ toBytes: UInt64, _ flags: UInt64)
  -> UInt64
{
  var sum: UInt64 = 0x9e37_79b9_7f4a_7c15
  sum = (sum ^ from) &* 0x0000_0100_0000_01b3
  sum = (sum ^ fromBytes) &* 0x0000_0100_0000_01b3
  sum = (sum ^ to) &* 0x0000_0100_0000_01b3
  sum = (sum ^ toBytes) &* 0x0000_0100_0000_01b3
  sum = (sum ^ flags) &* 0x0000_0100_0000_01b3
  return sum
}

/// What the process writes at its image's verdict word after every check.
let userPassVerdict: UInt64 = 0x5441_5257_494e_4f4b

let passLine: StaticString = "USER-TRAP-PROBE-PASSED\n"

/// LibTessera's executable range, as the loader would record it (§10.1).
func libraryCode() -> Range<UInt64> {
  guard let begin = unprivileged().loadUserWord(from: imageBase() + 8),
    let end = unprivileged().loadUserWord(from: imageBase() + 16), begin < end
  else { fail("USER-TRAP-PROBE-FAILED image header\n") }
  return begin..<end
}

/// The trapping process's recorded LibTessera range (Tarwin §10.1), empty
/// when the process carries none, so no instruction passes the origin check.
func processLibraryCode() -> Range<UInt64> {
  Layout.state.pointee.process.pointee.systemCallRange ?? (0..<0)
}

/// One synchronous trap from the process. Returns only to resume it.
/// `cause`, `status` and `pc` are the architecture's exception registers.
@_cdecl("probe_trap")
public func trap(
  _ frame: UnsafeMutablePointer<UInt64>, _ cause: UInt64, _ status: UInt64, _ pc: UInt64
) {
  var provider = composition()
  let range = rangeBegin()..<rangeEnd()
  Layout.state.pointee.calls += 1
  #if arch(arm64)
    let gprs = UnsafeMutableBufferPointer(start: frame, count: 31)
    switch dispatchExactArm64EL0(
      esr: cause, spsr: status, elr: pc, gprs: gprs, libraryCode: processLibraryCode(),
      userRange: range, scratch: Layout.state.pointee.scratch, provider: &provider)
    {
    case .resumeEL0: return
    case .terminateBadOrigin: processTerminatedForOrigin()
    case .stopCaller: fail("USER-TRAP-PROBE-FAILED unexpected process exit\n")
    case .otherSynchronousException: fail("USER-TRAP-PROBE-FAILED process fault\n")
    case .invalidKernelFrame: fail("USER-TRAP-PROBE-FAILED kernel frame\n")
    }
  #elseif arch(riscv64)
    let gprs = UnsafeMutableBufferPointer(start: frame, count: 32)
    switch dispatchExactRv64EL0(
      scause: cause, sstatus: status, sepc: pc, gprs: gprs, libraryCode: processLibraryCode(),
      userRange: range, scratch: Layout.state.pointee.scratch, provider: &provider)
    {
    case .resumeUser: return
    case .terminateBadOrigin: processTerminatedForOrigin()
    case .stopCaller: fail("USER-TRAP-PROBE-FAILED unexpected process exit\n")
    case .otherSynchronousException: fail("USER-TRAP-PROBE-FAILED process fault\n")
    case .invalidKernelFrame: fail("USER-TRAP-PROBE-FAILED kernel frame\n")
    }
  #elseif arch(x86_64)
    // The entry body saves the registers in X64SyscallFrame's order.
    let saved = UnsafeMutableRawPointer(frame).assumingMemoryBound(to: X64SyscallFrame.self)
    switch dispatchExactX64Syscall(
      frame: &saved.pointee, libraryCode: processLibraryCode(), userRange: range,
      scratch: Layout.state.pointee.scratch, provider: &provider)
    {
    case .resumeUser: return
    case .terminateBadOrigin: processTerminatedForOrigin()
    case .stopCaller: fail("USER-TRAP-PROBE-FAILED unexpected process exit\n")
    }
  #endif
}
