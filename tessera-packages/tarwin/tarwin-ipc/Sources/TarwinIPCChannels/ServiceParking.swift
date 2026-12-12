import TarwinIPC
import TarwinObject

/// Fixed storage for one (Service, CPU) pair that currently has at least one
/// server thread parked in Service.receive.
public struct ServiceParkSlot {
  var service: UInt64 = 0
  var cpu: UInt32 = 0
  var count: UInt32 = 0
  /// Bucket heads live in every slot, including occupied ones. `exact` chains
  /// are keyed by (service, cpu) and link every occupied slot. `service`
  /// chains are keyed by the service alone and link one slot per service, its
  /// leader; the service's other slots hang off the leader through `peer`
  /// links. A service with receivers on thousands of CPUs is therefore one
  /// entry in its bucket, whatever else hashes there.
  var exactHead = -1, exactPrev = -1, exactNext = -1
  var serviceHead = -1, servicePrev = -1, serviceNext = -1
  /// `peerPrev` is -1 exactly for a leader.
  var peerPrev = -1, peerNext = -1
  var nextFree = -1

  public init() {}
}

/// Who has to act after a request was committed to a bound service end's
/// ordinary channel queue.
public enum ServiceQueuedWake: Equatable {
  /// No server thread is parked anywhere, or nothing is queued. The request
  /// is found by the next Service.receive, which never parks behind a
  /// non-empty queue.
  case none
  /// One receiver parked on the calling CPU was withdrawn and is runnable.
  case local
  /// A receiver is parked on another CPU. The caller sends that CPU its
  /// cross-CPU service-wake notification; its handler runs
  /// `wakeForQueuedMessage(…parking:on:)` there, under the same service lock.
  case remote(cpu: UInt32)
  /// A registered local receiver could not be withdrawn: scheduler and
  /// registry disagree. An invariant failure, never a reason to resend.
  case failed
}

/// The machine-wide half of the Service.receive waiter state (Tarwin §16.4).
///
/// `ServiceWaiters` is per-CPU because a parked receiver's scheduler token is
/// CPU-local: only its own CPU can switch to it or withdraw it. A request,
/// however, can be queued from any CPU and by any writer of the channel (a
/// call from another CPU, an asynchronous ring call, an ordinary write). This
/// directory records, per Service object, which CPUs hold parked receivers, so
/// such a writer finds a receiver to wake in bounded time instead of leaving
/// it asleep behind its request. It is serialized by the service lock, which
/// spans CPUs; every per-CPU registry transition for a service is mirrored
/// here inside the same critical section by the `parking:` operations below.
public struct ServiceParking: ~Copyable {
  private let slots: IPCPinnedSlab<ServiceParkSlot>
  private var freeHead = -1
  /// Occupied (service, CPU) pairs.
  public private(set) var count = 0

  // Invariant: `slots` is initialized, pinned storage that outlives this
  // directory and is never touched outside it. Positions are initialized by
  // the caller and afterward rewritten only by ordinary assignment here;
  // none is dynamically initialized, manually overwritten as raw memory or
  // deinitialized while the directory lives.
  public init?(slots: UnsafeMutableBufferPointer<ServiceParkSlot>) {
    let hasBase = unsafe slots.baseAddress != nil
    guard slots.count != 0, hasBase else { return nil }
    unsafe self.slots = IPCPinnedSlab(slots)
    for index in self.slots.indices {
      self.slots[index] = ServiceParkSlot()
      self.slots[index].nextFree = index + 1 == slots.count ? -1 : index + 1
    }
    freeHead = 0
  }

  public var capacity: Int { slots.count }

  private func bucket(_ key: UInt64) -> Int {
    fixedBucket(key, slots: slots.count)
  }

  private func exactBucket(_ service: UInt64, _ cpu: UInt32) -> Int {
    bucket(service ^ ((UInt64(cpu) &+ 1) &* 0x9e37_79b9_7f4a_7c15))
  }

  private func index(service: UInt64, cpu: UInt32) -> Int? {
    var index = slots[exactBucket(service, cpu)].exactHead
    while index >= 0 {
      if slots[index].service == service, slots[index].cpu == cpu { return index }
      index = slots[index].exactNext
    }
    return nil
  }

  /// True when one more receiver of `service` can be recorded for `cpu`.
  /// Checked before parking, so a full directory never hides a parked thread.
  public func canPark(service: UInt64, cpu: UInt32) -> Bool {
    guard service != 0 else { return false }
    if let index = index(service: service, cpu: cpu) { return slots[index].count != .max }
    return freeHead >= 0
  }

