import TarwinIPC
import TarwinObject

/// The outcome of arming one timer, shared by the system-call and ring
/// forms. `limit` is the per-process object quota or the fixed storage
/// running out; `notEntitled` refuses a wake-source arming of a process
/// without `tessera.power.wake`; `busy` is the ring backend's
/// leave-it-in-the-ring answer when a needed lock is held elsewhere.
public enum TimerArmResult: Equatable {
  case armed, invalidArgument, invalidHandle, wrongType, denied, notEntitled, limit
  /// Only from a ring backend: the timer was not armed, because arming it
  /// needs a lock whose holder may be waiting for the port the ring turn
  /// holds, or the completion of its previous arming on another port.
  /// The submission stays in the ring and is carried out on a later turn.
  case busy
}

/// The clock a timer object's deadlines are read on (Tarwin §17.1), with the
/// values of `Timer.create`'s clock word. Monotonic stops while the system
/// sleeps; Boot counts the sleep.
public enum TimerClock: UInt64 {
  case monotonic = 0
  case boot = 1
}

/// One index per heap, held inline: the table never allocates.
struct TimerHeapWords {
  var w0 = -1, w1 = -1, w2 = -1, w3 = -1, w4 = -1
  subscript(_ heap: Int) -> Int {
    get {
      switch heap {
      case 0: return w0
      case 1: return w1
      case 2: return w2
      case 3: return w3
      default: return w4
      }
    }
    set {
      switch heap {
      case 0: w0 = newValue
      case 1: w1 = newValue
      case 2: w2 = newValue
      case 3: w3 = newValue
      default: w4 = newValue
      }
    }
  }
}

/// Fixed storage of one timer object in its CPU's shard: the clock its
/// deadlines are read on, the coalescing window `[next, latest]` with its
/// slack, the embedded heap indexes of the table's firing order and the
/// destination of its completion. One timer has one live arming at a time;
/// re-arming supersedes, and the superseded arming owes its Cancelled
/// completion before the new one begins.
public struct TimerSlot {
  fileprivate var object: UInt64 = 0
  fileprivate var port: UInt64 = 0
  fileprivate var operation: PortOperation?
  /// The clock of the object, fixed when it is registered. `next` and
  /// `latest` are instants on it.
  fileprivate var clock = TimerClock.monotonic
  /// The current arming is a wake source (§17.2 rule 2).
  fileprivate var wake = false
  fileprivate var next: UInt64 = 0
  /// End of the coalescing window, saturating at the end of time. A timer may
  /// fire at any instant in [next, latest]; programming is ordered by this
  /// field rather than by the exact deadline.
  fileprivate var latest: UInt64 = 0
  fileprivate var slack: UInt64 = 0
  fileprivate var period: UInt64 = 0
  fileprivate var counted: UInt64 = 0
  /// Bucket heads live in every slot, including free ones; the object chains
  /// link only registered timer objects.
  fileprivate var objectHead = -1, objectPrev = -1, objectNext = -1
  fileprivate var freeNext = -1
  /// Storage of the heaps: for each heap, the first `count` physical slots
  /// hold its array in this field, whatever object occupies the slot.
  fileprivate var heapEntry = TimerHeapWords()
  /// Where this slot's armed timer sits in the heaps it is in, by role
  /// (exact deadline, window end, wake window end); -1 when in none.
  fileprivate var exactPosition = -1, windowPosition = -1, wakePosition = -1
  fileprivate var fireDeferredNext = -1
  public init() {}
  public var armed: Bool { operation != nil }
}

