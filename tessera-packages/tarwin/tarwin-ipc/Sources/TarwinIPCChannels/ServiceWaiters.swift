import TarwinIPC
import TarwinObject

/// Fixed storage for one parked Service.receive thread. Slots are initialized
/// by the owner; the registry below owns their logical occupancy while the
/// service lock is held.
public struct ServiceWaiterSlot<CPU: DirectSwitchCPU & ~Copyable> {
  var service: UInt64 = 0
  var waiting: WaitingService<CPU>? = nil
  /// Bucket heads live in every slot, including occupied ones. The prev/next
  /// chains below link only occupied slots, so fixed storage needs no side
  /// table or allocation for service and thread lookup. A service chain
  /// links one waiter per service, the most recently parked (its leader);
  /// the service's older waiters follow it through `peer` links, so a pool
  /// of receivers is one entry of its bucket for the services beside it.
  var serviceHead = -1, servicePrev = -1, serviceNext = -1
  /// `peerPrev` is -1 exactly for a leader.
  var peerPrev = -1, peerNext = -1
  var threadHead = -1, threadPrev = -1, threadNext = -1
  var nextFree = -1

  public init() {}
}

/// Result of one synchronous-service submission. `direct` means the request
/// and reply area are governed by the donation token; `queued` means the
/// ordinary channel FIFO owns the request. They are mutually exclusive, so a
/// request is never both copied into a server area and left queued.
public enum ServiceSubmission<CPU: DirectSwitchCPU & ~Copyable>: ~Copyable {
  case direct(DirectServiceCall<CPU>)
  case queued
  case failed(ChannelStatus)
  case expired
  /// The request is queued but a still-registered scheduler token could not be
  /// withdrawn. Correct scheduler implementations cannot produce this; the
  /// service owner must treat it as an invariant failure rather than retrying
  /// the send and duplicating the request.
  case wakeFailed
}

/// Bounded per-CPU registry of server threads parked in Service.receive.
/// Direct calls look up a waiter here instead of scanning the scheduler run
/// queue. A failed direct attempt leaves the registration intact because the
/// scheduler boundary guarantees that no donation or delivery happened; once
/// the request is instead queued on the channel, exactly one waiter is
/// withdrawn so it can drain that older message before direct calls resume.
public struct ServiceWaiters<CPU: DirectSwitchCPU & ~Copyable>: ~Copyable {
  private let slots: IPCPinnedSlab<ServiceWaiterSlot<CPU>>
  private var freeHead = -1
  public private(set) var count = 0

  // Invariant: `slots` is initialized, pinned storage that outlives this
  // registry and is never touched outside it. Positions are initialized by
  // the caller and afterward rewritten only by ordinary assignment here;
  // none is dynamically initialized, manually overwritten as raw memory or
  // deinitialized while the registry lives.
  public init?(slots: UnsafeMutableBufferPointer<ServiceWaiterSlot<CPU>>) {
    let hasBase = unsafe slots.baseAddress != nil
    guard slots.count != 0, hasBase else { return nil }
    unsafe self.slots = IPCPinnedSlab(slots)
    for index in self.slots.indices {
      self.slots[index] = ServiceWaiterSlot()
      self.slots[index].nextFree = index + 1 == slots.count ? -1 : index + 1
    }
    freeHead = 0
  }

  public var capacity: Int { slots.count }

  /// Split-mix the boot-unique koid before reducing it to a bucket. The exact
  /// key remains authoritative; mixing keeps low-bit allocation patterns from
  /// turning lookup back into a scan over unrelated services.
  private func bucket(_ key: UInt64) -> Int {
    fixedBucket(key, slots: slots.count)
  }

