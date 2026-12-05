import Synchronization
import TarwinCallKernel
import TarwinIPC
import TarwinIoCompletion
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinPower
import TarwinSync
import TarwinSyscall
import TarwinThermal
import TarwinTime

// The service-visible outcomes live in TarwinPower with the sleep and
// shutdown semantics they describe. These aliases keep the kernel module's
// existing source surface while avoiding a dependency from its logging
// composition on the whole call-kernel stack merely to name those outcomes.
public typealias PowerFrequencyCeilingApplication = TarwinPower.PowerFrequencyCeilingApplication
public typealias PowerSleepTransition = TarwinPower.PowerSleepTransition

/// How a wake-source declaration ended at the machine boundary. Only the
/// machine can decide that the named owner may declare the source; only the
/// registry can decide that a fixed slot is free.
public enum PowerWakeSourceRegistration: Equatable, Sendable {
  case registered(UInt64)
  case inadmissible
  case full
}

/// What the power calls need from the kernel besides the call machine
/// (Tarwin §26.2, LibTessera §18.2): the Boot clock, the security layer's
/// answer about the two power entitlements, the window server's and the
/// audio service's view of a process, the completion ports, the power
/// service's audit log, and the resume of a process a scheduled wake names.
/// A requirement is called with the lock its own contract names: none may
/// sleep or reenter the power space.
public protocol PowerCallMachine: CallMachine {
  associatedtype Ports: IoPorts & ~Copyable
  /// The kernel's owner of completion ports, which finds a port by koid.
  /// The body runs under the power lock and, for an acquisition, under the
  /// calling process's handle-table lock; a port's lock is taken inside it.
  func withPowerPorts<R>(_ body: (inout Ports) -> R) -> R
  /// The Boot clock, which keeps counting through suspend (Tarwin §17.1).
  func bootTime() -> UInt64
  /// Whether the entitlements of `process` include `entitlement` (a
  /// `TarwinEntitlement` bit). The security layer reports a refusal itself.
  func holdsPowerEntitlement(
    _ entitlement: UInt64, process: UnsafeMutablePointer<ProcessCallState>
  ) -> Bool
  /// Whether the process with this koid is the front-most GUI application.
  func isFrontMost(process: UInt64) -> Bool
  /// Whether the process with this koid has an active audio output stream.
  func hasAudioOutput(process: UInt64) -> Bool
  /// One wake lock was acquired: a record for the power service's audit log.
  func auditWakeLock(_ holder: WakeHolder)
  /// One wake lock stopped holding power without being released. `state` is
  /// its terminal state (expired or revoked). Called with the power lock held,
  /// before the object layer publishes PEER_CLOSED, so this is a bounded
  /// non-sleeping observation hook that never reenters the power space.
  func powerWakeLockEnded(_ holder: WakeHolder, state: WakeLockState)
  /// A scheduled wake is due: resume the process with this koid, or launch
  /// it with the resume reason when it no longer runs.
  func resumeForWake(process: UInt64, deadline: UInt64)
  /// The earliest Boot-clock instant at which `KernelPowerSpace.service`
  /// has work (a wake lock to expire or a wake to deliver) changed;
  /// `UInt64.max` when there is none. The kernel programs its wake-capable
  /// timer for it.
  func powerDeadlineChanged(_ deadline: UInt64)
  /// A publication refreshed the PowerInfo page (decision PW-135): notify
  /// whoever the composition has waiting on a power-state change. Called
  /// under the power page's leaf lock, so this is a bounded non-sleeping
  /// signal that never reenters the power spaces; what it wakes, if
  /// anything, is the composition's.
  func powerInfoPublished()
  /// Whether the process with this koid is a live system service, the only
  /// kind of process Tarwin §10.5 rule 2 allows a dedicated polling CPU.
  /// Called before the power-policy lock is taken; a process that exits
  /// concurrently with a grant loses it through `processExited`.
  func powerSystemService(process: UInt64) -> Bool
  /// The policy newly allows `process` to keep `cpu` out of its idle states
  /// for polling: dedicate it in the polling directory (`grantRingPolling`,
  /// which finds the same answer in the policy). Called with the
  /// power-policy lock held; the implementation takes the polling
  /// directory's lock inside it, never the power-policy lock again. A grant
  /// while a transition suspends polling is refused by the policy and taken
  /// up again when the transition ends.
  func powerPollingGranted(process: UInt64, cpu: UInt32)
  /// An allowance ended — withdrawn, its process exited or its CPU went
  /// offline: revoke the dedication. Same locking as
  /// `powerPollingGranted`; a revocation whose CPU is still retiring is
  /// finished by the polling path's own passes.
  func powerPollingRevoked(process: UInt64, cpu: UInt32)
  /// Set or clear (zero) one frequency cluster's policy ceiling. `apply`
  /// is the power policy's operation: the implementation finds the cluster,
  /// serializes with its dispatches exactly as a thermal decision does,
  /// supplies the closure that programs that cluster's actuator, and calls
  /// `apply` once. Called with the power-policy lock held; the cluster's
  /// dispatch serialization is inside that lock, never the other way round.
  /// `hertz` is a ceiling, not necessarily a control point: except when it
  /// is zero (clear), the implementation passes `apply` the greatest
  /// certified control point not above it. A nonzero ceiling no control
  /// point satisfies is unsatisfiable and programs nothing.
  func powerFrequencyCeiling(
    cluster: UInt32, hertz: UInt64,
    apply: (inout ClusterGovernor, UInt64, (UInt64) -> Bool) -> Bool
  ) -> PowerFrequencyCeilingApplication
  /// Program the frequency half of one evaluated thermal state for one
  /// cluster (Tarwin §26.4 rule 1). The implementation finds the cluster
  /// governor, serializes with its dispatches exactly as
  /// `powerFrequencyCeiling` does, supplies the closure that programs that
  /// cluster's actuator, and calls `apply` once. `apply` is
  /// `ThermalClusterPressure.program`: it refreshes the governor with the
  /// evaluation and reports what was committed, but deliberately does not
  /// install scheduler class enforcement. Nil means the composition has no
  /// such cluster or cannot reach its governor, which propagation treats as
  /// unenforced rather than leaving unrestricted. Called with the thermal
  /// lock held in the first, frequency-only phase of a machine-wide round;
  /// actuator programming is a bounded non-sleeping register or
  /// firmware-fast-channel operation and the cluster serialization is taken
  /// inside the thermal lock, never the other way round.
  func powerThermalProgramFrequency(
    cluster: UInt32, evaluation: ThermalZoneEvaluation,
    apply: (inout ClusterGovernor, (UInt64) -> Bool) -> ThermalFrequencyApplication
  ) -> ThermalFrequencyApplication?
  /// Positive evidence that the frequency ceiling committed for `cluster`
  /// is in force: the hardware accepted/selected an operating point that is
  /// representable and no higher than the ceiling. An actuator whose accepted
  /// synchronous write is itself that evidence answers
  /// `application.actuatorAccepted`; asynchronous or coordinated hardware
  /// answers only when the later evidence exists. Called in the second phase
  /// of the round, after every cluster's frequency programming has finished.
  func powerThermalFrequencyKept(
    cluster: UInt32, application: ThermalFrequencyApplication
  ) -> Bool
  /// Install one cluster's propagated scheduler enforcement: the class caps
  /// of `decision.throttle` under the scheduler's cluster serialization and
  /// `decision.thermalHeadroom` as the placement answer. Called in the second
  /// phase of the round, after every frequency ceiling has been programmed.
  /// The decision may be stricter than the process-visible measured band when
  /// the earlier frequency step could not be enforced; that escalation is
  /// part of §26.4's ordered protection, not a new thermal state.
  func powerThermalEnforce(cluster: UInt32, decision: ThermalPressureDecision)
  /// Choose the machine-wide CPU throttle processes see for one completed
  /// propagation round, as a percentage in 0...100. `decisions` is the
  /// pinned propagation table, borrowed only for this call under the thermal
  /// lock: the implementation may inspect every cluster's latest decision
  /// and its own topology weights, must not mutate or retain the table, and
  /// must not reenter the thermal space. The choice is the composition's
  /// because only it knows how the machine's clusters are weighted; the
  /// thermal space publishes exactly that machine-wide answer after
  /// enforcement, never a per-cluster value invented here. An answer above
  /// 100 is composition evidence outside the ABI and is published as 100,
  /// the fail-closed end of the range.
  func powerThermalCPUThrottle(
    round: ThermalPropagationRound, decisions: UnsafePointer<ThermalPropagationTable>
  ) -> UInt32
  /// One evaluation has become the state in force, completed machine-wide
  /// frequency and scheduler enforcement, and finished its PowerInfo and
  /// pressure publications. This is the exact observation point for the
  /// composition's thermal kernel-log deduplication and trace evidence.
  /// Called with the thermal lock held; a firmware poll makes this report
  /// before announcing the poll timer's next deadline, and either path makes
  /// it before releasing the lock, so this is a bounded non-sleeping report
  /// that never reenters the thermal space. The evaluation must not be
  /// copied into unbounded composition storage or used to alter enforcement
  /// here; it has already been applied.
  func powerThermalEvaluationApplied(_ evaluation: ThermalZoneEvaluation, at now: UInt64)
  /// Read the current temperature of one firmware thermal zone, in
  /// millidegrees Celsius, or nil when its sensor is unavailable. `zone` is
  /// the registry identifier answered by `registerFirmwareZone` and `owner`
  /// the kernel/firmware authority the composition registered with it; the
  /// implementation owns the map from either to the board's sensor channel.
  /// Called with the thermal lock held, so this is a bounded non-sleeping
  /// register or firmware-fast-channel read and never reenters the thermal
  /// space. A nil answer is fail-closed: the zone's previous sample ages out.
  func powerReadThermalSensor(zone: UInt64, owner: UInt64) -> Int?
  /// The earliest Boot-clock instant at which the thermal space's next
  /// firmware sensor poll is due changed; `UInt64.max` when no firmware
  /// poll entry remains. The implementation programs or disarms the
  /// composition's thermal poll timer for exactly this instant and no
  /// other: registration, removal, owner teardown and each serviced batch
  /// announce only when the earliest deadline moved. Called with the
  /// thermal lock held, so this is a bounded non-sleeping timer-queue or
  /// hardware-deadline operation that never reenters the thermal space.
  /// When the instant has already passed the implementation treats it as
  /// due immediately, as it does every other overdue deadline.
  func powerThermalPollDeadlineChanged(_ deadline: UInt64)
  /// Register a declared wake source if `owner` is a live process entitled
  /// by the device composition to declare `kind` for `device` (Tarwin §26.2,
  /// DeviceKit.md section 16.4): for an interrupt, the driver of a
  /// wake-capable device; for a network pattern, the network service or
  /// driver the composition has bound to that device. The power service
  /// supplies both words and is not trusted to attest them. `register` enters
  /// the wake-source registry and answers whether a fixed slot was free;
  /// call it once, only when the declaration is admissible, inside whatever
  /// composition serialization makes the live-process answer atomic with the
  /// process-exit cleanup that rescinds the owner's registrations. That
  /// serialization is outside the wake-source lock and never calls back into
  /// the machine requirement.
  func powerRegisterWakeSource(
    owner: UInt64, device: UInt64, kind: WakeSourceKind,
    register: () -> PowerWakeSourceRegistration
  ) -> PowerWakeSourceRegistration
  /// Drive a power-off or restart (Tarwin §26.4). The implementation owns
  /// the composition's pinned `SystemShutdown` controller and the device
  /// plane's closures — `sleep` quiesces the device at a validated order
  /// index, `platform` is the power-off or restart primitive invoked only
  /// after every device is down, and `resume` restores one — and calls
  /// `run` once with them. `run` is the power policy's authority-bearing
  /// shutdown operation, executed with the power-policy lock held; the
  /// implementation's own serialization (the controller's owner lock, the
  /// device plane's) is taken inside that lock, never the other way round,
  /// and never reenters the power-policy space. When the result is
  /// `.recovering` a provider could not be restored: the composition's
  /// machinery retries `recover` outside the call until the rollback is
  /// complete, and the machine is degraded until then. An accepted result
  /// is the point of no return; the answer the call already made is the
  /// last the old kernel instance says.
  func powerShutdown(
    kind: ShutdownKind,
    run: (inout SystemShutdown, (Int) -> Bool, (ShutdownKind) -> Bool, (Int) -> Bool)
      -> ShutdownResult
  ) -> ShutdownResult

