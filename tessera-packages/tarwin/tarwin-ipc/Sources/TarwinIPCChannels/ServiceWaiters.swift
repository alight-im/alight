import TarwinObject

/// Fixed storage for one parked Service.receive thread. Slots are initialized
/// by the owner; the registry below owns their logical occupancy while the
/// service lock is held.
public struct ServiceWaiterSlot<CPU: DirectSwitchCPU & ~Copyable> {
  var service: UInt64 = 0
  var waiting: WaitingService<CPU>? = nil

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
  private let slots: UnsafeMutableBufferPointer<ServiceWaiterSlot<CPU>>
  public private(set) var count = 0

  public init?(slots: UnsafeMutableBufferPointer<ServiceWaiterSlot<CPU>>) {
    guard slots.count != 0, slots.baseAddress != nil else { return nil }
    self.slots = slots
  }

  public var capacity: Int { slots.count }

  private func firstIndex(of service: UInt64) -> Int? {
    for index in 0..<slots.count where slots[index].service == service {
      return index
    }
    return nil
  }

  private mutating func clear(_ index: Int) {
    slots[index].service = 0
    slots[index].waiting = nil
    count -= 1
  }

  /// Park the running server and publish its per-thread area atomically from
  /// the service owner's point of view. Capacity is checked first so a full
  /// registry never parks a thread it cannot later find or wake.
  public mutating func receive(
    service: ServiceEnd, pair: borrowing ChannelPair, into area: ServiceArea,
    cpu: inout CPU, now: UInt64
  ) -> Bool {
    var free = -1
    for index in 0..<slots.count where slots[index].service == 0 {
      free = index
      break
    }
    guard free >= 0,
      let waiting = pair.waitForRequest(service: service, into: area, cpu: &cpu, now: now)
    else { return false }
    slots[free].service = service.service
    slots[free].waiting = waiting
    count += 1
    return true
  }

  public func waiting(for service: ServiceEnd) -> Bool {
    firstIndex(of: service.service) != nil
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
    guard let index = firstIndex(of: service.service), let waiting = slots[index].waiting,
      let call = pair.directCall(
        service: service, from: end, waiting: waiting,
        transaction: transaction, deadline: deadline, now: now, cpu: &cpu,
        message: message, replyTo: area, sender: &sender, receiver: &receiver,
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
    retire: (UnsafePointer<ObjectHeader>) -> Void, notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> ServiceSubmission<CPU> {
    guard deadline == .max || now < deadline else { return .expired }
    if let call = directCall(
      service: service, pair: pair, from: end, transaction: transaction,
      deadline: deadline, now: now, cpu: &cpu, message: message, replyTo: area,
      sender: &sender, receiver: &receiver, invalidate: invalidate)
    {
      return .direct(call)
    }
    let status = pair.send(
      from: end, message.bytes, names: message.names, table: &sender,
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
    for index in 0..<slots.count where slots[index].service != 0 {
      guard let waiting = slots[index].waiting, waiting.wait.thread == thread else { continue }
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
    for index in 0..<slots.count where slots[index].service == service.service {
      guard let waiting = slots[index].waiting, waiting.withdraw(cpu: &cpu, now: now) else {
        continue
      }
      clear(index)
      woken += 1
    }
    return woken
  }
}
