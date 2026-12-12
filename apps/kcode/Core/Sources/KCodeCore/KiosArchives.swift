import Foundation

/// Builds the aggregate static archives a KiOS module directory carries.
///
/// Harmony and other apps compile against KiOS modules without naming every
/// framework target in their package graph. Their executable links therefore
/// cannot rely on SwiftPM's dependency closure to supply those objects. The
/// module set answers with two archives: one for the open-source Foundation
/// slice and one for the KiOS frameworks. Keeping them separate preserves the
/// link order the harness established: framework references resolve against
/// Foundation, while Foundation's copy of KCoreGraphics and KIOSurface is not
/// duplicated in the framework archive. After the framework archive exists,
/// archive installation also discovers portable-image registration entry points
/// and stages the small direct-link objects used to execute them before program entry.
enum KiosArchives {
  /// The archive of KiOS framework objects.
  static let frameworkArchiveName = "libKiosFrameworkSet.a"
  /// The archive of open-source Foundation objects.
  static let foundationArchiveName = "libKiosOpenSourceFoundation.a"
  /// The staged copy of a prebuilt ICU archive. Foundation normally carries ICU's objects in
  /// `foundationArchiveName`; `KIOS_FOUNDATION_ICU_PATH` can instead make the package target a
  /// header-only stub, in which case the finished ICU objects join the module set under this name.
  static let prebuiltFoundationICUArchiveName = "libFoundationICUPrebuilt.a"

  /// Modules whose objects make up the open-source Foundation slice, in the
  /// harness's link order. The list deliberately includes both the module
  /// names Swift Build uses and the target names the native build system uses
  /// for Foundation's aliased swift-collections copy.
  static let foundationObjectModules = [
    "CoreFoundation",
    "KObjectiveC",
    "Foundation",
    "FoundationEssentials",
    "FoundationInternationalization",
    "FoundationNetworking",
    "FoundationXML",
    "_CFURLSessionInterface",
    "_CFXMLInterface",
    "_FoundationCShims",
    "_FoundationICU",
    "_FoundationDequeModule",
    "_FoundationOrderedCollections",
    "_FoundationCollectionsUtilities",
    "_FoundationRopeModule",
    "KCoreGraphics",
    "KIOSurface",
    "DequeModule",
    "OrderedCollections",
    "InternalCollectionsUtilities",
    "_RopeModule",
  ]

