import TarwinSched
import TarwinSync
import TarwinWaitDonation

extension LockClass {
  /// The fence donation table's gate: a leaf, taken inside the wait
  /// donation graph's lock and never around it. Classes 32 to 39 of the
  /// image's class space are the GPU packages'.
  public static var fenceDonation: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(32) }
  }
}

/// The table's record of one fence whose waiters lend something.
public struct FenceDonationEntry {
  fileprivate var koid: UInt64 = 0
  fileprivate var group = -1
  fileprivate var lent: UInt8 = 0
  // The chain of its bucket, or of the free list.
  fileprivate var next = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The table's record of one device group: how many of its fences lend each
/// class, and the threads its driver registered for completion handling.
public struct FenceDonationGroup {
  fileprivate var group: UInt64 = 0
  fileprivate var live = false
  // Fences lending the class of each index; index 0 is unused.
  fileprivate var lending = InlineArray<6, UInt32>(repeating: 0)
  fileprivate var fences = 0
  fileprivate var floor: UInt8 = 0
  fileprivate var workerHead = -1
  fileprivate var workers = 0
  fileprivate var next = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The table's record of one completion handling thread.
public struct FenceDonationWorker {
  fileprivate var thread: UInt64 = 0
  fileprivate var group = -1
  // Its group's list.
  fileprivate var before = -1, after = -1
  // The chain of its bucket, or of the free list.
  fileprivate var next = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The table and its gate, in a cell the caller pins. `FenceDonation` fills
/// it; nothing else reads it.
public struct FenceDonationState: ~Copyable {
  fileprivate let gate = KernelSpinLock(class: .fenceDonation)
  fileprivate var freeEntry = -1, freeGroup = -1, freeWorker = -1
  fileprivate var dropped: UInt64 = 0
}

/// What became of a completion thread's registration.
public enum FenceWorkerOutcome: Equatable, Sendable {
  /// The thread handles completions of the group, now or already.
  case registered
  /// The thread is registered for another group.
  case elsewhere
  /// The group has `FenceDonation.workersPerGroup` threads, or the table
  /// has no free record.
  case full
}

/// Fence waits lend the waiter's class to the driver's completion handling
/// threads (Tarwin §22.4).
///
/// The fence pool reports, for each fence, the highest class among its
/// remaining waiters (`FenceCallMachine.donate`). A fence belongs to the
/// device group of the slot its driver made it under, and a driver registers
/// the threads that handle its device's completions for that group. Such a
/// thread runs at least at the highest class any fence of its group lends:
/// its floor. The floor enters the kernel's one wait-donation graph as the
/// class the thread runs at by itself (`lending(_:)`), so a completion
/// thread that waits for a lock lends the floor on to the lock's holder.
///
/// Cost: a change to one fence is constant work unless it moves its group's
/// floor, and then one graph update for each of that group's registered
/// threads, at most `workersPerGroup`. Nothing walks other fences, groups
/// or threads; the three indexes are hashed chains.
@safe
public struct FenceDonation: @unchecked Sendable {
  /// The most completion threads one group registers.
  public static var workersPerGroup: Int {
    @_semantics("tarwin.context.any") get { 8 }
  }

  private let state: UnsafeMutablePointer<FenceDonationState>
  private let entries: UnsafeMutableBufferPointer<FenceDonationEntry>
  private let groups: UnsafeMutableBufferPointer<FenceDonationGroup>
  private let workers: UnsafeMutableBufferPointer<FenceDonationWorker>
  private let entryIndex: UnsafeMutableBufferPointer<Int>
  private let groupIndex: UnsafeMutableBufferPointer<Int>
  private let workerIndex: UnsafeMutableBufferPointer<Int>

