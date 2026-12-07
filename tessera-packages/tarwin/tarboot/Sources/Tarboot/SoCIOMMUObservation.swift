import KCore
import TarwinBoot

/// Fixed observation record for one flattened-device-tree node.
///
/// The record intentionally carries byte positions rather than property
/// copies: the immutable tree is already pinned by the boot chain, and the
/// boot profile cannot allocate per-node property arrays. `iommuOffset` and
/// `iommuLength` name the raw `iommus` property when one is present. The
/// map row fields name the rows copied from one `iommu-map` property into
/// caller-owned row scratch.
public struct SoCIOMMUObservationNode: Sendable {
  public var depth: UInt64
  public var phandle: UInt32
  public var iommuCells: UInt32
  public var iommuOffset: UInt64
  public var iommuLength: UInt64
  public var iommuMapRowStart: UInt64
  public var iommuMapRowCount: UInt64
  /// The mask a nexus applies to a child PCI requester identifier before
  /// comparing it with the row input bases. Absent `iommu-map-mask` evidence
  /// has the architectural no-masking meaning: the complete sixteen-bit
  /// requester identifier participates in the comparison.
  public var iommuMapMask: UInt32
  public var state: UInt16
  var parent: Int

  static let enabled: UInt16 = 1
  static let hasPhandle: UInt16 = 2
  static let hasIOMMUCells: UInt16 = 4
  static let dmaMarked: UInt16 = 8
  static let malformedProperty: UInt16 = 16
  static let hasStatus: UInt16 = 32
  static let hasIOMMUs: UInt16 = 64
  static let hasIOMMUMap: UInt16 = 128
  static let hasIOMMUMapMask: UInt16 = 256
  /// The nexus rows cover the whole comparison domain produced by the mask.
  static let iommuMapComplete: UInt16 = 512

  public init() {
    depth = 0
    phandle = 0
    iommuCells = 0
    iommuOffset = 0
    iommuLength = 0
    iommuMapRowStart = 0
    iommuMapRowCount = 0
    iommuMapMask = 0xffff
    state = SoCIOMMUObservationNode.enabled
    parent = -1
  }
}

/// One fixed four-cell row of a nexus node's `iommu-map`, copied into
/// caller-owned scratch so unordered input coverage can be sorted and
/// validated without allocation. The output base is not interpreted as a
/// stream-ID format; it is arithmetic evidence of the binding's displacement
/// rule only.
public struct SoCIOMMUMapRowObservation: Sendable {
  public var inputBase: UInt32
  public var phandle: UInt32
  public var outputBase: UInt32
  public var length: UInt32

  public init() {
    inputBase = 0
    phandle = 0
    outputBase = 0
    length = 0
  }

  public init(inputBase: UInt32, phandle: UInt32, outputBase: UInt32, length: UInt32) {
    self.inputBase = inputBase
    self.phandle = phandle
    self.outputBase = outputBase
    self.length = length
  }
}

/// Exact fixed storage a tree's IOMMU observation needs.
public struct SoCIOMMUObservationCapacity: Equatable, Sendable {
  public var nodes: Int
  public var mapRows: Int

  public init(nodes: Int, mapRows: Int) {
    self.nodes = nodes
    self.mapRows = mapRows
  }
}

/// Exact outcome of observing the device tree's explicit IOMMU bindings.
///
/// `.consistent` means every enabled node that positively declares DMA
/// capability through `dma-coherent` or `dma-noncoherent` has either a
/// structurally valid direct `iommus` binding to an enabled IOMMU or a
/// nearest ancestor nexus whose validated map covers its complete masked
/// child-requester domain. It is corroborating evidence, not a universal
/// proof: flattened device trees have no architectural
/// property that identifies every DMA-capable device, so the chain's
/// authenticated `tarwin,iommu-covers-all` declaration remains necessary for
/// hardware that does not positively declare the capability. The observation
/// nevertheless fails closed against malformed bindings and positive
/// contradictions instead of accepting the declaration blindly.
public enum SoCIOMMUObservation: Equatable, Sendable {
  /// Every explicit DMA marker is covered; the value is the number of such
  /// enabled nodes observed.
  case consistent(Int)
  /// The tree is valid but no enabled node positively declares DMA
  /// capability, so there is no direct coverage evidence to corroborate.
  case noObservableDMAMasters
  /// The flattened tree itself is malformed.
  case malformedTree
  /// The caller did not provide enough fixed node or ordering records.
  /// Observation never truncates silently.
  case scratchUnavailable
  /// A phandle, `#iommu-cells` value, `iommus` property or nexus
  /// `iommu-map`/`iommu-map-mask` is malformed, references no enabled IOMMU,
  /// claims overlapping translations, or has a phandle collision.
  case malformedIOMMUBinding
  /// An enabled node positively declares DMA capability but has no valid
  /// `iommus` binding.
  case unboundDMAMaster
}

