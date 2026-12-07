import Foundation
import Observation

/// How far a request is on its way to main.
public enum LandingStatus: Sendable, Hashable {
  /// Still in review.
  case inReview
  /// Approved and in the landing queue; the server's own phrasing of where
  /// it stands (`queued`, `waiting on #12 (in review)`, …).
  case queued(String)
  /// Landed as this sequence.
  case landed(sequence: UInt64)
  /// Its rebase onto main conflicted; the task resolves it.
  case conflicted(task: UInt64?)
  case abandoned

  init(_ summary: ChangesetSummary) {
    switch summary.state {
    case .review: self = .inReview
    case .queued: self = .queued(summary.stateLabel)
    case .landed: self = summary.landedAs.map { .landed(sequence: $0) } ?? .landed(sequence: 0)
    case .conflicted: self = .conflicted(task: summary.conflictTask)
    case .abandoned: self = .abandoned
    }
  }

  /// The lander has not decided yet: following the request is worth it.
  public var isPending: Bool {
    if case .queued = self { return true }
    return false
  }
}

/// One changeset request: its revisions, a revision's diff paged from the
/// server, its review, and the actions on it — approving, commenting and
/// following it as it lands.
@MainActor @Observable
public final class ChangesetModel {
  /// Waits between two looks at a queued request, so tests can skip it.
  public typealias Pause = @Sendable (Duration) async throws -> Void

  public let repository: String
  public let id: UInt64

  public private(set) var detail: ChangesetDetail?
  public private(set) var review: ReviewState?
  /// The revision whose diff is shown; nil shows the latest.
  public private(set) var shownRevision: UInt64?
  public private(set) var diff: PagedList<DiffFile, Int>
  public private(set) var isLoading = false
  public private(set) var isApproving = false
  public private(set) var isCommenting = false
  /// What the server told the author with the last approval.
  public private(set) var notices: [String] = []
  /// The last failure, for the view to show.
  public var problem: CairnProblem?

  private let remote: any CairnRemote
  private let pause: Pause
  /// How long to wait between two looks at a queued request.
  public static let followInterval = Duration.seconds(2)
  /// How many files of a diff one page holds.
  public static let diffPageSize = 25

  public init(
    remote: any CairnRemote, repository: String, id: UInt64,
    pause: @escaping Pause = { try await Task.sleep(for: $0) }
  ) {
    self.remote = remote
    self.repository = repository
    self.id = id
    self.pause = pause
    diff = Self.diffList(remote: remote, repository: repository, id: id, revision: nil)
  }

  /// Where the request stands on its way to main.
  public var landing: LandingStatus? { detail.map { LandingStatus($0.summary) } }

  /// Whether the signed-in account may approve the latest revision now.
  public var canApprove: Bool {
    guard let detail, let review else { return false }
    return detail.summary.state == .review && review.canApprove && !isApproving
  }

  /// Reads the request, its review and the first page of the shown diff.
  public func load() async {
    isLoading = true
    defer { isLoading = false }
    do {
      async let detail = remote.changeset(id, in: repository)
      async let review = remote.review(of: id, in: repository, revision: nil)
      (self.detail, self.review) = try await (detail, review)
      problem = nil
    } catch {
      record(CairnProblem("load request #\(id)", error))
      return
    }
    await diff.reload()
  }

  /// Shows `revision`'s diff (the latest when nil) from its first file.
  public func show(revision: UInt64?) async {
    let latest = detail?.summary.revisionCount
    let wanted = revision == latest ? nil : revision
    guard wanted != shownRevision || !diff.hasLoaded else { return }
    shownRevision = wanted
    diff = Self.diffList(remote: remote, repository: repository, id: id, revision: wanted)
    await diff.reload()
  }

  /// Approves every path of the latest revision the account may review.
  /// When that completes the approval the server lands it at once or
  /// queues it; ``follow()`` then watches it land.
  public func approve() async {
    guard let detail, canApprove else { return }
    isApproving = true
    defer { isApproving = false }
    do {
      let result = try await remote.approve(id, in: repository, revision: detail.summary.revisionCount)
      var updated = detail
      updated.summary = result.changeset
      if let outcome = result.landings.first(where: { $0.changeset == id }) {
        switch outcome.result {
        case .landed(let sequence):
          updated.summary.state = .landed
          updated.summary.landedAs = sequence
        case .conflicted(let task):
          updated.summary.state = .conflicted
          updated.summary.conflictTask = task
        }
      }
      self.detail = updated
      notices = result.notices
      problem = nil
    } catch {
      record(CairnProblem("approve request #\(id)", error))
      return
    }
    await reloadReview()
  }

  /// Posts a comment on the request, or on one line of one file. Returns
  /// whether it was posted.
  @discardableResult
  public func comment(_ body: String, path: String? = nil, line: Int? = nil) async -> Bool {
    let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, !isCommenting else { return false }
    isCommenting = true
    defer { isCommenting = false }
    do {
      let revision = review?.revision ?? detail?.summary.revisionCount
      let comment = try await remote.comment(
        on: id, in: repository, CommentDraft(body: text, revision: revision, path: path, line: line))
      review?.comments.append(comment)
      problem = nil
      return true
    } catch {
      record(CairnProblem("comment on request #\(id)", error))
      return false
    }
  }

  /// Watches a queued request until the lander lands it, finds it
  /// conflicted, or it leaves the queue another way. Reads only this
  /// request each time. Returns at once when it is not queued; stops
  /// quietly when its task is cancelled.
  public func follow() async {
    while landing?.isPending == true {
      do {
        try await pause(Self.followInterval)
        let fresh = try await remote.changeset(id, in: repository)
        detail = fresh
      } catch {
        record(CairnProblem("follow request #\(id)", error))
        return
      }
    }
    await reloadReview()
  }

  private func reloadReview() async {
    do {
      review = try await remote.review(of: id, in: repository, revision: nil)
    } catch {
      record(CairnProblem("load the review of #\(id)", error))
    }
  }

  private func record(_ problem: CairnProblem) {
    if !problem.isCancellation { self.problem = problem }
  }

  private static func diffList(
    remote: any CairnRemote, repository: String, id: UInt64, revision: UInt64?
  ) -> PagedList<DiffFile, Int> {
    PagedList(operation: "load the diff of #\(id)") { offset in
      let page = try await remote.diff(
        of: id, in: repository, revision: revision, offset: offset ?? 0, limit: diffPageSize)
      return Page(items: page.files, next: page.next)
    }
  }
}
