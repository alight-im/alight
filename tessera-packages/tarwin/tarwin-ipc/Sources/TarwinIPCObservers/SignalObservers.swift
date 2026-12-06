import TarwinIPC
import TarwinObject

/// Wait modes are owned by the object model so every observer implementation
/// agrees on LibTessera's Once/Repeat/Edge wire values. IPC re-exports the
/// type for callers that import only its completion-side composition.
public typealias SignalWaitMode = TarwinObject.SignalWaitMode

public enum SignalArmResult: Equatable {
  case armed, invalidArgument, invalidHandle, wrongType, denied, limit
  /// Only from a ring backend: the wait was not attempted, because arming it
  /// needs a lock whose holder may be waiting for the port the ring turn
  /// holds. Nothing changed; the submission stays in the ring and is
  /// carried out on a later turn.
  case busy
}

/// The result of arming one signal wait submitted through a port ring: the
/// arm outcome itself and the number of waiters the destination port must
/// wake, reported separately because the ring turn cannot perform the wake
/// while its locks are held.
public struct SignalRingArmResult: Equatable {
  public let status: SignalArmResult
  public let wake: Int
  public init(status: SignalArmResult, wake: Int) {
    self.status = status
    self.wake = wake
  }
}

/// The registry pins the port under its lock, or returns nil for a dead
/// KOID. Wake and port-side callbacks enqueue work, never re-enter locks.
public protocol SignalPorts: ~Copyable {
  mutating func withPort<R>(_ id: UInt64, _ body: (inout CompletionPort) -> R) -> R?
  mutating func wake(port: UInt64, count: Int)
}

/// Fixed storage of one armed signal observer: the destination port and
/// operation token, the mask and edge selection, whether the wait is
/// one-shot or repeating, and the embedded chain links of its object's
/// observer list. Slots come from the pinned slab of the list they belong
/// to and are never allocated.
public struct ObserverSlot {
  fileprivate var next = -1
  fileprivate var linkPrevious = -1
  fileprivate var port: UInt64 = 0
  fileprivate var operation: PortOperation?
  fileprivate var mask: UInt32 = 0, previous: UInt32 = 0, rising: UInt32 = 0
  fileprivate var mode = SignalWaitMode.once
  public init() {}
}

/// One FIFO beside each observable header; serialize registration and signal
/// mutation with its observer lock. Store only non-reusable KOIDs/tokens for
/// ports: a wait cannot keep the last port handle or event-pair end alive.
@safe
public struct SignalObservers: ~Copyable {
  private var object: UnsafePointer<ObjectHeader>?
  private var slots: IPCPinnedSlab<ObserverSlot>
  private var first = -1, last = -1, free: Int
  public private(set) var count = 0
  /// The generation the next armed observer carries in its operation's
  /// attachment, above the eight bits of its slot. It rises by one with each
  /// arming, so of two operations that used one slot the later has the
  /// higher generation. An owner that keeps several lists and defers the
  /// callbacks of their operations seeds it from one counter of its own
  /// before each arming, which makes the order hold across lists as well.
  public var generation: UInt64 = 1

  /// An empty value for initialized fixed storage. Owners of a slab fill
  /// every position with one before use, then replace it with a bound list;
  /// no position is ever uninitialized or deinitialized while the slab lives.
  public init() {
    unsafe object = nil
    unsafe slots = IPCPinnedSlab(UnsafeMutableBufferPointer(start: nil, count: 0))
    free = -1
  }

  /// The object a live list evaluates. Every public operation is called only
  /// on a bound list, under its observer lock.
  private var boundObject: UnsafePointer<ObjectHeader> {
    guard let object = unsafe object else { preconditionFailure("observer list used while unbound") }
    return unsafe object
  }

