import Synchronization
import TarwinCallKernel
import TarwinIPCChannels

/// How a ring-polling composition finds the kernel-memory buffer account of
/// the process whose ring operation is being carried out.
///
/// The account is deliberately not part of `ProcessCallState`: buffer
/// accounting is a channel composition policy, while process state belongs
/// to the call layer. Implementations must answer in bounded time and may
/// run on a dedicated polling thread before any port or handle-table lock is
/// taken. Returning zero means the operation is intentionally charged to
/// nobody; for a user process that is a composition error, not a neutral
/// fallback.
public protocol KernelRingPollAccounting {
  /// The buffer-account stamp charged for kernel memory held for `process`.
  @_semantics("tarwin.context.any")
  func bufferAccount(for process: UnsafeMutablePointer<ProcessCallState>) -> UInt64
}

/// A constant-time process-state-to-buffer-account table for kernels that
/// give every process slot its own `ChannelBufferAccounts` use.
///
/// `KernelTaskSpace` keeps process call states in one pinned slab supplied by
/// the composition. Since the states never move, the slot of a state pointer
/// can be recovered by address arithmetic; no scan, lock, allocation or
/// process-count-dependent lookup is needed. This table is the publication
/// half of that arrangement. The process-creation path publishes the stamp
/// it opened for the slot, the termination path withdraws it before the slot
/// can be reused, and polling reads the current stamp atomically.
///
/// The table does not own an account table: `ChannelBufferAccounts.open`
/// and `close` remain lifecycle operations of the account owner, while this
/// value is routing evidence. The common per-process-slot lifecycle is
/// available as `openAccount` and `closeAccount`, but compositions with a
/// job ledger or fixed bootstrap accounts can use the primitive publication
/// operations instead. A stamp withdrawn after its account was closed
/// remains visible only if the composition violated that lifecycle order;
/// charging it then fails in `ChannelBufferAccounts`, so stale slot reuse
/// cannot charge a later process. Publishing zero is the explicit uncharged
/// state.
///
/// All storage is pinned and fixed. Every operation is constant-time in the
/// number of processes, ports, channels and messages.
///
/// The production lifecycle edges are in the kernel module rather than left
/// for every composition to rediscover: `KernelObjectLifecycle` opens and
/// looks up these stamps for ordinary process contexts and withdraws them in
/// the state-pointer form of `CallMachine.terminated`, while
/// `KernelEarlyBootMachine` fails closed unless it can open the account of a
/// suspended early service before its first bootstrap channel exists. These
/// primitives remain public because kernels with a different process-slot
/// ownership shape still need to compose those edges themselves.
@safe
public struct KernelRingPollAccountTable: KernelRingPollAccounting, @unchecked Sendable {
  private let processStates: UnsafeMutableBufferPointer<ProcessCallState>
  private let stamps: ChannelSlab<Atomic<UInt64>>

  /// The number of process slots the table can route.
  public var count: Int { stamps.count }

  /// `processStates` is exactly the pinned slab handed to
  /// `KernelTaskSpace.init`. `stamps` is pinned storage of the same count,
  /// may be uninitialized, and is initialized here to the uncharged stamp.
  /// Nil when either count is zero or they differ.
  ///
  /// The process-state elements themselves are initialized and destroyed by
  /// the task space as processes come and go; only the slab address and
  /// count are used here. In particular, no process state is initialized or
  /// read through the buffer stored in this table.
  // Invariant: both buffers are the caller's pinned storage for the life of
  // every copy of this value. Only exact element starts are accepted later.
  @_semantics("tarwin.context.any")
  public init?(
    processStates: UnsafeMutableBufferPointer<ProcessCallState>,
    stamps stampStorage: UnsafeMutableBufferPointer<Atomic<UInt64>>
  ) {
    guard unsafe processStates.baseAddress != nil, !processStates.isEmpty,
      let stamps = unsafe ChannelSlab(stampStorage), stamps.count == processStates.count
    else { return nil }
    unsafe self.processStates = processStates
    self.stamps = stamps
    for slot in 0..<stamps.count {
      stamps.initialize(slot, to: Atomic<UInt64>(0))
    }
  }

  /// The process-pool slot of `process`, or nil when the pointer is outside
  /// the pinned state slab or is not the exact start of one state. The
  /// alignment check matters: `ChannelSlab.slot(of:)` deliberately serves
  /// object pools whose records are exact elements, while this table must
  /// never route an interior pointer to a neighbouring process's account.
  // Invariant: the pointer is converted to an integer and compared only; no
  // process state is dereferenced here.
  @_semantics("tarwin.context.any")
  public func slot(of process: UnsafeMutablePointer<ProcessCallState>) -> Int? {
    guard let base = unsafe processStates.baseAddress else { return nil }
    let first = UInt(bitPattern: base)
    let at = UInt(bitPattern: UnsafeRawPointer(process))
    let stride = UInt(MemoryLayout<ProcessCallState>.stride)
    guard stride != 0, at >= first else { return nil }
    let displacement = at - first
    guard displacement % stride == 0 else { return nil }
    let slot = displacement / stride
    guard unsafe slot < UInt(processStates.count), slot <= UInt(Int.max) else { return nil }
    return Int(slot)
  }

