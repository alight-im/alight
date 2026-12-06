import KCore
import TarwinBoot

// Devicetree assigned-clock configuration. Consumer `clocks` links describe
// which clocks a device uses; the optional `assigned-clocks`,
// `assigned-clock-parents` and `assigned-clock-rates` properties describe the
// boot firmware's requested initial clock configuration. This reader keeps
// those two surfaces separate: it validates exact tuples and cardinalities,
// preserves variable-width specifiers by immutable-tree offset, and leaves the
// act of reparenting or programming a clock controller to machine composition.

/// One exact clock-provider endpoint in a flattened devicetree.
///
/// The specifier remains in immutable firmware storage. `specifierOffset` is
/// the absolute offset of its first big-endian cell and `specifierCells` is
/// the provider's `#clock-cells` width. A clock index is never invented or
/// truncated by this type.
public struct DeviceTreeClockEndpoint: Equatable, Sendable {
  /// The nonzero phandle of the clock provider firmware named.
  public let providerHandle: UInt32
  /// Absolute byte offset of the first big-endian specifier cell in the immutable tree.
  public let specifierOffset: UInt64
  /// Number of 32-bit specifier cells, exactly the provider's `#clock-cells` width.
  public let specifierCells: UInt32

  public init(providerHandle: UInt32, specifierOffset: UInt64, specifierCells: UInt32) {
    self.providerHandle = providerHandle
    self.specifierOffset = specifierOffset
    self.specifierCells = specifierCells
  }

  /// Cell `index` of the exact provider specifier, or nil when out of range.
  public func specifierCell<Tree: ByteSource>(_ tree: Tree, at index: UInt32) -> UInt32? {
    guard index < specifierCells else { return nil }
    return treeCell(tree, at: specifierOffset + UInt64(index) * 4)
  }
}

/// One row of a consumer node's `assigned-clocks` table.
///
/// `clock` is the clock being configured. `parentPropertyPresent` records
/// whether the node carried `assigned-clock-parents` at all; when it did and
/// the parallel entry is a nonzero endpoint, `parent` is that exact requested
/// parent. A zero parent entry is the binding's no-reparenting marker and is
/// represented as `parent == nil` with `parentPropertyPresent == true`.
/// `rateHz` is nil only when the node had no `assigned-clock-rates` property;
/// when present the cell is exact, so zero remains the binding's
/// no-rate-change marker rather than being erased.
///
/// Consumer node identity is the immutable node-name offset and length. Rows
/// are written in tree order and, within one consumer, in assigned-clock index
/// order.
public struct DeviceTreeAssignedClock: Equatable, Sendable {
  /// Absolute byte offset of the consumer node name in the immutable tree.
  public let consumerNameOffset: UInt64
  /// Byte length of the consumer node name, excluding its NUL terminator.
  public let consumerNameLength: UInt64
  /// Zero-based ordinal of the assignment inside the consumer's `assigned-clocks` property.
  public let index: UInt32
  /// The exact clock endpoint firmware asks to configure.
  public let clock: DeviceTreeClockEndpoint
  /// Whether `assigned-clock-parents` existed. If false, `parent == nil` means
  /// firmware supplied no parent list rather than explicitly asking for no reparenting.
  public let parentPropertyPresent: Bool
  /// The requested parent endpoint, or nil for the explicit zero no-reparenting
  /// marker and for an absent parent list; `parentPropertyPresent` distinguishes them.
  public let parent: DeviceTreeClockEndpoint?
  /// The requested rate in hertz, preserving zero as no rate change, or nil
  /// when the consumer has no `assigned-clock-rates` property.
  public let rateHz: UInt32?

  public init(
    consumerNameOffset: UInt64, consumerNameLength: UInt64, index: UInt32,
    clock: DeviceTreeClockEndpoint, parentPropertyPresent: Bool,
    parent: DeviceTreeClockEndpoint?, rateHz: UInt32?
  ) {
    self.consumerNameOffset = consumerNameOffset
    self.consumerNameLength = consumerNameLength
    self.index = index
    self.clock = clock
    self.parentPropertyPresent = parentPropertyPresent
    self.parent = parent
    self.rateHz = rateHz
  }

