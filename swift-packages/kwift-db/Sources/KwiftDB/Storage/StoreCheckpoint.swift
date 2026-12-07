import Foundation

/// Checkpoints: consistent copies of a database's files, and putting one back.
///
/// A checkpoint is a directory holding a `MANIFEST`, every sorted table it
/// names, and the logs from its first live log on, so it is itself a database
/// directory: opening it shows the database exactly as it was when the
/// checkpoint was taken. Sorted tables never change once written, so they are
/// hard-linked, which costs no space until compaction retires the original;
/// where the file system cannot link, they are copied. Logs keep growing, so
/// they are copied and synchronized.
extension Store {
  /// The marker a restore writes into the database directory before it
  /// touches any file and removes once the checkpoint is fully in place. While
  /// it exists the directory does not open (``init(directory:)`` refuses), so
  /// a half-restored database is never mistaken for a whole one.
  static let restoreMarkerName = "RESTORE-IN-PROGRESS"

  /// Writes a consistent copy of the database's files into `destination`.
  ///
  /// The copy is taken on the store's actor, so no write lands halfway through
  /// it. It is built in a sibling `.partial` directory and renamed into place
  /// only when complete and synchronized: `destination` either holds a whole
  /// checkpoint or does not exist.
  ///
  /// - Parameter destination: A directory that must not exist yet, on the same
  ///   file system as the database so tables can be linked rather than copied.
  /// - Throws: `KwiftDBError.io` when `destination` exists or a file cannot be
  ///   linked, copied, or synchronized.
  public func checkpoint(into destination: URL) throws {
    try ensureOpen()
    try ensureNotRewriting()
    let manager = FileManager.default
    guard !manager.fileExists(atPath: destination.path) else {
      throw KwiftDBError.io("checkpoint destination already exists: \(destination.path)")
    }
    let partial = destination.deletingLastPathComponent()
      .appending(path: destination.lastPathComponent + ".partial", directoryHint: .isDirectory)
    try Self.removeItemIfPresent(partial)
    try Self.createDirectory(partial)

    // The logs every unflushed write is in: frozen memory tables' first, then
    // the live memory table's, oldest first.
    let logs = frozen.flatMap(\.logs) + memoryLogs
    var copied = manifest
    copied.log = logs.first ?? manifest.log
    for table in manifest.tables {
      try Self.linkOrCopy(Self.tableURL(directory, number: table.number), to: Self.tableURL(partial, number: table.number))
    }
    for number in logs {
      try Self.copySynchronized(Self.logURL(directory, number: number), to: Self.logURL(partial, number: number))
    }
    try ManifestFile.store(copied, in: partial)
    try Self.moveItem(partial, to: destination)
    try synchronizeDirectory(destination.deletingLastPathComponent())
  }

  /// Writes a checkpoint of the database in `directory`, which no store may
  /// have open: the same files ``checkpoint(into:)`` copies, read from the
  /// manifest on disk. Works when a table cannot be opened, because no table
  /// is opened.
  ///
  /// - Throws: `KwiftDBError.io` when the directory is open elsewhere,
  ///   `destination` exists, or a file cannot be linked or copied.
  public static func checkpoint(closedDirectory directory: URL, into destination: URL) throws {
    let lock = try StoreDirectoryLock(directory: directory)
    do {
      let manager = FileManager.default
      guard !manager.fileExists(atPath: destination.path) else {
        throw KwiftDBError.io("checkpoint destination already exists: \(destination.path)")
      }
      let manifest = try ManifestFile.load(from: directory)
      let partial = destination.deletingLastPathComponent()
        .appending(path: destination.lastPathComponent + ".partial", directoryHint: .isDirectory)
      try removeItemIfPresent(partial)
      try createDirectory(partial)
      for table in manifest.tables {
        try linkOrCopy(tableURL(directory, number: table.number), to: tableURL(partial, number: table.number))
      }
      for number in try liveLogs(in: directory, from: manifest.log) {
        try copySynchronized(logURL(directory, number: number), to: logURL(partial, number: number))
      }
      try ManifestFile.store(manifest, in: partial)
      try moveItem(partial, to: destination)
      try synchronizeDirectory(destination.deletingLastPathComponent())
    } catch let checkpointError {
      do { try lock.close() } catch let closeError {
        throw KwiftDBError.io("\(checkpointError); and releasing the lock on \(directory.path) failed: \(closeError)")
      }
      throw checkpointError
    }
    try lock.close()
  }

