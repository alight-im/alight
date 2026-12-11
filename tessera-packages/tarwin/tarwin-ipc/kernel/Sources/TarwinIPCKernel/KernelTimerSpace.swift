import Synchronization
import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIPCObservers
import TarwinObject
import TarwinSync

/// The result of taking a timer object from the space.
public enum TimerObjectCreation: Equatable {
  case created(Int)
  /// The object pool itself is spent.
  case exhausted
  /// The creating process already has `KernelTimerSpace.maximumPerProcess`
  /// live timer objects (Tarwin §32).
  case quotaExceeded
}

/// The live timer objects one process member slot created and has not yet
/// lost. The key distinguishes uses of the slot, so a process member slot
/// reused after teardown never inherits a charge its predecessor's outbound
/// timers still have to release.
public struct TimerProcessAccount: ~Copyable {
  fileprivate var owner: ProcessKey? = nil
  fileprivate var count = 0
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The space's bookkeeping for one timer object. Its header is in the
/// space's parallel slab at the same index; its deadline state is in the
/// timer table of its shard.
public struct TimerRecord: ~Copyable {
  // Written while the slot is its creator's alone, then only read.
  fileprivate var shard = 0
  // Under the space's gate: the process member that created the timer and
  // carries its §32 count until the object is destroyed.
  fileprivate var owner: ProcessKey? = nil
  // Under the space's gate: the free or retired chain, the koid index chain,
  // the timer's place in the chain of pending work and what is pending.
  fileprivate var next = -1
  fileprivate var chain = -1
  fileprivate var koid: UInt64 = 0
  fileprivate var work: UInt8 = 0
  fileprivate var workNext = -1
  // The arming `Port.cancel` reached last. A timer has one arming at a
  // time, so an earlier report is about an arming that has already ended.
  fileprivate var cancel: PortOperation? = nil
  // The arming a ring turn found in the way of the one it carries.
  fileprivate var withdraw: PortOperation? = nil
  @_semantics("tarwin.context.any")
  public init() {}
}

/// One timer table's lock and the deadline it was last left with.
public struct TimerShard: ~Copyable {
  fileprivate let lock = KernelSpinLock()
  // Written under the lock, read anywhere: the Monotonic instant the shard's
  // CPU timer is owed, `UInt64.max` when nothing is armed.
  fileprivate let deadline = Atomic<UInt64>(.max)
  // Under the lock: the timer objects that joined the shard and have not
  // been destroyed, each owed one place in its table.
  fileprivate var members = 0
  @_semantics("tarwin.context.any")
  public init() {}
}

// Bits of a timer's pending work.
private let workQueued: UInt8 = 1  // on the work chain
private let workCancel: UInt8 = 2  // `Port.cancel` reached its arming
private let workDead: UInt8 = 4  // its last reference has gone
private let workDestroyed: UInt8 = 8  // `destroy` was called; sticky
private let workWithdraw: UInt8 = 16  // a ring turn replaces its arming

/// The kernel's timer objects (Tarwin §17.2, §9.2).
///
/// Nothing is allocated. Timer objects come from a fixed pool the
/// composition sizes at boot. Their deadlines are kept in shards, one timer
/// table and one lock each; a kernel has one shard per CPU, programs each
/// CPU's architectural timer for its own shard's `nextDeadline` and calls
/// `fire` for it then (§17.2 rule 3), so CPUs arming and firing unrelated
/// timers share no lock. A timer joins the shard of the CPU that created it
/// and stays there. An object is found from its header address by
/// arithmetic and from its koid through a chained index, and a table orders
/// its armings in heaps, so no operation's cost grows with the number of
/// timers.
///
/// Destruction and port-side cancellation are deferred. `destroy` and
/// `cancelled` are what the kernel's machine calls; they run under whatever
/// lock the reporting path holds (a handle table's, a port's), so they only
/// put the timer on a chain of pending work. `settle` does the work outside
/// those locks: it completes a cancelled arming, and for a destroyed timer
/// withdraws its arming (which completes as Cancelled), takes the object out
/// of its table and the koid index and retires the slot. A retired slot
/// returns to the pool after the object space's read epoch, as for ports.
///
/// Locks, outermost first: a process's handle-table lock, a shard's lock, a
/// port's lock, a wait table's bucket lock, then the gate here (a leaf).
/// Every entry runs with preemption disabled.
@safe
public struct KernelTimerSpace: ~Copyable, @unchecked Sendable {
  /// The kernel's object space: handle lookups run in its read epoch.
  public let objects: UnsafePointer<KernelObjectSpace>
  private let koids: UnsafePointer<KoidSource>
  /// Timer objects each shard's table can hold.
  public let perShard: Int

