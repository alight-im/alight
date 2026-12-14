import Foundation
import Testing
@testable import KCodeCore

@Suite("KiOS Clang modules")
struct KiosClangModulesTests {
  @Test func moduleSearchPathsReachOnlyTheSwiftImporter() {
    let directory = FileManager.default.temporaryDirectory.appending(path: "KosC/include")
    let module = KiosClangModule(
      name: "KosC", includeDirectory: directory, moduleMap: directory.appending(path: "module.modulemap"))
    let flags = KiosClangModules.flags(for: [module])
    let forwarded = flags.indices.dropLast().filter { flags[$0] == "-Xswiftc" }.map { flags[$0 + 1] }
    #expect(forwarded.contains("-idirafter"))
    #expect(forwarded.contains(directory.path))
    for index in flags.indices where flags[index] == "-Xcc" {
      #expect(index > 0 && flags[index - 1] == "-Xswiftc")
    }
  }

  @Test func interfaceVerificationFindsGeneratedAndRelativeMaps() throws {
    let fixture = try Fixture()
    let headers = fixture.package.appending(path: "Sources/CGenerated/include", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: headers, withIntermediateDirectories: true)
    let header = headers.appending(path: "CGenerated.h")
    try Data("void probe(void);\n".utf8).write(to: header)
    let generated = fixture.root.appending(path: "CGenerated.modulemap")
    try Data("module CGenerated { umbrella header \"\(header.path)\" export * }\n".utf8)
      .write(to: generated)
    let local = try fixture.addIncludeTree("CLocal")
    let modules = [
      KiosClangModule(name: "CGenerated", includeDirectory: headers, moduleMap: generated),
      KiosClangModule(name: "CLocal", includeDirectory: local, moduleMap: local.appending(path: "module.modulemap")),
    ]
    let flags = try KiosClangModules.interfaceSearchFlags(for: modules, scratchDirectory: fixture.root)
    let root = URL(fileURLWithPath: try #require(flags.last))
    for module in modules {
      let lookup = root.appending(path: "\(module.name)/module.modulemap")
      #expect(try Data(contentsOf: lookup) == Data(contentsOf: module.moduleMap))
    }
    #expect(!FileManager.default.fileExists(atPath: headers.appending(path: "module.modulemap").path))
  }

  /// A throwaway tree with one framework package.
  struct Fixture {
    let root: URL
    let package: URL

    init() throws {
      root = FileManager.default.temporaryDirectory
        .appending(path: "kcode-clang-modules-\(UUID().uuidString)", directoryHint: .isDirectory)
      package = root.appending(path: "kios/KExample", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
      try Data("// swift-tools-version: 6.4\nimport PackageDescription\n".utf8)
        .write(to: package.appending(path: "Package.swift"))
    }

    /// Adds a conventional C target include tree to the package.
    @discardableResult
    func addIncludeTree(_ target: String, header: String? = nil) throws -> URL {
      try addInterfaceTree(target, child: "include", header: header)
    }

    /// Adds a Swift target's non-conventional underlying interface tree.
    @discardableResult
    func addUnderlyingTree(_ target: String, header: String? = nil) throws -> URL {
      try addInterfaceTree(target, child: "Underlying", header: header)
    }

    /// Adds public headers of a C target whose module map SwiftPM must
    /// generate because the source tree does not carry one.
    @discardableResult
    func addPublicHeaders(_ target: String, header: String? = nil) throws -> URL {
      let header = header ?? "\(target).h"
      let include = package.appending(
        path: "Sources/\(target)/include", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: include, withIntermediateDirectories: true)
      try Data("// \(target) public interface\n".utf8)
        .write(to: include.appending(path: header))
      return include
    }

    /// Adds the interface tree `child` of `target`, with its module map and
    /// umbrella header.
    @discardableResult
    private func addInterfaceTree(_ target: String, child: String, header: String?) throws -> URL {
      let header = header ?? "\(target).h"
      let include = package.appending(
        path: "Sources/\(target)/\(child)", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: include, withIntermediateDirectories: true)
      try Data("""
        module \(target) {
            header "\(header)"
            export *
        }

        """.utf8).write(to: include.appending(path: "module.modulemap"))
      try Data("// \(target) public interface\n".utf8)
        .write(to: include.appending(path: header))
      return include
    }
  }

  @Test func installCopiesTheIncludeTreeAndTheBuildPassesItToClang() throws {
    let fixture = try Fixture()
    let sourceInclude = try fixture.addIncludeTree("CKhronosVulkan")
    let nested = sourceInclude.appending(path: "vulkan", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try Data("#define VK_TEST 1\n".utf8).write(to: nested.appending(path: "vulkan_core.h"))

    let modules = fixture.root.appending(path: "sdk/usr/lib/kios", directoryHint: .isDirectory)
    try KiosClangModules.install(packages: [fixture.package], into: modules)

    let copiedInclude = modules.appending(
      path: "ClangModules/CKhronosVulkan/include", directoryHint: .isDirectory)
    let copiedMap = copiedInclude.appending(path: "module.modulemap")
    #expect(FileManager.default.fileExists(atPath: copiedMap.path))
    #expect(
      try String(contentsOf: copiedInclude.appending(path: "vulkan/vulkan_core.h"), encoding: .utf8)
        == "#define VK_TEST 1\n")

    let driver = SwiftPMDriver(console: .quiet)
    let command = try driver.buildCommand(
      for: BuildRequest(package: fixture.package),
      kiosModules: KiosModuleSet(directories: [modules], modules: []))
    #expect(command.arguments.contains("-fmodule-map-file=\(copiedMap.path)"))
    #expect(command.arguments.contains(copiedInclude.path))
    #expect(!command.arguments.contains("-I\(copiedInclude.path)"))
    let testCommand = try driver.testCommand(
      for: BuildRequest(package: fixture.package),
      kiosModules: KiosModuleSet(directories: [modules], modules: []))
    #expect(testCommand.arguments.contains("-fmodule-map-file=\(copiedMap.path)"))
    let runCommand = try driver.runCommand(
      for: BuildRequest(package: fixture.package),
      kiosModules: KiosModuleSet(directories: [modules], modules: []))
    #expect(runCommand.arguments.contains("-fmodule-map-file=\(copiedMap.path)"))
  }

  @Test func installCopiesASwiftTargetsUnderlyingInterfaceTree() throws {
    let fixture = try Fixture()
    try fixture.addUnderlyingTree("KSecurity")

    let modules = fixture.root.appending(path: "sdk/usr/lib/kios", directoryHint: .isDirectory)
    try KiosClangModules.install(packages: [fixture.package], into: modules)

    let copiedInclude = modules.appending(
      path: "ClangModules/KSecurity/include", directoryHint: .isDirectory)
    let copiedMap = copiedInclude.appending(path: "module.modulemap")
    #expect(FileManager.default.fileExists(atPath: copiedMap.path))
    #expect(FileManager.default.fileExists(
      atPath: copiedInclude.appending(path: "KSecurity.h").path))

    let command = try SwiftPMDriver(console: .quiet).buildCommand(
      for: BuildRequest(package: fixture.package),
      kiosModules: KiosModuleSet(directories: [modules], modules: []))
    #expect(command.arguments.contains("-fmodule-map-file=\(copiedMap.path)"))
    #expect(command.arguments.contains(copiedInclude.path))
    #expect(!command.arguments.contains("-I\(copiedInclude.path)"))
  }

