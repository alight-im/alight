import KCore
import TarwinBoot

// Devicetree regulator suspend-state subnodes. The parent regulator's scalar
// constraints describe normal operation; these rows describe exactly what
// firmware asks the rail to do in the binding's standby, mem and disk states.
// The decoder preserves that evidence and does not turn Linux's implementation
// choices (such as treating an absent default voltage as the minimum) into
// firmware facts.

/// Which standardized regulator suspend-state node a row came from.
public enum DeviceTreeRegulatorSuspendKind: UInt8, Equatable, Sendable {
  /// `regulator-state-standby`.
  case standby = 1
  /// `regulator-state-mem`.
  case mem = 2
  /// `regulator-state-disk`.
  case disk = 3
}

/// The on/off request of one regulator suspend state.
public enum DeviceTreeRegulatorSuspendEnable: UInt8, Equatable, Sendable {
  /// Neither `regulator-on-in-suspend` nor `regulator-off-in-suspend` is present.
  case unspecified = 0
  /// Firmware asks that the regulator remain or become enabled in the state.
  case on = 1
  /// Firmware asks that the regulator be disabled in the state.
  case off = 2
}

/// One validated `regulator-state-*` child node.
///
/// Node names are represented by offset and length in the immutable flattened
/// tree, so identities remain exact even when two nodes have the same text.
/// Numeric values are microvolts exactly as the binding names them. Optional
/// fields are nil when firmware omitted the property. In particular,
/// `suspendMicrovolts` is not defaulted here: the property is deprecated, the
/// binding does not make its absence a voltage request, and choosing the
/// minimum is regulator-driver policy rather than devicetree evidence.
public struct DeviceTreeRegulatorSuspendState: Equatable, Sendable {
  public let kind: DeviceTreeRegulatorSuspendKind
  public let regulatorNodeNameOffset: UInt64
  public let regulatorNodeNameLength: UInt64
  public let regulatorHandle: UInt32
  public let regulatorEnabled: Bool
  public let stateNodeNameOffset: UInt64
  public let stateNodeNameLength: UInt64
  public let stateEnabled: Bool
  public let enable: DeviceTreeRegulatorSuspendEnable
  public let minimumMicrovolts: UInt32?
  public let maximumMicrovolts: UInt32?
  public let suspendMicrovolts: UInt32?
  public let changeableInSuspend: Bool
  public let mode: UInt32?

  public init(
    kind: DeviceTreeRegulatorSuspendKind,
    regulatorNodeNameOffset: UInt64, regulatorNodeNameLength: UInt64,
    regulatorHandle: UInt32, regulatorEnabled: Bool,
    stateNodeNameOffset: UInt64, stateNodeNameLength: UInt64,
    stateEnabled: Bool, enable: DeviceTreeRegulatorSuspendEnable,
    minimumMicrovolts: UInt32?, maximumMicrovolts: UInt32?, suspendMicrovolts: UInt32?,
    changeableInSuspend: Bool, mode: UInt32?
  ) {
    self.kind = kind
    self.regulatorNodeNameOffset = regulatorNodeNameOffset
    self.regulatorNodeNameLength = regulatorNodeNameLength
    self.regulatorHandle = regulatorHandle
    self.regulatorEnabled = regulatorEnabled
    self.stateNodeNameOffset = stateNodeNameOffset
    self.stateNodeNameLength = stateNodeNameLength
    self.stateEnabled = stateEnabled
    self.enable = enable
    self.minimumMicrovolts = minimumMicrovolts
    self.maximumMicrovolts = maximumMicrovolts
    self.suspendMicrovolts = suspendMicrovolts
    self.changeableInSuspend = changeableInSuspend
    self.mode = mode
  }

  /// Whether the parent regulator node is named `name` in `tree`.
  public func regulatorIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(
      tree, at: regulatorNodeNameOffset, length: regulatorNodeNameLength, name)
  }
}

/// Why devicetree regulator suspend states could not be read.
public enum DeviceTreeRegulatorSuspendFailure: UInt8, Equatable, Sendable, Error {
  /// The blob is not a well-formed flattened devicetree, or a node repeats
  /// `status` or `phandle`.
  case malformedTree = 1
  /// A state node is outside a regulator, has a child, repeats a state or
  /// property, carries a property outside the binding, has a malformed value,
  /// asks to be both on and off, or contradicts its voltage range.
  case malformedState = 2
  /// The caller's output or node-depth storage is too small.
  case capacity = 3
}

