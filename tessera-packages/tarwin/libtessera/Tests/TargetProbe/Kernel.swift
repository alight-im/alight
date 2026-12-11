// Kernel half of the LibTessera target probe. It holds the storage of the
// kernel's object space (`KernelObjectSpace`: read epoch, event pool, wait
// tables), of its channel space (`KernelChannelSpace`: channel pool and
// queues), of its port space (`KernelPortSpace`: port pool and completion
// queues) and one process whose handle table holds one object, and answers
// the process's system calls through the kernel's own trap decoders,
// `dispatchCall`, call providers (handles, events, object waits, object
// properties, wait-on-address, channels, ports, log, time, system
// information) and
// call contexts (`TarwinCallKernel`, `TarwinIPCKernel`). Nothing here knows
// which calls the process makes.
import TarwinABI
import TarwinCallKernel
import TarwinChannelCalls
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCKernel
import TarwinIPCObservers
import TarwinKernelCalls
import TarwinMM
import TarwinMMCalls
import TarwinObject
import TarwinObjectCalls
import TarwinRandomCalls
import TarwinRandomCore
import Synchronization
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import TarwinTime
import TarwinUserCopy

@_extern(c, "probe_finish") func finishStub(_ line: UnsafePointer<UInt8>, _ failed: UInt64)
func finish(_ line: UnsafePointer<UInt8>, _ failed: UInt64) -> Never {
  finishStub(line, failed)
  while true {}
}
@_extern(c, "probe_kernel_memory") func kernelMemory() -> UnsafeMutableRawPointer
/// The memory-object region of `machine.S`: sixteen backing pages followed
/// by the slab room the memory composition's fixed storage is carved from.
@_extern(c, "probe_memory_region") func memoryRegion() -> UnsafeMutableRawPointer
/// Where the process image starts: its header holds LibTessera's code range
/// and the verdict word.
@_extern(c, "probe_image_base") func imageBase() -> UInt64
@_extern(c, "probe_range_begin") func rangeBegin() -> UInt64
@_extern(c, "probe_range_end") func rangeEnd() -> UInt64
/// `machine.S`: the unprivileged mode may read the counter from here on.
@_extern(c, "probe_counter_grant") func grantCounter()
/// `machine.S`: one page of kernel memory, page aligned.
@_extern(c, "probe_clock_page") func clockPage() -> UnsafeMutableRawPointer
/// The counter of section 17.1, through the routine LibTessera gives a
/// process: the kernel and the process read the same one.
@_extern(c, "libtessera_tarwin_counter") func counter() -> UInt64
#if arch(arm64)
  @_extern(c, "probe_counter_frequency") func counterFrequency() -> UInt64
#elseif arch(riscv64)
  /// The `time` counter of the QEMU `virt` machine `run.sh` starts counts
  /// at 10 MHz; its device tree says so, and the boot code keeps no tree.
  func counterFrequency() -> UInt64 { 10_000_000 }
#elseif arch(x86_64)
  @_extern(c, "probe_port_in") func portIn(_ port: UInt64) -> UInt64
  @_extern(c, "probe_port_out") func portOut(_ port: UInt64, _ value: UInt64)
  /// The time-stamp counter measured against the interval timer, as boot
  /// calibration does where firmware does not state the frequency: channel 0
  /// counts down at 1,193,182 Hz, and the counter is read at both ends of
  /// 20 ms of it.
  func counterFrequency() -> UInt64 {
    let rate: UInt64 = 1_193_182
    portOut(0x43, 0x34)  // channel 0, both bytes, rate generator
    portOut(0x40, 0)
    portOut(0x40, 0)  // reload 65,536
    func latched() -> UInt16 {
      portOut(0x43, 0x00)
      let low = portIn(0x40)
      return UInt16(truncatingIfNeeded: low | portIn(0x40) << 8)
    }
    let start = latched()
    let from = counter()
    var elapsed: UInt16 = 0
    var turns = 0
    while elapsed < 23_864 {
      elapsed = start &- latched()
      turns += 1
      guard turns < 100_000_000 else { fail("LIBTESSERA-PROBE-FAILED interval timer\n") }
    }
    return (counter() - from) * rate / UInt64(elapsed)
  }
#endif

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

/// What the kernel understood of the process's calls: checked at the end
/// against what the process says it asked for.
struct KernelState {
  var calls: UInt64 = 0
  /// The clocks, calibrated at the counter when the kernel half started,
  /// and how often the process asked the kernel to read one.
  var clocks: SystemClocks
  var clockReads: UInt64 = 0
  /// Seeds the deterministic generator of this probe machine has supplied.
  var randomSeeds: UInt64 = 0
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
  let channels: UnsafeMutablePointer<KernelChannelSpace>
  let ports: UnsafeMutablePointer<KernelPortSpace>
  /// The asynchronous signal observers of section 9.6, over the same object
  /// and port spaces.
  let observers: UnsafeMutablePointer<KernelObserverSpace>
  let tasks: UnsafeMutablePointer<KernelTaskSpace>
  /// Kernel copies of what a channel call takes from or gives to the
  /// process's memory.
  let bounceBytes: UnsafeMutableRawBufferPointer
  let bounceNames: UnsafeMutableBufferPointer<UInt64>
  let process: UnsafeMutablePointer<ProcessCallState>
  let scratch: UnsafeMutableBufferPointer<UInt64>
  /// Where an `Object.info` record is put together before it is copied out.
  let record: UnsafeMutableRawBufferPointer
  /// The koid source of the kernel's objects, so minted memory objects are
  /// numbered by the same authority as every other object.
  let koids: UnsafeMutablePointer<KoidSource>
  /// The memory composition and the process's address space, in pinned
  /// storage of the memory region; the pool of object headers memory
  /// objects are minted on, one bit of `memoryHeaderUsed` per slot.
  let memoryComposition: UnsafeMutablePointer<MemoryComposition>
  let memorySpace: UnsafeMutablePointer<UserAddressSpace>
  let memoryHeaders: UnsafeMutableBufferPointer<ObjectHeader>
  var memoryHeaderUsed: UInt64 = 0
  /// Exact lifecycle evidence: objects the composition was asked to create
  /// against objects its teardown destroyed, and the koids whose last
  /// handle close retired a binding.
  var memoryObjectsMinted: UInt64 = 0
  var memoryObjectsDestroyed: UInt64 = 0
  var memoryBindingsRetired: UInt64 = 0
  /// The one ring pin a port of this probe can hold at a time (Tarwin
  /// section 10.5): the koid of the memory object whose frames back the
  /// rings, its first pinned object page and the pinned page count. Zero
  /// pages is no pin.
  var ringPinKoid: UInt64 = 0
  var ringPinFirstPage: Int = 0
  var ringPinPages: Int = 0
  /// The timer objects of section 17.2, in one shard of the probe's one CPU.
  let timers: UnsafeMutablePointer<KernelTimerSpace>
  /// Machine evidence of deadline-program requests and the most recent one.
  var timerPrograms: UInt64 = 0
  var timerDeadline: UInt64 = .max
}

