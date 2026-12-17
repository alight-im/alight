import CairnAPIExternalFramework
import Foundation
import Kten

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// A write-ahead undo log for the files changed by a sync. The workspace
/// record's base is the commit marker. If it still names the source base
/// after an interruption, replay the log in reverse before retrying.
struct SyncJournal: Sendable {
  private struct Source: Codable {
    var base: UInt64
  }

  private struct Record: Codable {
    enum Before: String, Codable {
      case absent, file, emptyDirectory, treeMarker
    }

    var path: String
    var before: Before
    var placeholder: String?
  }

  private let store: LocalStore
  private let root: URL
  private let directory: URL
  private var entryCount = 0
  var filledDirectories: Set<String> = []

  private static func location(_ state: WorkspaceState, store: LocalStore) -> URL {
    store.workspacesDirectory.appendingPathComponent("\(state.id).sync", isDirectory: true)
  }

  private var marker: URL {
    directory.appendingPathComponent("source.kten")
  }

  private static func checkedPath(_ path: String, in root: URL) throws -> URL {
    let components = path.split(separator: "/", omittingEmptySubsequences: false)
    guard !components.isEmpty, components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
      !linkOnTheWay(root, path)
    else {
      throw ClientError("cannot update workspace path \(path) during sync or recovery")
    }
    return diskPath(root, path)
  }

  init(state: WorkspaceState, store: LocalStore) throws {
    self.store = store
    root = state.filesRootURL
    directory = Self.location(state, store: store)
    try store.save(Source(base: state.base), to: marker)
  }

  static func requiresRecovery(for state: WorkspaceState, store: LocalStore) -> Bool {
    let marker = location(state, store: store).appendingPathComponent("source.kten")
    return store.load(Source.self, from: marker)?.base == state.base
  }

  /// Recovers a partial sync, or removes a completed sync's leftover log.
  static func recover(state: WorkspaceState, store: LocalStore) throws {
    let directory = location(state, store: store)
    let manager = FileManager.default
    guard try FileStat.lookup(directory) != nil else { return }
    let entries = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    let records = entries.compactMap { url -> (Int, URL)? in
      guard url.pathExtension == "kten", let index = Int(url.deletingPathExtension().lastPathComponent)
      else { return nil }
      return (index, url)
    }
    if !records.isEmpty {
      let marker = directory.appendingPathComponent("source.kten")
      let source = try KtenDecoder().decode(Source.self, from: Data(contentsOf: marker))
      for (_, url) in records.sorted(by: { $0.0 > $1.0 }) {
        if state.base == source.base {
          let record = try KtenDecoder().decode(Record.self, from: Data(contentsOf: url))
          let full = try checkedPath(record.path, in: state.filesRootURL)
          let backup = url.deletingPathExtension().appendingPathExtension("backup")
          switch record.before {
          case .treeMarker:
            guard let previous = record.placeholder, try FileStat.lookup(full)?.isDirectory == true else {
              throw ClientError("cannot restore tree marker at \(record.path)")
            }
            try setXattr(full, BackingAttributes.unfilled, Data(previous.utf8))
          case .emptyDirectory:
            if try FileStat.lookup(full) == nil {
              try manager.copyItem(at: backup, to: full)
            }
          case .file, .absent:
            if let current = try FileStat.lookup(full) {
              if current.isDirectory {
                // A folder the sync created may have been filled since, by
                // the projection or a later sync: placeholders hold nothing
                // of anyone's and go with it. Only real files stop the
                // rollback (a folder filled with placeholders after an
                // interrupted sync left a workspace unrecoverable,
                // 2026-12-14).
                guard try Self.removeTreeOfPlaceholders(full) else {
                  throw ClientError(
                    "cannot roll back the folder \(record.path) the interrupted sync created: it now holds files that are not placeholders")
                }
              } else {
                try manager.removeItem(at: full)
              }
            }
            if record.before == .file {
              if let placeholder = record.placeholder {
                // A placeholder comes back as one (sparse, marked), never as
                // a copy whose zeros would read as contents.
                let backed = try FileStat.lookup(backup)
                try writeSparsePlaceholder(
                  full, blob: placeholder, size: backed?.size ?? 0,
                  executable: backed?.isExecutable ?? false)
              } else {
                try manager.copyItem(at: backup, to: full)
              }
            }
          }
        }
        // A recovery can itself stop. Remove each record only after its
        // rollback, and keep the source marker until all records are gone.
        try manager.removeItem(at: url)
      }
    }
    try manager.removeItem(at: directory)
  }

