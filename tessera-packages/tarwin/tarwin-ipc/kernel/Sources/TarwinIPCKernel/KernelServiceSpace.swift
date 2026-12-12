import TarwinABI
import TarwinIPC
import TarwinIPCChannels
import TarwinObject
import TarwinSched
import TarwinSync

/// Copy-only transfer owner for the compatibility forms of the service-call
/// operations. Its zero page size makes every payload ineligible for §16.1
/// copy-on-write transfer, exactly as before the production composition wired
/// the memory manager through.
private struct KernelNoServicePageTransfers: ChannelPageTransfers {
  @_semantics("tarwin.context.any")
  init() {}
  var pageSize: UInt64 { 0 }
  mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    .internalFailure
  }
  mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool { false }
  mutating func releaseCopyOnWrite(_ token: UInt64) {}
}

/// What one binding still owes other CPUs: a receiver to wake for a queued
/// request, or its teardown after an end of its channel closed. A binding's
/// work is addressed to one CPU at a time and passed on when that CPU has
/// done its share, so a CPU finds its work in a chain of its own.
@safe
public struct KernelServiceWork {
  /// The service's channel end, referenced while the binding lives.
  var header: UnsafePointer<ObjectHeader>?
  var target: Int32 = -1
  var next = -1, prev = -1
  var flags: UInt8 = 0

  static var wake: UInt8 {
    @_semantics("tarwin.context.any") get { 1 }
  }
  static var teardown: UInt8 {
    @_semantics("tarwin.context.any") get { 2 }
  }
  static var unbind: UInt8 {
    @_semantics("tarwin.context.any") get { 4 }
  }

  // Invariant: nil refers to no object; a work slot's header is
  // dereferenced only after `binding` has stored a live one.
  @_semantics("tarwin.context.any")
  public init() { unsafe header = nil }
}

/// The machine-wide tables of synchronous calls, under the space's lock.
public struct KernelServiceTables: ~Copyable {
  @_semantics("tarwin.context.any")
  init(bindings: consuming ServiceBindingTable, parking: consuming ServiceParking, serving: consuming ServiceParking, queued: consuming QueuedServiceWaits) {
    self.bindings = bindings
    self.parking = parking
    self.serving = serving
    self.queued = queued
  }

  var bindings: ServiceBindingTable
  /// Receivers parked in Service.receive, by (service, CPU).
  var parking: ServiceParking
  /// Calls running on a donated scheduling context, by (service, CPU).
  var serving: ServiceParking
  var queued: QueuedServiceWaits
}

/// One CPU's receivers and donations. Only that CPU touches them, with
/// preemption off, because a parked receiver and a donation are tokens of
/// that CPU's scheduler state.
public struct KernelServiceLocal<CPU: DirectSwitchCPU & ~Copyable>: ~Copyable {
  var waiters: ServiceWaiters<CPU>
  var active: ActiveServiceCalls<CPU>

  @_semantics("tarwin.context.any")
  init(waiters: consuming ServiceWaiters<CPU>, active: consuming ActiveServiceCalls<CPU>) {
    self.waiters = waiters
    self.active = active
  }
}

/// The outcome of one `Service.receive` step in the kernel's service space.
/// `received` means a queued request was copied out and the calling thread
/// now serves it; `parked` means the thread is recorded as a receiver and
/// must switch away, running again with a request in its message area,
/// because a request was queued or because the wait was withdrawn.
public enum KernelServiceReceive: Equatable {
  /// A queued request was copied out; the calling thread now serves it.
  case received(transaction: UInt64, bytes: Int, handles: Int)
  /// The thread is recorded as waiting and has to switch away. It runs
  /// again with a request in its message area (a direct call), because a
  /// request was queued, or because the wait was withdrawn.
  case parked
  /// The next message is not a request; it stays for Channel.read.
  case ordinaryMessage
  case failed(ChannelStatus)
  /// No room for another binding or parked receiver.
  case exhausted
}

public enum KernelServiceStart: Equatable {
  /// `service` names the call's service for `endCall`. When `notify` is not
  /// nil that CPU has work: send it the service notification.
  case started(BlockingCallStart, service: UInt64, notify: UInt32?)
  case failed(code: UInt32)
}

/// Where a thread that replies and waits takes its next request
/// (`KernelServiceSpace.reply`): the buffers `receive` is given.
@safe public struct KernelServiceWait {
  var bytes: UnsafeMutableRawBufferPointer
  var names: UnsafeMutableBufferPointer<UInt64>
  var size: UnsafeMutablePointer<ChannelSize>
  var areaBytes: UnsafeMutableRawBufferPointer?
  var areaNames: UnsafeMutableBufferPointer<UInt64>?
  var areaTransit: UnsafeMutableBufferPointer<ObjectGrant>?

  // Invariant: The caller keeps every buffer pinned while the thread may be
  // parked, as for `KernelServiceSpace.receive`.
  public init(
    bytes: UnsafeMutableRawBufferPointer, names: UnsafeMutableBufferPointer<UInt64>,
    size: UnsafeMutablePointer<ChannelSize>,
    areaBytes: UnsafeMutableRawBufferPointer? = nil,
    areaNames: UnsafeMutableBufferPointer<UInt64>? = nil,
    areaTransit: UnsafeMutableBufferPointer<ObjectGrant>? = nil
  ) {
    // Invariant: the caller keeps every buffer pinned while the thread may
    // be parked, as `KernelServiceSpace.receive` requires; storing the
    // pointers themselves touches nothing.
    unsafe self.bytes = bytes
    // Invariant: as above.
    unsafe self.names = names
    // Invariant: as above.
    unsafe self.size = size
    // Invariant: as above.
    unsafe self.areaBytes = areaBytes
    // Invariant: as above.
    unsafe self.areaNames = areaNames
    // Invariant: as above.
    unsafe self.areaTransit = areaTransit
  }
}

