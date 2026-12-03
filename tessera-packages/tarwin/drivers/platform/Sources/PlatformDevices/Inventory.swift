// The composed platform inventory: one list of platform nodes whichever
// firmware description the machine has (Tarwin.md section 5: ACPI on UEFI
// systems, a device tree otherwise), indexed by path, by parent and by
// identity so a lookup never walks the whole list.

import TarwinDeviceKit

/// The firmware description the boot handed over.
public enum PlatformFirmware: Sendable {
  /// A flattened device tree blob.
  case deviceTree([UInt8])
  /// The DSDT followed by every SSDT, each a whole table with its header.
  case acpi(definitionBlocks: [[UInt8]])
}

public enum PlatformRefusal: Error, Equatable, Sendable {
  case deviceTree(DeviceTreeRefusal)
  /// The DSDT is not a definition block, so there is no namespace at all.
  case differentiatedTable(AMLError)
}

/// Something in the firmware description that was left out, and why.
public struct PlatformDiagnostic: Equatable, Sendable {
  public let subject: String
  public let error: AMLError
}

public struct PlatformInventory: Sendable {
  /// The described devices: in firmware order as first enumerated, parents
  /// before children. Devices that come and go afterwards (`ACPIPlatform`)
  /// do not keep that order.
  public private(set) var nodes: [PlatformNode]
  /// ACPI devices named only by `_ADR`, for the bus drivers that publish them.
  public private(set) var addressed: [(path: String, address: UInt64)]
  /// What the first enumeration left out.
  public let diagnostics: [PlatformDiagnostic]
  private var byPath: [String: Int]
  private var byParent: [String: PositionList]
  private var roots: PositionList
  private var byIdentity: [String: PositionList]
  private var addressedByPath: [String: Int]

  public init(
    nodes: [PlatformNode], addressed: [(path: String, address: UInt64)] = [],
    diagnostics: [PlatformDiagnostic] = []
  ) {
    self.nodes = []
    self.addressed = []
    self.diagnostics = diagnostics
    byPath = [:]
    byParent = [:]
    roots = PositionList()
    byIdentity = [:]
    addressedByPath = [:]
    self.nodes.reserveCapacity(nodes.count)
    for node in nodes { insert(node) }
    for entry in addressed { setAddress(entry.address, of: entry.path) }
  }

  // MARK: Changes
  //
  // Each costs what the device itself holds: its index entries. Nothing
  // walks the inventory, the device's siblings or the other devices that
  // answer to its identifiers.

  /// Adds a node, or replaces the one at its path.
  mutating func insert(_ node: PlatformNode) {
    if byPath[node.path] != nil { remove(node.path) }
    let index = nodes.count
    nodes.append(node)
    link(index)
  }

  /// Removes the node at `path`; whether there was one. Nodes listed under
  /// it are not touched: the caller removes them first.
  @discardableResult
  mutating func remove(_ path: String) -> Bool {
    guard let index = byPath[path] else { return false }
    unlink(index)
    let last = nodes.count - 1
    if index != last {
      // The last node takes the freed position.
      unlink(last)
      nodes[index] = nodes[last]
      nodes.removeLast()
      link(index)
    } else {
      nodes.removeLast()
    }
    return true
  }

  private mutating func link(_ index: Int) {
    let node = nodes[index]
    byPath[node.path] = index
    if let parent = node.parentPath {
      byParent[parent, default: PositionList()].append(index)
    } else {
      roots.append(index)
    }
    for identity in node.identities {
      byIdentity[identity, default: PositionList()].append(index)
    }
  }

  private mutating func unlink(_ index: Int) {
    let node = nodes[index]
    byPath[node.path] = nil
    if let parent = node.parentPath {
      byParent[parent]?.remove(index)
      if byParent[parent]?.items.isEmpty == true { byParent[parent] = nil }
    } else {
      roots.remove(index)
    }
    for identity in node.identities {
      byIdentity[identity]?.remove(index)
      if byIdentity[identity]?.items.isEmpty == true { byIdentity[identity] = nil }
    }
  }

  /// The `_ADR` of the device at `path`, when it is named only by one.
  public func address(of path: String) -> UInt64? {
    addressedByPath[path].map { addressed[$0].address }
  }

  /// Records (or, with nil, forgets) the `_ADR` of the device at `path`.
  /// Returns the address it had.
  @discardableResult
  mutating func setAddress(_ address: UInt64?, of path: String) -> UInt64? {
    let old = addressedByPath[path].map { addressed[$0].address }
    if let address {
      if let index = addressedByPath[path] {
        addressed[index].address = address
      } else {
        addressedByPath[path] = addressed.count
        addressed.append((path, address))
      }
    } else if let index = addressedByPath.removeValue(forKey: path) {
      let last = addressed.count - 1
      if index != last {
        addressed[index] = addressed[last]
        addressedByPath[addressed[index].path] = index
      }
      addressed.removeLast()
    }
    return old
  }

