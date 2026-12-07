import CairnAPIExternalFramework
import Foundation

/// ``CairnRemote`` over `ClientApi`: the server's `/api` routes, with their
/// answers read into the app's types.
public struct ClientApiRemote: CairnRemote {
  private let api: ClientApi

  /// A remote that asks through `api`.
  public init(api: ClientApi) {
    self.api = api
  }

  /// A remote for the server group `server`, signed in with `token`.
  public init(server: String, token: String, transport: any ClientTransport = URLSessionTransport()) throws {
    api = try ClientApi(config: ClientConfig(server: server, token: token), transport: transport)
  }

  private static func repo(_ name: String) -> String {
    "/repos/\(percentEncode(name))"
  }

  /// `?a=1&b=2` from the members that have a value.
  private static func query(_ items: [(String, String?)]) -> String {
    let present = items.compactMap { name, value in value.map { "\(name)=\(percentEncode($0))" } }
    return present.isEmpty ? "" : "?" + present.joined(separator: "&")
  }

  public func account() async throws -> CairnAccount {
    try CairnAccount(json: try await api.getApi("/me"))
  }

  public func health() async throws -> ServerHealth {
    let clock = ContinuousClock()
    let start = clock.now
    let answer = try await api.getApi("/health")
    return ServerHealth(json: answer, roundTrip: clock.now - start)
  }

  public func repositories() async throws -> [RepositorySummary] {
    var repositories: [RepositorySummary] = []
    for item in try (try await api.get("/repos")).elements(at: "items") {
      repositories.append(try RepositorySummary(json: item))
    }
    return repositories.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  public func overview(of repository: String) async throws -> RepositoryOverview {
    try RepositoryOverview(json: try await api.get(Self.repo(repository)))
  }

  public func folder(
    _ path: String, in repository: String, at sequence: UInt64?, after: String?, limit: Int
  ) async throws -> FolderPage {
    let query = Self.query([
      ("path", path), ("at", sequence.map(String.init)), ("after", after), ("limit", String(limit)),
    ])
    return try FolderPage(json: try await api.get(Self.repo(repository) + "/tree" + query))
  }

  public func lines(
    of path: String, in repository: String, at sequence: UInt64?, from: Int, limit: Int
  ) async throws -> FileLines {
    let query = Self.query([
      ("path", path), ("at", sequence.map(String.init)), ("from", String(from)), ("limit", String(limit)),
    ])
    return try FileLines(json: try await api.get(Self.repo(repository) + "/lines" + query))
  }

  public func history(of repository: String, before: UInt64?, limit: Int) async throws -> Page<HistoryEntry, UInt64> {
    let query = Self.query([("before", before.map(String.init)), ("limit", String(limit))])
    var entries: [HistoryEntry] = []
    for item in try (try await api.get(Self.repo(repository) + "/history" + query)).elements(at: "items") {
      entries.append(try HistoryEntry(json: item))
    }
    // The route answers newest first and has no cursor of its own: a full
    // page whose oldest entry is above sequence 1 has more below it.
    let oldest = entries.last?.sequence ?? 0
    return Page(items: entries, next: entries.count == limit && oldest > 1 ? oldest : nil)
  }

  public func landedChange(
    _ sequence: UInt64, in repository: String, after: String?, limit: Int
  ) async throws -> LandedChangePage {
    let query = Self.query([("after", after), ("limit", String(limit))])
    return try LandedChangePage(json: try await api.get(Self.repo(repository) + "/history/\(sequence)" + query))
  }

  public func changesets(
    in repository: String, filter: ChangesetFilter, cursor: UInt64?, limit: Int
  ) async throws -> Page<ChangesetSummary, UInt64> {
    let query = Self.query([
      ("state", filter.rawValue), (filter.pagesForward ? "after" : "before", cursor.map(String.init)),
      ("limit", String(limit)),
    ])
    let answer = try await api.get(Self.repo(repository) + "/changesets" + query)
    var items: [ChangesetSummary] = []
    for item in try answer.elements(at: "items") {
      items.append(try ChangesetSummary(json: item))
    }
    return Page(items: items, next: answer.optionalUnsigned("next"))
  }

  public func ownChangesets(
    in repository: String, author: String, cursor: UInt64?, limit: Int
  ) async throws -> Page<ChangesetSummary, UInt64> {
    try await changesetPage(in: repository, [
      ("state", "open"), ("author", author), ("after", cursor.map(String.init)), ("limit", String(limit)),
    ])
  }

  public func changesetsToReview(
    in repository: String, reviewer: String, cursor: UInt64?, limit: Int
  ) async throws -> Page<ChangesetSummary, UInt64> {
    try await changesetPage(in: repository, [
      ("state", "review"), ("notBy", reviewer), ("after", cursor.map(String.init)), ("limit", String(limit)),
    ])
  }

  private func changesetPage(
    in repository: String, _ parameters: [(String, String?)]
  ) async throws -> Page<ChangesetSummary, UInt64> {
    let answer = try await api.get(Self.repo(repository) + "/changesets" + Self.query(parameters))
    var items: [ChangesetSummary] = []
    for item in try answer.elements(at: "items") {
      items.append(try ChangesetSummary(json: item))
    }
    return Page(items: items, next: answer.optionalUnsigned("next"))
  }

  public func changeset(_ id: UInt64, in repository: String) async throws -> ChangesetDetail {
    try ChangesetDetail(json: try await api.get(Self.repo(repository) + "/changesets/\(id)"))
  }

  public func diff(
    of id: UInt64, in repository: String, revision: UInt64?, offset: Int, limit: Int
  ) async throws -> DiffPage {
    let query = Self.query([
      ("revision", revision.map(String.init)), ("offset", String(offset)), ("limit", String(limit)),
    ])
    return try DiffPage(json: try await api.get(Self.repo(repository) + "/changesets/\(id)/diff" + query))
  }

  public func review(of id: UInt64, in repository: String, revision: UInt64?) async throws -> ReviewState {
    let query = Self.query([("revision", revision.map(String.init))])
    return try ReviewState(json: try await api.get(Self.repo(repository) + "/changesets/\(id)/review" + query))
  }

  public func approve(_ id: UInt64, in repository: String, revision: UInt64) async throws -> ApprovalResult {
    let body = json(["revision": .number(Double(revision)), "paths": .array([])])
    return try ApprovalResult(json: try await api.post(Self.repo(repository) + "/changesets/\(id)/approve", body: body))
  }

  public func comment(on id: UInt64, in repository: String, _ draft: CommentDraft) async throws -> ReviewComment {
    let answer = try await api.post(Self.repo(repository) + "/changesets/\(id)/comments", body: draft.json)
    return try ReviewComment(json: try answer.member("comment"))
  }
}
