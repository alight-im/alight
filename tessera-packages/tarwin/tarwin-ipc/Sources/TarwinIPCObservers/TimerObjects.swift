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
  /// End of the coalescing window, saturating at the end of time. A timer may
  /// fire at any instant in [next, latest]; the timer-wheel program index is
  /// ordered by this field rather than by the exact deadline.
  fileprivate var latest: UInt64 = 0
  fileprivate var slack: UInt64 = 0
  fileprivate var period: UInt64 = 0
  fileprivate var counted: UInt64 = 0
  /// Bucket heads live in every slot, including free ones; the object chains
  /// link only registered timer objects. The first heapCount slots also use
  /// deadlineHeapEntry as the fixed embedded heap array, independently of
  /// whether the object registration in the same physical slot is armed.
  fileprivate var objectHead = -1, objectPrev = -1, objectNext = -1
  fileprivate var freeNext = -1
  fileprivate var deadlineHeapEntry = -1, deadlineIndex = -1
  /// Parallel fixed array metadata for the window-end heap. The first
  /// heapCount physical slots carry both heap arrays in independent fields.
  fileprivate var latestHeapEntry = -1, latestIndex = -1
  fileprivate var fireDeferredNext = -1
  public init() {}
  public var armed: Bool { operation != nil }
}

