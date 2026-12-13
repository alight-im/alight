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
      if let controlRange = acpiPerformanceControlRange(
        &acpi, cpu: performanceCPUs[cpu], states: UnsafeBufferPointer(performanceStates))
      {
        total &+= Int(truncatingIfNeeded: controlRange.minimumFrequencyHz)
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
        if let request = acpiCollaborativeRequest(collaborative) {
          total += request.desired?.accessBytes ?? 0
          total += request.minimum?.accessBytes ?? 0
          total += request.autonomousActivityWindow?.accessBytes ?? 0
          total += request.energyPerformancePreference?.accessBytes ?? 0
        }
        if let delta = acpiPerformanceCounterDelta(
          from: UInt64(cpu), to: UInt64(cpu + 1), bitWidth: 32),
          let delivered = acpiCollaborativeDeliveredPerformance(
            referenceDelta: delta + 1, deliveredDelta: delta, referencePerformance: 200)
        {
          total += Int(delivered)
        }
        if let encoded = acpiAutonomousActivityWindowEncoding(nanoseconds: 1_000_000),
          let decoded = acpiAutonomousActivityWindowNanoseconds(UInt64(encoded))
        {
          total += Int(truncatingIfNeeded: decoded)
        }
        if let limitation = AcpiPerformanceLimitation(rawValue: UInt64(cpu & 3)) {
          total += limitation.desiredExcursion ? 1 : 0
          total += limitation.minimumExcursion ? 2 : 0
        }
        total += collaborative.desiredPerformanceMayBeAbsent(
          collaborativePerformance2Acknowledged: true) ? 1 : 0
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
      if let controlRange = acpiThrottlingControlRange(
        &acpi, cpu: throttlingCPUs[cpu], states: states)
      {
        total += Int(controlRange.minimumPercent)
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

// Instantiates the device wake-resource decoder over the same concrete host.
// AML interpretation is cold boot work and may allocate; fixed output
// validation, exact GPE/reference representation and publication remain part
// of the embedded object profile.
public func acpiWakeProfile(
  _ host: ProfileHost, _ table: UnsafeRawPointer, _ length: Int,
  _ devices: UnsafeMutablePointer<AcpiDeviceWake>, _ deviceCount: Int,
  _ powerResources: UnsafeMutablePointer<AcpiNodeID>, _ resourceCount: Int
) -> Int {
  var acpi = AcpiInterpreter(host: host)
  guard acpi.load(PinnedTable(bytes: UnsafeRawBufferPointer(start: table, count: length))) == nil
  else { return 0 }
  if case .success(let tables) = acpiDeviceWakeResources(
    &acpi,
    devices: UnsafeMutableBufferPointer(start: devices, count: deviceCount),
    powerResources: UnsafeMutableBufferPointer(start: powerResources, count: resourceCount))
  {
    return tables.deviceCount + tables.referenceCount
  }
  return 0
}

// Instantiates `_PR0`…`_PR3` device power-resource list decoding in the same
// embedded object profile, including reference validation and fixed flat
// output publication.
public func acpiDevicePowerResourceProfile(
  _ host: ProfileHost, _ table: UnsafeRawPointer, _ length: Int,
  _ lists: UnsafeMutablePointer<AcpiDevicePowerResourceList>, _ listCount: Int,
  _ powerResources: UnsafeMutablePointer<AcpiNodeID>, _ resourceCount: Int
) -> Int {
  var acpi = AcpiInterpreter(host: host)
  guard acpi.load(PinnedTable(bytes: UnsafeRawBufferPointer(start: table, count: length))) == nil
  else { return 0 }
  if case .success(let tables) = acpiDevicePowerResources(
    &acpi,
    lists: UnsafeMutableBufferPointer(start: lists, count: listCount),
    powerResources: UnsafeMutableBufferPointer(start: powerResources, count: resourceCount))
  {
    return tables.listCount + tables.referenceCount
  }
  return 0
}

// Instantiates root low-power-idle resource dependency decoding in the same
// embedded object profile, including singular-hierarchy validation, exact
// `_LPI` cardinality, passive/traditional resource classification and fixed
// flat output publication.
public func acpiIdleResourceDependencyProfile(
  _ host: ProfileHost, _ table: UnsafeRawPointer, _ length: Int,
  _ uids: UnsafePointer<UInt64>, _ cpus: Int,
  _ dependencies: UnsafeMutablePointer<AcpiIdleResourceDependency>, _ dependencyCount: Int,
  _ powerResources: UnsafeMutablePointer<AcpiIdleResourcePowerReference>, _ resourceCount: Int,
  _ nodeCapacity: Int,
  _ runtimeDeviceReferences: UnsafeMutablePointer<UInt32>,
  _ runtimeExternalReferences: UnsafeMutablePointer<UInt32>,
  _ runtimePowerStates: UnsafeMutablePointer<UInt8>,
  _ runtimeControlKinds: UnsafeMutablePointer<UInt8>,
  _ runtimeNodeMarks: UnsafeMutablePointer<UInt32>
) -> Int {
  var acpi = AcpiInterpreter(host: host)
  guard acpi.load(PinnedTable(bytes: UnsafeRawBufferPointer(start: table, count: length))) == nil
  else { return 0 }
  var total = 0
  if case .success(let tables) = acpiIdleResourceDependencies(
    &acpi,
    processorUIDs: Array(UnsafeBufferPointer(start: uids, count: cpus)),
    dependencies: UnsafeMutableBufferPointer(start: dependencies, count: dependencyCount),
    powerResources: UnsafeMutableBufferPointer(start: powerResources, count: resourceCount))
  {
    total += tables.dependencyCount + tables.referenceCount
    if var runtime = AcpiIdleResourceRuntime(
      nodeCapacity: nodeCapacity,
      dependencies: UnsafeBufferPointer(start: dependencies, count: tables.dependencyCount),
      powerResources: UnsafeBufferPointer(start: powerResources, count: tables.referenceCount),
      deviceReferences: UnsafeMutableBufferPointer(start: runtimeDeviceReferences, count: nodeCapacity),
      externalReferences: UnsafeMutableBufferPointer(start: runtimeExternalReferences, count: nodeCapacity),
      powerStates: UnsafeMutableBufferPointer(start: runtimePowerStates, count: nodeCapacity),
      controlKinds: UnsafeMutableBufferPointer(start: runtimeControlKinds, count: nodeCapacity),
      nodeMarks: UnsafeMutableBufferPointer(start: runtimeNodeMarks, count: nodeCapacity))
    {
      if let reference = UnsafeBufferPointer(start: powerResources, count: tables.referenceCount).first {
        total += runtime.retainResourceExternally(reference.node) ? 1 : 0
        total += runtime.releaseResourceExternally(reference.node) ? 1 : 0
      }
      if let row = UnsafeBufferPointer(start: dependencies, count: tables.dependencyCount).first {
        total +=
          runtime.admission(
            systemStateIndex: row.systemStateIndex, coordination: .osInitiated) == .enterable ? 1 : 0
      }
    }
  }
  return total
}

// Instantiates processor error-polling evidence decoding in the embedded
// object profile, preserving absent/zero/exact intervals and fixed output.
public func acpiProcessorErrorPollingProfile(
  _ host: ProfileHost, _ table: UnsafeRawPointer, _ length: Int,
  _ uids: UnsafePointer<UInt64>, _ cpus: Int,
  _ rows: UnsafeMutablePointer<AcpiProcessorErrorPolling>, _ rowCount: Int
) -> Int {
  var acpi = AcpiInterpreter(host: host)
  guard acpi.load(PinnedTable(bytes: UnsafeRawBufferPointer(start: table, count: length))) == nil
  else { return 0 }
  if case .success(let count) = acpiProcessorErrorPolling(
    &acpi,
    processorUIDs: Array(UnsafeBufferPointer(start: uids, count: cpus)),
    cpus: UnsafeMutableBufferPointer(start: rows, count: rowCount))
  {
    return count
  }
  return 0
}

// Instantiates control-method battery static decoding in the embedded object
// profile, including flat string publication. `_BST` itself is a runtime ACPI
// effect read by the battery driver rather than a boot-table scan.
public func acpiBatteryProfile(
  _ host: ProfileHost, _ table: UnsafeRawPointer, _ length: Int,
  _ batteries: UnsafeMutablePointer<AcpiBatteryInformation>, _ batteryCount: Int,
  _ stringBytes: UnsafeMutablePointer<UInt8>, _ byteCount: Int
) -> Int {
  var acpi = AcpiInterpreter(host: host)
  guard acpi.load(PinnedTable(bytes: UnsafeRawBufferPointer(start: table, count: length))) == nil
  else { return 0 }
  if case .success(let tables) = acpiBatteryInformation(
    &acpi,
    batteries: UnsafeMutableBufferPointer(start: batteries, count: batteryCount),
    stringBytes: UnsafeMutableBufferPointer(start: stringBytes, count: byteCount))
  {
    var total = tables.batteryCount + tables.stringByteCount
    if tables.batteryCount != 0 {
      let battery = batteries[0].node
      var initialStatus: AcpiBatteryStatus?
      if case .success(let status) = acpiBatteryStatus(&acpi, battery: battery) {
        initialStatus = status
        total += Int(truncatingIfNeeded: status.presentRate)
      }
      if case .success(let seconds) = acpiBatteryChargeTime(
        &acpi, battery: battery, chargeLevelPercent: 80)
      {
        total += Int(truncatingIfNeeded: seconds)
      }
      _ = acpiBatterySetMeasurementAveraging(&acpi, battery: battery, intervalMilliseconds: 1)
      _ = acpiBatterySetMeasurementSampling(&acpi, battery: battery, samplingMilliseconds: 1)
      var initialMaintenance: AcpiBatteryMaintenanceData?
      if case .success(let maintenance) = acpiBatteryMaintenanceData(&acpi, battery: battery) {
        initialMaintenance = maintenance
        total += Int(truncatingIfNeeded: maintenance.statusBits)
      }
      _ = acpiBatteryMaintenanceControl(&acpi, battery: battery, controlBits: 0)
      if case .success(let characteristics) = acpiBatteryPowerCharacteristics(&acpi, battery: battery)
      {
        total += Int(truncatingIfNeeded: characteristics.maximumSustainablePeakPowerThreshold)
      }
      if case .success(let state) = acpiBatteryPowerState(&acpi, battery: battery) {
        total += Int(truncatingIfNeeded: state.sustainablePeakPowerLevel)
      }
      _ = acpiBatterySetPowerThreshold(
        &acpi, battery: battery, threshold: .clearAll, value: 0, maximum: nil)
      _ = acpiBatterySetThrottleLimit(&acpi, battery: battery, percent: 100)
      _ = acpiBatteryTime(&acpi, battery: battery, dischargeRate: 0)
      _ = acpiBatterySetTripPoint(&acpi, battery: battery, capacity: 0)
      if case .success(let osc) = acpiBatteryOscCapabilities(
        &acpi, battery: battery, query: true,
        support: AcpiBatteryOscSupport(
          revisedGranularity: true, wakeOnLowBatteryUserPreference: true,
          powerDeliveryCapabilityThresholdNotifications: true))
      {
        total += Int(truncatingIfNeeded: osc.statusBits)
      }

      let replacementRow = UnsafeMutableBufferPointer<AcpiBatteryInformation>.allocate(capacity: 1)
      let replacementBytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: max(1, byteCount))
      defer {
        replacementRow.deallocate()
        replacementBytes.deallocate()
      }
      if case .success(let replacement) = acpiEvaluateBatteryInformation(
        &acpi, battery: battery, row: replacementRow, stringBytes: replacementBytes)
      {
        total += replacement.stringByteCount + (replacement.information == nil ? 0 : 1)
      }

      // Instantiate the fixed battery event table and its generic Notify path.
      var slots = [AcpiBatteryEventSlot](repeating: AcpiBatteryEventSlot(), count: 1)
      var nodeBuckets = [Int](repeating: -1, count: 1)
      var batteryBuckets = [Int](repeating: -1, count: 1)
      slots.withUnsafeMutableBufferPointer { slotBuffer in
        nodeBuckets.withUnsafeMutableBufferPointer { nodeBuffer in
          batteryBuckets.withUnsafeMutableBufferPointer { batteryBuffer in
            if var events = AcpiBatteryEventTable(
              slots: slotBuffer, nodeBuckets: nodeBuffer, batteryBuckets: batteryBuffer),
              events.bind(
                node: battery, battery: 0, status: initialStatus,
                maintenance: initialMaintenance, informationValid: true)
            {
              switch events.notify(&acpi, node: battery, value: 0x80) {
              case .statusUnchanged(_, let status), .statusChanged(_, let status):
                total += Int(truncatingIfNeeded: status.remainingCapacity)
              case .unboundNode, .unsupportedNotify, .statusInvalidated, .informationChanged,
                .maintenanceUnchanged, .maintenanceChanged, .maintenanceInvalidated,
                .powerThresholdCrossed:
                total += 1
              }
              total += events.count
            }
          }
        }
      }
    }
    return total
  }
  return 0
}

// Instantiates Smart Battery subsystem decoding in the embedded object
// profile. SMBus host-controller access and alarm delivery remain device
// composition outside this firmware evidence scan.
public func acpiSmartBatteryProfile(
  _ host: ProfileHost, _ table: UnsafeRawPointer, _ length: Int,
  _ subsystems: UnsafeMutablePointer<AcpiSmartBatterySubsystem>, _ subsystemCount: Int
) -> Int {
  var acpi = AcpiInterpreter(host: host)
  guard acpi.load(PinnedTable(bytes: UnsafeRawBufferPointer(start: table, count: length))) == nil
  else { return 0 }
  guard case .success(let count) = acpiSmartBatterySubsystems(
    &acpi,
    subsystems: UnsafeMutableBufferPointer(start: subsystems, count: subsystemCount))
  else { return 0 }
  var total = count
  if count != 0 {
    total += subsystems[0].configuration.maximumBatteries
    total += subsystems[0].configuration.hasSystemManagerOrSelector ? 1 : 0
  }
  let controllers = UnsafeMutableBufferPointer<AcpiSmbusHostController>.allocate(capacity: 1)
  defer { controllers.deallocate() }
  if case .success(let controllerCount) = acpiSmbusHostControllers(&acpi, controllers: controllers),
    controllerCount != 0
  {
    total += Int(controllers[0].embeddedControllerOffset) + Int(controllers[0].queryValue)
  }
  return total
}

// Instantiates power-source static/topology decoding in the embedded object
// profile. `_PSR` remains a runtime machine read outside the boot scan.
public func acpiPowerSourceProfile(
  _ host: ProfileHost, _ table: UnsafeRawPointer, _ length: Int,
  _ sources: UnsafeMutablePointer<AcpiPowerSource>, _ sourceCount: Int,
  _ stringBytes: UnsafeMutablePointer<UInt8>, _ byteCount: Int,
  _ consumers: UnsafeMutablePointer<AcpiNodeID>, _ consumerCount: Int,
  _ redundancy: UnsafeMutablePointer<AcpiNodeID>, _ redundancyCount: Int
) -> Int {
  var acpi = AcpiInterpreter(host: host)
  guard acpi.load(PinnedTable(bytes: UnsafeRawBufferPointer(start: table, count: length))) == nil
  else { return 0 }
  if case .success(let tables) = acpiPowerSources(
    &acpi,
    sources: UnsafeMutableBufferPointer(start: sources, count: sourceCount),
    stringBytes: UnsafeMutableBufferPointer(start: stringBytes, count: byteCount),
    consumers: UnsafeMutableBufferPointer(start: consumers, count: consumerCount),
    redundancy: UnsafeMutableBufferPointer(start: redundancy, count: redundancyCount))
  {
    var total = tables.sourceCount + tables.consumerReferenceCount + tables.redundancyReferenceCount
    if tables.sourceCount != 0 {
      let source = sources[0].node
      var initialOnline: Bool?
      var initialOutput: UInt32?
      if case .success(let online) = acpiPowerSourceOnline(&acpi, powerSource: source) {
        initialOnline = online
        total += online ? 1 : 0
      }
      if case .success(let status) = acpiPowerSourceCurrentStatus(&acpi, powerSource: source) {
        initialOutput = status.currentOutputMilliwatts
        total += Int(truncatingIfNeeded: status.currentOutputMilliwatts)
      }
      _ = acpiPowerSourceSetStatusThreshold(
        &acpi, powerSource: source, threshold: .clearAll, value: 0,
        maximumOutputMilliwatts: sources[0].maximumOutputMilliwatts)

      let replacementRow = UnsafeMutableBufferPointer<AcpiPowerSourceInformation>.allocate(
        capacity: 1)
      let replacementBytes = UnsafeMutableBufferPointer<UInt8>.allocate(
        capacity: max(1, byteCount))
      defer {
        replacementRow.deallocate()
        replacementBytes.deallocate()
      }
      if case .success(let replacement) = acpiEvaluatePowerSourceInformation(
        &acpi, powerSource: source, row: replacementRow, stringBytes: replacementBytes)
      {
        total += replacement.stringByteCount + (replacement.information == nil ? 0 : 1)
      }

      // Instantiate the fixed power-source event table and its generic Notify
      // path. The arrays are boot-time storage in this profile; production
      // callers pin the same shapes in composition memory.
      var slots = [AcpiPowerSourceEventSlot](repeating: AcpiPowerSourceEventSlot(), count: 1)
      var nodeBuckets = [Int](repeating: -1, count: 1)
      var sourceBuckets = [Int](repeating: -1, count: 1)
      slots.withUnsafeMutableBufferPointer { slotBuffer in
        nodeBuckets.withUnsafeMutableBufferPointer { nodeBuffer in
          sourceBuckets.withUnsafeMutableBufferPointer { sourceBuffer in
            if var events = AcpiPowerSourceEventTable(
              slots: slotBuffer, nodeBuckets: nodeBuffer, sourceBuckets: sourceBuffer),
              events.bind(
                node: source, source: 0, online: initialOnline,
                currentOutputMilliwatts: initialOutput, informationValid: true)
            {
              switch events.notify(&acpi, node: source, value: 0x80) {
              case .onlineUnchanged(_, let online), .onlineChanged(_, let online):
                total += online ? 1 : 0
              case .unboundNode, .unsupportedNotify, .informationChanged, .onlineInvalidated,
                .currentOutputUnchanged, .currentOutputChanged, .currentOutputInvalidated:
                total += 1
              }
              total += events.count
            }
          }
        }
      }
    }
    return total
  }
  return 0
}

// Instantiates power-meter static topology decoding and its runtime object
// invokers in the embedded object profile. Measurement, averaging and
// hardware-limit methods remain runtime effects; they are instantiated here
// without treating absent AML objects as successful control.
public func acpiPowerMeterProfile(
  _ host: ProfileHost, _ table: UnsafeRawPointer, _ length: Int,
  _ meters: UnsafeMutablePointer<AcpiPowerMeter>, _ meterCount: Int,
  _ stringBytes: UnsafeMutablePointer<UInt8>, _ byteCount: Int,
  _ meteredDevices: UnsafeMutablePointer<AcpiNodeID>, _ meteredCount: Int
) -> Int {
  var acpi = AcpiInterpreter(host: host)
  guard acpi.load(PinnedTable(bytes: UnsafeRawBufferPointer(start: table, count: length))) == nil
  else { return 0 }
  if case .success(let tables) = acpiPowerMeters(
    &acpi,
    meters: UnsafeMutableBufferPointer(start: meters, count: meterCount),
    stringBytes: UnsafeMutableBufferPointer(start: stringBytes, count: byteCount),
    meteredDevices: UnsafeMutableBufferPointer(start: meteredDevices, count: meteredCount))
  {
    var total = tables.meterCount + tables.stringByteCount + tables.meteredReferenceCount
    if tables.meterCount != 0 {
      let meter = meters[0]
      var initialMeasurement: UInt32?
      var initialInterval: UInt32?
      var initialLimit: UInt32?
      if case .success(let measurement) = acpiPowerMeterMeasurement(&acpi, meter: meter.node) {
        initialMeasurement = measurement
        total += Int(truncatingIfNeeded: measurement)
      }
      if case .success(let interval) = acpiPowerMeterAveragingInterval(&acpi, meter: meter.node) {
        initialInterval = interval
        total += Int(truncatingIfNeeded: interval)
      }
      if case .success(let limit) = acpiPowerMeterHardwareLimit(&acpi, meter: meter.node) {
        initialLimit = limit
        total += Int(truncatingIfNeeded: limit)
      }
      _ = acpiPowerMeterSetTripPoints(&acpi, meter: meter.node, upper: 0xffff_ffff, lower: 0)
      _ = acpiPowerMeterSetAveragingInterval(
        &acpi, meter: meter.node, intervalMilliseconds: meter.minimumAveragingMilliseconds)
      _ = acpiPowerMeterSetHardwareLimit(
        &acpi, meter: meter.node, limit: meter.minimumHardwareLimit,
        minimum: meter.minimumHardwareLimit, maximum: meter.maximumHardwareLimit)

      let replacementRow = UnsafeMutableBufferPointer<AcpiPowerMeterCapabilities>.allocate(
        capacity: 1)
      let replacementBytes = UnsafeMutableBufferPointer<UInt8>.allocate(
        capacity: max(1, byteCount))
      defer {
        replacementRow.deallocate()
        replacementBytes.deallocate()
      }
      if case .success(let replacement) = acpiEvaluatePowerMeterCapabilities(
        &acpi, meter: meter.node, row: replacementRow, stringBytes: replacementBytes)
      {
        total += replacement.stringByteCount + (replacement.capabilities == nil ? 0 : 1)
      }

      // Instantiate the fixed power-meter event table and its generic Notify
      // path. The arrays are boot-time storage in this profile; production
      // callers pin the same shapes in composition memory.
      var slots = [AcpiPowerMeterEventSlot](repeating: AcpiPowerMeterEventSlot(), count: 1)
      var nodeBuckets = [Int](repeating: -1, count: 1)
      var meterBuckets = [Int](repeating: -1, count: 1)
      slots.withUnsafeMutableBufferPointer { slotBuffer in
        nodeBuckets.withUnsafeMutableBufferPointer { nodeBuffer in
          meterBuckets.withUnsafeMutableBufferPointer { meterBuffer in
            if var events = AcpiPowerMeterEventTable(
              slots: slotBuffer, nodeBuckets: nodeBuffer, meterBuckets: meterBuffer),
              events.bind(
                node: meter.node, meter: 0, measurement: initialMeasurement,
                hardwareLimit: initialLimit, averagingInterval: initialInterval,
                capabilitiesValid: true)
            {
              switch events.notify(&acpi, node: meter.node, value: 0x81) {
              case .measurementUnchanged(_, let measurement), .measurementChanged(_, let measurement):
                total += Int(truncatingIfNeeded: measurement)
              case .unboundNode, .unsupportedNotify, .capabilitiesChanged,
                .measurementInvalidated, .hardwareLimitUnchanged, .hardwareLimitChanged,
                .hardwareLimitInvalidated, .hardwareLimitEnforced, .averagingIntervalUnchanged,
                .averagingIntervalChanged, .averagingIntervalInvalidated:
                total += 1
              }
              total += events.count
            }
          }
        }
      }
    }
    return total
  }
  return 0
}

// Instantiates wireless power-calibration `_WPC`/`_WPP` runtime evidence in
// the embedded object profile.
public func acpiWirelessPowerProfile(
  _ host: ProfileHost, _ table: UnsafeRawPointer, _ length: Int,
  _ devices: UnsafeMutablePointer<AcpiNodeID>, _ deviceCount: Int
) -> Int {
  var acpi = AcpiInterpreter(host: host)
  guard acpi.load(PinnedTable(bytes: UnsafeRawBufferPointer(start: table, count: length))) == nil
  else { return 0 }
  guard case .success(let count) = acpiWirelessPowerDevices(
    &acpi, devices: UnsafeMutableBufferPointer(start: devices, count: deviceCount))
  else { return 0 }
  var total = count
  if count != 0 {
    if case .success(let control) = acpiWirelessPowerControlState(&acpi, device: devices[0]) {
      total += Int(control.rawValue) + 1
    }
    if case .success(let tenths) = acpiWirelessPowerPollingTenthsSeconds(&acpi, device: devices[0]) {
      total += Int(truncatingIfNeeded: tenths)
    }
  }
  if acpiWirelessPowerEventKind(0x80) != nil { total += 1 }
  return total
}

// Instantiates `_CSD` idle-dependency decoding in the same embedded object
// profile, including cross-processor domain agreement validation.
public func acpiIdleDependencyProfile(
  _ host: ProfileHost, _ table: UnsafeRawPointer, _ length: Int,
  _ uids: UnsafePointer<UInt64>, _ cpus: Int,
  _ rows: UnsafeMutablePointer<AcpiIdleDependency>,
  _ dependencies: UnsafeMutablePointer<AcpiIdleDependencyEntry>, _ dependencyCount: Int
) -> Int {
  var acpi = AcpiInterpreter(host: host)
  guard acpi.load(PinnedTable(bytes: UnsafeRawBufferPointer(start: table, count: length))) == nil
  else { return 0 }
  if case .success(let tables) = acpiIdleDependencyDomains(
    &acpi, processorUIDs: Array(UnsafeBufferPointer(start: uids, count: cpus)),
    cpus: UnsafeMutableBufferPointer(start: rows, count: cpus),
    dependencies: UnsafeMutableBufferPointer(start: dependencies, count: dependencyCount))
  {
    return tables.cpuCount + tables.dependencyCount
  }
  return 0
}

// Instantiates the fixed non-allocating join from `_CSD` evidence and raw
// `_CST` provenance to enterable idle-state indexes.
public func acpiIdleDependencyBindingProfile(
  _ cpus: UnsafePointer<AcpiIdleDependency>, _ cpuCount: Int,
  _ dependencies: UnsafePointer<AcpiIdleDependencyEntry>, _ dependencyCount: Int,
  _ ranges: UnsafePointer<CPUIdleRange>, _ origins: UnsafePointer<AcpiIdleStateOrigin>,
  _ stateCount: Int
) -> Int {
  guard
    let binding = AcpiIdleDependencyBinding(
      cpus: UnsafeBufferPointer(start: cpus, count: cpuCount),
      dependencies: UnsafeBufferPointer(start: dependencies, count: dependencyCount),
      idleRanges: UnsafeBufferPointer(start: ranges, count: cpuCount),
      stateOrigins: UnsafeBufferPointer(start: origins, count: stateCount))
  else { return 0 }
  var total = binding.cpuCount
  for cpu in 0..<binding.cpuCount {
    for state in 0..<binding.stateCount(cpu: cpu) {
      total += binding.dependencyCount(cpu: cpu, stateIndex: state)
    }
  }
  return total
}

// Instantiates normalized cross-processor `_CSD` domain membership lookup in
// the embedded object profile: cold construction over pinned decoder rows and
// allocation-free domain/member answers afterwards.
public func acpiIdleDependencyDomainIndexProfile(
  _ cpus: UnsafePointer<AcpiIdleDependency>, _ cpuCount: Int,
  _ dependencies: UnsafePointer<AcpiIdleDependencyEntry>, _ dependencyCount: Int,
  _ domains: UnsafeMutablePointer<AcpiIdleDependencyDomain>, _ domainCapacity: Int,
  _ members: UnsafeMutablePointer<Int32>, _ memberCapacity: Int
) -> Int {
  guard
    case .success(let index) = AcpiIdleDependencyDomainIndex.make(
      cpus: UnsafeBufferPointer(start: cpus, count: cpuCount),
      dependencies: UnsafeBufferPointer(start: dependencies, count: dependencyCount),
      domains: UnsafeMutableBufferPointer(start: domains, count: domainCapacity),
      kernelCPUs: UnsafeMutableBufferPointer(start: members, count: memberCapacity))
  else { return 0 }
  var total = index.domainCount + index.membershipCount
  if cpuCount != 0, dependencyCount != 0,
    let first = index.domain(cStateIndex: dependencies[0].cStateIndex, domain: dependencies[0].domain)
  {
    total += index.kernelCPUCount(cStateIndex: first.cStateIndex, domain: first.domain)
    if index.containsKernelCPU(0, cStateIndex: first.cStateIndex, domain: first.domain) {
      total += 1
    }
  }
  return total
}

// Instantiates the `_S1D`…`_S4D`/`_S0W`…`_S4W`/`_IRC`/`_DSC` device
// power-state evidence decode (PW-184) in the embedded object profile,
// including wake-depth ordering validation and atomic publication.
public func acpiDevicePowerStateEvidenceProfile(
  _ host: ProfileHost, _ table: UnsafeRawPointer, _ length: Int,
  _ devices: UnsafeMutablePointer<AcpiDevicePowerStateEvidence>, _ deviceCount: Int
) -> Int {
  var acpi = AcpiInterpreter(host: host)
  guard acpi.load(PinnedTable(bytes: UnsafeRawBufferPointer(start: table, count: length))) == nil
  else { return 0 }
  if case .success(let tables) = acpiDevicePowerStateEvidence(
    &acpi,
    devices: UnsafeMutableBufferPointer(start: devices, count: deviceCount))
  {
    return tables.deviceCount
  }
  return 0
}

// Instantiates `_PRE` enumeration and `_PRR` reset power-resource decoding
// (PW-183) in the embedded object profile, including reference resolution.
public func acpiDevicePowerSupportProfile(
  _ host: ProfileHost, _ table: UnsafeRawPointer, _ length: Int,
  _ lists: UnsafeMutablePointer<AcpiDevicePowerSupportList>, _ listCount: Int,
  _ powerResources: UnsafeMutablePointer<AcpiNodeID>, _ resourceCount: Int
) -> Int {
  var acpi = AcpiInterpreter(host: host)
  guard acpi.load(PinnedTable(bytes: UnsafeRawBufferPointer(start: table, count: length))) == nil
  else { return 0 }
  if case .success(let tables) = acpiDevicePowerSupportResources(
    &acpi,
    lists: UnsafeMutableBufferPointer(start: lists, count: listCount),
    powerResources: UnsafeMutableBufferPointer(start: powerResources, count: resourceCount))
  {
    return tables.listCount + tables.referenceCount
  }
  return 0
}

// Instantiates the system-power surfaces (PW-180) in the embedded object
// profile: the `_S0`…`_S5` sleep-type decode and the validated `_TTS`,
// `_PTS`, `_WAK` and `_SWS` control surfaces. The register write that ends a
// transition remains the board composition's outside this package.
public func acpiSystemPowerProfile(
  _ host: ProfileHost, _ table: UnsafeRawPointer, _ length: Int,
  _ states: UnsafeMutablePointer<AcpiSystemSleepType>, _ stateCount: Int
) -> Int {
  var acpi = AcpiInterpreter(host: host)
  guard acpi.load(PinnedTable(bytes: UnsafeRawBufferPointer(start: table, count: length))) == nil
  else { return 0 }
  var total = 0
  if case .success(let tables) = acpiSystemPowerStates(
    &acpi,
    states: UnsafeMutableBufferPointer(start: states, count: stateCount))
  {
    total += tables.stateCount
  }
  if case .success(let invocation) = acpiTransitionToState(&acpi, state: .s3),
    invocation == .invoked
  {
    total += 1
  }
  if case .success(let invocation) = acpiPrepareToSleep(&acpi, state: .s5),
    invocation == .invoked
  {
    total += 1
  }
  if case .success(.some(let wake)) = acpiSystemWake(&acpi, state: .s3) {
    total += wake.failedForPower ? 1 : 0
    total += wake.failedForThermal ? 1 : 0
  }
  return total
}

// Instantiates the runtime device and power-resource control invokers
// (PW-179) in the embedded object profile over the first device and power
// resource of the namespace: `_PSC`, `_PS0`…`_PS3`, `_PSE`, `_DSW`/`_PSW`,
// resource `_STA`/`_ON`/`_OFF` and `_RST` shape validation and invocation.
public func acpiDevicePowerControlProfile(
  _ host: ProfileHost, _ table: UnsafeRawPointer, _ length: Int
) -> Int {
  var acpi = AcpiInterpreter(host: host)
  guard acpi.load(PinnedTable(bytes: UnsafeRawBufferPointer(start: table, count: length))) == nil
  else { return 0 }
  var total = 0
  func firstNode(_ wanted: AcpiNodeKind) -> AcpiNodeID? {
    func walk(_ node: AcpiNodeID?) -> AcpiNodeID? {
      guard let node else { return nil }
      if acpi.kind(of: node) == wanted { return node }
      if let found = walk(acpi.firstChild(of: node)) { return found }
      return walk(acpi.nextSibling(of: node))
    }
    return walk(acpi.firstChild(of: acpi.root))
  }
  if let node = firstNode(.device) {
    if case .success(.some(let state)) = acpiDevicePowerState(&acpi, device: node) {
      total += Int(state.rawValue)
    }
    if case .success(.invoked) = acpiSetDevicePowerState(&acpi, device: node, state: .d0) {
      total += 1
    }
    if case .success(.invoked) = acpiSetDeviceEnumerationPower(&acpi, device: node, on: true) {
      total += 1
    }
    switch acpiDeviceWakeControl(
      &acpi, device: node, enable: true, targetSystemState: .s3, targetDeviceState: .d3)
    {
    case .success(.deviceSleepWake): total += 2
    case .success(.legacyPowerStateWake): total += 1
    default: break
    }
    if case .success(.invoked) = acpiResetPowerManagedObject(&acpi, node: node) {
      total += 1
    }
  }
  if let node = firstNode(.powerResource) {
    if case .success(.on) = acpiPowerResourceStatus(&acpi, powerResource: node) {
      total += 1
    }
    if case .success(.invoked) = acpiSetPowerResource(&acpi, powerResource: node, on: true) {
      total += 1
    }
  }
  return total
}

// Instantiates control-method console-button evidence and exact Notify
// classification in the embedded object profile. FADT fixed-register access
// and wake policy remain machine composition.
public func acpiConsoleButtonProfile(
  _ host: ProfileHost, _ table: UnsafeRawPointer, _ length: Int,
  _ buttons: UnsafeMutablePointer<AcpiConsoleButton>, _ buttonCount: Int
) -> Int {
  var acpi = AcpiInterpreter(host: host)
  guard acpi.load(PinnedTable(bytes: UnsafeRawBufferPointer(start: table, count: length))) == nil
  else { return 0 }
  var total = 0
  if case .success(let count) = acpiConsoleButtons(
    &acpi,
    buttons: UnsafeMutableBufferPointer(start: buttons, count: buttonCount))
  {
    total += count
    if count != 0 {
      total += buttons[0].kind == .power ? 1 : 2
      switch acpiConsoleButtonNotify(kind: buttons[0].kind, value: 0x80) {
      case .workingStateRequest: total += 1
      case .wake, .unsupported: break
      }
    }
  }
  total += acpiConsoleButtonSupport(flagSet: false, devicePresent: total != 0) == .fixedHardware
    ? 1 : 0
  return total
}

// Instantiates GPE event-method scanning, exact-space lookup and invocation
// in the same embedded object profile. Namespace interpretation remains cold
// boot work; the published rows are the fixed evidence later dispatch uses.
public func acpiGPEEventProfile(
  _ host: ProfileHost, _ table: UnsafeRawPointer, _ length: Int,
  _ events: UnsafeMutablePointer<AcpiGPEEventMethod>, _ eventCount: Int
) -> Int {
  var acpi = AcpiInterpreter(host: host)
  guard acpi.load(PinnedTable(bytes: UnsafeRawBufferPointer(start: table, count: length))) == nil
  else { return 0 }
  let eventBuffer = UnsafeMutableBufferPointer(start: events, count: eventCount)
  guard case .success(let count) = acpiGPEEventMethods(&acpi, events: eventBuffer), count != 0
  else { return 0 }
  let rows = UnsafeBufferPointer(eventBuffer)
  guard let event = acpiGPEEventMethod(
    in: rows, count: count, event: events[0].event, space: events[0].space)
  else { return count }
  var total = count + Int(event.event) + (event.trigger == .edge ? 1 : 0)
  if case .success = acpiInvokeGPEEvent(&acpi, event: event) { total += 1 }
  let eventOrder = UnsafeMutableBufferPointer<Int32>.allocate(capacity: count)
  defer { eventOrder.deallocate() }
  if case .success(let lookup) = AcpiGPEEventMethodLookup.make(
    rows: rows, count: count, order: eventOrder),
    let indexed = lookup.method(event: event.event, space: event.space)
  {
    total += Int(indexed.event)
    let queueSlots = UnsafeMutableBufferPointer<AcpiRuntimeEventSlot>.allocate(capacity: 1)
    defer { queueSlots.deallocate() }
    queueSlots.initializeElement(at: 0, to: AcpiRuntimeEventSlot())
    var queue = AcpiRuntimeEventQueue(slots: queueSlots)!
    if case .queued(let consumption) = queue.enqueueGPE(
      UInt16(indexed.event), space: indexed.space, methods: lookup),
      let drained = acpiDrainRuntimeEvent(&acpi, queue: &queue)
    {
      total += consumption.trigger == .edge ? 1 : 2
      total += drained.failure == nil ? 1 : 0
    }
  }

  let wakeStorage = UnsafeMutableBufferPointer<AcpiGPEWakeMethod>.allocate(capacity: 8)
  defer { wakeStorage.deallocate() }
  if case .success(let wakeCount) = acpiGPEWakeMethods(&acpi, methods: wakeStorage), wakeCount != 0 {
    let wakeRows = UnsafeBufferPointer(wakeStorage)
    if let wake = acpiGPEWakeMethod(
      in: wakeRows, count: wakeCount, event: wakeStorage[0].event, space: wakeStorage[0].space)
    {
      total += Int(wake.event)
      if case .success = acpiInvokeGPEWakeMethod(&acpi, method: wake) { total += 1 }
      let wakeOrder = UnsafeMutableBufferPointer<Int32>.allocate(capacity: wakeCount)
      defer { wakeOrder.deallocate() }
      if case .success(let lookup) = AcpiGPEWakeMethodLookup.make(
        rows: wakeRows, count: wakeCount, order: wakeOrder),
        let indexed = lookup.method(event: wake.event, space: wake.space)
      {
        total += Int(indexed.event)
      }
    }
  }
  return total
}

// Instantiates Generic Event Device resource decoding, exact handler selection
// and invocation in the embedded object profile. Interrupt-controller claiming
// and deferred execution remain machine composition.
public func acpiGenericEventDeviceProfile(
  _ host: ProfileHost, _ table: UnsafeRawPointer, _ length: Int,
  _ devices: UnsafeMutablePointer<AcpiGenericEventDevice>, _ deviceCount: Int,
  _ events: UnsafeMutablePointer<AcpiGenericEvent>, _ eventCount: Int
) -> Int {
  var acpi = AcpiInterpreter(host: host)
  guard acpi.load(PinnedTable(bytes: UnsafeRawBufferPointer(start: table, count: length))) == nil
  else { return 0 }
  let deviceBuffer = UnsafeMutableBufferPointer(start: devices, count: deviceCount)
  let eventBuffer = UnsafeMutableBufferPointer(start: events, count: eventCount)
  guard case .success(let counts) = acpiGenericEventDevices(
    &acpi, devices: deviceBuffer, events: eventBuffer),
    counts.eventCount != 0
  else { return 0 }
  var total = counts.deviceCount + counts.eventCount
  let rows = UnsafeBufferPointer(eventBuffer)
  if let first = rows.first,
    let row = acpiGenericEventForInterrupt(
      in: rows, count: counts.eventCount,
      device: first.device, number: first.interrupt.number)
  {
    total += Int(row.index)
    if case .success = acpiInvokeGenericEvent(&acpi, event: row) { total += 1 }
    let order = UnsafeMutableBufferPointer<Int32>.allocate(capacity: counts.eventCount)
    defer { order.deallocate() }
    if case .success(let lookup) = AcpiGenericEventInterruptLookup.make(
      rows: rows, count: counts.eventCount, order: order),
      let indexed = lookup.interrupt(device: row.device, number: row.interrupt.number)
    {
      total += Int(indexed.index)
    }
  }
  return total
}

// Instantiates GPIO-signaled event decoding, exact package/dispatch lookup
// and invocation in the embedded object profile. GPIO-controller register
// ownership, interrupt acknowledgement and deferred execution remain machine
// composition.
public func acpiGPIOEventDeviceProfile(
  _ host: ProfileHost, _ table: UnsafeRawPointer, _ length: Int,
  _ devices: UnsafeMutablePointer<AcpiGPIOEventDevice>, _ deviceCount: Int,
  _ descriptors: UnsafeMutablePointer<AcpiGPIOEventDescriptor>, _ descriptorCount: Int,
  _ pins: UnsafeMutablePointer<AcpiGPIOEventPin>, _ pinCount: Int
) -> Int {
  var acpi = AcpiInterpreter(host: host)
  guard acpi.load(PinnedTable(bytes: UnsafeRawBufferPointer(start: table, count: length))) == nil
  else { return 0 }
  let deviceBuffer = UnsafeMutableBufferPointer(start: devices, count: deviceCount)
  let descriptorBuffer = UnsafeMutableBufferPointer(start: descriptors, count: descriptorCount)
  let pinBuffer = UnsafeMutableBufferPointer(start: pins, count: pinCount)
  guard case .success(let counts) = acpiGPIOEventDevices(
    &acpi, devices: deviceBuffer, descriptors: descriptorBuffer, pins: pinBuffer),
    counts.pinCount != 0
  else { return 0 }
  var total = counts.deviceCount + counts.descriptorCount + counts.pinCount
  let descriptorRows = UnsafeBufferPointer(descriptorBuffer)
  let pinRows = UnsafeBufferPointer(pinBuffer)
  if let first = pinRows.first,
    let row = acpiGPIOEventPin(
      in: pinRows, count: counts.pinCount, controller: first.controller, pin: first.pin)
  {
    total += Int(row.pin)
    if let descriptor = acpiGPIOEventDescriptor(
      in: descriptorRows, count: counts.descriptorCount,
      controller: row.controller, index: row.descriptorIndex)
    {
      total += Int(descriptor.index)
    }
    if case .success = acpiInvokeGPIOEvent(&acpi, event: row) { total += 1 }
    let order = UnsafeMutableBufferPointer<Int32>.allocate(capacity: counts.pinCount)
    defer { order.deallocate() }
    if case .success(let lookup) = AcpiGPIOEventPinLookup.make(
      rows: pinRows, count: counts.pinCount, order: order),
      let indexed = lookup.pin(controller: row.controller, pin: row.pin)
    {
      total += Int(indexed.pin)
      let descriptorOrder = UnsafeMutableBufferPointer<Int32>.allocate(
        capacity: counts.descriptorCount)
      defer { descriptorOrder.deallocate() }
      if case .success(let descriptorLookup) = AcpiGPIOEventDescriptorLookup.make(
        rows: descriptorRows, count: counts.descriptorCount, order: descriptorOrder),
        let descriptor = descriptorLookup.descriptor(
          controller: indexed.controller, index: indexed.descriptorIndex)
      {
        total += Int(descriptor.index)
        let queueSlots = UnsafeMutableBufferPointer<AcpiRuntimeEventSlot>.allocate(capacity: 1)
        defer { queueSlots.deallocate() }
        queueSlots.initializeElement(at: 0, to: AcpiRuntimeEventSlot())
        var queue = AcpiRuntimeEventQueue(slots: queueSlots)!
        if case .queued(let consumption) = queue.enqueueGPIOEvent(
          controller: indexed.controller, pin: indexed.pin,
          pins: lookup, descriptors: descriptorLookup),
          let drained = acpiDrainRuntimeEvent(&acpi, queue: &queue)
        {
          total += consumption.trigger == .edge ? 1 : 2
          total += drained.failure == nil ? 1 : 0
        }
      }
    }
  }
  return total
}

// Instantiates ACPI Time and Alarm capability scanning, exact real-time
// marshalling and all timer control surfaces in the embedded object profile.
// AML evaluation remains cold firmware work; the fixed capability row and
// range/result validation are the power package's owned boundary.
public func acpiTimeAlarmProfile(
  _ host: ProfileHost, _ table: UnsafeRawPointer, _ length: Int,
  _ devices: UnsafeMutablePointer<AcpiTimeAlarmDevice>, _ deviceCount: Int
) -> Int {
  var acpi = AcpiInterpreter(host: host)
  guard acpi.load(PinnedTable(bytes: UnsafeRawBufferPointer(start: table, count: length))) == nil
  else { return 0 }
  var total = 0
  guard
    case .success(let count) = acpiTimeAlarmDevices(
      &acpi, devices: UnsafeMutableBufferPointer(start: devices, count: deviceCount)),
    count > 0
  else { return 0 }
  total += count
  let device = devices[0].node
  if case .success(let capabilities) = acpiTimeAlarmCapabilities(&acpi, device: device) {
    total += Int(capabilities)
  }
  if case .success(let time) = acpiTimeAlarmRealTime(&acpi, device: device) {
    total += Int(time.year) + Int(time.milliseconds)
    let setting = AcpiTimeAlarmTimeSetting(
      year: time.year, month: time.month, day: time.day, hour: time.hour,
      minute: time.minute, second: time.second, milliseconds: time.milliseconds,
      timeZoneMinutes: time.timeZoneMinutes, daylightBits: time.daylightBits)
    if case .success(let result) = acpiSetTimeAlarmRealTime(&acpi, device: device, time: setting) {
      total += Int(result == .success ? 1 : 2)
    }
  }
  for timer in [AcpiTimeAlarmTimer.ac, .dc] {
    if case .success(let status) = acpiTimeAlarmWakeStatus(&acpi, device: device, timer: timer) {
      total += (status.expired ? 1 : 0) + (status.causedWake ? 2 : 0)
    }
    if case .success(let result) = acpiClearTimeAlarmWakeStatus(
      &acpi, device: device, timer: timer)
    {
      total += Int(result.rawValue)
    }
    if case .success(let result) = acpiSetTimeAlarmExpiredTimerPolicy(
      &acpi, device: device, timer: timer, policySeconds: 0xffff_ffff)
    {
      total += Int(result.rawValue)
    }
    if case .success(let result) = acpiSetTimeAlarmTimerValue(
      &acpi, device: device, timer: timer, seconds: 0xffff_ffff)
    {
      total += Int(result.rawValue)
    }
    if case .success(let policy) = acpiTimeAlarmExpiredTimerPolicy(
      &acpi, device: device, timer: timer)
    {
      total += Int(policy)
    }
    if case .success(let value) = acpiTimeAlarmTimerValue(&acpi, device: device, timer: timer) {
      total += Int(value)
    }
  }
  switch acpiTimeAlarmNotify(value: 2) {
  case .wakeAlarm: total += 1
  case .unsupported(let value): total += Int(truncatingIfNeeded: value)
  }
  return total
}

// Instantiates platform-wide `_OSC` invocation and its query/control
// negotiation in the embedded object profile. AML evaluation is cold boot
// firmware work; the exact UUID, DWORD marshalling, error validation and
// acknowledgement intersections are the power package's owned boundary.
public func acpiPlatformOscProfile(
  _ host: ProfileHost, _ table: UnsafeRawPointer, _ length: Int
) -> Int {
  var acpi = AcpiInterpreter(host: host)
  guard acpi.load(PinnedTable(bytes: UnsafeRawBufferPointer(start: table, count: length))) == nil,
    let systemBus = acpi.lookup(Array("\\_SB".utf8))
  else { return 0 }
  let offer = AcpiPlatformOscSupport.collaborativePerformance
    .union(.collaborativePerformance2)
    .union(.flexibleCollaborativeRegisters)
    .union(.platformCoordinatedLowPowerIdle)
    .union(.fastThermalSampling)
    .union(.genericEventDevices)
    .union(.batteryChargeLimiting)
  var total = offer.contains(.collaborativePerformance2) ? 1 : 0
  if case .success(let answer) = acpiPlatformOsc(
    &acpi, systemBus: systemBus, query: true, support: offer)
  {
    total += Int(answer.statusBits) + Int(truncatingIfNeeded: answer.returnedSupportBits)
  }
  if case .success(let negotiation) = acpiPlatformOscNegotiate(
    &acpi, systemBus: systemBus, support: offer)
  {
    total += Int(truncatingIfNeeded: negotiation.granted.bits)
    total += negotiation.control == nil ? 0 : 1
  }
  var sequence = AcpiPlatformOscNegotiationState()
  if case .success(let first) = sequence.negotiate(&acpi, systemBus: systemBus, support: offer) {
    total += first.queries.count
    if case .success(let resumed) = sequence.negotiate(
      &acpi, systemBus: systemBus, support: AcpiPlatformOscSupport(bits: 0))
    {
      total += Int(truncatingIfNeeded: resumed.granted.bits)
    }
  }
  total += Int(truncatingIfNeeded: sequence.grantedControl.bits)
  switch acpiPlatformOscNotification(8) {
  case .renegotiate: total += 1
  case .unsupported(let value): total += Int(truncatingIfNeeded: value)
  }
  return total
}
