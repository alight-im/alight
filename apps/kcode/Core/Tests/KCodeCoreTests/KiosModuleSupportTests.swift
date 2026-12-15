import Foundation
import Testing
@testable import KCodeCore

@Suite("KiOS module support artifacts")
struct KiosModuleSupportTests {
  struct Fixture {
    let root: URL
    let modules: URL

    init() throws {
      root = FileManager.default.temporaryDirectory
        .appending(path: "kcode-kios-support-\(UUID().uuidString)", directoryHint: .isDirectory)
      modules = root.appending(path: "modules", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
    }

    func addTool(_ name: String) throws -> URL {
      let tool = modules.appending(path: name)
      FileManager.default.createFile(atPath: tool.path, contents: Data())
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
      return tool
    }

    func addFile(_ name: String) -> URL {
      let file = modules.appending(path: name)
      FileManager.default.createFile(atPath: file.path, contents: Data())
      return file
    }
  }

  @Test func frameworkBuildsAlwaysEnableLibraryEvolutionBeforeCallerFlags() {
    #expect(KiosTree.frameworkBuildSwiftFlags(["-Xswiftc", "-O"]) == [
      "--use-integrated-swift-driver", "-debug-info-format", "none",
      "-Xswiftc", "-enable-library-evolution",
      "-Xswiftc", "-driver-batch-size-limit", "-Xswiftc", "1",
      "-Xswiftc", "-O",
    ])
    #expect(KiosTree.frameworkBuildSwiftFlags([]) == [
      "--use-integrated-swift-driver", "-debug-info-format", "none",
      "-Xswiftc", "-enable-library-evolution",
      "-Xswiftc", "-driver-batch-size-limit", "-Xswiftc", "1",
    ])
    #expect(!KiosTree.frameworkBuildSwiftFlags(["-Xswiftc", "-typecheck"]).contains("--use-integrated-swift-driver"))
    #expect(!KiosTree.frameworkBuildSwiftFlags([], buildSystem: .native).contains("--use-integrated-swift-driver"))
    #expect(KiosTree.frameworkBuildSwiftFlags([], buildSystem: .swiftbuild).contains("--use-integrated-swift-driver"))
  }

  @Test func compilerToolNamesDecodeTheirMacroModule() {
    #expect(KiosTree.compilerToolModuleName("KSwiftUICoreMacros-tool") == "KSwiftUICoreMacros")
    #expect(KiosTree.compilerToolModuleName("KSwiftUICoreMacros-tool.exe") == "KSwiftUICoreMacros")
    #expect(KiosTree.compilerToolModuleName("KwiftUI.swiftmodule") == nil)
    #expect(KiosTree.compilerToolModuleName("-tool") == nil)
  }

  @Test func buildProductStagingCreatesNoModuleDirectoryBeforeTheFirstArtifact() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-kios-staging-\(UUID().uuidString)", directoryHint: .isDirectory)
    let products = root.appending(path: "products", directoryHint: .isDirectory)
    let modules = root.appending(path: "sdk/usr/lib/kios", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: products, withIntermediateDirectories: true)

    try KiosTree.stageBuildProducts(
      productsDirectory: products, moduleDirectory: modules, overwrite: false)
    #expect(!FileManager.default.fileExists(atPath: modules.path))

    FileManager.default.createFile(
      atPath: products.appending(path: "Combine.swiftmodule").path, contents: Data("gate".utf8))
    try KiosTree.stageBuildProducts(
      productsDirectory: products, moduleDirectory: modules, overwrite: false)
    #expect(!FileManager.default.fileExists(atPath: modules.path))

    FileManager.default.createFile(
      atPath: products.appending(path: "KExample.swiftmodule").path, contents: Data("module".utf8))
    try KiosTree.stageBuildProducts(
      productsDirectory: products, moduleDirectory: modules, overwrite: false)
    #expect(FileManager.default.fileExists(atPath: modules.appending(path: "KExample.swiftmodule").path))
    #expect(!FileManager.default.fileExists(atPath: modules.appending(path: "Combine.swiftmodule").path))
  }

  @Test func replacingStagedBuildProductsRemovesArtifactsOutsideTheNewInventory() throws {
    let fixture = try Fixture()
    let staleModule = fixture.addFile("KWide.swiftmodule")
    let staleArchive = fixture.addFile("libKiosOpenSourceFoundation.a")
    let staleTool = try fixture.addTool("KWideMacros-tool")
    let staleClangModules = fixture.modules.appending(path: "ClangModules/KWide/include", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: staleClangModules, withIntermediateDirectories: true)

    try KiosTree.removeStagedBuildProducts(in: fixture.modules)

    let remaining = try FileManager.default.contentsOfDirectory(atPath: fixture.modules.path)
    #expect(
      !FileManager.default.fileExists(atPath: staleModule.path)
        && !FileManager.default.fileExists(atPath: staleArchive.path)
        && !FileManager.default.fileExists(atPath: staleTool.path)
        && !FileManager.default.fileExists(atPath: staleClangModules.path)
        && remaining.isEmpty)
  }

  @Test func swiftBuildFrameworkObjectsComeFromTargetIntermediates() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-kios-objects-\(UUID().uuidString)", directoryHint: .isDirectory)
    let products = root.appending(path: "products", directoryHint: .isDirectory)
    let objectsDirectory = root.appending(
      path: "intermediates/KPackage.build/Debug-maccatalyst/KExample-t.build/Objects-normal/arm64",
      directoryHint: .isDirectory)
    let testObjectsDirectory = root.appending(
      path: "intermediates/KPackage.build/Debug-maccatalyst/KExampleTests-t.build/Objects-normal/arm64",
      directoryHint: .isDirectory)
    let integrationObjectsDirectory = root.appending(
      path: "intermediates/KPackage.build/Debug-maccatalyst/_AppIntents_SwiftUI-t.build/Objects-normal/arm64",
      directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: products, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: objectsDirectory, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: testObjectsDirectory, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: integrationObjectsDirectory, withIntermediateDirectories: true)
    let object = objectsDirectory.appending(path: "Example.o")
    let testObject = testObjectsDirectory.appending(path: "ExampleTests.o")
    let integrationObject = integrationObjectsDirectory.appending(path: "Exports.o")
    FileManager.default.createFile(atPath: object.path, contents: Data("object".utf8))
    FileManager.default.createFile(atPath: testObject.path, contents: Data("test".utf8))
    FileManager.default.createFile(atPath: integrationObject.path, contents: Data("integration".utf8))

    let objects = try KiosArchives.frameworkSetObjects(
      in: products,
      swiftBuildIntermediates: root.appending(path: "intermediates", directoryHint: .isDirectory),
      configuration: .debug,
      destination: Destination(platform: .macCatalyst))

    #expect(objects == [object, integrationObject])
  }

  @Test func frameworkModulesWithoutObjectsAreDetected() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-kios-missing-objects-\(UUID().uuidString)", directoryHint: .isDirectory)
    let products = root.appending(path: "products", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: products, withIntermediateDirectories: true)
    FileManager.default.createFile(
      atPath: products.appending(path: "KMissing.swiftmodule").path, contents: Data("module".utf8))
    FileManager.default.createFile(
      atPath: products.appending(path: "_AppIntents_SwiftUI.swiftmodule").path, contents: Data("module".utf8))
    FileManager.default.createFile(
      atPath: products.appending(path: "_FoundationICU.swiftmodule").path, contents: Data("module".utf8))

    let objectModules = try KiosArchives.frameworkSetObjectModules(in: products)

    let missing = try KiosArchives.frameworkModulesMissingObjects(
      in: products, objectModules: objectModules)
    #expect(missing == ["KMissing", "_AppIntents_SwiftUI"])
  }

  @Test func appleSwiftUIIntegrationShimsFillOnlyMissingModules() {
    let missing = KiosTree.missingAppleSwiftUIIntegrationModules(productsByPackage: [
      "KAuthenticationServices": ["KAuthenticationServices"],
      "KPhotosUI": ["KPhotosUI"],
    ])
    #expect(missing.map(\.module) == ["_AuthenticationServices_SwiftUI", "_PhotosUI_SwiftUI"])

    let withAuthenticationShim = KiosTree.missingAppleSwiftUIIntegrationModules(productsByPackage: [
      "KAuthenticationServices": ["KAuthenticationServices", "_AuthenticationServices_SwiftUI"],
      "KPhotosUI": ["KPhotosUI"],
    ])
    #expect(withAuthenticationShim.map(\.module) == ["_PhotosUI_SwiftUI"])

    #expect(KiosTree.missingAppleSwiftUIIntegrationModules(productsByPackage: [:]).isEmpty)
  }

  @Test func incompletePackageDirectoriesAreDetectedAndGateFullBuilds() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-kios-incomplete-\(UUID().uuidString)", directoryHint: .isDirectory)
    let complete = root.appending(path: "KComplete", directoryHint: .isDirectory)
    let empty = root.appending(path: "KEmpty", directoryHint: .isDirectory)
    let zeroed = root.appending(path: "KZeroed", directoryHint: .isDirectory)
    let zeroFilled = root.appending(path: "KZeroFilled", directoryHint: .isDirectory)
    for directory in [complete, empty, zeroed, zeroFilled] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    try Data("// swift-tools-version: 6.4\n".utf8)
      .write(to: complete.appending(path: "Package.swift"))
    FileManager.default.createFile(
      atPath: zeroed.appending(path: "Package.swift").path, contents: Data())
    FileManager.default.createFile(
      atPath: zeroFilled.appending(path: "Package.swift").path,
      contents: Data(repeating: 0, count: 64))
    FileManager.default.createFile(atPath: root.appending(path: "KREADME").path, contents: Data())

    let tree = try #require(KiosTree(at: root))
    #expect(
      try tree.incompletePackageDirectories().map(\.lastPathComponent) == ["KEmpty", "KZeroFilled", "KZeroed"])
    #expect(try tree.incompletePackageDirectories(including: ["KComplete"]).isEmpty)
    #expect(try tree.incompletePackageDirectories(including: ["KZeroed"]).map(\.lastPathComponent) == ["KZeroed"])
    #expect(throws: KCodeError.self) {
      try tree.requireCompletePackagesForBuild(excluding: [], including: nil)
    }
    #expect(throws: KCodeError.self) {
      try tree.requireCompletePackagesForBuild(excluding: [], including: ["KZeroed"])
    }
    try tree.requireCompletePackagesForBuild(excluding: [], including: ["KComplete"])
    try tree.requireCompletePackagesForBuild(excluding: ["KEmpty", "KZeroFilled", "KZeroed"], including: nil)
  }

  @Test func umbrellaPackageGeneratesFoundationBootstrapAndOnlyMissingIntegrationShims() async throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-kios-umbrella-\(UUID().uuidString)", directoryHint: .isDirectory)
    let store = DerivedDataStore(root: root.deletingLastPathComponent().appending(path: UUID().uuidString))
    let driver = SwiftPMDriver(derivedDataStore: store, console: .quiet)
    let cache = store.directory(for: root).appending(path: "manifests", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)

    func seedPackage(_ name: String, products: [String], dependencies: [String] = []) throws {
      let package = root.appending(path: name, directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
      let manifest = package.appending(path: "Package.swift")
      try Data("// swift-tools-version: 6.4\nimport PackageDescription\n".utf8).write(to: manifest)
      let attributes = try FileManager.default.attributesOfItem(atPath: manifest.path)
      let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
      let stamp = "\(attributes[.size] as? Int ?? 0) \(modified)"
      try Data(([stamp] + products).joined(separator: "\n").utf8)
        .write(to: cache.appending(path: "\(name).products"))
      try Data(([stamp] + dependencies).joined(separator: "\n").utf8)
        .write(to: cache.appending(path: "\(name).local-dependencies"))
    }
    try seedPackage("KAuthenticationServices", products: [
      "KAuthenticationServices", "_AuthenticationServices_SwiftUI",
    ])
    try seedPackage("KFoundation", products: ["KFoundation"])
    try seedPackage("KPhotosUI", products: ["KPhotosUI"])

    let tree = try #require(KiosTree(at: root))
    let umbrella = try await tree.umbrellaPackage(using: driver)
    let manifest = try String(contentsOf: umbrella.directory.appending(path: "Package.swift"), encoding: .utf8)
    let lines = manifest.split(separator: "\n").map {
      $0.trimmingCharacters(in: .whitespaces)
    }
    #expect(lines.contains("name: \"\(KiosTree.combineGateModule)\","))
    #expect(lines.contains("name: \"\(KiosTree.openSourceCoreFoundationBootstrapTarget)\","))
    #expect(lines.contains("name: \"\(KiosTree.openSourceFoundationBootstrapTarget)\","))
    #expect(lines.contains(".product(name: \"CoreFoundation\", package: \"swift-corefoundation\")"))
    #expect(lines.contains(".product(name: \"Foundation\", package: \"swift-corelibs-foundation\"),"))
    #expect(lines.contains(".product(name: \"FoundationXML\", package: \"swift-corelibs-foundation\"),"))
    #expect(lines.contains(".product(name: \"FoundationNetworking\", package: \"swift-corelibs-foundation\")"))
    #expect(lines.contains(".product(name: \"KFoundation\", package: \"KFoundation\"),"))
    #expect(lines.contains("name: \"_PhotosUI_SwiftUI\","))
    #expect(!lines.contains("name: \"_AuthenticationServices_SwiftUI\","))
    #expect(lines.contains("\"_PhotosUI_SwiftUI\","))
    #expect(FileManager.default.fileExists(
      atPath: umbrella.directory.appending(
        path: "Sources/\(KiosTree.openSourceCoreFoundationBootstrapTarget)/Bootstrap.swift").path))
    #expect(FileManager.default.fileExists(
      atPath: umbrella.directory.appending(
        path: "Sources/\(KiosTree.openSourceFoundationBootstrapTarget)/Bootstrap.swift").path))
    let combineGateSource = umbrella.directory.appending(
      path: "Sources/\(KiosTree.combineGateModule)/CombineGate.swift")
    #expect(try String(contentsOf: combineGateSource, encoding: .utf8).contains("public protocol Scheduler"))
    let photosSource = umbrella.directory.appending(
      path: "Sources/_PhotosUI_SwiftUI/Exports.swift")
    #expect(try String(contentsOf: photosSource, encoding: .utf8).contains("@_exported import KPhotosUI"))
    #expect(!FileManager.default.fileExists(
      atPath: umbrella.directory.appending(path: "Sources/_AuthenticationServices_SwiftUI").path))
  }

  @Test func combineGateRequestAndArtifactsAreScopedToTheCompileBoundary() {
    var request = BuildRequest(package: FileManager.default.temporaryDirectory, configuration: .release)
    request.product = "KiOSSDK"

    let gate = KiosTree.combineGateRequest(for: request, packages: ["KCombine"])
    #expect(gate?.target == KiosTree.combineGateModule)
    #expect(gate?.product == nil)
    #expect(gate?.configuration == .release)
    #expect(KiosTree.combineGateRequest(for: request, packages: ["KFoundation"]) != nil)
    #expect(KiosTree.combineGateRequest(for: request, packages: ["KPhotosUI"]) == nil)
    #expect(KiosTree.isCombineGateArtifact("Combine.swiftmodule"))
    #expect(KiosTree.isCombineGateArtifact("libCombine.a"))
    #expect(!KiosTree.isCombineGateArtifact("KCombine.swiftmodule"))
  }

  @Test func foundationBootstrapRequestBuildsOnlyWhenKFoundationIsInTheGraph() {
    var request = BuildRequest(package: FileManager.default.temporaryDirectory, configuration: .release)
    request.buildSystem = .native
    request.destination = Destination(platform: .macCatalyst)
    request.extraSwiftFlags = ["-Xswiftc", "-O"]
    request.product = "KiOSSDK"

    let bootstrap = KiosTree.openSourceFoundationBootstrapRequest(
      for: request, packages: ["KFoundation", "KPhotosUI"])
    #expect(bootstrap?.target == KiosTree.openSourceFoundationBootstrapTarget)
    #expect(bootstrap?.product == nil)
    #expect(bootstrap?.configuration == .release)
    #expect(bootstrap?.buildSystem == .native)
    #expect(bootstrap?.destination == request.destination)
    #expect(bootstrap?.extraSwiftFlags == request.extraSwiftFlags)
    #expect(KiosTree.openSourceFoundationBootstrapRequest(for: request, packages: ["KPhotosUI"]) == nil)

    let coreFoundationBootstrap = KiosTree.openSourceCoreFoundationBootstrapRequest(
      for: request, packages: ["KFoundation", "KPhotosUI"])
    #expect(coreFoundationBootstrap?.target == KiosTree.openSourceCoreFoundationBootstrapTarget)
    #expect(coreFoundationBootstrap?.product == nil)
    #expect(coreFoundationBootstrap?.configuration == .release)
    #expect(coreFoundationBootstrap?.buildSystem == .native)
    #expect(coreFoundationBootstrap?.destination == request.destination)
    #expect(coreFoundationBootstrap?.extraSwiftFlags == request.extraSwiftFlags)
    #expect(KiosTree.openSourceCoreFoundationBootstrapRequest(for: request, packages: ["KPhotosUI"]) == nil)
  }

  @Test func umbrellaManifestsUseTheRequestedToolchain() async throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-kios-toolchain-\(UUID().uuidString)", directoryHint: .isDirectory)
    let package = root.appending(path: "KToolchainProbe", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
    try Data("""
      // swift-tools-version: 6.4
      import PackageDescription
      let package = Package(name: "KToolchainProbe")

      """.utf8).write(to: package.appending(path: "Package.swift"))

    let tree = try #require(KiosTree(at: root))
    let missing = root.appending(path: "Missing.xctoolchain", directoryHint: .isDirectory)
    await #expect(throws: KCodeError.self) {
      _ = try await tree.umbrellaPackage(
        using: SwiftPMDriver(console: .quiet), including: ["KToolchainProbe"], toolchain: missing.path)
    }
  }

  @Test func umbrellaPackageSelectionIncludesTheKiosDependencyClosure() async throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-kios-selection-\(UUID().uuidString)", directoryHint: .isDirectory)
    let store = DerivedDataStore(root: root.deletingLastPathComponent().appending(path: UUID().uuidString))
    let driver = SwiftPMDriver(derivedDataStore: store, console: .quiet)
    let cache = store.directory(for: root).appending(path: "manifests", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)

    func seedPackage(_ name: String, dependencies: [String]) throws {
      let package = root.appending(path: name, directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
      let manifest = package.appending(path: "Package.swift")
      try Data("// swift-tools-version: 6.4\nimport PackageDescription\n".utf8).write(to: manifest)
      let attributes = try FileManager.default.attributesOfItem(atPath: manifest.path)
      let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
      let stamp = "\(attributes[.size] as? Int ?? 0) \(modified)"
      try Data([stamp, name].joined(separator: "\n").utf8)
        .write(to: cache.appending(path: "\(name).products"))
      try Data(([stamp] + dependencies).joined(separator: "\n").utf8)
        .write(to: cache.appending(path: "\(name).local-dependencies"))
    }
    try seedPackage("KApp", dependencies: ["KMiddle"])
    try seedPackage("KMiddle", dependencies: ["KLeaf"])
    try seedPackage("KLeaf", dependencies: [])
    try seedPackage("KUnrelated", dependencies: [])

    let tree = try #require(KiosTree(at: root))
    let umbrella = try await tree.umbrellaPackage(
      using: driver, including: ["KApp"])
    #expect(Set(umbrella.packages) == ["KApp", "KMiddle", "KLeaf"])
    #expect(umbrella.packageDependencies["KApp"] == ["KMiddle"])
    #expect(umbrella.packageDependencies["KMiddle"] == ["KLeaf"])
    #expect(umbrella.packageDependencies["KLeaf"] == [])
    #expect(umbrella.directory.deletingLastPathComponent().standardizedFileURL == store.directory(for: root).standardizedFileURL)
    #expect(!FileManager.default.fileExists(atPath: root.appending(path: ".kcode").path))
    let manifest = try String(contentsOf: umbrella.directory.appending(path: "Package.swift"), encoding: .utf8)
    #expect(manifest.contains(String(reflecting: root.appending(path: "KApp").path)))
    let manifestURL = umbrella.directory.appending(path: "Package.swift")
    let sourceURL = umbrella.directory.appending(path: "Sources/KiOSSDK/KiOSSDK.swift")
    let stamp = Date(timeIntervalSince1970: 3600)
    for input in [manifestURL, sourceURL] {
      try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: input.path)
    }
    _ = try await tree.umbrellaPackage(using: driver, including: ["KApp"])
    for input in [manifestURL, sourceURL] {
      let attributes = try FileManager.default.attributesOfItem(atPath: input.path)
      #expect(attributes[.modificationDate] as? Date == stamp)
    }
    let sources = root.appending(path: "KLeaf/Sources/KLeaf", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
    try Data().write(to: sources.appending(path: "Leaf.swift"))
    _ = try await tree.umbrellaPackage(using: driver, including: ["KApp"])
    #expect(try String(contentsOf: manifestURL, encoding: .utf8) != manifest)

    for dependency in ["KMiddle", "KLeaf", "KUnrelated"] {
      #expect(!manifest.contains(String(reflecting: root.appending(path: dependency).path)))
    }
  }

  @Test func clangModulePackagesIncludeVendoredFoundation() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-kios-tree-\(UUID().uuidString)", directoryHint: .isDirectory)
    let framework = root.appending(path: "KExample", directoryHint: .isDirectory)
    let foundation = root.appending(path: "ThirdParty/swift-foundation", directoryHint: .isDirectory)
    for package in [framework, foundation] {
      try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
      try Data("// swift-tools-version: 6.4\nimport PackageDescription\n".utf8)
        .write(to: package.appending(path: "Package.swift"))
    }

    let tree = try #require(KiosTree(at: root))
    let clangPackages = try tree.clangModulePackages(built: ["KExample", "KFoundation"])
    #expect(clangPackages.contains(framework))
    #expect(clangPackages.contains(foundation))
    let narrowPackages = try tree.clangModulePackages(built: ["KExample"])
    #expect(narrowPackages.contains(framework))
    #expect(!narrowPackages.contains(foundation))
    let unbuiltPackages = try tree.clangModulePackages(built: [])
    #expect(!unbuiltPackages.contains(framework))
  }

  @Test func crossImportOverlaysInstallTheirAppleModuleSpellingAndReplaceStaleEntries() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-cross-import-\(UUID().uuidString)", directoryHint: .isDirectory)
    let package = root.appending(path: "KAppIntents", directoryHint: .isDirectory)
    let declaration = package.appending(
      path: "CrossImport/AppIntents.swiftcrossimport/SwiftUI.swiftoverlay")
    let modules = root.appending(path: "modules", directoryHint: .isDirectory)
    let stale = modules.appending(path: "Stale.swiftcrossimport", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(
      at: declaration.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
    try Data("---\nversion: 1\nmodules:\n  - name: _AppIntents_SwiftUI\n".utf8)
      .write(to: declaration)

    try KiosCrossImportOverlays.install(packages: [package], into: modules)

    let installed = modules.appending(
      path: "AppIntents.swiftcrossimport/SwiftUI.swiftoverlay")
    #expect(
      try String(contentsOf: installed, encoding: .utf8).contains("_AppIntents_SwiftUI")
        && !FileManager.default.fileExists(atPath: stale.path))
  }

  @Test func macroToolsJoinTheCompileCommand() throws {
    let fixture = try Fixture()
    let tool = try fixture.addTool("KSwiftUICoreMacros-tool")
    let driver = SwiftPMDriver(console: .quiet)
    let plugins = driver.macroPlugins(in: [fixture.modules])
    #expect(plugins == ["KSwiftUICoreMacros": tool])

    let modules = KiosModuleSet(
      directories: [fixture.modules], modules: ["KwiftUI"], macroPlugins: plugins)
    let command = try driver.buildCommand(
      for: BuildRequest(package: fixture.root), kiosModules: modules)
    guard let flag = command.arguments.firstIndex(of: "-load-plugin-executable") else {
      Issue.record("missing -load-plugin-executable in \(command.arguments)")
      return
    }
    #expect(command.arguments[flag + 1] == "-Xswiftc")
    #expect(command.arguments[flag + 2] == "\(tool.path)#KSwiftUICoreMacros")
  }

  @Test func frameworkImplementationsKeepTheirOwnImportsAndClientsUseAliases() throws {
    let driver = SwiftPMDriver(console: .quiet)
    let root = FileManager.default.temporaryDirectory
    let tree = ProcessInfo.processInfo.environment["KCODE_KIOS"].map { URL(fileURLWithPath: $0) }
      ?? root.appending(path: "kios")
    let modules = KiosModuleSet(directories: [], modules: ["KCompression", "KwiftUI"])
    let framework = BuildRequest(package: tree.appending(path: "KFoundation"))
    let client = BuildRequest(package: root.appending(path: "apps/Harmony"))
    let test = try driver.testCommand(for: framework, filter: "Conversion", kiosModules: modules)
    #expect(!test.arguments.contains("Compression=KCompression"))
    #expect(test.arguments.contains("-DKIOS"))
    let app = try driver.buildCommand(for: client, kiosModules: modules)
    #expect(app.arguments.contains("Compression=KCompression"))
    #expect(app.arguments.contains("SwiftUI=KwiftUI"))
  }

  @Test func sourceFoundationCompilesBeforeItsOverlayModules() throws {
    let driver = SwiftPMDriver(console: .quiet)
    let modules = KiosModuleSet(
      directories: [], modules: ["Foundation", "FoundationNetworking", "FoundationXML"])
    let request = BuildRequest(package: FileManager.default.temporaryDirectory)
    let commands = try [
      driver.buildCommand(for: request, kiosModules: modules),
      driver.testCommand(for: request, filter: "Conversion", kiosModules: modules),
      driver.runCommand(for: request, kiosModules: modules),
    ]
    for command in commands {
      #expect(command.arguments.contains("-DKIOS_OPEN_SOURCE_FOUNDATION"))
      #expect(!command.arguments.contains("-import-module"))
    }
  }

  @Test func prebuiltFoundationAddsItsDefineAndImplicitModules() throws {
    let modules = KiosModuleSet(
      directories: [FileManager.default.temporaryDirectory],
      modules: ["Foundation", "FoundationNetworking", "FoundationXML"])
    let arguments = SwiftPMDriver.kiosSupportFlags(kiosModules: modules, destination: nil)

    #expect(arguments.contains("-DKIOS"))
    #expect(arguments.contains("-DKIOS_OPEN_SOURCE_FOUNDATION"))
    #expect(arguments.contains("-disable-objc-attr-requires-foundation-module"))
    #expect(arguments.contains("FoundationNetworking"))
    #expect(arguments.contains("FoundationXML"))
    #if canImport(Darwin)
    #expect(arguments.contains("Darwin"))
    #else
    #expect(!arguments.contains("Darwin"))
    #endif
    for module in ["FoundationNetworking", "FoundationXML"] {
      guard let index = arguments.firstIndex(of: module) else {
        Issue.record("missing implicit import of \(module)")
        continue
      }
      #expect(arguments[index - 4] == "-import-module")
      #expect(arguments[index - 1] == "-Xswiftc")
    }
  }

  @Test func openSourceFoundationAddsItsSystemLinkLibraries() throws {
    let driver = SwiftPMDriver(console: .quiet)
    let modules = KiosModuleSet(directories: [], modules: ["Foundation"])
    let command = try driver.buildCommand(
      for: BuildRequest(package: FileManager.default.temporaryDirectory), kiosModules: modules)

    #if canImport(Darwin)
    for library in ["-lcurl", "-lxml2", "-lc++"] {
      guard let index = command.arguments.firstIndex(of: library) else {
        Issue.record("missing \(library) in \(command.arguments)")
        continue
      }
      #expect(command.arguments[index - 1] == "-Xlinker")
    }
    #expect(command.arguments.contains("-dead_strip_dylibs"))
    #elseif os(Linux)
    for library in ["-lcurl", "-lxml2", "-lstdc++"] {
      guard let index = command.arguments.firstIndex(of: library) else {
        Issue.record("missing \(library) in \(command.arguments)")
        continue
      }
      #expect(command.arguments[index - 1] == "-Xlinker")
    }
    #elseif os(Windows)
    for library in ["libcurl.lib", "zlibstatic.lib", "brotlicommon.lib", "brotlidec.lib", "libxml2s.lib"] {
      guard let index = command.arguments.firstIndex(of: library) else {
        Issue.record("missing \(library) in \(command.arguments)")
        continue
      }
      #expect(command.arguments[index - 1] == "-Xlinker")
    }
    #endif
  }

  @Test func curlEnvironmentSuppliesFoundationCompileAndLinkSearchPaths() throws {
    let curlPrefix = FileManager.default.temporaryDirectory
      .appending(path: "kios-curl", directoryHint: .isDirectory)
    let include = curlPrefix.appending(path: "include", directoryHint: .isDirectory).path
    let library = curlPrefix.appending(path: "lib", directoryHint: .isDirectory).path
    let environment = [
      "CURL_INCLUDE_PATH": include,
      "CURL_LIBRARY_PATH": library,
    ]

    #expect(SwiftPMDriver.curlIncludeFlags(environment: environment) == ["-Xcc", "-I\(include)"])
    #expect(SwiftPMDriver.curlIncludeFlags(environment: [:]).isEmpty)
    let search = SwiftPMDriver.curlLibrarySearchFlags(environment: environment)
    #if os(Windows)
    #expect(search == ["-Xlinker", "/LIBPATH:\(library)"])
    #else
    #expect(search == ["-Xlinker", "-L", "-Xlinker", library])
    #endif
    #expect(SwiftPMDriver.curlLibrarySearchFlags(environment: [:]).isEmpty)

    let flags = SwiftPMDriver.openSourceFoundationLinkFlags(
      modules: ["Foundation"], destination: Destination(platform: .iOSSimulator), environment: environment)
    #expect(Array(flags.prefix(search.count)) == search)
    guard flags.count > search.count + 1 else {
      Issue.record("curl search path is not followed by -lcurl in \(flags)")
      return
    }
    #expect(flags[search.count] == "-Xlinker")
    #expect(flags[search.count + 1] == "-lcurl")

    let withoutFoundation = SwiftPMDriver.openSourceFoundationLinkFlags(
      modules: [], destination: Destination(platform: .iOSSimulator), environment: environment)
    #expect(withoutFoundation.isEmpty)
  }

  @Test func aggregateArchivesLinkBeforeFoundationSystemLibraries() throws {
    let fixture = try Fixture()
    let foundation = fixture.addFile("libKiosOpenSourceFoundation.a")
    let driver = SwiftPMDriver(console: .quiet)
    let modules = KiosModuleSet(
      directories: [fixture.modules], modules: ["Foundation"], linkerArchives: [foundation])
    let command = try driver.buildCommand(
      for: BuildRequest(package: fixture.root), kiosModules: modules)

    guard let archiveIndex = command.arguments.firstIndex(of: foundation.path) else {
      Issue.record("missing archive in \(command.arguments)")
      return
    }
    #if canImport(Darwin)
    let systemLibrary = "-lcurl"
    #elseif os(Linux) || os(Android)
    let systemLibrary = "-lcurl"
    #elseif os(Windows)
    let systemLibrary = "libcurl.lib"
    #elseif os(WASI)
    let systemLibrary = "-lwasi-emulated-getpid"
    #else
    let systemLibrary = "-lcurl"
    #endif
    guard let libraryIndex = command.arguments.firstIndex(of: systemLibrary) else {
      Issue.record("missing \(systemLibrary) in \(command.arguments)")
      return
    }
    #expect(archiveIndex < libraryIndex)
  }

  @Test func aggregateArchivesLinkInDependencyOrder() throws {
    let fixture = try Fixture()
    let bootstrap = fixture.addFile(KiosPortableImageBootstrap.objectName)
    let fallbacks = fixture.addFile(KiosPortableImageBootstrap.fallbackObjectName)
    let foundation = fixture.addFile("libKiosOpenSourceFoundation.a")
    let frameworks = fixture.addFile("libKiosFrameworkSet.a")
    let driver = SwiftPMDriver(console: .quiet)

    let archives = driver.linkerArchives(in: [fixture.modules])
    #expect(archives == [bootstrap, fallbacks, frameworks, foundation])

    let modules = KiosModuleSet(
      directories: [fixture.modules], modules: [], linkerArchives: archives)
    let command = try driver.buildCommand(
      for: BuildRequest(package: fixture.root), kiosModules: modules)
    let frameworkIndex = command.arguments.firstIndex(of: frameworks.path)
    let foundationIndex = command.arguments.firstIndex(of: foundation.path)
    let bootstrapIndex = command.arguments.firstIndex(of: bootstrap.path)
    #expect(bootstrapIndex != nil)
    #expect(frameworkIndex != nil)
    #expect(foundationIndex != nil)
    if let bootstrapIndex, let frameworkIndex, let foundationIndex {
      #expect(bootstrapIndex < frameworkIndex)
      #expect(frameworkIndex < foundationIndex)
      #expect(command.arguments[bootstrapIndex - 1] == "-Xlinker")
      #expect(command.arguments[frameworkIndex - 1] == "-Xlinker")
      #expect(command.arguments[foundationIndex - 1] == "-Xlinker")
    }
  }

  @Test func kiosCompilationConditionWaitsForReplacementModules() throws {
    let driver = SwiftPMDriver(console: .quiet)
    let command = try driver.buildCommand(
      for: BuildRequest(package: URL(fileURLWithPath: "/tmp/p")),
      kiosModules: KiosModuleSet(directories: [], modules: ["FoodTruckKit"]))

    #expect(!command.arguments.contains("-DKIOS"))
  }

  @Test func supportArtifactsStayOutWhenKiosAliasingIsOff() throws {
    let fixture = try Fixture()
    _ = try fixture.addTool("KSwiftUICoreMacros-tool")
    _ = fixture.addFile("libKiosOpenSourceFoundation.a")
    let driver = SwiftPMDriver(console: .quiet)
    let archives = driver.linkerArchives(in: [fixture.modules])
    let plugins = driver.macroPlugins(in: [fixture.modules])
    let modules = KiosModuleSet(
      directories: [fixture.modules],
      modules: ["Foundation", "FoundationXML"],
      macroPlugins: plugins,
      linkerArchives: archives)
    var request = BuildRequest(package: fixture.root)
    request.kiosAliasing = false

    let command = try driver.buildCommand(for: request, kiosModules: modules)
    #expect(!command.arguments.contains("-load-plugin-executable"))
    #expect(!command.arguments.contains("-DKIOS_OPEN_SOURCE_FOUNDATION"))
    #expect(!command.arguments.contains(fixture.modules.appending(path: "libKiosOpenSourceFoundation.a").path))
  }
}
