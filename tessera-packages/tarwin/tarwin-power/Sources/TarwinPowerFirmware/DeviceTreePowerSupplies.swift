import KCore
import TarwinBoot

// Devicetree power-supply evidence (Tarwin §26.4's battery and external
// supply facts). The flattened tree carries a battery's fixed design,
// chemistry and temperature evidence on `simple-battery` nodes and names the
// battery a charger or fuel gauge monitors through a single-phandle
// `monitored-battery` reference. These readers validate the whole shape and
// preserve the exact cells firmware published; they do not convert energy or
// charge units, decide which facts the power service publishes, or infer
// present charge, voltage or discharge rate, because those are live
// measurements of the monitoring device and remain machine composition.

/// The exact chemical technology a `simple-battery` node publishes.
///
/// The binding permits the broad lithium-ion answer when the precise cell
/// chemistry is unknown; the decoder preserves which answer firmware made
/// rather than treating the broad answer as absence or guessing a precise one.
public enum DeviceTreeBatteryChemistry: UInt8, Equatable, Sendable {
  /// `nickel-cadmium`.
  case nickelCadmium = 1
  /// `nickel-metal-hydride`.
  case nickelMetalHydride = 2
  /// `lithium-ion` without a more precise chemistry.
  case lithiumIon = 3
  /// `lithium-ion-polymer`.
  case lithiumIonPolymer = 4
  /// `lithium-ion-iron-phosphate`.
  case lithiumIonIronPhosphate = 5
  /// `lithium-ion-manganese-oxide`.
  case lithiumIonManganeseOxide = 6
}

/// One validated inclusive Celsius range of a battery.
///
/// Devicetree negative integers are exact two's-complement cell values. This
/// type exposes their signed meaning because ordering and comparison, not the
/// unsigned bit pattern, are the binding's range semantics.
public struct DeviceTreeBatteryTemperatureRange: Equatable, Sendable {
  /// The lower endpoint in degrees Celsius.
  public let minimumCelsius: Int32
  /// The upper endpoint in degrees Celsius.
  public let maximumCelsius: Int32

  public init?(minimumCelsius: Int32, maximumCelsius: Int32) {
    guard minimumCelsius <= maximumCelsius else { return nil }
    self.minimumCelsius = minimumCelsius
    self.maximumCelsius = maximumCelsius
  }
}

/// One validated `simple-battery` node.
///
/// Node identity is the immutable node-name position in the flattened tree,
/// exact even when two nodes have the same text. Every design fact is the
/// exact one-cell value firmware published, or nil when the property is
/// absent; the decoder neither scales the units nor erases unusual values,
/// because the binding defines the unit of every property and composition
/// decides what a fact means for the power page. Disabled batteries are
/// reported rather than erased so a machine composition can distinguish
/// firmware that describes an inactive battery from firmware that describes
/// none; a `monitored-battery` reference to one is nevertheless malformed.
public struct DeviceTreeBattery: Equatable, Sendable {
  /// Absolute byte offset of the battery node name in the immutable tree.
  public let nodeNameOffset: UInt64
  /// Byte length of the node name, excluding its NUL terminator.
  public let nodeNameLength: UInt64
  /// The node's nonzero `phandle`, or zero when it has none.
  public let handle: UInt32
  /// Whether the node has an `okay`/`ok` status or no status property.
  public let enabled: Bool
  /// `voltage-min-design-microvolt`: the design minimum voltage.
  public let voltageMinimumMicrovolt: UInt32?
  /// `voltage-max-design-microvolt`: the design maximum voltage.
  public let voltageMaximumMicrovolt: UInt32?
  /// `energy-full-design-microwatt-hours`: the design full energy.
  public let energyFullDesignMicrowattHours: UInt32?
  /// `charge-full-design-microamp-hours`: the design full charge.
  public let chargeFullDesignMicroampHours: UInt32?
  /// `precharge-current-microamp`: the precharge current limit.
  public let prechargeCurrentMicroamp: UInt32?
  /// `charge-term-current-microamp`: the charge termination current.
  public let chargeTerminationCurrentMicroamp: UInt32?
  /// `constant-charge-current-max-microamp`: the constant-charge current cap.
  public let constantChargeCurrentMaximumMicroamp: UInt32?
  /// `constant-charge-voltage-max-microvolt`: the constant-charge voltage cap.
  public let constantChargeVoltageMaximumMicrovolt: UInt32?
  /// `factory-internal-resistance-micro-ohms`: the factory internal resistance.
  public let factoryInternalResistanceMicroohms: UInt32?
  /// `device-chemistry`: the exact chemistry string firmware published.
  public let chemistry: DeviceTreeBatteryChemistry?
  /// `over-voltage-threshold-microvolt`: the battery over-voltage limit.
  public let overVoltageThresholdMicrovolt: UInt32?
  /// `re-charge-voltage-microvolt`: the voltage at which charging restarts.
  public let rechargeVoltageMicrovolt: UInt32?
  /// `trickle-charge-current-microamp`: the trickle-charge current limit.
  public let trickleChargeCurrentMicroamp: UInt32?
  /// `precharge-upper-limit-microvolt`: the precharge-to-constant-charge limit.
  public let prechargeUpperLimitMicrovolt: UInt32?
  /// Absolute byte offset of the first `resistance-temp-table` cell, or nil.
  public let resistanceTemperatureTableOffset: UInt64?
  /// The exact count of temperature/resistance-percent pairs in that table.
  public let resistanceTemperaturePairs: UInt32
  /// Absolute byte offset of the first `ocv-capacity-celsius` cell, or nil.
  public let ocvCapacityCelsiusOffset: UInt64?
  /// The exact count of Celsius entries in that array.
  public let ocvCapacityCelsiusCount: UInt32
  /// Index of this battery's first row in the decoder's flattened table output,
  /// or `UInt32.max` when it has none. Rows form an exact same-node chain,
  /// so lookup follows only this battery's tables even when other nodes'
  /// rows appear between them in the machine-wide output.
  public let firstOcvTable: UInt32
  /// The exact count of table rows owned by this battery.
  public let ocvTableCount: UInt32
  /// `operating-range-celsius`: the battery operating temperature range.
  public let operatingRangeCelsius: DeviceTreeBatteryTemperatureRange?
  /// `ambient-celsius`: the safe ambient-temperature range.
  public let ambientRangeCelsius: DeviceTreeBatteryTemperatureRange?
  /// `alert-celsius`: the battery temperature alert range.
  public let alertRangeCelsius: DeviceTreeBatteryTemperatureRange?