  /// A shutdown reached the platform's point of no return. The composition
  /// records its `SystemPowerStateMachine` transition to Off and its trace
  /// event here; `kind` distinguishes power-off from restart for the audit
  /// even though both are terminal to this kernel instance. Called with the
  /// power-policy lock held, after the platform primitive has accepted and
  /// before the service call answers. A refused or still-recovering shutdown
  /// produces no call: the machine is still Running.
  func powerShutdownAccepted(_ kind: ShutdownKind, at now: UInt64)

  /// Continue the rollback of a refused shutdown. The implementation yields
  /// the same pinned controller and device-resume closure as
  /// `powerShutdown`; `run` is the policy's recovery operation, executed with
  /// the power-policy lock held. The platform primitive is never part of
  /// recovery: it ran only in the transition whose refusal is being undone.
  /// A machine that cannot reach its controller answers `.recovering`, the
  /// truthful degraded state, never a pretense that rollback completed.
  func powerShutdownRecovery(
    run: (inout SystemShutdown, (Int) -> Bool) -> ShutdownResult
  ) -> ShutdownResult

  /// Visit the composition's pinned sleep controller, or answer nil when the
  /// machine has no sleep composition. Called with the power-policy lock and
  /// the power lock held; the body is the whole synchronous cycle and never
  /// reenters either space.
  func withPowerSleepController<R>(_ body: (inout SystemSleep) -> R) -> R?
  /// What the kernel's timer tables owe a sleep entered now, as
  /// `SuspendPlatform.timersOwed` defines. Nil refuses admission fail-closed.
  func powerSleepTimersOwed() -> SystemSleepTimers?
  /// The live periodic maintenance registration connected standby must
  /// prove, or nil when the composition has none. Ignored for suspend-to-idle.
  func powerSleepMaintenanceWake(for mode: SleepMode) -> UInt64?
  /// The board's wake-source arming for this cycle.
  func powerSleepArmWakeSources(_ mode: SleepMode, token: UInt64) -> Bool
  /// Suspend or resume one device of the validated power plane.
  func powerSleepSuspendDevice(_ node: Int) -> Bool
  func powerSleepResumeDevice(_ node: Int) -> Bool
  /// Disarm the sources of the cycle and drain their latched wakes.
  func powerSleepDisarmAndDrain(token: UInt64) -> Bool
  /// Park every secondary CPU; false leaves all of them running. Before the
  /// first CPU is parked the composition withdraws every dedicated polling
  /// grant and waits for its ring handback, as `suspendRingPolling` defines.
  func powerSleepParkSecondaryCPUs(_ mode: SleepMode, token: UInt64) -> Bool
  /// Prepare memory for self-refresh; false is a refusal before any effect.
  func powerSleepPrepareMemorySelfRefresh() -> Bool
  /// Enter the boot CPU's deepest idle until a wake, programming `wake` as
  /// its independent low-power alarm and checking the gate atomically.
  func powerSleepParkBootCPU(_ mode: SleepMode, token: UInt64, wake: TimerWakePlan)
  func powerSleepFinishMemorySelfRefresh()
  func powerSleepResumeSecondaryCPUs()
  /// A cycle was admitted at `now`, before its first device is touched. The
  /// composition records its `SystemPowerStateMachine` transition and trace
  /// event here.
  func powerSleepAdmitted(_ mode: SleepMode, token: UInt64, at now: UInt64)
  /// A cycle finished with `exit` at `now`. The composition records the
  /// state-machine finish here and arranges for the follow-up it returns to
  /// run after the power locks are released; it also restores the dedicated
  /// polling grants once the policy is running again. A `.recovering` cycle
  /// produces no call until its recovery finishes outside the service call.
  func powerSleepFinished(_ exit: SleepExit, at now: UInt64)
}

