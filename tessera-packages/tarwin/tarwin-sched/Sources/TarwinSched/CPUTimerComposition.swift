import TarwinTime

/// Convert a CPU-time accounting checkpoint into the earliest Monotonic time
/// at which it can be reached. This is a conservative real-time programming
/// bound, valid only while the bound thread or process is executing: every
/// preempted nanosecond makes the CPU clock reach the checkpoint later, never
/// earlier. `concurrentConsumers` is the number of threads in the bound clock
/// identity currently executing across all CPUs. A process with several
/// running threads therefore consumes its ProcessCpu clock faster than real
/// time; programming now+remaining would fire after the deadline. Delivery
/// must still retest the consumed CPU clock, and the owner must recompute
/// this conversion after every scheduling transition.
@_semantics("tarwin.context.any")
public func monotonicCheckpointForCPUAccounting(
  now: UInt64, consumedCPU: UInt64, checkpoint: UInt64, concurrentConsumers: UInt64 = 1
) -> UInt64? {
  if checkpoint <= consumedCPU { return now }
  guard concurrentConsumers != 0 else { return nil }
  let remaining = checkpoint - consumedCPU
  let delay = remaining / concurrentConsumers + (remaining % concurrentConsumers == 0 ? 0 : 1)
  return delay <= UInt64.max - now ? now + delay : nil
}

/// Include one CPU-time timer checkpoint in the tickless wake composition.
/// `consumedCPU` and `checkpoint` use the single clock identity (one thread
/// or one process) whose timer queue supplied the checkpoint. A nil checkpoint
/// leaves the existing scheduler and system-clock timer composition unchanged.
/// Zero current consumers also leaves a future checkpoint unchanged: the CPU
/// clock cannot advance while no lane executes, and the scheduling transition
/// that starts a consumer recomputes this composition before the clock can
/// move. A checkpoint at or behind the measured clock is already due even in
/// that stopped state, so it programs an immediate wake rather than relying
/// on another thread transition that may never come. Missing consumption
/// evidence or an unrepresentable conversion is unavailable rather than
/// dropped.
@_semantics("tarwin.context.any")
public func combinedWakeProgramming(
  schedulerSliceEnd: UInt64?, timerWake: TimerWakePlan, at time: SystemTime,
  cpuTimeConsumed: UInt64?, cpuAccountingCheckpoint: UInt64?, concurrentCPUTimeConsumers: UInt64 = 1
) -> SchedulerWakeProgramming {
  var schedulerEnd = schedulerSliceEnd
  if let cpuAccountingCheckpoint {
    guard let cpuTimeConsumed else { return .unavailable }
    if cpuAccountingCheckpoint <= cpuTimeConsumed || concurrentCPUTimeConsumers != 0 {
      guard let converted = monotonicCheckpointForCPUAccounting(
        now: time.monotonic, consumedCPU: cpuTimeConsumed,
        checkpoint: cpuAccountingCheckpoint, concurrentConsumers: concurrentCPUTimeConsumers)
      else { return .unavailable }
      schedulerEnd = schedulerEnd.map { min($0, converted) } ?? converted
    }
  }
  return combinedWakeProgramming(
    schedulerSliceEnd: schedulerEnd, timerWake: timerWake, at: time)
}

/// ProcessCpu form of the composition above. The accounting snapshot must
/// come from one serialized scan so the consumed clock and consumer count
/// cannot describe different scheduling instants.
@_semantics("tarwin.context.any")
public func combinedWakeProgramming(
  schedulerSliceEnd: UInt64?, timerWake: TimerWakePlan, at time: SystemTime,
  processCPUAccounting: ProcessCPUAccountingSample?, cpuAccountingCheckpoint: UInt64?
) -> SchedulerWakeProgramming {
  combinedWakeProgramming(
    schedulerSliceEnd: schedulerSliceEnd, timerWake: timerWake, at: time,
    cpuTimeConsumed: processCPUAccounting?.nanoseconds,
    cpuAccountingCheckpoint: cpuAccountingCheckpoint,
    concurrentCPUTimeConsumers: processCPUAccounting?.activeConsumers ?? 0)
}
