import TarwinPower

/// How much of the caller's frequency-actuator storage
/// `deviceTreeFrequencyClusters` filled.
public struct DeviceTreeFrequencyClusterTables: Equatable, Sendable {
  /// Initialized leading elements of `clusters`.
  public let clusterCount: Int
  /// Initialized leading elements of `controlPoints`.
  public let controlPointCount: Int

  public init(clusterCount: Int, controlPointCount: Int) {
    self.clusterCount = clusterCount
    self.controlPointCount = controlPointCount
  }
}

/// Form the frequency clusters and control-point table of a devicetree
/// machine from the operating-point read `deviceTreeOperatingPoints` made.
///
/// A table carrying `opp-shared` is one clock domain: every CPU naming it
/// joins one cluster. The binding says the CPUs switch together, not whether
/// the control interface is shared, so every member conservatively writes its
/// request. CPUs naming a table without `opp-shared` have independent clocks,
/// so each forms a one-CPU cluster even when they share the table's unchanged
/// control-point slice. A CPU naming no table is `UInt32.max` in
/// `cpuClusters`, as is a CPU whose table cannot be requested through firmware
/// performance levels because at least one of its points states no `opp-level`.
/// No control value is invented for such a table.
///
/// `clusters` needs room for one cluster per CPU and `cpuClusters` for every
/// CPU. `controlPoints` needs room for the points of the used tables that
/// have complete levels; the whole operating-point count is the upper bound
/// for the disjoint tables `deviceTreeOperatingPoints` returns because those
/// tables are copied once, never once per CPU. `tableClusters` and
/// `tableControlStarts` are caller-pinned initialized scratch with one element
/// per operating table; their contents are clobbered. Outputs are written only
/// after every input has been validated. Nil means a CPU names a table outside
/// `tables`, a CPU's point range is not exactly its table's, a table's points
/// are empty or outside `operatingPoints`, the frequencies are not strictly
/// ascending from a nonzero frequency, or an output or scratch buffer is too
/// small. On nil nothing is written to the outputs.
public func deviceTreeFrequencyClusters(
  tables: UnsafeBufferPointer<DeviceTreeOperatingTable>,
  cpus: UnsafeBufferPointer<DeviceTreeCPUOperatingPoints>,
  operatingPoints: UnsafeBufferPointer<DeviceTreeOperatingPoint>,
  into clusters: UnsafeMutableBufferPointer<FrequencyClusterDescription>,
  cpuClusters: UnsafeMutableBufferPointer<UInt32>,
  controlPoints: UnsafeMutableBufferPointer<FrequencyControlPoint>,
  scratchClusters tableClusters: UnsafeMutableBufferPointer<Int>,
  scratchControlStarts tableControlStarts: UnsafeMutableBufferPointer<Int>
) -> DeviceTreeFrequencyClusterTables? {
  guard !cpus.isEmpty, cpus.count < Int(UInt32.max), clusters.count >= cpus.count,
    cpuClusters.count >= cpus.count, tableClusters.count >= tables.count,
    tableControlStarts.count >= tables.count
  else { return nil }

  // First pass: validate the machine and count only the control points of
  // tables that can be driven through firmware performance levels. Scratch
  // values in this pass are -1 unseen, -2 usable and -3 undriven.
  for table in tables.indices {
    tableClusters[table] = -1
    tableControlStarts[table] = -1
  }
  var requiredControlPoints = 0
  for entry in cpus {
    guard entry.table >= -1, entry.table < tables.count else { return nil }
    guard entry.table >= 0 else { continue }
    let tableIndex = entry.table
    let table = tables[tableIndex]
    guard table.count > 0, table.start >= 0, table.start <= operatingPoints.count,
      table.count <= operatingPoints.count - table.start,
      entry.pointStart == table.start, entry.pointCount == table.count
    else { return nil }
    guard tableControlStarts[tableIndex] == -1 else { continue }

    var previousFrequency: UInt64 = 0
    var completeLevels = true
    for pointIndex in table.start..<table.start + table.count {
      let point = operatingPoints[pointIndex]
      guard point.frequencyHz > previousFrequency else { return nil }
      previousFrequency = point.frequencyHz
      if point.performanceLevel == nil { completeLevels = false }
    }
    tableControlStarts[tableIndex] = completeLevels ? -2 : -3
    if completeLevels {
      let (required, overflow) = requiredControlPoints.addingReportingOverflow(table.count)
      guard !overflow else { return nil }
      requiredControlPoints = required
    }
  }
  guard controlPoints.count >= requiredControlPoints else { return nil }

  // Second pass: compact the usable tables once, form clusters in CPU order
  // and leave undriven CPUs at the actuator's no-cluster word. A nonnegative
  // tableControlStarts value is the copied slice's start; -2 and -3 remain
  // the first-pass usable and undriven values.
  var clusterCount = 0
  var controlPointCount = 0
  for cpu in cpus.indices {
    var cpuCluster = UInt32.max
    let tableIndex = cpus[cpu].table
    if tableIndex >= 0 {
      let table = tables[tableIndex]
      let controlState = tableControlStarts[tableIndex]
      if controlState != -3 {
        let controlStart: Int
        if controlState >= 0 {
          controlStart = controlState
        } else {
          controlStart = controlPointCount
          for pointIndex in table.start..<table.start + table.count {
            let point = operatingPoints[pointIndex]
            // The first pass proved the level is present for every point of
            // a table marked usable; the zero alternative is unreachable.
            let level = point.performanceLevel ?? 0
            controlPoints.initializeElement(
              at: controlPointCount,
              to: FrequencyControlPoint(
                hz: point.frequencyHz, control: UInt64(level),
                transitionNanoseconds: UInt64(point.transitionLatencyNS)))
            controlPointCount += 1
          }
          tableControlStarts[tableIndex] = controlStart
        }

        if table.sharedClock {
          var cluster = tableClusters[tableIndex]
          if cluster < 0 {
            cluster = clusterCount
            clusterCount += 1
            clusters.initializeElement(
              at: cluster,
              to: FrequencyClusterDescription(
                pointStart: controlStart, pointCount: table.count, coordination: .everyCPU))
            tableClusters[tableIndex] = cluster
          }
          cpuCluster = UInt32(cluster)
        } else {
          cpuCluster = UInt32(clusterCount)
          clusters.initializeElement(
            at: clusterCount,
            to: FrequencyClusterDescription(
              pointStart: controlStart, pointCount: table.count, coordination: .everyCPU))
          clusterCount += 1
        }
      }
    }
    cpuClusters.initializeElement(at: cpu, to: cpuCluster)
  }
  return DeviceTreeFrequencyClusterTables(
    clusterCount: clusterCount, controlPointCount: controlPointCount)
}