/// Scratch for one open devicetree node in a suspend-state scan.
///
/// Allocate and initialize one element for every level of node nesting the
/// input may have. The decoder owns the contents while scanning; callers must
/// not inspect or mutate them. Keeping the storage caller-pinned makes the
/// reader allocation-free without imposing a devicetree-depth limit.
public struct DeviceTreeRegulatorSuspendScanFrame {
  var nameOffset: UInt64 = 0
  var nameLength: UInt64 = 0
  var enabled = true
  var sawStatus = false
  var handle: UInt32?
  var sawHandle = false
  var stateKind: DeviceTreeRegulatorSuspendKind?
  var sawStateKinds: UInt8 = 0
  var onInSuspend = false
  var offInSuspend = false
  var minimumMicrovolts: UInt32?
  var maximumMicrovolts: UInt32?
  var suspendMicrovolts: UInt32?
  var changeableInSuspend = false
  var sawChangeable = false
  var mode: UInt32?

  public init() {}
}

private func regulatorSuspendKind<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem
) -> DeviceTreeRegulatorSuspendKind? {
  if treeBytesEqual(
    tree, at: item.nameAt, length: item.nameLength, "regulator-state-standby")
  {
    return .standby
  }
  if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "regulator-state-mem") {
    return .mem
  }
  if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "regulator-state-disk") {
    return .disk
  }
  return nil
}

private func regulatorSuspendProperty<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem, _ name: StaticString
) -> Bool {
  treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, name)
}

private func readRegulatorSuspendCell<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem, into field: inout UInt32?
) -> DeviceTreeRegulatorSuspendFailure? {
  guard field == nil, let value = treeOneCell(tree, item) else { return .malformedState }
  field = value
  return nil
}

private func readRegulatorSuspendFlag(
  _ item: FdtItem, into field: inout Bool
) -> DeviceTreeRegulatorSuspendFailure? {
  guard item.valueLength == 0, !field else { return .malformedState }
  field = true
  return nil
}

/// Parse one property of a state node. The binding closes this node type:
/// unlike the extensible parent regulator namespace, a property it does not
/// name is malformed rather than future policy the kernel may ignore.
private func scanRegulatorSuspendProperty<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem,
  frame: inout DeviceTreeRegulatorSuspendScanFrame
) -> DeviceTreeRegulatorSuspendFailure? {
  if regulatorSuspendProperty(tree, item, "regulator-on-in-suspend") {
    return readRegulatorSuspendFlag(item, into: &frame.onInSuspend)
  }
  if regulatorSuspendProperty(tree, item, "regulator-off-in-suspend") {
    return readRegulatorSuspendFlag(item, into: &frame.offInSuspend)
  }
  if regulatorSuspendProperty(tree, item, "regulator-suspend-min-microvolt") {
    return readRegulatorSuspendCell(tree, item, into: &frame.minimumMicrovolts)
  }
  if regulatorSuspendProperty(tree, item, "regulator-suspend-max-microvolt") {
    return readRegulatorSuspendCell(tree, item, into: &frame.maximumMicrovolts)
  }
  if regulatorSuspendProperty(tree, item, "regulator-suspend-microvolt") {
    return readRegulatorSuspendCell(tree, item, into: &frame.suspendMicrovolts)
  }
  if regulatorSuspendProperty(tree, item, "regulator-changeable-in-suspend") {
    guard item.valueLength == 0, !frame.sawChangeable else { return .malformedState }
    frame.sawChangeable = true
    frame.changeableInSuspend = true
    return nil
  }
  if regulatorSuspendProperty(tree, item, "regulator-mode") {
    return readRegulatorSuspendCell(tree, item, into: &frame.mode)
  }
  return .malformedState
}

private func validRegulatorSuspendFrame(
  _ frame: DeviceTreeRegulatorSuspendScanFrame
) -> Bool {
  if frame.onInSuspend && frame.offInSuspend { return false }
  if let minimum = frame.minimumMicrovolts, let maximum = frame.maximumMicrovolts,
    minimum > maximum
  {
    return false
  }
  if let voltage = frame.suspendMicrovolts {
    if let minimum = frame.minimumMicrovolts, voltage < minimum { return false }
    if let maximum = frame.maximumMicrovolts, voltage > maximum { return false }
  }
  return true
}

private func suspendKindBit(_ kind: DeviceTreeRegulatorSuspendKind) -> UInt8 {
  switch kind {
  case .standby: return 1
  case .mem: return 2
  case .disk: return 4
  }
}

