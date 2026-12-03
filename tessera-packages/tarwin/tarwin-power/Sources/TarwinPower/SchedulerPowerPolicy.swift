#if canImport(TarwinSched)
import TarwinSched

/// Resolve the scheduler's wire/class encoding to the power policy's work
/// kind. Unknown classes fail closed by producing no value; the dispatcher
/// must not accidentally treat them as protected interactive work.
public func thermalWork(for qos: UInt8) -> ThermalWork? {
  switch qos {
  case SchedClass.background: .background
  case SchedClass.utility: .utility
  case SchedClass.normal: .standard
  case SchedClass.initiated: .initiated
  case SchedClass.interactive: .interactive
  case SchedClass.deadline: .deadline
  default: nil
  }
}

/// The power composer's thermal policy in the scheduler's enforcement form.
/// Tarwin §26.4 names the escalation order but not the band at which each
/// step begins: Fair only lowers the cluster frequency ceiling, Serious
/// restricts Background and Utility, and Critical additionally caps
/// UserInitiated. UserInteractive and Deadline never receive a quota here;
/// hardware frequency ceilings still apply to every class.
public func thermalThrottlePolicy(
  for band: ThermalBand, limits: ClusterThermalLimits
) -> ThermalThrottlePolicy {
  func ppb(_ allowanceNs: UInt64) -> UInt32 {
    UInt32(scaledShare(allowanceNs, of: limits.window, scale: 1_000_000_000))
  }
  let low = ppb(limits.low)
  switch band {
  case .nominal, .fair:
    return ThermalThrottlePolicy(windowNS: limits.window)
  case .serious:
    return ThermalThrottlePolicy(
      windowNS: limits.window, backgroundCapPpb: low, utilityCapPpb: low)
  case .critical:
    return ThermalThrottlePolicy(
      windowNS: limits.window, backgroundCapPpb: low, utilityCapPpb: low,
      initiatedCapPpb: ppb(limits.initiated))
  }
}
#endif

#if canImport(TarwinSched)
extension CPUIdleStateSet {
  /// Write one CPU's idle states in the form the scheduler's idle governor
  /// (§12.7) selects from, at the same indices, and return how many were
  /// written (zero when `into` is too small). Firmware orders states by
  /// increasing saving and gives no comparable power, so the governor's
  /// model-relative power is the state's distance from the deepest one. A
  /// state the machine cannot bring the CPU back from keeps its index and
  /// gets latencies that cannot be represented, which the governor rejects.
  public func schedulerStates(
    cpu: Int, capabilities: IdleCapabilities, into: UnsafeMutableBufferPointer<IdleState>
  ) -> Int {
    let count = count(cpu: cpu)
    guard count != 0, into.count >= count else { return 0 }
    for index in 0..<count {
      guard let state = state(cpu: cpu, index: index) else { return 0 }
      let usable = capabilities.allows(state)
      into[index] = IdleState(
        power: UInt32(clamping: count - index),
        entryLatency: usable ? state.entryLatency : .max,
        exitLatency: usable ? state.wakeLatency - state.entryLatency : .max,
        targetResidency: usable ? state.minResidency : .max)
    }
    return count
  }

  /// The same table without the states the CPU has withdrawn: each keeps
  /// its index and is made unselectable, so the governor chooses among the
  /// states the CPU still enters instead of having its choice replaced.
  public func schedulerStates(
    cpu: Int, capabilities: IdleCapabilities, withdrawals: borrowing IdleStateWithdrawals,
    into: UnsafeMutableBufferPointer<IdleState>
  ) -> Int {
    let count = schedulerStates(cpu: cpu, capabilities: capabilities, into: into)
    for index in 0..<count where withdrawals.isWithdrawn(cpu: cpu, state: index) {
      into[index] = IdleState(
        power: into[index].power, entryLatency: .max, exitLatency: .max, targetResidency: .max)
    }
    return count
  }
}
#endif
