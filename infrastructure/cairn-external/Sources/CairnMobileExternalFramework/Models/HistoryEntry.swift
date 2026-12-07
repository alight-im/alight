import CairnAPIExternalFramework
import Foundation

/// How a landed change related to main when it landed.
public enum LandingKind: String, Sendable, Hashable {
  /// Built on main as it stood.
  case direct
  /// Main had moved, but not under any path the change touches.
  case disjoint
  /// Main had moved under touched paths and every file merged cleanly.
  case merged
  /// Landed from a conflict resolution.
  case resolved
}

/// One landed change of a repository's history.
public struct HistoryEntry: Sendable, Hashable, Identifiable {
  /// What the account may see of a landed change.
  public enum Visibility: Sendable, Hashable {
    /// Every path it touched is readable: the change in full.
    case visible(LandedChange)
    /// It touched a path the account may not read. Its place in the
    /// numbering is kept; nothing else about it is shown.
    case hidden
  }

  /// The sequence it landed as: main's number once it landed.
  public var sequence: UInt64
  public var landedAt: Date
  public var visibility: Visibility

  public var id: UInt64 { sequence }

  /// The change, when it is visible.
  public var change: LandedChange? {
    guard case .visible(let change) = visibility else { return nil }
    return change
  }

  public init(sequence: UInt64, landedAt: Date, visibility: Visibility) {
    self.sequence = sequence
    self.landedAt = landedAt
    self.visibility = visibility
  }

  init(json: JSONValue) throws(CairnWireError) {
    sequence = try json.unsigned(at: "sequence")
    landedAt = try json.date(at: "at")
    visibility = json.isSet("hidden") ? .hidden : .visible(try LandedChange(json: json))
  }
}

/// What a visible history entry says about the change that landed.
public struct LandedChange: Sendable, Hashable {
  /// The changeset request it landed from.
  public var changeset: UInt64
  public var title: String
  public var author: String
  public var approvers: [String]
  /// How many files it changed.
  public var fileCount: Int
  public var landing: LandingKind?

  public init(
    changeset: UInt64, title: String, author: String, approvers: [String], fileCount: Int,
    landing: LandingKind?
  ) {
    self.changeset = changeset
    self.title = title
    self.author = author
    self.approvers = approvers
    self.fileCount = fileCount
    self.landing = landing
  }

  init(json: JSONValue) throws(CairnWireError) {
    changeset = try json.unsigned(at: "changeset")
    title = try json.text(at: "title")
    author = try json.text(at: "author")
    approvers = json.texts(at: "approvers")
    fileCount = json["paths"]?.array?.count ?? 0
    landing = json.optionalText("landing").flatMap(LandingKind.init(rawValue:))
  }
}

/// A file a change added, removed or modified.
public struct ChangedFile: Sendable, Hashable, Identifiable {
  /// What happened to the file.
  public enum Change: Sendable, Hashable {
    case added
    case deleted
    case modified
  }

  public var path: String
  public var change: Change
  /// The file is a symbolic link after the change.
  public var isLink: Bool
  /// Its size after the change, when the server sent one.
  public var size: UInt64?

  public var id: String { path }

  public init(path: String, change: Change, isLink: Bool = false, size: UInt64? = nil) {
    self.path = path
    self.change = change
    self.isLink = isLink
    self.size = size
  }

  init(json: JSONValue) throws(CairnWireError) {
    path = try json.text(at: "path")
    let before = json.optionalText("before")
    let after = json.optionalText("after")
    change =
      switch (before, after) {
      case (nil, _): .added
      case (_, nil): .deleted
      default: .modified
      }
    isLink = json.isSet("link")
    size = json.optionalUnsigned("size")
  }
}

/// One page of the files a landed change touched.
public struct LandedChangePage: Sendable, Hashable {
  public var entry: HistoryEntry
  public var files: [ChangedFile]
  /// The path the next page starts after; nil on the last page.
  public var next: String?

  public init(entry: HistoryEntry, files: [ChangedFile], next: String?) {
    self.entry = entry
    self.files = files
    self.next = next
  }

  init(json: JSONValue) throws(CairnWireError) {
    entry = try HistoryEntry(json: try json.member("entry"))
    var files: [ChangedFile] = []
    for file in try json.elements(at: "changes") {
      files.append(try ChangedFile(json: file))
    }
    self.files = files
    next = json.optionalText("next")
  }
}