/// The outcome of one `Service.reply` step. `switched` and
/// `switchedAndParked` are the direct endings: the reply is in the caller's
/// buffers and the CPU runs the caller again, with the replying thread
/// parked as a receiver when it answered in the waiting form (IP-082).
/// `queued` means the reply travels as an ordered channel message and names
/// the blocked caller to wake, zero for an asynchronous call.
public enum KernelServiceReply: Equatable {
  /// The reply is in the caller's buffers and the CPU runs the caller again.
  case switched
  /// As `switched`, and the replying thread is parked as a receiver of the
  /// service, as after a `receive` that returned `.parked` (IP-082).
  case switchedAndParked
  /// The reply is in the channel; wake `caller`, a thread blocked in
  /// Channel.call (0 when the call was asynchronous).
  case queued(caller: UInt64)
  /// No such call is being served on this CPU, nor is one queued.
  case notFound
  case rejected
  case wouldBlock
  case failed(ChannelStatus)
  case inconsistent
}

/// The kernel's synchronous calls (Tarwin §16.4): the Service objects bound
/// to channel ends, the receivers parked in Service.receive and the calls
/// running on a donated scheduling context, for every CPU, over the
/// channels of a `KernelChannelSpace`. All storage is the owner's; nothing
/// is allocated and no operation scans a table.
///
/// Every operation runs with preemption off on the CPU whose scheduler
/// state and index it is given. An operation that takes a channel pair runs
/// under that pair's lock (`KernelChannelSpace.withPair` or the `closed`
/// callback of `settle`), under the handle-table locks of the tables it is
/// given. Lock order: handle tables, a channel's lock, the scheduler's
/// propagation lock (around `graph`), this space's lock, then the channel
/// space's gate (IP-061).
///
/// A binding holds a reference to its channel end, so the pair outlives the
/// teardown that crosses CPUs: when an end closes, `endpointClosed` tears
/// down what this CPU holds and names the next CPU that holds something; the
/// kernel sends that CPU its service notification and the CPU calls
/// `runWork`. The same notification wakes a receiver parked on another CPU
/// for a queued request (IP-049).
@safe
public struct KernelServiceSpace<CPU: DirectSwitchCPU & ~Copyable>: ~Copyable, @unchecked Sendable {
  public let channels: UnsafePointer<KernelChannelSpace>
  private let koids: UnsafePointer<KoidSource>
  private let tables: UnsafeMutablePointer<KernelServiceTables>
  private let locals: ChannelSlab<KernelServiceLocal<CPU>>
  private let work: ChannelSlab<KernelServiceWork>
  /// Per CPU, the first binding slot with work for it; under the lock.
  private let workHeads: ChannelSlab<Int>
  private let lock = KernelSpinLock()

  public var cpus: Int {
    @_semantics("tarwin.context.any") get { locals.count }
  }

  /// All storage is pinned, uninitialized kernel memory that outlives the
  /// space. `locals` and `workHeads` have one element per CPU;
  /// `work` and `bindingObjects` one per binding slot; `waiterSlots` and
  /// `activeSlots` are split evenly between the CPUs.
  // Invariant: The caller's promise above, taken once. Every region formed
  // below is inside the buffer whose count was just checked.
  @_semantics("tarwin.context.any")
  public init?(
    channels: UnsafePointer<KernelChannelSpace>, koids: UnsafePointer<KoidSource>,
    tables: UnsafeMutablePointer<KernelServiceTables>,
    locals: UnsafeMutableBufferPointer<KernelServiceLocal<CPU>>,
    workHeads: UnsafeMutableBufferPointer<Int>,
    bindingSlots: UnsafeMutableBufferPointer<ServiceBindingSlot>,
    bindingObjects: UnsafeMutableBufferPointer<ServiceBindingObjectStorage>,
    work: UnsafeMutableBufferPointer<KernelServiceWork>,
    parkSlots: UnsafeMutableBufferPointer<ServiceParkSlot>,
    servingSlots: UnsafeMutableBufferPointer<ServiceParkSlot>,
    queuedSlots: UnsafeMutableBufferPointer<QueuedServiceWaitSlot>,
    waiterSlots: UnsafeMutableBufferPointer<ServiceWaiterSlot<CPU>>,
    activeSlots: UnsafeMutableBufferPointer<ActiveServiceCallSlot<CPU>>
  ) {
    let cpus = locals.count
    guard cpus >= 1, cpus <= Int(Int32.max), workHeads.count == cpus,
      let localSlab = unsafe ChannelSlab(locals), let headSlab = unsafe ChannelSlab(workHeads),
      let workSlab = unsafe ChannelSlab(work), work.count == bindingSlots.count,
      let waiterBase = waiterSlots.baseAddress, let activeBase = activeSlots.baseAddress,
      let bindingObjectBase = bindingObjects.baseAddress,
      waiterSlots.count >= cpus, waiterSlots.count % cpus == 0,
      activeSlots.count >= cpus, activeSlots.count % cpus == 0
    else { return nil }
    unsafe bindingSlots.initialize(repeating: ServiceBindingSlot())
    for index in bindingObjects.indices {
      unsafe (bindingObjectBase + index).initialize(to: ServiceBindingObjectStorage())
    }
    unsafe parkSlots.initialize(repeating: ServiceParkSlot())
    unsafe servingSlots.initialize(repeating: ServiceParkSlot())
    unsafe queuedSlots.initialize(repeating: QueuedServiceWaitSlot())
    unsafe waiterSlots.initialize(repeating: ServiceWaiterSlot())
    for index in 0..<activeSlots.count {
      unsafe (activeBase + index).initialize(to: ActiveServiceCallSlot())
    }
    guard
      let bindings = unsafe ServiceBindingTable(slots: bindingSlots, objects: bindingObjects),
      let parking = unsafe ServiceParking(slots: parkSlots),
      let serving = unsafe ServiceParking(slots: servingSlots),
      let queued = unsafe QueuedServiceWaits(slots: queuedSlots)
    else { return nil }
    let waitersEach = waiterSlots.count / cpus
    let activeEach = activeSlots.count / cpus
    for cpu in 0..<cpus {
      guard
        let waiters = unsafe ServiceWaiters<CPU>(
          slots: .init(start: waiterBase + cpu * waitersEach, count: waitersEach)),
        let active = unsafe ActiveServiceCalls<CPU>(
          slots: .init(start: activeBase + cpu * activeEach, count: activeEach))
      else { return nil }
      localSlab.initialize(cpu, to: KernelServiceLocal(waiters: waiters, active: active))
      headSlab.initialize(cpu, to: -1)
    }
    for slot in 0..<workSlab.count { workSlab.initialize(slot, to: KernelServiceWork()) }
    unsafe tables.initialize(
      to: KernelServiceTables(
        bindings: bindings, parking: parking, serving: serving, queued: queued))
    unsafe self.channels = channels
    unsafe self.koids = koids
    unsafe self.tables = tables
    self.locals = localSlab
    self.work = workSlab
    self.workHeads = headSlab
  }

