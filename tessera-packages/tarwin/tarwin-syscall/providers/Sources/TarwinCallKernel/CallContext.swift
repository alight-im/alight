import Synchronization
import TarwinABI
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall

/// What the call layer keeps for one process (Tarwin §11): its lifecycle and
/// threads, its handle table, and the lock that serializes both the table's
/// writers (Tarwin §9.3) and the lifecycle. Lookups do not take the lock;
/// they run in the object space's read epoch. A process is made by
/// `KernelTaskSpace.createProcess` and lives in that space's storage.
@safe
public struct ProcessCallState: ~Copyable {
  var execution: ProcessExecution
  let reader: HandleReadView
  let lock = KernelSpinLock(class: .callProcess)
  let tasks: UnsafeMutablePointer<KernelTaskSpace>
  // The job-policy generation the table's limit was last narrowed under.
  var policySeen: UInt64 = 0
  /// The process object's koid: the owner of the names in the table.
  public let koid: UInt64
  /// The koid of the job new objects of this process are charged to.
  public let job: UInt64
  /// What the Launcher recorded when it created the process (Tarwin §11.2
  /// step 1), and the main thread it was given; both are zero for a process
  /// the kernel made itself. Written once, before any handle names the
  /// process.
  public internal(set) var identity = ProcessIdentity()
  public internal(set) var mainThread: UInt64 = 0
  /// The address range of LibTessera's executable code in this process, the
  /// one interval a system-call instruction may be issued from (Tarwin
  /// §10.1), as the machine recorded it in the process's image. Written
  /// once, before any handle names the process; nil for a process whose
  /// image recorded none. The composition's trap entry passes it to
  /// `dispatchCall` as `libraryCode` on every system-call trap of a thread
  /// of this process, treating nil as an empty range, so an instruction
  /// outside the range — any instruction, when none was recorded — ends the
  /// process with `TARWIN-S0001` instead of reaching a provider.
  public internal(set) var systemCallRange: Range<UInt64>?

