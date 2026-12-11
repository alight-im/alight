import TarwinTime

// Deep CPU-time deadline composition for a Tarwin-as-guest machine. The
// portable CPU accounting helpers consume already measured ThreadCpu or
// ProcessCpu evidence; the paravirtual charge machine is what produces that
// evidence without charging host-stolen time. This file joins the two under
// one serialization. A center-key refusal happens before any live host
// record is sampled or any comparator state is touched. Otherwise the
// coherent charge snapshot, queue checkpoint conversion, center publication
// and one-shot comparator repair form one mutation-and-replan operation.

/// Result of projecting one ThreadCpu queue from paravirtual charge evidence
/// and repairing the owning CPU's comparator. `consumedCPUTime` is nil when
/// the process/thread clock or host steal evidence offered no exact value;
/// in that case a nonempty queue has been published as unavailable rather
/// than left with stale concrete deadline evidence.
public struct DeepParavirtualThreadCPUAccounting {
  public let consumedCPUTime: UInt64?
  public let replan: DeepTimerReplanResult<Bool>

  @_semantics("tarwin.context.any")
  public init(consumedCPUTime: UInt64?, replan: DeepTimerReplanResult<Bool>) {
    self.consumedCPUTime = consumedCPUTime
    self.replan = replan
  }
}

/// Result of projecting one ProcessCpu queue from paravirtual charge
/// evidence. The sample, when present, carries consumed nanoseconds and the
/// active-consumer count from the same serialized accounting instant; those
/// two facts must never be assembled from different samples because the
/// projection divides by exactly that consumer count.
public struct DeepParavirtualProcessCPUAccounting {
  public let sample: ProcessCPUAccountingSample?
  public let replan: DeepTimerReplanResult<Bool>

  @_semantics("tarwin.context.any")
  public init(sample: ProcessCPUAccountingSample?, replan: DeepTimerReplanResult<Bool>) {
    self.sample = sample
    self.replan = replan
  }
}

/// Result of projecting one ThreadCpu queue from paravirtual charge evidence
/// on a CPU other than the lane owner. `remote` carries the exact post-
/// mutation kick decision sampled in the same serialized lane operation;
/// comparator hardware is never written by the publishing CPU.
public struct DeepParavirtualThreadCPUAccountingRemote {
  public let consumedCPUTime: UInt64?
  public let remote: DeepTimerRemoteResult<Bool>

  @_semantics("tarwin.context.any")
  public init(consumedCPUTime: UInt64?, remote: DeepTimerRemoteResult<Bool>) {
    self.consumedCPUTime = consumedCPUTime
    self.remote = remote
  }
}

/// Result of projecting one ProcessCpu queue from paravirtual charge evidence
/// on a foreign CPU. The sample and remote decision are coherent with the same
/// serialized accounting and lane mutation instant.
public struct DeepParavirtualProcessCPUAccountingRemote {
  public let sample: ProcessCPUAccountingSample?
  public let remote: DeepTimerRemoteResult<Bool>

  @_semantics("tarwin.context.any")
  public init(sample: ProcessCPUAccountingSample?, remote: DeepTimerRemoteResult<Bool>) {
    self.sample = sample
    self.remote = remote
  }
}

