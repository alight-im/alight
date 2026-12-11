import KCore
import TarwinBoot
import TarwinPower
import TarwinSched

/// Why a devicetree gave no operating-point tables.
public enum DeviceTreeOperatingPointFailure: UInt8, Equatable, Sendable, Error {
  /// The blob is not a well-formed flattened devicetree, or has no `/cpus`.
  case malformedTree = 1
  /// An operating-point table states a property twice, a value the binding
  /// does not allow, one frequency twice, or two tables carry one handle.
  case malformedTable = 2
  /// A CPU's `operating-points-v2` is not the handle of one table.
  case unknownTable = 3
  /// A CPU the kernel runs has no enabled node, or the nodes are not in the
  /// kernel's CPU order.
  case processors = 4
  /// The caller's storage is too small for the tables, points, CPUs, energy
  /// rows or named-electrical rows.
  case capacity = 5
  /// The energy points do not form a table `CPUEnergyModelSet` accepts.
  case invalidTable = 6
}

/// One enabled node of an `operating-points-v2` table.
public struct DeviceTreeOperatingPoint: Equatable, Sendable {
  /// `opp-hz`, the first clock's rate.
  public var frequencyHz: UInt64 = 0
  /// The target of `opp-microvolt` when the table states one supply; zero
  /// when it states none or several. This legacy summary is retained for the
  /// energy model; `voltageOffset` and `voltageCount` are the exact firmware
  /// evidence for compositions that know how many supplies the device has.
  public var voltageMicrovolts: UInt32 = 0
  /// Absolute byte offset of the first 32-bit `opp-microvolt` cell in the
  /// immutable tree; zero when the point does not state the property.
  public var voltageOffset: UInt64 = 0
  /// Number of 32-bit `opp-microvolt` cells, zero when absent. The flattened
  /// property does not preserve whether firmware intended one target per
  /// supply or target/minimum/maximum triplets, so that grouping is resolved
  /// only when composition supplies the regulator count.
  public var voltageCount: UInt32 = 0
  /// Absolute byte offset of the first 32-bit `opp-microamp` cell in the
  /// immutable tree; zero when the point does not state the property.
  public var currentOffset: UInt64 = 0
  /// Number of 32-bit `opp-microamp` cells, zero when absent. Entries are in
  /// the firmware's supply order and zero remains the binding's explicit
  /// not-required marker rather than a missing value.
  public var currentCount: UInt32 = 0
  /// Absolute byte offset of the first 32-bit `opp-microwatt` cell in the
  /// immutable tree; zero when the point does not state the property.
  public var powerOffset: UInt64 = 0
  /// Number of 32-bit `opp-microwatt` cells, zero when absent. Entries are in
  /// the firmware's supply order and zero remains the binding's explicit
  /// not-required marker rather than a missing value.
  public var powerCount: UInt32 = 0
  /// Start of this point's rows in the decoder's named-electrical table.
  /// Zero when the point has none, in which case the count is also zero.
  public var namedElectricalStart = 0
  /// Number of contiguous named `opp-microvolt-*`, `opp-microamp-*` and
  /// `opp-microwatt-*` property rows belonging to this point.
  public var namedElectricalCount = 0
  /// `opp-microwatt`, summed over the supplies it lists; zero when absent.
  /// The sum is the energy-model input, while `powerOffset` and `powerCount`
  /// preserve the per-supply evidence from which it was computed.
  public var statedMicrowatts: UInt32 = 0
  /// `clock-latency-ns`; zero when absent.
  public var transitionLatencyNS: UInt32 = 0
  /// `turbo-mode`: a point above what the CPU sustains.
  public var turbo = false
  /// `opp-suspend`: the point firmware wants in force across a suspend.
  public var suspend = false
  /// `opp-level`: the performance level that asks firmware-controlled
  /// frequency hardware for this point; nil when the node does not state one.
  public var performanceLevel: UInt32?
  /// Absolute byte offset of the first 32-bit `opp-supported-hw` cell in the
  /// immutable tree; zero when the point does not state the property.
  public var supportedHardwareOffset: UInt64 = 0
  /// Number of 32-bit `opp-supported-hw` cells, zero when absent.
  public var supportedHardwareCount: UInt32 = 0

  public init() {}

  /// Voltage cell `index` of `opp-microvolt`, or nil when out of range.
  public func voltageCell<Tree: ByteSource>(_ tree: Tree, at index: UInt32) -> UInt32? {
    guard index < voltageCount else { return nil }
    return treeCell(tree, at: voltageOffset + UInt64(index) * 4)
  }

  /// The voltage evidence of one supply, once composition has supplied the
  /// number of regulators the property covers.
  ///
  /// When the cell count equals `supplyCount`, each cell is that supply's
  /// target and the programmable bounds are the target itself. When it equals
  /// three times `supplyCount`, each supply has target, minimum and maximum
  /// cells in supply order. Every other shape is ambiguous firmware evidence
  /// and returns nil. A triplet whose target lies outside its bounds, or any
  /// zero selected voltage, also returns nil rather than inventing a safe
  /// regulator request.
  public func voltage<Tree: ByteSource>(
    _ tree: Tree, supply: Int, supplyCount: Int
  ) -> (target: UInt32, minimum: UInt32, maximum: UInt32)? {
    guard supplyCount > 0, supply >= 0, supply < supplyCount else { return nil }
    let cells = Int(voltageCount)
    if cells == supplyCount {
      guard let target = voltageCell(tree, at: UInt32(supply)), target != 0 else { return nil }
      return (target, target, target)
    }
    let (tripleCells, overflow) = supplyCount.multipliedReportingOverflow(by: 3)
    guard !overflow, tripleCells <= Int(UInt32.max), cells == tripleCells else { return nil }
    let base = UInt32(supply * 3)
    guard let target = voltageCell(tree, at: base),
      let minimum = voltageCell(tree, at: base + 1),
      let maximum = voltageCell(tree, at: base + 2),
      target != 0, minimum != 0, maximum != 0,
      minimum <= target, target <= maximum
    else { return nil }
    return (target, minimum, maximum)
  }

  /// Current cell `index` of `opp-microamp`, or nil when out of range.
  public func currentCell<Tree: ByteSource>(_ tree: Tree, at index: UInt32) -> UInt32? {
    guard index < currentCount else { return nil }
    return treeCell(tree, at: currentOffset + UInt64(index) * 4)
  }