/// The probe's kernel memory is one zeroed region the boot code reserves.
/// The state record is at its start; everything else is carved behind it
/// once, at start, and reached through the state record.
enum Layout {
  static let bytes = 32768
  static let stateBytes = 1024
  static let cellCount = 12
  /// The root job and the jobs the process makes beneath it. A job's node
  /// and slot come back only after the read epoch has turned, so there is
  /// room for every job the process ever makes.
  static let jobCount = 4
  static let scratchWords = 16
  /// As many as the process holds at once, so a later event takes a slot
  /// only after the read epoch gave it back.
  static let eventCount = 2
  static let bucketCount = 4
  static let recordBytes = 16 + 64
  /// One channel, as many as the process holds at once, so a later channel
  /// takes the slot only after the read epoch gave it back.
  static let channelCount = 1
  static let channelMessages = 2
  static let channelBytes = 512
  /// One port, as many as the process holds at once, with a queue short
  /// enough for the process to fill.
  static let portCount = 1
  static let portCompletions = 2
  /// One object needs observers at a time here; every object has the fixed
  /// eight observer slots of section 9.6's kernel pool shape.
  static let observerCount = 1
  static let observerBuckets = 2
  /// One timer is armed at a time in the probe. Its one shard is the one
  /// CPU's architectural timer owner in a composed kernel.
  static let timerCount = 1
  static let timerShards = 1
  static let timerIndexCount = 2
  /// The memory-object probe pool: sixteen backing pages of the machine's
  /// region, six object records of at most sixteen pages, eight bindings
  /// and headers so a parent and its slices live at once, and the slab room
  /// behind the backing pages the records are carved from.
  static let memoryBackingPages = 16
  static let memoryObjectCount = 6
  static let memoryPageCapacity = 16
  static let memoryBindingCount = 8
  static let memoryInternalCount = 4
  static let memoryMappingCount = 8
  static let memoryReservationCount = 2
  static let memorySlabOffset = memoryBackingPages * 4096
  static let memoryRegionBytes = 131072
  /// The most handles one message carries (Tarwin section 32).
  static let messageHandles = 64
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

/// Take room for `count` values of `type` from the slab half of the memory
/// region: everything the memory composition owns, carved once at start.
func memoryCarve<T: ~Copyable>(_ cursor: inout Int, _ type: T.Type, _ count: Int)
  -> UnsafeMutableBufferPointer<T>
{
  let base = Int(bitPattern: memoryRegion()) + Layout.memorySlabOffset
  let mask = MemoryLayout<T>.alignment - 1
  let start = (base + cursor + mask) & ~mask
  cursor = start - base + MemoryLayout<T>.stride * count
  guard Layout.memorySlabOffset + cursor <= Layout.memoryRegionBytes else {
    fail("LIBTESSERA-PROBE-FAILED memory region layout\n")
  }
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
  /// Monotonic, from the counter and the parameters the time page holds.
  func monotonic() -> UInt64 { now().monotonic }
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
    if object.pointee.kind == TarwinKind.memory {
      // Section 6.2's MemoryInfo v1 record is the memory composition's,
      // not the generic diagnostic record other objects produce here.
      let required = 48
      guard bytesAvailable >= UInt64(required) else {
        return .bufferTooSmall(UInt64(required))
      }
      var storage = InlineArray<48, UInt8>(repeating: 0)
      let written = withUnsafeMutableBytes(of: &storage) { raw -> Bool in
        guard let base = raw.baseAddress else { return false }
        let output = UnsafeMutableBufferPointer(
          start: base.assumingMemoryBound(to: UInt8.self), count: required)
        return Layout.state.pointee.memoryComposition.pointee.writeMemoryInfo(
          object.pointee.koid, into: output)
      }
      guard written else { fail("LIBTESSERA-PROBE-FAILED memory information\n") }
      return withUnsafeBytes(of: &storage) { raw in
        guard
          copyBytesToUser(to: address, from: raw, range: userRange, primitive: copy)
        else { return .fault }
        return .written(UInt64(required))
      }
    }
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
  /// A channel end goes back to the channel space and a port to the port
  /// space; the counts are of the objects no pool here owns.
  func destroy(_ header: UnsafePointer<ObjectHeader>) {
    if Layout.state.pointee.channels.pointee.destroy(header) { return }
    if Layout.state.pointee.ports.pointee.destroy(header) { return }
    if Layout.state.pointee.timers.pointee.destroy(header) { return }
    let state = Layout.state
    let stride = UInt(MemoryLayout<ObjectHeader>.stride)
    if let base = state.pointee.memoryHeaders.baseAddress {
      let first = UInt(bitPattern: base)
      let at = UInt(bitPattern: header)
      if at >= first, (at - first) % stride == 0 {
        let slot = (at - first) / stride
        if slot < UInt(state.pointee.memoryHeaders.count) {
          state.pointee.memoryHeaderUsed &= ~(1 << slot)
          return
        }
      }
    }
    Layout.state.pointee.destroyed += 1
  }
  func lastHandleClosed(koid: UInt64, kind: UInt32) {
    if kind == TarwinKind.channel {
      Layout.state.pointee.channels.pointee.lastHandleClosed(koid: koid)
      return
    }
    if kind == TarwinKind.port {
      Layout.state.pointee.ports.pointee.lastHandleClosed(koid: koid)
      return
    }
    if kind == TarwinKind.memory {
      // The memory composition is the object's owner: its binding retires
      // with the last name, and a retired object the teardown can destroy
      // goes back to the page pool in the same serialized pass.
      let state = Layout.state
      let context = ProbeMemoryContext(
        state: state,
        calls: KernelCallContext(
          space: UnsafePointer(state.pointee.space), process: state.pointee.process,
          machine: ProbeMachine()))
      // A rollback close can race ahead of publication and name no binding;
      // count only retirements the composition actually had.
      let bound = context.memory.object(forKoid: koid) != nil
      context.memory.retireBinding(koid)
      context.memory.reclaimRetiredBindings { context.destroyMemoryObject($0) }
      if bound { Layout.state.pointee.memoryBindingsRetired += 1 }
      return
    }
    Layout.state.pointee.lastClosed += 1
  }
  func invalidated(process: UInt64, name: UInt64) {}
  func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {
    Layout.state.pointee.observers.pointee.signalsChanged(koid: object.pointee.koid)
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

/// Status codes of the refusals below (Tarwin section 9.2).
enum Refusal {
  static let invalidArgument: UInt32 = 1
  static let invalidHandle: UInt32 = 2
  static let unsupported: UInt32 = 10
  static let busy: UInt32 = 22
  static let outOfMemory: UInt32 = 30
}

/// The operations a port's rings carry here. Signal waits are the kernel's
/// observer backend over the probe's observer pool. Channel writes and
/// reads are parked before they reach this backend; this probe has no
/// timers or ring service calls, so those operations are refused the way a
/// kernel that does not carry them refuses. Completions
/// the process posts are the port queue's own work and reach the
/// completion ring without the backend.
func probePortEvent(
  _ event: PortQueueEvent, header: UnsafePointer<ObjectHeader>, machine: ProbeMachine
) {
  guard case .readiness = event else { machine.portEvent(event); return }
  _ = unsafe wakeObjectWaiters(
    unsafe Layout.state.pointee.space.pointee.objectWaits, object: header,
    change: { machine.schedule($0, deadline: .max) })
  unsafe machine.signalsChanged(header)
}

func probeWakePort(_ port: UInt64, count: UInt32) {
  let machine = ProbeMachine()
  _ = unsafe Layout.state.pointee.space.pointee.objectWaits.pointee.wake(
    WaitAddress(frame: port, offset: 0), count: count,
    change: { machine.schedule($0, deadline: .max) })
}

struct ProbeRingOperations: PortRingBackend, PortNotifications {
  let observers: UnsafePointer<KernelObserverSpace>
  let timers: UnsafePointer<KernelTimerSpace>
  var notifications: KernelPortNotifications<ProbeMachine>?
  var header: UnsafePointer<ObjectHeader>?

  init(
    observers: UnsafePointer<KernelObserverSpace>, timers: UnsafePointer<KernelTimerSpace>,
    notifications: KernelPortNotifications<ProbeMachine>
  ) {
    self.observers = observers
    self.timers = timers
    self.notifications = notifications
    header = nil
  }

  init(
    observers: UnsafePointer<KernelObserverSpace>, timers: UnsafePointer<KernelTimerSpace>,
    header: UnsafePointer<ObjectHeader>
  ) {
    self.observers = observers
    self.timers = timers
    notifications = nil
    self.header = header
  }

  mutating func waitSignal(
    process: UInt64, object: UInt64, mask: UInt32, mode: SignalWaitMode, key: UInt64,
    table: inout HandleTable, at now: UInt64, port: UInt64, queue: inout CompletionPort
  ) -> SignalRingArmResult {
    KernelRingSignals(observers: observers).waitSignal(
      process: process, object: object, mask: mask, mode: mode, key: key,
      table: table, at: now, port: port, queue: &queue)
  }
  mutating func setTimer(
    process: UInt64, object: UInt64, first: UInt64, period: UInt64, slack: UInt64, wake: Bool,
    key: UInt64, table: inout HandleTable, at now: UInt64, port: UInt64,
    queue: inout CompletionPort
  ) -> TimerArmResult {
    unsafe KernelRingTimers(timers: timers, machine: ProbeMachine()).setTimer(
      process: process, object: object, first: first, period: period, slack: slack, wake: wake,
      key: key, table: table, at: now, port: port, queue: &queue)
  }
  mutating func writeChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission, key: UInt64,
    table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome { .failure(Refusal.invalidHandle) }
  mutating func readChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission, key: UInt64,
    table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome { .failure(Refusal.invalidHandle) }
  mutating func callChannel(
    process: UInt64, object: UInt64, parameterBlock: UInt64, deadline: UInt64, key: UInt64,
    table: inout HandleTable, at now: UInt64, port: UInt64, queue: inout CompletionPort
  ) -> RingOperationOutcome { .failure(Refusal.invalidHandle) }
  mutating func submitCall(
    process: UInt64, call: PortCallSubmission, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> RingCallOutcome { .unsupported(call.call) }
  mutating func portEvent(_ event: PortQueueEvent) {
    if var forwarded = notifications {
      forwarded.portEvent(event)
      notifications = forwarded
      return
    }
    if let header { probePortEvent(event, header: header, machine: ProbeMachine()) }
  }
  mutating func wakeOne(port: UInt64) {
    if var forwarded = notifications {
      forwarded.wakeOne(port: port)
      notifications = forwarded
      return
    }
    probeWakePort(port, count: 1)
  }
  mutating func scheduleCancel(port: UInt64, source: UInt64, operation: PortOperation) {
    if var forwarded = notifications {
      forwarded.scheduleCancel(port: port, source: source, operation: operation)
      notifications = forwarded
      return
    }
    ProbeMachine().cancelOperation(port: port, source: source, operation: operation)
  }
}

extension ProbeMachine: TimerCallMachine {
  /// This process has no wake entitlement; the probe arms an ordinary timer.
  var wakeEntitled: Bool { false }
  /// Record the architectural reprogramming edge. Firing is driven at the
  /// next kernel entry because this one-thread probe has no interrupt
  /// controller; the completion still reaches the process through the ring.
  func timerDeadlineChanged(shard: Int, deadline: UInt64) {
    Layout.state.pointee.timerPrograms += 1
    Layout.state.pointee.timerDeadline = deadline
  }
}

extension ProbeMachine {
  /// Pin the frames behind a page-aligned range of one memory object for a
  /// port's rings (Tarwin section 10.5): commit the pages, then resolve
  /// every one to its frame of the backing store. The rings are one
  /// contiguous shared buffer, so the frames must be one contiguous run
  /// and no live pin may overlap them. The backing store is memory of the
  /// process image's own range, so what the pin returns is memory the
  /// process reaches without a kernel entry. Nothing in this machine ever
  /// reclaims, compresses or moves a committed frame, so the composition's
  /// commit is what keeps the frames resident and fixed for the pin's
  /// whole lifetime; there is no separate residency state to carry.
  func pinPortRing(memory: UnsafePointer<ObjectHeader>, offset: UInt64, length: UInt64)
    -> PortRingPin
  {
    let state = Layout.state
    guard offset & 4095 == 0, length & 4095 == 0, length != 0,
      length / 4096 <= UInt64(Layout.memoryBackingPages)
    else { return .refused(Refusal.invalidArgument) }
    let composition = state.pointee.memoryComposition
    guard let object = composition.pointee.object(forKoid: memory.pointee.koid)
    else { return .refused(Refusal.invalidHandle) }
    let firstPage = Int(offset / 4096)
    let pages = Int(length / 4096)
    // The pool holds one pin at a time: a second range, overlapping or
    // not, is the contention a fuller kernel reports as busy.
    guard state.pointee.ringPinPages == 0 else { return .refused(Refusal.busy) }
    let range = firstPage..<(firstPage + pages)
    guard composition.pointee.commitObject(object, pageRange: range)
    else { return .refused(Refusal.outOfMemory) }
    var firstFrame = -1
    var contiguous = true
    for page in range {
      guard let frame = composition.pointee.objects.translationFrame(object, page: page),
        case .frame(let number) = frame.location
      else {
        contiguous = false
        break
      }
      if firstFrame == -1 {
        firstFrame = number
      } else if number != firstFrame + page - firstPage {
        contiguous = false
        break
      }
    }
    guard contiguous, firstFrame >= 0 else { return .refused(Refusal.outOfMemory) }
    state.pointee.ringPinKoid = memory.pointee.koid
    state.pointee.ringPinFirstPage = firstPage
    state.pointee.ringPinPages = pages
    let base = UInt(imageBase() + Published.backingOffset) + UInt(firstFrame) * 4096
    return .pinned(
      UnsafeMutableRawBufferPointer(
        start: UnsafeMutableRawPointer(bitPattern: base), count: pages * 4096),
      pin: 1)
  }
  /// Release the probe's one pin. The frames stay committed to the memory
  /// object; what ends here is the destroyed port's use of them.
  func unpinPortRing(_ pin: UInt64) {
    guard pin == 1 else { return }
    Layout.state.pointee.ringPinPages = 0
    Layout.state.pointee.ringPinKoid = 0
  }
  func ringBackend(_ notifications: KernelPortNotifications<ProbeMachine>) -> ProbeRingOperations {
    ProbeRingOperations(
      observers: UnsafePointer(Layout.state.pointee.observers),
      timers: UnsafePointer(Layout.state.pointee.timers), notifications: notifications)
  }
  // Ring events of a signal operation go to the observer owner exactly as
  // the kernel's composition specifies; every other owner is absent here.
  func portEvent(_ event: PortQueueEvent) {
    if case .rearm(_, let operation) = event {
      Layout.state.pointee.observers.pointee.consumed(operation)
    }
  }
  func cancelOperation(port: UInt64, source: UInt64, operation: PortOperation) {
    Layout.state.pointee.observers.pointee.cancelled(operation)
    Layout.state.pointee.timers.pointee.cancelled(operation)
  }
  func disarmOperation(port: UInt64, source: UInt64, operation: PortOperation) {
    Layout.state.pointee.observers.pointee.portClosed(operation)
  }
}

typealias ObjectContext = KernelCallContext<ProbeMachine>
typealias PortContext = KernelPortContext<ProbeMachine>

/// Where `Port.wait` puts completions. As with channel messages, they cross
/// through a kernel copy moved with the unprivileged accessors: the span is
/// proven writable from the process's mode before a completion leaves its
/// queue, and a span larger than the copy is refused.
struct PortMemory: PortWaitUserOutput {
  var userRange: Range<UInt64> { rangeBegin()..<rangeEnd() }

  mutating func withWritableCompletions(
    _ bytes: Range<UInt64>, _ body: (UnsafeMutableRawBufferPointer) -> CallResult
  ) -> CallResult? {
    let state = Layout.state
    guard bytes.count <= state.pointee.bounceBytes.count else { return nil }
    var address = bytes.lowerBound
    while address < bytes.upperBound {
      guard let byte = unprivileged().loadUserByte(from: address),
        unprivileged().storeUserByte(byte, to: address)
      else { return nil }
      address += 1
    }
    let data = UnsafeMutableRawBufferPointer(rebasing: state.pointee.bounceBytes[..<bytes.count])
    let result = body(data)
    guard result.status == 0 else { return result }
    // The completions left their queue: they go to the span just proven
    // writable. A sleeper enrolled instead reports no completions here.
    let taken = min(Int(result.first) * 64, bytes.count)
    if taken != 0 {
      _ = copyBytesToUser(
        to: bytes.lowerBound, from: UnsafeRawBufferPointer(rebasing: data[..<taken]),
        range: userRange, primitive: unprivileged())
    }
    return result
  }
}
typealias ChannelContext = KernelChannelContext<ProbeMachine, ChannelWriteNoPageTransfers>

/// The process's memory as the channel calls see it. This probe has no
/// memory manager to pin the process's pages and map them in the kernel, and
/// the kernel may not touch them directly, so a message crosses through a
/// kernel copy of one queue's size moved with the unprivileged accessors. A
/// span larger than that copy is refused; a channel of this probe could not
/// hold such a message.
struct ChannelMemory: ChannelUserInput, ChannelUserOutput {
  var userRange: Range<UInt64> { rangeBegin()..<rangeEnd() }

  mutating func withCaptured(
    names: Range<UInt64>, bytes: Range<UInt64>?,
    _ body: (UnsafeBufferPointer<UInt64>, UnsafeRawBufferPointer?) -> CallResult
  ) -> CallResult? {
    let state = Layout.state
    let count = names.count / 8
    guard count <= state.pointee.bounceNames.count else { return nil }
    let captured = UnsafeMutableBufferPointer(rebasing: state.pointee.bounceNames[..<count])
    for index in 0..<count {
      guard let name = unprivileged().loadUserWord(from: names.lowerBound + UInt64(index) * 8)
      else { return nil }
      captured[index] = name
    }
    guard let bytes else { return body(UnsafeBufferPointer(captured), nil) }
    guard bytes.count <= state.pointee.bounceBytes.count else {
      return body(UnsafeBufferPointer(captured), nil)
    }
    let data = UnsafeMutableRawBufferPointer(rebasing: state.pointee.bounceBytes[..<bytes.count])
    guard
      bytes.isEmpty
        || copyBytesFromUser(
          from: bytes.lowerBound, into: data, range: userRange, primitive: unprivileged())
    else { return body(UnsafeBufferPointer(captured), nil) }
    return body(UnsafeBufferPointer(captured), UnsafeRawBufferPointer(data))
  }

  /// True when every byte of `span` can be stored to from the process's
  /// mode: each is read and put back, before a message is taken off a queue.
  private func writable(_ span: Range<UInt64>) -> Bool {
    var address = span.lowerBound
    while address < span.upperBound {
      guard let byte = unprivileged().loadUserByte(from: address),
        unprivileged().storeUserByte(byte, to: address)
      else { return false }
      address += 1
    }
    return true
  }

  mutating func withWritable(
    bytes: Range<UInt64>, names: Range<UInt64>,
    _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) -> CallResult
  ) -> CallResult? {
    let state = Layout.state
    let count = names.count / 8
    guard bytes.count <= state.pointee.bounceBytes.count,
      count <= state.pointee.bounceNames.count, !bytes.overlaps(names), writable(bytes),
      writable(names)
    else { return nil }
    let data = UnsafeMutableRawBufferPointer(rebasing: state.pointee.bounceBytes[..<bytes.count])
    let installed = UnsafeMutableBufferPointer(rebasing: state.pointee.bounceNames[..<count])
    let result = body(data, installed)
    guard result.status == 0 else { return result }
    // The message left its queue: what was read goes to the spans just
    // proven writable.
    let read = Int(result.first)
    if read != 0 {
      _ = copyBytesToUser(
        to: bytes.lowerBound, from: UnsafeRawBufferPointer(rebasing: data[..<read]),
        range: userRange, primitive: unprivileged())
    }
    for index in 0..<Int(result.second) {
      _ = unprivileged().storeUserWord(installed[index], to: names.lowerBound + UInt64(index) * 8)
    }
    return result
  }
}

/// The kernel's clocks at this instant.
func now() -> SystemTime {
  guard let time = Layout.state.pointee.clocks.read(counter: counter()) else {
    fail("LIBTESSERA-PROBE-FAILED kernel clock\n")
  }
  return time
}

/// Calibrate the clocks at the counter's present value, let the process
/// read the counter, and publish the time page (section 10.4) where the
/// process looks for it. The page is written in kernel memory and reaches
/// the process through the unprivileged accessors, whole, before the
/// process runs.
func startClocks(process: UnsafeMutablePointer<ProcessCallState>) -> SystemClocks {
  grantCounter()
  let page = UnsafeMutableRawBufferPointer(start: clockPage(), count: Published.timePageBytes)
  guard let clocks = SystemClocks(frequency: counterFrequency(), counter: counter()),
    let writer = TimePageWriter(freshPage: page), writer.publish(clocks),
    copyBytesToUser(
      to: imageBase() + Published.timePageOffset, from: UnsafeRawBufferPointer(page),
      range: rangeBegin()..<rangeEnd(), primitive: unprivileged())
  else { fail("LIBTESSERA-PROBE-FAILED time page\n") }

  // The generation page follows the time page. Publish it with the same
  // even/odd sequence contract LibTessera reads, independently of the
  // library's own constants, so a wrong reader is caught here.
  let generationStart = clockPage().advanced(by: Published.timePageBytes)
  let generation = UnsafeMutableRawBufferPointer(
    start: generationStart, count: Published.generationPageBytes)
  generation.initializeMemory(as: UInt8.self, repeating: 0)
  guard MemoryLayout<Atomic<UInt64>>.stride == 8,
    UInt(bitPattern: generationStart) % 4096 == 0
  else { fail("LIBTESSERA-PROBE-FAILED generation page\n") }
  let words = generationStart.bindMemory(to: Atomic<UInt64>.self, capacity: 4)
  words[0].store(1, ordering: .sequentiallyConsistent)
  words[1].store(Published.generationHeader, ordering: .sequentiallyConsistent)
  words[2].store(Published.generationLow, ordering: .sequentiallyConsistent)
  words[3].store(Published.generationHigh, ordering: .sequentiallyConsistent)
  words[0].store(2, ordering: .sequentiallyConsistent)
  guard copyBytesToUser(
    to: imageBase() + Published.generationPageOffset, from: UnsafeRawBufferPointer(generation),
    range: rangeBegin()..<rangeEnd(), primitive: unprivileged())
  else { fail("LIBTESSERA-PROBE-FAILED generation page\n") }

  // The system-information page follows it. The kernel's own publication
  // type writes the machine-wide topics in the wire layout; this process's
  // Session, which only its own page carries, continues behind them with
  // the identity and object identifiers of the process the task space made.
  let informationStart = generationStart.advanced(by: Published.generationPageBytes)
  let information = UnsafeMutableRawBufferPointer(
    start: informationStart, count: Published.systemInfoPageBytes)
  information.initializeMemory(as: UInt8.self, repeating: 0)
  let versionFacts = SystemVersionFacts(
    osCalVer: Published.osCalVer, libTesseraAbi: Published.libTesseraAbi,
    buildId: Published.buildId, debugImage: true, certified: false)
  let machineFacts = SystemMachineFacts(
    arch: Published.machineArch, pageSize: 4096, cpuCount: 1, performanceCpuCount: 1,
    memoryTotal: Published.machineMemoryTotal, cacheLineSize: Published.machineCacheLineSize,
    features: 0, model: 0)
  let deviceFacts = SystemDeviceFacts(
    deviceClass: 0, dynamicPlatform: 0, formFactor: 0, certified: false, attested: false)
  let limitFacts = SystemLimitFacts(
    maxHandles: 65_536, maxChannelMessageBytes: 65_536, maxChannelHandles: 64,
    maxChannelQueueMessages: 1_024, maxChannelQueueBytes: 4 << 20, maxPortUserPackets: 65_536,
    defaultStackSize: 1 << 20, maxPathBytes: 4_096, maxNameBytes: 255,
    maxFileSize: 1 << 46, maxMappingBytes: 1 << 46, maxThreads: 8_192,
    maxProcessesInJob: 1_024, maxStreamBuffers: 1_024, maxLogMessageBytes: 4_096)
  guard PublishedSystemInfo(
    page: information, version: versionFacts, machine: machineFacts,
    kernelVersion: (
      major: Published.kernelVersionMajor, minor: Published.kernelVersionMinor,
      patch: Published.kernelVersionPatch),
    device: deviceFacts, limits: limitFacts) != nil,
    PublishedSystemInfo.byteCount + 32 <= information.count
  else { fail("LIBTESSERA-PROBE-FAILED system information page\n") }
  let session = PublishedSystemInfo.byteCount
  information.storeBytes(
    of: process.pointee.identity.appId.littleEndian, toByteOffset: session, as: UInt64.self)
  information.storeBytes(
    of: process.pointee.koid.littleEndian, toByteOffset: session + 8, as: UInt64.self)
  information.storeBytes(
    of: process.pointee.job.littleEndian, toByteOffset: session + 16, as: UInt64.self)
  information.storeBytes(
    of: (process.pointee.identity.isMain ? 1 : 0 as UInt64).littleEndian,
    toByteOffset: session + 24, as: UInt64.self)
  guard copyBytesToUser(
    to: imageBase() + Published.systemInfoPageOffset, from: UnsafeRawBufferPointer(information),
    range: rangeBegin()..<rangeEnd(), primitive: unprivileged())
  else { fail("LIBTESSERA-PROBE-FAILED system information page\n") }
  return clocks
}

/// The log, the clock and the system's description of itself.
struct ServiceContext: LogCallContext, TimeCallClock, SystemInfoContext {
  var userRange: Range<UInt64> { rangeBegin()..<rangeEnd() }
  mutating func readBytes(from address: UInt64, into destination: UnsafeMutableRawBufferPointer)
    -> Bool
  {
    copyBytesFromUser(from: address, into: destination, range: userRange, primitive: unprivileged())
  }
  mutating func writeBytes(to address: UInt64, from source: UnsafeRawBufferPointer) -> Bool {
    copyBytesToUser(to: address, from: source, range: userRange, primitive: unprivileged())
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

  /// Monotonic and boot time, read from the counter; no other clock exists
  /// in this composition.
  func read(clock: UInt32) -> UInt64? {
    guard clock <= 1 else { return nil }
    Layout.state.pointee.clockReads += 1
    let time = now()
    return clock == 0 ? time.monotonic : time.boot
  }

  mutating func copyInfo(topic: UInt32, version _: UInt32, into: UnsafeMutableRawBufferPointer) {
    for index in into.indices { into[index] = 0 }
    guard topic == 0, into.count >= 32 else { return }
    into.storeBytes(of: Published.osCalVer.littleEndian, toByteOffset: 0, as: UInt32.self)
    into.storeBytes(of: Published.libTesseraAbi.littleEndian, toByteOffset: 4, as: UInt32.self)
    into.storeBytes(of: Published.buildId.littleEndian, toByteOffset: 8, as: UInt64.self)
  }
}

/// The probe machine's random seed service. A real machine's entropy is a
/// checked hardware sample mixed by `KernelRandom`; this one-program machine
/// has no entropy source, so the test's boot entropy is fixed and each seed
/// is a block of the kernel's ChaCha20 primitive under a counter-varied key.
/// The cryptographic reseed policy itself is the host-side RandomKernelTests'
/// evidence; here the target boundary and LibTessera's per-thread fast path
/// are what run.
struct ProbeRandomContext: KernelRandomCallContext {
  let state: UnsafeMutablePointer<KernelState>
  var userRange: Range<UInt64> { rangeBegin()..<rangeEnd() }

  mutating func freshSeed(into output: UnsafeMutableRawBufferPointer) -> RandomEpoch? {
    guard output.count == 32 else { return nil }
    state.pointee.randomSeeds += 1
    let seedNumber = state.pointee.randomSeeds
    var key = InlineArray<8, UInt32>(repeating: 0)
    key[0] = 0x243f_6a88 ^ UInt32(truncatingIfNeeded: seedNumber)
    key[1] = 0x85a3_08d3 ^ UInt32(truncatingIfNeeded: seedNumber >> 32)
    key[2] = 0x1319_8a2e
    key[3] = 0x0370_7344
    key[4] = UInt32(truncatingIfNeeded: Published.generationLow)
    key[5] = UInt32(truncatingIfNeeded: Published.generationLow >> 32)
    key[6] = UInt32(truncatingIfNeeded: Published.generationHigh)
    key[7] = UInt32(truncatingIfNeeded: Published.generationHigh >> 32)
    var stream = ChaChaStream(keyWords: key)
    stream.fill(output)
    stream.erase()
    return .virtualMachine(low: Published.generationLow, high: Published.generationHigh)
  }

  mutating func copyOut(to address: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    copyBytesToUser(to: address, from: bytes, range: userRange, primitive: unprivileged())
  }
}

/// The memory composition as the memory calls see it: the object space,
/// address space, handle table and user copies of this one-process machine.
/// Nothing here allocates: the composition and every slab it works on were
/// carved from the machine's region at start. The probe has no pager, no
/// file backing and no published user translations, so the backing hooks
/// refuse and the revocation defaults, which answer true where no
/// translation exists, are exact.
struct ProbeMemoryContext: MemoryCallContext {
  let state: UnsafeMutablePointer<KernelState>
  let calls: KernelCallContext<ProbeMachine>

  // Invariant: the composition pointer is pinned storage carved once at
  // kernel start; the probe's single thread makes every access exclusive.
  // The addressors, not the coroutine form: a coroutine accessor boxes its
  // frame under the strict no-allocations checker, which is the heap
  // allocation an embedded kernel does not have.
  var memory: MemoryComposition {
    unsafeAddress { UnsafePointer(state.pointee.memoryComposition) }
    nonmutating unsafeMutableAddress { state.pointee.memoryComposition }
  }

  func pinCaller(_ visit: (HandleReadView) -> PinResult) -> PinResult {
    var calls = calls
    var found = PinResult.invalidHandle
    calls.withRead { reader, _ in found = visit(reader) }
    return found
  }
  /// The probe's job carries no entitlements: nothing contiguous, nothing
  /// device-shareable. The calls the process makes never need one.
  func callerEntitlements() -> UInt64 { 0 }

  func copyIn(address: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool {
    copyBytesFromUser(
      from: address, into: output, range: rangeBegin()..<rangeEnd(), primitive: unprivileged())
  }
  func copyOut(address: UInt64, from input: UnsafeRawBufferPointer) -> Bool {
    copyBytesToUser(
      to: address, from: input, range: rangeBegin()..<rangeEnd(), primitive: unprivileged())
  }

  /// Mint a memory kernel object on a header of the fixed pool and install
  /// its handle in the process's table. The object space owns the header's
  /// lifetime from here; `destroy` returns the slot.
  // Invariant: A pool header is written only while its bit is free, and the
  // bit is taken before the header is published to the table.
  func mintMemory(rights: UInt64) -> (koid: UInt64, handle: UInt64)? {
    let state = state
    guard state.pointee.memoryHeaderUsed != 0xff else { return nil }
    var slot = 0
    while state.pointee.memoryHeaderUsed & (1 << UInt64(slot)) != 0 { slot += 1 }
    guard slot < state.pointee.memoryHeaders.count,
      let header = ObjectHeader(
        source: state.pointee.koids[0], ownerJob: state.pointee.process.pointee.job,
        kind: TarwinKind.memory,
        maximumRights: TarwinRights.defaultCreated | TarwinRights.map)
    else { return nil }
    let koid = header.koid
    state.pointee.memoryHeaders.initializeElement(at: slot, to: header)
    state.pointee.memoryHeaderUsed |= 1 << UInt64(slot)
    let installed = state.pointee.process.pointee.withTable(
      space: UnsafePointer(state.pointee.space), machine: ProbeMachine()
    ) { table, _ in
      table.install(UnsafePointer(state.pointee.memoryHeaders.baseAddress! + slot), rights: rights)
    }
    guard case .installed(let name) = installed else {
      state.pointee.memoryHeaderUsed &= ~(1 << UInt64(slot))
      return nil
    }
    state.pointee.memoryObjectsMinted += 1
    return (koid, name)
  }

  func discardMintedMemory(_ handle: UInt64) -> Bool {
    state.pointee.process.pointee.withTable(
      space: UnsafePointer(state.pointee.space), machine: ProbeMachine()
    ) { table, _ in
      table.close(handle) { _ in }
    }
  }

  /// This machine has no storage composition: no file backing exists.
  func acquireFileBacking(_ header: UnsafePointer<ObjectHeader>) -> MemoryFileBacking? { nil }
  func releaseFileBacking(_ backing: MemoryFileBacking) {}
  func cloneMemoryObject(_ object: MemoryObjectHandle) -> MemoryObjectHandle? {
    memory.cloneObject(object)
  }
  func destroyMemoryObject(_ object: MemoryObjectHandle) -> Bool {
    let destroyed = memory.destroyObject(object)
    if destroyed { state.pointee.memoryObjectsDestroyed += 1 }
    return destroyed
  }
  func retire(_ object: UnsafePointer<ObjectHeader>) {}
  func withCallerSpace<R>(_ body: (borrowing UserAddressSpace) -> R) -> R {
    body(state.pointee.memorySpace.pointee)
  }
  func objectRangeIsMapped(_ object: MemoryObjectHandle, offset: UInt64, length: UInt64) -> Bool {
    state.pointee.memorySpace.pointee.objectRangeIsMapped(object, offset: offset, length: length)
  }
}

/// Carry out timer destruction and cancellation, then fire every due timer
/// of the probe's one shard. A composed machine does this from its timer
/// interrupt; this probe has no interrupt controller, so each kernel entry
/// is its timer tick. The user-side evidence separates that entry from the
/// completion read, which is made through the shared ring with no entry.
func serviceTimers() {
  let state = Layout.state
  let context = KernelTimerContext(
    calls: KernelCallContext(
      space: UnsafePointer(state.pointee.space), process: state.pointee.process,
      machine: ProbeMachine()),
    timers: UnsafePointer(state.pointee.timers), ports: UnsafePointer(state.pointee.ports))
  _ = context.settle()
  for shard in 0..<state.pointee.timers.pointee.shardCount { _ = context.fire(shard: shard) }
}

/// Deliver observer reports a call left pending, on the way out of it as
/// the kernel composition requires. The probe has no interrupt or idle CPU
/// to settle them later, so every provider invocation passes through the
/// wrapper below.
func settleObserverReports() {
  let state = Layout.state
  let context = KernelCallContext(
    space: UnsafePointer(state.pointee.space), process: state.pointee.process,
    machine: ProbeMachine())
  let observers = KernelObserverContext(
    calls: context, observers: UnsafePointer(state.pointee.observers),
    ports: UnsafePointer(state.pointee.ports), settleLimit: 8)
  _ = observers.settle()
}

/// The probe machine's call-return observer settlement. Signal changes,
/// ring rearms, cancellations and port closes only record fixed bits; this
/// wrapper carries them out after the provider and before the kernel
/// answers, with no handle-table, observer-list or port lock held.
struct ObserverSettlingProvider<P: CallProvider>: CallProvider {
  var base: P

  func argumentCount(for number: UInt64) -> UInt32? { base.argumentCount(for: number) }
  mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    base.copyUserWords(from: address, into: destination)
  }
  mutating func copyUserWords(
    number: UInt64, from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    base.copyUserWords(number: number, from: address, into: destination)
  }
  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    // The providers are value types over pinned kernel state, so the
    // mutation is their small bookkeeping in place; the copy hooks above
    // mutate through the same stored property directly.
    let result = base.invoke(number: number, words: words)
    serviceTimers()
    settleObserverReports()
    return result
  }
}

/// The probe's ring-port entry context. It uses the IPC kernel's production
/// submission interpreter, which parks channel operations in the ring turn,
/// but drains those parked operations with the probe's synchronous channel
/// providers once the turn's table and port locks have been dropped. The
/// production drain also carries asynchronous Channel.call machinery that
/// this one-process probe does not wire; keeping the drain local leaves that
/// untaken machinery out of the embedded specialization. In this single-threaded
/// probe no cancellation can intervene between taking parked work and carrying
/// it out, so performing before finishing the reservation is exact here.
struct ProbeRingPortContext {
  var ports: PortContext
  var space: ChannelContext
  var memory: ChannelMemory
  var lifecycle: KernelRetirement<ProbeMachine>
  var transfers: ChannelWriteNoPageTransfers

  private func packet(_ result: CallResult) -> PortPacket {
    var packet = PortPacket()
    packet.error = result.code
    packet.subsystem = result.subsystem
    packet.detail = result.detail
    if result.status == 0 {
      packet.result0 = result.first
      packet.result1 = result.second
    } else if result.code == 7 {
      packet.result1 = result.second
    }
    return packet
  }

  private mutating func finish(
    _ operation: PortOperation, port koid: UInt64, packet: PortPacket
  ) {
    let space = unsafe ports.ports
    let machine = ports.calls.machine
    let now = machine.monotonic()
    _ = unsafe space.pointee.withPort(koid: koid, cpu: machine.cpuSlot) { port, header in
      let woken = port.withQueue(notify: { probePortEvent($0, header: header, machine: machine) }) {
        queue -> Int in
        if queue.isLive(operation) {
          return queue.finish(operation, at: now) { packet }
        }
        return queue.finishCancellation(operation, at: now, destroying: false) ?? 0
      }
      for _ in 0..<woken { probeWakePort(koid, count: 1) }
    }
  }

  private mutating func finishCancelled(_ operation: PortOperation, port koid: UInt64) {
    let space = unsafe ports.ports
    let machine = ports.calls.machine
    let now = machine.monotonic()
    _ = unsafe space.pointee.withPort(koid: koid, cpu: machine.cpuSlot) { port, header in
      let woken = port.withQueue(notify: { probePortEvent($0, header: header, machine: machine) }) {
        queue -> Int in
        queue.finishCancellation(operation, at: now, destroying: false) ?? 0
      }
      for _ in 0..<woken { probeWakePort(koid, count: 1) }
    }
  }

  private mutating func perform(_ work: PortDeferredWork, port koid: UInt64) {
    let byteCount = work.operands.2 & 0xffff_ffff
    let handleCount = work.operands.2 >> 32 & 0xff
    let read = work.operands.2 & (1 << 63) != 0
    var arguments = InlineArray<5, UInt64>(repeating: 0)
    arguments[0] = work.operation.source
    arguments[1] = work.operands.0
    arguments[2] = byteCount
    arguments[3] = work.operands.1
    arguments[4] = handleCount
    var result = CallResult(status: syscallStatus(1, 1))
    let operationSpace = space
    let operationMemory = memory
    let operationLifecycle = lifecycle
    let operationTransfers = transfers
    withUnsafeMutableBytes(of: &arguments) { raw in
      let words = UnsafeBufferPointer(raw.bindMemory(to: UInt64.self))
      if read {
        var provider = ChannelReceiveCalls(space: operationSpace, memory: operationMemory)
        result = provider.invoke(number: TarwinCall.channelRead, words: words)
        if result.code == 7 {
          let peeked = provider.invoke(
            number: TarwinCall.channelPeek, words: UnsafeBufferPointer(rebasing: words[..<1]))
          if peeked.status == 0 {
            result = CallResult(
              status: result.status, detail: result.detail, first: 0, second: peeked.second)
          }
        }
      } else {
        var provider = ChannelWriteCalls(
          space: operationSpace, memory: operationMemory,
          lifecycle: operationLifecycle, transfers: operationTransfers)
        result = provider.invoke(number: TarwinCall.channelWrite, words: words)
        if result.status == 0 {
          // A write's Io completion reports what the operation submitted;
          // the synchronous call's register result carries no sizes.
          result = CallResult(first: byteCount, second: handleCount)
        }
      }
    }
    finish(work.operation, port: koid, packet: packet(result))
  }

  @discardableResult
  mutating func drain(port koid: UInt64) -> Bool {
    let space = unsafe ports.ports
    let process = unsafe ports.calls.process.pointee.koid
    var holding = false
    while true {
      let machine = ports.calls.machine
      let next = unsafe space.pointee.withPort(koid: koid, cpu: machine.cpuSlot) { port, _ in
        port.takeDeferred(holding: holding, process: process)
      }
      let work: PortDeferredWork
      guard let next else { return holding }
      switch next {
      case .work(let found): work = found
      case .foreign(first: true):
        probeWakePort(koid, count: .max)
        return holding
      case .foreign(first: false), PortDeferredTake.none: return holding
      }
      holding = true
      if work.cancelled {
        finishCancelled(work.operation, port: koid)
      } else {
        perform(work, port: koid)
      }
    }
  }
}

extension ProbeRingPortContext: PortEnterCaller {
  typealias Work = KernelRingChannelWork<ProbeRingOperations>
  typealias Scheduler = KernelPortWaiter<ProbeMachine>

  mutating func withPort(
    named name: UInt64,
    _ body: (
      inout PortObject, inout HandleTable, UInt64, inout Work, inout Scheduler, UInt64
    ) -> PortEnterOutcome<KernelPortWaitTicket>
  ) -> PortEnterOutcome<KernelPortWaitTicket> {
    let space = unsafe ports.ports
    let machine = ports.calls.machine
    let process = unsafe ports.calls.process.pointee.koid
    var scheduler = ports.waiter()
    while true {
      let entered: (PortEnterOutcome<KernelPortWaitTicket>, UInt64?) =
        ports.calls.withWriter { table, lifecycle in
          let header: UnsafePointer<ObjectHeader>
          switch table.reader.pinWithinEpoch(name, kind: TarwinKind.port, need: 0) {
          case .invalidHandle: return (.completed(CallResult(status: syscallStatus(2, 1))), nil)
          case .wrongType: return (.completed(CallResult(status: syscallStatus(3, 1))), nil)
          case .accessDenied: return (.completed(CallResult(status: syscallStatus(4, 1))), nil)
          case .found(let grant):
            unsafe header = grant.header
            unsafe grant.drop { unsafe lifecycle.retire($0) }
          }
          var work = unsafe KernelRingChannelWork(
            core: CorePortRingWork(
              backend: ProbeRingOperations(
                observers: UnsafePointer(Layout.state.pointee.observers),
                timers: UnsafePointer(Layout.state.pointee.timers), header: header)),
            joinsCalls: false)
          let turned: (PortEnterOutcome<KernelPortWaitTicket>, Bool)? =
            unsafe space.pointee.withPort(header) { port in
              let outcome = body(&port, &table, process, &work, &scheduler, machine.monotonic())
              return (outcome, port.owesDeferredWork)
            }
          guard let turned else { return (.completed(CallResult(status: syscallStatus(3, 1))), nil) }
          let koid = unsafe header.pointee.koid
          let owed: UInt64? = turned.1 ? koid : nil
          return (turned.0, owed)
        }
      ports.settle()
      guard let owed = entered.1 else { return entered.0 }
      guard drain(port: owed) else { return entered.0 }
      guard case .completed(let early) = entered.0, early.status != 0 else { return entered.0 }
    }
  }

  mutating func park(_ ticket: KernelPortWaitTicket) -> PortWaitEnd { ports.park(ticket) }
}

/// The composition: each provider owns its own call numbers, and the one
/// adapter around them copies an argument block that did not fit in
/// registers through the unprivileged accessors.
typealias Router = CallProviderRouter
typealias TaskContext = KernelTaskContext<ProbeMachine>
typealias SystemAndRandom = Router<SystemInfoCalls<ServiceContext>, RandomCalls<ProbeRandomContext>>
typealias RingPortContext = ProbeRingPortContext
typealias ProbeChannelWrite = ChannelWriteCalls<
  ChannelContext, ChannelMemory, KernelRetirement<ProbeMachine>, ChannelWriteNoPageTransfers
>
typealias ProbeHandleJob = Router<HandleCalls<ChannelContext>, JobControlCalls<TaskContext>>
typealias ProbeProcessCreate = Router<ProcessCurrentCalls<TaskContext>, ChannelCreateCalls<ChannelContext>>
typealias ProbeChannelIO = Router<ProbeChannelWrite, ChannelReceiveCalls<ChannelContext, ChannelMemory>>
typealias ProbePortWaits = Router<
  PortCalls<PortContext>, PortWaitCalls<PortContext, PortMemory, KernelPortWaiter<ProbeMachine>>
>
typealias ProbeRingEvents = Router<PortEnterCalls<RingPortContext>, EventCalls<ObjectContext>>
typealias ProbeObjectWaits = Router<ObjectWaitCalls<ObjectContext>, ObjectPropertyCalls<ObjectContext>>
typealias ProbeWaitLog = Router<WaitCalls<ObjectContext>, LogCalls<ServiceContext>>
typealias ProbeTimerProvider = TimerCalls<KernelTimerContext<ProbeMachine>>
typealias ProbeTimeSystem = Router<
  TimeCalls<ServiceContext>, Router<ProbeTimerProvider, SystemAndRandom>
>
typealias ProbeHandlesTasks = Router<ProbeHandleJob, ProbeProcessCreate>
typealias ProbeChannelsPorts = Router<ProbeChannelIO, ProbePortWaits>
typealias ProbeEventsObjects = Router<ProbeRingEvents, ProbeObjectWaits>
typealias ProbeWaitsSystem = Router<ProbeWaitLog, ProbeTimeSystem>
typealias ProbeFrontHalf = Router<ProbeHandlesTasks, ProbeChannelsPorts>
typealias ProbeBackHalf = Router<ProbeEventsObjects, ProbeWaitsSystem>
typealias ProbeAllButMemory = Router<ProbeFrontHalf, ProbeBackHalf>
typealias ProbeRouted = Router<ProbeAllButMemory, MemorySyncCalls<ProbeMemoryContext>>
// The same disjoint leaf providers as a balanced tree. The unbalanced
// nesting made the embedded specialization keep one mutating access chain
// through every router; this shape bounds that chain without changing any
// call's owner.
typealias ProbeDomain = UserCopyProvider<ProbeRouted, Unprivileged>

typealias Composition = ObserverSettlingProvider<ProbeDomain>

func composition() -> Composition {
  let state = Layout.state
  let context = KernelCallContext(
    space: UnsafePointer(state.pointee.space), process: state.pointee.process,
    machine: ProbeMachine())
  // A close that releases a channel end is settled before the call returns,
  // so the handle calls go through the channel context.
  var channels = ChannelContext(
    calls: context, channels: UnsafePointer(state.pointee.channels),
    transfers: ChannelWriteNoPageTransfers())
  let ports = PortContext(calls: context, ports: UnsafePointer(state.pointee.ports))
  let channelRetirement = channels.retirement()
  let ringPorts = RingPortContext(
    ports: ports, space: channels, memory: ChannelMemory(),
    lifecycle: channelRetirement, transfers: ChannelWriteNoPageTransfers())
  // The process has one thread, whose koid no job or process call here asks
  // for.
  let tasks = TaskContext(
    tasks: state.pointee.tasks, process: state.pointee.process, thread: 0, machine: ProbeMachine())
  let systemAndRandom = SystemAndRandom(
    first: SystemInfoCalls(context: ServiceContext()),
    second: RandomCalls(context: ProbeRandomContext(state: state)))
  let handleJob = Router(
    first: HandleCalls(context: channels), second: JobControlCalls(context: tasks))
  let processCreate = Router(
    first: ProcessCurrentCalls(context: tasks), second: ChannelCreateCalls(context: channels))
  let channelIO = Router(
    first: ChannelWriteCalls(
      space: channels, memory: ChannelMemory(), lifecycle: channels.retirement(),
      transfers: ChannelWriteNoPageTransfers()),
    second: ChannelReceiveCalls(space: channels, memory: ChannelMemory()))
  let portWaits = Router(
    first: PortCalls(context: ports),
    second: PortWaitCalls(space: ports, memory: PortMemory(), scheduler: ports.waiter()))
  let ringEvents = Router(
    first: PortEnterCalls(context: ringPorts), second: EventCalls(context: context))
  let objectWaits = Router(
    first: ObjectWaitCalls(context: context), second: ObjectPropertyCalls(context: context))
  let waitLog = Router(
    first: WaitCalls(context: context), second: LogCalls(context: ServiceContext()))
  let timerContext = KernelTimerContext(
    calls: context, timers: UnsafePointer(state.pointee.timers),
    ports: UnsafePointer(state.pointee.ports))
  let timeSystem = Router(
    first: TimeCalls(clock: ServiceContext()),
    second: Router(first: TimerCalls(context: timerContext), second: systemAndRandom))
  let frontHalf = Router(
    first: Router(first: handleJob, second: processCreate),
    second: Router(first: channelIO, second: portWaits))
  let backHalf = Router(
    first: Router(first: ringEvents, second: objectWaits),
    second: Router(first: waitLog, second: timeSystem))
  let routed = Router(
    first: Router(first: frontHalf, second: backHalf),
    second: MemorySyncCalls(ProbeMemoryContext(state: state, calls: context)))
  return ObserverSettlingProvider(base: UserCopyProvider(
    domain: routed,
    primitive: unprivileged(), userRange: rangeBegin()..<rangeEnd()))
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

  // The channel pool, built over that object space.
  let channelLengths = carve(
    &cursor, ChannelSize.self, Layout.channelCount * 2 * Layout.channelMessages)
  for index in channelLengths.indices {
    channelLengths.initializeElement(at: index, to: ChannelSize())
  }
  let channels = carve(&cursor, KernelChannelSpace.self, 1)
  guard
    let channelSpace = KernelChannelSpace(
      objects: UnsafePointer(space.baseAddress!), koids: UnsafePointer(koids.baseAddress!),
      channelSlots: carve(&cursor, ChannelSlot.self, Layout.channelCount),
      channelHeaders: carve(&cursor, ObjectHeader.self, Layout.channelCount * 2),
      channelPairs: carve(&cursor, ChannelPair.self, Layout.channelCount),
      channelIndex: carve(&cursor, Int.self, 4),
      messages: Layout.channelMessages, queueBytes: Layout.channelBytes,
      queueLengths: channelLengths,
      queueStorage: UnsafeMutableRawBufferPointer(
        carve(&cursor, UInt8.self, Layout.channelCount * 2 * Layout.channelBytes)),
      queueGrants: carve(
        &cursor, ObjectGrant.self,
        Layout.channelCount * 2 * Layout.channelMessages * Layout.messageHandles))
  else { fail("LIBTESSERA-PROBE-FAILED channel space\n") }
  channels.initializeElement(at: 0, to: channelSpace)

  // The port pool, built over the same object space.
  let ports = carve(&cursor, KernelPortSpace.self, 1)
  guard
    let portSpace = KernelPortSpace(
      objects: UnsafePointer(space.baseAddress!), koids: UnsafePointer(koids.baseAddress!),
      portRecords: carve(&cursor, PortRecord.self, Layout.portCount),
      portHeaders: carve(&cursor, ObjectHeader.self, Layout.portCount),
      portObjects: carve(&cursor, PortObject.self, Layout.portCount),
      portIndex: carve(&cursor, Int.self, 2), capacity: Layout.portCompletions,
      portPackets: carve(&cursor, PortSlot.self, Layout.portCount * Layout.portCompletions))
  else { fail("LIBTESSERA-PROBE-FAILED port space\n") }
  ports.initializeElement(at: 0, to: portSpace)

  // The observer pool, built over the same object space and delivering to
  // that port pool. One observed object is enough for the probe's one wait
  // at a time; the fixed eight slots of each list are the kernel's shape.
  let observers = carve(&cursor, KernelObserverSpace.self, 1)
  guard
    let observerSpace = KernelObserverSpace(
      records: carve(&cursor, ObserverRecord.self, Layout.observerCount),
      lists: carve(&cursor, SignalObservers.self, Layout.observerCount),
      slots: carve(
        &cursor, ObserverSlot.self,
        Layout.observerCount * KernelObserverSpace.observersPerObject),
      index: carve(&cursor, ObserverBucket.self, Layout.observerBuckets))
  else { fail("LIBTESSERA-PROBE-FAILED observer space\n") }
  observers.initializeElement(at: 0, to: observerSpace)

  // The timer pool, built over the same object and port spaces. One shard
  // is exact for the probe's one CPU; one table slot holds its one arming.
  let timers = carve(&cursor, KernelTimerSpace.self, 1)
  guard
    let timerSpace = KernelTimerSpace(
      objects: UnsafePointer(space.baseAddress!), koids: UnsafePointer(koids.baseAddress!),
      timerRecords: carve(&cursor, TimerRecord.self, Layout.timerCount),
      timerHeaders: carve(&cursor, ObjectHeader.self, Layout.timerCount),
      timerIndex: carve(&cursor, Int.self, Layout.timerIndexCount),
      timerAccounts: carve(&cursor, TimerProcessAccount.self, 1),
      timerShards: carve(&cursor, TimerShard.self, Layout.timerShards),
      timerTables: carve(&cursor, TimerTable.self, Layout.timerShards),
      perShard: Layout.timerCount,
      timerSlots: carve(&cursor, TimerSlot.self, Layout.timerCount))
  else { fail("LIBTESSERA-PROBE-FAILED timer space\n") }
  timers.initializeElement(at: 0, to: timerSpace)

  // The job tree with its root, and the one process in it.
  let nodes = carve(&cursor, JobNode.self, Layout.jobCount)
  nodes.initialize(repeating: JobNode())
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
      jobMembers: members, jobSlots: carve(&cursor, JobSlot.self, Layout.jobCount),
      jobHeaders: carve(&cursor, ObjectHeader.self, Layout.jobCount),
      jobOfNode: carve(&cursor, Int.self, Layout.jobCount),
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

  // The memory-object pool and the process's address space. The backing
  // pages are memory of the process image's own range, after the shared
  // pages: what a memory object holds is memory the process can reach,
  // which is what a ring-backed port's rings are made of. The space's
  // fixed records stay in the slab of the machine's kernel region, whose
  // first pages are no longer the backing store. Sixteen pages of four
  // kilobytes on every target keep the pool small; the address space
  // takes the target's own page size.
  var slabCursor = 0
  // The grant drops the privileged-access isolation bits with the counter
  // access: privileged code reaching the backing store directly is this
  // machine's memory model from here on.
  grantCounter()
  guard let backingStart = UnsafeMutableRawPointer(
    bitPattern: UInt(imageBase() + Published.backingOffset))
  else { fail("LIBTESSERA-PROBE-FAILED memory backing\n") }
  let memoryBytes = UnsafeMutableRawBufferPointer(
    start: backingStart, count: Layout.memoryBackingPages * 4096)
  memoryBytes.initializeMemory(as: UInt8.self, repeating: 0)
  let memoryObjectIndex = memoryCarve(&slabCursor, MemoryObjectSpaceIndex.self, 1)
  memoryObjectIndex.initializeElement(at: 0, to: MemoryObjectSpaceIndex())
  guard
    let memoryObjects = MemoryObjectSpace(
      objects: memoryCarve(&slabCursor, MemoryObjectRecord.self, Layout.memoryObjectCount),
      entries: memoryCarve(
        &slabCursor, MemoryObjectPage.self, Layout.memoryObjectCount * Layout.memoryPageCapacity),
      pages: memoryCarve(&slabCursor, MemoryPageSlot.self, Layout.memoryBackingPages),
      bytes: memoryBytes, index: memoryObjectIndex.baseAddress!,
      pageCapacity: Layout.memoryPageCapacity, pageSize: 4096)
  else { fail("LIBTESSERA-PROBE-FAILED memory object space\n") }
  let addressIndex = memoryCarve(&slabCursor, UserAddressSpaceIndex.self, 1)
  addressIndex.initializeElement(at: 0, to: UserAddressSpaceIndex())
  #if arch(arm64)
    let memoryArchitecture = MemoryArchitecture.aarch64
  #elseif arch(x86_64)
    let memoryArchitecture = MemoryArchitecture.x64
  #elseif arch(riscv64)
    let memoryArchitecture = MemoryArchitecture.rv64
  #endif
  guard
    let memoryAddressSpace = UserAddressSpace(
      mappings: memoryCarve(&slabCursor, MappingRecord.self, Layout.memoryMappingCount),
      reservations: memoryCarve(&slabCursor, ReservationRecord.self, Layout.memoryReservationCount),
      index: addressIndex.baseAddress!, architecture: memoryArchitecture, userBits: 47)
  else { fail("LIBTESSERA-PROBE-FAILED memory address space\n") }
  let memorySpacePointer = memoryCarve(&slabCursor, UserAddressSpace.self, 1)
  memorySpacePointer.initializeElement(at: 0, to: memoryAddressSpace)
  let memoryCompositionPointer = memoryCarve(&slabCursor, MemoryComposition.self, 1)
  memoryCompositionPointer.initializeElement(
    at: 0,
    to: MemoryComposition(
      objects: memoryObjects,
      bindings: memoryCarve(&slabCursor, MemoryComposition.Binding.self, Layout.memoryBindingCount),
      internalObjects: memoryCarve(
        &slabCursor, MemoryComposition.InternalObject.self, Layout.memoryInternalCount),
      backingProviders: nil))
  let memoryHeaders = memoryCarve(&slabCursor, ObjectHeader.self, Layout.memoryBindingCount)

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
      clocks: startClocks(process: process), object: object.baseAddress!, space: space.baseAddress!, channels: channels.baseAddress!,
      ports: ports.baseAddress!, observers: observers.baseAddress!, tasks: tasks.baseAddress!,
      bounceBytes: UnsafeMutableRawBufferPointer(carve(&cursor, UInt8.self, Layout.channelBytes)),
      bounceNames: carve(&cursor, UInt64.self, Layout.messageHandles), process: process,
      scratch: carve(&cursor, UInt64.self, Layout.scratchWords),
      record: UnsafeMutableRawBufferPointer(carve(&cursor, UInt8.self, Layout.recordBytes)),
      koids: koids.baseAddress!, memoryComposition: memoryCompositionPointer.baseAddress!,
      memorySpace: memorySpacePointer.baseAddress!, memoryHeaders: memoryHeaders,
      timers: timers.baseAddress!))

  let installed = process.pointee.withTable(
    space: UnsafePointer(space.baseAddress!), machine: ProbeMachine()
  ) { table, _ in
    table.install(UnsafePointer(object.baseAddress!), rights: TarwinRights.defaultCreated)
  }
  guard case .installed(let name) = installed else {
    fail("LIBTESSERA-PROBE-FAILED first handle\n")
  }
  // The process also starts with a handle to its job. The boot code hands
  // over one name in a register; this one waits in the image header's
  // verdict word, which the process reads before it reports anything. Unlike
  // the startup capabilities below it is not consumed by the bootstrap
  // message: the probe's job-call checks keep using this inherited name.
  let job = process.pointee.withTable(
    space: UnsafePointer(space.baseAddress!), machine: ProbeMachine()
  ) { table, _ in
    table.install(tasks[0].rootJob, rights: TarwinRights.defaultCreated)
  }
  guard case .installed(let jobName) = job,
    unprivileged().storeUserWord(jobName, to: imageBase() + 24)
  else { fail("LIBTESSERA-PROBE-FAILED job handle\n") }

  // The launch Memory of the bootstrap: one page whose first bytes are the
  // strict helper encoding of two arguments, followed by the absent URL,
  // intent and working-directory hint and the empty locale. Writing it here
  // exercises the same object publication path a launcher-mediated boot
  // uses before the process's first instruction.
  let startupContext = ProbeMemoryContext(
    state: Layout.state,
    calls: KernelCallContext(
      space: UnsafePointer(space.baseAddress!), process: process, machine: ProbeMachine()))
  guard let launchBinding = startupContext.memory.reserveBinding(options: 0),
    let launchObject = startupContext.memory.objects.create(kind: .anonymous, pages: 1)
  else { fail("LIBTESSERA-PROBE-FAILED startup memory\n") }
  startupContext.memory.attachReservedObject(launchBinding, object: launchObject)
  var launchBytes = InlineArray<88, UInt8>(repeating: 0)
  func putLaunchWord(_ value: UInt64, at offset: Int, into bytes: inout InlineArray<88, UInt8>) {
    for index in 0..<8 {
      bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * index))
    }
  }
  func putLaunchText(_ text: StaticString, at offset: Int, into bytes: inout InlineArray<88, UInt8>) {
    for index in 0..<text.utf8CodeUnitCount { bytes[offset + index] = text.utf8Start[index] }
  }
  // Reason cold, two arguments, then their length-prefixed padded blobs.
  // Everything after byte 56 is already zero: absent optionals and the
  // empty locale are the four zero words the encoding defines.
  putLaunchWord(2, at: 8, into: &launchBytes)
  putLaunchWord(5, at: 16, into: &launchBytes)
  putLaunchText("probe", at: 24, into: &launchBytes)
  putLaunchWord(9, at: 32, into: &launchBytes)
  putLaunchText("--startup", at: 40, into: &launchBytes)
  guard let launchMinted = startupContext.mintMemory(
    rights: TarwinRights.inspect | TarwinRights.read),
    startupContext.memory.publishBinding(launchBinding, koid: launchMinted.koid)
  else { fail("LIBTESSERA-PROBE-FAILED startup memory publication\n") }
  let launchWritten = withUnsafeBytes(of: &launchBytes) { bytes in
    startupContext.writeMemoryObject(launchObject, offset: 0, from: bytes)
  }
  guard launchWritten else { fail("LIBTESSERA-PROBE-FAILED startup memory write\n") }

  // The process's entitlement Memory is the second startup object. Its two
  // entries are in the strict sorted order the lookup relies on: one valued
  // wake entitlement and one realtime entitlement that is present without a
  // value. The bytes are wire format v1 outside a channel message.
  guard let entitlementBinding = startupContext.memory.reserveBinding(options: 0),
    let entitlementObject = startupContext.memory.objects.create(kind: .anonymous, pages: 1)
  else { fail("LIBTESSERA-PROBE-FAILED entitlement memory\n") }
  startupContext.memory.attachReservedObject(entitlementBinding, object: entitlementObject)
  var entitlementBytes = InlineArray<104, UInt8>(repeating: 0)
  func putEntitlementWord(
    _ value: UInt64, at offset: Int, into bytes: inout InlineArray<104, UInt8>
  ) {
    for index in 0..<8 {
      bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * index))
    }
  }
  func putEntitlementText(
    _ text: StaticString, at offset: Int, into bytes: inout InlineArray<104, UInt8>
  ) {
    for index in 0..<text.utf8CodeUnitCount { bytes[offset + index] = text.utf8Start[index] }
  }
  putEntitlementWord(2, at: 0, into: &entitlementBytes)
  putEntitlementWord(18, at: 8, into: &entitlementBytes)
  putEntitlementText("tessera.power.wake", at: 16, into: &entitlementBytes)
  putEntitlementWord(1, at: 40, into: &entitlementBytes)
  putEntitlementWord(1, at: 48, into: &entitlementBytes)
  entitlementBytes[56] = 1
  putEntitlementWord(23, at: 64, into: &entitlementBytes)
  putEntitlementText("tessera.thread.realtime", at: 72, into: &entitlementBytes)
  // The second entry's absent-value word at byte 96 is already zero.
  guard let entitlementMinted = startupContext.mintMemory(
    rights: TarwinRights.inspect | TarwinRights.read),
    startupContext.memory.publishBinding(entitlementBinding, koid: entitlementMinted.koid)
  else { fail("LIBTESSERA-PROBE-FAILED entitlement publication\n") }
  let entitlementWritten = withUnsafeBytes(of: &entitlementBytes) { bytes in
    startupContext.writeMemoryObject(entitlementObject, offset: 0, from: bytes)
  }
  guard entitlementWritten else { fail("LIBTESSERA-PROBE-FAILED entitlement write\n") }

  // The private bootstrap channel and its one startup message. End B is the
  // process's first handle; the executable node and startup Memory objects
  // are moved out of its not-yet-running table with kernel authority,
  // exactly once, and the channel delivers them back as initial capabilities.
  guard let bootstrapSlot = channels[0].create(ownerJob: process.pointee.job)
  else { fail("LIBTESSERA-PROBE-FAILED bootstrap channel\n") }
  let bootstrapEnds = channels[0].ends(of: bootstrapSlot)
  guard let identity = StartupIdentity(
    flags: 0, app: 0, process: process.pointee.koid, job: process.pointee.job)
  else { fail("LIBTESSERA-PROBE-FAILED startup identity\n") }
  var startupTags = InlineArray<3, UInt32>(repeating: 0)
  startupTags[0] = 14  // StartupTag.executable
  startupTags[1] = 8  // StartupTag.launch
  startupTags[2] = 7  // StartupTag.entitlements
  var startupBytes = InlineArray<72, UInt8>(repeating: 0)
  let startupSize = withUnsafeMutableBytes(of: &startupBytes) { bytes in
    withUnsafeBytes(of: &startupTags) { tagBytes in
      identity.encode(tags: tagBytes.bindMemory(to: UInt32.self), into: bytes)
    }
  }
  guard startupSize == 72 else { fail("LIBTESSERA-PROBE-FAILED startup encoding\n") }
  var startupNames = InlineArray<3, UInt64>(repeating: 0)
  startupNames[0] = name
  startupNames[1] = launchMinted.handle
  startupNames[2] = entitlementMinted.handle
  var bootstrapName: UInt64 = 0
  var startupWritten = false
  process.pointee.withTable(
    space: UnsafePointer(space.baseAddress!), machine: ProbeMachine()
  ) { table, retirement in
    guard case .installed(let endpointName) = table.install(
      bootstrapEnds.b, rights: TarwinRights.read)
    else { return }
    bootstrapName = endpointName
    let status = withUnsafeBytes(of: &startupBytes) { messageBytes in
      withUnsafeBytes(of: &startupNames) { nameBytes in
        channels[0].withPair(bootstrapEnds.a) { pair in
          pair.sendKernelStartup(
            from: .a, UnsafeRawBufferPointer(rebasing: messageBytes[..<72]),
            names: nameBytes.bindMemory(to: UInt64.self), table: &table,
            invalidate: { retirement.invalidate($0) }, retire: { retirement.retire($0) },
            notify: { _ in })
        }
      }
    }
    startupWritten = status == .ok
  }
  guard bootstrapName != 0, startupWritten else {
    fail("LIBTESSERA-PROBE-FAILED startup write\n")
  }
  channels[0].publish(bootstrapSlot) { ProbeMachine().destroy($0) }
  // Finish the launcher end's destruction before the process starts: its
  // close is already visible when the startup message has been drained, as
  // it is from a launcher-mediated bootstrap channel.
  var bootstrapSettlement = ChannelContext(
    calls: KernelCallContext(
      space: UnsafePointer(space.baseAddress!), process: process, machine: ProbeMachine()),
    channels: UnsafePointer(channels.baseAddress!), transfers: ChannelWriteNoPageTransfers())
  bootstrapSettlement.settle()
  return bootstrapName
}

