#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

import TarwinSync

/// Serialization for the hosted epoch binding's participant-slot table. The
/// epoch primitive itself remains atomic and fixed storage; this monitor is
/// used only for explicit host-thread binding bookkeeping.
private final class HostedEpochMonitor: @unchecked Sendable {
  private let mutex: UnsafeMutablePointer<pthread_mutex_t>
  private let condition: UnsafeMutablePointer<pthread_cond_t>

  init() {
    mutex = .allocate(capacity: 1)
    mutex.initialize(to: pthread_mutex_t())
    condition = .allocate(capacity: 1)
    condition.initialize(to: pthread_cond_t())
    var result = pthread_mutex_init(mutex, nil)
    precondition(result == 0, "hosted epoch mutex")
    #if os(Linux)
      var attributes = pthread_condattr_t()
      pthread_condattr_init(&attributes)
      pthread_condattr_setclock(&attributes, CLOCK_MONOTONIC)
      result = pthread_cond_init(condition, &attributes)
      pthread_condattr_destroy(&attributes)
    #else
      result = pthread_cond_init(condition, nil)
    #endif
    precondition(result == 0, "hosted epoch condition")
  }

  deinit {
    pthread_cond_destroy(condition)
    pthread_mutex_destroy(mutex)
    condition.deallocate()
    mutex.deallocate()
  }

  func lock() { pthread_mutex_lock(mutex) }
  func unlock() { pthread_mutex_unlock(mutex) }
  func broadcast() { pthread_cond_broadcast(condition) }

  /// Wait until broadcast. The caller holds the monitor and re-tests its own
  /// predicate after every return; spurious wakes are ordinary evidence.
  func wait() { pthread_cond_wait(condition, mutex) }

  /// Wait until broadcast or approximately `nanoseconds` have elapsed. The
  /// caller holds the monitor and re-tests its own generation predicate after
  /// every return; spurious wakes are ordinary condition-variable evidence.
  func wait(nanoseconds: UInt64) {
    #if os(Linux)
      var absolute = timespec()
      clock_gettime(CLOCK_MONOTONIC, &absolute)
      absolute.tv_sec += Int(nanoseconds / 1_000_000_000)
      absolute.tv_nsec += Int(nanoseconds % 1_000_000_000)
      if absolute.tv_nsec >= 1_000_000_000 {
        absolute.tv_sec += 1
        absolute.tv_nsec -= 1_000_000_000
      }
      pthread_cond_timedwait(condition, mutex, &absolute)
    #else
      var relative = timespec(
        tv_sec: Int(nanoseconds / 1_000_000_000),
        tv_nsec: Int(nanoseconds % 1_000_000_000))
      pthread_cond_timedwait_relative_np(condition, mutex, &relative)
    #endif
  }
}

/// Binding ownership of one host thread. The thread-local record keeps every
/// reclaimer it is bound to alive until unbind or thread exit. Its destructor
/// is necessary rather than cosmetic: POSIX may reuse a dead thread's
/// identifier, and without this edge a later thread could inherit a stale
/// numeric binding and two live owners could believe they owned one slot.
private final class HostedEpochBindingRecord {
  var owners: [ObjectIdentifier: HostedEpochReclaimer] = [:]
}

private let hostedEpochBindingKey: pthread_key_t = {
  var key = pthread_key_t()
  #if canImport(Darwin)
    let result = pthread_key_create(&key) { raw in
      let record = Unmanaged<HostedEpochBindingRecord>.fromOpaque(raw).takeRetainedValue()
      for owner in Array(record.owners.values) {
        _ = owner.unbindCurrentThread()
      }
    }
  #else
    let result = pthread_key_create(&key) { raw in
      if let raw {
        let record = Unmanaged<HostedEpochBindingRecord>.fromOpaque(raw).takeRetainedValue()
        for owner in Array(record.owners.values) {
          _ = owner.unbindCurrentThread()
        }
      }
    }
  #endif
  precondition(result == 0, "hosted epoch binding key")
  return key
}()

