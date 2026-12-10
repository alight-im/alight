import Foundation

extension KiosTree {
  /// Framework directories present in the tree without a readable, non-placeholder
  /// package manifest. A plain-folder Cairn workspace can materialize the
  /// tree's directory entries before its package contents are fetched; those
  /// directories are not buildable packages, and treating the tree as only
  /// its hydrated subset would silently produce an incomplete SDK.
  public func incompletePackageDirectories(including: Set<String>? = nil) throws -> [URL] {
    let entries = try FileManager.default.contentsOfDirectory(atPath: url.path)
    var incomplete: [URL] = []
    for entry in entries where entry.hasPrefix("K") && !entry.hasPrefix(".") {
      // A narrow framework-set build is responsible only for its requested roots. In a plain-folder
      // Cairn workspace even reading another directory's placeholder manifest can materialize it, so
      // filter by name before any file content is touched.
      if let including, !including.contains(entry) { continue }
      let package = url.appending(path: entry, directoryHint: .isDirectory)
      var isDirectory = ObjCBool(false)
      guard FileManager.default.fileExists(atPath: package.path, isDirectory: &isDirectory),
            isDirectory.boolValue
      else { continue }
      let manifest = package.appending(path: "Package.swift")
      guard FileManager.default.fileExists(atPath: manifest.path),
            FileManager.default.isReadableFile(atPath: manifest.path)
      else {
        incomplete.append(package)
        continue
      }
      let manifestContents = try Data(contentsOf: manifest)
      if manifestContents.isEmpty || manifestContents.allSatisfy({ $0 == 0 }) {
        incomplete.append(package)
      }
    }
    return incomplete.sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  /// Throws when a framework-set build would use or silently omit framework
  /// directories that are present but not hydrated. Explicitly excluded
  /// directories do not block a full build; a narrow build is responsible only
  /// for its requested roots, so unrelated unhydrated frameworks can stay
  /// unfetched during bring-up.
  public func requireCompletePackagesForBuild(excluding: Set<String>, including: Set<String>?) throws {
    let incomplete = try incompletePackageDirectories(including: including)
      .filter { package in
        let name = package.lastPathComponent
        guard !excluding.contains(name) else { return false }
        guard let including else { return true }
        return including.contains(name)
      }
    guard !incomplete.isEmpty else { return }
    let names = incomplete.map(\.lastPathComponent)
    let shown = names.prefix(8).joined(separator: ", ")
    let remainder = names.count > 8 ? ", …" : ""
    let noun = names.count == 1 ? "package directory" : "package directories"
    let verb = names.count == 1 ? "has" : "have"
    throw KCodeError.invalidArgument(
      "the KiOS tree is only partly present: \(shown)\(remainder) "
        + "(\(names.count) \(noun)) \(verb) no readable non-placeholder Package.swift; "
        + "fetch those package folders before the framework-set build, exclude them from "
        + "a full build, or use --only for packages that are present"
    )
  }
}
