import TarwinDevice
import KCore

// Device-tree interrupt-map translation (Tarwin.md section 19.1, decision
// PD-123). A nexus row carries all five DTSpec components: child unit
// address, child interrupt specifier, parent phandle, parent unit address
// and parent interrupt specifier. Row widths are not fixed: the child widths
// come from the nexus, while each row's parent widths come from the node its
// phandle names. Rows are indexed by their masked child key in first-match
// order, so lookup cost stays logarithmic in the rows of one nexus rather
// than scanning unrelated firmware evidence.

/// The per-nexus row capacity of interrupt-map evidence. Device trees are
/// already bounded to 4,096 nodes; this separate bound keeps one malformed
/// property from sizing kernel memory beyond a dense machine's plausible
/// routing table.
public let maximumFirmwareInterruptMapRows = 2048

/// One complete interrupt-map row, with every width already decoded from the
/// immutable flattened tree.
public struct FirmwareInterruptMapRow: Equatable, Sendable {
  public let childAddress: [UInt32]
  public let childSpecifier: [UInt32]
  public let parentPhandle: UInt32
  public let parentAddress: [UInt32]
  public let parentSpecifier: [UInt32]

  public init(
    childAddress: [UInt32], childSpecifier: [UInt32], parentPhandle: UInt32,
    parentAddress: [UInt32], parentSpecifier: [UInt32]
  ) {
    self.childAddress = childAddress
    self.childSpecifier = childSpecifier
    self.parentPhandle = parentPhandle
    self.parentAddress = parentAddress
    self.parentSpecifier = parentSpecifier
  }
}

private struct FirmwareInterruptMapIndexEntry: Equatable, Sendable {
  let key: [UInt32]
  let row: Int
}

/// One interrupt nexus node's parsed map. `rows` preserves firmware order;
/// lookup uses a sorted index of masked child keys. When several rows have
/// the same masked key the first row in firmware order is the indexed one,
/// exactly the ordering rule of the interrupt-map binding.
public struct FirmwareInterruptMapNexus: Equatable, Sendable {
  /// Boot-local flattened-tree identity of the nexus node.
  public let node: UInt64
  public let rows: [FirmwareInterruptMapRow]
  /// Truncated rows, missing widths, an unknown parent, a bad mask or excess
  /// capacity make the whole nexus malformed because its variable-width rows
  /// can no longer be walked reliably.
  public let malformed: Bool

  private let childAddressCount: Int
  private let childSpecifierCount: Int
  private let mask: [UInt32]
  private let index: [FirmwareInterruptMapIndexEntry]

  fileprivate init(
    node: UInt64, rows: [FirmwareInterruptMapRow], malformed: Bool,
    childAddressCount: Int, childSpecifierCount: Int, mask: [UInt32],
    index: [FirmwareInterruptMapIndexEntry]
  ) {
    self.node = node
    self.rows = rows
    self.malformed = malformed
    self.childAddressCount = childAddressCount
    self.childSpecifierCount = childSpecifierCount
    self.mask = mask
    self.index = index
  }

  /// Find the first row whose masked child key equals this incoming masked
  /// unit-address/interrupt-specifier pair. Width mismatch is no route, not
  /// a partial match.
  public func row(
    childAddress: [UInt32], childSpecifier: [UInt32]
  ) -> FirmwareInterruptMapRow? {
    guard !malformed, childAddress.count == childAddressCount,
      childSpecifier.count == childSpecifierCount
    else { return nil }
    let width = childAddressCount + childSpecifierCount
    var key: [UInt32] = []
    key.reserveCapacity(width)
    for cell in 0..<childAddressCount {
      key.append(childAddress[cell] & mask[cell])
    }
    for cell in 0..<childSpecifierCount {
      key.append(childSpecifier[cell] & mask[childAddressCount + cell])
    }

    var low = 0
    var high = index.count
    while low < high {
      let middle = (low + high) / 2
      let candidate = index[middle].key
      if candidate == key { return rows[index[middle].row] }
      var before = false
      for cell in 0..<width {
        if candidate[cell] != key[cell] {
          before = candidate[cell] < key[cell]
          break
        }
      }
      if before { low = middle + 1 } else { high = middle }
    }
    return nil
  }
}