// One scan of the immutable tree. With `writeStates` nil it validates and
// counts only; the public caller repeats it with output storage after the
// whole table has validated, so failure never leaves a partial state table.
private func scanRegulatorSuspendStates<Tree: ByteSource>(
  _ tree: Tree,
  writeStates states: UnsafeMutableBufferPointer<DeviceTreeRegulatorSuspendState>?,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeRegulatorSuspendScanFrame>
) -> Result<Int, DeviceTreeRegulatorSuspendFailure> {
  var c = openTree(tree)
  var depth = 0
  var count = 0

  while !c.ended {
    let item = nextItem(tree, c: &c)
    guard !c.failed else { return .failure(.malformedTree) }
    switch item.token {
    case 1:
      if depth != 0, scratchNodes[depth - 1].stateKind != nil {
        return .failure(.malformedState)
      }
      guard depth < scratchNodes.count else { return .failure(.capacity) }
      scratchNodes[depth] = DeviceTreeRegulatorSuspendScanFrame()
      scratchNodes[depth].nameOffset = item.nameAt
      scratchNodes[depth].nameLength = item.nameLength
      scratchNodes[depth].stateKind = regulatorSuspendKind(tree, item)
      depth += 1

    case 3:
      guard depth != 0 else { return .failure(.malformedTree) }
      if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "status") {
        guard !scratchNodes[depth - 1].sawStatus else { return .failure(.malformedTree) }
        scratchNodes[depth - 1].sawStatus = true
        scratchNodes[depth - 1].enabled = treeStatusIsOkay(tree, item)
      } else if scratchNodes[depth - 1].stateKind != nil {
        if let failure = scanRegulatorSuspendProperty(
          tree, item, frame: &scratchNodes[depth - 1])
        {
          return .failure(failure)
        }
      } else if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "phandle") {
        guard !scratchNodes[depth - 1].sawHandle else { return .failure(.malformedTree) }
        scratchNodes[depth - 1].sawHandle = true
        guard let handle = treeOneCell(tree, item), handle != 0, handle != .max else {
          return .failure(.malformedTree)
        }
        scratchNodes[depth - 1].handle = handle
      }

    case 2:
      guard depth != 0 else { return .failure(.malformedTree) }
      let frame = scratchNodes[depth - 1]
      depth -= 1
      if let kind = frame.stateKind {
        guard depth != 0, scratchNodes[depth - 1].nameLength != 0,
          validRegulatorSuspendFrame(frame)
        else {
          return .failure(.malformedState)
        }
        let bit = suspendKindBit(kind)
        guard scratchNodes[depth - 1].sawStateKinds & bit == 0 else {
          return .failure(.malformedState)
        }
        scratchNodes[depth - 1].sawStateKinds |= bit
        let parent = scratchNodes[depth - 1]
        if let states {
          guard count < states.count else { return .failure(.capacity) }
          states.initializeElement(
            at: count,
            to: DeviceTreeRegulatorSuspendState(
              kind: kind,
              regulatorNodeNameOffset: parent.nameOffset,
              regulatorNodeNameLength: parent.nameLength,
              regulatorHandle: parent.handle ?? 0,
              regulatorEnabled: parent.enabled,
              stateNodeNameOffset: frame.nameOffset,
              stateNodeNameLength: frame.nameLength,
              stateEnabled: frame.enabled,
              enable: frame.onInSuspend ? .on : frame.offInSuspend ? .off : .unspecified,
              minimumMicrovolts: frame.minimumMicrovolts,
              maximumMicrovolts: frame.maximumMicrovolts,
              suspendMicrovolts: frame.suspendMicrovolts,
              changeableInSuspend: frame.changeableInSuspend,
              mode: frame.mode))
        }
        count += 1
      }

    default:
      break
    }
  }
  return .success(count)
}

/// Read every regulator suspend-state subnode in tree order.
///
/// `states` receives one initialized row per `regulator-state-standby`,
/// `regulator-state-mem` or `regulator-state-disk` node, up to the returned
/// count. The parent regulator need not carry a phandle; handle zero means it
/// has none. Disabled parent regulators and disabled state nodes are still
/// reported with their exact enabled bits, just as the constraint decoder
/// keeps disabled rails visible, because hot-plug and board policy decide
/// whether that evidence is active. A duplicated state kind under one parent,
/// contradictory on/off requests, an inverted voltage range, an explicit
/// suspend voltage outside that range, a nested child or any property outside
/// the binding fail the whole read.
///
/// `scratchNodes` needs one element per level of node nesting. The first pass
/// validates and counts the complete immutable tree before any output byte is
/// written; the second pass writes the already validated rows. Both passes
/// are linear, neither allocates, and failure leaves output storage untouched.
public func deviceTreeRegulatorSuspendStates<Tree: ByteSource>(
  _ tree: Tree,
  into states: UnsafeMutableBufferPointer<DeviceTreeRegulatorSuspendState>,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeRegulatorSuspendScanFrame>
) -> Result<Int, DeviceTreeRegulatorSuspendFailure> {
  let countScan = scanRegulatorSuspendStates(
    tree,
    writeStates: nil as UnsafeMutableBufferPointer<DeviceTreeRegulatorSuspendState>?,
    scratchNodes: scratchNodes)
  let required: Int
  switch countScan {
  case .failure(let failure): return .failure(failure)
  case .success(let count): required = count
  }
  guard required <= states.count else { return .failure(.capacity) }

  let writeScan = scanRegulatorSuspendStates(
    tree, writeStates: states, scratchNodes: scratchNodes)
  switch writeScan {
  case .failure(let failure): return .failure(failure)
  case .success(let count):
    guard count == required else { return .failure(.malformedTree) }
    return .success(count)
  }
}
