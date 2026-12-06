import KCore
import TarwinBoot

// Devicetree regulator coupling. The properties are directed in the flattened
// tree, while the binding makes the electrical constraint reciprocal: every
// enabled coupling reference must resolve to an enabled regulator that names
// the consumer back, both sides must carry the same number of coupled
// regulators and the matching spread cells must agree. This is the same
// consistency rule Linux's regulator core applies, retained here as firmware
// validation rather than as a runtime coupling policy.

/// One directed `regulator-coupled-with` reference.
///
/// Rows are sorted by consumer phandle and then coupled phandle, not by tree
/// order, so reciprocal lookup and consumer lookup are binary searches. The
/// original property ordinal remains explicit in `referenceIndex`.
/// `referenceOffset` is the exact immutable-tree offset of the phandle cell;
/// no part of the firmware reference is copied or reinterpreted beyond the
/// validated 32-bit handle and matching spread cell.
public struct DeviceTreeRegulatorCoupling: Equatable, Sendable {
  public let consumerNodeNameOffset: UInt64
  public let consumerNodeNameLength: UInt64
  public let consumerHandle: UInt32
  public let coupledNodeNameOffset: UInt64
  public let coupledNodeNameLength: UInt64
  public let coupledHandle: UInt32
  public let referenceIndex: UInt32
  public let referenceOffset: UInt64
  public let maximumSpreadMicrovolts: UInt32

  public init(
    consumerNodeNameOffset: UInt64, consumerNodeNameLength: UInt64,
    consumerHandle: UInt32, coupledNodeNameOffset: UInt64,
    coupledNodeNameLength: UInt64, coupledHandle: UInt32,
    referenceIndex: UInt32, referenceOffset: UInt64,
    maximumSpreadMicrovolts: UInt32
  ) {
    self.consumerNodeNameOffset = consumerNodeNameOffset
    self.consumerNodeNameLength = consumerNodeNameLength
    self.consumerHandle = consumerHandle
    self.coupledNodeNameOffset = coupledNodeNameOffset
    self.coupledNodeNameLength = coupledNodeNameLength
    self.coupledHandle = coupledHandle
    self.referenceIndex = referenceIndex
    self.referenceOffset = referenceOffset
    self.maximumSpreadMicrovolts = maximumSpreadMicrovolts
  }

  /// Whether the consumer node is named `name` in `tree`.
  public func consumerIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(
      tree, at: consumerNodeNameOffset, length: consumerNodeNameLength, name)
  }

  /// Whether the coupled regulator node is named `name` in `tree`.
  public func coupledIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: coupledNodeNameOffset, length: coupledNodeNameLength, name)
  }
}

/// Why devicetree regulator couplings could not be read.
public enum DeviceTreeRegulatorCouplingFailure: UInt8, Equatable, Sendable, Error {
  /// The blob is not a well-formed flattened devicetree, or a node repeats
  /// `status` or `phandle`.
  case malformedTree = 1
  /// A coupling property is malformed, a spread is missing, zero or not
  /// reciprocal, a phandle is unknown, disabled, duplicated or self-directed,
  /// or the reciprocal linkage/count the binding requires is absent.
  case malformedCoupling = 2
  /// The caller's output, edge-scratch, node-scratch or depth storage is too small.
  case capacity = 3
}

/// Scratch for one open devicetree node in a coupling scan.
///
/// Allocate and initialize one element for every level of node nesting the
/// input may have. The decoder owns the contents while scanning; callers must
/// not inspect or mutate them.
public struct DeviceTreeRegulatorCouplingScanFrame {
  var nameOffset: UInt64 = 0
  var nameLength: UInt64 = 0
  var enabled = true
  var sawStatus = false
  var handle: UInt32?
  var sawHandle = false
  var regulatorEvidence = false
  var coupledAt: UInt64 = 0
  var coupledLength: UInt64 = 0
  var sawCoupled = false
  var spreadAt: UInt64 = 0
  var spreadLength: UInt64 = 0
  var sawSpread = false

  public init() {}
}