extension PowerCallMachine {
  /// Fail closed until a composition pins its sleep controller.
  public func withPowerSleepController<R>(_ body: (inout SystemSleep) -> R) -> R? { nil }
  /// Fail closed until the serialized timer tables are connected.
  public func powerSleepTimersOwed() -> SystemSleepTimers? { nil }
  /// No maintenance wake: connected standby is unsupported.
  public func powerSleepMaintenanceWake(for mode: SleepMode) -> UInt64? { nil }
  public func powerSleepArmWakeSources(_ mode: SleepMode, token: UInt64) -> Bool { false }
  public func powerSleepSuspendDevice(_ node: Int) -> Bool { false }
  public func powerSleepResumeDevice(_ node: Int) -> Bool { false }
  public func powerSleepDisarmAndDrain(token: UInt64) -> Bool { false }
  public func powerSleepParkSecondaryCPUs(_ mode: SleepMode, token: UInt64) -> Bool { false }
  public func powerSleepPrepareMemorySelfRefresh() -> Bool { false }
  public func powerSleepParkBootCPU(_ mode: SleepMode, token: UInt64, wake: TimerWakePlan) {}
  public func powerSleepFinishMemorySelfRefresh() {}
  public func powerSleepResumeSecondaryCPUs() {}
}

extension PowerCallMachine {
  /// No sensor channel: the firmware zone's old sample ages out and the
  /// thermal evaluation fails closed instead of inventing a temperature.
  public func powerReadThermalSensor(zone: UInt64, owner: UInt64) -> Int? { nil }
  /// No thermal poll timer: firmware zones are never read until the
  /// composition programs one, and the evaluations still fail closed.
  public func powerThermalPollDeadlineChanged(_ deadline: UInt64) {}
  /// Observability is composition policy; enforcement is complete either way.
  public func powerThermalEvaluationApplied(_ evaluation: ThermalZoneEvaluation, at now: UInt64) {}
}