  /// Receivers of `service` recorded as parked on `cpu`.
  public func parked(service: UInt64, cpu: UInt32) -> UInt32 {
    index(service: service, cpu: cpu).map { slots[$0].count } ?? 0
  }

  /// The leader slot of `service`. Cost follows the services sharing its
  /// bucket, not their CPUs.
  private func leader(service: UInt64) -> Int? {
    var index = slots[bucket(service)].serviceHead
    while index >= 0 {
      if slots[index].service == service { return index }
      index = slots[index].serviceNext
    }
    return nil
  }

  /// A CPU other than `cpu` holding an entry of `service`, nil when `cpu` is
  /// the only holder or there is none. Any CPU number; constant work once
  /// the service is found.
  public func holder(service: UInt64, except cpu: UInt32) -> UInt32? {
    guard let leader = leader(service: service) else { return nil }
    if slots[leader].cpu != cpu { return slots[leader].cpu }
    let next = slots[leader].peerNext
    return next >= 0 ? slots[next].cpu : nil
  }

  /// A CPU holding a parked receiver of `service`: `preferred` when it has
  /// one, otherwise any.
  public func parkedCPU(service: UInt64, preferring preferred: UInt32) -> UInt32? {
    if index(service: service, cpu: preferred) != nil { return preferred }
    return leader(service: service).map { slots[$0].cpu }
  }

  public mutating func park(service: UInt64, cpu: UInt32) -> Bool {
    guard service != 0 else { return false }
    if let index = index(service: service, cpu: cpu) {
      guard slots[index].count != .max else { return false }
      slots[index].count += 1
      return true
    }
    let free = freeHead
    guard free >= 0 else { return false }
    freeHead = slots[free].nextFree
    slots[free].nextFree = -1
    slots[free].service = service
    slots[free].cpu = cpu
    slots[free].count = 1
    let exact = exactBucket(service, cpu)
    slots[free].exactPrev = -1
    slots[free].exactNext = slots[exact].exactHead
    if slots[free].exactNext >= 0 { slots[slots[free].exactNext].exactPrev = free }
    slots[exact].exactHead = free
    if let leader = leader(service: service) {
      let next = slots[leader].peerNext
      slots[free].peerPrev = leader
      slots[free].peerNext = next
      if next >= 0 { slots[next].peerPrev = free }
      slots[leader].peerNext = free
    } else {
      let home = bucket(service)
      slots[free].servicePrev = -1
      slots[free].serviceNext = slots[home].serviceHead
      if slots[free].serviceNext >= 0 { slots[slots[free].serviceNext].servicePrev = free }
      slots[home].serviceHead = free
    }
    count += 1
    return true
  }

  public mutating func unpark(service: UInt64, cpu: UInt32, count removed: UInt32 = 1) {
    guard removed != 0 else { return }
    guard let index = index(service: service, cpu: cpu), slots[index].count >= removed else {
      preconditionFailure("service parking directory lost a parked receiver")
    }
    slots[index].count -= removed
    guard slots[index].count == 0 else { return }
    let exact = exactBucket(service, cpu)
    let exactPrev = slots[index].exactPrev
    let exactNext = slots[index].exactNext
    if exactPrev >= 0 { slots[exactPrev].exactNext = exactNext }
    else { slots[exact].exactHead = exactNext }
    if exactNext >= 0 { slots[exactNext].exactPrev = exactPrev }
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
    slots[index].peerPrev = -1
    slots[index].peerNext = -1
    slots[index].service = 0
    slots[index].cpu = 0
    slots[index].exactPrev = -1
    slots[index].exactNext = -1
    slots[index].servicePrev = -1
    slots[index].serviceNext = -1
    slots[index].nextFree = freeHead
    freeHead = index
    self.count -= 1
  }
}

/// Result of one synchronous-service submission on a multiprocessor. Exactly
/// as `ServiceSubmission`, except that a queued request names the receiver
/// that has to be woken for it.
public enum ServiceRoutedSubmission<CPU: DirectSwitchCPU & ~Copyable>: ~Copyable {
  case direct(DirectServiceCall<CPU>)
  case queued(wake: ServiceQueuedWake)
  case failed(ChannelStatus)
  case expired
}

