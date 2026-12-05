#if os(macOS)
import Darwin
#else
import Glibc
#endif
import TRFS
import TarwinBlockHosted
import XCTest

@testable import TRFSHosted

final class HostedDiskTests: XCTestCase {
  var dir = ""
  override func setUp() { dir = tempDir() }
  override func tearDown() { removeTree(dir) }

  /// A volume label is not a host path. Names that would escape the disks
  /// directory, disappear at the C-string boundary or carry control bytes are
  /// refused before an image location exists; ordinary byte-exact Unicode and
  /// punctuation remain valid volume names.
  func testImageNamesAreConfinedToTheDisksDirectory() throws {
    let base = try HostedBlockDevice.disksDirectory(home: dir)
    let ordinary = try HostedTrfsDisk.imagePath(name: "Data Ω.1", home: dir)
    XCTAssertTrue(ordinary.hasPrefix(base + "/"))
    XCTAssertFalse(String(ordinary.dropFirst((base + "/").count)).contains("/"))
    XCTAssertTrue(ordinary.hasSuffix(".trfs"))
    XCTAssertNoThrow(try HostedTrfsDisk.imagePath(name: String(repeating: "a", count: 250), home: dir))

    for name in [
      "", ".", "..", "../outside", "a/b", "bad\u{0}name", "bad\u{1f}name",
      String(repeating: "a", count: 251),
    ] {
      XCTAssertThrowsError(try HostedTrfsDisk.imagePath(name: name, home: dir), name) {
        XCTAssertEqual($0 as? HostedTrfsError, .badImageName)
      }
    }
  }

  func testFirstStartFormatsThenRemountsWithData() throws {
    let path = try HostedTrfsDisk.imagePath(name: "Data", home: dir)
    XCTAssertTrue(path.hasSuffix("/Library/Application Support/Tessera/Disks/Data.trfs"))
    var file: UInt64 = 0
    do {
      let disk = try HostedTrfsDisk.openData(path: path, blocks: 1 << 16)
      file = try XCTUnwrap(disk.withVolume { $0.create(1, name: Array("hello".utf8), kind: .file) })
      let text = Array("hello from tarwind".utf8)
      XCTAssertTrue(disk.withVolume { v in
        text.withUnsafeBytes { v.writePage(file, index: 0, bytes: $0) }
      })
    }
    let disk = try HostedTrfsDisk.openData(path: path, blocks: 1 << 16)
    let out = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
    defer { out.deallocate() }
    let n = disk.withVolume { v -> Int? in
      guard let root = v.snapshot,
        case .file(let id) = v.lookup(1, name: Array("hello".utf8), in: root), id == file
      else { return nil }
      return v.readPage(file, index: 0, in: root, into: out)
    }
    XCTAssertEqual(n, 18)
    XCTAssertEqual(String(decoding: out.prefix(18), as: UTF8.self), "hello from tarwind")
    var st = stat()
    stat(path, &st)
    XCTAssertEqual(st.st_size, 1 << 28)
    XCTAssertLessThan(Int(st.st_blocks) * 512, 4 << 20, "disk stays sparse")
    XCTAssertEqual(
      access(HostedTrfsDisk.temporaryImagePath(for: path), F_OK), -1,
      "publication leaves no staging image")
  }

