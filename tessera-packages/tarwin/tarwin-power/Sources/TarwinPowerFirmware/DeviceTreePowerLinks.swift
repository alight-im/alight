import KCore
import TarwinBoot

// Devicetree clock, reset, interconnect and power-domain links (Tarwin
// §26.3's device power dependency input). The flattened tree carries those
// facts as phandle-led, variable-length specifier tuples; these readers
// validate the whole shape and preserve the exact specifier bytes by offset
// rather than inventing a fixed-width clock, reset, path or domain numbering.
// Regulator supplies share the output vocabulary but are scanned in
// DeviceTreeRegulatorLinks.swift because their facts live in one
// single-phandle property per supply.

/// One provider node found while scanning clock, reset, interconnect,
/// power-domain or regulator links.
///
/// `nodeNameOffset` is the byte offset of the node name in the immutable
/// flattened tree. It is unique even when two nodes have the same text and is
/// therefore the decoder's opaque node identity. `handle` is the node's
/// `phandle`, or zero when it has none; zero is never a valid reference.
/// `specifierCells` is the provider's `#clock-cells`, `#reset-cells`,
/// `#interconnect-cells` or `#power-domain-cells` value, and zero for a
/// single-phandle regulator supply. Disabled providers are reported so
/// duplicate-handle and exact firmware evidence remain visible, but
/// references to them are malformed.
public struct DeviceTreeFirmwareProvider: Equatable, Sendable {
  public let nodeNameOffset: UInt64
  public let nodeNameLength: UInt64
  public let handle: UInt32
  public let specifierCells: UInt32
  public let enabled: Bool

  public init(
    nodeNameOffset: UInt64, nodeNameLength: UInt64, handle: UInt32,
    specifierCells: UInt32, enabled: Bool
  ) {
    self.nodeNameOffset = nodeNameOffset
    self.nodeNameLength = nodeNameLength
    self.handle = handle
    self.specifierCells = specifierCells
    self.enabled = enabled
  }

  /// Whether the provider's node is named `name` in `tree`.
  public func isNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: nodeNameOffset, length: nodeNameLength, name)
  }
}

/// One consumer reference to a clock, reset, interconnect, power-domain or
/// regulator provider.
///
/// The specifier is not copied: `specifierOffset` is the absolute offset of
/// its first cell in the immutable tree and `specifierCells` is the provider's
/// declared cell count. `referenceIndex` is the zero-based ordinal of this
/// reference inside the consumer's `clocks`, `resets`, `interconnects` or
/// `power-domains` property, or the ordinal of a regulator supply property.
/// `nameOffset` and `nameLength` are the corresponding entry of
/// `clock-names`, `reset-names`, `interconnect-names` or
/// `power-domain-names`, the supply prefix of a regulator property, or zero
/// when the consumer has no names property.
public struct DeviceTreeFirmwareReference: Equatable, Sendable {
  public let consumerNameOffset: UInt64
  public let consumerNameLength: UInt64
  public let providerHandle: UInt32
  public let specifierOffset: UInt64
  public let specifierCells: UInt32
  public let referenceIndex: UInt32
  public let nameOffset: UInt64
  public let nameLength: UInt64

  public init(
    consumerNameOffset: UInt64, consumerNameLength: UInt64, providerHandle: UInt32,
    specifierOffset: UInt64, specifierCells: UInt32, referenceIndex: UInt32,
    nameOffset: UInt64, nameLength: UInt64
  ) {
    self.consumerNameOffset = consumerNameOffset
    self.consumerNameLength = consumerNameLength
    self.providerHandle = providerHandle
    self.specifierOffset = specifierOffset
    self.specifierCells = specifierCells
    self.referenceIndex = referenceIndex
    self.nameOffset = nameOffset
    self.nameLength = nameLength
  }

