import Synchronization
import TarwinABI
import TarwinObject
import TarwinSyscall

// Fence.wait and Fence.signal as system calls (Tarwin section 22.2), and the
// kernel's fences behind them. `FenceCalls` is the call provider; it composes
// with the other providers in a `CallProviderRouter`. `KernelFences` is the
// pool the fences live in and `KernelFenceContext` the provider's context for
// one thread's call. What they need from the rest of the kernel is one
// protocol, `FenceMachine` (decision GP-047).

/// What one thread's fence call needs from the kernel.
public protocol FenceCallContext {
  mutating func fenceCall(wait: Bool, name: UInt64, value: UInt64) -> CallResult
}

/// `Fence.wait(fence, value)` and `Fence.signal(fence, value)`: a handle name
/// and a timeline value in registers; the answer is a status.
public struct FenceCalls<C: FenceCallContext>: CallProvider {
  public var context: C
  public init(_ context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.fenceWait || number == TarwinCall.fenceSignal ? 2 : nil
  }
  public mutating func copyUserWords(
    from address: UInt64, into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let wait = number == TarwinCall.fenceWait
    guard wait || number == TarwinCall.fenceSignal else { return fenceStatus(10) }
    guard words.count == 2 else { return fenceStatus(1) }
    return context.fenceCall(wait: wait, name: words[0], value: words[1])
  }
}

// Codes of the Devices subsystem: InvalidArgument 1, InvalidHandle 2,
// WrongType 3, AccessDenied 4, Unsupported 10, Cancelled 26, OutOfMemory 30,
// DeviceLost 70.
func fenceStatus(_ code: UInt32) -> CallResult { CallResult(status: syscallStatus(code, 5)) }

/// The scheduler, the interrupt mask, the handle read epoch and the owners of
/// other objects, as a fence call sees them. A value is made for one call of
/// one thread and holds no state of its own.
public protocol FenceMachine {
  /// The calling thread's slot: one `FenceSleep` record per slot.
  var threadSlot: Int { get }
  /// The calling thread's effective QoS, from the scheduler and never from
  /// user space (section 22.4).
  var waitPriority: UInt32 { get }
  /// Run `body` with preemption and interrupts off on this CPU. Fence locks
  /// are taken only inside it, so a signal from interrupt handling cannot
  /// meet a lock its own CPU holds.
  func critical<R>(_ body: () -> R) -> R
  /// Run `body` inside the read epoch handle lookups run in.
  func withHandleEpoch<R: ~Copyable>(_ body: () -> R) -> R
  /// Under a fence's lock: the thread in `slot` will sleep on a fence unless
  /// `ready` names it first. Must not switch, sleep or re-enter the pool.
  func blocked(thread slot: Int)
  /// Under a fence's lock: the wait of the thread in `slot` has ended.
  func ready(thread slot: Int)
  /// Under a fence's lock: the highest QoS among the fence's remaining
  /// waiters, zero when none remain. The scheduler applies it to the threads
  /// the fence's driver registered for completion handling (section 22.4).
  /// `index` is the fence's index in the pool, by which the kernel finds
  /// what it recorded for the fence at creation (its driver's device).
  func donate(fence koid: UInt64, index: Int, priority: UInt32)
  /// A `Fence.signal` of the calling thread advanced the fence with this
  /// koid to `value`: the fence-signal event of the kernel trace (section
  /// 28.2). Called once per signal that answers success and for no other
  /// (a value at or behind the timeline, a removed device and a refused
  /// handle advance nothing). Runs inside `critical` on the signalling CPU,
  /// after the fence's lock is released, so it may write that CPU's trace
  /// ring; it must not sleep or re-enter the pool.
  func signaled(fence koid: UInt64, value: UInt64)
  /// Outside every lock: switch away from the calling thread until `ready`
  /// has named it. A `ready` that came before this call makes it return at
  /// once.
  func park(thread slot: Int)
  /// The last reference to an object has gone: hand it to its owner. For a
  /// fence that owner is `KernelFences.destroyed`.
  func retire(_ header: UnsafePointer<ObjectHeader>)
}

struct FenceLock: ~Copyable {
  private let held = Atomic<Bool>(false)
  borrowing func lock() {
    while !held.compareExchange(expected: false, desired: true, ordering: .acquiring).exchanged {
      while held.load(ordering: .relaxed) {}
    }
  }
  borrowing func unlock() { held.store(false, ordering: .releasing) }
}

