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

/// How much of the caller's frequency-actuator storage
/// `acpiFrequencyClusters` filled.
public struct AcpiFrequencyClusterTables: Equatable, Sendable {
  /// Initialized leading elements of `clusters`.
  public let clusterCount: Int
  /// Initialized leading elements of `controlPoints`.
  public let controlPointCount: Int

  public init(clusterCount: Int, controlPointCount: Int) {
    self.clusterCount = clusterCount
    self.controlPointCount = controlPointCount
  }
}

/// Form the frequency clusters and control-point table of an ACPI machine
/// from the `_PSS`, `_PCT` and `_PSD` read `acpiPerformanceStates` made.
///
/// A CPU with no `_PSS` or no `_PCT` control register is `UInt32.max` in
/// `cpuClusters`; collaborative-only processors are not given invented P-state
/// controls. The processors of one `_PSD` domain form one cluster when their
/// decoded state slice is the same, with `softwareAny` the actuator's
/// one-write coordination and the other coordination forms demanding a write
/// from every member. A processor with no domain forms its own cluster even
/// when it shares an unchanged control-point slice with others. Each distinct
/// slice is copied once, whether one cluster or several independent clusters
/// use it.
///
/// `cpus` and `states` are the exact output of `acpiPerformanceStates`, whose
/// distinct `_PSS` tables are deduplicated and never overlap. `clusters` needs
/// room for one cluster per CPU and `cpuClusters` for every CPU;
/// `controlPoints` needs room for the states of the driven distinct tables,
/// whose upper bound is the decoded state count. The formation allocates the
/// same boot-time lookup storage the ACPI decoder does, but writes only
/// caller-pinned actuator storage. Outputs are written only after every input
/// has been validated. Nil means a CPU's state range is outside `states`, its
/// maximum frequency is not its table's highest, a driven table is not
/// strictly ascending from a nonzero frequency or is too wide for the
/// actuator, processors of one domain disagree about their domain or state
/// slice, or an output buffer is too small. On nil nothing is written to the
/// outputs.
public func acpiFrequencyClusters(
  cpus: UnsafeBufferPointer<AcpiCPUPerformance>,
  states: UnsafeBufferPointer<AcpiPerformanceState>,
  into clusters: UnsafeMutableBufferPointer<FrequencyClusterDescription>,
  cpuClusters: UnsafeMutableBufferPointer<UInt32>,
  controlPoints: UnsafeMutableBufferPointer<FrequencyControlPoint>
) -> AcpiFrequencyClusterTables? {
  guard !cpus.isEmpty, cpus.count < Int(UInt32.max), clusters.count >= cpus.count,
    cpuClusters.count >= cpus.count
  else { return nil }

  // First pass: validate the machine and count each driven distinct state
  // slice once. Because `acpiPerformanceStates` deduplicates a shared `_PSS`,
  // its start is the slice's identity.
  var sliceCounts: [Int: Int] = [:]
  var domainSlices: [UInt32: (domain: AcpiPerformanceDomain, start: Int, count: Int)] = [:]
  var requiredControlPoints = 0
  for cpu in cpus {
    guard cpu.stateStart >= 0, cpu.stateCount >= 0, cpu.stateStart <= states.count,
      cpu.stateCount <= states.count - cpu.stateStart
    else { return nil }
    guard cpu.stateCount > 0, cpu.control != nil else { continue }
    // The actuator packs a point count in 24 bits and reserves the all-ones
    // value; its own validation checks the same bound when the tables are
    // pinned.
    guard cpu.stateCount <= (1 << 24) - 2 else { return nil }
    let slice = states[cpu.stateStart..<cpu.stateStart + cpu.stateCount]
    guard slice.last?.frequencyHz == cpu.maximumFrequencyHz else { return nil }

    if let count = sliceCounts[cpu.stateStart] {
      guard count == cpu.stateCount else { return nil }
    } else {
      sliceCounts[cpu.stateStart] = cpu.stateCount
      var previousFrequency: UInt64 = 0
      for state in slice {
        guard state.frequencyHz > previousFrequency else { return nil }
        previousFrequency = state.frequencyHz
      }
      let (required, overflow) = requiredControlPoints.addingReportingOverflow(cpu.stateCount)
      guard !overflow else { return nil }
      requiredControlPoints = required
    }

    if let domain = cpu.domain {
      if let existing = domainSlices[domain.domain] {
        guard existing.domain == domain, existing.start == cpu.stateStart,
          existing.count == cpu.stateCount
        else { return nil }
      } else {
        domainSlices[domain.domain] = (domain, cpu.stateStart, cpu.stateCount)
      }
    }
  }
  guard controlPoints.count >= requiredControlPoints else { return nil }

  // Second pass: compact the distinct slices once and form clusters in CPU
  // order. Undriven CPUs keep the actuator's no-cluster word.
  var controlStarts: [Int: Int] = [:]
  var domainClusters: [UInt32: Int] = [:]
  var clusterCount = 0
  var controlPointCount = 0
  for cpuIndex in cpus.indices {
    let cpu = cpus[cpuIndex]
    var cpuCluster = UInt32.max
    if cpu.stateCount > 0, cpu.control != nil {
      let controlStart: Int
      if let copied = controlStarts[cpu.stateStart] {
        controlStart = copied
      } else {
        controlStart = controlPointCount
        for index in 0..<cpu.stateCount {
          let state = states[cpu.stateStart + index]
          controlPoints.initializeElement(
            at: controlPointCount,
            to: FrequencyControlPoint(
              hz: state.frequencyHz, control: UInt64(state.control),
              transitionNanoseconds: UInt64(state.transitionLatencyUS) * 1_000))
          controlPointCount += 1
        }
        controlStarts[cpu.stateStart] = controlStart
      }

      if let domain = cpu.domain {
        if let cluster = domainClusters[domain.domain] {
          cpuCluster = UInt32(cluster)
        } else {
          let cluster = clusterCount
          clusterCount += 1
          clusters.initializeElement(
            at: cluster,
            to: FrequencyClusterDescription(
              pointStart: controlStart, pointCount: cpu.stateCount,
              coordination: acpiFrequencyCoordination(domain)))
          domainClusters[domain.domain] = cluster
          cpuCluster = UInt32(cluster)
        }
      } else {
        cpuCluster = UInt32(clusterCount)
        clusters.initializeElement(
          at: clusterCount,
          to: FrequencyClusterDescription(
            pointStart: controlStart, pointCount: cpu.stateCount, coordination: .everyCPU))
        clusterCount += 1
      }
    }
    cpuClusters.initializeElement(at: cpuIndex, to: cpuCluster)
  }
  return AcpiFrequencyClusterTables(
    clusterCount: clusterCount, controlPointCount: controlPointCount)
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