  // MARK: Counters, each read under the lock.

  /// Service objects bound to channel ends.
  public var bindingCount: Int {
    @_semantics("tarwin.context.any") get {
      lock.lock()
      defer { lock.unlock() }
      // Invariant: `tables` is the pinned storage the initializer was promised.
      return unsafe tables.pointee.bindings.count
    }
  }

  /// Threads blocked in Channel.call on a queued request.
  public var queuedCount: Int {
    @_semantics("tarwin.context.any") get {
      lock.lock()
      defer { lock.unlock() }
      // Invariant: As above.
      return unsafe tables.pointee.queued.count
    }
  }

  /// Receivers of the service bound to `endpoint` parked on `cpu`.
  // Invariant: `tables` is the pinned storage the initializer was promised;
  // the caller holds a reference to `endpoint`.
  @_semantics("tarwin.context.any")
  public func parked(endpoint: UnsafePointer<ObjectHeader>, pair: borrowing ChannelPair, cpu: UInt32)
    -> UInt32
  {
    lock.lock()
    defer { lock.unlock() }
    // Invariant: the pair keeps both of its headers mapped while its lock
    // is held.
    guard let end = unsafe pair.end(of: endpoint),
      // Invariant: `tables` is the pinned storage the initializer was
      // promised; `endpoint` is a header of `pair`, kept mapped while the
      // pair's lock is held.
      let service = unsafe tables.pointee.bindings.binding(
        endpoint: endpoint.pointee.koid, pair: pair, end: end)
    else { return 0 }
    // Invariant: `tables` is the pinned storage the initializer was promised.
    return unsafe tables.pointee.parking.parked(service: service.service, cpu: cpu)
  }

  /// The earliest deadline of a call served on `cpu`, for its timer.
  @_semantics("tarwin.context.any")
  public func nextDeadline(on cpu: UInt32) -> UInt64? {
    locals[Int(cpu)].active.nextDeadline
  }

  // MARK: Work chains. Caller holds the lock.

  @_semantics("tarwin.context.any")
  private func unchain(_ slot: Int) {
    let target = work[slot].target
    guard target >= 0 else { return }
    let previous = work[slot].prev
    let next = work[slot].next
    if previous >= 0 { work[previous].next = next } else { workHeads[Int(target)] = next }
    if next >= 0 { work[next].prev = previous }
    work[slot].prev = -1
    work[slot].next = -1
    work[slot].target = -1
  }

  @_semantics("tarwin.context.any")
  private func chain(_ slot: Int, to cpu: UInt32) {
    precondition(work[slot].target < 0, "service work is addressed to one CPU at a time")
    let head = workHeads[Int(cpu)]
    work[slot].prev = -1
    work[slot].next = head
    if head >= 0 { work[head].prev = slot }
    workHeads[Int(cpu)] = slot
    work[slot].target = Int32(cpu)
  }

  /// Address a binding's wake to `cpu` unless its work is already on its way.
  @_semantics("tarwin.context.any")
  private func requestWake(_ slot: Int, on cpu: UInt32) -> UInt32? {
    guard work[slot].target < 0 else { return nil }
    work[slot].flags |= KernelServiceWork.wake
    chain(slot, to: cpu)
    return cpu
  }

  // MARK: Bindings. Caller holds the pair's lock and the lock.

  /// The binding of `endpoint`, minted on first use. Nil when the end is
  /// closed or being torn down, or the table is full (`full`).
  // Invariant: `tables` and `koids` are the pinned storage the initializer
  // was promised; `endpoint` is a header of `pair`, kept mapped by the
  // channel space while the pair's lock is held.
  @_semantics("tarwin.context.any")
  private func binding(
    _ endpoint: UnsafePointer<ObjectHeader>, _ pair: borrowing ChannelPair, _ end: ChannelEnd,
    full: inout Bool
  ) -> ServiceEnd? {
    let koid = unsafe endpoint.pointee.koid
    if let slot = unsafe tables.pointee.bindings.slot(endpoint: koid) {
      guard work[slot].flags & KernelServiceWork.unbind == 0 else { return nil }
      return unsafe tables.pointee.bindings.binding(endpoint: koid, pair: pair, end: end)
    }
    // A closed end has dropped its queue: nothing can arrive, nothing binds.
    var size = ChannelSize()
    if pair.peek(at: end) == nil, pair.peek(at: end, size: &size) == .peerClosed { return nil }
    guard unsafe endpoint.pointee.retainIfLive() else { return nil }
    let bound = unsafe tables.pointee.bindings.bind(
      source: koids.pointee, ownerJob: endpoint.pointee.ownerJob, pair: pair, end: end)
    guard case .bound(let service) = bound,
      let slot = unsafe tables.pointee.bindings.slot(endpoint: koid)
    else {
      // The reference just taken is not the last: the pair's lock keeps the
      // end from being destroyed under its caller.
      _ = unsafe endpoint.pointee.release()
      if case .noSpace = bound { full = true }
      return nil
    }
    work[slot] = KernelServiceWork()
    unsafe work[slot].header = endpoint
    return service
  }

  // MARK: Service.receive