  /// `entries` holds one record per fence that can have a waiter at one
  /// time (the smaller of the fence pool and the thread count), `groups`
  /// one per device group that can hold fences or threads, `workers` one
  /// per registered thread; each index has a power-of-two count. Nil when
  /// a buffer is empty or an index is not a power of two, so a kernel never
  /// runs with donation silently off.
  // Invariant: The caller's promise, taken once: `state` is uninitialized
  // storage for one value, the six buffers are initialized, none aliases
  // another, all are pinned and outlive this value, and all are reached
  // only through it and its copies. `state` is initialized here before
  // anything reads it.
  @_semantics("tarwin.context.any")
  public init?(
    state: UnsafeMutablePointer<FenceDonationState>,
    entries: UnsafeMutableBufferPointer<FenceDonationEntry>,
    groups: UnsafeMutableBufferPointer<FenceDonationGroup>,
    workers: UnsafeMutableBufferPointer<FenceDonationWorker>,
    entryIndex: UnsafeMutableBufferPointer<Int>,
    groupIndex: UnsafeMutableBufferPointer<Int>,
    workerIndex: UnsafeMutableBufferPointer<Int>
  ) {
    guard !entries.isEmpty, !groups.isEmpty, !workers.isEmpty,
      !entryIndex.isEmpty, !groupIndex.isEmpty, !workerIndex.isEmpty,
      entryIndex.count & (entryIndex.count - 1) == 0,
      groupIndex.count & (groupIndex.count - 1) == 0,
      workerIndex.count & (workerIndex.count - 1) == 0
    else { return nil }
    unsafe state.initialize(to: FenceDonationState())
    unsafe self.state = state
    unsafe self.entries = entries
    unsafe self.groups = groups
    unsafe self.workers = workers
    unsafe self.entryIndex = entryIndex
    unsafe self.groupIndex = groupIndex
    unsafe self.workerIndex = workerIndex
    for i in entryIndex.indices { unsafe entryIndex[i] = -1 }
    for i in groupIndex.indices { unsafe groupIndex[i] = -1 }
    for i in workerIndex.indices { unsafe workerIndex[i] = -1 }
    for i in entries.indices {
      unsafe entries[i] = FenceDonationEntry()
      unsafe entries[i].next = i + 1 < entries.count ? i + 1 : -1
    }
    for i in groups.indices {
      unsafe groups[i] = FenceDonationGroup()
      unsafe groups[i].next = i + 1 < groups.count ? i + 1 : -1
    }
    for i in workers.indices {
      unsafe workers[i] = FenceDonationWorker()
      unsafe workers[i].next = i + 1 < workers.count ? i + 1 : -1
    }
    unsafe state.pointee.freeEntry = 0
    unsafe state.pointee.freeGroup = 0
    unsafe state.pointee.freeWorker = 0
  }

  /// Donations the table could not record because it had no free record: a
  /// correctly sized table never counts one.
  // Invariant: `state` is the cell the initializer filled.
  public var dropped: UInt64 {
    @_semantics("tarwin.context.any") get {
      unsafe state.pointee.gate.lock()
      defer { unsafe state.pointee.gate.unlock() }
      return unsafe state.pointee.dropped
    }
  }

  @_semantics("tarwin.context.any")
  private static func bucket(_ key: UInt64, _ count: Int) -> Int {
    Int(truncatingIfNeeded: (key &* 0x9e37_79b9_7f4a_7c15) >> 32) & (count - 1)
  }

  /// The class a fence priority lends: the waiter's scheduling class, at
  /// most the interactive class (a deadline reservation is not lent through
  /// a wait; decision EX-150), and nothing for an idle or absent waiter.
  @_semantics("tarwin.context.any")
  private static func lentClass(_ priority: UInt32) -> UInt8 {
    if priority < UInt32(SchedClass.background) { return 0 }
    if priority > UInt32(SchedClass.interactive) { return SchedClass.interactive }
    return UInt8(truncatingIfNeeded: priority)
  }

  // The four below run under the gate.
  // Invariant: Every bucket head and chain link is -1 or an index this type
  // stored into the buffer it is used with; a bucket number is masked by
  // that index's power-of-two count.

  @_semantics("tarwin.context.any")
  // Invariant: Called under the gate; bucket heads and chain links are
  // indices of their fixed tables or -1.
  private func findGroup(_ group: UInt64) -> Int {
    var at = unsafe groupIndex[Self.bucket(group, groupIndex.count)]
    while at != -1, unsafe groups[at].group != group { at = unsafe groups[at].next }
    return at
  }

  @_semantics("tarwin.context.any")
  // Invariant: Called under the gate; the free-list head is a record of
  // the fixed group table or -1.
  private func makeGroup(_ group: UInt64) -> Int {
    let at = unsafe state.pointee.freeGroup
    guard at != -1 else { return -1 }
    unsafe state.pointee.freeGroup = groups[at].next
    let b = unsafe Self.bucket(group, groupIndex.count)
    unsafe groups[at] = FenceDonationGroup()
    unsafe groups[at].group = group
    unsafe groups[at].live = true
    unsafe groups[at].next = groupIndex[b]
    unsafe groupIndex[b] = at
    return at
  }

