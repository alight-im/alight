// Registry access projection (DeviceKit.md section 5.4). The registry stores
// complete nodes; this pure projection is what a client is entitled to see.
// Family publication policy is supplied by the normative family composition:
// this mechanism owns the filtering, not the list of properties a family
// publishes.

/// Who is reading the registry. `system` is the system role. Every other
/// reader must already be a family client principal; the same authority rule
/// as endpoint connection decides which families it can see.
public enum RegistryViewer: Equatable, Sendable {
  case system
  case familyClient(FamilyClientPrincipal)
}

public enum RegistryVisibility {
  /// The families of this node the principal may use under section 18.4.
  public static func visibleFamilies(
    of node: NodeInfo, for principal: FamilyClientPrincipal
  ) -> [String] {
    node.families.filter { family in
      FamilyAuthority.evaluate(family: family, node: node, principal: principal) == .allow
    }
  }

  /// Project one registry node for one viewer. The system role sees the
  /// complete record. A family client sees nothing when it may use none of
  /// the node's families. Applications additionally see only the visible
  /// family names and the union of properties those families publish to
  /// applications; `publishesApplicationProperty(family, key)` is the
  /// family-owned publication decision (DV-022).
  public static func project(
    node: NodeInfo, for viewer: RegistryViewer,
    publishesApplicationProperty: (String, String) -> Bool = { _, _ in false }
  ) -> NodeInfo? {
    switch viewer {
    case .system:
      return node
    case .familyClient(let principal):
      let families = visibleFamilies(of: node, for: principal)
      guard !families.isEmpty else { return nil }
      guard case .application = principal else { return node }

      var projected = node
      projected.families = families
      var properties: [String: PropertyValue] = [:]
      for family in families {
        for (key, value) in node.properties where publishesApplicationProperty(family, key) {
          properties[key] = value
        }
      }
      projected.properties = properties
      return projected
    }
  }

  /// Apply projection to a query result in stable node order. This batch
  /// projection is for watchers and other already-filtered server-side sets;
  /// client queries must use `find` below so projection happens before query
  /// matching.
  public static func project(
    nodes: [NodeInfo], for viewer: RegistryViewer,
    publishesApplicationProperty: (String, String) -> Bool = { _, _ in false }
  ) -> [NodeInfo] {
    nodes.compactMap {
      project(
        node: $0, for: viewer,
        publishesApplicationProperty: publishesApplicationProperty)
    }
  }

  /// Evaluate a client query without making hidden properties or families an
  /// existence oracle: every node is first projected for the viewer, then the
  /// query is matched against only the visible snapshot. Input order is
  /// preserved; `DeviceKitRegistry.find` supplies stable node order.
  public static func find(
    in nodes: [NodeInfo], query: RegistryQuery, viewer: RegistryViewer,
    publishesApplicationProperty: (String, String) -> Bool = { _, _ in false }
  ) -> [NodeInfo] {
    project(
      nodes: nodes, for: viewer,
      publishesApplicationProperty: publishesApplicationProperty
    ).filter { query.matches($0) }
  }
}