  /// Service.receive on the channel end `endpoint` by the running thread
  /// `server`: take the next queued request, or park the thread as a
  /// receiver of the end's service, minted on the first receive. `bytes`,
  /// `names` and `size` stay pinned while the thread is parked; a direct
  /// call delivers into their first 128 bytes and 4 names, or into the
  /// thread's message area `areaBytes` and `areaNames` when given (pinned as
  /// long), never more than `bytes` and `names` have room for. `table` is
  /// the receiving process's. With `areaTransit`, a direct call whose sender
  /// does not hold `table` leaves its handles there (`ServiceArea.transit`).
  // Invariant: `tables` is the pinned storage the initializer was promised;
  // `endpoint` is referenced by the caller and `pair` is its pair.
  @_semantics("tarwin.context.any")
  public func receive(
    endpoint: UnsafePointer<ObjectHeader>, pair: inout ChannelPair, server: UInt64,
    bytes: UnsafeMutableRawBufferPointer, names: UnsafeMutableBufferPointer<UInt64>,
    size: UnsafeMutablePointer<ChannelSize>, table: inout HandleTable,
    areaBytes: UnsafeMutableRawBufferPointer? = nil,
    areaNames: UnsafeMutableBufferPointer<UInt64>? = nil,
    areaTransit: UnsafeMutableBufferPointer<ObjectGrant>? = nil,
    cpu: inout CPU, on index: UInt32, now: UInt64,
    graph: inout WaitPropagation, baseClass: (UInt64) -> UInt8?,
    apply: (UInt64, UInt8) -> Bool, notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> KernelServiceReceive {
    var transfers = KernelNoServicePageTransfers()
    return unsafe receive(
      endpoint: endpoint, pair: &pair, server: server, bytes: bytes, names: names,
      size: size, table: &table, areaBytes: areaBytes, areaNames: areaNames,
      areaTransit: areaTransit, transfers: &transfers, cpu: &cpu, on: index, now: now,
      graph: &graph, baseClass: baseClass, apply: apply, notify: notify)
  }

  /// Transfer-aware `receive`, able to dequeue service requests committed as
  /// §16.1 copy-on-write snapshots.
  @_semantics("tarwin.context.any")
  public func receive<Transfers: ChannelPageTransfers & ~Copyable>(
    endpoint: UnsafePointer<ObjectHeader>, pair: inout ChannelPair, server: UInt64,
    bytes: UnsafeMutableRawBufferPointer, names: UnsafeMutableBufferPointer<UInt64>,
    size: UnsafeMutablePointer<ChannelSize>, table: inout HandleTable,
    areaBytes: UnsafeMutableRawBufferPointer? = nil,
    areaNames: UnsafeMutableBufferPointer<UInt64>? = nil,
    areaTransit: UnsafeMutableBufferPointer<ObjectGrant>? = nil,
    transfers: inout Transfers,
    cpu: inout CPU, on index: UInt32, now: UInt64,
    graph: inout WaitPropagation, baseClass: (UInt64) -> UInt8?,
    apply: (UInt64, UInt8) -> Bool, notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> KernelServiceReceive {
    // Invariant: `endpoint` is referenced by the caller and `pair` keeps
    // both of its headers mapped while its lock is held.
    guard let end = unsafe pair.end(of: endpoint) else { return .failed(.invalidArgument) }
    lock.lock()
    defer { lock.unlock() }
    var full = false
    // Invariant: `tables` is the pinned storage the initializer was promised.
    guard let service = unsafe binding(endpoint, pair, end, full: &full) else {
      return full ? .exhausted : .failed(.peerClosed)
    }
    if pair.peek(at: end) != nil {
      // Invariant: `bytes`, `names` and `size` are pinned for the call as
      // the caller promised, and a queued request is read into no more
      // than their counts.
      let result = unsafe ServiceQueuedReceiver.receive(
        service: service, pair: &pair, into: bytes, names: names, table: &table,
        size: &size.pointee, transfers: &transfers, notify: notify)
      switch result {
      case .received(let transaction):
        // Not waiting: the request came from an asynchronous call.
        // Invariant: `tables` is the pinned storage the initializer was
        // promised.
        _ = unsafe tables.pointee.queued.serve(
          service: service.service, transaction: transaction, server: server, graph: &graph,
          baseClass: baseClass, apply: apply)
        // Invariant: `size` is the pinned output the caller promised.
        return unsafe .received(
          transaction: transaction, bytes: size.pointee.bytes, handles: size.pointee.handles)
      case .ordinaryMessage: return .ordinaryMessage
      case .unavailable(let status): return .failed(status)
      }
    }
    // Invariant: `bytes`, `names` and the area buffers stay pinned while
    // the thread may be parked, as the caller promised; each rebased
    // prefix is inside its buffer by the count taken.
    let area = unsafe ServiceArea(
      bytes: .init(rebasing: (areaBytes ?? bytes).prefix(min(128, bytes.count))),
      names: .init(rebasing: (areaNames ?? names).prefix(min(4, names.count))),
      size: size, table: table,
      transit: areaTransit.map {
        // Invariant: as above.
        unsafe .init(start: $0.baseAddress, count: min(min($0.count, 4), names.count))
      })
    // Invariant: `locals` is the per-CPU slab the initializer was promised
    // and `index` is a CPU of it; the area is pinned as promised above
    // while the thread is parked.
    if unsafe locals[Int(index)].waiters.receive(
      service: service, pair: pair, into: area, cpu: &cpu, now: now,
      parking: &tables.pointee.parking, on: index)
    {
      return .parked
    }
    var probe = ChannelSize()
    return pair.peek(at: end, size: &probe) == .peerClosed ? .failed(.peerClosed) : .exhausted
  }

  /// End the wait of `thread`, parked on this CPU in Service.receive (its
  /// deadline passed or the wait was cancelled). False when it was not
  /// parked: a request reached it first.
  // Invariant: `tables` is the pinned storage the initializer was promised.
  @_semantics("tarwin.context.any")
  public func withdraw(thread: UInt64, cpu: inout CPU, on index: UInt32, now: UInt64) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return unsafe locals[Int(index)].waiters.withdraw(
      thread: thread, cpu: &cpu, now: now, parking: &tables.pointee.parking, on: index)
  }

  // MARK: Channel.call

  /// The blocking Channel.call of thread `caller` from `end` of `pair`
  /// (`BlockingChannelCall.start`): switch to a receiver parked on this CPU,
  /// lending it the caller's scheduling context, or queue the request and
  /// record the blocked caller. `sender` is the caller's table; `receiver`
  /// the table of the process whose threads receive on the other end. Pass
  /// `direct` false to make the request take the channel path. `output`
  /// stays pinned until the call ends.
  // Invariant: `receiver` is exclusively the caller's for the call.
  @_semantics("tarwin.context.any")
  public func startCall(
    pair: inout ChannelPair, from end: ChannelEnd, caller: UInt64, deadline: UInt64,
    message: ServiceMessage, output: BlockingCallOutput,
    sender: inout HandleTable, receiver: inout HandleTable, direct: Bool = true,
    cpu: inout CPU, on index: UInt32, now: UInt64,
    invalidate: (UInt64) -> Void, retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> KernelServiceStart {
    withUnsafeMutablePointer(to: &receiver) {
      unsafe startCall(
        pair: &pair, from: end, caller: caller, deadline: deadline, message: message,
        output: output, sender: &sender, peer: $0, direct: direct, cpu: &cpu, on: index,
        now: now, invalidate: invalidate, retire: retire, notify: notify)
    }
  }

  /// `startCall` with the receiving process's table as `peer`, write-locked
  /// and distinct from `sender`, or nil when its lock is not held (IP-065).
  /// Without it a request that carries no handle still switches to a
  /// receiver of another process parked on this CPU; a request with handles,
  /// or to a receiver of the caller's own process, takes the channel path.
  // Invariant: `tables` is the pinned storage the initializer was promised;
  // the pair keeps both of its headers mapped while its lock is held.
  @_semantics("tarwin.context.any")
  public func startCall(
    pair: inout ChannelPair, from end: ChannelEnd, caller: UInt64, deadline: UInt64,
    message: ServiceMessage, output: BlockingCallOutput,
    sender: inout HandleTable, peer: UnsafeMutablePointer<HandleTable>?, direct: Bool = true,
    cpu: inout CPU, on index: UInt32, now: UInt64,
    invalidate: (UInt64) -> Void, retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> KernelServiceStart {
    var transfers = KernelNoServicePageTransfers()
    return unsafe startCall(
      pair: &pair, from: end, caller: caller, deadline: deadline, message: message,
      output: output, sender: &sender, peer: peer, transfers: &transfers, direct: direct,
      cpu: &cpu, on: index, now: now, invalidate: invalidate, retire: retire, notify: notify)
  }

  /// Transfer-aware `startCall`; a queued request whose large payload is
  /// page-aligned uses the channel's §16.1 copy-on-write snapshot.
  @_semantics("tarwin.context.any")
  public func startCall<Transfers: ChannelPageTransfers & ~Copyable>(
    pair: inout ChannelPair, from end: ChannelEnd, caller: UInt64, deadline: UInt64,
    message: ServiceMessage, output: BlockingCallOutput,
    sender: inout HandleTable, peer: UnsafeMutablePointer<HandleTable>?,
    transfers: inout Transfers, direct: Bool = true,
    cpu: inout CPU, on index: UInt32, now: UInt64,
    invalidate: (UInt64) -> Void, retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> KernelServiceStart {
    let serverEnd: ChannelEnd = end == .a ? .b : .a
    // Invariant: the pair keeps both of its headers mapped while its lock
    // is held.
    let endpoint = unsafe pair.header(of: serverEnd)
    lock.lock()
    defer { lock.unlock() }
    var full = false
    // Invariant: `tables` is the pinned storage the initializer was
    // promised; `endpoint` is a header of `pair`, kept mapped while the
    // pair's lock is held.
    guard let service = unsafe binding(endpoint, pair, serverEnd, full: &full),
      let slot = unsafe tables.pointee.bindings.slot(endpoint: service.endpoint)
    else { return .failed(code: full ? 30 : 27) }
    // A donation is recorded by (service, CPU) so a close finds it; without
    // room for the record the request is queued instead.
    // Invariant: `tables` is the pinned storage the initializer was promised.
    let switchable = unsafe direct
      && tables.pointee.serving.canPark(service: service.service, cpu: index)
    // Invariant: `tables` and the per-CPU slabs are the pinned storage the
    // initializer was promised; `peer`, when given, is a locked table
    // distinct from `sender`, and `output` stays pinned until the call ends.
    let start = unsafe BlockingChannelCall<CPU>.start(
      service: service, pair: &pair, from: end, caller: caller, deadline: deadline, now: now,
      cpu: &cpu, on: index, waiters: &locals[Int(index)].waiters,
      active: &locals[Int(index)].active, parking: &tables.pointee.parking,
      queued: &tables.pointee.queued, message: message, output: output,
      sender: &sender, peer: peer, transfers: &transfers, invalidate: invalidate,
      retire: retire, notify: notify, direct: switchable)
    switch start {
    case .switched:
      // Invariant: `tables` is the pinned storage the initializer was
      // promised.
      guard unsafe tables.pointee.serving.park(service: service.service, cpu: index) else {
        preconditionFailure("serving directory changed under the service lock")
      }
      // Invariant: the payload of `start` is what `start` itself keeps
      // pinned for the call's life.
      return unsafe .started(start, service: service.service, notify: nil)
    case .blocked(_, let wake):
      var other: UInt32? = nil
      if case .remote(let remote) = wake { other = requestWake(slot, on: remote) }
      // Invariant: as for the `.switched` case above.
      return unsafe .started(start, service: service.service, notify: other)
    case .failed(let code): return .failed(code: code)
    }
  }

  /// The blocking call `transaction` to `service` (the koid `startCall`
  /// returned) is over, however it ended: forget its blocked caller and take
  /// back the class its server inherited (IP-050).
  // Invariant: `tables` is the pinned storage the initializer was promised.
  @_semantics("tarwin.context.any")
  public func endCall(
    service: UInt64, transaction: UInt64, graph: inout WaitPropagation,
    baseClass: (UInt64) -> UInt8?, apply: (UInt64, UInt8) -> Bool
  ) {
    lock.lock()
    defer { lock.unlock() }
    _ = unsafe tables.pointee.queued.end(
      service: service, transaction: transaction, graph: &graph, baseClass: baseClass,
      apply: apply)
  }

  /// A request was queued for `end` of `pair` by another path (Channel.write,
  /// an asynchronous Channel.call): wake a receiver parked for it. Returns
  /// the CPU to send the service notification, when the receiver is there.
  // Invariant: As for `startCall`.
  @_semantics("tarwin.context.any")
  public func requestQueued(
    pair: borrowing ChannelPair, at end: ChannelEnd, cpu: inout CPU, on index: UInt32, now: UInt64
  ) -> UInt32? {
    let koid = pair.endpointKoid(end)
    lock.lock()
    defer { lock.unlock() }
    guard let slot = unsafe tables.pointee.bindings.slot(endpoint: koid),
      let service = unsafe tables.pointee.bindings.binding(endpoint: koid, pair: pair, end: end)
    else { return nil }
    let wake = unsafe locals[Int(index)].waiters.wakeForQueuedMessage(
      service: service, pair: pair, cpu: &cpu, now: now, parking: &tables.pointee.parking,
      on: index)
    guard case .remote(let other) = wake else { return nil }
    return requestWake(slot, on: other)
  }

  // MARK: Service.reply

  /// The thread whose call `transaction` is being served on this CPU on a
  /// donated scheduling context: the process whose table a direct reply
  /// needs. Nil when the call is not served here (it was queued).
  // Invariant: As for `receive`.
  @_semantics("tarwin.context.any")
  public func directCaller(
    endpoint: UnsafePointer<ObjectHeader>, pair: borrowing ChannelPair, transaction: UInt64,
    on index: UInt32
  ) -> UInt64? {
    lock.lock()
    defer { lock.unlock() }
    guard let end = unsafe pair.end(of: endpoint),
      let service = unsafe tables.pointee.bindings.binding(
        endpoint: endpoint.pointee.koid, pair: pair, end: end)
    else { return nil }
    return locals[Int(index)].active.caller(service: service, transaction: transaction)
  }

  /// Service.reply to `transaction` from the service end `endpoint`. A call
  /// served on this CPU's donated context is answered into the caller's
  /// buffers and the CPU switches back to the caller; `receiver` is the
  /// caller's table (`directCaller`), nil when its lock is not held: a reply
  /// with handles to such a call then goes through the caller's end of the
  /// channel, where the caller installs them itself (IP-065), and fails
  /// `.wouldBlock` when that end is full. Any other call is answered through
  /// the channel.
  ///
  /// With `wait`, the replying thread asks to be left waiting for its next
  /// request on the end (IP-082) into the buffers `wait` names, as `receive`
  /// would park it. It is, and the result is `.switchedAndParked`, when the
  /// call was served on this CPU's donated context, nothing is queued for
  /// the end, there is room to record the receiver and the scheduler parks
  /// a replying server. Every other reply ends as it does without `wait`
  /// and the thread calls `receive` itself.
  // Invariant: As for `receive`. `receiver`, when given, is a locked table
  // distinct from `sender`. The buffers of `wait` are pinned as `receive`
  // requires of its own.
  @_semantics("tarwin.context.any")
  public func reply(
    endpoint: UnsafePointer<ObjectHeader>, pair: inout ChannelPair, transaction: UInt64,
    message: ServiceMessage, sender: inout HandleTable,
    receiver: UnsafeMutablePointer<HandleTable>?, wait: KernelServiceWait? = nil,
    cpu: inout CPU, on index: UInt32, now: UInt64,
    invalidate: (UInt64) -> Void, retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> KernelServiceReply {
    var transfers = KernelNoServicePageTransfers()
    return unsafe reply(
      endpoint: endpoint, pair: &pair, transaction: transaction, message: message,
      sender: &sender, receiver: receiver, transfers: &transfers, wait: wait,
      cpu: &cpu, on: index, now: now, invalidate: invalidate, retire: retire, notify: notify)
  }

  /// Transfer-aware `reply`; a queued reply whose large payload is
  /// page-aligned uses the channel's §16.1 copy-on-write snapshot.
  @_semantics("tarwin.context.any")
  public func reply<Transfers: ChannelPageTransfers & ~Copyable>(
    endpoint: UnsafePointer<ObjectHeader>, pair: inout ChannelPair, transaction: UInt64,
    message: ServiceMessage, sender: inout HandleTable,
    receiver: UnsafeMutablePointer<HandleTable>?, transfers: inout Transfers,
    wait: KernelServiceWait? = nil,
    cpu: inout CPU, on index: UInt32, now: UInt64,
    invalidate: (UInt64) -> Void, retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> KernelServiceReply {
    // Invariant: `endpoint` is referenced by the caller and `pair` keeps
    // both of its headers mapped while its lock is held.
    guard let end = unsafe pair.end(of: endpoint) else { return .failed(.invalidArgument) }
    lock.lock()
    defer { lock.unlock() }
    guard
      // Invariant: `tables` is the pinned storage the initializer was
      // promised; `endpoint` is kept mapped while the pair's lock is held.
      let service = unsafe tables.pointee.bindings.binding(
        endpoint: endpoint.pointee.koid, pair: pair, end: end)
    else { return .notFound }
    if locals[Int(index)].active.contains(service: service, transaction: transaction) {
      // The area a parked server takes its next request in, decided before
      // the reply: nothing may fail once the caller has its answer.
      var area: ServiceArea? = nil
      // Invariant: `locals` is the per-CPU slab the initializer was
      // promised and `index` is a CPU of it.
      if let wait = wait,
        unsafe locals[Int(index)].waiters.canAdopt(
          service: service, pair: pair, parking: tables.pointee.parking, on: index)
      {
        // Invariant: the buffers of `wait` are pinned as `receive` requires
        // of its own while the thread may be parked; each rebased prefix
        // is inside its buffer by the count taken.
        unsafe area = ServiceArea(
          bytes: .init(rebasing: (wait.areaBytes ?? wait.bytes).prefix(min(128, wait.bytes.count))),
          names: .init(rebasing: (wait.areaNames ?? wait.names).prefix(min(4, wait.names.count))),
          size: wait.size, table: sender,
          transit: wait.areaTransit.map {
            // Invariant: as above.
            unsafe .init(start: $0.baseAddress, count: min(min($0.count, 4), wait.names.count))
          })
      }
      var parked: CPU.Receiver? = nil
      // Invariant: `locals` is the per-CPU slab the initializer was
      // promised and `index` is a CPU of it; `receiver`, when given, is a
      // locked table distinct from `sender`.
      let result = unsafe locals[Int(index)].active.reply(
        service: service, transaction: transaction, channel: &pair, now: now, cpu: &cpu,
        message: message, sender: &sender, peer: receiver, transfers: &transfers,
        wait: area != nil, parked: &parked,
        invalidate: invalidate, retire: retire, notify: notify)
      switch result {
      case .replied:
        // Invariant: `tables` is the pinned storage the initializer was
        // promised.
        unsafe tables.pointee.serving.unpark(service: service.service, cpu: index)
        if let parked, let area = area {
          // Invariant: `locals` is the per-CPU slab the initializer was
          // promised and `index` is a CPU of it; the area is pinned while
          // the adopted receiver is parked, as `receive` requires.
          unsafe locals[Int(index)].waiters.adopt(
            parked, service: service, into: area, parking: &tables.pointee.parking, on: index)
          return .switchedAndParked
        }
        return .switched
      case .notFound: return .notFound
      case .rejected: return .rejected
      case .wouldBlock: return .wouldBlock
      case .inconsistent: return .inconsistent
      }
    }
    // Invariant: `tables` is the pinned storage the initializer was
    // promised; `receiver`, when given, is a locked table distinct from
    // `sender`.
    let result = unsafe BlockingChannelCall<CPU>.replyQueued(
      service: service, transaction: transaction, pair: &pair, queued: tables.pointee.queued,
      message: message, sender: &sender, transfers: &transfers,
      invalidate: invalidate, retire: retire, notify: notify)
    switch result {
    case .delivered(let caller): return .queued(caller: caller)
    case .notWaiting: return .notFound
    case .wouldBlock: return .wouldBlock
    case .failed(let status): return .failed(status)
    }
  }

  // MARK: Deadlines and thread exit

  /// Expire the calls served on this CPU whose deadline has passed, at most
  /// `limit` of them: each caller takes its scheduling context back and its
  /// Channel.call fails with Timeout. Returns how many expired.
  // Invariant: `tables` is the pinned storage the initializer was promised.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func expire(cpu: inout CPU, on index: UInt32, now: UInt64, limit: Int = .max) -> Int {
    var done = 0
    while done < limit, let due = nextDeadline(on: index), due <= now {
      guard case .cancelled = locals[Int(index)].active.expireNext(now: now, cpu: &cpu) else {
        break
      }
      lock.lock()
      unsafe tables.pointee.serving.unpark(
        service: locals[Int(index)].active.lastEndedService, cpu: index)
      lock.unlock()
      done += 1
    }
    return done
  }

  /// `thread`, which last ran on this CPU, is exiting: end its wait in
  /// Service.receive, cancel the calls it was serving on donated contexts
  /// (their callers fail with Cancelled) and let go of the classes blocked
  /// callers lent it.
  // Invariant: As for `expire`.
  @_semantics("tarwin.context.any")
  public func threadExited(
    _ thread: UInt64, cpu: inout CPU, on index: UInt32, now: UInt64,
    graph: inout WaitPropagation, baseClass: (UInt64) -> UInt8?, apply: (UInt64, UInt8) -> Bool
  ) {
    lock.lock()
    defer { lock.unlock() }
    _ = unsafe locals[Int(index)].waiters.withdraw(
      thread: thread, cpu: &cpu, now: now, parking: &tables.pointee.parking, on: index)
    while case .cancelled = locals[Int(index)].active.cancelNextForServer(
      thread, now: now, cpu: &cpu)
    {
      unsafe tables.pointee.serving.unpark(
        service: locals[Int(index)].active.lastEndedService, cpu: index)
    }
    _ = unsafe tables.pointee.queued.releaseServer(
      thread, graph: &graph, baseClass: baseClass, apply: apply)
  }

  // MARK: Teardown and cross-CPU work

  /// This CPU's share of the work of binding `slot`, then pass what is left
  /// to the next CPU. Caller holds the pair's lock and the lock; the work is
  /// not chained. Returns the CPU to notify.
  // Invariant: `tables` is the pinned storage the initializer was promised;
  // the work's header is referenced by its binding until `unbind` below.
  @_semantics("tarwin.context.any")
  private func step(
    _ slot: Int, pair: borrowing ChannelPair, cpu: inout CPU, on index: UInt32, now: UInt64,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> UInt32? {
    guard let header = unsafe work[slot].header, let end = unsafe pair.end(of: header),
      let service = unsafe tables.pointee.bindings.binding(
        endpoint: header.pointee.koid, pair: pair, end: end)
    else { preconditionFailure("service work outlived its binding") }
    let flags = work[slot].flags
    if flags & KernelServiceWork.teardown != 0 {
      _ = unsafe locals[Int(index)].waiters.withdrawAll(
        service: service, pair: pair, cpu: &cpu, now: now, parking: &tables.pointee.parking,
        on: index)
      while case .cancelled = locals[Int(index)].active.cancelNextOnPeerClose(
        endpoint: service.endpoint, now: now, cpu: &cpu)
      {
        unsafe tables.pointee.serving.unpark(service: service.service, cpu: index)
      }
      // Whoever still holds a receiver or a donation of this service; this
      // CPU's own were just removed.
      if let next = unsafe tables.pointee.parking.holder(service: service.service, except: index)
        ?? tables.pointee.serving.holder(service: service.service, except: index)
      {
        chain(slot, to: next)
        return next
      }
      work[slot].flags = 0
      if flags & KernelServiceWork.unbind != 0 {
        unsafe work[slot].header = nil
        unsafe tables.pointee.bindings.unbind(endpoint: service.endpoint)
        unsafe retire(header)
      }
      return nil
    }
    work[slot].flags = 0
    guard flags & KernelServiceWork.wake != 0 else { return nil }
    let wake = unsafe locals[Int(index)].waiters.wakeForQueuedMessage(
      service: service, pair: pair, cpu: &cpu, now: now, parking: &tables.pointee.parking,
      on: index)
    guard case .remote(let other) = wake else { return nil }
    return requestWake(slot, on: other)
  }

  /// `closed`, an end of `pair`, has just closed (the `closed` callback of
  /// `KernelChannelSpace.settle`, under the pair's lock). The service bound
  /// to it is torn down and unbound; the service bound to the other end
  /// loses its parked receivers and donated calls, whose callers fail with
  /// PeerClosed, and stays bound for what is still queued. This CPU's share
  /// is done here; `notify` is given each CPU that holds a share of its own
  /// and has to be sent the service notification after the locks are
  /// dropped. `retire` drops the binding's reference to its end.
  // Invariant: `tables` is the pinned storage the initializer was promised;
  // `closed` is a header of `pair`.
  @_semantics("tarwin.context.any")
  public func endpointClosed(
    _ closed: UnsafePointer<ObjectHeader>, pair: borrowing ChannelPair,
    cpu: inout CPU, on index: UInt32, now: UInt64,
    retire: (UnsafePointer<ObjectHeader>) -> Void, notify: (UInt32) -> Void
  ) {
    guard let end = unsafe pair.end(of: closed) else { return }
    lock.lock()
    defer { lock.unlock() }
    for side in 0..<2 {
      let own = side == 0
      let which: ChannelEnd = own ? end : (end == .a ? .b : .a)
      guard let slot = unsafe tables.pointee.bindings.slot(endpoint: pair.endpointKoid(which))
      else { continue }
      work[slot].flags |=
        KernelServiceWork.teardown | (own ? KernelServiceWork.unbind : 0)
      // Already on its way to a CPU: that CPU sees the new flags.
      guard work[slot].target < 0 else { continue }
      if let next = unsafe step(slot, pair: pair, cpu: &cpu, on: index, now: now, retire: retire) {
        notify(next)
      }
    }
  }

  /// True when `cpu` has been addressed work it has not run yet.
  @_semantics("tarwin.context.any")
  public func hasWork(on index: UInt32) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return workHeads[Int(index)] >= 0
  }

  /// The service notification's handler: run the work addressed to this
  /// CPU, at most `limit` bindings. The caller holds no handle-table or
  /// channel lock. `notify` is given each CPU work was passed on to. Returns
  /// how many bindings were worked on.
  // Invariant: `channels` is the pinned space the initializer was promised.
  // A chained work's header is referenced by its binding, which only the CPU
  // the work is addressed to (this one) unbinds.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func runWork(
    cpu: inout CPU, on index: UInt32, now: UInt64, limit: Int = .max,
    retire: (UnsafePointer<ObjectHeader>) -> Void, notify: (UInt32) -> Void
  ) -> Int {
    var done = 0
    while done < limit {
      lock.lock()
      let slot = workHeads[Int(index)]
      let header = unsafe slot >= 0 ? work[slot].header : nil
      lock.unlock()
      guard slot >= 0, let header = unsafe header else { break }
      var next: UInt32? = nil
      let found: Void? = unsafe channels.pointee.withPair(header) { pair in
        lock.lock()
        // Still this CPU's: only this CPU takes work off its chain.
        if work[slot].target == Int32(index) {
          unchain(slot)
          next = unsafe step(slot, pair: pair, cpu: &cpu, on: index, now: now, retire: retire)
        }
        lock.unlock()
      }
      precondition(found != nil, "a bound channel end left its space")
      if let next { notify(next) }
      done += 1
    }
    return done
  }
}

extension KernelServiceSpace where CPU: DirectSwitchEndingCPU, CPU: ~Copyable {
  /// End the wait of `thread` with the scheduler's explicit terminal cause.
  /// Deadline interrupts pass the scheduler's deadline value here rather
  /// than letting the portable state machine report an ordinary resume.
  // Invariant: `tables` is the pinned storage the initializer was promised.
  @_semantics("tarwin.context.any")
  public func withdraw(
    thread: UInt64, cpu: inout CPU, on index: UInt32, now: UInt64, end: CPU.End
  ) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return unsafe locals[Int(index)].waiters.withdraw(
      thread: thread, cpu: &cpu, now: now, end: end,
      parking: &tables.pointee.parking, on: index)
  }

  /// Expire due donated calls while propagating the explicit scheduler end
  /// to each revoked caller. Apart from that propagated cause this is the
  /// same bounded heap drain as `expire`, including its serving-directory
  /// repair after each cancellation.
  // Invariant: As for `expire`.
  @_semantics("tarwin.context.any")
  public func expire(
    cpu: inout CPU, on index: UInt32, now: UInt64, end: CPU.End, limit: Int = .max
  ) -> Int {
    var done = 0
    while done < limit, let due = nextDeadline(on: index), due <= now {
      guard case .cancelled = locals[Int(index)].active.expireNext(
        now: now, cpu: &cpu, end: end)
      else { break }
      lock.lock()
      unsafe tables.pointee.serving.unpark(
        service: locals[Int(index)].active.lastEndedService, cpu: index)
      lock.unlock()
      done += 1
    }
    return done
  }

  /// Expire the due donation whose caller is exactly `thread`. This is the
  /// scheduler's per-thread direct-deadline path: unlike the timer-object
  /// heap drain, it must not substitute another expired caller for the one
  /// whose architectural deadline interrupt is being handled.
  // Invariant: As for `expire`.
  @_semantics("tarwin.context.any")
  public func expire(
    thread: UInt64, cpu: inout CPU, on index: UInt32, now: UInt64, end: CPU.End
  ) -> Bool {
    guard case .cancelled = locals[Int(index)].active.expireForCaller(
      thread, now: now, cpu: &cpu, end: end)
    else { return false }
    lock.lock()
    unsafe tables.pointee.serving.unpark(
      service: locals[Int(index)].active.lastEndedService, cpu: index)
    lock.unlock()
    return true
  }

  /// Cancel the live donation whose caller is exactly `thread`, normally
  /// because that caller is being stopped. As with the exact deadline path,
  /// no unrelated call may satisfy the operation; the result says whether
  /// this exact thread owned a donation on this CPU.
  // Invariant: As for `expire`.
  @_semantics("tarwin.context.any")
  public func cancel(
    thread: UInt64, cpu: inout CPU, on index: UInt32, now: UInt64, end: CPU.End
  ) -> Bool {
    guard case .cancelled = locals[Int(index)].active.cancelForCaller(
      thread, now: now, cpu: &cpu, end: end)
    else { return false }
    lock.lock()
    unsafe tables.pointee.serving.unpark(
      service: locals[Int(index)].active.lastEndedService, cpu: index)
    lock.unlock()
    return true
  }
}