  public func node(at path: String) -> PlatformNode? { byPath[path].map { nodes[$0] } }

  /// The nodes directly under `path`, or under the platform root for nil.
  public func children(of path: String?) -> [PlatformNode] {
    (path.map { byParent[$0]?.items ?? [] } ?? roots.items).map { nodes[$0] }
  }

  /// Every node that answers to `identity` (a `compatible` string, an `_HID`
  /// or a `_CID`).
  public func nodes(answeringTo identity: String) -> [PlatformNode] {
    (byIdentity[identity]?.items ?? []).map { nodes[$0] }
  }

  /// The nodes `dictionary` matches with how specifically each is matched
  /// (0 is the node's own most specific identity). A dictionary that names
  /// identities exactly is answered from the identity index; any other form
  /// is tried against every node.
  public func candidates(for dictionary: MatchDictionary) -> [(node: PlatformNode, rank: Int)] {
    var named: [String]?
    for (key, form) in dictionary.forms
    where key == "dt.compatible" || key == "acpi.hid" || key == "acpi.cid" {
      switch form {
      case .scalar(.string(let identity)): named = [identity]
      case .anyOf(let values):
        named = values.compactMap { if case .string(let identity) = $0 { identity } else { nil } }
      default: continue
      }
      break
    }
    var indices: [Int]
    if let named {
      indices = Array(Set(named.flatMap { byIdentity[$0]?.items ?? [] })).sorted()
    } else {
      indices = Array(nodes.indices)
    }
    return indices.compactMap { index in
      nodes[index].matchRank(dictionary).map { (nodes[index], $0) }
    }
  }
}

/// Builds the platform inventory from the machine's firmware description.
/// `host` carries out the hardware accesses ACPI methods make while they are
/// evaluated; it is not used for a device tree.
public func platformInventory(
  _ firmware: PlatformFirmware, host: any AMLHost = AMLIsolatedHost()
) -> Result<PlatformInventory, PlatformRefusal> {
  switch firmware {
  case .deviceTree(let blob):
    switch deviceTreePlatformNodes(blob) {
    case .success(let nodes): return .success(PlatformInventory(nodes: nodes))
    case .failure(let refusal): return .failure(.deviceTree(refusal))
    }
  case .acpi(let blocks):
    return acpiInventory(blocks, host: host).map(\.inventory)
  }
}

/// Loads the definition blocks into a fresh namespace and enumerates it.
func acpiInventory(_ blocks: [[UInt8]], host: any AMLHost) -> Result<
  (namespace: AMLNamespace, inventory: PlatformInventory), PlatformRefusal
> {
  let namespace = AMLNamespace(host: host)
  var diagnostics: [PlatformDiagnostic] = []
  for (index, block) in blocks.enumerated() {
    if case .failure(let error) = namespace.load(table: block) {
      // Without a DSDT nothing can be trusted to be complete. A later
      // table that fails loses only what it had not yet defined.
      if index == 0, error == .notADefinitionBlock {
        return .failure(.differentiatedTable(error))
      }
      diagnostics.append(PlatformDiagnostic(subject: "definition block \(index)", error: error))
    }
  }
  guard !blocks.isEmpty else { return .failure(.differentiatedTable(.notADefinitionBlock)) }
  let found = acpiPlatformNodes(namespace)
  for failure in found.unevaluated {
    diagnostics.append(
      PlatformDiagnostic(subject: failure.path + "." + failure.object, error: failure.error))
  }
  return .success(
    (
      namespace,
      PlatformInventory(nodes: found.nodes, addressed: found.addressed, diagnostics: diagnostics)
    ))
}

/// Node positions under one key (a parent, an identifier), with removal
/// that does not walk the list: a bus of thousands of siblings loses one
/// device at the cost of one.
struct PositionList: Sendable {
  private(set) var items: [Int] = []
  private var place: [Int: Int] = [:]

  mutating func append(_ index: Int) {
    guard place[index] == nil else { return }
    place[index] = items.count
    items.append(index)
  }

  mutating func remove(_ index: Int) {
    guard let at = place.removeValue(forKey: index) else { return }
    let last = items.count - 1
    if at != last {
      items[at] = items[last]
      place[items[at]] = at
    }
    items.removeLast()
  }
}