  /// Writes the files needed to update one closed checkpoint from another.
  ///
  /// The result is a transfer package, not an independently openable
  /// database. It contains the base manifest, the new manifest, all live
  /// logs, and sorted tables that cannot be shared with the base. Both checkpoints
  /// must descend from the same database, whose table numbers are never
  /// reused. Use ``reconstructCheckpoint(base:delta:into:)`` to apply it.
  ///
  /// - Throws: `KwiftDBError.io` if a directory is open or a file operation fails.
  public static func checkpointDelta(base: URL, newer: URL, into destination: URL) throws {
    guard base.resolvingSymlinksInPath() != newer.resolvingSymlinksInPath() else {
      throw KwiftDBError.io("base and newer checkpoint must be different directories")
    }
    try withDirectoryLock(base) {
      try withDirectoryLock(newer) {
        let files = FileManager.default
        guard !files.fileExists(atPath: destination.path) else {
          throw KwiftDBError.io("checkpoint delta destination already exists: \(destination.path)")
        }
        let old = try ManifestFile.load(from: base)
        let current = try ManifestFile.load(from: newer)
        let oldTables = try checkpointTablesByNumber(old)
        let partial = destination.deletingLastPathComponent()
          .appending(path: destination.lastPathComponent + ".partial", directoryHint: .isDirectory)
        try removeItemIfPresent(partial)
        try createDirectory(partial)
        var transferredTables: [String] = []
        for table in current.tables {
          let previous = tableURL(base, number: table.number)
          let updated = tableURL(newer, number: table.number)
          if oldTables[table.number] == table, try sameCheckpointFile(previous, updated) { continue }
          try linkOrCopy(updated, to: tableURL(partial, number: table.number))
          transferredTables.append("\(table.number)")
        }
        let logs = try liveLogs(in: newer, from: current.log)
        guard logs.first == current.log else {
          throw KwiftDBError.corruptStorage("newer checkpoint is missing its first live log")
        }
        for number in logs {
          try copySynchronized(logURL(newer, number: number), to: logURL(partial, number: number))
        }
        try copySynchronized(base.appending(path: ManifestFile.name), to: partial.appending(path: "BASE-MANIFEST"))
        try DurableFile.store(Data((transferredTables.joined(separator: "\n") + "\n").utf8),
                              at: partial.appending(path: "DELTA-TABLES"))
        try ManifestFile.store(current, in: partial)
        try moveItem(partial, to: destination)
        try synchronizeDirectory(destination.deletingLastPathComponent())
      }
    }
  }

  /// Reconstructs a complete checkpoint from its base and transfer package.
  ///
  /// The base manifest must match the one recorded in the package exactly.
  /// The destination is published only after all tables and logs are
  /// synchronized and the new manifest has been written last.
  ///
  /// - Throws: `KwiftDBError.corruptStorage` for a mismatched or incomplete
  ///   package, or `KwiftDBError.io` for a lock or file operation failure.
  public static func reconstructCheckpoint(base: URL, delta: URL, into destination: URL) throws {
    try withDirectoryLock(base) {
      let files = FileManager.default
      guard !files.fileExists(atPath: destination.path) else {
        throw KwiftDBError.io("checkpoint destination already exists: \(destination.path)")
      }
      let expectedBase = try Data(contentsOf: delta.appending(path: "BASE-MANIFEST"))
      guard try Data(contentsOf: base.appending(path: ManifestFile.name)) == expectedBase else {
        throw KwiftDBError.corruptStorage("checkpoint delta does not match its base")
      }
      let old = try ManifestFile.load(from: base)
      let current = try ManifestFile.load(from: delta)
      let oldTables = try checkpointTablesByNumber(old)
      let currentTables = try checkpointTablesByNumber(current)
      let transferredNames = try String(contentsOf: delta.appending(path: "DELTA-TABLES"), encoding: .utf8)
        .split(whereSeparator: \.isNewline).map(String.init)
      let transferred = Set(transferredNames)
      guard transferred.count == transferredNames.count else {
        throw KwiftDBError.corruptStorage("checkpoint delta repeats a table")
      }
      for name in transferred {
        guard !name.isEmpty, name.utf8.allSatisfy({ (48...57).contains($0) }) else {
          throw KwiftDBError.corruptStorage("checkpoint delta names an invalid table")
        }
        let number = try DatabaseUInt(name)
        guard currentTables[number] != nil,
              name == "\(number)" else {
          throw KwiftDBError.corruptStorage("checkpoint delta names an invalid table")
        }
      }
      let logs = try liveLogs(in: delta, from: current.log)
      guard logs.first == current.log else {
        throw KwiftDBError.corruptStorage("checkpoint delta is missing its first live log")
      }
      let partial = destination.deletingLastPathComponent()
        .appending(path: destination.lastPathComponent + ".partial", directoryHint: .isDirectory)
      try removeItemIfPresent(partial)
      try createDirectory(partial)
      for table in current.tables {
        let deltaTable = tableURL(delta, number: table.number)
        let source: URL
        if transferred.contains("\(table.number)") {
          guard files.fileExists(atPath: deltaTable.path) else {
            throw KwiftDBError.corruptStorage("checkpoint delta is missing table \(table.number)")
          }
          source = delta
        } else if oldTables[table.number] == table {
          source = base
        } else {
          throw KwiftDBError.corruptStorage("checkpoint delta is missing table \(table.number)")
        }
        try linkOrCopy(tableURL(source, number: table.number), to: tableURL(partial, number: table.number))
      }
      for number in logs {
        try copySynchronized(logURL(delta, number: number), to: logURL(partial, number: number))
      }
      try ManifestFile.store(current, in: partial)
      try moveItem(partial, to: destination)
      try synchronizeDirectory(destination.deletingLastPathComponent())
    }
  }

