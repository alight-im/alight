import Foundation
import Testing
@testable import KCodeCore

@Suite("KiOS linked executable invalidation")
struct KiosLinkedExecutableInvalidationTests {
  @Test func newerArchiveRemovesTheExecutable() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-linked-invalidation-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
    let executable = root.appending(path: "Harmony")
    let archive = root.appending(path: "libKiosFrameworkSet.a")
    try Data("executable".utf8).write(to: executable)
    try Data("archive".utf8).write(to: archive)
    let old = Date(timeIntervalSince1970: 1_000)
    let new = Date(timeIntervalSince1970: 2_000)
    try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: executable.path)
    try FileManager.default.setAttributes([.modificationDate: new], ofItemAtPath: archive.path)
    var reports: [String] = []

    let removed = try KiosLinkedExecutableInvalidation.removeStaleExecutable(
      named: "Harmony", in: root, linkerArchives: [archive], report: { reports.append($0) })

    #expect(removed)
    #expect(!FileManager.default.fileExists(atPath: executable.path))
    #expect(reports.count == 1)
  }

  @Test func olderArchivesKeepTheExecutable() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-linked-invalidation-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
    let executable = root.appending(path: "Harmony")
    let archive = root.appending(path: "libKiosFrameworkSet.a")
    try Data("executable".utf8).write(to: executable)
    try Data("archive".utf8).write(to: archive)
    let old = Date(timeIntervalSince1970: 1_000)
    let new = Date(timeIntervalSince1970: 2_000)
    try FileManager.default.setAttributes([.modificationDate: new], ofItemAtPath: executable.path)
    try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: archive.path)

    let removed = try KiosLinkedExecutableInvalidation.removeStaleExecutable(
      named: "Harmony", in: root, linkerArchives: [archive])

    #expect(!removed)
    #expect(FileManager.default.fileExists(atPath: executable.path))
  }

  @Test func missingExecutableIsAlreadyInvalid() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-linked-invalidation-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
    let archive = root.appending(path: "libKiosFrameworkSet.a")
    try Data("archive".utf8).write(to: archive)

    let removed = try KiosLinkedExecutableInvalidation.removeStaleExecutable(
      named: "Harmony", in: root, linkerArchives: [archive])

    #expect(!removed)
  }

  @Test func plainSwiftBuildCatalystBuildInvalidatesItsExecutable() throws {
    let root = try fixture()
    defer { removeFixture(root) }
    let scratch = root.appending(path: "scratch", directoryHint: .isDirectory)
    let products = scratch.appending(path: "out/Products/Debug-maccatalyst", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: products, withIntermediateDirectories: true)
    let executable = products.appending(path: "harmony-tunnel")
    let archive = root.appending(path: "libKiosFrameworkSet.a")
    try Data("executable".utf8).write(to: executable)
    try Data("archive".utf8).write(to: archive)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: executable.path)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 2_000)], ofItemAtPath: archive.path)

    var request = BuildRequest(package: root)
    request.kiosAliasing = true
    request.derivedData = scratch
    request.destination = try Destination(specifier: "platform=macOS,variant=Mac Catalyst")
    request.target = "HarmonyTunnel"
    try SwiftPMDriver(console: .quiet).invalidateKiosLinkedExecutables(
      for: request, manifest: manifest(), linkerArchives: [archive])

    #expect(!FileManager.default.fileExists(atPath: executable.path))
  }

  @Test func plainNativeCrossBuildInvalidatesItsExecutableInTheTripleLayout() throws {
    let root = try fixture()
    defer { removeFixture(root) }
    let scratch = root.appending(path: "scratch", directoryHint: .isDirectory)
    let catalyst = try Destination(specifier: "platform=macOS,variant=Mac Catalyst")
    let triple = catalyst.targetTriple.map(KiosRuntimeEnvironment.versionlessTriple)
    let products = scratch.appending(path: triple ?? "missing", directoryHint: .isDirectory)
      .appending(path: "debug", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: products, withIntermediateDirectories: true)
    let executable = products.appending(path: "Harmony")
    let archive = root.appending(path: "libKiosFrameworkSet.a")
    try Data("executable".utf8).write(to: executable)
    try Data("archive".utf8).write(to: archive)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: executable.path)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 2_000)], ofItemAtPath: archive.path)

    var request = BuildRequest(package: root)
    request.kiosAliasing = true
    request.derivedData = scratch
    request.buildSystem = .native
    request.destination = try Destination(specifier: "platform=macOS,variant=Mac Catalyst")
    request.target = "Harmony"
    try SwiftPMDriver(console: .quiet).invalidateKiosLinkedExecutables(
      for: request, manifest: manifest(), linkerArchives: [archive])

    #expect(!FileManager.default.fileExists(atPath: executable.path))
  }

  @Test func plainNativeHostBuildInvalidatesItsExecutableInTheHostTripleLayout() throws {
    guard let hostTriple = SwiftPMDriver.nativeHostProductsTriple else { return }
    let root = try fixture()
    defer { removeFixture(root) }
    let scratch = root.appending(path: "scratch", directoryHint: .isDirectory)
    let products = scratch.appending(path: hostTriple, directoryHint: .isDirectory)
      .appending(path: "debug", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: products, withIntermediateDirectories: true)
    let executable = products.appending(path: "Harmony")
    let archive = root.appending(path: "libKiosFrameworkSet.a")
    try Data("executable".utf8).write(to: executable)
    try Data("archive".utf8).write(to: archive)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: executable.path)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 2_000)], ofItemAtPath: archive.path)

    var request = BuildRequest(package: root)
    request.kiosAliasing = true
    request.derivedData = scratch
    request.buildSystem = .native
    request.target = "Harmony"
    try SwiftPMDriver(console: .quiet).invalidateKiosLinkedExecutables(
      for: request, manifest: manifest(), linkerArchives: [archive])

    #expect(!FileManager.default.fileExists(atPath: executable.path))
  }

  @Test func libraryTargetBuildDoesNotRemoveAnExecutableImage() throws {
    let root = try fixture()
    defer { removeFixture(root) }
    let scratch = root.appending(path: "scratch", directoryHint: .isDirectory)
    let products = scratch.appending(path: "out/Products/Debug", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: products, withIntermediateDirectories: true)
    let executable = products.appending(path: "Harmony")
    let archive = root.appending(path: "libKiosFrameworkSet.a")
    try Data("executable".utf8).write(to: executable)
    try Data("archive".utf8).write(to: archive)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: executable.path)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 2_000)], ofItemAtPath: archive.path)

    var request = BuildRequest(package: root)
    request.kiosAliasing = true
    request.derivedData = scratch
    request.target = "HarmonyAppMain"
    try SwiftPMDriver(console: .quiet).invalidateKiosLinkedExecutables(
      for: request, manifest: manifest(), linkerArchives: [archive])

    #expect(FileManager.default.fileExists(atPath: executable.path))
  }

  @Test func noKiosBuildDoesNotInvalidateAnExecutableImage() throws {
    let root = try fixture()
    defer { removeFixture(root) }
    let scratch = root.appending(path: "scratch", directoryHint: .isDirectory)
    let products = scratch.appending(path: "out/Products/Debug", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: products, withIntermediateDirectories: true)
    let executable = products.appending(path: "Harmony")
    let archive = root.appending(path: "libKiosFrameworkSet.a")
    try Data("executable".utf8).write(to: executable)
    try Data("archive".utf8).write(to: archive)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: executable.path)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 2_000)], ofItemAtPath: archive.path)

    var request = BuildRequest(package: root)
    request.kiosAliasing = false
    request.derivedData = scratch
    request.target = "Harmony"
    try SwiftPMDriver(console: .quiet).invalidateKiosLinkedExecutables(
      for: request, manifest: manifest(), linkerArchives: [archive])

    #expect(FileManager.default.fileExists(atPath: executable.path))
  }

  @Test func wholePackageBuildInvalidatesExecutableTargetAndProductSpellings() throws {
    let root = try fixture()
    defer { removeFixture(root) }
    let scratch = root.appending(path: "scratch", directoryHint: .isDirectory)
    let products = scratch.appending(path: "out/Products/Debug", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: products, withIntermediateDirectories: true)
    let targetExecutable = products.appending(path: "HarmonyTunnel")
    let productExecutable = products.appending(path: "harmony-tunnel")
    let archive = root.appending(path: "libKiosFrameworkSet.a")
    for executable in [targetExecutable, productExecutable] {
      try Data("executable".utf8).write(to: executable)
      try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: executable.path)
    }
    try Data("archive".utf8).write(to: archive)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 2_000)], ofItemAtPath: archive.path)

    var request = BuildRequest(package: root)
    request.kiosAliasing = true
    request.derivedData = scratch
    try SwiftPMDriver(console: .quiet).invalidateKiosLinkedExecutables(
      for: request, manifest: manifest(), linkerArchives: [archive])

    #expect(!FileManager.default.fileExists(atPath: targetExecutable.path))
    #expect(!FileManager.default.fileExists(atPath: productExecutable.path))
  }

  private func fixture() throws -> URL {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-linked-invalidation-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  private func removeFixture(_ root: URL) {
    do {
      try FileManager.default.removeItem(at: root)
    } catch {
      Issue.record("could not remove \(root.path): \(error)")
    }
  }

  private func manifest() throws -> PackageManifest {
    try JSONDecoder().decode(PackageManifest.self, from: Data("""
      {
        "name": "HarmonyApp",
        "products": [
          { "name": "HarmonyiOS", "targets": ["HarmonyAppMain"] },
          { "name": "harmony-tunnel", "targets": ["HarmonyTunnel"] }
        ],
        "targets": [
          { "name": "HarmonyAppMain", "type": "regular", "dependencies": [] },
          { "name": "Harmony", "type": "executable", "dependencies": [] },
          { "name": "HarmonyTunnel", "type": "executable", "dependencies": [] }
        ],
        "dependencies": []
      }
      """.utf8))
  }
}
