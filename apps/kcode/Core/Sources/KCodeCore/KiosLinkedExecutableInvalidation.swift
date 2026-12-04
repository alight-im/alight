import Foundation

/// Keeps executables linked against KiOS aggregate archives honest.
///
/// The archives reach a SwiftPM link through `-Xlinker` arguments, outside
/// the package graph SwiftPM's dependency scanning can see. Rebuilding the
/// KiOS module set therefore does not by itself make SwiftPM relink an
/// otherwise up-to-date executable. The invalidation boundary is the exact
/// executable artifact: when any archive is newer, KCode removes that image
/// before invoking SwiftPM, whose ordinary link step then recreates it.
enum KiosLinkedExecutableInvalidation {
  /// Removes `products/<executableName>` when one of `linkerArchives` is
  /// newer than it. Returns whether an image was removed. Missing
  /// executables are already invalid, so they are not an error; unreadable
  /// archive metadata is thrown because the link input cannot be judged.
  ///
  /// A symbolic link is never removed: artifacts in a KCode products
  /// directory are regular files, and deleting through link-shaped paths is
  /// outside the workspace's filesystem contract.
  @discardableResult
  static func removeStaleExecutable(
    named executableName: String,
    in products: URL,
    linkerArchives: [URL],
    fileManager: FileManager = .default,
    report: (String) -> Void = { _ in }
  ) throws -> Bool {
    guard !linkerArchives.isEmpty else { return false }
    let executable = products.appending(path: executableName)
    guard fileManager.fileExists(atPath: executable.path) else { return false }

    let executableAttributes = try fileManager.attributesOfItem(atPath: executable.path)
    if executableAttributes[.type] as? FileAttributeType == .typeSymbolicLink {
      throw KCodeError.invalidArgument(
        "refusing to replace executable symbolic link `\(executable.path)`")
    }
    let executableModified = executableAttributes[.modificationDate] as? Date ?? .distantPast

    for archive in linkerArchives {
      let archiveAttributes = try fileManager.attributesOfItem(atPath: archive.path)
      let archiveModified = archiveAttributes[.modificationDate] as? Date ?? .distantPast
      guard archiveModified > executableModified else { continue }
      try fileManager.removeItem(at: executable)
      report(
        "removing stale executable \(executable.path): KiOS archive \(archive.path) is newer")
      return true
    }
    return false
  }
}
