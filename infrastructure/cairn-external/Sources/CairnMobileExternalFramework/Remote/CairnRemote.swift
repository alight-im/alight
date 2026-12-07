import Foundation

/// One page of a list the server pages through.
public struct Page<Item: Sendable & Hashable, Cursor: Sendable & Hashable>: Sendable, Hashable {
  public var items: [Item]
  /// Where the next page starts; nil on the last page.
  public var next: Cursor?

  public init(items: [Item], next: Cursor?) {
    self.items = items
    self.next = next
  }
}

/// Everything the app asks a Cairn server. ``ClientApiRemote`` asks a real
/// server through `ClientApi`; tests answer from memory.
///
/// Every list is paged: no call reads a whole repository, all requests or
/// all of history.
public protocol CairnRemote: Sendable {
  /// The signed-in account.
  func account() async throws -> CairnAccount
  /// The server's own report on itself.
  func health() async throws -> ServerHealth
  /// The repositories the account may read.
  func repositories() async throws -> [RepositorySummary]
  /// Where main is and how many requests stand where.
  func overview(of repository: String) async throws -> RepositoryOverview
  /// A page of the folder at `path`, at `sequence` (main when nil), after
  /// the member named `after`.
  func folder(
    _ path: String, in repository: String, at sequence: UInt64?, after: String?, limit: Int
  ) async throws -> FolderPage
  /// Lines `from ..< from + limit` of the file at `path`.
  func lines(
    of path: String, in repository: String, at sequence: UInt64?, from: Int, limit: Int
  ) async throws -> FileLines
  /// A page of history, newest first, below the sequence `before`.
  func history(of repository: String, before: UInt64?, limit: Int) async throws -> Page<HistoryEntry, UInt64>
  /// A landed change with a page of the files it touched, after the path
  /// `after`.
  func landedChange(
    _ sequence: UInt64, in repository: String, after: String?, limit: Int
  ) async throws -> LandedChangePage
  /// A page of requests the filter selects, continuing from `cursor`.
  func changesets(
    in repository: String, filter: ChangesetFilter, cursor: UInt64?, limit: Int
  ) async throws -> Page<ChangesetSummary, UInt64>
  /// A page of `author`'s requests in play, from their own index on the
  /// server (`state=open&author=`), oldest first.
  func ownChangesets(
    in repository: String, author: String, cursor: UInt64?, limit: Int
  ) async throws -> Page<ChangesetSummary, UInt64>
  /// A page of the requests in review that someone other than `reviewer`
  /// wrote (`state=review&notBy=`), oldest first.
  func changesetsToReview(
    in repository: String, reviewer: String, cursor: UInt64?, limit: Int
  ) async throws -> Page<ChangesetSummary, UInt64>
  /// A request with its revisions.
  func changeset(_ id: UInt64, in repository: String) async throws -> ChangesetDetail
  /// A page of a revision's diff (the latest revision when nil), from the
  /// `offset`-th file.
  func diff(
    of id: UInt64, in repository: String, revision: UInt64?, offset: Int, limit: Int
  ) async throws -> DiffPage
  /// Approvals, Harmony's review and comments, as seen on `revision`.
  func review(of id: UInt64, in repository: String, revision: UInt64?) async throws -> ReviewState
  /// Approves every path of `revision` the account may review.
  func approve(_ id: UInt64, in repository: String, revision: UInt64) async throws -> ApprovalResult
  /// Posts a review comment.
  func comment(on id: UInt64, in repository: String, _ draft: CommentDraft) async throws -> ReviewComment
}
