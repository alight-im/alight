import Testing

@testable import TVMM

private final class MigrationStorageFakeBacking: MigrationStorageBacking, @unchecked Sendable {
  let object: MigrationStorageObject
  var bytes: [UInt8]
  var extentsAnswer: [MigrationStorageExtent]?
  var synchronizeSucceeds = true
  var synchronizeCalls = 0

  init(object: MigrationStorageObject, extents: [MigrationStorageExtent]? = nil) {
    self.object = object
    bytes = [UInt8](repeating: 0, count: Int(object.byteCount))
    extentsAnswer = extents
  }

  func extents() -> [MigrationStorageExtent]? { extentsAnswer }

  func read(offset: UInt64, count: Int) -> [UInt8]? {
    guard offset <= object.byteCount, UInt64(count) <= object.byteCount - offset else { return nil }
    return Array(bytes[Int(offset)..<(Int(offset) + count)])
  }

  func write(offset: UInt64, bytes input: [UInt8]) -> Bool {
    guard offset <= object.byteCount, UInt64(input.count) <= object.byteCount - offset
    else { return false }
    bytes.replaceSubrange(Int(offset)..<(Int(offset) + input.count), with: input)
    return true
  }

  func zero(offset: UInt64, length: UInt64) -> Bool {
    guard offset <= object.byteCount, length <= object.byteCount - offset else { return false }
    for index in 0..<Int(length) { bytes[Int(offset) + index] = 0 }
    return true
  }

  func synchronize() -> Bool {
    synchronizeCalls += 1
    return synchronizeSucceeds
  }
}

private func migrationStorageObject(
  kind: MigrationStorageObjectKind, index: UInt32, bytes: UInt64
) throws -> MigrationStorageObject {
  try #require(MigrationStorageObject(kind: kind, index: index, byteCount: bytes))
}

@Test func backingSetCanonicalizesOrderAndRefusesIdentityCollisions() throws {
  let disk0 = try migrationStorageObject(kind: .disk, index: 0, bytes: 4096)
  let disk1 = try migrationStorageObject(kind: .disk, index: 1, bytes: 8192)
  let pmem = try migrationStorageObject(kind: .persistentMemory, index: 0, bytes: 4096)
  let set = try #require(
    MigrationStorageBackingSet(objects: [
      MigrationStorageFakeBacking(object: pmem),
      MigrationStorageFakeBacking(object: disk1),
      MigrationStorageFakeBacking(object: disk0),
    ]))
  #expect(set.plan.objects == [disk0, disk1, pmem])

  let sameIdentityAnotherSize = try migrationStorageObject(kind: .disk, index: 0, bytes: 8192)
  #expect(
    MigrationStorageBackingSet(objects: [
      MigrationStorageFakeBacking(object: disk0),
      MigrationStorageFakeBacking(object: sameIdentityAnotherSize),
    ]) == nil)
}

@Test func backingSetDispatchesByWholeObjectIdentity() throws {
  let object = try migrationStorageObject(kind: .disk, index: 2, bytes: 8192)
  let extent = try #require(MigrationStorageExtent(offset: 512, length: 1024))
  let backing = MigrationStorageFakeBacking(object: object, extents: [extent])
  let set = try #require(MigrationStorageBackingSet(objects: [backing]))

  #expect(set.extents(for: object) == [extent])
  #expect(set.write(object: object, offset: 3, bytes: [1, 2, 3]))
  #expect(set.read(object: object, offset: 2, count: 5) == [0, 1, 2, 3, 0])
  #expect(set.zero(object: object, offset: 2, length: 3))
  #expect(set.read(object: object, offset: 0, count: 6) == [0, 0, 0, 0, 0, 3])
  #expect(set.read(object: object, offset: 0, count: -1) == nil)
  #expect(!set.write(object: object, offset: 0, bytes: []))
  #expect(!set.zero(object: object, offset: 0, length: 0))

  let anotherSize = try migrationStorageObject(kind: .disk, index: 2, bytes: 4096)
  #expect(set.extents(for: anotherSize) == nil)
  #expect(set.read(object: anotherSize, offset: 0, count: 1) == nil)
  #expect(!set.write(object: anotherSize, offset: 0, bytes: [0]))
  #expect(!set.zero(object: anotherSize, offset: 0, length: 1))

  let later = try #require(MigrationStorageExtent(offset: 2048, length: 128))
  backing.extentsAnswer = [later, extent]
  #expect(set.extents(for: object) == nil)
}

@Test func backingSetSynchronizeStopsAtFirstFailureInPlanOrder() throws {
  let firstObject = try migrationStorageObject(kind: .disk, index: 0, bytes: 4096)
  let secondObject = try migrationStorageObject(kind: .disk, index: 1, bytes: 4096)
  let thirdObject = try migrationStorageObject(kind: .persistentMemory, index: 0, bytes: 4096)
  let first = MigrationStorageFakeBacking(object: firstObject)
  let second = MigrationStorageFakeBacking(object: secondObject)
  let third = MigrationStorageFakeBacking(object: thirdObject)
  second.synchronizeSucceeds = false
  let set = try #require(MigrationStorageBackingSet(objects: [third, second, first]))

  #expect(!set.synchronize())
  #expect(first.synchronizeCalls == 1)
  #expect(second.synchronizeCalls == 1)
  #expect(third.synchronizeCalls == 0)
}
