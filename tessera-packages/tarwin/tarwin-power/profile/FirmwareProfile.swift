// Instantiates the devicetree decoders over a concrete blob so that
// `check-firmware-profile.sh` holds their specialized code, not only their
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
  _ cpuPoints: UnsafeMutablePointer<DeviceTreeCPUOperatingPoints>,
  _ energyPoints: UnsafeMutablePointer<CPUEnergyPoint>, _ energyCount: Int,
  _ energyRanges: UnsafeMutablePointer<CPUEnergyRange>,
  _ schedulerStates: UnsafeMutablePointer<CPUFirmwarePowerState>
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
    energyRanges: UnsafeMutableBufferPointer(start: energyRanges, count: cpus))
  {
    total += read.pointCount
    total +=
      deviceTreeSchedulerPowerStates(
        UnsafeBufferPointer(start: energyPoints, count: read.energyPointCount),
        into: UnsafeMutableBufferPointer(start: schedulerStates, count: energyCount)) ?? 0
    if cpuPoints[0].firmwareCapacity != nil { total += 1 }
  }
  if case .success(let form) = deviceTreeMachineForm(tree), form.isHandheld { total += 1 }
  if case .success(let form) = fixedAcpiMachineForm(tree), form.isMobile { total += 1 }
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
  _ assignedScratch: UnsafeMutablePointer<DeviceTreeAssignedClockScanFrame>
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
      if clocks,
        case .success(let assigned) = deviceTreeAssignedClocks(
          tree,
          providers: UnsafeBufferPointer(start: providers, count: tables.providerCount),
          into: UnsafeMutableBufferPointer(start: assignedRows, count: assignedCount),
          scratchNodes: UnsafeMutableBufferPointer(start: assignedScratch, count: depthCount))
      {
        total += assigned
      }
    }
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