/// Scratch for one regulator node participating in coupling validation.
///
/// Allocate enough elements for the machine's regulator nodes. The decoder
/// initializes the leading prefix it uses, sorts that prefix by phandle for
/// bounded lookup and leaves ownership with the caller.
public struct DeviceTreeRegulatorCouplingNode {
  var nameOffset: UInt64 = 0
  var nameLength: UInt64 = 0
  var handle: UInt32 = 0
  var enabled = true
  var coupledAt: UInt64 = 0
  var coupledLength: UInt64 = 0
  var sawCoupled = false
  var spreadAt: UInt64 = 0
  var spreadLength: UInt64 = 0
  var sawSpread = false
  var coupledCount: UInt32 = 0

  public init() {}

  init(
    nameOffset: UInt64, nameLength: UInt64, handle: UInt32, enabled: Bool,
    coupledAt: UInt64, coupledLength: UInt64, sawCoupled: Bool,
    spreadAt: UInt64, spreadLength: UInt64, sawSpread: Bool,
    coupledCount: UInt32
  ) {
    self.nameOffset = nameOffset
    self.nameLength = nameLength
    self.handle = handle
    self.enabled = enabled
    self.coupledAt = coupledAt
    self.coupledLength = coupledLength
    self.sawCoupled = sawCoupled
    self.spreadAt = spreadAt
    self.spreadLength = spreadLength
    self.sawSpread = sawSpread
    self.coupledCount = coupledCount
  }
}

private func regulatorCouplingEvidence<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem
) -> Bool {
  if treeBytesEqual(
    tree, at: item.nameAt, length: item.nameLength, "system-critical-regulator")
  {
    return true
  }
  guard item.nameLength >= 10 else { return false }
  return treeBytesEqual(tree, at: item.nameAt, length: 10, "regulator-")
}

private func scanRegulatorCouplingNodes<Tree: ByteSource>(
  _ tree: Tree,
  nodes: UnsafeMutableBufferPointer<DeviceTreeRegulatorCouplingNode>,
  scratch: UnsafeMutableBufferPointer<DeviceTreeRegulatorCouplingScanFrame>
) -> Result<Int, DeviceTreeRegulatorCouplingFailure> {
  var c = openTree(tree)
  var depth = 0
  var count = 0

  while !c.ended {
    let item = nextItem(tree, c: &c)
    guard !c.failed else { return .failure(.malformedTree) }
    switch item.token {
    case 1:
      guard depth < scratch.count else { return .failure(.capacity) }
      scratch[depth] = DeviceTreeRegulatorCouplingScanFrame()
      scratch[depth].nameOffset = item.nameAt
      scratch[depth].nameLength = item.nameLength
      depth += 1

    case 3:
      guard depth != 0 else { return .failure(.malformedTree) }
      if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "status") {
        guard !scratch[depth - 1].sawStatus else { return .failure(.malformedTree) }
        scratch[depth - 1].sawStatus = true
        scratch[depth - 1].enabled = treeStatusIsOkay(tree, item)
      } else if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "phandle") {
        guard !scratch[depth - 1].sawHandle else { return .failure(.malformedTree) }
        scratch[depth - 1].sawHandle = true
        guard let handle = treeOneCell(tree, item), handle != 0, handle != .max else {
          return .failure(.malformedTree)
        }
        scratch[depth - 1].handle = handle
      } else {
        if treeBytesEqual(
          tree, at: item.nameAt, length: item.nameLength, "regulator-coupled-with")
        {
          guard !scratch[depth - 1].sawCoupled else { return .failure(.malformedCoupling) }
          scratch[depth - 1].sawCoupled = true
          scratch[depth - 1].coupledAt = item.valueAt
          scratch[depth - 1].coupledLength = item.valueLength
        } else if treeBytesEqual(
          tree, at: item.nameAt, length: item.nameLength, "regulator-coupled-max-spread")
        {
          guard !scratch[depth - 1].sawSpread else { return .failure(.malformedCoupling) }
          scratch[depth - 1].sawSpread = true
          scratch[depth - 1].spreadAt = item.valueAt
          scratch[depth - 1].spreadLength = item.valueLength
        }
        if regulatorCouplingEvidence(tree, item),
          !treeIsRegulatorStateNode(
            tree, nameOffset: scratch[depth - 1].nameOffset,
            nameLength: scratch[depth - 1].nameLength)
        {
          scratch[depth - 1].regulatorEvidence = true
        }
      }

    case 2:
      guard depth != 0 else { return .failure(.malformedTree) }
      let frame = scratch[depth - 1]
      depth -= 1
      guard frame.regulatorEvidence || frame.sawCoupled || frame.sawSpread else { continue }
      guard count < nodes.count else { return .failure(.capacity) }
      nodes.initializeElement(
        at: count,
        to: DeviceTreeRegulatorCouplingNode(
          nameOffset: frame.nameOffset, nameLength: frame.nameLength,
          handle: frame.handle ?? 0, enabled: frame.enabled,
          coupledAt: frame.coupledAt, coupledLength: frame.coupledLength,
          sawCoupled: frame.sawCoupled, spreadAt: frame.spreadAt,
          spreadLength: frame.spreadLength, sawSpread: frame.sawSpread,
          coupledCount: 0))
      count += 1

    default:
      break
    }
  }
  return .success(count)
}