  private static func checkpointTablesByNumber(_ manifest: Manifest) throws -> [DatabaseUInt: TableRecord] {
    var tables: [DatabaseUInt: TableRecord] = [:]
    for table in manifest.tables {
      guard tables.updateValue(table, forKey: table.number) == nil else {
        throw KwiftDBError.corruptStorage("checkpoint manifest repeats table \(table.number)")
      }
    }
    return tables
  }

  private static func sameCheckpointFile(_ first: URL, _ second: URL) throws -> Bool {
    let files = FileManager.default
    let left = try files.attributesOfItem(atPath: first.path)
    let right = try files.attributesOfItem(atPath: second.path)
    guard let leftDevice = left[.systemNumber] as? NSNumber,
          let rightDevice = right[.systemNumber] as? NSNumber,
          let leftInode = left[.systemFileNumber] as? NSNumber,
          let rightInode = right[.systemFileNumber] as? NSNumber else { return false }
    return leftDevice == rightDevice && leftInode == rightInode
  }

  /// Replaces the database in `directory` with the checkpoint at `checkpoint`.
  ///
  /// Every store file in `directory` (`MANIFEST` and the numbered logs and
  /// tables) moves into `displaced`, then the checkpoint's files are linked or
  /// copied in, `MANIFEST` last. Files in `directory` that are not the store's
  /// are left alone. The restore marker brackets the whole operation; a
  /// restore interrupted at any point is finished by running it again, which
  /// ``unfinishedRestore(in:)`` reports is needed.
  ///
  /// - Parameters:
  ///   - checkpoint: A directory ``checkpoint(into:)`` wrote. It is not changed.
  ///   - directory: The database directory. No store may have it open.
  ///   - displaced: Where the directory's current store files go; created when
  ///     missing. Use a fresh directory for each restore. Reusing one is still
  ///     safe: a file already displaced by an interrupted attempt is kept, and
  ///     the later file moves beside it under a unique suffix.
  /// - Throws: `KwiftDBError.corruptStorage` when the checkpoint is incomplete,
  ///   `KwiftDBError.io` when the directory is open or a file operation fails.
  public static func restoreCheckpoint(_ checkpoint: URL, into directory: URL, displacingInto displaced: URL) throws {
    let lock = try StoreDirectoryLock(directory: directory)
    do {
      try restore(checkpoint, into: directory, displacingInto: displaced)
    } catch let restoreError {
      do { try lock.close() } catch let closeError {
        throw KwiftDBError.io("\(restoreError); and releasing the lock on \(directory.path) failed: \(closeError)")
      }
      throw restoreError
    }
    try lock.close()
  }

