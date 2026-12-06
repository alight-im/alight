import Foundation
@testable import ProbeBuild
import Testing

private func absent<T>(_ value: T?) -> Bool {
  if case .none = value { return true }
  return false
}

private func temporaryFolder(_ name: String) throws -> URL {
  let folder = FileManager.default.temporaryDirectory
    .appendingPathComponent("probe-compile-inputs-\(UUID().uuidString)-\(name)")
  try FileManager.default.createDirectory(
    at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  return folder
}

@Test func compileInputsAreCopiedExactlyOnceIntoPrivateWorkingStorage() throws {
  let folder = try temporaryFolder("copy")
  defer { try? FileManager.default.removeItem(at: folder) }
  let originalKit = folder.appendingPathComponent("original-kit.swift")
  let originalSource = folder.appendingPathComponent("original-probe.swift")
  let kitBytes = Data((0 ..< 4096).map { UInt8($0 & 0xff) })
  let sourceBytes = Data((0 ..< 2048).map { UInt8(($0 * 31) & 0xff) })
  try kitBytes.write(to: originalKit)
  try sourceBytes.write(to: originalSource)

  let installed = try #require(
    installProbeCompileInputs(
      source: originalSource.path, kit: originalKit.path, into: folder))
  #expect(installed.source.bytes == Array(sourceBytes))
  #expect(installed.kit.bytes == Array(kitBytes))
  #expect(try Data(contentsOf: URL(fileURLWithPath: installed.source.path)) == sourceBytes)
  #expect(try Data(contentsOf: URL(fileURLWithPath: installed.kit.path)) == kitBytes)
  #expect(installed.source.path != originalSource.path)
  #expect(installed.kit.path != originalKit.path)
  #expect(probeCompileInputUnchanged(installed.source))
  #expect(probeCompileInputUnchanged(installed.kit))
}

@Test func compileInputSnapshotDetectsReplacementBeforeSecondCompilation() throws {
  let folder = try temporaryFolder("mutation")
  defer { try? FileManager.default.removeItem(at: folder) }
  let inputFolder = folder.appendingPathComponent("input")
  try FileManager.default.createDirectory(at: inputFolder, withIntermediateDirectories: true)
  let kit = inputFolder.appendingPathComponent("kit.swift")
  let source = inputFolder.appendingPathComponent("probe.swift")
  try Data("let kit = true".utf8).write(to: kit)
  try Data("let probe = true".utf8).write(to: source)
  let installed = try #require(
    installProbeCompileInputs(source: source.path, kit: kit.path, into: folder))

  let copied = URL(fileURLWithPath: installed.source.path)
  try FileManager.default.setAttributes(
    [.posixPermissions: 0o600], ofItemAtPath: copied.path)
  try Data("let probe = false".utf8).write(to: copied)

  #expect(!probeCompileInputUnchanged(installed.source))
  #expect(probeCompileInputUnchanged(installed.kit))
}

@Test func compileInputSnapshotRefusesMissingAndEmptyInputs() throws {
  let folder = try temporaryFolder("invalid")
  defer { try? FileManager.default.removeItem(at: folder) }
  let kit = folder.appendingPathComponent("kit.swift")
  let source = folder.appendingPathComponent("probe.swift")
  try Data("let kit = true".utf8).write(to: kit)
  try Data().write(to: source)

  #expect(absent(installProbeCompileInputs(source: source.path, kit: kit.path, into: folder)))
  #expect(
    absent(
      installProbeCompileInputs(
        source: folder.appendingPathComponent("missing.swift").path,
        kit: kit.path, into: folder)))
}
