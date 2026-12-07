import Synchronization
import TarwinCallKernel
import TarwinCounterCalls
import TarwinCounters
import TarwinObject
import TarwinSync
import TarwinSyscall
import TarwinTrace

/// What the performance-session calls need from the kernel besides the call
/// machine (Tarwin §28.3): the counters of the CPU the caller runs on, and
/// the remote call a stop sends to the CPUs still counting for a session.
public protocol CounterCallMachine: CallMachine {
  associatedtype Hardware: CounterHardware
  /// Run `body` on the counters of the calling CPU with interrupts masked,
  /// so neither the context switch nor the unit's overflow interrupt runs
  /// on them meanwhile. No lock is held around the body.
  func withCpuCounters<R>(_ body: (inout CpuCounters<Hardware>) -> R) -> R
  /// Make every other online CPU run `CpuCounters.reap` and return when
  /// each has. Called inside `withCpuCounters`, with no lock held.
  func reapCountersElsewhere()
}

/// The outcome of resolving and serializing one PMU overflow sample.
///
/// `owner` is the creating owner recorded in the live session object when
/// the token resolves; it is zero when no live sampling session owned the
/// token. `write.wakeReader` says the stored sample consumed the sample
/// ring's reader-sleeping indication. The interrupt composition uses token
/// and owner only for wake routing; they never become user-visible sample
/// evidence by themselves.
public struct KernelCounterSampleWrite: Equatable, Sendable {
  public let token: UInt64
  public let owner: UInt64
  public let write: PerformanceSampleRingWrite

  public init(token: UInt64, owner: UInt64, write: PerformanceSampleRingWrite) {
    self.token = token
    self.owner = owner
    self.write = write
  }
}

/// The space's record for one PerformanceSession object.
@safe
public struct PerformanceSessionRecord: ~Copyable {
  // The session, owned by whoever holds `busy`; nil in a free slot.
  fileprivate var session: PerformanceSession? = nil
  // The persistent producing end of the session's TPSR transport when its
  // creation requested sampling. Keeping the producer here preserves its
  // multi-CPU writer admission state; reconstructing one per overflow would
  // silently reset that state.
  fileprivate var sampleProducer: PerformanceSampleRingProducer? = nil
  // The kernel reference keeping the sample ring's Memory object alive.
  fileprivate var sampleRingHeader: UnsafePointer<ObjectHeader>? = nil
  // One call at a time works on the session. A second is refused, never
  // made to wait: the holder may be inside a remote call to every CPU.
  fileprivate let busy = Atomic<Bool>(false)
  // Under the gate: the free, retired or grace chain, and the work chain.
  fileprivate var next = -1
  fileprivate var workNext = -1
  fileprivate var dead = false
}

/// The kernel's storage for PerformanceSession objects (Tarwin §28.3).
///
/// Nothing is allocated. Objects come from a fixed pool: creating one takes
/// a slot from a free chain, and an object is found from its header address
/// by arithmetic, so no operation's cost grows with the number of sessions.
///
/// Destruction is deferred. `destroy` is what the kernel's `CallMachine`
/// hook calls for a `PerformanceSession` header; it runs under whatever
/// locks the releasing path holds, so it only puts the object on a chain of
/// pending work. `settle` carries the work out with no lock held: the
/// session stops counting, its counters are freed (OB-031) and its slot is
/// retired. Every performance-session call settles first; the kernel also
/// calls `settle` after a handle close and from the timer tick while
/// `pendingCount` is nonzero. A retired slot returns to the pool only after
/// every handle lookup that could still see its header has left the object
/// space's read epoch (`reclaim`).
///
/// The gate is a leaf lock held for a few stores; the counters are never
/// touched under it.
@safe
public struct KernelCounterSpace: ~Copyable, @unchecked Sendable {
  /// The rights of a new PerformanceSession handle: `write` starts and
  /// stops, `read` reads.
  public static var sessionRights: UInt64 {
    TarwinRights.duplicate | TarwinRights.transfer | TarwinRights.read | TarwinRights.write
      | TarwinRights.inspect
  }

