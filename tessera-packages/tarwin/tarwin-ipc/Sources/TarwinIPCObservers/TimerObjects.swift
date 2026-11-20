import TarwinIPC
import TarwinObject

public enum TimerArmResult: Equatable {
  case armed, invalidArgument, invalidHandle, wrongType, denied, notEntitled, limit
}

public struct TimerSlot {
  fileprivate var object: UInt64 = 0
  fileprivate var port: UInt64 = 0
  fileprivate var operation: PortOperation?
  fileprivate var next: UInt64 = 0
  fileprivate var period: UInt64 = 0
  fileprivate var counted: UInt64 = 0
  public init() {}
  public var armed: Bool { operation != nil }
}

/// Fixed-capacity table of every live timer object. Object state lives here,
/// never in user-reachable memory. Completions are reserved in the destination
/// port at arm time, so a fire never needs space and a cancellation never
/// discards a packet. The clock infrastructure calls fireDue after each tick;
/// callbacks enqueue work and never re-enter the table or the ports.
public struct TimerTable: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<TimerSlot>
  public private(set) var count = 0

  public init(storage: UnsafeMutableBufferPointer<TimerSlot>) {
    slots = storage
  }

  private func index(of object: UInt64) -> Int? {
    for i in slots.indices where slots[i].object == object { return i }
    return nil
  }

  /// Register a freshly minted timer object. False when the table is full.
  public mutating func register(_ object: UInt64) -> Bool {
    guard object != 0, index(of: object) == nil else { return false }
    for i in slots.indices where slots[i].object == 0 {
      slots[i].object = object
      count += 1
      return true
    }
    return false
  }

  /// Free the slot of a never-armed object. Only valid in the creation
  /// rollback path, before the object is published anywhere.
  public mutating func free(_ object: UInt64) {
    guard let i = index(of: object), slots[i].operation == nil else { return }
    slots[i] = TimerSlot()
    count -= 1
  }

  /// Withdraw an arming without touching the port. The caller completes the
  /// operation as Cancelled through the port that issued it.
  private mutating func disarm(_ i: Int) -> (UInt64, PortOperation)? {
    guard let op = slots[i].operation else { return nil }
    slots[i].operation = nil
    slots[i].counted = 0
    return (slots[i].port, op)
  }

  /// Finish a detached arming as Cancelled and wake exactly the waiters whose
  /// port completions became deliverable. Cancellation packets obey the same
  /// work-pool rule as successful completions; dropping the returned count
  /// would leave a sleeping Port.wait thread behind a readable packet.
  private mutating func completeCancellation<P: SignalPorts & ~Copyable>(
    _ port: UInt64, _ operation: PortOperation, at now: UInt64, ports: inout P
  ) {
    if let result = ports.withPort(
      port, { $0.finishCancellation(operation, at: now, destroying: true) }),
      let wake = result, wake > 0
    {
      ports.wake(port: port, count: wake)
    }
  }

  /// Object destruction: cancel any pending arming and free the slot.
  public mutating func unregister<P: SignalPorts & ~Copyable>(_ object: UInt64, at now: UInt64, ports: inout P) {
    guard let i = index(of: object) else { return }
    if let (port, op) = disarm(i) {
      completeCancellation(port, op, at: now, ports: &ports)
    }
    slots[i] = TimerSlot()
    count -= 1
  }

  /// Arm a timer submitted through a port ring. The ring binding is the
  /// destination-port authority, so no destination handle is present in the
  /// operation: the timer completes only on the port whose submission ring
  /// carried it. The caller holds that port's lock and passes its queue
  /// directly. Validation of the timer handle, replacement cancellation and
  /// capacity reservation otherwise exactly match Timer.set.
  public mutating func armInPort<P: SignalPorts & ~Copyable>(
    process: UInt64, source: UInt64, first: UInt64, period: UInt64, wake: Bool,
    wakeEntitled: Bool, key: UInt64, table: borrowing HandleTable,
    at now: UInt64, port: UInt64, queue: inout CompletionPort, ports: inout P
  ) -> TimerArmResult {
    guard !wake || wakeEntitled else { return .notEntitled }
    var object: UInt64 = 0
    switch table.reader.pinWithinEpoch(source, kind: TarwinKind.timer, need: 8) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .denied
    case .found(let ref):
      object = ref.header.pointee.koid
      ref.drop { _ in preconditionFailure("lost locked timer reference") }
    }
    guard let i = index(of: object) else { return .invalidHandle }
    if let (oldPort, op) = disarm(i) {
      if oldPort == port {
        if let wakeCount = queue.finishCancellation(op, at: now, destroying: true), wakeCount > 0 {
          ports.wake(port: port, count: wakeCount)
        }
      } else {
        completeCancellation(oldPort, op, at: now, ports: &ports)
      }
    }
    guard let owner = OperationHandle(process: process, name: source),
      let op = queue.reserve(object: object, key: key, kind: 2, owner: owner, repeating: period != 0)
    else { return .limit }
    slots[i].port = port
    slots[i].operation = op
    slots[i].next = first
    slots[i].period = period
    slots[i].counted = 0
    return .armed
  }

  /// Under the caller's table writer lock, the timer table lock and the port
  /// lock. Re-arming replaces a pending arming; the replaced operation still
  /// completes, with Cancelled, because every submission is owed exactly one
  /// completion.
  public mutating func arm<P: SignalPorts & ~Copyable>(
    process: UInt64, source: UInt64, first: UInt64, period: UInt64, wake: Bool,
    wakeEntitled: Bool, destination: UInt64, key: UInt64, table: borrowing HandleTable,
    at now: UInt64, ports: inout P
  ) -> TimerArmResult {
    guard !wake || wakeEntitled else { return .notEntitled }
    var object: UInt64 = 0
    switch table.reader.pinWithinEpoch(source, kind: TarwinKind.timer, need: 8) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .denied
    case .found(let ref):
      object = ref.header.pointee.koid
      ref.drop { _ in preconditionFailure("lost locked timer reference") }
    }
    guard let i = index(of: object) else { return .invalidHandle }
    var port: UInt64 = 0
    switch table.reader.pinWithinEpoch(destination, kind: TarwinKind.port, need: 8) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .denied
    case .found(let ref):
      port = ref.header.pointee.koid
      ref.drop { _ in preconditionFailure("lost locked port reference") }
    }
    if let (oldPort, op) = disarm(i) {
      completeCancellation(oldPort, op, at: now, ports: &ports)
    }
    guard let owner = OperationHandle(process: process, name: source),
      let reservation = ports.withPort(
        port, { $0.reserve(object: object, key: key, kind: 2, owner: owner, repeating: period != 0) })
    else { return .invalidHandle }
    guard let op = reservation else { return .limit }
    slots[i].port = port
    slots[i].operation = op
    slots[i].next = first
    slots[i].period = period
    slots[i].counted = 0
    return .armed
  }

  /// Cancel any pending arming, delivering the Cancelled completion it is
  /// owed. True when there was something to cancel.
  public mutating func cancel<P: SignalPorts & ~Copyable>(_ object: UInt64, at now: UInt64, ports: inout P) -> Bool? {
    guard let i = index(of: object) else { return nil }
    guard let (port, op) = disarm(i) else { return false }
    completeCancellation(port, op, at: now, ports: &ports)
    return true
  }

  /// Fire every due timer. One-shot timers complete with result0 = 1 and
  /// result1 = the actual fire instant. Periodic timers publish one MORE
  /// packet per fire with the number of expirations since the packet the
  /// consumer last had a chance to read; while that packet stays unread the
  /// expirations keep counting instead of overwriting it. Slack only permits
  /// coalescing; firing at the exact instant is always conformant.
  public mutating func fireDue<P: SignalPorts & ~Copyable>(_ now: UInt64, ports: inout P) {
    for i in slots.indices {
      guard slots[i].object != 0, let op = slots[i].operation, slots[i].next <= now else { continue }
      let port = slots[i].port
      if slots[i].period == 0 {
        _ = disarm(i)
        let wake = ports.withPort(port) { $0.finish(op, at: now) {
          var packet = PortPacket()
          packet.result0 = 1
          packet.result1 = now
          return packet
        } }
        if let wake, wake > 0 { ports.wake(port: port, count: wake) }
        continue
      }
      let period = slots[i].period
      let elapsed = now - slots[i].next
      let expirations = elapsed / period + 1
      let (advanced, overflow) = period.multipliedReportingOverflow(by: expirations)
      let next = overflow || slots[i].next > .max - advanced ? UInt64.max : slots[i].next + advanced
      slots[i].next = next
      slots[i].counted = slots[i].counted > .max - expirations ? .max : slots[i].counted + expirations
      var packet = PortPacket()
      packet.result0 = slots[i].counted
      packet.result1 = now
      var wakeCount = 0
      let pulse = ports.withPort(port) { $0.more(op, at: now, packet) }
      switch pulse {
      case .committed(let wake): wakeCount = wake
        slots[i].counted = 0
      case .inFlight, .inactive, nil: break
      }
      if case .inactive? = pulse { _ = disarm(i) }
      if wakeCount > 0 { ports.wake(port: port, count: wakeCount) }
    }
  }
}