  /// The exact `opp-microamp` value of one supply once composition has
  /// supplied the number of regulators the property covers.
  ///
  /// Unlike voltage, zero is meaningful evidence: firmware uses it for a
  /// regulator whose current need not be programmed. Nil means the property
  /// is absent, its cardinality does not match the machine's supplies, or the
  /// supply index is outside that cardinality.
  public func currentMicroamps<Tree: ByteSource>(
    _ tree: Tree, supply: Int, supplyCount: Int
  ) -> UInt32? {
    guard supplyCount > 0, supply >= 0, supply < supplyCount,
      Int(currentCount) == supplyCount
    else { return nil }
    return currentCell(tree, at: UInt32(supply))
  }

  /// Power cell `index` of `opp-microwatt`, or nil when out of range.
  public func powerCell<Tree: ByteSource>(_ tree: Tree, at index: UInt32) -> UInt32? {
    guard index < powerCount else { return nil }
    return treeCell(tree, at: powerOffset + UInt64(index) * 4)
  }

  /// The exact `opp-microwatt` value of one supply once composition has
  /// supplied the number of regulators the property covers.
  ///
  /// Zero is meaningful evidence: firmware uses it for a regulator whose
  /// power need not be reported. Nil means the property is absent, its
  /// cardinality does not match the machine's supplies, or the supply index
  /// is outside that cardinality.
  public func powerMicrowatts<Tree: ByteSource>(
    _ tree: Tree, supply: Int, supplyCount: Int
  ) -> UInt32? {
    guard supplyCount > 0, supply >= 0, supply < supplyCount,
      Int(powerCount) == supplyCount
    else { return nil }
    return powerCell(tree, at: UInt32(supply))
  }

  /// Hardware bitfield entry `index` of `opp-supported-hw`, or nil when out
  /// of range.
  public func supportedHardwareCell<Tree: ByteSource>(_ tree: Tree, at index: UInt32) -> UInt32? {
    guard index < supportedHardwareCount else { return nil }
    return treeCell(tree, at: supportedHardwareOffset + UInt64(index) * 4)
  }

  /// Whether the point supports hardware masks under the platform's
  /// hierarchy.
  ///
  /// `masks` has one bitmask per hierarchy level. `opp-supported-hw` is a
  /// sequence of same-length subgroups; a subgroup matches when its bitwise
  /// AND with the machine mask is nonzero at every level, and the point
  /// matches when any subgroup does. A point without `opp-supported-hw` is
  /// unrestricted and returns true. Nil means the caller supplied no levels,
  /// more than the binding's four hierarchy levels, a hierarchy depth that
  /// does not divide the validated cell count, or a grouping with more than
  /// the binding's 32 subgroups.
  public func supportsHardware<Tree: ByteSource>(
    _ tree: Tree, masks: UnsafeBufferPointer<UInt32>, levels: Int
  ) -> Bool? {
    guard supportedHardwareCount != 0 else { return true }
    return operatingPointSupportsHardware(
      tree, offset: supportedHardwareOffset, cellCount: supportedHardwareCount,
      masks: masks, levels: levels)
  }
}

/// One `operating-points-v2` table while the tree is being read and after:
/// its points are `points[start ..< start + count]`, ascending in frequency.
public struct DeviceTreeOperatingTable: Equatable, Sendable {
  public internal(set) var handle: UInt32 = 0
  public internal(set) var start = 0
  public internal(set) var count = 0
  /// `opp-shared`: the CPUs naming this table change frequency together.
  public internal(set) var sharedClock = false
  // The energy slice last written for this table and the coefficient it was
  // computed with, so CPUs of one cluster share it.
  var energyStart = -1
  var energyCount = 0
  var energyCoefficient: UInt32 = 0
  // Whether some point's power has to be computed from a coefficient.
  var usesCoefficient = false

  public init() {}
}

/// What one kernel CPU's node says about its frequencies.
public struct DeviceTreeCPUOperatingPoints: Equatable, Sendable {
  /// Index of the CPU's table in `tables`, or -1 when its node names none.
  public var table = -1
  /// The CPU's points: `points[pointStart ..< pointStart + pointCount]`.
  public var pointStart = 0
  public var pointCount = 0
  /// `capacity-dmips-mhz`; zero when absent.
  public var capacityDmipsMHz: UInt32 = 0
  /// `dynamic-power-coefficient` (µW/MHz/V²); zero when absent.
  public var dynamicPowerCoefficient: UInt32 = 0
  /// The highest frequency of the table; zero without a table.
  public var maximumFrequencyHz: UInt64 = 0

  public init() {}

  /// The scheduler's capacity evidence for this CPU (§12.7), when the node
  /// states a capacity and has a table.
  public var firmwareCapacity: CPUFirmwareCapacity? {
    .deviceTreeCapacity(
      capacityDmipsMHz: capacityDmipsMHz, maximumFrequencyHz: maximumFrequencyHz)
  }
}

/// How much of the caller's storage `deviceTreeOperatingPoints` filled.
public struct DeviceTreeOperatingTables: Equatable, Sendable {
  /// Initialized leading elements of `tables`.
  public let tableCount: Int
  /// Initialized leading elements of `points`.
  public let pointCount: Int
  /// Initialized leading elements of `energyPoints`.
  public let energyPointCount: Int
  /// Initialized leading elements of `namedElectricals`.
  public let namedElectricalCount: Int
  /// Initialized leading elements of `cpus` and `energyRanges`.
  public let cpuCount: Int
}