/// Fixed-capacity table of every live timer object. Object state lives here,
/// never in user-reachable memory. Completions are reserved in the destination
/// port at arm time, so a fire never needs space and a cancellation never
/// discards a packet. Exact-object chains make registration and cancellation
/// independent of unrelated timer objects, and the embedded heaps make a
/// not-yet-due fire tick independent of unrelated armings.
///
/// A timer is on the clock its object was created with. The table is driven
/// with Monotonic instants and keeps the time the system has slept, which is
/// the difference between the two clocks (§17.1), so a Boot timer whose
/// deadline passed during a sleep is due at the first turn after it. The
/// kernel calls `systemSlept(for:)` on resume and `fireDue` at the instant
/// `nextDeadline` names. Before a sleep it reads `nextWakeBoot` for its wake
/// alarm and refuses the sleep while `monotonicWakeSources` is nonzero.
/// Callbacks enqueue work and never re-enter the table or the ports.
public struct TimerTable: ~Copyable {
  private let slots: IPCPinnedSlab<TimerSlot>
  private var freeHead = -1
  /// Heaps 0 and 1 order the armed Monotonic timers by exact deadline and by
  /// window end, 2 and 3 the armed Boot timers the same way, 4 the armed
  /// Boot wake sources by window end.
  private var heapCounts = TimerHeapWords(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0)
  public private(set) var count = 0
  /// Total time the system has slept: Boot minus Monotonic.
  public private(set) var slept: UInt64 = 0
  /// Armed wake sources on the Monotonic clock. Sleep cannot carry one
  /// across its deadline, because its clock stops for exactly the sleep, so
  /// the kernel does not enter system sleep while there is one (TS-088).
  public private(set) var monotonicWakeSources = 0

  // Invariant: `storage` is pinned storage that outlives this table and is
  // never touched outside it; each element is already initialized by the
  // caller as a `TimerSlot`.
  public init(storage: UnsafeMutableBufferPointer<TimerSlot>) {
    unsafe slots = IPCPinnedSlab(storage)
    for i in slots.indices {
      slots[i] = TimerSlot()
      slots[i].freeNext = i + 1 == slots.count ? -1 : i + 1
    }
    freeHead = slots.isEmpty ? -1 : 0
  }

  /// Split-mix boot-unique object identifiers before reducing them modulo the
  /// fixed slab count. Exact stored KOIDs remain authoritative after bucketing.
  private func bucket(_ koid: UInt64) -> Int {
    fixedBucket(koid, slots: slots.count)
  }

  private mutating func linkObject(_ index: Int, koid: UInt64) {
    let home = bucket(koid)
    slots[index].objectPrev = -1
    slots[index].objectNext = slots[home].objectHead
    if slots[index].objectNext >= 0 {
      slots[slots[index].objectNext].objectPrev = index
    }
    slots[home].objectHead = index
  }

  private mutating func unlinkObject(_ index: Int, koid: UInt64) {
    let home = bucket(koid)
    let previous = slots[index].objectPrev
    let next = slots[index].objectNext
    if previous >= 0 { slots[previous].objectNext = next }
    else { slots[home].objectHead = next }
    if next >= 0 { slots[next].objectPrev = previous }
    slots[index].objectPrev = -1
    slots[index].objectNext = -1
  }

  private func index(of object: UInt64) -> Int? {
    guard !slots.isEmpty else { return nil }
    var index = slots[bucket(object)].objectHead
    while index >= 0 {
      if slots[index].object == object { return index }
      index = slots[index].objectNext
    }
    return nil
  }

  private static let wakeHeap = 4

  private static func exactHeap(_ clock: TimerClock) -> Int { clock == .monotonic ? 0 : 2 }
  private static func windowHeap(_ clock: TimerClock) -> Int { clock == .monotonic ? 1 : 3 }

  private func key(_ heap: Int, _ element: Int) -> UInt64 {
    heap == 0 || heap == 2 ? slots[element].next : slots[element].latest
  }

  private func position(_ heap: Int, of element: Int) -> Int {
    switch heap {
    case 0, 2: return slots[element].exactPosition
    case 1, 3: return slots[element].windowPosition
    default: return slots[element].wakePosition
    }
  }

  private mutating func place(_ heap: Int, _ element: Int, at position: Int) {
    slots[position].heapEntry[heap] = element
    switch heap {
    case 0, 2: slots[element].exactPosition = position
    case 1, 3: slots[element].windowPosition = position
    default: slots[element].wakePosition = position
    }
  }

  private mutating func siftUp(_ heap: Int, _ start: Int) {
    let element = slots[start].heapEntry[heap]
    let value = key(heap, element)
    var child = start
    while child > 0 {
      let parent = (child - 1) / 2
      let above = slots[parent].heapEntry[heap]
      guard value < key(heap, above) else { break }
      place(heap, above, at: child)
      child = parent
    }
    place(heap, element, at: child)
  }