  /// Record the process's LibTessera system-call range (Tarwin §10.1).
  /// `Process.create` does it from the image's record; a composition calls
  /// this itself for a process it makes without the Launcher call — the
  /// first process of the boot — before the process's first trap. The range
  /// is write-once: a process's LibTessera mapping does not move for its
  /// lifetime, so a second recording is refused and the first stands.
  /// False when a range was already recorded.
  // Invariant: `self` is the caller's pinned process state. Written before
  // the process runs, so no ordering with the trap entry's reads is needed.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func recordSystemCallRange(_ range: Range<UInt64>) -> Bool {
    if systemCallRange != nil { return false }
    systemCallRange = range
    return true
  }
  /// The `Process.launch` requests of this process the Launcher has not
  /// answered yet (the launch space bounds them per process).
  public let pendingLaunches = Atomic<UInt32>(0)
  /// Nonzero once process termination has claimed the right to win every
  /// unanswered-launch publication race. The launch package writes it once
  /// before walking `launchChainHead`; a concurrent `Launch.next` checks it
  /// while publishing a requeue or taken transition, so a record that was
  /// momentarily being delivered cannot re-enter a state nobody will cancel.
  public let launchTermination = Atomic<UInt32>(0)
  /// Head of the launch space's intrusive chain of this process's
  /// unanswered launch records, or -1. The launch package owns the value;
  /// it is read and written only under `KernelLaunchSpace.lock`, and the
  /// process state is pinned task-space storage for as long as any record
  /// can reference it. Keeping the head beside the process makes termination
  /// a direct walk of this process's records, with no table sized by the
  /// process pool and no scan of other parents' launches.
  public var launchChainHead = -1

  // Invariant: `tasks` is the pinned task space that makes this process and
  // outlives it; the header is the pinned one the execution was made for.
  @_semantics("tarwin.context.any")
  init(execution: consuming ProcessExecution, tasks: UnsafeMutablePointer<KernelTaskSpace>) {
    self.reader = execution.handleReader
    self.koid = unsafe execution.header.pointee.koid
    self.job = execution.job.id
    self.execution = execution
    unsafe self.tasks = tasks
  }

  /// The process object. The kernel's own reference to it lasts until the
  /// process has terminated.
  public var header: UnsafePointer<ObjectHeader> {
    // Invariant: The header is pinned storage of the task space.
    @_semantics("tarwin.context.any") get { unsafe execution.header }
  }
  /// The process's membership in the job tree and its job there: what a
  /// thread record of this process is made with.
  public var member: ProcessKey { @_semantics("tarwin.context.any") get { execution.member } }
  public var jobKey: JobKey { @_semantics("tarwin.context.any") get { execution.job } }
  /// The address space the process was created over, or nil.
  public var initialMap: UInt64? {
    @_semantics("tarwin.context.any") get { execution.initialMap }
  }

  /// The table, for a writer that holds `lock`. A job's handle limit that
  /// was tightened since the last write is applied first (Tarwin §11.1), at
  /// the cost of one comparison when nothing changed.
  // Invariant: `tasks` is the pinned task space the initializer was promised.
  @_semantics("tarwin.context.any")
  mutating func writing<R>(_ body: (inout HandleTable) -> R) -> R {
    let generation = unsafe tasks.pointee.policyGeneration.load(ordering: .acquiring)
    if generation != policySeen {
      unsafe tasks.pointee.treeLock.lock()
      unsafe execution.applyHandlePolicy(tree: tasks.pointee.tree)
      unsafe tasks.pointee.treeLock.unlock()
      policySeen = generation
    }
    return execution.withHandlesWriter(body)
  }

  /// The table itself, for the kernel paths that are not calls: installing
  /// the first handles of a new process. `retirement` receives what the
  /// body's closes and drops release.
  // Invariant: `self` is the caller's pinned process state, and `space` its
  // kernel's object space, both alive for the whole call.
  @_semantics("tarwin.context.any")
  public mutating func withTable<M: CallMachine, R>(
    space: UnsafePointer<KernelObjectSpace>, machine: M,
    _ body: (inout HandleTable, inout KernelRetirement<M>) -> R
  ) -> R {
    lock.lock()
    defer { lock.unlock() }
    var retirement = unsafe KernelRetirement(space: space, process: koid, machine: machine)
    return writing { body(&$0, &retirement) }
  }

  /// `withTable` for a process another one answers (the Launcher completing
  /// a `Process.launch`): nil, with the body not run, once the process is
  /// ending, when its table is being or has been drained and a handle
  /// installed now would outlive it.
  // Invariant: As `withTable`.
  @_semantics("tarwin.context.any")
  public mutating func withLiveTable<M: CallMachine, R>(
    space: UnsafePointer<KernelObjectSpace>, machine: M,
    _ body: (inout HandleTable, inout KernelRetirement<M>) -> R
  ) -> R? {
    lock.lock()
    defer { lock.unlock() }
    switch execution.phase {
    case .created, .running, .suspended: break
    case .stopping, .cleaning, .terminated: return nil
    }
    var retirement = unsafe KernelRetirement(space: space, process: koid, machine: machine)
    return writing { body(&$0, &retirement) }
  }
}

@_semantics("tarwin.context.any")
private func failure(_ code: UInt32) -> CallResult { CallResult(status: syscallStatus(code, 1)) }

/// An object's signal word changed: wake the `Object.wait` sleepers the new
/// word satisfies, in arming order, then hand the object to its observers.
// Invariant: `space` is the kernel's pinned object space and `object` a
// header the caller holds a reference to or reads inside the read epoch.
@_semantics("tarwin.context.any")
func publishSignals<M: CallMachine>(
  _ space: UnsafePointer<KernelObjectSpace>, _ machine: M, _ object: UnsafePointer<ObjectHeader>
) {
  _ = unsafe wakeObjectWaiters(
    space.pointee.objectWaits, object: object,
    change: { machine.schedule($0, deadline: .max) })
  unsafe machine.signalsChanged(object)
}