/// Sort the initialized node prefix by phandle without allocation. Nodes with
/// no phandle sort first and are never valid coupling endpoints.
private func sortRegulatorCouplingNodes(
  _ nodes: UnsafeMutableBufferPointer<DeviceTreeRegulatorCouplingNode>, count: Int
) {
  guard count > 1 else { return }
  func less(
    _ left: DeviceTreeRegulatorCouplingNode, _ right: DeviceTreeRegulatorCouplingNode
  ) -> Bool {
    if left.handle != right.handle { return left.handle < right.handle }
    return left.nameOffset < right.nameOffset
  }
  func swap(_ first: Int, _ second: Int) {
    guard first != second else { return }
    let value = nodes[first]
    nodes[first] = nodes[second]
    nodes[second] = value
  }
  func siftDown(_ start: Int, _ end: Int) {
    var root = start
    while true {
      var child = root * 2 + 1
      guard child <= end else { return }
      if child + 1 <= end, less(nodes[child], nodes[child + 1]) { child += 1 }
      guard less(nodes[root], nodes[child]) else { return }
      swap(root, child)
      root = child
    }
  }
  var start = (count - 2) / 2
  while true {
    siftDown(start, count - 1)
    if start == 0 { break }
    start -= 1
  }
  var end = count - 1
  while end > 0 {
    swap(0, end)
    end -= 1
    siftDown(0, end)
  }
}

/// Find a nonzero phandle in the sorted initialized node prefix.
private func regulatorCouplingNode(
  _ handle: UInt32, nodes: UnsafeBufferPointer<DeviceTreeRegulatorCouplingNode>
) -> DeviceTreeRegulatorCouplingNode? {
  var low = 0
  var high = nodes.count
  while low < high {
    let middle = (low + high) / 2
    if nodes[middle].handle < handle {
      low = middle + 1
    } else {
      high = middle
    }
  }
  guard low < nodes.count, nodes[low].handle == handle, handle != 0 else { return nil }
  return nodes[low]
}

private func sortRegulatorCouplings(
  _ couplings: UnsafeMutableBufferPointer<DeviceTreeRegulatorCoupling>, count: Int
) {
  guard count > 1 else { return }
  func less(
    _ left: DeviceTreeRegulatorCoupling, _ right: DeviceTreeRegulatorCoupling
  ) -> Bool {
    if left.consumerHandle != right.consumerHandle {
      return left.consumerHandle < right.consumerHandle
    }
    if left.coupledHandle != right.coupledHandle {
      return left.coupledHandle < right.coupledHandle
    }
    return left.referenceIndex < right.referenceIndex
  }
  func swap(_ first: Int, _ second: Int) {
    guard first != second else { return }
    let value = couplings[first]
    couplings[first] = couplings[second]
    couplings[second] = value
  }
  func siftDown(_ start: Int, _ end: Int) {
    var root = start
    while true {
      var child = root * 2 + 1
      guard child <= end else { return }
      if child + 1 <= end, less(couplings[child], couplings[child + 1]) { child += 1 }
      guard less(couplings[root], couplings[child]) else { return }
      swap(root, child)
      root = child
    }
  }
  var start = (count - 2) / 2
  while true {
    siftDown(start, count - 1)
    if start == 0 { break }
    start -= 1
  }
  var end = count - 1
  while end > 0 {
    swap(0, end)
    end -= 1
    siftDown(0, end)
  }
}