  /// New hosted data images carry the block layer's one-block crash-atomic
  /// unit, and TRFS's durable anchor publication reaches it: every anchor
  /// flip advances the journal generation rather than writing a bare anchor
  /// sector into the image.
  func testAnchorPublicationUsesHostedAtomicWriteUnit() throws {
    let path = dir + "/atomic.trfs"
    let journal = path + ".journal"
    func generation() -> UInt64? {
      let fd = open(journal, O_RDONLY | O_CLOEXEC)
      guard fd >= 0 else { return nil }
      defer { close(fd) }
      var bytes = [UInt8](repeating: 0, count: 8)
      let read = bytes.withUnsafeMutableBytes { pread(fd, $0.baseAddress, 8, 24) }
      guard read == 8 else { return nil }
      var value: UInt64 = 0
      for index in 0..<8 { value |= UInt64(bytes[index]) << UInt64(index * 8) }
      return value
    }

    let disk = try HostedTrfsDisk.openData(path: path, blocks: 64)
    XCTAssertEqual(disk.device.atomicUnit, 1)
    let formatted = try XCTUnwrap(generation())
    XCTAssertGreaterThan(formatted, 0, "formatting's first anchor did not use the atomic unit")

    let file = try XCTUnwrap(disk.withVolume { $0.create(1, name: Array("atomic".utf8), kind: .file) })
    let created = try XCTUnwrap(generation())
    XCTAssertGreaterThan(created, formatted, "creation's anchor did not use the atomic unit")

    let byte = [UInt8(0x5a)]
    XCTAssertTrue(byte.withUnsafeBytes { bytes in
      disk.withVolume { $0.writePage(file, index: 0, bytes: bytes) }
    })
    XCTAssertGreaterThan(
      try XCTUnwrap(generation()), created, "data publication's anchor did not use the atomic unit")
  }

  /// A crash between the two halves of first publication leaves a clean
  /// sidecar without an image. The next creator cannot mistake it for live
  /// journal state because no image can be using it, replaces it, and still
  /// publishes an atomic volume.
  func testOrphanedPublicationJournalIsReplaced() throws {
    let path = dir + "/orphaned.trfs"
    let orphanedSource = dir + "/journal-source"
    do {
      _ = try HostedBlockDevice.create(path: orphanedSource, blocks: 64, atomicUnit: 1)
    }
    XCTAssertEqual(rename(orphanedSource + ".journal", path + ".journal"), 0)
    XCTAssertEqual(unlink(orphanedSource), 0)

    let disk = try HostedTrfsDisk.openData(path: path, blocks: 64)
    XCTAssertEqual(disk.device.atomicUnit, 1)
    XCTAssertNotNil(disk.withVolume { $0.snapshot })
  }

  /// A creation image whose creator went away before publication is not a
  /// volume and must never make the real volume fail closed forever.
  func testStaleCreationImageIsReclaimedAndPublishedAgain() throws {
    let path = dir + "/d.trfs"
    let staging = HostedTrfsDisk.temporaryImagePath(for: path)
    var stale: HostedBlockDevice? = try HostedBlockDevice.create(
      path: staging, blocks: 64, atomicUnit: 1)
    stale = nil

    let disk = try HostedTrfsDisk.openData(path: path, blocks: 64)
    XCTAssertNotNil(disk.withVolume { $0.snapshot })
    XCTAssertEqual(access(staging, F_OK), -1)
    XCTAssertEqual(access(staging + ".journal", F_OK), -1)
  }

  /// Publication is atomic no-replace: a loser of a first-start race joins
  /// the winner's volume and never overwrites it with its own empty image.
  func testImagePublicationNeverReplacesExistingVolume() throws {
    let path = dir + "/d.trfs"
    var file: UInt64 = 0
    do {
      let disk = try HostedTrfsDisk.openData(path: path, blocks: 64)
      file = try XCTUnwrap(disk.withVolume { $0.create(1, name: Array("kept".utf8), kind: .file) })
    }

    let staging = HostedTrfsDisk.temporaryImagePath(for: path)
    var loser: HostedBlockDevice? = try HostedBlockDevice.create(path: staging, blocks: 64)
    loser = nil
    switch HostedTrfsDisk.publishImageNoReplace(from: staging, to: path) {
    case .exists: break
    case .published: XCTFail("an existing volume was replaced")
    case .failed(let error): XCTFail("publication failed with host error \(error)")
    }
    XCTAssertEqual(unlink(staging), 0)

    let disk = try HostedTrfsDisk.openData(path: path, blocks: 64)
    XCTAssertEqual(
      disk.withVolume { v -> UInt64? in
        guard let root = v.snapshot,
          case .file(let id) = v.lookup(1, name: Array("kept".utf8), in: root)
        else { return nil }
        return id
      }, file)
  }