/// The pool's record for one fence. Its object header is the element of the
/// header slab at the same index.
public struct FenceSlot: ~Copyable {
  fileprivate let lock = FenceLock()
  fileprivate var fence: FenceObject? = nil
  // Under the pool's gate: 0 free, 1 live, 2 destroyed and not yet recycled.
  fileprivate var state: UInt8 = 0
  fileprivate var nextFree = -1
  fileprivate var owner = -1
  fileprivate var previous = -1, next = -1
  public init() {}
}

/// One thread's wait on a fence.
public struct FenceSleep {
  fileprivate var koid: UInt64 = 0, sequence: UInt64 = 0
  fileprivate var slot = -1
  // 0 idle, 1 waiting, then the outcome: 2 signaled, 3 cancelled, 4 removed.
  fileprivate var state: UInt8 = 0
  public init() {}
}

/// The fences of one driver's device slot, so that the slot's revocation
/// reaches all of them without a search. The pool keeps one per device slot.
public struct FenceOwner {
  fileprivate var head = -1
  fileprivate var open = false
  public init() {}
}

/// The pool's own state: its gate, free chain and count.
public struct FencePoolState: ~Copyable {
  fileprivate let gate = FenceLock()
  fileprivate let freeHead = Atomic<Int>(-1)
  fileprivate let live = Atomic<Int>(0)
  public init() {}
}

/// How the pool is provisioned. All storage is the caller's, pinned for the
/// life of the pool and reached only through it.
public struct FencePoolStorage {
  public var state: UnsafeMutablePointer<FencePoolState>
  public var slots: UnsafeMutableBufferPointer<FenceSlot>
  public var headers: UnsafeMutableBufferPointer<ObjectHeader>
  /// `waitersPerFence` records for each fence, in fence order.
  public var waiters: UnsafeMutableBufferPointer<FenceWait>
  public var priorities: UnsafeMutableBufferPointer<UInt64>
  /// A power of two at least twice `waitersPerFence` for each fence.
  public var waiterIndex: UnsafeMutableBufferPointer<FenceWaitIndex>
  /// One record per device slot a driver can hold.
  public var owners: UnsafeMutableBufferPointer<FenceOwner>
  /// One record per thread slot.
  public var sleeps: UnsafeMutableBufferPointer<FenceSleep>
  /// A power of two at least twice the thread slots.
  public var sleepIndex: UnsafeMutableBufferPointer<Int>
  public init(
    state: UnsafeMutablePointer<FencePoolState>,
    slots: UnsafeMutableBufferPointer<FenceSlot>,
    headers: UnsafeMutableBufferPointer<ObjectHeader>,
    waiters: UnsafeMutableBufferPointer<FenceWait>,
    priorities: UnsafeMutableBufferPointer<UInt64>,
    waiterIndex: UnsafeMutableBufferPointer<FenceWaitIndex>,
    owners: UnsafeMutableBufferPointer<FenceOwner>,
    sleeps: UnsafeMutableBufferPointer<FenceSleep>,
    sleepIndex: UnsafeMutableBufferPointer<Int>
  ) {
    self.owners = owners
    self.state = state
    self.slots = slots
    self.headers = headers
    self.waiters = waiters
    self.priorities = priorities
    self.waiterIndex = waiterIndex
    self.sleeps = sleeps
    self.sleepIndex = sleepIndex
  }
}

/// The kernel's fences. Nothing is allocated: a fence takes a slot from a
/// free chain and returns it after its last reference has gone and the read
/// epoch that could still see its header has drained. A fence is found from a
/// resolved handle by the address of its header, and a sleeping thread from a
/// ticket through an open-addressed index, so no call's cost grows with the
/// number of fences, waiters or threads.
///
/// Locks, outermost first: a fence slot's lock, then the pool's gate (a leaf).
/// Every entry runs inside `FenceMachine.critical`.
///
/// The value is a view of the caller's storage and may be copied freely.
public struct KernelFences: @unchecked Sendable {
  private let koids: UnsafePointer<KoidSource>
  private let s: FencePoolStorage
  private let perFence: Int, indexPerFence: Int

