//! Keeping workspaces from drifting.
//!
//! Work left in a workspace while main moves on gets harder to land every
//! day: the shared workspace once sat at sequence 317 for days while main
//! moved its files into another package. So the daemon checks every
//! workspace in the background (`Daemon.keepWorkspacesCurrent`):
//!
//! - When main moved and a sync would be clean, it syncs, exactly as
//!   `cairn sync` would: local edits are rebased onto main.
//! - When a sync would conflict, it does not touch the workspace (a
//!   conflict never appears unasked), but records which paths would
//!   conflict, so `cairn status` and the desktop app show them at once.
//! - `cairn status` warns when main is far ahead, when a sync would
//!   conflict, and when local changes have gone unlanded for long.

import CairnMerge
import CairnAPIExternalFramework
import Foundation

/// What the background check knows about a workspace's distance from main.
public struct Drift: Codable, Sendable, Equatable {
  /// When the workspace's local changes were first seen; nil while it has
  /// none.
  public var changesSince: Date?
  /// Main when it was last checked.
  public var checkedMain: UInt64?
  /// Paths a sync to `checkedMain` would leave in conflict.
  public var wouldConflict: [String]
  /// When the daemon last synced the workspace by itself.
  public var lastBackgroundSync: Date?

  public init(
    changesSince: Date? = nil, checkedMain: UInt64? = nil, wouldConflict: [String] = [],
    lastBackgroundSync: Date? = nil
  ) {
    self.changesSince = changesSince
    self.checkedMain = checkedMain
    self.wouldConflict = wouldConflict
    self.lastBackgroundSync = lastBackgroundSync
  }
}

/// Main this many sequences ahead is worth a warning.
let driftSequenceWarning: UInt64 = 20
/// Local changes unlanded this long are worth a warning.
let driftAgeWarning: TimeInterval = 24 * 60 * 60

/// The warnings `cairn status` prints for a workspace.
func driftWarnings(state st: WorkspaceState, main: UInt64?, hasChanges: Bool, now: Date)
  -> [String]
{
  var warnings: [String] = []
  if !st.fetching.isEmpty {
    let shown = st.fetching.sorted().map { $0.isEmpty ? "the whole workspace" : $0 }
    warnings.append(
      "a fetch of \(shown.joined(separator: ", ")) did not finish: files there may still be placeholders, which read as zeros. Run `cairn fetch \(st.fetching.sorted().map { $0.isEmpty ? "--all" : $0 }.joined(separator: " "))` again")
  }
  let drift = st.drift ?? Drift()
  if st.merge == nil, !drift.wouldConflict.isEmpty, let checked = drift.checkedMain,
    checked > st.base
  {
    let shown = drift.wouldConflict.prefix(5).joined(separator: ", ")
    let more = drift.wouldConflict.count > 5 ? " and \(drift.wouldConflict.count - 5) more" : ""
    warnings.append(
      "main (\(checked)) changed files you changed: a sync would conflict in \(shown)\(more). Run `cairn sync` and resolve them now, before they grow")
  }
  if let main, main > st.base, main - st.base >= driftSequenceWarning {
    warnings.append(
      "this workspace is \(main - st.base) sequences behind main: run `cairn sync`")
  }
  if hasChanges, let since = drift.changesSince, now.timeIntervalSince(since) >= driftAgeWarning {
    let days = Int(now.timeIntervalSince(since) / (24 * 60 * 60))
    let age = days >= 1 ? "\(days) day\(days == 1 ? "" : "s")" : "a day"
    warnings.append(
      "local changes have been waiting \(age) without landing: push them (`cairn push`) and land the request, or drop them")
  }
  return warnings
}

