import Synchronization
import TarwinObject
import TarwinSync

/// Whose exceptions a handler takes (Tarwin §11.4 rule 1). The header is the
/// subject's object, which the caller holds a reference to for the call.
@safe
public enum ExceptionLane {
  case thread(UnsafePointer<ObjectHeader>)
  case process(UnsafePointer<ObjectHeader>)
  case job(UnsafePointer<ObjectHeader>)
  /// The system crash handler, the last lane of every route.
  case system
}

public enum ExceptionBinding: Equatable {
  case bound
  /// The subject is not an object of the lane's type, or has terminated.
  case badState
  /// The handler object is being destroyed.
  case handlerGone
  /// Every lane record is in use.
  case exhausted
  /// The handler is not a channel.
  case notAChannel
}

/// One lane's handler; pinned storage the composition hands the space.
@safe
public struct ExceptionLaneSlot: ~Copyable {
  // All under the space's lock. `tag` 0 marks a free record.
  fileprivate var tag: UInt8 = 0
  fileprivate var subject: UInt64 = 0
  // Invariant: Empty; no pointer is formed or followed.
  fileprivate var handler: UnsafePointer<ObjectHeader>? = nil
  fileprivate var next = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The exception one thread is waiting on a handler for; one per wait slot.
public struct ExceptionExchangeSlot: ~Copyable {
  // All under the space's lock.
  fileprivate var state = ExchangeState.idle
  fileprivate var thread: UInt64 = 0
  fileprivate var serial: UInt64 = 0
  fileprivate var handler: UInt64 = 0
  fileprivate var ticket: SleepTicket? = nil
  fileprivate var nextOfThread = -1
  fileprivate var nextOfHandler = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

enum ExchangeState: UInt8 { case idle, pending, resume, terminate, unhandled, stopping }

/// The kernel's exception lanes and the exchanges in flight (Tarwin §11.4).
///
/// A lane is a subject (a thread, a process, a job, or the system) and the
/// handler object its exception messages go to; the space holds a reference
/// to each handler. A faulting thread offers its message lane by lane and
/// sleeps in the address wait table until the handler it offered to answers,
/// goes away, or the thread is told to stop.
///
/// Nothing is allocated. A lane is found by subject and an exchange by its
/// thread or its handler through hash chains, so no operation's cost grows
/// with the number of lanes bound or of threads waiting on other handlers.
///
/// The space's lock is innermost among the call layer's: it may be taken
/// under a process's lock and the job-tree lock (an object destroyed there
/// ends the waits on it), and nothing but a wait table's bucket lock and the
/// wait pins' gate is taken inside it, when a thread queues itself. No
/// object reference is dropped under it.
@safe
public struct KernelExceptionSpace: ~Copyable, @unchecked Sendable {
  let space: UnsafePointer<KernelObjectSpace>
  private let lanes: PinnedSlab<ExceptionLaneSlot>
  private let laneIndex: PinnedSlab<Int>
  private let exchanges: PinnedSlab<ExceptionExchangeSlot>
  private let threadIndex: PinnedSlab<Int>
  private let handlerIndex: PinnedSlab<Int>
  private let lock = KernelSpinLock(class: .callExceptions)
  private let freeLane = Atomic<Int>(0)
  private let boundLanes = Atomic<Int>(0)
  private let nextSerial: Atomic<UInt64>
  private let openExchanges = Atomic<Int>(0)

