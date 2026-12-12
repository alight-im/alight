import KCore
import TarwinArchHostedMachine
import TarwinSched
import TarwinSchedKernel
import TarwinTime

/// The hosted name of the scheduler's serialized deep-deadline withdrawal
/// evidence. Which case applies is decided by the CPU executing the hotplug
/// operation: only the lane owner may write its architectural comparator,
/// while a foreign CPU receives exact owner-kick evidence.
public typealias HostedKernelSchedulerDeepWithdrawal = KernelSchedulerDeepDeadlineWithdrawal

/// The exact gate at which a quiesce-then-withdraw hotplug sequence stopped.
/// `.evacuationIncomplete` means the caller's proof still names residents,
/// timers or an incomplete scan, so the owner comparator was not touched.
/// `.quiescenceRefused` means there is no positive owner-local comparator
/// retirement evidence, so withdrawal was not attempted. `.withdrawalUnavailable`
/// means quiescence retired but the CPU, registration identity or lane evidence
/// refused the center mutation. Only `.withdrawn` carries center withdrawal
/// evidence.
public enum HostedKernelEvacuatedDeepWithdrawalOutcome {
  case evacuationIncomplete
  case quiescenceRefused
  case withdrawalUnavailable
  case withdrawn(HostedKernelSchedulerDeepWithdrawal)
}

/// The pinned bytes of one composed scheduler. This non-generic owner is
/// what an idle CPU closure retains: the composition's generic owner type is
/// only static kernel wiring and need not cross the CPU boundary.
private final class PinnedKernelSchedulerStorage: @unchecked Sendable {
  let bytes: UnsafeMutableRawBufferPointer

  init(byteCount: Int) {
    bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: byteCount, alignment: 64)
  }

  deinit {
    bytes.deallocate()
  }
}

/// The pinned scan memory of the composition's bounded evacuation passes.
/// One object is enough for the machine because `KernelScheduler.evacuateOffline`
/// holds the scheduler lock for the whole pass; its width is the pass budget,
/// never a machine-wide allocation.
private final class PinnedEvacuationScanStorage: @unchecked Sendable {
  let threads: UnsafeMutableBufferPointer<UInt64>

  init(count: Int) {
    threads = .allocate(capacity: count)
    threads.initialize(repeating: 0)
  }

  deinit {
    threads.baseAddress?.deinitialize(count: threads.count)
    threads.deallocate()
  }
}

/// The pinned queue, call and dispatcher storage of the scheduler's
/// deep-comparator remote quiescence mechanism. Unlike the probe and target
/// boot compositions, hosted construction uses the host allocator; the
/// ownership contract is unchanged. Every object is initialized exactly once
/// before a CPU can post through it, and this owner releases it only when no
/// virtual CPU can use the composition again.
private final class PinnedDeepTimerRemoteCallStorage: @unchecked Sendable {
  private let queues: UnsafeMutableBufferPointer<KernelRemoteCallQueue>
  private let quiesceCalls: UnsafeMutableBufferPointer<KernelRemoteCall>
  private let postQuiescenceBody: (Int) -> KernelSchedulerDeepTimerQuiescencePost
  private let hasPendingCallsBody: (Int) -> Bool?
  private let quiescedBody: (Int) -> Bool
  private let interruptBody: (Int) -> Void
  private let waitForQuiescenceBody:
    (Int, KernelSchedulerDeepTimerQuiescenceInterruptPolicy, UInt64, () -> UInt64, (Int) -> Bool, () -> Void)
      -> KernelSchedulerDeepTimerQuiescenceWait
  private let deinitializeBody: () -> Void