  private let records: ChannelSlab<TimerRecord>
  private let headers: ChannelSlab<ObjectHeader>
  private let index: ChannelSlab<Int>
  private let accounts: ChannelSlab<TimerProcessAccount>
  private let shards: ChannelSlab<TimerShard>
  private let tables: ChannelSlab<TimerTable>

  private let gate = KernelSpinLock()
  // All under the gate; -1 ends a chain.
  private let freeHead = Atomic<Int>(-1)
  private let workHead = Atomic<Int>(-1)
  private let workTail = Atomic<Int>(-1)
  private let retiredHead = Atomic<Int>(-1)
  private let retiredTail = Atomic<Int>(-1)
  private let graceHead = Atomic<Int>(-1)
  private let graceTail = Atomic<Int>(-1)
  private let graceTicket = Atomic<UInt64>(0)
  private let waiting = Atomic<Int>(0)
  private let graceCount = Atomic<Int>(0)
  // Read without the gate.
  private let live = Atomic<Int>(0)
  private let pending = Atomic<Int>(0)
  private let retired = Atomic<Int>(0)

  /// All storage is the caller's, pinned for the life of the space and
  /// reached only through it. For `n` timer objects in `s` shards of
  /// `perShard` each (`n <= s * perShard`): `timerRecords` and
  /// `timerHeaders` hold `n` each, `timerIndex` has a power-of-two count,
  /// `timerAccounts` has one slot for every process member slot of the task
  /// space, `timerShards` and `timerTables` hold `s` each and `timerSlots`
  /// holds `s * perShard`. All of it may be uninitialized. The koid source
  /// and the object space outlive this space.
  // Invariant: The caller's promise above, taken once. Every slab index
  // written below is inside the count just checked.
  @_semantics("tarwin.context.any")
  public init?(
    objects: UnsafePointer<KernelObjectSpace>, koids: UnsafePointer<KoidSource>,
    timerRecords: UnsafeMutableBufferPointer<TimerRecord>,
    timerHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    timerIndex: UnsafeMutableBufferPointer<Int>,
    timerAccounts: UnsafeMutableBufferPointer<TimerProcessAccount>,
    timerShards: UnsafeMutableBufferPointer<TimerShard>,
    timerTables: UnsafeMutableBufferPointer<TimerTable>,
    perShard: Int, timerSlots: UnsafeMutableBufferPointer<TimerSlot>
  ) {
    guard let records = unsafe ChannelSlab(timerRecords),
      let headers = unsafe ChannelSlab(timerHeaders), let index = unsafe ChannelSlab(timerIndex),
      let accounts = unsafe ChannelSlab(timerAccounts),
      let shards = unsafe ChannelSlab(timerShards), let tables = unsafe ChannelSlab(timerTables),
      let slots = unsafe ChannelSlab(timerSlots),
      perShard > 0, shards.count <= Int.max / perShard,
      headers.count == records.count, tables.count == shards.count,
      slots.count == shards.count * perShard, records.count <= slots.count,
      index.count & (index.count - 1) == 0
    else { return nil }
    unsafe self.objects = objects
    unsafe self.koids = koids
    self.perShard = perShard
    self.records = records
    self.headers = headers
    self.index = index
    self.accounts = accounts
    self.shards = shards
    self.tables = tables
    for slot in 0..<records.count {
      records.initialize(slot, to: TimerRecord())
      records[slot].next = slot + 1 < records.count ? slot + 1 : -1
    }
    freeHead.store(0, ordering: .relaxed)
    for bucket in 0..<index.count { index.initialize(bucket, to: -1) }
    for slot in 0..<accounts.count { accounts.initialize(slot, to: TimerProcessAccount()) }
    for shard in 0..<shards.count {
      shards.initialize(shard, to: TimerShard())
      tables.initialize(
        shard, to: unsafe TimerTable(storage: slots.region(shard * perShard, perShard)))
    }
  }