  /// All storage is the caller's, pinned for the life of the space and
  /// reached only through it; it may be uninitialized. `exchanges` has one
  /// record per wait slot of `space`'s wait tables. `space` outlives this
  /// value, which the task space is told of with
  /// `KernelTaskSpace.bind(exceptions:)`. `firstSerial` is the first
  /// exchange identifier the space will issue and must be nonzero; the
  /// default production value is one, while machine tests may begin near
  /// the end of the nonzero numbering to prove its terminal edge.
  // Invariant: The caller's promise above, taken once. Every slab index
  // written below is inside the count just checked.
  @_semantics("tarwin.context.any")
  public init?(
    space: UnsafePointer<KernelObjectSpace>,
    lanes: UnsafeMutableBufferPointer<ExceptionLaneSlot>,
    laneIndex: UnsafeMutableBufferPointer<Int>,
    exchanges: UnsafeMutableBufferPointer<ExceptionExchangeSlot>,
    threadIndex: UnsafeMutableBufferPointer<Int>,
    handlerIndex: UnsafeMutableBufferPointer<Int>,
    firstSerial: UInt64 = 1
  ) {
    guard firstSerial != 0,
      let lanes = unsafe PinnedSlab(lanes), let laneIndex = unsafe PinnedSlab(laneIndex),
      let exchanges = unsafe PinnedSlab(exchanges), let threadIndex = unsafe PinnedSlab(threadIndex),
      let handlerIndex = unsafe PinnedSlab(handlerIndex)
    else { return nil }
    unsafe self.space = space
    self.lanes = lanes
    self.laneIndex = laneIndex
    self.exchanges = exchanges
    self.threadIndex = threadIndex
    self.handlerIndex = handlerIndex
    nextSerial = Atomic(firstSerial)
    for slot in 0..<lanes.count {
      lanes.initialize(slot, to: ExceptionLaneSlot())
      lanes[slot].next = slot + 1 < lanes.count ? slot + 1 : -1
    }
    for slot in 0..<exchanges.count { exchanges.initialize(slot, to: ExceptionExchangeSlot()) }
    for bucket in 0..<laneIndex.count { laneIndex.initialize(bucket, to: -1) }
    for bucket in 0..<threadIndex.count { threadIndex.initialize(bucket, to: -1) }
    for bucket in 0..<handlerIndex.count { handlerIndex.initialize(bucket, to: -1) }
  }

  /// Lanes that have a handler, and processes that have a crash reporter.
  public var laneCount: Int {
    @_semantics("tarwin.context.any") get { boundLanes.load(ordering: .acquiring) }
  }

  @_semantics("tarwin.context.any")
  private static func mix(_ value: UInt64) -> UInt64 {
    var mixed = value &* 0x9e37_79b9_7f4a_7c15
    mixed ^= mixed >> 29
    return mixed
  }

  @_semantics("tarwin.context.any")
  private func laneBucket(_ tag: UInt8, _ subject: UInt64) -> Int {
    Int(Self.mix(subject ^ UInt64(tag) << 61) % UInt64(laneIndex.count))
  }

  // Under the lock.
  @_semantics("tarwin.context.any")
  private func findLane(_ tag: UInt8, _ subject: UInt64) -> Int {
    var slot = laneIndex[laneBucket(tag, subject)]
    while slot != -1, lanes[slot].tag != tag || lanes[slot].subject != subject {
      slot = lanes[slot].next
    }
    return slot
  }

  // Under the lock: unchain a bound lane and free its record.
  // Invariant: The handler's address is moved out, not followed.
  @_semantics("tarwin.context.any")
  private func removeLane(_ tag: UInt8, _ subject: UInt64) -> UnsafePointer<ObjectHeader>? {
    let bucket = laneBucket(tag, subject)
    var previous = -1
    var slot = laneIndex[bucket]
    while slot != -1, lanes[slot].tag != tag || lanes[slot].subject != subject {
      previous = slot
      slot = lanes[slot].next
    }
    guard slot != -1 else { return nil }
    if previous == -1 { laneIndex[bucket] = lanes[slot].next } else {
      lanes[previous].next = lanes[slot].next
    }
    let handler = unsafe lanes[slot].handler
    unsafe lanes[slot].handler = nil
    lanes[slot].tag = 0
    lanes[slot].subject = 0
    lanes[slot].next = freeLane.load(ordering: .relaxed)
    freeLane.store(slot, ordering: .relaxed)
    boundLanes.wrappingSubtract(1, ordering: .relaxed)
    return unsafe handler
  }