  /// Installs both aggregate archives in `moduleDirectory` from the objects
  /// in `productsDirectory`. No archive is written when its object set is
  /// absent: an SDK that does not include Foundation must not gain an empty
  /// archive that makes every downstream link look complete. `includesOpenSourceFoundation`
  /// is the umbrella graph's declaration, not the mere presence of objects,
  /// so objects left in a stable scratch directory by an earlier graph cannot
  /// re-enter an SDK whose current graph excludes KFoundation.
  static func install(
    productsDirectory: URL,
    moduleDirectory: URL,
    destination: Destination?,
    coreFoundationAliasList: URL,
    includesOpenSourceFoundation: Bool,
    packageDependencies: [String: [String]] = [:],
    swiftExecutable: String?,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) async throws {
    let appleObjects = usesAppleObjectFormat(for: destination)
    if appleObjects, includesOpenSourceFoundation {
      try await relocateCoreFoundationObjects(
        in: productsDirectory,
        aliasList: coreFoundationAliasList,
        swiftExecutable: swiftExecutable,
        environment: environment)
    }
    let foundationObjects = includesOpenSourceFoundation
      ? try openSourceFoundationObjects(
        in: productsDirectory,
        appleObjectFormat: appleObjects,
        aliasList: coreFoundationAliasList)
      : []
    let foundationArchive = moduleDirectory.appending(path: foundationArchiveName)
    if !foundationObjects.isEmpty {
      try await writeArchive(
        objects: foundationObjects,
        to: foundationArchive,
        appleObjectFormat: appleObjects,
        swiftExecutable: swiftExecutable,
        environment: environment)
    } else if FileManager.default.fileExists(atPath: foundationArchive.path) {
      try FileManager.default.removeItem(at: foundationArchive)
    }

    let stagedICUArchive = moduleDirectory.appending(path: prebuiltFoundationICUArchiveName)
    if includesOpenSourceFoundation,
       let configuredICUArchive = environment["KIOS_FOUNDATION_ICU_ARCHIVE"],
       !configuredICUArchive.isEmpty {
      let source = URL(fileURLWithPath: configuredICUArchive)
      guard FileManager.default.fileExists(atPath: source.path) else {
        throw KCodeError.artifactMissing(source.path)
      }
      if FileManager.default.fileExists(atPath: stagedICUArchive.path) {
        try FileManager.default.removeItem(at: stagedICUArchive)
      }
      try FileManager.default.copyItem(at: source, to: stagedICUArchive)
    } else if FileManager.default.fileExists(atPath: stagedICUArchive.path) {
      try FileManager.default.removeItem(at: stagedICUArchive)
    }

    let frameworkArchive = moduleDirectory.appending(path: frameworkArchiveName)
    let frameworkObjects = try frameworkSetObjects(in: productsDirectory)
    if !frameworkObjects.isEmpty {
      try await writeArchive(
        objects: frameworkObjects,
        to: frameworkArchive,
        appleObjectFormat: appleObjects,
        swiftExecutable: swiftExecutable,
        environment: environment)
    } else if FileManager.default.fileExists(atPath: frameworkArchive.path) {
      try FileManager.default.removeItem(at: frameworkArchive)
    }
    try await KiosPortableImageBootstrap.install(
      frameworkArchive: frameworkArchive,
      productsDirectory: productsDirectory,
      moduleDirectory: moduleDirectory,
      destination: destination,
      appleObjectFormat: appleObjects,
      swiftExecutable: swiftExecutable,
      packageDependencies: packageDependencies,
      environment: environment)
  }

  /// Whether the products use Mach-O objects. An explicit destination decides
  /// for itself; a host build follows the host because SwiftPM compiles for it.
  static func usesAppleObjectFormat(for destination: Destination?) -> Bool {
    if let triple = destination?.targetTriple {
      return triple.contains("-apple-")
    }
    #if canImport(Darwin)
    return true
    #else
    return false
    #endif
  }

  /// The objects of the open-source Foundation slice. On Apple object formats
  /// the Core Foundation objects are first relocatably linked with the key
  /// alias list, because Mach-O cannot express those aliases in source and an
  /// archive member must carry them wherever it is linked. Other object
  /// formats archive the Core Foundation objects directly.
  static func openSourceFoundationObjects(
    in productsDirectory: URL,
    appleObjectFormat: Bool,
    aliasList: URL
  ) throws -> [URL] {
    var objects: [URL] = []
    let coreFoundation = try moduleObjects(named: "CoreFoundationOpenSource", in: productsDirectory)
    if appleObjectFormat, !coreFoundation.isEmpty {
      guard FileManager.default.fileExists(atPath: aliasList.path) else {
        throw KCodeError.artifactMissing(aliasList.path)
      }
      objects.append(productsDirectory.appending(path: "CoreFoundationOpenSourceWithKeyAliases.o"))
    } else {
      objects.append(contentsOf: coreFoundation)
    }
    for module in foundationObjectModules {
      objects.append(contentsOf: try moduleObjects(named: module, in: productsDirectory))
    }
    return objects
  }

