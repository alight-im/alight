public enum JobThreadLocation: UInt8, Equatable, Sendable {
  case outsideKernel
  case insideKernel
  case stoppedAtUserReturn
  /// The job's terminal standing condemned the thread at the same user-return
  /// boundary. Unlike a freeze stop this location has no thaw release path;
  /// only direct kill or process termination may consume it as a safe point.
  case stoppedAtTerminalUserReturn
}

public struct JobFreezeSlot {
  fileprivate var thread: UInt64 = 0
  fileprivate var job: UInt64 = 0
  fileprivate var location: JobThreadLocation = .outsideKernel
  // Intrusive thread-id treap, free-chain, stopped-job treap and per-job
  // stopped-user-return links. Freeing or stopping a thread must never make
  // later lookups or thaws scan caller-pinned empty capacity or unrelated jobs.
  fileprivate var indexLeft = -1
  fileprivate var indexRight = -1
  fileprivate var indexParent = -1
  fileprivate var indexPriority: UInt64 = 0
  fileprivate var nextFree = -1
  fileprivate var jobIndexLeft = -1
  fileprivate var jobIndexRight = -1
  fileprivate var jobIndexParent = -1
  fileprivate var jobIndexPriority: UInt64 = 0
  fileprivate var jobIndexRepresentative = false
  fileprivate var stoppedPrevious = -1
  fileprivate var stoppedNext = -1

  public init() {}
}

public enum UserReturnResult: Equatable, Sendable {
  case invalid
  case resumed
  case stoppedByFreeze
  /// Terminal job standing won before the user-state restore. This is a
  /// permanent stop, not a freeze stop that a later thaw may release.
  case stoppedByTermination
  case stopNotificationFailed
}

/// Exact thaw outcome. `complete` means every stop whose whole ancestry
/// thawed was released. `pending` means at least one such stop remains in the
/// fail-closed state because scheduler release refused it; repeating thaw is
/// the retry path, even though the job word itself is already thawed.
public enum JobThawResult: Equatable, Sendable {
  case complete(released: Int)
  case pending(released: Int, unreleased: Int)
}