/// Read every CPU's operating points and its energy model from a flattened
/// devicetree (Tarwin §26.5, §12.7): the `operating-points-v2` tables, and
/// each CPU's `operating-points-v2` handle, `dynamic-power-coefficient` and
/// `capacity-dmips-mhz`.
///
/// `hardwareIDs` is the kernel's CPU order, as for `deviceTreeIdleStates`.
/// On success `tables` holds every table that has a handle, ascending in
/// handle, and `points` their points, each table's ascending in frequency; `cpus` says which table each kernel CPU names; and
/// `energyPoints` with `energyRanges` make a valid `CPUEnergyModelSet`. A
/// point's power is its `opp-microwatt`, otherwise the binding's dynamic
/// power `coefficient × V² × f` rounded up; a point with neither has no
/// energy point, so time at its frequency is unmodelled, and a CPU without a
/// table has an empty range. CPUs that name one table share one energy slice
/// while the coefficient that slice was computed with is theirs. A disabled point is no point.
///
/// Named `opp-microvolt-<name>`, `opp-microamp-<name>` and
/// `opp-microwatt-<name>` properties are exact immutable evidence in
/// `namedElectricals`, grouped contiguously by point. Because silently
/// discarding them could make composition program the wrong electrical
/// regime, named firmware evidence with insufficient row storage is a
/// capacity failure rather than an omitted optional. `electricalEvidence`
/// applies the binding's per-point named/unnamed fallback, and
/// `deviceTreeCopyOperatingPointsWithElectricalVariant` is the fixed
/// projection whose effective rows can feed the energy conversion.
///
/// Nothing is allocated; the tree is read twice from start to end.
public func deviceTreeOperatingPoints<Tree: ByteSource>(
  _ tree: Tree, hardwareIDs: UnsafeBufferPointer<UInt64>,
  tables: UnsafeMutableBufferPointer<DeviceTreeOperatingTable>,
  points: UnsafeMutableBufferPointer<DeviceTreeOperatingPoint>,
  cpus: UnsafeMutableBufferPointer<DeviceTreeCPUOperatingPoints>,
  energyPoints: UnsafeMutableBufferPointer<CPUEnergyPoint>,
  energyRanges: UnsafeMutableBufferPointer<CPUEnergyRange>,
  namedElectricals: UnsafeMutableBufferPointer<DeviceTreeOperatingPointNamedElectrical> =
    UnsafeMutableBufferPointer(start: nil, count: 0)
) -> Result<DeviceTreeOperatingTables, DeviceTreeOperatingPointFailure> {
  guard !hardwareIDs.isEmpty, cpus.count >= hardwareIDs.count,
    energyRanges.count >= hardwareIDs.count
  else { return .failure(.capacity) }
  let tableCount: Int
  let pointCount: Int
  let namedCount: Int
  switch readOperatingTables(
    tree, tables: tables, points: points, namedElectricals: namedElectricals)
  {
  case .success(let counts): (tableCount, pointCount, namedCount) = counts
  case .failure(let failure): return .failure(failure)
  }

  var c = openTree(tree)
  var inCPUs = false
  var addressCells: UInt32?
  var isCPU = false
  var cpuEnabled = true
  var hardwareID: UInt64?
  var handle: UInt32?
  var badHandle = false
  var coefficient: UInt32 = 0
  var capacity: UInt32 = 0
  var nextCPU = 0
  var energyCount = 0
  // The table the previous CPU named: neighbours usually name the same one.
  var lastTable = 0
  while !c.ended {
    let item = nextItem(tree, c: &c)
    guard !c.failed else { return .failure(.malformedTree) }
    switch item.token {
    case 1:
      if c.depth == 2 {
        inCPUs = treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "cpus")
      } else if c.depth == 3, inCPUs {
        isCPU = item.nameLength > 4
          && treeBytesEqual(tree, at: item.nameAt, length: 4, "cpu@")
        cpuEnabled = true
        hardwareID = nil
        handle = nil
        badHandle = false
        coefficient = 0
        capacity = 0
      }
    case 3:
      guard inCPUs else { continue }
      func named(_ name: StaticString) -> Bool {
        treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, name)
      }
      if c.depth == 2 {
        if named("#address-cells") {
          guard let cells = treeOneCell(tree, item), cells == 1 || cells == 2 else {
            return .failure(.malformedTree)
          }
          addressCells = cells
        }
      } else if c.depth == 3, isCPU {
        if named("reg") {
          guard let cells = addressCells, item.valueLength == UInt64(cells) * 4 else {
            return .failure(.malformedTree)
          }
          var id = UInt64(treeCell(tree, at: item.valueAt))
          if cells == 2 { id = id << 32 | UInt64(treeCell(tree, at: item.valueAt + 4)) }
          hardwareID = id
        } else if named("status") {
          cpuEnabled = treeStatusIsOkay(tree, item)
        } else if named("operating-points-v2") {
          // Judged when the node ends: a CPU the kernel does not run may
          // say what it likes.
          if let value = treeOneCell(tree, item), handle == nil {
            handle = value
          } else {
            badHandle = true
          }
        } else if named("dynamic-power-coefficient") {
          guard let value = treeOneCell(tree, item), value != 0, coefficient == 0 else {
            return .failure(.malformedTree)
          }
          coefficient = value
        } else if named("capacity-dmips-mhz") {
          guard let value = treeOneCell(tree, item), value != 0, capacity == 0 else {
            return .failure(.malformedTree)
          }
          capacity = value
        }
      }
    case 2:
      if c.depth == 1 { inCPUs = false }
      guard c.depth == 2, inCPUs, isCPU else { continue }
      isCPU = false
      guard cpuEnabled else { continue }
      guard let id = hardwareID else { return .failure(.malformedTree) }
      guard let cpu = kernelIndex(of: id, in: hardwareIDs, from: nextCPU) else { continue }
      guard cpu == nextCPU else { return .failure(.processors) }
      nextCPU += 1

      var entry = DeviceTreeCPUOperatingPoints()
      entry.capacityDmipsMHz = capacity
      entry.dynamicPowerCoefficient = coefficient
      var range = CPUEnergyRange(start: energyCount, count: 0)
      guard !badHandle else { return .failure(.unknownTable) }
      if let handle {
        var index = lastTable
        if index >= tableCount || tables[index].handle != handle {
          var low = 0
          var high = tableCount
          while low < high {
            let middle = low + (high - low) / 2
            if tables[middle].handle < handle { low = middle + 1 } else { high = middle }
          }
          index = low
        }
        guard index < tableCount, tables[index].handle == handle else {
          return .failure(.unknownTable)
        }
        lastTable = index
        entry.table = index
        entry.pointStart = tables[index].start
        entry.pointCount = tables[index].count
        if tables[index].count != 0 {
          entry.maximumFrequencyHz =
            points[tables[index].start + tables[index].count - 1].frequencyHz
        }
        guard
          let slice = energySlice(
            table: &tables[index], coefficient: coefficient, points: points,
            energyPoints: energyPoints, used: &energyCount)
        else { return .failure(.capacity) }
        range = slice
      }
      guard let range else { return .failure(.capacity) }
      cpus.initializeElement(at: cpu, to: entry)
      energyRanges.initializeElement(at: cpu, to: range)
    default: break
    }
  }
  guard nextCPU == hardwareIDs.count else { return .failure(.processors) }
  guard
    CPUEnergyModelSet(
      points: UnsafeBufferPointer(rebasing: energyPoints[0..<energyCount]),
      ranges: UnsafeBufferPointer(rebasing: energyRanges[0..<nextCPU])) != nil
  else { return .failure(.invalidTable) }
  return .success(
    DeviceTreeOperatingTables(
      tableCount: tableCount, pointCount: pointCount, energyPointCount: energyCount,
      namedElectricalCount: namedCount, cpuCount: nextCPU))
}