/// The last reference to `object` has gone.
// Invariant: `space` is the kernel's pinned object space. `object` is no
// longer referenced; its storage is still mapped, and it goes to its owner.
@_semantics("tarwin.context.any")
func destroyObject<M: CallMachine>(
  _ space: UnsafePointer<KernelObjectSpace>, _ machine: M, _ object: UnsafePointer<ObjectHeader>
) {
  if unsafe space.pointee.retireEvent(
    object, notify: { unsafe publishSignals(space, machine, $0) })
  {
    return
  }
  if let tasks = unsafe space.pointee.tasks {
    // No thread may go on waiting for an answer from an object that is gone
    // (Tarwin §11.4).
    unsafe tasks.pointee.exceptions?.pointee.handlerClosed(koid: object.pointee.koid, machine: machine)
    if unsafe tasks.pointee.retire(object, machine: machine) { return }
  }
  if let resources = unsafe space.pointee.resourceSpace,
    unsafe resources.pointee.retire(object)
  { return }
  unsafe machine.destroy(object)
}

/// Where the references a handle operation releases go (Tarwin §9.1, §9.3).
@safe
public struct KernelRetirement<M: CallMachine>: HandleRetirement {
  let space: UnsafePointer<KernelObjectSpace>
  let process: UInt64
  let machine: M

  // Invariant: `space` is the kernel's pinned object space, alive for as
  // long as any call runs.
  @_semantics("tarwin.context.any")
  init(space: UnsafePointer<KernelObjectSpace>, process: UInt64, machine: M) {
    unsafe self.space = space
    self.process = process
    self.machine = machine
  }

  // Invariant: `space` is the kernel's pinned object space; the header is the
  // one whose last reference the caller just released.
  @_semantics("tarwin.context.any")
  public mutating func retire(_ header: UnsafePointer<ObjectHeader>) {
    unsafe destroyObject(space, machine, header)
  }

  /// Closing a name cancels the waits made through it: a queued one is
  /// completed here with `Cancelled`, one that has resolved the name but is
  /// not queued yet finds the mark when it is.
  // Invariant: `space` is the kernel's pinned object space, and its wait
  // table outlives it.
  @_semantics("tarwin.context.any")
  public mutating func invalidate(_ name: UInt64) {
    while let ticket = unsafe space.pointee.nextCancelled(process: process, name: name) {
      _ = unsafe space.pointee.objectWaits.pointee.finish(
        ticket, reason: .cancelled, change: { machine.schedule($0, deadline: .max) })
    }
    machine.invalidated(process: process, name: name)
  }

  /// Replacement is selective for the synchronous waits this space owns:
  /// when Wait survives, their pins move to the replacement generation
  /// before the ordinary invalidation edge runs, so it neither cancels them
  /// nor can a later close of the dead generation find them. When Wait is
  /// withdrawn the pins stay on the old generation and are cancelled exactly
  /// as a close would cancel them.
  // Invariant: called inside the publishing table writer edge, the same
  // lock order as `invalidate`.
  @_semantics("tarwin.context.any")
  public mutating func replaced(_ publication: HandleReplacementPublication) {
    if publication.revokedRights & TarwinRights.wait == 0 {
      unsafe space.pointee.migratePins(
        process: process, from: publication.oldName, to: publication.replacementName)
    }
    invalidate(publication.oldName)
  }

  // Invariant: `space` is the kernel's pinned object space. The read epoch
  // entered here keeps the storage of an event found by koid mapped and
  // unrecycled while its peer is told.
  @_semantics("tarwin.context.any")
  public mutating func lastHandleClosed(koid: UInt64, kind: UInt32) {
    if kind == TarwinKind.job, let tasks = unsafe space.pointee.tasks {
      unsafe tasks.pointee.jobClosed(koid: koid, machine: machine)
      return
    }
    guard kind == TarwinKind.event || kind == TarwinKind.eventPair else {
      machine.lastHandleClosed(koid: koid, kind: kind)
      return
    }
    unsafe space.pointee.reclaimer.domain.withRead(slot: machine.cpuSlot) {
      unsafe space.pointee.eventClosed(
        koid: koid, notify: { unsafe publishSignals(space, machine, $0) })
    }
  }
}