  /// Runs the relocatable link that binds Core Foundation's Apple key aliases
  /// into one object. This is separate from archive installation so the build
  /// can fail before replacing either aggregate archive.
  static func relocateCoreFoundationObjects(
    in productsDirectory: URL,
    aliasList: URL,
    swiftExecutable: String?,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) async throws {
    let objects = try moduleObjects(named: "CoreFoundationOpenSource", in: productsDirectory)
    guard !objects.isEmpty else { return }
    let output = productsDirectory.appending(path: "CoreFoundationOpenSourceWithKeyAliases.o")
    if FileManager.default.fileExists(atPath: output.path) {
      try FileManager.default.removeItem(at: output)
    }
    let linker = environment["KCODE_LD"].flatMap { $0.isEmpty ? nil : $0 }
      ?? toolBesideSwift(["ld"], swiftExecutable: swiftExecutable)
      ?? "ld"
    let command = Command(
      executable: linker,
      arguments: ["-r", "-alias_list", aliasList.path]
        + objects.map(\.path)
        + ["-o", output.path])
    _ = try await ProcessRunner.output(of: command)
    guard FileManager.default.fileExists(atPath: output.path) else {
      throw KCodeError.artifactMissing(output.path)
    }
  }

  /// The KiOS framework objects, excluding the modules already carried by the
  /// Foundation archive and non-framework products. Native builds leave one
  /// object per source file under `<module>.build`; Swift Build leaves one
  /// merged `<module>.o`. As in the harness, native target folders win when
  /// both layouts are present.
  static func frameworkSetObjects(in productsDirectory: URL) throws -> [URL] {
    guard FileManager.default.fileExists(atPath: productsDirectory.path) else { return [] }
    let entries = try FileManager.default.contentsOfDirectory(atPath: productsDirectory.path).sorted()
    let frameworkEntries = entries.filter { $0.hasPrefix("K") }
      + entries.filter { $0.hasPrefix("CK") }
    var objects: [URL] = []
    for entry in frameworkEntries where entry.hasSuffix(".build") {
      let module = String(entry.dropLast(".build".count))
      guard isFrameworkArchiveModule(module) else { continue }
      objects.append(contentsOf: try objectFiles(in: productsDirectory.appending(path: entry)))
    }
    if !objects.isEmpty { return objects }

    for entry in frameworkEntries where entry.hasSuffix(".o") {
      let module = String(entry.dropLast(".o".count))
      guard isFrameworkArchiveModule(module) else { continue }
      objects.append(productsDirectory.appending(path: entry))
    }
    return objects
  }

  /// Whether `module` belongs in the framework aggregate. The umbrella target
  /// itself is empty; CoreFoundation, KObjectiveC, KCoreGraphics and KIOSurface
  /// are already part of the Foundation archive because Foundation re-exports
  /// or implements that object-model surface. App, test,
  /// scenario, reference and compiler-tool products are not framework API.
  static func isFrameworkArchiveModule(_ module: String) -> Bool {
    guard module.hasPrefix("K") || module.hasPrefix("CK") else { return false }
    guard !["CoreFoundation", "KObjectiveC", "KCoreGraphics", "KIOSurface", "KiosFrameworkSet", "KiOSSDK"].contains(module)
    else { return false }
    return !module.hasSuffix("-tool")
      && !module.hasSuffix("App")
      && !module.hasSuffix("Tests")
      && !module.hasSuffix("Scenarios")
      && !module.hasSuffix("AppleReference")
  }

  /// One module's objects. Swift Build writes a merged `<module>.o` beside
  /// the products; the native build system writes one object per compilation
  /// underneath `<module>.build`.
  static func moduleObjects(named module: String, in productsDirectory: URL) throws -> [URL] {
    let merged = productsDirectory.appending(path: "\(module).o")
    if FileManager.default.fileExists(atPath: merged.path) {
      return [merged]
    }
    let directory = productsDirectory.appending(path: "\(module).build", directoryHint: .isDirectory)
    guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
    return try objectFiles(in: directory)
  }

  /// Every regular `.o` file under `directory`, sorted by path so archive
  /// member order is reproducible.
  static func objectFiles(in directory: URL) throws -> [URL] {
    var objects: [URL] = []
    for child in try FileManager.default.contentsOfDirectory(atPath: directory.path) {
      let url = directory.appending(path: child)
      let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
      switch attributes[.type] as? FileAttributeType {
      case .typeDirectory:
        objects.append(contentsOf: try objectFiles(in: url))
      case .typeRegular where child.hasSuffix(".o"):
        objects.append(url)
      default:
        continue
      }
    }
    return objects.sorted { $0.path < $1.path }
  }

