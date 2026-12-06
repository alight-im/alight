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

/// Sample one thread's CPU clock through the paravirtual charge machine,
/// project its timer queue into the lane deadline center and repair the
/// owning CPU's comparator as one serialized operation.
///
/// `now` is the scheduler/clock serialization instant. Its monotonic field
/// is both the charge-cursor sample instant and the real-time base used for
/// the conservative CPU-time checkpoint conversion. The function validates
/// that `source` is the lane's Monotonic registration before sampling any
/// host evidence. A wrong key consequently mutates neither the charge lane,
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
  guard lane.deadlineSourceDomain(source) == .monotonic else {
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
/// that owns them. Wrong center registrations are rejected before host
/// evidence is sampled. Missing or corrupt evidence publishes explicit
/// unavailability for a nonempty queue, never a stale concrete deadline.
@_semantics("tarwin.context.any")
public func deepPublishParavirtualProcessCPUAccountingAndReplan<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  queue: borrowing OneShotTimers, chargeMachine: inout ParavirtualCPUChargeMachine,
  process: borrowing ProcessCPUTime, at now: SystemTime,
  clock: SystemClocks, hardware: inout Hardware, barrier: () -> Void
) -> DeepParavirtualProcessCPUAccounting {
  guard lane.deadlineSourceDomain(source) == .monotonic else {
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
