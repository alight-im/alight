import KCore
import TarwinBoot

// Devicetree operating-point dependency links. The OPP binding puts
// `required-opps` inside an operating-point node to state the minimum points
// other devices must hold while the source device uses that point. Those
// edges are power-management evidence: a frequency or performance transition
// is incomplete when its required interconnect, power-domain or sibling
// device point is not in force. This reader validates the namespace without
// choosing a transition ordering; machine composition still owns actuation.

/// One operating-point node of an `operating-points-v2` table.
///
/// Node and table names are not copied. Their offsets and lengths identify
/// bytes in the immutable flattened tree, so two nodes with the same text
/// remain distinct. Rows are sorted by nonzero `phandle` and then immutable
/// node identity, not by tree order. `handle` is zero when the point has no
/// phandle; such a point can be the source of dependencies but cannot be
/// their target. `enabled` is false when either the point or its table is
/// disabled. Frequency and bandwidth bytes remain in the tree:
/// `frequencyOffset` is the first byte of `opp-hz` and `frequencyCount` its
/// number of 64-bit entries, while the bandwidth positions and counts are the
/// exact 32-bit entries of `opp-peak-kBps` and `opp-avg-kBps`. The electrical
/// positions and counts are likewise the exact flattened cells of
/// `opp-microvolt`, `opp-microamp` and `opp-microwatt`; regulator grouping is
/// resolved only when composition supplies the machine's supply count. Named
/// electrical variants are separate immutable rows indexed by
/// `namedElectricalStart` and `namedElectricalCount`.
/// `clock-latency-ns`, `turbo-mode` and `opp-suspend` remain exact transition
/// evidence rather than a programming policy, and `tableShared` is the
/// containing table's exact `opp-shared` evidence. A point is malformed when it
/// carries no performance identity (`opp-hz`,
/// `opp-level` or `opp-peak-kBps`), when average bandwidth exists without
/// peak bandwidth, when the two bandwidth arrays do not cover the same number
/// of paths, or when electrical evidence repeats or exceeds the binding's
/// regulator cardinality.
public struct DeviceTreeOperatingPointNode: Equatable, Sendable {
  public let tableNameOffset: UInt64
  public let tableNameLength: UInt64
  public let nodeNameOffset: UInt64
  public let nodeNameLength: UInt64
  public let handle: UInt32
  public let frequencyOffset: UInt64
  public let frequencyCount: UInt32
  public let performanceLevel: UInt32?
  /// Absolute byte offset of the first 32-bit `opp-microvolt` cell in the
  /// immutable tree; zero when the point does not state the property.
  public let voltageOffset: UInt64
  /// Number of 32-bit `opp-microvolt` cells, zero when absent. The flattened
  /// property does not preserve whether firmware intended one target per
  /// supply or target/minimum/maximum triplets, so that grouping is resolved
  /// only when composition supplies the regulator count.
  public let voltageCount: UInt32
  /// Absolute byte offset of the first 32-bit `opp-microamp` cell in the
  /// immutable tree; zero when the point does not state the property.
  public let currentOffset: UInt64
  /// Number of 32-bit `opp-microamp` cells, zero when absent. Zero remains
  /// the binding's explicit not-required marker rather than a missing value.
  public let currentCount: UInt32
  /// Absolute byte offset of the first 32-bit `opp-microwatt` cell in the
  /// immutable tree; zero when the point does not state the property.
  public let powerOffset: UInt64
  /// Number of 32-bit `opp-microwatt` cells, zero when absent. Zero remains
  /// the binding's explicit not-required marker rather than a missing value.
  public let powerCount: UInt32
  /// Start of this point's rows in the decoder's named-electrical table.
  public let namedElectricalStart: Int
  /// Number of contiguous named `opp-microvolt-*`, `opp-microamp-*` and
  /// `opp-microwatt-*` property rows belonging to this point.
  public let namedElectricalCount: Int
  /// `clock-latency-ns`; zero when absent.
  public let transitionLatencyNS: UInt32
  /// `turbo-mode`: a point above what the device sustains.
  public let turbo: Bool
  /// `opp-suspend`: a point firmware wants in force across a suspend.
  public let suspend: Bool
  /// `opp-shared` on the containing table: its users share clock hardware and
  /// a performance write must be coordinated across them.
  public let tableShared: Bool
  public let supportedHardwareOffset: UInt64
  public let supportedHardwareCount: UInt32
  public let peakBandwidthOffset: UInt64
  public let peakBandwidthCount: UInt32
  public let averageBandwidthOffset: UInt64
  public let averageBandwidthCount: UInt32
  public let enabled: Bool