  /// Timer objects that exist: created and not yet destroyed.
  public var timerCount: Int {
    @_semantics("tarwin.context.any") get { live.load(ordering: .acquiring) }
  }
  /// Timers whose cancellation or destruction `settle` has still to carry out.
  public var pendingCount: Int {
    @_semantics("tarwin.context.any") get { pending.load(ordering: .acquiring) }
  }
  /// Destroyed timers whose slots `reclaim` has still to return to the pool.
  public var retiredCount: Int {
    @_semantics("tarwin.context.any") get { retired.load(ordering: .acquiring) }
  }
  /// The most live timer objects one process may create (Tarwin §32).
  public static var maximumPerProcess: Int {
    @_semantics("tarwin.context.any") get { 65_536 }
  }

  /// Shards: the CPUs that program a timer for this space.
  public var shardCount: Int {
    @_semantics("tarwin.context.any") get { shards.count }
  }

  // MARK: Koid index. Caller holds the gate.

  @_semantics("tarwin.context.any")
  private func bucket(_ koid: UInt64) -> Int {
    Int(truncatingIfNeeded: (koid &* 0x9e37_79b9_7f4a_7c15) >> 32) & (index.count - 1)
  }

  // Chains are as long as the index is loaded, which the composition sizes;
  // they do not grow with the pool.
  @_semantics("tarwin.context.any")
  private func unlink(_ slot: Int) {
    let b = bucket(records[slot].koid)
    let next = records[slot].chain
    var at = index[b]
    if at == slot {
      index[b] = next
      return
    }
    while at != -1 {
      let after = records[at].chain
      if after == slot {
        records[at].chain = next
        return
      }
      at = after
    }
  }

  @_semantics("tarwin.context.any")
  private func find(_ koid: UInt64) -> Int {
    var slot = index[bucket(koid)]
    while slot != -1 {
      if records[slot].koid == koid { return slot }
      slot = records[slot].chain
    }
    return -1
  }

  // MARK: Shards

  // Caller holds the shard's lock. Publishes what the table is now owed and
  // returns it when it is earlier than what the shard's CPU was told.
  @_semantics("tarwin.context.any")
  private func refresh(_ shard: Int) -> UInt64? {
    let now = tables[shard].nextDeadline ?? .max
    let before = shards[shard].deadline.exchange(now, ordering: .releasing)
    return now < before ? now : nil
  }

  /// The Monotonic instant shard `shard` next needs `fire`, or nil while it
  /// has nothing armed. One load: the CPU that owns the shard reads it when
  /// it programs its timer.
  @_semantics("tarwin.context.any")
  public func nextDeadline(shard: Int) -> UInt64? {
    let deadline = shards[shard].deadline.load(ordering: .acquiring)
    return deadline == .max ? nil : deadline
  }

  /// Run `body` on the timer table of `shard` under its lock. `earlier`
  /// receives the shard and its new deadline, after the lock is dropped,
  /// when `body` left the shard owing a fire sooner than its CPU was last
  /// told; the kernel has that CPU program its timer again.
  @_semantics("tarwin.context.any")
  public func withShard<R>(
    _ shard: Int, earlier: (_ shard: Int, _ deadline: UInt64) -> Void,
    _ body: (inout TimerTable) -> R
  ) -> R {
    shards[shard].lock.lock()
    let result = body(&tables[shard])
    let sooner = refresh(shard)
    shards[shard].lock.unlock()
    if let sooner { earlier(shard, sooner) }
    return result
  }

