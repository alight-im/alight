import Foundation

/// Crash-ordered installation, removal and creation of the small files and
/// directories whose presence controls recovery.
///
/// A metadata file is written complete under its sibling `.next` name and
/// synchronized before one rename publishes it. The directory holding the
/// rename is synchronized afterwards; without that second synchronization a
/// crash can keep the file's bytes but lose the name recovery looks for.
/// Removal and directory creation synchronize the directory owning the name
/// for the same reason.
internal enum DurableFile {
  /// Writes and synchronizes a complete replacement before publishing it at
  /// `destination` with one rename.
  static func store(_ data: Data, at destination: URL) throws {
    let directory = destination.deletingLastPathComponent()
    let next = directory.appendingPathComponent(destination.lastPathComponent + ".next", isDirectory: false)
    let manager = FileManager.default
    do {
      if manager.fileExists(atPath: next.path) { try manager.removeItem(at: next) }
      guard manager.createFile(atPath: next.path, contents: data) else {
        throw KwiftDBError.io("could not create \(next.path)")
      }
      let file = try FileHandle(forUpdating: next)
      do {
        try file.synchronize()
        try file.close()
      } catch {
        try? file.close()
        throw error
      }
      try AtomicFileMove.move(source: next, to: destination)
      try synchronizeDirectory(directory)
    } catch let error as KwiftDBError {
      throw error
    } catch {
      throw KwiftDBError.io("could not store \(destination.path): \(error)")
    }
  }

  /// Removes `url` and synchronizes the directory that owned its name, so a
  /// crash cannot make recovery metadata already cleared by a completed
  /// operation reappear.
  static func remove(_ url: URL) throws {
    let manager = FileManager.default
    guard manager.fileExists(atPath: url.path) else { return }
    do { try manager.removeItem(at: url) }
    catch { throw KwiftDBError.io("could not remove \(url.path): \(error)") }
    try synchronizeDirectory(url.deletingLastPathComponent())
  }

  /// Creates a directory and synchronizes every parent directory whose entry
  /// may be new. Creating nested directories without this ordering can lose
  /// the whole chain across a crash even when a file inside it was synced.
  static func createDirectory(_ url: URL) throws {
    let manager = FileManager.default
    var isDirectory: ObjCBool = false
    if manager.fileExists(atPath: url.path, isDirectory: &isDirectory) {
      guard isDirectory.boolValue else {
        throw KwiftDBError.io("directory path is not a directory: \(url.path)")
      }
      return
    }

    var missing: [URL] = []
    var probe = url
    while !manager.fileExists(atPath: probe.path) {
      missing.append(probe)
      let parent = probe.deletingLastPathComponent()
      guard parent.path != probe.path else { break }
      probe = parent
    }

    do { try manager.createDirectory(at: url, withIntermediateDirectories: true) }
    catch { throw KwiftDBError.io("could not create \(url.path): \(error)") }

    // `probe` is the nearest ancestor that existed before creation. Its new
    // child must survive before grandchildren can rely on their own parent
    // entries, so synchronization walks towards the created leaf.
    try synchronizeDirectory(probe)
    for directory in missing.reversed().dropLast() {
      try synchronizeDirectory(directory)
    }
  }
}
