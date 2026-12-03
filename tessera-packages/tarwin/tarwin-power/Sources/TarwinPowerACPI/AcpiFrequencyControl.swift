import TarwinPower

// What the frequency actuator (`ClusterFrequencyActuator`, Tarwin §26.4
// rule 1) needs from a processor's `_PSS`, `_PCT`, `_PSD` and `_CPC`: the
// register a request is written to, the value that requests each frequency,
// and which processors have to write it.

extension AcpiPerformanceRegister {
  /// The register as the actuator's ports take it.
  public var performanceRegister: PerformanceRegister {
    PerformanceRegister(
      space: space, bitWidth: bitWidth, bitOffset: bitOffset, accessSize: accessSize,
      address: address)
  }
}

/// Which processors of a `_PSD` domain write a request. Firmware that
/// coordinates in hardware, or asks the system to write every processor,
/// or states no domain, has each processor write its own; only "any
/// processor may write for all" is one write.
public func acpiFrequencyCoordination(_ domain: AcpiPerformanceDomain?) -> FrequencyCoordination {
  domain?.coordination == .softwareAny ? .anyCPU : .everyCPU
}

/// The control points of a processor's `_PSS`: each state's frequency,
/// the value `_PCT`'s control register takes for it, and its transition
/// latency. `states` is the table `cpu` indexes. Nil when the processor
/// has no states or no control register, or `points` is too small.
public func acpiFrequencyControlPoints(
  _ cpu: AcpiCPUPerformance, states: UnsafeBufferPointer<AcpiPerformanceState>,
  into points: UnsafeMutableBufferPointer<FrequencyControlPoint>
) -> Int? {
  guard cpu.control != nil, cpu.stateCount > 0, cpu.stateCount <= points.count,
    cpu.stateStart >= 0, cpu.stateStart <= states.count,
    cpu.stateCount <= states.count - cpu.stateStart
  else { return nil }
  for index in 0..<cpu.stateCount {
    let state = states[cpu.stateStart + index]
    points.initializeElement(
      at: index,
      to: FrequencyControlPoint(
        hz: state.frequencyHz, control: UInt64(state.control),
        transitionNanoseconds: UInt64(state.transitionLatencyUS) * 1_000))
  }
  return cpu.stateCount
}

/// How a collaborative processor's performance levels relate to
/// frequency, from the numbers `_CPC` states: lowest, nominal and highest
/// performance and the nominal (and, when stated, lowest) frequency. Nil
/// when firmware keeps one of them in a register (the port reads it and
/// builds the scale itself) or states no nominal frequency.
public func acpiCollaborativeScale(
  _ control: AcpiCollaborativeControl
) -> CollaborativePerformanceScale? {
  guard let lowest = control.lowestPerformance.stated,
    let nominal = control.nominalPerformance.stated,
    let highest = control.highestPerformance.stated,
    let nominalMHz = control.nominalFrequencyMHz.stated
  else { return nil }
  return CollaborativePerformanceScale(
    lowestPerformance: lowest, nominalPerformance: nominal, highestPerformance: highest,
    lowestHz: UInt64(control.lowestFrequencyMHz.stated ?? 0) * 1_000_000,
    nominalHz: UInt64(nominalMHz) * 1_000_000)
}

/// The registers a collaborative processor's request is written to: its
/// desired performance and, when firmware has one, its maximum.
public struct AcpiCollaborativeRequest: Equatable, Sendable {
  public let desired: PerformanceRegister?
  public let maximum: PerformanceRegister?
}

/// Nil when `_CPC` names neither register: the processor cannot be asked.
public func acpiCollaborativeRequest(
  _ control: AcpiCollaborativeControl
) -> AcpiCollaborativeRequest? {
  func register(_ value: AcpiPerformanceValue) -> PerformanceRegister? {
    if case .register(let register) = value { return register.performanceRegister }
    return nil
  }
  let desired = register(control.desiredPerformance)
  let maximum = register(control.maximumPerformance)
  guard desired != nil || maximum != nil else { return nil }
  return AcpiCollaborativeRequest(desired: desired, maximum: maximum)
}
