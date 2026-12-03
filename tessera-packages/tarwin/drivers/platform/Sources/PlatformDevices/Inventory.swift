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
  public let nodes: [PlatformNode]
  /// ACPI devices named only by `_ADR`, for the bus drivers that publish them.
  public let addressed: [(path: String, address: UInt64)]
  public let diagnostics: [PlatformDiagnostic]
  private let byPath: [String: Int]
  private let byParent: [String: [Int]]
  private let roots: [Int]
  private let byIdentity: [String: [Int]]

  public init(
    nodes: [PlatformNode], addressed: [(path: String, address: UInt64)] = [],
    diagnostics: [PlatformDiagnostic] = []
  ) {
    self.nodes = nodes
    self.addressed = addressed
    self.diagnostics = diagnostics
    var byPath: [String: Int] = [:]
    var byParent: [String: [Int]] = [:]
    var roots: [Int] = []
    var byIdentity: [String: [Int]] = [:]
    for (index, node) in nodes.enumerated() {
      byPath[node.path] = index
      if let parent = node.parentPath { byParent[parent, default: []].append(index) } else {
        roots.append(index)
      }
      for identity in node.identities { byIdentity[identity, default: []].append(index) }
    }
    self.byPath = byPath
    self.byParent = byParent
    self.roots = roots
    self.byIdentity = byIdentity
  }

  public func node(at path: String) -> PlatformNode? { byPath[path].map { nodes[$0] } }

  /// The nodes directly under `path`, or under the platform root for nil.
  public func children(of path: String?) -> [PlatformNode] {
    (path.map { byParent[$0] ?? [] } ?? roots).map { nodes[$0] }
  }

  /// Every node that answers to `identity` (a `compatible` string, an `_HID`
  /// or a `_CID`), in firmware order.
  public func nodes(answeringTo identity: String) -> [PlatformNode] {
    (byIdentity[identity] ?? []).map { nodes[$0] }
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
      indices = Array(Set(named.flatMap { byIdentity[$0] ?? [] })).sorted()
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
      PlatformInventory(nodes: found.nodes, addressed: found.addressed, diagnostics: diagnostics))
  }
}