  public init(
    nodeNameOffset: UInt64, nodeNameLength: UInt64, handle: UInt32, enabled: Bool,
    voltageMinimumMicrovolt: UInt32?, voltageMaximumMicrovolt: UInt32?,
    energyFullDesignMicrowattHours: UInt32?, chargeFullDesignMicroampHours: UInt32?,
    prechargeCurrentMicroamp: UInt32?, chargeTerminationCurrentMicroamp: UInt32?,
    constantChargeCurrentMaximumMicroamp: UInt32?,
    constantChargeVoltageMaximumMicrovolt: UInt32?,
    factoryInternalResistanceMicroohms: UInt32?,
    chemistry: DeviceTreeBatteryChemistry?, overVoltageThresholdMicrovolt: UInt32?,
    rechargeVoltageMicrovolt: UInt32?, trickleChargeCurrentMicroamp: UInt32?,
    prechargeUpperLimitMicrovolt: UInt32?, resistanceTemperatureTableOffset: UInt64?,
    resistanceTemperaturePairs: UInt32, ocvCapacityCelsiusOffset: UInt64?,
    ocvCapacityCelsiusCount: UInt32, firstOcvTable: UInt32, ocvTableCount: UInt32,
    operatingRangeCelsius: DeviceTreeBatteryTemperatureRange?,
    ambientRangeCelsius: DeviceTreeBatteryTemperatureRange?,
    alertRangeCelsius: DeviceTreeBatteryTemperatureRange?
  ) {
    self.nodeNameOffset = nodeNameOffset
    self.nodeNameLength = nodeNameLength
    self.handle = handle
    self.enabled = enabled
    self.voltageMinimumMicrovolt = voltageMinimumMicrovolt
    self.voltageMaximumMicrovolt = voltageMaximumMicrovolt
    self.energyFullDesignMicrowattHours = energyFullDesignMicrowattHours
    self.chargeFullDesignMicroampHours = chargeFullDesignMicroampHours
    self.prechargeCurrentMicroamp = prechargeCurrentMicroamp
    self.chargeTerminationCurrentMicroamp = chargeTerminationCurrentMicroamp
    self.constantChargeCurrentMaximumMicroamp = constantChargeCurrentMaximumMicroamp
    self.constantChargeVoltageMaximumMicrovolt = constantChargeVoltageMaximumMicrovolt
    self.factoryInternalResistanceMicroohms = factoryInternalResistanceMicroohms
    self.chemistry = chemistry
    self.overVoltageThresholdMicrovolt = overVoltageThresholdMicrovolt
    self.rechargeVoltageMicrovolt = rechargeVoltageMicrovolt
    self.trickleChargeCurrentMicroamp = trickleChargeCurrentMicroamp
    self.prechargeUpperLimitMicrovolt = prechargeUpperLimitMicrovolt
    self.resistanceTemperatureTableOffset = resistanceTemperatureTableOffset
    self.resistanceTemperaturePairs = resistanceTemperaturePairs
    self.ocvCapacityCelsiusOffset = ocvCapacityCelsiusOffset
    self.ocvCapacityCelsiusCount = ocvCapacityCelsiusCount
    self.firstOcvTable = firstOcvTable
    self.ocvTableCount = ocvTableCount
    self.operatingRangeCelsius = operatingRangeCelsius
    self.ambientRangeCelsius = ambientRangeCelsius
    self.alertRangeCelsius = alertRangeCelsius
  }

  /// Whether the battery node is named `name` in `tree`.
  public func nodeIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: nodeNameOffset, length: nodeNameLength, name)
  }

  /// Pair `at` of `resistance-temp-table`: the temperature in degrees
  /// Celsius and the internal-resistance percentage firmware published, or
  /// nil when the table is absent or the index is out of range.
  public func resistanceTemperaturePair<Tree: ByteSource>(
    _ tree: Tree, at index: UInt32
  ) -> (celsius: Int32, resistancePercent: UInt32)? {
    guard let table = resistanceTemperatureTableOffset, index < resistanceTemperaturePairs
    else { return nil }
    return (
      Int32(bitPattern: treeCell(tree, at: table + UInt64(index) * 8)),
      treeCell(tree, at: table + UInt64(index) * 8 + 4)
    )
  }

  /// Entry `at` of `ocv-capacity-celsius`, the temperature selecting the
  /// same-indexed `ocv-capacity-table-N`, or nil when absent or out of range.
  public func ocvCapacityCelsius<Tree: ByteSource>(_ tree: Tree, at index: UInt32) -> Int32? {
    guard let table = ocvCapacityCelsiusOffset, index < ocvCapacityCelsiusCount else { return nil }
    return Int32(bitPattern: treeCell(tree, at: table + UInt64(index) * 4))
  }
}

/// One validated open-circuit-voltage capacity table of a battery node.
///
/// The table is not copied: `tableOffset` is the absolute offset of its
/// first cell in the immutable tree and `pairs` is the exact count of
/// voltage/capacity cell pairs. `index` is the exact decimal index of the
/// `ocv-capacity-table-N` property; the binding distinguishes temperature
/// ranges by index and the decoder preserves it rather than deciding which
/// range applies. Table indices above 63 are malformed firmware evidence:
/// fixed validation storage is what keeps the scan allocation-free, and the
/// binding's temperature-range tables are a handful per battery.
public struct DeviceTreeBatteryOcvTable: Equatable, Sendable {
  /// Absolute byte offset of the owning battery node name in the tree.
  public let batteryNameOffset: UInt64
  /// Byte length of the battery node name, excluding its NUL terminator.
  public let batteryNameLength: UInt64
  /// The exact decimal index of the table property.
  public let index: UInt32
  /// Absolute byte offset of the table's first cell in the immutable tree.
  public let tableOffset: UInt64
  /// The exact count of voltage/capacity pairs in the table.
  public let pairs: UInt32
  /// The next flattened-output row belonging to the same carrying node, or
  /// `UInt32.max` at the end of that node's chain. The chain lets lookup
  /// follow one node's tables without scanning unrelated rows.
  public let nextOcvTable: UInt32