  @Test func nativeBuildsGeneratedTargetMapIsStagedWithoutCheckoutPaths() throws {
    let fixture = try Fixture()
    let sourceInclude = try fixture.addPublicHeaders("KBackBoardServicesCF")
    let products = fixture.root.appending(
      path: "scratch/arm64-apple-macosx/debug", directoryHint: .isDirectory)
    let targetBuild = products.appending(
      path: "KBackBoardServicesCF.build", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: targetBuild, withIntermediateDirectories: true)
    let header = sourceInclude.appending(path: "KBackBoardServicesCF.h").path
    try Data("""
      module KBackBoardServicesCF {
          umbrella header "\(header)"
          export *
      }

      """.utf8).write(to: targetBuild.appending(path: "module.modulemap"))

    let modules = fixture.root.appending(path: "sdk/usr/lib/kios", directoryHint: .isDirectory)
    try KiosClangModules.install(packages: [fixture.package], into: modules)
    try KiosClangModules.installGenerated(
      packages: [fixture.package],
      scratchDirectory: fixture.root.appending(path: "scratch", directoryHint: .isDirectory),
      productsDirectory: products,
      buildSystem: .native,
      configuration: .debug,
      destination: nil,
      into: modules)

    let copiedInclude = modules.appending(
      path: "ClangModules/KBackBoardServicesCF/include", directoryHint: .isDirectory)
    let copiedMap = copiedInclude.appending(path: "module.modulemap")
    let stagedMap = try String(contentsOf: copiedMap, encoding: .utf8)
    #expect(stagedMap.contains("umbrella header \"KBackBoardServicesCF.h\""))
    #expect(!stagedMap.contains(fixture.package.path))
    #expect(FileManager.default.fileExists(
      atPath: copiedInclude.appending(path: "KBackBoardServicesCF.h").path))

    let command = try SwiftPMDriver(console: .quiet).buildCommand(
      for: BuildRequest(package: fixture.package),
      kiosModules: KiosModuleSet(directories: [modules], modules: []))
    #expect(command.arguments.contains("-fmodule-map-file=\(copiedMap.path)"))
  }

  @Test func swiftBuildGeneratedTargetMapUsesTheMacCatalystIntermediateFolder() throws {
    let fixture = try Fixture()
    let sourceInclude = try fixture.addPublicHeaders("KFrontBoardPlatform")
    let scratch = fixture.root.appending(path: "scratch", directoryHint: .isDirectory)
    let generatedRoot = scratch.appending(
      path: "out/Intermediates.noindex/GeneratedModuleMaps-maccatalyst",
      directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: generatedRoot, withIntermediateDirectories: true)
    let header = sourceInclude.appending(path: "KFrontBoardPlatform.h").path
    try Data("""
      module KFrontBoardPlatform {
          umbrella header "\(header)"
          export *
      }

      """.utf8).write(to: generatedRoot.appending(path: "KFrontBoardPlatform.modulemap"))

    let modules = fixture.root.appending(path: "sdk/usr/lib/kios", directoryHint: .isDirectory)
    try KiosClangModules.installGenerated(
      packages: [fixture.package],
      scratchDirectory: scratch,
      productsDirectory: scratch.appending(path: "out/Products/Debug-maccatalyst"),
      buildSystem: .swiftbuild,
      configuration: .debug,
      destination: Destination(specifier: "platform=macOS,variant=Mac Catalyst"),
      into: modules)

    let copiedMap = modules.appending(
      path: "ClangModules/KFrontBoardPlatform/include/module.modulemap")
    let stagedMap = try String(contentsOf: copiedMap, encoding: .utf8)
    #expect(stagedMap.contains("umbrella header \"KFrontBoardPlatform.h\""))
    #expect(!stagedMap.contains(fixture.package.path))
  }

  @Test func foundationICUGeneratedUmbrellaIsCopiedIntoTheModuleSet() throws {
    let fixture = try Fixture()
    let scratch = fixture.root.appending(path: "scratch", directoryHint: .isDirectory)
    let umbrella = scratch.appending(
      path: "checkouts/swift-foundation-icu/icuSources/include", directoryHint: .isDirectory)
    let unicode = umbrella.appending(path: "unicode", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: unicode, withIntermediateDirectories: true)
    try Data("#define U_ICU_TEST 1\n".utf8)
      .write(to: unicode.appending(path: "utypes.h"))
    let generatedRoot = scratch.appending(
      path: "out/Intermediates.noindex/GeneratedModuleMaps", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: generatedRoot, withIntermediateDirectories: true)
    try Data("""
      module _FoundationICU {
      umbrella "\(umbrella.path)"
      export *
      }

      """.utf8).write(to: generatedRoot.appending(path: "_FoundationICU.modulemap"))

    let modules = fixture.root.appending(path: "sdk/usr/lib/kios", directoryHint: .isDirectory)
    try KiosClangModules.installFoundationICU(
      scratchDirectory: scratch,
      productsDirectory: scratch.appending(path: "out/Products/Debug", directoryHint: .isDirectory),
      buildSystem: .swiftbuild,
      configuration: .debug,
      destination: nil,
      into: modules)

    let copiedInclude = modules.appending(
      path: "ClangModules/_FoundationICU/include", directoryHint: .isDirectory)
    let copiedMap = copiedInclude.appending(path: "module.modulemap")
    let stagedMap = try String(contentsOf: copiedMap, encoding: .utf8)
    #expect(stagedMap.contains("umbrella \".\""))
    #expect(!stagedMap.contains(scratch.path))
    #expect(
      try String(contentsOf: copiedInclude.appending(path: "unicode/utypes.h"), encoding: .utf8)
        == "#define U_ICU_TEST 1\n")

    let command = try SwiftPMDriver(console: .quiet).buildCommand(
      for: BuildRequest(package: fixture.package),
      kiosModules: KiosModuleSet(directories: [modules], modules: []))
    #expect(command.arguments.contains("-fmodule-map-file=\(copiedMap.path)"))
    #expect(command.arguments.contains(copiedInclude.path))
    #expect(!command.arguments.contains("-I\(copiedInclude.path)"))
  }

  @Test func sqliteShimUsesThePlatformHeaderAndIsPassedToClang() throws {
    let fixture = try Fixture()
    let modules = fixture.root.appending(path: "sdk/usr/lib/kios", directoryHint: .isDirectory)
    try KiosClangModules.installSQLiteShim(into: modules)

    let copiedInclude = modules.appending(
      path: "ClangModules/SQLite3/include", directoryHint: .isDirectory)
    let copiedMap = copiedInclude.appending(path: "module.modulemap")
    let stagedMap = try String(contentsOf: copiedMap, encoding: .utf8)
    #expect(stagedMap.contains("header <sqlite3.h>"))
    #expect(!stagedMap.contains("header \"/"))

    let command = try SwiftPMDriver(console: .quiet).buildCommand(
      for: BuildRequest(package: fixture.package),
      kiosModules: KiosModuleSet(directories: [modules], modules: []))
    #expect(command.arguments.contains("-fmodule-map-file=\(copiedMap.path)"))
    #expect(command.arguments.contains(copiedInclude.path))
    #expect(!command.arguments.contains("-I\(copiedInclude.path)"))
  }

  @Test func generatedUmbrellaDirectoryIsStagedRelativeToTheCopiedHeaders() throws {
    let fixture = try Fixture()
    let sourceInclude = try fixture.addPublicHeaders(
      "_InstructionCounter", header: "InstructionsExecuted.h")
    let products = fixture.root.appending(
      path: "scratch/arm64-apple-macosx/debug", directoryHint: .isDirectory)
    let targetBuild = products.appending(
      path: "_InstructionCounter.build", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: targetBuild, withIntermediateDirectories: true)
    try Data("""
      module _InstructionCounter {
          umbrella "\(sourceInclude.path)"
          export *
      }

      """.utf8).write(to: targetBuild.appending(path: "module.modulemap"))

    let modules = fixture.root.appending(path: "sdk/usr/lib/kios", directoryHint: .isDirectory)
    try KiosClangModules.installGenerated(
      packages: [fixture.package],
      scratchDirectory: fixture.root.appending(path: "scratch", directoryHint: .isDirectory),
      productsDirectory: products,
      buildSystem: .native,
      configuration: .debug,
      destination: nil,
      into: modules)

    let copiedMap = modules.appending(
      path: "ClangModules/_InstructionCounter/include/module.modulemap")
    let stagedMap = try String(contentsOf: copiedMap, encoding: .utf8)
    #expect(stagedMap.contains("umbrella \".\""))
    #expect(!stagedMap.contains(fixture.package.path))
    #expect(FileManager.default.fileExists(
      atPath: modules.appending(
        path: "ClangModules/_InstructionCounter/include/InstructionsExecuted.h").path))
  }

  @Test func clangModulePackagesIncludeVendoredPackagesOnlyWithKFoundation() throws {
    let fixture = try Fixture()
    let thirdParty = fixture.root.appending(path: "kios/ThirdParty", directoryHint: .isDirectory)
    let foundation = thirdParty.appending(path: "swift-foundation", directoryHint: .isDirectory)
    let corelibs = thirdParty.appending(
      path: "swift-corelibs-foundation", directoryHint: .isDirectory)
    for package in [foundation, corelibs] {
      try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
      try Data("// swift-tools-version: 6.4\nimport PackageDescription\n".utf8)
        .write(to: package.appending(path: "Package.swift"))
    }
    try FileManager.default.createDirectory(
      at: thirdParty.appending(path: "not-a-package", directoryHint: .isDirectory),
      withIntermediateDirectories: true)

    let tree = try #require(KiosTree(at: fixture.root.appending(path: "kios", directoryHint: .isDirectory)))
    let narrow = try tree.clangModulePackages(built: ["KExample"])
    #expect(narrow.contains(fixture.package))
    #expect(!narrow.contains(foundation))
    #expect(!narrow.contains(corelibs))

    let withFoundation = try tree.clangModulePackages(built: ["KExample", "KFoundation"])
    #expect(withFoundation.contains(fixture.package))
    #expect(withFoundation.contains(foundation))
    #expect(withFoundation.contains(corelibs))
    #expect(!withFoundation.contains(thirdParty.appending(path: "not-a-package")))
  }

  @Test func reinstallRemovesClangModulesNoLongerInTheTree() throws {
    let fixture = try Fixture()
    try fixture.addIncludeTree("COld")
    let modules = fixture.root.appending(path: "sdk/usr/lib/kios", directoryHint: .isDirectory)

    try KiosClangModules.install(packages: [fixture.package], into: modules)
    #expect(FileManager.default.fileExists(
      atPath: modules.appending(path: "ClangModules/COld/include/module.modulemap").path))

    try KiosClangModules.install(packages: [], into: modules)
    #expect(!FileManager.default.fileExists(
      atPath: modules.appending(path: "ClangModules").path))
  }

  @Test func firstModuleDirectoryWinsWhenTwoCopiesHaveTheSameName() throws {
    let fixture = try Fixture()
    let first = fixture.root.appending(path: "first", directoryHint: .isDirectory)
    let second = fixture.root.appending(path: "second", directoryHint: .isDirectory)
    for directory in [first, second] {
      let include = directory.appending(
        path: "ClangModules/CShared/include", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: include, withIntermediateDirectories: true)
      try Data("module CShared { header \"CShared.h\" export * }\n".utf8)
        .write(to: include.appending(path: "module.modulemap"))
    }

    let modules = try KiosClangModules.modules(in: [first, second])
    #expect(modules.count == 1)
    #expect(modules.first?.moduleMap.path.hasPrefix(first.path) == true)
  }
}