  /// Removes `directory` if everything in it is a placeholder or a folder
  /// of them, and answers whether it is gone. Real files and whatever holds
  /// them stay.
  static func removeTreeOfPlaceholders(_ directory: URL) throws -> Bool {
    var empty = true
    for name in listDirectory(directory) ?? [] {
      let child = directory.appendingPathComponent(name)
      guard let metadata = try FileStat.lookup(child) else { continue }
      if metadata.isDirectory {
        if try !removeTreeOfPlaceholders(child) { empty = false }
      } else if metadata.isFile && isPlaceholder(child, metadata) {
        if unlink(child.path(percentEncoded: false)) != 0 && errno != ENOENT {
          throw posixFailure("remove placeholder", path: child)
        }
      } else {
        empty = false
      }
    }
    guard empty else { return false }
    if rmdir(directory.path(percentEncoded: false)) != 0 && errno != ENOENT {
      throw posixFailure("remove sync-created directory", path: directory)
    }
    return true
  }

  /// Records a regular file, symbolic link, or absent path immediately
  /// before changing it. The backup preserves file modes and placeholder
  /// metadata along with local bytes.
  mutating func recordFile(_ path: String) throws {
    let file = try Self.checkedPath(path, in: root)
    guard let metadata = try FileStat.lookup(file) else {
      try record(path, before: .absent)
      return
    }
    guard metadata.isFile || metadata.isSymbolicLink else {
      throw ClientError("cannot replace \(path) during sync: expected a file or link")
    }
    try record(path, before: .file, copy: file, placeholder: metadata.isFile ? placeholderBlob(file) : nil)
  }

  mutating func recordDirectoryRemoval(_ path: String) throws {
    try record(path, before: .emptyDirectory, copy: Self.checkedPath(path, in: root))
  }

  /// A lazy directory changes tree identity without reading any descendants.
  mutating func advanceTree(_ path: String, from previous: String, to incoming: String) throws {
    let full = try Self.checkedPath(path, in: root)
    guard try FileStat.lookup(full)?.isDirectory == true,
      getXattr(full, BackingAttributes.unfilled) == Data(previous.utf8),
      listDirectory(full)?.isEmpty == true
    else { throw ClientError("workspace folder changed during sync at \(path)") }
    try record(path, before: .treeMarker, placeholder: previous)
    try setXattr(full, BackingAttributes.unfilled, Data(incoming.utf8))
  }

  /// Creates only missing ancestors. Projection placeholders already on
  /// disk can still fill later from the committed base.
  mutating func createDirectory(_ path: String) throws {
    guard !path.isEmpty else { return }
    let full = try Self.checkedPath(path, in: root)
    if let metadata = try FileStat.lookup(full) {
      guard metadata.isDirectory else {
        throw ClientError("cannot create \(path) during sync: a file or link occupies it")
      }
      return
    }
    try createDirectory(parent(path))
    try record(path, before: .absent)
    try FileManager.default.createDirectory(at: full, withIntermediateDirectories: false)
  }

  private mutating func record(
    _ path: String, before: Record.Before, copy: URL? = nil, placeholder: String? = nil
  ) throws {
    let stem = directory.appendingPathComponent(String(entryCount))
    if let copy {
      let backup = stem.appendingPathExtension("backup")
      if try FileStat.lookup(copy)?.isFile == true {
        try cloneBlob(copy, to: backup)
      } else {
        try FileManager.default.copyItem(at: copy, to: backup)
      }
    }
    try store.save(
      Record(path: path, before: before, placeholder: placeholder), to: stem.appendingPathExtension("kten"))
    entryCount += 1
  }
}
