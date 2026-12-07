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

  /// Derive inside array-backed unsafe storage without moving a non-copyable
  /// key object through the generic `withUnsafeMutableBytes` result type.
  private func deriveInStorage(
    parent: borrowing KernelKey,
    identity: FilesystemVolumeIdentity,
    objectID: UInt64,
    storage: inout [UInt8],
    derive: (UInt64, UnsafeRawBufferPointer) -> UInt64?
  ) -> FilesystemVolumeKey? {
    var result: FilesystemVolumeKey? = nil
    storage.withUnsafeMutableBytes { contextStorage in
      result = deriveFilesystemVolumeKey(
        parent: parent, identity: identity, objectID: objectID, contextStorage: contextStorage,
        derive: derive)
    }
    return result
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
    guard
      let key = deriveInStorage(
        parent: parent, identity: identity, objectID: 42, storage: &storage,
        derive: { reference, context in
          calls += 1
          seenReference = reference
          seenContext = Array(context)
          return 88
        })
    else {
      XCTFail("valid derivation rejected")
      return
    }
    XCTAssertEqual(calls, 1)
    XCTAssertEqual(seenReference, 77)
    XCTAssertEqual(seenContext.count, count)
    XCTAssertEqual(Array(seenContext.prefix(22)), Array("Tarwin TRFS XTS key v1".utf8))
    XCTAssertTrue(storage.allSatisfy { $0 == 0 }, "borrowed context is erased after derivation")
    XCTAssertEqual(key.objectID, 42)
    XCTAssertEqual(key.operate(forMount: identity) { $0 }, 88)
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
    XCTAssertTrue(
      deriveInStorage(
        parent: filesystemParent, identity: identity, objectID: 43, storage: &storage,
        derive: { _, _ in
          called = true
          return 101
        }) == nil)
    XCTAssertFalse(called)

    let root = KernelKey(id: 3, kind: .hardwareRoot, reference: 100)!
    XCTAssertTrue(
      deriveInStorage(
        parent: root, identity: identity, objectID: 0, storage: &storage,
        derive: { _, _ in 101 }) == nil)
    XCTAssertTrue(
      deriveInStorage(
        parent: root, identity: identity, objectID: 43, storage: &storage,
        derive: { _, _ in nil }) == nil)
    XCTAssertTrue(
      deriveInStorage(
        parent: root, identity: identity, objectID: 43, storage: &storage,
        derive: { _, _ in 0 }) == nil)

    var short = [UInt8](repeating: 0, count: count - 1)
    XCTAssertTrue(
      deriveInStorage(
        parent: root, identity: identity, objectID: 43, storage: &short,
        derive: { _, _ in 101 }) == nil)
  }

  func testLockedOrSealedParentCannotDeriveUntilBackendUnlocksIt() {
    guard let identity = identity() else {
      XCTFail("valid volume rejected")
      return
    }
    var parent = KernelKey(id: 4, kind: .user, reference: 120)!
    let count = filesystemVolumeKeyContextByteCount()
    var storage = [UInt8](repeating: 0, count: count)
    XCTAssertTrue(
      deriveInStorage(
        parent: parent, identity: identity, objectID: 44, storage: &storage,
        derive: { _, _ in 121 }) == nil)
    XCTAssertTrue(parent.unlockUser { $0 == 120 })
    XCTAssertTrue(
      deriveInStorage(
        parent: parent, identity: identity, objectID: 44, storage: &storage,
        derive: { reference, _ in reference == 120 ? 121 : nil }) != nil)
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
      let key = deriveInStorage(
        parent: parent, identity: identity, objectID: 45, storage: &storage,
        derive: { _, _ in 131 })
    else {
      XCTFail("valid derivation rejected")
      return
    }
    XCTAssertEqual(key.objectID, 45)
    XCTAssertEqual(key.operate(forMount: identity) { $0 }, 131)
    guard let wrongEpoch = self.identity(epoch: 8), let wrongStart = self.identity(firstSector: 0x41) else {
      XCTFail("valid comparison identities rejected")
      return
    }
    XCTAssertNil(key.operate(forMount: wrongEpoch) { $0 })
    XCTAssertNil(key.operate(forMount: wrongStart) { $0 })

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

  func testRetiredVolumeKeyCannotOperateEvenForExactMount() {
    guard let identity = identity() else {
      XCTFail("valid volume rejected")
      return
    }
    var storage = [UInt8](repeating: 0, count: filesystemVolumeKeyContextByteCount())
    let parent = KernelKey(id: 6, kind: .hardwareRoot, reference: 140)!
    guard
      var key = deriveInStorage(
        parent: parent, identity: identity, objectID: 46, storage: &storage,
        derive: { _, _ in 141 })
    else {
      XCTFail("valid derivation rejected")
      return
    }
    var operationCalls = 0
    XCTAssertEqual(
      key.operate(forMount: identity) { reference in
        operationCalls += 1
        return reference
      }, UInt64(141))
    var zeroized: [UInt64] = []
    XCTAssertTrue(
      key.retireKey { reference in
        zeroized.append(reference)
        return true
      })
    XCTAssertEqual(zeroized, [141])
    XCTAssertNil(
      key.operate(forMount: identity) { reference in
        operationCalls += 1
        return reference
      })
    XCTAssertEqual(operationCalls, 1, "retirement, not the mount check alone, closes backend access")
    XCTAssertFalse(key.retireKey { _ in true })
    XCTAssertEqual(zeroized, [141])
  }


  private struct VolumeCryptOutcome {
    let plaintext: [UInt8]
    let ciphertext: [UInt8]
    let otherSector: [UInt8]
    let roundTrip: [UInt8]
    let expected: [UInt8]
    let refusalOutput: [UInt8]
    let originalRefusalOutput: [UInt8]
    let encrypted: Bool
    let otherEncrypted: Bool
    let decrypted: Bool
    let direct: Bool
    let wrongMountRefused: Bool
    let outOfRangeRefused: Bool
    let missingRightRefused: Bool
    let shortRefused: Bool
    let shortOutputRefused: Bool
  }

  private func withVolumeKeyring<Result>(
    _ body: (inout KernelKeyring, UInt64, borrowing FilesystemVolumeKey) throws -> Result
  ) rethrows -> Result? {
    guard let identity = identity() else { return nil }
    var slots = [KeyringSlot](repeating: KeyringSlot(), count: 5)
    return try slots.withUnsafeMutableBufferPointer { storage in
      guard var keyring = KernelKeyring(storage: storage) else { return nil }
      var pair = [UInt8](repeating: 0, count: 64)
      for index in 0..<32 {
        pair[index] = UInt8(truncatingIfNeeded: index &* 13 &+ 1)
        pair[32 + index] = UInt8(truncatingIfNeeded: 255 &- index &* 7)
      }
      guard let reference = pair.withUnsafeMutableBytes({
        keyring.install(material: $0, as: .storagePair)
      }), let object = KernelKey(id: 90, kind: .filesystem, reference: reference)
      else { return nil }
      let volumeKey = FilesystemVolumeKey(object: object, identity: identity)
      return try body(&keyring, reference, volumeKey)
    }
  }

  private func volumeCrypt(
    _ volumeKey: borrowing FilesystemVolumeKey,
    _ keyring: borrowing KernelKeyring,
    _ input: inout [UInt8],
    _ output: inout [UInt8],
    capability: KernelKeyObjectCapability,
    mountIdentity: FilesystemVolumeIdentity,
    sector: UInt64,
    decrypt: Bool
  ) -> Bool {
    input.withUnsafeBytes { inputBytes in
      output.withUnsafeMutableBytes { outputBytes in
        volumeKey.storageCrypt(
          keyring: keyring, input: inputBytes, capability: capability,
          mountIdentity: mountIdentity, partitionRelativeSector: sector,
          into: outputBytes, decrypt: decrypt)
      }
    }
  }

  func testVolumeStorageCryptBindsMountCapabilitySectorAndRoundTrips() {
    guard let identity = identity(), let wrongEpoch = self.identity(epoch: 8),
      let outcome = withVolumeKeyring({ keyring, reference, volumeKey in
        var plaintext = [UInt8](repeating: 0, count: filesystemVolumeDataUnitBytes)
        for index in 0..<plaintext.count {
          plaintext[index] = UInt8(truncatingIfNeeded: index &* 31 &+ (index >> 7))
        }
        var ciphertext = [UInt8](repeating: 0xa5, count: plaintext.count)
        var otherSector = [UInt8](repeating: 0xa5, count: plaintext.count)
        var roundTrip = [UInt8](repeating: 0xa5, count: plaintext.count)
        let capability = KernelKeyObjectCapability(
          reference: reference, rights: KernelKeyRights.storage)
        let encrypted = volumeCrypt(
          volumeKey, keyring, &plaintext, &ciphertext, capability: capability,
          mountIdentity: identity, sector: 17, decrypt: false)
        let otherEncrypted = volumeCrypt(
          volumeKey, keyring, &plaintext, &otherSector, capability: capability,
          mountIdentity: identity, sector: 18, decrypt: false)
        let decrypted = volumeCrypt(
          volumeKey, keyring, &ciphertext, &roundTrip, capability: capability,
          mountIdentity: identity, sector: 17, decrypt: true)

        // Parity with the underlying keyring primitive for the same canonical
        // sector tweak proves this composition adds admission and binding only;
        // it must never become a second byte transformation.
        var tweakBytes = [UInt8](repeating: 0, count: 16)
        var expected = [UInt8](repeating: 0, count: plaintext.count)
        let direct = tweakBytes.withUnsafeMutableBytes { tweakOut in
          guard filesystemXTSTweak(identity: identity, partitionRelativeSector: 17, into: tweakOut)
          else { return false }
          return plaintext.withUnsafeBytes { input in
            expected.withUnsafeMutableBytes { output in
              keyring.storageCrypt(
                input, with: capability, tweak: UnsafeRawBufferPointer(tweakOut),
                into: output, decrypt: false)
            }
          }
        }

        var refusalOutput = [UInt8](repeating: 0x5c, count: plaintext.count)
        let originalRefusalOutput = refusalOutput
        let wrongMountRefused = !volumeCrypt(
          volumeKey, keyring, &plaintext, &refusalOutput, capability: capability,
          mountIdentity: wrongEpoch, sector: 17, decrypt: false)
        let outOfRangeRefused = !volumeCrypt(
          volumeKey, keyring, &plaintext, &refusalOutput, capability: capability,
          mountIdentity: identity, sector: identity.sectorCount, decrypt: false)
        let missingRightRefused = !volumeCrypt(
          volumeKey, keyring, &plaintext, &refusalOutput,
          capability: KernelKeyObjectCapability(reference: reference, rights: 0),
          mountIdentity: identity, sector: 17, decrypt: false)
        var short = Array(plaintext.dropLast())
        let shortRefused = !volumeCrypt(
          volumeKey, keyring, &short, &refusalOutput, capability: capability,
          mountIdentity: identity, sector: 17, decrypt: false)
        var shortOutput = [UInt8](repeating: 0x5c, count: plaintext.count - 1)
        let shortOutputRefused = !volumeCrypt(
          volumeKey, keyring, &plaintext, &shortOutput, capability: capability,
          mountIdentity: identity, sector: 17, decrypt: false)
        return VolumeCryptOutcome(
          plaintext: plaintext, ciphertext: ciphertext, otherSector: otherSector,
          roundTrip: roundTrip, expected: expected, refusalOutput: refusalOutput,
          originalRefusalOutput: originalRefusalOutput, encrypted: encrypted,
          otherEncrypted: otherEncrypted, decrypted: decrypted, direct: direct,
          wrongMountRefused: wrongMountRefused, outOfRangeRefused: outOfRangeRefused,
          missingRightRefused: missingRightRefused, shortRefused: shortRefused,
          shortOutputRefused: shortOutputRefused)
      })
    else {
      XCTFail("valid volume-key fixture rejected")
      return
    }
    XCTAssertTrue(outcome.encrypted)
    XCTAssertTrue(outcome.otherEncrypted)
    XCTAssertTrue(outcome.decrypted)
    XCTAssertTrue(outcome.direct)
    XCTAssertEqual(outcome.ciphertext, outcome.expected)
    XCTAssertNotEqual(outcome.ciphertext, outcome.plaintext)
    XCTAssertNotEqual(outcome.otherSector, outcome.ciphertext)
    XCTAssertEqual(outcome.roundTrip, outcome.plaintext)
    XCTAssertEqual(outcome.refusalOutput, outcome.originalRefusalOutput)
    XCTAssertTrue(outcome.wrongMountRefused)
    XCTAssertTrue(outcome.outOfRangeRefused)
    XCTAssertTrue(outcome.missingRightRefused)
    XCTAssertTrue(outcome.shortRefused)
    XCTAssertTrue(outcome.shortOutputRefused)
  }

  func testVolumeStorageCryptRejectsForeignCapabilityAndDestroyedKey() {
    guard let identity = identity() else {
      XCTFail("valid volume rejected")
      return
    }
    var slots = [KeyringSlot](repeating: KeyringSlot(), count: 6)
    slots.withUnsafeMutableBufferPointer { storage in
      guard var keyring = KernelKeyring(storage: storage) else {
        XCTFail("keyring rejected")
        return
      }
      func install(_ first: UInt8) -> UInt64? {
        var pair = [UInt8](repeating: first, count: 64)
        for index in 0..<32 { pair[32 + index] = first &+ UInt8(index &+ 1) }
        return pair.withUnsafeMutableBytes { keyring.install(material: $0, as: .storagePair) }
      }
      guard let reference = install(3), let foreign = install(91),
        let object = KernelKey(id: 91, kind: .filesystem, reference: reference)
      else {
        XCTFail("fixture keys rejected")
        return
      }
      var volumeKey = FilesystemVolumeKey(object: object, identity: identity)
      var input = [UInt8](repeating: 0x44, count: filesystemVolumeDataUnitBytes)
      var output = [UInt8](repeating: 0xcc, count: filesystemVolumeDataUnitBytes)
      let foreignCapability = KernelKeyObjectCapability(
        reference: foreign, rights: KernelKeyRights.storage)
      XCTAssertFalse(
        volumeCrypt(
          volumeKey, keyring, &input, &output, capability: foreignCapability,
          mountIdentity: identity, sector: 0, decrypt: false))
      XCTAssertEqual(output, [UInt8](repeating: 0xcc, count: output.count))

      let capability = KernelKeyObjectCapability(
        reference: reference, rights: KernelKeyRights.storage)
      XCTAssertTrue(volumeKey.retireKey(keyring: &keyring))
      XCTAssertFalse(
        volumeCrypt(
          volumeKey, keyring, &input, &output, capability: capability,
          mountIdentity: identity, sector: 0, decrypt: false))
      XCTAssertEqual(output, [UInt8](repeating: 0xcc, count: output.count))
    }
  }

}
