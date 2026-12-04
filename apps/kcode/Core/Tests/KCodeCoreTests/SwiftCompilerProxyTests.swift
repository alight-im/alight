import Foundation
import Testing
@testable import KCodeCore

@Suite("Swift compiler proxy")
struct SwiftCompilerProxyTests {
  @Test func targetCompilesKeepTheKiosSurfaceAndGetTheDestinationTriple() {
    let modules = FileManager.default.temporaryDirectory
      .appending(path: "target-modules", directoryHint: .isDirectory)
    let transformed = SwiftCompilerProxy.transformArguments(
      [
        "-module-name", "HarmonyApp",
        "-target", "arm64-apple-ios12.0-macabi",
        "-I", modules.path,
        "-DKIOS_OPEN_SOURCE_FOUNDATION",
        "-module-alias", "SwiftUI=KwiftUI",
      ],
      targetTriple: "arm64-apple-ios27.0-macabi",
      moduleDirectories: [modules])

    #expect(transformed.contains("arm64-apple-ios27.0-macabi"))
    #expect(!transformed.contains("arm64-apple-ios12.0-macabi"))
    #expect(transformed.contains(modules.path))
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
        "-DKIOS_OPEN_SOURCE_FOUNDATION",
        "-Xfrontend", "-import-module", "-Xfrontend", "FoundationNetworking",
        "-import-module", "FoundationXML",
        "-Xfrontend", "-import-module", "-Xfrontend", "Darwin",
        "-module-alias", "SwiftUI=KwiftUI",
        "-Xcc", "-I\(modules.path)/ClangModules/CK/include",
        "-Xcc", "-fmodule-map-file=\(modules.path)/ClangModules/CK/include/module.modulemap",
        "-Xlinker", "-L", "-Xlinker", modules.path,
        "-Xlinker", "\(modules.path)/libKiosFrameworkSet.a",
        "-Xlinker", "-lc++",
        "-I", hostInclude.path,
      ],
      targetTriple: "arm64-apple-ios27.0-macabi",
      moduleDirectories: [modules])

    #expect(transformed.contains("arm64-apple-macosx26.0"))
    #expect(!transformed.contains(modules.path))
    #expect(!transformed.contains("-DKIOS_OPEN_SOURCE_FOUNDATION"))
    #expect(!transformed.contains("FoundationNetworking"))
    #expect(!transformed.contains("FoundationXML"))
    #expect(transformed.contains("Darwin"))
    #expect(!transformed.contains("SwiftUI=KwiftUI"))
    #expect(!transformed.contains("\(modules.path)/libKiosFrameworkSet.a"))
    #expect(!transformed.contains("-fmodule-map-file=\(modules.path)/ClangModules/CK/include/module.modulemap"))
    #expect(!transformed.contains("-I\(modules.path)/ClangModules/CK/include"))
    #expect(!transformed.contains("-L"))
    #expect(transformed.contains("-lc++"))
    #expect(transformed.contains(hostInclude.path))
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
    let command = try SwiftPMDriver(console: .quiet).buildCommand(
      for: request,
      kiosModules: KiosModuleSet(directories: [modules], modules: ["KwiftUI"]))

    #expect(command.environment["SWIFT_EXEC"]?.isEmpty == false)
    #expect(command.environment[SwiftCompilerProxy.activationVariable] == "1")
    #expect(command.environment[SwiftCompilerProxy.targetTripleVariable] == "arm64-apple-ios27.0-macabi")
    #expect(command.environment[SwiftCompilerProxy.moduleDirectoryCountVariable] == "1")
    #expect(command.environment[SwiftCompilerProxy.moduleDirectoryVariable(0)] == modules.path)
    #expect(command.environment[SwiftCompilerProxy.realCompilerVariable]?.contains("swiftc") == true)
  }

  @Test func hostBuildsAndModulelessSwiftBuildsStayDirect() throws {
    let modules = FileManager.default.temporaryDirectory
      .appending(path: "target-modules", directoryHint: .isDirectory)
    let driver = SwiftPMDriver(console: .quiet)

    let host = try driver.buildCommand(
      for: BuildRequest(package: FileManager.default.temporaryDirectory),
      kiosModules: KiosModuleSet(directories: [modules], modules: ["KwiftUI"]))
    #expect(host.environment["SWIFT_EXEC"] == nil)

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