  public init?(koids: UnsafePointer<KoidSource>, storage s: FencePoolStorage) {
    let n = s.slots.count
    guard n > 0, s.headers.count == n, s.waiters.count % n == 0, s.waiters.count >= n,
      s.priorities.count == s.waiters.count, s.waiterIndex.count % n == 0,
      !s.sleeps.isEmpty, !s.owners.isEmpty, s.sleepIndex.count >= s.sleeps.count * 2,
      s.sleepIndex.count & (s.sleepIndex.count - 1) == 0
    else { return nil }
    let per = s.waiters.count / n, indexPer = s.waiterIndex.count / n
    guard indexPer >= per * 2, indexPer & (indexPer - 1) == 0 else { return nil }
    perFence = per
    indexPerFence = indexPer
    s.state.initialize(to: FencePoolState())
    self.koids = koids
    self.s = s
    for i in 0..<n {
      (s.slots.baseAddress! + i).initialize(to: FenceSlot())
      s.slots[i].nextFree = i + 1 < n ? i + 1 : -1
    }
    s.owners.initialize(repeating: FenceOwner())
    s.sleeps.initialize(repeating: FenceSleep())
    s.sleepIndex.initialize(repeating: -1)
    s.state.pointee.freeHead.store(0, ordering: .relaxed)
  }

  /// Fences that exist: created and not yet recycled.
  public var count: Int { s.state.pointee.live.load(ordering: .acquiring) }

  /// How many fences the pool holds at most, and how many device slots it
  /// keeps a chain for.
  public var capacity: Int { s.slots.count }
  public var ownerCount: Int { s.owners.count }
  /// How many thread slots can sleep.
  public var threadCount: Int { s.sleeps.count }
  /// The pool slot of a fence's header, or nil when the header is not in the
  /// pool's storage. The address is compared, never followed.
  public func index(of header: UnsafePointer<ObjectHeader>) -> Int? { slot(of: header) }
  /// The header stored in pool slot `index`, which the caller knows to be
  /// below `capacity`.
  public func header(at index: Int) -> UnsafePointer<ObjectHeader> { header(index) }

  private func slot(of header: UnsafePointer<ObjectHeader>) -> Int? {
    let first = UInt(bitPattern: s.headers.baseAddress!), at = UInt(bitPattern: header)
    let stride = UInt(MemoryLayout<ObjectHeader>.stride)
    guard at >= first, (at - first) % stride == 0, (at - first) / stride < UInt(s.slots.count)
    else { return nil }
    return Int((at - first) / stride)
  }
  private func header(_ i: Int) -> UnsafePointer<ObjectHeader> {
    UnsafePointer(s.headers.baseAddress! + i)
  }

  // MARK: Sleeping threads. Callers hold the s.state.pointee.gate.

  private func bucket(_ koid: UInt64, _ sequence: UInt64) -> Int {
    let mixed = (koid &* 0x9e37_79b9_7f4a_7c15) ^ (sequence &* 0xc2b2_ae3d_27d4_eb4f)
    return Int(truncatingIfNeeded: mixed >> 29) & (s.sleepIndex.count - 1)
  }
  private func insertSleep(_ thread: Int) {
    var b = bucket(s.sleeps[thread].koid, s.sleeps[thread].sequence)
    while s.sleepIndex[b] >= 0 { b = (b + 1) & (s.sleepIndex.count - 1) }
    s.sleepIndex[b] = thread
  }
  private func removeSleep(_ koid: UInt64, _ sequence: UInt64) -> Int? {
    let mask = s.sleepIndex.count - 1
    var b = bucket(koid, sequence)
    while true {
      let t = s.sleepIndex[b]
      guard t >= 0 else { return nil }
      if s.sleeps[t].koid == koid, s.sleeps[t].sequence == sequence { break }
      b = (b + 1) & mask
    }
    let found = s.sleepIndex[b]
    // Backward-shift deletion keeps every probe chain unbroken.
    var hole = b, next = (b + 1) & mask
    while s.sleepIndex[next] >= 0 {
      let t = s.sleepIndex[next]
      let home = bucket(s.sleeps[t].koid, s.sleeps[t].sequence)
      if (next &- home) & mask >= (next &- hole) & mask {
        s.sleepIndex[hole] = t
        hole = next
      }
      next = (next + 1) & mask
    }
    s.sleepIndex[hole] = -1
    return found
  }