  /// At most 256 slots: the attachment names a slot in eight bits.
  // Invariant: `storage` is initialized, pinned storage that outlives this
  // list and is never touched outside it. Positions are afterward rewritten
  // only by ordinary assignment here; none is dynamically initialized,
  // manually overwritten as raw memory or deinitialized while the list lives.
  public init(
    object: UnsafePointer<ObjectHeader>, storage: UnsafeMutableBufferPointer<ObserverSlot>
  ) {
    precondition(storage.count <= 256)
    unsafe self.object = unsafe object
    unsafe slots = IPCPinnedSlab(storage)
    free = storage.isEmpty ? -1 : 0
    for i in slots.indices {
      slots[i] = ObserverSlot()
      slots[i].next = i + 1 < slots.count ? i + 1 : -1
    }
  }

  /// The same list over storage already owned through a pinned slab, such
  /// as one fixed sub-slab of an observer registry's larger slab.
  public init(object: UnsafePointer<ObjectHeader>, storage slab: IPCPinnedSlab<ObserverSlot>) {
    precondition(slab.count <= 256)
    unsafe self.object = unsafe object
    slots = slab
    free = slab.isEmpty ? -1 : 0
    for i in slots.indices {
      slots[i] = ObserverSlot()
      slots[i].next = i + 1 < slab.count ? i + 1 : -1
    }
  }

  private mutating func nextAttachment(_ i: Int) -> UInt64 {
    let attachment = UInt64(i) | generation << 8
    generation += 1
    return attachment
  }

  /// The slot an attachment names and the generation it was armed with.
  public static func decode(attachment: UInt64) -> (slot: Int, generation: UInt64) {
    (Int(attachment & 0xff), attachment >> 8)
  }

  /// The operation armed in `slot` and the port it delivers to, or nil when
  /// the slot is free or outside the list.
  public func armed(at slot: Int) -> (operation: PortOperation, port: UInt64)? {
    guard slots.indices.contains(slot), let operation = slots[slot].operation else { return nil }
    return (operation, slots[slot].port)
  }

  private mutating func remove(_ i: Int) {
    let previous = slots[i].linkPrevious
    let next = slots[i].next
    if previous >= 0 { slots[previous].next = next } else { first = next }
    if next >= 0 { slots[next].linkPrevious = previous } else { last = previous }
    slots[i] = ObserverSlot()
    slots[i].next = free
    free = i
    count -= 1
  }