/// The kernel's context for the object and synchronization calls of one
/// thread: the handle table of its process, the kernel's object space and
/// the machine under them. It conforms to the provider contexts, so the
/// providers compose over it directly (Tarwin §10.2):
///
///     UserCopyProvider(domain: CallProviderRouter(
///       first: HandleCalls(context: context), second: ...), ...)
@safe
public struct KernelCallContext<M: CallMachine> {
  public let space: UnsafePointer<KernelObjectSpace>
  public let process: UnsafeMutablePointer<ProcessCallState>
  public let machine: M

  /// `space` and `process` are pinned kernel storage that outlives the call.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(
    space: UnsafePointer<KernelObjectSpace>, process: UnsafeMutablePointer<ProcessCallState>,
    machine: M
  ) {
    unsafe self.space = space
    unsafe self.process = process
    self.machine = machine
  }

  // Invariant: `space` and `process` are the pinned storage the initializer
  // was promised.
  @_semantics("tarwin.context.any")
  private func retirement() -> KernelRetirement<M> {
    unsafe KernelRetirement(space: space, process: process.pointee.koid, machine: machine)
  }
}

extension KernelCallContext: HandleCallContext {
  public var userRange: Range<UInt64> { machine.userRange }

  // Invariant: `destination` is the provider's kernel scratch; the user address
  // goes only to the machine's fault-recoverable accessors.
  public mutating func readWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    unsafe copyWordsFromUser(
      from: address, into: destination, range: machine.userRange, primitive: machine.copy)
  }

  // Invariant: `source` is the provider's kernel scratch; the user address goes
  // only to the machine's fault-recoverable accessors.
  public mutating func writeBytes(to address: UInt64, from source: UnsafeRawBufferPointer) -> Bool {
    unsafe copyBytesToUser(
      to: address, from: source, range: machine.userRange, primitive: machine.copy)
  }

  // Invariant: `process` is the pinned process state the initializer was
  // promised; its lock serializes the table's writers.
  public mutating func withWriter<R>(
    _ body: (inout HandleTable, inout KernelRetirement<M>) -> R
  ) -> R {
    unsafe process.pointee.lock.lock()
    defer { unsafe process.pointee.lock.unlock() }
    var lifecycle = retirement()
    return unsafe process.pointee.writing { body(&$0, &lifecycle) }
  }

  // Invariant: `space` and `process` are the pinned storage the initializer
  // was promised; the read epoch keeps what the lookup finds mapped.
  public mutating func withRead<R>(_ body: (HandleReadView, inout KernelRetirement<M>) -> R) -> R {
    var lifecycle = retirement()
    let reader = unsafe process.pointee.reader
    return unsafe space.pointee.reclaimer.domain.withRead(slot: machine.cpuSlot) {
      body(reader, &lifecycle)
    }
  }
}

extension KernelCallContext: EventNamespace {
  // Invariant: `space` and `process` are the pinned storage the initializer
  // was promised; a fresh slot is the caller's alone until it is published.
  public mutating func withNewEvent(
    pair: Bool, _ body: (inout EventEndpoints, inout HandleTable) -> CallResult
  ) -> CallResult {
    guard let slot = unsafe space.pointee.createEvent(pair: pair, ownerJob: process.pointee.job)
    else { return failure(30) }
    let space = unsafe self.space
    let machine = self.machine
    unsafe process.pointee.lock.lock()
    defer { unsafe process.pointee.lock.unlock() }
    // The creator's references end inside; the handles then keep the objects.
    return unsafe space.pointee.publishEvent(
      slot, pair: pair, destroy: { unsafe destroyObject(space, machine, $0) }
    ) { record in
      unsafe process.pointee.writing { body(&record, &$0) }
    }
  }