  private mutating func link(_ index: Int, service: UInt64, thread: UInt64) {
    let serviceBucket = bucket(service)
    slots[index].peerPrev = -1
    if let leader = firstIndex(of: service) {
      // The newest waiter leads: it takes the old leader's place in the
      // bucket chain and the old leader becomes its first peer.
      let servicePrev = slots[leader].servicePrev
      let serviceNext = slots[leader].serviceNext
      slots[index].servicePrev = servicePrev
      slots[index].serviceNext = serviceNext
      if servicePrev >= 0 { slots[servicePrev].serviceNext = index }
      else { slots[serviceBucket].serviceHead = index }
      if serviceNext >= 0 { slots[serviceNext].servicePrev = index }
      slots[leader].servicePrev = -1
      slots[leader].serviceNext = -1
      slots[leader].peerPrev = index
      slots[index].peerNext = leader
    } else {
      slots[index].peerNext = -1
      slots[index].servicePrev = -1
      slots[index].serviceNext = slots[serviceBucket].serviceHead
      if slots[index].serviceNext >= 0 { slots[slots[index].serviceNext].servicePrev = index }
      slots[serviceBucket].serviceHead = index
    }

    let threadBucket = bucket(thread)
    slots[index].threadPrev = -1
    slots[index].threadNext = slots[threadBucket].threadHead
    if slots[index].threadNext >= 0 { slots[slots[index].threadNext].threadPrev = index }
    slots[threadBucket].threadHead = index
  }

  private mutating func unlink(_ index: Int, service: UInt64, thread: UInt64) {
    let peerPrev = slots[index].peerPrev
    let peerNext = slots[index].peerNext
    if peerPrev >= 0 {
      slots[peerPrev].peerNext = peerNext
      if peerNext >= 0 { slots[peerNext].peerPrev = peerPrev }
    } else {
      // A leader leaves: its first peer takes its place in the bucket chain,
      // or the service leaves the chain.
      let servicePrev = slots[index].servicePrev
      let serviceNext = slots[index].serviceNext
      let successor = peerNext >= 0 ? peerNext : serviceNext
      if peerNext >= 0 {
        slots[peerNext].peerPrev = -1
        slots[peerNext].servicePrev = servicePrev
        slots[peerNext].serviceNext = serviceNext
        if serviceNext >= 0 { slots[serviceNext].servicePrev = peerNext }
      } else if serviceNext >= 0 {
        slots[serviceNext].servicePrev = servicePrev
      }
      if servicePrev >= 0 { slots[servicePrev].serviceNext = successor }
      else { slots[bucket(service)].serviceHead = successor }
    }
    slots[index].servicePrev = -1
    slots[index].serviceNext = -1
    slots[index].peerPrev = -1
    slots[index].peerNext = -1

    let threadBucket = bucket(thread)
    let threadPrev = slots[index].threadPrev
    let threadNext = slots[index].threadNext
    if threadPrev >= 0 { slots[threadPrev].threadNext = threadNext }
    else { slots[threadBucket].threadHead = threadNext }
    if threadNext >= 0 { slots[threadNext].threadPrev = threadPrev }
    slots[index].threadPrev = -1
    slots[index].threadNext = -1
  }

  private func firstIndex(of service: UInt64) -> Int? {
    var index = slots[bucket(service)].serviceHead
    while index >= 0 {
      if slots[index].service == service { return index }
      index = slots[index].serviceNext
    }
    return nil
  }

  private mutating func clear(_ index: Int) {
    guard let waiting = slots[index].waiting else { return }
    unlink(index, service: slots[index].service, thread: waiting.wait.thread)
    slots[index].service = 0
    slots[index].waiting = nil
    slots[index].nextFree = freeHead
    freeHead = index
    count -= 1
  }

  /// Whether a server replying on `service` may be left waiting for its
  /// next request (IP-082): the table has a slot for it and its end is
  /// open with nothing queued, as `receive` requires. Checked before the
  /// reply, under the locks the reply and `adopt` run under.
  public func canAdopt(service: ServiceEnd, pair: borrowing ChannelPair) -> Bool {
    freeHead >= 0 && pair.canWaitForRequest(service: service)
  }

  /// Publish `wait`, the receiver a replying server was parked as
  /// (`DirectSwitchCPU.replyAndWaitResult`), as `receive` publishes the one it
  /// parks. `canAdopt` held before the reply and the locks were not
  /// released since.
  public mutating func adopt(_ wait: CPU.Receiver, service: ServiceEnd, into area: ServiceArea) {
    let free = freeHead
    guard free >= 0, wait.service == service.service else {
      preconditionFailure("a parked receiver has no waiter slot")
    }
    freeHead = slots[free].nextFree
    slots[free].nextFree = -1
    slots[free].service = service.service
    slots[free].waiting = WaitingService(wait: wait, area: area)
    link(free, service: service.service, thread: wait.thread)
    count += 1
  }