  private mutating func siftDown(_ heap: Int, _ start: Int) {
    let count = heapCounts[heap]
    let element = slots[start].heapEntry[heap]
    let value = key(heap, element)
    var parent = start
    while true {
      var child = parent * 2 + 1
      guard child < count else { break }
      var below = slots[child].heapEntry[heap]
      if child + 1 < count {
        let other = slots[child + 1].heapEntry[heap]
        if key(heap, other) < key(heap, below) {
          child += 1
          below = other
        }
      }
      guard key(heap, below) < value else { break }
      place(heap, below, at: parent)
      parent = child
    }
    place(heap, element, at: parent)
  }

  private mutating func push(_ heap: Int, _ element: Int) {
    let end = heapCounts[heap]
    precondition(end < slots.count, "timer heap exceeds its fixed object table")
    heapCounts[heap] = end + 1
    place(heap, element, at: end)
    siftUp(heap, end)
  }

  private mutating func pop(_ heap: Int, _ element: Int) {
    let at = position(heap, of: element)
    let last = heapCounts[heap] - 1
    precondition(at >= 0 && at <= last, "timer heap and arming state disagree")
    heapCounts[heap] = last
    let moved = slots[last].heapEntry[heap]
    slots[last].heapEntry[heap] = -1
    switch heap {
    case 0, 2: slots[element].exactPosition = -1
    case 1, 3: slots[element].windowPosition = -1
    default: slots[element].wakePosition = -1
    }
    guard at != last else { return }
    place(heap, moved, at: at)
    siftUp(heap, at)
    siftDown(heap, position(heap, of: moved))
  }

  /// Put an armed timer into the heaps of its clock and, when it is a wake
  /// source, among the wake sources.
  private mutating func enqueue(_ index: Int) {
    let clock = slots[index].clock
    push(Self.exactHeap(clock), index)
    push(Self.windowHeap(clock), index)
    guard slots[index].wake else { return }
    if clock == .boot { push(Self.wakeHeap, index) } else { monotonicWakeSources += 1 }
  }

  /// Take an armed timer out of everything `enqueue` put it in. The slot's
  /// clock and wake mark must be what they were then.
  private mutating func dequeue(_ index: Int) {
    guard slots[index].exactPosition >= 0 else { return }
    let clock = slots[index].clock
    pop(Self.exactHeap(clock), index)
    pop(Self.windowHeap(clock), index)
    guard slots[index].wake else { return }
    if clock == .boot { pop(Self.wakeHeap, index) } else { monotonicWakeSources -= 1 }
  }

  private func top(_ heap: Int) -> Int? {
    heapCounts[heap] == 0 ? nil : slots[0].heapEntry[heap]
  }

  /// The Monotonic instant at which the Boot clock reads `boot` if the
  /// system stays awake; zero when it already has.
  private func monotonic(forBoot boot: UInt64) -> UInt64 {
    boot > slept ? boot - slept : 0
  }

  /// Earliest closing coalescing window over both clocks, as a Monotonic
  /// instant. Timer programming uses this instant: every timer whose window
  /// ended earlier has already become due, while all exact-deadline work
  /// that can share this wakeup is visible to fireDue through the
  /// exact-deadline heaps. With zero slack this is exactly the earliest
  /// armed deadline.
  public var nextDeadline: UInt64? {
    var result: UInt64?
    if let index = top(Self.windowHeap(.monotonic)) { result = slots[index].latest }
    if let index = top(Self.windowHeap(.boot)) {
      let instant = monotonic(forBoot: slots[index].latest)
      result = result.map { min($0, instant) } ?? instant
    }
    return result
  }

  /// Earliest closing window among the armed Boot wake sources, as a Boot
  /// instant: what the wake alarm of a system sleep is set to (§17.2 rule 2,
  /// §26.2). Timers that are not wake sources are not in it, so a sleep
  /// defers them. Nil when no timer object needs the system woken.
  public var nextWakeBoot: UInt64? {
    guard let index = top(Self.wakeHeap) else { return nil }
    return slots[index].latest
  }

