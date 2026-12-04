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
}