  /// Park the running server and publish its per-thread area atomically from
  /// the service owner's point of view. Capacity is checked first so a full
  /// registry never parks a thread it cannot later find or wake.
  public mutating func receive(
    service: ServiceEnd, pair: borrowing ChannelPair, into area: ServiceArea,
    cpu: inout CPU, now: UInt64
  ) -> Bool {
    let free = freeHead
    guard free >= 0,
      let waiting = pair.waitForRequest(service: service, into: area, cpu: &cpu, now: now)
    else { return false }
    freeHead = slots[free].nextFree
    slots[free].nextFree = -1
    slots[free].service = service.service
    slots[free].waiting = waiting
    link(free, service: service.service, thread: waiting.wait.thread)
    count += 1
    return true
  }

  /// Whether any thread is parked in `Service.receive` for the service on
  /// this CPU. A caller checks this before attempting the direct switch:
  /// with no receiver parked here, the request takes the channel queue path
  /// instead.
  public func waiting(for service: ServiceEnd) -> Bool {
    firstIndex(of: service.service) != nil
  }

  /// The Service object a thread is parked for in this registry, if any.
  public func service(ofWaiting thread: UInt64) -> UInt64? {
    var index = slots[bucket(thread)].threadHead
    while index >= 0 {
      if let waiting = slots[index].waiting, waiting.wait.thread == thread {
        return slots[index].service
      }
      index = slots[index].threadNext
    }
    return nil
  }

  /// Attempt the register/per-thread-area fast path with the first waiter for
  /// this service. The waiter remains registered on nil: timeout, bad handles,
  /// wrong direction and oversized messages all leave the scheduler token
  /// valid, and discarding it would strand a sleeping server thread. Only a
  /// successful donation consumes the registration.
  public mutating func directCall(
    service: ServiceEnd, pair: borrowing ChannelPair, from end: ChannelEnd,
    transaction: UInt64, deadline: UInt64, now: UInt64, cpu: inout CPU,
    message: ServiceMessage, replyTo area: ServiceArea, sender: inout HandleTable,
    receiver: inout HandleTable, invalidate: (UInt64) -> Void
  ) -> DirectServiceCall<CPU>? {
    withUnsafeMutablePointer(to: &receiver) {
      unsafe directCall(
        service: service, pair: pair, from: end, transaction: transaction, deadline: deadline,
        now: now, cpu: &cpu, message: message, replyTo: area, sender: &sender, peer: $0,
        invalidate: invalidate)
    }
  }

  /// `directCall` with the receiver's table as `peer`, nil when not locked.
  public mutating func directCall(
    service: ServiceEnd, pair: borrowing ChannelPair, from end: ChannelEnd,
    transaction: UInt64, deadline: UInt64, now: UInt64, cpu: inout CPU,
    message: ServiceMessage, replyTo area: ServiceArea, sender: inout HandleTable,
    peer: UnsafeMutablePointer<HandleTable>?, invalidate: (UInt64) -> Void
  ) -> DirectServiceCall<CPU>? {
    guard let index = firstIndex(of: service.service), let waiting = slots[index].waiting,
      let call = unsafe pair.directCall(
        service: service, from: end, waiting: waiting,
        transaction: transaction, deadline: deadline, now: now, cpu: &cpu,
        message: message, replyTo: area, sender: &sender, peer: peer,
        invalidate: invalidate)
    else { return nil }
    clear(index)
    return call
  }