private func hostedEpochBindingRecord() -> HostedEpochBindingRecord {
  if let existing = pthread_getspecific(hostedEpochBindingKey) {
    return Unmanaged<HostedEpochBindingRecord>.fromOpaque(existing).takeUnretainedValue()
  }
  let record = HostedEpochBindingRecord()
  pthread_setspecific(hostedEpochBindingKey, Unmanaged.passRetained(record).toOpaque())
  return record
}

private func noteHostedEpochBinding(_ owner: HostedEpochReclaimer) {
  hostedEpochBindingRecord().owners[ObjectIdentifier(owner)] = owner
}

private func dropHostedEpochBinding(_ owner: HostedEpochReclaimer) {
  guard let existing = pthread_getspecific(hostedEpochBindingKey) else { return }
  Unmanaged<HostedEpochBindingRecord>.fromOpaque(existing).takeUnretainedValue()
    .owners[ObjectIdentifier(owner)] = nil
}

/// A joinable host thread running the epoch driver's one closure. POSIX
/// thread creation owns the closure while it executes; the handle's join is
/// the exact evidence that no pass remains in flight.
private final class HostedEpochThread: @unchecked Sendable {
  private final class Start {
    let body: @Sendable () -> Void
    init(_ body: @escaping @Sendable () -> Void) { self.body = body }
  }

  private var thread: pthread_t
  private let monitor = HostedEpochMonitor()
  private var joining = false
  private var joined = false

  init?(_ body: @escaping @Sendable () -> Void) {
    var attributes = pthread_attr_t()
    guard pthread_attr_init(&attributes) == 0 else { return nil }
    defer { pthread_attr_destroy(&attributes) }
    let start = Unmanaged.passRetained(Start(body))
    #if canImport(Darwin)
      var created: pthread_t?
      let result = pthread_create(&created, &attributes, { raw in
        Unmanaged<Start>.fromOpaque(raw).takeRetainedValue().body()
        return nil
      }, start.toOpaque())
      guard result == 0, let created else {
        start.release()
        return nil
      }
      thread = created
    #else
      var created = pthread_t()
      let result = pthread_create(&created, &attributes, { raw in
        if let raw { Unmanaged<Start>.fromOpaque(raw).takeRetainedValue().body() }
        return nil
      }, start.toOpaque())
      guard result == 0 else {
        start.release()
        return nil
      }
      thread = created
    #endif
  }

  var isCallingThread: Bool { pthread_equal(pthread_self(), thread) != 0 }

  /// Waits for the thread to finish. One caller performs the host join;
  /// concurrent callers wait for it rather than reporting early.
  func join() {
    monitor.lock()
    while joining && !joined { monitor.wait() }
    guard !joined else {
      monitor.unlock()
      return
    }
    joining = true
    monitor.unlock()
    pthread_join(thread, nil)
    monitor.lock()
    joined = true
    joining = false
    monitor.broadcast()
    monitor.unlock()
  }

  deinit { if !joined { pthread_detach(thread) } }
}

/// Mutable driver state protected by its own monitor. The worker and the
/// reclaimer object share this fixed cell; no worker evidence is embedded in
/// the epoch chains themselves.
private final class HostedEpochDriverState: @unchecked Sendable {
  let monitor = HostedEpochMonitor()
  var running = false
  var stopRequested = false
  var wakeGeneration: UInt64 = 0
  var thread: HostedEpochThread?
  var intervalNanoseconds: UInt64 = 0
  var quantum = 0
  var reclaim: ((UnsafeMutablePointer<EpochRetired>) -> Void)?
}

/// Hosted owner of one `EpochReclaimer` and the reader slots it scans.
///
/// The primitive deliberately starts from caller-pinned storage and has no
/// allocation surface. This binding supplies that storage for hosted
/// compositions: `participantCount` initialized 128-byte reader slots are
/// allocated before the reclaimer, remain pinned for the object's whole
/// lifetime, and are deinitialized only after the noncopyable reclaimer has
/// been destroyed. Destruction still requires the primitive's upstream
/// contract: every reader has left and every retired node handed back has
/// been consumed by its owner.
///
/// Slot indices only spread reader-counter contention. A hosted composition
/// may therefore use one slot per CPU-shaped execution context or one slot
/// per explicitly bound host thread; both preserve the epoch rule because a
/// reader always leaves through the slot it entered. `withRead(slot:_:)` is
/// the primitive's exact explicit form. The optional binding convenience
/// allocates the lowest free slot to a host thread, tracks nested use of the
/// convenience read entry, and refuses to unbind while that thread is still
/// inside one. Explicit-slot reads are the primitive's operation and are not
/// counted against binding ownership. A live binding keeps this object alive;
/// explicit unbind or the host thread's exit destructor releases it, so POSIX
/// thread-identifier reuse cannot transfer a stale slot to a later thread.
public final class HostedEpochReclaimer: @unchecked Sendable {
  public let participantCount: Int

