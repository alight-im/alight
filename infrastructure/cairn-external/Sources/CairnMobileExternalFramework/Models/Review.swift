import CairnAPIExternalFramework
import Foundation

/// Where Harmony's review of a revision stands. Harmony's approval is a gate
/// landing requires, not a comment.
public enum HarmonyReviewState: String, Sendable, Hashable {
  case pending
  case running
  case approved
  case changesRequested
  /// The review could not be produced; the server retries it.
  case failed
}

/// One finding Harmony reported on a revision.
public struct HarmonyFinding: Sendable, Hashable {
  public var path: String?
  public var line: Int?
  public var severity: String
  public var body: String

  public init(path: String?, line: Int?, severity: String, body: String) {
    self.path = path
    self.line = line
    self.severity = severity
    self.body = body
  }

  init(json: JSONValue) {
    path = json.optionalText("path")
    line = json.optionalUnsigned("line").map { Int(clamping: $0) }
    severity = json.optionalText("severity") ?? ""
    body = json.optionalText("body") ?? ""
  }
}

/// Harmony's review of one revision.
public struct HarmonyReview: Sendable, Hashable {
  public var state: HarmonyReviewState
  public var summary: String
  public var findings: [HarmonyFinding]

  public init(state: HarmonyReviewState, summary: String, findings: [HarmonyFinding]) {
    self.state = state
    self.summary = summary
    self.findings = findings
  }

  init(json: JSONValue) throws(CairnWireError) {
    guard let state = HarmonyReviewState(rawValue: try json.text(at: "state")) else {
      throw CairnWireError(member: "state", expected: "a Harmony review state")
    }
    self.state = state
    summary = json.optionalText("summary") ?? ""
    findings = json["findings"]?.array?.map(HarmonyFinding.init(json:)) ?? []
  }
}

/// Who approved one path of a revision.
public struct PathCoverage: Sendable, Hashable, Identifiable {
  public var path: String
  /// Oldest first; empty while no approval covers it.
  public var approvedBy: [String]
  /// Every covering approval was given on an earlier revision.
  public var isCarried: Bool

  public var id: String { path }

  public init(path: String, approvedBy: [String], isCarried: Bool) {
    self.path = path
    self.approvedBy = approvedBy
    self.isCarried = isCarried
  }

  init(json: JSONValue) throws(CairnWireError) {
    path = try json.text(at: "path")
    approvedBy = json.texts(at: "approvedBy")
    isCarried = json.isSet("carried")
  }
}

/// One approval given on a request.
public struct Approval: Sendable, Hashable, Identifiable {
  public var id: UInt64
  public var approver: String
  public var revision: UInt64
  /// Path prefixes it covers; empty covers the whole request.
  public var paths: [String]
  public var at: Date
  public var isWithdrawn: Bool

  public init(id: UInt64, approver: String, revision: UInt64, paths: [String], at: Date, isWithdrawn: Bool) {
    self.id = id
    self.approver = approver
    self.revision = revision
    self.paths = paths
    self.at = at
    self.isWithdrawn = isWithdrawn
  }

  init(json: JSONValue) throws(CairnWireError) {
    id = try json.unsigned(at: "id")
    approver = try json.text(at: "by")
    revision = try json.unsigned(at: "revision")
    paths = json.texts(at: "paths").filter { !$0.isEmpty }
    at = try json.date(at: "at")
    isWithdrawn = json.isSet("withdrawn")
  }
}

/// A review comment, on the whole request or on one line of one file.
public struct ReviewComment: Sendable, Hashable, Identifiable {
  public var id: UInt64
  public var revision: UInt64
  public var author: String
  public var body: String
  /// The file it is on; nil for a comment on the whole request.
  public var path: String?
  /// The 1-based line it is on, in the file as the revision leaves it.
  public var line: Int?
  /// The comment it answers.
  public var replyTo: UInt64?
  public var isResolved: Bool
  public var createdAt: Date

  public init(
    id: UInt64, revision: UInt64, author: String, body: String, path: String? = nil, line: Int? = nil,
    replyTo: UInt64? = nil, isResolved: Bool = false, createdAt: Date
  ) {
    self.id = id
    self.revision = revision
    self.author = author
    self.body = body
    self.path = path
    self.line = line
    self.replyTo = replyTo
    self.isResolved = isResolved
    self.createdAt = createdAt
  }

  init(json: JSONValue) throws(CairnWireError) {
    id = try json.unsigned(at: "id")
    revision = try json.unsigned(at: "revision")
    author = try json.text(at: "author")
    body = try json.text(at: "body")
    path = json.optionalText("path")
    line = json.optionalUnsigned("line").map { Int(clamping: $0) }
    replyTo = json.optionalUnsigned("replyTo")
    isResolved = json.isSet("resolved")
    createdAt = try json.date(at: "createdAt")
  }
}