/// The result of translating one specifier through zero or more interrupt
/// nexus nodes.
public enum FirmwareInterruptMapTranslation: Equatable, Sendable {
  /// The chain reached an interrupt controller. The specifier is in that
  /// controller's domain and the phandle identifies the controller node.
  case controller(phandle: UInt32, specifier: [UInt32])
  /// Firmware supplies no matching row for this specifier.
  case unrouted
  /// The chain or a nexus row is malformed, unknown, wrongly shaped or cyclic.
  case malformed
}

private func interruptMapWord<S: ByteSource>(_ source: S, at: UInt64) -> UInt32 {
  var value: UInt32 = 0
  for index in 0..<UInt64(4) {
    value = (value << 8) | UInt32(source.byteAt(at + index))
  }
  return value
}

private func interruptMapCells<S: ByteSource>(
  _ source: S, at: UInt64, count: UInt64
) -> [UInt32] {
  var result: [UInt32] = []
  result.reserveCapacity(Int(count))
  for cell in 0..<count {
    result.append(interruptMapWord(source, at: at + 4 * cell))
  }
  return result
}

private struct FirmwareInterruptPhandleIndex: Sendable {
  let phandle: UInt32
  let nodeIndex: Int
}

/// An interrupt parent before it is necessarily named by a phandle. Plain
/// `interrupts` may implicitly use the device-tree parent, which needs no
/// phandle unless another property references it; `interrupts-extended` and
/// explicit `interrupt-parent` references are always phandles.
enum FirmwareInterruptParentReference: Equatable, Sendable {
  case phandle(UInt32)
  case node(UInt64)
}

/// The interrupt-tree topology and indexed interrupt maps of one immutable
/// flattened device tree. Nexus nodes commonly are buses rather than devices
/// with a compatible string, so this topology is collected independently of
/// the platform-device projection while sharing the same validating parse.
public struct FirmwareInterruptMapSet: Sendable {
  /// Parsed nexus nodes sorted by boot-local node identity.
  public let nexuses: [FirmwareInterruptMapNexus]

  private let nodes: [FirmwareInterruptTreeNode]
  private let phandles: [FirmwareInterruptPhandleIndex]

  /// Empty topology used only when a caller hands machine inventory a node
  /// whose source cannot be reparsed. Every reference is then unknown, so
  /// translation yields no resource rather than untranslated child-domain
  /// interrupt authority. Correct enumeration never reaches this state.
  init() {
    nexuses = []
    nodes = []
    phandles = []
  }

