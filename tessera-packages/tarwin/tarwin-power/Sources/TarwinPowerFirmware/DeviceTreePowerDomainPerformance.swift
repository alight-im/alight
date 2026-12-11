import KCore
import TarwinBoot

// Devicetree power-domain performance tables and child-domain identifiers.
// A power-domain provider's `operating-points-v2` property associates the
// performance domains it controls with generic operating-point tables, while
// `power-domains-child-ids` gives the provider-specific identifier of each
// child power domain in its own `power-domains` property. These rows preserve
// that evidence exactly; they do not infer a voltage, frequency or power
// transition, nor do they choose how table entries map to provider domain
// specifiers.

/// The phandle identity of one node compatible with `operating-points-v2`.
///
/// Rows are sorted by nonzero `phandle` or legacy `linux,phandle`. Table nodes
/// without a handle cannot be named by a power-domain provider and are not part
/// of this output.
/// Node-name bytes remain in the immutable tree; `enabled` is false when the
/// table node itself is disabled. A disabled table may be visible as firmware
/// evidence, but an enabled power-domain provider may not reference it.
public struct DeviceTreeOperatingPointTableIdentity: Equatable, Sendable {
  public let nodeNameOffset: UInt64
  public let nodeNameLength: UInt64
  public let handle: UInt32
  public let enabled: Bool

  public init(
    nodeNameOffset: UInt64, nodeNameLength: UInt64, handle: UInt32, enabled: Bool
  ) {
    self.nodeNameOffset = nodeNameOffset
    self.nodeNameLength = nodeNameLength
    self.handle = handle
    self.enabled = enabled
  }

  /// Whether the table node is named `name` in `tree`.
  public func isNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: nodeNameOffset, length: nodeNameLength, name)
  }
}

/// One phandle entry in a power-domain provider's `operating-points-v2`.
///
/// Rows are in tree order of providers and in property order inside each
/// provider. `referenceIndex` is that per-property ordinal and
/// `referenceOffset` the immutable byte offset of the table phandle cell.
/// `powerDomainCells` is the provider's exact `#power-domain-cells` width so
/// a composition can join the row with the generic power-domain provider row
/// without rereading the tree.
public struct DeviceTreePowerDomainPerformanceReference: Equatable, Sendable {
  public let providerNameOffset: UInt64
  public let providerNameLength: UInt64
  public let providerHandle: UInt32
  public let powerDomainCells: UInt32
  public let tableNameOffset: UInt64
  public let tableNameLength: UInt64
  public let tableHandle: UInt32
  public let referenceIndex: UInt32
  public let referenceOffset: UInt64

  public init(
    providerNameOffset: UInt64, providerNameLength: UInt64,
    providerHandle: UInt32, powerDomainCells: UInt32,
    tableNameOffset: UInt64, tableNameLength: UInt64, tableHandle: UInt32,
    referenceIndex: UInt32, referenceOffset: UInt64
  ) {
    self.providerNameOffset = providerNameOffset
    self.providerNameLength = providerNameLength
    self.providerHandle = providerHandle
    self.powerDomainCells = powerDomainCells
    self.tableNameOffset = tableNameOffset
    self.tableNameLength = tableNameLength
    self.tableHandle = tableHandle
    self.referenceIndex = referenceIndex
    self.referenceOffset = referenceOffset
  }

  /// Whether the provider node is named `name` in `tree`.
  public func providerIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: providerNameOffset, length: providerNameLength, name)
  }

  /// Whether the referenced operating-point table node is named `name` in
  /// `tree`.
  public func tableIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: tableNameOffset, length: tableNameLength, name)
  }
}

/// One `power-domains-child-ids` cell of a hierarchical power-domain provider.
///
/// `referenceIndex` is the ordinal of the provider's parent `power-domains`
/// reference to which this child identifier corresponds. The identifier is
/// opaque to the generic decoder: its meaning belongs to the parent provider's
/// binding and is interpreted only by machine composition. Rows are in tree
/// order of providers and in property order inside each provider.
public struct DeviceTreePowerDomainChildID: Equatable, Sendable {
  public let providerNameOffset: UInt64
  public let providerNameLength: UInt64
  public let providerHandle: UInt32
  public let powerDomainCells: UInt32
  public let referenceIndex: UInt32
  public let childID: UInt32
  public let valueOffset: UInt64