  init?<Platform: KernelSchedulerPlatform>(cpuCount: Int, platform: Platform.Type) {
    guard cpuCount > 0 else { return nil }
    let queues = UnsafeMutableBufferPointer<KernelRemoteCallQueue>.allocate(capacity: cpuCount)
    let quiesceCalls = UnsafeMutableBufferPointer<KernelRemoteCall>.allocate(capacity: cpuCount)
    let remoteCalls = UnsafeMutablePointer<KernelSchedulerDeepTimerRemoteCalls<Platform>>.allocate(
      capacity: 1)
    guard
      let composed = unsafe KernelSchedulerDeepTimerRemoteCalls<Platform>(
        initializingQueues: queues, quiesceCalls: quiesceCalls)
    else {
      queues.deallocate()
      quiesceCalls.deallocate()
      remoteCalls.deallocate()
      return nil
    }
    unsafe remoteCalls.initialize(to: consume composed)
    self.queues = queues
    self.quiesceCalls = quiesceCalls
    // These closures intentionally capture the typed storage pointer rather
    // than `self`: the non-generic owner is what crosses the hosted remote
    // closure boundary, while the typed object remains pinned exactly as the
    // kernel remote-call contract requires.
    self.postQuiescenceBody = { cpu in
      unsafe remoteCalls.pointee.postQuiescence(on: cpu)
    }
    self.hasPendingCallsBody = { cpu in
      unsafe remoteCalls.pointee.hasPendingCalls(on: cpu)
    }
    self.quiescedBody = { cpu in
      unsafe remoteCalls.pointee.quiesced(on: cpu)
    }
    self.interruptBody = { cpu in
      _ = unsafe remoteCalls.pointee.interrupt(on: cpu)
    }
    self.waitForQuiescenceBody = { cpu, policy, timeoutTicks, now, send, spin in
      unsafe remoteCalls.pointee.waitForQuiescence(
        on: cpu, interruptPolicy: policy, timeoutTicks: timeoutTicks,
        now: now, send: send, spin: spin)
    }
    self.deinitializeBody = {
      unsafe remoteCalls.deinitialize(count: 1)
      unsafe remoteCalls.deallocate()
    }
  }

  func postQuiescence(on cpu: Int) -> KernelSchedulerDeepTimerQuiescencePost {
    postQuiescenceBody(cpu)
  }

  func hasPendingCalls(on cpu: Int) -> Bool? { hasPendingCallsBody(cpu) }

  func quiesced(on cpu: Int) -> Bool { quiescedBody(cpu) }

  /// Run the typed object's bounded posting, transport and retirement wait
  /// while this non-generic owner only carries the machine hooks across the
  /// hosted closure boundary.
  func waitForQuiescence(
    on cpu: Int, interruptPolicy: KernelSchedulerDeepTimerQuiescenceInterruptPolicy,
    timeoutTicks: UInt64, now: () -> UInt64,
    send: (Int) -> Bool, spin: () -> Void
  ) -> KernelSchedulerDeepTimerQuiescenceWait {
    waitForQuiescenceBody(cpu, interruptPolicy, timeoutTicks, now, send, spin)
  }

  /// Drain the pinned object on the machine-selected owner CPU.
  func interrupt(on cpu: Int) { interruptBody(cpu) }

  deinit {
    deinitializeBody()
    queues.deinitialize()
    queues.deallocate()
    quiesceCalls.deinitialize()
    quiesceCalls.deallocate()
  }
}

/// The owner fault endpoint as a sendable object a CPU-entry closure can
/// carry. The endpoint itself remains the owner's exact kernel fault path.
private final class HostedKernelEntryFaultHandler<Owner: HostedKernelSchedulerOwner>:
  @unchecked Sendable
{
  func fault(_ fault: KernelSchedulerFault) -> Never { Owner.fault(fault) }
}

/// The scheduler idle endpoint as a non-generic object a CPU-entry closure
/// can carry. The endpoint owns the pinned scheduler storage together with
/// one scheduler value naming it; the composition's owner type remains boot
/// wiring and does not cross the CPU boundary.
private final class HostedKernelIdleContext: @unchecked Sendable {
  private let enterIdle: () -> Never

  init<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, storage: PinnedKernelSchedulerStorage
  ) {
    enterIdle = { [storage] in scheduler.idle() }
  }

  func idle() -> Never { enterIdle() }
}