extension Workspace {
  /// The daemon's periodic check: records when local changes appeared,
  /// syncs when main moved and the sync would be clean, and otherwise
  /// records what would conflict. Returns a line for the daemon's log when
  /// it did something.
  public func keepCurrent() async -> String? {
    let st = state()
    if isRetired || st.merge != nil || st.task != nil { return nil }
    let main: UInt64
    let local: [String: Change]
    do {
      main = try await api.main(repo: st.repo)
      noteMain(main)
      (local, _) = try await changes(st)
    } catch {
      noteFailure("check \(st.root) against main", error)
      return nil
    }
    var drift = st.drift ?? Drift()
    if local.isEmpty {
      drift.changesSince = nil
    } else if drift.changesSince == nil {
      drift.changesSince = Date()
    }
    drift.checkedMain = main
    guard main > st.base else {
      drift.wouldConflict = []
      await saveDrift(drift)
      return nil
    }
    let conflicting: [String]
    do {
      conflicting = try await pathsThatWouldConflict(st, to: main, local: local)
    } catch {
      noteFailure("preview a sync of \(st.root)", error)
      await saveDrift(drift)
      return nil
    }
    drift.wouldConflict = conflicting
    guard conflicting.isEmpty else {
      await saveDrift(drift)
      return nil
    }
    do {
      let result = try await sync()
      // A sync can still meet a conflict the preview did not foresee (a
      // file edited meanwhile); it is recorded like any other sync's.
      let left = (result["conflicts"]?.array ?? []).compactMap { $0["path"]?.string }
      var after = state().drift ?? drift
      after.lastBackgroundSync = Date()
      after.wouldConflict = []
      await saveDrift(after)
      return "synced \(st.root) from \(st.base) to \(main) in the background"
        + (left.isEmpty ? "" : "; it left conflicts in \(left.joined(separator: ", "))")
    } catch {
      noteFailure("sync \(st.root) in the background", error)
      return nil
    }
  }

  private func saveDrift(_ drift: Drift) async {
    do {
      try await update { state in state.drift = drift }
    } catch {
      noteFailure("save drift of \(state().root)", error)
    }
  }

  /// The local changes that a sync to `main` could not merge, worked out
  /// without touching the workspace. Deletions on one side count as
  /// conflicts: whether a moved file's edits carry over is the sync's call.
  func pathsThatWouldConflict(
    _ st: WorkspaceState, to main: UInt64, local: [String: Change]
  ) async throws -> [String] {
    guard !local.isEmpty else { return [] }
    let repo = percentEncode(st.repo)
    // A landed request of this workspace is part of main: its edits' base
    // is the sequence it landed as, as in `sync`.
    var editBase = st.base
    if let changesetId = st.changeset {
      let bound = try await api.get("/repos/\(repo)/changesets/\(changesetId)")
      if let landedAs = bound["changeset"]?["landedAs"]?.unsignedInteger,
        landedAs > st.base, landedAs <= main
      {
        editBase = landedAs
      }
    }
    let upstream = try await api.get(
      "/repos/\(repo)/changes?from=\(st.base)&to=\(main)&path=\(percentEncode(st.prefix))")
    var conflicting: [String] = []
    for change in upstream["items"]?.array ?? [] {
      guard let path = change["path"]?.string, view.covers(path), let mine = local[path] else {
        continue
      }
      let theirs = change["after"]?.string
      let base = try await view.entry(api: api, at: editBase, path: path)
        .flatMap { $0.isDirectory ? nil : $0.id }
      switch (mine, theirs) {
      case (.deleted, nil):
        continue
      case (.deleted, .some(let theirs)):
        if theirs != base { conflicting.append(path) }
      case (_, nil):
        if mine.blob != base { conflicting.append(path) }
      case (_, .some(let theirs)):
        guard let ours = mine.blob, ours != theirs, theirs != base, ours != base else { continue }
        var baseBytes = Data()
        if let base {
          baseBytes = try await blob(base)
        }
        let ourSide = try await localSide(diskPath(st.filesRootURL, path))
        if ourSide.isLink != (change["link"]?.boolean ?? false) {
          conflicting.append(path)
          continue
        }
        if case .conflict = threeWay(
          base: baseBytes, main: try await blob(theirs), ours: ourSide.bytes)
        {
          conflicting.append(path)
        }
      }
    }
    return conflicting.sorted()
  }
}
