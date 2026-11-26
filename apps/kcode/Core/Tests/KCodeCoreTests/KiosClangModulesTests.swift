import Foundation
import Testing
@testable import KCodeCore

@Suite("KiOS Clang modules")
struct KiosClangModulesTests {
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
      let header = header ?? "\(target).h"
      let include = package.appending(
        path: "Sources/\(target)/include", directoryHint: .isDirectory)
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
    #expect(command.arguments.contains("-I\(copiedInclude.path)"))
    let testCommand = try driver.testCommand(
      for: BuildRequest(package: fixture.package),
      kiosModules: KiosModuleSet(directories: [modules], modules: []))
    #expect(testCommand.arguments.contains("-fmodule-map-file=\(copiedMap.path)"))
    let runCommand = try driver.runCommand(
      for: BuildRequest(package: fixture.package),
      kiosModules: KiosModuleSet(directories: [modules], modules: []))
    #expect(runCommand.arguments.contains("-fmodule-map-file=\(copiedMap.path)"))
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
