import TRFS
import TRFSKeys
import TarwinSecurity
import XCTest

/// Keying a volume reads one keyring slot by its reference and expands two
/// schedules. It must cost the same on a machine with thousands of live key
/// objects as on one with a single volume.
final class KeyingScaleBenchmarkTests: XCTestCase {
  private func keyings(
    _ rounds: Int, keyring: borrowing KernelKeyring, key: borrowing FilesystemVolumeKey,
    identity: FilesystemVolumeIdentity
  ) -> (nanoseconds: UInt64, keyed: Int) {
    let storage = UnsafeMutablePointer<TrfsAes256XtsCipher>.allocate(capacity: 1)
    defer { storage.deallocate() }
    var keyed = 0
    let clock = ContinuousClock()
    let start = clock.now
    for _ in 0..<rounds
    where TrfsVolumeKey.keyPortable(storage, with: key, mounting: identity, keyring: keyring) {
      keyed += 1
      storage.pointee.eraseKeyframes()
      storage.deinitialize(count: 1)
    }
    let spent = clock.now - start
    return (
      UInt64(spent.components.seconds) * 1_000_000_000
        + UInt64(spent.components.attoseconds / 1_000_000_000), keyed
    )
  }

  func testKeyingCostDoesNotGrowWithTheNumberOfLiveKeys() throws {
    let population = 4096
    let rounds = 300
    let slots = UnsafeMutableBufferPointer<KeyringSlot>.allocate(capacity: population + 2)
    slots.initialize(repeating: KeyringSlot())
    defer { slots.deallocate() }
    var keyring = KernelKeyring(storage: slots)!
    var bytes = [UInt8](repeating: 0x5a, count: 32)
    let reference = try XCTUnwrap(
      bytes.withUnsafeMutableBytes { keyring.install(material: $0, as: .derivation) })
    guard let root = KernelKey(id: 1, kind: .hardwareRoot, reference: reference) else {
      return XCTFail("no root")
    }
    let context = UnsafeMutableRawBufferPointer.allocate(
      byteCount: filesystemVolumeKeyContextByteCount(), alignment: 8)
    defer { context.deallocate() }
    func identity(_ number: Int) -> FilesystemVolumeIdentity {
      FilesystemVolumeIdentity(
        partitionLow: UInt64(number) + 1, partitionHigh: 7, firstSector: 0, sectorCount: 4096,
        keyEpoch: 1)!
    }

    guard
      let first = deriveFilesystemVolumeKey(
        parent: root, identity: identity(0), objectID: 0x100, contextStorage: context,
        keyring: &keyring)
    else { return XCTFail("no first key") }
    let alone = keyings(rounds, keyring: keyring, key: first, identity: identity(0))

    // Fill the keyring with other volumes' keys; each stays live.
    var live = 0
    for number in 1..<population {
      guard
        let other = deriveFilesystemVolumeKey(
          parent: root, identity: identity(number), objectID: 0x100 + UInt64(number),
          contextStorage: context, keyring: &keyring)
      else { continue }
      live += 1
      _ = consume other
    }
    XCTAssertEqual(live, population - 1)
    guard
      let last = deriveFilesystemVolumeKey(
        parent: root, identity: identity(population), objectID: 0x100 + UInt64(population),
        contextStorage: context, keyring: &keyring)
    else { return XCTFail("no last key") }
    let crowdedFirst = keyings(rounds, keyring: keyring, key: first, identity: identity(0))
    let crowdedLast = keyings(rounds, keyring: keyring, key: last, identity: identity(population))

    XCTAssertEqual(alone.keyed, rounds)
    XCTAssertEqual(crowdedFirst.keyed, rounds)
    XCTAssertEqual(crowdedLast.keyed, rounds)
    print(
      "volume keying: \(alone.nanoseconds / UInt64(rounds)) ns with 1 key, "
        + "\(crowdedFirst.nanoseconds / UInt64(rounds)) ns (first) and "
        + "\(crowdedLast.nanoseconds / UInt64(rounds)) ns (last) with \(population + 1) keys")
    // A scan of the population would cost thousands of times more; the
    // margin only absorbs a loaded machine.
    XCTAssertLessThanOrEqual(crowdedFirst.nanoseconds, alone.nanoseconds * 8 + 2_000_000)
    XCTAssertLessThanOrEqual(crowdedLast.nanoseconds, alone.nanoseconds * 8 + 2_000_000)
  }
}
