//! `cairn revert` and `cairn reapply` in a workspace: the server works the
//! revert out against the workspace's base (a three-way merge per path, see
//! the server's `Revert.swift`); the workspace writes the result as local
//! edits, and its conflicts as ordinary conflicts, in the files.

import CairnAPIExternalFramework
import CairnMerge
import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// The landed changes a workspace's edits revert or reapply, kept until a
/// push opens their request: it names the request and links it to them.
public struct PendingOrigin: Codable, Sendable, Equatable {
  /// `revert` or `reapply`.
  public var kind: String
  public var sequences: [UInt64]
  public var changesets: [UInt64]
  /// The request's title when the push gives none.
  public var title: String

  public init(kind: String, sequences: [UInt64], changesets: [UInt64], title: String) {
    self.kind = kind
    self.sequences = sequences
    self.changesets = changesets
    self.title = title
  }

  /// The server's `origin` field.
  public var value: JSONValue {
    .object([
      "kind": .string(kind),
      "sequences": .array(sequences.map { .number(Double($0)) }),
      "changesets": .array(changesets.map { .number(Double($0)) }),
    ])
  }
}

extension Workspace {
  /// Writes a revert (or reapply) plan from `POST /revert` into the
  /// workspace: each clean result as a local edit, each conflict into its
  /// file (markers, or `path~ours` / `path~theirs`), recorded like a sync's
  /// so `cairn merge --abort` undoes it. The plan must be for this
  /// workspace's base, and no path it touches may have local edits.
  public func applyRevert(_ plan: JSONValue) async throws -> JSONValue {
    try await acquireOperation()
    defer { releaseOperation() }
    try SyncJournal.recover(state: state(), store: store)
    try await refuseUnresolved("revert")
    let st = state()
    let kind = plan["direction"]?.string ?? "revert"
    guard let onto = plan["onto"]?.unsignedInteger, onto == st.base else {
      throw ClientError(
        "the \(kind) was worked out for sequence \(plan["onto"]?.unsignedInteger.map(String.init) ?? "?") and this workspace is at \(st.base)")
    }
    let ops = plan["ops"]?.array ?? []
    let planned = plan["conflicts"]?.array ?? []
    var touched = Set(ops.compactMap { $0["path"]?.string })
    touched.formUnion(planned.compactMap { $0["path"]?.string })
    for move in plan["moves"]?.array ?? [] {
      if let from = move["from"]?.string { touched.insert(from) }
      if let to = move["to"]?.string { touched.insert(to) }
    }
    let outside = touched.filter { !view.covers($0) }.sorted()
    guard outside.isEmpty else {
      throw ClientError(
        "the \(kind) touches \(outside.joined(separator: ", ")), outside this workspace's folder")
    }
    let (local, _) = try await changes(st)
    let edited = touched.filter { local[$0] != nil }.sorted()
    guard edited.isEmpty else {
      throw ClientError(
        "the \(kind) touches files changed here: \(edited.joined(separator: ", ")); push those changes or undo them first")
    }

    // The way back, for `merge --abort`: what the base holds at each path.
    var restore: [String: String?] = [:]
    var restoreLinks: [String] = []
    for path in touched.sorted() {
      let entry = try await view.entry(api: api, at: st.base, path: path)
        .flatMap { $0.isDirectory ? nil : $0 }
      restore[path] = .some(entry?.id)
      if entry?.isLink == true { restoreLinks.append(path) }
    }

    for op in ops {
      guard let path = op["path"]?.string else { continue }
      let full = diskPath(st.filesRootURL, path)
      switch op["op"]?.string {
      case "put":
        guard let blobId = op["blob"]?.string else { continue }
        try await ensureDirectory(parent(path))
        try writeThrough(full, try await blob(blobId))
        let executable = op["executable"]?.boolean ?? false
        if chmod(full.path(percentEncoded: false), executable ? 0o755 : 0o644) != 0 {
          throw posixFailure("set the executable bit of", path: full)
        }
      case "link":
        guard let blobId = op["blob"]?.string else { continue }
        try await ensureDirectory(parent(path))
        try writeLink(full, target: try await blob(blobId))
      case "delete":
        if (try? FileStat.lookup(full)) != nil {
          do {
            try FileManager.default.removeItem(at: full)
          } catch {
            throw ClientError("remove \(full.path(percentEncoded: false))", underlying: error)
          }
        }
      default:
        throw ClientError("the \(kind) has an operation this client does not know: \(op)")
      }
    }

    // Conflicts: here "ours" is the workspace (main at its base) and
    // "theirs" the side being applied, so the markers read main first.
    let sequences = (plan["sequences"]?.array ?? []).compactMap(\.unsignedInteger)
    let what = "\(kind) of \(sequences.map(String.init).joined(separator: ", "))"
    let labels = MergeLabels(main: "main (seq \(st.base))", base: "base", ours: what)
    var conflicts: [String: Conflict] = [:]
    for item in planned {
      guard let path = item["path"]?.string else { continue }
      let main = item["main"]?.string
      let applied = item["ours"]?.string
      let conflictKind: ConflictKind
      switch item["kind"]?.string {
      case "modify-delete": conflictKind = .deletedByUs
      case "delete-modify": conflictKind = .deletedByThem
      case "add-add": conflictKind = .bothAdded
      default: conflictKind = .bothModified
      }
      let conflict = Conflict(
        kind: conflictKind, base: item["base"]?.string, ours: main, theirs: applied)
      let linked = item["kind"]?.string == "kind" || restoreLinks.contains(path)
      conflicts[path] = try await materializeConflict(
        st, path: path, conflict: conflict, first: main, last: applied, labels: labels,
        linked: linked)
    }

    let origin = PendingOrigin(
      kind: kind, sequences: sequences,
      changesets: (plan["changesets"]?.array ?? []).compactMap(\.unsignedInteger),
      title: plan["title"]?.string ?? "\(kind == "revert" ? "Revert" : "Reapply"): \(sequences)")
    try await update { state in
      state.origin = origin
      if !conflicts.isEmpty {
        state.merge = MergeState(
          from: st.base, conflicts: conflicts, restore: restore,
          restoreLinks: restoreLinks.isEmpty ? nil : restoreLinks)
      }
    }
    if !st.full {
      await platform.changed(workspace: self)
    }
    let listed = conflicts.sorted { $0.key < $1.key }.map { path, conflict in
      var entry = ConflictEntry(path: path, conflict: conflict)
      entry.remains = remains(state(), path, conflict).note
      return conflictEntryValue(entry)
    }
    return .object([
      "title": .string(origin.title),
      "files": .number(Double(ops.count)),
      "conflicts": .array(listed),
      "base": .number(Double(st.base)),
    ])
  }
}