  public init(
    providerNameOffset: UInt64, providerNameLength: UInt64,
    providerHandle: UInt32, powerDomainCells: UInt32,
    referenceIndex: UInt32, childID: UInt32, valueOffset: UInt64
  ) {
    self.providerNameOffset = providerNameOffset
    self.providerNameLength = providerNameLength
    self.providerHandle = providerHandle
    self.powerDomainCells = powerDomainCells
    self.referenceIndex = referenceIndex
    self.childID = childID
    self.valueOffset = valueOffset
  }

  /// Whether the provider node is named `name` in `tree`.
  public func providerIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: providerNameOffset, length: providerNameLength, name)
  }
}

/// How much caller-pinned power-domain performance output a read filled.
public struct DeviceTreePowerDomainPerformanceTables: Equatable, Sendable {
  /// Initialized leading elements of the operating-point table output.
  public let tableCount: Int
  /// Initialized leading elements of the performance-reference output.
  public let referenceCount: Int
  /// Initialized leading elements of the child-identifier output.
  public let childIDCount: Int

  public init(tableCount: Int, referenceCount: Int, childIDCount: Int) {
    self.tableCount = tableCount
    self.referenceCount = referenceCount
    self.childIDCount = childIDCount
  }
}

/// Why power-domain performance associations could not be read.
public enum DeviceTreePowerDomainPerformanceFailure: UInt8, Equatable, Sendable, Error {
  /// The blob is not a well-formed flattened devicetree, a relevant property
  /// occurs twice in one node, a compatible string list is malformed, or a
  /// phandle property has an invalid shape or conflicting legacy values.
  case malformedTree = 1
  /// Two operating-point table nodes carry one nonzero phandle.
  case malformedTable = 2
  /// A provider's cells property is malformed or repeated, a provider
  /// performance reference names an unknown, invalid or disabled table, a
  /// single-domain provider does not carry exactly one table, child
  /// identifiers are malformed or inapplicable, their count differs from the
  /// provider's `power-domains` references, or the supplied power-domain link
  /// rows are inconsistent with this tree's consumer-node order or reference
  /// ordinals.
  case malformedReference = 3
  /// The caller's output or node-depth storage is too small.
  case capacity = 4
}

/// Scratch for one open devicetree node in a power-domain performance scan.
///
/// Allocate and initialize one element for every level of node nesting the
/// input may have. The decoder owns the contents while scanning; callers must
/// not inspect or mutate them. Keeping this storage caller-pinned makes the
/// reader allocation-free without imposing a devicetree-depth limit.
public struct DeviceTreePowerDomainPerformanceScanFrame {
  var nameOffset: UInt64 = 0
  var nameLength: UInt64 = 0
  var enabled = true
  var sawStatus = false
  var isTable = false
  var sawCompatible = false
  var handle: UInt32?
  var sawPhandle = false
  var sawLinuxPhandle = false
  var powerDomainCells: UInt32?
  var sawPowerDomainCells = false
  var operatingPointsOffset: UInt64 = 0
  var operatingPointsLength: UInt64 = 0
  var sawOperatingPoints = false
  var childIDsOffset: UInt64 = 0
  var childIDsLength: UInt64 = 0
  var sawChildIDs = false

  public init() {}
}

private struct PowerDomainPerformanceScanCounts {
  var tables = 0
  var references = 0
  var childIDs = 0
}

private func sortOperatingPointTableIdentities(
  _ rows: UnsafeMutableBufferPointer<DeviceTreeOperatingPointTableIdentity>, count: Int
) {
  guard count > 1 else { return }
  func before(
    _ left: DeviceTreeOperatingPointTableIdentity,
    _ right: DeviceTreeOperatingPointTableIdentity
  ) -> Bool {
    if left.handle != right.handle { return left.handle < right.handle }
    return left.nodeNameOffset < right.nodeNameOffset
  }
  func swap(_ first: Int, _ second: Int) {
    guard first != second else { return }
    let value = rows[first]
    rows[first] = rows[second]
    rows[second] = value
  }
  func siftDown(_ rootStart: Int, end: Int) {
    var root = rootStart
    while true {
      var child = root * 2 + 1
      guard child <= end else { return }
      if child + 1 <= end, before(rows[child], rows[child + 1]) { child += 1 }
      guard before(rows[root], rows[child]) else { return }
      swap(root, child)
      root = child
    }
  }
  var parent = (count - 2) / 2
  while true {
    siftDown(parent, end: count - 1)
    if parent == 0 { break }
    parent -= 1
  }
  var end = count - 1
  while end > 0 {
    swap(0, end)
    end -= 1
    siftDown(0, end: end)
  }
}