  public init(
    batteryNameOffset: UInt64, batteryNameLength: UInt64, index: UInt32,
    tableOffset: UInt64, pairs: UInt32, nextOcvTable: UInt32
  ) {
    self.batteryNameOffset = batteryNameOffset
    self.batteryNameLength = batteryNameLength
    self.index = index
    self.tableOffset = tableOffset
    self.pairs = pairs
    self.nextOcvTable = nextOcvTable
  }

  /// Whether the owning battery node is named `name` in `tree`.
  public func batteryIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: batteryNameOffset, length: batteryNameLength, name)
  }

  /// Pair `at` of the exact table: the open-circuit voltage in microvolts
  /// and the capacity in percent, or nil when out of range.
  public func pair<Tree: ByteSource>(
    _ tree: Tree, at index: UInt32
  ) -> (microvolt: UInt32, capacityPercent: UInt32)? {
    guard index < pairs else { return nil }
    return (
      treeCell(tree, at: tableOffset + UInt64(index) * 8),
      treeCell(tree, at: tableOffset + UInt64(index) * 8 + 4)
    )
  }
}

/// One validated `monitored-battery` reference: a charger or fuel gauge
/// node naming the battery whose design facts it measures.
///
/// Consumer and battery identity are immutable node positions; the battery
/// half is resolved against the complete scan, so a published reference can
/// never name a node that is not an enabled `simple-battery`. The decoder
/// does not infer which measurements the consumer produces; the monitoring
/// device's own firmware description carries those facts.
public struct DeviceTreeMonitoredBattery: Equatable, Sendable {
  /// Absolute byte offset of the consumer node name in the immutable tree.
  public let consumerNameOffset: UInt64
  /// Byte length of the consumer node name, excluding its NUL terminator.
  public let consumerNameLength: UInt64
  /// The consumer's nonzero `phandle`, or zero when it has none.
  public let consumerHandle: UInt32
  /// Whether the consumer node has an `okay`/`ok` status or no status.
  public let consumerEnabled: Bool
  /// Absolute byte offset of the resolved battery node name.
  public let batteryNameOffset: UInt64
  /// Byte length of the battery node name, excluding its NUL terminator.
  public let batteryNameLength: UInt64
  /// The resolved battery's nonzero phandle.
  public let batteryHandle: UInt32

  public init(
    consumerNameOffset: UInt64, consumerNameLength: UInt64, consumerHandle: UInt32,
    consumerEnabled: Bool, batteryNameOffset: UInt64, batteryNameLength: UInt64,
    batteryHandle: UInt32
  ) {
    self.consumerNameOffset = consumerNameOffset
    self.consumerNameLength = consumerNameLength
    self.consumerHandle = consumerHandle
    self.consumerEnabled = consumerEnabled
    self.batteryNameOffset = batteryNameOffset
    self.batteryNameLength = batteryNameLength
    self.batteryHandle = batteryHandle
  }

  /// Whether the consumer node is named `name` in `tree`.
  public func consumerIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: consumerNameOffset, length: consumerNameLength, name)
  }
}

/// How much caller-pinned storage a power-supply read initialized.
public struct DeviceTreePowerSupplyTables: Equatable, Sendable {
  /// Initialized leading elements of the battery output.
  public let batteryCount: Int
  /// Initialized leading elements of the open-circuit-voltage table output.
  public let ocvTableCount: Int
  /// Initialized leading elements of the monitored-battery output.
  public let monitorCount: Int

  public init(batteryCount: Int, ocvTableCount: Int, monitorCount: Int) {
    self.batteryCount = batteryCount
    self.ocvTableCount = ocvTableCount
    self.monitorCount = monitorCount
  }
}

/// Why devicetree power-supply evidence could not be read.
public enum DeviceTreePowerSupplyFailure: UInt8, Equatable, Sendable, Error {
  /// The blob is not a well-formed flattened devicetree, a node repeats or
  /// misshapes `compatible`, `status` or `phandle`, or two nodes carry one
  /// nonzero phandle.
  case malformedTree = 1
  /// A `simple-battery` node repeats or misshapes a design-fact, chemistry,
  /// temperature-range, resistance-table or Celsius-selector property, or
  /// carries an open-circuit-voltage table whose name, width, pair count,
  /// capacity entries, index, duplication or selector correspondence violates
  /// the binding.
  case malformedBattery = 2
  /// A `monitored-battery` property is repeated, not exactly one cell,
  /// carries a zero or maximum handle, or names a handle no enabled
  /// `simple-battery` node carries.
  case malformedMonitor = 3
  /// The caller's output, handle-scratch or node-depth storage is too small.
  case capacity = 4
}

/// Per-node scan state of the battery's one-cell design facts, chemistry,
/// temperature tables and temperature ranges: presence, exact value and
/// malformed evidence for each.
struct DeviceTreePowerSupplyFacts {
  var voltageMinimum: UInt32?
  var sawVoltageMinimum = false
  var malformedVoltageMinimum = false
  var voltageMaximum: UInt32?
  var sawVoltageMaximum = false
  var malformedVoltageMaximum = false
  var energyFull: UInt32?
  var sawEnergyFull = false
  var malformedEnergyFull = false
  var chargeFull: UInt32?
  var sawChargeFull = false
  var malformedChargeFull = false
  var prechargeCurrent: UInt32?
  var sawPrechargeCurrent = false
  var malformedPrechargeCurrent = false
  var chargeTerminationCurrent: UInt32?
  var sawChargeTerminationCurrent = false
  var malformedChargeTerminationCurrent = false
  var constantChargeCurrentMaximum: UInt32?
  var sawConstantChargeCurrentMaximum = false
  var malformedConstantChargeCurrentMaximum = false
  var constantChargeVoltageMaximum: UInt32?
  var sawConstantChargeVoltageMaximum = false
  var malformedConstantChargeVoltageMaximum = false
  var factoryInternalResistance: UInt32?
  var sawFactoryInternalResistance = false
  var malformedFactoryInternalResistance = false
  var chemistry: DeviceTreeBatteryChemistry?
  var sawChemistry = false
  var malformedChemistry = false
  var overVoltageThreshold: UInt32?
  var sawOverVoltageThreshold = false
  var malformedOverVoltageThreshold = false
  var rechargeVoltage: UInt32?
  var sawRechargeVoltage = false
  var malformedRechargeVoltage = false
  var trickleChargeCurrent: UInt32?
  var sawTrickleChargeCurrent = false
  var malformedTrickleChargeCurrent = false
  var prechargeUpperLimit: UInt32?
  var sawPrechargeUpperLimit = false
  var malformedPrechargeUpperLimit = false
  var resistanceTableOffset: UInt64?
  var resistanceTablePairs: UInt32 = 0
  var sawResistanceTable = false
  var malformedResistanceTable = false
  var ocvCelsiusOffset: UInt64?
  var ocvCelsiusCount: UInt32 = 0
  var sawOcvCelsius = false
  var malformedOcvCelsius = false
  var operatingRange: DeviceTreeBatteryTemperatureRange?
  var sawOperatingRange = false
  var malformedOperatingRange = false
  var ambientRange: DeviceTreeBatteryTemperatureRange?
  var sawAmbientRange = false
  var malformedAmbientRange = false
  var alertRange: DeviceTreeBatteryTemperatureRange?
  var sawAlertRange = false
  var malformedAlertRange = false

