#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

import TarwinSync
import TarwinSyncAdvanced

/// Nanoseconds of the host's monotonic clock. Deadlines passed to the hosted
/// blocking machine are in this domain.
public func hostedBlockingMonotonicNow() -> UInt64 {
  var now = timespec()
  clock_gettime(CLOCK_MONOTONIC, &now)
  return UInt64(now.tv_sec) * 1_000_000_000 + UInt64(now.tv_nsec)
}

/// A host mutex/condition pair whose timed waits use the monotonic clock.
/// The hosted blocking machine is user-mode evidence machinery, not kernel
/// synchronization; all state transitions inside it are serialized here.
private final class HostedBlockingMonitor: @unchecked Sendable {
  private let mutex: UnsafeMutablePointer<pthread_mutex_t>
  private let condition: UnsafeMutablePointer<pthread_cond_t>

  init() {
    mutex = .allocate(capacity: 1)
    mutex.initialize(to: pthread_mutex_t())
    condition = .allocate(capacity: 1)
    condition.initialize(to: pthread_cond_t())
    var result = pthread_mutex_init(mutex, nil)
    precondition(result == 0, "hosted blocking mutex")
    #if os(Linux)
      var attributes = pthread_condattr_t()
      pthread_condattr_init(&attributes)
      pthread_condattr_setclock(&attributes, CLOCK_MONOTONIC)
      result = pthread_cond_init(condition, &attributes)
      pthread_condattr_destroy(&attributes)
    #else
      result = pthread_cond_init(condition, nil)
    #endif
    precondition(result == 0, "hosted blocking condition")
  }

  deinit {
    pthread_cond_destroy(condition)
    pthread_mutex_destroy(mutex)
    condition.deallocate()
    mutex.deallocate()
  }

  func lock() { pthread_mutex_lock(mutex) }
  func unlock() { pthread_mutex_unlock(mutex) }
  func wait() { pthread_cond_wait(condition, mutex) }
  func broadcast() { pthread_cond_broadcast(condition) }

  func wait(untilHostNanos deadline: UInt64) {
    #if os(Linux)
      var absolute = timespec(
        tv_sec: Int(deadline / 1_000_000_000), tv_nsec: Int(deadline % 1_000_000_000))
      pthread_cond_timedwait(condition, mutex, &absolute)
    #else
      let now = hostedBlockingMonotonicNow()
      guard deadline > now else { return }
      let delta = deadline - now
      var relative = timespec(
        tv_sec: Int(delta / 1_000_000_000), tv_nsec: Int(delta % 1_000_000_000))
      pthread_cond_timedwait_relative_np(condition, mutex, &relative)
    #endif
  }
}

/// Exact diagnostic edges crossing the hosted scheduler boundary. The ring
/// is fixed at initialization so donation and inheritance publication inside
/// a primitive gate never allocate. When the ring is full the oldest event is
/// overwritten and `droppedEventCount` advances.
public enum HostedBlockingEvent: Equatable, Sendable {
  case mutexDonation(MutexDonation)
  case mutexInheritance(MutexOwnerState)
  case mutexWake(MutexHandoff)
  case rwDonation(RwDonation)
  case rwInheritance(RwOwnerState)
  case rwWake(RwWake)
  case waitWake(WaitWake)
  case edgeWake(EdgeWake)
  case onceDonation(OnceDonation)
  case onceInheritance(OnceOwnerState)
  case onceWake(OnceWake)
  case parkWake(ParkWake)
  case addressChange(AddressChange)
}

private enum HostedMachineParkOutcome<Wake: Sendable>: Sendable {
  case woken(Wake)
  case timeout
  case cancelled
}

/// Publication time inside the machine's serialization. `hostNanos` orders
/// an edge against an absolute timeout; `order` breaks exact-time ties and
/// orders cancellation against wake evidence without depending on clock
/// resolution.
private struct HostedEventStamp: Equatable, Sendable {
  let hostNanos: UInt64
  let order: UInt64
}

private struct HostedWakeEvidence<Wake: Sendable>: Sendable {
  let wake: Wake
  let stamp: HostedEventStamp
}

private struct HostedCancellation: Sendable {
  let stamp: HostedEventStamp
}