  /// Whether the consumer node is named `name` in `tree`.
  public func consumerIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: consumerNameOffset, length: consumerNameLength, name)
  }

  /// Whether the reference's consumer-supplied name is `name` in `tree`.
  public func isNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    nameLength != 0 && treeBytesEqual(tree, at: nameOffset, length: nameLength, name)
  }

  /// Cell `index` of the exact provider specifier, or nil when out of range.
  public func specifierCell<Tree: ByteSource>(_ tree: Tree, at index: UInt32) -> UInt32? {
    guard index < specifierCells else { return nil }
    return treeCell(tree, at: specifierOffset + UInt64(index) * 4)
  }
}

/// How much caller-pinned output a firmware-link read filled.
public struct DeviceTreeFirmwareLinkTables: Equatable, Sendable {
  /// Initialized leading elements of the provider output.
  public let providerCount: Int
  /// Initialized leading elements of the reference output.
  public let referenceCount: Int

  public init(providerCount: Int, referenceCount: Int) {
    self.providerCount = providerCount
    self.referenceCount = referenceCount
  }
}

/// Why clock, reset, interconnect, power-domain or regulator links could not
/// be read from a devicetree.
public enum DeviceTreeFirmwareLinkFailure: UInt8, Equatable, Sendable, Error {
  /// The blob is not a well-formed flattened devicetree, or a relevant
  /// property occurs twice in one node.
  case malformedTree = 1
  /// A provider's cells or phandle property has the wrong shape, or two
  /// provider nodes carry one nonzero phandle.
  case malformedProvider = 2
  /// A consumer reference property is truncated, empty, names an unknown,
  /// disabled or invalid provider, has the wrong length for that provider's
  /// specifier or single-phandle supply form, or its names list or supply
  /// position is malformed or duplicated.
  case malformedReference = 3
  /// The caller's provider, reference or node-depth storage is too small.
  case capacity = 4
}

/// Scratch for one open devicetree node in a firmware-link scan.
///
/// Allocate and initialize one element for every level of node nesting the
/// input may have. The decoder owns the contents while scanning; callers must
/// not inspect or mutate them. Keeping this storage caller-pinned makes the
/// reader allocation-free without imposing a devicetree-depth limit.
public struct DeviceTreeFirmwareLinkScanFrame {
  var nameOffset: UInt64 = 0
  var nameLength: UInt64 = 0
  var enabled = true
  var sawStatus = false
  var providerCells: UInt32?
  var sawProviderCells = false
  var handle: UInt32?
  var sawHandle = false
  var referenceAt: UInt64 = 0
  var referenceLength: UInt64 = 0
  var sawReference = false
  var namesAt: UInt64 = 0
  var namesLength: UInt64 = 0
  var sawNames = false

  public init() {}
}

enum LinkScanFailure: Error {
  case malformedTree
  case malformedProvider
  case malformedReference
  case capacity
}

private struct LinkScanCounts {
  var providers = 0
  var references = 0
}

func linkFailure(_ failure: LinkScanFailure) -> DeviceTreeFirmwareLinkFailure {
  switch failure {
  case .malformedTree: return .malformedTree
  case .malformedProvider: return .malformedProvider
  case .malformedReference: return .malformedReference
  case .capacity: return .capacity
  }
}

private func readLinkCellCount<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem
) -> UInt32? {
  treeOneCell(tree, item)
}