  /// Free the group's record once it holds neither a fence nor a thread.
  @_semantics("tarwin.context.any")
  // Invariant: Called under the gate with `at` a live group index; every
  // chain link is an index of the fixed group table or -1.
  private func settleGroup(_ at: Int) {
    guard unsafe groups[at].fences == 0, unsafe groups[at].workers == 0 else { return }
    let b = unsafe Self.bucket(groups[at].group, groupIndex.count)
    var link = unsafe groupIndex[b]
    if link == at {
      unsafe groupIndex[b] = groups[at].next
    } else {
      while link != -1 {
        let next = unsafe groups[link].next
        if next == at {
          unsafe groups[link].next = groups[at].next
          break
        }
        link = next
      }
    }
    unsafe groups[at].live = false
    unsafe groups[at].next = state.pointee.freeGroup
    unsafe state.pointee.freeGroup = at
  }

  /// Recompute the group's floor. True when it moved.
  @_semantics("tarwin.context.any")
  // Invariant: Called under the gate with `at` a live group index.
  private func refloor(_ at: Int) -> Bool {
    var floor = UInt8(0)
    var c = Int(SchedClass.interactive)
    while c >= Int(SchedClass.background) {
      if unsafe groups[at].lending[c] != 0 {
        floor = UInt8(truncatingIfNeeded: c)
        break
      }
      c -= 1
    }
    if unsafe groups[at].floor == floor { return false }
    unsafe groups[at].floor = floor
    return true
  }

  /// The threads of the group, copied so the caller can leave the gate.
  @_semantics("tarwin.context.any")
  // Invariant: Called under the gate with `at` a live group index; worker
  // chain links are indices of the fixed worker table or -1.
  private func threads(of at: Int, into list: inout InlineArray<8, UInt64>) -> Int {
    var count = 0
    var w = unsafe groups[at].workerHead
    while w != -1, count < Self.workersPerGroup {
      list[count] = unsafe workers[w].thread
      count += 1
      w = unsafe workers[w].after
    }
    return count
  }

  /// The floor of `thread`: the highest class a fence of the group it
  /// handles completions for lends, zero when none does or the thread is
  /// not registered.
  // Invariant: `state` is the cell the initializer filled; the table is
  // read between `lock` and `unlock` of its gate. Chain links as above.
  @_semantics("tarwin.context.any")
  public func floor(of thread: UInt64) -> UInt8 {
    unsafe state.pointee.gate.lock()
    defer { unsafe state.pointee.gate.unlock() }
    var at = unsafe workerIndex[Self.bucket(thread, workerIndex.count)]
    while at != -1, unsafe workers[at].thread != thread { at = unsafe workers[at].next }
    guard at != -1 else { return 0 }
    return unsafe groups[workers[at].group].floor
  }

  /// The kernel's scheduler as the wait-donation graph must see it: every
  /// call of `WaitDonation` in a kernel that has fences takes this value in
  /// place of the scheduler itself, so a lock handover never drops what a
  /// fence lends.
  @_semantics("tarwin.context.any")
  public func lending<S: DonationScheduler>(_ scheduler: S) -> FenceLending<S> {
    FenceLending(table: self, scheduler: scheduler)
  }

  // Tell the graph that the class each of `list` runs at by itself moved.
  @_semantics("tarwin.context.any")
  private func settle<S: DonationScheduler>(
    _ list: InlineArray<8, UInt64>, _ count: Int, graph: borrowing WaitDonation, scheduler: S
  ) {
    let lender = lending(scheduler)
    var i = 0
    while i < count {
      graph.classChanged(of: list[i], scheduler: lender)
      i += 1
    }
  }

