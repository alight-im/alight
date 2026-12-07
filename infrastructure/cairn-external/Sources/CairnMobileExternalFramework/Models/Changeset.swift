import CairnAPIExternalFramework
import Foundation

/// Where a changeset request stands.
public enum ChangesetState: String, Sendable, Hashable, CaseIterable {
  /// Waiting for an approval of its latest revision.
  case review
  /// Approved, waiting for the lander.
  case queued
  case landed
  /// Its rebase onto main conflicted; a task is open to resolve it.
  case conflicted
  case abandoned

  /// Whether the request is still in play: it can still land.
  public var isActive: Bool {
    switch self {
    case .review, .queued, .conflicted: true
    case .landed, .abandoned: false
    }
  }
}

/// Which requests a list shows. The active filters read the server's active
/// index oldest first; the others page through all requests newest first.
public enum ChangesetFilter: String, Sendable, Hashable, CaseIterable, Identifiable {
  /// Every request still in play.
  case open
  case review
  /// Approved and free to land now.
  case queued
  /// Approved but waiting on a base still in review.
  case waiting
  /// Approved but blocked by a conflicted or abandoned base.
  case blocked
  case conflicted
  case landed
  case abandoned
  case all

  public var id: Self { self }

  /// Whether the server pages this list oldest first, continuing `after`
  /// the previous page's cursor (else newest first, continuing `before`).
  var pagesForward: Bool {
    switch self {
    case .open, .review, .queued, .waiting, .blocked, .conflicted: true
    case .landed, .abandoned, .all: false
    }
  }
}

/// How far approvals cover a request's latest revision.
public struct ApprovalProgress: Sendable, Hashable {
  /// Paths an approval covers.
  public var covered: Int
  /// Paths the revision touches.
  public var paths: Int
  /// Every path is covered and Harmony approved: the request may land.
  public var isComplete: Bool
  public var approvers: [String]
  /// Harmony's review of the revision, once it started.
  public var harmonyReview: HarmonyReviewState?

  public init(
    covered: Int, paths: Int, isComplete: Bool, approvers: [String], harmonyReview: HarmonyReviewState?
  ) {
    self.covered = covered
    self.paths = paths
    self.isComplete = isComplete
    self.approvers = approvers
    self.harmonyReview = harmonyReview
  }

  init(json: JSONValue) throws(CairnWireError) {
    covered = try json.count(at: "covered")
    paths = json["paths"]?.array?.count ?? Int(clamping: json.optionalUnsigned("paths") ?? 0)
    isComplete = json.isSet("complete")
    approvers = json.texts(at: "approvers")
    harmonyReview = json.optionalText("aiReview").flatMap(HarmonyReviewState.init(rawValue:))
  }
}

/// A changeset request as lists show it.
public struct ChangesetSummary: Sendable, Hashable, Identifiable {
  public var id: UInt64
  public var title: String
  public var description: String
  public var author: String
  public var state: ChangesetState
  /// The server's own phrasing of the state, such as
  /// `waiting on #12 (in review)`.
  public var stateLabel: String
  /// How many revisions it has; the latest is this number.
  public var revisionCount: UInt64
  public var createdAt: Date
  public var updatedAt: Date
  /// The sequence it landed as, once landed.
  public var landedAs: UInt64?
  /// The request it is stacked on, if any.
  public var parent: UInt64?
  /// The open conflict task, while conflicted.
  public var conflictTask: UInt64?
  public var approval: ApprovalProgress?

  public init(
    id: UInt64, title: String, description: String = "", author: String, state: ChangesetState,
    stateLabel: String, revisionCount: UInt64, createdAt: Date, updatedAt: Date, landedAs: UInt64? = nil,
    parent: UInt64? = nil, conflictTask: UInt64? = nil, approval: ApprovalProgress? = nil
  ) {
    self.id = id
    self.title = title
    self.description = description
    self.author = author
    self.state = state
    self.stateLabel = stateLabel
    self.revisionCount = revisionCount
    self.createdAt = createdAt
    self.updatedAt = updatedAt
    self.landedAs = landedAs
    self.parent = parent
    self.conflictTask = conflictTask
    self.approval = approval
  }

  init(json: JSONValue) throws(CairnWireError) {
    id = try json.unsigned(at: "id")
    title = try json.text(at: "title")
    description = json.optionalText("description") ?? ""
    author = try json.text(at: "author")
    guard let state = ChangesetState(rawValue: try json.text(at: "state")) else {
      throw CairnWireError(member: "state", expected: "a changeset state")
    }
    self.state = state
    stateLabel = json.optionalText("stateLabel") ?? state.rawValue
    revisionCount = try json.unsigned(at: "revisions")
    createdAt = try json.date(at: "createdAt")
    updatedAt = try json.date(at: "updatedAt")
    landedAs = json.optionalUnsigned("landedAs")
    parent = json.optionalUnsigned("parent")
    conflictTask = json.optionalUnsigned("task")
    if let approval = json["approval"], !approval.isNull {
      self.approval = try ApprovalProgress(json: approval)
    }
  }
}

/// What produced a revision.
public enum RevisionKind: String, Sendable, Hashable {
  /// Written by the author.
  case push
  /// Written by the lander: the previous revision merged onto main.
  case rebase
  /// Written to resolve a conflict task.
  case resolution
}

/// One revision of a request.
public struct Revision: Sendable, Hashable, Identifiable {
  public var number: UInt64
  /// The main sequence it was built on.
  public var base: UInt64
  public var kind: RevisionKind
  public var author: String
  public var createdAt: Date
  /// How many files it writes or removes.
  public var fileCount: Int

  public var id: UInt64 { number }

  public init(number: UInt64, base: UInt64, kind: RevisionKind, author: String, createdAt: Date, fileCount: Int) {
    self.number = number
    self.base = base
    self.kind = kind
    self.author = author
    self.createdAt = createdAt
    self.fileCount = fileCount
  }

  init(json: JSONValue) throws(CairnWireError) {
    number = try json.unsigned(at: "number")
    base = try json.unsigned(at: "base")
    guard let kind = RevisionKind(rawValue: try json.text(at: "kind")) else {
      throw CairnWireError(member: "kind", expected: "push, rebase or resolution")
    }
    self.kind = kind
    author = try json.text(at: "author")
    createdAt = try json.date(at: "createdAt")
    fileCount = json["ops"]?.array?.count ?? 0
  }
}

/// A request with its revisions and the requests stacked on it.
public struct ChangesetDetail: Sendable, Hashable {
  public var summary: ChangesetSummary
  /// Oldest first.
  public var revisions: [Revision]
  /// Open requests stacked on this one.
  public var children: [UInt64]

  public init(summary: ChangesetSummary, revisions: [Revision], children: [UInt64]) {
    self.summary = summary
    self.revisions = revisions
    self.children = children
  }

  init(json: JSONValue) throws(CairnWireError) {
    summary = try ChangesetSummary(json: try json.member("changeset"))
    var revisions: [Revision] = []
    for revision in try json.elements(at: "revisions") {
      revisions.append(try Revision(json: revision))
    }
    self.revisions = revisions.sorted { $0.number < $1.number }
    children = json["children"]?.array?.compactMap(\.unsignedInteger) ?? []
  }
}