/// One CPU's energy points as the scheduler's firmware power states (§12.7),
/// in ascending frequency. A state's performance is its frequency in
/// kilohertz, which is what the binding's capacity (`capacity-dmips-mhz`
/// times the maximum frequency) is proportional to. Returns how many leading
/// elements of `states` were initialized, or nil when `states` is too small
/// or a point cannot be a state (a frequency under one kilohertz or above
/// what 32 bits of kilohertz hold); nothing is then written.
public func deviceTreeSchedulerPowerStates(
  _ energy: UnsafeBufferPointer<CPUEnergyPoint>,
  into states: UnsafeMutableBufferPointer<CPUFirmwarePowerState>
) -> Int? {
  guard states.count >= energy.count else { return nil }
  for point in energy {
    let kilohertz = point.frequencyHz / 1_000
    guard kilohertz != 0, kilohertz <= UInt64(UInt32.max) else { return nil }
  }
  for index in energy.indices {
    let point = energy[index]
    guard
      let state = CPUFirmwarePowerState(
        performance: UInt32(point.frequencyHz / 1_000), frequencyHz: point.frequencyHz,
        powerMicrowatts: point.powerMicrowatts)
    else { return nil }
    states.initializeElement(at: index, to: state)
  }
  return energy.count
}

/// The index of the operating point firmware wants in force across suspend,
/// or nil when no point states `opp-suspend`.
///
/// The binding permits several suspend-marked points and selects the one
/// with the highest `opp-hz`. Decoded table slices are already ascending in
/// frequency; comparing rather than taking the last marked point keeps this
/// helper total for a manually formed slice as well. A frequency tie keeps
/// the first marked point, which validated firmware cannot contain.
public func deviceTreeSuspendOperatingPoint(
  _ operating: UnsafeBufferPointer<DeviceTreeOperatingPoint>
) -> Int? {
  var selected: Int?
  for index in operating.indices where operating[index].suspend {
    if let current = selected,
      operating[index].frequencyHz <= operating[current].frequencyHz
    {
      continue
    }
    selected = index
  }
  return selected
}

/// One CPU's operating points as the actuator's control points, using each
/// node's `opp-level` as the value that requests it. The level is the control
/// a firmware performance interface takes; the frequency remains the value the
/// scheduler and thermal policy know. Returns how many leading elements of
/// `points` were initialized, or nil when `points` is too small, the input is
/// not strictly ascending in frequency, or a point states no level. Nothing is
/// written on failure.
public func deviceTreeFrequencyControlPoints(
  _ operating: UnsafeBufferPointer<DeviceTreeOperatingPoint>,
  into points: UnsafeMutableBufferPointer<FrequencyControlPoint>
) -> Int? {
  guard operating.count <= points.count else { return nil }
  var previousFrequency: UInt64 = 0
  for point in operating {
    guard point.frequencyHz > previousFrequency, point.performanceLevel != nil else { return nil }
    previousFrequency = point.frequencyHz
  }
  for index in operating.indices {
    let point = operating[index]
    guard let level = point.performanceLevel else { return nil }
    points.initializeElement(
      at: index,
      to: FrequencyControlPoint(
        hz: point.frequencyHz, control: UInt64(level),
        transitionNanoseconds: UInt64(point.transitionLatencyNS)))
  }
  return operating.count
}

/// Copy the operating points available on one hardware variant into
/// caller-pinned storage, preserving their input order.
///
/// `opp-supported-hw` filtering is machine evidence, not firmware status: the
/// original decoded rows remain the exact table evidence, while this fixed
/// compaction is the slice a composition passes to frequency and energy
/// conversion. A point without the property is unrestricted. Nil means the
/// hierarchy depth is incompatible with a validated property, the masks are
/// too short or the output cannot hold the supported points; nothing is
/// written on failure. Output storage must be disjoint from the input or be
/// exactly the input's leading storage; because compaction never writes ahead
/// of the read position, that in-place form is safe.
public func deviceTreeCopySupportedOperatingPoints<Tree: ByteSource>(
  _ tree: Tree, operating: UnsafeBufferPointer<DeviceTreeOperatingPoint>,
  hardwareMasks: UnsafeBufferPointer<UInt32>, hardwareLevels: Int,
  into supported: UnsafeMutableBufferPointer<DeviceTreeOperatingPoint>
) -> Int? {
  var count = 0
  for point in operating {
    guard let matches = point.supportsHardware(
      tree, masks: hardwareMasks, levels: hardwareLevels)
    else { return nil }
    if matches { count += 1 }
  }
  guard supported.count >= count else { return nil }
  // In the documented in-place form the output prefix is the initialized
  // input storage, so those elements are assigned rather than initialized a
  // second time. A disjoint output remains caller-pinned uninitialized
  // storage, as the package's other fixed-output operations require.
  var writesInitialized = false
  if let inputBase = operating.baseAddress, let outputBase = supported.baseAddress {
    writesInitialized = UInt(bitPattern: inputBase) == UInt(bitPattern: outputBase)
  }
  var written = 0
  for point in operating {
    guard point.supportsHardware(tree, masks: hardwareMasks, levels: hardwareLevels) == true
    else { continue }
    if writesInitialized {
      supported[written] = point
    } else {
      supported.initializeElement(at: written, to: point)
    }
    written += 1
  }
  return written
}

/// The microwatts one operating point contributes to the energy model, using
/// the binding's dynamic-power expression when the point does not state power.
/// Zero means the point is unmodelled: its frequency remains frequency
/// evidence, but there is no certified power for accounting.
private func operatingPointPowerMicrowatts(
  _ point: DeviceTreeOperatingPoint, dynamicPowerCoefficient: UInt32
) -> UInt32 {
  if point.statedMicrowatts != 0 { return point.statedMicrowatts }
  guard dynamicPowerCoefficient != 0, point.voltageMicrovolts != 0 else { return 0 }
  return deviceTreeDynamicPowerMicrowatts(
    dynamicPowerCoefficient: dynamicPowerCoefficient,
    voltageMicrovolts: point.voltageMicrovolts,
    frequencyHz: point.frequencyHz) ?? 0
}