  /// Whether the consumer node is named `name` in `tree`.
  public func consumerIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: consumerNameOffset, length: consumerNameLength, name)
  }
}

/// Why devicetree assigned-clock configuration could not be read.
public enum DeviceTreeAssignedClockFailure: UInt8, Equatable, Sendable, Error {
  /// The blob is not a well-formed flattened devicetree, or a node repeats
  /// `status`.
  case malformedTree = 1
  /// An assignment property is repeated, truncated, present without
  /// `assigned-clocks`, names an unknown or disabled provider, has a malformed
  /// or mismatched tuple cardinality, or has a malformed rate list.
  case malformedAssignment = 2
  /// The caller's output or node-depth storage is too small.
  case capacity = 3
}

/// Scratch for one open devicetree node in an assigned-clock scan.
///
/// Allocate and initialize one element for every level of node nesting the
/// input may have. The decoder owns the contents while scanning; callers must
/// not inspect or mutate them. Keeping this storage caller-pinned makes the
/// reader allocation-free without imposing a devicetree-depth limit.
public struct DeviceTreeAssignedClockScanFrame {
  var nameOffset: UInt64 = 0
  var nameLength: UInt64 = 0
  var enabled = true
  var sawStatus = false
  var assignedAt: UInt64 = 0
  var assignedLength: UInt64 = 0
  var sawAssigned = false
  var parentsAt: UInt64 = 0
  var parentsLength: UInt64 = 0
  var sawParents = false
  var ratesAt: UInt64 = 0
  var ratesLength: UInt64 = 0
  var sawRates = false

  public init() {}
}

private func assignedClockProperty<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem, _ name: StaticString
) -> Bool {
  treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, name)
}

/// Count phandle/specifier tuples. With `allowZeroPhandle`, a one-cell zero
/// tuple is valid and carries no endpoint; this is the parent list's explicit
/// no-reparenting entry. `providers` must be the sorted initialized provider
/// prefix returned by `deviceTreeClocks`.
private func assignedClockTupleCount<Tree: ByteSource>(
  _ tree: Tree, at valueAt: UInt64, length valueLength: UInt64,
  providers: UnsafeBufferPointer<DeviceTreeFirmwareProvider>, allowZeroPhandle: Bool
) -> Int? {
  guard valueLength != 0, valueLength % 4 == 0 else { return nil }
  var at = valueAt
  let end = valueAt + valueLength
  var count = 0
  while at < end {
    guard end - at >= 4 else { return nil }
    let handle = treeCell(tree, at: at)
    at += 4
    if !(allowZeroPhandle && handle == 0) {
      guard handle != 0, handle != .max,
        let provider = linkProvider(handle, providers: providers), provider.enabled
      else { return nil }
      let cells = UInt64(provider.specifierCells)
      guard cells <= (end - at) / 4 else { return nil }
      at += cells * 4
    }
    let (next, overflow) = count.addingReportingOverflow(1)
    guard !overflow else { return nil }
    count = next
  }
  return count
}

/// Count the cells of a nonempty rate list.
private func assignedClockRateCount(length: UInt64) -> Int? {
  guard length != 0, length % 4 == 0, length / 4 <= UInt64(Int.max) else { return nil }
  return Int(length / 4)
}

/// Validate the assignment shape of one frame and return its row count.
private func assignedClockFrameCount<Tree: ByteSource>(
  _ tree: Tree, _ frame: DeviceTreeAssignedClockScanFrame,
  providers: UnsafeBufferPointer<DeviceTreeFirmwareProvider>
) -> Int? {
  if !frame.sawAssigned { return frame.sawParents || frame.sawRates ? nil : 0 }
  guard let count = assignedClockTupleCount(
    tree, at: frame.assignedAt, length: frame.assignedLength,
    providers: providers, allowZeroPhandle: false)
  else { return nil }
  if frame.sawParents {
    guard let parents = assignedClockTupleCount(
      tree, at: frame.parentsAt, length: frame.parentsLength,
      providers: providers, allowZeroPhandle: true), parents == count
    else { return nil }
  }
  if frame.sawRates {
    guard let rates = assignedClockRateCount(length: frame.ratesLength), rates == count
    else { return nil }
  }
  return count
}