  init() {}

  var malformed: Bool {
    malformedVoltageMinimum || malformedVoltageMaximum || malformedEnergyFull
      || malformedChargeFull || malformedPrechargeCurrent
      || malformedChargeTerminationCurrent || malformedConstantChargeCurrentMaximum
      || malformedConstantChargeVoltageMaximum || malformedFactoryInternalResistance
      || malformedChemistry || malformedOverVoltageThreshold || malformedRechargeVoltage
      || malformedTrickleChargeCurrent || malformedPrechargeUpperLimit
      || malformedResistanceTable || malformedOcvCelsius || malformedOperatingRange
      || malformedAmbientRange || malformedAlertRange
  }
}

/// Scratch for one open devicetree node in a power-supply scan.
///
/// Allocate and initialize one element for every level of node nesting the
/// input may have. The decoder owns the contents while scanning; callers must
/// not inspect or mutate them. Keeping this storage caller-pinned makes the
/// reader allocation-free without imposing a devicetree-depth limit.
public struct DeviceTreePowerSupplyScanFrame {
  var nameOffset: UInt64 = 0
  var nameLength: UInt64 = 0
  var enabled = true
  var sawStatus = false
  var malformedStatus = false
  var handle: UInt32?
  var sawHandle = false
  var malformedHandle = false
  var sawCompatible = false
  var malformedCompatible = false
  var battery = false
  var facts = DeviceTreePowerSupplyFacts()
  var monitor: UInt32?
  var sawMonitor = false
  var malformedMonitor = false
  var malformedOcv = false
  var ocvIndices: UInt64 = 0
  var ocvTableCount = 0
  var firstOcvTable = UInt32.max
  var lastOcvTable = UInt32.max

  public init() {}
}

/// One phandled node of a power-supply scan, in caller-pinned scratch.
///
/// Allocate and initialize one element for every node the input may carry.
/// Resolution of `monitored-battery` references scans this table rather than
/// rescanning the tree for a match, so reference cost is proportional to the
/// phandled population rather than the whole blob.
public struct DeviceTreePowerSupplyHandleRow {
  var handle: UInt32 = 0
  var nameOffset: UInt64 = 0
  var nameLength: UInt64 = 0
  var battery = false
  var enabled = false

  public init() {}
}

private func powerSupplyProperty<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem, _ name: StaticString
) -> Bool {
  treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, name)
}

// DTSpec's exact status vocabulary. `fail-sss` carries a nonempty
// device-specific suffix after `fail-`; unknown strings are malformed
// firmware evidence, not another spelling of disabled.
private func powerSupplyStatusIsValid<Tree: ByteSource>(_ tree: Tree, _ item: FdtItem) -> Bool {
  if treeStatusIsOkay(tree, item) { return true }
  if treeBytesEqual(tree, at: item.valueAt, length: item.valueLength, "disabled", terminated: true)
    || treeBytesEqual(tree, at: item.valueAt, length: item.valueLength, "reserved", terminated: true)
    || treeBytesEqual(tree, at: item.valueAt, length: item.valueLength, "fail", terminated: true)
  {
    return true
  }
  guard item.valueLength >= 7, tree.byteAt(item.valueAt + item.valueLength - 1) == 0 else {
    return false
  }
  let prefix: StaticString = "fail-"
  for index in 0..<prefix.utf8CodeUnitCount {
    guard tree.byteAt(item.valueAt + UInt64(index)) == prefix.utf8Start[index] else { return false }
  }
  return true
}

// The exact `ocv-capacity-table-N` property name shape: the fixed prefix
// and one or more decimal digits with no leading zero, so two textually
// distinct names can never collide numerically. Three-state result: nil is
// "not a table property at all", .some(nil) is "table-shaped but malformed",
// and .some(index) is the exact index.
private func powerSupplyOcvIndex<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem
) -> UInt32?? {
  let prefix: StaticString = "ocv-capacity-table-"
  let count = prefix.utf8CodeUnitCount
  guard item.nameLength > UInt64(count) else { return nil }
  for index in 0..<count {
    guard tree.byteAt(item.nameAt + UInt64(index)) == prefix.utf8Start[index] else { return nil }
  }
  var index: UInt32 = 0
  var position = item.nameAt + UInt64(count)
  let end = item.nameAt + item.nameLength
  while position < end {
    let byte = tree.byteAt(position)
    guard byte >= 0x30, byte <= 0x39 else { return .some(nil) }
    guard index < 100_000_000 else { return .some(nil) }
    index = index &* 10 &+ UInt32(byte - 0x30)
    position += 1
  }
  if item.nameLength - UInt64(count) > 1,
    tree.byteAt(item.nameAt + UInt64(count)) == 0x30
  {
    return .some(nil)
  }
  return .some(index)
}

// Validate one open-circuit-voltage table value: a nonzero count of at most
// the binding's 100 voltage/capacity cell pairs, every capacity inside its
// percent range. The voltage cells are exact firmware facts and are neither
// reordered nor range-checked here.
private func powerSupplyOcvValueValid<Tree: ByteSource>(_ tree: Tree, _ item: FdtItem) -> Bool {
  guard item.valueLength != 0, item.valueLength & 7 == 0, item.valueLength / 8 <= 100
  else { return false }
  var position = item.valueAt + 4
  let end = item.valueAt + item.valueLength
  while position < end {
    guard treeCell(tree, at: position) <= 100 else { return false }
    position += 8
  }
  return true
}

