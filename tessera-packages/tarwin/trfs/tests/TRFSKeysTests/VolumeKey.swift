import Foundation
import TRFS
import TRFSCpuAes
import TRFSKeys
import TarwinSecurity
import XCTest

/// The device as a driver sees it: ciphertext sectors through one pin.
private final class Disk: TrfsRetiredBlockIO {
  let blocks: UInt64, stage: SectorPin, partition: TrfsPartitionIdentity
  var sectors: [Data]
  init(_ pin: SectorPin, partition: TrfsPartitionIdentity, blocks: UInt64) {
    stage = pin
    self.partition = partition
    self.blocks = blocks
    sectors = [Data](repeating: Data(repeating: 0, count: 4096), count: Int(blocks))
  }
  func transfer(_ block: UInt64, physical: UInt64, count: Int, read: Bool) -> Int? {
    guard block < blocks, physical == stage.physical, count == 4096 else { return nil }
    if read {
      sectors[Int(block)].copyBytes(to: stage.bytes)
    } else {
      sectors[Int(block)] = Data(stage.bytes)
    }
    return 4096
  }
  func flush() -> Bool { true }
  func erase(_ bytes: UnsafeMutableRawBufferPointer) {
    bytes.initializeMemory(as: UInt8.self, repeating: 0)
  }
}

/// One boot's security state: a keyring holding the root the platform
/// unsealed, and the volume keys derived from it.
private final class Boot {
  let slots: UnsafeMutableBufferPointer<KeyringSlot>
  var keyring: KernelKeyring
  var root: KernelKey
  var nextObject: UInt64 = 0x40
  init(rootBytes: [UInt8], capacity: Int = 8) {
    slots = .allocate(capacity: capacity)
    slots.initialize(repeating: KeyringSlot())
    var ring = KernelKeyring(storage: slots)!
    var bytes = rootBytes
    let reference = bytes.withUnsafeMutableBytes { ring.install(material: $0, as: .derivation) }!
    keyring = ring
    root = KernelKey(id: 1, kind: .hardwareRoot, reference: reference)!
  }
  deinit { slots.deallocate() }

  func volumeKey(_ identity: FilesystemVolumeIdentity) -> FilesystemVolumeKey? {
    nextObject += 1
    let storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: filesystemVolumeKeyContextByteCount(), alignment: 8)
    defer { storage.deallocate() }
    return deriveFilesystemVolumeKey(
      parent: root, identity: identity, objectID: nextObject, contextStorage: storage,
      keyring: &keyring)
  }
}

private struct Pages {
  let all: [UnsafeMutableRawBufferPointer]
  init(_ count: Int) {
    all = (0..<count).map { _ in
      let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
      page.initializeMemory(as: UInt8.self, repeating: 0)
      return page
    }
  }
  func free() { for page in all { page.deallocate() } }
}

private func identity(
  partition: UInt64 = 0x7005, sectors: UInt64 = 64, epoch: UInt64 = 1
) -> FilesystemVolumeIdentity {
  FilesystemVolumeIdentity(
    partitionLow: partition, partitionHigh: 0x1111, firstSector: 256, sectorCount: sectors,
    keyEpoch: epoch)!
}

private struct NoKey: Error {}
private let rootBytes = [UInt8]((0..<32).map { UInt8($0 &* 7 &+ 3) })
private let fileName = Array("ledger-of-the-household".utf8)
private let fileBytes = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 5) })

final class VolumeKeyTests: XCTestCase {
  /// Write a file on a volume keyed from `boot`; the root digest comes back.
  private func fill(_ disk: Disk, _ boot: Boot, _ pages: Pages, _ id: FilesystemVolumeIdentity)
    throws -> (TrfsDigest, UInt64)
  {
    guard let key = boot.volumeKey(id) else { throw NoKey() }
    let binding = try XCTUnwrap(TrfsVolumeKey.binding(of: key, mounting: id))
    let cipher = UnsafeMutablePointer<TrfsAes256XtsCipher>.allocate(capacity: 1)
    defer { cipher.deallocate() }
    XCTAssertTrue(TrfsVolumeKey.keyPortable(cipher, with: key, mounting: id, keyring: boot.keyring))
    defer { cipher.pointee.eraseKeyframes() }
    let cache = SectorPin(physical: 0x1000, bytes: pages.all[0])!
    let media = try XCTUnwrap(
      TrfsEncryptedMedia(
        io: disk, cipher: cipher, privatePage: cache, ciphertext: disk.stage, binding: binding))
    pages.all[3].initializeMemory(as: UInt8.self, repeating: 0)
    XCTAssertTrue(media.write(0, from: .init(pages.all[3])))
    XCTAssertTrue(media.write(1, from: .init(pages.all[3])))
    var volume = TrfsVolume(media: media, scratch: pages.all[2])!
    XCTAssertTrue(volume.formatBlank())
    let file = try XCTUnwrap(volume.create(1, name: fileName, kind: .file))
    XCTAssertTrue(fileBytes.withUnsafeBytes { volume.writePage(file, index: 0, bytes: $0) })
    return (try XCTUnwrap(volume.snapshot).digest, file)
  }

