import TarwinABI
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall

/// What the call layer keeps for one process: its handle table and the lock
/// that serializes the table's writers (Tarwin §9.3). Lookups do not take
/// the lock; they run in the object space's read epoch.
public struct ProcessCallState: ~Copyable {
  var table: HandleTable
  let reader: HandleReadView
  let lock = KernelSpinLock()
  /// The process object's koid: the owner of the names in the table.
  public let koid: UInt64
  /// The koid of the job new objects of this process are charged to.
  public let job: UInt64

  @_semantics("tarwin.context.any")
  public init(table: consuming HandleTable, koid: UInt64, job: UInt64) {
    self.reader = table.reader
    self.table = table
    self.koid = koid
    self.job = job
  }

  /// The table itself, for the kernel paths that are not calls: installing
  /// the first handles of a new process and draining the table at exit.
  /// `retirement` receives what the body's closes and drops release.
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
    return body(&table, &retirement)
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
  let own = unsafe space.pointee.retireEvent(
    object, notify: { unsafe publishSignals(space, machine, $0) })
  if !own { unsafe machine.destroy(object) }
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

  // Invariant: `space` is the kernel's pinned object space. The read epoch
  // entered here keeps the storage of an event found by koid mapped and
  // unrecycled while its peer is told.
  public mutating func lastHandleClosed(koid: UInt64, kind: UInt32) {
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
    return unsafe body(&process.pointee.table, &lifecycle)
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
      unsafe body(&record, &process.pointee.table)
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
      unsafe body(record, process.pointee.table, { unsafe publishSignals(space, machine, $0) })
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

  /// Sleep until the ticket completes. The reference an `Object.wait` held
  /// on its object is released here, by the thread that took it and outside
  /// every lock.
  public func park(_ ticket: SleepTicket) -> WaitEnd {
    let end = machine.park(ticket)
    releasePin()
    return end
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

  // Invariant: `space` and `process` are the pinned storage the initializer
  // was promised. The object header comes from a grant that holds a reference
  // for the whole use.
  public func withWaitObject(
    name: UInt64, mask: UInt32, _ body: (UnsafePointer<ObjectHeader>) -> SplitWaitResult
  ) -> SplitWaitResult {
    let space = unsafe self.space
    let machine = self.machine
    let reader = unsafe process.pointee.reader
    let found = unsafe space.pointee.reclaimer.domain.withRead(slot: machine.cpuSlot) {
      reader.pinWithinEpoch(name, kind: 0, need: TarwinRights.wait)
    }
    switch consume found {
    case .invalidHandle: return .completed(failure(2))
    case .wrongType: return .completed(failure(3))
    case .accessDenied: return .completed(failure(4))
    case .found(let grant):
      let object = unsafe grant.header
      // The sleeping thread needs its own reference: the lookup's ends with
      // this call. It is recorded before the wait can be queued, so a wake
      // or a close that arrives at once already finds it.
      guard
        unsafe space.pointee.pin(
          slot: machine.threadSlot, object: object, process: process.pointee.koid, name: name)
      else {
        unsafe grant.drop { unsafe destroyObject(space, machine, $0) }
        return .completed(failure(23))
      }
      let result = unsafe body(object)
      switch result {
      case .completed:
        releasePin()
      case .blocked(let ticket):
        if unsafe space.pointee.cancelledBeforeBlocking(slot: machine.threadSlot) {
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