/// Ticket state for one primitive family. The machine owns the monitor; table
/// methods are called only with that monitor held. Keys are kernel thread
/// identifiers rather than fixed slots, so equal slot numbers of independent
/// locks cannot consume each other's wake evidence.
private enum HostedAddressAdmissionState: Sendable {
  case admitted
  case parked
  case completed
}

private struct HostedAddressAdmission: Sendable {
  let ticket: SleepTicket
  let thread: UInt64
  var state: HostedAddressAdmissionState
  var wake: HostedWakeEvidence<AddressChange>?
}

/// Exact admissions for wait-on-address tickets. Unlike the lock-oriented
/// tables, wake evidence does not independently name a thread; the `.block`
/// edge published by the parking thread is what binds ticket to thread.
private final class HostedAddressTable: @unchecked Sendable {
  var admissions: [HostedAddressAdmission] = []

  func index(of ticket: SleepTicket) -> Int? {
    admissions.firstIndex { $0.ticket == ticket }
  }

  func hasLivePark(thread: UInt64) -> Bool {
    admissions.contains { $0.thread == thread && $0.state != .completed }
  }

  func hasAdmission(thread: UInt64) -> Bool {
    admissions.contains { $0.thread == thread }
  }

  var liveParkCount: Int {
    var threads = Set<UInt64>()
    for admission in admissions where admission.state != .completed {
      threads.insert(admission.thread)
    }
    return threads.count
  }
}

private final class HostedParkTable<Ticket: Equatable & Sendable, Wake: Sendable>: @unchecked Sendable {
  struct Record {
    let ticket: Ticket
    var wake: HostedWakeEvidence<Wake>?
  }

  var waiters: [UInt64: Record] = [:]
  var earlyWakes: [UInt64: (ticket: Ticket, evidence: HostedWakeEvidence<Wake>)] = [:]
  /// The admission most recently presented to the scheduler by each thread.
  /// A wake for it after timeout or cancellation removed the waiter is dead
  /// evidence of the lost race, not early evidence for a successor admission.
  var lastParked: [UInt64: Ticket] = [:]
}

/// Binding ownership of one host thread. The thread-local record keeps every
/// hosted blocking machine it is bound to alive until unbind or thread exit.
/// Its destructor is necessary rather than cosmetic: POSIX may reuse a dead
/// thread's numeric identifier, and without this edge a later host thread
/// could inherit the stale kernel identity while exact ticket state still
/// named the old execution context.
private final class HostedBlockingBindingRecord {
  var owners: [ObjectIdentifier: HostedBlockingMachine] = [:]
}

private let hostedBlockingBindingKey: pthread_key_t = {
  var key = pthread_key_t()
  #if canImport(Darwin)
    let result = pthread_key_create(&key) { raw in
      let record = Unmanaged<HostedBlockingBindingRecord>.fromOpaque(raw).takeRetainedValue()
      for owner in Array(record.owners.values) {
        _ = owner.unbindCurrentThread()
      }
    }
  #else
    let result = pthread_key_create(&key) { raw in
      if let raw {
        let record = Unmanaged<HostedBlockingBindingRecord>.fromOpaque(raw).takeRetainedValue()
        for owner in Array(record.owners.values) {
          _ = owner.unbindCurrentThread()
        }
      }
    }
  #endif
  precondition(result == 0, "hosted blocking binding key")
  return key
}()

private func hostedBlockingBindingRecord() -> HostedBlockingBindingRecord {
  if let existing = pthread_getspecific(hostedBlockingBindingKey) {
    return Unmanaged<HostedBlockingBindingRecord>.fromOpaque(existing).takeUnretainedValue()
  }
  let record = HostedBlockingBindingRecord()
  pthread_setspecific(hostedBlockingBindingKey, Unmanaged.passRetained(record).toOpaque())
  return record
}

private func noteHostedBlockingBinding(_ owner: HostedBlockingMachine) {
  hostedBlockingBindingRecord().owners[ObjectIdentifier(owner)] = owner
}

private func dropHostedBlockingBinding(_ owner: HostedBlockingMachine) {
  guard let existing = pthread_getspecific(hostedBlockingBindingKey) else { return }
  Unmanaged<HostedBlockingBindingRecord>.fromOpaque(existing).takeUnretainedValue()
    .owners[ObjectIdentifier(owner)] = nil
}