/// The verdict word the process left in its image header.
func processVerdict() -> UInt64 {
  guard let word = unprivileged().loadUserWord(from: imageBase() + 24) else {
    fail("LIBTESSERA-PROBE-FAILED image header unreadable\n")
  }
  return word
}

let userPassVerdict: UInt64 = 0x5441_5257_494e_4f4b

/// The canonical user-trace wire constants of Tarwin section 28.2, repeated
/// here rather than imported from LibTessera so the kernel half's comparison
/// is evidence independent of the implementation the process ran.
enum ProbeTraceWire {
  static let magic: UInt32 = 0x5254_5554
  static let version: UInt16 = 1
  static let recordBytes = 256
  static let kindOffset = 1
  static let categoryCountOffset = 3
  static let nameCountOffset = 4
  static let phaseOffset = 5
  static let argumentCountOffset = 6
  static let monotonicOffset = 8
  static let valueOffset = 16
  static let payloadOffset = 32
  static let pageBytes: UInt64 = 4096
  static let headOffset: UInt64 = 64
  static let tailOffset: UInt64 = 128
  static let droppedOffset: UInt64 = 192
  static let recordsOffset: UInt64 = 4096
}

/// One byte of the process's memory, with an unreadable byte being probe
/// harness failure rather than trace evidence.
func traceUserByte(_ address: UInt64) -> UInt8 {
  guard let byte = unprivileged().loadUserByte(from: address) else {
    fail("LIBTESSERA-PROBE-FAILED trace memory unreadable\n")
  }
  return byte
}