private func regulatorCouplingEdge(
  consumer: UInt32, coupled: UInt32,
  edges: UnsafeBufferPointer<DeviceTreeRegulatorCoupling>
) -> DeviceTreeRegulatorCoupling? {
  var low = 0
  var high = edges.count
  while low < high {
    let middle = (low + high) / 2
    let edge = edges[middle]
    if edge.consumerHandle < consumer
      || (edge.consumerHandle == consumer && edge.coupledHandle < coupled)
    {
      low = middle + 1
    } else {
      high = middle
    }
  }
  guard low < edges.count, edges[low].consumerHandle == consumer,
    edges[low].coupledHandle == coupled
  else { return nil }
  return edges[low]
}

/// Validate enabled nodes' local coupling properties and write their directed
/// rows into caller-pinned scratch. Output remains untouched until the graph
/// validation after this step has also succeeded.
private func buildRegulatorCouplingEdges<Tree: ByteSource>(
  _ tree: Tree,
  nodes: UnsafeBufferPointer<DeviceTreeRegulatorCouplingNode>,
  scratchCouplings: UnsafeMutableBufferPointer<DeviceTreeRegulatorCoupling>
) -> Result<Int, DeviceTreeRegulatorCouplingFailure> {
  var count = 0
  for node in nodes {
    if !node.enabled { continue }
    guard node.sawCoupled else {
      if node.sawSpread { return .failure(.malformedCoupling) }
      continue
    }
    guard node.sawSpread, node.handle != 0,
      node.coupledLength != 0, node.coupledLength % 4 == 0,
      node.spreadLength == node.coupledLength
    else { return .failure(.malformedCoupling) }
    let couplingCount = node.coupledLength / 4
    guard couplingCount <= UInt64(UInt32.max) else { return .failure(.malformedCoupling) }

    var index: UInt64 = 0
    while index < couplingCount {
      let targetHandle = treeCell(tree, at: node.coupledAt + index * 4)
      let spread = treeCell(tree, at: node.spreadAt + index * 4)
      guard targetHandle != 0, targetHandle != .max, targetHandle != node.handle,
        spread != 0,
        let target = regulatorCouplingNode(targetHandle, nodes: nodes), target.enabled
      else { return .failure(.malformedCoupling) }
      guard count < scratchCouplings.count else { return .failure(.capacity) }
      scratchCouplings.initializeElement(
        at: count,
        to: DeviceTreeRegulatorCoupling(
          consumerNodeNameOffset: node.nameOffset,
          consumerNodeNameLength: node.nameLength,
          consumerHandle: node.handle,
          coupledNodeNameOffset: target.nameOffset,
          coupledNodeNameLength: target.nameLength,
          coupledHandle: targetHandle,
          referenceIndex: UInt32(index),
          referenceOffset: node.coupledAt + index * 4,
          maximumSpreadMicrovolts: spread))
      count += 1
      index += 1
    }
  }
  return .success(count)
}

/// Validate reciprocal linkage, matching cardinality and matching spreads.
/// The node and edge tables are already sorted, so validation costs a binary
/// lookup per directed edge rather than a scan of the firmware table.
private func validateRegulatorCouplingGraph(
  nodes: UnsafeBufferPointer<DeviceTreeRegulatorCouplingNode>,
  edges: UnsafeBufferPointer<DeviceTreeRegulatorCoupling>
) -> DeviceTreeRegulatorCouplingFailure? {
  for index in 0..<edges.count {
    let edge = edges[index]
    if index + 1 < edges.count,
      edges[index + 1].consumerHandle == edge.consumerHandle,
      edges[index + 1].coupledHandle == edge.coupledHandle
    {
      return .malformedCoupling
    }
    guard let reverse = regulatorCouplingEdge(
      consumer: edge.coupledHandle, coupled: edge.consumerHandle, edges: edges),
      reverse.maximumSpreadMicrovolts == edge.maximumSpreadMicrovolts,
      let consumerNode = regulatorCouplingNode(edge.consumerHandle, nodes: nodes),
      let coupledNode = regulatorCouplingNode(edge.coupledHandle, nodes: nodes),
      consumerNode.coupledCount == coupledNode.coupledCount
    else { return .malformedCoupling }
  }
  return nil
}