/// Multiprocessor forms of the per-CPU registry operations. `cpuIndex` is the
/// index of the CPU that `cpu` and this registry belong to. Each keeps the
/// machine-wide directory exact inside the caller's service-lock section.
extension ServiceWaiters where CPU: ~Copyable {
  /// Park the running server. A full directory refuses before parking.
  public mutating func receive(
    service: ServiceEnd, pair: borrowing ChannelPair, into area: ServiceArea,
    cpu: inout CPU, now: UInt64, parking: inout ServiceParking, on cpuIndex: UInt32
  ) -> Bool {
    guard parking.canPark(service: service.service, cpu: cpuIndex),
      receive(service: service, pair: pair, into: area, cpu: &cpu, now: now)
    else { return false }
    guard parking.park(service: service.service, cpu: cpuIndex) else {
      preconditionFailure("service parking directory changed under the service lock")
    }
    return true
  }

  /// `canAdopt` with the directory's room for one more receiver.
  public func canAdopt(
    service: ServiceEnd, pair: borrowing ChannelPair, parking: borrowing ServiceParking,
    on cpuIndex: UInt32
  ) -> Bool {
    parking.canPark(service: service.service, cpu: cpuIndex) && canAdopt(service: service, pair: pair)
  }

  /// `adopt`, recording the receiver in the directory.
  public mutating func adopt(
    _ wait: CPU.Receiver, service: ServiceEnd, into area: ServiceArea,
    parking: inout ServiceParking, on cpuIndex: UInt32
  ) {
    adopt(wait, service: service, into: area)
    guard parking.park(service: service.service, cpu: cpuIndex) else {
      preconditionFailure("service parking directory changed under the service lock")
    }
  }

  /// Fast path against a receiver parked on this CPU.
  public mutating func directCall(
    service: ServiceEnd, pair: borrowing ChannelPair, from end: ChannelEnd,
    transaction: UInt64, deadline: UInt64, now: UInt64, cpu: inout CPU,
    message: ServiceMessage, replyTo area: ServiceArea, sender: inout HandleTable,
    receiver: inout HandleTable, invalidate: (UInt64) -> Void,
    parking: inout ServiceParking, on cpuIndex: UInt32
  ) -> DirectServiceCall<CPU>? {
    guard
      let call = directCall(
        service: service, pair: pair, from: end, transaction: transaction, deadline: deadline,
        now: now, cpu: &cpu, message: message, replyTo: area, sender: &sender,
        receiver: &receiver, invalidate: invalidate)
    else { return nil }
    parking.unpark(service: service.service, cpu: cpuIndex)
    return call
  }

  /// A request is queued toward `service`: make one parked receiver drain it.
  /// Every writer that commits a message to a bound service end calls this
  /// after its send, whatever kind of write it was; the notified CPU of a
  /// `.remote` result calls it again on its own registry. A receiver that
  /// already left its wait is not an error: it finds the queue on its way
  /// back into Service.receive.
  public mutating func wakeForQueuedMessage(
    service: ServiceEnd, pair: borrowing ChannelPair, cpu: inout CPU, now: UInt64,
    parking: inout ServiceParking, on cpuIndex: UInt32
  ) -> ServiceQueuedWake {
    guard service.bound(to: pair), pair.peek(at: service.end) != nil else { return .none }
    if waiting(for: service) {
      guard wakeForQueuedMessage(service: service, pair: pair, cpu: &cpu, now: now) else {
        return .failed
      }
      parking.unpark(service: service.service, cpu: cpuIndex)
      return .local
    }
    guard let other = parking.parkedCPU(service: service.service, preferring: cpuIndex),
      other != cpuIndex
    else { return .none }
    return .remote(cpu: other)
  }

  /// Fast path when a receiver is parked on this CPU; otherwise the ordered
  /// channel path, naming the receiver to wake wherever it is parked.
  public mutating func submitCall(
    service: ServiceEnd, pair: inout ChannelPair, from end: ChannelEnd,
    transaction: UInt64, deadline: UInt64, now: UInt64, cpu: inout CPU,
    message: ServiceMessage, replyTo area: ServiceArea, sender: inout HandleTable,
    receiver: inout HandleTable, invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void, notify: (UnsafePointer<ObjectHeader>) -> Void,
    parking: inout ServiceParking, on cpuIndex: UInt32, direct: Bool = true
  ) -> ServiceRoutedSubmission<CPU> {
    unsafe withUnsafeMutablePointer(to: &receiver) {
      unsafe submitCall(
        service: service, pair: &pair, from: end, transaction: transaction, deadline: deadline,
        now: now, cpu: &cpu, message: message, replyTo: area, sender: &sender, peer: $0,
        invalidate: invalidate, retire: retire, notify: notify, parking: &parking,
        on: cpuIndex, direct: direct)
    }
  }