  public init(
    tableNameOffset: UInt64, tableNameLength: UInt64,
    nodeNameOffset: UInt64, nodeNameLength: UInt64,
    handle: UInt32, frequencyOffset: UInt64, frequencyCount: UInt32,
    performanceLevel: UInt32?, voltageOffset: UInt64 = 0, voltageCount: UInt32 = 0,
    currentOffset: UInt64 = 0, currentCount: UInt32 = 0,
    powerOffset: UInt64 = 0, powerCount: UInt32 = 0,
    namedElectricalStart: Int = 0, namedElectricalCount: Int = 0,
    transitionLatencyNS: UInt32 = 0, turbo: Bool = false, suspend: Bool = false,
    tableShared: Bool = false, supportedHardwareOffset: UInt64 = 0,
    supportedHardwareCount: UInt32 = 0, peakBandwidthOffset: UInt64 = 0,
    peakBandwidthCount: UInt32 = 0, averageBandwidthOffset: UInt64 = 0,
    averageBandwidthCount: UInt32 = 0, enabled: Bool
  ) {
    self.tableNameOffset = tableNameOffset
    self.tableNameLength = tableNameLength
    self.nodeNameOffset = nodeNameOffset
    self.nodeNameLength = nodeNameLength
    self.handle = handle
    self.frequencyOffset = frequencyOffset
    self.frequencyCount = frequencyCount
    self.performanceLevel = performanceLevel
    self.voltageOffset = voltageOffset
    self.voltageCount = voltageCount
    self.currentOffset = currentOffset
    self.currentCount = currentCount
    self.powerOffset = powerOffset
    self.powerCount = powerCount
    self.namedElectricalStart = namedElectricalStart
    self.namedElectricalCount = namedElectricalCount
    self.transitionLatencyNS = transitionLatencyNS
    self.turbo = turbo
    self.suspend = suspend
    self.tableShared = tableShared
    self.supportedHardwareOffset = supportedHardwareOffset
    self.supportedHardwareCount = supportedHardwareCount
    self.peakBandwidthOffset = peakBandwidthOffset
    self.peakBandwidthCount = peakBandwidthCount
    self.averageBandwidthOffset = averageBandwidthOffset
    self.averageBandwidthCount = averageBandwidthCount
    self.enabled = enabled
  }

  /// Whether the operating-point node is named `name` in `tree`.
  public func isNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: nodeNameOffset, length: nodeNameLength, name)
  }

  /// Whether the containing operating-point table is named `name` in `tree`.
  public func tableIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: tableNameOffset, length: tableNameLength, name)
  }

  /// Frequency entry `index` of `opp-hz`, or nil when out of range.
  public func frequencyHz<Tree: ByteSource>(_ tree: Tree, at index: UInt32) -> UInt64? {
    guard index < frequencyCount else { return nil }
    let at = frequencyOffset + UInt64(index) * 8
    return UInt64(treeCell(tree, at: at)) << 32 | UInt64(treeCell(tree, at: at + 4))
  }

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
  /// supplied the number of regulators the property covers. Zero is
  /// meaningful evidence: firmware uses it for a regulator whose current need
  /// not be programmed. Nil means the property is absent, its cardinality
  /// does not match the machine's supplies, or the supply index is outside
  /// that cardinality.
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
  /// supplied the number of regulators the property covers. Zero is
  /// meaningful evidence: firmware uses it for a regulator whose power need
  /// not be reported. Nil means the property is absent, its cardinality does
  /// not match the machine's supplies, or the supply index is outside that
  /// cardinality.
  public func powerMicrowatts<Tree: ByteSource>(
    _ tree: Tree, supply: Int, supplyCount: Int
  ) -> UInt32? {
    guard supplyCount > 0, supply >= 0, supply < supplyCount,
      Int(powerCount) == supplyCount
    else { return nil }
    return powerCell(tree, at: UInt32(supply))
  }

  /// Hardware bitfield entry `index` of `opp-supported-hw`, or nil when out of range.
  public func supportedHardwareCell<Tree: ByteSource>(_ tree: Tree, at index: UInt32) -> UInt32? {
    guard index < supportedHardwareCount else { return nil }
    return treeCell(tree, at: supportedHardwareOffset + UInt64(index) * 4)
  }

  /// Whether the point supports hardware masks under the platform's hierarchy.
  ///
  /// `masks` has one bitmask per hierarchy level. `opp-supported-hw` is a
  /// sequence of same-length subgroups; a subgroup matches when its bitwise
  /// AND with the machine mask is nonzero at every level, and the point
  /// matches when any subgroup does. A point without `opp-supported-hw` is
  /// unrestricted and returns true. Nil means the caller supplied no levels,
  /// more than the binding's four hierarchy levels, a hierarchy depth that
  /// does not divide the validated cell count, or a grouping with more than
  /// the binding's 32 subgroups.
  /// Composition must treat an unmatched point as unavailable even though
  /// `enabled` remains exact firmware status evidence.
  public func supportsHardware<Tree: ByteSource>(
    _ tree: Tree, masks: UnsafeBufferPointer<UInt32>, levels: Int
  ) -> Bool? {
    guard supportedHardwareCount != 0 else { return true }
    return operatingPointSupportsHardware(
      tree, offset: supportedHardwareOffset, cellCount: supportedHardwareCount,
      masks: masks, levels: levels)
  }

  /// Peak bandwidth entry `index` of `opp-peak-kBps`, or nil when out of range.
  public func peakBandwidthKBps<Tree: ByteSource>(_ tree: Tree, at index: UInt32) -> UInt32? {
    guard index < peakBandwidthCount else { return nil }
    return treeCell(tree, at: peakBandwidthOffset + UInt64(index) * 4)
  }

  /// Average bandwidth entry `index` of `opp-avg-kBps`, or nil when out of range.
  public func averageBandwidthKBps<Tree: ByteSource>(_ tree: Tree, at index: UInt32) -> UInt32? {
    guard index < averageBandwidthCount else { return nil }
    return treeCell(tree, at: averageBandwidthOffset + UInt64(index) * 4)
  }
}

