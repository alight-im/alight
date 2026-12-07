import Foundation
import Observation

/// What needs the signed-in person in one repository, the app's first
/// screen: others' requests waiting for review, their own requests in play,
/// and what landed lately. Each part is read from its own index on the
/// server, a page at a time, so the inbox costs the same with ten requests
/// open as with ten thousand.
@MainActor @Observable
public final class InboxModel {
  public let repository: String
  /// Who the inbox is for.
  public let person: String
  /// Requests in review that someone else wrote.
  public private(set) var toReview: PagedList<ChangesetSummary, UInt64>
  /// The person's own requests in play.
  public private(set) var own: PagedList<ChangesetSummary, UInt64>
  /// The latest landed changes.
  public private(set) var landed: PagedList<HistoryEntry, UInt64>

  /// The last failed action (an approval), for the app to show.
  public var problem: CairnProblem?
  private let remote: any CairnRemote

  /// How many rows each part reads at first.
  public static let pageSize = 25
  /// How many landed changes the inbox shows before "See All".
  public static let landedShown = 5

  public init(remote: any CairnRemote, repository: String, person: String) {
    self.repository = repository
    self.person = person
    self.remote = remote
    toReview = PagedList(operation: "load the requests to review") { cursor in
      try await remote.changesetsToReview(in: repository, reviewer: person, cursor: cursor, limit: Self.pageSize)
    }
    own = PagedList(operation: "load your requests") { cursor in
      try await remote.ownChangesets(in: repository, author: person, cursor: cursor, limit: Self.pageSize)
    }
    landed = PagedList(operation: "load what landed") { cursor in
      try await remote.history(of: repository, before: cursor, limit: Self.landedShown)
    }
  }

  /// Reads every part again, side by side.
  public func reload() async {
    async let review: Void = toReview.reload()
    async let mine: Void = own.reload()
    async let history: Void = landed.reload()
    _ = await (review, mine, history)
  }

  /// Every part has loaded its first page.
  public var hasLoaded: Bool { toReview.hasLoaded && own.hasLoaded && landed.hasLoaded }

  /// Nothing waits for the person: no request to review and none of theirs
  /// in play.
  public var isCaughtUp: Bool {
    toReview.hasLoaded && own.hasLoaded && toReview.items.isEmpty && own.items.isEmpty
  }

  /// The first failure among the parts' loads, if any part failed.
  public var loadProblem: CairnProblem? { toReview.problem ?? own.problem ?? landed.problem }

  /// Approves the latest revision of `changeset` (a swipe in the inbox),
  /// then reads the review list again so it shows the approval.
  ///
  /// - Returns: Whether it was approved; on failure ``problem`` says why.
  @discardableResult
  public func approve(_ changeset: ChangesetSummary) async -> Bool {
    do {
      _ = try await remote.approve(changeset.id, in: repository, revision: changeset.revisionCount)
      problem = nil
    } catch {
      let problem = CairnProblem("approve #\(changeset.id)", error)
      if !problem.isCancellation { self.problem = problem }
      return false
    }
    await toReview.reload()
    return true
  }

  /// Whether the person already approved `changeset`'s latest revision.
  public func hasApproved(_ changeset: ChangesetSummary) -> Bool {
    changeset.approval?.approvers.contains(person) == true
  }
}