  /// Under the caller's table writer lock as well as the observer lock:
  /// a close/move cannot slip between validation and port registration.
  public mutating func arm<P: SignalPorts & ~Copyable>(
    process: UInt64, source: UInt64, mask: UInt32, mode: SignalWaitMode,
    destination: UInt64, key: UInt64, table: borrowing HandleTable, at now: UInt64, ports: inout P
  ) -> SignalArmResult {
    guard mask != 0, let owner = OperationHandle(process: process, name: source)
    else { return mask == 0 ? .invalidArgument : .invalidHandle }
    switch table.reader.pinWithinEpoch(source, kind: 0, need: 128) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .denied
    case .found(let ref):
      let same = unsafe ref.header == boundObject
      unsafe ref.drop { _ in preconditionFailure("lost locked source") }
      guard same else { return .invalidHandle }
    }
    let port: UInt64
    switch table.reader.pinWithinEpoch(destination, kind: TarwinKind.port, need: 8) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .denied
    case .found(let ref):
      port = unsafe ref.header.pointee.koid
      unsafe ref.drop { _ in preconditionFailure("lost locked port") }
    }
    guard free >= 0 else { return .limit }
    let i = free
    let id = unsafe boundObject.pointee.koid
    guard
      let reservation = ports.withPort(
        port,
        {
          $0.reserve(
            object: id, key: key, kind: 1, owner: owner, repeating: mode != .once,
            attachment: nextAttachment(i))
        })
    else { return .invalidHandle }
    guard let op = reservation else { return .limit }
    let prev = last
    free = slots[i].next
    slots[i].next = -1
    slots[i].linkPrevious = prev
    slots[i].port = port
    slots[i].operation = op
    slots[i].mode = mode
    slots[i].mask = mask
    let signals = unsafe boundObject.pointee.signals
    slots[i].previous = signals & mask
    if prev < 0 { first = i } else { slots[prev].next = i }
    last = i
    count += 1
    if !evaluate(i, signals: signals, now: now, ports: &ports) { remove(i) }
    return .armed
  }

  /// Arm an observer submitted through a port ring. The ring binding is the
  /// destination-port authority, so there is no destination handle operand:
  /// the operation can target only the port whose submission ring carried it.
  /// The caller holds that port's lock and supplies its queue directly, while
  /// the source-object and handle-table validation remain exactly those of
  /// Object.waitAsync. The returned wake count is the number of newly
  /// deliverable packets produced by an immediately asserted wait.
  public mutating func armInPort(
    process: UInt64, source: UInt64, mask: UInt32, mode: SignalWaitMode,
    key: UInt64, table: borrowing HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> SignalRingArmResult {
    guard mask != 0, let owner = OperationHandle(process: process, name: source)
    else { return SignalRingArmResult(status: mask == 0 ? .invalidArgument : .invalidHandle, wake: 0) }
    switch table.reader.pinWithinEpoch(source, kind: 0, need: 128) {
    case .invalidHandle: return SignalRingArmResult(status: .invalidHandle, wake: 0)
    case .wrongType: return SignalRingArmResult(status: .wrongType, wake: 0)
    case .accessDenied: return SignalRingArmResult(status: .denied, wake: 0)
    case .found(let ref):
      let same = unsafe ref.header == boundObject
      unsafe ref.drop { _ in preconditionFailure("lost locked source") }
      guard same else { return SignalRingArmResult(status: .invalidHandle, wake: 0) }
    }
    guard free >= 0 else { return SignalRingArmResult(status: .limit, wake: 0) }
    let i = free
    let id = unsafe boundObject.pointee.koid
    guard
      let op = queue.reserve(
        object: id, key: key, kind: 1, owner: owner, repeating: mode != .once,
        attachment: nextAttachment(i))
    else { return SignalRingArmResult(status: .limit, wake: 0) }
    let prev = last
    free = slots[i].next
    slots[i].next = -1
    slots[i].linkPrevious = prev
    slots[i].port = port
    slots[i].operation = op
    slots[i].mode = mode
    slots[i].mask = mask
    let signals = unsafe boundObject.pointee.signals
    slots[i].previous = signals & mask
    if prev < 0 { first = i } else { slots[prev].next = i }
    last = i
    count += 1
    let immediate = evaluateInPort(i, signals: signals, now: now, queue: &queue)
    if !immediate.remains { remove(i) }
    return SignalRingArmResult(status: .armed, wake: immediate.wake)
  }

  private mutating func evaluateInPort(
    _ i: Int, signals: UInt32, now: UInt64, queue: inout CompletionPort
  ) -> (remains: Bool, wake: Int) {
    let s = slots[i]
    let op = s.operation!
    let asserted = signals & s.mask
    var packet = PortPacket()
    if s.mode == .edge {
      slots[i].rising |= asserted & ~s.previous
      slots[i].previous = asserted
      packet.result0 = UInt64(slots[i].rising)
    } else {
      packet.result0 = UInt64(asserted)
    }
    guard packet.result0 != 0 else { return (true, 0) }
    if s.mode == .once {
      let wake = queue.finish(op, at: now) { packet }
      return (false, wake)
    }
    switch queue.more(op, at: now, packet) {
    case .committed(let wake):
      slots[i].rising = 0
      return (true, wake)
    case .inFlight:
      return (true, 0)
    case .inactive:
      let wake = queue.finishCancellation(op, at: now) ?? 0
      return (false, wake)
    }
  }

  private mutating func evaluate<P: SignalPorts & ~Copyable>(
    _ i: Int, signals: UInt32, now: UInt64, ports: inout P
  ) -> Bool {
    let s = slots[i]
    let op = s.operation!
    let asserted = signals & s.mask
    var packet = PortPacket()
    if s.mode == .edge {
      slots[i].rising |= asserted & ~s.previous
      slots[i].previous = asserted
      packet.result0 = UInt64(slots[i].rising)
    } else {
      packet.result0 = UInt64(asserted)
    }
    guard packet.result0 != 0 else { return true }
    var wake = 0
    let remains = ports.withPort(s.port) { port in
      if s.mode == .once {
        wake = port.finish(op, at: now) { packet }
        return false
      }
      switch port.more(op, at: now, packet) {
      case .committed(let n):
        wake = n
        slots[i].rising = 0
        return true
      case .inFlight: return true
      case .inactive:
        wake = port.finishCancellation(op, at: now) ?? 0
        return false
      }
    }
    if wake > 0 { ports.wake(port: s.port, count: wake) }
    return remains == true
  }

  /// Re-evaluate every observer of the list against the object's current
  /// signal word, delivering in arming order. One-shot observers that fire
  /// are removed; repeating observers stay armed and fire again when their
  /// edge condition is next satisfied. Delivery reserves nothing here — the
  /// reservation existed since the arm — it publishes the completion and
  /// counts the port wakeups for the caller to perform unlocked.
  public mutating func changed<P: SignalPorts & ~Copyable>(at now: UInt64, ports: inout P) {
    let signals = unsafe boundObject.pointee.signals
    var i = first
    while i >= 0 {
      let next = slots[i].next
      if !evaluate(i, signals: signals, now: now, ports: &ports) { remove(i) }
      i = next
    }
  }

  /// The attachment is the observer index chosen before reservation. Exact
  /// token equality still decides liveness, so a stale attachment left after
  /// slot reuse cannot remove a newer observer.
  private func index(of op: PortOperation, port: UInt64) -> Int? {
    let index = Self.decode(attachment: op.attachment).slot
    guard slots.indices.contains(index), slots[index].operation == op,
      slots[index].port == port
    else { return nil }
    return index
  }

  /// After dequeuing MORE or acknowledging it on the completion ring, run
  /// the scheduled callback outside the port lock, under the object lock.
  public mutating func consumed<P: SignalPorts & ~Copyable>(
    _ op: PortOperation, port: UInt64, at now: UInt64, ports: inout P
  ) {
    guard let i = index(of: op, port: port) else { return }
    if unsafe !evaluate(i, signals: boundObject.pointee.signals, now: now, ports: &ports) {
      remove(i)
    }
  }

  /// End one observer because its operation was cancelled — by `Port.cancel`
  /// on its key or by the close of the handle name it was armed through.
  /// The Cancelled completion is published on the observer's destination
  /// port before the observer is removed, so cancellation never loses the
  /// completion the arming owed.
  public mutating func cancelled<P: SignalPorts & ~Copyable>(
    _ op: PortOperation, port: UInt64, at now: UInt64, ports: inout P
  ) {
    guard let i = index(of: op, port: port) else { return }
    if let result = ports.withPort(port, { $0.finishCancellation(op, at: now) }) {
      guard let n = result else { return }
      if n > 0 { ports.wake(port: port, count: n) }
    }
    remove(i)
  }

  /// Destination vanished: discard rather than publishing a terminal packet.
  public mutating func portClosed(_ op: PortOperation, port: UInt64) {
    if let i = index(of: op, port: port) { remove(i) }
  }

  /// Called before the source header or its observer storage can be reclaimed.
  public mutating func destroy<P: SignalPorts & ~Copyable>(at now: UInt64, ports: inout P) {
    while first >= 0 {
      let s = slots[first]
      if let result = ports.withPort(
        s.port, { $0.finishCancellation(s.operation!, at: now, destroying: true) }),
        let n = result, n > 0
      {
        ports.wake(port: s.port, count: n)
      }
      remove(first)
    }
  }
}