  /// The system slept for `duration` and the Monotonic clock did not advance
  /// through it. Called on resume, before the turn that fires what the sleep
  /// made due.
  public mutating func systemSlept(for duration: UInt64) {
    slept = duration > .max - slept ? .max : slept + duration
  }

  /// Register a freshly minted timer object on its clock. False when the
  /// table is full.
  public mutating func register(_ object: UInt64, clock: TimerClock) -> Bool {
    guard object != 0, index(of: object) == nil else { return false }
    let i = freeHead
    guard i >= 0 else { return false }
    freeHead = slots[i].freeNext
    slots[i].freeNext = -1
    slots[i].object = object
    slots[i].clock = clock
    linkObject(i, koid: object)
    count += 1
    return true
  }

  /// Clear one registration while preserving bucket metadata and the
  /// heap-array storage the same physical slot holds. Those are independent
  /// of the object occupying the slot.
  private mutating func releaseRegistration(_ i: Int) {
    unlinkObject(i, koid: slots[i].object)
    slots[i].object = 0
    slots[i].port = 0
    slots[i].operation = nil
    slots[i].clock = .monotonic
    slots[i].wake = false
    slots[i].next = 0
    slots[i].latest = 0
    slots[i].slack = 0
    slots[i].period = 0
    slots[i].counted = 0
    slots[i].fireDeferredNext = -1
    slots[i].freeNext = freeHead
    freeHead = i
    count -= 1
  }

  /// Free the slot of a never-armed object. Only valid in the creation
  /// rollback path, before the object is published anywhere.
  public mutating func free(_ object: UInt64) {
    guard let i = index(of: object), slots[i].operation == nil else { return }
    releaseRegistration(i)
  }

  private static func windowEnd(_ deadline: UInt64, slack: UInt64) -> UInt64 {
    deadline + min(slack, UInt64.max - deadline)
  }

  /// Withdraw an arming without touching the port. The caller completes the
  /// operation as Cancelled through the port that issued it.
  private mutating func disarm(_ i: Int) -> (UInt64, PortOperation)? {
    guard let op = slots[i].operation else { return nil }
    dequeue(i)
    slots[i].operation = nil
    slots[i].wake = false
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
    releaseRegistration(i)
  }

  /// The port and operation of the timer object's pending arming, nil when
  /// it has none or is not in this table.
  public func arming(of object: UInt64) -> (port: UInt64, operation: PortOperation)? {
    guard let i = index(of: object), let operation = slots[i].operation else { return nil }
    return (slots[i].port, operation)
  }

  /// Arm a timer submitted through a port ring. The ring binding is the
  /// destination-port authority, so no destination handle is present in the
  /// operation: the timer completes only on the port whose submission ring
  /// carried it. The caller holds that port's lock and passes its queue
  /// directly. Validation of the timer handle, replacement cancellation and
  /// capacity reservation otherwise exactly match Timer.set.
  public mutating func armInPort<P: SignalPorts & ~Copyable>(
    process: UInt64, source: UInt64, first: UInt64, period: UInt64, slack: UInt64 = 0,
    wake: Bool, wakeEntitled: Bool, key: UInt64, table: borrowing HandleTable,
    at now: UInt64, port: UInt64, queue: inout CompletionPort, ports: inout P
  ) -> TimerArmResult {
    guard !wake || wakeEntitled else { return .notEntitled }
    var object: UInt64 = 0
    switch table.reader.pinWithinEpoch(source, kind: TarwinKind.timer, need: 8) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .denied
    case .found(let ref):
      // Invariant: `ref` pins the object header for exactly this lookup.
      unsafe object = ref.header.pointee.koid
      // Invariant: the object reference is still held; dropping it cannot retire the object synchronously here.
      unsafe ref.drop { _ in preconditionFailure("lost locked timer reference") }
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
    slots[i].latest = Self.windowEnd(first, slack: slack)
    slots[i].slack = slack
    slots[i].period = period
    slots[i].counted = 0
    slots[i].wake = wake
    enqueue(i)
    return .armed
  }

