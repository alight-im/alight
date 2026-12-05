//! Move-aware sync: carrying edits to content the other side moved.
//!
//! A sync used to stop with *deleted by them* whenever main deleted a file
//! the workspace had edited, even when main had only moved its content
//! (into another folder or package, renamed, split between files, lightly
//! edited on the way). And with *deleted by us* when the workspace had
//! moved a file main went on editing. Both are the same question, which
//! `CairnMerge.carryMovedEdits` answers: here the workspace finds the
//! candidates and writes the answer.
//!
//! - **Deleted by them.** The candidates are the files that the landed
//!   change which deleted the path added or changed (found by halving the
//!   synced range), the files the few changes before it added (a package
//!   is often created first and the old files deleted next), and files of
//!   the same name anywhere on main; all as they are on main now.
//! - **Deleted by us.** The candidates are the workspace's own added files.
//!
//! When every edit carries cleanly the edits land in the new files (as
//! local changes of the workspace), the old path follows the move and no
//! conflict is left. Otherwise the conflict stays, naming where the
//! content went, so `cairn status` points at it.

import CairnMerge
import CairnAPIExternalFramework
import Foundation

/// What main changed in a synced range.
struct UpstreamChanges: Sendable {
  /// Paths main added or changed, with their blob on main.
  var after: [String: String] = [:]
  /// Paths main deleted.
  var deleted: Set<String> = []
}

/// A path a sync found deleted on one side and edited on the other.
struct MoveQuestion: Sendable {
  /// The path, deleted on one side.
  var path: String
  /// Its blob at the base the edits were made on.
  var base: String
  /// Its edited blob (the side that kept it).
  var edited: String
  /// Who deleted it.
  var kind: ConflictKind
}

/// What became of one `MoveQuestion`.
enum MoveAnswer: Sendable {
  /// The edits went to these paths; nothing is left in conflict.
  case carried(to: [String])
  /// The content moved to these paths, but the edits need a person.
  case pointed(to: [String])
  /// Not a move: a plain delete/modify conflict.
  case none
}

/// Most files a sync reads to find where one file's content went.
private let candidateLimit = 400
/// How many changes before the deleting one are searched for additions.
private let precedingChanges: UInt64 = 8

extension Workspace {
  /// Answers the questions a sync left, writing carried edits into the
  /// workspace. `local` is the workspace's changes before the sync;
  /// `upstream` is what main changed in the synced range.
  func answerMoves(
    _ questions: [MoveQuestion], state st: WorkspaceState, from: UInt64, to main: UInt64,
    local: [String: Change], upstream: UpstreamChanges, journal: inout SyncJournal
  ) async throws -> [String: MoveAnswer] {
    var answers: [String: MoveAnswer] = [:]
    var carriedPaths = Set<String>()
    for question in questions {
      let proposal: MoveProposal
      do {
        proposal = try await proposeMove(
          question, state: st, from: from, to: main, local: local, upstream: upstream)
      } catch {
        noteFailure("look for where \(question.path) moved", error)
        answers[question.path] = MoveAnswer.none
        continue
      }
      switch proposal {
      case .none:
        answers[question.path] = MoveAnswer.none
      case .pointed(let paths):
        answers[question.path] = .pointed(to: paths)
      case .carry(let files):
        let paths = files.map(\.path).sorted()
        guard carriedPaths.isDisjoint(with: paths) else {
          answers[question.path] = .pointed(to: paths)
          continue
        }
        for file in files {
          try await fillSyncDirectory(parent(file.path), state: st, at: main, journal: &journal)
          try journal.recordFile(file.path)
          try writeThrough(diskPath(st.filesRootURL, file.path), file.content)
        }
        if question.kind == .deletedByThem {
          let full = diskPath(st.filesRootURL, question.path)
          if try FileStat.lookup(full) != nil {
            try journal.recordFile(question.path)
            try FileManager.default.removeItem(at: full)
          }
        }
        carriedPaths.formUnion(paths)
        answers[question.path] = .carried(to: paths)
      }
    }
    return answers
  }

