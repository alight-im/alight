import GuestSuite
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall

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

/// One process with two threads on one processor. A thread that parks gives
/// the processor to the other one (`whileParked`), which is what makes a wait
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
  var space: UnsafeMutablePointer<KernelObjectSpace>
  var tasks: UnsafeMutablePointer<KernelTaskSpace>
  var process: UnsafeMutablePointer<ProcessCallState>?
  let scratch: UnsafeMutableBufferPointer<UInt64>
  private var storage: [UnsafeMutableRawPointer] = []

  static let threads = 2
  static let cells = 12
  static let events = 8

  func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let bytes = MemoryLayout<T>.stride * count
    let raw = UnsafeMutableRawPointer.allocate(
      byteCount: bytes, alignment: max(MemoryLayout<T>.alignment, 16))
    raw.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
    storage.append(raw)
    return UnsafeMutableBufferPointer(start: raw.assumingMemoryBound(to: T.self), count: count)
  }

  init?() {
    let user = UnsafeMutableRawPointer.allocate(byteCount: 8192, alignment: 4096)
    user.initializeMemory(as: UInt8.self, repeating: 0, count: 8192)
    userBase = UInt64(UInt(bitPattern: user))
    userBytes = 8192
    scratch = .allocate(capacity: 16)
    scratch.initialize(repeating: 0)
    space = .allocate(capacity: 1)
    tasks = .allocate(capacity: 1)
    storage.append(user)
    storage.append(UnsafeMutableRawPointer(scratch.baseAddress!))
    storage.append(UnsafeMutableRawPointer(space))
    storage.append(UnsafeMutableRawPointer(tasks))

    let koids = slab(KoidSource.self, 1)
    koids.initializeElement(at: 0, to: KoidSource())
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

    let nodes = slab(JobNode.self, 1)
    nodes.initializeElement(at: 0, to: JobNode())
    let members = slab(JobMember.self, 1)
    members.initializeElement(at: 0, to: JobMember())
    let limits = JobLimits(
      processes: 1, threadsPerProcess: UInt32(CallWorld.threads),
      handlesPerProcess: UInt32(CallWorld.cells), footprint: .max, cpuShare: 100, maxQos: 5,
      jetsamBand: 6, ioRank: 0, entitlements: 0, denials: 0, killOnClose: false)
    guard
      let taskSpace = KernelTaskSpace(
        space: UnsafePointer(space), rootLimits: limits, jobNodes: nodes, jobMembers: members,
        jobSlots: slab(JobSlot.self, 1), jobHeaders: slab(ObjectHeader.self, 1),
        jobOfNode: slab(Int.self, 1), processSlots: slab(ProcessSlot.self, 1),
        processHeaders: slab(ObjectHeader.self, 1),
        processStates: slab(ProcessCallState.self, 1), processOfMember: slab(Int.self, 1))
    else { return nil }
    tasks.initialize(to: taskSpace)
    space.pointee.bind(tasks: tasks)
    let threads = slab(ThreadSlot.self, CallWorld.threads)
    for index in threads.indices { threads.initializeElement(at: index, to: ThreadSlot()) }
    process = tasks.pointee.createProcess(
      in: tasks.pointee.rootJob, threads: threads,
      cells: slab(HandleCell.self, CallWorld.cells), salt: 7,
      machine: CallGuestMachine(world: self, threadSlot: 0))
    if process == nil { return nil }
  }

  func release() {
    for pointer in storage { pointer.deallocate() }
    storage.removeAll()
  }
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

private struct CallGuestMachine: CallMachine {
  let world: CallWorld
  let threadSlot: Int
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
  ) -> ObjectInfoOutcome { .unsupported }
  func destroy(_ header: UnsafePointer<ObjectHeader>) {}
  func lastHandleClosed(koid: UInt64, kind: UInt32) {}
  func invalidated(process: UInt64, name: UInt64) {}
  func signalsChanged(_ object: UnsafePointer<ObjectHeader>) { world.signalChanges += 1 }
  func kick(process: UnsafeMutablePointer<ProcessCallState>) {}
  func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
  func exitCurrentThread(code: Int64) {}
  func terminated(process: UnsafeMutablePointer<ProcessCallState>) {}
  // No thread space is bound, so no thread object is created or changed.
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

private typealias CallContext = KernelCallContext<CallGuestMachine>

/// The composition: each provider owns its call numbers, and the adapter
/// around them copies an argument block that did not fit in registers.
private typealias Composition = UserCopyProvider<
  CallProviderRouter<
    HandleCalls<CallContext>,
    CallProviderRouter<
      EventCalls<CallContext>,
      CallProviderRouter<
        ObjectWaitCalls<CallContext>,
        CallProviderRouter<
          WaitCalls<CallContext>, ProcessCurrentCalls<KernelTaskContext<CallGuestMachine>>
        >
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

  func composition(_ thread: Int) -> Composition {
    let machine = CallGuestMachine(world: world, threadSlot: thread)
    let context = KernelCallContext(
      space: UnsafePointer(world.space), process: process, machine: machine)
    let tasks = KernelTaskContext(
      tasks: world.tasks, process: process, thread: 0, machine: machine)
    return UserCopyProvider(
      domain: CallProviderRouter(
        first: HandleCalls(context: context),
        second: CallProviderRouter(
          first: EventCalls(context: context),
          second: CallProviderRouter(
            first: ObjectWaitCalls(context: context),
            second: CallProviderRouter(
              first: WaitCalls(context: context),
              second: ProcessCurrentCalls(context: tasks))))),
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
    return dispatchCall(
      isa: Calls.isa, savedPC: savedPC, libraryCode: libraryCode, userRange: user..<userEnd,
      number: number, registers: registers, scratch: world.scratch, provider: &provider)
  }

  func call(
    _ number: UInt64, _ a0: UInt64 = 0, _ a1: UInt64 = 0, _ a2: UInt64 = 0, _ a3: UInt64 = 0,
    thread: Int = 0
  ) -> CallResult {
    switch dispatch(number, CallRegisters(a0, a1, a2, a3), thread: thread) {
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
  func settle() {
    var turns = 0
    while world.space.pointee.reclaimer.outstandingCount != 0, turns < 64 {
      world.space.pointee.reclaim(limit: CallWorld.events)
      turns &+= 1
    }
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
  case TarwinCall.processCurrent:
    let before = k.handles
    let made = k.call(TarwinCall.processCurrent)
    guard k.ok(made), made.first != 0, let named = k.info(made.first) else { return false }
    return named.kind == UInt64(TarwinKind.process) && named.koid == k.process.pointee.koid
      && k.handles == before + 1 && k.close([made.first])
  default:
    return nil
  }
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
  context.expect(
    k.handles == 0 && world.space.pointee.eventCount == 0,
    "the handle table and the event pool are empty after the calls")
  world.release()
  if !healthy { context.markFailed() }
}

func systemCallCases() -> [GuestCase] {
  [
    GuestCase("syscall.valid-index") { context in systemCalls(&context, valid: true) },
    GuestCase("syscall.invalid-index") { context in systemCalls(&context, valid: false) },
  ]
}