func traceUser16(_ address: UInt64) -> UInt16 {
  UInt16(traceUserByte(address)) | UInt16(traceUserByte(address + 1)) << 8
}

func traceUser32(_ address: UInt64) -> UInt32 {
  UInt32(traceUserByte(address)) | UInt32(traceUserByte(address + 1)) << 8
    | UInt32(traceUserByte(address + 2)) << 16 | UInt32(traceUserByte(address + 3)) << 24
}

func traceUser64(_ bytes: UnsafeRawBufferPointer, _ offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 { value |= UInt64(bytes[offset + index]) << (index * 8) }
  return value
}

func traceUser16(_ bytes: UnsafeRawBufferPointer, _ offset: Int) -> UInt16 {
  UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
}

/// Whether the two 64-byte control blocks the process used as owner and
/// foreign trace identities retain exactly their invariant self pointers.
func traceThreadControlBlocksValid() -> Bool {
  let start = imageBase() + Published.traceThreadControlBlockOffset
  for slot in 0..<2 {
    let block = start + UInt64(slot * 64)
    guard let selfPointer = unprivileged().loadUserWord(from: block),
      selfPointer == block
    else { return false }
    for byte in 8..<64 {
      guard traceUserByte(block + UInt64(byte)) == 0 else { return false }
    }
  }
  return true
}

