import Foundation
import Testing

/// Behavioral tests of `snapshot-tree.sh` on a fixture tree. The script is
/// copied into the fixture at the same relative place it holds in the real
/// tree, so its repository-root calculation is the production one.
@Suite struct SnapshotTreeTests {
  private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

  private func write(_ text: String, at url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
  }

  private func manifest(name: String, dependencies: [String] = []) throws -> String {
    let entries = dependencies.map { ".package(path: \"\($0)\")" }.joined(separator: ", ")
    return """
      // swift-tools-version: 6.0
      import PackageDescription
      let package = Package(
        name: "\(name)",
        dependencies: [\(entries)],
        targets: [.target(name: "\(name)")]
      )

      """
  }

  private func fixture() throws -> (root: URL, script: URL, cleanup: () throws -> Void) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let harness = root.appendingPathComponent("tessera-packages/tarwin/conformance/e2e")
    try FileManager.default.createDirectory(at: harness, withIntermediateDirectories: true)
    let script = harness.appendingPathComponent("snapshot-tree.sh")
    try FileManager.default.copyItem(
      at: packageRoot.appendingPathComponent("snapshot-tree.sh"), to: script)
    // A selective snapshot always carries the harness compile-queue helper,
    // so the fixture tree holds it at its production relative place.
    try FileManager.default.copyItem(
      at: packageRoot.deletingLastPathComponent().appendingPathComponent("swiftq.sh"),
      to: root.appendingPathComponent("tessera-packages/tarwin/conformance/swiftq.sh"))
    try write("# fixture ledger\n", at: harness.appendingPathComponent("boundaries.tsv"))
    let cleanup: () throws -> Void = {
      try? FileManager.default.removeItem(at: root)
    }
    return (root, script, cleanup)
  }

  private func run(script: URL, arguments: [String]) throws -> (status: Int32, error: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["bash", script.path] + arguments
    let error = Pipe()
    process.standardError = error
    process.standardOutput = Pipe()
    try process.run()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
  }

  @Test func aSelectiveSnapshotCopiesFilesAndThePackageDependencyClosure() throws {
    let (root, script, cleanup) = try fixture()
    defer { try? cleanup() }
    let tarwin = root.appendingPathComponent("tessera-packages/tarwin")
    try write(manifest(name: "Seed", dependencies: ["../dependency"]), at: tarwin.appendingPathComponent("seed/Package.swift"))
    try write(manifest(name: "Dependency", dependencies: ["../transitive"]), at: tarwin.appendingPathComponent("dependency/Package.swift"))
    try write(manifest(name: "Transitive"), at: tarwin.appendingPathComponent("transitive/Package.swift"))
    try write(manifest(name: "Unrelated"), at: tarwin.appendingPathComponent("unrelated/Package.swift"))
    try write("input\n", at: tarwin.appendingPathComponent("inputs/input.txt"))

    let destination = root.appendingPathComponent("snapshot")
    let result = try run(
      script: script,
      arguments: [
        destination.path,
        "tessera-packages/tarwin/seed",
        "tessera-packages/tarwin/inputs/input.txt",
      ])
    #expect(result.status == 0)
    #expect(FileManager.default.fileExists(atPath: destination.appendingPathComponent("tessera-packages/tarwin/seed/Package.swift").path))
    #expect(FileManager.default.fileExists(atPath: destination.appendingPathComponent("tessera-packages/tarwin/dependency/Package.swift").path))
    #expect(FileManager.default.fileExists(atPath: destination.appendingPathComponent("tessera-packages/tarwin/transitive/Package.swift").path))
    #expect(!FileManager.default.fileExists(atPath: destination.appendingPathComponent("tessera-packages/tarwin/unrelated/Package.swift").path))
    let input = try String(
      contentsOf: destination.appendingPathComponent("tessera-packages/tarwin/inputs/input.txt"),
      encoding: .utf8)
    #expect(input == "input\n")
  }

  @Test func aDependencyInsideItsPackageStillContributesItsOwnClosure() throws {
    let (root, script, cleanup) = try fixture()
    defer { try? cleanup() }
    let tarwin = root.appendingPathComponent("tessera-packages/tarwin")
    try write(manifest(name: "Holder", dependencies: ["nested"]), at: tarwin.appendingPathComponent("holder/Package.swift"))
    try write(manifest(name: "Nested", dependencies: ["../../outside"]), at: tarwin.appendingPathComponent("holder/nested/Package.swift"))
    try write(manifest(name: "Outside"), at: tarwin.appendingPathComponent("outside/Package.swift"))

    let destination = root.appendingPathComponent("snapshot")
    let result = try run(
      script: script,
      arguments: [destination.path, "tessera-packages/tarwin/holder"])
    #expect(result.status == 0)
    #expect(FileManager.default.fileExists(atPath: destination.appendingPathComponent("tessera-packages/tarwin/holder/nested/Package.swift").path))
    #expect(FileManager.default.fileExists(atPath: destination.appendingPathComponent("tessera-packages/tarwin/outside/Package.swift").path))
  }

  @Test func aLaterSnapshotRemovesWhatTheNewCopyNoLongerHolds() throws {
    let (root, script, cleanup) = try fixture()
    defer { try? cleanup() }
    let tarwin = root.appendingPathComponent("tessera-packages/tarwin")
    try write(manifest(name: "Seed"), at: tarwin.appendingPathComponent("seed/Package.swift"))
    try write(manifest(name: "Other"), at: tarwin.appendingPathComponent("other/Package.swift"))
    try write("input\n", at: tarwin.appendingPathComponent("inputs/input.txt"))

    let destination = root.appendingPathComponent("snapshot")
    let first = try run(
      script: script,
      arguments: [
        destination.path,
        "tessera-packages/tarwin/seed",
        "tessera-packages/tarwin/inputs/input.txt",
      ])
    #expect(first.status == 0)
    #expect(FileManager.default.fileExists(atPath: destination.appendingPathComponent("tessera-packages/tarwin/seed/Package.swift").path))

    let second = try run(
      script: script,
      arguments: [destination.path, "tessera-packages/tarwin/other"])
    #expect(second.status == 0)
    #expect(FileManager.default.fileExists(atPath: destination.appendingPathComponent("tessera-packages/tarwin/other/Package.swift").path))
    #expect(!FileManager.default.fileExists(atPath: destination.appendingPathComponent("tessera-packages/tarwin/seed/Package.swift").path))
    #expect(!FileManager.default.fileExists(atPath: destination.appendingPathComponent("tessera-packages/tarwin/inputs/input.txt").path))
  }

  @Test func aSnapshotRefusesAnUndownloadedZeroFilledFile() throws {
    let (root, script, cleanup) = try fixture()
    defer { try? cleanup() }
    let tarwin = root.appendingPathComponent("tessera-packages/tarwin")
    try write(manifest(name: "Seed"), at: tarwin.appendingPathComponent("seed/Package.swift"))
    let zero = tarwin.appendingPathComponent("seed/zero.bin")
    _ = FileManager.default.createFile(atPath: zero.path, contents: nil)
    let handle = try FileHandle(forWritingTo: zero)
    handle.truncateFile(atOffset: 4096)
    try handle.close()

    let result = try run(
      script: script,
      arguments: [root.appendingPathComponent("snapshot").path, "tessera-packages/tarwin/seed"])
    #expect(result.status == 2)
    #expect(result.error.contains("not downloaded"))
    #expect(result.error.contains("zero.bin"))
  }
}