/// The table identity with a nonzero phandle, using the sorted initialized
/// prefix. `tables` is a slice of exactly the initialized table rows.
private func operatingPointTableIdentity(
  _ handle: UInt32, tables: UnsafeBufferPointer<DeviceTreeOperatingPointTableIdentity>
) -> DeviceTreeOperatingPointTableIdentity? {
  var low = 0
  var high = tables.count
  while low < high {
    let middle = (low + high) / 2
    if tables[middle].handle < handle {
      low = middle + 1
    } else {
      high = middle
    }
  }
  guard low < tables.count, tables[low].handle == handle else { return nil }
  return tables[low]
}

/// Validate one enabled provider's performance-table references and optionally
/// write their rows. The caller has already checked the property's cell shape.
private func writePowerDomainPerformanceReferences<Tree: ByteSource>(
  _ tree: Tree,
  frame: DeviceTreePowerDomainPerformanceScanFrame,
  tables: UnsafeBufferPointer<DeviceTreeOperatingPointTableIdentity>,
  into rows: UnsafeMutableBufferPointer<DeviceTreePowerDomainPerformanceReference>?,
  first: Int
) -> Result<Int, DeviceTreePowerDomainPerformanceFailure> {
  guard frame.operatingPointsLength % 4 == 0, frame.operatingPointsLength != 0 else {
    return .failure(.malformedReference)
  }
  let count = frame.operatingPointsLength / 4
  guard count <= UInt64(Int.max), count <= UInt64(UInt32.max) else {
    return .failure(.capacity)
  }
  if frame.powerDomainCells == 0, count != 1 { return .failure(.malformedReference) }

  var index = 0
  while UInt64(index) < count {
    let referenceOffset = frame.operatingPointsOffset + UInt64(index) * 4
    let handle = treeCell(tree, at: referenceOffset)
    guard handle != 0, handle != .max,
      let table = operatingPointTableIdentity(handle, tables: tables), table.enabled
    else { return .failure(.malformedReference) }
    if let rows {
      guard first + index < rows.count else { return .failure(.capacity) }
      rows.initializeElement(
        at: first + index,
        to: DeviceTreePowerDomainPerformanceReference(
          providerNameOffset: frame.nameOffset,
          providerNameLength: frame.nameLength,
          providerHandle: frame.handle ?? 0,
          powerDomainCells: frame.powerDomainCells ?? 0,
          tableNameOffset: table.nodeNameOffset,
          tableNameLength: table.nodeNameLength,
          tableHandle: table.handle,
          referenceIndex: UInt32(index),
          referenceOffset: referenceOffset))
    }
    index += 1
  }
  return .success(index)
}

/// Validate one enabled provider's child identifiers and optionally write
/// them. `powerDomainReferenceCount` is the exact number of phandle-led tuples
/// in the provider's `power-domains` property as proved by the generic link
/// decoder input.
private func writePowerDomainChildIDs<Tree: ByteSource>(
  _ tree: Tree,
  frame: DeviceTreePowerDomainPerformanceScanFrame,
  powerDomainReferenceCount: Int,
  into rows: UnsafeMutableBufferPointer<DeviceTreePowerDomainChildID>?,
  first: Int
) -> Result<Int, DeviceTreePowerDomainPerformanceFailure> {
  guard frame.childIDsLength % 4 == 0 else { return .failure(.malformedReference) }
  guard frame.powerDomainCells != 0 else { return .failure(.malformedReference) }
  let count = frame.childIDsLength / 4
  guard count <= UInt64(Int.max), count <= UInt64(UInt32.max) else {
    return .failure(.capacity)
  }
  guard count == UInt64(powerDomainReferenceCount) else {
    return .failure(.malformedReference)
  }

  var index = 0
  while UInt64(index) < count {
    let valueOffset = frame.childIDsOffset + UInt64(index) * 4
    if let rows {
      guard first + index < rows.count else { return .failure(.capacity) }
      rows.initializeElement(
        at: first + index,
        to: DeviceTreePowerDomainChildID(
          providerNameOffset: frame.nameOffset,
          providerNameLength: frame.nameLength,
          providerHandle: frame.handle ?? 0,
          powerDomainCells: frame.powerDomainCells ?? 0,
          referenceIndex: UInt32(index),
          childID: treeCell(tree, at: valueOffset),
          valueOffset: valueOffset))
    }
    index += 1
  }
  return .success(index)
}