/// Whether the bitmap is exactly the probe's publication: every word zero
/// except the one bit of the enabled category.
func traceEnableMapValid() -> Bool {
  let base = imageBase() + Published.traceEnableMapOffset
  let bit = Script.traceEnableBit()
  for word in 0..<(Published.traceEnableMapBytes / 8) {
    guard let value = unprivileged().loadUserWord(from: base + UInt64(word * 8)) else {
      fail("LIBTESSERA-PROBE-FAILED trace bitmap unreadable\n")
    }
    let expected: UInt64 = word == Int(bit >> 6) ? 1 << (bit & 63) : 0
    guard value == expected else { return false }
  }
  return true
}

/// Whether one canonical record is byte-for-byte the event the process was
/// scripted to write. `name` and `arguments` supply the expected bytes when
/// their counts are nonzero; a count of zero compares no bytes of either.
func traceRecordMatches(
  ringOffset: UInt64, _ index: UInt64, kind: UInt8, name: StaticString, nameCount: Int,
  arguments: StaticString, argumentCount: Int, phase: UInt8, value: UInt64,
  previousTime: inout UInt64
) -> Bool {
  let address = imageBase() + ringOffset + ProbeTraceWire.recordsOffset
    + index * UInt64(ProbeTraceWire.recordBytes)
  var storage = InlineArray<256, UInt8>(repeating: 0)
  var loaded = false
  withUnsafeMutableBytes(of: &storage) { bytes in
    loaded = unprivileged().loadUserBytes(from: address, into: bytes)
  }
  guard loaded else { fail("LIBTESSERA-PROBE-FAILED trace record unreadable\n") }
  return withUnsafeBytes(of: &storage) { bytes in
    let record = UnsafeRawBufferPointer(bytes)
    let category = Script.traceCategory
    guard record[0] == 1,
      record[ProbeTraceWire.kindOffset] == kind, record[2] == 0,
      record[ProbeTraceWire.categoryCountOffset] == UInt8(category.utf8CodeUnitCount),
      record[ProbeTraceWire.nameCountOffset] == UInt8(nameCount),
      record[ProbeTraceWire.phaseOffset] == phase,
      traceUser16(record, ProbeTraceWire.argumentCountOffset) == UInt16(argumentCount),
      traceUser64(record, 24) == 0
    else { return false }
    let time = traceUser64(record, ProbeTraceWire.monotonicOffset)
    guard time != 0, time >= previousTime else { return false }
    previousTime = time
    guard traceUser64(record, ProbeTraceWire.valueOffset) == value else { return false }

    var at = ProbeTraceWire.payloadOffset
    for index in 0..<category.utf8CodeUnitCount {
      guard record[at + index] == category.utf8Start[index] else { return false }
    }
    at += category.utf8CodeUnitCount
    for index in 0..<nameCount {
      guard record[at + index] == name.utf8Start[index] else { return false }
    }
    at += nameCount
    for index in 0..<argumentCount {
      guard record[at + index] == arguments.utf8Start[index] else { return false }
    }
    at += argumentCount
    for index in at..<ProbeTraceWire.recordBytes where record[index] != 0 { return false }
    return true
  }
}