/// Whether the observation directly contradicts a chain declaration that the
/// IOMMU covers every DMA-capable device. Malformed input and insufficient
/// scratch are also contradictions for admission purposes: a boot loader must
/// not accept a positive security declaration it was unable even to examine.
public func soCIOMMUObservationContradictsCoverage(
  _ observation: SoCIOMMUObservation
) -> Bool {
  switch observation {
  case .consistent, .noObservableDMAMasters: false
  case .malformedTree, .scratchUnavailable, .malformedIOMMUBinding, .unboundDMAMaster: true
  }
}

/// Count nodes and complete or partial fixed-width `iommu-map` rows in one
/// pass over a complete valid flattened tree. This separate proof lets a
/// no-allocation boot composition reserve exactly as much observation,
/// ordering and row storage as the immutable tree needs instead of imposing
/// a small machine-specific shape or truncating a larger tree. A partial row
/// reserves one slot even though it later fails as malformed evidence, so
/// malformed input cannot turn scratch exhaustion into acceptance.
public func countSoCDeviceTreeIOMMUObservationCapacity<S: ByteSource>(
  _ tree: S
) -> SoCIOMMUObservationCapacity? {
  var cursor = openTree(tree)
  guard !cursor.failed else { return nil }
  var nodes = 0
  var mapRows = 0
  while !cursor.ended {
    let item = nextItem(tree, c: &cursor)
    guard !cursor.failed else { return nil }
    if item.token == 1 {
      guard nodes < Int.max else { return nil }
      nodes += 1
    } else if item.token == 3,
      treeName(tree, at: item.nameAt, length: item.nameLength, "iommu-map")
    {
      let rowWords = item.valueLength / 16 + (item.valueLength % 16 == 0 ? 0 : 1)
      guard rowWords <= UInt64(Int.max) else { return nil }
      let rows = Int(rowWords)
      guard rows <= Int.max - mapRows else { return nil }
      mapRows += rows
    }
  }
  return SoCIOMMUObservationCapacity(nodes: nodes, mapRows: mapRows)
}

/// Count nodes in a complete valid flattened tree. This compatibility API is
/// the node half of `countSoCDeviceTreeIOMMUObservationCapacity`.
public func countSoCDeviceTreeNodes<S: ByteSource>(_ tree: S) -> Int? {
  countSoCDeviceTreeIOMMUObservationCapacity(tree)?.nodes
}

/// Heap-sort one nexus's copied rows by input base. The sort mutates only
/// the caller's fixed row scratch and is O(n log n), so unordered firmware
/// tables cannot force pairwise ambiguity checks quadratic in row count.
private func sortSoCIOMMUMapRows(
  _ rows: UnsafeMutableBufferPointer<SoCIOMMUMapRowObservation>, start: Int, count: Int
) {
  guard count > 1 else { return }
  func lower(_ x: Int, _ y: Int) -> Bool {
    let left = rows[start + x]
    let right = rows[start + y]
    if left.inputBase != right.inputBase { return left.inputBase < right.inputBase }
    return left.length < right.length
  }
  func siftDown(_ root: Int, heapCount: Int) {
    var parent = root
    while true {
      var child = parent * 2 + 1
      guard child < heapCount else { return }
      if child + 1 < heapCount && lower(child, child + 1) { child += 1 }
      guard lower(parent, child) else { return }
      let row = rows[start + parent]
      rows[start + parent] = rows[start + child]
      rows[start + child] = row
      parent = child
    }
  }
  var root = count / 2
  while root > 0 {
    root -= 1
    siftDown(root, heapCount: count)
  }
  var end = count
  while end > 1 {
    end -= 1
    let row = rows[start]
    rows[start] = rows[start + end]
    rows[start + end] = row
    siftDown(0, heapCount: end)
  }
}

