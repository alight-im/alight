import CairnAPIExternalFramework
import Foundation

/// A member of a folder in a repository snapshot.
public struct FolderEntry: Sendable, Hashable, Identifiable {
  /// What the member is.
  public enum Kind: String, Sendable, Hashable {
    case file
    case folder = "dir"
    /// A symbolic link, stored as its target.
    case link
  }

  public var name: String
  public var kind: Kind
  /// The file's size in bytes; nil for folders.
  public var size: UInt64?
  public var isExecutable: Bool

  public var id: String { name }

  public init(name: String, kind: Kind, size: UInt64? = nil, isExecutable: Bool = false) {
    self.name = name
    self.kind = kind
    self.size = size
    self.isExecutable = isExecutable
  }

  /// The member's repository path inside the folder at `folder`.
  public func path(in folder: String) -> String {
    folder.isEmpty ? name : "\(folder)/\(name)"
  }

  init(json: JSONValue) throws(CairnWireError) {
    name = try json.text(at: "name")
    let kindText = try json.text(at: "kind")
    guard let kind = Kind(rawValue: kindText) else {
      throw CairnWireError(member: "kind", expected: "file, dir or link")
    }
    self.kind = kind
    size = json.optionalUnsigned("size")
    isExecutable = json.isSet("executable")
  }
}

/// One page of a folder's members.
public struct FolderPage: Sendable, Hashable {
  /// The sequence the folder was read at.
  public var sequence: UInt64
  /// The folder's path; empty for the repository's root.
  public var path: String
  public var entries: [FolderEntry]
  /// The name the next page starts after; nil on the last page.
  public var next: String?

  public init(sequence: UInt64, path: String, entries: [FolderEntry], next: String?) {
    self.sequence = sequence
    self.path = path
    self.entries = entries
    self.next = next
  }

  init(json: JSONValue) throws(CairnWireError) {
    sequence = try json.unsigned(at: "sequence")
    path = json.optionalText("path") ?? ""
    var entries: [FolderEntry] = []
    for entry in try json.elements(at: "entries") {
      entries.append(try FolderEntry(json: entry))
    }
    self.entries = entries
    next = json.optionalText("next")
  }
}

/// One page of a text file's lines.
public struct FileLines: Sendable, Hashable {
  /// What the server could show of the file.
  public enum Content: Sendable, Hashable {
    /// Lines `first ..< first + lines.count` of a file of `total` lines.
    case text(first: Int, lines: [String], total: Int)
    /// A binary file, or one too large to show as text.
    case binary
  }

  public var path: String
  public var sequence: UInt64
  /// The file's size in bytes.
  public var size: UInt64
  public var content: Content

  public init(path: String, sequence: UInt64, size: UInt64, content: Content) {
    self.path = path
    self.sequence = sequence
    self.size = size
    self.content = content
  }

  init(json: JSONValue) throws(CairnWireError) {
    path = try json.text(at: "path")
    sequence = try json.unsigned(at: "sequence")
    size = try json.unsigned(at: "size")
    if json.isSet("text") {
      content = .text(
        first: try json.count(at: "from"),
        lines: try json.elements(at: "lines").compactMap(\.string),
        total: try json.count(at: "total"))
    } else {
      content = .binary
    }
  }
}