  /// `withShard` for a caller that holds a port's lock: a ring turn arming a
  /// timer its submission ring carried (Tarwin §10.5 rule 2). A shard's
  /// lock is ordered before a port's, because a fire holds the shard and
  /// then takes the port, so this never waits for a shard: nil when its
  /// lock is held, and `body` has not run.
  @_semantics("tarwin.context.any")
  public func tryWithShard<R>(
    _ shard: Int, earlier: (_ shard: Int, _ deadline: UInt64) -> Void,
    _ body: (inout TimerTable) -> R
  ) -> R? {
    var held = false
    // A few attempts cover a holder that is only passing through.
    for _ in 0..<64 where shards[shard].lock.tryLock() {
      held = true
      break
    }
    guard held else { return nil }
    let result = body(&tables[shard])
    let sooner = refresh(shard)
    shards[shard].lock.unlock()
    if let sooner { earlier(shard, sooner) }
    return result
  }

  /// The shard that holds the timer `header`, or nil when the header is not
  /// one of the space's timers. The caller holds a reference to the header.
  // Invariant: The address is only located in the slab, never followed; the
  // caller's reference keeps the slot from being recycled.
  @_semantics("tarwin.context.any")
  public func shard(of header: UnsafePointer<ObjectHeader>) -> Int? {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return nil }
    return records[slot].shard
  }

