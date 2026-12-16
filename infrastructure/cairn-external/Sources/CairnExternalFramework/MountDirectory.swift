/// Compact ownership index for mount admission. The daemon owns registration
/// changes. No populated paths, cached objects or workspace actors are kept
/// here. A lookup visits only the components of the requested path.
struct MountDirectory: Sendable {
  private struct Revival: Hashable {
    let root: String
    let repo: String
    let prefix: String
  }

  private enum Registration {
    case active(Set<String>)
    case pruned(Revival)
  }

  private struct Identity: Hashable {
    let repo: String
    let prefix: String
  }

  private var registrations: [String: Registration] = [:]
  /// What each active record mounts, so a connect checks that its record
  /// still stands without decoding it again.
  private var identities: [String: Identity] = [:]
  private var owners: [String: Set<String>] = [:]
  private var descendants: [String: Int] = [:]
  private var pruned: [Revival: Set<String>] = [:]
  private var prunedAtRoot: [String: Set<String>] = [:]

  /// Roots are already normalized. Distinct records may name the same
  /// tree, so removing one must never release the remaining owner's lock.
  mutating func record(id: String, roots: Set<String>) {
    remove(id: id)
    registrations[id] = .active(roots)
    for root in roots {
      owners[root, default: []].insert(id)
      var path = root[...]
      while let separator = path.lastIndex(of: "\\") {
        path = path[..<separator]
        descendants[String(path), default: 0] += 1
      }
    }
  }

  mutating func record(_ state: WorkspaceState) {
    if state.pruned != nil {
      remove(id: state.id)
      let key = Revival(
        root: Control.norm(state.requestedRoot ?? state.root), repo: state.repo, prefix: state.prefix)
      registrations[state.id] = .pruned(key)
      pruned[key, default: []].insert(state.id)
      prunedAtRoot[key.root, default: []].insert(state.id)
    } else {
      var roots = Set([Control.norm(state.root)])
      if let requested = state.requestedRoot, requested != state.root {
        roots.insert(Control.norm(requested))
      }
      record(id: state.id, roots: roots)
      identities[state.id] = Identity(repo: state.repo, prefix: state.prefix)
    }
  }

  /// Whether `id` is an active (not pruned) registration of `repo` at
  /// `prefix`.
  func isActive(id: String, repo: String, prefix: String) -> Bool {
    guard case .active = registrations[id] else { return false }
    return identities[id] == Identity(repo: repo, prefix: prefix)
  }

  mutating func remove(id: String) {
    identities[id] = nil
    guard let registration = registrations.removeValue(forKey: id) else { return }
    switch registration {
    case .active(let roots):
      for root in roots {
        owners[root]?.remove(id)
        if owners[root]?.isEmpty == true { owners[root] = nil }
        var path = root[...]
        while let separator = path.lastIndex(of: "\\") {
          path = path[..<separator]
          let ancestor = String(path)
          descendants[ancestor, default: 0] -= 1
          if descendants[ancestor] == 0 { descendants[ancestor] = nil }
        }
      }
    case .pruned(let key):
      pruned[key]?.remove(id)
      if pruned[key]?.isEmpty == true { pruned[key] = nil }
      prunedAtRoot[key.root]?.remove(id)
      if prunedAtRoot[key.root]?.isEmpty == true { prunedAtRoot[key.root] = nil }
    }
  }

  var activeRoots: Set<String> { Set(owners.keys) }

  /// Unmount can forget a disconnected workspace. Include transitive
  /// duplicate aliases so it chooses the same owner as restore, without
  /// decoding any unrelated registrations.
  func candidates(containing root: String) -> Set<String> {
    var records: Set<String> = []
    var visited: Set<String> = []
    var pending: [String] = []
    var path = root[...]
    while true {
      let key = String(path)
      if let ids = prunedAtRoot[key] { records.formUnion(ids) }
      if owners[key] != nil { pending.append(key) }
      guard let separator = path.lastIndex(of: "\\") else { break }
      path = path[..<separator]
    }
    while let key = pending.popLast() {
      guard visited.insert(key).inserted, let ids = owners[key] else { continue }
      for id in ids where records.insert(id).inserted {
        if case .active(let aliases) = registrations[id] {
          pending.append(contentsOf: aliases)
        }
      }
    }
    return records
  }

  func overlaps(_ root: String) -> Bool {
    if descendants[root] != nil { return true }
    var path = root[...]
    while true {
      if owners[String(path)] != nil { return true }
      guard let separator = path.lastIndex(of: "\\") else { return false }
      path = path[..<separator]
    }
  }

  /// Whether `path` is inside (or is) the root of an active registration.
  func registersPath(_ path: String) -> Bool {
    var candidate = path[...]
    while true {
      if owners[String(candidate)] != nil { return true }
      guard let separator = candidate.lastIndex(of: "\\") else { return false }
      candidate = candidate[..<separator]
    }
  }

  func revival(root: String, repo: String, prefix: String) -> String? {
    pruned[Revival(root: root, repo: repo, prefix: prefix)]?.first
  }
}