  /// Submit one call through the fast path when possible and through the
  /// channel FIFO otherwise. The fallback send is committed before withdrawing
  /// a waiter, which is the ordering that prevents the server from sleeping
  /// behind its older request. Transaction validation and a fresh clock check
  /// belong to the syscall owner; the expired case is repeated here so a late
  /// direct-path miss cannot accidentally become an immortal queued call.
  public mutating func submitCall(
    service: ServiceEnd, pair: inout ChannelPair, from end: ChannelEnd,
    transaction: UInt64, deadline: UInt64, now: UInt64, cpu: inout CPU,
    message: ServiceMessage, replyTo area: ServiceArea, sender: inout HandleTable,
    receiver: inout HandleTable, invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void, notify: (UnsafePointer<ObjectHeader>) -> Void,
    direct: Bool = true
  ) -> ServiceSubmission<CPU> {
    withUnsafeMutablePointer(to: &receiver) {
      unsafe submitCall(
        service: service, pair: &pair, from: end, transaction: transaction, deadline: deadline,
        now: now, cpu: &cpu, message: message, replyTo: area, sender: &sender, peer: $0,
        invalidate: invalidate, retire: retire, notify: notify, direct: direct)
    }
  }

  /// `submitCall` with the receiver's table as `peer`, nil when not locked.
  public mutating func submitCall(
    service: ServiceEnd, pair: inout ChannelPair, from end: ChannelEnd,
    transaction: UInt64, deadline: UInt64, now: UInt64, cpu: inout CPU,
    message: ServiceMessage, replyTo area: ServiceArea, sender: inout HandleTable,
    peer: UnsafeMutablePointer<HandleTable>?, invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void, notify: (UnsafePointer<ObjectHeader>) -> Void,
    direct: Bool = true
  ) -> ServiceSubmission<CPU> {
    var transfers = NoServicePageTransfers()
    return unsafe submitCall(
      service: service, pair: &pair, from: end, transaction: transaction, deadline: deadline,
      now: now, cpu: &cpu, message: message, replyTo: area, sender: &sender, peer: peer,
      transfers: &transfers, invalidate: invalidate, retire: retire, notify: notify,
      direct: direct)
  }

  /// Transfer-aware `submitCall`. The queued fallback uses the memory
  /// manager's §16.1 snapshot for an eligible large payload and the ordinary
  /// one-copy channel write otherwise.
  public mutating func submitCall<Transfers: ChannelPageTransfers & ~Copyable>(
    service: ServiceEnd, pair: inout ChannelPair, from end: ChannelEnd,
    transaction: UInt64, deadline: UInt64, now: UInt64, cpu: inout CPU,
    message: ServiceMessage, replyTo area: ServiceArea, sender: inout HandleTable,
    peer: UnsafeMutablePointer<HandleTable>?, transfers: inout Transfers,
    invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void, notify: (UnsafePointer<ObjectHeader>) -> Void,
    direct: Bool = true
  ) -> ServiceSubmission<CPU> {
    guard deadline == .max || now < deadline else { return .expired }
    // A service request is meaningful only when it is written toward the end
    // this Service object is bound to. Do not let a fast-path miss turn a
    // same-end or unbound submission into ordinary traffic on the wrong
    // direction: that message can never be drained by Service.receive.
    guard service.bound(to: pair), service.end != end else { return .failed(.invalidArgument) }
    // Preserve the transport's handle-validation ordering without moving a
    // handle: a bad list is not hidden by a malformed service header. A valid
    // request whose fast path is unavailable (no waiting server, an oversized
    // message, or a per-thread-area capacity miss) uses the ordered channel
    // fallback. Response-shaped, event-shaped or cross-transaction bytes are
    // not service requests at all; queueing them would strand the call as
    // undrainable ordinary input instead of reporting the invalid submission.
    switch unsafe validateChannelHandleNames(message.names, table: sender) {
    case .allowed: break
    case .invalidHandle, .wrongType: return .failed(.invalidHandle)
    case .accessDenied: return .failed(.accessDenied)
    }
    guard unsafe serviceRequestTransactionValid(message.bytes, transaction: transaction) else {
      return .failed(.invalidArgument)
    }
    // `direct` is false when the owner could not lock the table of the
    // process whose receivers are parked: the request then takes the ordered
    // channel path, which is always a valid way to deliver it.
    if direct, let call = unsafe directCall(
      service: service, pair: pair, from: end, transaction: transaction,
      deadline: deadline, now: now, cpu: &cpu, message: message, replyTo: area,
      sender: &sender, peer: peer, invalidate: invalidate)
    {
      return .direct(call)
    }
    let status = unsafe pair.sendServiceMessage(
      from: end, message: message, transfers: &transfers, table: &sender,
      invalidate: invalidate, retire: retire, notify: notify)
    guard status == .ok else { return .failed(status) }
    if waiting(for: service),
      !wakeForQueuedMessage(service: service, pair: pair, cpu: &cpu, now: now)
    {
      return .wakeFailed
    }
    return .queued
  }

