import TarwinIPC
import TarwinSched

/// Fixed storage for one blocking `Channel.call` whose request travelled
/// through the channel queue rather than a direct switch.
public struct QueuedServiceWaitSlot {
  var service: UInt64 = 0
  var transaction: UInt64 = 0
  var caller: UInt64 = 0
  /// Thread that dequeued the request in Service.receive, or 0 while the
  /// request is still queued (or after that thread exited without replying).
  var server: UInt64 = 0
  /// Bucket heads live in every slot, including occupied ones. `call` chains
  /// are keyed by (service, transaction) and link every occupied slot;
  /// `server` chains are keyed by the serving thread and link only slots
  /// whose request has been received.
  var callHead = -1, callPrev = -1, callNext = -1
  var serverHead = -1, serverPrev = -1, serverNext = -1
  var nextFree = -1

  public init() {}
}

/// The outcome of recording one blocked blocking-`Channel.call` caller in
/// `QueuedServiceWaits` before its request is queued (IP-050). Room for the
/// record is checked before anything is sent, so a `noSpace` refusal means
/// nothing was sent and the caller was never blocked.
public enum QueuedServiceWaitAdmission: Equatable {
  case admitted
  /// The (service, transaction) pair already has a blocked caller.
  case duplicate
  case noSpace
  case invalid
}

/// The outcome of a server thread dequeueing a queued request in
/// `Service.receive`: whether the blocked caller's class now reaches the
/// server through the propagation graph. `notWaiting` is the ordinary answer
/// for asynchronous calls and already-ended waits, which lend nothing.
public enum QueuedServiceWaitServe: Equatable {
  /// The caller's class now reaches the server thread and everything that
  /// thread in turn waits on.
  case lent
  /// No blocked caller is recorded for the request: it is an asynchronous
  /// call, or its caller already stopped waiting. Nothing is lent.
  case notWaiting
  /// The request cannot lend: a thread received its own call, the request
  /// was already received, a thread's class is unknown, or the propagation
  /// graph refused the edge. The table and the graph are unchanged.
  case refused
  /// The edge exists but a scheduler update was refused. The graph is the
  /// truth; the composition's invariant is broken, never a reason to retry.
  case inconsistent
}

/// QoS propagation for synchronous calls that did not switch directly
/// (Tarwin §12.2 rule 3, §16.4).
///
/// A direct call runs the server on the caller's scheduling context, so the
/// server already has the caller's class. A call that found no parked server
/// on its CPU, or whose message is too large for the register path, is queued
/// on the channel and its caller blocks for the reply. From the moment a
/// server thread dequeues that request until the caller's wait ends (reply,
/// deadline, cancellation, peer close), the caller is "waiting on work done
/// by another through IPC": this table records the pair and keeps one `.ipc`
/// edge in the scheduler's `WaitPropagation` graph, so the server, and
/// anything the server itself waits on, runs at least at the caller's class.
///
/// A `Deadline` caller lends `UserInteractive`: its budget and period are a
/// scheduling context, which only the direct path donates.
///
/// The owner holds the scheduler's propagation lock across every mutating
/// call, and calls `releaseServer` for an exiting server thread before that
/// thread leaves the scheduler. A thread blocks in at most one call, so it is
/// the waiter of at most one entry.
public struct QueuedServiceWaits: ~Copyable {
  private let slots: IPCPinnedSlab<QueuedServiceWaitSlot>
  private var freeHead = -1
  /// Blocked callers recorded, received or not.
  public private(set) var count = 0

  // Invariant: `slots` is pinned storage that outlives this table and is
  // never touched outside it; each element is already initialized by the
  // caller as a `QueuedServiceWaitSlot`.
  public init?(slots: UnsafeMutableBufferPointer<QueuedServiceWaitSlot>) {
    let hasBase = unsafe slots.baseAddress != nil
    guard slots.count != 0, hasBase else { return nil }
    unsafe self.slots = IPCPinnedSlab(slots)
    for index in self.slots.indices {
      self.slots[index] = QueuedServiceWaitSlot()
      self.slots[index].nextFree = index + 1 == self.slots.count ? -1 : index + 1
    }
    freeHead = 0
  }