/// Convert one CPU's ascending operating points to its certified energy
/// points.
///
/// Points with stated power use it exactly; otherwise a nonzero dynamic-power
/// coefficient and one target voltage produce the binding's coefficient × V²
/// × f value. Points with neither evidence, or whose computed power cannot be
/// represented, are left out of the energy model rather than given an
/// estimated zero. Input must be strictly ascending in frequency, as the
/// decoder's table slices are. Nil means the input is not ascending or the
/// output cannot hold the modelled points; nothing is written on failure.
public func deviceTreeOperatingPointEnergy(
  _ operating: UnsafeBufferPointer<DeviceTreeOperatingPoint>,
  dynamicPowerCoefficient: UInt32,
  into energy: UnsafeMutableBufferPointer<CPUEnergyPoint>
) -> Int? {
  var count = 0
  var previousFrequency: UInt64 = 0
  for point in operating {
    guard point.frequencyHz > previousFrequency else { return nil }
    previousFrequency = point.frequencyHz
    let power = operatingPointPowerMicrowatts(
      point, dynamicPowerCoefficient: dynamicPowerCoefficient)
    if CPUEnergyPoint(frequencyHz: point.frequencyHz, powerMicrowatts: power) != nil {
      count += 1
    }
  }
  guard energy.count >= count else { return nil }
  var written = 0
  for point in operating {
    let power = operatingPointPowerMicrowatts(
      point, dynamicPowerCoefficient: dynamicPowerCoefficient)
    guard let model = CPUEnergyPoint(frequencyHz: point.frequencyHz, powerMicrowatts: power)
    else { continue }
    energy.initializeElement(at: written, to: model)
    written += 1
  }
  return written
}

/// Number of certified energy points in the hardware-supported slice of one
/// ascending operating-point table. Nil means the input is not ascending or
/// the hardware hierarchy cannot evaluate a validated `opp-supported-hw`
/// property.
private func supportedOperatingPointEnergyCount<Tree: ByteSource>(
  _ tree: Tree, operating: UnsafeBufferPointer<DeviceTreeOperatingPoint>,
  hardwareMasks: UnsafeBufferPointer<UInt32>, hardwareLevels: Int,
  dynamicPowerCoefficient: UInt32
) -> Int? {
  var count = 0
  var previousFrequency: UInt64 = 0
  for point in operating {
    guard point.frequencyHz > previousFrequency else { return nil }
    previousFrequency = point.frequencyHz
    guard let supported = point.supportsHardware(
      tree, masks: hardwareMasks, levels: hardwareLevels)
    else { return nil }
    guard supported else { continue }
    let power = operatingPointPowerMicrowatts(
      point, dynamicPowerCoefficient: dynamicPowerCoefficient)
    if CPUEnergyPoint(frequencyHz: point.frequencyHz, powerMicrowatts: power) != nil {
      count += 1
    }
  }
  return count
}

/// Convert the hardware-supported slice of one ascending operating-point
/// table directly into certified energy points.
///
/// This is the energy-model form of `deviceTreeCopySupportedOperatingPoints`
/// followed by `deviceTreeOperatingPointEnergy`, without materializing the
/// compacted operating-point slice: unsupported points never reach the model,
/// supported points keep their input order, and points with no certified
/// power remain unmodelled. Nil means the input is not strictly ascending,
/// the hierarchy cannot evaluate a point, or the output cannot hold the
/// modelled points; nothing is written on failure.
public func deviceTreeSupportedOperatingPointEnergy<Tree: ByteSource>(
  _ tree: Tree, operating: UnsafeBufferPointer<DeviceTreeOperatingPoint>,
  hardwareMasks: UnsafeBufferPointer<UInt32>, hardwareLevels: Int,
  dynamicPowerCoefficient: UInt32,
  into energy: UnsafeMutableBufferPointer<CPUEnergyPoint>
) -> Int? {
  guard
    let count = supportedOperatingPointEnergyCount(
      tree, operating: operating, hardwareMasks: hardwareMasks,
      hardwareLevels: hardwareLevels, dynamicPowerCoefficient: dynamicPowerCoefficient),
    energy.count >= count
  else { return nil }
  var written = 0
  for point in operating {
    guard point.supportsHardware(tree, masks: hardwareMasks, levels: hardwareLevels) == true
    else { continue }
    let power = operatingPointPowerMicrowatts(
      point, dynamicPowerCoefficient: dynamicPowerCoefficient)
    guard let model = CPUEnergyPoint(frequencyHz: point.frequencyHz, powerMicrowatts: power)
    else { continue }
    energy.initializeElement(at: written, to: model)
    written += 1
  }
  return written
}

/// Scratch memoization for one operating-point table in
/// `deviceTreeSupportedOperatingPointEnergyModel`. Initialize one element for
/// every table and leave the contents to the model builder. The single-entry
/// cache mirrors the boot decoder: a table slice is shared while the same
/// coefficient key remains current, and a different coefficient replaces the
/// memo rather than inventing a policy about how many coefficient variants a
/// machine may carry.
public struct DeviceTreeOperatingPointEnergyMemo {
  var coefficient: UInt32 = 0
  var start = -1
  var count = 0

  public init() {}
}

private func resetOperatingPointEnergyMemos(
  _ memos: UnsafeMutableBufferPointer<DeviceTreeOperatingPointEnergyMemo>, count: Int
) {
  for index in 0..<count {
    memos[index] = DeviceTreeOperatingPointEnergyMemo()
  }
}