  // Invariant: The subject's header is read while the caller's reference
  // keeps it.
  @_semantics("tarwin.context.any")
  private static func key(_ lane: ExceptionLane) -> (tag: UInt8, subject: UInt64, live: Bool) {
    switch lane {
    case .thread(let header):
      return unsafe (
        1, header.pointee.koid,
        header.pointee.kind == TarwinKind.thread
          && header.pointee.signals & TarwinSignal.terminated == 0
      )
    case .process(let header):
      return unsafe (
        2, header.pointee.koid,
        header.pointee.kind == TarwinKind.process
          && header.pointee.signals & TarwinSignal.terminated == 0
      )
    case .job(let header):
      return unsafe (3, header.pointee.koid, header.pointee.kind == TarwinKind.job)
    case .system: return (4, 0, true)
    }
  }

  @_semantics("tarwin.context.any")
  private static func key(_ destination: ExceptionDestination) -> (tag: UInt8, subject: UInt64) {
    switch destination {
    case .thread(let koid): (1, koid)
    case .process(let koid): (2, koid)
    case .job(let koid): (3, koid)
    case .systemCrashHandler: (4, 0)
    }
  }

  /// Make `handler` the object the lane's exception messages are offered to,
  /// in place of the one it had. The space keeps a reference to it until the
  /// lane is unbound or its subject is gone: a thread or a process when it
  /// has terminated, a job when its object is destroyed. A terminated
  /// subject is refused, so no lane outlives what it is for.
  // Invariant: `handler` is an object the caller holds a reference to; the
  // space takes its own before the lock is released.
  @_semantics("tarwin.context.any")
  public func bind<M: CallMachine>(
    _ lane: ExceptionLane, to handler: UnsafePointer<ObjectHeader>, machine: M
  ) -> ExceptionBinding {
    unsafe install(handler, machine: machine) { Self.key(lane) }
  }

  /// Make `channel` the crash reporter of `process` (LibTessera 20.2,
  /// `Crash.setReporter`), in place of the one it had: the channel the
  /// report of a fatal fault in the process is written to before the
  /// process terminates. It is not a lane: it is offered nothing to decide
  /// and no thread waits on it. The space keeps a reference to it until the
  /// process has terminated; a terminated process is refused.
  // Invariant: `process` and `channel` are objects the caller holds
  // references to; the space takes its own to `channel` before the lock is
  // released.
  @_semantics("tarwin.context.any")
  public func bindReporter<M: CallMachine>(
    ofProcess process: UnsafePointer<ObjectHeader>, to channel: UnsafePointer<ObjectHeader>,
    machine: M
  ) -> ExceptionBinding {
    unsafe install(channel, machine: machine) {
      unsafe (
        Self.reporterTag, process.pointee.koid,
        process.pointee.kind == TarwinKind.process
          && process.pointee.signals & TarwinSignal.terminated == 0
      )
    }
  }

  /// The crash reporter of the process, with a reference the caller
  /// releases, or nil.
  // Invariant: The lane holds its handler's reference while bound, and the
  // handler lookup keeps it alive while taking the caller's reference.
  @_semantics("tarwin.context.any")
  func reporter(ofProcess koid: UInt64) -> UnsafePointer<ObjectHeader>? {
    unsafe handler(tag: Self.reporterTag, subject: koid)
  }

  /// The record tag of a process's crash reporter; 1 to 4 are the lanes.
  @_semantics("tarwin.context.any")
  private static var reporterTag: UInt8 { 5 }

  // Invariant: `handler` is an object the caller holds a reference to; the
  // space takes its own before the lock is released. `key` reads headers the
  // caller keeps.
  @_semantics("tarwin.context.any")
  private func install<M: CallMachine>(
    _ handler: UnsafePointer<ObjectHeader>, machine: M,
    key: () -> (tag: UInt8, subject: UInt64, live: Bool)
  ) -> ExceptionBinding {
    // An exception channel is a channel (§11.4 rule 1); a lane that could
    // hold a thread, a process or a job would also make the end of one
    // subject the end of another without bound.
    guard unsafe handler.pointee.kind == TarwinKind.channel else { return .notAChannel }
    guard unsafe handler.pointee.retainIfLive() else { return .handlerGone }
    var previous: UnsafePointer<ObjectHeader>? = nil
    var result = ExceptionBinding.bound
    lock.lock()
    // Read under the lock: `forget` runs after `TERMINATED` is published.
    let (tag, subject, live) = key()
    if !live {
      result = .badState
    } else {
      var slot = findLane(tag, subject)
      if slot == -1 {
        slot = freeLane.load(ordering: .relaxed)
        if slot == -1 {
          result = .exhausted
        } else {
          freeLane.store(lanes[slot].next, ordering: .relaxed)
          let bucket = laneBucket(tag, subject)
          lanes[slot].tag = tag
          lanes[slot].subject = subject
          lanes[slot].next = laneIndex[bucket]
          laneIndex[bucket] = slot
          boundLanes.wrappingAdd(1, ordering: .relaxed)
        }
      }
      if slot != -1 {
        unsafe previous = lanes[slot].handler
        unsafe lanes[slot].handler = handler
      }
    }
    lock.unlock()
    if result != .bound { unsafe previous = handler }
    if let gone = unsafe previous, unsafe gone.pointee.release() == .destroy {
      unsafe destroyHandler(gone, machine: machine)
    }
    return result
  }