  fileprivate func parked(_ ticket: FenceTicket, slot: Int, thread: Int) {
    s.state.pointee.gate.lock()
    s.sleeps[thread].koid = ticket.object
    s.sleeps[thread].sequence = ticket.sequence
    s.sleeps[thread].slot = slot
    s.sleeps[thread].state = 1
    insertSleep(thread)
    s.state.pointee.gate.unlock()
  }
  fileprivate func woken(_ ticket: FenceTicket, _ reason: FenceWake) -> Int? {
    s.state.pointee.gate.lock()
    defer { s.state.pointee.gate.unlock() }
    guard let thread = removeSleep(ticket.object, ticket.sequence) else { return nil }
    switch reason {
    case .signaled: s.sleeps[thread].state = 2
    case .cancelled: s.sleeps[thread].state = 3
    case .deviceRemoved: s.sleeps[thread].state = 4
    }
    return thread
  }
  /// True while the thread in `slot` has a wait no one has ended.
  public func sleeping(thread: Int) -> Bool {
    s.state.pointee.gate.lock()
    defer { s.state.pointee.gate.unlock() }
    return s.sleeps[thread].state == 1
  }
  fileprivate func outcome(thread: Int) -> FenceWake {
    s.state.pointee.gate.lock()
    defer { s.state.pointee.gate.unlock() }
    let state = s.sleeps[thread].state
    s.sleeps[thread].state = 0
    return state == 2 ? .signaled : state == 4 ? .deviceRemoved : .cancelled
  }

  // MARK: Lifetime

  /// A driver has been given device slot `owner`: it may make fences. False
  /// when the slot still has fences from a holder not yet disconnected.
  public func open<M: FenceMachine>(owner: Int, machine: M) -> Bool {
    guard s.owners.indices.contains(owner) else { return false }
    return machine.critical {
      s.state.pointee.gate.lock()
      defer { s.state.pointee.gate.unlock() }
      guard !s.owners[owner].open, s.owners[owner].head < 0 else { return false }
      s.owners[owner].open = true
      return true
    }
  }

  private func giveBack(_ i: Int) {
    s.state.pointee.gate.lock()
    s.slots[i].nextFree = s.state.pointee.freeHead.load(ordering: .relaxed)
    s.state.pointee.freeHead.store(i, ordering: .relaxed)
    s.state.pointee.gate.unlock()
  }

  /// Make a fence for the driver holding device slot `owner`. `word` is the
  /// timeline's 64-bit value in memory the composition has made visible to
  /// the device and maps read only into clients; it is written here before
  /// any handle exists. The header comes back holding the one reference of
  /// the caller, who installs the driver's handle from it. Nil when the slot
  /// is not open, the pool is exhausted or no koid is left.
  public func create<M: FenceMachine>(
    owner: Int, job: UInt64, rights: UInt64,
    word: UnsafeMutablePointer<Atomic<UInt64>>, initialValue: UInt64, machine: M
  ) -> UnsafePointer<ObjectHeader>? {
    guard s.owners.indices.contains(owner) else { return nil }
    return machine.critical { () -> UnsafePointer<ObjectHeader>? in
      s.state.pointee.gate.lock()
      let i = s.state.pointee.freeHead.load(ordering: .relaxed)
      guard i >= 0, s.owners[owner].open else {
        s.state.pointee.gate.unlock()
        return nil
      }
      s.state.pointee.freeHead.store(s.slots[i].nextFree, ordering: .relaxed)
      s.state.pointee.gate.unlock()
      guard
        let made = ObjectHeader(
          source: koids.pointee, ownerJob: job, kind: TarwinKind.fence, maximumRights: rights)
      else {
        giveBack(i)
        return nil
      }
      (s.headers.baseAddress! + i).initialize(to: made)
      let waits = UnsafeMutableBufferPointer(
        rebasing: s.waiters[i * perFence..<(i + 1) * perFence])
      let priorities = UnsafeMutableBufferPointer(
        rebasing: s.priorities[i * perFence..<(i + 1) * perFence])
      let index = UnsafeMutableBufferPointer(
        rebasing: s.waiterIndex[i * indexPerFence..<(i + 1) * indexPerFence])
      waits.initialize(repeating: FenceWait(key: 0, target: 0, priority: 0))
      priorities.initialize(repeating: 0)
      index.initialize(repeating: FenceWaitIndex())
      guard
        let fence = FenceObject(
          header: header(i), word: word, waiters: waits, priorityWaiters: priorities,
          waiterIndex: index, initialValue: initialValue)
      else {
        giveBack(i)
        return nil
      }
      word.pointee.store(initialValue, ordering: .releasing)
      s.slots[i].lock.lock()
      s.slots[i].fence = consume fence
      s.state.pointee.gate.lock()
      // The slot may have been disconnected since it was checked: a fence
      // that missed the disconnect must not outlive it.
      let open = s.owners[owner].open
      if open {
        s.slots[i].state = 1
        s.slots[i].owner = owner
        s.slots[i].previous = -1
        s.slots[i].next = s.owners[owner].head
        if s.owners[owner].head >= 0 { s.slots[s.owners[owner].head].previous = i }
        s.owners[owner].head = i
        s.state.pointee.live.add(1, ordering: .relaxed)
      }
      s.state.pointee.gate.unlock()
      if !open { s.slots[i].fence = nil }
      s.slots[i].lock.unlock()
      guard open else {
        giveBack(i)
        return nil
      }
      return header(i)
    }
  }

