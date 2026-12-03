/// Tarwin §18.3 remote function calls: one CPU asks another to run a
/// routine. Each CPU owns one `KernelRemoteCallQueue`; any CPU posts a
/// caller-owned `KernelRemoteCall` to it and, when told to, sends the target
/// the architecture's remote-call IPI; the target's interrupt handler drains
/// the queue. Nothing here allocates, sleeps, takes a lock or masks
/// interrupts, so posting is legal in every context, including from an
/// interrupt handler that interrupted another post on the same CPU.

/// One request, embedded in a pinned object its sender owns. The sender may
/// not move, reuse or free it between a successful `post` and `isIdle`
/// becoming true again; the queue never touches it after that.
public struct KernelRemoteCall: ~Copyable {
  fileprivate static let idle: UInt32 = 0
  fileprivate static let pending: UInt32 = 1

  /// The next older request of the target's queue; owned by the sender while
  /// claiming and by the queue from the push until completion.
  // Invariant: the cell starts as nil; no pointer is formed or dereferenced.
  fileprivate let next = unsafe KernelAtomicRawPointer()
  fileprivate let state = KernelAtomicUInt32(KernelRemoteCall.idle)
  fileprivate let routine = KernelAtomicUInt64(0)
  fileprivate let argument = KernelAtomicUInt64(0)

  @_semantics("tarwin.context.any")
  public init() {}

  /// True when the request is not posted: never posted, or its routine has
  /// returned on the target. A sender that waits for its call spins on this
  /// (with interrupts able to reach it, so that it still answers calls made
  /// to its own CPU); everything the routine wrote is visible once it is true.
  @_semantics("tarwin.context.any")
  public borrowing func isIdle() -> Bool {
    state.loadAcquire() == Self.idle
  }
}

public enum KernelRemoteCallPost: Equatable, Sendable {
  /// The request is still posted from an earlier use; nothing changed.
  case busy
  /// The request is on the target's queue. `interruptTarget` is true exactly
  /// when the queue was empty before it: the sender must then send the
  /// remote-call IPI. When false an earlier sender's IPI is still due and
  /// the drain it causes runs this request too.
  case queued(interruptTarget: Bool)
}

/// One CPU's incoming remote calls: a lock-free multi-producer stack that the
/// owning CPU detaches whole and runs oldest first.
public struct KernelRemoteCallQueue: ~Copyable {
  // Invariant: the cell starts as nil; no pointer is formed or dereferenced.
  private let head = unsafe KernelAtomicRawPointer()

  @_semantics("tarwin.context.any")
  public init() {}

  // Invariant: the pointer is compared with nil and never dereferenced.
  @_semantics("tarwin.context.any")
  public borrowing func isEmpty() -> Bool {
    unsafe head.loadAcquire() == nil
  }

  /// Post `call` with an opaque routine identity and argument; the
  /// composition that drains the queue gives the two words their meaning.
  /// One compare-exchange per attempt, repeated only while other senders win.
  // Invariant: The caller of this `@unsafe` function vouches that `call` is an
  // initialized `KernelRemoteCall` pinned until it is idle again. The claim
  // below gives this sender exclusive use of its words until the push
  // publishes them; after the push only the draining CPU reads them.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func post(
    _ call: UnsafeMutablePointer<KernelRemoteCall>, routine: UInt64, argument: UInt64
  ) -> KernelRemoteCallPost {
    guard
      unsafe call.pointee.state.compareExchangeAcqRel(
        expected: KernelRemoteCall.idle, desired: KernelRemoteCall.pending
      ).exchanged
    else { return .busy }
    unsafe call.pointee.routine.storeRelaxed(routine)
    unsafe call.pointee.argument.storeRelaxed(argument)
    let node = UnsafeMutableRawPointer(call)
    var older = unsafe head.loadRelaxed()
    while true {
      unsafe call.pointee.next.storeRelaxed(older)
      let result = unsafe head.compareExchangeAcqRel(expected: older, desired: node)
      if unsafe result.exchanged { return unsafe .queued(interruptTarget: older == nil) }
      unsafe older = result.original
    }
  }

  /// Run every posted request, oldest first, and return how many ran. Only
  /// the CPU that owns the queue calls this, from its remote-call interrupt
  /// (or, for a call to itself, directly). A request posted after the queue
  /// is detached is not run by this drain; its sender saw an empty queue and
  /// sends its own IPI. `run` receives the routine identity and argument.
  // Invariant: Every pointer read from `head` or a `next` link was pushed by
  // `post`, whose caller pinned that request until it is idle. The exchange
  // detaches the whole list, so this CPU alone owns each request from then
  // until the release store of `idle`; a request's link and words are read
  // before that store and the request is not touched after it.
  @_semantics("tarwin.context.any")
  public borrowing func drain(_ run: (_ routine: UInt64, _ argument: UInt64) -> Void) -> Int {
    var newest = unsafe head.exchangeAcqRel(nil)
    var oldest: UnsafeMutableRawPointer? = nil
    while let node = unsafe newest {
      let call = unsafe node.assumingMemoryBound(to: KernelRemoteCall.self)
      unsafe newest = unsafe call.pointee.next.loadRelaxed()
      unsafe call.pointee.next.storeRelaxed(oldest)
      unsafe oldest = unsafe node
    }
    var count = 0
    while let node = unsafe oldest {
      let call = unsafe node.assumingMemoryBound(to: KernelRemoteCall.self)
      unsafe oldest = unsafe call.pointee.next.loadRelaxed()
      let routine = unsafe call.pointee.routine.loadRelaxed()
      let argument = unsafe call.pointee.argument.loadRelaxed()
      run(routine, argument)
      unsafe call.pointee.state.storeRelease(KernelRemoteCall.idle)
      count += 1
    }
    return count
  }
}