  /// Take the lane's handler away. False when it had none.
  // Invariant: The subject's header is read while the caller's reference
  // keeps it; the handler's reference is the space's own.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func unbind<M: CallMachine>(_ lane: ExceptionLane, machine: M) -> Bool {
    let (tag, subject, _) = Self.key(lane)
    return forget(tag, subject, machine: machine)
  }

  /// The subject of a lane is gone: release the lane's handler.
  @_semantics("tarwin.context.any")
  func forget<M: CallMachine>(_ destination: ExceptionDestination, machine: M) {
    let (tag, subject) = Self.key(destination)
    _ = forget(tag, subject, machine: machine)
    // A process's crash reporter ends with the process.
    if case .process = destination { _ = forget(Self.reporterTag, subject, machine: machine) }
  }

  // Invariant: The handler's reference is the space's own, dropped once.
  @_semantics("tarwin.context.any")
  private func forget<M: CallMachine>(_ tag: UInt8, _ subject: UInt64, machine: M) -> Bool {
    // The common case: nothing is bound at all.
    guard boundLanes.load(ordering: .acquiring) != 0 else { return false }
    lock.lock()
    let handler = unsafe removeLane(tag, subject)
    lock.unlock()
    guard let handler = unsafe handler else { return false }
    if unsafe handler.pointee.release() == .destroy { unsafe destroyHandler(handler, machine: machine) }
    return true
  }

  /// The space dropped the last reference to a handler. A handler is a
  /// channel, never the subject of a lane, so its end is not the end of a
  /// task object: this is `destroyObject` without the task space's part,
  /// which is what calls `forget`.
  // Invariant: `handler` is no longer referenced; its storage is still
  // mapped, and it goes to its owner.
  @_semantics("tarwin.context.any")
  private func destroyHandler<M: CallMachine>(_ handler: UnsafePointer<ObjectHeader>, machine: M) {
    let space = unsafe self.space
    if unsafe space.pointee.retireEvent(
      handler, notify: { unsafe publishSignals(space, machine, $0) })
    {
      return
    }
    unsafe handlerClosed(koid: handler.pointee.koid, machine: machine)
    unsafe machine.destroy(handler)
  }

  /// The handler of a lane, with a reference the caller releases, or nil.
  // Invariant: The lane holds a reference to its handler while it is bound,
  // and the lock keeps it bound while the caller's reference is taken.
  @_semantics("tarwin.context.any")
  func handler(for destination: ExceptionDestination) -> UnsafePointer<ObjectHeader>? {
    let (tag, subject) = Self.key(destination)
    return unsafe handler(tag: tag, subject: subject)
  }

  /// Whether the lane has a handler. Takes no reference: the answer is of
  /// the moment it was read. One load when no lane is bound anywhere, else
  /// one hashed lookup under the lock.
  // Invariant: The lane array is the space's pinned storage; `slot` comes
  // from its own index under the lock, and the optional handler address is
  // only compared with nil here.
  @_semantics("tarwin.context.any")
  func isBound(_ destination: ExceptionDestination) -> Bool {
    guard boundLanes.load(ordering: .acquiring) != 0 else { return false }
    let (tag, subject) = Self.key(destination)
    lock.lock()
    defer { lock.unlock() }
    let slot = findLane(tag, subject)
    guard slot != -1 else { return false }
    return unsafe lanes[slot].handler != nil
  }

