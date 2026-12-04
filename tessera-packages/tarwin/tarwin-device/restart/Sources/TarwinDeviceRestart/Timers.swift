/// Exact identity of one replacement-backoff timer. `generation` is global
/// evidence against stale timer delivery: replacing or cancelling a node's
/// timer retires every token previously issued for it.
public struct DriverRestartTimer: Equatable, Hashable, Sendable {
  public let node: UInt64
  public let deadline: UInt64
  public let generation: UInt64

  public init(node: UInt64, deadline: UInt64, generation: UInt64) {
    self.node = node
    self.deadline = deadline
    self.generation = generation
  }
}

private struct RestartTimerHeapEntry: Equatable, Sendable {
  var timer: DriverRestartTimer
  var insertionOrder: UInt64
}

/// Indexed backoff timers for replacement launches.
///
/// The orchestrators deliberately emit declarative effects; this queue is the
/// manager shell's exact timer ownership for them. At most one replacement
/// timer is live for a node. Rescheduling replaces the old token instead of
/// trusting the shell to remember which of two kernel-orchestrator generations
/// is current. Firing is in deadline order and every delivered token is still
/// live at the instant it is delivered.
///
/// Stale heap entries are discarded lazily, but their memory is not history:
/// the queue compacts itself once superseded entries outnumber live work, so
/// years of restart traffic cannot grow the shell with dead timer entries.
public struct DriverRestartTimerQueue: Equatable, Sendable {
  private var heap: [RestartTimerHeapEntry] = []
  private var live: [UInt64: RestartTimerHeapEntry] = [:]
  private var nextGeneration: UInt64 = 0
  private var nextInsertionOrder: UInt64 = 0
  private var supersededEntries = 0

  public init() {}

  public var liveCount: Int { live.count }
  public var isEmpty: Bool { live.isEmpty }

  private static func precedes(
    _ lhs: RestartTimerHeapEntry, _ rhs: RestartTimerHeapEntry
  ) -> Bool {
    if lhs.timer.deadline != rhs.timer.deadline {
      return lhs.timer.deadline < rhs.timer.deadline
    }
    if lhs.insertionOrder != rhs.insertionOrder {
      return lhs.insertionOrder < rhs.insertionOrder
    }
    return lhs.timer.node < rhs.timer.node
  }

  private mutating func siftUp(from index: Int) {
    var child = index
    while child > 0 {
      let parent = (child - 1) / 2
      guard Self.precedes(heap[child], heap[parent]) else { return }
      heap.swapAt(child, parent)
      child = parent
    }
  }

  private mutating func siftDown(from index: Int) {
    var parent = index
    while true {
      let left = parent * 2 + 1
      let right = left + 1
      var smallest = parent
      if left < heap.count, Self.precedes(heap[left], heap[smallest]) {
        smallest = left
      }
      if right < heap.count, Self.precedes(heap[right], heap[smallest]) {
        smallest = right
      }
      guard smallest != parent else { return }
      heap.swapAt(parent, smallest)
      parent = smallest
    }
  }

  private mutating func push(_ entry: RestartTimerHeapEntry) {
    heap.append(entry)
    siftUp(from: heap.count - 1)
  }

  private mutating func popMinimum() -> RestartTimerHeapEntry? {
    guard let first = heap.first else { return nil }
    if heap.count == 1 {
      heap.removeAll(keepingCapacity: true)
      return first
    }
    let last = heap.removeLast()
    heap[0] = last
    siftDown(from: 0)
    return first
  }

  private func liveEntry(_ entry: RestartTimerHeapEntry) -> Bool {
    live[entry.timer.node] == entry
  }

  private mutating func discardStaleMinima() {
    while let minimum = heap.first, !liveEntry(minimum) {
      _ = popMinimum()
      supersededEntries = max(0, supersededEntries - 1)
    }
  }

  private mutating func compactIfNeeded() {
    // The threshold is a memory bound, not part of timer behavior. Keeping a
    // bounded multiple of live work preserves constant-time insertion while
    // preventing repeated one-shot restarts on thousands of removed nodes
    // from accumulating dead heap entries forever.
    guard supersededEntries > 64, supersededEntries > live.count else { return }
    let entries = Array(live.values)
    heap.removeAll(keepingCapacity: true)
    heap.reserveCapacity(entries.count)
    for entry in entries { push(entry) }
    supersededEntries = 0
  }

  private mutating func retireLiveEntry(for node: UInt64) -> RestartTimerHeapEntry? {
    guard let old = live.removeValue(forKey: node) else { return nil }
    supersededEntries += 1
    return old
  }

  private func saturatedDeadline(from now: UInt64, delay: UInt64) -> UInt64 {
    let sum = now.addingReportingOverflow(delay)
    return sum.overflow ? UInt64.max : sum.partialValue
  }