/// Build one CPU-indexed energy model containing only operating points
/// supported by the hardware variant `hardwareMasks` names.
///
/// `tables`, `points` and `cpus` are the initialized leading rows decoded by
/// `deviceTreeOperatingPoints`. The decoder's unfiltered energy output remains
/// exact for a tree with no `opp-supported-hw`; on a hardware-variant tree it
/// is evidence about the complete firmware table, not the model the machine
/// may charge from. This builder performs the variant projection in fixed
/// storage: a table with no supported certified point produces an empty range,
/// a CPU without a table produces an empty range, and CPUs naming one table
/// share the same energy slice while the same coefficient key remains current,
/// as the boot decoder's slices do.
///
/// `memos` must have one initialized element per table. `energyRanges` must
/// hold every CPU. `energyPoints` is uninitialized caller-pinned storage whose
/// worst case is one slice per CPU/table/coefficient transition in CPU order;
/// the function first computes the exact requirement and returns nil without
/// writing output when it, a table reference or the hardware hierarchy is
/// invalid. On success the returned count and initialized `energyRanges` form
/// a valid `CPUEnergyModelSet` over `energyPoints`.
public func deviceTreeSupportedOperatingPointEnergyModel<Tree: ByteSource>(
  _ tree: Tree,
  tables: UnsafeBufferPointer<DeviceTreeOperatingTable>,
  points: UnsafeBufferPointer<DeviceTreeOperatingPoint>,
  cpus: UnsafeBufferPointer<DeviceTreeCPUOperatingPoints>,
  hardwareMasks: UnsafeBufferPointer<UInt32>, hardwareLevels: Int,
  memos: UnsafeMutableBufferPointer<DeviceTreeOperatingPointEnergyMemo>,
  energyPoints: UnsafeMutableBufferPointer<CPUEnergyPoint>,
  energyRanges: UnsafeMutableBufferPointer<CPUEnergyRange>
) -> Int? {
  guard !cpus.isEmpty, memos.count >= tables.count, energyRanges.count >= cpus.count
  else { return nil }

  // First pass: validate every CPU/table reference and compute the exact
  // storage requirement in the same coefficient-memoization order the write
  // pass uses. Only scratch memos are written here.
  resetOperatingPointEnergyMemos(memos, count: tables.count)
  var required = 0
  for cpu in cpus {
    guard cpu.table >= -1 else { return nil }
    if cpu.table == -1 {
      guard cpu.pointCount == 0 else { return nil }
      continue
    }
    guard cpu.table < tables.count else { return nil }
    let table = tables[cpu.table]
    guard table.start >= 0, table.count >= 0, table.start <= points.count,
      table.count <= points.count - table.start,
      cpu.pointStart == table.start, cpu.pointCount == table.count
    else { return nil }
    let key = table.usesCoefficient ? cpu.dynamicPowerCoefficient : 0
    if memos[cpu.table].start >= 0, memos[cpu.table].coefficient == key { continue }
    let tablePoints = UnsafeBufferPointer(
      rebasing: points[table.start..<table.start + table.count])
    guard
      let count = supportedOperatingPointEnergyCount(
        tree, operating: tablePoints, hardwareMasks: hardwareMasks,
        hardwareLevels: hardwareLevels, dynamicPowerCoefficient: key)
    else { return nil }
    memos[cpu.table].coefficient = key
    memos[cpu.table].start = required
    memos[cpu.table].count = count
    let (next, overflow) = required.addingReportingOverflow(count)
    guard !overflow else { return nil }
    required = next
  }
  guard energyPoints.count >= required else { return nil }

  // Second pass: the first pass made every later failure impossible for
  // immutable input, so output publication is contiguous and exact.
  resetOperatingPointEnergyMemos(memos, count: tables.count)
  var used = 0
  for cpuIndex in cpus.indices {
    let cpu = cpus[cpuIndex]
    var rangeStart = used
    var rangeCount = 0
    if cpu.table != -1 {
      let table = tables[cpu.table]
      let key = table.usesCoefficient ? cpu.dynamicPowerCoefficient : 0
      if memos[cpu.table].start >= 0, memos[cpu.table].coefficient == key {
        rangeStart = memos[cpu.table].start
        rangeCount = memos[cpu.table].count
      } else {
        let tablePoints = UnsafeBufferPointer(
          rebasing: points[table.start..<table.start + table.count])
        let output = UnsafeMutableBufferPointer(rebasing: energyPoints[used...])
        guard
          let written = deviceTreeSupportedOperatingPointEnergy(
            tree, operating: tablePoints, hardwareMasks: hardwareMasks,
            hardwareLevels: hardwareLevels, dynamicPowerCoefficient: key,
            into: output)
        else { return nil }
        memos[cpu.table].coefficient = key
        memos[cpu.table].start = used
        memos[cpu.table].count = written
        rangeStart = used
        rangeCount = written
        used += written
      }
    }
    guard let range = CPUEnergyRange(start: rangeStart, count: rangeCount) else { return nil }
    energyRanges.initializeElement(at: cpuIndex, to: range)
  }
  guard used == required,
    CPUEnergyModelSet(
      points: UnsafeBufferPointer(rebasing: energyPoints[0..<used]),
      ranges: UnsafeBufferPointer(rebasing: energyRanges[0..<cpus.count])) != nil
  else { return nil }
  return used
}

/// Project the decoded CPU operating-point rows onto one hardware variant,
/// correcting each row's maximum frequency to the highest supported point.
///
/// `capacity-dmips-mhz` is defined by the binding against the maximum OPP
/// frequency. When the complete firmware table carries points for another
/// silicon variant, the unfiltered `maximumFrequencyHz` is exact table
/// evidence but is not the frequency at which this machine can run. This
/// projection copies every CPU row into caller-pinned storage with the same
/// table references, point ranges and coefficients, while replacing the
/// maximum with the highest frequency whose `opp-supported-hw` evidence
/// supports the variant. A tableless CPU and a table with no supported point
/// have a zero maximum, so `firmwareCapacity` remains absent rather than
/// gaining an invented capacity. Power evidence plays no part: a supported
/// point without certified power is still a supported frequency.
///
/// The first pass validates every table slice, frequency ordering, hardware
/// hierarchy and CPU/table reference once before any output write.
/// `supportedCPUs` must hold every CPU and `scratchMaximums` one initialized
/// element per table; the scratch contents are clobbered. The returned count
/// is how many rows have a nonzero supported maximum. Nil means inconsistent
/// input or storage too small; no output is written then.
public func deviceTreeSupportedCPUOperatingPoints<Tree: ByteSource>(
  _ tree: Tree,
  tables: UnsafeBufferPointer<DeviceTreeOperatingTable>,
  points: UnsafeBufferPointer<DeviceTreeOperatingPoint>,
  cpus: UnsafeBufferPointer<DeviceTreeCPUOperatingPoints>,
  hardwareMasks: UnsafeBufferPointer<UInt32>, hardwareLevels: Int,
  into supportedCPUs: UnsafeMutableBufferPointer<DeviceTreeCPUOperatingPoints>,
  scratchMaximums: UnsafeMutableBufferPointer<UInt64>
) -> Int? {
  guard !cpus.isEmpty, supportedCPUs.count >= cpus.count,
    scratchMaximums.count >= tables.count
  else { return nil }

  for tableIndex in tables.indices {
    let table = tables[tableIndex]
    guard table.start >= 0, table.count >= 0, table.start <= points.count,
      table.count <= points.count - table.start
    else { return nil }
    var previousFrequency: UInt64 = 0
    var maximum: UInt64 = 0
    for pointIndex in table.start..<table.start + table.count {
      let point = points[pointIndex]
      guard point.frequencyHz > previousFrequency else { return nil }
      previousFrequency = point.frequencyHz
      guard
        let supported = point.supportsHardware(
          tree, masks: hardwareMasks, levels: hardwareLevels)
      else { return nil }
      if supported { maximum = point.frequencyHz }
    }
    scratchMaximums[tableIndex] = maximum
  }
  for cpu in cpus {
    guard cpu.table >= -1, cpu.table < tables.count else { return nil }
    if cpu.table == -1 {
      guard cpu.pointCount == 0, cpu.maximumFrequencyHz == 0 else { return nil }
    } else {
      let table = tables[cpu.table]
      let maximum = table.count == 0 ? 0 : points[table.start + table.count - 1].frequencyHz
      guard cpu.pointStart == table.start, cpu.pointCount == table.count,
        cpu.maximumFrequencyHz == maximum
      else { return nil }
    }
  }

  var rowsWithMaximum = 0
  for cpuIndex in cpus.indices {
    var row = cpus[cpuIndex]
    if row.table != -1 {
      row.maximumFrequencyHz = scratchMaximums[row.table]
      if row.maximumFrequencyHz != 0 { rowsWithMaximum += 1 }
    }
    supportedCPUs.initializeElement(at: cpuIndex, to: row)
  }
  return rowsWithMaximum
}