/// Read the directed regulator-coupling references of a flattened devicetree.
///
/// Only enabled consumers produce rows, and references to unknown or disabled
/// regulators are malformed because they cannot describe an operable coupled
/// rail pair. `regulator-coupled-max-spread` is mandatory when coupling is
/// present: without it there is no maximum voltage spread the machine can
/// enforce, and zero is not a positive spread. Both properties are exact cell
/// arrays of equal cardinality. The decoder validates duplicate phandles in
/// the regulator namespace, self-coupling, duplicate consumer/target pairs,
/// reciprocal two-way linkage, equal coupling cardinality and equal matching
/// spreads before the first output byte is written.
///
/// `couplings` receives the validated rows, sorted by consumer and coupled
/// phandle. `scratchCouplings` must have room for the same directed rows and
/// is used to keep failures atomic; `scratchNodes` needs room for the tree's
/// regulator nodes; `scratchDepth` needs one element per level of node
/// nesting. The scan and validation allocate nothing. A coupling must not
/// also be a supply edge, but that fact joins this output with the existing
/// supply-link decoder rather than being squeezed into this row format.
public func deviceTreeRegulatorCouplings<Tree: ByteSource>(
  _ tree: Tree,
  into couplings: UnsafeMutableBufferPointer<DeviceTreeRegulatorCoupling>,
  scratchCouplings: UnsafeMutableBufferPointer<DeviceTreeRegulatorCoupling>,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeRegulatorCouplingNode>,
  scratchDepth: UnsafeMutableBufferPointer<DeviceTreeRegulatorCouplingScanFrame>
) -> Result<Int, DeviceTreeRegulatorCouplingFailure> {
  let nodeScan = scanRegulatorCouplingNodes(
    tree, nodes: scratchNodes, scratch: scratchDepth)
  let nodeCount: Int
  switch nodeScan {
  case .failure(let failure): return .failure(failure)
  case .success(let count): nodeCount = count
  }

  let initializedNodes = UnsafeMutableBufferPointer(
    rebasing: scratchNodes[0..<nodeCount])
  sortRegulatorCouplingNodes(initializedNodes, count: nodeCount)
  if nodeCount > 1 {
    var index = 1
    while index < nodeCount {
      if scratchNodes[index].handle != 0,
        scratchNodes[index].handle == scratchNodes[index - 1].handle
      {
        return .failure(.malformedCoupling)
      }
      index += 1
    }
  }

  // Fill in each enabled node's coupling cardinality after local shape has
  // been validated. The graph validator compares these counts in logarithmic
  // lookups rather than reparsing variable-length properties for every edge.
  var nodeIndex = 0
  while nodeIndex < nodeCount {
    if scratchNodes[nodeIndex].enabled, scratchNodes[nodeIndex].sawCoupled {
      guard scratchNodes[nodeIndex].sawSpread,
        scratchNodes[nodeIndex].coupledLength != 0,
        scratchNodes[nodeIndex].coupledLength % 4 == 0,
        scratchNodes[nodeIndex].spreadLength == scratchNodes[nodeIndex].coupledLength
      else { return .failure(.malformedCoupling) }
      let couplingCount = scratchNodes[nodeIndex].coupledLength / 4
      guard couplingCount <= UInt64(UInt32.max) else { return .failure(.malformedCoupling) }
      scratchNodes[nodeIndex].coupledCount = UInt32(couplingCount)
    } else if scratchNodes[nodeIndex].sawSpread, scratchNodes[nodeIndex].enabled {
      return .failure(.malformedCoupling)
    }
    nodeIndex += 1
  }

  let nodes = UnsafeBufferPointer(rebasing: scratchNodes[0..<nodeCount])
  let edgeBuild = buildRegulatorCouplingEdges(
    tree, nodes: nodes, scratchCouplings: scratchCouplings)
  let edgeCount: Int
  switch edgeBuild {
  case .failure(let failure): return .failure(failure)
  case .success(let count): edgeCount = count
  }
  guard edgeCount <= couplings.count else { return .failure(.capacity) }

  let initializedScratch = UnsafeMutableBufferPointer(
    rebasing: scratchCouplings[0..<edgeCount])
  sortRegulatorCouplings(initializedScratch, count: edgeCount)
  let edges = UnsafeBufferPointer(rebasing: scratchCouplings[0..<edgeCount])
  if let failure = validateRegulatorCouplingGraph(nodes: nodes, edges: edges) {
    return .failure(failure)
  }

  var copy = 0
  while copy < edgeCount {
    couplings.initializeElement(at: copy, to: scratchCouplings[copy])
    copy += 1
  }
  return .success(edgeCount)
}