  /// `submitCall` with the receiver's table as `peer`, nil when not locked.
  public mutating func submitCall(
    service: ServiceEnd, pair: inout ChannelPair, from end: ChannelEnd,
    transaction: UInt64, deadline: UInt64, now: UInt64, cpu: inout CPU,
    message: ServiceMessage, replyTo area: ServiceArea, sender: inout HandleTable,
    peer: UnsafeMutablePointer<HandleTable>?, invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void, notify: (UnsafePointer<ObjectHeader>) -> Void,
    parking: inout ServiceParking, on cpuIndex: UInt32, direct: Bool = true
  ) -> ServiceRoutedSubmission<CPU> {
    var transfers = NoServicePageTransfers()
    return unsafe submitCall(
      service: service, pair: &pair, from: end, transaction: transaction, deadline: deadline,
      now: now, cpu: &cpu, message: message, replyTo: area, sender: &sender, peer: peer,
      transfers: &transfers, invalidate: invalidate, retire: retire, notify: notify,
      parking: &parking, on: cpuIndex, direct: direct)
  }

  /// Transfer-aware multiprocessor `submitCall`.
  public mutating func submitCall<Transfers: ChannelPageTransfers & ~Copyable>(
    service: ServiceEnd, pair: inout ChannelPair, from end: ChannelEnd,
    transaction: UInt64, deadline: UInt64, now: UInt64, cpu: inout CPU,
    message: ServiceMessage, replyTo area: ServiceArea, sender: inout HandleTable,
    peer: UnsafeMutablePointer<HandleTable>?, transfers: inout Transfers,
    invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void, notify: (UnsafePointer<ObjectHeader>) -> Void,
    parking: inout ServiceParking, on cpuIndex: UInt32, direct: Bool = true
  ) -> ServiceRoutedSubmission<CPU> {
    let before = count
    let submission = unsafe submitCall(
      service: service, pair: &pair, from: end, transaction: transaction, deadline: deadline,
      now: now, cpu: &cpu, message: message, replyTo: area, sender: &sender,
      peer: peer, transfers: &transfers, invalidate: invalidate, retire: retire, notify: notify,
      direct: direct)
    switch consume submission {
    case .direct(let call):
      parking.unpark(service: service.service, cpu: cpuIndex)
      return .direct(call)
    case .failed(let status): return .failed(status)
    case .expired: return .expired
    case .wakeFailed: return .queued(wake: .failed)
    case .queued:
      if count != before {
        parking.unpark(service: service.service, cpu: cpuIndex)
        return .queued(wake: .local)
      }
      guard let other = parking.parkedCPU(service: service.service, preferring: cpuIndex),
        other != cpuIndex
      else { return .queued(wake: .none) }
      return .queued(wake: .remote(cpu: other))
    }
  }

  /// Withdraw one server-selected wait parked on this CPU.
  public mutating func withdraw(
    thread: UInt64, cpu: inout CPU, now: UInt64,
    parking: inout ServiceParking, on cpuIndex: UInt32
  ) -> Bool {
    guard let service = service(ofWaiting: thread),
      withdraw(thread: thread, cpu: &cpu, now: now)
    else { return false }
    parking.unpark(service: service, cpu: cpuIndex)
    return true
  }

  /// End a parked receive with the scheduler's explicit terminal cause while
  /// keeping the machine-wide parking directory exact. The scheduler token
  /// is consumed first; a stale token leaves the directory untouched, just
  /// as the ordinary withdrawal does.
  public mutating func withdraw(
    thread: UInt64, cpu: inout CPU, now: UInt64, end: CPU.End,
    parking: inout ServiceParking, on cpuIndex: UInt32
  ) -> Bool where CPU: DirectSwitchEndingCPU {
    guard let service = service(ofWaiting: thread),
      withdraw(thread: thread, cpu: &cpu, now: now, end: end)
    else { return false }
    parking.unpark(service: service, cpu: cpuIndex)
    return true
  }

  /// Withdraw every receiver of one service parked on this CPU. Teardown
  /// runs this on each CPU `parking.parkedCPU` still names.
  public mutating func withdrawAll(
    service: ServiceEnd, pair: borrowing ChannelPair, cpu: inout CPU, now: UInt64,
    parking: inout ServiceParking, on cpuIndex: UInt32
  ) -> UInt32 {
    let woken = withdrawAll(service: service, pair: pair, cpu: &cpu, now: now)
    parking.unpark(service: service.service, cpu: cpuIndex, count: woken)
    return woken
  }
}