/// Scan the tree once. The same parser counts or writes operating-point table
/// identities before sorted tables exist, then validates or writes provider
/// performance and child-identifier rows against those tables.
private func scanPowerDomainPerformanceSurface<Tree: ByteSource>(
  _ tree: Tree,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreePowerDomainPerformanceScanFrame>,
  writeTables: UnsafeMutableBufferPointer<DeviceTreeOperatingPointTableIdentity>?,
  resolveAgainst tables: UnsafeBufferPointer<DeviceTreeOperatingPointTableIdentity>?,
  powerDomainReferences: UnsafeBufferPointer<DeviceTreeFirmwareReference>?,
  writeReferences: UnsafeMutableBufferPointer<DeviceTreePowerDomainPerformanceReference>?,
  writeChildIDs: UnsafeMutableBufferPointer<DeviceTreePowerDomainChildID>?
) -> Result<PowerDomainPerformanceScanCounts, DeviceTreePowerDomainPerformanceFailure> {
  var c = openTree(tree)
  var depth = 0
  var counts = PowerDomainPerformanceScanCounts()
  var linkReferenceCursor = 0

  while !c.ended {
    let item = nextItem(tree, c: &c)
    guard !c.failed else { return .failure(.malformedTree) }
    switch item.token {
    case 1:
      guard depth < scratchNodes.count else { return .failure(.capacity) }
      scratchNodes[depth] = DeviceTreePowerDomainPerformanceScanFrame()
      scratchNodes[depth].nameOffset = item.nameAt
      scratchNodes[depth].nameLength = item.nameLength
      depth += 1

    case 3:
      guard depth != 0 else { return .failure(.malformedTree) }
      func named(_ name: StaticString) -> Bool {
        treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, name)
      }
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
      } else if named("phandle") || named("linux,phandle") {
        let linux = named("linux,phandle")
        if linux {
          guard !scratchNodes[depth - 1].sawLinuxPhandle else { return .failure(.malformedTree) }
          scratchNodes[depth - 1].sawLinuxPhandle = true
        } else {
          guard !scratchNodes[depth - 1].sawPhandle else { return .failure(.malformedTree) }
          scratchNodes[depth - 1].sawPhandle = true
        }
        guard let value = treeOneCell(tree, item), value != 0, value != .max,
          scratchNodes[depth - 1].handle == nil || scratchNodes[depth - 1].handle == value
        else { return .failure(.malformedTree) }
        scratchNodes[depth - 1].handle = value
      } else if named("#power-domain-cells") {
        guard !scratchNodes[depth - 1].sawPowerDomainCells,
          let cells = treeOneCell(tree, item)
        else { return .failure(.malformedReference) }
        scratchNodes[depth - 1].sawPowerDomainCells = true
        scratchNodes[depth - 1].powerDomainCells = cells
      } else if named("operating-points-v2") {
        guard !scratchNodes[depth - 1].sawOperatingPoints else {
          return .failure(.malformedTree)
        }
        scratchNodes[depth - 1].sawOperatingPoints = true
        scratchNodes[depth - 1].operatingPointsOffset = item.valueAt
        scratchNodes[depth - 1].operatingPointsLength = item.valueLength
      } else if named("power-domains-child-ids") {
        guard !scratchNodes[depth - 1].sawChildIDs else { return .failure(.malformedTree) }
        scratchNodes[depth - 1].sawChildIDs = true
        scratchNodes[depth - 1].childIDsOffset = item.valueAt
        scratchNodes[depth - 1].childIDsLength = item.valueLength
      }

    case 2:
      guard depth != 0 else { return .failure(.malformedTree) }
      let frame = scratchNodes[depth - 1]
      depth -= 1

      if frame.isTable, let handle = frame.handle {
        if let writeTables {
          guard counts.tables < writeTables.count else { return .failure(.capacity) }
          writeTables.initializeElement(
            at: counts.tables,
            to: DeviceTreeOperatingPointTableIdentity(
              nodeNameOffset: frame.nameOffset,
              nodeNameLength: frame.nameLength,
              handle: handle,
              enabled: frame.enabled))
        }
        counts.tables += 1
      }

      // Generic power-domain reference rows are in tree order. Consume the
      // contiguous prefix belonging to this closing node on every node, not
      // only on providers, so the cursor remains aligned with the scan.
      var powerDomainReferenceCount = 0
      if let powerDomainReferences {
        while linkReferenceCursor < powerDomainReferences.count,
          powerDomainReferences[linkReferenceCursor].consumerNameOffset == frame.nameOffset
        {
          let reference = powerDomainReferences[linkReferenceCursor]
          guard reference.consumerNameLength == frame.nameLength,
            reference.referenceIndex == UInt32(powerDomainReferenceCount)
          else { return .failure(.malformedReference) }
          powerDomainReferenceCount += 1
          linkReferenceCursor += 1
        }
        if !frame.enabled, powerDomainReferenceCount != 0 {
          return .failure(.malformedReference)
        }
      }

      if frame.enabled, frame.sawChildIDs, frame.powerDomainCells == nil {
        return .failure(.malformedReference)
      }

      if frame.powerDomainCells != nil {
        // Property cell shape is malformed even in a disabled provider. Only
        // endpoint resolution and semantic cardinality are suppressed there,
        // matching the power-domain idle-state decoder's treatment of unusable
        // provider evidence.
        if frame.sawOperatingPoints,
          frame.operatingPointsLength == 0 || frame.operatingPointsLength % 4 != 0
        {
          return .failure(.malformedReference)
        }
        if frame.sawChildIDs, frame.childIDsLength % 4 != 0 {
          return .failure(.malformedReference)
        }

        if frame.enabled, let resolvedTables = tables {
          if frame.sawOperatingPoints {
            switch writePowerDomainPerformanceReferences(
              tree, frame: frame, tables: resolvedTables, into: writeReferences,
              first: counts.references)
            {
            case .failure(let failure): return .failure(failure)
            case .success(let count):
              let (sum, overflow) = counts.references.addingReportingOverflow(count)
              guard !overflow else { return .failure(.capacity) }
              counts.references = sum
            }
          }
          if frame.sawChildIDs {
            switch writePowerDomainChildIDs(
              tree, frame: frame, powerDomainReferenceCount: powerDomainReferenceCount,
              into: writeChildIDs, first: counts.childIDs)
            {
            case .failure(let failure): return .failure(failure)
            case .success(let count):
              let (sum, overflow) = counts.childIDs.addingReportingOverflow(count)
              guard !overflow else { return .failure(.capacity) }
              counts.childIDs = sum
            }
          }
        }
      }
    default:
      break
    }
  }
  if let powerDomainReferences, linkReferenceCursor != powerDomainReferences.count {
    return .failure(.malformedReference)
  }
  return .success(counts)
}

