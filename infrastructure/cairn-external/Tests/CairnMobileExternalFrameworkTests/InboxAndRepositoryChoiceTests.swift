import Foundation
import Testing

@testable import CairnMobileExternalFramework

/// The app opens on the repository the person uses, and its inbox lists
/// what needs them.
@MainActor
@Suite struct InboxAndRepositoryChoiceTests {
  private func repository(_ name: String, touched: TimeInterval? = nil) -> RepositorySummary {
    RepositorySummary(name: name, main: 1, touchedAt: touched.map { Date(timeIntervalSince1970: $0) })
  }

  @Test func theLastOpenedRepositoryWinsWhileTheServerListsIt() {
    let listed = [repository("gate-check"), repository("tessera", touched: 50)]
    #expect(RepositoryChoice.pick(from: listed, lastOpened: "gate-check") == .repository("gate-check"))
    // One the server no longer lists falls back to what the person touched.
    #expect(RepositoryChoice.pick(from: listed, lastOpened: "gone") == .repository("tessera"))
  }

  @Test func neverTheFirstAlphabetically() {
    // The person touched only `tessera`: it opens, though `gate-check`
    // sorts first.
    #expect(
      RepositoryChoice.pick(from: [repository("gate-check"), repository("tessera", touched: 10)], lastOpened: nil)
        == .repository("tessera"))
    // Several, none touched: ask.
    #expect(RepositoryChoice.pick(from: [repository("a"), repository("b")], lastOpened: nil) == .ask)
    #expect(RepositoryChoice.pick(from: [repository("only")], lastOpened: nil) == .repository("only"))
    #expect(RepositoryChoice.pick(from: [], lastOpened: nil) == .none)
  }

  @Test func theSwitcherListsTouchedRepositoriesFirst() {
    let ordered = RepositoryChoice.ordered([
      repository("alpha"), repository("old", touched: 1), repository("beta"), repository("recent", touched: 9),
    ])
    #expect(ordered.map(\.name) == ["recent", "old", "alpha", "beta"])
  }

  @Test func theWorkspaceAsksInsteadOfPickingTheFirst() async throws {
    let remote = MultiRepositoryRemote(listed: [repository("gate-check"), repository("tessera")])
    let workspace = CairnWorkspace(connection: try await connection(remote), repository: nil)
    await workspace.refresh()
    #expect(workspace.repository == nil)
    #expect(workspace.needsRepositoryChoice)
    await workspace.select("tessera")
    #expect(workspace.repository == "tessera")
    #expect(!workspace.needsRepositoryChoice)
  }

  @Test func theInboxSeparatesOthersRequestsFromTheirOwn() async {
    let remote = FakeRemote()
    await remote.set(othersRequests: [3, 7])
    let inbox = InboxModel(remote: remote, repository: "mono", person: "ada")
    await inbox.reload()
    #expect(inbox.toReview.items.map(\.id) == [3, 7])
    #expect(inbox.toReview.items.allSatisfy { $0.author != "ada" })
    #expect(inbox.own.items.allSatisfy { $0.author == "ada" })
    #expect(!inbox.own.items.map(\.id).contains(3))
    #expect(inbox.landed.items.count <= InboxModel.landedShown)
    #expect(!inbox.isCaughtUp)
  }

  /// Health is shown only while something is wrong: up and fast is one
  /// condition, slow, not serving and unreachable are others.
  @Test func theServerConditionTellsUpFromSlowFromDown() {
    func health(serving: Bool = true, roundTrip: Duration) -> ServerHealth {
      ServerHealth(isServing: serving, version: "1", lastSequence: 1, member: "a", leader: "a", roundTrip: roundTrip)
    }
    #expect(ServerCondition(health: nil, problem: nil) == .unknown)
    #expect(ServerCondition(health: health(roundTrip: .milliseconds(40)), problem: nil) == .up(.milliseconds(40)))
    #expect(ServerCondition(health: health(roundTrip: .seconds(3)), problem: nil) == .slow(.seconds(3)))
    #expect(ServerCondition(health: health(serving: false, roundTrip: .milliseconds(5)), problem: nil) == .notServing)
    let failure = CairnProblem("reach cairn.test", URLError(.cannotConnectToHost))
    #expect(ServerCondition(health: health(roundTrip: .milliseconds(5)), problem: failure) == .unreachable)
  }

  private func connection(_ remote: any CairnRemote) async throws -> CairnConnection {
    CairnConnection(
      credentials: CairnCredentials(server: "https://cairn.test", token: "good"), remote: remote,
      account: CairnAccount(username: "ada", role: "member"))
  }
}

/// A remote that lists the given repositories and answers nothing else the
/// workspace reads beyond an overview.
actor MultiRepositoryRemote: CairnRemote {
  let listed: [RepositorySummary]
  let base = FakeRemote()

  init(listed: [RepositorySummary]) { self.listed = listed }

  func repositories() async throws -> [RepositorySummary] { listed }
  func account() async throws -> CairnAccount { try await base.account() }
  func health() async throws -> ServerHealth { try await base.health() }
  func overview(of repository: String) async throws -> RepositoryOverview { try await base.overview(of: repository) }
  func folder(_ path: String, in repository: String, at sequence: UInt64?, after: String?, limit: Int) async throws -> FolderPage {
    try await base.folder(path, in: repository, at: sequence, after: after, limit: limit)
  }
  func lines(of path: String, in repository: String, at sequence: UInt64?, from: Int, limit: Int) async throws -> FileLines {
    try await base.lines(of: path, in: repository, at: sequence, from: from, limit: limit)
  }
  func history(of repository: String, before: UInt64?, limit: Int) async throws -> Page<HistoryEntry, UInt64> {
    try await base.history(of: repository, before: before, limit: limit)
  }
  func landedChange(_ sequence: UInt64, in repository: String, after: String?, limit: Int) async throws -> LandedChangePage {
    try await base.landedChange(sequence, in: repository, after: after, limit: limit)
  }
  func changesets(in repository: String, filter: ChangesetFilter, cursor: UInt64?, limit: Int) async throws -> Page<ChangesetSummary, UInt64> {
    try await base.changesets(in: repository, filter: filter, cursor: cursor, limit: limit)
  }
  func ownChangesets(in repository: String, author: String, cursor: UInt64?, limit: Int) async throws -> Page<ChangesetSummary, UInt64> {
    try await base.ownChangesets(in: repository, author: author, cursor: cursor, limit: limit)
  }
  func changesetsToReview(in repository: String, reviewer: String, cursor: UInt64?, limit: Int) async throws -> Page<ChangesetSummary, UInt64> {
    try await base.changesetsToReview(in: repository, reviewer: reviewer, cursor: cursor, limit: limit)
  }
  func changeset(_ id: UInt64, in repository: String) async throws -> ChangesetDetail { try await base.changeset(id, in: repository) }
  func diff(of id: UInt64, in repository: String, revision: UInt64?, offset: Int, limit: Int) async throws -> DiffPage {
    try await base.diff(of: id, in: repository, revision: revision, offset: offset, limit: limit)
  }
  func review(of id: UInt64, in repository: String, revision: UInt64?) async throws -> ReviewState {
    try await base.review(of: id, in: repository, revision: revision)
  }
  func approve(_ id: UInt64, in repository: String, revision: UInt64) async throws -> ApprovalResult {
    try await base.approve(id, in: repository, revision: revision)
  }
  func comment(on id: UInt64, in repository: String, _ draft: CommentDraft) async throws -> ReviewComment {
    try await base.comment(on: id, in: repository, draft)
  }
}