/// Per-thread realization of Job.freeze's stop-at-user-return rule and the
/// terminal job gate. The scheduler must never select either stopped location;
/// thaw releases exactly the freeze-stopped threads whose whole job ancestry
/// is no longer frozen, and never releases a terminal stop.
public struct JobFreezeController: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<JobFreezeSlot>
  private var freeHead = -1
  private var indexRoot = -1
  private var jobIndexRoot = -1

  @unsafe public init(storage: UnsafeMutableBufferPointer<JobFreezeSlot>) {
    slots = storage
    for i in slots.indices {
      slots[i] = JobFreezeSlot()
      slots[i].nextFree = i + 1 == slots.count ? -1 : i + 1
    }
    freeHead = slots.isEmpty ? -1 : 0
  }

  private func index(of thread: UInt64) -> Int? {
    guard thread != 0 else { return nil }
    var current = indexRoot
    while current != -1 {
      if slots[current].thread == thread { return current }
      current = thread < slots[current].thread ? slots[current].indexLeft : slots[current].indexRight
    }
    return nil
  }

  private static func indexPriority(_ thread: UInt64) -> UInt64 {
    var h = thread &* 0x9E37_79B9_7F4A_7C15
    h = (h ^ (h >> 30)) &* 0xBF58_476D_1CE4_E5B9
    h = (h ^ (h >> 27)) &* 0x94D0_49BB_1331_11EB
    return h ^ (h >> 31)
  }

  private mutating func rotateUp(_ slot: Int) {
    let parent = slots[slot].indexParent
    guard parent != -1 else {
      indexRoot = slot
      return
    }
    let grandparent = slots[parent].indexParent
    if slots[parent].indexLeft == slot {
      let middle = slots[slot].indexRight
      slots[slot].indexRight = parent
      slots[parent].indexLeft = middle
      if middle != -1 { slots[middle].indexParent = parent }
    } else {
      let middle = slots[slot].indexLeft
      slots[slot].indexLeft = parent
      slots[parent].indexRight = middle
      if middle != -1 { slots[middle].indexParent = parent }
    }
    slots[parent].indexParent = slot
    slots[slot].indexParent = grandparent
    if grandparent == -1 {
      indexRoot = slot
    } else if slots[grandparent].indexLeft == parent {
      slots[grandparent].indexLeft = slot
    } else {
      slots[grandparent].indexRight = slot
    }
  }

  private mutating func insertIndex(_ slot: Int, thread: UInt64) {
    slots[slot].indexPriority = Self.indexPriority(thread)
    var parent = -1
    var current = indexRoot
    while current != -1 {
      parent = current
      current = thread < slots[current].thread ? slots[current].indexLeft : slots[current].indexRight
    }
    slots[slot].indexParent = parent
    if parent == -1 {
      indexRoot = slot
    } else if thread < slots[parent].thread {
      slots[parent].indexLeft = slot
    } else {
      slots[parent].indexRight = slot
    }
    while slots[slot].indexParent != -1,
      slots[slot].indexPriority > slots[slots[slot].indexParent].indexPriority
    {
      rotateUp(slot)
    }
  }

  private mutating func removeIndex(_ slot: Int) {
    while slots[slot].indexLeft != -1 || slots[slot].indexRight != -1 {
      let left = slots[slot].indexLeft
      let right = slots[slot].indexRight
      let child: Int
      if left == -1 {
        child = right
      } else if right == -1
        || slots[left].indexPriority >= slots[right].indexPriority
      {
        child = left
      } else {
        child = right
      }
      rotateUp(child)
    }
    let parent = slots[slot].indexParent
    if parent == -1 {
      if indexRoot == slot { indexRoot = -1 }
    } else if slots[parent].indexLeft == slot {
      slots[parent].indexLeft = -1
    } else {
      slots[parent].indexRight = -1
    }
    slots[slot].indexLeft = -1
    slots[slot].indexRight = -1
    slots[slot].indexParent = -1
    slots[slot].indexPriority = 0
  }

  private mutating func takeFreeSlot() -> Int? {
    let slot = freeHead
    guard slot != -1 else { return nil }
    freeHead = slots[slot].nextFree
    slots[slot].nextFree = -1
    return slot
  }

  private mutating func retireSlot(_ slot: Int) {
    slots[slot] = JobFreezeSlot()
    slots[slot].nextFree = freeHead
    freeHead = slot
  }

  private func jobIndex(of job: UInt64) -> Int? {
    var current = jobIndexRoot
    while current != -1 {
      if slots[current].job == job { return current }
      current = job < slots[current].job ? slots[current].jobIndexLeft : slots[current].jobIndexRight
    }
    return nil
  }

  private mutating func rotateJobUp(_ slot: Int) {
    let parent = slots[slot].jobIndexParent
    guard parent != -1 else {
      jobIndexRoot = slot
      return
    }
    let grandparent = slots[parent].jobIndexParent
    if slots[parent].jobIndexLeft == slot {
      let middle = slots[slot].jobIndexRight
      slots[slot].jobIndexRight = parent
      slots[parent].jobIndexLeft = middle
      if middle != -1 { slots[middle].jobIndexParent = parent }
    } else {
      let middle = slots[slot].jobIndexLeft
      slots[slot].jobIndexLeft = parent
      slots[parent].jobIndexRight = middle
      if middle != -1 { slots[middle].jobIndexParent = parent }
    }
    slots[parent].jobIndexParent = slot
    slots[slot].jobIndexParent = grandparent
    if grandparent == -1 {
      jobIndexRoot = slot
    } else if slots[grandparent].jobIndexLeft == parent {
      slots[grandparent].jobIndexLeft = slot
    } else {
      slots[grandparent].jobIndexRight = slot
    }
  }

  private mutating func insertJobIndex(_ slot: Int, job: UInt64) {
    slots[slot].jobIndexPriority = Self.indexPriority(job)
    var parent = -1
    var current = jobIndexRoot
    while current != -1 {
      parent = current
      current = job < slots[current].job ? slots[current].jobIndexLeft : slots[current].jobIndexRight
    }
    slots[slot].jobIndexParent = parent
    if parent == -1 {
      jobIndexRoot = slot
    } else if job < slots[parent].job {
      slots[parent].jobIndexLeft = slot
    } else {
      slots[parent].jobIndexRight = slot
    }
    while slots[slot].jobIndexParent != -1,
      slots[slot].jobIndexPriority > slots[slots[slot].jobIndexParent].jobIndexPriority
    {
      rotateJobUp(slot)
    }
  }

  private mutating func removeJobIndex(_ slot: Int) {
    while slots[slot].jobIndexLeft != -1 || slots[slot].jobIndexRight != -1 {
      let left = slots[slot].jobIndexLeft
      let right = slots[slot].jobIndexRight
      let child: Int
      if left == -1 {
        child = right
      } else if right == -1
        || slots[left].jobIndexPriority >= slots[right].jobIndexPriority
      {
        child = left
      } else {
        child = right
      }
      rotateJobUp(child)
    }
    let parent = slots[slot].jobIndexParent
    if parent == -1 {
      if jobIndexRoot == slot { jobIndexRoot = -1 }
    } else if slots[parent].jobIndexLeft == slot {
      slots[parent].jobIndexLeft = -1
    } else {
      slots[parent].jobIndexRight = -1
    }
    slots[slot].jobIndexLeft = -1
    slots[slot].jobIndexRight = -1
    slots[slot].jobIndexParent = -1
    slots[slot].jobIndexPriority = 0
  }

  /// Link one newly stopped thread into the chain for its exact job. The
  /// first stopped thread in a job also represents that job in the stopped-job
  /// treap; later stops join the representative's chain without occupying a
  /// second index node.
  private mutating func linkStopped(_ slot: Int) {
    let job = slots[slot].job
    if let representative = jobIndex(of: job) {
      let next = slots[representative].stoppedNext
      slots[slot].stoppedPrevious = representative
      slots[slot].stoppedNext = next
      if next != -1 { slots[next].stoppedPrevious = slot }
      slots[representative].stoppedNext = slot
    } else {
      slots[slot].jobIndexRepresentative = true
      insertJobIndex(slot, job: job)
    }
  }

  private mutating func unlinkStopped(_ slot: Int) {
    let previous = slots[slot].stoppedPrevious
    let next = slots[slot].stoppedNext
    if slots[slot].jobIndexRepresentative {
      removeJobIndex(slot)
      slots[slot].jobIndexRepresentative = false
      if next != -1 {
        slots[next].stoppedPrevious = -1
        slots[next].jobIndexRepresentative = true
        insertJobIndex(next, job: slots[next].job)
      }
    } else {
      if previous != -1 { slots[previous].stoppedNext = next }
      if next != -1 { slots[next].stoppedPrevious = previous }
    }
    slots[slot].stoppedPrevious = -1
    slots[slot].stoppedNext = -1
  }

  public func location(of thread: UInt64) -> JobThreadLocation? {
    guard let i = index(of: thread) else { return nil }
    return slots[i].location
  }

  /// Whether the exact thread identifier already has freeze ownership. This
  /// is an index lookup, not a scan, and is part of composition admission
  /// validation because execution-thread identifiers are kernel-global.
  public func containsThread(_ thread: UInt64) -> Bool {
    index(of: thread) != nil
  }

  /// Whether one more fixed registration can be admitted without touching
  /// the free chain. Compositions use this before execution-state mutation so
  /// ordinary capacity exhaustion is a pre-mutation refusal.
  public var hasFreeSlot: Bool { freeHead != -1 }

  /// New threads start outside the kernel. Their first entry is also gated
  /// by returnToUser, so freezing a job before Thread.start confers no way
  /// for the thread to reach user space.
  public mutating func addThread(_ thread: UInt64, to job: UInt64, in table: borrowing JobTable) -> Bool {
    guard thread != 0, table.contains(job), index(of: thread) == nil,
      let slot = takeFreeSlot()
    else { return false }
    slots[slot].thread = thread
    slots[slot].job = job
    slots[slot].location = .outsideKernel
    insertIndex(slot, thread: thread)
    return true
  }

  public mutating func removeThread(_ thread: UInt64) -> Bool {
    guard let slot = index(of: thread) else { return false }
    if slots[slot].location == .stoppedAtUserReturn { unlinkStopped(slot) }
    // Terminal stops are deliberately outside the thaw index: no later thaw
    // may enumerate and release them. They still retire through this same
    // exact thread-ownership removal.
    removeIndex(slot)
    retireSlot(slot)
    return true
  }

  @discardableResult
  public mutating func freeze(_ job: UInt64, in table: inout JobTable) -> Bool {
    table.freeze(job)
  }

  /// Release thawed stops through the scheduler before clearing controller
  /// visibility. A failed release leaves that thread stopped and is reported
  /// as retryable work rather than being indistinguishable from an empty thaw.
  /// Repeating thaw remains valid after the job word has already cleared.
  /// Only threads committed to the user-return stop participate; threads that
  /// merely belong to the job were never candidates for release.
  public mutating func thaw(
    _ job: UInt64, in table: inout JobTable, releaseStop: (UInt64) -> Bool
  ) -> JobThawResult? {
    guard table.thaw(job) else { return nil }
    var released = 0, unreleased = 0
    _ = table.forEachJobInSubtree(job) { descendant in
      guard let representative = jobIndex(of: descendant) else { return }
      var slot = representative
      while slot != -1 {
        let next = slots[slot].stoppedNext
        if slots[slot].thread != 0, slots[slot].location == .stoppedAtUserReturn,
          !table.isFrozen(descendant)
        {
          if releaseStop(slots[slot].thread) {
            unlinkStopped(slot)
            slots[slot].location = .outsideKernel
            released += 1
          } else {
            unreleased += 1
          }
        }
        slot = next
      }
    }
    return unreleased == 0 ? .complete(released: released) : .pending(
      released: released, unreleased: unreleased)
  }

  public mutating func enterKernel(_ thread: UInt64, in table: borrowing JobTable) -> Bool {
    guard let i = index(of: thread), table.contains(slots[i].job),
      slots[i].location == .outsideKernel
    else { return false }
    slots[i].location = .insideKernel
    return true
  }

  /// The architecture performs this immediately before restoring user state.
  /// Terminal job standing takes precedence because it is irreversible; a
  /// frozen thread is otherwise left in the kernel-controlled stopped state.
  /// In neither case does the thread execute one more user instruction or
  /// remain selectable for CPU.
  @discardableResult
  public mutating func returnToUser(_ thread: UInt64, in table: borrowing JobTable) -> UserReturnResult {
    guard let i = index(of: thread), table.contains(slots[i].job),
      slots[i].location != .stoppedAtUserReturn,
      slots[i].location != .stoppedAtTerminalUserReturn
    else { return .invalid }
    if table.isTerminal(slots[i].job) {
      slots[i].location = .stoppedAtTerminalUserReturn
      return .stoppedByTermination
    }
    if table.isFrozen(slots[i].job) {
      slots[i].location = .stoppedAtUserReturn
      linkStopped(i)
      return .stoppedByFreeze
    }
    slots[i].location = .outsideKernel
    return .resumed
  }

  /// Commit the same user-return stop and then install the scheduler veto.
  /// Notification failure leaves the committed controller state intact; the
  /// caller retries through notifyUserReturnStop rather than letting the
  /// thread execute or discarding the stop record.
  @discardableResult
  public mutating func returnToUser(
    _ thread: UInt64, in table: borrowing JobTable, installStop: (UInt64) -> Bool
  ) -> UserReturnResult {
    let result = returnToUser(thread, in: table)
    guard result == .stoppedByFreeze || result == .stoppedByTermination else { return result }
    return installStop(thread) ? result : .stopNotificationFailed
  }

  /// Retry scheduler-veto installation for a thread already committed to the
  /// user-return stop. Success is idempotent at this boundary because the
  /// scheduler bit itself is idempotent visibility state.
  @discardableResult
  public mutating func notifyUserReturnStop(
    _ thread: UInt64, installStop: (UInt64) -> Bool
  ) -> Bool {
    guard let i = index(of: thread),
      slots[i].location == .stoppedAtUserReturn
        || slots[i].location == .stoppedAtTerminalUserReturn
    else {
      return false
    }
    return installStop(thread)
  }
}