/// Heap-sort node indices by phandle. The operation uses only the caller's
/// fixed ordering storage and stays O(n log n), so resolving a large tree's
/// bindings does not become a quadratic scan of every node for every master.
private func sortSoCIOMMUPhandles(
  _ nodes: UnsafeMutableBufferPointer<SoCIOMMUObservationNode>,
  ordering: UnsafeMutableBufferPointer<Int>, count: Int
) {
  func lower(_ x: Int, _ y: Int) -> Bool {
    nodes[ordering[x]].phandle < nodes[ordering[y]].phandle
  }
  var heapCount = count
  var start = heapCount / 2
  while start > 0 {
    start -= 1
    var parent = start
    while true {
      var child = parent * 2 + 1
      if child >= heapCount { break }
      if child + 1 < heapCount && lower(child, child + 1) { child += 1 }
      if !lower(parent, child) { break }
      let row = ordering[parent]
      ordering[parent] = ordering[child]
      ordering[child] = row
      parent = child
    }
  }
  while heapCount > 1 {
    heapCount -= 1
    let row = ordering[0]
    ordering[0] = ordering[heapCount]
    ordering[heapCount] = row
    var parent = 0
    while true {
      var child = parent * 2 + 1
      if child >= heapCount { break }
      if child + 1 < heapCount && lower(child, child + 1) { child += 1 }
      if !lower(parent, child) { break }
      let swap = ordering[parent]
      ordering[parent] = ordering[child]
      ordering[child] = swap
      parent = child
    }
  }
}

/// Whether sorted, disjoint rows cover every value a child PCI requester
/// identifier can have after `mask` is applied. A requester identifier is
/// architecturally sixteen bits, so the comparison domain is never wider
/// than that even when the optional mask property is absent. The exact
/// projection of a non-contiguous mask is not enumerable in fixed boot
/// memory; requiring the contiguous interval through the mask is therefore
/// deliberately conservative. Dense masks such as 0xffff and function-bit
/// masks on fully mapped roots make the interval test exact.
private func soCIOMMUMapRowsCoverMaskedDomain(
  _ rows: UnsafeMutableBufferPointer<SoCIOMMUMapRowObservation>,
  start: Int, count: Int, mask: UInt32
) -> Bool {
  let upper = UInt64(mask)
  var coveredEnd: UInt64 = 0
  for index in 0..<count {
    let row = rows[start + index]
    let rowBase = UInt64(row.inputBase)
    let rowEnd = rowBase + UInt64(row.length)
    if rowEnd <= coveredEnd { continue }
    guard rowBase <= coveredEnd else { return false }
    coveredEnd = rowEnd
    if coveredEnd > upper { return true }
  }
  return coveredEnd > upper
}

private func findSoCIOMMUPhandle(
  _ nodes: UnsafeMutableBufferPointer<SoCIOMMUObservationNode>,
  ordering: UnsafeMutableBufferPointer<Int>, count: Int, phandle: UInt32
) -> Int? {
  var low = 0
  var high = count
  while low < high {
    let middle = low + (high - low) / 2
    let node = nodes[ordering[middle]]
    if node.phandle == phandle { return ordering[middle] }
    if node.phandle < phandle { low = middle + 1 } else { high = middle }
  }
  return nil
}

private func treeBig4<S: ByteSource>(_ tree: S, at: UInt64) -> UInt32 {
  UInt32(treeBig(tree, at: at, bytes: 4))
}

private func socIOMMUPropertyU32<S: ByteSource>(
  _ tree: S, offset: UInt64, length: UInt64
) -> UInt32? {
  guard length == 4 else { return nil }
  return treeBig4(tree, at: offset)
}

