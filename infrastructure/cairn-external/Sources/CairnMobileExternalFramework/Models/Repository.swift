import CairnAPIExternalFramework
import Foundation

/// A repository as the repository list shows it.
public struct RepositorySummary: Sendable, Hashable, Identifiable {
  /// The repository's name, which is also its identity on the server.
  public var name: String
  /// The sequence of its latest landed change; 0 while it is empty.
  public var main: UInt64
  /// The owner's one-line description; empty when none was written.
  public var description: String
  /// When the signed-in account last touched it (a request of theirs was
  /// pushed, landed or abandoned); nil when it never did.
  public var touchedAt: Date?

  public var id: String { name }

  /// A repository named `name` whose main is at `main`.
  public init(name: String, main: UInt64, description: String = "", touchedAt: Date? = nil) {
    self.name = name
    self.main = main
    self.description = description
    self.touchedAt = touchedAt
  }

  init(json: JSONValue) throws(CairnWireError) {
    name = try json.text(at: "name")
    main = try json.unsigned(at: "main")
    description = json.optionalText("description") ?? ""
    touchedAt = json.optionalUnsigned("touchedAt").map { Date(timeIntervalSince1970: TimeInterval($0)) }
  }
}

/// What the signed-in account may do in a repository.
public struct RepositoryRights: Sendable, Hashable {
  public var read: Bool
  public var write: Bool
  /// May approve changeset requests (for at least some paths).
  public var review: Bool
  public var admin: Bool

  public init(read: Bool, write: Bool, review: Bool, admin: Bool) {
    self.read = read
    self.write = write
    self.review = review
    self.admin = admin
  }

  init(json: JSONValue) {
    read = json.isSet("read")
    write = json.isSet("write")
    review = json.isSet("review")
    admin = json.isSet("admin")
  }
}

/// One repository's state at a glance: where main is, its latest change and
/// how many requests stand where. Every count is a stored summary on the
/// server, so the overview costs the same for ten requests or ten thousand.
public struct RepositoryOverview: Sendable, Hashable {
  public var repository: RepositorySummary
  /// The change main is at; nil while the repository is empty.
  public var latest: HistoryEntry?
  /// Requests waiting for review.
  public var inReview: Int
  /// Approved requests the lander may take now.
  public var queued: Int
  /// Approved requests held back by a base still in review.
  public var waiting: Int
  /// Approved requests held back by a conflicted or abandoned base.
  public var blocked: Int
  /// Requests whose rebase onto main conflicted.
  public var conflicted: Int
  /// Conflict-resolution tasks no one has finished.
  public var openTasks: Int
  public var rights: RepositoryRights

  public init(
    repository: RepositorySummary, latest: HistoryEntry?, inReview: Int, queued: Int, waiting: Int,
    blocked: Int, conflicted: Int, openTasks: Int, rights: RepositoryRights
  ) {
    self.repository = repository
    self.latest = latest
    self.inReview = inReview
    self.queued = queued
    self.waiting = waiting
    self.blocked = blocked
    self.conflicted = conflicted
    self.openTasks = openTasks
    self.rights = rights
  }

  init(json: JSONValue) throws(CairnWireError) {
    repository = try RepositorySummary(json: try json.member("repo"))
    let latestJSON = json["latest"] ?? .null
    latest = latestJSON.isNull ? nil : try HistoryEntry(json: latestJSON)
    inReview = try json.count(at: "inReview")
    queued = try json.count(at: "queued")
    waiting = try json.count(at: "waiting")
    blocked = try json.count(at: "blocked")
    conflicted = try json.count(at: "conflicted")
    openTasks = try json.count(at: "openTasks")
    rights = RepositoryRights(json: json["rights"] ?? .null)
  }
}

/// The account the app is signed in as.
public struct CairnAccount: Sendable, Hashable {
  public var username: String
  /// The account's server role, such as `admin` or `member`.
  public var role: String

  public init(username: String, role: String) {
    self.username = username
    self.role = role
  }

  init(json: JSONValue) throws(CairnWireError) {
    username = try json.text(at: "username")
    role = json.optionalText("role") ?? ""
  }
}