  private let slots: UnsafeMutableBufferPointer<EpochReaderSlot>
  private let reclaimer: UnsafeMutablePointer<EpochReclaimer>

  /// Module-internal access to the pinned primitive for hosted compositions
  /// over the same reclaimer, such as publication cells whose read and
  /// writer edges must enter exactly this epoch domain. The pointer is
  /// stable for the object's lifetime because destruction follows the
  /// primitive's upstream contract. Compositions must not retire, advance or
  /// destroy through this access in ways the object's own operations already
  /// own; it exists so primitive operations one composition layer up name
  /// the identical noncopyable reclaimer rather than a copy or a second
  /// domain.
  var primitiveReclaimer: UnsafeMutablePointer<EpochReclaimer> { reclaimer }

  private let monitor = HostedEpochMonitor()
  private let driverState = HostedEpochDriverState()
  private var bindings: [UInt64: Int] = [:]
  private var occupiedSlots: Set<Int> = []
  private var convenienceReadDepths: [Int]

  /// Allocate and pin a participant table and construct its reclaimer. Nil
  /// means the participant count was zero or negative.
  public init?(participantCount: Int) {
    guard participantCount > 0 else { return nil }
    let slots = UnsafeMutableBufferPointer<EpochReaderSlot>.allocate(
      capacity: participantCount)
    guard let base = slots.baseAddress else {
      slots.deallocate()
      return nil
    }
    for index in 0..<participantCount {
      base.advanced(by: index).initialize(to: EpochReaderSlot())
    }
    guard let made = EpochReclaimer(slots: slots) else {
      for index in 0..<participantCount {
        base.advanced(by: index).deinitialize(count: 1)
      }
      slots.deallocate()
      return nil
    }
    let reclaimer = UnsafeMutablePointer<EpochReclaimer>.allocate(capacity: 1)
    reclaimer.initialize(to: consume made)

    self.participantCount = participantCount
    self.slots = slots
    self.reclaimer = reclaimer
    self.convenienceReadDepths = Array(repeating: 0, count: participantCount)
  }

  deinit {
    reclaimer.deinitialize(count: 1)
    reclaimer.deallocate()
    slots.deinitialize()
    slots.deallocate()
  }

  private static func currentHostThreadKey() -> UInt64 {
    #if os(Linux)
      return UInt64(pthread_self())
    #else
      var identifier: UInt64 = 0
      pthread_threadid_np(nil, &identifier)
      return identifier
    #endif
  }

  /// Bind the calling host thread to `slot`. Binding the same thread to the
  /// same slot is a successful no-op. A thread may own only one slot and a
  /// slot may have only one live owner; double ownership would make the
  /// convenience read entry's leave-through-entry-slot proof depend on caller
  /// discipline rather than machine state.
  @discardableResult
  public func bindCurrentThread(slot: Int) -> Bool {
    guard slot >= 0, slot < participantCount else { return false }
    let host = Self.currentHostThreadKey()
    monitor.lock()
    defer { monitor.unlock() }
    if bindings[host] == slot {
      noteHostedEpochBinding(self)
      return true
    }
    guard bindings[host] == nil, !occupiedSlots.contains(slot) else { return false }
    bindings[host] = slot
    occupiedSlots.insert(slot)
    noteHostedEpochBinding(self)
    return true
  }

  /// Bind the calling host thread to the lowest free participant slot. Nil
  /// means the thread is already bound to another slot or every participant
  /// slot has a live owner.
  @discardableResult
  public func bindCurrentThread() -> Int? {
    let host = Self.currentHostThreadKey()
    monitor.lock()
    defer { monitor.unlock() }
    if let slot = bindings[host] { return slot }
    guard let slot = (0..<participantCount).first(where: { !occupiedSlots.contains($0) })
    else { return nil }
    bindings[host] = slot
    occupiedSlots.insert(slot)
    noteHostedEpochBinding(self)
    return slot
  }