  // Invariant: `space` and `process` are the pinned storage the initializer
  // was promised. The header comes from a name the locked table holds, so it
  // stays referenced for the whole use.
  public mutating func withEvent(
    named name: UInt64,
    _ body: (borrowing EventEndpoints, borrowing HandleTable, (UnsafePointer<ObjectHeader>) -> Void)
      -> CallResult
  ) -> CallResult {
    let space = unsafe self.space
    let machine = self.machine
    // The table lock keeps the name's own reference in place through the
    // signal, so the record's lookup of the same name cannot lose it.
    unsafe process.pointee.lock.lock()
    defer { unsafe process.pointee.lock.unlock() }
    let header: UnsafePointer<ObjectHeader>
    switch unsafe process.pointee.reader.pinWithinEpoch(name, kind: 0, need: 0) {
    case .invalidHandle: return failure(2)
    case .wrongType: return failure(3)
    case .accessDenied: return failure(4)
    case .found(let grant):
      unsafe header = grant.header
      unsafe grant.drop { unsafe destroyObject(space, machine, $0) }
    }
    let result = unsafe space.pointee.withEvent(header) { record in
      unsafe process.pointee.execution.withHandlesWriter { table in
        unsafe body(record, table, { unsafe publishSignals(space, machine, $0) })
      }
    }
    return result ?? failure(3)
  }
}

extension KernelCallContext: WaitCallContext {
  // Invariant: `space` is the pinned object space; its wait tables outlive it.
  public var waits: UnsafePointer<AddressQueue> { unsafe space.pointee.addressWaits }
  public var threadSlot: Int { machine.threadSlot }

  public func withReadable<R>(_ address: UInt64, width: UInt32, _ body: (M.Word) -> R) -> R? {
    let range = machine.userRange
    guard userBufferInRange(address, UInt64(width), range.lowerBound, range.upperBound) else {
      return nil
    }
    return machine.withWaitWord(address, width: width, body)
  }

  public func critical<R>(_ body: () -> R) -> R { machine.critical(body) }
  @_semantics("tarwin.context.any")
  public func monotonic() -> UInt64 { machine.monotonic() }
  @_semantics("tarwin.context.any")
  public func liveOwner32(encodedWord: UInt32) -> UInt64 {
    machine.liveOwner32(encodedWord: encodedWord)
  }

  /// A wait that begins blocking records its ticket with the thread's pin,
  /// so a later close of the name it waits through can find it.
  @_semantics("tarwin.context.any")
  // Invariant: `space` is the pinned object space the initializer was promised.
  public func change(_ event: AddressChange, deadline: UInt64) {
    if case .block(let ticket, _, _) = event { unsafe space.pointee.blocked(ticket) }
    machine.schedule(event, deadline: deadline)
  }

  /// Sleep until the ticket completes. Object-wait lifetime is settled by
  /// `finishedObjectWait` rather than this shared parking primitive: the
  /// non-parking split system-call edge reaches the same terminal completion
  /// without passing through `park`, while `Sync.wait` has no object pin.
  public func park(_ ticket: SleepTicket) -> WaitEnd {
    machine.park(ticket)
  }

  // Invariant: `space` is the pinned object space; the pin's reference passes
  // to this call, which releases it once.
  private func releasePin() {
    guard let object = unsafe space.pointee.unpin(slot: machine.threadSlot) else { return }
    if unsafe object.pointee.release() == .destroy { unsafe destroyObject(space, machine, object) }
  }
}

extension KernelCallContext: ObjectWaitParkContext {
  // Invariant: `space` is the pinned object space; its wait tables outlive it.
  public var objectWaits: UnsafePointer<AddressQueue> { unsafe space.pointee.objectWaits }