extension PowerCallMachine {
  /// Fail closed until a composition connects this decision to DeviceKit's
  /// wake-capable device registry and its process table.
  public func powerRegisterWakeSource(
    owner: UInt64, device: UInt64, kind: WakeSourceKind,
    register: () -> PowerWakeSourceRegistration
  ) -> PowerWakeSourceRegistration {
    .inadmissible
  }

  /// Fail closed until a composition pins a `SystemShutdown` controller
  /// over its validated device power plane: the machine stays up, exactly
  /// as a platform's pre-effect refusal leaves it, and nothing is quiesced,
  /// so no rollback is owed and the policy never leaves `.running`.
  public func powerShutdown(
    kind: ShutdownKind,
    run: (inout SystemShutdown, (Int) -> Bool, (ShutdownKind) -> Bool, (Int) -> Bool)
      -> ShutdownResult
  ) -> ShutdownResult {
    .finished(.platformRefused)
  }

  /// Fail closed as still degraded until a composition can reach its pinned
  /// shutdown controller. Recovery is retried; it is never answered as done
  /// while the device prefix may still be suspended.
  public func powerShutdownRecovery(
    run: (inout SystemShutdown, (Int) -> Bool) -> ShutdownResult
  ) -> ShutdownResult {
    .recovering
  }
}

/// The wake-lock table and the wake alarms, in storage the composition pins
/// for the kernel's life. Reached only through the space, under its lock.
public struct KernelPowerState: ~Copyable {
  var locks: WakeLocks
  var alarms: WakeAlarms
  // The deadline last given to `powerDeadlineChanged`.
  var announced: UInt64 = .max
  public init(locks: consuming WakeLocks, alarms: consuming WakeAlarms) {
    self.locks = locks
    self.alarms = alarms
  }
}

/// The space's record for one WakeLock object.
public struct WakeLockRecord {
  // Under the power lock: the lock the object holds, zero once released.
  fileprivate var lock: UInt64 = 0
  // Under the gate: the free, retired or grace chain; the koid index chain;
  // the pending work and its chain.
  fileprivate var next = -1
  fileprivate var chain = -1
  fileprivate var koid: UInt64 = 0
  fileprivate var work: UInt8 = 0
  fileprivate var workNext = -1
  public init() {}
}

/// The completion a scheduled wake owes: the port, retained until the wake
/// is delivered or cancelled, and the operation reserved on it.
public struct WakeAlarmPort {
  // The koid the alarms of this slot name as their completion's source,
  // issued once when the space is made.
  fileprivate var source: UInt64 = 0
  fileprivate var port: UInt64 = 0
  fileprivate var operation: PortOperation? = nil
  public init() {}
}