  /// The rights of the owner-visible Memory handle to a sample ring. The
  /// owner and the trace service may duplicate or transfer read access and
  /// map it, but no user handle can write the kernel-backed transport or
  /// manage away its canonical header.
  public static var sampleRingRights: UInt64 {
    TarwinRights.duplicate | TarwinRights.transfer | TarwinRights.read | TarwinRights.map
      | TarwinRights.inspect
  }

  public let objects: UnsafePointer<KernelObjectSpace>
  let koids: UnsafePointer<KoidSource>
  let resources: UnsafePointer<ResourceDirectory>
  let sampleIndex: UnsafePointer<KernelCounterSampleIndex>?
  public let sampleRingCapacity: UInt64
  private let records: CounterSlab<PerformanceSessionRecord>
  private let headers: CounterSlab<ObjectHeader>
  private let gate = KernelSpinLock()
  private let freeHead = Atomic<Int>(-1)
  private let workHead = Atomic<Int>(-1)
  private let retiredHead = Atomic<Int>(-1)
  private let graceHead = Atomic<Int>(-1)
  private let graceTicket = Atomic<UInt64>(0)
  private let live = Atomic<Int>(0)
  private let pending = Atomic<Int>(0)
  private let retired = Atomic<Int>(0)

  /// `objects`, `koids` and `resources` (the sealed directory the task
  /// space is bound to) are pinned for the kernel's life. `records` and
  /// `headers` are uninitialized pinned storage of one length, the most
  /// sessions that exist at once, which the space alone touches from now.
  // Invariant: The caller's promises above, taken once.
  @_semantics("tarwin.context.any")
  public init?(
    objects: UnsafePointer<KernelObjectSpace>, koids: UnsafePointer<KoidSource>,
    resources: UnsafePointer<ResourceDirectory>,
    records: UnsafeMutableBufferPointer<PerformanceSessionRecord>,
    headers: UnsafeMutableBufferPointer<ObjectHeader>,
    sampleIndex: UnsafePointer<KernelCounterSampleIndex>? = nil,
    sampleRingCapacity: UInt64 = 4096
  ) {
    guard let records = unsafe CounterSlab(records), let headers = unsafe CounterSlab(headers),
      records.count == headers.count,
      PerformanceSampleRingLayout.validCapacity(sampleRingCapacity)
    else { return nil }
    unsafe self.objects = objects
    unsafe self.koids = koids
    unsafe self.resources = resources
    unsafe self.sampleIndex = sampleIndex
    self.sampleRingCapacity = sampleRingCapacity
    self.records = records
    self.headers = headers
    var slot = records.count - 1
    while slot >= 0 {
      records.initialize(slot, to: PerformanceSessionRecord())
      records[slot].next = freeHead.load(ordering: .relaxed)
      freeHead.store(slot, ordering: .relaxed)
      slot -= 1
    }
  }

  /// The sessions that exist.
  public var sessionCount: Int { live.load(ordering: .relaxed) }
  /// The destroyed sessions `settle` has yet to stop.
  public var pendingCount: Int { pending.load(ordering: .relaxed) }
  /// The destroyed sessions whose slots `reclaim` has yet to return.
  public var retiredCount: Int { retired.load(ordering: .relaxed) }

  /// Whether `header` is one of the space's objects. The address is only
  /// compared.
  public func owns(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    unsafe headers.slot(of: UnsafeRawPointer(header)) != nil
  }