/// Whether one ring's first page is exactly the canonical header: the fixed
/// fields named by the format and zero everywhere outside the three counter
/// words. The counter values themselves are checked separately because the
/// probe rings expect different histories.
func traceHeaderValid(_ base: UInt64) -> Bool {
  guard traceUser32(base) == ProbeTraceWire.magic,
    traceUser16(base + 4) == ProbeTraceWire.version,
    traceUser16(base + 6) == UInt16(ProbeTraceWire.recordBytes),
    traceUser32(base + 8) == UInt32(Published.traceRingCapacity),
    traceUser32(base + 12) == 0
  else { return false }
  for offset in 16..<Int(ProbeTraceWire.pageBytes) {
    if (64..<72).contains(offset) || (128..<136).contains(offset)
      || (192..<200).contains(offset)
    {
      continue
    }
    guard traceUserByte(base + UInt64(offset)) == 0 else { return false }
  }
  return true
}

/// Whether every record slot after `produced` remains the zeroed memory ring
/// initialization published, with no stale or accidental bytes beyond the
/// exact records the process wrote.
func traceUnusedSlotsZero(_ base: UInt64, after produced: UInt64) -> Bool {
  var slot = produced
  while slot < Published.traceRingCapacity {
    let first = base + ProbeTraceWire.recordsOffset + slot * UInt64(ProbeTraceWire.recordBytes)
    for byte in 0..<ProbeTraceWire.recordBytes {
      guard traceUserByte(first + UInt64(byte)) == 0 else { return false }
    }
    slot += 1
  }
  return true
}