/// One validated `required-opps` edge.
///
/// The edge runs from the operating point whose node carries the property to
/// the minimum operating point another device's table must hold. Rows are in
/// tree order of source points and in property order inside each source;
/// `referenceIndex` is that per-property ordinal and `referenceOffset` the
/// immutable byte offset of the target phandle cell. Node identity is copied
/// into the row so a composition does not need to bisect the point table to
/// attribute a dependency, while the phandles remain available for joining
/// with other firmware evidence.
public struct DeviceTreeOperatingPointDependency: Equatable, Sendable {
  public let sourceTableNameOffset: UInt64
  public let sourceTableNameLength: UInt64
  public let sourceNodeNameOffset: UInt64
  public let sourceNodeNameLength: UInt64
  public let sourceHandle: UInt32
  public let targetTableNameOffset: UInt64
  public let targetTableNameLength: UInt64
  public let targetNodeNameOffset: UInt64
  public let targetNodeNameLength: UInt64
  public let targetHandle: UInt32
  public let referenceIndex: UInt32
  public let referenceOffset: UInt64

  public init(
    sourceTableNameOffset: UInt64, sourceTableNameLength: UInt64,
    sourceNodeNameOffset: UInt64, sourceNodeNameLength: UInt64,
    sourceHandle: UInt32,
    targetTableNameOffset: UInt64, targetTableNameLength: UInt64,
    targetNodeNameOffset: UInt64, targetNodeNameLength: UInt64,
    targetHandle: UInt32, referenceIndex: UInt32, referenceOffset: UInt64
  ) {
    self.sourceTableNameOffset = sourceTableNameOffset
    self.sourceTableNameLength = sourceTableNameLength
    self.sourceNodeNameOffset = sourceNodeNameOffset
    self.sourceNodeNameLength = sourceNodeNameLength
    self.sourceHandle = sourceHandle
    self.targetTableNameOffset = targetTableNameOffset
    self.targetTableNameLength = targetTableNameLength
    self.targetNodeNameOffset = targetNodeNameOffset
    self.targetNodeNameLength = targetNodeNameLength
    self.targetHandle = targetHandle
    self.referenceIndex = referenceIndex
    self.referenceOffset = referenceOffset
  }

  /// Whether the source operating-point node is named `name` in `tree`.
  public func sourceIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: sourceNodeNameOffset, length: sourceNodeNameLength, name)
  }

  /// Whether the target operating-point node is named `name` in `tree`.
  public func targetIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: targetNodeNameOffset, length: targetNodeNameLength, name)
  }
}

/// How much caller-pinned output `deviceTreeOperatingPointDependencies` filled.
public struct DeviceTreeOperatingPointDependencyTables: Equatable, Sendable {
  /// Initialized leading elements of `points`.
  public let pointCount: Int
  /// Initialized leading elements of `dependencies`.
  public let dependencyCount: Int
  /// Initialized leading elements of `namedElectricals`.
  public let namedElectricalCount: Int

  public init(pointCount: Int, dependencyCount: Int, namedElectricalCount: Int = 0) {
    self.pointCount = pointCount
    self.dependencyCount = dependencyCount
    self.namedElectricalCount = namedElectricalCount
  }
}

/// Why devicetree operating-point dependencies could not be read.
public enum DeviceTreeOperatingPointDependencyFailure: UInt8, Equatable, Sendable, Error {
  /// The blob is not a well-formed flattened devicetree, or a node repeats a
  /// structural property such as `status` or `compatible`.
  case malformedTree = 1
  /// An operating-point table or point repeats or misshapes `opp-hz`,
  /// `opp-level`, `opp-microvolt`, `opp-microamp`, `opp-microwatt`,
  /// `clock-latency-ns`, `turbo-mode`, `opp-suspend`, `opp-shared`,
  /// `opp-supported-hw`, `opp-peak-kBps`, `opp-avg-kBps`, a named
  /// `opp-microvolt-*`, `opp-microamp-*` or `opp-microwatt-*` property,
  /// `phandle` or `required-opps`, nests a table in a table, or two enabled
  /// or disabled point nodes carry one nonzero phandle.
  case malformedPoint = 2
  /// An enabled source names no valid enabled target, names a target in its
  /// own table, repeats a target table in one property, or uses an invalid
  /// phandle.
  case malformedReference = 3
  /// The caller's point, dependency, scratch-dependency, node-depth or
  /// named-electrical storage is too small.
  case capacity = 4
}