/// Read the next endpoint of an already validated tuple list. Zero is legal
/// only in the parent list and returns no endpoint after consuming its one
/// marker cell.
private func readAssignedClockEndpoint<Tree: ByteSource>(
  _ tree: Tree, at cursor: inout UInt64,
  providers: UnsafeBufferPointer<DeviceTreeFirmwareProvider>, allowZeroPhandle: Bool
) -> DeviceTreeClockEndpoint? {
  let handle = treeCell(tree, at: cursor)
  cursor += 4
  if allowZeroPhandle && handle == 0 { return nil }
  guard let provider = linkProvider(handle, providers: providers) else {
    // The validation pass already proved this lookup on immutable input.
    return DeviceTreeClockEndpoint(providerHandle: 0, specifierOffset: 0, specifierCells: 0)
  }
  let endpoint = DeviceTreeClockEndpoint(
    providerHandle: handle, specifierOffset: cursor, specifierCells: provider.specifierCells)
  cursor += UInt64(provider.specifierCells) * 4
  return endpoint
}

/// Write the already validated rows of one frame. The returned count is the
/// number of output elements initialized.
private func writeAssignedClockFrame<Tree: ByteSource>(
  _ tree: Tree, _ frame: DeviceTreeAssignedClockScanFrame,
  providers: UnsafeBufferPointer<DeviceTreeFirmwareProvider>,
  into rows: UnsafeMutableBufferPointer<DeviceTreeAssignedClock>, first: Int
) -> Int {
  var clockCursor = frame.assignedAt
  var parentCursor = frame.parentsAt
  let count = assignedClockTupleCount(
    tree, at: frame.assignedAt, length: frame.assignedLength,
    providers: providers, allowZeroPhandle: false) ?? 0
  for index in 0..<count {
    let clock = readAssignedClockEndpoint(
      tree, at: &clockCursor, providers: providers, allowZeroPhandle: false)
    let parent = frame.sawParents
      ? readAssignedClockEndpoint(
        tree, at: &parentCursor, providers: providers, allowZeroPhandle: true)
      : nil
    let rate = frame.sawRates
      ? treeCell(tree, at: frame.ratesAt + UInt64(index) * 4)
      : nil
    rows.initializeElement(
      at: first + index,
      to: DeviceTreeAssignedClock(
        consumerNameOffset: frame.nameOffset, consumerNameLength: frame.nameLength,
        index: UInt32(index), clock: clock ?? DeviceTreeClockEndpoint(
          providerHandle: 0, specifierOffset: 0, specifierCells: 0),
        parentPropertyPresent: frame.sawParents, parent: parent, rateHz: rate))
  }
  return count
}

