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
  /// The last conflict check, carried into the next (``DriftCheck``). Never
  /// part of the workspace record: it holds every changed path and main's
  /// side of each, which made records of tens of megabytes that every daemon
  /// start decoded before reconnecting anything (196 MB for 73 workspaces on
  /// 2026-12-17). It lives in `LocalStore.driftCheckFile`, read only by the
  /// check itself.
  public var check: DriftCheck?

  private enum CodingKeys: String, CodingKey {
    case changesSince, checkedMain, wouldConflict, lastBackgroundSync
  }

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
      let previous = await loadDriftCheck(st)
      let check: DriftCheck?
      (conflicting, check) = try await pathsThatWouldConflict(
        st, to: main, local: local, previous: previous)
      await saveDriftCheck(check, for: st)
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
      await saveDriftCheck(nil, for: st)
      await saveDrift(after)
      return "synced \(st.root) from \(st.base) to \(main) in the background"
        + (left.isEmpty ? "" : "; it left conflicts in \(left.joined(separator: ", "))")
    } catch {
      noteFailure("sync \(st.root) in the background", error)
      return nil
    }
  }

  /// The conflict check carried from the last upkeep, read on a scan lane.
  private func loadDriftCheck(_ st: WorkspaceState) async -> DriftCheck? {
    let store = store
    let url = store.driftCheckFile(id: st.id)
    let check = try? await WorkspaceScanBudget.shared.withBlockingPermit {
      store.load(DriftCheck.self, from: url)
    }
    return check ?? nil
  }

  /// Keeps `check` for the next upkeep, or removes the file when there is
  /// nothing to carry.
  private func saveDriftCheck(_ check: DriftCheck?, for st: WorkspaceState) async {
    let store = store
    let url = store.driftCheckFile(id: st.id)
    do {
      try await WorkspaceScanBudget.shared.withBlockingPermit {
        if let check {
          try store.save(check, to: url)
        } else {
          _ = unlink(url.path(percentEncoded: false))
        }
      }
    } catch {
      noteFailure("keep the conflict check of \(st.root)", error)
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
  ///
  /// The daemon asks every few minutes, for every workspace, while main
  /// keeps moving. Answering from scratch each time downloaded the whole
  /// difference from the workspace's base to main, and the blobs of every
  /// file both sides changed, again and again for a workspace that stayed
  /// behind: on 2026-12-09 that was most of the server's traffic. So the
  /// answer carries forward (`previous`): only the sequences since the last
  /// check are asked for, files changed locally since then are looked up
  /// one by one, and a file whose two sides did not change keeps its
  /// verdict. The cost of a check is what changed since the last one,
  /// never how far behind the workspace is.
  func pathsThatWouldConflict(
    _ st: WorkspaceState, to main: UInt64, local: [String: Change], previous: DriftCheck? = nil
  ) async throws -> (conflicting: [String], check: DriftCheck?) {
    guard !local.isEmpty else { return ([], nil) }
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
    let mine = local.mapValues(DriftCheck.Side.init)
    // Main's side of every path both sides changed, at `main`.
    var upstream: [String: DriftCheck.Side] = [:]
    let carried = previous.flatMap {
      $0.base == st.base && $0.editBase == editBase && $0.prefix == st.prefix && $0.main <= main ? $0 : nil
    }
    if let carried {
      for (path, side) in carried.upstream where mine[path] != nil {
        upstream[path] = side
      }
      // A path first changed here since the last check: whether main had
      // changed it by then is one folder listing at each end.
      for path in mine.keys where carried.local[path] == nil && view.covers(path) {
        let before = try await view.entry(api: api, at: st.base, path: path)
        let then = try await view.entry(api: api, at: carried.main, path: path)
        let side = DriftCheck.Side(then)
        if side != DriftCheck.Side(before) { upstream[path] = side }
      }
      if carried.main < main {
        for change in try await changeRows(
          api: api, repo: st.repo, from: carried.main, to: main, path: st.prefix)
        {
          guard let path = change["path"]?.string, view.covers(path), mine[path] != nil else { continue }
          upstream[path] = DriftCheck.Side(change)
        }
      }
    } else {
      for change in try await changeRows(
        api: api, repo: st.repo, from: st.base, to: main, path: st.prefix)
      {
        guard let path = change["path"]?.string, view.covers(path), mine[path] != nil else { continue }
        upstream[path] = DriftCheck.Side(change)
      }
    }
    var conflicting: [String] = []
    for (path, theirSide) in upstream {
      guard let change = local[path], let ourSide = mine[path] else { continue }
      if let carried, carried.local[path] == ourSide, carried.upstream[path] == theirSide {
        if carried.conflicting.contains(path) { conflicting.append(path) }
        continue
      }
      if try await wouldConflict(st, path: path, mine: change, theirs: theirSide, editBase: editBase) {
        conflicting.append(path)
      }
    }
    let check = DriftCheck(
      base: st.base, editBase: editBase, prefix: st.prefix, main: main,
      local: mine, upstream: upstream, conflicting: Set(conflicting))
    return (conflicting.sorted(), check)
  }

  /// Whether one file both sides changed would be left in conflict.
  private func wouldConflict(
    _ st: WorkspaceState, path: String, mine: Change, theirs side: DriftCheck.Side, editBase: UInt64
  ) async throws -> Bool {
    let theirs = side.blob
    let base = try await view.entry(api: api, at: editBase, path: path)
      .flatMap { $0.isDirectory ? nil : $0.id }
    switch (mine, theirs) {
    case (.deleted, nil):
      return false
    case (.deleted, .some(let theirs)):
      return theirs != base
    case (_, nil):
      return mine.blob != base
    case (_, .some(let theirs)):
      guard let ours = mine.blob, ours != theirs, theirs != base, ours != base else { return false }
      var baseBytes = Data()
      if let base {
        baseBytes = try await blob(base)
      }
      let ourSide = try await localSide(diskPath(st.filesRootURL, path))
      if ourSide.isLink != side.link { return true }
      if case .conflict = threeWay(base: baseBytes, main: try await blob(theirs), ours: ourSide.bytes) {
        return true
      }
      return false
    }
  }
}

/// What one background conflict check found, kept so the next check asks
/// only for what changed since (`Workspace.pathsThatWouldConflict`). Valid
/// while the workspace's base, edit base and folder stay the same.
public struct DriftCheck: Codable, Sendable, Equatable {
  /// One side of a file: its blob (nil when deleted) and whether it is a
  /// symbolic link.
  public struct Side: Codable, Sendable, Equatable {
    public var blob: String?
    public var link: Bool

    init(blob: String?, link: Bool) {
      self.blob = blob
      self.link = link
    }

    init(_ change: Change) {
      self.init(blob: change.blob, link: false)
    }

    init(_ row: JSONValue) {
      self.init(blob: row["after"]?.string, link: row["link"]?.boolean ?? false)
    }

    init(_ entry: ViewEntry?) {
      guard let entry, !entry.isDirectory else {
        self.init(blob: nil, link: false)
        return
      }
      self.init(blob: entry.id, link: entry.isLink)
    }
  }

  public var base: UInt64
  public var editBase: UInt64
  public var prefix: String
  /// Main when the check ran.
  public var main: UInt64
  /// The local changes then.
  public var local: [String: Side]
  /// Main's side of each path both sides had changed.
  public var upstream: [String: Side]
  /// The paths among them that would conflict.
  public var conflicting: Set<String>
}