/// Scratch for one open devicetree node in an operating-point scan.
///
/// Allocate and initialize one element for every level of node nesting the
/// input may have. The decoder owns the contents while scanning; callers must
/// not inspect or mutate them. Keeping this storage caller-pinned makes the
/// reader allocation-free without imposing a devicetree-depth limit.
public struct DeviceTreeOperatingPointScanFrame {
  var nameOffset: UInt64 = 0
  var nameLength: UInt64 = 0
  var enabled = true
  var sawStatus = false
  var isTable = false
  var sawCompatible = false
  var shared = false
  var sawShared = false
  var badShared = false
  var handle: UInt32?
  var sawPhandle = false
  var sawLinuxPhandle = false
  var frequencyOffset: UInt64 = 0
  var frequencyCount: UInt32 = 0
  var sawFrequency = false
  var performanceLevel: UInt32?
  var sawPerformanceLevel = false
  var voltageOffset: UInt64 = 0
  var voltageCount: UInt32 = 0
  var sawVoltage = false
  var currentOffset: UInt64 = 0
  var currentCount: UInt32 = 0
  var sawCurrent = false
  var powerOffset: UInt64 = 0
  var powerCount: UInt32 = 0
  var sawPower = false
  var namedElectricalStart = 0
  var namedElectricalCount = 0
  var transitionLatencyNS: UInt32 = 0
  var sawLatency = false
  var turbo = false
  var sawTurbo = false
  var suspend = false
  var sawSuspend = false
  var supportedHardwareOffset: UInt64 = 0
  var supportedHardwareCount: UInt32 = 0
  var sawSupportedHardware = false
  var peakBandwidthOffset: UInt64 = 0
  var peakBandwidthCount: UInt32 = 0
  var sawPeakBandwidth = false
  var averageBandwidthOffset: UInt64 = 0
  var averageBandwidthCount: UInt32 = 0
  var sawAverageBandwidth = false
  var requiredOffset: UInt64 = 0
  var requiredLength: UInt64 = 0
  var sawRequired = false

  public init() {}
}

private struct OperatingPointScanCounts {
  var points = 0
  var dependencies = 0
  var namedElectricals = 0
}

private func operatingPointPosition(
  _ frames: UnsafeMutableBufferPointer<DeviceTreeOperatingPointScanFrame>, depth: Int
) -> Bool {
  depth >= 2 && frames[depth - 2].isTable
}

private func sortOperatingPointDependencies(
  _ rows: UnsafeMutableBufferPointer<DeviceTreeOperatingPointDependency>,
  by before: (DeviceTreeOperatingPointDependency, DeviceTreeOperatingPointDependency) -> Bool
) {
  let count = rows.count
  guard count > 1 else { return }
  func siftDown(_ rootStart: Int, heapCount: Int) {
    var root = rootStart
    while true {
      var largest = root
      let left = root * 2 + 1
      let right = left + 1
      if left < heapCount, before(rows[largest], rows[left]) { largest = left }
      if right < heapCount, before(rows[largest], rows[right]) { largest = right }
      guard largest != root else { return }
      rows.swapAt(root, largest)
      root = largest
    }
  }
  var parent = (count - 2) / 2
  while true {
    siftDown(parent, heapCount: count)
    if parent == 0 { break }
    parent -= 1
  }
  var heapCount = count
  while heapCount > 1 {
    heapCount -= 1
    rows.swapAt(0, heapCount)
    siftDown(0, heapCount: heapCount)
  }
}

private func operatingPointNodeIndex(
  _ handle: UInt32, nodes: UnsafeBufferPointer<DeviceTreeOperatingPointNode>
) -> Int? {
  var low = 0
  var high = nodes.count
  while low < high {
    let middle = low + (high - low) / 2
    if nodes[middle].handle < handle {
      low = middle + 1
    } else {
      high = middle
    }
  }
  guard low < nodes.count, nodes[low].handle == handle else { return nil }
  return low
}

/// Validate and optionally write one enabled point's required references.
/// The written segment is sorted once by target table to enforce the binding's
/// one-reference-per-table rule, then sorted back into firmware property order.
private func writeOperatingPointRequirements<Tree: ByteSource>(
  _ tree: Tree, frame: DeviceTreeOperatingPointScanFrame,
  table: DeviceTreeOperatingPointScanFrame,
  nodes: UnsafeBufferPointer<DeviceTreeOperatingPointNode>,
  into rows: UnsafeMutableBufferPointer<DeviceTreeOperatingPointDependency>,
  first: Int
) -> Result<Int, DeviceTreeOperatingPointDependencyFailure> {
  let count = Int(frame.requiredLength / 4)
  guard first <= rows.count, count <= rows.count - first else { return .failure(.capacity) }
  var at = frame.requiredOffset
  var index = 0
  while index < count {
    let referenceOffset = at
    let handle = treeCell(tree, at: at)
    at += 4
    guard handle != 0, handle != .max,
      let targetIndex = operatingPointNodeIndex(handle, nodes: nodes)
    else { return .failure(.malformedReference) }
    let target = nodes[targetIndex]
    guard target.enabled, target.tableNameOffset != table.nameOffset else {
      return .failure(.malformedReference)
    }
    rows.initializeElement(
      at: first + index,
      to: DeviceTreeOperatingPointDependency(
        sourceTableNameOffset: table.nameOffset,
        sourceTableNameLength: table.nameLength,
        sourceNodeNameOffset: frame.nameOffset,
        sourceNodeNameLength: frame.nameLength,
        sourceHandle: frame.handle ?? 0,
        targetTableNameOffset: target.tableNameOffset,
        targetTableNameLength: target.tableNameLength,
        targetNodeNameOffset: target.nodeNameOffset,
        targetNodeNameLength: target.nodeNameLength,
        targetHandle: target.handle,
        referenceIndex: UInt32(index),
        referenceOffset: referenceOffset))
    index += 1
  }

  if count > 1 {
    let segment = UnsafeMutableBufferPointer(rebasing: rows[first..<first + count])
    sortOperatingPointDependencies(segment) {
      if $0.targetTableNameOffset != $1.targetTableNameOffset {
        return $0.targetTableNameOffset < $1.targetTableNameOffset
      }
      return $0.targetNodeNameOffset < $1.targetNodeNameOffset
    }
    for position in 1..<count
    where segment[position].targetTableNameOffset == segment[position - 1].targetTableNameOffset {
      return .failure(.malformedReference)
    }
    sortOperatingPointDependencies(segment) { $0.referenceIndex < $1.referenceIndex }
  }
  return .success(count)
}