/// Whether the second ring holds exactly capacity instant records and its
/// shared header counts the one enabled event the full ring could not take.
func traceFullRingValid() -> Bool {
  let base = imageBase() + Published.traceFullRingOffset
  guard traceHeaderValid(base) else { return false }
  guard let head = unprivileged().loadUserWord(from: base + ProbeTraceWire.headOffset),
    let tail = unprivileged().loadUserWord(from: base + ProbeTraceWire.tailOffset),
    let dropped = unprivileged().loadUserWord(from: base + ProbeTraceWire.droppedOffset)
  else { fail("LIBTESSERA-PROBE-FAILED trace header unreadable\n") }
  guard head == Published.traceRingCapacity, tail == 0, dropped == 1 else { return false }
  var previous: UInt64 = 0
  for index in 0..<Published.traceRingCapacity {
    guard traceRecordMatches(
      ringOffset: Published.traceFullRingOffset,
      index, kind: 3, name: Script.traceInstantName,
      nameCount: Script.traceInstantName.utf8CodeUnitCount,
      arguments: Script.traceArguments, argumentCount: 0, phase: 0, value: 0,
      previousTime: &previous)
    else { return false }
  }
  return true
}

/// Whether reuse of consumed slot zero overwrote it with exactly the short
/// instant record while the consumed long records behind it remain byte-exact.
/// The rewritten slot is last in time even though it is first in memory.
func traceReuseRingValid() -> Bool {
  let base = imageBase() + Published.traceReuseRingOffset
  guard traceHeaderValid(base) else { return false }
  guard let head = unprivileged().loadUserWord(from: base + ProbeTraceWire.headOffset),
    let tail = unprivileged().loadUserWord(from: base + ProbeTraceWire.tailOffset),
    let dropped = unprivileged().loadUserWord(from: base + ProbeTraceWire.droppedOffset)
  else { fail("LIBTESSERA-PROBE-FAILED trace header unreadable\n") }
  guard head == Published.traceRingCapacity + 1, tail == Published.traceRingCapacity,
    dropped == 0
  else { return false }
  var previous: UInt64 = 0
  for index in 1..<Published.traceRingCapacity {
    guard traceRecordMatches(
      ringOffset: Published.traceReuseRingOffset,
      index, kind: 3, name: Script.traceLongInstantName,
      nameCount: Script.traceLongInstantName.utf8CodeUnitCount,
      arguments: Script.traceArguments,
      argumentCount: Script.traceArguments.utf8CodeUnitCount,
      phase: 0, value: 0, previousTime: &previous)
    else { return false }
  }
  return traceRecordMatches(
    ringOffset: Published.traceReuseRingOffset,
    0, kind: 3, name: Script.traceInstantName,
    nameCount: Script.traceInstantName.utf8CodeUnitCount,
    arguments: Script.traceArguments, argumentCount: 0, phase: 0, value: 0,
    previousTime: &previous)
}

