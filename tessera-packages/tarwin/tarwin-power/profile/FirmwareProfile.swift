// Instantiates the devicetree/fixed-ACPI decoders and PCC CPPC client over a
// concrete blob so that `check-firmware-profile.sh` holds their specialized code, not only their
// generic declarations, to the non-allocating Embedded profile.
import KCore
import TarwinPower
import TarwinPowerFirmware
import TarwinSched

struct PinnedTree: ByteSource {
  let bytes: UnsafeRawBufferPointer
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

public func firmwareProfile(
  _ blob: UnsafeRawPointer, _ length: Int, _ hardwareIDs: UnsafePointer<UInt64>, _ cpus: Int,
  _ nodes: UnsafeMutablePointer<DeviceTreeIdleNode>, _ nodeCount: Int,
  _ states: UnsafeMutablePointer<CPUIdleState>, _ stateCount: Int,
  _ ranges: UnsafeMutablePointer<CPUIdleRange>, _ trips: UnsafeMutablePointer<ThermalTrip>,
  _ tripCount: Int, _ tables: UnsafeMutablePointer<DeviceTreeOperatingTable>, _ tableCount: Int,
  _ points: UnsafeMutablePointer<DeviceTreeOperatingPoint>, _ pointCount: Int,
  _ namedElectricals: UnsafeMutablePointer<DeviceTreeOperatingPointNamedElectrical>,
  _ namedElectricalCount: Int,
  _ selectedVariantPoints: UnsafeMutablePointer<DeviceTreeOperatingPoint>,
  _ cpuPoints: UnsafeMutablePointer<DeviceTreeCPUOperatingPoints>,
  _ energyPoints: UnsafeMutablePointer<CPUEnergyPoint>, _ energyCount: Int,
  _ energyRanges: UnsafeMutablePointer<CPUEnergyRange>,
  _ schedulerStates: UnsafeMutablePointer<CPUFirmwarePowerState>,
  _ variantEnergyPoints: UnsafeMutablePointer<CPUEnergyPoint>, _ variantEnergyCount: Int,
  _ variantEnergyRanges: UnsafeMutablePointer<CPUEnergyRange>,
  _ energyMemos: UnsafeMutablePointer<DeviceTreeOperatingPointEnergyMemo>,
  _ hardwareMasks: UnsafePointer<UInt32>, _ hardwareLevels: Int,
  _ frequencyClusters: UnsafeMutablePointer<FrequencyClusterDescription>,
  _ frequencyCPUClusters: UnsafeMutablePointer<UInt32>,
  _ frequencyControlPoints: UnsafeMutablePointer<FrequencyControlPoint>,
  _ frequencyTableClusters: UnsafeMutablePointer<Int>,
  _ frequencyControlStarts: UnsafeMutablePointer<Int>,
  _ frequencyControlCounts: UnsafeMutablePointer<Int>,
  _ supportedCPURows: UnsafeMutablePointer<DeviceTreeCPUOperatingPoints>,
  _ supportedMaximums: UnsafeMutablePointer<UInt64>
) -> Int {
  let tree = PinnedTree(bytes: UnsafeRawBufferPointer(start: blob, count: length))
  var total = 0
  for firmware in [DeviceTreeIdleFirmware.psci(extendedStateID: true), .sbi] as InlineArray<2, _> {
    if case .success(let tables) = deviceTreeIdleStates(
      tree, firmware: firmware, hardwareIDs: UnsafeBufferPointer(start: hardwareIDs, count: cpus),
      nodes: UnsafeMutableBufferPointer(start: nodes, count: nodeCount),
      states: UnsafeMutableBufferPointer(start: states, count: stateCount),
      ranges: UnsafeMutableBufferPointer(start: ranges, count: cpus))
    {
      total += tables.stateCount
    }
  }
  let zones = deviceTreeThermalZones(
    tree, trips: UnsafeMutableBufferPointer(start: trips, count: tripCount)
  ) { zone, trips in
    total += zone.tripCount + trips.count
  }
  if case .success(let count) = zones { total += count }
  if case .success(let read) = deviceTreeOperatingPoints(
    tree, hardwareIDs: UnsafeBufferPointer(start: hardwareIDs, count: cpus),
    tables: UnsafeMutableBufferPointer(start: tables, count: tableCount),
    points: UnsafeMutableBufferPointer(start: points, count: pointCount),
    cpus: UnsafeMutableBufferPointer(start: cpuPoints, count: cpus),
    energyPoints: UnsafeMutableBufferPointer(start: energyPoints, count: energyCount),
    energyRanges: UnsafeMutableBufferPointer(start: energyRanges, count: cpus),
    namedElectricals: UnsafeMutableBufferPointer(
      start: namedElectricals, count: namedElectricalCount))
  {
    total += read.pointCount
    total +=
      deviceTreeSchedulerPowerStates(
        UnsafeBufferPointer(start: energyPoints, count: read.energyPointCount),
        into: UnsafeMutableBufferPointer(start: schedulerStates, count: energyCount)) ?? 0
    if deviceTreeSuspendOperatingPoint(
      UnsafeBufferPointer(start: points, count: read.pointCount)) != nil
    {
      total += 1
    }
    total +=
      deviceTreeSupportedOperatingPointEnergyModel(
        tree,
        tables: UnsafeBufferPointer(start: tables, count: read.tableCount),
        points: UnsafeBufferPointer(start: points, count: read.pointCount),
        cpus: UnsafeBufferPointer(start: cpuPoints, count: read.cpuCount),
        hardwareMasks: UnsafeBufferPointer(start: hardwareMasks, count: hardwareLevels),
        hardwareLevels: hardwareLevels,
        memos: UnsafeMutableBufferPointer(start: energyMemos, count: read.tableCount),
        energyPoints: UnsafeMutableBufferPointer(start: variantEnergyPoints, count: variantEnergyCount),
        energyRanges: UnsafeMutableBufferPointer(start: variantEnergyRanges, count: cpus)) ?? 0
    total +=
      deviceTreeSupportedCPUOperatingPoints(
        tree,
        tables: UnsafeBufferPointer(start: tables, count: read.tableCount),
        points: UnsafeBufferPointer(start: points, count: read.pointCount),
        cpus: UnsafeBufferPointer(start: cpuPoints, count: read.cpuCount),
        hardwareMasks: UnsafeBufferPointer(start: hardwareMasks, count: hardwareLevels),
        hardwareLevels: hardwareLevels,
        into: UnsafeMutableBufferPointer(start: supportedCPURows, count: cpus),
        scratchMaximums: UnsafeMutableBufferPointer(start: supportedMaximums, count: tableCount)) ?? 0
    if let formed = deviceTreeSupportedFrequencyClusters(
      tree,
      tables: UnsafeBufferPointer(start: tables, count: read.tableCount),
      cpus: UnsafeBufferPointer(start: cpuPoints, count: read.cpuCount),
      operatingPoints: UnsafeBufferPointer(start: points, count: read.pointCount),
      hardwareMasks: UnsafeBufferPointer(start: hardwareMasks, count: hardwareLevels),
      hardwareLevels: hardwareLevels,
      into: UnsafeMutableBufferPointer(start: frequencyClusters, count: cpus),
      cpuClusters: UnsafeMutableBufferPointer(start: frequencyCPUClusters, count: cpus),
      controlPoints: UnsafeMutableBufferPointer(start: frequencyControlPoints, count: pointCount),
      scratchClusters: UnsafeMutableBufferPointer(start: frequencyTableClusters, count: tableCount),
      scratchControlStarts: UnsafeMutableBufferPointer(start: frequencyControlStarts, count: tableCount),
      scratchControlCounts: UnsafeMutableBufferPointer(start: frequencyControlCounts, count: tableCount))
    {
      total += formed.clusterCount + formed.controlPointCount
    }
    if cpuPoints[0].firmwareCapacity != nil { total += 1 }
    total += read.namedElectricalCount
    total +=
      deviceTreeCopyOperatingPointsWithElectricalVariant(
        tree,
        operating: UnsafeBufferPointer(start: points, count: read.pointCount),
        namedElectricals: UnsafeBufferPointer(
          start: namedElectricals, count: read.namedElectricalCount),
        variantName: "performance",
        into: UnsafeMutableBufferPointer(start: selectedVariantPoints, count: pointCount)) ?? 0
    if read.pointCount != 0,
      let evidence = points[0].electricalEvidence(
        tree,
        namedElectricals: UnsafeBufferPointer(
          start: namedElectricals, count: read.namedElectricalCount),
        kind: .voltage, variantName: "performance")
    {
      total += Int(evidence.cell(tree, at: 0) ?? 0)
    }
    if read.pointCount != 0 {
      total += Int(points[0].voltageCell(tree, at: 0) ?? 0)
      total += Int(points[0].currentCell(tree, at: 0) ?? 0)
      total += Int(points[0].currentMicroamps(tree, supply: 0, supplyCount: 1) ?? 0)
      total += Int(points[0].powerCell(tree, at: 0) ?? 0)
      total += Int(points[0].powerMicrowatts(tree, supply: 0, supplyCount: 1) ?? 0)
      if let voltage = points[0].voltage(tree, supply: 0, supplyCount: 1) {
        total += Int(voltage.target)
      }
    }
  }
  if case .success(let form) = deviceTreeMachineForm(tree), form.isHandheld { total += 1 }
  if case .success(let form) = fixedAcpiMachineForm(tree), form.isMobile { total += 1 }
  if case .success(let power) = fixedAcpiSystemPower(tree) {
    if power.hardwareReduced { total += 1 }
    if power.resetRegister != nil { total += 1 }
    if power.sleepControlRegister != nil { total += 1 }
    if power.pm1aControl != nil { total += 1 }
    if power.pm1bControl != nil { total += 1 }
  }
  if case .success(let events) = fixedAcpiPowerEvents(tree) {
    if events.powerButtonFixedHardware { total += 1 }
    if events.sleepButtonFixedHardware { total += 1 }
    if events.rtcWakeFixedStatus { total += 1 }
    if events.pm1aEvent != nil { total += 1 }
    if events.pm1bEvent != nil { total += 1 }
    if events.generalPurposeEvents.gpe0 != nil { total += 1 }
    if events.generalPurposeEvents.gpe1 != nil { total += 1 }
    total += Int(events.generalPurposeEvents.gpe1Base & 1)
  }
  if case .success(let levels) = fixedAcpiSmartBatteryLevels(tree) {
    total += Int(levels.warningEnergyMilliwattHours & 1)
    total += Int(levels.lowEnergyMilliwattHours & 1)
    total += Int(levels.criticalEnergyMilliwattHours & 1)
  }
  return total
}

// Instantiates the clock and power-domain link decoders and their dependency
// projection in the same non-allocating Embedded profile.
public func firmwarePowerLinkProfile(
  _ blob: UnsafeRawPointer, _ length: Int,
  _ providers: UnsafeMutablePointer<DeviceTreeFirmwareProvider>, _ providerCount: Int,
  _ references: UnsafeMutablePointer<DeviceTreeFirmwareReference>, _ referenceCount: Int,
  _ dependencies: UnsafeMutablePointer<DeviceTreeFirmwareLinkDependency>,
  _ scratch: UnsafeMutablePointer<DeviceTreeFirmwareLinkScanFrame>, _ depthCount: Int,
  _ referenceScratch: UnsafeMutablePointer<DeviceTreeFirmwareReference>,
  _ regulatorScratch: UnsafeMutablePointer<DeviceTreeRegulatorScanFrame>,
  _ constraints: UnsafeMutablePointer<DeviceTreeRegulatorConstraints>, _ constraintCount: Int,
  _ constraintScratch: UnsafeMutablePointer<DeviceTreeRegulatorConstraintScanFrame>,
  _ assignedRows: UnsafeMutablePointer<DeviceTreeAssignedClock>, _ assignedCount: Int,
  _ assignedScratch: UnsafeMutablePointer<DeviceTreeAssignedClockScanFrame>,
  _ basicClockRows: UnsafeMutablePointer<DeviceTreeBasicClock>, _ basicClockCount: Int,
  _ basicClockScratch: UnsafeMutablePointer<DeviceTreeBasicClockScanFrame>,
  _ basicClockRates: UnsafeMutablePointer<DeviceTreeBasicClockRateResolution>,
  _ basicClockOrder: UnsafeMutablePointer<Int>,
  _ basicClockChain: UnsafeMutablePointer<Int>,
  _ basicClockState: UnsafeMutablePointer<UInt8>,
  _ gpioClockRows: UnsafeMutablePointer<DeviceTreeGPIOControlledClock>,
  _ gpioClockCount: Int,
  _ gpioControllerProviders: UnsafeMutablePointer<DeviceTreeFirmwareProvider>,
  _ gpioProviderCount: Int,
  _ gpioClockScratch: UnsafeMutablePointer<DeviceTreeGPIOControlledClockScanFrame>,
  _ performanceTables: UnsafeMutablePointer<DeviceTreeOperatingPointTableIdentity>,
  _ performanceTableCount: Int,
  _ performanceReferences: UnsafeMutablePointer<DeviceTreePowerDomainPerformanceReference>,
  _ performanceReferenceCount: Int,
  _ performanceChildIDs: UnsafeMutablePointer<DeviceTreePowerDomainChildID>,
  _ performanceChildIDCount: Int,
  _ performanceScratch: UnsafeMutablePointer<DeviceTreePowerDomainPerformanceScanFrame>
) -> Int {
  let tree = PinnedTree(bytes: UnsafeRawBufferPointer(start: blob, count: length))
  let providerBuffer = UnsafeMutableBufferPointer(start: providers, count: providerCount)
  let referenceBuffer = UnsafeMutableBufferPointer(start: references, count: referenceCount)
  let scratchBuffer = UnsafeMutableBufferPointer(start: scratch, count: depthCount)
  var total = 0
  for clocks in [false, true] as InlineArray<2, _> {
    let read = clocks
      ? deviceTreeClocks(
        tree, providers: providerBuffer, references: referenceBuffer,
        scratchNodes: scratchBuffer)
      : deviceTreePowerDomains(
        tree, providers: providerBuffer, references: referenceBuffer,
        scratchNodes: scratchBuffer)
    if case .success(let tables) = read {
      total += tables.providerCount + tables.referenceCount
      total += deviceTreeFirmwareLinkDependencies(
        references: UnsafeBufferPointer(start: references, count: tables.referenceCount),
        providers: UnsafeBufferPointer(start: providers, count: tables.providerCount),
        into: UnsafeMutableBufferPointer(start: dependencies, count: referenceCount)) ?? 0
      if !clocks,
        case .success(let performance) = deviceTreePowerDomainPerformance(
          tree,
          powerDomainReferences: UnsafeBufferPointer(
            start: references, count: tables.referenceCount),
          tables: UnsafeMutableBufferPointer(
            start: performanceTables, count: performanceTableCount),
          references: UnsafeMutableBufferPointer(
            start: performanceReferences, count: performanceReferenceCount),
          childIDs: UnsafeMutableBufferPointer(
            start: performanceChildIDs, count: performanceChildIDCount),
          scratchNodes: UnsafeMutableBufferPointer(
            start: performanceScratch, count: depthCount))
      {
        total += performance.tableCount + performance.referenceCount + performance.childIDCount
      }
      if clocks,
        case .success(let assigned) = deviceTreeAssignedClocks(
          tree,
          providers: UnsafeBufferPointer(start: providers, count: tables.providerCount),
          into: UnsafeMutableBufferPointer(start: assignedRows, count: assignedCount),
          scratchNodes: UnsafeMutableBufferPointer(start: assignedScratch, count: depthCount))
      {
        total += assigned
      }
      if clocks,
        case .success(let basicCount) = deviceTreeBasicClocks(
          tree,
          providers: UnsafeBufferPointer(start: providers, count: tables.providerCount),
          into: UnsafeMutableBufferPointer(start: basicClockRows, count: basicClockCount),
          scratchNodes: UnsafeMutableBufferPointer(start: basicClockScratch, count: depthCount))
      {
        total += basicCount
        if basicCount != 0 {
          total += Int(basicClockRows[0].factorRateHz(parentHz: 1_000_000) ?? 0)
        }
        if case .success(let resolved) = deviceTreeResolveBasicClockRates(
          rows: UnsafeBufferPointer(start: basicClockRows, count: basicCount),
          into: UnsafeMutableBufferPointer(start: basicClockRates, count: basicClockCount),
          handleOrder: UnsafeMutableBufferPointer(start: basicClockOrder, count: basicClockCount),
          chain: UnsafeMutableBufferPointer(start: basicClockChain, count: basicClockCount),
          state: UnsafeMutableBufferPointer(start: basicClockState, count: basicClockCount))
        {
          total += resolved
        }
      }
      if clocks,
        case .success(let gpioClocks) = deviceTreeGPIOControlledClocks(
        tree,
        clockProviders: UnsafeBufferPointer(start: providers, count: tables.providerCount),
        into: UnsafeMutableBufferPointer(start: gpioClockRows, count: gpioClockCount),
        gpioProviders: UnsafeMutableBufferPointer(
          start: gpioControllerProviders, count: gpioProviderCount),
        scratchNodes: UnsafeMutableBufferPointer(start: gpioClockScratch, count: depthCount))
      {
        total += gpioClocks.clockCount + gpioClocks.gpioProviderCount
      }
    }
  }
  if case .success(let tables) = deviceTreeInterconnects(
    tree, providers: providerBuffer, references: referenceBuffer,
    scratchNodes: scratchBuffer)
  {
    total += tables.providerCount + tables.referenceCount
    total += deviceTreeFirmwareLinkDependencies(
      references: UnsafeBufferPointer(start: references, count: tables.referenceCount),
      providers: UnsafeBufferPointer(start: providers, count: tables.providerCount),
      into: UnsafeMutableBufferPointer(start: dependencies, count: referenceCount)) ?? 0
  }
  if case .success(let tables) = deviceTreeRegulators(
    tree, providers: providerBuffer, references: referenceBuffer,
    scratchReferences: UnsafeMutableBufferPointer(start: referenceScratch, count: referenceCount),
    scratchNodes: UnsafeMutableBufferPointer(start: regulatorScratch, count: depthCount))
  {
    total += tables.providerCount + tables.referenceCount
    total += deviceTreeFirmwareLinkDependencies(
      references: UnsafeBufferPointer(start: references, count: tables.referenceCount),
      providers: UnsafeBufferPointer(start: providers, count: tables.providerCount),
      into: UnsafeMutableBufferPointer(start: dependencies, count: referenceCount)) ?? 0
  }
  if case .success(let count) = deviceTreeRegulatorConstraints(
    tree,
    into: UnsafeMutableBufferPointer(start: constraints, count: constraintCount),
    scratchNodes: UnsafeMutableBufferPointer(start: constraintScratch, count: depthCount))
  {
    total += count
  }
  return total
}

// Instantiates the regulator suspend-state and coupling graph decoders. Their
// caller-pinned scratch is deliberately part of the profile signature so the
// Embedded object check covers the exact allocation-free scan, sort, graph
// validation and atomic copy paths rather than only typechecking the public
// declarations.
public func firmwareRegulatorStateAndCouplingProfile(
  _ blob: UnsafeRawPointer, _ length: Int,
  _ states: UnsafeMutablePointer<DeviceTreeRegulatorSuspendState>, _ stateCount: Int,
  _ stateDepth: UnsafeMutablePointer<DeviceTreeRegulatorSuspendScanFrame>,
  _ couplings: UnsafeMutablePointer<DeviceTreeRegulatorCoupling>, _ couplingCount: Int,
  _ couplingScratch: UnsafeMutablePointer<DeviceTreeRegulatorCoupling>,
  _ couplingNodes: UnsafeMutablePointer<DeviceTreeRegulatorCouplingNode>,
  _ couplingDepth: UnsafeMutablePointer<DeviceTreeRegulatorCouplingScanFrame>,
  _ depthCount: Int
) -> Int {
  let tree = PinnedTree(bytes: UnsafeRawBufferPointer(start: blob, count: length))
  var total = 0
  if case .success(let count) = deviceTreeRegulatorSuspendStates(
    tree,
    into: UnsafeMutableBufferPointer(start: states, count: stateCount),
    scratchNodes: UnsafeMutableBufferPointer(start: stateDepth, count: depthCount))
  {
    total += count
  }
  if case .success(let count) = deviceTreeRegulatorCouplings(
    tree,
    into: UnsafeMutableBufferPointer(start: couplings, count: couplingCount),
    scratchCouplings: UnsafeMutableBufferPointer(start: couplingScratch, count: couplingCount),
    scratchNodes: UnsafeMutableBufferPointer(start: couplingNodes, count: couplingCount),
    scratchDepth: UnsafeMutableBufferPointer(start: couplingDepth, count: depthCount))
  {
    total += count
  }
  return total
}

// Instantiates the wake-source capability decoder in the same object check.
// Its two immutable-tree passes, exact status/phandle handling and atomic
// fixed-output copy are cold boot work and must stay allocation-free below
// the firmware interpretation layer.
public func firmwareWakeSourceProfile(
  _ blob: UnsafeRawPointer, _ length: Int,
  _ sources: UnsafeMutablePointer<DeviceTreeWakeSource>, _ sourceCount: Int,
  _ depth: UnsafeMutablePointer<DeviceTreeWakeSourceScanFrame>, _ depthCount: Int
) -> Int {
  let tree = PinnedTree(bytes: UnsafeRawBufferPointer(start: blob, count: length))
  if case .success(let count) = deviceTreeWakeSources(
    tree,
    into: UnsafeMutableBufferPointer(start: sources, count: sourceCount),
    scratchNodes: UnsafeMutableBufferPointer(start: depth, count: depthCount))
  {
    return count
  }
  return 0
}

// Instantiates the thermal cooling topology decoder in the same object check.
// The profile signature carries every output table and depth scratch so the
// Embedded build proves the complete provider sort, trip sort, forward-reference
// validation and fixed map/reference write paths without heap storage.
public func firmwareThermalCoolingProfile(
  _ blob: UnsafeRawPointer, _ length: Int,
  _ providers: UnsafeMutablePointer<DeviceTreeThermalCoolingProvider>, _ providerCount: Int,
  _ trips: UnsafeMutablePointer<DeviceTreeThermalCoolingTrip>, _ tripCount: Int,
  _ maps: UnsafeMutablePointer<DeviceTreeThermalCoolingMap>, _ mapCount: Int,
  _ references: UnsafeMutablePointer<DeviceTreeThermalCoolingReference>, _ referenceCount: Int,
  _ depth: UnsafeMutablePointer<DeviceTreeThermalCoolingScanFrame>, _ depthCount: Int
) -> Int {
  let tree = PinnedTree(bytes: UnsafeRawBufferPointer(start: blob, count: length))
  if case .success(let tables) = deviceTreeThermalCooling(
    tree,
    providers: UnsafeMutableBufferPointer(start: providers, count: providerCount),
    trips: UnsafeMutableBufferPointer(start: trips, count: tripCount),
    maps: UnsafeMutableBufferPointer(start: maps, count: mapCount),
    references: UnsafeMutableBufferPointer(start: references, count: referenceCount),
    scratchNodes: UnsafeMutableBufferPointer(start: depth, count: depthCount))
  {
    return tables.providerCount + tables.tripCount + tables.mapCount + tables.referenceCount
  }
  return 0
}

// Instantiates the operating-point dependency reader, including its exact
// immutable frequency, electrical and interconnect-bandwidth row access, in
// the object check. The caller pins point rows, output edges, validation scratch and
// node-depth storage so Embedded compilation covers the complete no-allocation
// scan, binary-search target resolution and atomic publication path.
public func firmwareOperatingPointDependencyProfile(
  _ blob: UnsafeRawPointer, _ length: Int,
  _ points: UnsafeMutablePointer<DeviceTreeOperatingPointNode>, _ pointCount: Int,
  _ dependencies: UnsafeMutablePointer<DeviceTreeOperatingPointDependency>, _ dependencyCount: Int,
  _ dependencyScratch: UnsafeMutablePointer<DeviceTreeOperatingPointDependency>,
  _ depth: UnsafeMutablePointer<DeviceTreeOperatingPointScanFrame>, _ depthCount: Int,
  _ namedElectricals: UnsafeMutablePointer<DeviceTreeOperatingPointNamedElectrical>,
  _ namedElectricalCount: Int
) -> Int {
  let tree = PinnedTree(bytes: UnsafeRawBufferPointer(start: blob, count: length))
  if case .success(let tables) = deviceTreeOperatingPointDependencies(
    tree,
    points: UnsafeMutableBufferPointer(start: points, count: pointCount),
    dependencies: UnsafeMutableBufferPointer(start: dependencies, count: dependencyCount),
    scratchDependencies: UnsafeMutableBufferPointer(start: dependencyScratch, count: dependencyCount),
    scratchNodes: UnsafeMutableBufferPointer(start: depth, count: depthCount),
    namedElectricals: UnsafeMutableBufferPointer(
      start: namedElectricals, count: namedElectricalCount))
  {
    var total = tables.pointCount + tables.dependencyCount + tables.namedElectricalCount
    if tables.pointCount != 0,
      let evidence = points[0].electricalEvidence(
        tree,
        namedElectricals: UnsafeBufferPointer(
          start: namedElectricals, count: tables.namedElectricalCount),
        kind: .current, variantName: "performance")
    {
      total += Int(evidence.cell(tree, at: 0) ?? 0)
    }
    if tables.pointCount != 0 {
      total += Int(points[0].peakBandwidthKBps(tree, at: 0) ?? 0)
      total += Int(points[0].averageBandwidthKBps(tree, at: 0) ?? 0)
      total += Int(points[0].voltageCell(tree, at: 0) ?? 0)
      total += Int(points[0].currentMicroamps(tree, supply: 0, supplyCount: 1) ?? 0)
      total += Int(points[0].powerMicrowatts(tree, supply: 0, supplyCount: 1) ?? 0)
      if let voltage = points[0].voltage(tree, supply: 0, supplyCount: 1) {
        total += Int(voltage.target)
      }
      total += Int(points[0].transitionLatencyNS)
      if points[0].turbo { total += 1 }
      if points[0].suspend { total += 1 }
      if points[0].tableShared { total += 1 }
    }
    return total
  }
  return 0
}

// Instantiates the syscon and GPIO terminal-power decoders and their pulse
// row accessors in the object check. The same provider and depth scratch is
// deliberately reused between reads because the boot decoder owns one pinned
// scratch surface at a time; every table remains caller supplied.
public func firmwareSystemPowerProfile(
  _ blob: UnsafeRawPointer, _ length: Int,
  _ sysconMethods: UnsafeMutablePointer<DeviceTreeSystemPowerMethod>, _ sysconCount: Int,
  _ powerOffMethods: UnsafeMutablePointer<DeviceTreeGPIOPowerOffMethod>, _ powerOffCount: Int,
  _ powerOffChain: UnsafeMutablePointer<DeviceTreePowerOffChainEntry>, _ powerOffChainCount: Int,
  _ restartMethods: UnsafeMutablePointer<DeviceTreeGPIORestartMethod>, _ restartCount: Int,
  _ restartChain: UnsafeMutablePointer<DeviceTreeRestartChainEntry>, _ restartChainCount: Int,
  _ providers: UnsafeMutablePointer<DeviceTreeFirmwareProvider>, _ providerCount: Int,
  _ depth: UnsafeMutablePointer<DeviceTreeSystemPowerScanFrame>, _ depthCount: Int
) -> Int {
  let tree = PinnedTree(bytes: UnsafeRawBufferPointer(start: blob, count: length))
  let providerBuffer = UnsafeMutableBufferPointer(start: providers, count: providerCount)
  let depthBuffer = UnsafeMutableBufferPointer(start: depth, count: depthCount)
  var total = 0
  var decodedSysconCount = 0
  var decodedPowerOffCount = 0
  var decodedRestartCount = 0
  if case .success(let tables) = deviceTreeSystemPowerMethods(
    tree,
    into: UnsafeMutableBufferPointer(start: sysconMethods, count: sysconCount),
    providers: providerBuffer, scratchNodes: depthBuffer)
  {
    decodedSysconCount = tables.methodCount
    total += tables.providerCount + tables.methodCount
  }
  if case .success(let tables) = deviceTreeGPIOPowerOffMethods(
    tree,
    into: UnsafeMutableBufferPointer(start: powerOffMethods, count: powerOffCount),
    providers: providerBuffer, scratchNodes: depthBuffer)
  {
    decodedPowerOffCount = tables.methodCount
    total += tables.providerCount + tables.methodCount
    if tables.methodCount != 0 {
      total += Int(powerOffMethods[0].timing.timeoutMilliseconds)
    }
  }
  if case .success(let tables) = deviceTreeGPIORestartMethods(
    tree,
    into: UnsafeMutableBufferPointer(start: restartMethods, count: restartCount),
    providers: providerBuffer, scratchNodes: depthBuffer)
  {
    decodedRestartCount = tables.methodCount
    total += tables.providerCount + tables.methodCount
    if tables.methodCount != 0 {
      total += Int(restartMethods[0].timing.waitDelayMilliseconds)
      var pulse = restartMethods[0].pulse()
      total += (pulse.begin(at: 0).timedOut ? 1 : 0)
    }
  }
  if let chainCount = deviceTreePowerOffChain(
    sysconMethods: UnsafeBufferPointer(start: sysconMethods, count: decodedSysconCount),
    gpioMethods: UnsafeBufferPointer(start: powerOffMethods, count: decodedPowerOffCount),
    into: UnsafeMutableBufferPointer(start: powerOffChain, count: powerOffChainCount))
  {
    total += chainCount
  }
  if let chainCount = deviceTreeRestartChain(
    sysconMethods: UnsafeBufferPointer(start: sysconMethods, count: decodedSysconCount),
    gpioMethods: UnsafeBufferPointer(start: restartMethods, count: decodedRestartCount),
    into: UnsafeMutableBufferPointer(start: restartChain, count: restartChainCount))
  {
    total += chainCount
  }
  return total
}

private struct FirmwarePCCMemoryProfile: PCCSharedMemoryAccess {
  let bytes: UnsafeMutableRawPointer