  /// Carrying into a previously unfilled tree must publish that directory
  /// with its siblings. Otherwise status cannot discover the carried edit
  /// below an ancestor's unfilled marker, even though its bytes are on disk.
  private func fillSyncDirectory(
    _ path: String, state: WorkspaceState, at sequence: UInt64, journal: inout SyncJournal
  ) async throws {
    let components = path.split(separator: "/")
    for depth in 0...components.count {
      let folder = components.prefix(depth).joined(separator: "/")
      guard !state.populated.contains(folder), !journal.filledDirectories.contains(folder) else { continue }
      let full = diskPath(state.filesRootURL, folder)
      try journal.createDirectory(folder)
      let entries = try await withLinkTargets(view.list(api: api, at: sequence, directory: folder))
      var missing: [ViewEntry] = []
      for entry in entries {
        let relative = join(folder, entry.name)
        if try FileStat.lookup(diskPath(state.filesRootURL, relative)) == nil {
          try journal.recordFile(relative)
          missing.append(entry)
        }
      }
      try await platform.createPlaceholders(in: full, entries: missing)
      journal.filledDirectories.insert(folder)
    }
  }

  private enum MoveProposal: Sendable {
    case none
    case pointed([String])
    case carry([MoveCandidate])
  }

  private func proposeMove(
    _ question: MoveQuestion, state st: WorkspaceState, from: UInt64, to main: UInt64,
    local: [String: Change], upstream: UpstreamChanges
  ) async throws -> MoveProposal {
    let candidates: [MoveCandidate]
    switch question.kind {
    case .deletedByThem:
      candidates = try await mainCandidates(
        for: question.path, state: st, from: from, to: main, upstream: upstream)
    case .deletedByUs:
      candidates = try await localCandidates(for: question.path, state: st, local: local)
    case .bothAdded, .bothModified:
      return .none
    }
    if candidates.isEmpty { return .none }
    // The workspace's side is read where it is, not from the server.
    let edited =
      question.kind == .deletedByThem
      ? try await localSide(diskPath(st.filesRootURL, question.path)).bytes
      : try await blob(question.edited)
    let result = carryMovedEdits(
      base: try await blob(question.base), edited: edited, candidates: candidates)
    switch result {
    case .notMoved:
      return .none
    case .unresolved(let destinations):
      return .pointed(destinations)
    case .carried(let moved):
      // Carrying onto a file the workspace changes too, or one outside its
      // path, is not certain any more: point at it instead.
      let blocked = moved.contains { destination in
        !view.covers(destination.path) || linkOnTheWay(st.filesRootURL, destination.path)
          || (question.kind == .deletedByThem && local[destination.path] != nil)
      }
      if blocked {
        return .pointed(moved.map(\.path).sorted())
      }
      return .carry(moved.map { MoveCandidate(path: $0.path, content: $0.content) })
    }
  }

  /// What the landed change that deleted `path` added or changed, as main
  /// has it now.
  private func mainCandidates(
    for path: String, state st: WorkspaceState, from: UInt64, to main: UInt64,
    upstream: UpstreamChanges
  ) async throws -> [MoveCandidate] {
    let repo = percentEncode(st.repo)
    var paths: [String] = []
    if let deletedAt = try await sequenceDeleting(path, repo: st.repo, after: from, through: main) {
      let earliest = deletedAt > precedingChanges ? deletedAt - precedingChanges : 1
      for sequence in stride(from: deletedAt, through: earliest, by: -1) {
        let entry: JSONValue
        do {
          entry = try await api.get("/repos/\(repo)/history/\(sequence)")
        } catch let error as ClientError where error.isNotFound {
          continue  // hidden from this account
        }
        for change in entry["changes"]?.array ?? [] {
          guard let candidate = change["path"]?.string, candidate != path,
            change["after"]?.string != nil,
            // Before the deleting change, only what was added.
            sequence == deletedAt || change["before"]?.string == nil
          else { continue }
          paths.append(candidate)
        }
      }
    }
    // A file of the same name anywhere on main, if main changed it in the
    // synced range: content cannot have moved into a file nobody touched
    // (an old copy elsewhere is not where it went). Only the range's own
    // changes are candidates, so this costs what landed, never a listing of
    // the whole repository.
    let name = (path as NSString).lastPathComponent
    for candidate in upstream.after.keys.sorted()
    where candidate != path && (candidate as NSString).lastPathComponent == name {
      guard let entry = try await view.entry(api: api, at: main, path: candidate),
        !entry.isDirectory, !entry.isLink
      else { continue }
      paths.append(candidate)
    }
    var seen = Set<String>()
    paths = paths.filter { seen.insert($0).inserted }
    // Within the limit, the likeliest first: the same name, then the same
    // extension (a large change can add thousands of unrelated files).
    let suffix = (path as NSString).pathExtension
    func rank(_ candidate: String) -> Int {
      if (candidate as NSString).lastPathComponent == name { return 0 }
      return (candidate as NSString).pathExtension == suffix ? 1 : 2
    }
    paths = paths.enumerated()
      .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
      .map(\.element)
    if paths.isEmpty {
      // The deleting change is hidden from this account: anything added in
      // the range with the same extension.
      paths = upstream.after.keys.filter { candidate in
        candidate != path && (candidate as NSString).pathExtension == suffix
      }.sorted()
    }
    var withBlobs: [(path: String, blob: String)] = []
    for candidate in paths.prefix(candidateLimit) {
      if let blob = upstream.after[candidate] {
        withBlobs.append((candidate, blob))
      } else if upstream.deleted.contains(candidate) {
        continue
      } else if let entry = try await view.entry(api: api, at: main, path: candidate),
        !entry.isDirectory
      {
        withBlobs.append((candidate, entry.id))
      }
    }
    return try await loadCandidates(withBlobs)
  }

