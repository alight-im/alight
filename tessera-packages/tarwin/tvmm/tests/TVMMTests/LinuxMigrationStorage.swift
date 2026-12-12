#if os(Linux) && arch(x86_64)
import Foundation
import Glibc
import Testing

@testable import TVMM
@testable import TVMMLinux

private func temporaryMigrationStorageDirectory() throws -> URL {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
    "tvmm-migration-storage-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  return directory
}

private func migrationStorageTestObject(
  kind: MigrationStorageObjectKind = .disk, index: UInt32 = 0, bytes: UInt64 = 16_384
) throws -> MigrationStorageObject {
  try #require(MigrationStorageObject(kind: kind, index: index, byteCount: bytes))
}

@Test func hostMigrationStorageObjectCreatesExactBackingAndPerformsFrameIo() throws {
  let directory = try temporaryMigrationStorageDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let path = directory.appendingPathComponent("disk0").path
  let object = try migrationStorageTestObject()

  var storage: HostMigrationStorageObject? = try #require(
    HostMigrationStorageObject.create(path: path, object: object))
  var status = stat()
  #expect(stat(path, &status) == 0 && status.st_size == 16_384)
  // Creation is exclusive: migration never replaces a backing object.
  #expect(HostMigrationStorageObject.create(path: path, object: object) == nil)

  #expect(storage!.write(offset: 4097, bytes: [0xaa, 0xbb, 0xcc]))
  #expect(storage!.read(offset: 4096, count: 5) == [0, 0xaa, 0xbb, 0xcc, 0])
  #expect(storage!.zero(offset: 4098, length: 2))
  #expect(storage!.read(offset: 4096, count: 5) == [0, 0xaa, 0, 0, 0])
  #expect(storage!.read(offset: 16_384, count: 1) == nil)
  #expect(!storage!.write(offset: 16_383, bytes: [1, 2]))
  #expect(!storage!.zero(offset: 16_383, length: 2))
  #expect(storage!.synchronize())

  let extents = try #require(storage!.extents())
  #expect(canonicalMigrationStorageExtents(extents, object: object) == extents)

  // The object owns its descriptor. Reopening after it is gone proves the
  // exact bytes and size are what the object accepted.
  storage = nil
  let reopened = try #require(HostMigrationStorageObject.open(path: path, object: object))
  #expect(reopened.read(offset: 4096, count: 5) == [0, 0xaa, 0, 0, 0])

  let wrongSize = try migrationStorageTestObject(bytes: 8192)
  #expect(HostMigrationStorageObject.open(path: path, object: wrongSize) == nil)
}

@Test func hostMigrationStorageSetCreationIsWholePlanOrNothing() throws {
  let directory = try temporaryMigrationStorageDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let disk0 = try migrationStorageTestObject(index: 0, bytes: 4096)
  let disk1 = try migrationStorageTestObject(index: 1, bytes: 8192)
  let plan = try #require(MigrationStoragePlan(objects: [disk0, disk1]))
  func path(_ object: MigrationStorageObject) -> String {
    directory.appendingPathComponent("disk\(object.index)").path
  }

  let made = try #require(HostMigrationStorageSet.createSet(plan: plan, path: path))
  #expect(made.plan == plan)
  #expect(FileManager.default.fileExists(atPath: path(disk0)))
  #expect(FileManager.default.fileExists(atPath: path(disk1)))
  #expect(HostMigrationStorageSet.createSet(plan: plan, path: path) == nil)
  let opened = try #require(HostMigrationStorageSet.openSet(plan: plan, path: path))
  #expect(opened.plan == plan)

  // A collision with a preexisting later object must not leave the earlier
  // object half-created behind a failed all-or-none installation.
  let failingDirectory = directory.appendingPathComponent("partial")
  try FileManager.default.createDirectory(at: failingDirectory, withIntermediateDirectories: true)
  FileManager.default.createFile(atPath: failingDirectory.appendingPathComponent("disk1").path, contents: Data())
  func failingPath(_ object: MigrationStorageObject) -> String {
    failingDirectory.appendingPathComponent("disk\(object.index)").path
  }
  #expect(HostMigrationStorageSet.createSet(plan: plan, path: failingPath) == nil)
  #expect(!FileManager.default.fileExists(atPath: failingPath(disk0)))
}
#endif