  public init?<S: ByteSource>(_ source: S) {
    guard let unordered = firmwareInterruptTreeNodes(source) else { return nil }
    let nodes = unordered.sorted { $0.node < $1.node }
    var phandles: [FirmwareInterruptPhandleIndex] = []
    for (nodeIndex, node) in nodes.enumerated() {
      if let phandle = node.phandle {
        phandles.append(FirmwareInterruptPhandleIndex(phandle: phandle, nodeIndex: nodeIndex))
      }
    }
    phandles.sort { $0.phandle < $1.phandle }

    func treeNode(forPhandle phandle: UInt32) -> FirmwareInterruptTreeNode? {
      var low = 0
      var high = phandles.count
      while low < high {
        let middle = (low + high) / 2
        if phandles[middle].phandle == phandle {
          return nodes[phandles[middle].nodeIndex]
        }
        if phandles[middle].phandle < phandle { low = middle + 1 } else { high = middle }
      }
      return nil
    }

    func malformedNexus(_ node: FirmwareInterruptTreeNode) -> FirmwareInterruptMapNexus {
      FirmwareInterruptMapNexus(
        node: node.node, rows: [], malformed: true, childAddressCount: 0,
        childSpecifierCount: 0, mask: [], index: [])
    }

    func parse(_ node: FirmwareInterruptTreeNode) -> FirmwareInterruptMapNexus {
      guard let span = node.interruptMap else { return malformedNexus(node) }
      guard node.hasAddressCells, node.addressCells <= 4,
        let childSpecifierWidth = node.interruptCells
      else { return malformedNexus(node) }
      let childAddressWidth = UInt64(node.addressCells)
      let childSpecifierCount = UInt64(childSpecifierWidth)
      let keyWidth = childAddressWidth + childSpecifierCount
      var mask = Array(repeating: UInt32.max, count: Int(keyWidth))
      if let maskSpan = node.interruptMapMask {
        guard validSpanFdt(source, maskSpan), maskSpan.length == 4 * keyWidth
        else { return malformedNexus(node) }
        mask = interruptMapCells(source, at: maskSpan.at, count: keyWidth)
      }
      guard validSpanFdt(source, span) else { return malformedNexus(node) }

      var rows: [FirmwareInterruptMapRow] = []
      var firstRows: Set<[UInt32]> = []
      var index: [FirmwareInterruptMapIndexEntry] = []
      var malformed = false
      var offset: UInt64 = 0
      while offset < span.length {
        guard rows.count < maximumFirmwareInterruptMapRows else {
          malformed = true
          break
        }
        let fixed = 4 * (keyWidth + 1)
        guard span.length - offset >= fixed else {
          malformed = true
          break
        }
        let child = interruptMapCells(source, at: span.at + offset, count: keyWidth)
        offset += 4 * keyWidth
        let parentPhandle = interruptMapWord(source, at: span.at + offset)
        offset += 4
        guard let parent = treeNode(forPhandle: parentPhandle), parent.hasAddressCells,
          parent.addressCells <= 4, let parentSpecifierWidth = parent.interruptCells
        else {
          malformed = true
          break
        }
        let parentAddressWidth = UInt64(parent.addressCells)
        let parentSpecifierCount = UInt64(parentSpecifierWidth)
        let parentWidth = parentAddressWidth + parentSpecifierCount
        guard span.length - offset >= 4 * parentWidth else {
          malformed = true
          break
        }
        let parentAddress = interruptMapCells(
          source, at: span.at + offset, count: parentAddressWidth)
        offset += 4 * parentAddressWidth
        let parentSpecifier = interruptMapCells(
          source, at: span.at + offset, count: parentSpecifierCount)
        offset += 4 * parentSpecifierCount

        let childAddress = Array(child.prefix(Int(childAddressWidth)))
        let childSpecifier = Array(child.suffix(Int(childSpecifierCount)))
        rows.append(
          FirmwareInterruptMapRow(
            childAddress: childAddress, childSpecifier: childSpecifier,
            parentPhandle: parentPhandle, parentAddress: parentAddress,
            parentSpecifier: parentSpecifier))
        var key: [UInt32] = []
        key.reserveCapacity(Int(keyWidth))
        for cell in 0..<Int(keyWidth) { key.append(child[cell] & mask[cell]) }
        if firstRows.insert(key).inserted {
          index.append(FirmwareInterruptMapIndexEntry(key: key, row: rows.count - 1))
        }
      }
      if malformed {
        return malformedNexus(node)
      }
      index.sort {
        for cell in 0..<min($0.key.count, $1.key.count) {
          if $0.key[cell] != $1.key[cell] { return $0.key[cell] < $1.key[cell] }
        }
        return $0.key.count < $1.key.count
      }
      return FirmwareInterruptMapNexus(
        node: node.node, rows: rows, malformed: false,
        childAddressCount: Int(childAddressWidth), childSpecifierCount: Int(childSpecifierCount),
        mask: mask, index: index)
    }

    self.nodes = nodes
    self.phandles = phandles
    var parsed: [FirmwareInterruptMapNexus] = []
    for node in nodes where node.interruptMap != nil {
      parsed.append(parse(node))
    }
    parsed.sort { $0.node < $1.node }
    self.nexuses = parsed
  }

  private func treeNode(forNode node: UInt64) -> FirmwareInterruptTreeNode? {
    var low = 0
    var high = nodes.count
    while low < high {
      let middle = (low + high) / 2
      if nodes[middle].node == node { return nodes[middle] }
      if nodes[middle].node < node { low = middle + 1 } else { high = middle }
    }
    return nil
  }