  // Invariant: As `handler(for:)`.
  @_semantics("tarwin.context.any")
  private func handler(tag: UInt8, subject: UInt64) -> UnsafePointer<ObjectHeader>? {
    guard boundLanes.load(ordering: .acquiring) != 0 else { return nil }
    lock.lock()
    defer { lock.unlock() }
    let slot = findLane(tag, subject)
    guard slot != -1, let handler = unsafe lanes[slot].handler,
      unsafe handler.pointee.retainIfLive()
    else { return nil }
    return unsafe handler
  }

  // MARK: Exchanges

  @_semantics("tarwin.context.any")
  private func threadBucket(_ thread: UInt64) -> Int {
    Int(Self.mix(thread) % UInt64(threadIndex.count))
  }

  @_semantics("tarwin.context.any")
  private func handlerBucket(_ handler: UInt64) -> Int {
    Int(Self.mix(handler) % UInt64(handlerIndex.count))
  }

  /// Thread `thread`, in wait slot `slot`, is about to offer an exception to
  /// the handler object `handler`: open the exchange and return its
  /// identifier, never zero and never reused. Nil when the slot is not one
  /// of the space's, already has an exchange open, or the nonzero serial
  /// numbering is exhausted. Issuing `UInt64.max` moves the counter to its
  /// terminal zero state rather than wrapping into a reused or zero serial.
  @_semantics("tarwin.context.any")
  func open(slot: Int, thread: UInt64, handler: UInt64) -> UInt64? {
    guard UInt(bitPattern: slot) < UInt(bitPattern: exchanges.count) else { return nil }
    lock.lock()
    defer { lock.unlock() }
    guard exchanges[slot].state == .idle else { return nil }
    let serial = nextSerial.load(ordering: .relaxed)
    guard serial != 0 else { return nil }
    nextSerial.store(serial &+ 1, ordering: .relaxed)
    openExchanges.wrappingAdd(1, ordering: .relaxed)
    exchanges[slot].state = .pending
    exchanges[slot].thread = thread
    exchanges[slot].serial = serial
    exchanges[slot].handler = handler
    exchanges[slot].ticket = nil
    let t = threadBucket(thread)
    exchanges[slot].nextOfThread = threadIndex[t]
    threadIndex[t] = slot
    let h = handlerBucket(handler)
    exchanges[slot].nextOfHandler = handlerIndex[h]
    handlerIndex[h] = slot
    return serial
  }

  /// Close the exchange of `slot` and return how it ended.
  @_semantics("tarwin.context.any")
  func close(slot: Int) -> ExchangeState {
    lock.lock()
    defer { lock.unlock() }
    let state = exchanges[slot].state
    guard state != .idle else { return .idle }
    let t = threadBucket(exchanges[slot].thread)
    var previous = -1
    var at = threadIndex[t]
    while at != -1, at != slot {
      previous = at
      at = exchanges[at].nextOfThread
    }
    if at == slot {
      if previous == -1 { threadIndex[t] = exchanges[slot].nextOfThread } else {
        exchanges[previous].nextOfThread = exchanges[slot].nextOfThread
      }
    }
    let h = handlerBucket(exchanges[slot].handler)
    previous = -1
    at = handlerIndex[h]
    while at != -1, at != slot {
      previous = at
      at = exchanges[at].nextOfHandler
    }
    if at == slot {
      if previous == -1 { handlerIndex[h] = exchanges[slot].nextOfHandler } else {
        exchanges[previous].nextOfHandler = exchanges[slot].nextOfHandler
      }
    }
    openExchanges.wrappingSubtract(1, ordering: .relaxed)
    exchanges[slot].state = .idle
    exchanges[slot].thread = 0
    exchanges[slot].handler = 0
    exchanges[slot].ticket = nil
    exchanges[slot].nextOfThread = -1
    exchanges[slot].nextOfHandler = -1
    return state
  }

