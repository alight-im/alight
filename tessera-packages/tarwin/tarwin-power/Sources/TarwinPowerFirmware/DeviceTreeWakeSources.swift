import KCore
import TarwinBoot

// Devicetree wake-source capability. `wakeup-source` is the firmware's exact
// statement that a device can ask the system to leave a low-power state. The
// decoder preserves which node said it and the node's exact enabled bit; it
// does not infer which interrupt or packet filter DeviceKit should register,
// because those facts belong to the device's own firmware description and
// machine composition.

/// One node carrying the standard `wakeup-source` boolean property.
///
/// Node identity is the immutable node-name position in the flattened tree,
/// exact even when two nodes have the same text. `handle` is the node's
/// nonzero `phandle`, or zero when it has none. `enabled` is the exact status
/// evidence: disabled nodes are reported rather than erased so a machine
/// composition can distinguish firmware that declares capability on an
/// inactive node from firmware that declares none.
public struct DeviceTreeWakeSource: Equatable, Sendable {
  /// Absolute byte offset of the node name in the immutable tree.
  public let nodeNameOffset: UInt64
  /// Byte length of the node name, excluding its NUL terminator.
  public let nodeNameLength: UInt64
  /// The node's nonzero `phandle`, or zero when it has none.
  public let handle: UInt32
  /// Whether the node has an `okay`/`ok` status or no status property.
  public let enabled: Bool

  public init(
    nodeNameOffset: UInt64, nodeNameLength: UInt64, handle: UInt32, enabled: Bool
  ) {
    self.nodeNameOffset = nodeNameOffset
    self.nodeNameLength = nodeNameLength
    self.handle = handle
    self.enabled = enabled
  }

  /// Whether the wake-capable node is named `name` in `tree`.
  public func nodeIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: nodeNameOffset, length: nodeNameLength, name)
  }
}

/// Why devicetree wake-source capability could not be read.
public enum DeviceTreeWakeSourceFailure: UInt8, Equatable, Sendable, Error {
  /// The blob is not a well-formed flattened devicetree, or a node repeats
  /// `status` or `phandle` or carries a malformed `phandle` value.
  case malformedTree = 1
  /// A `wakeup-source` property is repeated or has a nonempty value.
  case malformedWakeSource = 2
  /// The caller's output or node-depth storage is too small.
  case capacity = 3
}

/// Scratch for one open devicetree node in a wake-source scan.
///
/// Allocate and initialize one element for every level of node nesting the
/// input may have. The decoder owns the contents while scanning; callers must
/// not inspect or mutate them. Keeping this storage caller-pinned makes the
/// reader allocation-free without imposing a devicetree-depth limit.
public struct DeviceTreeWakeSourceScanFrame {
  var nameOffset: UInt64 = 0
  var nameLength: UInt64 = 0
  var enabled = true
  var sawStatus = false
  var malformedStatus = false
  var handle: UInt32?
  var sawHandle = false
  var malformedHandle = false
  var sawWakeSource = false
  var malformedWakeSource = false

  public init() {}
}

private func wakeSourceProperty<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem, _ name: StaticString
) -> Bool {
  treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, name)
}