  /// Under the caller's table writer lock, the timer table lock and the port
  /// lock. Re-arming replaces a pending arming; the replaced operation still
  /// completes, with Cancelled, because every submission is owed exactly one
  /// completion.
  public mutating func arm<P: SignalPorts & ~Copyable>(
    process: UInt64, source: UInt64, first: UInt64, period: UInt64, slack: UInt64 = 0,
    wake: Bool, wakeEntitled: Bool, destination: UInt64, key: UInt64, table: borrowing HandleTable,
    at now: UInt64, ports: inout P
  ) -> TimerArmResult {
    guard !wake || wakeEntitled else { return .notEntitled }
    var object: UInt64 = 0
    switch table.reader.pinWithinEpoch(source, kind: TarwinKind.timer, need: 8) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .denied
    case .found(let ref):
      // Invariant: `ref` pins the object header for exactly this lookup.
      unsafe object = ref.header.pointee.koid
      // Invariant: the object reference is still held; dropping it cannot retire the object synchronously here.
      unsafe ref.drop { _ in preconditionFailure("lost locked timer reference") }
    }
    guard let i = index(of: object) else { return .invalidHandle }
    var port: UInt64 = 0
    switch table.reader.pinWithinEpoch(destination, kind: TarwinKind.port, need: 8) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .denied
    case .found(let ref):
      // Invariant: `ref` pins the port object header for exactly this lookup.
      unsafe port = ref.header.pointee.koid
      // Invariant: the object reference is still held; dropping it cannot retire the object synchronously here.
      unsafe ref.drop { _ in preconditionFailure("lost locked port reference") }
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
    slots[i].latest = Self.windowEnd(first, slack: slack)
    slots[i].slack = slack
    slots[i].period = period
    slots[i].counted = 0
    slots[i].wake = wake
    enqueue(i)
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

  /// `Port.cancel` reached the operation of an arming (the port's
  /// `scheduleCancel`, run later outside the port's lock): withdraw the
  /// arming and complete it as Cancelled now, not at its deadline. An
  /// operation that is no longer the timer's arming (it fired, was replaced
  /// or was cancelled through the timer) is left alone, and so is one the
  /// port never marked for cancellation. When the port itself is gone the
  /// arming is only withdrawn.
  public mutating func cancelled<P: SignalPorts & ~Copyable>(
    _ op: PortOperation, at now: UInt64, ports: inout P
  ) {
    guard let i = index(of: op.source), slots[i].operation == op else { return }
    let port = slots[i].port
    if let result = ports.withPort(port, { $0.finishCancellation(op, at: now) }) {
      guard let wake = result else { return }
      if wake > 0 { ports.wake(port: port, count: wake) }
    }
    _ = disarm(i)
  }

  /// Withdraw the arming `op` because another is about to take its place,
  /// and complete it as Cancelled on its port, as the arming a `Timer.set`
  /// replaces is completed. An operation that is no longer the timer's
  /// arming is left alone. A ring turn that finds a timer armed on another
  /// port has its owner call this outside the port's lock before the turn
  /// that arms the timer again.
  public mutating func withdraw<P: SignalPorts & ~Copyable>(
    _ op: PortOperation, at now: UInt64, ports: inout P
  ) {
    guard let i = index(of: op.source), slots[i].operation == op,
      let (port, operation) = disarm(i)
    else { return }
    completeCancellation(port, operation, at: now, ports: &ports)
  }

  /// Fire due timers in deadline order, at the Monotonic instant `now`. A
  /// Boot timer is due when the Boot clock (`now` plus the time slept) has
  /// reached its deadline. One-shot timers complete with result0 = 1 and
  /// result1 = the actual fire instant on the timer's clock. Periodic timers
  /// publish one MORE packet per fire with the number of expirations since
  /// the packet the consumer last had a chance to read; while that packet
  /// stays unread the expirations keep counting instead of overwriting it.
  /// Slack bounds the programmed wakeup through nextDeadline; firing at the
  /// exact instant remains conformant when a lower-level clock turn happens
  /// then. Periodic entries whose advanced deadline is still due (only
  /// possible when arithmetic saturates at the end of time) are reinserted
  /// after the turn, so each timer armed at entry is considered at most once.
  public mutating func fireDue<P: SignalPorts & ~Copyable>(_ now: UInt64, ports: inout P) {
    _ = fireDue(now, limit: .max, ports: &ports)
  }