  /// Sleep until the open exchange of `slot` is answered. A thread that is
  /// told to stop meanwhile leaves with `stopping`.
  // Invariant: `space` is the pinned object space; its wait tables outlive it.
  func await<M: CallMachine>(slot: Int, machine: M) -> ExchangeState {
    let space = unsafe self.space
    while true {
      lock.lock()
      let state = exchanges[slot].state
      guard state == .pending else {
        lock.unlock()
        return state
      }
      // Queued under the space's lock, so an answer either finds the state
      // changed here or finds the ticket to wake.
      let armed = machine.critical {
        unsafe space.pointee.addressWaits.pointee.armSleep(
          slot: slot, deadline: .max, now: { machine.monotonic() },
          change: {
            if case .block(let ticket, _, _) = $0 { unsafe space.pointee.blocked(ticket) }
            machine.schedule($0, deadline: .max)
          })
      }
      guard case .blocked(let ticket) = armed else {
        exchanges[slot].state = .stopping
        lock.unlock()
        return .stopping
      }
      exchanges[slot].ticket = ticket
      lock.unlock()
      let end = machine.park(ticket)
      lock.lock()
      exchanges[slot].ticket = nil
      if end == .cancelled, exchanges[slot].state == .pending { exchanges[slot].state = .stopping }
      lock.unlock()
    }
  }

  // Under the lock: settle a pending exchange and take its sleep.
  @_semantics("tarwin.context.any")
  private func settle(_ slot: Int, _ state: ExchangeState) -> SleepTicket? {
    exchanges[slot].state = state
    let ticket = exchanges[slot].ticket
    exchanges[slot].ticket = nil
    return ticket
  }

  // Invariant: `space` is the pinned object space; its wait tables outlive it.
  @_semantics("tarwin.context.any")
  private func wake<M: CallMachine>(_ ticket: SleepTicket, _ machine: M) {
    _ = unsafe space.pointee.addressWaits.pointee.finish(
      ticket, reason: .woken, change: { machine.schedule($0, deadline: .max) })
  }

  /// The handler object `handler` answers exchange `exchange` of `thread`:
  /// resume the thread, terminate it, or leave the exception to the next
  /// lane (Tarwin §11.4 rule 1). False when the thread has no such exchange
  /// open with that handler: it was answered, or the thread was stopped.
  /// The caller has proved that it speaks for the handler object.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func answer<M: CallMachine>(
    thread: UInt64, exchange: UInt64, handler: UInt64, response: ExceptionResponse, machine: M
  ) -> Bool {
    let state: ExchangeState
    switch response {
    case .resumeThread: state = .resume
    case .terminateThread: state = .terminate
    case .unhandled: state = .unhandled
    }
    lock.lock()
    var slot = threadIndex[threadBucket(thread)]
    while slot != -1, exchanges[slot].thread != thread { slot = exchanges[slot].nextOfThread }
    guard slot != -1, exchanges[slot].state == .pending, exchanges[slot].serial == exchange,
      exchanges[slot].handler == handler
    else {
      lock.unlock()
      return false
    }
    let ticket = settle(slot, state)
    lock.unlock()
    if let ticket { wake(ticket, machine) }
    return true
  }

  /// The handler object `handler` can answer nothing more (its last handle
  /// closed, or its peer did): every exchange waiting on it goes on to its
  /// next lane. Returns how many did. The walk is one index chain: threads
  /// waiting on other handlers are not visited. The kernel calls it itself
  /// for every object that is destroyed, so a thread never waits on a
  /// handler that no longer exists; when no thread waits on any handler
  /// that costs one load.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func handlerClosed<M: CallMachine>(koid handler: UInt64, machine: M) -> Int {
    guard openExchanges.load(ordering: .acquiring) != 0 else { return 0 }
    var released = 0
    while true {
      lock.lock()
      var slot = handlerIndex[handlerBucket(handler)]
      while slot != -1,
        exchanges[slot].handler != handler || exchanges[slot].state != .pending
      {
        slot = exchanges[slot].nextOfHandler
      }
      guard slot != -1 else {
        lock.unlock()
        return released
      }
      let ticket = settle(slot, .unhandled)
      lock.unlock()
      released += 1
      if let ticket { wake(ticket, machine) }
    }
  }
}