  private func treeNode(forPhandle phandle: UInt32) -> FirmwareInterruptTreeNode? {
    var low = 0
    var high = phandles.count
    while low < high {
      let middle = (low + high) / 2
      if phandles[middle].phandle == phandle {
        return nodes[phandles[middle].nodeIndex]
      }
      if phandles[middle].phandle < phandle { low = middle + 1 } else { high = middle }
    }
    return nil
  }

  private func nexus(forNode node: UInt64) -> FirmwareInterruptMapNexus? {
    var low = 0
    var high = nexuses.count
    while low < high {
      let middle = (low + high) / 2
      if nexuses[middle].node == node { return nexuses[middle] }
      if nexuses[middle].node < node { low = middle + 1 } else { high = middle }
    }
    return nil
  }

  /// Specifier width of the interrupt domain rooted at `phandle`, whether
  /// that root is a controller or a nexus.
  public func interruptCells(forPhandle phandle: UInt32) -> UInt32? {
    treeNode(forPhandle: phandle)?.interruptCells
  }

  func interruptCells(forNode node: UInt64) -> UInt32? {
    treeNode(forNode: node)?.interruptCells
  }

  /// The parent used by a plain `interrupts` property, before erasing an
  /// implicit device-tree parent to a phandle it may not carry.
  func interruptParentReference(
    for node: FirmwarePlatformNode
  ) -> FirmwareInterruptParentReference? {
    guard let current = treeNode(forNode: node.node) else {
      return node.interruptParent.map { .phandle($0) }
    }
    if let explicit = current.explicitInterruptParent { return .phandle(explicit) }
    if let parent = current.parent, let parentNode = treeNode(forNode: parent),
      parentNode.interruptCells != nil
    { return .node(parentNode.node) }
    return node.interruptParent.map { .phandle($0) }
  }

  /// The phandle form of `interruptParentReference`, for callers which only
  /// consume explicit interrupt-parent references.
  public func interruptParent(for node: FirmwarePlatformNode) -> UInt32? {
    guard case .phandle(let phandle) = interruptParentReference(for: node) else { return nil }
    return phandle
  }

  func translate(
    node child: FirmwarePlatformNode, parent initialParent: FirmwareInterruptParentReference,
    specifier: [UInt32]
  ) -> FirmwareInterruptMapTranslation {
    var unitAddress = child.interruptUnitAddress
    var words = specifier
    var currentParent = initialParent
    var visited: Set<UInt64> = []
    while true {
      let parent: FirmwareInterruptTreeNode?
      switch currentParent {
      case .phandle(let phandle): parent = treeNode(forPhandle: phandle)
      case .node(let node): parent = treeNode(forNode: node)
      }
      guard let parent else { return .malformed }
      guard visited.insert(parent.node).inserted else { return .malformed }
      if parent.interruptController {
        guard let phandle = parent.phandle else { return .malformed }
        return .controller(phandle: phandle, specifier: words)
      }
      guard let nexus = nexus(forNode: parent.node) else { return .malformed }
      if nexus.malformed { return .malformed }
      guard let row = nexus.row(childAddress: unitAddress, childSpecifier: words)
      else { return .unrouted }
      guard let next = treeNode(forPhandle: row.parentPhandle),
        row.parentAddress.count == Int(next.addressCells),
        let width = next.interruptCells, row.parentSpecifier.count == Int(width)
      else { return .malformed }
      unitAddress = row.parentAddress
      words = row.parentSpecifier
      currentParent = .phandle(row.parentPhandle)
    }
  }

  /// Translate one specifier from the child domain of `node` through the
  /// interrupt tree. `parentPhandle` is the immediate domain root named by
  /// `interrupts` or `interrupts-extended`; translation repeats with the
  /// parent unit address and parent specifier of every matched row until an
  /// interrupt controller is reached. Cycles and malformed maps fail closed,
  /// while a missing row means only that this specifier is unrouted.
  public func translate(
    node child: FirmwarePlatformNode, parentPhandle: UInt32, specifier: [UInt32]
  ) -> FirmwareInterruptMapTranslation {
    translate(node: child, parent: .phandle(parentPhandle), specifier: specifier)
  }
}
