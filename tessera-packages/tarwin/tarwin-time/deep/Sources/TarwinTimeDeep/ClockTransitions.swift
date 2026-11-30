import TarwinTime

/// The result of bringing one CPU's timer lane back into agreement with the
/// already published clock snapshot. `publicationsCurrent` is false when the
/// kernel clock itself could not be sampled; in that case the lane has marked
/// its queue evidence unavailable rather than retaining stale concrete
/// deadlines. `comparator` is the exact one-shot hardware state after the
/// refresh.
public struct DeepLaneClockRefresh: Equatable, Sendable {
  public let publicationsCurrent: Bool
  public let comparator: DeepTicklessUpdate

  @_semantics("tarwin.context.any")
  public init(publicationsCurrent: Bool, comparator: DeepTicklessUpdate) {
    self.publicationsCurrent = publicationsCurrent
    self.comparator = comparator
  }
}

/// An awake-clock transition (UTC step, slew or leap smear) applied to the
/// time page and then propagated into one CPU lane.
public enum DeepClockLaneTransition: Equatable, Sendable {
  /// Authorization failed or the clock rejected the transition.
  case rejected
  /// The page accepted the transition but its writer snapshot could not be
  /// supplied to timer planning. This is explicit evidence loss, not a
  /// dropped reprogramming obligation.
  case snapshotUnavailable
  /// The page was published first and the lane was then refreshed from the
  /// kernel's matching clock snapshot.
  case applied(DeepLaneClockRefresh)
}

/// Publication of system sleep and disarm of this CPU's architectural
/// comparator. Suspend intentionally does not refresh timer publications:
/// Monotonic is stopped by definition while the system is asleep. Resume is
/// the transition that republishes and reprograms them.
public enum DeepSleepClockTransition: Equatable, Sendable {
  /// Authorization failed or the clock rejected the suspend/resume samples.
  case rejected
  /// The resumed page was published but no kernel snapshot was available
  /// for lane planning.
  case snapshotUnavailable
  /// Sleep was published and the comparator program, if one existed, was
  /// cancelled before the counter epoch could be lost.
  case suspended(comparatorDisarmed: Bool)
  /// Resume was published first; the old comparator epoch was then discarded
  /// and the lane was republished/reprogrammed in the new epoch.
  case resumed(DeepLaneClockRefresh)
}

/// Re-establish one lane after any awake clock publication has become
/// visible to processes. The function deliberately reads the kernel snapshot
/// through the time page owner rather than a separately cached clock copy:
/// timer conversion and user-visible time are then the same clock state.
///
/// This helper is also the per-CPU half used for remote CPUs after a UTC
/// step, slew or leap smear. Invoke it under the lane serialization on the
/// CPU that owns `lane` and `hardware`; only that CPU may program its
/// architectural comparator.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepRefreshLaneAfterClockPublication<Hardware: DeepDeadlineTimerHardware>(
  clock: borrowing DeepTimePageClock, lane: inout DeepTimerLane, hardware: inout Hardware
) -> DeepLaneClockRefresh? {
  let counter = hardware.readCounter()
  return clock.withKernelClocks(counter: counter) { clocks, counter in
    let publications = lane.refreshPublications(clock: clocks, counter: counter)
    let update = lane.replanComparator(clock: clocks, hardware: &hardware)
    return DeepLaneClockRefresh(publicationsCurrent: publications, comparator: update)
  }
}

@available(macOS 15, *)
@_semantics("tarwin.context.any")
private func deepApplyAwakeClockTransition<Hardware: DeepDeadlineTimerHardware>(
  _ change: ClockUpdate, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy resource: UInt64
) -> DeepClockLaneTransition {
  let counter = hardware.readCounter()
  guard clock.update(change, counter: counter, authorizedBy: resource) else { return .rejected }
  guard let refresh = deepRefreshLaneAfterClockPublication(
    clock: clock, lane: &lane, hardware: &hardware)
  else { return .snapshotUnavailable }
  return .applied(refresh)
}

/// Step UTC through the Clock resource, publish the step to every process,
/// then refresh this CPU lane from exactly the published kernel snapshot.
/// UTC timers are represented through their Boot projection, so recomputing
/// every lane publication after a step is mandatory even though Monotonic
/// and Boot themselves did not jump.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepStepUTCAndRefreshLane<Hardware: DeepDeadlineTimerHardware>(
  to utc: UInt64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64
) -> DeepClockLaneTransition {
  deepApplyAwakeClockTransition(
    .stepUTC(utc), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource)
}

/// Apply a UTC slew and refresh the lane. The parent clock enforces the
/// section 17.1 rate budget; deep composition owns the required timer
/// republication because the Boot projection of every UTC deadline changes
/// continuously while the correction is outstanding.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepSlewUTCAndRefreshLane<Hardware: DeepDeadlineTimerHardware>(
  by ns: Int64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64
) -> DeepClockLaneTransition {
  deepApplyAwakeClockTransition(
    .slewUTC(ns), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource)
}

/// Schedule one leap-second smear and refresh the lane. Leap smears are a
/// UTC correction window, not a new timer clock: owners keep UTC deadlines
/// in UTC while this lane carries their currently projected Boot windows.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepLeapUTCAndRefreshLane<Hardware: DeepDeadlineTimerHardware>(
  _ leap: LeapSecond, startingAtBoot start: UInt64, clock: inout DeepTimePageClock,
  lane: inout DeepTimerLane, hardware: inout Hardware, authorizedBy clockResource: UInt64
) -> DeepClockLaneTransition {
  deepApplyAwakeClockTransition(
    .leap(leap, startingAtBoot: start), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource)
}