  public var capacity: Int { slots.count }

  private func bucket(_ key: UInt64) -> Int {
    fixedBucket(key, slots: slots.count)
  }

  private func callBucket(_ service: UInt64, _ transaction: UInt64) -> Int {
    bucket(service ^ (transaction &* 0x9e37_79b9_7f4a_7c15))
  }

  private func index(service: UInt64, transaction: UInt64) -> Int? {
    var index = slots[callBucket(service, transaction)].callHead
    while index >= 0 {
      if slots[index].service == service, slots[index].transaction == transaction { return index }
      index = slots[index].callNext
    }
    return nil
  }

  private mutating func linkServer(_ index: Int, _ server: UInt64) {
    let head = bucket(server)
    slots[index].server = server
    slots[index].serverPrev = -1
    slots[index].serverNext = slots[head].serverHead
    if slots[index].serverNext >= 0 { slots[slots[index].serverNext].serverPrev = index }
    slots[head].serverHead = index
  }

  private mutating func unlinkServer(_ index: Int) {
    let previous = slots[index].serverPrev
    let next = slots[index].serverNext
    if previous >= 0 {
      slots[previous].serverNext = next
    } else {
      slots[bucket(slots[index].server)].serverHead = next
    }
    if next >= 0 { slots[next].serverPrev = previous }
    slots[index].server = 0
    slots[index].serverPrev = -1
    slots[index].serverNext = -1
  }

  private mutating func release(_ index: Int) {
    let previous = slots[index].callPrev
    let next = slots[index].callNext
    if previous >= 0 {
      slots[previous].callNext = next
    } else {
      slots[callBucket(slots[index].service, slots[index].transaction)].callHead = next
    }
    if next >= 0 { slots[next].callPrev = previous }
    slots[index].service = 0
    slots[index].transaction = 0
    slots[index].caller = 0
    slots[index].callPrev = -1
    slots[index].callNext = -1
    slots[index].nextFree = freeHead
    freeHead = index
    count -= 1
  }

  /// The class the graph carries for a thread: a QoS class as it is, and
  /// `UserInteractive` for a `Deadline` thread.
  private static func carried(_ base: UInt8?) -> UInt8? {
    guard let base, (SchedClass.background...SchedClass.deadline).contains(base) else { return nil }
    return min(base, SchedClass.interactive)
  }

  /// Push the classes that changed downstream of `owner` to the scheduler.
  private static func cascade(
    from owner: UInt64, graph: borrowing WaitPropagation,
    baseClass: (UInt64) -> UInt8?, apply: (UInt64, UInt8) -> Bool
  ) -> Bool {
    graph.forEachPropagationUpdate(
      from: owner, baseClass: { carried(baseClass($0)) }, body: apply)
  }

  /// Record that thread `caller` blocks for the reply to a request it queued
  /// on `service` with `transaction`. Called under the service lock once the
  /// request is committed to the channel queue, before any server can
  /// dequeue it.
  public mutating func admit(
    service: UInt64, transaction: UInt64, caller: UInt64
  ) -> QueuedServiceWaitAdmission {
    guard service != 0, transaction != 0, caller != 0 else { return .invalid }
    guard index(service: service, transaction: transaction) == nil else { return .duplicate }
    let free = freeHead
    guard free >= 0 else { return .noSpace }
    freeHead = slots[free].nextFree
    slots[free].nextFree = -1
    slots[free].service = service
    slots[free].transaction = transaction
    slots[free].caller = caller
    slots[free].server = 0
    let head = callBucket(service, transaction)
    slots[free].callPrev = -1
    slots[free].callNext = slots[head].callHead
    if slots[free].callNext >= 0 { slots[slots[free].callNext].callPrev = free }
    slots[head].callHead = free
    count += 1
    return .admitted
  }

  /// The blocked caller of a request, if one is recorded.
  public func caller(service: UInt64, transaction: UInt64) -> UInt64? {
    index(service: service, transaction: transaction).map { slots[$0].caller }
  }

