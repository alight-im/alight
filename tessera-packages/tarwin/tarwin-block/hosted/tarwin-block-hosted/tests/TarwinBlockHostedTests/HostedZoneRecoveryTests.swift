#if os(macOS)
import Darwin
#else
import Glibc
#endif
import XCTest

@testable import TarwinBlockHosted

/// Crash recovery of the `<image>.zones` double-copy sidecar. A power loss
/// can tear at most the copy being replaced, so reopening after a torn
/// newest copy must yield the older acknowledged state, a torn older copy
/// must cost nothing, and a sidecar whose copies or header do not validate
/// — including foreign or truncated files that merely sit at the sidecar
/// path — must fail closed rather than downgrade the image to ordinary
/// random-write media or admit invented zone state.
final class HostedZoneRecoveryTests: XCTestCase {
  var dir = ""
  override func setUp() {
    var t = Array("/tmp/h4zonerecovery.XXXXXX".utf8CString)
    dir = String(cString: mkdtemp(&t))
  }
  override func tearDown() { removeTree(dir) }

  /// Overwrite a byte range of the sidecar the way a torn write leaves it:
  /// the bytes being replaced are gone, the replacement never landed.
  private func tear(_ path: String, at offset: off_t, bytes: Int) {
    #if os(macOS)
    let fd = Darwin.open(path, O_RDWR)
    #else
    let fd = Glibc.open(path, O_RDWR)
    #endif
    XCTAssertGreaterThanOrEqual(fd, 0)
    let zeros = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 16)
    memset(zeros.baseAddress!, 0, bytes)
    XCTAssertEqual(pwrite(fd, zeros.baseAddress!, bytes, offset), bytes)
    zeros.deallocate()
    close(fd)
  }

  private func overwrite(_ path: String, at offset: off_t, with buffer: UnsafeRawBufferPointer) {
    #if os(macOS)
    let fd = Darwin.open(path, O_RDWR)
    #else
    let fd = Glibc.open(path, O_RDWR)
    #endif
    XCTAssertGreaterThanOrEqual(fd, 0)
    XCTAssertEqual(pwrite(fd, buffer.baseAddress!, buffer.count, offset), buffer.count)
    close(fd)
  }

  private func makeZonedImage(_ name: String = "/zoned.img") throws -> String {
    let path = dir + name
    _ = try HostedBlockDevice.create(path: path, blocks: 12, zoneBlocks: 4)
    return path
  }

  /// The newest copy (generation parity selects it) is torn before the
  /// operation is acknowledged. Reopening must fall back to the older
  /// acknowledged copy, and the device must keep accepting zone state
  /// mutations afterwards: recovery is not a read-only degradation.
  func testTornNewestCopyFallsBackToOlderAcknowledgedState() throws {
    let path = try makeZonedImage()
    do {
      let device = try HostedBlockDevice.open(path: path)
      XCTAssertEqual(device.zone(0, count: 4, action: .open), .ok)
      XCTAssertEqual(
        device.zoneSnapshot(containing: 0),
        HostedZoneState(condition: .explicitOpen, writePointer: 0))
    }
    // The open transition was generation 2, written to copy 0. Tearing copy
    // 0 is the power loss landing inside exactly the copy being replaced.
    let sidecar = HostedZoneMetadata.path(forImage: path)
    tear(
      sidecar, at: HostedZoneMetadata.recordOffset(0, copy: 0),
      bytes: HostedZoneMetadata.recordBytes)

    let recovered = try HostedBlockDevice.open(path: path)
    XCTAssertEqual(
      recovered.zoneSnapshot(containing: 0),
      HostedZoneState(condition: .empty, writePointer: 0),
      "the pre-loss acknowledged state is the creation record in copy 1")
    // Zones never touched by the mutation are unaffected.
    XCTAssertEqual(
      recovered.zoneSnapshot(containing: 4),
      HostedZoneState(condition: .empty, writePointer: 0))
    // Recovery does not wedge the control plane: the same transition can be
    // acknowledged again and persists across one more reopen.
    XCTAssertEqual(recovered.zone(0, count: 4, action: .open), .ok)
    XCTAssertEqual(
      recovered.zoneSnapshot(containing: 0),
      HostedZoneState(condition: .explicitOpen, writePointer: 0))
  }

  /// Tearing the older copy — the one not being written — must not happen
  /// in a correct implementation, but even then the newest acknowledged
  /// state survives because the copy being replaced is intact.
  func testTornOlderCopyKeepsNewestAcknowledgedState() throws {
    let path = try makeZonedImage()
    do {
      let device = try HostedBlockDevice.open(path: path)
      XCTAssertEqual(device.zone(0, count: 4, action: .open), .ok)
    }
    let sidecar = HostedZoneMetadata.path(forImage: path)
    tear(
      sidecar, at: HostedZoneMetadata.recordOffset(0, copy: 1),
      bytes: HostedZoneMetadata.recordBytes)

    let recovered = try HostedBlockDevice.open(path: path)
    XCTAssertEqual(
      recovered.zoneSnapshot(containing: 0),
      HostedZoneState(condition: .explicitOpen, writePointer: 0))
  }

  /// A power loss that somehow reaches both copies leaves no validated zone
  /// state at all. Open fails closed rather than inventing an empty zone.
  func testBothCopiesTornFailClosed() throws {
    let path = try makeZonedImage()
    let sidecar = HostedZoneMetadata.path(forImage: path)
    for copy in 0..<2 {
      tear(
        sidecar, at: HostedZoneMetadata.recordOffset(0, copy: copy),
        bytes: HostedZoneMetadata.recordBytes)
    }
    XCTAssertThrowsError(try HostedBlockDevice.open(path: path)) { error in
      XCTAssertEqual(error as? HostedDiskError, .badGeometry)
    }
  }

  /// The geometry header is immutable identity: a torn header means the
  /// whole sidecar is unauthenticated, however intact its records are.
  func testTornHeaderFailsClosed() throws {
    let path = try makeZonedImage()
    tear(HostedZoneMetadata.path(forImage: path), at: 8, bytes: 8)
    XCTAssertThrowsError(try HostedBlockDevice.open(path: path)) { error in
      XCTAssertEqual(error as? HostedDiskError, .badGeometry)
    }
  }

  /// A foreign file of a plausible sidecar size is not a sidecar. Presence
  /// must fail closed exactly as it does for the atomic journal: opening
  /// the image as ordinary random-write media would silently strip the
  /// zoned model from media written through it.
  func testForeignSidecarFileFailsClosed() throws {
    let path = dir + "/foreign.img"
    _ = try HostedBlockDevice.create(path: path, blocks: 12)
    let sidecar = HostedZoneMetadata.path(forImage: path)
    let bytes = HostedZoneMetadata.headerBytes + 3 * HostedZoneMetadata.recordStride
    #if os(macOS)
    let fd = Darwin.open(sidecar, O_RDWR | O_CREAT | O_EXCL, 0o600)
    #else
    let fd = Glibc.open(sidecar, O_RDWR | O_CREAT | O_EXCL, 0o600)
    #endif
    XCTAssertGreaterThanOrEqual(fd, 0)
    XCTAssertEqual(ftruncate(fd, off_t(bytes)), 0)
    close(fd)
    XCTAssertThrowsError(try HostedBlockDevice.open(path: path)) { error in
      XCTAssertEqual(error as? HostedDiskError, .badGeometry)
    }
  }

  /// A truncated sidecar — the tail of the last write never landed on the
  /// file itself — is foreign geometry, not an ordinary image.
  func testTruncatedSidecarFailsClosed() throws {
    let path = try makeZonedImage()
    let sidecar = HostedZoneMetadata.path(forImage: path)
    #if os(macOS)
    let fd = Darwin.open(sidecar, O_RDWR)
    #else
    let fd = Glibc.open(sidecar, O_RDWR)
    #endif
    XCTAssertGreaterThanOrEqual(fd, 0)
    XCTAssertEqual(ftruncate(fd, off_t(HostedZoneMetadata.headerBytes + 40)), 0)
    close(fd)
    XCTAssertThrowsError(try HostedBlockDevice.open(path: path)) { error in
      XCTAssertEqual(error as? HostedDiskError, .badGeometry)
    }
  }

  /// A symlink at the sidecar path is a lookup failure, never a downgrade
  /// of the image's zoned identity.
  func testSymlinkSidecarFailsClosed() throws {
    let path = dir + "/linked.img"
    _ = try HostedBlockDevice.create(path: path, blocks: 12)
    let sidecar = HostedZoneMetadata.path(forImage: path)
    XCTAssertEqual(symlink(sidecar, sidecar), 0)
    XCTAssertThrowsError(try HostedBlockDevice.open(path: path)) { error in
      guard case .io = error as? HostedDiskError else {
        XCTFail("expected an io error, got \(error)")
        return
      }
    }
  }

  /// The copy with the newer generation is the acknowledged state when both
  /// copies validate: the comparison, not the copy index, decides. This
  /// writes both records through the sidecar's own encoding, the state a
  /// crashless sequence of mutations reaches on disk.
  func testNewerGenerationWinsRegardlessOfCopyIndex() throws {
    let path = try makeZonedImage()
    let sidecar = HostedZoneMetadata.path(forImage: path)
    let record = UnsafeMutableRawBufferPointer.allocate(
      byteCount: HostedZoneMetadata.recordBytes, alignment: 16)
    defer { record.deallocate() }
    // Copy 0 carries generation 5, copy 1 generation 4; the newer one has a
    // write pointer the older does not.
    HostedZoneMetadata.writeRecord(
      into: record, zone: 0,
      value: HostedZoneRecord(
        condition: .implicitOpen, writePointer: 2, generation: 5, writeID: 0, writeEpoch: 0))
    overwrite(sidecar, at: HostedZoneMetadata.recordOffset(0, copy: 0), with: .init(record))
    HostedZoneMetadata.writeRecord(
      into: record, zone: 0,
      value: HostedZoneRecord(
        condition: .implicitOpen, writePointer: 1, generation: 4, writeID: 0, writeEpoch: 0))
    overwrite(sidecar, at: HostedZoneMetadata.recordOffset(0, copy: 1), with: .init(record))

    let device = try HostedBlockDevice.open(path: path)
    XCTAssertEqual(
      device.zoneSnapshot(containing: 0),
      HostedZoneState(condition: .implicitOpen, writePointer: 2))
  }

  /// A record whose write pointer passes its zone's end is not a valid
  /// copy, however intact its checksum: geometry validation is part of
  /// authentication. With the other copy valid the device recovers from it.
  func testOutOfZoneWritePointerIsNotAValidCopy() throws {
    let path = try makeZonedImage()
    let sidecar = HostedZoneMetadata.path(forImage: path)
    let record = UnsafeMutableRawBufferPointer.allocate(
      byteCount: HostedZoneMetadata.recordBytes, alignment: 16)
    defer { record.deallocate() }
    // Generation 6 claims a write pointer past the end of the four-block
    // zone; generation 5 in the other copy is the last coherent state.
    HostedZoneMetadata.writeRecord(
      into: record, zone: 0,
      value: HostedZoneRecord(
        condition: .implicitOpen, writePointer: 5, generation: 6, writeID: 0, writeEpoch: 0))
    overwrite(sidecar, at: HostedZoneMetadata.recordOffset(0, copy: 0), with: .init(record))
    HostedZoneMetadata.writeRecord(
      into: record, zone: 0,
      value: HostedZoneRecord(
        condition: .implicitOpen, writePointer: 1, generation: 5, writeID: 0, writeEpoch: 0))
    overwrite(sidecar, at: HostedZoneMetadata.recordOffset(0, copy: 1), with: .init(record))

    let device = try HostedBlockDevice.open(path: path)
    XCTAssertEqual(
      device.zoneSnapshot(containing: 0),
      HostedZoneState(condition: .implicitOpen, writePointer: 1))
  }

  /// When neither copy describes the zone's own geometry, open fails
  /// closed rather than clamping the pointer into the zone.
  func testOutOfZoneWritePointerInBothCopiesFailsClosed() throws {
    let path = try makeZonedImage()
    let sidecar = HostedZoneMetadata.path(forImage: path)
    let record = UnsafeMutableRawBufferPointer.allocate(
      byteCount: HostedZoneMetadata.recordBytes, alignment: 16)
    defer { record.deallocate() }
    for copy in 0..<2 {
      HostedZoneMetadata.writeRecord(
        into: record, zone: 0,
        value: HostedZoneRecord(
          condition: .full, writePointer: 9, generation: UInt64(copy + 2), writeID: 0,
          writeEpoch: 0))
      overwrite(sidecar, at: HostedZoneMetadata.recordOffset(0, copy: copy), with: .init(record))
    }
    XCTAssertThrowsError(try HostedBlockDevice.open(path: path)) { error in
      XCTAssertEqual(error as? HostedDiskError, .badGeometry)
    }
  }
}