// The exact single-string chemistry vocabulary of the battery binding.
private func powerSupplyChemistry<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem
) -> DeviceTreeBatteryChemistry? {
  if treeBytesEqual(
    tree, at: item.valueAt, length: item.valueLength, "nickel-cadmium", terminated: true)
  { return .nickelCadmium }
  if treeBytesEqual(
    tree, at: item.valueAt, length: item.valueLength, "nickel-metal-hydride", terminated: true)
  { return .nickelMetalHydride }
  if treeBytesEqual(
    tree, at: item.valueAt, length: item.valueLength, "lithium-ion", terminated: true)
  { return .lithiumIon }
  if treeBytesEqual(
    tree, at: item.valueAt, length: item.valueLength, "lithium-ion-polymer", terminated: true)
  { return .lithiumIonPolymer }
  if treeBytesEqual(
    tree, at: item.valueAt, length: item.valueLength, "lithium-ion-iron-phosphate",
    terminated: true)
  { return .lithiumIonIronPhosphate }
  if treeBytesEqual(
    tree, at: item.valueAt, length: item.valueLength, "lithium-ion-manganese-oxide",
    terminated: true)
  { return .lithiumIonManganeseOxide }
  return nil
}

// A temperature-range property is exactly two signed cells whose endpoints
// are ordered. Negative Celsius values arrive as two's-complement cells.
private func powerSupplyTemperatureRange<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem
) -> DeviceTreeBatteryTemperatureRange? {
  guard item.valueLength == 8 else { return nil }
  return DeviceTreeBatteryTemperatureRange(
    minimumCelsius: Int32(bitPattern: treeCell(tree, at: item.valueAt)),
    maximumCelsius: Int32(bitPattern: treeCell(tree, at: item.valueAt + 4)))
}

// Validate a resistance temperature table: a nonzero count of
// temperature/resistance-percent pairs. The percentage is exact firmware
// evidence and is not capped: cold cells may legitimately exceed the
// factory-resistance reference value.
private func powerSupplyResistanceTableValid(_ item: FdtItem) -> Bool {
  item.valueLength != 0 && item.valueLength & 7 == 0
}

// A Celsius array is a nonzero whole number of signed cells. Individual
// temperatures are exact firmware evidence and have no binding-imposed range.
private func powerSupplyCelsiusArrayValid(_ item: FdtItem) -> Bool {
  item.valueLength != 0 && item.valueLength & 3 == 0
}

// Scan one repeated-is-malformed battery string, range or table property.
private func scanPowerSupplyUnique<Value>(
  _ value: Value?, saw: inout Bool, malformed: inout Bool, store: inout Value?
) {
  guard !saw else {
    malformed = true
    return
  }
  saw = true
  guard let value else {
    malformed = true
    return
  }
  store = value
}

private func scanPowerSupplyFact(
  _ cell: UInt32?, saw: inout Bool, malformed: inout Bool, store: inout UInt32?
) {
  guard !saw else {
    malformed = true
    return
  }
  saw = true
  guard let cell else {
    malformed = true
    return
  }
  store = cell
}

// What one pass over the tree is asked to do beyond validating and
// counting. Exactly one pass records the phandle population; the later
// passes resolve and write.
private struct PowerSupplyScanMode {
  var recordHandles: UnsafeMutableBufferPointer<DeviceTreePowerSupplyHandleRow>?
  var resolveAgainst: (rows: UnsafeMutableBufferPointer<DeviceTreePowerSupplyHandleRow>, count: Int)?
  var batteries: UnsafeMutableBufferPointer<DeviceTreeBattery>?
  var ocvTables: UnsafeMutableBufferPointer<DeviceTreeBatteryOcvTable>?
  var monitors: UnsafeMutableBufferPointer<DeviceTreeMonitoredBattery>?
}

// Heap-sort the initialized leading handle rows by phandle at scan end.
// This is cold boot evidence processing, allocation-free and in place; the
// sorted table is what keeps every later monitored-battery resolution out of
// a scan of the machine's whole phandle population.
private func sortPowerSupplyHandleRows(
  _ rows: UnsafeMutableBufferPointer<DeviceTreePowerSupplyHandleRow>, count: Int
) {
  func siftDown(_ rootStart: Int, heapCount: Int) {
    var root = rootStart
    while true {
      var largest = root
      let left = root * 2 + 1
      let right = left + 1
      if left < heapCount, rows[largest].handle < rows[left].handle { largest = left }
      if right < heapCount, rows[largest].handle < rows[right].handle { largest = right }
      guard largest != root else { return }
      let temporary = rows[root]
      rows[root] = rows[largest]
      rows[largest] = temporary
      root = largest
    }
  }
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
    let temporary = rows[0]
    rows[0] = rows[heapCount]
    rows[heapCount] = temporary
    siftDown(0, heapCount: heapCount)
  }
}

// Resolve one monitor handle against the complete sorted phandle population.
// The reference is good only when it names an enabled simple-battery node.
private func powerSupplyResolve(
  _ handle: UInt32,
  _ rows: UnsafeMutableBufferPointer<DeviceTreePowerSupplyHandleRow>, count: Int
) -> DeviceTreePowerSupplyHandleRow? {
  var low = 0
  var high = count
  while low < high {
    let middle = low + (high - low) / 2
    let row = rows[middle]
    if row.handle == handle {
      guard row.battery, row.enabled else { return nil }
      return row
    }
    if row.handle < handle {
      low = middle + 1
    } else {
      high = middle
    }
  }
  return nil
}

// One pass over the immutable tree. Every pass validates the complete
// local evidence and counts rows identically; whether the pass also records
// handles, validates references or publishes rows is the mode. Validation
// completes in the first pass before any output byte is written, so failure
// never leaves a partial table.
private func scanDeviceTreePowerSupplies<Tree: ByteSource>(
  _ tree: Tree,
  mode: PowerSupplyScanMode,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreePowerSupplyScanFrame>
) -> Result<
  (tables: DeviceTreePowerSupplyTables, phandleCount: Int), DeviceTreePowerSupplyFailure