/// The energy slice of a table for one coefficient: the slice last written
/// for it when the coefficient is the same or plays no part, otherwise a new
/// one after the points already written. Nil when `energyPoints` is full.
private func energySlice(
  table: inout DeviceTreeOperatingTable, coefficient: UInt32,
  points: UnsafeMutableBufferPointer<DeviceTreeOperatingPoint>,
  energyPoints: UnsafeMutableBufferPointer<CPUEnergyPoint>, used: inout Int
) -> CPUEnergyRange? {
  let key = table.usesCoefficient ? coefficient : 0
  if table.energyStart >= 0, table.energyCoefficient == key {
    return CPUEnergyRange(start: table.energyStart, count: table.energyCount)
  }
  let start = used
  let tablePoints = UnsafeBufferPointer(
    rebasing: points[table.start..<table.start + table.count])
  let output = UnsafeMutableBufferPointer(rebasing: energyPoints[start...])
  guard
    let written = deviceTreeOperatingPointEnergy(
      tablePoints, dynamicPowerCoefficient: key, into: output)
  else { return nil }
  used += written
  table.energyStart = start
  table.energyCount = written
  table.energyCoefficient = key
  return CPUEnergyRange(start: start, count: written)
}

/// The fields of one operating-point node as its properties arrive.
private struct PendingOperatingPoint {
  var point = DeviceTreeOperatingPoint()
  var namedElectricalStart = 0
  var sawHz = false
  var sawVoltage = false
  var sawCurrent = false
  var sawPower = false
  var sawLatency = false
  var sawLevel = false
  var sawSupportedHardware = false
  var sawStatus = false
  var enabled = true
}