/// Fixed-capacity table of every live timer object. Object state lives here,
/// never in user-reachable memory. Completions are reserved in the destination
/// port at arm time, so a fire never needs space and a cancellation never
/// discards a packet. Exact-object chains make registration and cancellation
/// independent of unrelated timer objects, and the embedded deadline heap
/// makes a not-yet-due fire tick independent of unrelated armings. The clock
/// infrastructure calls fireDue after each tick; callbacks enqueue work and
/// never re-enter the table or the ports.
public struct TimerTable: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<TimerSlot>
  private var freeHead = -1
  private var heapCount = 0
  public private(set) var count = 0

  public init(storage: UnsafeMutableBufferPointer<TimerSlot>) {
    slots = storage
    for i in slots.indices {
      slots[i] = TimerSlot()
      slots[i].freeNext = i + 1 == slots.count ? -1 : i + 1
    }
    freeHead = slots.isEmpty ? -1 : 0
  }

  /// Split-mix boot-unique object identifiers before reducing them modulo the
  /// fixed slab count. Exact stored KOIDs remain authoritative after bucketing.
  private func bucket(_ koid: UInt64) -> Int {
    var x = koid &+ 0x9e37_79b9_7f4a_7c15
    x = (x ^ (x >> 30)) &* 0xbf58_476d_1ce4_e5b9
    x = (x ^ (x >> 27)) &* 0x94d0_49bb_1331_11eb
    x ^= x >> 31
    return Int(x % UInt64(slots.count))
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

  private func deadline(of index: Int) -> UInt64 { slots[index].next }

  private func deadlineBefore(_ left: Int, _ right: Int) -> Bool {
    deadline(of: left) < deadline(of: right)
  }

  private mutating func swapDeadlineEntries(_ left: Int, _ right: Int) {
    let leftElement = slots[left].deadlineHeapEntry
    let rightElement = slots[right].deadlineHeapEntry
    slots[left].deadlineHeapEntry = rightElement
    slots[right].deadlineHeapEntry = leftElement
    if rightElement >= 0 { slots[rightElement].deadlineIndex = left }
    if leftElement >= 0 { slots[leftElement].deadlineIndex = right }
  }

  private mutating func siftDeadlineUp(_ start: Int) {
    var child = start
    while child > 0 {
      let parent = (child - 1) / 2
      let childElement = slots[child].deadlineHeapEntry
      let parentElement = slots[parent].deadlineHeapEntry
      guard childElement >= 0, parentElement >= 0,
        deadlineBefore(childElement, parentElement)
      else { return }
      swapDeadlineEntries(child, parent)
      child = parent
    }
  }

  private mutating func siftDeadlineDown(_ start: Int) {
    var parent = start
    while true {
      let left = parent * 2 + 1
      let right = left + 1
      var smallest = parent
      let parentElement = slots[parent].deadlineHeapEntry
      if left < heapCount {
        let leftElement = slots[left].deadlineHeapEntry
        if parentElement >= 0, leftElement >= 0, deadlineBefore(leftElement, parentElement) {
          smallest = left
        }
      }
      let smallestElement = slots[smallest].deadlineHeapEntry
      if right < heapCount {
        let rightElement = slots[right].deadlineHeapEntry
        if smallestElement >= 0, rightElement >= 0, deadlineBefore(rightElement, smallestElement) {
          smallest = right
        }
      }
      guard smallest != parent else { return }
      swapDeadlineEntries(parent, smallest)
      parent = smallest
    }
  }

  private func latest(of index: Int) -> UInt64 { slots[index].latest }

  private func latestBefore(_ left: Int, _ right: Int) -> Bool {
    latest(of: left) < latest(of: right)
  }

  private mutating func swapLatestEntries(_ left: Int, _ right: Int) {
    let leftElement = slots[left].latestHeapEntry
    let rightElement = slots[right].latestHeapEntry
    slots[left].latestHeapEntry = rightElement
    slots[right].latestHeapEntry = leftElement
    if rightElement >= 0 { slots[rightElement].latestIndex = left }
    if leftElement >= 0 { slots[leftElement].latestIndex = right }
  }

  private mutating func siftLatestUp(_ start: Int) {
    var child = start
    while child > 0 {
      let parent = (child - 1) / 2
      let childElement = slots[child].latestHeapEntry
      let parentElement = slots[parent].latestHeapEntry
      guard childElement >= 0, parentElement >= 0,
        latestBefore(childElement, parentElement)
      else { return }
      swapLatestEntries(child, parent)
      child = parent
    }
  }

  private mutating func siftLatestDown(_ start: Int) {
    var parent = start
    while true {
      let left = parent * 2 + 1
      let right = left + 1
      var smallest = parent
      let parentElement = slots[parent].latestHeapEntry
      if left < heapCount {
        let leftElement = slots[left].latestHeapEntry
        if parentElement >= 0, leftElement >= 0, latestBefore(leftElement, parentElement) {
          smallest = left
        }
      }
      let smallestElement = slots[smallest].latestHeapEntry
      if right < heapCount {
        let rightElement = slots[right].latestHeapEntry
        if smallestElement >= 0, rightElement >= 0, latestBefore(rightElement, smallestElement) {
          smallest = right
        }
      }
      guard smallest != parent else { return }
      swapLatestEntries(parent, smallest)
      parent = smallest
    }
  }

  private mutating func insertDeadline(_ index: Int) {
    precondition(heapCount < slots.count, "timer heap exceeds its fixed object table")
    let position = heapCount
    heapCount += 1
    slots[position].deadlineHeapEntry = index
    slots[index].deadlineIndex = position
    slots[position].latestHeapEntry = index
    slots[index].latestIndex = position
    siftDeadlineUp(position)
    siftLatestUp(position)
  }

  /// Remove one armed timer from both heaps. The two arrays always cover the
  /// same elements: exact deadlines for delivery order and window ends for
  /// coalesced programming.
  private mutating func removeDeadline(_ index: Int) {
    let position = slots[index].deadlineIndex
    let latestPosition = slots[index].latestIndex
    guard position >= 0, position < heapCount,
      latestPosition >= 0, latestPosition < heapCount
    else { return }
    let last = heapCount - 1
    heapCount -= 1
    if position != last {
      let moved = slots[last].deadlineHeapEntry
      slots[position].deadlineHeapEntry = moved
      if moved >= 0 { slots[moved].deadlineIndex = position }
      if moved >= 0, position < heapCount {
        if deadline(of: moved) < deadline(of: index) { siftDeadlineUp(position) }
        else { siftDeadlineDown(position) }
      }
    }
    if latestPosition != last {
      let moved = slots[last].latestHeapEntry
      slots[latestPosition].latestHeapEntry = moved
      if moved >= 0 { slots[moved].latestIndex = latestPosition }
      if moved >= 0, latestPosition < heapCount {
        if latest(of: moved) < latest(of: index) { siftLatestUp(latestPosition) }
        else { siftLatestDown(latestPosition) }
      }
    }
    slots[last].deadlineHeapEntry = -1
    slots[last].latestHeapEntry = -1
    slots[index].deadlineIndex = -1
    slots[index].latestIndex = -1
  }

  /// Earliest closing coalescing window. Timer-wheel programming uses this
  /// instant: every timer whose window ended earlier has already become due,
  /// while all exact-deadline work that can share this wakeup is visible to
  /// fireDue through the parallel exact-deadline heap. With zero slack this is
  /// exactly the earliest armed deadline.
  public var nextDeadline: UInt64? {
    guard heapCount != 0 else { return nil }
    let index = slots[0].latestHeapEntry
    guard index >= 0, slots[index].operation != nil else { return nil }
    return slots[index].latest
  }

  /// Register a freshly minted timer object. False when the table is full.
  public mutating func register(_ object: UInt64) -> Bool {
    guard object != 0, index(of: object) == nil else { return false }
    let i = freeHead
    guard i >= 0 else { return false }
    freeHead = slots[i].freeNext
    slots[i].freeNext = -1
    slots[i].object = object
    linkObject(i, koid: object)
    count += 1
    return true
  }

  /// Clear one registration while preserving bucket metadata and any embedded
  /// heap-array storage owned by the same physical slot. Those indexes are
  /// independent of the object payload occupying the slot.
  private mutating func releaseRegistration(_ i: Int) {
    unlinkObject(i, koid: slots[i].object)
    let heapEntry = slots[i].deadlineHeapEntry
    let latestHeapEntry = slots[i].latestHeapEntry
    slots[i].object = 0
    slots[i].port = 0
    slots[i].operation = nil
    slots[i].next = 0
    slots[i].latest = 0
    slots[i].slack = 0
    slots[i].period = 0
    slots[i].counted = 0
    slots[i].deadlineIndex = -1
    slots[i].latestIndex = -1
    slots[i].fireDeferredNext = -1
    slots[i].deadlineHeapEntry = i < heapCount ? heapEntry : -1
    slots[i].latestHeapEntry = i < heapCount ? latestHeapEntry : -1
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
    removeDeadline(i)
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
    releaseRegistration(i)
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
    slots[i].latest = Self.windowEnd(first, slack: slack)
    slots[i].slack = slack
    slots[i].period = period
    slots[i].counted = 0
    insertDeadline(i)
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
    slots[i].latest = Self.windowEnd(first, slack: slack)
    slots[i].slack = slack
    slots[i].period = period
    slots[i].counted = 0
    insertDeadline(i)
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

  /// Fire due timers in deadline order. One-shot timers complete with
  /// result0 = 1 and result1 = the actual fire instant. Periodic timers
  /// publish one MORE packet per fire with the number of expirations since
  /// the packet the consumer last had a chance to read; while that packet
  /// stays unread the expirations keep counting instead of overwriting it.
  /// Slack bounds the programmed wakeup through nextDeadline; firing at the
  /// exact instant remains conformant when a lower-level clock turn happens
  /// then. Periodic entries whose advanced deadline is still due (only
  /// possible when arithmetic saturates at the end of time) are reinserted
  /// after the turn, so each timer armed at entry is considered at most once.
  public mutating func fireDue<P: SignalPorts & ~Copyable>(_ now: UInt64, ports: inout P) {
    var pending = heapCount
    var deferredHead = -1
    while pending != 0, heapCount != 0 {
      let i = slots[0].deadlineHeapEntry
      guard i >= 0, slots.indices.contains(i), slots[i].object != 0,
        slots[i].operation != nil
      else { preconditionFailure("timer deadline heap and arming state disagree") }
      guard slots[i].next <= now else { break }
      pending -= 1
      removeDeadline(i)
      let port = slots[i].port
      let op = slots[i].operation!
      if slots[i].period == 0 {
        slots[i].operation = nil
        slots[i].counted = 0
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
      slots[i].latest = Self.windowEnd(next, slack: slots[i].slack)
      slots[i].counted = slots[i].counted > .max - expirations ? .max : slots[i].counted + expirations
      var packet = PortPacket()
      packet.result0 = slots[i].counted
      packet.result1 = now
      var wakeCount = 0
      let pulse = ports.withPort(port) { $0.more(op, at: now, packet) }
      var remainsArmed = true
      switch pulse {
      case .committed(let wake): wakeCount = wake
        slots[i].counted = 0
      case .inFlight, nil: break
      case .inactive:
        slots[i].operation = nil
        slots[i].counted = 0
        remainsArmed = false
      }
      if remainsArmed {
        if slots[i].next <= now {
          slots[i].fireDeferredNext = deferredHead
          deferredHead = i
        } else {
          insertDeadline(i)
        }
      }
      if wakeCount > 0 { ports.wake(port: port, count: wakeCount) }
    }
    while deferredHead >= 0 {
      let i = deferredHead
      deferredHead = slots[i].fireDeferredNext
      slots[i].fireDeferredNext = -1
      insertDeadline(i)
    }
  }
}