/// Sample one thread's CPU clock through the paravirtual charge machine,
/// project its timer queue into the lane deadline center and repair the
/// owning CPU's comparator as one serialized operation.
///
/// `now` is the scheduler/clock serialization instant. Its monotonic field
/// is both the charge-cursor sample instant and the real-time base used for
/// the conservative CPU-time checkpoint conversion. The function validates
/// that `source` is the lane's live Monotonic registration for exactly this
/// queue before sampling any host evidence. A wrong or identity-mismatched
/// key consequently mutates neither the charge lane,
/// deadline center nor comparator.
///
/// If the thread clock cannot be sampled — torn steal evidence, terminal
/// lane corruption, foreign thread/process identity or unrepresentable
/// arithmetic — the queue publication is the explicit `.unavailable` form
/// produced by the ordinary ThreadCpu helper. That is deliberate: retaining
/// an older concrete compare would hide the fact that the deadline owner no
/// longer knows when its CPU clock crosses the checkpoint.
@_semantics("tarwin.context.any")
public func deepPublishParavirtualThreadCPUAccountingAndReplan<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  queue: borrowing OneShotTimers, chargeMachine: inout ParavirtualCPUChargeMachine,
  process: borrowing ProcessCPUTime, thread: borrowing ThreadCPUTime,
  at now: SystemTime, clock: SystemClocks, hardware: inout Hardware,
  barrier: () -> Void
) -> DeepParavirtualThreadCPUAccounting {
  guard deepCPUAccountingRegistrationMatches(lane: lane, source: source, queue: queue) else {
    return DeepParavirtualThreadCPUAccounting(
      consumedCPUTime: nil,
      replan: DeepTimerReplanResult(mutation: false, comparator: nil))
  }
  let consumed = chargeMachine.sampleThreadCPUTime(
    process: process, thread: thread, at: now.monotonic, barrier: barrier)
  let replan = deepPublishThreadCPUAccountingAndReplan(
    lane: &lane, source: source, queue: queue, consumedCPUTime: consumed,
    at: now, clock: clock, hardware: &hardware)
  return DeepParavirtualThreadCPUAccounting(consumedCPUTime: consumed, replan: replan)
}

/// Sample one thread's paravirtual CPU clock, project its queue into a lane
/// from a CPU other than the lane owner and produce exact owner-kick evidence
/// in the same serialized operation. The center key is validated before any
/// host steal record is sampled; identity mismatch is rejected by the same
/// pre-sampling proof. Missing or torn charge evidence publishes
/// explicit unavailability for a nonempty queue, and that uncertainty is part
/// of the returned kick decision rather than a hidden stale compare.
///
/// `counter` is the publishing CPU's architectural counter sample in the one
/// admitted machine epoch. The function never programs hardware: only the lane
/// owner may write its comparator after receiving the kick.
@_semantics("tarwin.context.any")
public func deepPublishParavirtualThreadCPUAccountingAndRemoteNeed(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  queue: borrowing OneShotTimers, chargeMachine: inout ParavirtualCPUChargeMachine,
  process: borrowing ProcessCPUTime, thread: borrowing ThreadCPUTime,
  at now: SystemTime, clock: SystemClocks, counter: UInt64,
  barrier: () -> Void
) -> DeepParavirtualThreadCPUAccountingRemote {
  guard deepCPUAccountingRegistrationMatches(lane: lane, source: source, queue: queue) else {
    return DeepParavirtualThreadCPUAccountingRemote(
      consumedCPUTime: nil,
      remote: DeepTimerRemoteResult(mutation: false, need: nil))
  }
  let consumed = chargeMachine.sampleThreadCPUTime(
    process: process, thread: thread, at: now.monotonic, barrier: barrier)
  let remote = deepPublishThreadCPUAccountingAndRemoteNeed(
    lane: &lane, source: source, queue: queue, consumedCPUTime: consumed,
    at: now, clock: clock, counter: counter)
  return DeepParavirtualThreadCPUAccountingRemote(
    consumedCPUTime: consumed, remote: remote)
}

/// The interrupt-safe form of ThreadCpu paravirtual accounting publication.
/// The architecture mask begins before any charge lane or process-clock
/// sample and remains held through queue checkpoint evaluation, center
/// publication and comparator programming. This is stronger than masking
/// only the center mutation: on the owning CPU it also prevents a comparator
/// interrupt from draining the queue between the coherent accounting sample
/// and the projection computed from it. Remote-CPU mutations still require
/// the lane's remote-kick evidence because a local mask cannot exclude another CPU.
@_semantics("tarwin.context.any")
public func deepPublishParavirtualThreadCPUAccountingAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  queue: borrowing OneShotTimers, chargeMachine: inout ParavirtualCPUChargeMachine,
  process: borrowing ProcessCPUTime, thread: borrowing ThreadCPUTime,
  at now: SystemTime, clock: SystemClocks, hardware: inout Hardware,
  barrier: () -> Void, mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepParavirtualThreadCPUAccounting {
  let ticket = mask()
  defer { restore(ticket) }
  return deepPublishParavirtualThreadCPUAccountingAndReplan(
    lane: &lane, source: source, queue: queue, chargeMachine: &chargeMachine,
    process: process, thread: thread, at: now, clock: clock,
    hardware: &hardware, barrier: barrier)
}