/// Scan the tree once. When `writePoints` is present, point rows are written;
/// when `nodes` is present, enabled sources' dependencies are validated and
/// written. The two modes share one parser so the counting and writing passes
/// cannot diverge in how the namespace is recognized.
private func scanOperatingPointSurface<Tree: ByteSource>(
  _ tree: Tree,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeOperatingPointScanFrame>,
  writePoints: UnsafeMutableBufferPointer<DeviceTreeOperatingPointNode>?,
  namedElectricals: UnsafeMutableBufferPointer<DeviceTreeOperatingPointNamedElectrical>?,
  overwriteNamedElectricals: Bool,
  resolveAgainst nodes: UnsafeBufferPointer<DeviceTreeOperatingPointNode>?,
  writeDependencies: UnsafeMutableBufferPointer<DeviceTreeOperatingPointDependency>?
) -> Result<OperatingPointScanCounts, DeviceTreeOperatingPointDependencyFailure> {
  var c = openTree(tree)
  var depth = 0
  var counts = OperatingPointScanCounts()

  while !c.ended {
    let item = nextItem(tree, c: &c)
    guard !c.failed else { return .failure(.malformedTree) }
    switch item.token {
    case 1:
      guard depth < scratchNodes.count else { return .failure(.capacity) }
      scratchNodes[depth] = DeviceTreeOperatingPointScanFrame()
      scratchNodes[depth].nameOffset = item.nameAt
      scratchNodes[depth].nameLength = item.nameLength
      scratchNodes[depth].namedElectricalStart = counts.namedElectricals
      depth += 1

    case 3:
      guard depth != 0 else { return .failure(.malformedTree) }
      func named(_ name: StaticString) -> Bool {
        treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, name)
      }
      let point = operatingPointPosition(scratchNodes, depth: depth)
      if named("status") {
        guard !scratchNodes[depth - 1].sawStatus else { return .failure(.malformedTree) }
        scratchNodes[depth - 1].sawStatus = true
        scratchNodes[depth - 1].enabled = treeStatusIsOkay(tree, item)
      } else if named("compatible") {
        guard !scratchNodes[depth - 1].sawCompatible else { return .failure(.malformedTree) }
        scratchNodes[depth - 1].sawCompatible = true
        guard let holdsTable = treeStringList(tree, item, holds: "operating-points-v2") else {
          return .failure(.malformedTree)
        }
        scratchNodes[depth - 1].isTable = holdsTable
      } else if named("opp-shared") {
        // The boolean is presence-only. Whether repetition or a value is
        // malformed is decided when the node proves to be an OPP table;
        // outside one the name is implementation-specific evidence.
        scratchNodes[depth - 1].badShared =
          scratchNodes[depth - 1].badShared || scratchNodes[depth - 1].sawShared
          || item.valueLength != 0
        scratchNodes[depth - 1].sawShared = true
        scratchNodes[depth - 1].shared = true
      }
      guard point else { continue }

      if named("phandle") || named("linux,phandle") {
        let linux = named("linux,phandle")
        if linux {
          guard !scratchNodes[depth - 1].sawLinuxPhandle else { return .failure(.malformedPoint) }
        } else {
          guard !scratchNodes[depth - 1].sawPhandle else { return .failure(.malformedPoint) }
        }
        if linux {
          scratchNodes[depth - 1].sawLinuxPhandle = true
        } else {
          scratchNodes[depth - 1].sawPhandle = true
        }
        guard let value = treeOneCell(tree, item), value != 0, value != .max,
          scratchNodes[depth - 1].handle == nil || scratchNodes[depth - 1].handle == value
        else { return .failure(.malformedPoint) }
        scratchNodes[depth - 1].handle = value
      } else if named("opp-hz") {
        guard !scratchNodes[depth - 1].sawFrequency,
          item.valueLength != 0, item.valueLength % 8 == 0, item.valueLength / 8 <= 32
        else { return .failure(.malformedPoint) }
        scratchNodes[depth - 1].sawFrequency = true
        scratchNodes[depth - 1].frequencyOffset = item.valueAt
        scratchNodes[depth - 1].frequencyCount = UInt32(item.valueLength / 8)
      } else if named("opp-level") {
        guard !scratchNodes[depth - 1].sawPerformanceLevel, item.valueLength == 4 else {
          return .failure(.malformedPoint)
        }
        scratchNodes[depth - 1].sawPerformanceLevel = true
        scratchNodes[depth - 1].performanceLevel = treeCell(tree, at: item.valueAt)
      } else if named("opp-microvolt") {
        // The binding allows at most eight regulators, each a target or a
        // three-cell target/minimum/maximum group. Zero cells are exact
        // evidence here; resolution against the machine's supply count
        // decides whether they can become a regulator request.
        let voltageCells = item.valueLength / 4
        guard !scratchNodes[depth - 1].sawVoltage,
          item.valueLength != 0, item.valueLength % 4 == 0,
          voltageCells <= 8 || (voltageCells % 3 == 0 && voltageCells <= 24)
        else { return .failure(.malformedPoint) }
        scratchNodes[depth - 1].sawVoltage = true
        scratchNodes[depth - 1].voltageOffset = item.valueAt
        scratchNodes[depth - 1].voltageCount = UInt32(voltageCells)
      } else if named("opp-microamp") {
        // One current entry for each of at most eight regulators. Zero
        // entries are exact evidence and are not rejected.
        guard !scratchNodes[depth - 1].sawCurrent,
          item.valueLength != 0, item.valueLength % 4 == 0, item.valueLength / 4 <= 8
        else { return .failure(.malformedPoint) }
        scratchNodes[depth - 1].sawCurrent = true
        scratchNodes[depth - 1].currentOffset = item.valueAt
        scratchNodes[depth - 1].currentCount = UInt32(item.valueLength / 4)
      } else if named("opp-microwatt") {
        // One power entry for each of at most eight regulators. Zero entries
        // are exact not-required evidence and are not rejected.
        guard !scratchNodes[depth - 1].sawPower,
          item.valueLength != 0, item.valueLength % 4 == 0, item.valueLength / 4 <= 8
        else { return .failure(.malformedPoint) }
        scratchNodes[depth - 1].sawPower = true
        scratchNodes[depth - 1].powerOffset = item.valueAt
        scratchNodes[depth - 1].powerCount = UInt32(item.valueLength / 4)
      } else if let electricalKind = operatingPointNamedElectricalKind(tree, item),
        let namedRows = namedElectricals
      {
        switch appendOperatingPointNamedElectrical(
          tree, item, kind: electricalKind, into: namedRows,
          first: scratchNodes[depth - 1].namedElectricalStart,
          used: &counts.namedElectricals, overwrite: overwriteNamedElectricals)
        {
        case .written:
          scratchNodes[depth - 1].namedElectricalCount += 1
        case .malformed:
          return .failure(.malformedPoint)
        case .capacity:
          return .failure(.capacity)
        }
      } else if named("clock-latency-ns") {
        guard !scratchNodes[depth - 1].sawLatency, let value = treeOneCell(tree, item)
        else { return .failure(.malformedPoint) }
        scratchNodes[depth - 1].sawLatency = true
        scratchNodes[depth - 1].transitionLatencyNS = value
      } else if named("turbo-mode") {
        // The boolean is presence-only; a repeated or valued property is
        // malformed in an operating-point node.
        guard !scratchNodes[depth - 1].sawTurbo, item.valueLength == 0
        else { return .failure(.malformedPoint) }
        scratchNodes[depth - 1].sawTurbo = true
        scratchNodes[depth - 1].turbo = true
      } else if named("opp-suspend") {
        guard !scratchNodes[depth - 1].sawSuspend, item.valueLength == 0
        else { return .failure(.malformedPoint) }
        scratchNodes[depth - 1].sawSuspend = true
        scratchNodes[depth - 1].suspend = true
      } else if named("opp-supported-hw") {
        // Thirty-two subgroups of at most four levels are 128 flattened
        // cells; the angular-bracket grouping itself is not preserved.
        guard !scratchNodes[depth - 1].sawSupportedHardware,
          item.valueLength != 0, item.valueLength % 4 == 0, item.valueLength / 4 <= 128
        else { return .failure(.malformedPoint) }
        scratchNodes[depth - 1].sawSupportedHardware = true
        scratchNodes[depth - 1].supportedHardwareOffset = item.valueAt
        scratchNodes[depth - 1].supportedHardwareCount = UInt32(item.valueLength / 4)
      } else if named("opp-peak-kBps") {
        guard !scratchNodes[depth - 1].sawPeakBandwidth,
          item.valueLength != 0, item.valueLength % 4 == 0, item.valueLength / 4 <= 32
        else { return .failure(.malformedPoint) }
        scratchNodes[depth - 1].sawPeakBandwidth = true
        scratchNodes[depth - 1].peakBandwidthOffset = item.valueAt
        scratchNodes[depth - 1].peakBandwidthCount = UInt32(item.valueLength / 4)
      } else if named("opp-avg-kBps") {
        guard !scratchNodes[depth - 1].sawAverageBandwidth,
          item.valueLength != 0, item.valueLength % 4 == 0, item.valueLength / 4 <= 32
        else { return .failure(.malformedPoint) }
        scratchNodes[depth - 1].sawAverageBandwidth = true
        scratchNodes[depth - 1].averageBandwidthOffset = item.valueAt
        scratchNodes[depth - 1].averageBandwidthCount = UInt32(item.valueLength / 4)
      } else if named("required-opps") {
        guard !scratchNodes[depth - 1].sawRequired,
          item.valueLength != 0, item.valueLength % 4 == 0
        else { return .failure(.malformedPoint) }
        scratchNodes[depth - 1].sawRequired = true
        scratchNodes[depth - 1].requiredOffset = item.valueAt
        scratchNodes[depth - 1].requiredLength = item.valueLength
      }

    case 2:
      guard depth != 0 else { return .failure(.malformedTree) }
      let point = operatingPointPosition(scratchNodes, depth: depth)
      let frame = scratchNodes[depth - 1]
      let table = point ? scratchNodes[depth - 2] : DeviceTreeOperatingPointScanFrame()
      depth -= 1
      if frame.isTable, frame.badShared { return .failure(.malformedPoint) }
      guard point else { continue }
      guard !frame.isTable,
        frame.sawFrequency || frame.sawPerformanceLevel || frame.sawPeakBandwidth,
        frame.sawPeakBandwidth || !frame.sawAverageBandwidth,
        !frame.sawAverageBandwidth || frame.averageBandwidthCount == frame.peakBandwidthCount
      else {
        return .failure(.malformedPoint)
      }
      let enabled = frame.enabled && table.enabled

      if let writePoints {
        guard counts.points < writePoints.count else { return .failure(.capacity) }
        writePoints.initializeElement(
          at: counts.points,
          to: DeviceTreeOperatingPointNode(
            tableNameOffset: table.nameOffset, tableNameLength: table.nameLength,
            nodeNameOffset: frame.nameOffset, nodeNameLength: frame.nameLength,
            handle: frame.handle ?? 0,
            frequencyOffset: frame.frequencyOffset,
            frequencyCount: frame.frequencyCount,
            performanceLevel: frame.performanceLevel,
            voltageOffset: frame.voltageOffset,
            voltageCount: frame.voltageCount,
            currentOffset: frame.currentOffset,
            currentCount: frame.currentCount,
            powerOffset: frame.powerOffset,
            powerCount: frame.powerCount,
            namedElectricalStart: frame.namedElectricalStart,
            namedElectricalCount: frame.namedElectricalCount,
            transitionLatencyNS: frame.transitionLatencyNS,
            turbo: frame.turbo,
            suspend: frame.suspend,
            tableShared: table.shared,
            supportedHardwareOffset: frame.supportedHardwareOffset,
            supportedHardwareCount: frame.supportedHardwareCount,
            peakBandwidthOffset: frame.peakBandwidthOffset,
            peakBandwidthCount: frame.peakBandwidthCount,
            averageBandwidthOffset: frame.averageBandwidthOffset,
            averageBandwidthCount: frame.averageBandwidthCount,
            enabled: enabled))
      }
      counts.points += 1

      if enabled, frame.sawRequired, let nodes, let writeDependencies {
        switch writeOperatingPointRequirements(
          tree, frame: frame, table: table, nodes: nodes,
          into: writeDependencies, first: counts.dependencies)
        {
        case .failure(let failure): return .failure(failure)
        case .success(let count):
          let (sum, overflow) = counts.dependencies.addingReportingOverflow(count)
          guard !overflow else { return .failure(.capacity) }
          counts.dependencies = sum
        }
      }
    default:
      break
    }
  }
  return .success(counts)
}

