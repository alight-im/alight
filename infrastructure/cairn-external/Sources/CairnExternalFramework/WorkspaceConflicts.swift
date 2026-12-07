//! Conflicts as files, the way git leaves them.
//!
//! A conflicted text file holds diff3 markers: main's lines first, then the
//! base's, then the change's. A conflict that markers cannot show (a binary
//! file, a file against a link, a file one side deleted) keeps one version
//! at the path and both sides beside it as `path~ours` and `path~theirs`.
//! Resolving is editing: once no marker remains (or both side files are
//! gone), the conflict is over, and `cairn push` or `cairn sync` takes the
//! file as it is. There is no separate step and nothing interactive.
//!
//! Each resolved hunk is remembered on this machine (git's rerere): when the
//! same hunk comes back, from another sync or another revision of the same
//! request, it is resolved the same way before anyone sees it.

import CairnAPIExternalFramework
import CairnMerge
import Foundation

/// The side files of a conflict that markers cannot show.
public enum ConflictSide: String, Sendable, CaseIterable {
  case ours, theirs

  /// `path~ours` or `path~theirs`.
  public func file(_ path: String) -> String { "\(path)~\(rawValue)" }
}

/// What a conflicted path still needs, as `cairn status` says it.
public enum ConflictRemains: Sendable, Equatable {
  /// Nothing: the file is resolved, and the next push or sync takes it.
  case resolved
  /// Conflict markers are still in the file.
  case markers
  /// These side files are still there.
  case sideFiles([String])
  /// A conflict recorded before files held markers: `cairn add` marks it.
  case unmarked

  public var note: String {
    switch self {
    case .resolved: "resolved: the next push or sync takes the file as it is"
    case .markers: "edit the file to remove the conflict markers"
    case .sideFiles(let files):
      "make the file what it should be (or delete it), then delete \(files.joined(separator: " and "))"
    case .unmarked: "make the file right, then `cairn add` it"
    }
  }
}

extension Workspace {
  /// Every `path~ours` / `path~theirs` file that `merge` may have written:
  /// they are part of the conflict, never local changes to push.
  nonisolated func conflictSideFiles(_ merge: MergeState?) -> Set<String> {
    var files = Set<String>()
    for (path, conflict) in merge?.conflicts ?? [:] where conflict.sides == true {
      for side in ConflictSide.allCases { files.insert(side.file(path)) }
    }
    return files
  }

  /// Writes conflicted `path` into the workspace. `first` is the side
  /// shown first in markers (main's, or the workspace's for a revert),
  /// `last` the change being merged in; `conflict.ours` and
  /// `conflict.theirs` name the side files. A text conflict gets markers,
  /// with every hunk this machine resolved before replayed; when that
  /// resolves them all, the file is written clean and the answer is nil.
  /// `beforeWrite` is told each path first (a sync journals it).
  func materializeConflict(
    _ st: WorkspaceState, path: String, conflict: Conflict, first: String?, last: String?,
    labels: MergeLabels, linked: Bool, beforeWrite: (String) throws -> Void = { _ in }
  ) async throws -> Conflict? {
    var conflict = conflict
    let full = diskPath(st.filesRootURL, path)
    let textKinds: Set<ConflictKind> = [.bothModified, .bothAdded]
    if textKinds.contains(conflict.kind), !linked, let first, let last {
      var baseBytes = Data()
      if let base = conflict.base { baseBytes = try await blob(base) }
      let firstBytes = try await blob(first)
      let lastBytes = try await blob(last)
      if !isBinary(baseBytes), !isBinary(firstBytes), !isBinary(lastBytes) {
        let merged = threeWay(base: baseBytes, main: firstBytes, ours: lastBytes, labels: labels)
        let text: Data
        switch merged {
        case .clean(let bytes):
          text = bytes
        case .conflict(let marked?):
          guard let parsed = MarkedText(marked) else {
            text = marked
            break
          }
          let replayed = parsed.replaying(labels: labels) { hunk in recordedResolution(hunk) }
          text = replayed.text
          if replayed.remaining == 0 {
            try await ensureDirectory(parent(path))
            try beforeWrite(path)
            try writeThrough(full, text)
            return nil
          }
        case .conflict(nil):
          text = Data()
        }
        if case .clean = merged {
          try await ensureDirectory(parent(path))
          try beforeWrite(path)
          try writeThrough(full, text)
          return nil
        }
        if !text.isEmpty {
          try await ensureDirectory(parent(path))
          try beforeWrite(path)
          try writeThrough(full, text)
          try await cache.store(text)
          conflict.marked = blobId(of: text)
          conflict.sides = nil
          return conflict
        }
      }
    }
    // Markers cannot show it: both sides go beside the file.
    try await ensureDirectory(parent(path))
    for (side, blobId) in [(ConflictSide.ours, conflict.ours), (.theirs, conflict.theirs)] {
      let sidePath = side.file(path)
      guard let blobId else { continue }
      try beforeWrite(sidePath)
      try writeThrough(diskPath(st.filesRootURL, sidePath), try await blob(blobId))
    }
    conflict.sides = true
    conflict.marked = nil
    return conflict
  }