/// A comment to post on a request.
public struct CommentDraft: Sendable, Hashable {
  public var body: String
  /// The revision it is written against; the latest when nil.
  public var revision: UInt64?
  /// The file and line it is on; nil for the whole request.
  public var path: String?
  public var line: Int?

  public init(body: String, revision: UInt64? = nil, path: String? = nil, line: Int? = nil) {
    self.body = body
    self.revision = revision
    self.path = path
    self.line = line
  }

  var json: JSONValue {
    var fields: [String: JSONValue] = ["body": .string(body), "side": .string("after")]
    if let revision { fields["revision"] = .number(Double(revision)) }
    if let path { fields["path"] = .string(path) }
    if let line { fields["line"] = .number(Double(line)) }
    return .object(fields)
  }
}

/// Everything known about a request's review, as seen on one revision.
public struct ReviewState: Sendable, Hashable {
  /// The revision the comments are anchored to.
  public var revision: UInt64
  /// Path approvals of the latest revision.
  public var paths: [PathCoverage]
  /// Every path is covered and Harmony approved.
  public var isComplete: Bool
  public var harmony: HarmonyReview?
  public var approvals: [Approval]
  public var comments: [ReviewComment]
  /// Paths of the latest revision the signed-in account may approve.
  public var reviewablePaths: [String]

  public init(
    revision: UInt64, paths: [PathCoverage], isComplete: Bool, harmony: HarmonyReview?, approvals: [Approval],
    comments: [ReviewComment], reviewablePaths: [String]
  ) {
    self.revision = revision
    self.paths = paths
    self.isComplete = isComplete
    self.harmony = harmony
    self.approvals = approvals
    self.comments = comments
    self.reviewablePaths = reviewablePaths
  }

  /// Whether the signed-in account may approve anything in the request.
  public var canApprove: Bool { !reviewablePaths.isEmpty }

  init(json: JSONValue) throws(CairnWireError) {
    revision = try json.unsigned(at: "revision")
    let coverage = try json.member("coverage")
    var paths: [PathCoverage] = []
    for path in try coverage.elements(at: "paths") {
      paths.append(try PathCoverage(json: path))
    }
    self.paths = paths
    isComplete = coverage.isSet("complete")
    if let harmony = json["aiReview"], !harmony.isNull {
      self.harmony = try HarmonyReview(json: harmony)
    }
    var approvals: [Approval] = []
    for approval in try json.elements(at: "approvals") {
      approvals.append(try Approval(json: approval))
    }
    self.approvals = approvals
    var comments: [ReviewComment] = []
    for comment in try json.elements(at: "comments") {
      comments.append(try ReviewComment(json: comment))
    }
    self.comments = comments
    reviewablePaths = json.texts(at: "canReview")
  }
}

/// What the lander did with a request an approval completed.
public struct LandingOutcome: Sendable, Hashable {
  /// How it ended.
  public enum Result: Sendable, Hashable {
    /// It landed as this sequence.
    case landed(sequence: UInt64)
    /// Its rebase onto main conflicted; this task resolves it.
    case conflicted(task: UInt64?)
  }

  public var changeset: UInt64
  public var title: String
  public var result: Result

  public init(changeset: UInt64, title: String, result: Result) {
    self.changeset = changeset
    self.title = title
    self.result = result
  }

  init(json: JSONValue) throws(CairnWireError) {
    changeset = try json.unsigned(at: "changeset")
    title = json.optionalText("title") ?? ""
    switch try json.text(at: "result") {
    case "landed": result = .landed(sequence: try json.unsigned(at: "sequence"))
    case "conflicted": result = .conflicted(task: json.optionalUnsigned("task"))
    default: throw CairnWireError(member: "result", expected: "landed or conflicted")
    }
  }
}

/// The server's answer to an approval.
public struct ApprovalResult: Sendable, Hashable {
  /// The request after the approval.
  public var changeset: ChangesetSummary
  /// What the lander did within the few seconds the server waits for it;
  /// empty when the request is still queued or the approval is not
  /// complete.
  public var landings: [LandingOutcome]
  /// What the server tells the author, such as why a request waits.
  public var notices: [String]

  public init(changeset: ChangesetSummary, landings: [LandingOutcome], notices: [String]) {
    self.changeset = changeset
    self.landings = landings
    self.notices = notices
  }

  init(json: JSONValue) throws(CairnWireError) {
    changeset = try ChangesetSummary(json: try json.member("changeset"))
    var landings: [LandingOutcome] = []
    for landing in json["landed"]?.array ?? [] {
      landings.append(try LandingOutcome(json: landing))
    }
    self.landings = landings
    notices = (json["notices"]?.array ?? []).compactMap { $0.optionalText("text") }
  }
}