  /// Wake one parked receiver after its request was committed to the ordinary
  /// channel queue. Ordering matters: the queued bytes are older than every
  /// later call, so the server must leave the direct-receive state and drain
  /// the queue before another fast-path call can be taken.
  public mutating func wakeForQueuedMessage(
    service: ServiceEnd, pair: borrowing ChannelPair, cpu: inout CPU, now: UInt64
  ) -> Bool {
    guard service.bound(to: pair), pair.peek(at: service.end) != nil,
      let index = firstIndex(of: service.service),
      let waiting = slots[index].waiting, waiting.withdraw(cpu: &cpu, now: now)
    else { return false }
    clear(index)
    return true
  }

  /// Withdraw one server-selected wait, normally because Service.receive was
  /// cancelled or the thread is being torn down. A false result keeps the
  /// registration visible rather than hiding scheduler/token inconsistency.
  public mutating func withdraw(thread: UInt64, cpu: inout CPU, now: UInt64) -> Bool {
    var index = slots[bucket(thread)].threadHead
    while index >= 0 {
      guard let waiting = slots[index].waiting else {
        index = slots[index].threadNext
        continue
      }
      if waiting.wait.thread != thread {
        index = slots[index].threadNext
        continue
      }
      guard waiting.withdraw(cpu: &cpu, now: now) else { return false }
      clear(index)
      return true
    }
    return false
  }

  /// Withdraw every waiter for one service, returning how many were woken.
  /// Service teardown compares this with the number it expected under its own
  /// lock; the bounded loop performs no allocation.
  public mutating func withdrawAll(
    service: ServiceEnd, pair: borrowing ChannelPair, cpu: inout CPU, now: UInt64
  ) -> UInt32 {
    guard service.bound(to: pair) else { return 0 }
    var woken: UInt32 = 0
    // Clearing a waiter leaves the ones after it linked as they were.
    var index = firstIndex(of: service.service) ?? -1
    while index >= 0 {
      let next = slots[index].peerNext
      if let waiting = slots[index].waiting, waiting.withdraw(cpu: &cpu, now: now) {
        clear(index)
        woken += 1
      }
      index = next
    }
    return woken
  }
}

extension WaitingService where CPU: DirectSwitchEndingCPU, CPU: ~Copyable {
  /// Withdraw the receiver and report the explicit direct-operation end to
  /// the scheduler. The token rule is unchanged: false means the receiver
  /// was already consumed, so no second terminal edge may be produced.
  public func withdraw(cpu: inout CPU, now: UInt64, end: CPU.End) -> Bool {
    cpu.withdraw(wait, now: now, end: end)
  }
}

extension ServiceWaiters where CPU: DirectSwitchEndingCPU, CPU: ~Copyable {
  /// End the wait of `thread` with the explicit terminal cause `end`. This
  /// is the scheduler timer and thread-cancellation form of
  /// `withdraw(thread:cpu:now:)`; waking for queued work remains the ordinary
  /// form because that wake is not a terminal cause.
  public mutating func withdraw(thread: UInt64, cpu: inout CPU, now: UInt64, end: CPU.End) -> Bool {
    var index = slots[bucket(thread)].threadHead
    while index >= 0 {
      guard let waiting = slots[index].waiting else {
        index = slots[index].threadNext
        continue
      }
      if waiting.wait.thread != thread {
        index = slots[index].threadNext
        continue
      }
      guard waiting.withdraw(cpu: &cpu, now: now, end: end) else { return false }
      clear(index)
      return true
    }
    return false
  }
}