  /// Writes a static archive. Apple object archives use the platform archiver
  /// because Mach-O archives carry a symbol table; other targets prefer the
  /// Swift toolchain's own `llvm-ar` (or one on `PATH`) and fall back to `ar`.
  /// `KCODE_LIBTOOL`, `KCODE_AR` and `KCODE_LD` are explicit
  /// overrides for unusual toolchains, not machine-specific configuration.
  /// Image bootstrap generation likewise honors `KCODE_NM` and `KCODE_CC`.
  static func writeArchive(
    objects: [URL],
    to archive: URL,
    appleObjectFormat: Bool,
    swiftExecutable: String?,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) async throws {
    guard !objects.isEmpty else { return }
    if FileManager.default.fileExists(atPath: archive.path) {
      try FileManager.default.removeItem(at: archive)
    }
    try FileManager.default.createDirectory(
      at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
    let command = archiveCommand(
      objects: objects,
      to: archive,
      appleObjectFormat: appleObjectFormat,
      swiftExecutable: swiftExecutable,
      environment: environment)
    _ = try await ProcessRunner.output(of: command)
    guard FileManager.default.fileExists(atPath: archive.path) else {
      throw KCodeError.artifactMissing(archive.path)
    }
  }

  /// The archiver invocation for one object set.
  static func archiveCommand(
    objects: [URL],
    to archive: URL,
    appleObjectFormat: Bool,
    swiftExecutable: String?,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> Command {
    if appleObjectFormat {
      let archiver = environment["KCODE_LIBTOOL"].flatMap { $0.isEmpty ? nil : $0 }
        ?? toolBesideSwift(["libtool"], swiftExecutable: swiftExecutable)
        ?? "libtool"
      return Command(
        executable: archiver,
        arguments: ["-static", "-no_warning_for_no_symbols", "-o", archive.path] + objects.map(\.path))
    }
    let archiver = environment["KCODE_AR"].flatMap { $0.isEmpty ? nil : $0 }
      ?? llvmArBesideSwift(swiftExecutable)
      ?? environment["PATH"].flatMap { ExecutableLocator.find("llvm-ar", path: $0) }
      ?? "ar"
    return Command(
      executable: archiver,
      arguments: ["rcs", archive.path] + objects.map(\.path))
  }

  /// `llvm-ar` beside `swiftExecutable` when the executable is a path inside
  /// a toolchain; nil when `swift` is only a program name or no sibling exists.
  static func llvmArBesideSwift(_ swiftExecutable: String?) -> String? {
    toolBesideSwift(["llvm-ar", "llvm-ar.exe"], swiftExecutable: swiftExecutable)
  }

  /// One of `names` beside `swiftExecutable`, or nil when the executable is
  /// only a program name or none of the sibling tools exists.
  static func toolBesideSwift(_ names: [String], swiftExecutable: String?) -> String? {
    if let swiftExecutable, swiftExecutable.contains("/") {
      let bin = URL(fileURLWithPath: swiftExecutable).deletingLastPathComponent()
      for name in names {
        let candidate = bin.appending(path: name)
        if FileManager.default.isExecutableFile(atPath: candidate.path) {
          return candidate.path
        }
      }
    }
    #if os(macOS)
    // `/usr/bin/swift` (and shims that forward to it) is Xcode's xcrun launcher rather than a
    // toolchain sibling. The matching tool shims select the active developer toolchain without
    // encoding one Xcode installation's layout here; this also covers Command Line Tools installs.
    for name in names {
      let shim = "/usr/bin/\(name)"
      if FileManager.default.isExecutableFile(atPath: shim) {
        return shim
      }
    }
    #endif
    return nil
  }
}