// DTSpec's exact status vocabulary. `fail-sss` carries a nonempty
// device-specific suffix after `fail-`; unknown strings are malformed
// firmware evidence, not simply another spelling of disabled.
private func wakeSourceStatusIsValid<Tree: ByteSource>(_ tree: Tree, _ item: FdtItem) -> Bool {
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

// One scan of the immutable tree. With `writeSources` nil it validates and
// counts only; the public caller repeats it with output storage after the
// complete table has validated, so failure never leaves a partial table.
private func scanDeviceTreeWakeSources<Tree: ByteSource>(
  _ tree: Tree,
  writeSources sources: UnsafeMutableBufferPointer<DeviceTreeWakeSource>?,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeWakeSourceScanFrame>
) -> Result<Int, DeviceTreeWakeSourceFailure> {
  var c = openTree(tree)
  var depth = 0
  var count = 0

  while !c.ended {
    let item = nextItem(tree, c: &c)
    guard !c.failed else { return .failure(.malformedTree) }
    switch item.token {
    case 1:
      guard depth < scratchNodes.count else { return .failure(.capacity) }
      scratchNodes[depth] = DeviceTreeWakeSourceScanFrame()
      scratchNodes[depth].nameOffset = item.nameAt
      scratchNodes[depth].nameLength = item.nameLength
      depth += 1

    case 3:
      guard depth != 0 else { return .failure(.malformedTree) }
      if wakeSourceProperty(tree, item, "status") {
        guard !scratchNodes[depth - 1].sawStatus else { return .failure(.malformedTree) }
        scratchNodes[depth - 1].sawStatus = true
        scratchNodes[depth - 1].enabled = treeStatusIsOkay(tree, item)
        scratchNodes[depth - 1].malformedStatus = !wakeSourceStatusIsValid(tree, item)
      } else if wakeSourceProperty(tree, item, "phandle") {
        guard !scratchNodes[depth - 1].sawHandle else { return .failure(.malformedTree) }
        scratchNodes[depth - 1].sawHandle = true
        guard let handle = treeOneCell(tree, item), handle != 0, handle != .max else {
          scratchNodes[depth - 1].malformedHandle = true
          continue
        }
        scratchNodes[depth - 1].handle = handle
      } else if wakeSourceProperty(tree, item, "wakeup-source") {
        guard !scratchNodes[depth - 1].sawWakeSource else {
          scratchNodes[depth - 1].malformedWakeSource = true
          continue
        }
        scratchNodes[depth - 1].sawWakeSource = true
        scratchNodes[depth - 1].malformedWakeSource = item.valueLength != 0
      }

    case 2:
      guard depth != 0 else { return .failure(.malformedTree) }
      let frame = scratchNodes[depth - 1]
      depth -= 1
      if frame.malformedStatus || frame.malformedHandle { return .failure(.malformedTree) }
      if frame.malformedWakeSource { return .failure(.malformedWakeSource) }
      guard frame.sawWakeSource else { continue }
      if let sources {
        guard count < sources.count else { return .failure(.capacity) }
        sources.initializeElement(
          at: count,
          to: DeviceTreeWakeSource(
            nodeNameOffset: frame.nameOffset, nodeNameLength: frame.nameLength,
            handle: frame.handle ?? 0, enabled: frame.enabled))
      }
      count += 1

    default:
      break
    }
  }
  return .success(count)
}

/// Read every node carrying `wakeup-source`, in devicetree order.
///
/// `sources` receives one initialized row per property, up to the returned
/// count. The property is a DTSpec boolean and therefore must be empty;
/// duplication or a payload is malformed firmware input. Rows are exact
/// firmware evidence only. DeviceKit's registry, its interrupt decoding and
/// the board's suspend platform still decide which enabled device instance
/// may register a kernel wake source.
///
/// `scratchNodes` needs one element per level of node nesting. The first pass
/// validates and counts the complete immutable tree before any output byte is
/// written; the second pass writes the already validated rows. Both passes
/// are linear, neither allocates, and failure leaves output storage untouched.
public func deviceTreeWakeSources<Tree: ByteSource>(
  _ tree: Tree,
  into sources: UnsafeMutableBufferPointer<DeviceTreeWakeSource>,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeWakeSourceScanFrame>
) -> Result<Int, DeviceTreeWakeSourceFailure> {
  let countScan = scanDeviceTreeWakeSources(
    tree,
    writeSources: nil as UnsafeMutableBufferPointer<DeviceTreeWakeSource>?,
    scratchNodes: scratchNodes)
  let required: Int
  switch countScan {
  case .failure(let failure): return .failure(failure)
  case .success(let count): required = count
  }
  guard required <= sources.count else { return .failure(.capacity) }

  let writeScan = scanDeviceTreeWakeSources(tree, writeSources: sources, scratchNodes: scratchNodes)
  switch writeScan {
  case .failure(let failure): return .failure(failure)
  case .success(let count):
    guard count == required else { return .failure(.malformedTree) }
    return .success(count)
  }
}
