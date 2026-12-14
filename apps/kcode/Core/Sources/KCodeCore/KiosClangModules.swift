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
/// C targets whose public headers have no source module map get the map
/// SwiftPM generated for them, rewritten onto the headers copied into the
/// SDK so the SDK never points back into the checkout that built it.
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

  /// Adds the Clang modules SwiftPM generated during the umbrella build.
  ///
  /// A C target with public headers but no source `module.modulemap` still
  /// becomes a Clang module: SwiftPM writes that map in its intermediates,
  /// with the checkout's absolute header paths inside it. Copying the file
  /// verbatim would make an SDK depend on the machine and checkout that built
  /// it, so each generated path is rewritten to the same header's relative
  /// path in the copied include tree. Targets already staged from a source
  /// module map keep that map.
  static func installGenerated(
    packages: [URL],
    scratchDirectory: URL,
    productsDirectory: URL,
    buildSystem: BuildSystem?,
    configuration: BuildConfiguration,
    destination: Destination?,
    into moduleDirectory: URL
  ) throws {
    let generated = try generatedModuleMaps(
      scratchDirectory: scratchDirectory,
      productsDirectory: productsDirectory,
      buildSystem: buildSystem,
      configuration: configuration,
      destination: destination)
    guard !generated.isEmpty else { return }

    let root = moduleDirectory.appending(path: directoryName, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    var staged = Set(try FileManager.default.contentsOfDirectory(atPath: root.path))
    for map in generated.sorted(by: { $0.target < $1.target }) {
      guard !staged.contains(map.target),
            let include = publicIncludeDirectory(for: map.target, in: packages)
      else { continue }
      try validateCopyableTree(at: include)
      let destination = root
        .appending(path: map.target, directoryHint: .isDirectory)
        .appending(path: "include", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(
        at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
      if FileManager.default.fileExists(atPath: destination.path) {
        try FileManager.default.removeItem(at: destination)
      }
      try FileManager.default.copyItem(at: include, to: destination)
      let text = try String(contentsOf: map.moduleMap, encoding: .utf8)
      let rewritten = try rewritingGeneratedModuleMap(
        text, includeDirectory: include, moduleMap: map.moduleMap)
      try Data(rewritten.utf8).write(to: destination.appending(path: "module.modulemap"))
      staged.insert(map.target)
    }
  }

  /// Adds open-source Foundation's generated ICU Clang module.
  ///
  /// `_FoundationICU` is a dependency checkout rather than one of the tree's
  /// framework packages, and SwiftPM generates its map over the whole public
  /// umbrella directory. The generated file names that checkout absolutely;
  /// copying the umbrella headers into the SDK and rewriting the umbrella as
  /// the copied directory itself makes the module as portable as the source
  /// interface trees. When Foundation was not part of the umbrella graph there
  /// is no generated map and nothing to install.
  static func installFoundationICU(
    scratchDirectory: URL,
    productsDirectory: URL,
    buildSystem: BuildSystem?,
    configuration: BuildConfiguration,
    destination: Destination?,
    into moduleDirectory: URL
  ) throws {
    let generated = try generatedModuleMaps(
      scratchDirectory: scratchDirectory,
      productsDirectory: productsDirectory,
      buildSystem: buildSystem,
      configuration: configuration,
      destination: destination)
    guard let generatedMap = generated.first(where: { $0.target == "_FoundationICU" })
    else { return }

    let text = try String(contentsOf: generatedMap.moduleMap, encoding: .utf8)
    var umbrellaPath: String?
    for quoted in quotedStrings(in: text) where isAbsoluteModuleMapPath(quoted) {
      if isDirectory(atPath: quoted) {
        umbrellaPath = quoted
        break
      }
    }
    guard let umbrellaPath else {
      throw KCodeError.invalidArgument(
        "generated Clang module map \(generatedMap.moduleMap.path) does not name the _FoundationICU umbrella directory"
      )
    }
    let umbrella = URL(fileURLWithPath: umbrellaPath)
    try validateCopyableTree(at: umbrella)

    let root = moduleDirectory.appending(path: directoryName, directoryHint: .isDirectory)
    let destination = root
      .appending(path: "_FoundationICU", directoryHint: .isDirectory)
      .appending(path: "include", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(
      at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    if FileManager.default.fileExists(atPath: destination.path) {
      try FileManager.default.removeItem(at: destination)
    }
    try FileManager.default.copyItem(at: umbrella, to: destination)

    let rewritten = try rewritingGeneratedModuleMap(
      text, includeDirectory: umbrella, moduleMap: generatedMap.moduleMap)
    try Data(rewritten.utf8).write(to: destination.appending(path: "module.modulemap"))
  }

  /// Whether this build needs a Clang module shim over the platform's
  /// SQLite library. Apple's SDKs already carry a `SQLite3` module; other
  /// system-library shapes have the library and header without carrying a
  /// Clang module SwiftPM can assume.
  static func sqliteNeedsModuleShim(for destination: Destination?) -> Bool {
    if let triple = destination?.targetTriple {
      return !triple.contains("-apple-")
    }
    #if canImport(Darwin)
    return false
    #else
    return true
    #endif
  }

  /// Writes the SQLite shim `kcode kios build` passes while compiling the
  /// tree, returning its module map. Rewriting only when the text changes
  /// keeps an incremental build from invalidating every C compile that
  /// reads the map. The header is spelled as a system include rather than
  /// as one machine's absolute path: each platform's compiler resolves it
  /// against that platform's own include search paths.
  static func prepareSQLiteShim(in scratchDirectory: URL) throws -> URL {
    let include = scratchDirectory.appending(path: "sqlite3-shim", directoryHint: .isDirectory)
    let map = include.appending(path: "module.modulemap")
    try writeSQLiteModuleMap(to: map)
    return map
  }

  /// Stages the SQLite shim in a KiOS module directory. The include
  /// directory intentionally stays empty apart from the map: the header
  /// and library remain the platform's, as they do when Apple's SDK
  /// provides the module itself.
  static func installSQLiteShim(into moduleDirectory: URL) throws {
    let include = moduleDirectory
      .appending(path: directoryName, directoryHint: .isDirectory)
      .appending(path: "SQLite3", directoryHint: .isDirectory)
      .appending(path: "include", directoryHint: .isDirectory)
    try writeSQLiteModuleMap(to: include.appending(path: "module.modulemap"))
  }

  /// Writes the SQLite module map at `map`, creating its directory and
  /// leaving an identical file untouched.
  private static func writeSQLiteModuleMap(to map: URL) throws {
    let text = """
      module SQLite3 [system] {
          header <sqlite3.h>
          link "sqlite3"
          export *
      }

      """
    try FileManager.default.createDirectory(
      at: map.deletingLastPathComponent(), withIntermediateDirectories: true)
    if FileManager.default.fileExists(atPath: map.path),
       try String(contentsOf: map, encoding: .utf8) == text {
      return
    }
    try Data(text.utf8).write(to: map)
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
    try flags(for: modules(in: moduleDirectories))
  }

  /// Pass the module set to Swift's Clang importer only. A global
  /// SwiftPM -Xcc also reaches the C targets themselves, where Clang
  /// demotes a target's own -I path if it reappears as -idirafter.
  /// This can bind the implementation to the platform's header.
  ///
  /// Include directories stay after the SDK include path. Some replacement modules mirror system include
  /// namespaces (Kos carries `os/*.h`); an ordinary `-I` would let those headers satisfy system headers such as
  /// Darwin's `<os/base.h>` and make the SDK's Synchronization module unloadable. Explicit module-map lookup still
  /// resolves each replacement module's own headers, while `-idirafter` remains available for umbrella includes.
  static func flags(for modules: [KiosClangModule]) -> [String] {
    var flags: [String] = []
    for module in modules {
      flags += [
        "-Xswiftc", "-Xcc", "-Xswiftc", "-fmodule-map-file=\(module.moduleMap.path)",
        "-Xswiftc", "-Xcc", "-Xswiftc", "-idirafter",
        "-Xswiftc", "-Xcc", "-Xswiftc", module.includeDirectory.path,
      ]
    }
    return flags
  }

  /// A Swift module-search root with an entry for each top-level Clang
  /// module, including those whose maps SwiftPM writes outside the headers.
  ///
  /// Library-evolution interface verification reparses the textual interface in
  /// a new frontend invocation. That invocation preserves Swift `-I` search
  /// paths, but not the target compile's explicit `-Xcc -fmodule-map-file`
  /// inputs. Naming only module directories below this root gives Clang the
  /// `<root>/<module>/module.modulemap` shape it looks for without putting a
  /// replacement include directory itself on the ordinary header path; this
  /// keeps replacement headers such as `os/base.h` from shadowing system
  /// headers by directory position.
  static func interfaceSearchFlags(
    for modules: [KiosClangModule], scratchDirectory: URL
  ) throws -> [String] {
    guard !modules.isEmpty else { return [] }
    let root = scratchDirectory.appending(path: "ClangModuleSearch", directoryHint: .isDirectory)
    if FileManager.default.fileExists(atPath: root.path) {
      try FileManager.default.removeItem(at: root)
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    var linked: Set<String> = []
    for module in modules {
      for name in topLevelModuleNames(in: module.moduleMap) where linked.insert(name).inserted {
        let lookup = root.appending(path: name, directoryHint: .isDirectory)
        let publicMap = module.includeDirectory.appending(path: "module.modulemap")
        if publicMap.standardizedFileURL == module.moduleMap.standardizedFileURL {
          // Checked-in maps contain paths relative to their include tree.
          try FileManager.default.createSymbolicLink(at: lookup, withDestinationURL: module.includeDirectory)
        } else {
          // SwiftPM generates maps with absolute header paths in its build
          // directory. The source include directory has no map to discover.
          try FileManager.default.createDirectory(at: lookup, withIntermediateDirectories: false)
          try FileManager.default.createSymbolicLink(
            at: lookup.appending(path: "module.modulemap"), withDestinationURL: module.moduleMap)
        }
      }
    }
    guard !linked.isEmpty else { return [] }
    return ["-Xswiftc", "-I", "-Xswiftc", root.path]
  }

  /// The top-level module names declared by a Clang module map. Nested and
  /// explicit submodule declarations are indented in the module-map grammar;
  /// only unindented `module` declarations become lookup roots.
  private static func topLevelModuleNames(in moduleMap: URL) -> [String] {
    guard let text = try? String(contentsOf: moduleMap, encoding: .utf8) else { return [] }
    var names: [String] = []
    for line in text.components(separatedBy: .newlines) {
      guard line.first?.isWhitespace != true, !line.hasPrefix("//"), !line.hasPrefix("extern") else { continue }
      let tokens = line
        .replacingOccurrences(of: "{", with: " { ")
        .split(whereSeparator: \.isWhitespace)
        .map(String.init)
      guard let moduleIndex = tokens.firstIndex(of: "module"), moduleIndex + 1 < tokens.count else { continue }
      let name = tokens[moduleIndex + 1]
      if !name.isEmpty && !names.contains(name) { names.append(name) }
    }
    return names
  }

  /// The Clang modules carried by source packages in one umbrella graph.
  ///
  /// Framework targets import `Foundation` without a manifest edge because
  /// that is the Apple module spelling. Once the replacement Foundation
  /// re-exports KiOS implementation modules, their transitive C modules are
  /// therefore outside SwiftPM's target dependency graph and must be explicit
  /// Clang inputs. Both source module maps and SwiftPM's generated maps for
  /// public C targets are included; `excluding` names the Foundation inputs
  /// the open-source Foundation flags already supply.
  static func packageModules(
    in packages: [URL],
    scratchDirectory: URL,
    productsDirectory: URL,
    buildSystem: BuildSystem?,
    configuration: BuildConfiguration,
    destination: Destination?,
    excluding: Set<String> = []
  ) throws -> [KiosClangModule] {
    var modules: [KiosClangModule] = []
    var names: Set<String> = []
    for include in try includeTrees(in: packages) where !excluding.contains(include.name) {
      modules.append(KiosClangModule(
        name: include.name,
        includeDirectory: include.directory,
        moduleMap: include.directory.appending(path: "module.modulemap")))
      names.insert(include.name)
    }

    let generated = try generatedModuleMaps(
      scratchDirectory: scratchDirectory,
      productsDirectory: productsDirectory,
      buildSystem: buildSystem,
      configuration: configuration,
      destination: destination)
    for map in generated.sorted(by: { $0.target < $1.target }) {
      guard !names.contains(map.target), !excluding.contains(map.target),
            let include = publicIncludeDirectory(for: map.target, in: packages)
      else { continue }
      modules.append(KiosClangModule(
        name: map.target, includeDirectory: include, moduleMap: map.moduleMap))
      names.insert(map.target)
    }
    return modules.sorted { $0.name < $1.name }
  }

  /// Whether `path` is an existing directory.
  private static func isDirectory(atPath path: String) -> Bool {
    var directory = ObjCBool(false)
    return FileManager.default.fileExists(atPath: path, isDirectory: &directory)
      && directory.boolValue
  }

  /// The slash spelling Clang uses in module maps on every platform.
  private static func normalizedModuleMapPath(_ path: String) -> String {
    path.replacingOccurrences(of: "\\", with: "/")
  }

  /// Whether `path` is absolute in either POSIX or Windows spelling.
  private static func isAbsoluteModuleMapPath(_ path: String) -> Bool {
    let path = normalizedModuleMapPath(path)
    if path.hasPrefix("/") { return true }
    guard path.count >= 3, let drive = path.first, drive.isLetter else { return false }
    let colon = path.index(after: path.startIndex)
    let slash = path.index(after: colon)
    return path[colon] == ":" && path[slash] == "/"
  }

  /// The spellings one absolute path can have in a generated module map:
  /// Foundation and Clang disagree about `\` against `/` on Windows, and a
  /// file URL can carry a leading slash before a drive letter.
  private static func moduleMapPathSpellings(_ path: String) -> [String] {
    let normalized = normalizedModuleMapPath(path)
    var spellings = [normalized]
    if normalized.count > 3, normalized.first == "/",
       normalized[normalized.index(after: normalized.startIndex)].isLetter,
       normalized[normalized.index(normalized.startIndex, offsetBy: 2)] == ":" {
      spellings.append(String(normalized.dropFirst()))
    }
    return spellings
  }

  /// The module map SwiftPM generates for open-source Foundation's ICU
  /// target in the selected build layout, whether or not the build has
  /// already produced it. The umbrella build needs this path before the
  /// first bootstrap compile so an existing map reaches that compile and the
  /// framework-set compile with the same flag order.
  static func foundationICUGeneratedModuleMap(
    scratchDirectory: URL,
    productsDirectory: URL,
    buildSystem: BuildSystem?,
    configuration: BuildConfiguration,
    destination: Destination?
  ) -> URL {
    if buildSystem == .native {
      return productsDirectory
        .appending(path: "_FoundationICU.build", directoryHint: .isDirectory)
        .appending(path: "module.modulemap")
    }

    // Swift Build suffixes intermediates with the same platform variant it
    // adds to the products folder (`Debug-maccatalyst`, `Debug-iphonesimulator`).
    let products = productsDirectory.lastPathComponent
    var variant = ""
    if products.hasPrefix(configuration.rawValue) {
      variant = String(products.dropFirst(configuration.rawValue.count))
    }
    if variant.isEmpty, destination?.targetTriple?.hasSuffix("-macabi") == true {
      variant = "-maccatalyst"
    }
    return scratchDirectory
      .appending(path: "out/Intermediates.noindex/GeneratedModuleMaps\(variant)", directoryHint: .isDirectory)
      .appending(path: "_FoundationICU.modulemap")
  }

  /// The generated module maps of the build layout `buildSystem` produces.
  /// Native keeps them in `<target>.build` beside the products; Swift Build
  /// collects them in `out/Intermediates.noindex/GeneratedModuleMaps` (with
  /// the same cross-platform variant suffix the products folder carries).
  private static func generatedModuleMaps(
    scratchDirectory: URL,
    productsDirectory: URL,
    buildSystem: BuildSystem?,
    configuration: BuildConfiguration,
    destination: Destination?
  ) throws -> [(target: String, moduleMap: URL)] {
    if buildSystem == .native {
      guard FileManager.default.fileExists(atPath: productsDirectory.path) else { return [] }
      return try FileManager.default.contentsOfDirectory(atPath: productsDirectory.path)
        .filter { $0.hasSuffix(".build") }
        .map { entry in
          let directory = productsDirectory.appending(path: entry, directoryHint: .isDirectory)
          return (
            target: String(entry.dropLast(".build".count)),
            moduleMap: directory.appending(path: "module.modulemap")
          )
        }
        .filter { FileManager.default.fileExists(atPath: $0.moduleMap.path) }
    }

    let generatedRoot = foundationICUGeneratedModuleMap(
      scratchDirectory: scratchDirectory,
      productsDirectory: productsDirectory,
      buildSystem: buildSystem,
      configuration: configuration,
      destination: destination).deletingLastPathComponent()
    guard FileManager.default.fileExists(atPath: generatedRoot.path) else { return [] }
    return try FileManager.default.contentsOfDirectory(atPath: generatedRoot.path)
      .filter { $0.hasSuffix(".modulemap") }
      .map { entry in
        (
          target: String(entry.dropLast(".modulemap".count)),
          moduleMap: generatedRoot.appending(path: entry)
        )
      }
  }

  /// The conventional public-header directory of `target` in `packages`,
  /// whether or not it carries a source module map.
  private static func publicIncludeDirectory(for target: String, in packages: [URL]) -> URL? {
    for package in packages {
      let include = package.appending(
        path: "Sources/\(target)/include", directoryHint: .isDirectory)
      if FileManager.default.fileExists(atPath: include.path) {
        return include
      }
    }
    return nil
  }

  /// Rewrites the checkout-absolute header references in a generated module
  /// map onto the copied include tree. Refusing a map that still contains an
  /// absolute path is deliberate: an SDK module may not point back into the
  /// checkout or machine that built it.
  private static func rewritingGeneratedModuleMap(
    _ text: String,
    includeDirectory: URL,
    moduleMap: URL
  ) throws -> String {
    let spellings = [
      includeDirectory.path,
      includeDirectory.standardizedFileURL.path,
      includeDirectory.resolvingSymlinksInPath().path,
    ].flatMap(moduleMapPathSpellings)
    var seenSpellings: Set<String> = []
    let prefixes = spellings
      .filter { seenSpellings.insert($0).inserted }
      .sorted { $0.count > $1.count }
    var replacements: [String: String] = [:]
    for quoted in quotedStrings(in: text) {
      let normalizedQuoted = normalizedModuleMapPath(quoted)
      for prefix in prefixes {
        if normalizedQuoted == prefix {
          replacements[quoted] = "."
          break
        }
        let root = prefix + "/"
        guard normalizedQuoted.hasPrefix(root) else { continue }
        let relative = String(normalizedQuoted.dropFirst(root.count))
        guard FileManager.default.fileExists(
          atPath: includeDirectory.appending(path: relative).path)
        else {
          throw KCodeError.invalidArgument(
            "generated Clang module map \(moduleMap.path) names missing header \(quoted)"
          )
        }
        replacements[quoted] = relative
        break
      }
    }
    var rewritten = text
    for (absolute, relative) in replacements {
      rewritten = rewritten.replacingOccurrences(
        of: "\"\(absolute)\"", with: "\"\(relative)\"")
    }
    guard !replacements.isEmpty else {
      throw KCodeError.invalidArgument(
        "generated Clang module map \(moduleMap.path) does not name a public header or umbrella in \(includeDirectory.path)"
      )
    }
    if let absolute = quotedStrings(in: rewritten).first(where: isAbsoluteModuleMapPath) {
      throw KCodeError.invalidArgument(
        "generated Clang module map \(moduleMap.path) still names absolute path \(absolute)"
      )
    }
    return rewritten
  }

  /// The contents of every double-quoted string in a module map. Generated
  /// module maps do not use escaped quotes in these paths.
  private static func quotedStrings(in text: String) -> [String] {
    var strings: [String] = []
    var current = ""
    var quoted = false
    for character in text {
      if character == "\"" {
        if quoted { strings.append(current) }
        current.removeAll()
        quoted.toggle()
      } else if quoted {
        current.append(character)
      }
    }
    return strings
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