// Bits of an object's pending work.
private let workQueued: UInt8 = 1  // on the work chain
private let workClosed: UInt8 = 2  // its last closeable handle has gone
private let workDead: UInt8 = 4  // its last reference has gone

/// The kernel's storage for WakeLock objects and wake alarms (Tarwin §26.2,
/// LibTessera §18.2), and the one place the power state is serialized.
///
/// Nothing is allocated. WakeLock objects come from a fixed pool: creating
/// one takes a slot from a free chain, and an object is found from its
/// header address by arithmetic and from its koid through a chained index,
/// so no operation's cost grows with the number of locks.
///
/// Closing is deferred. `lastHandleClosed` and `destroy` are what the
/// kernel's `CallMachine` hooks call for a `WakeLock`; they run under
/// whatever locks the releasing path holds, so they only put the object on
/// a chain of pending work. Every entry that takes the power lock carries
/// that work out first, and `settle` does it alone: the lock stops holding
/// power when its last handle closes, and a destroyed object's slot is
/// retired. A retired slot returns to the pool only after every handle
/// lookup that could still see its header has left the object space's read
/// epoch (`reclaim`).
///
/// A completion's port is named by koid and reached through the machine's
/// `IoPorts`. The handle of a new lock is posted in the same visit of the
/// port that reserves its room, under the caller's handle-table lock, so a
/// call that fails leaves neither a handle nor a completion behind. A
/// scheduled wake reserves its completion when it is scheduled and keeps
/// the port retained until the wake is delivered or `Port.cancel` withdraws
/// it; the kernel's `PortCallMachine.cancelOperation` routes an operation
/// that `ownsWake` recognizes to `cancelWake`.
///
/// A port delivers the completions of one source object in the order they
/// were reserved, so no two operations here share a source: a wake lock's
/// completion names the new WakeLock object, and each wake alarm names a
/// koid of its own, so a wake due later never holds back one due sooner.
///
/// Locks, outermost first: the power lock, a process's handle-table lock, a
/// port's lock, a wait table's bucket lock, then the gate here (a leaf).
@safe
public struct KernelPowerSpace: ~Copyable, @unchecked Sendable {
  /// The rights of a new WakeLock handle: closing releases; it can be
  /// waited on for PEER_CLOSED, inspected, duplicated and transferred.
  public static var wakeLockRights: UInt64 {
    TarwinRights.duplicate | TarwinRights.transfer | TarwinRights.wait | TarwinRights.inspect
  }
  /// The size of version 1 of the WakeLock information record.
  public static var infoBytes: UInt64 { 96 }

  public let objects: UnsafePointer<KernelObjectSpace>
  private let koids: UnsafePointer<KoidSource>
  private let state: UnsafeMutablePointer<KernelPowerState>
  private let backend: PowerCallBackend
  let page: UnsafeRawBufferPointer

  private let records: PowerSlab<WakeLockRecord>
  private let headers: PowerSlab<ObjectHeader>
  private let index: PowerSlab<Int>
  private let objectOfLock: PowerSlab<Int>
  private let alarmPorts: PowerSlab<WakeAlarmPort>

  private let power = KernelSpinLock()
  private let gate = KernelSpinLock()
  // All under the gate; -1 ends a chain.
  private let freeHead = Atomic<Int>(-1)
  private let workHead = Atomic<Int>(-1)
  private let retiredHead = Atomic<Int>(-1)
  private let graceHead = Atomic<Int>(-1)
  private let graceTicket = Atomic<UInt64>(0)
  // Read without the gate.
  private let live = Atomic<Int>(0)
  private let pending = Atomic<Int>(0)
  private let retired = Atomic<Int>(0)

  /// All storage is the caller's, pinned for the life of the space and
  /// reached only through it. `state` holds the wake-lock table and the
  /// wake alarms. `lockRecords` and `lockHeaders` hold one element per
  /// WakeLock object that can exist or wait out its grace period, at least
  /// as many as the table has locks; `lockIndex` has a power-of-two count;
  /// `objectOfLock` has one element per lock of the table and `alarmPorts`
  /// one per alarm. `page` is the kernel's mapping of the power page, which
  /// must hold a published sample. One koid per alarm is issued from
  /// `koids` here, once.
  // Invariant: The caller's promise above, taken once. Every slab index
  // written below is inside the count just checked.
  public init?(
    objects: UnsafePointer<KernelObjectSpace>, koids: UnsafePointer<KoidSource>,
    state: UnsafeMutablePointer<KernelPowerState>, policy: WakeLockPolicy,
    page: UnsafeRawBufferPointer,
    lockRecords: UnsafeMutableBufferPointer<WakeLockRecord>,
    lockHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    lockIndex: UnsafeMutableBufferPointer<Int>,
    objectOfLock: UnsafeMutableBufferPointer<Int>,
    alarmPorts: UnsafeMutableBufferPointer<WakeAlarmPort>
  ) {
    guard let records = unsafe PowerSlab(lockRecords),
      let headers = unsafe PowerSlab(lockHeaders), let index = unsafe PowerSlab(lockIndex),
      let ofLock = unsafe PowerSlab(objectOfLock), let ports = unsafe PowerSlab(alarmPorts),
      headers.count == records.count, index.count & (index.count - 1) == 0,
      unsafe ofLock.count == state.pointee.locks.limit,
      unsafe records.count >= state.pointee.locks.limit,
      unsafe ports.count == state.pointee.alarms.limit
    else { return nil }
    var probe = InlineArray<64, UInt8>(repeating: 0)
    let published = withUnsafeMutableBytes(of: &probe) {
      unsafe copyPowerInfo(from: page, into: $0)
    }
    guard published else { return nil }
    for slot in 0..<ports.count {
      guard let koid = unsafe koids.pointee.issue() else { return nil }
      ports.initialize(slot, to: WakeAlarmPort())
      ports[slot].source = koid
    }
    unsafe self.objects = objects
    unsafe self.koids = koids
    unsafe self.state = state
    backend = PowerCallBackend(policy: policy)
    unsafe self.page = page
    self.records = records
    self.headers = headers
    self.index = index
    self.objectOfLock = ofLock
    self.alarmPorts = ports
    for slot in 0..<records.count {
      records.initialize(slot, to: WakeLockRecord())
      records[slot].next = slot + 1 < records.count ? slot + 1 : -1
    }
    freeHead.store(0, ordering: .relaxed)
    for bucket in 0..<index.count { index.initialize(bucket, to: -1) }
    for slot in 0..<ofLock.count { ofLock.initialize(slot, to: -1) }
  }

