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
    swiftBuildIntermediates: URL? = nil,
    configuration: BuildConfiguration = .debug,
    validateFrameworkObjects: Bool = true,
    swiftExecutable: String?,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) async throws {
    let appleObjects = usesAppleObjectFormat(for: destination)
    if appleObjects, includesOpenSourceFoundation {
      try await relocateCoreFoundationObjects(
        in: productsDirectory,
        aliasList: coreFoundationAliasList,
        swiftBuildIntermediates: swiftBuildIntermediates,
        configuration: configuration,
        destination: destination,
        swiftExecutable: swiftExecutable,
        environment: environment)
    }
    let foundationObjects = includesOpenSourceFoundation
      ? try openSourceFoundationObjects(
        in: productsDirectory,
        appleObjectFormat: appleObjects,
        aliasList: coreFoundationAliasList,
        swiftBuildIntermediates: swiftBuildIntermediates,
        configuration: configuration,
        destination: destination)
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
    let frameworkObjectModules = try frameworkSetObjectModules(
      in: productsDirectory,
      swiftBuildIntermediates: swiftBuildIntermediates,
      configuration: configuration,
      destination: destination)
    let frameworkObjects = frameworkObjectModules.flatMap(\.objects)
    if validateFrameworkObjects {
      let missing = try frameworkModulesMissingObjects(
        in: productsDirectory, objectModules: frameworkObjectModules)
      if !missing.isEmpty {
        throw KCodeError.artifactMissing(
          "object files for KiOS framework modules \(missing.joined(separator: ", "))")
      }
    }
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

  /// The object architecture a Swift Build intermediates tree uses. A cross
  /// destination names it in its triple; a host build follows the machine
  /// running KCode. When a nonstandard spelling still produced exactly one
  /// architecture directory, object lookup uses that directory as a fallback.
  static func objectArchitecture(for destination: Destination?) -> String? {
    if let triple = destination?.targetTriple,
       let architecture = triple.split(separator: "-").first {
      return String(architecture)
    }
    #if arch(arm64)
    return "arm64"
    #elseif arch(x86_64)
    return "x86_64"
    #elseif arch(i386)
    return "i386"
    #else
    return nil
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
    aliasList: URL,
    swiftBuildIntermediates: URL? = nil,
    configuration: BuildConfiguration = .debug,
    destination: Destination? = nil
  ) throws -> [URL] {
    var objects: [URL] = []
    let coreFoundation = try moduleObjects(
      named: "CoreFoundationOpenSource", in: productsDirectory,
      swiftBuildIntermediates: swiftBuildIntermediates,
      configuration: configuration, destination: destination)
    if appleObjectFormat, !coreFoundation.isEmpty {
      guard FileManager.default.fileExists(atPath: aliasList.path) else {
        throw KCodeError.artifactMissing(aliasList.path)
      }
      objects.append(productsDirectory.appending(path: "CoreFoundationOpenSourceWithKeyAliases.o"))
    } else {
      objects.append(contentsOf: coreFoundation)
    }
    for module in foundationObjectModules {
      objects.append(contentsOf: try moduleObjects(
        named: module, in: productsDirectory,
        swiftBuildIntermediates: swiftBuildIntermediates,
        configuration: configuration, destination: destination))
    }
    return objects
  }

  /// Runs the relocatable link that binds Core Foundation's Apple key aliases
  /// into one object. This is separate from archive installation so the build
  /// can fail before replacing either aggregate archive.
  static func relocateCoreFoundationObjects(
    in productsDirectory: URL,
    aliasList: URL,
    swiftBuildIntermediates: URL? = nil,
    configuration: BuildConfiguration = .debug,
    destination: Destination? = nil,
    swiftExecutable: String?,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) async throws {
    let objects = try moduleObjects(
      named: "CoreFoundationOpenSource", in: productsDirectory,
      swiftBuildIntermediates: swiftBuildIntermediates,
      configuration: configuration, destination: destination)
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
  /// object per source file under `<module>.build`; older Swift Build products
  /// can leave one merged `<module>.o` beside the products. Current Swift
  /// Build keeps target objects in its intermediates tree instead. As in the
  /// harness, native target folders win when both layouts are present.
  static func frameworkSetObjects(
    in productsDirectory: URL,
    swiftBuildIntermediates: URL? = nil,
    configuration: BuildConfiguration = .debug,
    destination: Destination? = nil
  ) throws -> [URL] {
    try frameworkSetObjectModules(
      in: productsDirectory,
      swiftBuildIntermediates: swiftBuildIntermediates,
      configuration: configuration,
      destination: destination).flatMap(\.objects)
  }

  /// Framework archive objects grouped by their module. Keeping the module
  /// boundary lets archive installation distinguish a module that produced
  /// no objects from a module the object lookup never found.
  static func frameworkSetObjectModules(
    in productsDirectory: URL,
    swiftBuildIntermediates: URL? = nil,
    configuration: BuildConfiguration = .debug,
    destination: Destination? = nil
  ) throws -> [(module: String, objects: [URL])] {
    guard FileManager.default.fileExists(atPath: productsDirectory.path) else { return [] }
    let entries = try FileManager.default.contentsOfDirectory(atPath: productsDirectory.path).sorted()
    let frameworkEntries = entries.filter {
      $0.hasPrefix("K") || $0.hasPrefix("CK") || $0.hasPrefix("_")
    }
    var modules: [(module: String, objects: [URL])] = []
    for entry in frameworkEntries where entry.hasSuffix(".build") {
      let module = String(entry.dropLast(".build".count))
      guard isFrameworkArchiveModule(module) else { continue }
      modules.append((
        module: module,
        objects: try objectFiles(in: productsDirectory.appending(path: entry))))
    }
    if modules.contains(where: { !$0.objects.isEmpty }) { return modules }

    modules = []
    for entry in frameworkEntries where entry.hasSuffix(".o") {
      let module = String(entry.dropLast(".o".count))
      guard isFrameworkArchiveModule(module) else { continue }
      modules.append((module: module, objects: [productsDirectory.appending(path: entry)]))
    }
    if !modules.isEmpty { return modules }

    guard let swiftBuildIntermediates,
          FileManager.default.fileExists(atPath: swiftBuildIntermediates.path)
    else { return [] }
    for (module, targetBuild) in try swiftBuildTargetBuilds(
      in: swiftBuildIntermediates,
      configurationName: swiftBuildConfigurationName(
        configuration, productsDirectory: productsDirectory, destination: destination))
    where isFrameworkArchiveModule(module) {
      modules.append((
        module: module,
        objects: try swiftBuildObjects(in: targetBuild, destination: destination)))
    }
    return modules
  }

  /// Framework modules visible in the products whose object set is absent or
  /// empty. A successful framework compile always leaves at least one object
  /// even when source-level whole-module optimization means that object carries
  /// few public symbols; an empty set is therefore an object-layout failure,
  /// not a valid header-only Swift framework.
  static func frameworkModulesMissingObjects(
    in productsDirectory: URL,
    objectModules: [(module: String, objects: [URL])]
  ) throws -> [String] {
    var modules: Set<String> = []
    for source in [productsDirectory, productsDirectory.appending(path: "Modules", directoryHint: .isDirectory)]
    where FileManager.default.fileExists(atPath: source.path) {
      for entry in try FileManager.default.contentsOfDirectory(atPath: source.path)
      where entry.hasSuffix(".swiftmodule") {
        let module = String(entry.dropLast(".swiftmodule".count))
        if isFrameworkArchiveModule(module) { modules.insert(module) }
      }
    }
    let objectsByModule = Dictionary(
      objectModules.map { ($0.module, $0.objects) }, uniquingKeysWith: { first, _ in first })
    return modules.filter { objectsByModule[$0]?.isEmpty != false }.sorted()
  }

  /// Whether `module` belongs in the framework aggregate. The umbrella target
  /// itself is empty; CoreFoundation, KObjectiveC, KCoreGraphics and KIOSurface
  /// are already part of the Foundation archive because Foundation re-exports
  /// or implements that object-model surface. Apple framework-integration
  /// modules use underscore-prefixed cross-import names and still carry
  /// framework objects. App, test, scenario, reference and compiler-tool
  /// products are not framework API.
  static func isFrameworkArchiveModule(_ module: String) -> Bool {
    if module.hasPrefix("_") {
      guard module.contains("_SwiftUI") || module.contains("_UIKit")
        || module.contains("_WidgetKit") || module.contains("_AppIntents")
      else { return false }
    } else {
      guard module.hasPrefix("K") || module.hasPrefix("CK") else { return false }
    }
    guard !["CoreFoundation", "KObjectiveC", "KCoreGraphics", "KIOSurface", "KiosFrameworkSet", "KiOSSDK"].contains(module)
    else { return false }
    return !module.hasSuffix("-tool")
      && !module.hasSuffix("Macros")
      && !module.hasSuffix("App")
      && !module.hasSuffix("Tests")
      && !module.hasSuffix("Scenarios")
      && !module.hasSuffix("AppleReference")
  }

  /// One module's objects. Older Swift Build products can carry a merged
  /// `<module>.o` beside the products; the native build system writes one
  /// object per compilation underneath `<module>.build`; current Swift Build
  /// writes them under `<module>-t.build` in the intermediates tree.
  static func moduleObjects(
    named module: String,
    in productsDirectory: URL,
    swiftBuildIntermediates: URL? = nil,
    configuration: BuildConfiguration = .debug,
    destination: Destination? = nil
  ) throws -> [URL] {
    let merged = productsDirectory.appending(path: "\(module).o")
    if FileManager.default.fileExists(atPath: merged.path) {
      return [merged]
    }
    let directory = productsDirectory.appending(path: "\(module).build", directoryHint: .isDirectory)
    if FileManager.default.fileExists(atPath: directory.path) {
      return try objectFiles(in: directory)
    }
    guard let swiftBuildIntermediates else { return [] }
    for (candidate, targetBuild) in try swiftBuildTargetBuilds(
      in: swiftBuildIntermediates,
      configurationName: swiftBuildConfigurationName(
        configuration, productsDirectory: productsDirectory, destination: destination))
    where candidate == module {
      return try swiftBuildObjects(in: targetBuild, destination: destination)
    }
    return []
  }

  /// Swift Build's configuration directory name. Cross destinations carry
  /// their platform variant in the products leaf (`Debug-maccatalyst`), and
  /// intermediates use that same directory name.
  static func swiftBuildConfigurationName(
    _ configuration: BuildConfiguration,
    productsDirectory: URL,
    destination: Destination?
  ) -> String {
    let products = productsDirectory.lastPathComponent
    if products.hasPrefix(configuration.rawValue) { return products }
    guard let destination else { return configuration.rawValue }
    let suffix = switch destination.platform {
    case .macOS: ""
    case .macCatalyst: "-maccatalyst"
    case .iOS: "-iphoneos"
    case .iOSSimulator: "-iphonesimulator"
    case .tvOS: "-appletvos"
    case .tvOSSimulator: "-appletvsimulator"
    case .watchOS: "-watchos"
    case .watchOSSimulator: "-watchsimulator"
    case .visionOS: "-xros"
    case .visionOSSimulator: "-xrsimulator"
    }
    return configuration.rawValue + suffix
  }

  /// Swift Build's target intermediate directories, as `(module, directory)`
  /// pairs. The package grouping directory is not part of the target's module
  /// name, so every package group is inspected at the fixed configuration
  /// level rather than guessed from the package identity.
  static func swiftBuildTargetBuilds(
    in intermediates: URL,
    configurationName: String
  ) throws -> [(module: String, directory: URL)] {
    guard FileManager.default.fileExists(atPath: intermediates.path) else { return [] }
    var targets: [(module: String, directory: URL)] = []
    for packageEntry in try FileManager.default.contentsOfDirectory(atPath: intermediates.path)
    where packageEntry.hasSuffix(".build") {
      let configurationDirectory = intermediates
        .appending(path: packageEntry, directoryHint: .isDirectory)
        .appending(path: configurationName, directoryHint: .isDirectory)
      guard FileManager.default.fileExists(atPath: configurationDirectory.path) else { continue }
      for targetEntry in try FileManager.default.contentsOfDirectory(atPath: configurationDirectory.path)
      where targetEntry.hasSuffix("-t.build") {
        targets.append((
          module: String(targetEntry.dropLast("-t.build".count)),
          directory: configurationDirectory.appending(path: targetEntry, directoryHint: .isDirectory)))
      }
    }
    return targets.sorted { $0.module == $1.module ? $0.directory.path < $1.directory.path : $0.module < $1.module }
  }

  /// The objects of one Swift Build target intermediate directory. The
  /// destination architecture wins; a single architecture directory is the
  /// portable fallback for object layouts whose architecture spelling differs
  /// from the target triple's first component.
  static func swiftBuildObjects(in targetBuild: URL, destination: Destination?) throws -> [URL] {
    let objectsNormal = targetBuild.appending(path: "Objects-normal", directoryHint: .isDirectory)
    guard FileManager.default.fileExists(atPath: objectsNormal.path) else { return [] }
    if let architecture = objectArchitecture(for: destination) {
      let architectureDirectory = objectsNormal.appending(path: architecture, directoryHint: .isDirectory)
      if FileManager.default.fileExists(atPath: architectureDirectory.path) {
        return try objectFiles(in: architectureDirectory)
      }
    }
    let architectures = try FileManager.default.contentsOfDirectory(atPath: objectsNormal.path)
      .map { objectsNormal.appending(path: $0, directoryHint: .isDirectory) }
      .filter {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: $0.path, isDirectory: &isDirectory)
          && isDirectory.boolValue
      }
    guard architectures.count == 1, let only = architectures.first else { return [] }
    return try objectFiles(in: only)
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