  func testVolumeKeyedByTheSecurityServiceSurvivesABootAndLeavesNoPlaintext() throws {
    let pages = Pages(4)
    defer { pages.free() }
    let id = identity()
    let stage = SectorPin(physical: 0x2000, bytes: pages.all[1])!
    let disk = Disk(
      stage, partition: TrfsPartitionIdentity(low: id.partitionLow, high: id.partitionHigh)!,
      blocks: id.sectorCount)
    let (root, file) = try fill(disk, Boot(rootBytes: rootBytes), pages, id)

    for sector in disk.sectors {
      XCTAssertNil(sector.range(of: Data(fileName)))
      XCTAssertNil(sector.range(of: fileBytes.prefix(32)))
      XCTAssertNil(sector.range(of: Data("TRFS".utf8)))
    }

    // Another boot holds the same root and nothing else of the first.
    let boot = Boot(rootBytes: rootBytes)
    guard let key = boot.volumeKey(id) else { throw NoKey() }
    let binding = try XCTUnwrap(TrfsVolumeKey.binding(of: key, mounting: id))
    let cipher = UnsafeMutablePointer<TrfsAes256XtsCipher>.allocate(capacity: 1)
    defer { cipher.deallocate() }
    XCTAssertTrue(TrfsVolumeKey.keyPortable(cipher, with: key, mounting: id, keyring: boot.keyring))
    let cache = SectorPin(physical: 0x1000, bytes: pages.all[0])!
    let media = try XCTUnwrap(
      TrfsEncryptedMedia(
        io: disk, cipher: cipher, privatePage: cache, ciphertext: stage, binding: binding))
    var volume = TrfsVolume(media: media, scratch: pages.all[2])!
    XCTAssertTrue(volume.mount(expected: root))
    let head = try XCTUnwrap(volume.snapshot)
    XCTAssertEqual(volume.lookup(1, name: fileName, in: head), .file(file))
    XCTAssertEqual(volume.readPage(file, index: 0, in: head, into: pages.all[3]), 4096)
    XCTAssertEqual(Data(pages.all[3]), fileBytes)
  }

  #if arch(x86_64) || arch(arm64)
    func testCpuCipherKeyedFromTheSameObjectReadsWhatThePortableOneWrote() throws {
      try XCTSkipUnless(TrfsCpuAes.present())
      let pages = Pages(4)
      defer { pages.free() }
      let id = identity()
      let stage = SectorPin(physical: 0x2000, bytes: pages.all[1])!
      let disk = Disk(
        stage, partition: TrfsPartitionIdentity(low: id.partitionLow, high: id.partitionHigh)!,
        blocks: id.sectorCount)
      let (root, file) = try fill(disk, Boot(rootBytes: rootBytes), pages, id)

      let boot = Boot(rootBytes: rootBytes)
      guard let key = boot.volumeKey(id) else { throw NoKey() }
      let binding = try XCTUnwrap(TrfsVolumeKey.binding(of: key, mounting: id))
      let cipher = UnsafeMutablePointer<TrfsCpuAesXtsCipher<TrfsOwnedVectorState>>.allocate(
        capacity: 1)
      defer { cipher.deallocate() }
      XCTAssertTrue(
        TrfsVolumeKey.keyCpu(
          cipher, with: key, mounting: id, keyring: boot.keyring, bracket: TrfsOwnedVectorState()))
      let cache = SectorPin(physical: 0x1000, bytes: pages.all[0])!
      let media = try XCTUnwrap(
        TrfsEncryptedMedia(
          io: disk, cipher: cipher, privatePage: cache, ciphertext: stage, binding: binding))
      var volume = TrfsVolume(media: media, scratch: pages.all[2])!
      XCTAssertTrue(volume.mount(expected: root))
      let head = try XCTUnwrap(volume.snapshot)
      XCTAssertEqual(volume.readPage(file, index: 0, in: head, into: pages.all[3]), 4096)
      XCTAssertEqual(Data(pages.all[3]), fileBytes)
    }
  #endif

  func testAKeyOfAnotherIdentityKeysNothing() throws {
    let boot = Boot(rootBytes: rootBytes)
    let id = identity()
    let cipher = UnsafeMutablePointer<TrfsAes256XtsCipher>.allocate(capacity: 1)
    defer { cipher.deallocate() }
    for other in [identity(partition: 0x7006), identity(sectors: 63), identity(epoch: 2)] {
      guard let key = boot.volumeKey(other) else { throw NoKey() }
      XCTAssertNil(TrfsVolumeKey.binding(of: key, mounting: id))
      XCTAssertFalse(
        TrfsVolumeKey.keyPortable(cipher, with: key, mounting: id, keyring: boot.keyring))
    }
    // Epoch zero names no key generation.
    let zero = identity(epoch: 0)
    guard let key = boot.volumeKey(zero) else { throw NoKey() }
    XCTAssertNil(TrfsVolumeKey.binding(of: key, mounting: zero))
  }

