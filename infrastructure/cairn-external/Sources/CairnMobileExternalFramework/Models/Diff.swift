import CairnAPIExternalFramework
import Foundation

/// One file of a revision's diff.
public struct DiffFile: Sendable, Hashable, Identifiable {
  /// What the revision does to the file.
  public enum Operation: String, Sendable, Hashable {
    /// Writes the file: adds it, or changes it when it existed at the base.
    case put
    /// Writes a symbolic link.
    case link
    case delete
  }

  public var path: String
  public var operation: Operation
  /// The file did not exist at the revision's base.
  public var isNew: Bool
  /// The change as unified-diff lines; nil for binary or large files.
  public var patch: Patch?

  public var id: String { path }

  public init(path: String, operation: Operation, isNew: Bool, patch: Patch?) {
    self.path = path
    self.operation = operation
    self.isNew = isNew
    self.patch = patch
  }

  init(json: JSONValue) throws(CairnWireError) {
    path = try json.text(at: "path")
    guard let operation = Operation(rawValue: try json.text(at: "op")) else {
      throw CairnWireError(member: "op", expected: "put, link or delete")
    }
    self.operation = operation
    isNew = json.optionalText("before") == nil
    patch = json.optionalText("patch").map(Patch.init(unified:))
  }
}

/// One page of a revision's diff.
public struct DiffPage: Sendable, Hashable {
  public var revision: UInt64
  /// The main sequence the revision was built on.
  public var base: UInt64
  /// How many files the revision touches in all.
  public var total: Int?
  public var files: [DiffFile]
  /// The offset of the next page; nil on the last page.
  public var next: Int?

  public init(revision: UInt64, base: UInt64, total: Int?, files: [DiffFile], next: Int?) {
    self.revision = revision
    self.base = base
    self.total = total
    self.files = files
    self.next = next
  }

  init(json: JSONValue) throws(CairnWireError) {
    revision = try json.unsigned(at: "revision")
    base = try json.unsigned(at: "base")
    total = json.optionalUnsigned("total").map { Int(clamping: $0) }
    var files: [DiffFile] = []
    for file in try json.elements(at: "files") {
      files.append(try DiffFile(json: file))
    }
    self.files = files
    next = json.optionalUnsigned("next").map { Int(clamping: $0) }
  }
}

/// A unified diff's hunks, read into lines with their numbers on each side.
public struct Patch: Sendable, Hashable {
  public var lines: [PatchLine]

  public init(lines: [PatchLine]) {
    self.lines = lines
  }

  /// Reads `text`, the hunks of a unified diff (`@@ -a,b +c,d @@` headers and
  /// their ` `, `+`, `-` and `\` lines). File headers (`---`, `+++`) are
  /// skipped.
  public init(unified text: String) {
    var lines: [PatchLine] = []
    var old = 0
    var new = 0
    for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = String(raw)
      if line.hasPrefix("@@") {
        (old, new) = Self.starts(of: line)
        lines.append(PatchLine(kind: .hunk, text: line))
      } else if line.hasPrefix("+++") || line.hasPrefix("---") {
        continue
      } else if line.hasPrefix("+") {
        lines.append(PatchLine(kind: .added, text: String(line.dropFirst()), newNumber: new))
        new += 1
      } else if line.hasPrefix("-") {
        lines.append(PatchLine(kind: .removed, text: String(line.dropFirst()), oldNumber: old))
        old += 1
      } else if line.hasPrefix("\\") {
        lines.append(PatchLine(kind: .note, text: line))
      } else if line.hasPrefix(" ") {
        lines.append(PatchLine(kind: .context, text: String(line.dropFirst()), oldNumber: old, newNumber: new))
        old += 1
        new += 1
      }
    }
    self.lines = lines
  }

  /// The first old and new line numbers of a `@@ -a,b +c,d @@` header.
  private static func starts(of header: String) -> (Int, Int) {
    var old = 0
    var new = 0
    for field in header.split(separator: " ") {
      let number = field.dropFirst().split(separator: ",").first.flatMap { Int($0) }
      if field.hasPrefix("-"), let number { old = number }
      if field.hasPrefix("+"), let number { new = number }
    }
    return (old, new)
  }
}

/// One line of a patch.
public struct PatchLine: Sendable, Hashable {
  /// What the line is.
  public enum Kind: Sendable, Hashable {
    /// A hunk header, `@@ -a,b +c,d @@`.
    case hunk
    case added
    case removed
    /// Unchanged, shown for context.
    case context
    /// `\ No newline at end of file` and the like.
    case note
  }

  public var kind: Kind
  /// The line's text without its leading marker.
  public var text: String
  /// Its number in the file at the base; nil for added lines.
  public var oldNumber: Int?
  /// Its number in the file as the revision leaves it; nil for removed lines.
  public var newNumber: Int?

  public init(kind: Kind, text: String, oldNumber: Int? = nil, newNumber: Int? = nil) {
    self.kind = kind
    self.text = text
    self.oldNumber = oldNumber
    self.newNumber = newNumber
  }
}