  /// Fire what is due in `shard` at the Monotonic instant `now` and return
  /// the instant it next needs firing, nil when nothing is left armed. The
  /// CPU that owns the shard calls it when its timer reaches
  /// `nextDeadline(shard:)`; any CPU may call it for a CPU that is offline.
  /// The caller holds no handle-table or port lock.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func fire<P: SignalPorts & ~Copyable>(shard: Int, now: UInt64, ports: inout P) -> UInt64? {
    fireBounded(shard: shard, now: now, limit: .max, ports: &ports).next
  }

  /// `fire` bounded to at most `limit` armed timers. `fired` is the number
  /// considered, and `next` is the shard's post-pass earliest programmed
  /// window. When the bound leaves due work behind, `next` is still due, so
  /// a comparator interrupt can finish with another immediate bounded pass
  /// rather than looping without a bound in one interrupt.
  // Invariant: as `fire`; `ports` is valid under every port lock the table
  // completes on.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func fireBounded<P: SignalPorts & ~Copyable>(
    shard: Int, now: UInt64, limit: Int, ports: inout P
  ) -> (fired: Int, next: UInt64?) {
    shards[shard].lock.lock()
    let fired = tables[shard].fireDue(now, limit: limit, ports: &ports)
    _ = refresh(shard)
    shards[shard].lock.unlock()
    return (fired, nextDeadline(shard: shard))
  }

  // MARK: System sleep. Work per shard: suspend and resume visit every CPU.

  /// The system slept for `duration` (Tarwin §17.1): every Boot timer whose
  /// deadline passed meanwhile is due at its shard's next `fire`. Called on
  /// resume, before the CPUs program their timers from `nextDeadline`.
  @_semantics("tarwin.context.any")
  public func systemSlept(for duration: UInt64) {
    for shard in 0..<shards.count {
      shards[shard].lock.lock()
      tables[shard].systemSlept(for: duration)
      _ = refresh(shard)
      shards[shard].lock.unlock()
    }
  }

  /// The Boot instant of the earliest armed Boot wake source: what the wake
  /// alarm of a system sleep is set to (§17.2 rule 2). Nil when no timer
  /// object needs the system woken.
  @_semantics("tarwin.context.any")
  public var nextWakeBoot: UInt64? {
    var earliest: UInt64? = nil
    for shard in 0..<shards.count {
      shards[shard].lock.lock()
      if let wake = tables[shard].nextWakeBoot { earliest = min(earliest ?? .max, wake) }
      shards[shard].lock.unlock()
    }
    return earliest
  }

  /// Armed wake sources on the Monotonic clock; the kernel does not enter
  /// system sleep while there is one (decision TS-088).
  @_semantics("tarwin.context.any")
  public var monotonicWakeSources: Int {
    var count = 0
    for shard in 0..<shards.count {
      shards[shard].lock.lock()
      count += tables[shard].monotonicWakeSources
      shards[shard].lock.unlock()
    }
    return count
  }

  // MARK: Creation

  // Caller holds the gate. A member slot that names another process starts
  // empty: the earlier process can never create again, and releases of its
  // outbound timers name its old key and so cannot consume the new account.
  @_semantics("tarwin.context.any")
  private func charge(_ owner: ProcessKey) -> Bool {
    let slot = owner.index
    if accounts[slot].owner != owner {
      accounts[slot].owner = owner
      accounts[slot].count = 0
    }
    guard accounts[slot].count < Self.maximumPerProcess else { return false }
    accounts[slot].count += 1
    return true
  }

  // Caller holds the gate. A release after the member slot was reused names
  // the dead process's key and is rightly ignored.
  @_semantics("tarwin.context.any")
  private func uncharge(_ owner: ProcessKey) {
    let slot = owner.index
    guard accounts[slot].owner == owner, accounts[slot].count != 0 else { return }
    accounts[slot].count -= 1
  }

  // A creation that failed before its header was indexed has no destruction
  // path; return its object slot and process charge directly.
  @_semantics("tarwin.context.any")
  private func releaseUnpublished(_ slot: Int) {
    gate.lock()
    if let owner = records[slot].owner { uncharge(owner) }
    records[slot].owner = nil
    records[slot].next = freeHead.load(ordering: .relaxed)
    freeHead.store(slot, ordering: .relaxed)
    gate.unlock()
  }

  /// Take a slot and build its header. The timer joins the shard of `cpu`,
  /// or the next shard after it whose table has room; `register` then runs
  /// on that table under its lock and enters the object in it
  /// (`TimerTable.register`). The creator owns one reference to the header,
  /// released by `publish`. A caller that finds the pool empty may `settle`
  /// and `reclaim` and try again. Creation counts against the process member
  /// `owner` whether its handle later moves: the quota is of timers a
  /// process created that still exist, not of handle names.
  // Invariant: The slot was taken from the free chain, so its header is this
  // caller's alone until the slot is indexed. `owner.index` is a member slot
  // covered by `timerAccounts`, as the initializer's contract requires.
  @_semantics("tarwin.context.any")
  public func create(ownerJob: UInt64, owner: ProcessKey, cpu: Int) -> TimerObjectCreation {
    gate.lock()
    let slot = freeHead.load(ordering: .relaxed)
    guard slot != -1 else {
      gate.unlock()
      return .exhausted
    }
    guard charge(owner) else {
      gate.unlock()
      return .quotaExceeded
    }
    freeHead.store(records[slot].next, ordering: .relaxed)
    records[slot].owner = owner
    gate.unlock()
    guard
      let header = unsafe ObjectHeader(
        source: koids.pointee, ownerJob: ownerJob, kind: TarwinKind.timer,
        maximumRights: TarwinRights.defaultCreated)
    else {
      releaseUnpublished(slot)
      return .exhausted
    }
    // A shard is full only when the pool is nearly spent or one CPU made
    // most of the timers; the walk is over CPUs, never over timers. The
    // shards together hold the whole pool, so a slot in hand finds a place.
    var shard = Int(UInt(bitPattern: cpu) % UInt(shards.count))
    var joined = false
    for _ in 0..<shards.count {
      shards[shard].lock.lock()
      joined = shards[shard].members < perShard
      if joined { shards[shard].members += 1 }
      shards[shard].lock.unlock()
      if joined { break }
      shard = shard + 1 == shards.count ? 0 : shard + 1
    }
    guard joined else {
      releaseUnpublished(slot)
      return .exhausted
    }
    headers.initialize(slot, to: header)
    records[slot].shard = shard
    records[slot].cancel = nil
    let koid = headers[slot].koid
    gate.lock()
    records[slot].work = 0
    records[slot].koid = koid
    let b = bucket(koid)
    records[slot].chain = index[b]
    index[b] = slot
    gate.unlock()
    live.wrappingAdd(1, ordering: .relaxed)
    return .created(slot)
  }

  /// The header of a slot `create` returned.
  // Invariant: `slot` came from `create`; the address stays inside the slab.
  @_semantics("tarwin.context.any")
  public func header(of slot: Int) -> UnsafePointer<ObjectHeader> {
    unsafe UnsafePointer(headers.address(slot))
  }

  /// Drop the creator's reference once the handle is installed; `retire`
  /// receives a timer nothing kept.
  // Invariant: `slot` came from `create` and its creator reference is still
  // held, so the header is alive until it is released here.
  @_semantics("tarwin.context.any")
  public func publish(_ slot: Int, retire: (UnsafePointer<ObjectHeader>) -> Void) {
    if headers[slot].release() == .destroy { unsafe retire(UnsafePointer(headers.address(slot))) }
  }

  /// True when `header` is one of this space's timers.
  // Invariant: The address is only located in the slab, never followed.
  @_semantics("tarwin.context.any")
  public func owns(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    unsafe headers.slot(of: UnsafeRawPointer(header)) != nil
  }

  // MARK: Reports. Constant work under any lock.

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private func enqueue(_ slot: Int, _ bits: UInt8) {
    let had = records[slot].work
    records[slot].work = had | bits | workQueued
    guard had & workQueued == 0 else { return }
    records[slot].workNext = -1
    let tail = workTail.load(ordering: .relaxed)
    if tail == -1 {
      workHead.store(slot, ordering: .relaxed)
    } else {
      records[tail].workNext = slot
    }
    workTail.store(slot, ordering: .relaxed)
    pending.wrappingAdd(1, ordering: .relaxed)
  }

  /// `Port.cancel` reached an operation (the kernel's
  /// `PortCallMachine.cancelOperation`). When it is a timer's arming,
  /// `settle` withdraws the arming and completes it as Cancelled.
  @_semantics("tarwin.context.any")
  public func cancelled(_ operation: PortOperation) {
    // Kind 2 is a timer; every other operation has another owner.
    guard operation.kind == 2, live.load(ordering: .acquiring) != 0 else { return }
    gate.lock()
    let slot = find(operation.source)
    if slot != -1, records[slot].work & workDestroyed == 0 {
      records[slot].cancel = operation
      enqueue(slot, workCancel)
    }
    gate.unlock()
  }

  /// A ring turn is replacing `operation`, a timer's arming on a port other
  /// than the turn's own, whose lock it cannot take under its own. `settle`
  /// withdraws the arming and completes it as Cancelled, as `Timer.set`
  /// does to the arming it replaces; the turn arms the timer when it comes
  /// round again.
  @_semantics("tarwin.context.any")
  public func superseded(_ operation: PortOperation) {
    guard operation.kind == 2 else { return }
    gate.lock()
    let slot = find(operation.source)
    if slot != -1, records[slot].work & workDestroyed == 0 {
      records[slot].withdraw = operation
      enqueue(slot, workWithdraw)
    }
    gate.unlock()
  }

  /// The last reference to `header` has gone (the kernel's
  /// `CallMachine.destroy`). True when it was one of the space's timers.
  /// Constant work under any lock; `settle` disarms and retires it.
  // Invariant: The address is only located in the slab, never followed.
  @_semantics("tarwin.context.any")
  public func destroy(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return false }
    gate.lock()
    if records[slot].work & workDestroyed == 0 { enqueue(slot, workDead | workDestroyed) }
    gate.unlock()
    return true
  }

  // MARK: Deferred work

  /// Carry out at most `limit` pending cancellations and destructions and
  /// return how many were done. Call it holding no handle-table, shard or
  /// port lock, and from a timer tick or an idle CPU while `pendingCount` is
  /// nonzero. `ports` reaches the ports the armings complete on; `earlier`
  /// is as for `withShard`.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func settle<P: SignalPorts & ~Copyable>(
    limit: Int, now: UInt64, ports: inout P,
    earlier: (_ shard: Int, _ deadline: UInt64) -> Void
  ) -> Int {
    var done = 0
    while done < limit, pending.load(ordering: .acquiring) != 0 {
      gate.lock()
      let slot = workHead.load(ordering: .relaxed)
      var bits: UInt8 = 0
      var cancel: PortOperation? = nil
      var withdraw: PortOperation? = nil
      var koid: UInt64 = 0
      if slot != -1 {
        let next = records[slot].workNext
        workHead.store(next, ordering: .relaxed)
        if next == -1 { workTail.store(-1, ordering: .relaxed) }
        bits = records[slot].work
        records[slot].work = bits & workDestroyed
        cancel = records[slot].cancel
        records[slot].cancel = nil
        withdraw = records[slot].withdraw
        records[slot].withdraw = nil
        koid = records[slot].koid
        pending.wrappingSubtract(1, ordering: .relaxed)
      }
      gate.unlock()
      guard slot != -1 else { break }
      done += 1
      // Destruction is queued once and the slot is retired only below, so a
      // dead timer's shard is the one it joined. A cancellation may trail
      // the timer's destruction and even its slot's next use; the operation
      // names the timer's koid, which a table that no longer holds it, or
      // never did, does not find.
      let shard = records[slot].shard
      let dead = bits & workDead != 0
      withShard(shard, earlier: earlier) { table in
        if dead {
          table.unregister(koid, at: now, ports: &ports)
          shards[shard].members -= 1
        } else {
          // Each is about one arming, and a timer has one at a time: the
          // one that no longer names it does nothing.
          if let cancel { table.cancelled(cancel, at: now, ports: &ports) }
          if let withdraw { table.withdraw(withdraw, at: now, ports: &ports) }
        }
      }
      guard dead else { continue }
      gate.lock()
      if let owner = records[slot].owner { uncharge(owner) }
      records[slot].owner = nil
      unlink(slot)
      records[slot].next = -1
      let tail = retiredTail.load(ordering: .relaxed)
      if tail == -1 {
        retiredHead.store(slot, ordering: .relaxed)
      } else {
        records[tail].next = slot
      }
      retiredTail.store(slot, ordering: .relaxed)
      waiting.wrappingAdd(1, ordering: .relaxed)
      retired.wrappingAdd(1, ordering: .relaxed)
      gate.unlock()
      live.wrappingSubtract(1, ordering: .relaxed)
    }
    return done
  }

  /// Drive the read epoch: return the batch of destroyed timers whose
  /// readers have all left to the pool, then start a grace period for the
  /// timers destroyed since. Constant work plus one load per CPU, whatever
  /// the batch holds; call it from a timer tick or an idle CPU while
  /// `retiredCount` is nonzero. Returns the number of slots returned.
  // Invariant: `objects` is the pinned object space the initializer was
  // promised.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func reclaim() -> Int {
    guard retired.load(ordering: .acquiring) != 0 else { return 0 }
    var freed = 0
    gate.lock()
    let ticket = graceTicket.load(ordering: .relaxed)
    if ticket != 0, unsafe objects.pointee.reclaimer.domain.finishGracePeriod(ticket) {
      // Splice the whole batch onto the free chain.
      records[graceTail.load(ordering: .relaxed)].next = freeHead.load(ordering: .relaxed)
      freeHead.store(graceHead.load(ordering: .relaxed), ordering: .relaxed)
      graceHead.store(-1, ordering: .relaxed)
      graceTail.store(-1, ordering: .relaxed)
      graceTicket.store(0, ordering: .relaxed)
      freed = graceCount.load(ordering: .relaxed)
      graceCount.store(0, ordering: .relaxed)
    }
    if graceTicket.load(ordering: .relaxed) == 0,
      retiredHead.load(ordering: .relaxed) != -1,
      let next = unsafe objects.pointee.reclaimer.domain.beginGracePeriod()
    {
      // Slots retired before the flip; later ones wait for the next batch.
      graceHead.store(retiredHead.load(ordering: .relaxed), ordering: .relaxed)
      graceTail.store(retiredTail.load(ordering: .relaxed), ordering: .relaxed)
      retiredHead.store(-1, ordering: .relaxed)
      retiredTail.store(-1, ordering: .relaxed)
      graceTicket.store(next, ordering: .relaxed)
      graceCount.store(waiting.load(ordering: .relaxed), ordering: .relaxed)
      waiting.store(0, ordering: .relaxed)
    }
    gate.unlock()
    if freed != 0 { retired.wrappingSubtract(freed, ordering: .relaxed) }
    return freed
  }
}