/// Sample one process CPU clock through the paravirtual charge machine at
/// one monotonic instant, project its queue into the lane center and repair
/// the owning CPU's comparator.
///
/// Active lanes are sampled at exactly `now.monotonic`, so the nanosecond
/// total and active-consumer count in `sample` are coherent across virtual
/// CPUs. Inactive lanes are not advanced merely to produce the projection;
/// their idle or kernel-only intervals remain for the scheduler boundary
/// that owns them. Wrong or identity-mismatched center registrations are
/// rejected before host evidence is sampled. Missing or corrupt evidence publishes explicit
/// unavailability for a nonempty queue, never a stale concrete deadline.
@_semantics("tarwin.context.any")
public func deepPublishParavirtualProcessCPUAccountingAndReplan<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  queue: borrowing OneShotTimers, chargeMachine: inout ParavirtualCPUChargeMachine,
  process: borrowing ProcessCPUTime, at now: SystemTime,
  clock: SystemClocks, hardware: inout Hardware, barrier: () -> Void
) -> DeepParavirtualProcessCPUAccounting {
  guard deepCPUAccountingRegistrationMatches(lane: lane, source: source, queue: queue) else {
    return DeepParavirtualProcessCPUAccounting(
      sample: nil,
      replan: DeepTimerReplanResult(mutation: false, comparator: nil))
  }
  let sample = chargeMachine.sampleProcessCPUAccounting(
    process: process, at: now.monotonic, barrier: barrier)
  let replan = deepPublishProcessCPUAccountingAndReplan(
    lane: &lane, source: source, queue: queue, sample: sample,
    at: now, clock: clock, hardware: &hardware)
  return DeepParavirtualProcessCPUAccounting(sample: sample, replan: replan)
}

/// Sample one process's paravirtual CPU clock, project its queue from a CPU
/// other than the lane owner and produce exact owner-kick evidence in the same
/// serialized operation. Active lanes are sampled at exactly `now.monotonic`,
/// so consumed nanoseconds and active-consumer count remain one accounting
/// instant through the division. Wrong or identity-mismatched center keys
/// are refused before host evidence is sampled; torn evidence publishes uncertainty rather than
/// preserving stale concrete deadline evidence.
@_semantics("tarwin.context.any")
public func deepPublishParavirtualProcessCPUAccountingAndRemoteNeed(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  queue: borrowing OneShotTimers, chargeMachine: inout ParavirtualCPUChargeMachine,
  process: borrowing ProcessCPUTime, at now: SystemTime,
  clock: SystemClocks, counter: UInt64, barrier: () -> Void
) -> DeepParavirtualProcessCPUAccountingRemote {
  guard deepCPUAccountingRegistrationMatches(lane: lane, source: source, queue: queue) else {
    return DeepParavirtualProcessCPUAccountingRemote(
      sample: nil,
      remote: DeepTimerRemoteResult(mutation: false, need: nil))
  }
  let sample = chargeMachine.sampleProcessCPUAccounting(
    process: process, at: now.monotonic, barrier: barrier)
  let remote = deepPublishProcessCPUAccountingAndRemoteNeed(
    lane: &lane, source: source, queue: queue, sample: sample,
    at: now, clock: clock, counter: counter)
  return DeepParavirtualProcessCPUAccountingRemote(sample: sample, remote: remote)
}

/// The interrupt-safe ProcessCpu form. Charge-lane sampling across every
/// active consumer, process accounting snapshot construction, queue
/// checkpoint evaluation, center publication and comparator repair are one
/// same-CPU critical section under the caller's exact architecture mask. The
/// mask token is restored on every path, including wrong-key refusal.
@_semantics("tarwin.context.any")
public func deepPublishParavirtualProcessCPUAccountingAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  queue: borrowing OneShotTimers, chargeMachine: inout ParavirtualCPUChargeMachine,
  process: borrowing ProcessCPUTime, at now: SystemTime,
  clock: SystemClocks, hardware: inout Hardware, barrier: () -> Void,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepParavirtualProcessCPUAccounting {
  let ticket = mask()
  defer { restore(ticket) }
  return deepPublishParavirtualProcessCPUAccountingAndReplan(
    lane: &lane, source: source, queue: queue, chargeMachine: &chargeMachine,
    process: process, at: now, clock: clock, hardware: &hardware,
    barrier: barrier)
}