> {
  var c = openTree(tree)
  var depth = 0
  var batteryCount = 0
  var ocvCount = 0
  var monitorCount = 0
  var phandled = 0

  while !c.ended {
    let item = nextItem(tree, c: &c)
    guard !c.failed else { return .failure(.malformedTree) }
    switch item.token {
    case 1:
      guard depth < scratchNodes.count else { return .failure(.capacity) }
      scratchNodes[depth] = DeviceTreePowerSupplyScanFrame()
      scratchNodes[depth].nameOffset = item.nameAt
      scratchNodes[depth].nameLength = item.nameLength
      depth += 1

    case 3:
      guard depth != 0 else { return .failure(.malformedTree) }
      var frame = scratchNodes[depth - 1]
      let cell = treeOneCell(tree, item)
      if powerSupplyProperty(tree, item, "status") {
        guard !frame.sawStatus else { return .failure(.malformedTree) }
        frame.sawStatus = true
        frame.enabled = treeStatusIsOkay(tree, item)
        frame.malformedStatus = !powerSupplyStatusIsValid(tree, item)
      } else if powerSupplyProperty(tree, item, "phandle") {
        guard !frame.sawHandle else { return .failure(.malformedTree) }
        frame.sawHandle = true
        guard let handle = cell, handle != 0, handle != .max else {
          frame.malformedHandle = true
          scratchNodes[depth - 1] = frame
          continue
        }
        frame.handle = handle
      } else if powerSupplyProperty(tree, item, "compatible") {
        guard !frame.sawCompatible else { return .failure(.malformedTree) }
        frame.sawCompatible = true
        guard let battery = treeStringList(tree, item, holds: "simple-battery") else {
          frame.malformedCompatible = true
          scratchNodes[depth - 1] = frame
          continue
        }
        frame.battery = battery
      } else if powerSupplyProperty(tree, item, "monitored-battery") {
        guard !frame.sawMonitor else {
          frame.malformedMonitor = true
          scratchNodes[depth - 1] = frame
          continue
        }
        frame.sawMonitor = true
        guard let handle = cell, handle != 0, handle != .max else {
          frame.malformedMonitor = true
          scratchNodes[depth - 1] = frame
          continue
        }
        frame.monitor = handle
      } else if powerSupplyProperty(tree, item, "voltage-min-design-microvolt") {
        scanPowerSupplyFact(
          cell, saw: &frame.facts.sawVoltageMinimum,
          malformed: &frame.facts.malformedVoltageMinimum, store: &frame.facts.voltageMinimum)
      } else if powerSupplyProperty(tree, item, "voltage-max-design-microvolt") {
        scanPowerSupplyFact(
          cell, saw: &frame.facts.sawVoltageMaximum,
          malformed: &frame.facts.malformedVoltageMaximum, store: &frame.facts.voltageMaximum)
      } else if powerSupplyProperty(tree, item, "energy-full-design-microwatt-hours") {
        scanPowerSupplyFact(
          cell, saw: &frame.facts.sawEnergyFull,
          malformed: &frame.facts.malformedEnergyFull, store: &frame.facts.energyFull)
      } else if powerSupplyProperty(tree, item, "charge-full-design-microamp-hours") {
        scanPowerSupplyFact(
          cell, saw: &frame.facts.sawChargeFull,
          malformed: &frame.facts.malformedChargeFull, store: &frame.facts.chargeFull)
      } else if powerSupplyProperty(tree, item, "precharge-current-microamp") {
        scanPowerSupplyFact(
          cell, saw: &frame.facts.sawPrechargeCurrent,
          malformed: &frame.facts.malformedPrechargeCurrent,
          store: &frame.facts.prechargeCurrent)
      } else if powerSupplyProperty(tree, item, "charge-term-current-microamp") {
        scanPowerSupplyFact(
          cell, saw: &frame.facts.sawChargeTerminationCurrent,
          malformed: &frame.facts.malformedChargeTerminationCurrent,
          store: &frame.facts.chargeTerminationCurrent)
      } else if powerSupplyProperty(tree, item, "constant-charge-current-max-microamp") {
        scanPowerSupplyFact(
          cell, saw: &frame.facts.sawConstantChargeCurrentMaximum,
          malformed: &frame.facts.malformedConstantChargeCurrentMaximum,
          store: &frame.facts.constantChargeCurrentMaximum)
      } else if powerSupplyProperty(tree, item, "constant-charge-voltage-max-microvolt") {
        scanPowerSupplyFact(
          cell, saw: &frame.facts.sawConstantChargeVoltageMaximum,
          malformed: &frame.facts.malformedConstantChargeVoltageMaximum,
          store: &frame.facts.constantChargeVoltageMaximum)
      } else if powerSupplyProperty(tree, item, "factory-internal-resistance-micro-ohms") {
        scanPowerSupplyFact(
          cell, saw: &frame.facts.sawFactoryInternalResistance,
          malformed: &frame.facts.malformedFactoryInternalResistance,
          store: &frame.facts.factoryInternalResistance)
      } else if powerSupplyProperty(tree, item, "over-voltage-threshold-microvolt") {
        scanPowerSupplyFact(
          cell, saw: &frame.facts.sawOverVoltageThreshold,
          malformed: &frame.facts.malformedOverVoltageThreshold,
          store: &frame.facts.overVoltageThreshold)
      } else if powerSupplyProperty(tree, item, "re-charge-voltage-microvolt") {
        scanPowerSupplyFact(
          cell, saw: &frame.facts.sawRechargeVoltage,
          malformed: &frame.facts.malformedRechargeVoltage,
          store: &frame.facts.rechargeVoltage)
      } else if powerSupplyProperty(tree, item, "trickle-charge-current-microamp") {
        scanPowerSupplyFact(
          cell, saw: &frame.facts.sawTrickleChargeCurrent,
          malformed: &frame.facts.malformedTrickleChargeCurrent,
          store: &frame.facts.trickleChargeCurrent)
      } else if powerSupplyProperty(tree, item, "precharge-upper-limit-microvolt") {
        scanPowerSupplyFact(
          cell, saw: &frame.facts.sawPrechargeUpperLimit,
          malformed: &frame.facts.malformedPrechargeUpperLimit,
          store: &frame.facts.prechargeUpperLimit)
      } else if powerSupplyProperty(tree, item, "device-chemistry") {
        scanPowerSupplyUnique(
          powerSupplyChemistry(tree, item), saw: &frame.facts.sawChemistry,
          malformed: &frame.facts.malformedChemistry, store: &frame.facts.chemistry)
      } else if powerSupplyProperty(tree, item, "operating-range-celsius") {
        scanPowerSupplyUnique(
          powerSupplyTemperatureRange(tree, item), saw: &frame.facts.sawOperatingRange,
          malformed: &frame.facts.malformedOperatingRange, store: &frame.facts.operatingRange)
      } else if powerSupplyProperty(tree, item, "ambient-celsius") {
        scanPowerSupplyUnique(
          powerSupplyTemperatureRange(tree, item), saw: &frame.facts.sawAmbientRange,
          malformed: &frame.facts.malformedAmbientRange, store: &frame.facts.ambientRange)
      } else if powerSupplyProperty(tree, item, "alert-celsius") {
        scanPowerSupplyUnique(
          powerSupplyTemperatureRange(tree, item), saw: &frame.facts.sawAlertRange,
          malformed: &frame.facts.malformedAlertRange, store: &frame.facts.alertRange)
      } else if powerSupplyProperty(tree, item, "resistance-temp-table") {
        guard !frame.facts.sawResistanceTable else {
          frame.facts.malformedResistanceTable = true
          scratchNodes[depth - 1] = frame
          continue
        }
        frame.facts.sawResistanceTable = true
        guard powerSupplyResistanceTableValid(item) else {
          frame.facts.malformedResistanceTable = true
          scratchNodes[depth - 1] = frame
          continue
        }
        frame.facts.resistanceTableOffset = item.valueAt
        frame.facts.resistanceTablePairs = UInt32(item.valueLength / 8)
      } else if powerSupplyProperty(tree, item, "ocv-capacity-celsius") {
        guard !frame.facts.sawOcvCelsius else {
          frame.facts.malformedOcvCelsius = true
          scratchNodes[depth - 1] = frame
          continue
        }
        frame.facts.sawOcvCelsius = true
        guard powerSupplyCelsiusArrayValid(item) else {
          frame.facts.malformedOcvCelsius = true
          scratchNodes[depth - 1] = frame
          continue
        }
        frame.facts.ocvCelsiusOffset = item.valueAt
        frame.facts.ocvCelsiusCount = UInt32(item.valueLength / 4)
      } else if let ocvIndex = powerSupplyOcvIndex(tree, item) {
        // Every table-shaped property is validated wherever it appears. The
        // row preserves the exact carrying node; whether that node is a
        // battery is composition's join, made against the battery rows by
        // immutable node identity.
        guard let index = ocvIndex, index < 64, powerSupplyOcvValueValid(tree, item)
        else {
          frame.malformedOcv = true
          scratchNodes[depth - 1] = frame
          continue
        }
        let bit = UInt64(1) << UInt64(index)
        if frame.ocvIndices & bit != 0 {
          frame.malformedOcv = true
          scratchNodes[depth - 1] = frame
          continue
        }
        frame.ocvIndices |= bit
        frame.ocvTableCount += 1
        guard UInt64(ocvCount) <= UInt64(UInt32.max) else { return .failure(.capacity) }
        let rowIndex = UInt32(ocvCount)
        if frame.firstOcvTable == UInt32.max { frame.firstOcvTable = rowIndex }
        if let ocvTables = mode.ocvTables {
          guard ocvCount < ocvTables.count else { return .failure(.capacity) }
          if frame.lastOcvTable != UInt32.max {
            let previousIndex = Int(frame.lastOcvTable)
            let previous = ocvTables[previousIndex]
            ocvTables[previousIndex] = DeviceTreeBatteryOcvTable(
              batteryNameOffset: previous.batteryNameOffset,
              batteryNameLength: previous.batteryNameLength,
              index: previous.index, tableOffset: previous.tableOffset,
              pairs: previous.pairs, nextOcvTable: rowIndex)
          }
          ocvTables.initializeElement(
            at: ocvCount,
            to: DeviceTreeBatteryOcvTable(
              batteryNameOffset: frame.nameOffset, batteryNameLength: frame.nameLength,
              index: index, tableOffset: item.valueAt,
              pairs: UInt32(item.valueLength / 8), nextOcvTable: UInt32.max))
        }
        frame.lastOcvTable = rowIndex
        ocvCount += 1
      }
      scratchNodes[depth - 1] = frame

    case 2:
      guard depth != 0 else { return .failure(.malformedTree) }
      let frame = scratchNodes[depth - 1]
      depth -= 1
      if frame.malformedStatus || frame.malformedHandle || frame.malformedCompatible {
        return .failure(.malformedTree)
      }
      if frame.malformedMonitor { return .failure(.malformedMonitor) }
      if frame.malformedOcv { return .failure(.malformedBattery) }
      if frame.battery {
        if frame.facts.malformed { return .failure(.malformedBattery) }
        if frame.facts.sawOcvCelsius {
          // The Celsius array is indexed exactly as the table suffixes are:
          // entry zero selects table zero. Sparse table numbering would make
          // entries for absent tables indistinguishable from a mis-indexed
          // table, so firmware carrying the selector must publish a dense
          // zero-based table set of the same count.
          let tableCount = frame.ocvTableCount
          let denseMask: UInt64
          if tableCount == 64 {
            denseMask = UInt64.max
          } else if tableCount == 0 {
            denseMask = 0
          } else {
            denseMask = (UInt64(1) << UInt64(tableCount)) - 1
          }
          guard tableCount != 0, frame.facts.ocvCelsiusCount == UInt32(tableCount),
            frame.ocvIndices == denseMask
          else { return .failure(.malformedBattery) }
        }
        if let batteries = mode.batteries {
          guard batteryCount < batteries.count else { return .failure(.capacity) }
          batteries.initializeElement(
            at: batteryCount,
            to: DeviceTreeBattery(
              nodeNameOffset: frame.nameOffset, nodeNameLength: frame.nameLength,
              handle: frame.handle ?? 0, enabled: frame.enabled,
              voltageMinimumMicrovolt: frame.facts.voltageMinimum,
              voltageMaximumMicrovolt: frame.facts.voltageMaximum,
              energyFullDesignMicrowattHours: frame.facts.energyFull,
              chargeFullDesignMicroampHours: frame.facts.chargeFull,
              prechargeCurrentMicroamp: frame.facts.prechargeCurrent,
              chargeTerminationCurrentMicroamp: frame.facts.chargeTerminationCurrent,
              constantChargeCurrentMaximumMicroamp: frame.facts.constantChargeCurrentMaximum,
              constantChargeVoltageMaximumMicrovolt: frame.facts.constantChargeVoltageMaximum,
              factoryInternalResistanceMicroohms: frame.facts.factoryInternalResistance,
              chemistry: frame.facts.chemistry,
              overVoltageThresholdMicrovolt: frame.facts.overVoltageThreshold,
              rechargeVoltageMicrovolt: frame.facts.rechargeVoltage,
              trickleChargeCurrentMicroamp: frame.facts.trickleChargeCurrent,
              prechargeUpperLimitMicrovolt: frame.facts.prechargeUpperLimit,
              resistanceTemperatureTableOffset: frame.facts.resistanceTableOffset,
              resistanceTemperaturePairs: frame.facts.resistanceTablePairs,
              ocvCapacityCelsiusOffset: frame.facts.ocvCelsiusOffset,
              ocvCapacityCelsiusCount: frame.facts.ocvCelsiusCount,
              firstOcvTable: frame.firstOcvTable,
              ocvTableCount: UInt32(frame.ocvTableCount),
              operatingRangeCelsius: frame.facts.operatingRange,
              ambientRangeCelsius: frame.facts.ambientRange,
              alertRangeCelsius: frame.facts.alertRange))
        }
        batteryCount += 1
      }
      if let monitor = frame.monitor {
        var resolved: DeviceTreePowerSupplyHandleRow?
        if let resolution = mode.resolveAgainst {
          guard let found = powerSupplyResolve(
            monitor, resolution.rows, count: resolution.count)
          else { return .failure(.malformedMonitor) }
          resolved = found
        }
        if let monitors = mode.monitors {
          guard monitorCount < monitors.count, let resolved else {
            return .failure(.capacity)
          }
          monitors.initializeElement(
            at: monitorCount,
            to: DeviceTreeMonitoredBattery(
              consumerNameOffset: frame.nameOffset, consumerNameLength: frame.nameLength,
              consumerHandle: frame.handle ?? 0, consumerEnabled: frame.enabled,
              batteryNameOffset: resolved.nameOffset, batteryNameLength: resolved.nameLength,
              batteryHandle: resolved.handle))
        }
        monitorCount += 1
      }
      if let recording = mode.recordHandles, let handle = frame.handle {
        guard phandled < recording.count else { return .failure(.capacity) }
        var row = DeviceTreePowerSupplyHandleRow()
        row.handle = handle
        row.nameOffset = frame.nameOffset
        row.nameLength = frame.nameLength
        row.battery = frame.battery
        row.enabled = frame.enabled
        recording[phandled] = row
        phandled += 1
      }

    default:
      continue
    }
  }
  guard depth == 0 else { return .failure(.malformedTree) }
  if let recording = mode.recordHandles {
    sortPowerSupplyHandleRows(recording, count: phandled)
    if phandled > 1 {
      for index in 1..<phandled where recording[index - 1].handle == recording[index].handle {
        return .failure(.malformedTree)
      }
    }
  }
  return .success(
    (
      DeviceTreePowerSupplyTables(
        batteryCount: batteryCount, ocvTableCount: ocvCount, monitorCount: monitorCount),
      phandled
    ))
}

