//! The human-readable `cairn status` answer.
//!
//! Rendering lives in the client library so the daemon can answer the common
//! text form directly. Moving 100k changes as one byte stream avoids building
//! and parsing a JSON object per path on both sides of the control socket.

import CairnAPIExternalFramework
import Foundation

/// Text rendering for `Workspace.Status`, byte-for-byte the lines the CLI's
/// per-field `print` calls produced.
public enum StatusText {
  /// `M`, `A` or `D` for a change, as `git status --short` uses them.
  public static func changeMark(_ change: Change) -> String {
    switch change {
    case .modified: return "M"
    case .added: return "A"
    case .deleted: return "D"
    }
  }

  /// `text` padded with spaces to `width` characters.
  static func padded(_ text: String, _ width: Int) -> String {
    text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
  }

  /// Render the whole human-readable status, including its final newline.
  public static func render(_ status: Status) -> String {
    var lines: [String] = []
    let mainNote: String
    switch status.main {
    case .some(let main) where main > status.base:
      mainNote = " (main is \(main): `cairn sync`)"
    case .some(let main) where main < status.base:
      // Only a server whose history lost sequences answers this.
      mainNote = " (the server's main is \(main), behind this workspace's base)"
    default:
      mainNote = ""
    }
    lines.append(
      "\(status.repo) at sequence \(status.base)"
        + mainNote
        + (status.mounted == true ? ", FSKit mounted" : "")
        + (status.changeset.map { ", changeset request #\($0)" } ?? "")
        + (status.parent.map { " on #\($0)" } ?? ""))
    for warning in status.warnings {
      lines.append("WARNING: \(warning)")
    }
    if let task = status.task {
      lines.append("resolving task \(task)")
    }
    if status.downloading > 0 {
      lines.append("downloading \(status.downloading) file(s)")
    }
    if !status.conflicts.isEmpty {
      lines.append("Unmerged paths:")
      lines.append("  (edit each file: remove the conflict markers, or settle path~ours/path~theirs; then `cairn push`)")
      lines.append("  (`cairn checkout --ours|--theirs <path>` takes one side; `cairn merge --abort` undoes the merge)")
      for conflict in status.conflicts {
        let moved = conflict.movedTo.map { "; moved to \($0.joined(separator: ", "))" } ?? ""
        let remains = conflict.remains.map { ": \($0)" } ?? ""
        lines.append(
          "  \(conflict.code) \(Self.padded(conflict.label + ":", 17)) \(conflict.path)  (\(remains.dropFirst(2))\(moved))")
      }
    }
    let conflicted = Set(status.conflicts.map(\.path))
    let changes = status.changes.filter { !conflicted.contains($0.path) }
    if changes.isEmpty && status.conflicts.isEmpty {
      lines.append("no local changes")
    }
    for change in changes {
      lines.append("  \(changeMark(change)) \(change.path)")
    }
    for ignored in status.ignored {
      lines.append("  ? \(ignored) (outside this workspace's path, not pushed)")
    }
    return lines.joined(separator: "\n") + "\n"
  }
}
