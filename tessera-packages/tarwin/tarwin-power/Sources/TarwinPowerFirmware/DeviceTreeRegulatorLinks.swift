import KCore
import TarwinBoot

// Devicetree regulator supply links. Unlike clocks and power domains these
// references are not one numbered tuple property: every consumer property
// whose name ends in `-supply` is one single-phandle firmware link, and the
// prefix before that suffix is the consumer-visible supply position.

/// Scratch for one open devicetree node in a regulator-link scan.
///
/// Allocate and initialize one element for every level of node nesting the
/// input may have. The decoder owns the contents while scanning; callers must
/// not inspect or mutate them. Keeping this storage caller-pinned makes the
/// reader allocation-free without imposing a devicetree-depth limit.
public struct DeviceTreeRegulatorScanFrame {
  var nameOffset: UInt64 = 0
  var nameLength: UInt64 = 0
  var enabled = true
  var sawStatus = false
  var handle: UInt32?
  var sawHandle = false
  var regulatorEvidence = false
  var referenceBase = 0
  var supplyOrdinal: UInt32 = 0
  var referenceOverflow = false
  var propertySectionOpen = false

  public init() {}
}

private enum RegulatorReferenceOrder {
  case supplyName
  case provider
}

/// Whether a property name is `<supply>-supply` and, when it is, the byte
/// length of `<supply>`. The suffix itself is seven bytes (`-` plus `supply`).
private func regulatorSupplyNameLength<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem
) -> UInt64? {
  guard item.nameLength > 7 else { return nil }
  let suffixAt = item.nameAt + item.nameLength - 7
  return treeBytesEqual(tree, at: suffixAt, length: 7, "-supply")
    ? item.nameLength - 7 : nil
}