  /// The last reference to `header` has gone (`FenceMachine.retire` routes a
  /// fence here). False when the header is not a live fence of this pool.
  /// The slot keeps its storage until `recycle`.
  public func destroyed<M: FenceMachine>(_ header: UnsafePointer<ObjectHeader>, machine: M) -> Bool
  {
    guard let i = slot(of: header) else { return false }
    return machine.critical {
      s.slots[i].lock.lock()
      defer { s.slots[i].lock.unlock() }
      s.state.pointee.gate.lock()
      guard s.slots[i].state == 1 else {
        s.state.pointee.gate.unlock()
        return false
      }
      s.slots[i].state = 2
      let owner = s.slots[i].owner
      if owner >= 0 {
        let p = s.slots[i].previous, n = s.slots[i].next
        if p >= 0 { s.slots[p].next = n } else { s.owners[owner].head = n }
        if n >= 0 { s.slots[n].previous = p }
        s.slots[i].owner = -1
      }
      s.state.pointee.gate.unlock()
      // Every waiter held a reference, so none is left on the timeline.
      s.slots[i].fence = nil
      return true
    }
  }

  /// The read epoch that could still see a destroyed fence's header has
  /// drained: its slot may hold another fence.
  public func recycle<M: FenceMachine>(_ header: UnsafePointer<ObjectHeader>, machine: M) -> Bool {
    guard let i = slot(of: header) else { return false }
    return machine.critical {
      s.state.pointee.gate.lock()
      defer { s.state.pointee.gate.unlock() }
      guard s.slots[i].state == 2 else { return false }
      s.slots[i].state = 0
      s.slots[i].nextFree = s.state.pointee.freeHead.load(ordering: .relaxed)
      s.state.pointee.freeHead.store(i, ordering: .relaxed)
      s.state.pointee.live.subtract(1, ordering: .relaxed)
      return true
    }
  }

  // MARK: Operations

  private func withFence<M: FenceMachine, R>(
    _ i: Int, machine: M, _ body: (inout FenceObject, inout PoolScheduler<M>) -> R
  ) -> R? {
    s.slots[i].lock.lock()
    defer { s.slots[i].lock.unlock() }
    guard var fence = s.slots[i].fence.take() else { return nil }
    var scheduler = PoolScheduler(
      pool: self, slot: i, machine: machine)
    let result = body(&fence, &scheduler)
    s.slots[i].fence = consume fence
    return result
  }

  /// One Fence.wait or Fence.signal of the calling thread, up to the point
  /// where it would sleep. Runs inside `critical`.
  fileprivate func call<M: FenceMachine>(
    wait: Bool, name: UInt64, value: UInt64, table: HandleReadView, machine: M
  ) -> FenceReply {
    let need = wait ? TarwinRights.wait : TarwinRights.signal
    let pin = machine.withHandleEpoch {
      table.pinWithinEpoch(name, kind: TarwinKind.fence, need: need)
    }
    switch consume pin {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .denied
    case .found(let grant):
      // References released under the fence's lock are handed to their owner
      // after it: a fence's own destruction takes that lock.
      var last: UnsafePointer<ObjectHeader>? = nil
      var reply = FenceReply.invalidHandle
      let koid = grant.header.pointee.koid
      if let i = slot(of: grant.header) {
        reply =
          withFence(i, machine: machine) { fence, scheduler in
            fence.perform(
              wait: wait, value: value, priority: machine.waitPriority, scheduler: &scheduler,
              retire: { last = $0 })
          } ?? .invalidHandle
      }
      grant.drop(retire: { last = $0 })
      if !wait, reply == .ready { machine.signaled(fence: koid, value: value) }
      if let last { machine.retire(last) }
      return reply
    }
  }