/// Sort point rows by phandle, with handleless rows first and immutable node
/// identity breaking ties. Validation rejects duplicate nonzero handles after
/// this sort, so binary search never has to choose between two target nodes.
private func sortOperatingPointNodes(
  _ nodes: UnsafeMutableBufferPointer<DeviceTreeOperatingPointNode>
) {
  let count = nodes.count
  guard count > 1 else { return }
  func before(_ left: DeviceTreeOperatingPointNode, _ right: DeviceTreeOperatingPointNode) -> Bool {
    if left.handle != right.handle { return left.handle < right.handle }
    return left.nodeNameOffset < right.nodeNameOffset
  }
  func siftDown(_ rootStart: Int, heapCount: Int) {
    var root = rootStart
    while true {
      var largest = root
      let left = root * 2 + 1
      let right = left + 1
      if left < heapCount, before(nodes[largest], nodes[left]) { largest = left }
      if right < heapCount, before(nodes[largest], nodes[right]) { largest = right }
      guard largest != root else { return }
      nodes.swapAt(root, largest)
      root = largest
    }
  }
  var parent = (count - 2) / 2
  while true {
    siftDown(parent, heapCount: count)
    if parent == 0 { break }
    parent -= 1
  }
  var heapCount = count
  while heapCount > 1 {
    heapCount -= 1
    nodes.swapAt(0, heapCount)
    siftDown(0, heapCount: heapCount)
  }
}