/// Scheduler boundary that lets the hosted environment exercise the blocking
/// forms of `TarwinSyncAdvanced` with real host threads.
///
/// Every host thread first binds itself to the kernel thread identifier it is
/// executing with `bindCurrentThread`. Parking records the calling host
/// thread under that kernel identity. Primitive wake evidence is matched by
/// both the kernel thread and the exact ticket value before a park answers
/// `.woken`; therefore fixed-slot reuse or equal slot numbers in independent
/// locks cannot satisfy the wrong wait. A wake published after the primitive
/// handoff but before the parking thread has entered `park*` is retained as
/// early evidence for that exact ticket, preserving the primitive's ordering
/// edge rather than becoming a spurious timeout.
///
/// `deadline` values are host monotonic nanoseconds in the domain of
/// `hostedBlockingMonotonicNow`; `UInt64.max` is the infinite deadline. Wake
/// and cancellation publication is stamped inside the machine serialization.
/// Once a thread is actively parked an edge published after its deadline
/// cannot retroactively beat the timeout, while an edge at or before the
/// deadline wins even if host scheduling delays the resume. Edges already
/// pending when the park is entered are consumed before deadline evaluation,
/// preserving the admission-versus-park window described above.
///
/// `cancelPark(thread:)` is a one-shot scheduler cancellation edge. If the
/// thread is not yet parked the edge is consumed by its next park, matching
/// the same admission-versus-cancellation race the blocking adapters resolve
/// inside their primitives. Cancellation and grant evidence are ordered by
/// their serialized publication; a losing cancellation is consumed with the
/// park rather than deferred into a successor admission.
///
/// The machine deliberately does not invent host priority inheritance:
/// donation and inheritance publications are exact evidence in its fixed
/// diagnostic ring. Parking, exact wake matching, timeout and cancellation
/// are the scheduler behavior the hosted composition can truthfully provide.
public final class HostedBlockingMachine:
  MutexBlockingMachine, RwLockBlockingMachine, WaitQueueBlockingMachine,
  EdgeWaitBlockingMachine, OnceBlockingMachine, ConditionBlockingMachine,
  ThreadParkerBlockingMachine, AddressBlockingMachine, @unchecked Sendable
{
  private let monitor = HostedBlockingMonitor()
  private var bindings: [UInt64: UInt64] = [:]
  private var boundThreads: Set<UInt64> = []
  private var automaticThreads: Set<UInt64> = []
  private var cancelledThreads: [UInt64: HostedCancellation] = [:]
  private var edgeOrder: UInt64 = 0

  private let mutexTable = HostedParkTable<MutexTicket, MutexHandoff>()
  private let rwTable = HostedParkTable<RwTicket, RwWake>()
  private let waitTable = HostedParkTable<WaitTicket, WaitWake>()
  private let edgeTable = HostedParkTable<EdgeWaitTicket, EdgeWake>()
  private let onceTable = HostedParkTable<OnceTicket, OnceWake>()
  private let parkTable = HostedParkTable<ParkTicket, ParkWake>()
  private let addressTable = HostedAddressTable()

  private var eventStorage: [HostedBlockingEvent?]
  private var eventHead = 0
  private var eventLength = 0
  private var overwrittenEvents = 0

  /// Number of nonzero kernel thread identities the automatic binding form
  /// may allocate. Zero disables automatic allocation without affecting
  /// explicit bindings.
  public let automaticThreadCapacity: Int

  public init(eventCapacity: Int = 1024, automaticThreadCapacity: Int = 1024) {
    precondition(automaticThreadCapacity >= 0, "hosted blocking automatic thread capacity")
    eventStorage = Array(repeating: nil, count: max(1, eventCapacity))
    self.automaticThreadCapacity = automaticThreadCapacity
  }

  /// The host monotonic clock domain used for deadlines.
  public static func monotonicNow() -> UInt64 { hostedBlockingMonotonicNow() }

  private static func currentHostThreadKey() -> UInt64 {
    #if os(Linux)
      return UInt64(pthread_self())
    #else
      var identifier: UInt64 = 0
      pthread_threadid_np(nil, &identifier)
      return identifier
    #endif
  }

  /// Caller holds the monitor. The clock sample is taken inside that
  /// serialization so the time and tie-breaking order describe one edge.
  private func nextEdgeStampLocked() -> HostedEventStamp {
    edgeOrder &+= 1
    return HostedEventStamp(hostNanos: hostedBlockingMonotonicNow(), order: edgeOrder)
  }

  private func recordLocked(_ event: HostedBlockingEvent) {
    if eventLength < eventStorage.count {
      let index = (eventHead + eventLength) % eventStorage.count
      eventStorage[index] = event
      eventLength += 1
    } else {
      eventStorage[eventHead] = event
      eventHead = (eventHead + 1) % eventStorage.count
      overwrittenEvents += 1
    }
  }

  private func record(_ event: HostedBlockingEvent) {
    monitor.lock()
    recordLocked(event)
    monitor.unlock()
  }

  /// Oldest-first diagnostic events still retained by the fixed ring.
  public func events() -> [HostedBlockingEvent] {
    monitor.lock()
    defer { monitor.unlock() }
    var result: [HostedBlockingEvent] = []
    result.reserveCapacity(eventLength)
    for offset in 0..<eventLength {
      let index = (eventHead + offset) % eventStorage.count
      if let event = eventStorage[index] { result.append(event) }
    }
    return result
  }

  /// Events overwritten because the fixed diagnostic ring filled.
  public var droppedEventCount: Int {
    monitor.lock()
    defer { monitor.unlock() }
    return overwrittenEvents
  }

  /// Drop retained diagnostics without changing parking state.
  public func clearEvents() {
    monitor.lock()
    for index in eventStorage.indices { eventStorage[index] = nil }
    eventHead = 0
    eventLength = 0
    overwrittenEvents = 0
    monitor.unlock()
  }

  /// Caller holds the monitor. Automatic identities are execution-context
  /// allocations, not permanent kernel-thread names: when one lifecycle ends
  /// every pending cancellation and stale admission marker under that identity
  /// ends with it, so recycling cannot make a successor consume an edge that
  /// was published for the dead host thread.
  private func clearAutomaticLifecycleLocked(_ thread: UInt64) {
    cancelledThreads[thread] = nil
    mutexTable.earlyWakes[thread] = nil
    mutexTable.lastParked[thread] = nil
    rwTable.earlyWakes[thread] = nil
    rwTable.lastParked[thread] = nil
    waitTable.earlyWakes[thread] = nil
    waitTable.lastParked[thread] = nil
    edgeTable.earlyWakes[thread] = nil
    edgeTable.lastParked[thread] = nil
    onceTable.earlyWakes[thread] = nil
    onceTable.lastParked[thread] = nil
    parkTable.earlyWakes[thread] = nil
    parkTable.lastParked[thread] = nil
  }

  /// Bind the calling host thread to the kernel thread identifier whose
  /// blocking operations it will perform. Binding the same thread twice is a
  /// successful no-op; binding two live host threads to one kernel thread is
  /// refused because wake matching would no longer be exact. The binding is
  /// retained in host-thread-local storage and has a thread-exit destructor,
  /// so numeric host-thread reuse cannot transfer it to a successor thread.
  @discardableResult
  public func bindCurrentThread(_ thread: UInt64) -> Bool {
    let host = Self.currentHostThreadKey()
    monitor.lock()
    defer { monitor.unlock() }
    if bindings[host] == thread {
      noteHostedBlockingBinding(self)
      return true
    }
    guard thread != 0, bindings[host] == nil, !boundThreads.contains(thread) else { return false }
    bindings[host] = thread
    boundThreads.insert(thread)
    noteHostedBlockingBinding(self)
    return true
  }

  /// Bind the calling host thread to the lowest free nonzero automatic
  /// kernel-thread identity. If the thread already has a binding, that exact
  /// identity is returned again. Nil means automatic allocation is disabled
  /// or every identity in the configured capacity has a live owner. Ending
  /// an automatic binding retires its pending cancellation and stale
  /// admission markers before the identity can be recycled.
  @discardableResult
  public func bindCurrentThread() -> UInt64? {
    let host = Self.currentHostThreadKey()
    monitor.lock()
    defer { monitor.unlock() }
    if let thread = bindings[host] { return thread }
    guard automaticThreadCapacity > 0 else { return nil }
    guard let value = (1...automaticThreadCapacity).first(where: {
      !boundThreads.contains(UInt64($0))
    }) else { return nil }
    let thread = UInt64(value)
    clearAutomaticLifecycleLocked(thread)
    bindings[host] = thread
    boundThreads.insert(thread)
    automaticThreads.insert(thread)
    noteHostedBlockingBinding(self)
    return thread
  }

  /// Remove the calling host thread's kernel-thread binding. A thread still
  /// present in any parking table cannot be unbound. Successful unbinding of
  /// an automatically allocated identity ends that identity's scheduler-edge
  /// lifecycle before it becomes available for reuse.
  @discardableResult
  public func unbindCurrentThread() -> Bool {
    let host = Self.currentHostThreadKey()
    monitor.lock()
    defer { monitor.unlock() }
    guard let thread = bindings[host], !hasTablePresenceLocked(thread) else { return false }
    bindings[host] = nil
    boundThreads.remove(thread)
    if automaticThreads.remove(thread) != nil {
      clearAutomaticLifecycleLocked(thread)
    }
    dropHostedBlockingBinding(self)
    return true
  }

  /// The kernel thread identifier bound to the calling host thread.
  public func currentBoundThread() -> UInt64? {
    let host = Self.currentHostThreadKey()
    monitor.lock()
    defer { monitor.unlock() }
    return bindings[host]
  }

  private func hasParkedThreadLocked(_ thread: UInt64) -> Bool {
    mutexTable.waiters[thread] != nil || rwTable.waiters[thread] != nil
      || waitTable.waiters[thread] != nil || edgeTable.waiters[thread] != nil
      || onceTable.waiters[thread] != nil || parkTable.waiters[thread] != nil
      || addressTable.hasLivePark(thread: thread)
  }

  /// Table presence strong enough to prevent unbinding. Unlike live-park
  /// evidence, a completed address admission still exists until
  /// `finishAddressPark` consumes its scheduler-side cleanup edge.
  private func hasTablePresenceLocked(_ thread: UInt64) -> Bool {
    mutexTable.waiters[thread] != nil || rwTable.waiters[thread] != nil
      || waitTable.waiters[thread] != nil || edgeTable.waiters[thread] != nil
      || onceTable.waiters[thread] != nil || parkTable.waiters[thread] != nil
      || addressTable.hasAdmission(thread: thread)
  }

  /// True while the kernel thread has an unparked primitive ticket in any of
  /// the machine's protocol tables.
  public func isParked(thread: UInt64) -> Bool {
    monitor.lock()
    defer { monitor.unlock() }
    return hasParkedThreadLocked(thread)
  }

  /// Number of kernel threads currently parked through this machine. Since a
  /// correct thread can be inside only one scheduler park at once, this is
  /// also the number of live parking operations.
  public var parkedThreadCount: Int {
    monitor.lock()
    defer { monitor.unlock() }
    return mutexTable.waiters.count + rwTable.waiters.count + waitTable.waiters.count
      + edgeTable.waiters.count + onceTable.waiters.count + parkTable.waiters.count
      + addressTable.liveParkCount
  }

  /// Publish one cancellation edge for a kernel thread. The edge wakes a live
  /// park immediately; otherwise it is retained and consumed by that thread's
  /// next park. Its serialized publication order is compared with wake
  /// evidence: a cancellation published after a grant loses that park and is
  /// consumed with it rather than leaking into a successor admission. This
  /// models scheduler cancellation, not primitive ticket removal: the
  /// blocking adapter still performs primitive cancellation after resuming
  /// and therefore resolves a lost primitive race as acquisition, completion
  /// or wake exactly as the primitive requires.
  public func cancelPark(thread: UInt64) {
    monitor.lock()
    cancelledThreads[thread] = HostedCancellation(stamp: nextEdgeStampLocked())
    monitor.broadcast()
    monitor.unlock()
  }

  /// Retract an unconsumed cancellation edge. False means the edge was
  /// already consumed or never existed.
  @discardableResult
  public func clearCancellation(thread: UInt64) -> Bool {
    monitor.lock()
    defer { monitor.unlock() }
    return cancelledThreads.removeValue(forKey: thread) != nil
  }

  private func publish<Ticket: Equatable & Sendable, Wake: Sendable>(
    _ table: HostedParkTable<Ticket, Wake>,
    thread: UInt64,
    ticket: Ticket,
    wake: Wake,
    event: HostedBlockingEvent
  ) {
    monitor.lock()
    let evidence = HostedWakeEvidence(wake: wake, stamp: nextEdgeStampLocked())
    recordLocked(event)
    if var record = table.waiters[thread], record.ticket == ticket {
      record.wake = evidence
      table.waiters[thread] = record
    } else if table.lastParked[thread] != ticket {
      // The primitive handoff can legitimately win before the admitted
      // thread reaches its scheduler park. Retain exact evidence for that
      // ticket. If the same ticket was already presented and then removed
      // by timeout or cancellation, the publication instead belongs to the
      // primitive race the adapter resolves after resuming and is dead here.
      table.earlyWakes[thread] = (ticket: ticket, evidence: evidence)
    }
    monitor.broadcast()
    monitor.unlock()
  }

  /// Resolve edges already visible inside the machine serialization. Wake
  /// versus cancellation uses their publication order. Once a thread is
  /// actively parked an absolute timeout also participates: an edge published
  /// after the deadline cannot retroactively beat it, while an edge published
  /// at or before the deadline wins even if host scheduling delays the
  /// parking thread's resume. Edges already pending when `park` is entered
  /// are consumed before the timeout so the admission-versus-park window does
  /// not discard a grant or cancellation that was waiting for the thread.
  private func edgeOutcome<Wake: Sendable>(
    wake: HostedWakeEvidence<Wake>?,
    cancellation: HostedCancellation?,
    deadline: UInt64,
    now: UInt64,
    timeoutCanPreemptPendingEdges: Bool
  ) -> HostedMachineParkOutcome<Wake>? {
    let expired = deadline != .max && now >= deadline
    if let cancellation, let wake {
      if cancellation.stamp.order < wake.stamp.order {
        if timeoutCanPreemptPendingEdges && expired && cancellation.stamp.hostNanos > deadline {
          return .timeout
        }
        return .cancelled
      }
      if timeoutCanPreemptPendingEdges && expired && wake.stamp.hostNanos > deadline {
        return .timeout
      }
      return .woken(wake.wake)
    }
    if let cancellation {
      if timeoutCanPreemptPendingEdges && expired && cancellation.stamp.hostNanos > deadline {
        return .timeout
      }
      return .cancelled
    }
    if let wake {
      if timeoutCanPreemptPendingEdges && expired && wake.stamp.hostNanos > deadline {
        return .timeout
      }
      return .woken(wake.wake)
    }
    return expired ? .timeout : nil
  }

  private func park<Ticket: Equatable & Sendable, Wake: Sendable>(
    _ table: HostedParkTable<Ticket, Wake>,
    ticket: Ticket,
    deadline: UInt64
  ) -> HostedMachineParkOutcome<Wake> {
    let host = Self.currentHostThreadKey()
    monitor.lock()
    guard let thread = bindings[host] else {
      monitor.unlock()
      preconditionFailure("hosted blocking machine: parking host thread is not bound")
    }
    table.lastParked[thread] = ticket

    var earlyEvidence: HostedWakeEvidence<Wake>?
    if let early = table.earlyWakes[thread] {
      if early.ticket == ticket {
        earlyEvidence = early.evidence
      }
      // Anything that does not equal this admission is evidence of an older
      // fixed-slot use. One thread cannot make it become current later.
      table.earlyWakes[thread] = nil
    }

    if let outcome = edgeOutcome(
      wake: earlyEvidence,
      cancellation: cancelledThreads[thread],
      deadline: deadline,
      now: hostedBlockingMonotonicNow(),
      timeoutCanPreemptPendingEdges: false
    ) {
      // The edge belongs to this admission whether it wins or loses. In
      // particular a cancellation that loses to a handoff must not leak into
      // the thread's successor admission.
      cancelledThreads[thread] = nil
      monitor.unlock()
      return outcome
    }

    precondition(table.waiters[thread] == nil, "hosted blocking machine: recursive park")
    table.waiters[thread] = HostedParkTable<Ticket, Wake>.Record(ticket: ticket, wake: nil)

    while true {
      if let outcome = edgeOutcome(
        wake: table.waiters[thread]?.wake,
        cancellation: cancelledThreads[thread],
        deadline: deadline,
        now: hostedBlockingMonotonicNow(),
        timeoutCanPreemptPendingEdges: true
      ) {
        table.waiters[thread] = nil
        cancelledThreads[thread] = nil
        monitor.unlock()
        return outcome
      }
      if deadline != .max {
        monitor.wait(untilHostNanos: deadline)
      } else {
        monitor.wait()
      }
    }
  }

  public func parkMutex(_ ticket: MutexTicket, deadline: UInt64) -> BlockingParkEnd {
    switch park(mutexTable, ticket: ticket, deadline: deadline) {
    case .woken: return .woken
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    }
  }

  public func wakeMutex(_ handoff: MutexHandoff) {
    publish(
      mutexTable, thread: handoff.thread, ticket: handoff.ticket, wake: handoff,
      event: .mutexWake(handoff))
  }

  public func donateMutex(_ donation: MutexDonation) {
    record(.mutexDonation(donation))
  }

  public func publishMutexInheritance(_ state: MutexOwnerState) {
    record(.mutexInheritance(state))
  }

  public func parkRw(_ ticket: RwTicket, kind: RwWaitKind, deadline: UInt64) -> BlockingParkEnd {
    switch park(rwTable, ticket: ticket, deadline: deadline) {
    case .woken(let wake):
      precondition(wake.kind == kind, "hosted blocking machine: reader-writer wake kind mismatch")
      return .woken
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    }
  }

  public func wakeRw(_ wake: RwWake) {
    publish(
      rwTable, thread: wake.thread, ticket: wake.ticket, wake: wake,
      event: .rwWake(wake))
  }

  public func donateRw(_ donation: RwDonation) {
    record(.rwDonation(donation))
  }

  public func publishRwInheritance(_ state: RwOwnerState) {
    record(.rwInheritance(state))
  }

  public func parkWait(_ ticket: WaitTicket, deadline: UInt64) -> BlockingParkEnd {
    switch park(waitTable, ticket: ticket, deadline: deadline) {
    case .woken: return .woken
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    }
  }

  public func wakeWait(_ wake: WaitWake) {
    publish(
      waitTable, thread: wake.thread, ticket: wake.ticket, wake: wake,
      event: .waitWake(wake))
  }

  public func parkEdgeWait(_ ticket: EdgeWaitTicket, deadline: UInt64) -> BlockingParkEnd {
    switch park(edgeTable, ticket: ticket, deadline: deadline) {
    case .woken: return .woken
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    }
  }

  public func wakeEdgeWait(_ wake: EdgeWake) {
    publish(
      edgeTable, thread: wake.thread, ticket: wake.ticket, wake: wake,
      event: .edgeWake(wake))
  }

  public func parkOnce(_ ticket: OnceTicket, deadline: UInt64) -> BlockingOnceParkEnd {
    switch park(onceTable, ticket: ticket, deadline: deadline) {
    case .woken(let wake): return .woken(wake.kind)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    }
  }

  public func wakeOnce(_ wake: OnceWake) {
    publish(
      onceTable, thread: wake.thread, ticket: wake.ticket, wake: wake,
      event: .onceWake(wake))
  }

  public func donateOnce(_ donation: OnceDonation) {
    record(.onceDonation(donation))
  }

  public func publishOnceInheritance(_ state: OnceOwnerState) {
    record(.onceInheritance(state))
  }

  /// Publish one exact address-queue edge. `.block` binds the ticket to the
  /// currently bound kernel thread while the queue still serializes admission,
  /// so a wake after bucket release can never precede the machine's admission
  /// record. `.ready(.woken)` stores evidence on that exact admission; timeout
  /// ordering remains governed by the machine's serialized publication stamp.
  public func publishAddressChange(_ change: AddressChange) {
    monitor.lock()
    recordLocked(.addressChange(change))
    switch change {
    case .block(let ticket, key: _, owner: _):
      let host = Self.currentHostThreadKey()
      guard let thread = bindings[host] else {
        monitor.unlock()
        preconditionFailure("hosted blocking machine: address waiter host thread is not bound")
      }
      precondition(addressTable.index(of: ticket) == nil, "hosted blocking machine: duplicate address admission")
      addressTable.admissions.append(
        HostedAddressAdmission(ticket: ticket, thread: thread, state: .admitted, wake: nil))
    case .ready(let ticket, from: _, owner: _, reason: let reason):
      if reason == .woken, let index = addressTable.index(of: ticket) {
        if addressTable.admissions[index].state != .completed {
          addressTable.admissions[index].wake = HostedWakeEvidence(
            wake: change, stamp: nextEdgeStampLocked())
        }
      }
      monitor.broadcast()
    case .move:
      break
    }
    monitor.unlock()
  }

  /// Park the exact address ticket admitted by `publishAddressChange`. The
  /// first edge scan treats already pending wake/cancellation evidence as
  /// belonging to the admission-versus-park window; once actively parked,
  /// absolute deadline ordering participates exactly as in the lock tables.
  public func parkAddress(_ ticket: SleepTicket, deadline: UInt64) -> BlockingParkEnd {
    let host = Self.currentHostThreadKey()
    monitor.lock()
    guard let thread = bindings[host] else {
      monitor.unlock()
      preconditionFailure("hosted blocking machine: parking host thread is not bound")
    }
    guard let index = addressTable.index(of: ticket) else {
      monitor.unlock()
      preconditionFailure("hosted blocking machine: parking an unadmitted address ticket")
    }
    precondition(addressTable.admissions[index].thread == thread, "hosted blocking machine: address ticket thread mismatch")
    precondition(addressTable.admissions[index].state == .admitted, "hosted blocking machine: recursive address park")
    addressTable.admissions[index].state = .parked

    var firstScan = true
    while true {
      guard let currentIndex = addressTable.index(of: ticket) else {
        monitor.unlock()
        preconditionFailure("hosted blocking machine: address admission removed while parked")
      }
      if let outcome = edgeOutcome(
        wake: addressTable.admissions[currentIndex].wake,
        cancellation: cancelledThreads[thread],
        deadline: deadline,
        now: hostedBlockingMonotonicNow(),
        timeoutCanPreemptPendingEdges: !firstScan
      ) {
        firstScan = false
        switch outcome {
        case .woken:
          addressTable.admissions.remove(at: currentIndex)
        case .timeout, .cancelled:
          // The primitive ticket may still be live. Keep the admission until
          // the blocking adapter finishes it so a racing queue publication
          // remains associated with the correct thread and exact ticket.
          addressTable.admissions[currentIndex].state = .completed
          addressTable.admissions[currentIndex].wake = nil
        }
        cancelledThreads[thread] = nil
        monitor.unlock()
        switch outcome {
        case .woken: return .woken
        case .timeout: return .timeout
        case .cancelled: return .cancelled
        }
      }
      firstScan = false
      if deadline != .max {
        monitor.wait(untilHostNanos: deadline)
      } else {
        monitor.wait()
      }
    }
  }

  /// Consume scheduler-side evidence after the adapter has resolved primitive
  /// timeout/cancellation. This is intentionally not primitive cancellation:
  /// `AddressQueue.finish` is the only operation that can remove the ticket.
  public func finishAddressPark(_ ticket: SleepTicket) {
    monitor.lock()
    if let index = addressTable.index(of: ticket) {
      addressTable.admissions.remove(at: index)
    }
    monitor.broadcast()
    monitor.unlock()
  }

  public func parkThreadParker(_ ticket: ParkTicket, deadline: UInt64) -> BlockingParkEnd {
    switch park(parkTable, ticket: ticket, deadline: deadline) {
    case .woken: return .woken
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    }
  }

  public func wakeThreadParker(_ wake: ParkWake) {
    publish(
      parkTable, thread: wake.thread, ticket: wake.ticket, wake: wake,
      event: .parkWake(wake))
  }
}