/// Publish system sleep and cancel this CPU lane's architectural compare.
/// The caller performs this only after due timers have been drained and
/// `deepSleepClockPlan` has admitted the sleep/programmed any independent
/// wake alarm. No lane publication is recomputed here: a suspended clock
/// cannot be sampled, and retaining the queue publications is correct
/// because their source-clock deadlines do not move while asleep.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepSuspendClockAndLane<Hardware: DeepDeadlineTimerHardware>(
  clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy powerResource: UInt64
) -> DeepSleepClockTransition {
  let counter = hardware.readCounter()
  guard clock.suspend(counter: counter, authorizedBy: powerResource) else { return .rejected }
  let disarmed = lane.disarmComparator(hardware: &hardware)
  return .suspended(comparatorDisarmed: disarmed)
}

/// Publish resume with the independent sleep clock's elapsed nanoseconds,
/// discard any belief about the old counter epoch, then republish and
/// reprogram this lane from the new snapshot. The ordering matters: process
/// readers observe the resumed clocks before any CPU programs a compare
/// derived from them, while timer deadlines themselves survive the sleep in
/// their source clocks.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepResumeClockAndLane<Hardware: DeepDeadlineTimerHardware>(
  sleptNS: UInt64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy powerResource: UInt64
) -> DeepSleepClockTransition {
  let counter = hardware.readCounter()
  guard clock.resume(counter: counter, sleptNS: sleptNS, authorizedBy: powerResource)
  else { return .rejected }
  lane.noteComparatorHardwareLost()
  guard let refresh = deepRefreshLaneAfterClockPublication(
    clock: clock, lane: &lane, hardware: &hardware)
  else { return .snapshotUnavailable }
  return .resumed(refresh)
}

// MARK: Interrupt-safe forms
//
// Clock publication, lane publication refresh and comparator programming are
// one same-CPU critical section. Masking must begin before the first counter
// or hardware access: a comparator interrupt inside the transition could
// otherwise drain, republish and reprogram the lane underneath it, after
// which the transition would resume with stale lane and comparator state.
// Each form restores the exact caller token once, including when resource
// authorization or the clock transition itself is rejected.

/// Interrupt-safe form of `deepRefreshLaneAfterClockPublication`. The center
/// sample, fire-now decision and architectural program are inside the masked
/// section, and the exact ticket is restored after all hardware access ends.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepRefreshLaneAfterClockPublicationInterrupts<Hardware: DeepDeadlineTimerHardware>(
  clock: borrowing DeepTimePageClock, lane: inout DeepTimerLane, hardware: inout Hardware,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepLaneClockRefresh? {
  let ticket = mask()
  defer { restore(ticket) }
  return deepRefreshLaneAfterClockPublication(clock: clock, lane: &lane, hardware: &hardware)
}

/// Interrupt-safe UTC step composition. Publication of the step, every lane
/// publication repair and the comparator program are one masked operation;
/// rejection still restores the exact token exactly once.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepStepUTCAndRefreshLaneInterrupts<Hardware: DeepDeadlineTimerHardware>(
  to utc: UInt64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepClockLaneTransition {
  let ticket = mask()
  defer { restore(ticket) }
  return deepStepUTCAndRefreshLane(
    to: utc, clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: clockResource)
}

/// Interrupt-safe UTC slew composition with the same masking contract as
/// `deepStepUTCAndRefreshLaneInterrupts`.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepSlewUTCAndRefreshLaneInterrupts<Hardware: DeepDeadlineTimerHardware>(
  by ns: Int64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepClockLaneTransition {
  let ticket = mask()
  defer { restore(ticket) }
  return deepSlewUTCAndRefreshLane(
    by: ns, clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: clockResource)
}

/// Interrupt-safe leap-smear composition with the same masking contract as
/// `deepStepUTCAndRefreshLaneInterrupts`.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepLeapUTCAndRefreshLaneInterrupts<Hardware: DeepDeadlineTimerHardware>(
  _ leap: LeapSecond, startingAtBoot start: UInt64, clock: inout DeepTimePageClock,
  lane: inout DeepTimerLane, hardware: inout Hardware, authorizedBy clockResource: UInt64,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepClockLaneTransition {
  let ticket = mask()
  defer { restore(ticket) }
  return deepLeapUTCAndRefreshLane(
    leap, startingAtBoot: start, clock: &clock, lane: &lane,
    hardware: &hardware, authorizedBy: clockResource)
}

/// Interrupt-safe suspend composition. The clock publication and comparator
/// disarm cannot be split by a comparator interrupt on the CPU going to
/// sleep; the exact token is restored even when power authorization fails.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepSuspendClockAndLaneInterrupts<Hardware: DeepDeadlineTimerHardware>(
  clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy powerResource: UInt64,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepSleepClockTransition {
  let ticket = mask()
  defer { restore(ticket) }
  return deepSuspendClockAndLane(
    clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: powerResource)
}

/// Interrupt-safe resume composition. The resumed clock publication, old
/// comparator-epoch discard, lane republication and new architectural program
/// are one masked critical section whose exact token is always restored.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepResumeClockAndLaneInterrupts<Hardware: DeepDeadlineTimerHardware>(
  sleptNS: UInt64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy powerResource: UInt64,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepSleepClockTransition {
  let ticket = mask()
  defer { restore(ticket) }
  return deepResumeClockAndLane(
    sleptNS: sleptNS, clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: powerResource)
}
