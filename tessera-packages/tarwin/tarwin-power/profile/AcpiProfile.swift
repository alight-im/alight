// Instantiates the ACPI decoders over a concrete host so that
// `check-acpi-profile.sh` lowers their specialized code for Embedded Swift,
// not only their generic declarations. The host's hooks are indirect so the
// optimizer cannot fold the reads away.
import KCore
import TarwinFirmware
import TarwinPower
import TarwinPowerACPI
import TarwinSched

public struct ProfileHost: AcpiHost {
  public let hook: @convention(c) (UInt32, UInt64, UInt64) -> UInt64
  public mutating func regionRead(_ access: AcpiRegionAccess) -> UInt64? {
    hook(UInt32(access.space), access.address, UInt64(access.width))
  }
  public mutating func regionWrite(_ access: AcpiRegionAccess, _ value: UInt64) -> Bool {
    hook(0x100 | UInt32(access.space), access.address, value) == 0
  }
  public mutating func stall(microseconds: UInt64) { _ = hook(0x200, microseconds, 0) }
  public mutating func sleep(milliseconds: UInt64) { _ = hook(0x201, milliseconds, 0) }
  public mutating func timer() -> UInt64 { hook(0x202, 0, 0) }
  public mutating func notify(_ node: AcpiNodeID, _ value: UInt64) { _ = hook(0x203, value, 0) }
  public mutating func supportsInterface(_ name: [UInt8]) -> Bool {
    hook(0x204, UInt64(name.count), 0) != 0
  }
  public mutating func globalLock(acquire: Bool) -> Bool { hook(0x205, acquire ? 1 : 0, 0) == 0 }
  public mutating func fatal(type: UInt8, code: UInt32, argument: UInt64) -> Bool {
    hook(0x206, UInt64(code), argument) != 0
  }
}

