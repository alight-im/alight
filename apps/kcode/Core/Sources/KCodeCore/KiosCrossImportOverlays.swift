import Foundation

/// The Swift cross-import overlay metadata carried by a KiOS module set.
///
/// Apple ships overlay declarations beside a framework module as
/// `<module>.swiftcrossimport/<other-module>.swiftoverlay`. SwiftPM does not
/// know that layout, so a framework compiled as an ordinary package does not
/// reproduce it in its products directory. KiOS packages keep the same data
/// under their package root in `CrossImport/`, and the framework-set build
/// stages it beside the copied `.swiftmodule` directories where the compiler's
/// cross-import loader looks for it.
enum KiosCrossImportOverlays {
  /// The package-relative directory holding cross-import declaration trees.
  static let sourceDirectoryName = "CrossImport"

  /// The suffix Swift gives a cross-import declaration directory.
  static let declarationSuffix = ".swiftcrossimport"

  /// Replaces the cross-import declarations in `moduleDirectory` with those
  /// declared by `packages`. Stale declarations are removed because an overlay
  /// that no longer exists in the source framework must stop being imported.
  static func install(packages: [URL], into moduleDirectory: URL) throws {
    let fileManager = FileManager.default
    if fileManager.fileExists(atPath: moduleDirectory.path) {
      for entry in try fileManager.contentsOfDirectory(atPath: moduleDirectory.path)
      where entry.hasSuffix(declarationSuffix) {
        try removeIfNotSymbolicLink(moduleDirectory.appending(path: entry, directoryHint: .isDirectory))
      }
    }

    var providers: [String: URL] = [:]
    for package in packages {
      let sourceRoot = package.appending(path: sourceDirectoryName, directoryHint: .isDirectory)
      guard fileManager.fileExists(atPath: sourceRoot.path) else { continue }
      for entry in try fileManager.contentsOfDirectory(atPath: sourceRoot.path).sorted()
      where entry.hasSuffix(declarationSuffix) {
        let source = sourceRoot.appending(path: entry, directoryHint: .isDirectory)
        if let existing = providers[entry] {
          throw KCodeError.invalidArgument(
            "both \(existing.path) and \(source.path) provide cross-import declarations for \(entry)"
          )
        }
        providers[entry] = source
      }
    }
    guard !providers.isEmpty else { return }

    try fileManager.createDirectory(at: moduleDirectory, withIntermediateDirectories: true)
    for entry in providers.keys.sorted() {
      guard let source = providers[entry] else { continue }
      try validateCopyableTree(at: source)
      let destination = moduleDirectory.appending(path: entry, directoryHint: .isDirectory)
      try fileManager.copyItem(at: source, to: destination)
    }
  }

  /// Removes an existing stale destination after proving it is not a symbolic
  /// link. The module directory is generated state, but deleting through a
  /// link would still leave this controlled tree and alter a caller-chosen one.
  private static func removeIfNotSymbolicLink(_ url: URL) throws {
    let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey])
    guard values.isSymbolicLink != true else {
      throw KCodeError.invalidArgument("refusing to replace the symbolic link at \(url.path)")
    }
    try FileManager.default.removeItem(at: url)
  }

  /// Proves every member of a declaration tree is real file content rather
  /// than a symbolic link, so the staged SDK is self-contained.
  private static func validateCopyableTree(at root: URL) throws {
    let fileManager = FileManager.default
    var isDirectory = ObjCBool(false)
    guard fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
      throw KCodeError.invalidArgument("cross-import declaration \(root.path) is not a directory")
    }
    guard let enumerator = fileManager.enumerator(
      at: root, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [])
    else { return }
    if let values = try? root.resourceValues(forKeys: [.isSymbolicLinkKey]), values.isSymbolicLink == true {
      throw KCodeError.unsupportedOption("cross-import declaration \(root.path) is a symbolic link")
    }
    for case let url as URL in enumerator {
      let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey])
      if values.isSymbolicLink == true {
        throw KCodeError.unsupportedOption("cross-import declaration member \(url.path) is a symbolic link")
      }
    }
  }
}