/// Read devicetree power-supply evidence, in devicetree order.
///
/// `batteries` receives one initialized row per node whose `compatible`
/// string list holds `simple-battery`, with every design fact, chemistry,
/// temperature range, resistance table and Celsius selector preserved as the
/// exact value firmware published. `ocvTables` receives one row per
/// `ocv-capacity-table-N` property wherever one appears, keyed by the exact
/// carrying node. `monitors` receives one row per `monitored-battery`
/// property, its battery half resolved against the complete scan: a reference
/// that names no enabled `simple-battery` node is malformed firmware, because
/// a charger or gauge monitoring nothing is a wiring mistake composition must
/// not silently drop.
///
/// `scratchNodes` needs one element per level of node nesting and
/// `scratchHandles` one per phandled node the input may carry. The first
/// pass validates the complete immutable tree, records the phandle population
/// and heap-sorts that scratch by handle, the second validates every reference
/// by binary search, and only the third writes the already validated rows.
/// Every pass is linear in the tree, handle ordering costs n log n once at
/// boot, reference resolution is logarithmic in the phandled population, no
/// pass allocates, and failure leaves output storage untouched.
public func deviceTreePowerSupplies<Tree: ByteSource>(
  _ tree: Tree,
  batteries: UnsafeMutableBufferPointer<DeviceTreeBattery>,
  ocvTables: UnsafeMutableBufferPointer<DeviceTreeBatteryOcvTable>,
  monitors: UnsafeMutableBufferPointer<DeviceTreeMonitoredBattery>,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreePowerSupplyScanFrame>,
  scratchHandles: UnsafeMutableBufferPointer<DeviceTreePowerSupplyHandleRow>
) -> Result<DeviceTreePowerSupplyTables, DeviceTreePowerSupplyFailure> {
  var handleCount = 0
  var recording = PowerSupplyScanMode()
  recording.recordHandles = scratchHandles
  let recorded: DeviceTreePowerSupplyTables
  switch scanDeviceTreePowerSupplies(tree, mode: recording, scratchNodes: scratchNodes) {
  case .failure(let failure): return .failure(failure)
  case .success(let scan):
    recorded = scan.tables
    handleCount = scan.phandleCount
  }

  var validating = PowerSupplyScanMode()
  validating.resolveAgainst = (scratchHandles, handleCount)
  switch scanDeviceTreePowerSupplies(tree, mode: validating, scratchNodes: scratchNodes) {
  case .failure(let failure): return .failure(failure)
  case .success: break
  }

  guard recorded.batteryCount <= batteries.count,
    recorded.ocvTableCount <= ocvTables.count,
    recorded.monitorCount <= monitors.count
  else { return .failure(.capacity) }

  var writing = PowerSupplyScanMode()
  writing.resolveAgainst = (scratchHandles, handleCount)
  writing.batteries = batteries
  writing.ocvTables = ocvTables
  writing.monitors = monitors
  switch scanDeviceTreePowerSupplies(tree, mode: writing, scratchNodes: scratchNodes) {
  case .failure(let failure): return .failure(failure)
  case .success(let written):
    guard written.tables == recorded else { return .failure(.malformedTree) }
    return .success(written.tables)
  }
}