  /// `fireDue` bounded to at most `limit` armed timers, returning how many
  /// were considered. A due timer left by the bound is still in its exact
  /// heap, so the table's next deadline remains due and a later bounded pass
  /// continues the backlog in deadline order. Periodic timers reinserted
  /// after the pass are not considered a second time even when the bound is
  /// not reached, exactly as in the unbounded form.
  public mutating func fireDue<P: SignalPorts & ~Copyable>(
    _ now: UInt64, limit: Int, ports: inout P
  ) -> Int {
    let bootNow = now > .max - slept ? UInt64.max : now + slept
    var pendingMonotonic = heapCounts[Self.exactHeap(.monotonic)]
    var pendingBoot = heapCounts[Self.exactHeap(.boot)]
    var deferredHead = -1
    var fired = 0
    while fired < limit {
      var i = -1
      var instant = now
      if pendingMonotonic != 0, let head = top(Self.exactHeap(.monotonic)),
        slots[head].next <= now
      {
        i = head
      }
      if pendingBoot != 0, let head = top(Self.exactHeap(.boot)), slots[head].next <= bootNow,
        i < 0 || monotonic(forBoot: slots[head].next) < slots[i].next
      {
        i = head
        instant = bootNow
      }
      guard i >= 0 else { break }
      guard slots[i].object != 0, slots[i].operation != nil
      else { preconditionFailure("timer deadline heap and arming state disagree") }
      if slots[i].clock == .boot { pendingBoot -= 1 } else { pendingMonotonic -= 1 }
      dequeue(i)
      fired += 1
      let port = slots[i].port
      let op = slots[i].operation!
      if slots[i].period == 0 {
        slots[i].operation = nil
        slots[i].wake = false
        slots[i].counted = 0
        let wake = ports.withPort(port) { $0.finish(op, at: now) {
          var packet = PortPacket()
          packet.result0 = 1
          packet.result1 = instant
          return packet
        } }
        if let wake, wake > 0 { ports.wake(port: port, count: wake) }
        continue
      }
      let period = slots[i].period
      let elapsed = instant - slots[i].next
      let expirations = elapsed / period + 1
      let (advanced, overflow) = period.multipliedReportingOverflow(by: expirations)
      let next = overflow || slots[i].next > .max - advanced ? UInt64.max : slots[i].next + advanced
      slots[i].next = next
      slots[i].latest = Self.windowEnd(next, slack: slots[i].slack)
      slots[i].counted = slots[i].counted > .max - expirations ? .max : slots[i].counted + expirations
      var packet = PortPacket()
      packet.result0 = slots[i].counted
      packet.result1 = instant
      var wakeCount = 0
      // An arming `Port.cancel` reached before its owner was told is owed
      // its Cancelled completion here.
      let pulse = ports.withPort(port) { queue -> PortPulse in
        let pulse = queue.more(op, at: now, packet)
        if case .inactive = pulse { wakeCount = queue.finishCancellation(op, at: now) ?? 0 }
        return pulse
      }
      var remainsArmed = true
      switch pulse {
      case .committed(let wake): wakeCount = wake
        slots[i].counted = 0
      case .inFlight: break
      // The port was cancelled under the arming, or is gone for good (a
      // koid is never reused): nothing can be delivered again.
      case .inactive, nil:
        slots[i].operation = nil
        slots[i].wake = false
        slots[i].counted = 0
        remainsArmed = false
      }
      if remainsArmed {
        if slots[i].next <= instant {
          slots[i].fireDeferredNext = deferredHead
          deferredHead = i
        } else {
          enqueue(i)
        }
      }
      if wakeCount > 0 { ports.wake(port: port, count: wakeCount) }
    }
    while deferredHead >= 0 {
      let i = deferredHead
      deferredHead = slots[i].fireDeferredNext
      slots[i].fireDeferredNext = -1
      enqueue(i)
    }
    return fired
  }
}