  func testAnotherEpochPartitionOrRootCannotMountTheVolume() throws {
    let pages = Pages(4)
    defer { pages.free() }
    let id = identity()
    let stage = SectorPin(physical: 0x2000, bytes: pages.all[1])!
    let partition = TrfsPartitionIdentity(low: id.partitionLow, high: id.partitionHigh)!
    let disk = Disk(stage, partition: partition, blocks: id.sectorCount)
    let (root, _) = try fill(disk, Boot(rootBytes: rootBytes), pages, id)

    var otherRoot = rootBytes
    otherRoot[0] ^= 1
    let attempts: [(Boot, FilesystemVolumeIdentity)] = [
      (Boot(rootBytes: rootBytes), identity(epoch: 2)),
      (Boot(rootBytes: otherRoot), id),
    ]
    for (boot, mounting) in attempts {
      guard let key = boot.volumeKey(mounting) else { throw NoKey() }
      let binding = try XCTUnwrap(TrfsVolumeKey.binding(of: key, mounting: mounting))
      let cipher = UnsafeMutablePointer<TrfsAes256XtsCipher>.allocate(capacity: 1)
      defer { cipher.deallocate() }
      XCTAssertTrue(
        TrfsVolumeKey.keyPortable(cipher, with: key, mounting: mounting, keyring: boot.keyring))
      let cache = SectorPin(physical: 0x1000, bytes: pages.all[0])!
      let media = try XCTUnwrap(
        TrfsEncryptedMedia(
          io: disk, cipher: cipher, privatePage: cache, ciphertext: stage, binding: binding))
      var volume = TrfsVolume(media: media, scratch: pages.all[2])!
      XCTAssertFalse(volume.mount(expected: root))
      XCTAssertFalse(volume.mount())
    }

    // A key for the partition next door has a binding the device refuses.
    let boot = Boot(rootBytes: rootBytes)
    let next = identity(partition: 0x7006)
    guard let key = boot.volumeKey(next) else { throw NoKey() }
    let binding = try XCTUnwrap(TrfsVolumeKey.binding(of: key, mounting: next))
    let cipher = UnsafeMutablePointer<TrfsAes256XtsCipher>.allocate(capacity: 1)
    defer { cipher.deallocate() }
    XCTAssertTrue(TrfsVolumeKey.keyPortable(cipher, with: key, mounting: next, keyring: boot.keyring))
    let cache = SectorPin(physical: 0x1000, bytes: pages.all[0])!
    XCTAssertNil(
      TrfsEncryptedMedia(
        io: disk, cipher: cipher, privatePage: cache, ciphertext: stage, binding: binding))
  }

  func testADestroyedOrRetiredKeyKeysNothing() throws {
    let boot = Boot(rootBytes: rootBytes)
    let id = identity()
    let cipher = UnsafeMutablePointer<TrfsAes256XtsCipher>.allocate(capacity: 1)
    defer { cipher.deallocate() }

    guard var retired = boot.volumeKey(id) else { return XCTFail("no key") }
    XCTAssertTrue(retired.retireKey { boot.keyring.destroy($0) })
    XCTAssertFalse(
      TrfsVolumeKey.keyPortable(cipher, with: retired, mounting: id, keyring: boot.keyring))

    // The object survives but the keyring no longer holds its halves.
    let context = [UInt8](repeating: 0, count: filesystemVolumeKeyContextByteCount())
    var reference: UInt64 = 0
    let derived: FilesystemVolumeKey? = {
      let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: context.count, alignment: 8)
      defer { storage.deallocate() }
      return deriveFilesystemVolumeKey(
        parent: boot.root, identity: id, objectID: 0x99, contextStorage: storage
      ) { parent, context in
        reference = boot.keyring.derive(from: parent, context: context, as: .storagePair) ?? 0
        return reference
      }
    }()
    guard let orphan = derived else { return XCTFail("no key object") }
    XCTAssertTrue(boot.keyring.destroy(reference))
    XCTAssertFalse(
      TrfsVolumeKey.keyPortable(cipher, with: orphan, mounting: id, keyring: boot.keyring))

    // A backend reference of another class is not a storage key.
    let made: FilesystemVolumeKey? = {
      let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: context.count, alignment: 8)
      defer { storage.deallocate() }
      return deriveFilesystemVolumeKey(
        parent: boot.root, identity: id, objectID: 0x9a, contextStorage: storage
      ) { parent, context in
        boot.keyring.derive(from: parent, context: context, as: .authentication)
      }
    }()
    guard let wrongClass = made else { return XCTFail("no key object") }
    XCTAssertFalse(
      TrfsVolumeKey.keyPortable(cipher, with: wrongClass, mounting: id, keyring: boot.keyring))
  }
}
