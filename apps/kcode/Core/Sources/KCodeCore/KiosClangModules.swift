import Foundation

/// A Clang module carried inside a KiOS module directory: its public
/// headers and the module map that makes them importable.
struct KiosClangModule: Sendable, Equatable {
  /// The Clang module and target name, such as `CKhronosVulkan`.
  var name: String
  /// The directory holding the module's public headers.
  var includeDirectory: URL
  /// The module map Clang reads.
  var moduleMap: URL
}

/// The Clang-module half of a KiOS SDK.
///
/// A `.swiftmodule` copied into an SDK can still refer to the Clang module
/// of a C target it depends on, while nothing in a directory of copied
/// `.swiftmodule`s alone tells a later compile where that module's map or
/// headers are. `kcode kios build` therefore copies every
/// `Sources/<target>/include` tree — or the equivalent non-conventional
/// `Sources/<target>/Underlying` interface tree of a Swift target — that has
/// a `module.modulemap` into `<modules>/ClangModules/<target>/include`, and
/// every compile using that module directory passes those maps to Clang.
enum KiosClangModules {
  /// The child of a KiOS module directory that carries Clang modules.
  static let directoryName = "ClangModules"

  /// Replaces the Clang modules in `moduleDirectory` with the target interface
  /// trees declared by `packages`. A target joins the set when its conventional
  /// `include` directory or its non-conventional `Underlying` directory holds a
  /// `module.modulemap`; the whole tree is copied so umbrella headers and their
  /// relative includes keep resolving. Removing the old set first keeps a
  /// removed or renamed target from being visible forever.
  static func install(packages: [URL], into moduleDirectory: URL) throws {
    let root = moduleDirectory.appending(path: directoryName, directoryHint: .isDirectory)
    if FileManager.default.fileExists(atPath: root.path) {
      try FileManager.default.removeItem(at: root)
    }
    let includes = try includeTrees(in: packages)
    guard !includes.isEmpty else { return }

    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    var seen: Set<String> = []
    for include in includes {
      guard seen.insert(include.name).inserted else {
        throw KCodeError.invalidArgument(
          "two KiOS packages provide a Clang module named \(include.name)"
        )
      }
      let destination = root
        .appending(path: include.name, directoryHint: .isDirectory)
        .appending(path: "include", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(
        at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
      try FileManager.default.copyItem(at: include.directory, to: destination)
    }
  }

  /// The Clang modules visible in KiOS module directories, in search order.
  /// The first copy of a name wins, matching the module directories' search
  /// order; duplicates would make Clang report one module defined twice.
  static func modules(in moduleDirectories: [URL]) throws -> [KiosClangModule] {
    var seen: Set<String> = []
    var modules: [KiosClangModule] = []
    for directory in moduleDirectories {
      let root = directory.appending(path: directoryName, directoryHint: .isDirectory)
      guard FileManager.default.fileExists(atPath: root.path) else { continue }
      for name in try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
      where !name.hasPrefix(".") {
        let include = root
          .appending(path: name, directoryHint: .isDirectory)
          .appending(path: "include", directoryHint: .isDirectory)
        let map = include.appending(path: "module.modulemap")
        guard FileManager.default.fileExists(atPath: map.path),
              seen.insert(name).inserted
        else { continue }
        modules.append(KiosClangModule(name: name, includeDirectory: include, moduleMap: map))
      }
    }
    return modules
  }

  /// SwiftPM arguments that make every Clang module in `moduleDirectories`
  /// importable: the exact `-fmodule-map-file` and include-search flags the
  /// script harness passes while compiling Harmony.
  static func flags(for moduleDirectories: [URL]) throws -> [String] {
    var flags: [String] = []
    for module in try modules(in: moduleDirectories) {
      flags += [
        "-Xcc", "-fmodule-map-file=\(module.moduleMap.path)",
        "-Xcc", "-I\(module.includeDirectory.path)",
      ]
    }
    return flags
  }

  /// Every target interface tree in `packages`, validated before copying.
  /// Conventional C targets use `include`; a Swift target that needs a Clang
  /// surface for implementation interfaces keeps it in `Underlying` instead.
  /// Symlinks and special files are refused rather than reproduced in an SDK.
  private static func includeTrees(in packages: [URL]) throws -> [(name: String, directory: URL)] {
    var includes: [(name: String, directory: URL)] = []
    for package in packages {
      let sources = package.appending(path: "Sources", directoryHint: .isDirectory)
      guard FileManager.default.fileExists(atPath: sources.path) else { continue }
      for target in try FileManager.default.contentsOfDirectory(atPath: sources.path).sorted() {
        let targetDirectory = sources.appending(path: target, directoryHint: .isDirectory)
        for child in ["include", "Underlying"] {
          let include = targetDirectory.appending(path: child, directoryHint: .isDirectory)
          let map = include.appending(path: "module.modulemap")
          guard FileManager.default.fileExists(atPath: map.path) else { continue }
          try validateCopyableTree(at: include)
          includes.append((name: target, directory: include))
          break
        }
      }
    }
    return includes
  }

  /// Requires every entry under `url` to be a regular file or directory.
  /// Copying a link would make the SDK's contents depend on a path outside
  /// the SDK, and copying a device or socket is meaningless in a header set.
  private static func validateCopyableTree(at url: URL) throws {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    guard let type = attributes[.type] as? FileAttributeType else {
      throw KCodeError.invalidArgument("could not determine the file type of \(url.path)")
    }
    switch type {
    case .typeSymbolicLink:
      throw KCodeError.invalidArgument(
        "a KiOS Clang module include tree may not contain the symbolic link \(url.path)"
      )
    case .typeDirectory:
      for child in try FileManager.default.contentsOfDirectory(atPath: url.path) {
        try validateCopyableTree(at: url.appending(path: child))
      }
    case .typeRegular:
      return
    default:
      throw KCodeError.invalidArgument(
        "a KiOS Clang module include tree may not contain the special file \(url.path)"
      )
    }
  }
}