  /// Settle the calling thread's object-wait lifetime at the terminal edge
  /// that consumes its ticket. Wake publication may have run on another
  /// thread, so the parked or restarted caller releases the reference here,
  /// outside the wait table and object locks, exactly once. A second terminal
  /// completion finds no reservation and is inert.
  // Invariant: `space` is the pinned object space; the pin's reference passes
  // to `releasePin`, which releases it once.
  public func finishedObjectWait(_ ticket: SleepTicket, reason: WaitEnd) {
    releasePin()
  }

  /// Revalidate the exact generation that currently owns a wait and require
  /// it still to name the same object with Wait. This is the publication-time
  /// counterpart of the first resolution: close or rights-withdrawing
  /// replacement can invalidate the generation while the synchronization
  /// queue was being armed, and surviving replacement can have advanced the
  /// pin to a newer generation.
  // Invariant: `object` is alive through the wait pin's own reference.
  @_semantics("tarwin.context.any")
  private func waitHandleValid(_ name: UInt64, object: UnsafePointer<ObjectHeader>) -> Bool {
    let space = unsafe self.space
    let machine = self.machine
    let found = unsafe space.pointee.reclaimer.domain.withRead(slot: machine.cpuSlot) {
      unsafe process.pointee.reader.pinWithinEpoch(name, kind: 0, need: TarwinRights.wait)
    }
    switch consume found {
    case .invalidHandle: return false
    case .wrongType: return false
    case .accessDenied: return false
    case .found(let grant):
      let same = unsafe grant.header == object
      unsafe grant.drop { unsafe destroyObject(space, machine, $0) }
      return same
    }
  }

  // Invariant: `space` and `process` are the pinned storage the initializer
  // was promised. The object header comes from a grant that holds a reference
  // for the whole use.
  public func withWaitObject(
    name: UInt64, mask: UInt32, _ body: (UnsafePointer<ObjectHeader>) -> SplitWaitResult
  ) -> SplitWaitResult {
    let space = unsafe self.space
    let machine = self.machine
    let reader = unsafe process.pointee.reader
    // Reserve the exact owner/name lane before resolution. A close or
    // replacement can therefore never pass unseen between a successful
    // resolution and the pin becoming attached to its object.
    guard
      unsafe space.pointee.reservePin(
        slot: machine.threadSlot, process: process.pointee.koid, name: name)
    else { return .completed(failure(23)) }
    let found = unsafe space.pointee.reclaimer.domain.withRead(slot: machine.cpuSlot) {
      reader.pinWithinEpoch(name, kind: 0, need: TarwinRights.wait)
    }
    switch consume found {
    case .invalidHandle:
      releasePin()
      return .completed(failure(2))
    case .wrongType:
      releasePin()
      return .completed(failure(3))
    case .accessDenied:
      releasePin()
      return .completed(failure(4))
    case .found(let grant):
      let object = unsafe grant.header
      // The sleeping thread needs its own reference: the lookup's ends with
      // this call. It is attached before the wait can be queued, so a wake
      // or a close that arrives at once already finds it.
      guard unsafe space.pointee.attachPin(slot: machine.threadSlot, object: object)
      else {
        releasePin()
        unsafe grant.drop { unsafe destroyObject(space, machine, $0) }
        return .completed(failure(23))
      }
      let result = unsafe body(object)
      switch result {
      case .completed:
        releasePin()
      case .blocked(let ticket):
        // The pin has existed since before the queue was armed. Holding the
        // table writer edge only for this revalidation therefore orders it
        // after every close or replacement that began earlier; one that
        // begins afterwards finds the pin and uses the ordinary exact lane.
        unsafe process.pointee.lock.lock()
        let state = unsafe space.pointee.waitPinState(slot: machine.threadSlot)
        let admitted: Bool
        if let state, !state.cancelled {
          admitted = unsafe waitHandleValid(state.name, object: object)
        } else {
          admitted = false
        }
        unsafe process.pointee.lock.unlock()
        if !admitted {
          _ = unsafe space.pointee.objectWaits.pointee.finish(
            ticket, reason: .cancelled, change: { machine.schedule($0, deadline: .max) })
        }
      }
      unsafe grant.drop { unsafe destroyObject(space, machine, $0) }
      return result
    }
  }
}