  /// The checkpoint an interrupted restore into `directory` was putting back,
  /// or nil when no restore is unfinished there.
  ///
  /// - Throws: `KwiftDBError.io` when the marker exists but cannot be read.
  public static func unfinishedRestore(in directory: URL) throws -> URL? {
    let marker = directory.appending(path: restoreMarkerName, directoryHint: .notDirectory)
    guard FileManager.default.fileExists(atPath: marker.path) else { return nil }
    do {
      let path = try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
      return URL(filePath: path, directoryHint: .isDirectory)
    } catch {
      throw KwiftDBError.io("could not read the restore marker \(marker.path): \(error)")
    }
  }

  private static func restore(_ checkpoint: URL, into directory: URL, displacingInto displaced: URL) throws {
    let copied = try ManifestFile.load(from: checkpoint)
    let logs = try liveLogs(in: checkpoint, from: copied.log)
    guard logs.first == copied.log else {
      throw KwiftDBError.corruptStorage("checkpoint \(checkpoint.path) is missing its log \(copied.log)")
    }
    let manager = FileManager.default
    for table in copied.tables where !manager.fileExists(atPath: tableURL(checkpoint, number: table.number).path) {
      throw KwiftDBError.corruptStorage("checkpoint \(checkpoint.path) is missing table \(table.number)")
    }

    let marker = directory.appending(path: restoreMarkerName, directoryHint: .notDirectory)
    try DurableFile.store(Data(checkpoint.path.utf8), at: marker)

    try createDirectory(displaced)
    let children: [URL]
    do { children = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) }
    catch { throw KwiftDBError.io("could not list \(directory.path): \(error)") }
    for child in children where isStoreFile(child.lastPathComponent) {
      try moveItem(child, to: unoccupiedDestination(in: displaced, named: child.lastPathComponent))
    }
    try synchronizeDirectory(displaced)

    for table in copied.tables {
      try linkOrCopy(tableURL(checkpoint, number: table.number), to: tableURL(directory, number: table.number))
    }
    for number in logs {
      try copySynchronized(logURL(checkpoint, number: number), to: logURL(directory, number: number))
    }
    try ManifestFile.store(copied, in: directory)
    try DurableFile.remove(marker)
  }

  /// Whether `name` is one of the store's own files: the manifest, its
  /// replacement in progress, or a numbered log or sorted table.
  private static func isStoreFile(_ name: String) -> Bool {
    if name == ManifestFile.name || name == ManifestFile.next { return true }
    let parts = name.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 2, parts[1] == "log" || parts[1] == "table" else { return false }
    return !parts[0].isEmpty && parts[0].allSatisfy(\.isASCII) && parts[0].allSatisfy(\.isNumber)
  }

  /// The first unused URL for `name` in `directory`. A rerun of an interrupted
  /// restore can meet the original file already displaced under the same store
  /// name while the database directory holds a partial copy of the checkpoint's
  /// file; both are evidence, so the later one moves beside the first rather
  /// than replacing it or refusing the recovery.
  private static func unoccupiedDestination(in directory: URL, named name: String) -> URL {
    let manager = FileManager.default
    let first = directory.appending(path: name, directoryHint: .notDirectory)
    guard manager.fileExists(atPath: first.path) else { return first }
    var suffix = 1
    while true {
      let candidate = directory.appending(path: "\(name).displaced-\(suffix)", directoryHint: .notDirectory)
      if !manager.fileExists(atPath: candidate.path) { return candidate }
      suffix += 1
    }
  }

  private static func linkOrCopy(_ source: URL, to destination: URL) throws {
    do {
      try FileManager.default.linkItem(at: source, to: destination)
    } catch {
      // Not every file system links (or the checkpoint is on another one).
      try copySynchronized(source, to: destination)
    }
  }

  private static func copySynchronized(_ source: URL, to destination: URL) throws {
    do {
      try FileManager.default.copyItem(at: source, to: destination)
      let handle = try FileHandle(forUpdating: destination)
      try handle.synchronize()
      try handle.close()
    } catch {
      throw KwiftDBError.io("could not copy \(source.path) to \(destination.path): \(error)")
    }
  }

  private static func moveItem(_ source: URL, to destination: URL) throws {
    do { try FileManager.default.moveItem(at: source, to: destination) }
    catch { throw KwiftDBError.io("could not move \(source.path) to \(destination.path): \(error)") }
  }

  private static func createDirectory(_ url: URL) throws {
    try DurableFile.createDirectory(url)
  }

  private static func removeItemIfPresent(_ url: URL) throws {
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    do { try FileManager.default.removeItem(at: url) }
    catch { throw KwiftDBError.io("could not remove \(url.path): \(error)") }
  }
}