  func loadPCCByte(at offset: UInt64) -> UInt8 {
    bytes.advanced(by: Int(offset)).load(as: UInt8.self)
  }

  func storePCCByte(at offset: UInt64, value: UInt8) {
    bytes.advanced(by: Int(offset)).storeBytes(of: value, as: UInt8.self)
  }

  func interlockedLoadPCCStatus(at offset: UInt64) -> UInt16 {
    UInt16(loadPCCByte(at: offset)) | UInt16(loadPCCByte(at: offset + 1)) << 8
  }

  func interlockedUpdatePCCStatus(at offset: UInt64, clearBits: UInt16, setBits: UInt16) {
    let new = interlockedLoadPCCStatus(at: offset) & ~clearBits | setBits
    storePCCByte(at: offset, value: UInt8(truncatingIfNeeded: new))
    storePCCByte(at: offset + 1, value: UInt8(truncatingIfNeeded: new >> 8))
  }

  func pccOrderingBarrier() {}
}

private struct FirmwarePCCRegistersProfile: PCCRegisterAccess {
  let word: UnsafeMutablePointer<UInt64>

  func readPCCRegister(_ register: FixedAcpiGenericAddress, accessBytes: Int) -> UInt64? {
    word.pointee
  }

  func writePCCRegister(
    _ register: FixedAcpiGenericAddress, accessBytes: Int, value: UInt64
  ) -> Bool {
    word.pointee = value
    return true
  }
}

// Instantiates the fixed ACPI communications-channel decoder and CPPC client
// in the same non-allocating Embedded profile.
public func firmwarePCCProfile(
  _ blob: UnsafeRawPointer, _ length: Int,
  _ subspaces: UnsafeMutablePointer<FixedAcpiPCCSubspace>, _ subspaceCount: Int,
  _ sharedMemory: UnsafeMutableRawPointer, _ registerWord: UnsafeMutablePointer<UInt64>
) -> Int {
  let tree = PinnedTree(bytes: UnsafeRawBufferPointer(start: blob, count: length))
  var total = 0
  if case .success(let evidence) = fixedAcpiPCCSubspaces(
    tree, into: UnsafeMutableBufferPointer(start: subspaces, count: subspaceCount))
  {
    total += evidence.count
    if evidence.platformInterruptCapable { total += 1 }
    if subspaceCount != 0 {
      total += Int(subspaces[0].type)
      total += Int(subspaces[0].doorbellRegister.bitWidth)
      total += Int(subspaces[0].minimumTurnaroundTime)
      let memory = FirmwarePCCMemoryProfile(bytes: sharedMemory)
      let registers = FirmwarePCCRegistersProfile(word: registerWord)
      if let channel = PCCChannel(
        subspace: subspaces[0], subspaceID: 0,
        platformInterruptCapable: evidence.platformInterruptCapable,
        memory: memory, registers: registers),
        var client = PCCCPPCClient(channel: channel)
      {
        let register = PerformanceRegister(
          space: PerformanceRegister.platformChannel, bitWidth: 8, bitOffset: 0,
          accessSize: 0, address: 0)
        if client.stageWrite(register: register, value: 1) == .staged { total += 1 }
        if case .started = client.submitWrite(
          notifyOnCompletion: false, periodic: false, nowMicroseconds: 0)
        {
          total += 1
        }
        if case .complete = client.pollCommand(nowMicroseconds: 1) { total += 1 }
        if client.readRegister(register) != nil { total += 1 }
      }
    }
  }
  return total
}

// Instantiates the power-supply decoder in the same non-allocating Embedded
// profile.
public func firmwarePowerSupplyProfile(
  _ blob: UnsafeRawPointer, _ length: Int,
  _ batteries: UnsafeMutablePointer<DeviceTreeBattery>, _ batteryCount: Int,
  _ ocvTables: UnsafeMutablePointer<DeviceTreeBatteryOcvTable>, _ ocvTableCount: Int,
  _ voltageDropTables: UnsafeMutablePointer<DeviceTreeBatteryVoltageDropTable>,
  _ voltageDropTableCount: Int,
  _ monitors: UnsafeMutablePointer<DeviceTreeMonitoredBattery>, _ monitorCount: Int,
  _ links: UnsafeMutablePointer<DeviceTreePowerSupplyLink>, _ linkCount: Int,
  _ scratch: UnsafeMutablePointer<DeviceTreePowerSupplyScanFrame>, _ depthCount: Int,
  _ handles: UnsafeMutablePointer<DeviceTreePowerSupplyHandleRow>, _ handleCount: Int
) -> Int {
  let tree = PinnedTree(bytes: UnsafeRawBufferPointer(start: blob, count: length))
  var total = 0
  if case .success(let tables) = deviceTreePowerSupplies(
    tree,
    batteries: UnsafeMutableBufferPointer(start: batteries, count: batteryCount),
    ocvTables: UnsafeMutableBufferPointer(start: ocvTables, count: ocvTableCount),
    voltageDropTables: UnsafeMutableBufferPointer(
      start: voltageDropTables, count: voltageDropTableCount),
    monitors: UnsafeMutableBufferPointer(start: monitors, count: monitorCount),
    links: UnsafeMutableBufferPointer(start: links, count: linkCount),
    scratchNodes: UnsafeMutableBufferPointer(start: scratch, count: depthCount),
    scratchHandles: UnsafeMutableBufferPointer(start: handles, count: handleCount))
  {
    total += tables.batteryCount + tables.ocvTableCount + tables.voltageDropTableCount
      + tables.monitorCount + tables.linkCount
    if tables.batteryCount != 0 {
      total += Int(batteries[0].voltageMinimumMicrovolt ?? 0)
      total += Int(batteries[0].voltageMaximumMicrovolt ?? 0)
      total += Int(batteries[0].energyFullDesignMicrowattHours ?? 0)
      total += Int(batteries[0].chargeFullDesignMicroampHours ?? 0)
      total += Int(batteries[0].prechargeCurrentMicroamp ?? 0)
      total += Int(batteries[0].chargeTerminationCurrentMicroamp ?? 0)
      total += Int(batteries[0].constantChargeCurrentMaximumMicroamp ?? 0)
      total += Int(batteries[0].constantChargeVoltageMaximumMicrovolt ?? 0)
      total += Int(batteries[0].factoryInternalResistanceMicroohms ?? 0)
      total += Int(batteries[0].overVoltageThresholdMicrovolt ?? 0)
      total += Int(batteries[0].rechargeVoltageMicrovolt ?? 0)
      total += Int(batteries[0].trickleChargeCurrentMicroamp ?? 0)
      total += Int(batteries[0].trickleChargeUpperLimitMicrovolt ?? 0)
      total += Int(batteries[0].prechargeUpperLimitMicrovolt ?? 0)
      total += Int(batteries[0].voltageDropThresholdMicrovolt ?? 0)
      total += Int(batteries[0].voltageDropSocBasisPoints(tree, at: 0) ?? 0)
      total += Int(batteries[0].voltageDropTemperatureMillicelsius(tree, at: 0) ?? 0)
      total += batteries[0].chemistry == .lithiumIonIronPhosphate ? 1 : 0
      total += Int(batteries[0].operatingRangeCelsius?.minimumCelsius ?? 0)
      total += Int(batteries[0].ambientRangeCelsius?.maximumCelsius ?? 0)
      total += Int(batteries[0].alertRangeCelsius?.maximumCelsius ?? 0)
      if let resistance = batteries[0].resistanceTemperaturePair(tree, at: 0) {
        total += Int(resistance.celsius & 1) + Int(resistance.resistancePercent & 1)
      }
      total += Int(batteries[0].resistancePercent(atCelsius: 5, in: tree) ?? 0)
      total += Int(batteries[0].ocvCapacityCelsius(tree, at: 0) ?? 0)
      total += batteries[0].nodeIsNamed("battery", in: tree) ? 1 : 0
    }
    if tables.ocvTableCount != 0 {
      total += Int(ocvTables[0].index)
      if let pair = ocvTables[0].pair(tree, at: 0) {
        total += Int(pair.microvolt & 1) + Int(pair.capacityPercent & 1)
      }
      total += Int(ocvTables[0].capacityPercent(forOpenCircuitMicrovolt: 3_975_000, in: tree) ?? 0)
      if tables.batteryCount != 0 {
        let rows = UnsafeBufferPointer(start: ocvTables, count: tables.ocvTableCount)
        total += Int(
          batteries[0].capacityPercent(
            atOpenCircuitMicrovolt: 3_975_000, celsius: 0, tables: rows, in: tree) ?? 0)
      }
    }
    if tables.voltageDropTableCount != 0 {
      total += Int(voltageDropTables[0].index)
      total += Int(voltageDropTables[0].entry(tree, at: 0) ?? 0)
      if tables.batteryCount != 0 {
        let rows = UnsafeBufferPointer(start: voltageDropTables, count: tables.voltageDropTableCount)
        total += Int(
          batteries[0].voltageDropTable(atTableIndex: 0, tables: rows, in: tree)?.entry(tree, at: 0)
            ?? 0)
      }
    }
    if tables.monitorCount != 0 {
      total += Int(monitors[0].batteryHandle & 1)
      total += monitors[0].consumerIsNamed("charger@0", in: tree) ? 1 : 0
    }
    if tables.linkCount != 0 {
      total += Int(links[0].supplierHandle & 1)
      total += links[0].supplierIsNamed("adapter@0", in: tree) ? 1 : 0
    }
  }
  return total
}