/// A hosted kernel scheduler composed in memory the composition itself pins.
///
/// Boot otherwise had to repeat the same fragile sequence by hand: derive
/// exactly one processor description per hosted CPU, size
/// `KernelScheduler.storageBytes` with the same thread, timer and wait-edge
/// geometry, pin the bytes for the scheduler's lifetime, and compose the
/// machine boundary whose frequency, idle, accounting and deep-timer hooks
/// come from the owner. This type makes that sequence one validated boot
/// operation. The scheduler value it publishes may be copied because every
/// copy names the same pinned storage; the composition object must stay
/// alive for the kernel's lifetime.
///
/// The owner remains the kernel object graph: thread records, placement
/// facts, clock objects, timer lanes, accounting objects and fault policy
/// are not duplicated here. Construction is deliberately allocation-based
/// hosted boot composition; target kernels reserve their scheduler memory
/// from their own boot allocator and call `KernelScheduler.compose`
/// directly with the same geometry.
public final class HostedKernelSchedulerComposition<Owner: HostedKernelSchedulerOwner>:
  @unchecked Sendable
{
  public typealias Platform = HostedKernelSchedulerPlatform<Owner>
  public typealias Scheduler = KernelScheduler<Platform>

  /// The composed scheduler. Copies name this same scheduler.
  public let scheduler: Scheduler
  public let threadsPerCPU: Int
  public let timerSlotsPerCPU: Int
  public let waitEdges: Int
  /// The bounded hotplug evacuation pass budget this composition carries.
  public let evacuationThreadsPerPass: Int

  /// The machine wake-alarm multiplex this composition pins for deep idle.
  /// The machine has one alarm and boot decides which composition owns that
  /// hardware resource; vending it here keeps the ownership choice in the
  /// same boot operation that composes the idle states needing it. Merely
  /// holding this object programs nothing: the hardware is claimed only
  /// when the owner answers it from `idleWakeAlarm` and a processor
  /// actually registers a timer-stopping idle wake. An owner that leaves
  /// the platform default in place keeps the fail-closed architectural
  /// wait exactly as before.
  public let idleWakeAlarm: HostedKernelIdleWakeAlarm

  /// The pinned storage `scheduler` was composed in. It is never exposed:
  /// exposing it would let a caller invalidate the composition's lifetime
  /// rule while virtual CPUs are running.
  private let storage: PinnedKernelSchedulerStorage
  /// The pinned scan memory backing `evacuateOffline`.
  private let evacuationScanStorage: PinnedEvacuationScanStorage
  /// The pinned deep-comparator quiescence queues backing
  /// `quiesceDeepTimerComparator(on:)`.
  private let deepTimerRemoteCalls: PinnedDeepTimerRemoteCallStorage

  /// The entry address secondary CPUs are started at. It names the
  /// composition's pinned kernel memory, as the trampoline's physical
  /// address names kernel memory on hardware: the value only has to be
  /// aligned, unique and stable for the kernel's lifetime, which the
  /// pinned storage's base is.
  public let secondaryEntryAddress: UInt64

  /// The rendezvous arriving secondaries write themselves into.
  private let rendezvous: SecondaryBootRendezvous

  /// Every CPU's pinned block, replicated in one layout.
  private let perCPUBlocks: HostedKernelPerCPUBlocks
  /// The non-generic operation every CPU runs at its kernel entry.
  private let entryRunner: HostedKernelEntryRunner
  /// The non-generic idle endpoint every CPU enters after its entry.
  private let idleContext: HostedKernelIdleContext

  /// Compose the hosted machine's scheduler. Nil when the machine and its
  /// scheduler tables disagree, the feature and efficiency vectors do not
  /// have exactly one entry per CPU, the owner's clocks cannot read the
  /// machine's present counter, the machine lacks the mandatory entropy
  /// source of section 5.2, or the scheduler refuses the geometry.
  ///
  /// `features` and `efficiency` are boot's processor facts because the
  /// hosted frequency and core tables do not carry instruction requirements
  /// or the section 12.6 efficiency class. The clock pointer must remain
  /// pinned and owned by the kernel for the scheduler's lifetime.
  /// `evacuationThreadsPerPass` is the bounded hotplug scan budget: one pass
  /// may inspect at most that many resident threads and migrate at most that
  /// many sleep timers, however large the machine or the leaving queue is.
  public init?(
    threadsPerCPU: Int, timerSlotsPerCPU: Int, waitEdges: Int = 0,
    evacuationThreadsPerPass: Int = 8,
    features: [UInt64], efficiency: [Bool], clocks: UnsafePointer<SystemClocks>,
    policy: KernelSchedulerPolicy = KernelSchedulerPolicy()
  ) {
    let machine = Owner.machine
    let counter = machine.counter()
    guard machine.cpuCount > 0, evacuationThreadsPerPass > 0,
      let cpus = Owner.schedulerTables.kernelSchedulerCPUs(
        features: features, efficiency: efficiency),
      cpus.count == machine.cpuCount,
      let bytes = Scheduler.storageBytes(
        cpus: machine.cpuCount, threadsPerCPU: threadsPerCPU,
        timerSlots: timerSlotsPerCPU, waitEdges: waitEdges),
      let time = clocks.pointee.read(counter: counter)
    else { return nil }

    let storage = PinnedKernelSchedulerStorage(byteCount: bytes)
    let composed = cpus.withUnsafeBufferPointer { cpus in
      Scheduler.compose(
        in: storage.bytes, cpus: cpus, clocks: clocks,
        threadsPerCPU: threadsPerCPU, timerSlots: timerSlotsPerCPU,
        waitEdges: waitEdges, now: time.monotonic, policy: policy,
        machine: { cpu in Platform.machine(on: cpu) })
    }
    guard let scheduler = composed,
      let perCPUBlocks = HostedKernelPerCPUBlocks(cpuCount: machine.cpuCount),
      let entryKeys = HostedKernelEntryKeySource(machine: machine),
      let deepTimerRemoteCalls = PinnedDeepTimerRemoteCallStorage(
        cpuCount: machine.cpuCount, platform: Platform.self)
    else { return nil }
    let entryRunner = HostedKernelEntryRunner(blocks: perCPUBlocks, keys: entryKeys)
    let idleContext = HostedKernelIdleContext(scheduler: scheduler, storage: storage)

    // The hosted machine's frequency topology is fixed boot evidence. There
    // is no later driver-arrival event from which `reviewFrequency` could be
    // called, so arm every governed compact cluster before the scheduler is
    // published to any CPU. The scheduler itself bounds the scan by its
    // composed clusters and leaves point-less domains dormant.
    scheduler.activateFrequencyAtBoot(now: time.monotonic)

    // Declare the kernel entry firmware sends started CPUs to before any
    // start can be requested, exactly as the trampoline is in place before
    // the first `CPU_ON` on hardware. The entry's first kernel code installs
    // the CPU's pointer keys and execution controls (section 6.7), then its
    // per-CPU base (section 8.4); the CPU's rendezvous write records that
    // established state, and only then does the CPU become the scheduler's
    // idle context. The closure intentionally retains the pinned storage and
    // entry objects, so they cannot be released under a running CPU, and it
    // does not retain the composition: the machine's entry table keeps it
    // for the machine's lifetime either way.
    guard let base = storage.bytes.baseAddress else { return nil }
    let entry = UInt64(UInt(bitPattern: base))
    let rendezvous = SecondaryBootRendezvous(cpuCount: machine.cpuCount)
    let faultHandler = HostedKernelEntryFaultHandler<Owner>()
    guard machine.declareSecondaryEntry(at: entry, { context in
      _ = storage
      let cpu = Int(truncatingIfNeeded: context)
      let record = entryRunner.perform(
        forCPU: cpu, machine: machine,
        fault: { fault in faultHandler.fault(fault) })
      rendezvous.arrive(cpu: cpu, entry: record)
      idleContext.idle()
    })
    else { return nil }

    self.scheduler = scheduler
    self.threadsPerCPU = threadsPerCPU
    self.timerSlotsPerCPU = timerSlotsPerCPU
    self.waitEdges = waitEdges
    self.evacuationThreadsPerPass = evacuationThreadsPerPass
    idleWakeAlarm = HostedKernelIdleWakeAlarm(machine: machine)
    self.storage = storage
    self.evacuationScanStorage = PinnedEvacuationScanStorage(count: evacuationThreadsPerPass)
    self.deepTimerRemoteCalls = deepTimerRemoteCalls
    self.secondaryEntryAddress = entry
    self.rendezvous = rendezvous
    self.perCPUBlocks = perCPUBlocks
    self.entryRunner = entryRunner
    self.idleContext = idleContext
  }

  /// Run the boot CPU's entry sequence without entering idle. This is the
  /// operation `enterBootCPU` composes; hosted validation uses it to inspect
  /// the established state before the point of no return.
  func performBootKernelEntry() -> HostedKernelEntryRecord {
    entryRunner.perform(
      forCPU: 0, machine: Owner.machine,
      fault: { fault in Owner.fault(fault) })
  }

  /// Enter the boot processor into the same kernel CPU sequence a firmware
  /// started secondary runs, then make it the scheduler's boot idle context.
  /// This is where boot ends after it has composed the kernel and started
  /// the secondaries: the boot CPU is never started through firmware because
  /// it is already executing the kernel.
  public func enterBootCPU() -> Never {
    guard Owner.machine.currentCPU == 0 else { Owner.fault(.processorMissing) }
    _ = performBootKernelEntry()
    idleContext.idle()
  }

  /// The logical processor number in one CPU's pinned block.
  func perCPUProcessorNumber(forCPU cpu: Int) -> UInt64? {
    perCPUBlocks.processorNumber(forCPU: cpu)
  }

  /// Run one bounded evacuation pass for a processor being taken offline,
  /// using the scan memory the composition pinned at boot. The width of that
  /// memory is the pass budget, so the interrupt-masked cost stays bounded by
  /// composition policy rather than by how populated the machine or run queue
  /// is. Hotplug calls this operation repeatedly until zero remaining threads
  /// and timers exactly prove the processor empty, or until the failure
  /// evidence names the state it must wait for. Nil only for a CPU the
  /// machine does not have.
  public func evacuateOffline(_ cpu: Int) -> KernelSchedulerEvacuation? {
    scheduler.evacuateOffline(cpu, threads: evacuationScanStorage.threads)
  }

  /// Drive evacuation through at most `maximumPasses` of the composition's
  /// bounded passes, using the same pinned scan memory and exact continuation
  /// rule as the scheduler. The scheduler lock is still released between
  /// passes; the pass count is the hosted hotplug controller's explicit
  /// latency budget, never permission to widen one evacuation critical
  /// section. When the returned continuation is `.scanRequired` or
  /// `.timerDrainRequired`, the budget ended while immediate rotating-scan or
  /// timer-drain progress remained. A waiting continuation is stable exact
  /// evidence: hotplug must wait for the named resident or timer state rather
  /// than spinning scheduler passes.
  public func evacuateOfflineBounded(
    _ cpu: Int, maximumPasses: Int
  ) -> KernelSchedulerEvacuationProgress? {
    scheduler.evacuateOfflineBounded(
      cpu, threads: evacuationScanStorage.threads, maximumPasses: maximumPasses)
  }

  /// Resume or start the exact evacuation drive of one processor in
  /// `progress`, still bounded to `maximumPasses` of this composition's
  /// pinned-width passes. The hosted hotplug controller uses this form when
  /// a scan budget ran out or when it waited for the resident/timer state a
  /// previous drive named: restarting fresh evidence would erase migration
  /// and first-refusal history even though the run queue's rotating cursor
  /// had continued correctly. False means the CPU, pass bound or progress's
  /// processor identity is invalid.
  @discardableResult
  public func evacuateOfflineBounded(
    _ cpu: Int, maximumPasses: Int,
    into progress: inout KernelSchedulerEvacuationProgress
  ) -> Bool {
    scheduler.evacuateOfflineBounded(
      cpu, threads: evacuationScanStorage.threads, maximumPasses: maximumPasses,
      into: &progress)
  }

  /// Ask an evacuated processor to disarm its own deep deadline comparator
  /// and return the exact gate at which that bounded operation ended. The
  /// pinned remote call preserves section 18.3 ownership even though the
  /// hosted machine's transport is a closure-bearing remote call: posting
  /// allocates nothing, the target drains the pinned queue on itself, and
  /// its release/retire edge publishes both the architectural disarm and the
  /// lane comparator belief before `.quiesced` answers. Transport refusal,
  /// owner expiry and an absent processor remain distinct negative evidence;
  /// the hotplug controller must not withdraw the center registration on any
  /// of those outcomes.
  ///
  /// Repeating the operation is idempotent. A `.busy` post is not failure by
  /// itself: when the pinned call is still queued this operation sends the
  /// drain the earlier poster owes, and when it has already been detached
  /// the bounded wait is the exact completion wait the remote-call contract
  /// requires.
  public func deepTimerQuiescenceOutcome(
    on cpu: Int
  ) -> KernelSchedulerDeepTimerQuiescenceWait {
    guard cpu >= 0, cpu < scheduler.cpuCount else { return .unavailable }
    let machine = Owner.machine
    let pinnedRemoteCalls = deepTimerRemoteCalls
    // The machine counter is the same clock the hotplug path uses for its
    // other bounded waits; twenty milliseconds is hotplug policy, never
    // timer semantics. A manually clocked machine has no autonomous host-time
    // bound unless its controller advances that counter while the wait runs.
    // The hosted closure transport may re-present a still
    // pending queue because a redundant drain of the dedicated queue is
    // empty and harmless, while a missing drain is lost hotplug evidence.
    let outcome = deepTimerRemoteCalls.waitForQuiescence(
      on: cpu, interruptPolicy: .everyPendingPost,
      timeoutTicks: max(machine.counterFrequency / 50, 1),
      now: { machine.counter() },
      send: { target in
        machine.remoteCall(on: [target], wait: false) { receiver in
          pinnedRemoteCalls.interrupt(on: receiver)
        } == 1
      },
      spin: {
        // Retirement is owned by the target, but this caller still answers
        // work sent back to it. A synchronous remote-call wait would both
        // exceed the hotplug budget before the helper could measure it and
        // hide that exact delivery-point requirement inside the transport.
        machine.pollInterrupts()
        hostedSpinPause()
      })
    return outcome
  }

  /// Positive owner-local quiescence evidence as the hotplug ordering needs
  /// it. Use `deepTimerQuiescenceOutcome(on:)` when the negative gate itself
  /// is diagnostic evidence.
  public func quiesceDeepTimerComparator(on cpu: Int) -> Bool {
    deepTimerQuiescenceOutcome(on: cpu) == .quiesced
  }

  /// Run the complete owner-quiescence and center-withdrawal ordering for a
  /// processor whose evacuation report is already empty. This is the hotplug
  /// sequence section 17.2 requires when the controller is not the outgoing
  /// owner: positive owner-local comparator retirement first, deadline-center
  /// withdrawal second. The two operations remain separate underneath so the
  /// scheduler lock is never held across the remote wait; this method is the
  /// composition's evidence-preserving ordering, not a larger critical
  /// section.
  public func quiesceAndWithdrawEvacuatedOfflineDeepDeadline(
    _ cpu: Int, evacuation: KernelSchedulerEvacuation
  ) -> HostedKernelEvacuatedDeepWithdrawalOutcome {
    guard kernelSchedulerEvacuationEmptiedProcessor(evacuation) else {
      return .evacuationIncomplete
    }
    guard quiesceDeepTimerComparator(on: cpu) else { return .quiescenceRefused }
    guard let withdrawal = withdrawEvacuatedOfflineDeepDeadline(cpu, evacuation: evacuation)
    else { return .withdrawalUnavailable }
    return .withdrawn(withdrawal)
  }

  /// The progress-carrying form of the hotplug sequence above. Besides the
  /// empty-queue predicate, the processor identity embedded in the drive must
  /// be the identity being withdrawn. That rejects a correct empty report
  /// carried for the wrong CPU before owner quiescence or center mutation:
  /// hotplug evidence is exact only as the evidence of the processor whose
  /// evacuation produced it.
  public func quiesceAndWithdrawEvacuatedOfflineDeepDeadline(
    _ cpu: Int, progress: KernelSchedulerEvacuationProgress
  ) -> HostedKernelEvacuatedDeepWithdrawalOutcome {
    guard progress.cpu == cpu, progress.processorEmpty else { return .evacuationIncomplete }
    return quiesceAndWithdrawEvacuatedOfflineDeepDeadline(cpu, evacuation: progress.evacuation)
  }

  /// Withdraw the deep scheduler registration of a processor after a bounded
  /// evacuation pass has proved it empty. When this operation executes on the
  /// outgoing processor itself the owner form repairs that processor's
  /// comparator before returning; otherwise the foreign form cannot touch the
  /// absent owner's hardware and instead carries the exact kick evidence
  /// sampled with the removal. Nil means the owner has no deep lane
  /// composition or the CPU or key identity is invalid. This is the primitive
  /// withdrawal for a caller that already carries positive owner-quiescence
  /// evidence; the ordinary foreign hotplug sequence is
  /// `quiesceAndWithdrawEvacuatedOfflineDeepDeadline`.
  public func withdrawEvacuatedOfflineDeepDeadline(
    _ cpu: Int, evacuation: KernelSchedulerEvacuation
  ) -> HostedKernelSchedulerDeepWithdrawal? {
    scheduler.withdrawEvacuatedOfflineDeepDeadline(cpu, evacuation: evacuation)
  }

  /// Restore one processor's scheduler registration as it returns from the
  /// offline transition. Restoration registers a new center generation when
  /// withdrawal killed the old one and discards comparator belief that the
  /// powered-down architectural timer may no longer have. The same hardware
  /// power loss destroys a per-CPU performance-request register, so the
  /// owner's frequency composition is asked for its exact invalidation here
  /// rather than left believing a request such a register no longer holds.
  /// The first settle of the returning processor publishes whatever wake its
  /// restored scheduler owns and rewrites whatever frequency register the
  /// loss invalidated.
  @discardableResult
  public func restoreOfflineDeepDeadline(
    _ cpu: Int
  ) -> KernelSchedulerDeepDeadlineSources? {
    Owner.frequencyRegisterContextLost(on: cpu)
    return scheduler.restoreOfflineDeepDeadline(cpu)
  }

  /// Run the ordered return half of processor hotplug: invalidate the exact
  /// per-CPU frequency-register evidence power loss destroyed, restore the
  /// scheduler's replacement deadline-center generation pair, and only then reopen
  /// the processor to placement. The scheduler operation keeps the latter two
  /// mutations inside one scheduler-lock serialization, so no wake can choose
  /// the returning processor while its lane still names the withdrawn
  /// generation or no positive registration at all. The result names the gate
  /// exactly; `.deepRegistrationUnavailable` leaves placement closed, while
  /// `.processorOnline` is positive evidence that this ordering did not apply.
  @discardableResult
  public func restoreOfflineDeepDeadlineAndPlacement(
    _ cpu: Int
  ) -> KernelSchedulerOfflineRestoration {
    // Frequency invalidation belongs to the offline return, not to a refused
    // gate check. Hotplug serialization makes this closed-placement read the
    // same transition evidence the scheduler operation rechecks under its
    // lock; a CPU already in placement therefore keeps its live register
    // belief untouched.
    if scheduler.processorEnvironment(cpu)?.online == false {
      Owner.frequencyRegisterContextLost(on: cpu)
    }
    return scheduler.restoreOfflineDeepDeadlineAndPlacement(cpu)
  }

  /// Start every secondary processor through the machine's start firmware
  /// (Tarwin.md section 6.7). Each start is one asynchronous firmware call:
  /// it returns once firmware has accepted it, and the CPU arrives at the
  /// entry some time later, in parallel with the others and with the boot
  /// CPU. Nothing here waits for an arrival — boot learns of arrivals from
  /// the rendezvous through `awaitSecondaryArrivals`, never from the start
  /// calls, exactly as on hardware. The boot processor is not started here
  /// because it is already the kernel entry context; it composes boot state
  /// and then enters `scheduler.idle()` itself.
  ///
  /// Must run on a CPU of the machine, as the firmware call must; a caller
  /// executing for no CPU reads firmware's own refusal in the answers
  /// rather than a composed one. The answers are exact per-CPU evidence in
  /// CPU order: a CPU firmware refused or failed is boot's evidence for
  /// continuing without it, and the others are started regardless.
  @discardableResult
  public func startSecondaryCPUs() -> [SecondaryCPUStart] {
    var starts: [SecondaryCPUStart] = []
    guard scheduler.cpuCount > 1 else { return starts }
    starts.reserveCapacity(scheduler.cpuCount - 1)
    for cpu in 1..<scheduler.cpuCount {
      let status = Owner.machine.startCPU(cpu, entry: secondaryEntryAddress, context: UInt64(cpu))
      if status == .success { rendezvous.expect(cpu: cpu) }
      starts.append(SecondaryCPUStart(cpu: cpu, status: status))
    }
    return starts
  }

  /// Wait until every CPU firmware accepted a start for has recorded its
  /// own arrival at the kernel entry, or until the machine counter passes
  /// `deadline` ticks. This is boot's rendezvous read: the evidence is what
  /// the arriving CPUs wrote, in the order they wrote it, and a CPU missing
  /// past the deadline is one boot continues without. Firmware's `success`
  /// answer is never arrival evidence, and neither is the CPU's power
  /// state: the entry write is the only exact fact, as on hardware.
  public func awaitSecondaryArrivals(deadline: UInt64) -> SecondaryArrivalEvidence {
    rendezvous.waitForArrivals(deadline: deadline, counter: { Owner.machine.counter() })
  }
}