struct PinnedTable: ByteSource {
  let bytes: UnsafeRawBufferPointer
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

public func acpiProfile(
  _ host: ProfileHost, _ table: UnsafeRawPointer, _ length: Int, _ uids: UnsafePointer<UInt64>,
  _ cpus: Int, _ substates: UInt32, _ states: UnsafeMutablePointer<CPUIdleState>,
  _ stateCount: Int, _ ranges: UnsafeMutablePointer<CPUIdleRange>,
  _ trips: UnsafeMutablePointer<ThermalTrip>, _ tripCount: Int,
  _ performance: UnsafeMutablePointer<AcpiPerformanceState>, _ performanceCount: Int,
  _ performanceCPUs: UnsafeMutablePointer<AcpiCPUPerformance>,
  _ energy: UnsafeMutablePointer<CPUEnergyPoint>, _ energyCount: Int,
  _ energyRanges: UnsafeMutablePointer<CPUEnergyRange>,
  _ powerStates: UnsafeMutablePointer<CPUFirmwarePowerState>,
  _ throttling: UnsafeMutablePointer<AcpiThrottlingState>, _ throttlingCount: Int,
  _ throttlingCPUs: UnsafeMutablePointer<AcpiCPUThrottling>
) -> Int {
  var acpi = AcpiInterpreter(host: host)
  guard acpi.load(PinnedTable(bytes: UnsafeRawBufferPointer(start: table, count: length))) == nil
  else { return 0 }
  var total = 0
  let processors: [AcpiIdleProcessor] = [.arm, .riscv, .x64(monitorWaitSubstates: substates)]
  for processor in processors {
    guard
      let platform = AcpiIdlePlatform(
        processor: processor, timerAlwaysRuns: false, cStateResidencyFactor: 3)
    else { continue }
    if case .success(let tables) = acpiIdleStates(
      &acpi, platform: platform, processorUIDs: Array(UnsafeBufferPointer(start: uids, count: cpus)),
      states: UnsafeMutableBufferPointer(start: states, count: stateCount),
      ranges: UnsafeMutableBufferPointer(start: ranges, count: cpus))
    {
      total += tables.stateCount
    }
  }
  var last: AcpiNodeID?
  let zones = acpiThermalZones(
    &acpi, trips: UnsafeMutableBufferPointer(start: trips, count: tripCount)
  ) { zone, trips in
    total += zone.tripCount + trips.count
    last = zone.node
  }
  if case .success(let count) = zones { total += count }
  if let last, let reading = acpiThermalTemperature(&acpi, zone: last) { total += reading }
  let performanceStates = UnsafeMutableBufferPointer(start: performance, count: performanceCount)
  if case .success(let tables) = acpiPerformanceStates(
    &acpi, processorUIDs: Array(UnsafeBufferPointer(start: uids, count: cpus)), states: performanceStates,
    cpus: UnsafeMutableBufferPointer(start: performanceCPUs, count: cpus),
    energyPoints: UnsafeMutableBufferPointer(start: energy, count: energyCount),
    energyRanges: UnsafeMutableBufferPointer(start: energyRanges, count: cpus))
  {
    total += tables.stateCount + tables.energyPointCount
    for cpu in 0..<tables.cpuCount {
      if let limit = acpiPerformanceLimit(
        &acpi, cpu: performanceCPUs[cpu], states: UnsafeBufferPointer(performanceStates))
      {
        total &+= Int(truncatingIfNeeded: limit)
      }
      if performanceCPUs[cpu].collaborative?.firmwareCapacity != nil { total += 1 }
      // What the frequency actuator is built from.
      var control = FrequencyControlPoint(hz: 0, control: 0, transitionNanoseconds: 0)
      withUnsafeMutablePointer(to: &control) {
        total +=
          acpiFrequencyControlPoints(
            performanceCPUs[cpu], states: UnsafeBufferPointer(performanceStates),
            into: UnsafeMutableBufferPointer(start: $0, count: 1)) ?? 0
      }
      total += Int(acpiFrequencyCoordination(performanceCPUs[cpu].domain).rawValue)
      if let collaborative = performanceCPUs[cpu].collaborative {
        if let scale = acpiCollaborativeScale(collaborative) {
          total += Int(scale.performance(hz: control.hz) ?? 0)
        }
        if let register = acpiCollaborativeRequest(collaborative)?.desired {
          total += register.accessBytes ?? 0
        }
      }
      let range = energyRanges[cpu]
      total +=
        acpiSchedulerPowerStates(
          UnsafeBufferPointer(start: energy + range.start, count: range.count),
          into: UnsafeMutableBufferPointer(start: powerStates, count: energyCount)) ?? 0
    }
  }
  let throttlingStates = UnsafeMutableBufferPointer(start: throttling, count: throttlingCount)
  let throttlingCPUBuffer = UnsafeMutableBufferPointer(start: throttlingCPUs, count: cpus)
  if case .success(let throttleTables) = acpiThrottlingStates(
    &acpi, processorUIDs: Array(UnsafeBufferPointer(start: uids, count: cpus)),
    states: throttlingStates, cpus: throttlingCPUBuffer)
  {
    total += throttleTables.stateCount
    let states = UnsafeBufferPointer(throttlingStates)
    let cpuSlice = UnsafeBufferPointer(throttlingCPUBuffer)
    for cpu in 0..<throttleTables.cpuCount {
      if let limit = acpiThrottlingLimit(&acpi, cpu: throttlingCPUs[cpu], states: states) {
        total += Int(limit)
      }
      if let index = acpiThrottlingStateIndex(
        notAbove: 100, cpu: throttlingCPUs[cpu], states: states)
      {
        total += Int(states[index].control)
      }
    }

    // Instantiate the fixed event table and its generic Notify path as well.
    // The arrays are boot-time storage in this profile; production callers pin
    // the same shapes in composition memory.
    var slots = [AcpiThrottlingEventSlot](
      repeating: AcpiThrottlingEventSlot(), count: max(1, throttleTables.cpuCount))
    var bucketCount = 1
    while bucketCount < max(1, throttleTables.cpuCount) { bucketCount <<= 1 }
    var nodeBuckets = [Int](repeating: -1, count: bucketCount)
    var cpuBuckets = [Int](repeating: -1, count: bucketCount)
    var domainBuckets = [Int](repeating: -1, count: bucketCount)
    slots.withUnsafeMutableBufferPointer { slotBuffer in
      nodeBuckets.withUnsafeMutableBufferPointer { nodeBuffer in
        cpuBuckets.withUnsafeMutableBufferPointer { cpuBuffer in
          domainBuckets.withUnsafeMutableBufferPointer { domainBuffer in
            if var events = AcpiThrottlingEventTable(
              slots: slotBuffer, nodeBuckets: nodeBuffer,
              cpuBuckets: cpuBuffer, domainBuckets: domainBuffer)
            {
              for cpu in 0..<throttleTables.cpuCount {
                let percent = max(1, throttlingCPUs[cpu].maximumPercent)
                if events.bind(
                  node: throttlingCPUs[cpu].node, cpu: UInt32(cpu), domain: 0,
                  ceilingPercent: percent, ceilingValid: true)
                {
                  switch events.throttlingChanged(
                    &acpi, node: throttlingCPUs[cpu].node, cpus: cpuSlice, states: states)
                  {
                  case .ceilingUnchanged(_, _, let ceiling), .ceilingChanged(_, _, let ceiling):
                    total += Int(ceiling)
                  case .unboundNode, .staleBinding, .ceilingInvalidated:
                    total += 1
                  }
                }
              }
              total += events.count
            }
          }
        }
      }
    }
  }
  return total
}
