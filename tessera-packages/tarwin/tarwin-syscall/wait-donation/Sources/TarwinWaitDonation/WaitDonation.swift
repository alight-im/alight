import TarwinSched
import TarwinSync

/// What the donation graph asks of the scheduler composition. Threads are
/// named by the identifier a priority-inheritance word carries in its low 31
/// bits (Tarwin §15.2), the namespace of `CallMachine.liveOwner32`; the
/// composition maps one to its run queue.
///
/// Both run under the graph's lock, which nests inside a wait table's bucket
/// lock: they take only the scheduler's own locks, do not sleep and do not
/// re-enter a wait table or the graph.
public protocol DonationScheduler {
  /// The class `thread` runs at by itself (`SchedClass`), or nil when no
  /// such thread is alive.
  @_semantics("tarwin.context.any") func baseClass(of thread: UInt64) -> UInt8?
  /// Run `thread` at `inherited` for as long as its waiters lend it, or at
  /// its own class again when `inherited` is nil
  /// (`SchedulerHeart.propagateQoS` on the CPU the thread is resident on).
  /// It is called for a thread whose `baseClass` was just answered.
  @_semantics("tarwin.context.any") func lend(_ thread: UInt64, class inherited: UInt8?)
}

extension LockClass {
  /// The donation graph's lock: inside a wait table's bucket lock, outside
  /// the scheduler's.
  public static var waitDonation: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(23) }
  }
}

/// The graph and its lock, in a cell the caller pins. `WaitDonation` fills
/// it; nothing else reads it.
public struct WaitDonationState: ~Copyable {
  fileprivate let lock = KernelSpinLock(class: .waitDonation)
  fileprivate var graph: WaitPropagation

  // Invariant: Passes the three buffers to `WaitPropagation`, whose
  // `@unsafe` initializer takes the promise `WaitDonation.init` took from
  // its own caller.
  @_semantics("tarwin.context.any")
  fileprivate init(
    edges: UnsafeMutableBufferPointer<WaitPropagationSlot>,
    waiterIndex: UnsafeMutableBufferPointer<Int>,
    ownerIndex: UnsafeMutableBufferPointer<Int>
  ) {
    graph = unsafe WaitPropagation(
      storage: edges, waiterIndex: waiterIndex, ownerIndex: ownerIndex)
  }
}

/// The kernel's one wait-propagation graph with the scheduler behind it: a
/// thread that waits for another lends it its class until the wait ends,
/// through any chain of waits (Tarwin §12.2 rule 3), and the owner named by
/// a 32-bit wait word is such a thread (§15.2).
///
/// Every kind of wait shares the graph, so a chain may cross kinds: a thread
/// blocked on a wait word whose owner is blocked on a kernel mutex raises
/// the mutex's holder. A change costs the length of the chain it sits on and
/// the waiters that reach that chain, never the number of threads or of
/// other waits.
///
/// What is lent is the class. A deadline thread's reservation is not lent
/// through a wait: its waiters' owner runs in the interactive class, the
/// highest a wait can give (the scheduler's graph carries classes only;
/// decision EX-150).
@safe
public struct WaitDonation: ~Copyable, @unchecked Sendable {
  private let state: UnsafeMutablePointer<WaitDonationState>
  private let threads: UnsafeMutableBufferPointer<UInt64>

  /// `edges` holds one wait per thread that can wait and the two indexes a
  /// power-of-two count at least as large; `threads` holds one word per
  /// thread slot of the wait tables. Nil when the graph could not index its
  /// edges, so a kernel never runs with donation silently off.
  // Invariant: The caller's promise, taken once: `state` is uninitialized
  // storage for one value, the four buffers are initialized, none aliases
  // another, all are pinned and outlive this value, and all are reached only
  // through it. `state` is initialized here before anything reads it.
  @_semantics("tarwin.context.any")
  public init?(
    state: UnsafeMutablePointer<WaitDonationState>,
    edges: UnsafeMutableBufferPointer<WaitPropagationSlot>,
    waiterIndex: UnsafeMutableBufferPointer<Int>,
    ownerIndex: UnsafeMutableBufferPointer<Int>,
    threads: UnsafeMutableBufferPointer<UInt64>
  ) {
    guard !edges.isEmpty, !threads.isEmpty,
      waiterIndex.count >= edges.count, ownerIndex.count >= edges.count,
      waiterIndex.count & (waiterIndex.count - 1) == 0,
      ownerIndex.count & (ownerIndex.count - 1) == 0
    else { return nil }
    unsafe state.initialize(
      to: WaitDonationState(edges: edges, waiterIndex: waiterIndex, ownerIndex: ownerIndex))
    unsafe self.state = state
    unsafe self.threads = threads
    for slot in threads.indices { unsafe threads[slot] = 0 }
  }

  /// The class the graph carries for a thread: its own, and for a deadline
  /// thread the interactive class. A thread that is gone is the lowest
  /// class, so a chain through it still reaches the threads beyond it.
  @_semantics("tarwin.context.any")
  private static func carried(_ base: UInt8?) -> UInt8 {
    guard let base, base >= SchedClass.background else { return SchedClass.background }
    return base > SchedClass.interactive ? SchedClass.interactive : base
  }