private func scanLinkNodes<Tree: ByteSource>(
  _ tree: Tree,
  providerCellsName: StaticString,
  referenceName: StaticString,
  referenceNamesName: StaticString,
  scratch: UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkScanFrame>,
  writeProviders: UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>?,
  validateReferencesAgainst providers: UnsafeBufferPointer<DeviceTreeFirmwareProvider>?,
  writeReferences: UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>?
) -> Result<LinkScanCounts, LinkScanFailure> {
  var c = openTree(tree)
  var depth = 0
  var counts = LinkScanCounts()
  var wroteReferences = 0

  while !c.ended {
    let item = nextItem(tree, c: &c)
    guard !c.failed else { return .failure(LinkScanFailure.malformedTree) }
    switch item.token {
    case 1:
      guard depth < scratch.count else { return .failure(LinkScanFailure.capacity) }
      scratch[depth] = DeviceTreeFirmwareLinkScanFrame()
      scratch[depth].nameOffset = item.nameAt
      scratch[depth].nameLength = item.nameLength
      depth += 1

    case 3:
      guard depth != 0 else { return .failure(LinkScanFailure.malformedTree) }
      if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "status") {
        guard !scratch[depth - 1].sawStatus else { return .failure(LinkScanFailure.malformedTree) }
        scratch[depth - 1].sawStatus = true
        scratch[depth - 1].enabled = treeStatusIsOkay(tree, item)
      } else if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, providerCellsName) {
        guard !scratch[depth - 1].sawProviderCells else { return .failure(LinkScanFailure.malformedTree) }
        scratch[depth - 1].sawProviderCells = true
        guard let cells = readLinkCellCount(tree, item) else {
          return .failure(LinkScanFailure.malformedProvider)
        }
        scratch[depth - 1].providerCells = cells
      } else if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "phandle") {
        guard !scratch[depth - 1].sawHandle else { return .failure(LinkScanFailure.malformedTree) }
        scratch[depth - 1].sawHandle = true
        guard let handle = treeOneCell(tree, item), handle != 0, handle != .max else {
          return .failure(LinkScanFailure.malformedProvider)
        }
        scratch[depth - 1].handle = handle
      } else if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, referenceName) {
        guard !scratch[depth - 1].sawReference else { return .failure(LinkScanFailure.malformedTree) }
        scratch[depth - 1].sawReference = true
        scratch[depth - 1].referenceAt = item.valueAt
        scratch[depth - 1].referenceLength = item.valueLength
      } else if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, referenceNamesName) {
        guard !scratch[depth - 1].sawNames else { return .failure(LinkScanFailure.malformedTree) }
        scratch[depth - 1].sawNames = true
        scratch[depth - 1].namesAt = item.valueAt
        scratch[depth - 1].namesLength = item.valueLength
      }

    case 2:
      guard depth != 0 else { return .failure(LinkScanFailure.malformedTree) }
      let frame = scratch[depth - 1]
      depth -= 1

      if let cells = frame.providerCells {
        if let writeProviders {
          guard counts.providers < writeProviders.count else { return .failure(LinkScanFailure.capacity) }
          writeProviders.initializeElement(
            at: counts.providers,
            to: DeviceTreeFirmwareProvider(
              nodeNameOffset: frame.nameOffset, nodeNameLength: frame.nameLength,
              handle: frame.handle ?? 0, specifierCells: cells, enabled: frame.enabled))
        }
        counts.providers += 1
      }

      if frame.sawNames, !frame.sawReference, frame.enabled, providers != nil {
        return .failure(LinkScanFailure.malformedReference)
      }

      if frame.sawReference, frame.enabled, let providers {
        guard validateReferenceShape(
          tree, at: frame.referenceAt, length: frame.referenceLength,
          namesAt: frame.sawNames ? frame.namesAt : 0,
          namesLength: frame.sawNames ? frame.namesLength : 0,
          providers: providers
        ) else { return .failure(LinkScanFailure.malformedReference) }
        let referenceCount = referenceCount(
          tree, at: frame.referenceAt, length: frame.referenceLength, providers: providers)
        if let writeReferences {
          guard referenceCount <= writeReferences.count - wroteReferences else {
            return .failure(LinkScanFailure.capacity)
          }
          writeLinkReferences(
            tree, at: frame.referenceAt, length: frame.referenceLength,
            namesAt: frame.sawNames ? frame.namesAt : 0,
            namesLength: frame.sawNames ? frame.namesLength : 0,
            providers: providers,
            consumerNameOffset: frame.nameOffset, consumerNameLength: frame.nameLength,
            into: writeReferences, first: wroteReferences)
          wroteReferences += referenceCount
        }
        let (sum, overflow) = counts.references.addingReportingOverflow(referenceCount)
        guard !overflow else { return .failure(LinkScanFailure.capacity) }
        counts.references = sum
      }
    default:
      break
    }
  }
  if writeReferences != nil {
    counts.references = wroteReferences
  }
  return .success(counts)
}