  /// The highest class among the remaining waiters of the fence `koid`,
  /// made under a lease of `group`, is now `priority`; zero when none
  /// remain (`FenceCallMachine.donate`). `group` is read only for a fence
  /// the table does not hold yet. Runs under the fence's lock with
  /// interrupts off; it takes the gate and then, with the gate released,
  /// the graph's lock once per registered thread of the group when the
  /// group's floor moved. `thread` identifiers and `scheduler` are those
  /// the kernel gives `WaitDonation`.
  // Invariant: `state` is the cell the initializer filled; the table is
  // changed between `lock` and `unlock` of its gate. Chain links as above.
  @_semantics("tarwin.context.any")
  public func donate<S: DonationScheduler>(
    fence koid: UInt64, group: UInt64, priority: UInt32, graph: borrowing WaitDonation,
    scheduler: S
  ) {
    let lent = Self.lentClass(priority)
    var list = InlineArray<8, UInt64>(repeating: 0)
    var count = 0
    unsafe state.pointee.gate.lock()
    let b = unsafe Self.bucket(koid, entryIndex.count)
    var before = -1
    var at = unsafe entryIndex[b]
    while at != -1, unsafe entries[at].koid != koid {
      before = at
      at = unsafe entries[at].next
    }
    var g = -1
    if at == -1 {
      // A fence with no record lends nothing; there is nothing to lower.
      guard lent != 0 else {
        unsafe state.pointee.gate.unlock()
        return
      }
      g = findGroup(group)
      let made = g == -1
      if made { g = makeGroup(group) }
      at = unsafe state.pointee.freeEntry
      guard g != -1, at != -1 else {
        if made, g != -1 { settleGroup(g) }
        unsafe state.pointee.dropped &+= 1
        unsafe state.pointee.gate.unlock()
        return
      }
      unsafe state.pointee.freeEntry = entries[at].next
      unsafe entries[at].koid = koid
      unsafe entries[at].group = g
      unsafe entries[at].lent = lent
      unsafe entries[at].next = entryIndex[b]
      unsafe entryIndex[b] = at
      unsafe groups[g].fences += 1
      unsafe groups[g].lending[Int(lent)] &+= 1
    } else {
      g = unsafe entries[at].group
      let old = unsafe entries[at].lent
      if old == lent {
        unsafe state.pointee.gate.unlock()
        return
      }
      unsafe groups[g].lending[Int(old)] &-= 1
      if lent != 0 {
        unsafe entries[at].lent = lent
        unsafe groups[g].lending[Int(lent)] &+= 1
      } else {
        if before == -1 {
          unsafe entryIndex[b] = entries[at].next
        } else {
          unsafe entries[before].next = entries[at].next
        }
        unsafe entries[at] = FenceDonationEntry()
        unsafe entries[at].next = state.pointee.freeEntry
        unsafe state.pointee.freeEntry = at
        unsafe groups[g].fences -= 1
      }
    }
    if refloor(g) { count = threads(of: g, into: &list) }
    settleGroup(g)
    unsafe state.pointee.gate.unlock()
    settle(list, count, graph: graph, scheduler: scheduler)
  }

  /// `thread` handles completions of the device group `group`: it runs at
  /// least at what the group's fences lend from now until it is removed.
  /// The caller has checked that the thread belongs to the driver holding
  /// the group's slot (`KernelGpuFenceContext.setCompletionThread`).
  // Invariant: As for `donate`.
  @_semantics("tarwin.context.any")
  public func addWorker<S: DonationScheduler>(
    thread: UInt64, group: UInt64, graph: borrowing WaitDonation, scheduler: S
  ) -> FenceWorkerOutcome {
    guard thread != 0 else { return .full }
    unsafe state.pointee.gate.lock()
    let b = unsafe Self.bucket(thread, workerIndex.count)
    var at = unsafe workerIndex[b]
    while at != -1, unsafe workers[at].thread != thread { at = unsafe workers[at].next }
    if at != -1 {
      let same = unsafe groups[workers[at].group].group == group
      unsafe state.pointee.gate.unlock()
      return same ? .registered : .elsewhere
    }
    var g = findGroup(group)
    let made = g == -1
    if made { g = makeGroup(group) }
    at = unsafe state.pointee.freeWorker
    guard g != -1, at != -1, unsafe groups[g].workers < Self.workersPerGroup else {
      if made, g != -1 { settleGroup(g) }
      unsafe state.pointee.gate.unlock()
      return .full
    }
    unsafe state.pointee.freeWorker = workers[at].next
    let head = unsafe groups[g].workerHead
    unsafe workers[at].thread = thread
    unsafe workers[at].group = g
    unsafe workers[at].before = -1
    unsafe workers[at].after = head
    if head != -1 { unsafe workers[head].before = at }
    unsafe groups[g].workerHead = at
    unsafe groups[g].workers += 1
    unsafe workers[at].next = workerIndex[b]
    unsafe workerIndex[b] = at
    let lends = unsafe groups[g].floor != 0
    unsafe state.pointee.gate.unlock()
    if lends { graph.classChanged(of: thread, scheduler: lending(scheduler)) }
    return .registered
  }