  /// Make the object of `session` and return its header, holding the
  /// creator's reference. Nil when the pool is empty.
  // Invariant: `koids` is the pinned source the initializer was promised;
  // the slot is the caller's alone until its header is published.
  func create(
    _ session: consuming PerformanceSession, ownerJob: UInt64,
    sampleRing: CounterSampleRingAllocation? = nil
  ) -> UnsafePointer<ObjectHeader>? {
    var sampleMemory: PerformanceSampleRingMemory? = nil
    if let sampleRing {
      guard let memory = unsafe PerformanceSampleRingMemory(
        region: sampleRing.region, capacity: sampleRing.capacity)
      else { return nil }
      sampleMemory = memory
    }
    guard
      let header = unsafe ObjectHeader(
        source: koids.pointee, ownerJob: ownerJob, kind: TarwinKind.performanceSession,
        maximumRights: Self.sessionRights)
    else { return nil }
    gate.lock()
    let slot = freeHead.load(ordering: .relaxed)
    guard slot != -1 else {
      gate.unlock()
      return nil
    }
    freeHead.store(records[slot].next, ordering: .relaxed)
    records[slot].next = -1
    records[slot].workNext = -1
    records[slot].dead = false
    gate.unlock()
    headers.initialize(slot, to: header)
    records[slot].session = consume session
    if let sampleMemory, let sampleRing {
      records[slot].sampleProducer = PerformanceSampleRingProducer(memory: sampleMemory)
      unsafe records[slot].sampleRingHeader = sampleRing.header
    }
    records[slot].busy.store(false, ordering: .releasing)
    live.wrappingAdd(1, ordering: .relaxed)
    return unsafe UnsafePointer(headers.address(slot))
  }

