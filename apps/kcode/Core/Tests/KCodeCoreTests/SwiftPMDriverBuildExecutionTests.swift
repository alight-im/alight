import Foundation
import Testing
@testable import KCodeCore

@Suite("SwiftPM build execution")
struct SwiftPMDriverBuildExecutionTests {
  @Test func noKiosBuildInvokesSwiftPMWithoutAManifestQuery() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }

    var request = BuildRequest(package: fixture.package)
    request.toolchain = "pinned"
    request.kiosAliasing = false
    request.derivedData = fixture.scratch
    try await SwiftPMDriver(store: fixture.toolchains, console: .quiet).build(request)

    let invocations = try fixture.invocations()
    #expect(invocations.count == 1)
    #expect(invocations.first?.hasPrefix("build --package-path ") == true)
    #expect(invocations.first?.contains("-enable-library-evolution") == false)
  }

  @Test func kiosBuildReadsTheManifestBeforeInvokingSwiftPM() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }

    var request = BuildRequest(package: fixture.package)
    request.toolchain = "pinned"
    request.kiosAliasing = true
    request.derivedData = fixture.scratch
    try await SwiftPMDriver(store: fixture.toolchains, console: .quiet).build(request)

    let invocations = try fixture.invocations()
    #expect(invocations.count == 2)
    #expect(invocations.first?.hasPrefix("package dump-package ") == true)
    #expect(invocations.last?.hasPrefix("build --package-path ") == true)
    #expect(invocations.last?.contains("-Xswiftc -module-alias -Xswiftc SwiftUI=KwiftUI") == true)
    #expect(invocations.last?.contains("-Xswiftc -enable-library-evolution") == true)
  }

  /// A package, toolchain and Swift executable double that records every
  /// invocation while answering only the manifest query KCode is allowed to
  /// make before a KiOS build.
  private struct Fixture {
    let root: URL
    let package: URL
    let scratch: URL
    let toolchains: ToolchainStore
    let log: URL

    init() throws {
      root = FileManager.default.temporaryDirectory
        .appending(path: "kcode-build-execution-\(UUID().uuidString)", directoryHint: .isDirectory)
      package = root.appending(path: "Package", directoryHint: .isDirectory)
      scratch = root.appending(path: "Scratch", directoryHint: .isDirectory)
      log = root.appending(path: "invocations.txt")
      try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
      try Data("// swift-tools-version: 6.0\n".utf8)
        .write(to: package.appending(path: "Package.swift"))

      let toolchainRoot = root.appending(path: "toolchains", directoryHint: .isDirectory)
      toolchains = ToolchainStore(directory: toolchainRoot, console: .quiet)
      let toolchain = toolchainRoot.appending(path: "pinned.xctoolchain", directoryHint: .isDirectory)
      let bin = toolchain.appending(path: "usr/bin", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
      let swift = bin.appending(path: "swift")
      try Data("""
        #!/bin/sh
        printf '%s\\n' "$*" >> '\(log.path)'
        if [ "$1" = package ] && [ "$2" = dump-package ]; then
          cat <<'MANIFEST'
        {"name":"Fixture","products":[],"targets":[{"name":"Fixture","type":"regular","dependencies":[{"product":["KwiftUI"]}]}],"dependencies":[]}
        MANIFEST
        fi
        exit 0
        """.utf8).write(to: swift)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: swift.path)
    }

    func invocations() throws -> [String] {
      try String(contentsOf: log, encoding: .utf8)
        .split(separator: "\n")
        .map(String.init)
    }

    func remove() {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
  }
}