  /// Remove the calling host thread's binding. False means the thread was
  /// not bound or is still inside a convenience read on that slot. Explicit
  /// slot use does not prevent unbinding because it never claimed binding
  /// ownership in the first place.
  @discardableResult
  public func unbindCurrentThread() -> Bool {
    let host = Self.currentHostThreadKey()
    monitor.lock()
    defer { monitor.unlock() }
    guard let slot = bindings[host], convenienceReadDepths[slot] == 0 else { return false }
    bindings[host] = nil
    occupiedSlots.remove(slot)
    dropHostedEpochBinding(self)
    monitor.broadcast()
    return true
  }

  /// Participant slot owned by the calling host thread, if one is bound.
  public func currentBoundSlot() -> Int? {
    let host = Self.currentHostThreadKey()
    monitor.lock()
    defer { monitor.unlock() }
    return bindings[host]
  }

  /// Enter the epoch read side through an explicit participant slot. This is
  /// the primitive's exact operation: the index is reduced into the pinned
  /// table by `EpochDomain`, nesting is counted, and the same slot is used
  /// for the leaving counter update.
  @_semantics("tarwin.context.any")
  public func withRead<R: ~Copyable>(slot: Int, _ body: () -> R) -> R {
    reclaimer.pointee.domain.withRead(slot: slot, body)
  }

  /// Enter the epoch read side through the calling thread's bound slot. Nil
  /// means the host thread has no binding. The binding table's depth count is
  /// host evidence used only to refuse an unbind before the matching leave;
  /// reader correctness itself remains the primitive's atomic slot counters.
  public func withCurrentRead<R>(_ body: () -> R) -> R? {
    let host = Self.currentHostThreadKey()
    monitor.lock()
    guard let slot = bindings[host] else {
      monitor.unlock()
      return nil
    }
    convenienceReadDepths[slot] += 1
    monitor.unlock()

    let result = reclaimer.pointee.domain.withRead(slot: slot) { body() }

    monitor.lock()
    convenienceReadDepths[slot] -= 1
    monitor.unlock()
    return result
  }

  /// Start the hosted reclamation driver. The driver is a timer/retirement
  /// pump, not a semantic waiter: each wake performs at most one bounded
  /// `advance` when work is outstanding, then sleeps for
  /// `intervalNanoseconds` or until another retirement kicks it. Retirement
  /// therefore prompts a fresh drain step without making the writer block,
  /// and an active reader never causes a spin because every pass remains one
  /// bounded nonblocking primitive step.
  ///
  /// Exactly one driver may run at a time. `quantum` bounds every handback
  /// batch and must be positive; a zero interval is refused because it would
  /// turn timer driving into a poll loop. The reclaim closure is retained
  /// until the worker stops and is invoked outside every monitor and outside
  /// the primitive gate. An object that starts the driver must stop it before
  /// release; while running, the worker itself keeps the object alive so the
  /// pinned primitive cannot disappear under an in-flight pass.
  @discardableResult
  public func startReclamationDriver(
    intervalNanoseconds: UInt64 = 1_000_000,
    quantum: Int = 64,
    reclaim: @escaping (UnsafeMutablePointer<EpochRetired>) -> Void
  ) -> Bool {
    guard quantum > 0, intervalNanoseconds > 0, intervalNanoseconds <= UInt64(Int.max)
    else { return false }
    let state = driverState
    state.monitor.lock()
    guard state.thread == nil else {
      state.monitor.unlock()
      return false
    }
    state.running = true
    state.stopRequested = false
    state.intervalNanoseconds = intervalNanoseconds
    state.quantum = quantum
    state.reclaim = reclaim
    state.wakeGeneration &+= 1
    let worker = HostedEpochThread { [self] in
      self.runReclamationDriver()
    }
    guard let worker else {
      state.running = false
      state.intervalNanoseconds = 0
      state.quantum = 0
      state.reclaim = nil
      state.monitor.unlock()
      return false
    }
    state.thread = worker
    state.monitor.unlock()
    return true
  }