extension KernelCallContext {
  /// Resolve `name` inside the read epoch, requiring `kind` (zero for any)
  /// and every right in `need`, and run `body` on the object with a
  /// reference held for the whole body.
  // Invariant: `space` and `process` are the pinned storage the initializer
  // was promised. The header comes from a grant that holds a reference until
  // the body has returned.
  func withPinned<R>(
    _ name: UInt64, kind: UInt32, need: UInt64, _ body: (UnsafePointer<ObjectHeader>) -> R
  ) -> ObjectLookup<R> {
    let space = unsafe self.space
    let machine = self.machine
    let reader = unsafe process.pointee.reader
    let found = unsafe space.pointee.reclaimer.domain.withRead(slot: machine.cpuSlot) {
      reader.pinWithinEpoch(name, kind: kind, need: need)
    }
    switch consume found {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .found(let grant):
      let value = unsafe body(grant.header)
      unsafe grant.drop { unsafe destroyObject(space, machine, $0) }
      return .value(value)
    }
  }
}

extension KernelCallContext: ObjectPropertyContext {
  // Invariant: `destination` is the provider's kernel scratch; the user
  // address goes only to the machine's fault-recoverable accessors.
  public mutating func readBytes(
    from address: UInt64, into destination: UnsafeMutableRawBufferPointer
  ) -> Bool {
    unsafe copyBytesFromUser(
      from: address, into: destination, range: machine.userRange, primitive: machine.copy)
  }

  // Invariant: The body reads nothing through the pinned header.
  public mutating func checkObject(named name: UInt64, need: UInt64) -> ObjectLookup<Void> {
    unsafe withPinned(name, kind: 0, need: need) { _ in }
  }

  // Invariant: The header handed to `body` is the pinned one.
  public mutating func withObject<R>(
    named name: UInt64, need: UInt64, _ body: (UnsafePointer<ObjectHeader>) -> R
  ) -> ObjectLookup<R> {
    unsafe withPinned(name, kind: 0, need: need, body)
  }

  /// Resolve one publication of `name` to an object of exactly `kind`,
  /// carrying every right in `need`, and run `body` with that one object
  /// pinned. This is the form object operations use when both the type and
  /// the rights decide the outcome: two separate lookups can observe two
  /// different objects when another thread closes and reuses the table slot.
  // Invariant: The header handed to `body` is the pinned one.
  public mutating func withTypedObject<R>(
    named name: UInt64, kind: UInt32, need: UInt64,
    _ body: (UnsafePointer<ObjectHeader>) -> R
  ) -> ObjectLookup<R> {
    unsafe withPinned(name, kind: kind, need: need, body)
  }

  /// A topic is per object type and its number is the type's (Tarwin §9.5),
  /// so a topic of another type than the object is unsupported, not a
  /// wrong-type handle. The record itself is the owning package's.
  // Invariant: The header is the pinned one, alive while its owner reads it.
  public mutating func objectInfo(
    named name: UInt64, topic: UInt32, version: UInt32, address: UInt64, bytesAvailable: UInt64
  ) -> ObjectLookup<ObjectInfoOutcome> {
    let machine = self.machine
    return unsafe withPinned(name, kind: 0, need: TarwinRights.inspect) { object in
      guard unsafe topic == object.pointee.kind else { return .unsupported }
      return unsafe machine.objectInfo(
        object, version: version, address: address, bytesAvailable: bytesAvailable)
    }
  }
}

extension KernelCallContext: ThreadObjectContext {
  // Invariant: The header handed to `body` is the pinned one.
  public mutating func withThread<R>(
    named name: UInt64, need: UInt64, _ body: (UnsafePointer<ObjectHeader>) -> R
  ) -> ObjectLookup<R> {
    unsafe withPinned(name, kind: TarwinKind.thread, need: need, body)
  }
}