/// Whether the property is standard regulator evidence. The binding's many
/// optional properties share the `regulator-` namespace; `system-critical`
/// is the one standard property outside it.
private func regulatorEvidenceProperty<Tree: ByteSource>(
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

/// Whether a node is one of the binding's suspend-state child nodes rather
/// than a regulator. Properties inside those nodes share the `regulator-`
/// prefix but configure one power state of their parent; they are not evidence
/// that the child itself is a rail.
func treeIsRegulatorStateNode<Tree: ByteSource>(
  _ tree: Tree, nameOffset: UInt64, nameLength: UInt64
) -> Bool {
  treeBytesEqual(tree, at: nameOffset, length: nameLength, "regulator-state-standby")
    || treeBytesEqual(tree, at: nameOffset, length: nameLength, "regulator-state-mem")
    || treeBytesEqual(tree, at: nameOffset, length: nameLength, "regulator-state-disk")
}

/// Finish the property section of a node whose supplies were provisionally
/// written. A disabled node rolls its provisional writes back before a child
/// can occupy that output storage; an enabled node commits them, unless its
/// writes overflowed the caller's reference storage.
private func closeRegulatorSupplyProperties(
  _ frame: inout DeviceTreeRegulatorScanFrame,
  wroteReferences: inout Int,
  committedReferences: inout Int,
  writing: Bool
) -> LinkScanFailure? {
  guard frame.propertySectionOpen else { return nil }
  frame.propertySectionOpen = false
  if frame.enabled {
    if writing, frame.referenceOverflow { return .capacity }
    let (sum, overflow) = committedReferences.addingReportingOverflow(Int(frame.supplyOrdinal))
    if overflow { return .capacity }
    committedReferences = sum
  } else if writing {
    wroteReferences = frame.referenceBase
  }
  return nil
}

/// Scan regulator supply references, either counting the references of
/// enabled consumers or writing them in tree order. Supply properties are
/// provisional until the node's property section closes because `status` may
/// occur after the reference; sibling and child references never share a
/// rollback base because a property section closes before the first child.
private func scanRegulatorSupplyReferences<Tree: ByteSource>(
  _ tree: Tree,
  scratch: UnsafeMutableBufferPointer<DeviceTreeRegulatorScanFrame>,
  writeReferences references: UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>?
) -> Result<Int, LinkScanFailure> {
  var c = openTree(tree)
  var depth = 0
  var wroteReferences = 0
  var committedReferences = 0

  while !c.ended {
    let item = nextItem(tree, c: &c)
    guard !c.failed else { return .failure(.malformedTree) }
    switch item.token {
    case 1:
      if depth != 0 {
        if let failure = closeRegulatorSupplyProperties(
          &scratch[depth - 1], wroteReferences: &wroteReferences,
          committedReferences: &committedReferences, writing: references != nil)
        {
          return .failure(failure)
        }
      }
      guard depth < scratch.count else { return .failure(.capacity) }
      scratch[depth] = DeviceTreeRegulatorScanFrame()
      scratch[depth].nameOffset = item.nameAt
      scratch[depth].nameLength = item.nameLength
      scratch[depth].referenceBase = wroteReferences
      scratch[depth].propertySectionOpen = true
      depth += 1

    case 3:
      guard depth != 0 else { return .failure(.malformedTree) }
      if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "status") {
        guard !scratch[depth - 1].sawStatus else { return .failure(.malformedTree) }
        scratch[depth - 1].sawStatus = true
        scratch[depth - 1].enabled = treeStatusIsOkay(tree, item)
      }
      guard let supplyLength = regulatorSupplyNameLength(tree, item) else { continue }
      guard item.valueLength == 4 else { return .failure(.malformedReference) }
      let handle = treeCell(tree, at: item.valueAt)
      guard handle != 0, handle != .max else { return .failure(.malformedReference) }

      if let references {
        if wroteReferences < references.count {
          references.initializeElement(
            at: wroteReferences,
            to: DeviceTreeFirmwareReference(
              consumerNameOffset: scratch[depth - 1].nameOffset,
              consumerNameLength: scratch[depth - 1].nameLength,
              providerHandle: handle,
              specifierOffset: item.valueAt + 4,
              specifierCells: 0,
              referenceIndex: scratch[depth - 1].supplyOrdinal,
              nameOffset: item.nameAt,
              nameLength: supplyLength))
        } else {
          scratch[depth - 1].referenceOverflow = true
        }
        wroteReferences += 1
      }
      let (ordinal, overflow) = scratch[depth - 1].supplyOrdinal.addingReportingOverflow(1)
      guard !overflow else { return .failure(.capacity) }
      scratch[depth - 1].supplyOrdinal = ordinal

    case 2:
      guard depth != 0 else { return .failure(.malformedTree) }
      if let failure = closeRegulatorSupplyProperties(
        &scratch[depth - 1], wroteReferences: &wroteReferences,
        committedReferences: &committedReferences, writing: references != nil)
      {
        return .failure(failure)
      }
      depth -= 1

    default:
      break
    }
  }
  return .success(references == nil ? committedReferences : wroteReferences)
}

/// Copy initialized references into caller-pinned validation scratch.
private func copyRegulatorReferences(
  _ references: UnsafeBufferPointer<DeviceTreeFirmwareReference>,
  into scratch: UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>
) {
  for index in references.indices {
    scratch.initializeElement(at: index, to: references[index])
  }
}

/// Compare two supply names by content rather than by where the strings block
/// happened to store them.
private func regulatorSupplyNameLess<Tree: ByteSource>(
  _ tree: Tree, _ left: DeviceTreeFirmwareReference, _ right: DeviceTreeFirmwareReference
) -> Bool {
  let count = min(left.nameLength, right.nameLength)
  var index: UInt64 = 0
  while index < count {
    let leftByte = tree.byteAt(left.nameOffset + index)
    let rightByte = tree.byteAt(right.nameOffset + index)
    if leftByte != rightByte { return leftByte < rightByte }
    index += 1
  }
  return left.nameLength < right.nameLength
}

/// Whether two references in one consumer use the same supply position.
private func sameRegulatorSupply<Tree: ByteSource>(
  _ tree: Tree, _ left: DeviceTreeFirmwareReference, _ right: DeviceTreeFirmwareReference
) -> Bool {
  guard left.consumerNameOffset == right.consumerNameOffset,
    left.nameLength == right.nameLength
  else { return false }
  var index: UInt64 = 0
  while index < left.nameLength {
    if tree.byteAt(left.nameOffset + index) != tree.byteAt(right.nameOffset + index) {
      return false
    }
    index += 1
  }
  return true
}