/// Read every operating-point node and every enabled point's `required-opps`
/// edges from a flattened devicetree.
///
/// The point namespace is scanned a constant number of times and never
/// allocates. The first scans count and then write point rows; those rows are
/// sorted by phandle so forward references, duplicate nonzero handles and
/// unknown targets resolve by binary search rather than by rescans. A
/// validation pass then writes dependencies to `scratchDependencies` and
/// enforces the binding's rules before the final pass writes the immutable
/// output rows. Named electrical rows are collected by the count pass and
/// deterministically overwritten once by the point-writing pass; dependency
/// passes use the already validated namespace and do not rewrite them.
/// `scratchDependencies` must have at least `dependencies`'s
/// capacity and both dependency buffers must be distinct, pinned storage. On
/// failure no returned count publishes any prefix; callers discard all output.
///
/// A target must be an enabled operating-point node in another table. One
/// source property may name several devices but may not name two points of one
/// table, because that would not state one minimum requirement for that
/// device. Disabled source points produce no rows and their references are not
/// validated, matching the rest of the firmware-link surfaces. Frequency,
/// performance level and peak bandwidth are preserved as independent exact
/// identities; average bandwidth is valid only with peak bandwidth and the
/// same path count. Named electrical properties are exact immutable rows in
/// `namedElectricals`, contiguous per point; because silently dropping one
/// could choose the wrong electrical regime, insufficient storage is a
/// capacity failure rather than omission. `electricalEvidence` applies the
/// binding's per-point named/unnamed fallback independently for voltage,
/// current and power. Actuation and transition ordering remain machine
/// composition: this decoder reports exact firmware evidence, not a voltage,
/// frequency, bandwidth or power-domain programming sequence.
public func deviceTreeOperatingPointDependencies<Tree: ByteSource>(
  _ tree: Tree,
  points: UnsafeMutableBufferPointer<DeviceTreeOperatingPointNode>,
  dependencies: UnsafeMutableBufferPointer<DeviceTreeOperatingPointDependency>,
  scratchDependencies: UnsafeMutableBufferPointer<DeviceTreeOperatingPointDependency>,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeOperatingPointScanFrame>,
  namedElectricals: UnsafeMutableBufferPointer<DeviceTreeOperatingPointNamedElectrical> =
    UnsafeMutableBufferPointer(start: nil, count: 0)
) -> Result<DeviceTreeOperatingPointDependencyTables, DeviceTreeOperatingPointDependencyFailure> {
  guard scratchDependencies.count >= dependencies.count else { return .failure(.capacity) }

  let countScan = scanOperatingPointSurface(
    tree, scratchNodes: scratchNodes,
    writePoints: nil as UnsafeMutableBufferPointer<DeviceTreeOperatingPointNode>?,
    namedElectricals: namedElectricals, overwriteNamedElectricals: false,
    resolveAgainst: nil as UnsafeBufferPointer<DeviceTreeOperatingPointNode>?,
    writeDependencies: nil as UnsafeMutableBufferPointer<DeviceTreeOperatingPointDependency>?)
  let pointCount: Int
  let namedCount: Int
  switch countScan {
  case .failure(let failure): return .failure(failure)
  case .success(let counts):
    guard counts.points <= points.count else { return .failure(.capacity) }
    pointCount = counts.points
    namedCount = counts.namedElectricals
  }

  let pointWriteScan = scanOperatingPointSurface(
    tree, scratchNodes: scratchNodes,
    writePoints: points,
    namedElectricals: namedElectricals, overwriteNamedElectricals: true,
    resolveAgainst: nil as UnsafeBufferPointer<DeviceTreeOperatingPointNode>?,
    writeDependencies: nil as UnsafeMutableBufferPointer<DeviceTreeOperatingPointDependency>?)
  switch pointWriteScan {
  case .failure(let failure): return .failure(failure)
  case .success(let counts):
    guard counts.points == pointCount, counts.namedElectricals == namedCount else {
      return .failure(.malformedTree)
    }
  }

  let writtenPoints = UnsafeMutableBufferPointer(rebasing: points[0..<pointCount])
  sortOperatingPointNodes(writtenPoints)
  for index in writtenPoints.indices.dropFirst()
  where writtenPoints[index].handle != 0
    && writtenPoints[index].handle == writtenPoints[index - 1].handle
  {
    return .failure(.malformedPoint)
  }
  let sortedPoints = UnsafeBufferPointer(rebasing: points[0..<pointCount])

  let dependencyCountScan = scanOperatingPointSurface(
    tree, scratchNodes: scratchNodes,
    writePoints: nil as UnsafeMutableBufferPointer<DeviceTreeOperatingPointNode>?,
    namedElectricals: nil, overwriteNamedElectricals: false,
    resolveAgainst: sortedPoints,
    writeDependencies: scratchDependencies)
  let dependencyCount: Int
  switch dependencyCountScan {
  case .failure(let failure): return .failure(failure)
  case .success(let counts): dependencyCount = counts.dependencies
  }
  guard dependencyCount <= dependencies.count else { return .failure(.capacity) }

  let dependencyWriteScan = scanOperatingPointSurface(
    tree, scratchNodes: scratchNodes,
    writePoints: nil as UnsafeMutableBufferPointer<DeviceTreeOperatingPointNode>?,
    namedElectricals: nil, overwriteNamedElectricals: false,
    resolveAgainst: sortedPoints,
    writeDependencies: dependencies)
  switch dependencyWriteScan {
  case .failure(let failure): return .failure(failure)
  case .success(let counts):
    guard counts.dependencies == dependencyCount else { return .failure(.malformedTree) }
  }

  return .success(
    DeviceTreeOperatingPointDependencyTables(
      pointCount: pointCount, dependencyCount: dependencyCount,
      namedElectricalCount: namedCount))
}