/// Independent kernel evidence of the no-entry trace surface: the bitmap's
/// exact bits, the canonical header and producer/consumer/dropped words, and
/// one exact record of each kind in publication order.
func traceEvidenceValid() -> Bool {
  guard traceThreadControlBlocksValid(), traceEnableMapValid() else { return false }
  let base = imageBase() + Published.traceRingOffset
  guard traceHeaderValid(base) else { return false }
  guard let head = unprivileged().loadUserWord(from: base + ProbeTraceWire.headOffset),
    let tail = unprivileged().loadUserWord(from: base + ProbeTraceWire.tailOffset),
    let dropped = unprivileged().loadUserWord(from: base + ProbeTraceWire.droppedOffset)
  else { fail("LIBTESSERA-PROBE-FAILED trace header unreadable\n") }
  guard head == Script.traceEventCount, tail == 0, dropped == 0 else { return false }

  var previous: UInt64 = 0
  return traceRecordMatches(
    ringOffset: Published.traceRingOffset,
    0, kind: 1, name: Script.traceSliceName, nameCount: Script.traceSliceName.utf8CodeUnitCount,
    arguments: Script.traceArguments, argumentCount: Script.traceArguments.utf8CodeUnitCount,
    phase: 0, value: 0, previousTime: &previous)
    && traceRecordMatches(
      ringOffset: Published.traceRingOffset,
      1, kind: 3, name: Script.traceInstantName,
      nameCount: Script.traceInstantName.utf8CodeUnitCount,
      arguments: Script.traceArguments, argumentCount: 0, phase: 0, value: 0,
      previousTime: &previous)
    && traceRecordMatches(
      ringOffset: Published.traceRingOffset,
      2, kind: 4, name: Script.traceCounterName,
      nameCount: Script.traceCounterName.utf8CodeUnitCount,
      arguments: Script.traceArguments, argumentCount: 0, phase: 0,
      value: UInt64(bitPattern: Script.traceCounterValue), previousTime: &previous)
    && traceRecordMatches(
      ringOffset: Published.traceRingOffset,
      3, kind: 5, name: Script.traceFlowName,
      nameCount: Script.traceFlowName.utf8CodeUnitCount,
      arguments: Script.traceArguments, argumentCount: 0, phase: 1,
      value: Script.traceFlowId, previousTime: &previous)
    && traceRecordMatches(
      ringOffset: Published.traceRingOffset,
      4, kind: 2, name: Script.traceSliceName, nameCount: 0,
      arguments: Script.traceArguments, argumentCount: 0, phase: 0, value: 0,
      previousTime: &previous)
    && traceUnusedSlotsZero(base, after: Script.traceEventCount)
    && traceFullRingValid()
    && traceReuseRingValid()
}

/// The process ended on a system-call instruction outside LibTessera
/// (`TARWIN-S0001`), the probe's planned last step. The verdict it left and
/// the kernel's own record of its calls must agree.
func processTerminatedForOrigin() -> Never {
  let state = Layout.state
  let verdict = processVerdict()
  // A failed check left its number; a pass left the pass word plus the
  // number of times LibTessera entered the kernel.
  // Every minted memory object was destroyed and every pool header is
  // free again: nothing the process opened outlives it.
  guard state.pointee.memoryObjectsMinted == state.pointee.memoryObjectsDestroyed,
    state.pointee.memoryBindingsRetired == state.pointee.memoryObjectsMinted,
    state.pointee.memoryObjectsMinted > 0, state.pointee.memoryHeaderUsed == 0
  else { fail("LIBTESSERA-PROBE-FAILED memory objects\n") }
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
  // Every handle the process held is closed but its own name from
  // `Process.current`, which is borrowed and not the process's to close. The
  // node, another part of the kernel's object, lost its last handle once and
  // was reported to its owner; the kernel still holds it, so it was not
  // destroyed.
  let handlesLeft = state.pointee.process.pointee.withTable(
    space: UnsafePointer(state.pointee.space), machine: ProbeMachine()
  ) { table, _ in table.count }
  guard state.pointee.lastClosed == 1, state.pointee.destroyed == 0,
    state.pointee.object.pointee.handleReferenceCount == 0, handlesLeft == 1
  else { fail("LIBTESSERA-PROBE-FAILED handles after the calls\n") }
  // The events' last references went with their handles, so every slot of
  // the pool comes back once the read epoch has turned; their signal words
  // changed on the way. The job the process made went the same way when its
  // last handle was closed, and the root job, which the kernel holds, stays.
  let space = state.pointee.space
  var turns = 0
  while space.pointee.reclaimer.outstandingCount != 0, turns < 8 {
    space.pointee.reclaim(limit: Layout.eventCount + Layout.jobCount)
    turns += 1
  }
  guard space.pointee.eventCount == 0, state.pointee.publications > 0 else {
    fail("LIBTESSERA-PROBE-FAILED event state after the calls\n")
  }
  guard state.pointee.tasks.pointee.jobCount == 1, state.pointee.tasks.pointee.processCount == 1,
    state.pointee.tasks.pointee.rootJob.pointee.handleReferenceCount == 0
  else { fail("LIBTESSERA-PROBE-FAILED job state after the calls\n") }
  // Both ends of every channel were closed, so each was destroyed with the
  // messages it still held and its slot comes back the same way.
  let channels = state.pointee.channels
  turns = 0
  while channels.pointee.retiredCount != 0, turns < 8 {
    channels.pointee.reclaim()
    turns += 1
  }
  guard channels.pointee.channelCount == 0, channels.pointee.pendingCount == 0,
    channels.pointee.retiredCount == 0
  else { fail("LIBTESSERA-PROBE-FAILED channel state after the calls\n") }
  // The port's last handle was closed: settling shuts it and gives its
  // slot back once the read epoch moved on.
  let ports = state.pointee.ports
  let context = KernelCallContext(
    space: UnsafePointer(space), process: state.pointee.process, machine: ProbeMachine())
  turns = 0
  while ports.pointee.pendingCount != 0 || ports.pointee.retiredCount != 0, turns < 8 {
    PortContext(calls: context, ports: UnsafePointer(ports)).settle()
    ports.pointee.reclaim()
    turns += 1
  }
  guard ports.pointee.portCount == 0, ports.pointee.pendingCount == 0,
    ports.pointee.retiredCount == 0
  else { fail("LIBTESSERA-PROBE-FAILED port state after the calls\n") }
  // The ring-backed port's death released its pin of the memory object's
  // frames; a pin that outlives its port is the leak section 10.5 forbids.
  guard state.pointee.ringPinPages == 0, state.pointee.ringPinKoid == 0
  else { fail("LIBTESSERA-PROBE-FAILED ring pin after the calls\n") }
  serviceTimers()
  turns = 0
  while state.pointee.timers.pointee.retiredCount != 0, turns < 8 {
    state.pointee.timers.pointee.reclaim()
    turns += 1
  }
  guard state.pointee.timers.pointee.timerCount == 0,
    state.pointee.timers.pointee.pendingCount == 0,
    state.pointee.timers.pointee.retiredCount == 0
  else { fail("LIBTESSERA-PROBE-FAILED timer state after the calls\n") }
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
  guard state.pointee.clockReads == Script.clockReads else {
    fail("LIBTESSERA-PROBE-FAILED clock reads differ\n")
  }
  guard state.pointee.randomSeeds == Script.randomSeeds else {
    fail("LIBTESSERA-PROBE-FAILED random seeds differ\n")
  }
  // The no-entry trace surface left exactly the enabled bitmap, canonical
  // headers, five one-of-each-kind records, the full ring's dropped count
  // and the reused slot's overwritten bytes the process was scripted to
  // publish. Wrong-thread, disabled and malformed writes are absent from
  // those byte-exact counts rather than represented in them.
  guard traceEvidenceValid() else { fail("LIBTESSERA-PROBE-FAILED trace ring differs\n") }
  finish(passLine.utf8Start, 0)
}

let passLine: StaticString = "LIBTESSERA-PROBE-PASSED\n"

/// LibTessera's executable range, as the loader would record it (§10.1).
func libraryCode() -> Range<UInt64> {
  guard let begin = unprivileged().loadUserWord(from: imageBase() + 8),
    let end = unprivileged().loadUserWord(from: imageBase() + 16), begin < end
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