  /// The thread serving a request, if it has been received and that thread
  /// has not exited.
  public func server(service: UInt64, transaction: UInt64) -> UInt64? {
    guard let index = index(service: service, transaction: transaction),
      slots[index].server != 0
    else { return nil }
    return slots[index].server
  }

  /// Thread `server` dequeued the request in Service.receive. `baseClass`
  /// returns a thread's own scheduling class (not a propagated one), or nil
  /// for an unknown thread; `apply` installs a thread's propagated class in
  /// the scheduler and returns false if it cannot.
  public mutating func serve(
    service: UInt64, transaction: UInt64, server: UInt64,
    graph: inout WaitPropagation,
    baseClass: (UInt64) -> UInt8?, apply: (UInt64, UInt8) -> Bool
  ) -> QueuedServiceWaitServe {
    guard let index = index(service: service, transaction: transaction) else {
      return .notWaiting
    }
    let caller = slots[index].caller
    guard server != 0, server != caller, slots[index].server == 0,
      let waiterClass = Self.carried(baseClass(caller)),
      let ownerClass = Self.carried(baseClass(server)),
      graph.begin(
        .ipc, waiter: caller, owner: server, waiterClass: waiterClass, ownerClass: ownerClass)
        != nil
    else { return .refused }
    linkServer(index, server)
    return Self.cascade(from: server, graph: graph, baseClass: baseClass, apply: apply)
      ? .lent : .inconsistent
  }

  /// The caller's own class changed while it waits. Returns false when no
  /// served call is recorded or the scheduler refused an update.
  public func reclassify(
    service: UInt64, transaction: UInt64, graph: borrowing WaitPropagation,
    baseClass: (UInt64) -> UInt8?, apply: (UInt64, UInt8) -> Bool
  ) -> Bool {
    guard let index = index(service: service, transaction: transaction),
      slots[index].server != 0,
      let waiterClass = Self.carried(baseClass(slots[index].caller)),
      graph.reclassify(waiter: slots[index].caller, to: waiterClass)
    else { return false }
    return Self.cascade(
      from: slots[index].server, graph: graph, baseClass: baseClass, apply: apply)
  }

  /// The caller's wait ended: the reply was matched, its deadline expired,
  /// it was cancelled, or the channel closed. Returns the caller, or nil when
  /// no blocked caller was recorded (so a late reply finds nothing). The
  /// server and everything downstream of it drop back to what their other
  /// waiters still lend.
  @discardableResult
  public mutating func end(
    service: UInt64, transaction: UInt64, graph: inout WaitPropagation,
    baseClass: (UInt64) -> UInt8?, apply: (UInt64, UInt8) -> Bool
  ) -> UInt64? {
    guard let index = index(service: service, transaction: transaction) else { return nil }
    let caller = slots[index].caller
    let server = slots[index].server
    if server != 0 {
      unlinkServer(index)
      if graph.end(.ipc, waiter: caller, owner: server) {
        _ = Self.cascade(from: server, graph: graph, baseClass: baseClass, apply: apply)
      }
    }
    release(index)
    return caller
  }

  /// Server thread `thread` is exiting. Every call it received and has not
  /// answered stops lending to it; the callers keep waiting, because another
  /// server thread, the deadline or the channel's closure still ends each
  /// call. Returns how many calls were detached. Cost follows the calls this
  /// thread holds.
  @discardableResult
  public mutating func releaseServer(
    _ thread: UInt64, graph: inout WaitPropagation,
    baseClass: (UInt64) -> UInt8?, apply: (UInt64, UInt8) -> Bool
  ) -> Int {
    guard thread != 0 else { return 0 }
    var detached = 0
    var index = slots[bucket(thread)].serverHead
    while index >= 0 {
      let next = slots[index].serverNext
      if slots[index].server == thread {
        let caller = slots[index].caller
        unlinkServer(index)
        _ = graph.end(.ipc, waiter: caller, owner: thread)
        detached += 1
      }
      index = next
    }
    if detached != 0 {
      _ = Self.cascade(from: thread, graph: graph, baseClass: baseClass, apply: apply)
    }
    return detached
  }
}