  /// The last reference to `header` has gone (the `CallMachine.destroy`
  /// hook). False when the object is not this space's. Only queues.
  // Invariant: The address is only located in the slab.
  public func destroy(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return false }
    gate.lock()
    if !records[slot].dead {
      records[slot].dead = true
      records[slot].workNext = workHead.load(ordering: .relaxed)
      workHead.store(slot, ordering: .relaxed)
      pending.wrappingAdd(1, ordering: .relaxed)
    }
    gate.unlock()
    return true
  }

  /// Stop the sessions destroyed since the last call and retire their
  /// slots. Called with no lock held and interrupts enabled; one compare
  /// when there is nothing to do.
  public func settle<M: CounterCallMachine>(machine: M) {
    guard pending.load(ordering: .acquiring) != 0 else { return }
    while true {
      gate.lock()
      let slot = workHead.load(ordering: .relaxed)
      if slot != -1 { workHead.store(records[slot].workNext, ordering: .relaxed) }
      gate.unlock()
      guard slot != -1 else { return }
      // No reference is left, so no call holds the session; a call that
      // was finishing has released it before dropping its reference.
      if var session = records[slot].session.take() {
        let token = session.hardware
        machine.withCpuCounters { cpu in
          _ = performanceSessionDestroyed(
            &session, on: &cpu, elsewhere: { machine.reapCountersElsewhere() })
        }
        if token != 0, let sampleIndex = unsafe sampleIndex {
          unsafe sampleIndex.pointee.withdraw(token: token)
        }
      }
      // Dropping the persistent producer ends kernel writes before the
      // transport's kernel reference can be released. The owner may keep a
      // user handle and therefore the Memory object itself alive; this is
      // only the session's writing reference.
      if let producer = records[slot].sampleProducer.take() {
        _ = consume producer
      }
      if let ring = unsafe records[slot].sampleRingHeader {
        unsafe records[slot].sampleRingHeader = nil
        if unsafe ring.pointee.release() == .destroy { unsafe machine.destroy(ring) }
      }
      gate.lock()
      records[slot].next = retiredHead.load(ordering: .relaxed)
      retiredHead.store(slot, ordering: .relaxed)
      gate.unlock()
      retired.wrappingAdd(1, ordering: .relaxed)
      live.wrappingSubtract(1, ordering: .relaxed)
      pending.wrappingSubtract(1, ordering: .releasing)
    }
  }

  /// Drive the read epoch: return the destroyed objects whose readers have
  /// all left to the pool, then start a grace period for those destroyed
  /// since. Call it from a timer tick or an idle CPU while `retiredCount`
  /// is nonzero. Returns the number returned.
  // Invariant: `objects` is the pinned object space the initializer was
  // promised; chain links are object slots.
  @discardableResult
  public func reclaim() -> Int {
    guard retired.load(ordering: .acquiring) != 0 else { return 0 }
    var freed = 0
    gate.lock()
    let ticket = graceTicket.load(ordering: .relaxed)
    if ticket != 0, unsafe objects.pointee.reclaimer.domain.finishGracePeriod(ticket) {
      var slot = graceHead.load(ordering: .relaxed)
      while slot != -1 {
        let next = records[slot].next
        records[slot].next = freeHead.load(ordering: .relaxed)
        freeHead.store(slot, ordering: .relaxed)
        freed += 1
        slot = next
      }
      graceHead.store(-1, ordering: .relaxed)
      graceTicket.store(0, ordering: .relaxed)
    }
    if graceTicket.load(ordering: .relaxed) == 0, retiredHead.load(ordering: .relaxed) != -1,
      let next = unsafe objects.pointee.reclaimer.domain.beginGracePeriod()
    {
      graceHead.store(retiredHead.load(ordering: .relaxed), ordering: .relaxed)
      retiredHead.store(-1, ordering: .relaxed)
      graceTicket.store(next, ordering: .relaxed)
    }
    gate.unlock()
    if freed != 0 { retired.wrappingSubtract(freed, ordering: .relaxed) }
    return freed
  }

  /// Publish a counter token started for the session in object slot
  /// `sessionSlot`. Publication happens before the token can be adopted by
  /// another CPU; failure means the direct index is absent or already
  /// inconsistent and the start must not be treated as sample-capable.
  func publishSampling(token: UInt64, sessionSlot: Int) -> Bool {
    guard token != 0, let sampleIndex = unsafe sampleIndex else { return false }
    return unsafe sampleIndex.pointee.publish(token: token, sessionSlot: sessionSlot)
  }

  /// Withdraw one stopped counter token. It is harmless for a session with
  /// no sample transport: the index simply has no association to remove.
  func withdrawSampling(token: UInt64) {
    guard token != 0, let sampleIndex = unsafe sampleIndex else { return }
    unsafe sampleIndex.pointee.withdraw(token: token)
  }

  /// Run `body` on the session and persistent sample-ring producer that own
  /// the live counter `token`. Nil means the token is not published, its
  /// session has no transport, or the object is busy. The counter interrupt
  /// never waits for the object or mutates ring memory outside that
  /// exclusion; once object admission succeeds, writer collision and
  /// backpressure loss remain explicit ring evidence.
  // Invariant: The caller is in the architecture counter-overflow path and
  // supplies a token the PMU still owns. `busy` bounds access to the object
  // record; no slot is recycled while that exclusion is held.
  public func withSamplingSession<R>(
    token: UInt64,
    _ body: (inout PerformanceSession, inout PerformanceSampleRingProducer) -> R
  ) -> R? {
    guard let sampleIndex = unsafe sampleIndex,
      let found = unsafe sampleIndex.pointee.sessionSlot(for: token),
      found < records.count
    else { return nil }
    let slot = found
    guard records[slot].busy.compareExchange(
      expected: false, desired: true, ordering: .acquiringAndReleasing
    ).exchanged else { return nil }
    defer { records[slot].busy.store(false, ordering: .releasing) }
    guard var session = records[slot].session.take() else { return nil }
    guard var producer = records[slot].sampleProducer.take() else {
      records[slot].session = consume session
      return nil
    }
    let value = body(&session, &producer)
    records[slot].sampleProducer = consume producer
    records[slot].session = consume session
    return value
  }

  /// Serialize one architecture counter-overflow sample into the transport
  /// owned by the session that started `token`. The token carries no session
  /// pointer through the PMU; the direct published index resolves it in
  /// bounded time, and object admission is the same nonwaiting exclusion as
  /// a system call. The kernel overflow is object authority rather than a
  /// user call, so the session writer is authorized as its creator/owner.
  /// `callerPC` is the interrupted instruction used when no statistical
  /// profiling extension supplied `precise`.
  // Invariant: The caller is the architecture counter-overflow path, with
  // `scratch` pinned kernel memory at least one maximum sample record; the
  // frame and shadow iterators are architecture-validated and bounded.
  @_semantics("tarwin.context.any")
  public func performanceOverflowSampleDetailed(
    token: UInt64, cpu: UInt64, monotonicNanos: UInt64, target: UInt64,
    precise: PreciseSample?, interruptedPC: UInt64,
    framePointer: Bool, shadowStack: Bool, firstFrame: UInt64,
    targetInScope: (CounterScope, UInt64, UInt64) -> Bool,
    frameStep: (UInt64) -> (next: UInt64, pc: UInt64)?,
    shadowPC: (UInt64) -> UInt64?,
    scratch: UnsafeMutableRawBufferPointer
  ) -> KernelCounterSampleWrite {
    guard let source = performanceSampleSource(
      precise, interruptedPC: interruptedPC, framePointer: framePointer,
      shadowStack: shadowStack)
    else {
      return KernelCounterSampleWrite(
        token: token, owner: 0, write: PerformanceSampleRingWrite(.invalid))
    }
    let sampled = withSamplingSession(token: token) { session, producer in
      (
        owner: session.owner,
        write: unsafe producer.publishSessionSampleDetailed(
          session, caller: session.owner, monotonicNanos: monotonicNanos, target: target,
          targetInScope: targetInScope, backend: source.backend,
          capabilities: source.capabilities, sampledPC: source.sampledPC,
          firstFrame: firstFrame, frameStep: frameStep, shadowPC: shadowPC,
          scratch: scratch, cpu: cpu)
      )
    }
    guard let sampled else {
      return KernelCounterSampleWrite(
        token: token, owner: 0, write: PerformanceSampleRingWrite(.noSample))
    }
    return KernelCounterSampleWrite(token: token, owner: sampled.owner, write: sampled.write)
  }

  /// Serialize one overflow sample and discard only its session/wake routing
  /// facts. Architecture compositions that can wake sample-ring readers use
  /// `performanceOverflowSampleDetailed`.
  public func performanceOverflowSample(
    token: UInt64, cpu: UInt64, monotonicNanos: UInt64, target: UInt64,
    precise: PreciseSample?, interruptedPC: UInt64,
    framePointer: Bool, shadowStack: Bool, firstFrame: UInt64,
    targetInScope: (CounterScope, UInt64, UInt64) -> Bool,
    frameStep: (UInt64) -> (next: UInt64, pc: UInt64)?,
    shadowPC: (UInt64) -> UInt64?,
    scratch: UnsafeMutableRawBufferPointer
  ) -> PerformanceSampleRingWriteResult {
    performanceOverflowSampleDetailed(
      token: token, cpu: cpu, monotonicNanos: monotonicNanos, target: target,
      precise: precise, interruptedPC: interruptedPC,
      framePointer: framePointer, shadowStack: shadowStack, firstFrame: firstFrame,
      targetInScope: targetInScope, frameStep: frameStep, shadowPC: shadowPC,
      scratch: scratch).write.result
  }

  /// Run `body` on the session of `header`, which the caller holds a
  /// reference to, as the only call working on it. Nil when the header is
  /// not this space's or another call holds the session. The object slot is
  /// exposed to the caller only for publishing the counter token the call
  /// starts; it is never a handle or user-visible identity.
  // Invariant: The address is only located in the slab; the reference keeps
  // the slot from being recycled and `busy` makes the access exclusive.
  func withSession<R>(
    _ header: UnsafePointer<ObjectHeader>, _ body: (Int, Bool, inout PerformanceSession) -> R
  ) -> R? {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)),
      records[slot].busy.compareExchange(
        expected: false, desired: true, ordering: .acquiringAndReleasing
      ).exchanged
    else { return nil }
    defer { records[slot].busy.store(false, ordering: .releasing) }
    guard var session = records[slot].session.take() else { return nil }
    let sampling = unsafe records[slot].sampleRingHeader != nil
    let value = body(slot, sampling, &session)
    records[slot].session = consume session
    return value
  }
}
