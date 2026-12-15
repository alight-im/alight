import Foundation
import Testing
@testable import KCodeCore

@Suite("Swift compiler proxy")
struct SwiftCompilerProxyTests {
  @Test func largeModulesKeepAllSourcesAndCompileWithoutTheIncrementalGraph() throws {
    let driver = ["-module-name", "Scenes", "-incremental", "-c", "-incremental", "-enable-batch-mode"]
    let sources = ["Views/One.swift", "Views/Two.swift", "Windows/Three.swift"]
    let input = driver + sources
    #expect(try SwiftCompilerProxy.boundedIncrementalArguments(input, limit: 3) == input)
    let result = try SwiftCompilerProxy.boundedIncrementalArguments(input, limit: 2)
    #expect(result == ["-module-name", "Scenes", "-c", "-enable-batch-mode"] + sources)
  }

  @Test func sourceListsAreCountedAcrossReadBoundaries() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      do { try FileManager.default.removeItem(at: root) }
      catch { Issue.record("Could not remove source list \(error)") }
    }
    let list = root.appending(path: "sources")
    let sources = (0..<100_000).map { "\"UI Controls/Element\($0).swift\"" }
    try sources.joined(separator: "\n").write(to: list, atomically: true, encoding: .utf8)
    let input = ["-c", "-incremental", "@\(list.path)"]
    let clock = ContinuousClock()
    let start = clock.now
    let result = try SwiftCompilerProxy.boundedIncrementalArguments(input, limit: sources.count - 1)
    let elapsed = start.duration(to: clock.now)
    #expect(result == ["-c", "@\(list.path)"])
    #expect(try SwiftCompilerProxy.boundedIncrementalArguments(input, limit: sources.count) == input)
    print("Inspected", sources.count, "compiler inputs in", elapsed)
  }

  #if !os(Windows)
  @Test func launcherUsesTheCompilerIdentifiedByItsRuntime() throws {
    let launcher = FileManager.default.temporaryDirectory
      .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let swift = launcher.appending(path: "swift")
    let sibling = launcher.appending(path: "swiftc")
    let installed = try #require(ExecutableLocator.find("swift"))
    try FileManager.default.createDirectory(at: launcher, withIntermediateDirectories: true)
    defer {
      do { try FileManager.default.removeItem(at: launcher) }
      catch { Issue.record("Could not remove launcher fixture \(error)") }
    }
    for link in [swift, sibling] {
      try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: installed)
    }
    let compiler = try SwiftCompilerProxy.swiftCompiler(forSwift: swift.path)
    #expect(compiler != sibling.path)
    #expect(FileManager.default.isExecutableFile(atPath: compiler))
  }
  #endif

  /// A toolchain-shaped directory whose compiler exists beside `swift`, so
  /// proxy command construction never has to interrogate the machine's real
  /// toolchain. The test only needs the path resolution, not a compiler run.
  private func fakeToolchainStore() throws -> ToolchainStore {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-proxy-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    let toolchains = root.appending(path: "toolchains", directoryHint: .isDirectory)
    let bin = toolchains
      .appending(path: "Fake.xctoolchain/usr/bin", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    for name in ["swift", "swiftc"] {
      let executable = bin.appending(path: name)
      try Data().write(to: executable)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: executable.path)
    }
    try Data("Fake\n".utf8).write(to: toolchains.appending(path: ToolchainStore.selectionFile))
    return ToolchainStore(directory: toolchains, console: .quiet)
  }

  /// A directory token identifying that a transform is being applied to a
  /// compile which carries the KiOS module set. It does not need to exist:
  /// argument rewriting only compares paths.
  private func targetModuleDirectory() -> URL {
    FileManager.default.temporaryDirectory
      .appending(path: "target-modules", directoryHint: .isDirectory)
  }

  @Test func targetCompilesKeepTheKiosSurfaceAndGetTheDestinationTriple() {
    let modules = FileManager.default.temporaryDirectory
      .appending(path: "target-modules", directoryHint: .isDirectory)
    let transformed = SwiftCompilerProxy.transformArguments(
      [
        "-module-name", "HarmonyApp",
        "-target", "arm64-apple-ios12.0-macabi",
        "-I", modules.path,
        "-DKIOS",
        "-DKIOS_OPEN_SOURCE_FOUNDATION",
        "-module-alias", "SwiftUI=KwiftUI",
        "-typecheck",
      ],
      targetTriple: "arm64-apple-ios27.0-macabi",
      moduleDirectories: [modules])

    #expect(transformed.contains("arm64-apple-ios27.0-macabi"))
    #expect(transformed.contains("-typecheck"))
    #expect(!transformed.contains("arm64-apple-ios12.0-macabi"))
    #expect(transformed.contains(modules.path))
    #expect(transformed.contains("-DKIOS"))
    #expect(transformed.contains("-DKIOS_OPEN_SOURCE_FOUNDATION"))
    #expect(transformed.contains("SwiftUI=KwiftUI"))
  }

  @Test func hostCompilesLoseOnlyTheTargetKiosSurface() {
    let modules = FileManager.default.temporaryDirectory
      .appending(path: "target-modules", directoryHint: .isDirectory)
    let hostInclude = FileManager.default.temporaryDirectory
      .appending(path: "host-include", directoryHint: .isDirectory)
    let transformed = SwiftCompilerProxy.transformArguments(
      [
        "-module-name", "HarmonyErrorHandling",
        "-target", "arm64-apple-macosx26.0",
        "-I", modules.path,
        "-I\(modules.path)/ClangModules/CK/include",
        "-L", modules.path,
        "-fmodule-map-file", "\(modules.path)/ClangModules/CK/include/module.modulemap",
        "-D", "KIOS",
        "-D", "KIOS_OPEN_SOURCE_FOUNDATION",
        "-Xfrontend", "-disable-objc-attr-requires-foundation-module",
        "-Xfrontend", "-import-module", "-Xfrontend", "FoundationNetworking",
        "-import-module", "FoundationXML",
        "-Xfrontend", "-import-module", "-Xfrontend", "Darwin",
        "-module-alias", "SwiftUI=KwiftUI",
        "-Xcc", "-I\(modules.path)/ClangModules/CK/include",
        "-Xcc", "-idirafter", "-Xcc", "\(modules.path)/ClangModules/CK/include",
        "-Xcc", "-DKIOS_OPEN_SOURCE_FOUNDATION",
        "-Xcc", "-fmodule-map-file=\(modules.path)/ClangModules/CK/include/module.modulemap",
        "-Xlinker", "-L", "-Xlinker", modules.path,
        "-Xlinker", "\(modules.path)/libKiosFrameworkSet.a",
        "-Xlinker", "-lc++",
        "-typecheck",
        "-I", hostInclude.path,
      ],
      targetTriple: "arm64-apple-ios27.0-macabi",
      moduleDirectories: [modules])

    #expect(transformed.contains("arm64-apple-macosx26.0"))
    #expect(!transformed.contains(modules.path))
    #expect(!transformed.contains("-DKIOS"))
    #expect(!transformed.contains("-DKIOS_OPEN_SOURCE_FOUNDATION"))
    #expect(!transformed.contains("-disable-objc-attr-requires-foundation-module"))
    #expect(!transformed.contains("FoundationNetworking"))
    #expect(!transformed.contains("FoundationXML"))
    #expect(transformed.contains("Darwin"))
    #expect(!transformed.contains("SwiftUI=KwiftUI"))
    #expect(!transformed.contains("\(modules.path)/libKiosFrameworkSet.a"))
    #expect(!transformed.contains("-fmodule-map-file=\(modules.path)/ClangModules/CK/include/module.modulemap"))
    #expect(!transformed.contains("-I\(modules.path)/ClangModules/CK/include"))
    #expect(!transformed.contains("-idirafter"))
    #expect(!transformed.contains("\(modules.path)/ClangModules/CK/include"))
    #expect(!transformed.contains("-L"))
    #expect(transformed.contains("-lc++"))
    #expect(!transformed.contains("-typecheck"))
    for index in transformed.indices.dropLast() where transformed[index] == "-Xcc" {
      #expect(transformed[transformed.index(after: index)] != "-Xcc")
    }
    #expect(transformed.contains(hostInclude.path))
  }

  @Test func nonAppleHostCompilesLoseDarwinWhileAppleHostCompilesKeepIt() {
    let arguments = [
      "-target", "x86_64-unknown-linux-gnu",
      "-Xfrontend", "-import-module", "-Xfrontend", "Darwin",
      "-import-module", "Darwin",
      "-Xfrontend", "-import-module", "-Xfrontend", "FoundationXML",
    ]

    let nonAppleHost = SwiftCompilerProxy.strippingTargetOnlyArguments(
      arguments, moduleDirectories: [targetModuleDirectory()], hostSupportsDarwinModule: false)
    #expect(!nonAppleHost.contains("Darwin"))
    #expect(!nonAppleHost.contains("FoundationXML"))
    #expect(nonAppleHost.contains("x86_64-unknown-linux-gnu"))

    let appleHost = SwiftCompilerProxy.strippingTargetOnlyArguments(
      arguments, moduleDirectories: [targetModuleDirectory()], hostSupportsDarwinModule: true)
    #expect(appleHost.contains("Darwin"))
    #expect(!appleHost.contains("FoundationXML"))
  }

  @Test func atomicsTargetCompilesDoNotImportFoundationPiecesImplicitly() {
    let transformed = SwiftCompilerProxy.transformArguments(
      [
        "-module-name", "Atomics",
        "-target", "arm64-apple-ios27.0-macabi",
        "-Xfrontend", "-import-module", "-Xfrontend", "FoundationNetworking",
        "-import-module", "FoundationXML",
        "-Xfrontend", "-import-module", "-Xfrontend", "Darwin",
        "-module-alias", "SwiftUI=KwiftUI",
      ],
      targetTriple: "arm64-apple-ios27.0-macabi",
      moduleDirectories: [targetModuleDirectory()])

    #expect(!transformed.contains("FoundationNetworking"))
    #expect(!transformed.contains("FoundationXML"))
    #expect(transformed.contains("Darwin"))
    #expect(transformed.contains("SwiftUI=KwiftUI"))
  }

  @Test func applicationKeepsGeometryAndUIAliases() {
    let transformed = SwiftCompilerProxy.transformArguments(
      [
        "-module-name", "HarmonyApp",
        "-target", "arm64-apple-ios27.0-macabi",
        "-module-alias", "CoreGraphics=KCoreGraphics",
        "-module-alias", "CoreImage=KCoreImage",
        "-module-alias", "ImageIO=KImageIO",
        "-module-alias", "SwiftUI=KwiftUI",
        "-module-alias", "UIKit=KUIKit",
      ],
      targetTriple: "arm64-apple-ios27.0-macabi",
      moduleDirectories: [targetModuleDirectory()])

    #expect(transformed.contains("CoreGraphics=KCoreGraphics"))
    #expect(transformed.contains("CoreImage=KCoreImage"))
    #expect(transformed.contains("ImageIO=KImageIO"))
    #expect(transformed.contains("SwiftUI=KwiftUI"))
    #expect(transformed.contains("UIKit=KUIKit"))
  }

  @Test func cryptoCannotAliasCryptoKitToItself() {
    let transformed = SwiftCompilerProxy.transformArguments(
      [
        "-module-name", "Crypto",
        "-target", "arm64-apple-ios27.0-macabi",
        "-module-alias", "CryptoKit=Crypto",
        "-module-alias", "SwiftUI=KwiftUI",
      ],
      targetTriple: "arm64-apple-ios27.0-macabi",
      moduleDirectories: [targetModuleDirectory()])

    #expect(!transformed.contains("CryptoKit=Crypto"))
    #expect(transformed.contains("SwiftUI=KwiftUI"))
  }

  @Test func dependencyCompilesReceiveTheirMissingCoreFoundationAndSecurityImports() {
    let x509 = SwiftCompilerProxy.transformArguments(
      [
        "-module-name", "X509",
        "-target", "arm64-apple-ios27.0-macabi",
        "-DKIOS_OPEN_SOURCE_FOUNDATION",
        "-module-alias", "Security=KSecurity",
      ],
      targetTriple: "arm64-apple-ios27.0-macabi",
      moduleDirectories: [targetModuleDirectory()])

    #expect(Array(x509.suffix(8)) == [
      "-Xfrontend", "-import-module", "-Xfrontend", "CoreFoundation",
      "-Xfrontend", "-import-module", "-Xfrontend", "Security",
    ])

    let swiftTLS = SwiftCompilerProxy.transformArguments(
      [
        "-module-name", "SwiftTLS",
        "-target", "arm64-apple-ios27.0-macabi",
        "-DKIOS_OPEN_SOURCE_FOUNDATION",
        "-module-alias", "Security=KSecurity",
      ],
      targetTriple: "arm64-apple-ios27.0-macabi",
      moduleDirectories: [targetModuleDirectory()])
    #expect(Array(swiftTLS.suffix(4)) == ["-Xfrontend", "-import-module", "-Xfrontend", "Security"])

    let nioQUIC = SwiftCompilerProxy.transformArguments(
      [
        "-module-name", "NIOQUIC",
        "-target", "arm64-apple-ios27.0-macabi",
        "-DKIOS_OPEN_SOURCE_FOUNDATION",
      ],
      targetTriple: "arm64-apple-ios27.0-macabi",
      moduleDirectories: [targetModuleDirectory()])
    #expect(Array(nioQUIC.suffix(4)) == ["-Xfrontend", "-import-module", "-Xfrontend", "CoreFoundation"])
  }

  @Test func dependencyImportsRequireTheModuleSurfaceAndAreNotDuplicated() {
    let appleSecurity = SwiftCompilerProxy.transformArguments(
      [
        "-module-name", "SwiftTLS",
        "-target", "arm64-apple-ios27.0-macabi",
        "-DKIOS_OPEN_SOURCE_FOUNDATION",
      ],
      targetTriple: "arm64-apple-ios27.0-macabi",
      moduleDirectories: [targetModuleDirectory()])
    #expect(Array(appleSecurity.suffix(4)) == ["-Xfrontend", "-import-module", "-Xfrontend", "Security"])

    let noSecurityModule = SwiftCompilerProxy.transformArguments(
      [
        "-module-name", "SwiftTLS",
        "-target", "x86_64-unknown-linux-gnu",
        "-DKIOS_OPEN_SOURCE_FOUNDATION",
      ],
      targetTriple: "x86_64-unknown-linux-gnu",
      moduleDirectories: [targetModuleDirectory()])
    #expect(!noSecurityModule.contains("Security"))

    let existingImport = SwiftCompilerProxy.transformArguments(
      [
        "-module-name", "SwiftNetwork",
        "-target", "arm64-apple-ios27.0-macabi",
        "-Xfrontend", "-import-module", "-Xfrontend", "Security",
        "-module-alias", "Security=KSecurity",
      ],
      targetTriple: "arm64-apple-ios27.0-macabi",
      moduleDirectories: [targetModuleDirectory()])
    #expect(existingImport.filter { $0 == "Security" }.count == 1)

    let noOpenSourceFoundation = SwiftCompilerProxy.transformArguments(
      [
        "-module-name", "NIOQUIC",
        "-target", "arm64-apple-ios27.0-macabi",
      ],
      targetTriple: "arm64-apple-ios27.0-macabi",
      moduleDirectories: [targetModuleDirectory()])
    #expect(!noOpenSourceFoundation.contains("CoreFoundation"))
  }

  @Test func hostCompilesDoNotReceiveTargetDependencyImports() {
    let transformed = SwiftCompilerProxy.transformArguments(
      [
        "-module-name", "SwiftTLS",
        "-target", "arm64-apple-macosx26.0",
        "-DKIOS_OPEN_SOURCE_FOUNDATION",
        "-module-alias", "Security=KSecurity",
      ],
      targetTriple: "arm64-apple-ios27.0-macabi",
      moduleDirectories: [targetModuleDirectory()])

    #expect(!transformed.contains("Security"))
    #expect(!transformed.contains("Security=KSecurity"))
  }

  @Test func hostModuleBuildsApplyDependencyTransformsWithoutATargetTriple() {
    let transformed = SwiftCompilerProxy.transformArguments(
      [
        "-module-name", "SwiftTLS",
        "-DKIOS_OPEN_SOURCE_FOUNDATION",
        "-module-alias", "Security=KSecurity",
      ],
      targetTriple: nil,
      moduleDirectories: [targetModuleDirectory()])

    #expect(Array(transformed.suffix(4)) == ["-Xfrontend", "-import-module", "-Xfrontend", "Security"])
  }

  @Test func destinationCompilationWithoutAKiosModuleSetDoesNotInjectDependencyImports() {
    let transformed = SwiftCompilerProxy.transformArguments(
      [
        "-module-name", "SwiftTLS",
        "-target", "arm64-apple-ios27.0-macabi",
      ],
      targetTriple: "arm64-apple-ios27.0-macabi",
      moduleDirectories: [])

    #expect(!transformed.contains("Security"))
  }

  @Test func hostSDKRaisesOlderTargetsWithoutRewritingToolsOrNewerClients() {
    let directory = targetModuleDirectory()
    let alias = ["-module-alias", "SwiftUI=KwiftUI"]
    let flags = ["-target", "arm64-apple-macos15.0", "-I", directory.path] + alias
    let client = SwiftCompilerProxy.transformArguments(
      flags, targetTriple: nil, moduleDirectories: [directory])
    #expect(client.contains("arm64-apple-macosx" + Platform.macOS.defaultOSVersion))
    #expect(client.contains("SwiftUI=KwiftUI"))
    let newer = ["-target", "x86_64-apple-macosx99.0"] + alias
    #expect(SwiftCompilerProxy.transformArguments(
      newer, targetTriple: nil, moduleDirectories: [directory]) == newer)
    let tool = SwiftCompilerProxy.transformArguments(
      flags + ["-output-file-map", "debug/Parser-tool.build/output-file-map.json"],
      targetTriple: nil, moduleDirectories: [directory])
    #expect(tool.contains(flags[1]))
    #expect(!tool.contains("SwiftUI=KwiftUI"))
    #expect(!tool.contains(directory.path))
  }

  @Test func tripleShapesIgnoreOperatingSystemVersionsButNotArchitectures() {
    #expect(SwiftCompilerProxy.sameTripleShape(
      "arm64-apple-ios12.0-macabi", "arm64-apple-ios27.0-macabi"))
    #expect(!SwiftCompilerProxy.sameTripleShape(
      "x86_64-apple-ios12.0-simulator", "arm64-apple-ios27.0-simulator"))
    #expect(SwiftCompilerProxy.sameTripleShape(
      "arm64-apple-macosx12.0", "arm64-apple-macosx27.0"))
  }

  @Test func destinationBuildCommandsCarryTheProxyEnvironment() throws {
    var request = BuildRequest(package: FileManager.default.temporaryDirectory)
    request.destination = Destination(platform: .macCatalyst)
    request.buildSystem = .swiftbuild
    let modules = FileManager.default.temporaryDirectory
      .appending(path: "target-modules", directoryHint: .isDirectory)
    let command = try SwiftPMDriver(store: fakeToolchainStore(), console: .quiet).buildCommand(
      for: request,
      kiosModules: KiosModuleSet(directories: [modules], modules: ["KwiftUI"]))

    #expect(command.environment["SWIFT_EXEC"]?.isEmpty == false)
    #expect(command.environment[SwiftCompilerProxy.activationVariable] == "1")
    #expect(command.environment[SwiftCompilerProxy.targetTripleVariable] == "arm64-apple-ios27.0-macabi")
    #expect(command.environment[SwiftCompilerProxy.moduleDirectoryCountVariable] == "1")
    #expect(command.environment[SwiftCompilerProxy.moduleDirectoryVariable(0)] == modules.path)
    #expect(command.environment[SwiftCompilerProxy.realCompilerVariable]?.contains("swiftc") == true)
  }

  #if !os(Windows)
  @Test func aBrokenCompilerProxyLinkIsReplaced() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-broken-proxy-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let proxyDirectory = root.appending(path: "CompilerProxy", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: proxyDirectory, withIntermediateDirectories: true)
    let proxy = proxyDirectory.appending(path: "swiftc")
    try FileManager.default.createSymbolicLink(
      at: proxy, withDestinationURL: root.appending(path: "removed-kcode"))

    var request = BuildRequest(package: FileManager.default.temporaryDirectory)
    request.destination = Destination(platform: .macCatalyst)
    request.buildSystem = .swiftbuild
    request.derivedData = root
    let command = try SwiftPMDriver(store: fakeToolchainStore(), console: .quiet).buildCommand(
      for: request,
      kiosModules: KiosModuleSet(directories: [targetModuleDirectory()], modules: ["KwiftUI"]))

    #expect(command.environment["SWIFT_EXEC"] == proxy.path)
    #expect(FileManager.default.isExecutableFile(atPath: proxy.path))
  }
  #endif

  @Test func hostBuildsWithModulesUseTheProxyAndModulelessSwiftBuildsStayDirect() throws {
    let modules = FileManager.default.temporaryDirectory
      .appending(path: "target-modules", directoryHint: .isDirectory)
    let driver = SwiftPMDriver(store: try fakeToolchainStore(), console: .quiet)

    let host = try driver.buildCommand(
      for: BuildRequest(package: FileManager.default.temporaryDirectory),
      kiosModules: KiosModuleSet(directories: [modules], modules: ["KwiftUI"]))
    #expect(host.environment["SWIFT_EXEC"]?.isEmpty == false)
    #expect(host.environment[SwiftCompilerProxy.targetTripleVariable] == "")
    #expect(host.arguments.contains("SwiftUI=KwiftUI"))
    #expect(host.arguments.contains(BuildSystem.native.rawValue))
    #expect(!host.arguments.contains("-enable-library-evolution"))

    var crossWithoutModules = BuildRequest(package: FileManager.default.temporaryDirectory)
    crossWithoutModules.destination = Destination(platform: .macCatalyst)
    crossWithoutModules.buildSystem = .swiftbuild
    let direct = try driver.buildCommand(for: crossWithoutModules, kiosModules: .none)
    #expect(direct.environment["SWIFT_EXEC"] == nil)

    crossWithoutModules.buildSystem = .native
    let native = try driver.buildCommand(for: crossWithoutModules, kiosModules: .none)
    #expect(native.environment["SWIFT_EXEC"]?.isEmpty == false)
  }
}