  /// A boot's swap discard is not dropped at the hosted media boundary:
  /// TRFS's advisory discard reaches the file-backed block device, whose
  /// punched or zeroed blocks then read as zeros.
  func testSwapDiscardReachesHostedBlockDevice() throws {
    let path = dir + "/swap.trfs"
    let disk = try HostedTrfsDisk.openData(path: path, blocks: 128)
    let extent = try XCTUnwrap(disk.withVolume { volume in
      Array("swap".utf8).withUnsafeBytes { volume.openExtent(in: 1, nameBytes: $0, sectors: 4) }
    })
    let filled = [UInt8](repeating: 0xa5, count: 4096)
    XCTAssertTrue(filled.withUnsafeBytes { bytes in
      disk.withVolume { volume in volume.writeExtent(extent, sector: 0, from: bytes) }
    })

    let stage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { stage.deallocate() }
    let store = try XCTUnwrap(TrfsSwapStore(extent: extent, slotBytes: 4096, staging: stage))
    XCTAssertTrue(disk.withVolume { store.discardAll(on: $0) })

    let out = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
    defer { out.deallocate() }
    XCTAssertTrue(disk.device.read(extent.first, into: out))
    XCTAssertTrue(out.allSatisfy { $0 == 0 }, "the hosted device still holds the old boot's frame")
  }

  func testDamagedImageIsNeverReformatted() throws {
    let path = dir + "/bad.trfs"
    _ = try HostedBlockDevice.create(path: path, blocks: 64)
    XCTAssertThrowsError(try HostedTrfsDisk.openData(path: path, blocks: 64)) {
      XCTAssertEqual($0 as? HostedTrfsError, .mount)
    }
    let d = try HostedBlockDevice.open(path: path)
    let p = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
    defer { p.deallocate() }
    XCTAssertTrue(d.read(0, into: p))
    XCTAssertTrue(p.allSatisfy { $0 == 0 }, "anchor left untouched")
  }

  func testSecondTarwindIsLockedOut() throws {
    let path = dir + "/d.trfs"
    let a = try HostedTrfsDisk.openData(path: path, blocks: 64)
    XCTAssertThrowsError(try HostedTrfsDisk.openData(path: path, blocks: 64)) {
      XCTAssertEqual($0 as? HostedTrfsError, .disk(.locked))
    }
    _ = a
  }

  func testSystemMountFailsClosed() throws {
    let path = dir + "/sys.trfs"
    var head: TrfsDigest?
    do {
      let d = try HostedTrfsDisk.openData(path: path, blocks: 64)
      _ = d.withVolume { $0.create(1, name: Array("bin".utf8), kind: .directory) }
      head = d.withVolume { $0.snapshot?.digest }
    }
    var raw = [UInt8](repeating: 0, count: 32)
    XCTAssertTrue(raw.withUnsafeMutableBytes { head!.encode(into: $0) })
    var measured: [TrfsDigest] = []
    let ok = try raw.withUnsafeBytes { r in
      try HostedTrfsDisk.openSystem(path: path, bootSetRoot: r) { measured.append($0); return true }
    }
    XCTAssertNotNil(ok.withVolume { $0.snapshot })
    XCTAssertEqual(measured, [head!])
    withExtendedLifetime(ok) {}
  }

  func testSystemMountRejectsBadRootAndFailedMeasurement() throws {
    let path = dir + "/sys.trfs"
    var raw = [UInt8](repeating: 0, count: 32)
    do {
      let d = try HostedTrfsDisk.openData(path: path, blocks: 64)
      _ = d.withVolume { $0.create(1, name: Array("bin".utf8), kind: .directory) }
      XCTAssertTrue(raw.withUnsafeMutableBytes { d.withVolume { $0.snapshot! }.digest.encode(into: $0) })
    }
    XCTAssertThrowsError(try raw.withUnsafeBytes { r in
      try HostedTrfsDisk.openSystem(path: path, bootSetRoot: r) { _ in false }
    })
    XCTAssertThrowsError(try raw.withUnsafeBytes { r in
      try HostedTrfsDisk.openSystem(path: path, bootSetRoot: .init(rebasing: r[0..<31])) { _ in true }
    })
    raw[0] ^= 1
    XCTAssertThrowsError(try raw.withUnsafeBytes { r in
      try HostedTrfsDisk.openSystem(path: path, bootSetRoot: r) { _ in true }
    })
  }
}