  /// Schedule or replace the replacement timer of `node`. Zero is never a
  /// valid registry node and therefore never a valid timer identity. The
  /// returned token is the only token the shell may deliver for this timer.
  @discardableResult
  public mutating func schedule(
    node: UInt64, afterMilliseconds delay: UInt64, now: UInt64
  ) -> DriverRestartTimer? {
    guard node != 0 else { return nil }
    _ = retireLiveEntry(for: node)
    nextGeneration &+= 1
    if nextGeneration == 0 { nextGeneration = 1 }
    nextInsertionOrder &+= 1
    if nextInsertionOrder == 0 { nextInsertionOrder = 1 }
    let timer = DriverRestartTimer(
      node: node, deadline: saturatedDeadline(from: now, delay: delay),
      generation: nextGeneration)
    let entry = RestartTimerHeapEntry(timer: timer, insertionOrder: nextInsertionOrder)
    live[node] = entry
    push(entry)
    compactIfNeeded()
    return timer
  }

  /// Schedule the exact absolute deadline. This is used when the shell
  /// recovers timer state after a management interruption; new effects use
  /// `schedule(node:afterMilliseconds:now:)`.
  @discardableResult
  public mutating func schedule(
    node: UInt64, deadline: UInt64
  ) -> DriverRestartTimer? {
    guard node != 0 else { return nil }
    _ = retireLiveEntry(for: node)
    nextGeneration &+= 1
    if nextGeneration == 0 { nextGeneration = 1 }
    nextInsertionOrder &+= 1
    if nextInsertionOrder == 0 { nextInsertionOrder = 1 }
    let timer = DriverRestartTimer(
      node: node, deadline: deadline, generation: nextGeneration)
    let entry = RestartTimerHeapEntry(timer: timer, insertionOrder: nextInsertionOrder)
    live[node] = entry
    push(entry)
    compactIfNeeded()
    return timer
  }

  /// Cancel whichever timer is live for `node`. Returns true when one was
  /// live. Cancellation is identity-independent inside the node because a
  /// node can have only one replacement machine and therefore only one legal
  /// timer at once.
  @discardableResult
  public mutating func cancel(node: UInt64) -> Bool {
    guard retireLiveEntry(for: node) != nil else { return false }
    compactIfNeeded()
    return true
  }

  /// Cancel exactly this token. A token of a superseded generation cannot
  /// cancel its replacement.
  @discardableResult
  public mutating func cancel(_ timer: DriverRestartTimer) -> Bool {
    guard let entry = live[timer.node], entry.timer == timer else { return false }
    return cancel(node: timer.node)
  }

  /// The live token for `node`, if any. The shell can compare a timer-source
  /// delivery with this token before feeding `restartTimerFired` to the
  /// restart center; exact comparison is the stale-event rule.
  public func timer(for node: UInt64) -> DriverRestartTimer? {
    live[node]?.timer
  }

  /// The earliest live deadline. Stale minima are discarded as a side effect;
  /// this mutating shape is deliberate so the query never scans the heap.
  public mutating func nextDeadline() -> UInt64? {
    discardStaleMinima()
    return heap.first?.timer.deadline
  }

  /// Pop every live timer whose deadline has been reached, in deadline order.
  /// Equal deadlines are delivered in insertion order, making a batch of
  /// simultaneous failures deterministic without giving node identity any
  /// semantic priority. `limit` bounds work in one manager tick; timers after
  /// the limit remain live for the next tick.
  public mutating func fireDue(at now: UInt64, limit: Int = Int.max) -> [DriverRestartTimer] {
    guard limit > 0 else { return [] }
    discardStaleMinima()
    var fired: [DriverRestartTimer] = []
    while fired.count < limit, let minimum = heap.first, minimum.timer.deadline <= now {
      guard let entry = popMinimum() else { break }
      guard liveEntry(entry) else {
        supersededEntries = max(0, supersededEntries - 1)
        continue
      }
      live.removeValue(forKey: entry.timer.node)
      fired.append(entry.timer)
      discardStaleMinima()
    }
    compactIfNeeded()
    return fired
  }
}

/// Timers changed by one ordered batch of restart effects. `scheduled` values
/// are the tokens the shell must arm in its timer source; `cancelledNodes`
/// are timer-source identities it may drop. Cancellation of a replacement is
/// implicit when the orchestrator emits its start effect: once launch has
/// begun, the backoff timer that produced it must never fire again.
public struct DriverRestartTimerUpdate: Equatable, Sendable {
  public var scheduled: [DriverRestartTimer] = []
  public var cancelledNodes: [UInt64] = []

  public init() {}
}

extension DriverRestartTimerQueue {
  /// Apply the timer-relevant part of one ordered effect batch. Containment,
  /// process and state-zeroing effects are deliberately not interpreted here;
  /// they belong to their own shell capability executors.
  public mutating func applyRestartEffects(
    _ effects: [DriverRestartEffect], at now: UInt64
  ) -> DriverRestartTimerUpdate {
    var update = DriverRestartTimerUpdate()
    for effect in effects {
      switch effect {
      case .scheduleReplacement(let node, let delay):
        if let timer = schedule(node: node, afterMilliseconds: delay, now: now) {
          update.scheduled.append(timer)
        }
      case .startReplacement(let request):
        if cancel(node: request.node) { update.cancelledNodes.append(request.node) }
      case .markFailed(let node, _):
        if cancel(node: node) { update.cancelledNodes.append(node) }
      default:
        break
      }
    }
    return update
  }
}