  /// The workspace's added files, for a path it deleted while main edited
  /// it. The same extension first.
  private func localCandidates(
    for path: String, state st: WorkspaceState, local: [String: Change]
  ) async throws -> [MoveCandidate] {
    let suffix = (path as NSString).pathExtension
    let added = local.values.compactMap { change -> (path: String, blob: String)? in
      if case .added(let addedPath, let blob) = change { return (addedPath, blob) }
      return nil
    }
    .sorted { first, second in
      let firstMatches = (first.path as NSString).pathExtension == suffix
      let secondMatches = (second.path as NSString).pathExtension == suffix
      return firstMatches != secondMatches ? firstMatches : first.path < second.path
    }
    var candidates: [MoveCandidate] = []
    for file in added.prefix(candidateLimit) {
      let full = diskPath(st.filesRootURL, file.path)
      do {
        candidates.append(MoveCandidate(path: file.path, content: try Data(contentsOf: full)))
      } catch {
        noteFailure("read \(full.path(percentEncoded: false))", error)
      }
    }
    return candidates
  }

  /// Contents of the candidate blobs, a few at a time.
  private func loadCandidates(_ files: [(path: String, blob: String)]) async throws -> [MoveCandidate] {
    let loaded = CandidateCollector()
    try await forEachConcurrent(8, files.map { MoveCandidateBlob(path: $0.path, blob: $0.blob) }) {
      [self] file in
      await loaded.add(MoveCandidate(path: file.path, content: try await self.blob(file.blob)))
    }
    return await loaded.candidates.sorted { $0.path < $1.path }
  }

  /// The first sequence in `after+1 ... through` at which `path` is gone,
  /// found by halving: it is there at `after` and gone at `through`.
  private func sequenceDeleting(
    _ path: String, repo: String, after: UInt64, through: UInt64
  ) async throws -> UInt64? {
    var present = after
    var absent = through
    while absent - present > 1 {
      let middle = present + (absent - present) / 2
      if try await fileExists(path, repo: repo, at: middle) {
        present = middle
      } else {
        absent = middle
      }
    }
    return absent > after ? absent : nil
  }

  /// Whether `path` is a file at `sequence`: one folder listing, not a
  /// whole snapshot. A folder that is gone reads as no file.
  private func fileExists(_ path: String, repo: String, at sequence: UInt64) async throws -> Bool {
    let folder = parent(path)
    let name = String(path.split(separator: "/").last ?? "")
    let listing: JSONValue
    do {
      listing = try await api.get(
        "/repos/\(percentEncode(repo))/tree?at=\(sequence)&path=\(percentEncode(folder))")
    } catch let error as ClientError where error.isNotFound {
      return false
    }
    return (listing["entries"]?.array ?? []).contains {
      $0["name"]?.string == name && $0["kind"]?.string != "dir"
    }
  }
}

/// One candidate to download.
private struct MoveCandidateBlob: Sendable {
  var path: String
  var blob: String
}

/// Gathers candidates downloaded concurrently.
private actor CandidateCollector {
  var candidates: [MoveCandidate] = []

  func add(_ candidate: MoveCandidate) {
    candidates.append(candidate)
  }
}