extension ActiveServiceCalls where CPU: ~Copyable {
  /// Multiprocessor form of `submitTracked`. The second result is meaningful
  /// only for `.queued` (and is `.failed` exactly when the first is
  /// `.wakeFailed`).
  public mutating func submitTracked(
    service: ServiceEnd, pair: inout ChannelPair, from end: ChannelEnd,
    transaction: UInt64, deadline: UInt64, now: UInt64, cpu: inout CPU,
    waiters: inout ServiceWaiters<CPU>, message: ServiceMessage, replyTo area: ServiceArea,
    sender: inout HandleTable, receiver: inout HandleTable,
    invalidate: (UInt64) -> Void, retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void,
    parking: inout ServiceParking, on cpuIndex: UInt32, direct: Bool = true
  ) -> (TrackedServiceSubmission, ServiceQueuedWake) {
    unsafe withUnsafeMutablePointer(to: &receiver) {
      unsafe submitTracked(
        service: service, pair: &pair, from: end, transaction: transaction, deadline: deadline,
        now: now, cpu: &cpu, waiters: &waiters, message: message, replyTo: area,
        sender: &sender, peer: $0, invalidate: invalidate, retire: retire, notify: notify,
        parking: &parking, on: cpuIndex, direct: direct)
    }
  }

  /// `submitTracked` with the receiver's table as `peer`, nil when not locked.
  public mutating func submitTracked(
    service: ServiceEnd, pair: inout ChannelPair, from end: ChannelEnd,
    transaction: UInt64, deadline: UInt64, now: UInt64, cpu: inout CPU,
    waiters: inout ServiceWaiters<CPU>, message: ServiceMessage, replyTo area: ServiceArea,
    sender: inout HandleTable, peer: UnsafeMutablePointer<HandleTable>?,
    invalidate: (UInt64) -> Void, retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void,
    parking: inout ServiceParking, on cpuIndex: UInt32, direct: Bool = true
  ) -> (TrackedServiceSubmission, ServiceQueuedWake) {
    var transfers = NoServicePageTransfers()
    return unsafe submitTracked(
      service: service, pair: &pair, from: end, transaction: transaction, deadline: deadline,
      now: now, cpu: &cpu, waiters: &waiters, message: message, replyTo: area,
      sender: &sender, peer: peer, transfers: &transfers,
      invalidate: invalidate, retire: retire, notify: notify,
      parking: &parking, on: cpuIndex, direct: direct)
  }

  /// Transfer-aware multiprocessor `submitTracked`.
  public mutating func submitTracked<Transfers: ChannelPageTransfers & ~Copyable>(
    service: ServiceEnd, pair: inout ChannelPair, from end: ChannelEnd,
    transaction: UInt64, deadline: UInt64, now: UInt64, cpu: inout CPU,
    waiters: inout ServiceWaiters<CPU>, message: ServiceMessage, replyTo area: ServiceArea,
    sender: inout HandleTable, peer: UnsafeMutablePointer<HandleTable>?, transfers: inout Transfers,
    invalidate: (UInt64) -> Void, retire: (UnsafePointer<ObjectHeader>) -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void,
    parking: inout ServiceParking, on cpuIndex: UInt32, direct: Bool = true
  ) -> (TrackedServiceSubmission, ServiceQueuedWake) {
    switch reserve(service: service, transaction: transaction) {
    case .invalid: return (.invalid, .none)
    case .duplicate: return (.duplicate, .none)
    case .noSpace: return (.noSpace, .none)
    case .reserved(let reservation):
      let submission = unsafe waiters.submitCall(
        service: service, pair: &pair, from: end,
        transaction: transaction, deadline: deadline, now: now, cpu: &cpu,
        message: message, replyTo: area, sender: &sender, peer: peer,
        transfers: &transfers, invalidate: invalidate, retire: retire, notify: notify,
        parking: &parking, on: cpuIndex, direct: direct)
      switch consume submission {
      case .direct(let call):
        install(call, reservation: reservation)
        return (.direct, .none)
      case .queued(let wake):
        abandon(reservation)
        return (wake == .failed ? .wakeFailed : .queued, wake)
      case .failed(let status):
        abandon(reservation)
        return (.failed(status), .none)
      case .expired:
        abandon(reservation)
        return (.expired, .none)
      }
    }
  }
}