/// First pass: every `operating-points-v2` table of the tree, wherever its
/// node is. Returns the number of tables and of points kept.
private func readOperatingTables<Tree: ByteSource>(
  _ tree: Tree, tables: UnsafeMutableBufferPointer<DeviceTreeOperatingTable>,
  points: UnsafeMutableBufferPointer<DeviceTreeOperatingPoint>,
  namedElectricals: UnsafeMutableBufferPointer<DeviceTreeOperatingPointNamedElectrical>
) -> Result<(Int, Int, Int), DeviceTreeOperatingPointFailure> {
  var c = openTree(tree)
  var sawCPUs = false
  // The node whose own properties are arriving, and what they said so far.
  var nodeDepth: UInt64 = 0
  var nodeHandle: UInt32?
  var nodeShared = false
  var sawNodeShared = false
  var badNodeShared = false
  var nodeIsTable = false
  var sawCompatible = false
  // Nonzero inside a table: the depth of the table's node.
  var tableDepth: UInt64 = 0
  var pending: PendingOperatingPoint?
  var tableCount = 0
  var used = 0
  var namedUsed = 0
  var tableStart = 0
  var tableNamedStart = 0
  while !c.ended {
    let item = nextItem(tree, c: &c)
    guard !c.failed else { return .failure(.malformedTree) }
    switch item.token {
    case 1:
      if c.depth == 2,
        treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "cpus")
      {
        guard !sawCPUs else { return .failure(.malformedTree) }
        sawCPUs = true
      }
      if tableDepth == 0, nodeIsTable, c.depth == nodeDepth + 1 {
        // The first child of a table: its properties are complete.
        tableDepth = nodeDepth
        tableStart = used
        tableNamedStart = namedUsed
      }
      if tableDepth != 0 {
        if c.depth == tableDepth + 1 {
          var point = PendingOperatingPoint()
          point.namedElectricalStart = namedUsed
          pending = point
        }
        continue
      }
      nodeDepth = c.depth
      nodeHandle = nil
      nodeShared = false
      sawNodeShared = false
      badNodeShared = false
      nodeIsTable = false
      sawCompatible = false
    case 3:
      func named(_ name: StaticString) -> Bool {
        treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, name)
      }
      if tableDepth == 0 {
        guard c.depth == nodeDepth else { continue }
        if named("compatible") {
          guard !sawCompatible else { return .failure(.malformedTree) }
          sawCompatible = true
          nodeIsTable = treeStringList(tree, item, holds: "operating-points-v2") ?? false
        } else if named("phandle") || named("linux,phandle") {
          guard let value = treeOneCell(tree, item), value != 0, value != .max,
            nodeHandle == nil || nodeHandle == value
          else { return .failure(.malformedTree) }
          nodeHandle = value
        } else if named("opp-shared") {
          // The boolean is presence-only; a repeated or valued property is
          // malformed only if the node proves to be an OPP table.
          badNodeShared = badNodeShared || sawNodeShared || item.valueLength != 0
          sawNodeShared = true
          nodeShared = true
        }
        continue
      }
      guard c.depth == tableDepth + 1, var node = pending else { continue }
      var good = true
      if named("opp-hz") {
        // One 64-bit rate per clock, at the binding's at-most-32-clock
        // cardinality; the CPU's is the first.
        good = !node.sawHz && item.valueLength != 0 && item.valueLength % 8 == 0
          && item.valueLength / 8 <= 32
        if good {
          node.point.frequencyHz =
            UInt64(treeCell(tree, at: item.valueAt)) << 32
            | UInt64(treeCell(tree, at: item.valueAt + 4))
          good = node.point.frequencyHz != 0
        }
        node.sawHz = true
      } else if named("opp-microvolt") {
        // Keep the whole flattened cell payload. One supply is a target, or
        // a target with its minimum and maximum; only that unambiguous form
        // feeds the legacy target used by the energy model.
        // The binding allows at most eight regulators, each a target or a
        // three-cell target/minimum/maximum group.
        let voltageCells = item.valueLength / 4
        good = !node.sawVoltage && item.valueLength != 0 && item.valueLength % 4 == 0
          && (voltageCells <= 8 || (voltageCells % 3 == 0 && voltageCells <= 24))
        if good {
          node.point.voltageOffset = item.valueAt
          node.point.voltageCount = UInt32(item.valueLength / 4)
        }
        if good, item.valueLength == 4 || item.valueLength == 12 {
          node.point.voltageMicrovolts = treeCell(tree, at: item.valueAt)
          good = node.point.voltageMicrovolts != 0
        }
        node.sawVoltage = true
      } else if named("opp-microamp") {
        // The binding allows one current entry for each of at most eight
        // regulators. Zero entries are exact evidence and are not rejected.
        good = !node.sawCurrent && item.valueLength != 0 && item.valueLength % 4 == 0
          && item.valueLength / 4 <= 8
        if good {
          node.point.currentOffset = item.valueAt
          node.point.currentCount = UInt32(item.valueLength / 4)
        }
        node.sawCurrent = true
      } else if named("opp-microwatt") {
        // The binding allows one power entry for each of at most eight
        // regulators. Zero entries are exact not-required evidence; a zero
        // sum supplies no stated power for the energy model.
        good = !node.sawPower && item.valueLength != 0 && item.valueLength % 4 == 0
          && item.valueLength / 4 <= 8
        if good {
          node.point.powerOffset = item.valueAt
          node.point.powerCount = UInt32(item.valueLength / 4)
          var total: UInt32 = 0
          var offset: UInt64 = 0
          while offset < item.valueLength, good {
            let (sum, overflow) = total.addingReportingOverflow(
              treeCell(tree, at: item.valueAt + offset))
            good = !overflow
            total = sum
            offset += 4
          }
          node.point.statedMicrowatts = total
        }
        node.sawPower = true
      } else if let electricalKind = operatingPointNamedElectricalKind(tree, item) {
        switch appendOperatingPointNamedElectrical(
          tree, item, kind: electricalKind, into: namedElectricals,
          first: node.namedElectricalStart, used: &namedUsed)
        {
        case .written:
          node.point.namedElectricalStart = node.namedElectricalStart
          node.point.namedElectricalCount += 1
        case .malformed:
          good = false
        case .capacity:
          return .failure(.capacity)
        }
      } else if named("clock-latency-ns") {
        guard !node.sawLatency, let value = treeOneCell(tree, item) else {
          return .failure(.malformedTable)
        }
        node.sawLatency = true
        node.point.transitionLatencyNS = value
      } else if named("opp-level") {
        guard !node.sawLevel, item.valueLength == 4 else {
          return .failure(.malformedTable)
        }
        node.sawLevel = true
        node.point.performanceLevel = treeCell(tree, at: item.valueAt)
      } else if named("opp-supported-hw") {
        // Thirty-two subgroups of at most four levels are 128 flattened
        // cells; the angular-bracket grouping itself is not preserved.
        good = !node.sawSupportedHardware && item.valueLength != 0
          && item.valueLength % 4 == 0 && item.valueLength / 4 <= 128
        if good {
          node.point.supportedHardwareOffset = item.valueAt
          node.point.supportedHardwareCount = UInt32(item.valueLength / 4)
        }
        node.sawSupportedHardware = true
      } else if named("turbo-mode") {
        good = !node.point.turbo && item.valueLength == 0
        node.point.turbo = true
      } else if named("opp-suspend") {
        good = !node.point.suspend && item.valueLength == 0
        node.point.suspend = true
      } else if named("status") {
        good = !node.sawStatus
        node.sawStatus = true
        node.enabled = treeStatusIsOkay(tree, item)
      }
      guard good else { return .failure(.malformedTable) }
      pending = node
    case 2:
      // The cursor now reports the parent's depth.
      if tableDepth == 0 {
        // A table without children ends here with no points.
        guard nodeIsTable, c.depth + 1 == nodeDepth else {
          if c.depth < nodeDepth { nodeIsTable = false }
          continue
        }
        tableStart = used
        tableNamedStart = namedUsed
      } else if c.depth == tableDepth {
        guard let node = pending else { continue }
        pending = nil
        guard node.enabled else {
          // Disabled points are no points in this CPU frequency surface;
          // their named rows remain scratch and may be overwritten.
          namedUsed = node.namedElectricalStart
          continue
        }
        // A table for something other than a clock rate (a performance
        // level) is not a CPU's frequency table.
        guard node.sawHz else { return .failure(.malformedTable) }
        guard used < points.count else { return .failure(.capacity) }
        points.initializeElement(at: used, to: node.point)
        used += 1
        continue
      } else if c.depth + 1 != tableDepth {
        continue
      }
      tableDepth = 0
      nodeIsTable = false
      guard !badNodeShared else { return .failure(.malformedTable) }
      // Nothing can name a table without a handle.
      guard let handle = nodeHandle else {
        used = tableStart
        namedUsed = tableNamedStart
        continue
      }
      let slice = UnsafeMutableBufferPointer(rebasing: points[tableStart..<used])
      heapSort(slice) { $0.frequencyHz < $1.frequencyHz }
      var usesCoefficient = false
      for index in slice.indices {
        guard index == 0 || slice[index].frequencyHz != slice[index - 1].frequencyHz else {
          return .failure(.malformedTable)
        }
        if slice[index].statedMicrowatts == 0, slice[index].voltageMicrovolts != 0 {
          usesCoefficient = true
        }
      }
      guard tableCount < tables.count else { return .failure(.capacity) }
      var table = DeviceTreeOperatingTable()
      table.handle = handle
      table.start = tableStart
      table.count = used - tableStart
      table.sharedClock = nodeShared
      table.usesCoefficient = usesCoefficient
      tables.initializeElement(at: tableCount, to: table)
      tableCount += 1
    default: break
    }
  }
  guard sawCPUs else { return .failure(.malformedTree) }
  // By handle, so a CPU finds its table by bisection and two tables with one
  // handle are neighbours.
  let kept = UnsafeMutableBufferPointer(rebasing: tables[0..<tableCount])
  heapSort(kept) { $0.handle < $1.handle }
  for index in kept.indices.dropFirst() where kept[index].handle == kept[index - 1].handle {
    return .failure(.malformedTable)
  }
  return .success((tableCount, used, namedUsed))
}

/// Sort in place, allocating nothing, in n log n whatever the order.
private func heapSort<Element>(
  _ elements: UnsafeMutableBufferPointer<Element>, _ before: (Element, Element) -> Bool
) {
  func siftDown(_ rootStart: Int, heapCount: Int) {
    var root = rootStart
    while true {
      var largest = root
      let left = root * 2 + 1
      let right = left + 1
      if left < heapCount, before(elements[largest], elements[left]) { largest = left }
      if right < heapCount, before(elements[largest], elements[right]) { largest = right }
      guard largest != root else { return }
      elements.swapAt(root, largest)
      root = largest
    }
  }
  let count = elements.count
  guard count > 1 else { return }
  var parent = (count - 2) / 2
  while true {
    siftDown(parent, heapCount: count)
    if parent == 0 { break }
    parent -= 1
  }
  var heapCount = count
  while heapCount > 1 {
    heapCount -= 1
    elements.swapAt(0, heapCount)
    siftDown(0, heapCount: heapCount)
  }
}