  /// WakeLock objects that exist: created and not yet destroyed.
  public var objectCount: Int { live.load(ordering: .acquiring) }
  /// Objects with a close or a destruction `settle` has still to carry out.
  public var pendingCount: Int { pending.load(ordering: .acquiring) }
  /// Destroyed objects whose slots `reclaim` has still to return to the pool.
  public var retiredCount: Int { retired.load(ordering: .acquiring) }

  private func bucket(_ koid: UInt64) -> Int {
    Int(truncatingIfNeeded: (koid &* 0x9e37_79b9_7f4a_7c15) >> 32) & (index.count - 1)
  }

  // Caller holds the gate.
  private func find(_ koid: UInt64) -> Int {
    var at = index[bucket(koid)]
    while at != -1, records[at].koid != koid { at = records[at].chain }
    return at
  }

  // Caller holds the gate. Removes `slot` from the koid index.
  private func unlink(_ slot: Int) {
    let b = bucket(records[slot].koid)
    var at = index[b]
    if at == slot {
      index[b] = records[slot].chain
    } else {
      while at != -1 {
        let next = records[at].chain
        if next == slot {
          records[at].chain = records[slot].chain
          break
        }
        at = next
      }
    }
    records[slot].chain = -1
    records[slot].koid = 0
  }

  private func enqueue(_ slot: Int, _ bits: UInt8) {
    // Caller holds the gate.
    let before = records[slot].work
    records[slot].work = before | bits | workQueued
    guard before & workQueued == 0 else { return }
    records[slot].workNext = workHead.load(ordering: .relaxed)
    workHead.store(slot, ordering: .relaxed)
    pending.wrappingAdd(1, ordering: .relaxed)
  }

  /// Whether `header` is one of this space's WakeLock objects.
  // Invariant: The address is only compared with the slab.
  public func owns(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    unsafe headers.slot(of: UnsafeRawPointer(header)) != nil
  }

  /// The last closeable handle to the WakeLock with this koid has gone (the
  /// kernel's `CallMachine.lastHandleClosed`): the lock stops holding power
  /// at the next `settle`. Constant work under a leaf lock.
  public func lastHandleClosed(koid: UInt64) {
    gate.lock()
    let slot = find(koid)
    if slot != -1 { enqueue(slot, workClosed) }
    gate.unlock()
  }