  // Under the gate: take the worker record `at` out of its bucket and its
  // group's list and free it.
  // Invariant: Chain links as above; `at` is a registered worker.
  @_semantics("tarwin.context.any")
  private func unlink(worker at: Int) {
    let b = unsafe Self.bucket(workers[at].thread, workerIndex.count)
    var link = unsafe workerIndex[b]
    if link == at {
      unsafe workerIndex[b] = workers[at].next
    } else {
      while link != -1 {
        let next = unsafe workers[link].next
        if next == at {
          unsafe workers[link].next = workers[at].next
          break
        }
        link = next
      }
    }
    let g = unsafe workers[at].group
    let before = unsafe workers[at].before
    let after = unsafe workers[at].after
    if before == -1 {
      unsafe groups[g].workerHead = after
    } else {
      unsafe workers[before].after = after
    }
    if after != -1 { unsafe workers[after].before = before }
    unsafe groups[g].workers -= 1
    unsafe workers[at] = FenceDonationWorker()
    unsafe workers[at].next = state.pointee.freeWorker
    unsafe state.pointee.freeWorker = at
  }

  /// `thread` no longer handles completions: its driver said so, or it is
  /// exiting (call this before the scheduler forgets the thread). False
  /// when it was not registered.
  // Invariant: As for `donate`.
  @discardableResult
  @_semantics("tarwin.context.any")
  public func removeWorker<S: DonationScheduler>(
    thread: UInt64, graph: borrowing WaitDonation, scheduler: S
  ) -> Bool {
    unsafe state.pointee.gate.lock()
    var at = unsafe workerIndex[Self.bucket(thread, workerIndex.count)]
    while at != -1, unsafe workers[at].thread != thread { at = unsafe workers[at].next }
    guard at != -1 else {
      unsafe state.pointee.gate.unlock()
      return false
    }
    let g = unsafe workers[at].group
    let lent = unsafe groups[g].floor != 0
    unlink(worker: at)
    settleGroup(g)
    unsafe state.pointee.gate.unlock()
    if lent { graph.classChanged(of: thread, scheduler: lending(scheduler)) }
    return true
  }

  /// The device group `group` is torn down (Tarwin §19.6): its driver's
  /// threads handle no more completions. Call it after
  /// `KernelFenceSpace.revoke(group:)`, which ends the waits of the group's
  /// fences and with them what they lend. One step per registered thread of
  /// that group.
  // Invariant: As for `donate`.
  @_semantics("tarwin.context.any")
  public func removeGroup<S: DonationScheduler>(
    _ group: UInt64, graph: borrowing WaitDonation, scheduler: S
  ) {
    var list = InlineArray<8, UInt64>(repeating: 0)
    unsafe state.pointee.gate.lock()
    let g = findGroup(group)
    guard g != -1 else {
      unsafe state.pointee.gate.unlock()
      return
    }
    let count = threads(of: g, into: &list)
    while unsafe groups[g].workerHead != -1 { unsafe unlink(worker: groups[g].workerHead) }
    settleGroup(g)
    unsafe state.pointee.gate.unlock()
    settle(list, count, graph: graph, scheduler: scheduler)
  }
}

/// A scheduler with the fence floors applied, for the wait-donation graph:
/// a thread's own class is the higher of the scheduler's and its floor, and
/// what it is lent never falls below its floor.
@safe
public struct FenceLending<S: DonationScheduler>: DonationScheduler {
  private let table: FenceDonation
  private let scheduler: S

  @_semantics("tarwin.context.any")
  fileprivate init(table: FenceDonation, scheduler: S) {
    self.table = table
    self.scheduler = scheduler
  }

  @_semantics("tarwin.context.any")
  public func baseClass(of thread: UInt64) -> UInt8? {
    guard let base = scheduler.baseClass(of: thread) else { return nil }
    let floor = table.floor(of: thread)
    return floor > base ? floor : base
  }

  @_semantics("tarwin.context.any")
  public func lend(_ thread: UInt64, class inherited: UInt8?) {
    guard let base = scheduler.baseClass(of: thread) else { return }
    let floor = table.floor(of: thread)
    var wanted = inherited ?? 0
    if floor > wanted { wanted = floor }
    scheduler.lend(thread, class: wanted > base ? wanted : nil)
  }
}