/// Read power-domain operating-point associations and child-domain identifiers.
///
/// Every phandle-carrying node compatible with `operating-points-v2` is written
/// to `tables`, sorted by handle. For each enabled power-domain provider,
/// `operating-points-v2` entries are validated against enabled table rows and
/// written in property order. A provider with `#power-domain-cells` equal to
/// zero is a single power domain and must carry exactly one table reference;
/// the binding does not determine the number of table references of a
/// multi-domain provider, so those entries are preserved without inventing a
/// count or domain-index mapping.
///
/// `powerDomainReferences` must be the initialized reference prefix returned
/// by `deviceTreePowerDomains` for the same immutable tree. The decoder checks
/// the input's tree-order positions and per-consumer ordinals while using that
/// exact evidence to count each hierarchical provider's parent
/// `power-domains` tuples without reparsing variable-width specifiers. When a
/// provider carries `power-domains-child-ids`, the provider must have nonzero
/// `#power-domain-cells` and the cell count must equal that reference count;
/// one opaque child-ID row is written per reference ordinal. The property is
/// malformed on an enabled node that is not a power-domain provider.
///
/// Disabled providers produce no reference or child-ID rows and do not
/// validate endpoints they cannot use, although malformed cell shapes remain
/// malformed. Disabled or unknown operating-point tables may not be referenced
/// by enabled providers. The tree is scanned a constant number of times and no
/// heap storage is allocated. `scratchNodes` needs one element per level of
/// node nesting. On failure the caller must discard every output byte.
public func deviceTreePowerDomainPerformance<Tree: ByteSource>(
  _ tree: Tree,
  powerDomainReferences: UnsafeBufferPointer<DeviceTreeFirmwareReference>,
  tables: UnsafeMutableBufferPointer<DeviceTreeOperatingPointTableIdentity>,
  references: UnsafeMutableBufferPointer<DeviceTreePowerDomainPerformanceReference>,
  childIDs: UnsafeMutableBufferPointer<DeviceTreePowerDomainChildID>,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreePowerDomainPerformanceScanFrame>
) -> Result<DeviceTreePowerDomainPerformanceTables, DeviceTreePowerDomainPerformanceFailure> {
  let tableCountScan = scanPowerDomainPerformanceSurface(
    tree, scratchNodes: scratchNodes,
    writeTables: nil as UnsafeMutableBufferPointer<DeviceTreeOperatingPointTableIdentity>?,
    resolveAgainst: nil as UnsafeBufferPointer<DeviceTreeOperatingPointTableIdentity>?,
    powerDomainReferences: nil as UnsafeBufferPointer<DeviceTreeFirmwareReference>?,
    writeReferences: nil as UnsafeMutableBufferPointer<DeviceTreePowerDomainPerformanceReference>?,
    writeChildIDs: nil as UnsafeMutableBufferPointer<DeviceTreePowerDomainChildID>?)
  let tableCount: Int
  switch tableCountScan {
  case .failure(let failure): return .failure(failure)
  case .success(let counts):
    guard counts.tables <= tables.count else { return .failure(.capacity) }
    tableCount = counts.tables
  }

  let tableWriteScan = scanPowerDomainPerformanceSurface(
    tree, scratchNodes: scratchNodes,
    writeTables: tables,
    resolveAgainst: nil as UnsafeBufferPointer<DeviceTreeOperatingPointTableIdentity>?,
    powerDomainReferences: nil as UnsafeBufferPointer<DeviceTreeFirmwareReference>?,
    writeReferences: nil as UnsafeMutableBufferPointer<DeviceTreePowerDomainPerformanceReference>?,
    writeChildIDs: nil as UnsafeMutableBufferPointer<DeviceTreePowerDomainChildID>?)
  switch tableWriteScan {
  case .failure(let failure): return .failure(failure)
  case .success(let counts):
    guard counts.tables == tableCount else { return .failure(.malformedTree) }
  }
  sortOperatingPointTableIdentities(tables, count: tableCount)
  if tableCount > 1 {
    for index in 1..<tableCount where tables[index].handle == tables[index - 1].handle {
      return .failure(.malformedTable)
    }
  }
  let initializedTables = UnsafeBufferPointer(start: tables.baseAddress, count: tableCount)

  let referenceCountScan = scanPowerDomainPerformanceSurface(
    tree, scratchNodes: scratchNodes,
    writeTables: nil as UnsafeMutableBufferPointer<DeviceTreeOperatingPointTableIdentity>?,
    resolveAgainst: initializedTables,
    powerDomainReferences: powerDomainReferences,
    writeReferences: nil as UnsafeMutableBufferPointer<DeviceTreePowerDomainPerformanceReference>?,
    writeChildIDs: nil as UnsafeMutableBufferPointer<DeviceTreePowerDomainChildID>?)
  let requiredReferences: Int
  let requiredChildIDs: Int
  switch referenceCountScan {
  case .failure(let failure): return .failure(failure)
  case .success(let counts):
    guard counts.references <= references.count, counts.childIDs <= childIDs.count else {
      return .failure(.capacity)
    }
    requiredReferences = counts.references
    requiredChildIDs = counts.childIDs
  }

  let writeScan = scanPowerDomainPerformanceSurface(
    tree, scratchNodes: scratchNodes,
    writeTables: nil as UnsafeMutableBufferPointer<DeviceTreeOperatingPointTableIdentity>?,
    resolveAgainst: initializedTables,
    powerDomainReferences: powerDomainReferences,
    writeReferences: references,
    writeChildIDs: childIDs)
  switch writeScan {
  case .failure(let failure): return .failure(failure)
  case .success(let counts):
    guard counts.references == requiredReferences, counts.childIDs == requiredChildIDs else {
      return .failure(.malformedReference)
    }
  }
  return .success(
    DeviceTreePowerDomainPerformanceTables(
      tableCount: tableCount, referenceCount: requiredReferences, childIDCount: requiredChildIDs))
}