/// Scan the immutable tree once. With `writeRows` nil this pass validates and
/// counts only; with output storage it writes rows that the earlier counting
/// pass already proved fit. Failure before output publication is therefore
/// atomic at the public boundary.
private func scanAssignedClocks<Tree: ByteSource>(
  _ tree: Tree,
  providers: UnsafeBufferPointer<DeviceTreeFirmwareProvider>,
  writeRows rows: UnsafeMutableBufferPointer<DeviceTreeAssignedClock>?,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeAssignedClockScanFrame>
) -> Result<Int, DeviceTreeAssignedClockFailure> {
  var c = openTree(tree)
  var depth = 0
  var count = 0

  while !c.ended {
    let item = nextItem(tree, c: &c)
    guard !c.failed else { return .failure(.malformedTree) }
    switch item.token {
    case 1:
      guard depth < scratchNodes.count else { return .failure(.capacity) }
      scratchNodes[depth] = DeviceTreeAssignedClockScanFrame()
      scratchNodes[depth].nameOffset = item.nameAt
      scratchNodes[depth].nameLength = item.nameLength
      depth += 1

    case 3:
      guard depth != 0 else { return .failure(.malformedTree) }
      if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "status") {
        guard !scratchNodes[depth - 1].sawStatus else { return .failure(.malformedTree) }
        scratchNodes[depth - 1].sawStatus = true
        scratchNodes[depth - 1].enabled = treeStatusIsOkay(tree, item)
      } else if assignedClockProperty(tree, item, "assigned-clocks") {
        guard !scratchNodes[depth - 1].sawAssigned else { return .failure(.malformedAssignment) }
        scratchNodes[depth - 1].sawAssigned = true
        scratchNodes[depth - 1].assignedAt = item.valueAt
        scratchNodes[depth - 1].assignedLength = item.valueLength
      } else if assignedClockProperty(tree, item, "assigned-clock-parents") {
        guard !scratchNodes[depth - 1].sawParents else { return .failure(.malformedAssignment) }
        scratchNodes[depth - 1].sawParents = true
        scratchNodes[depth - 1].parentsAt = item.valueAt
        scratchNodes[depth - 1].parentsLength = item.valueLength
      } else if assignedClockProperty(tree, item, "assigned-clock-rates") {
        guard !scratchNodes[depth - 1].sawRates else { return .failure(.malformedAssignment) }
        scratchNodes[depth - 1].sawRates = true
        scratchNodes[depth - 1].ratesAt = item.valueAt
        scratchNodes[depth - 1].ratesLength = item.valueLength
      }

    case 2:
      guard depth != 0 else { return .failure(.malformedTree) }
      let frame = scratchNodes[depth - 1]
      depth -= 1
      guard frame.enabled else { continue }
      guard let rowsInFrame = assignedClockFrameCount(tree, frame, providers: providers)
      else { return .failure(.malformedAssignment) }
      if rowsInFrame != 0, let rows {
        guard rowsInFrame <= rows.count - count else { return .failure(.capacity) }
        let written = writeAssignedClockFrame(
          tree, frame, providers: providers, into: rows, first: count)
        guard written == rowsInFrame else { return .failure(.malformedAssignment) }
      }
      let (next, overflow) = count.addingReportingOverflow(rowsInFrame)
      guard !overflow else { return .failure(.capacity) }
      count = next

    default:
      break
    }
  }
  return .success(count)
}

/// Read every enabled consumer's assigned-clock boot configuration.
///
/// `providers` must be exactly the initialized provider prefix returned by a
/// successful `deviceTreeClocks` scan of the same immutable tree, still sorted
/// by phandle. Rows are written to the leading prefix of `rows` in tree order.
/// Every tuple of `assigned-clocks` must resolve to an enabled clock provider
/// using that provider's `#clock-cells` width. When either parallel property
/// exists it must have exactly one entry per assigned clock: parent tuples use
/// the same provider widths except that one zero cell is the binding's
/// no-reparenting marker, and rates are raw cells in hertz. Disabled consumers
/// produce no rows and do not validate provider targets, matching the ordinary
/// clock-link decoder.
///
/// The first pass validates and counts the complete immutable tree before any
/// output byte is written; the second pass writes the already validated rows.
/// Both passes are linear in the tree and tuple bytes, neither allocates, and
/// failure leaves output storage untouched. `scratchNodes` needs one element
/// per level of node nesting.
public func deviceTreeAssignedClocks<Tree: ByteSource>(
  _ tree: Tree,
  providers: UnsafeBufferPointer<DeviceTreeFirmwareProvider>,
  into rows: UnsafeMutableBufferPointer<DeviceTreeAssignedClock>,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeAssignedClockScanFrame>
) -> Result<Int, DeviceTreeAssignedClockFailure> {
  let countScan = scanAssignedClocks(
    tree, providers: providers,
    writeRows: nil as UnsafeMutableBufferPointer<DeviceTreeAssignedClock>?,
    scratchNodes: scratchNodes)
  let required: Int
  switch countScan {
  case .failure(let failure): return .failure(failure)
  case .success(let count): required = count
  }
  guard required <= rows.count else { return .failure(.capacity) }

  let writeScan = scanAssignedClocks(
    tree, providers: providers, writeRows: rows, scratchNodes: scratchNodes)
  switch writeScan {
  case .failure(let failure): return .failure(failure)
  case .success(let count):
    guard count == required else { return .failure(.malformedTree) }
    return .success(count)
  }
}
