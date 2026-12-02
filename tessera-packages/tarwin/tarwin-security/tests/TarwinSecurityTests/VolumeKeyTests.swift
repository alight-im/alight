import XCTest

@testable import TarwinSecurity

final class VolumeKeyTests: XCTestCase {
  private func identity(
    sectorCount: UInt64 = 0x2000,
    firstSector: UInt64 = 0x40,
    epoch: UInt64 = 7
  ) -> FilesystemVolumeIdentity? {
    FilesystemVolumeIdentity(
      partitionLow: 0x0123_4567_89ab_cdef,
      partitionHigh: 0xfedc_ba98_7654_3210,
      firstSector: firstSector,
      sectorCount: sectorCount,
      keyEpoch: epoch)
  }

  private func u32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
    UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16
      | UInt32(bytes[at + 3]) << 24
  }

  private func u64(_ bytes: [UInt8], _ at: Int) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<8 { value |= UInt64(bytes[at + index]) << UInt64(index * 8) }
    return value
  }

  func testVolumeGeometryRejectsEmptyAndWrappingRanges() {
    XCTAssertNotNil(identity())
    XCTAssertNil(
      FilesystemVolumeIdentity(
        partitionLow: 0, partitionHigh: 0, firstSector: 0, sectorCount: 1, keyEpoch: 0))
    XCTAssertNil(
      FilesystemVolumeIdentity(
        partitionLow: 1, partitionHigh: 2, firstSector: 0, sectorCount: 0, keyEpoch: 0))
    XCTAssertNil(
      FilesystemVolumeIdentity(
        partitionLow: 1, partitionHigh: 2, firstSector: UInt64.max - 3, sectorCount: 5,
        keyEpoch: 0))
  }

  func testCanonicalDerivationContextBindsPartitionGeometryEpochAndCipher() {
    guard let identity = identity() else {
      XCTFail("valid volume rejected")
      return
    }
    let count = filesystemVolumeKeyContextByteCount()
    var storage = [UInt8](repeating: 0xa5, count: count + 3)
    let written = storage.withUnsafeMutableBytes {
      writeFilesystemVolumeKeyContext(identity, into: $0)
    }
    XCTAssertEqual(written, count)
    let domain = Array("Tarwin TRFS XTS key v1".utf8)
    XCTAssertEqual(Array(storage.prefix(domain.count)), domain)
    XCTAssertEqual(storage[domain.count], 0)
    var at = domain.count + 1
    XCTAssertEqual(u64(storage, at), identity.partitionLow)
    at += 8
    XCTAssertEqual(u64(storage, at), identity.partitionHigh)
    at += 8
    XCTAssertEqual(u64(storage, at), identity.firstSector)
    at += 8
    XCTAssertEqual(u64(storage, at), identity.sectorCount)
    at += 8
    XCTAssertEqual(u64(storage, at), identity.keyEpoch)
    at += 8
    XCTAssertEqual(u32(storage, at), 4096)
    XCTAssertEqual(u32(storage, at + 4), 1)
    XCTAssertEqual(at + 8, count)
    XCTAssertEqual(storage[count], 0xa5, "writer must not exceed the exact context")

    guard let otherEpoch = self.identity(epoch: 8) else {
      XCTFail("valid other volume rejected")
      return
    }
    var other = [UInt8](repeating: 0, count: count)
    XCTAssertEqual(
      other.withUnsafeMutableBytes {
        writeFilesystemVolumeKeyContext(otherEpoch, into: $0)
      }, count)
    XCTAssertNotEqual(Array(other.prefix(count)), Array(storage.prefix(count)))
  }

  func testDerivationUsesReadyParentBackendAndMintsOnlyNonexportableObject() {
    guard let identity = identity() else {
      XCTFail("valid volume rejected")
      return
    }
    let parent = KernelKey(id: 1, kind: .hardwareRoot, reference: 77)!
    var calls = 0
    var seenReference: UInt64 = 0
    var seenContext: [UInt8] = []
    let count = filesystemVolumeKeyContextByteCount()
    var storage = [UInt8](repeating: 0, count: count)
    let key = storage.withUnsafeMutableBytes { contextStorage in
      deriveFilesystemVolumeKey(
        parent: parent, identity: identity, objectID: 42, contextStorage: contextStorage
      ) { reference, context in
        calls += 1
        seenReference = reference
        seenContext = Array(context)
        return 88
      }
    }
    XCTAssertNotNil(key)
    XCTAssertEqual(calls, 1)
    XCTAssertEqual(seenReference, 77)
    XCTAssertEqual(seenContext.count, count)
    XCTAssertEqual(Array(seenContext.prefix(22)), Array("Tarwin TRFS XTS key v1".utf8))
    XCTAssertTrue(storage.allSatisfy { $0 == 0 }, "borrowed context is erased after derivation")
    let mounted = key?.object(forMount: identity)
    XCTAssertEqual(mounted?.id, 42)
    XCTAssertEqual(mounted?.state, .ready)
    XCTAssertEqual(mounted?.operate { $0 }, 88)
  }

  func testDerivationFailsClosedForWrongParentBackendFailureAndBadStorage() {
    guard let identity = identity() else {
      XCTFail("valid volume rejected")
      return
    }
    let count = filesystemVolumeKeyContextByteCount()
    var storage = [UInt8](repeating: 0, count: count)

    let filesystemParent = KernelKey(id: 2, kind: .filesystem, reference: 100)!
    var called = false
    XCTAssertNil(
      storage.withUnsafeMutableBytes {
        deriveFilesystemVolumeKey(
          parent: filesystemParent, identity: identity, objectID: 43, contextStorage: $0
        ) { _, _ in
          called = true
          return 101
        }
      })
    XCTAssertFalse(called)

    let root = KernelKey(id: 3, kind: .hardwareRoot, reference: 100)!
    XCTAssertNil(
      storage.withUnsafeMutableBytes {
        deriveFilesystemVolumeKey(
          parent: root, identity: identity, objectID: 0, contextStorage: $0
        ) { _, _ in 101 }
      })
    XCTAssertNil(
      storage.withUnsafeMutableBytes {
        deriveFilesystemVolumeKey(
          parent: root, identity: identity, objectID: 43, contextStorage: $0
        ) { _, _ in nil }
      })
    XCTAssertNil(
      storage.withUnsafeMutableBytes {
        deriveFilesystemVolumeKey(
          parent: root, identity: identity, objectID: 43, contextStorage: $0
        ) { _, _ in 0 }
      })

    var short = [UInt8](repeating: 0, count: count - 1)
    XCTAssertNil(
      short.withUnsafeMutableBytes {
        deriveFilesystemVolumeKey(
          parent: root, identity: identity, objectID: 43, contextStorage: $0
        ) { _, _ in 101 }
      })
  }

  func testLockedOrSealedParentCannotDeriveUntilBackendUnlocksIt() {
    guard let identity = identity() else {
      XCTFail("valid volume rejected")
      return
    }
    var parent = KernelKey(id: 4, kind: .user, reference: 120)!
    let count = filesystemVolumeKeyContextByteCount()
    var storage = [UInt8](repeating: 0, count: count)
    XCTAssertNil(
      storage.withUnsafeMutableBytes {
        deriveFilesystemVolumeKey(
          parent: parent, identity: identity, objectID: 44, contextStorage: $0
        ) { _, _ in 121 }
      })
    XCTAssertTrue(parent.unlockUser { $0 == 120 })
    XCTAssertNotNil(
      storage.withUnsafeMutableBytes {
        deriveFilesystemVolumeKey(
          parent: parent, identity: identity, objectID: 44, contextStorage: $0
        ) { reference, _ in reference == 120 ? 121 : nil }
      })
  }

  func testMountBindingIsExactAndTweakIs128BitPartitionRelativeIndex() {
    guard let identity = identity() else {
      XCTFail("valid volume rejected")
      return
    }
    let count = filesystemVolumeKeyContextByteCount()
    var storage = [UInt8](repeating: 0, count: count)
    let parent = KernelKey(id: 5, kind: .hardwareRoot, reference: 130)!
    guard
      let key = storage.withUnsafeMutableBytes({
        deriveFilesystemVolumeKey(
          parent: parent, identity: identity, objectID: 45, contextStorage: $0
        ) { _, _ in 131 }
      })
    else {
      XCTFail("valid derivation rejected")
      return
    }
    XCTAssertEqual(key.object(forMount: identity)?.id, 45)
    guard let wrongEpoch = self.identity(epoch: 8), let wrongStart = self.identity(firstSector: 0x41) else {
      XCTFail("valid comparison identities rejected")
      return
    }
    XCTAssertNil(key.object(forMount: wrongEpoch))
    XCTAssertNil(key.object(forMount: wrongStart))

    var tweak = [UInt8](repeating: 0xff, count: 16)
    XCTAssertTrue(
      tweak.withUnsafeMutableBytes {
        key.tweak(partitionRelativeSector: 0x0102, into: $0)
      })
    XCTAssertEqual(
      tweak,
      [0x02, 0x01, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    XCTAssertFalse(
      tweak.withUnsafeMutableBytes {
        key.tweak(partitionRelativeSector: identity.sectorCount, into: $0)
      })
    var shortTweak = [UInt8](repeating: 0, count: 15)
    XCTAssertFalse(
      shortTweak.withUnsafeMutableBytes {
        key.tweak(partitionRelativeSector: 0, into: $0)
      })
  }
}