  /// What conflicted `path` still needs, read from the files as they are.
  nonisolated func remains(_ st: WorkspaceState, _ path: String, _ conflict: Conflict) -> ConflictRemains {
    if conflict.sides == true {
      let left = ConflictSide.allCases.map { $0.file(path) }.filter { side in
        (try? FileStat.lookup(diskPath(st.filesRootURL, side))) != nil
      }
      return left.isEmpty ? .resolved : .sideFiles(left)
    }
    guard conflict.marked != nil else { return .unmarked }
    let full = diskPath(st.filesRootURL, path)
    guard let bytes = try? Data(contentsOf: full) else {
      // Deleted: the resolution is that the file goes.
      return .resolved
    }
    return hasConflictMarkers(bytes) ? .markers : .resolved
  }

  /// Ends every conflict whose files are resolved: remembers how each
  /// hunk was resolved, and drops it from the merge. Answers what is still
  /// unresolved, with what each needs.
  @discardableResult
  func settleConflicts() async throws -> [(path: String, remains: ConflictRemains)] {
    let st = state()
    guard let merge = st.merge, !merge.conflicts.isEmpty else { return [] }
    var settled: [String] = []
    var open: [(String, ConflictRemains)] = []
    for (path, conflict) in merge.conflicts.sorted(by: { $0.key < $1.key }) {
      let left = remains(st, path, conflict)
      guard left == .resolved else {
        open.append((path, left))
        continue
      }
      settled.append(path)
      if let marked = conflict.marked {
        rememberResolution(marked: marked, resolved: diskPath(st.filesRootURL, path))
      }
    }
    if !settled.isEmpty {
      try await update { state in
        for path in settled { state.merge?.conflicts.removeValue(forKey: path) }
        if state.merge?.conflicts.isEmpty == true { state.merge = nil }
      }
    }
    return open
  }

  /// Removes a conflict's side files, if it has any.
  func removeSideFiles(_ st: WorkspaceState, _ path: String) throws {
    for side in ConflictSide.allCases {
      let full = diskPath(st.filesRootURL, side.file(path))
      if (try? FileStat.lookup(full)) != nil {
        do {
          try FileManager.default.removeItem(at: full)
        } catch {
          throw ClientError("remove \(full.path(percentEncoded: false))", underlying: error)
        }
      }
    }
  }

  // -- remembered resolutions (rerere) -------------------------------------------------

  /// `rerere/`: one file per resolved hunk, named by the hunk's sides,
  /// holding what it was resolved to. Shared by every workspace here.
  nonisolated var resolutionsDirectory: URL {
    store.home.appendingPathComponent("rerere", isDirectory: true)
  }

  /// How `hunk` was resolved before on this machine, if it was.
  nonisolated func recordedResolution(_ hunk: ConflictHunk) -> Data? {
    try? Data(contentsOf: resolutionsDirectory.appendingPathComponent(hunk.key))
  }

  /// Remembers what each hunk of the marked text `marked` became in the
  /// file at `resolved`. A file edited beyond its hunks, or gone, teaches
  /// nothing.
  nonisolated func rememberResolution(marked: String, resolved: URL) {
    guard let preimage = try? Data(contentsOf: cache.path(of: marked)),
      let parsed = MarkedText(preimage),
      let postimage = try? Data(contentsOf: resolved),
      !hasConflictMarkers(postimage),
      let chosen = parsed.resolutions(in: postimage)
    else { return }
    let directory = resolutionsDirectory
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      for (hunk, resolution) in zip(parsed.hunks, chosen) {
        try writeThrough(directory.appendingPathComponent(hunk.key), resolution)
      }
    } catch {
      noteFailure("remember a conflict resolution", error)
    }
  }
}