/// Sort the initialized provider prefix by phandle without allocation.
/// Providers with no phandle sort first; only nonzero handles are searched.
func sortLinkProviders(
  _ providers: UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>, count: Int
) {
  guard count > 1 else { return }
  func less(_ left: DeviceTreeFirmwareProvider, _ right: DeviceTreeFirmwareProvider) -> Bool {
    if left.handle != right.handle { return left.handle < right.handle }
    return left.nodeNameOffset < right.nodeNameOffset
  }
  func swap(_ first: Int, _ second: Int) {
    guard first != second else { return }
    let value = providers[first]
    providers[first] = providers[second]
    providers[second] = value
  }
  func siftDown(_ start: Int, _ end: Int) {
    var root = start
    while true {
      var child = root * 2 + 1
      guard child <= end else { return }
      if child + 1 <= end, less(providers[child], providers[child + 1]) { child += 1 }
      guard less(providers[root], providers[child]) else { return }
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

/// The enabled provider with a nonzero phandle, using the sorted initialized
/// prefix. `providers` is a slice of exactly the initialized providers.
func linkProvider(
  _ handle: UInt32, providers: UnsafeBufferPointer<DeviceTreeFirmwareProvider>
) -> DeviceTreeFirmwareProvider? {
  var low = 0
  var high = providers.count
  while low < high {
    let middle = (low + high) / 2
    let candidate = providers[middle].handle
    if candidate < handle {
      low = middle + 1
    } else {
      high = middle
    }
  }
  guard low < providers.count, providers[low].handle == handle else { return nil }
  return providers[low]
}

/// Whether the reference tuple property and optional names property have a
/// complete shape under the validated providers.
private func validateReferenceShape<Tree: ByteSource>(
  _ tree: Tree, at valueAt: UInt64, length valueLength: UInt64,
  namesAt: UInt64, namesLength: UInt64,
  providers: UnsafeBufferPointer<DeviceTreeFirmwareProvider>
) -> Bool {
  guard let count = checkedReferenceCount(
    tree, at: valueAt, length: valueLength, providers: providers)
  else { return false }
  if namesLength == 0 { return namesAt == 0 }
  guard let names = stringListCount(tree, at: namesAt, length: namesLength) else { return false }
  return names == count
}

/// Count the references of an already validated tuple property. This is the
/// deterministic second pass over input that `validateReferenceShape` accepted.
private func referenceCount<Tree: ByteSource>(
  _ tree: Tree, at valueAt: UInt64, length valueLength: UInt64,
  providers: UnsafeBufferPointer<DeviceTreeFirmwareProvider>
) -> Int {
  checkedReferenceCount(tree, at: valueAt, length: valueLength, providers: providers) ?? 0
}

/// Count phandle/specifier tuples, validating every provider and width.
private func checkedReferenceCount<Tree: ByteSource>(
  _ tree: Tree, at valueAt: UInt64, length valueLength: UInt64,
  providers: UnsafeBufferPointer<DeviceTreeFirmwareProvider>
) -> Int? {
  guard valueLength != 0, valueLength % 4 == 0 else { return nil }
  var at = valueAt
  let end = valueAt + valueLength
  var count = 0
  while at < end {
    guard end - at >= 4 else { return nil }
    let handle = treeCell(tree, at: at)
    at += 4
    guard handle != 0, handle != .max, let provider = linkProvider(handle, providers: providers),
      provider.enabled
    else { return nil }
    let cells = UInt64(provider.specifierCells)
    guard cells <= (end - at) / 4 else { return nil }
    at += cells * 4
    count += 1
  }
  return count
}

/// Count the nonempty NUL-terminated strings in a string-list property.
private func stringListCount<Tree: ByteSource>(
  _ tree: Tree, at valueAt: UInt64, length valueLength: UInt64
) -> Int? {
  guard valueLength != 0, tree.byteAt(valueAt + valueLength - 1) == 0 else { return nil }
  let end = valueAt + valueLength
  var at = valueAt
  var count = 0
  while at < end {
    let start = at
    while at < end, tree.byteAt(at) != 0 { at += 1 }
    guard at < end, at != start else { return nil }
    count += 1
    at += 1
  }
  return at == end ? count : nil
}

/// The offset and length of string-list entry `index`, which a successful
/// `stringListCount` has already proved exists.
private func stringListEntry<Tree: ByteSource>(
  _ tree: Tree, at valueAt: UInt64, length valueLength: UInt64, index: Int
) -> (offset: UInt64, length: UInt64) {
  let end = valueAt + valueLength
  var at = valueAt
  var position = 0
  while at < end {
    let start = at
    while at < end, tree.byteAt(at) != 0 { at += 1 }
    if position == index { return (start, at - start) }
    position += 1
    at += 1
  }
  return (0, 0)
}

/// Write the already validated references of one consumer node.
private func writeLinkReferences<Tree: ByteSource>(
  _ tree: Tree, at valueAt: UInt64, length valueLength: UInt64,
  namesAt: UInt64, namesLength: UInt64,
  providers: UnsafeBufferPointer<DeviceTreeFirmwareProvider>,
  consumerNameOffset: UInt64, consumerNameLength: UInt64,
  into references: UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>, first: Int
) {
  var at = valueAt
  let end = valueAt + valueLength
  var index = 0
  while at < end {
    let handle = treeCell(tree, at: at)
    at += 4
    // Validation has already proved that the provider exists and is enabled.
    guard let provider = linkProvider(handle, providers: providers) else { return }
    let cells = provider.specifierCells
    let specifierAt = at
    at += UInt64(cells) * 4
    let name: (offset: UInt64, length: UInt64) = namesLength == 0
      ? (0, 0)
      : stringListEntry(tree, at: namesAt, length: namesLength, index: index)
    references.initializeElement(
      at: first + index,
      to: DeviceTreeFirmwareReference(
        consumerNameOffset: consumerNameOffset, consumerNameLength: consumerNameLength,
        providerHandle: handle, specifierOffset: specifierAt, specifierCells: cells,
        referenceIndex: UInt32(index), nameOffset: name.offset, nameLength: name.length))
    index += 1
  }
}

private func readFirmwareLinks<Tree: ByteSource>(
  _ tree: Tree,
  providerCellsName: StaticString,
  referenceName: StaticString,
  referenceNamesName: StaticString,
  providers: UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>,
  references: UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkScanFrame>
) -> Result<DeviceTreeFirmwareLinkTables, DeviceTreeFirmwareLinkFailure> {
  // First read and write the provider table while validating the complete
  // tree structure. A later failure means the caller discards all output, so
  // these initialized bytes are never publication by themselves.
  let providerScan = scanLinkNodes(
    tree, providerCellsName: providerCellsName, referenceName: referenceName,
    referenceNamesName: referenceNamesName, scratch: scratchNodes,
    writeProviders: providers, validateReferencesAgainst: nil as UnsafeBufferPointer<DeviceTreeFirmwareProvider>?, writeReferences: nil as UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>?)
  let providerCount: Int
  switch providerScan {
  case .failure(let failure): return .failure(linkFailure(failure))
  case .success(let counts): providerCount = counts.providers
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

  // Validate every reference and count them before writing the output. This
  // pass also proves names-list cardinality and malformed tuple widths.
  let validationScan = scanLinkNodes(
    tree, providerCellsName: providerCellsName, referenceName: referenceName,
    referenceNamesName: referenceNamesName, scratch: scratchNodes,
    writeProviders: nil as UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>?, validateReferencesAgainst: initializedProviders,
    writeReferences: nil as UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>?)
  let requiredReferences: Int
  switch validationScan {
  case .failure(let failure): return .failure(linkFailure(failure))
  case .success(let counts): requiredReferences = counts.references
  }
  guard requiredReferences <= references.count else { return .failure(.capacity) }

  // Final pass: write exactly what the validation pass accepted. Because the
  // tree is immutable input, the parse cannot diverge between these passes.
  let writeScan = scanLinkNodes(
    tree, providerCellsName: providerCellsName, referenceName: referenceName,
    referenceNamesName: referenceNamesName, scratch: scratchNodes,
    writeProviders: nil as UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>?, validateReferencesAgainst: initializedProviders,
    writeReferences: references)
  let referenceCount: Int
  switch writeScan {
  case .failure(let failure): return .failure(linkFailure(failure))
  case .success(let counts): referenceCount = counts.references
  }
  guard referenceCount == requiredReferences else { return .failure(.malformedReference) }
  return .success(
    DeviceTreeFirmwareLinkTables(providerCount: providerCount, referenceCount: referenceCount))
}

/// Read a flattened devicetree's `power-domains` links.
///
/// Every node with `#power-domain-cells` is a provider record, whether or not
/// it is referenced; enabled consumers' `power-domains` tuples are validated
/// against those providers' phandles and cell widths. `power-domain-names`,
/// when present, must contain exactly one nonempty string per reference. The
/// provider prefix is sorted by phandle so lookups are logarithmic, while
/// references are written in tree order. Specifiers remain in the immutable
/// tree and are read through `DeviceTreeFirmwareReference.specifierCell`.
///
/// The tree is read a constant number of times from start to end and no heap
/// storage is allocated. `scratchNodes` needs one element per level of node
/// nesting. On failure the caller must discard every output byte; failure can
/// follow provider initialization because the whole tree has to be consumed
/// before malformed or duplicate evidence is known.
public func deviceTreePowerDomains<Tree: ByteSource>(
  _ tree: Tree,
  providers: UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>,
  references: UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkScanFrame>
) -> Result<DeviceTreeFirmwareLinkTables, DeviceTreeFirmwareLinkFailure> {
  readFirmwareLinks(
    tree, providerCellsName: "#power-domain-cells", referenceName: "power-domains",
    referenceNamesName: "power-domain-names", providers: providers,
    references: references, scratchNodes: scratchNodes)
}

/// Read a flattened devicetree's consumer `clocks` links.
///
/// Every node with `#clock-cells` is a provider record. Enabled consumers'
/// `clocks` tuples are validated against provider phandles and cell widths;
/// `clock-names`, when present, must contain exactly one nonempty string per
/// reference. The decoder does not infer clock semantics from indices or
/// names: it preserves the exact specifier bytes and consumer-supplied name
/// positions so a machine composition can bind them to its clock driver.
/// Output ordering, scratch and failure ownership are the same as for
/// `deviceTreePowerDomains`.
public func deviceTreeClocks<Tree: ByteSource>(
  _ tree: Tree,
  providers: UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>,
  references: UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkScanFrame>
) -> Result<DeviceTreeFirmwareLinkTables, DeviceTreeFirmwareLinkFailure> {
  readFirmwareLinks(
    tree, providerCellsName: "#clock-cells", referenceName: "clocks",
    referenceNamesName: "clock-names", providers: providers,
    references: references, scratchNodes: scratchNodes)
}

/// Read a flattened devicetree's consumer `resets` links.
///
/// Every node with `#reset-cells` is a provider record. Enabled consumers'
/// `resets` tuples are validated against provider phandles and cell widths;
/// `reset-names`, when present, must contain exactly one nonempty string per
/// reference. The decoder does not infer assert, deassert or pulse semantics
/// from an index or name: it preserves the exact specifier bytes and
/// consumer-supplied name positions so a machine composition can bind them to
/// its reset-controller driver. Output ordering, scratch and failure
/// ownership are the same as for `deviceTreePowerDomains`.
public func deviceTreeResets<Tree: ByteSource>(
  _ tree: Tree,
  providers: UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>,
  references: UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkScanFrame>
) -> Result<DeviceTreeFirmwareLinkTables, DeviceTreeFirmwareLinkFailure> {
  readFirmwareLinks(
    tree, providerCellsName: "#reset-cells", referenceName: "resets",
    referenceNamesName: "reset-names", providers: providers,
    references: references, scratchNodes: scratchNodes)
}

/// Read a flattened devicetree's consumer `interconnects` links.
///
/// Every node with `#interconnect-cells` is a provider record. Enabled
/// consumers' `interconnects` tuples are validated against provider phandles
/// and cell widths; `interconnect-names`, when present, must contain exactly
/// one nonempty string per interconnect path. The specifier often names the
/// master and slave endpoints of a path, but the binding leaves that meaning
/// to the provider: this decoder preserves the exact cells and never invents
/// a fixed endpoint width or bandwidth policy. Output ordering, scratch and
/// failure ownership are the same as for `deviceTreePowerDomains`.
public func deviceTreeInterconnects<Tree: ByteSource>(
  _ tree: Tree,
  providers: UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>,
  references: UnsafeMutableBufferPointer<DeviceTreeFirmwareReference>,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkScanFrame>
) -> Result<DeviceTreeFirmwareLinkTables, DeviceTreeFirmwareLinkFailure> {
  readFirmwareLinks(
    tree, providerCellsName: "#interconnect-cells", referenceName: "interconnects",
    referenceNamesName: "interconnect-names", providers: providers,
    references: references, scratchNodes: scratchNodes)
}

/// The provider record for `handle` in the initialized, sorted provider
/// prefix returned by `deviceTreePowerDomains`, `deviceTreeClocks`,
/// `deviceTreeResets`, `deviceTreeInterconnects` or `deviceTreeRegulators`.
///
/// The lookup is binary and performs no scan of unused output capacity. Nil
/// means the handle is zero, `.max` or not a provider in that prefix; it does
/// not revalidate whether the provider is enabled, because a composition may
/// need disabled firmware evidence for audit even though references to it are
/// malformed.
public func deviceTreeFirmwareProvider(
  handle: UInt32, providers: UnsafeBufferPointer<DeviceTreeFirmwareProvider>
) -> DeviceTreeFirmwareProvider? {
  guard handle != 0, handle != .max else { return nil }
  return linkProvider(handle, providers: providers)
}

/// A unique power-ordering fact projected from firmware-link references.
///
/// The endpoints are opaque devicetree node identities (the offsets carried
/// by the decoded provider and consumer records), not DeviceKit registry
/// identifiers. A machine composition maps them to registry devices when it
/// binds the firmware tree to DeviceKit. Sorting and deduplication mean that
/// several clocks or domain specifiers supplied by one provider node still
/// produce one power-ordering edge for the consumer/provider pair.
public struct DeviceTreeFirmwareLinkDependency: Equatable, Sendable {
  public let consumerNodeOffset: UInt64
  public let consumerNameLength: UInt64
  public let providerNodeOffset: UInt64
  public let providerNameLength: UInt64
  public let providerHandle: UInt32

  public init(
    consumerNodeOffset: UInt64, consumerNameLength: UInt64,
    providerNodeOffset: UInt64, providerNameLength: UInt64, providerHandle: UInt32
  ) {
    self.consumerNodeOffset = consumerNodeOffset
    self.consumerNameLength = consumerNameLength
    self.providerNodeOffset = providerNodeOffset
    self.providerNameLength = providerNameLength
    self.providerHandle = providerHandle
  }
}

/// Project decoded references into unique consumer-to-provider dependency
/// edges.
///
/// `references` and `providers` must be the initialized prefixes produced by
/// one successful call to `deviceTreePowerDomains`, `deviceTreeClocks`,
/// `deviceTreeResets`, `deviceTreeInterconnects` or `deviceTreeRegulators`
/// (or a consistent pair of such prefixes).
/// `dependencies` must have room for every reference; the returned count is
/// normally smaller because duplicate
/// consumer/provider pairs are compacted. The projection validates every
/// reference before the first output write, heapsorts the caller-pinned edges
/// without allocation and compacts exact duplicate pairs. Nil means storage
/// is short or a reference names a handle absent from the provider prefix.
public func deviceTreeFirmwareLinkDependencies(
  references: UnsafeBufferPointer<DeviceTreeFirmwareReference>,
  providers: UnsafeBufferPointer<DeviceTreeFirmwareProvider>,
  into dependencies: UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkDependency>
) -> Int? {
  guard dependencies.count >= references.count else { return nil }
  for reference in references {
    guard deviceTreeFirmwareProvider(handle: reference.providerHandle, providers: providers) != nil
    else { return nil }
  }

  for index in references.indices {
    let reference = references[index]
    // The first pass proved this lookup. The zero fallback is never written
    // because a missing provider returns before the write pass.
    guard let provider = deviceTreeFirmwareProvider(
      handle: reference.providerHandle, providers: providers)
    else { return nil }
    dependencies.initializeElement(
      at: index,
      to: DeviceTreeFirmwareLinkDependency(
        consumerNodeOffset: reference.consumerNameOffset,
        consumerNameLength: reference.consumerNameLength,
        providerNodeOffset: provider.nodeNameOffset,
        providerNameLength: provider.nodeNameLength,
        providerHandle: reference.providerHandle))
  }

  sortLinkDependencies(dependencies, count: references.count)
  var write = 0
  for read in references.indices {
    guard read == 0 || !sameLinkDependency(dependencies[read], dependencies[read - 1]) else {
      continue
    }
    if write != read { dependencies[write] = dependencies[read] }
    write += 1
  }
  return write
}

private func sameLinkDependency(
  _ left: DeviceTreeFirmwareLinkDependency, _ right: DeviceTreeFirmwareLinkDependency
) -> Bool {
  left.consumerNodeOffset == right.consumerNodeOffset
    && left.providerNodeOffset == right.providerNodeOffset
}

private func sortLinkDependencies(
  _ dependencies: UnsafeMutableBufferPointer<DeviceTreeFirmwareLinkDependency>, count: Int
) {
  guard count > 1 else { return }
  func less(
    _ left: DeviceTreeFirmwareLinkDependency, _ right: DeviceTreeFirmwareLinkDependency
  ) -> Bool {
    if left.consumerNodeOffset != right.consumerNodeOffset {
      return left.consumerNodeOffset < right.consumerNodeOffset
    }
    if left.providerNodeOffset != right.providerNodeOffset {
      return left.providerNodeOffset < right.providerNodeOffset
    }
    return left.providerHandle < right.providerHandle
  }
  func swap(_ first: Int, _ second: Int) {
    guard first != second else { return }
    let value = dependencies[first]
    dependencies[first] = dependencies[second]
    dependencies[second] = value
  }
  func siftDown(_ start: Int, _ end: Int) {
    var root = start
    while true {
      var child = root * 2 + 1
      guard child <= end else { return }
      if child + 1 <= end, less(dependencies[child], dependencies[child + 1]) { child += 1 }
      guard less(dependencies[root], dependencies[child]) else { return }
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