  /// The last reference to `header` has gone (the kernel's
  /// `CallMachine.destroy`). True when it was one of the space's objects.
  /// Constant work under a leaf lock.
  // Invariant: The address is located in the slab, never followed here.
  public func destroy(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return false }
    gate.lock()
    enqueue(slot, workClosed | workDead)
    gate.unlock()
    return true
  }

  // Caller holds the power lock. Carries out the queued closes and
  // destructions; returns how many objects it handled.
  // Invariant: `state` is the pinned state the initializer was promised,
  // serialized by the power lock; chain links are object slots.
  private func drain() -> Int {
    guard pending.load(ordering: .acquiring) != 0 else { return 0 }
    var handled = 0
    while true {
      gate.lock()
      let slot = workHead.load(ordering: .relaxed)
      guard slot != -1 else {
        gate.unlock()
        return handled
      }
      workHead.store(records[slot].workNext, ordering: .relaxed)
      let work = records[slot].work
      records[slot].work = 0
      records[slot].workNext = -1
      if work & workDead != 0 { unlink(slot) }
      gate.unlock()
      pending.wrappingSubtract(1, ordering: .relaxed)
      let lock = records[slot].lock
      if lock != 0 {
        records[slot].lock = 0
        if let at = WakeLocks.slot(of: lock, limit: objectOfLock.count) { objectOfLock[at] = -1 }
        _ = unsafe state.pointee.locks.release(lock)
      }
      if work & workDead != 0 {
        gate.lock()
        records[slot].next = retiredHead.load(ordering: .relaxed)
        retiredHead.store(slot, ordering: .relaxed)
        gate.unlock()
        live.wrappingSubtract(1, ordering: .relaxed)
        retired.wrappingAdd(1, ordering: .relaxed)
      }
      handled += 1
    }
  }

  // Caller holds the power lock: tell the machine when the earliest work
  // moved.
  // Invariant: As for `drain`.
  private func announce<M: PowerCallMachine>(_ machine: M) {
    var next = UInt64.max
    if let expiry = unsafe state.pointee.locks.nextExpiry { next = expiry }
    if let wake = unsafe state.pointee.alarms.nextDeadline, wake < next { next = wake }
    guard unsafe next != state.pointee.announced else { return }
    unsafe state.pointee.announced = next
    machine.powerDeadlineChanged(next)
  }

  /// Run `body` on the power state with the lock held and the pending
  /// closes carried out.
  // Invariant: As for `drain`.
  func locked<M: PowerCallMachine, R>(
    _ machine: M, _ body: (inout WakeLocks, inout WakeAlarms, PowerCallBackend) -> R
  ) -> R {
    power.lock()
    _ = drain()
    let result = unsafe body(&state.pointee.locks, &state.pointee.alarms, backend)
    announce(machine)
    power.unlock()
    return result
  }

  /// Carry out the closes and destructions queued since the last entry: a
  /// lock whose last handle closed stops holding power here. The kernel
  /// calls it after a call that closed handles and when a process's table
  /// has been drained, outside every handle-table lock. One step per
  /// object; returns how many it handled.
  @discardableResult
  public func settle<M: PowerCallMachine>(machine: M) -> Int {
    guard pending.load(ordering: .acquiring) != 0 else { return 0 }
    power.lock()
    let handled = drain()
    announce(machine)
    power.unlock()
    return handled
  }

  /// The timer the machine programmed for `powerDeadlineChanged` fired, or
  /// suspend admission is about to read the state: end every wake lock
  /// whose deadline has passed and deliver at most `limit` scheduled wakes
  /// that are due, earliest first. True when more wakes may be due.
  public func service<M: PowerCallMachine>(machine: M, limit: Int = 16) -> Bool {
    var host = KernelPowerHost(space: self, machine: machine)
    return locked(machine) { locks, alarms, backend in
      backend.expireWakeLocks(locks: &locks, host: &host)
      return backend.deliverWakes(limit: limit, alarms: &alarms, host: &host) == limit
    }
  }

  /// The power service revokes one wake lock under thermal or battery
  /// policy (the identifier is the one `withState` shows): the lock stops
  /// holding power, its handles assert PEER_CLOSED and its information
  /// reports the revocation. False when it no longer holds power.
  public func revoke<M: PowerCallMachine>(_ lock: UInt64, machine: M) -> Bool {
    var host = KernelPowerHost(space: self, machine: machine)
    return locked(machine) { locks, _, backend in
      backend.revokeWakeLock(lock, locks: &locks, host: &host)
    }
  }

  /// Read the power state consistently, with expired locks already ended:
  /// suspend admission (`preventsSystemSleep`, `preventsSleep`), the wake
  /// alarm the platform programs (`nextWakeLimit`) and the power service's
  /// view of who holds what (`forEachHolder`). The body must not sleep or
  /// reenter the space.
  public func withState<M: PowerCallMachine, R>(
    machine: M, _ body: (borrowing WakeLocks, borrowing WakeAlarms) -> R
  ) -> R {
    var host = KernelPowerHost(space: self, machine: machine)
    return locked(machine) { locks, alarms, backend in
      backend.expireWakeLocks(locks: &locks, host: &host)
      return body(locks, alarms)
    }
  }

  /// Whether a port operation whose source object is `source` is a
  /// scheduled wake of this space: what the kernel asks to route a
  /// cancelled operation. Constant work, no lock.
  public func ownsWake(source: UInt64, operation: PortOperation) -> Bool {
    guard let slot = WakeAlarms.slot(of: operation.attachment, limit: alarmPorts.count) else {
      return false
    }
    return alarmPorts[slot].source == source
  }

  /// The source koid the alarm `id` names in its completion; zero for none.
  func source(alarm id: UInt64) -> UInt64 {
    guard let slot = WakeAlarms.slot(of: id, limit: alarmPorts.count) else { return 0 }
    return alarmPorts[slot].source
  }

  /// `Port.cancel` withdrew an operation `ownsWake` recognized: drop the
  /// wake alarm it belongs to and acknowledge the cancellation, which posts
  /// `Cancelled`. A wake that was already delivered is left alone.
  public func cancelWake<M: PowerCallMachine>(
    port: UInt64, operation: PortOperation, machine: M
  ) {
    var host = KernelPowerHost(space: self, machine: machine)
    locked(machine) { _, alarms, backend in
      let id = operation.attachment
      guard let slot = WakeAlarms.slot(of: id, limit: alarmPorts.count),
        alarmPorts[slot].port == port, alarmPorts[slot].operation == operation,
        alarms.alarm(id: id) != nil
      else { return }
      host.attachment = id
      _ = backend.cancelWake(id, alarms: &alarms, host: &host)
    }
  }

  /// `Object.info` for a WakeLock (the kernel's `CallMachine.objectInfo`):
  /// version 1 is 96 little-endian bytes: the state (0 active, 1 expired,
  /// 2 revoked) and the kind as `UInt32`, the acquiring process's koid, the
  /// Boot-clock deadline (zero when the lock has none), the reason's length
  /// as `UInt64`, and the reason in 64 bytes.
  // Invariant: `object` is a header the call layer holds a reference to;
  // the record is built in kernel scratch and leaves through the machine's
  // fault-recoverable accessor.
  public func info<M: PowerCallMachine>(
    _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
    bytesAvailable: UInt64, machine: M
  ) -> ObjectInfoOutcome {
    guard version == 1, let slot = unsafe headers.slot(of: UnsafeRawPointer(object)) else {
      return .unsupported
    }
    guard bytesAvailable >= Self.infoBytes else { return .bufferTooSmall(Self.infoBytes) }
    var record = InlineArray<96, UInt8>(repeating: 0)
    let found: Bool = locked(machine) { locks, _, _ in
      let id = records[slot].lock
      guard id != 0, let holder = locks.holder(id: id), let state = locks.state(id: id) else {
        return false
      }
      func put(_ value: UInt64, _ offset: Int, _ bytes: Int) {
        for i in 0..<bytes { record[offset + i] = UInt8(truncatingIfNeeded: value >> UInt64(i * 8)) }
      }
      put(UInt64(state.rawValue), 0, 4)
      put(UInt64(holder.kind.rawValue), 4, 4)
      put(holder.process, 8, 8)
      put(holder.deadline ?? 0, 16, 8)
      var length = 0
      while length < WakeLockReason.maximumBytes, let byte = holder.reason.byte(at: length) {
        record[32 + length] = byte
        length += 1
      }
      put(UInt64(length), 24, 8)
      return true
    }
    // A lock whose last handle has closed has no record; the caller's
    // handle is then one a concurrent close just invalidated.
    guard found else { return .unsupported }
    let written = withUnsafeBytes(of: &record) {
      unsafe copyBytesToUser(
        to: address, from: $0, range: machine.userRange, primitive: machine.copy)
    }
    return written ? .written(Self.infoBytes) : .fault
  }

  /// Drive the read epoch: return the destroyed objects whose readers have
  /// all left to the pool, then start a grace period for those destroyed
  /// since. One step per object returned; call it from a timer tick or an
  /// idle CPU while `retiredCount` is nonzero. Returns the number returned.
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

  // MARK: What the host of one entry does, under the power lock.

  /// Make the object of the lock `lock` and return its header, holding the
  /// creator's reference. Nil when the pool is empty.
  // Invariant: `koids` is the pinned source the initializer was promised;
  // the slot is the caller's alone until its header is published.
  func create(lock: UInt64, ownerJob: UInt64) -> UnsafePointer<ObjectHeader>? {
    guard let at = WakeLocks.slot(of: lock, limit: objectOfLock.count),
      let header = unsafe ObjectHeader(
        source: koids.pointee, ownerJob: ownerJob, kind: TarwinKind.wakeLock,
        maximumRights: Self.wakeLockRights)
    else { return nil }
    gate.lock()
    let slot = freeHead.load(ordering: .relaxed)
    guard slot != -1 else {
      gate.unlock()
      return nil
    }
    freeHead.store(records[slot].next, ordering: .relaxed)
    let koid = header.koid
    headers.initialize(slot, to: header)
    records[slot].next = -1
    records[slot].koid = koid
    records[slot].work = 0
    records[slot].workNext = -1
    let b = bucket(koid)
    records[slot].chain = index[b]
    index[b] = slot
    gate.unlock()
    records[slot].lock = lock
    objectOfLock[at] = slot
    live.wrappingAdd(1, ordering: .relaxed)
    return unsafe UnsafePointer(headers.address(slot))
  }

  /// The object `create` made got no handle: it holds no lock any more (the
  /// caller releases the lock in the table itself).
  // Invariant: `header` came from `create`.
  func disown(_ header: UnsafePointer<ObjectHeader>) {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return }
    let lock = records[slot].lock
    records[slot].lock = 0
    if let at = WakeLocks.slot(of: lock, limit: objectOfLock.count) { objectOfLock[at] = -1 }
  }

  /// The header of the object that holds `lock`, or nil.
  // Invariant: The address stays inside the slab.
  func object(of lock: UInt64) -> UnsafePointer<ObjectHeader>? {
    guard let at = WakeLocks.slot(of: lock, limit: objectOfLock.count), objectOfLock[at] != -1,
      records[objectOfLock[at]].lock == lock
    else { return nil }
    return unsafe UnsafePointer(headers.address(objectOfLock[at]))
  }

  func bind(alarm id: UInt64, port: UInt64, operation: PortOperation) {
    guard let slot = WakeAlarms.slot(of: id, limit: alarmPorts.count) else { return }
    alarmPorts[slot].port = port
    alarmPorts[slot].operation = operation
  }

  func takePort(alarm id: UInt64) -> (port: UInt64, operation: PortOperation)? {
    guard let slot = WakeAlarms.slot(of: id, limit: alarmPorts.count),
      let operation = alarmPorts[slot].operation
    else { return nil }
    let port = alarmPorts[slot].port
    alarmPorts[slot].port = 0
    alarmPorts[slot].operation = nil
    return (port, operation)
  }
}