  /// Stop the reclamation driver synchronously. True means a running worker
  /// was stopped; false means none was running. When true, no driver pass or
  /// reclaim callback is still in flight after this call returns. Calling it
  /// from the driver's own reclaim callback would be self-joining and is a
  /// programming error rather than a cancellation request.
  @discardableResult
  public func stopReclamationDriver() -> Bool {
    let state = driverState
    state.monitor.lock()
    guard let worker = state.thread else {
      state.monitor.unlock()
      return false
    }
    precondition(
      !worker.isCallingThread,
      "hosted epoch driver cannot stop itself from a reclaim callback")
    state.stopRequested = true
    state.wakeGeneration &+= 1
    state.monitor.broadcast()
    state.monitor.unlock()

    worker.join()

    state.monitor.lock()
    state.thread = nil
    state.monitor.unlock()
    return true
  }

  /// True while a reclamation worker is running. This is lifecycle evidence
  /// only; retirement remains safe whether or not a driver exists.
  public var isReclamationDriverRunning: Bool {
    let state = driverState
    state.monitor.lock()
    defer { state.monitor.unlock() }
    return state.running
  }

  func kickReclamationDriver() {
    let state = driverState
    state.monitor.lock()
    if state.running {
      state.wakeGeneration &+= 1
      state.monitor.broadcast()
    }
    state.monitor.unlock()
  }

  private func runReclamationDriver() {
    let state = driverState
    state.monitor.lock()
    let interval = state.intervalNanoseconds
    let quantum = state.quantum
    let reclaim = state.reclaim

    while !state.stopRequested {
      let generation = state.wakeGeneration
      state.monitor.unlock()

      if let reclaim, outstandingCount != 0 {
        _ = advance(limit: quantum, reclaim: reclaim)
      }

      state.monitor.lock()
      if !state.stopRequested, generation == state.wakeGeneration {
        state.monitor.wait(nanoseconds: interval)
      }
    }

    state.running = false
    state.stopRequested = false
    state.reclaim = nil
    state.monitor.broadcast()
    state.monitor.unlock()
  }

  /// Retire one already unpublished node in the exact order of this call.
  /// The node remains owned by the reclaimer until `advance` hands it back.
  // Invariant: `node` is valid and exclusively the reclaimer's from here
  // until `advance` hands it back.
  public func retire(
    _ node: UnsafeMutablePointer<EpochRetired>,
    pause: () -> Void = {}
  ) {
    reclaimer.pointee.retire(node, pause: pause)
    kickReclamationDriver()
  }

  /// Retire a privately staged batch in buffer order through one primitive
  /// append. Every node must be distinct and owned as in `retire`.
  // Invariant: as `retire`, for every distinct element of `nodes`.
  public func retireBatch(
    _ nodes: UnsafeBufferPointer<UnsafeMutablePointer<EpochRetired>>,
    pause: () -> Void = {}
  ) {
    reclaimer.pointee.retireBatch(nodes, pause: pause)
    kickReclamationDriver()
  }

  /// Drive grace periods and hand back at most `limit` fully drained nodes,
  /// oldest first. The callback runs outside the reclaimer gate and owns each
  /// node from that point. Returns the exact number handed back.
  @discardableResult
  public func advance(
    pause: () -> Void = {},
    limit: Int,
    reclaim: (UnsafeMutablePointer<EpochRetired>) -> Void
  ) -> Int {
    reclaimer.pointee.advance(pause: pause, limit: limit, reclaim: reclaim)
  }

  /// Constant-time partition of pending, grace and ready fixed chains.
  public func report(pause: () -> Void = {}) -> EpochReclaimReport {
    reclaimer.pointee.report(pause: pause)
  }

  /// Nodes retired and not yet handed back, including nodes in every chain.
  public var outstandingCount: UInt64 {
    reclaimer.pointee.outstandingCount
  }

  /// Inspect the active grace period and report every lagging participant in
  /// slot order. The result is the primitive's race-classified evidence: an
  /// inactive ticket is never reinterpreted as a live reader scan.
  public func inspectLag(
    visit: (EpochReaderLag) -> Void = { _ in }
  ) -> EpochReclaimLagReport {
    reclaimer.pointee.inspectLag(visit: visit)
  }
}