/// Heapsort references in caller-pinned storage, either by consumer and
/// supply-name content for duplicate validation or by provider handle for
/// binary target lookup. Input ordering is never semantic output ordering.
private func sortRegulatorReferences<Tree: ByteSource>(
  _ tree: Tree,
  _ references: UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>,
  count: Int,
  order: RegulatorReferenceOrder
) {
  guard count > 1 else { return }
  func less(_ left: DeviceTreeFirmwareReference, _ right: DeviceTreeFirmwareReference) -> Bool {
    switch order {
    case .supplyName:
      if left.consumerNameOffset != right.consumerNameOffset {
        return left.consumerNameOffset < right.consumerNameOffset
      }
      if regulatorSupplyNameLess(tree, left, right) { return true }
      if regulatorSupplyNameLess(tree, right, left) { return false }
      if left.referenceIndex != right.referenceIndex {
        return left.referenceIndex < right.referenceIndex
      }
      return left.providerHandle < right.providerHandle
    case .provider:
      if left.providerHandle != right.providerHandle {
        return left.providerHandle < right.providerHandle
      }
      if left.consumerNameOffset != right.consumerNameOffset {
        return left.consumerNameOffset < right.consumerNameOffset
      }
      return left.referenceIndex < right.referenceIndex
    }
  }
  func swap(_ first: Int, _ second: Int) {
    guard first != second else { return }
    let value = references[first]
    references[first] = references[second]
    references[second] = value
  }
  func siftDown(_ start: Int, _ end: Int) {
    var root = start
    while true {
      var child = root * 2 + 1
      guard child <= end else { return }
      if child + 1 <= end, less(references[child], references[child + 1]) { child += 1 }
      guard less(references[root], references[child]) else { return }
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

/// Whether the initialized reference prefix contains a supply targeting
/// `handle`. `references` must already be sorted by provider handle.
private func regulatorTargetPresent(
  _ handle: UInt32, references: UnsafeBufferPointer<DeviceTreeFirmwareReference>
) -> Bool {
  var low = 0
  var high = references.count
  while low < high {
    let middle = (low + high) / 2
    let candidate = references[middle].providerHandle
    if candidate < handle {
      low = middle + 1
    } else {
      high = middle
    }
  }
  return low < references.count && references[low].providerHandle == handle
}

/// Scan regulator providers. A node is provider evidence when it carries a
/// standard regulator property or is the target of an enabled consumer's
/// supply reference. The latter matters for simple fixed rails whose whole
/// firmware identity is the phandle target and for chained `vin-supply`
/// inputs.
private func scanRegulatorProviders<Tree: ByteSource>(
  _ tree: Tree,
  targets: UnsafeBufferPointer<DeviceTreeFirmwareReference>,
  providers: UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>,
  scratch: UnsafeMutableBufferPointer<DeviceTreeRegulatorScanFrame>
) -> Result<Int, LinkScanFailure> {
  var c = openTree(tree)
  var depth = 0
  var count = 0

  while !c.ended {
    let item = nextItem(tree, c: &c)
    guard !c.failed else { return .failure(.malformedTree) }
    switch item.token {
    case 1:
      guard depth < scratch.count else { return .failure(.capacity) }
      scratch[depth] = DeviceTreeRegulatorScanFrame()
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
          return .failure(.malformedProvider)
        }
        scratch[depth - 1].handle = handle
      }
      if regulatorEvidenceProperty(tree, item),
        !treeIsRegulatorStateNode(
          tree,
          nameOffset: scratch[depth - 1].nameOffset,
          nameLength: scratch[depth - 1].nameLength)
      {
        scratch[depth - 1].regulatorEvidence = true
      }

    case 2:
      guard depth != 0 else { return .failure(.malformedTree) }
      let frame = scratch[depth - 1]
      depth -= 1
      let target = frame.handle.map { regulatorTargetPresent($0, references: targets) } ?? false
      if frame.regulatorEvidence || target {
        guard count < providers.count else { return .failure(.capacity) }
        providers.initializeElement(
          at: count,
          to: DeviceTreeFirmwareProvider(
            nodeNameOffset: frame.nameOffset,
            nodeNameLength: frame.nameLength,
            handle: frame.handle ?? 0,
            specifierCells: 0,
            enabled: frame.enabled))
        count += 1
      }

    default:
      break
    }
  }
  return .success(count)
}

/// Read a flattened devicetree's regulator supply links.
///
/// Every property whose name ends in `-supply` on an enabled consumer is one
/// fixed single-phandle reference. The part before the suffix is preserved as
/// the reference's name position; there is no separate names list and no
/// specifier cells. A node carrying standard regulator properties, and every
/// node satisfying such a reference, is reported as a provider. Properties in
/// a reserved `regulator-state-*` child configure the parent rail's state and
/// are not evidence that the child is itself a rail. Provider records
/// therefore include chained regulators (whose own `vin-supply` is also a
/// consumer reference) while unrelated clock or power-domain nodes do not
/// become regulator providers merely because they have phandles.
///
/// The provider prefix is sorted by phandle for binary lookup. References are
/// in tree order. `scratchReferences` must have room for every enabled
/// consumer's references and is used to validate duplicate supply positions
/// and target lookup without disturbing that output order. `scratchNodes`
/// needs one element per level of node nesting. The tree is read a constant
/// number of times and no heap storage is allocated. On failure the caller
/// must discard every output byte.
public func deviceTreeRegulators<Tree: ByteSource>(
  _ tree: Tree,
  providers: UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>,
  references: UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>,
  scratchReferences: UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeRegulatorScanFrame>
) -> Result<DeviceTreeFirmwareLinkTables, DeviceTreeFirmwareLinkFailure> {
  let countScan = scanRegulatorSupplyReferences(
    tree, scratch: scratchNodes,
    writeReferences: nil as UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>?)
  let requiredReferences: Int
  switch countScan {
  case .failure(let failure): return .failure(linkFailure(failure))
  case .success(let count): requiredReferences = count
  }
  guard requiredReferences <= references.count,
    requiredReferences <= scratchReferences.count
  else { return .failure(.capacity) }

  let writeScan = scanRegulatorSupplyReferences(
    tree, scratch: scratchNodes, writeReferences: references)
  let referenceCount: Int
  switch writeScan {
  case .failure(let failure): return .failure(linkFailure(failure))
  case .success(let count): referenceCount = count
  }
  guard referenceCount == requiredReferences else { return .failure(.malformedReference) }

  copyRegulatorReferences(
    UnsafeBufferPointer(start: references.baseAddress, count: referenceCount),
    into: scratchReferences)
  sortRegulatorReferences(
    tree, scratchReferences, count: referenceCount, order: .supplyName)
  if referenceCount > 1 {
    for index in 1..<referenceCount
    where sameRegulatorSupply(tree, scratchReferences[index - 1], scratchReferences[index])
    {
      return .failure(.malformedReference)
    }
  }
  sortRegulatorReferences(
    tree, scratchReferences, count: referenceCount, order: .provider)
  let targetReferences = UnsafeBufferPointer(
    start: scratchReferences.baseAddress, count: referenceCount)

  let providerScan = scanRegulatorProviders(
    tree, targets: targetReferences, providers: providers, scratch: scratchNodes)
  let providerCount: Int
  switch providerScan {
  case .failure(let failure): return .failure(linkFailure(failure))
  case .success(let count): providerCount = count
  }
  sortLinkProviders(providers, count: providerCount)
  if providerCount > 1 {
    for index in 1..<providerCount {
      let handle = providers[index].handle
      if handle != 0, handle == providers[index - 1].handle {
        return .failure(.malformedProvider)
      }
    }
  }

  let initializedProviders = UnsafeBufferPointer(
    start: providers.baseAddress, count: providerCount)
  for index in 0..<referenceCount {
    let handle = references[index].providerHandle
    guard let provider = linkProvider(handle, providers: initializedProviders),
      provider.enabled
    else { return .failure(.malformedReference) }
  }
  return .success(
    DeviceTreeFirmwareLinkTables(
      providerCount: providerCount, referenceCount: referenceCount))
}