  /// Publish `account` as the stamp charged for work done for `process`.
  /// False means the process pointer is not an exact state of the slab. The
  /// store is atomic because a dedicated polling CPU can look up the account
  /// while process creation or termination publishes on another CPU.
  ///
  /// The caller serializes this with the process slot's lifecycle: publish
  /// after the slot becomes that process and before a polling CPU can carry
  /// out its ring work, and withdraw before the slot can be reused.
  // Invariant: `slot` came from exact pinned-slab arithmetic, so it indexes
  // both same-count slabs.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func publish(
    process: UnsafeMutablePointer<ProcessCallState>, account: UInt64
  ) -> Bool {
    guard let slot = unsafe slot(of: process) else { return false }
    stamps[slot].store(account, ordering: .releasing)
    return true
  }

  /// Remove the routing for `process` and answer the stamp it carried, zero
  /// when it was uncharged, never published or already withdrawn. The caller
  /// normally closes a nonzero answer in `ChannelBufferAccounts`; this table
  /// does not do so itself because account ownership belongs to the
  /// composition's process lifecycle.
  // Invariant: as for `publish`. The atomic exchange is the withdrawal edge;
  // a concurrent lookup either receives the old stamp before it or zero after.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func withdraw(process: UnsafeMutablePointer<ProcessCallState>) -> UInt64 {
    guard let slot = unsafe slot(of: process) else { return 0 }
    return stamps[slot].exchange(0, ordering: .acquiringAndReleasing)
  }

  /// Open the per-slot use of `accounts` for `process` and publish it.
  /// This is the common kernel arrangement in which the process-state slot
  /// and the `ChannelBufferAccounts` slot are the same number. Nil means the
  /// process pointer is outside this table, the slot is outside `accounts`,
  /// or the account slot's generation space is exhausted; the publication is
  /// then absent or zero, never a stamp of the wrong slot.
  ///
  /// The process lifecycle may open a state slot only once, and must
  /// withdraw or close the previous publication before the slot is reused.
  /// Opening twice would strand the first use's charged bytes, so that
  /// composition error is a precondition failure rather than a quiet account
  /// leak.
  // Invariant: `accounts` outlives every stamp published from it. Lifecycle
  // serialization is the caller's contract; the atomic publication itself
  // needs no further locking.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func openAccount(
    for process: UnsafeMutablePointer<ProcessCallState>, in accounts: ChannelBufferAccounts
  ) -> UInt64? {
    guard let slot = unsafe slot(of: process), slot < accounts.count else { return nil }
    precondition(
      stamps[slot].load(ordering: .acquiring) == 0,
      "process ring-polling buffer account opened twice")
    guard let stamp = accounts.open(slot) else {
      stamps[slot].store(0, ordering: .releasing)
      return nil
    }
    stamps[slot].store(stamp, ordering: .releasing)
    return stamp
  }

  /// Withdraw the publication of `process` and close that stamp in
  /// `accounts`. False means the process is outside this table or had no
  /// charged publication. Withdrawal comes first so new polling lookups
  /// immediately see the uncharged stamp; a lookup that already held the
  /// stamp races with `close` and fails there because the use ended.
  // Invariant: as for `openAccount`; the account table must be the one the
  // stamp was opened in. A corrupt foreign stamp is outside this contract.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func closeAccount(
    for process: UnsafeMutablePointer<ProcessCallState>, in accounts: ChannelBufferAccounts
  ) -> Bool {
    guard let slot = unsafe slot(of: process), slot < accounts.count else { return false }
    let stamp = stamps[slot].exchange(0, ordering: .acquiringAndReleasing)
    guard stamp != 0 else { return false }
    accounts.close(stamp)
    return true
  }

  /// The currently published stamp of `process`, zero when the pointer is
  /// not a state of the slab or no charged account is published. The answer
  /// is evidence at one atomic instant; the lifecycle publication protocol
  /// above is what makes it exact for a live ring operation.
  // Invariant: as for `publish`; the atomic word is the complete routing
  // state, so no second field can be read inconsistently.
  @_semantics("tarwin.context.any")
  public func bufferAccount(for process: UnsafeMutablePointer<ProcessCallState>) -> UInt64 {
    guard let slot = unsafe slot(of: process) else { return 0 }
    return stamps[slot].load(ordering: .acquiring)
  }
}