  /// Tell the scheduler the class of every thread from `first` along the
  /// chain of waits it sits on.
  // Invariant: `state` is the cell the initializer filled; the caller holds
  // its lock.
  @_semantics("tarwin.context.any")
  private func settle<S: DonationScheduler>(from first: UInt64, _ scheduler: S) {
    _ = unsafe state.pointee.graph.forEachPropagationUpdate(
      from: first,
      baseClass: { Self.carried(scheduler.baseClass(of: $0)) },
      body: { thread, propagated in
        if let base = scheduler.baseClass(of: thread) {
          scheduler.lend(thread, class: propagated > base ? propagated : nil)
        }
        return true
      })
  }

  /// `waiter` began to wait for `owner`. False when nothing is lent: the
  /// owner is the waiter itself or is not alive, or the graph is full (it
  /// holds one wait per thread, so a correctly sized graph never is).
  // Invariant: `state` is the cell the initializer filled; its graph is
  // changed only between `lock` and `unlock` of its lock.
  @discardableResult
  @_semantics("tarwin.context.any")
  public func begin<S: DonationScheduler>(
    _ channel: WaitPropagationChannel, waiter: UInt64, owner: UInt64, scheduler: S
  ) -> Bool {
    guard waiter != 0, owner != 0, waiter != owner else { return false }
    unsafe state.pointee.lock.lock()
    defer { unsafe state.pointee.lock.unlock() }
    guard let waiterBase = scheduler.baseClass(of: waiter),
      let ownerBase = scheduler.baseClass(of: owner),
      unsafe state.pointee.graph.begin(
        channel, waiter: waiter, owner: owner, waiterClass: Self.carried(waiterBase),
        ownerClass: Self.carried(ownerBase)) != nil
    else { return false }
    settle(from: owner, scheduler)
    return true
  }

  /// The wait `begin` recorded has ended, however it ended. False when no
  /// such wait was recorded.
  // Invariant: `state` is the cell the initializer filled; its graph is
  // changed only between `lock` and `unlock` of its lock.
  @discardableResult
  @_semantics("tarwin.context.any")
  public func end<S: DonationScheduler>(
    _ channel: WaitPropagationChannel, waiter: UInt64, owner: UInt64, scheduler: S
  ) -> Bool {
    guard waiter != 0, owner != 0 else { return false }
    unsafe state.pointee.lock.lock()
    defer { unsafe state.pointee.lock.unlock() }
    guard unsafe state.pointee.graph.end(channel, waiter: waiter, owner: owner)
    else { return false }
    settle(from: owner, scheduler)
    return true
  }

  /// The class `thread` runs at by itself changed (`Thread.setQos`, a job's
  /// QoS ceiling): what it lends while it waits and what it is lent follow.
  /// Call it after the scheduler has the new class.
  // Invariant: `state` is the cell the initializer filled; its graph is
  // changed only between `lock` and `unlock` of its lock.
  @_semantics("tarwin.context.any")
  public func classChanged<S: DonationScheduler>(of thread: UInt64, scheduler: S) {
    guard thread != 0 else { return }
    unsafe state.pointee.lock.lock()
    defer { unsafe state.pointee.lock.unlock() }
    _ = unsafe state.pointee.graph.reclassify(
      waiter: thread, to: Self.carried(scheduler.baseClass(of: thread)))
    settle(from: thread, scheduler)
  }

  /// A wait table reported a change (`CallMachine.schedule`). `thread` is
  /// the calling thread, which a `block` puts to sleep; a `move` or a
  /// `ready` names the sleeper by its ticket and may come from any thread.
  /// Runs under the table's bucket lock, as the table calls it. A wait with
  /// no owner (a 64-bit word, an object wait, a sleep) takes no lock here.
  // Invariant: `threads` is the buffer the initializer took, indexed only
  // by a slot compared with its count. A slot's word is written and read
  // under the bucket lock its sleeper is queued under, which every change
  // to that sleeper holds.
  @_semantics("tarwin.context.any")
  public func apply<S: DonationScheduler>(
    _ change: AddressChange, thread: UInt64, scheduler: S
  ) {
    switch change {
    case .block(let ticket, _, let owner):
      guard unsafe UInt(bitPattern: ticket.slot) < UInt(bitPattern: threads.count) else { return }
      unsafe threads[ticket.slot] = thread
      if owner != 0 { begin(.waitOnAddress, waiter: thread, owner: owner, scheduler: scheduler) }
    case .move(let ticket, _, _, let oldOwner, let newOwner):
      guard unsafe UInt(bitPattern: ticket.slot) < UInt(bitPattern: threads.count) else { return }
      let waiter = unsafe threads[ticket.slot]
      if oldOwner == newOwner { return }
      if oldOwner != 0 {
        end(.waitOnAddress, waiter: waiter, owner: oldOwner, scheduler: scheduler)
      }
      if newOwner != 0 {
        begin(.waitOnAddress, waiter: waiter, owner: newOwner, scheduler: scheduler)
      }
    case .ready(let ticket, _, let owner, _):
      guard owner != 0,
        unsafe UInt(bitPattern: ticket.slot) < UInt(bitPattern: threads.count)
      else { return }
      end(.waitOnAddress, waiter: unsafe threads[ticket.slot], owner: owner, scheduler: scheduler)
    }
  }
}
