import CairnAPIExternalFramework
import CairnMobileExternalFramework
import Foundation

/// A Cairn server in memory: one repository with requests, history and a
/// wide folder, paging the way the real routes page, and counting every
/// call so tests can tell what was read.
actor FakeRemote: CairnRemote {
  /// Tokens the server accepts.
  var acceptedTokens: Set<String> = ["good"]
  let token: String

  var changesetCount = 120
  var historyCount = 230
  var folderWidth = 450
  /// Main's sequence; a test moves it between pages.
  var main: UInt64 = 230
  /// How many times `changeset(_:in:)` answers `queued` after an approval
  /// before the request lands.
  var queuedLooks = 2
  /// The approval lands the request at once instead of queueing it.
  var landsAtOnce = false

  private(set) var calls: [String] = []
  private(set) var folderSequences: [UInt64?] = []
  private var approved = false
  private var looksSinceApproval = 0

  private let beforeAccount: @Sendable () async -> Void

  init(token: String = "good", beforeAccount: @escaping @Sendable () async -> Void = {}) {
    self.token = token
    self.beforeAccount = beforeAccount
  }

  func set(main: UInt64) { self.main = main }
  func set(landsAtOnce: Bool) { self.landsAtOnce = landsAtOnce }
  func set(queuedLooks: Int) { self.queuedLooks = queuedLooks }

  func count(_ prefix: String) -> Int { calls.filter { $0.hasPrefix(prefix) }.count }

  private func checkToken() throws {
    guard acceptedTokens.contains(token) else {
      throw ClientError("authentication required (401 Unauthorized)", httpStatus: 401)
    }
  }

  private func summary(_ id: UInt64, state: ChangesetState, landedAs: UInt64? = nil) -> ChangesetSummary {
    ChangesetSummary(
      id: id, title: "request \(id)", author: "ada", state: state, stateLabel: state.rawValue, revisionCount: 1,
      createdAt: Date(timeIntervalSince1970: 1_000), updatedAt: Date(timeIntervalSince1970: 2_000),
      landedAs: landedAs)
  }

  func account() async throws -> CairnAccount {
    calls.append("account")
    await beforeAccount()
    try checkToken()
    return CairnAccount(username: "ada", role: "member")
  }

  func health() async throws -> ServerHealth {
    calls.append("health")
    return ServerHealth(
      isServing: true, version: "test", lastSequence: main, member: "solo", leader: "solo",
      roundTrip: .milliseconds(3))
  }

  func repositories() async throws -> [RepositorySummary] {
    calls.append("repositories")
    try checkToken()
    // The person last touched `tessera`.
    return [
      RepositorySummary(name: "tessera", main: main, touchedAt: Date(timeIntervalSince1970: 5_000)),
      RepositorySummary(name: "tools", main: 3),
    ]
  }

  func overview(of repository: String) async throws -> RepositoryOverview {
    calls.append("overview \(repository)")
    return RepositoryOverview(
      repository: RepositorySummary(name: repository, main: main), latest: nil, inReview: changesetCount,
      queued: 0, waiting: 0, blocked: 0, conflicted: 0, openTasks: 0,
      rights: RepositoryRights(read: true, write: true, review: true, admin: false))
  }

  func folder(
    _ path: String, in repository: String, at sequence: UInt64?, after: String?, limit: Int
  ) async throws -> FolderPage {
    calls.append("folder")
    folderSequences.append(sequence)
    let names = (0..<folderWidth).map { String(format: "file%04d", $0) }
    let start = after.map { after in names.firstIndex { $0 > after } ?? names.count } ?? 0
    let end = min(start + limit, names.count)
    let entries = names[start..<end].map { FolderEntry(name: $0, kind: .file, size: 10) }
    return FolderPage(
      sequence: sequence ?? main, path: path, entries: entries, next: end < names.count ? names[end - 1] : nil)
  }

  func lines(
    of path: String, in repository: String, at sequence: UInt64?, from: Int, limit: Int
  ) async throws -> FileLines {
    calls.append("lines")
    let total = 1_200
    let end = min(from + limit, total)
    return FileLines(
      path: path, sequence: sequence ?? main, size: 9_000,
      content: .text(first: from, lines: (from..<end).map { "line \($0 + 1)" }, total: total))
  }

  func history(of repository: String, before: UInt64?, limit: Int) async throws -> Page<HistoryEntry, UInt64> {
    calls.append("history")
    let start = min(before.map { $0 - 1 } ?? UInt64(historyCount), UInt64(historyCount))
    let count = min(UInt64(limit), start)
    let entries = (0..<count).map { offset in
      let sequence = start - offset
      return HistoryEntry(
        sequence: sequence, landedAt: Date(timeIntervalSince1970: TimeInterval(sequence)),
        visibility: .visible(
          LandedChange(
            changeset: sequence, title: "change \(sequence)", author: "ada", approvers: ["bo"], fileCount: 1,
            landing: .direct)))
    }
    let oldest = entries.last?.sequence ?? 0
    return Page(items: entries, next: entries.count == limit && oldest > 1 ? oldest : nil)
  }

  func landedChange(
    _ sequence: UInt64, in repository: String, after: String?, limit: Int
  ) async throws -> LandedChangePage {
    calls.append("landed")
    let paths = (0..<5).map { "dir/f\($0)" }
    let start = after.map { after in paths.firstIndex { $0 > after } ?? paths.count } ?? 0
    let end = min(start + limit, paths.count)
    return LandedChangePage(
      entry: HistoryEntry(sequence: sequence, landedAt: Date(timeIntervalSince1970: 1), visibility: .hidden),
      files: paths[start..<end].map { ChangedFile(path: $0, change: .modified) },
      next: end < paths.count ? paths[end - 1] : nil)
  }

  func changesets(
    in repository: String, filter: ChangesetFilter, cursor: UInt64?, limit: Int
  ) async throws -> Page<ChangesetSummary, UInt64> {
    calls.append("changesets \(filter.rawValue)")
    let first = (cursor ?? 0) + 1
    let last = min(first + UInt64(limit) - 1, UInt64(changesetCount))
    guard first <= last else { return Page(items: [], next: nil) }
    return Page(
      items: (first...last).map { summary($0, state: .review) },
      next: last < UInt64(changesetCount) ? last : nil)
  }

  /// Requests by someone other than `ada`, as `ownChangesets` and
  /// `changesetsToReview` tell them apart; `ada` wrote the rest.
  var othersRequests: Set<UInt64> = []
  func set(othersRequests: Set<UInt64>) { self.othersRequests = othersRequests }

  func ownChangesets(
    in repository: String, author: String, cursor: UInt64?, limit: Int
  ) async throws -> Page<ChangesetSummary, UInt64> {
    calls.append("own \(author)")
    let mine = (1...UInt64(changesetCount)).filter { !othersRequests.contains($0) && author == "ada" }
    return Page(items: mine.prefix(limit).map { summary($0, state: .review) }, next: nil)
  }

  func changesetsToReview(
    in repository: String, reviewer: String, cursor: UInt64?, limit: Int
  ) async throws -> Page<ChangesetSummary, UInt64> {
    calls.append("review not by \(reviewer)")
    let theirs = othersRequests.sorted().filter { _ in reviewer == "ada" }
    return Page(items: theirs.prefix(limit).map { other($0) }, next: nil)
  }

  private func other(_ id: UInt64) -> ChangesetSummary {
    var summary = summary(id, state: .review)
    summary.author = "bob"
    return summary
  }

  func changeset(_ id: UInt64, in repository: String) async throws -> ChangesetDetail {
    calls.append("changeset")
    var state = ChangesetState.review
    var landedAs: UInt64?
    if approved {
      looksSinceApproval += 1
      if landsAtOnce || looksSinceApproval > queuedLooks {
        state = .landed
        landedAs = main + 1
      } else {
        state = .queued
      }
    }
    return ChangesetDetail(
      summary: summary(id, state: state, landedAs: landedAs),
      revisions: [
        Revision(number: 1, base: main, kind: .push, author: "ada", createdAt: Date(timeIntervalSince1970: 1), fileCount: 3)
      ],
      children: [])
  }

  func diff(
    of id: UInt64, in repository: String, revision: UInt64?, offset: Int, limit: Int
  ) async throws -> DiffPage {
    calls.append("diff")
    let total = 60
    let end = min(offset + limit, total)
    let files = (offset..<end).map { DiffFile(path: "f\($0)", operation: .put, isNew: false, patch: nil) }
    return DiffPage(revision: revision ?? 1, base: main, total: total, files: files, next: end < total ? end : nil)
  }

  func review(of id: UInt64, in repository: String, revision: UInt64?) async throws -> ReviewState {
    calls.append("review")
    return ReviewState(
      revision: 1, paths: [PathCoverage(path: "f0", approvedBy: approved ? ["ada"] : [], isCarried: false)],
      isComplete: approved, harmony: HarmonyReview(state: .approved, summary: "", findings: []), approvals: [],
      comments: [], reviewablePaths: ["f0"])
  }

  func approve(_ id: UInt64, in repository: String, revision: UInt64) async throws -> ApprovalResult {
    calls.append("approve")
    approved = true
    if landsAtOnce {
      return ApprovalResult(
        changeset: summary(id, state: .landed, landedAs: main + 1),
        landings: [LandingOutcome(changeset: id, title: "request \(id)", result: .landed(sequence: main + 1))],
        notices: [])
    }
    return ApprovalResult(changeset: summary(id, state: .queued), landings: [], notices: [])
  }

  func comment(on id: UInt64, in repository: String, _ draft: CommentDraft) async throws -> ReviewComment {
    calls.append("comment")
    return ReviewComment(
      id: 1, revision: draft.revision ?? 1, author: "ada", body: draft.body, path: draft.path, line: draft.line,
      createdAt: Date(timeIntervalSince1970: 1))
  }
}