/// Observe explicit DMA/IOMMU bindings in a complete flattened device tree.
///
/// The scan is all-or-nothing: it consumes the validated tree once into the
/// caller-owned node and row records, then validates every `iommus` cell
/// sequence and every fixed four-cell `iommu-map` row in phandle order
/// through sorted fixed tables. A nexus target must be enabled and declare
/// exactly one specifier cell because the scalar row carries one output
/// stream-identifier base. Rows are validated for disjoint input coverage
/// and then tested as a union against the nexus's masked requester domain;
/// only that complete union may corroborate DMA markers below the nexus.
/// Nodes whose `status`
/// is absent or exactly `okay` are enabled; `disabled`, `fail` and
/// `fail-sss` are disabled. A positive DMA declaration is the standard
/// `dma-coherent` or `dma-noncoherent` boolean property. Observation does not
/// infer capability from compatible strings, because that would turn device
/// knowledge into security policy; it validates only evidence the immutable
/// tree itself states.
///
/// `nodes` and `ordering` must each have room for the node count and
/// `mapRows` for the row count of `countSoCDeviceTreeIOMMUObservationCapacity`.
/// Silent truncation is forbidden because the unchecked tail could carry the
/// contradiction the declaration is being tested against. All buffers may be
/// larger than the tree requires.
@unsafe public func observeSoCDeviceTreeIOMMUBindings<S: ByteSource>(
  _ tree: S,
  nodes: UnsafeMutableBufferPointer<SoCIOMMUObservationNode>,
  ordering: UnsafeMutableBufferPointer<Int>,
  mapRows: UnsafeMutableBufferPointer<SoCIOMMUMapRowObservation>
) -> SoCIOMMUObservation {
  var cursor = openTree(tree)
  guard !cursor.failed else { return .malformedTree }

  var nodeCount = 0
  var copiedMapRows = 0
  var malformed = false
  var current = -1
  while !cursor.ended {
    let item = nextItem(tree, c: &cursor)
    guard !cursor.failed else { return .malformedTree }
    if item.token == 1 {
      guard nodeCount < nodes.count, nodeCount < ordering.count else {
        return .scratchUnavailable
      }
      var node = SoCIOMMUObservationNode()
      node.depth = cursor.depth
      node.parent = current
      nodes[nodeCount] = node
      current = nodeCount
      nodeCount += 1
    } else if item.token == 2 {
      current = current >= 0 ? nodes[current].parent : -1
    } else if item.token == 4 {
      // Structural padding carries no observation.
    } else if item.token == 3 {
      guard current >= 0 else { return .malformedTree }
      var node = nodes[current]
      func malformedProperty() {
        node.state |= SoCIOMMUObservationNode.malformedProperty
        malformed = true
      }
      if treeName(tree, at: item.nameAt, length: item.nameLength, "status") {
        if node.state & SoCIOMMUObservationNode.hasStatus != 0 {
          malformedProperty()
        } else if item.valueLength == 5
          && treeBig4(tree, at: item.valueAt) == 0x6f6b6179
          && tree.byteAt(item.valueAt + 4) == 0
        {
          node.state |= SoCIOMMUObservationNode.enabled | SoCIOMMUObservationNode.hasStatus
        } else if item.valueLength == 9
          && treeBig4(tree, at: item.valueAt) == 0x64697361
          && treeBig4(tree, at: item.valueAt + 4) == 0x626c6564
          && tree.byteAt(item.valueAt + 8) == 0
        {
          node.state &= ~SoCIOMMUObservationNode.enabled
          node.state |= SoCIOMMUObservationNode.hasStatus
        } else if item.valueLength == 9
          && treeBig4(tree, at: item.valueAt) == 0x72657365
          && treeBig4(tree, at: item.valueAt + 4) == 0x72766564
          && tree.byteAt(item.valueAt + 8) == 0
        {
          // DTSpec's `reserved` status is not operational either. It is
          // negative enablement evidence, never positive DMA evidence, but
          // it is not a malformed tree or binding.
          node.state &= ~SoCIOMMUObservationNode.enabled
          node.state |= SoCIOMMUObservationNode.hasStatus
        } else if item.valueLength == 5
          && treeBig4(tree, at: item.valueAt) == 0x6661696c
          && tree.byteAt(item.valueAt + 4) == 0
        {
          node.state &= ~SoCIOMMUObservationNode.enabled
          node.state |= SoCIOMMUObservationNode.hasStatus
        } else if item.valueLength == 9
          && treeBig4(tree, at: item.valueAt) == 0x6661696c
          && treeBig4(tree, at: item.valueAt + 4) == 0x2d737373
          && tree.byteAt(item.valueAt + 8) == 0
        {
          node.state &= ~SoCIOMMUObservationNode.enabled
          node.state |= SoCIOMMUObservationNode.hasStatus
        } else {
          malformedProperty()
        }
      } else if treeName(tree, at: item.nameAt, length: item.nameLength, "phandle") {
        if node.state & SoCIOMMUObservationNode.hasPhandle != 0 {
          malformedProperty()
        } else if let value = socIOMMUPropertyU32(tree, offset: item.valueAt, length: item.valueLength),
          value != 0, value != .max
        {
          node.phandle = value
          node.state |= SoCIOMMUObservationNode.hasPhandle
        } else {
          malformedProperty()
        }
      } else if treeName(tree, at: item.nameAt, length: item.nameLength, "#iommu-cells") {
        if node.state & SoCIOMMUObservationNode.hasIOMMUCells != 0 {
          malformedProperty()
        } else if let value = socIOMMUPropertyU32(tree, offset: item.valueAt, length: item.valueLength),
          value <= 8
        {
          node.iommuCells = value
          node.state |= SoCIOMMUObservationNode.hasIOMMUCells
        } else {
          malformedProperty()
        }
      } else if treeName(tree, at: item.nameAt, length: item.nameLength, "dma-coherent")
        || treeName(tree, at: item.nameAt, length: item.nameLength, "dma-noncoherent")
      {
        if item.valueLength != 0
          || node.state & SoCIOMMUObservationNode.dmaMarked != 0
        {
          malformedProperty()
        } else {
          node.state |= SoCIOMMUObservationNode.dmaMarked
        }
      } else if treeName(tree, at: item.nameAt, length: item.nameLength, "iommus") {
        if node.state & SoCIOMMUObservationNode.hasIOMMUs != 0
          || item.valueLength == 0 || item.valueLength & 3 != 0
        {
          malformedProperty()
        } else {
          node.iommuOffset = item.valueAt
          node.iommuLength = item.valueLength
          node.state |= SoCIOMMUObservationNode.hasIOMMUs
        }
      } else if treeName(tree, at: item.nameAt, length: item.nameLength, "iommu-map") {
        if node.state & SoCIOMMUObservationNode.hasIOMMUMap != 0
          || item.valueLength == 0 || item.valueLength & 15 != 0
        {
          malformedProperty()
        }
        let rowCount = Int(item.valueLength / 16)
        guard copiedMapRows <= mapRows.count,
          rowCount <= mapRows.count - copiedMapRows
        else {
          return .scratchUnavailable
        }
        node.iommuMapRowStart = UInt64(copiedMapRows)
        node.iommuMapRowCount = UInt64(rowCount)
        node.state |= SoCIOMMUObservationNode.hasIOMMUMap
        for rowIndex in 0..<rowCount {
          let at = item.valueAt + UInt64(rowIndex * 16)
          mapRows[copiedMapRows] = SoCIOMMUMapRowObservation(
            inputBase: treeBig4(tree, at: at),
            phandle: treeBig4(tree, at: at + 4),
            outputBase: treeBig4(tree, at: at + 8),
            length: treeBig4(tree, at: at + 12))
          copiedMapRows += 1
        }
      } else if treeName(tree, at: item.nameAt, length: item.nameLength, "iommu-map-mask") {
        if node.state & SoCIOMMUObservationNode.hasIOMMUMapMask != 0
          || item.valueLength != 4
        {
          malformedProperty()
        } else {
          let mask = treeBig4(tree, at: item.valueAt)
          // The PCI binding caps the requester mask at sixteen bits; wider
          // firmware evidence cannot describe a valid PCI requester domain.
          guard mask <= 0xffff else { return .malformedIOMMUBinding }
          node.iommuMapMask = mask
          node.state |= SoCIOMMUObservationNode.hasIOMMUMapMask
        }
      }
      nodes[current] = node
    }
  }
  guard !malformed else { return .malformedIOMMUBinding }

  var rowCount = 0
  for index in 0..<nodeCount where nodes[index].state & SoCIOMMUObservationNode.hasPhandle != 0 {
    ordering[rowCount] = index
    rowCount += 1
  }
  sortSoCIOMMUPhandles(nodes, ordering: ordering, count: rowCount)
  if rowCount > 1 {
    for index in 1..<rowCount
    where nodes[ordering[index]].phandle == nodes[ordering[index - 1]].phandle {
      return .malformedIOMMUBinding
    }
  }

  // Validate every nexus map before any DMA-marker judgement. Rows are the
  // binding's fixed four-cell form; zero lengths, arithmetic outside the
  // 32-bit requester/stream spaces, unresolved or disabled targets and
  // overlapping input coverage are malformed firmware evidence, never a
  // first-match routing convenience. Sorting each node's copied row segment
  // keeps unordered valid tables admissible without hidden allocation.
  for nodeIndex in 0..<nodeCount where nodes[nodeIndex].state & SoCIOMMUObservationNode.hasIOMMUMap != 0 {
    let node = nodes[nodeIndex]
    guard node.iommuMapRowStart <= UInt64(Int.max),
      node.iommuMapRowCount <= UInt64(Int.max)
    else { return .malformedIOMMUBinding }
    let rowStart = Int(node.iommuMapRowStart)
    let mapRowCount = Int(node.iommuMapRowCount)
    guard mapRowCount > 0, rowStart <= mapRows.count,
      mapRowCount <= mapRows.count - rowStart
    else { return .malformedIOMMUBinding }
    sortSoCIOMMUMapRows(mapRows, start: rowStart, count: mapRowCount)
    var previousEnd: UInt64?
    for rowIndex in 0..<mapRowCount {
      let row = mapRows[rowStart + rowIndex]
      guard row.length != 0,
        UInt64(row.inputBase) + UInt64(row.length) <= UInt64(1) << 32,
        UInt64(row.outputBase) + UInt64(row.length) <= UInt64(1) << 32,
        let target = findSoCIOMMUPhandle(
          nodes, ordering: ordering, count: rowCount, phandle: row.phandle)
      else { return .malformedIOMMUBinding }
      let iommu = nodes[target]
      // The scalar row has exactly one output stream-identifier cell. A
      // target with a wider (or zero-width) specifier may still serve direct
      // `iommus` bindings, but it cannot be the target of this fixed four-
      // cell nexus row without inventing cells firmware did not supply.
      guard iommu.state & SoCIOMMUObservationNode.enabled != 0,
        iommu.state & SoCIOMMUObservationNode.hasIOMMUCells != 0,
        iommu.iommuCells == 1
      else { return .malformedIOMMUBinding }
      let end = UInt64(row.inputBase) + UInt64(row.length)
      if let previousEnd, UInt64(row.inputBase) < previousEnd {
        return .malformedIOMMUBinding
      }
      previousEnd = end
    }
    if soCIOMMUMapRowsCoverMaskedDomain(
      mapRows, start: rowStart, count: mapRowCount, mask: node.iommuMapMask)
    {
      nodes[nodeIndex].state |= SoCIOMMUObservationNode.iommuMapComplete
    }
  }

  // A device below a bus nexus need not repeat `iommus` on every endpoint:
  // the nexus map is the standard binding for translating the child bus's
  // requester identifiers. Admission may use that evidence only when the
  // nearest upward map is valid for the complete masked requester domain.
  // A partial nearer map is never skipped in favour of an outer one, because
  // doing so would guess at nested routing instead of proving it.
  func nearestNexusCovers(_ nodeIndex: Int) -> Bool {
    var ancestor = nodes[nodeIndex].parent
    while ancestor >= 0 {
      let candidate = nodes[ancestor]
      if candidate.state & SoCIOMMUObservationNode.hasIOMMUMap != 0 {
        return candidate.state & SoCIOMMUObservationNode.enabled != 0
          && candidate.state & SoCIOMMUObservationNode.iommuMapComplete != 0
      }
      ancestor = candidate.parent
    }
    return false
  }

  var dmaMasters = 0
  for index in 0..<nodeCount {
    let node = nodes[index]
    let enabled = node.state & SoCIOMMUObservationNode.enabled != 0
    var bindingValid = true
    if node.iommuLength != 0 {
      var position = node.iommuOffset
      let end = node.iommuOffset + node.iommuLength
      while position < end && bindingValid {
        guard end - position >= 4 else { bindingValid = false; break }
        let phandle = treeBig4(tree, at: position)
        guard let target = findSoCIOMMUPhandle(
          nodes, ordering: ordering, count: rowCount, phandle: phandle)
        else {
          bindingValid = false
          break
        }
        let iommu = nodes[target]
        guard iommu.state & SoCIOMMUObservationNode.enabled != 0,
          iommu.state & SoCIOMMUObservationNode.hasIOMMUCells != 0
        else {
          bindingValid = false
          break
        }
        let cells = UInt64(iommu.iommuCells) + 1
        guard cells <= (end - position) / 4 else {
          bindingValid = false
          break
        }
        position += cells * 4
      }
      if position != end { bindingValid = false }
    }
    if !bindingValid { return .malformedIOMMUBinding }
    if enabled && node.state & SoCIOMMUObservationNode.dmaMarked != 0 {
      guard node.iommuLength != 0 || nearestNexusCovers(index) else {
        return .unboundDMAMaster
      }
      dmaMasters += 1
    }
  }
  return dmaMasters == 0 ? .noObservableDMAMasters : .consistent(dmaMasters)
}