  /// End the wait of the thread in slot `thread` with Cancelled: the thread
  /// is being interrupted or is exiting. False when it has no wait or the
  /// wait ended first.
  public func cancel<M: FenceMachine>(thread: Int, machine: M) -> Bool {
    guard s.sleeps.indices.contains(thread) else { return false }
    return machine.critical {
      // A thread still recorded as waiting holds its waiter's reference: the
      // one who ends the wait records that under the gate before releasing.
      s.state.pointee.gate.lock()
      let sleep = s.sleeps[thread]
      let held = sleep.state == 1 && header(sleep.slot).pointee.retainIfLive()
      s.state.pointee.gate.unlock()
      guard held else { return false }
      let h = header(sleep.slot)
      var last: UnsafePointer<ObjectHeader>? = nil
      let done =
        withFence(sleep.slot, machine: machine) { fence, scheduler in
          fence.cancel(
            FenceTicket(sleep.koid, sleep.sequence), scheduler: &scheduler,
            retire: { last = $0 })
        } ?? false
      if h.pointee.release() == .destroy { last = h }
      if let last { machine.retire(last) }
      return done
    }
  }

  /// Device slot `owner` is revoked or its device removed: every fence made
  /// for it wakes its waiters with DeviceLost and refuses later calls, and
  /// the slot makes no more fences until it is opened again. Costs one step
  /// per fence of this slot.
  public func disconnect<M: FenceMachine>(owner: Int, machine: M) {
    guard s.owners.indices.contains(owner) else { return }
    while true {
      let more: Bool = machine.critical {
        s.state.pointee.gate.lock()
        s.owners[owner].open = false
        let i = s.owners[owner].head
        var held = false
        if i >= 0 {
          s.owners[owner].head = s.slots[i].next
          if s.slots[i].next >= 0 { s.slots[s.slots[i].next].previous = -1 }
          s.slots[i].owner = -1
          // A fence already losing its last reference has no waiter to tell.
          held = header(i).pointee.retainIfLive()
        }
        s.state.pointee.gate.unlock()
        guard i >= 0 else { return false }
        guard held else { return true }
        let h = header(i)
        var last: UnsafePointer<ObjectHeader>? = nil
        _ = withFence(i, machine: machine) { fence, scheduler in
          fence.disconnect(scheduler: &scheduler, retire: { last = $0 })
        }
        if h.pointee.release() == .destroy { last = h }
        if let last { machine.retire(last) }
        return true
      }
      if !more { return }
    }
  }
}

private struct PoolScheduler<M: FenceMachine>: FenceScheduler {
  let pool: KernelFences
  let slot: Int
  let machine: M
  mutating func park(_ ticket: FenceTicket) {
    pool.parked(ticket, slot: slot, thread: machine.threadSlot)
    machine.blocked(thread: machine.threadSlot)
  }
  mutating func wake(_ ticket: FenceTicket, _ reason: FenceWake) {
    if let thread = pool.woken(ticket, reason) { machine.ready(thread: thread) }
  }
  mutating func donate(fence: UInt64, priority: UInt32) {
    machine.donate(fence: fence, index: slot, priority: priority)
  }
}

/// The kernel's context for the fence calls of one thread: the read view of
/// its process's handle table, the kernel's fences and the machine.
///
///     CallProviderRouter(first: FenceCalls(context), second: ...)
public struct KernelFenceContext<M: FenceMachine>: FenceCallContext {
  public let fences: KernelFences
  public let table: HandleReadView
  public let machine: M
  public init(fences: KernelFences, table: HandleReadView, machine: M) {
    self.fences = fences
    self.table = table
    self.machine = machine
  }

  public mutating func fenceCall(wait: Bool, name: UInt64, value: UInt64) -> CallResult {
    let reply = machine.critical {
      fences.call(wait: wait, name: name, value: value, table: table, machine: machine)
    }
    switch reply {
    case .ready: return CallResult()
    case .invalidHandle: return fenceStatus(2)
    case .wrongType: return fenceStatus(3)
    case .denied: return fenceStatus(4)
    case .invalidValue: return fenceStatus(1)
    case .unsupported: return fenceStatus(10)
    case .full: return fenceStatus(30)
    case .deviceRemoved: return fenceStatus(70)
    case .parked:
      let thread = machine.threadSlot
      while machine.critical({ fences.sleeping(thread: thread) }) {
        machine.park(thread: thread)
      }
      switch machine.critical({ fences.outcome(thread: thread) }) {
      case .signaled: return CallResult()
      case .cancelled: return fenceStatus(26)
      case .deviceRemoved: return fenceStatus(70)
      }
    }
  }
}
