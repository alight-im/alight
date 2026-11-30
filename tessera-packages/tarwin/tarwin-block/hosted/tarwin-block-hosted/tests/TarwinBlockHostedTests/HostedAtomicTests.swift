#if os(macOS)
import Darwin
#else
import Glibc
#endif
import TarwinBlock
import TarwinBlockWire
import XCTest

@testable import TarwinBlockHosted

// Crash-atomic write units on the hosted backend: the write-ahead journal
// protocol, its recovery at open and the driver boundary that serves the
// wire's atomic operation against the real image.
final class HostedAtomicTests: XCTestCase {
  var dir = ""
  override func setUp() {
    var t = Array("/tmp/h4atomic.XXXXXX".utf8CString)
    dir = String(cString: mkdtemp(&t))
  }
  override func tearDown() { removeTree(dir) }

  private func unitBuffer(_ unit: Int, seed: UInt8) -> UnsafeMutableRawBufferPointer {
    let buffer = UnsafeMutableRawBufferPointer.allocate(
      byteCount: unit * HostedBlockDevice.blockBytes, alignment: 4096)
    for index in 0..<buffer.count {
      buffer[index] = UInt8(truncatingIfNeeded: Int(seed) + index / 257)
    }
    return buffer
  }

  func testCreateWithJournalAdvertisesAndRoundTripsAtomicUnit() throws {
    let path = dir + "/a.img"
    let unit = 4
    let device = try HostedBlockDevice.create(path: path, blocks: 64, atomicUnit: UInt32(unit))
    XCTAssertEqual(device.atomicUnit, UInt32(unit))
    var st = stat()
    XCTAssertEqual(stat(HostedAtomicJournal.path(forImage: path), &st), 0)
    XCTAssertEqual(st.st_size, off_t((unit + 1) * HostedBlockDevice.blockBytes))

    let driver = HostedBlockDriver(device: device)
    XCTAssertEqual(driver.limits.atomicUnit, UInt32(unit))

    let written = unitBuffer(unit, seed: 3)
    defer { written.deallocate() }
    XCTAssertTrue(device.writeAtomic(8, from: .init(written)))
    let readback = UnsafeMutableRawBufferPointer.allocate(
      byteCount: written.count, alignment: 4096)
    defer { readback.deallocate() }
    XCTAssertTrue(device.read(8, into: readback))
    XCTAssertEqual(Array(readback), Array(written))
  }

  func testWriteAtomicRefusesBadShapeAndReadOnly() throws {
    let path = dir + "/shape.img"
    let unit = 4
    let device = try HostedBlockDevice.create(path: path, blocks: 64, atomicUnit: UInt32(unit))
    let written = unitBuffer(unit, seed: 9)
    defer { written.deallocate() }
    // Misaligned LBA, partial units and writes past the end are all refused.
    XCTAssertFalse(device.writeAtomic(9, from: .init(written)))
    XCTAssertFalse(device.writeAtomic(62, from: .init(written)))
    XCTAssertFalse(
      device.writeAtomic(8, from: .init(start: written.baseAddress, count: written.count - 1)))
    // An image created without a journal has no atomic unit at all.
    let plain = try HostedBlockDevice.create(path: dir + "/plain.img", blocks: 64)
    XCTAssertEqual(plain.atomicUnit, 0)
    XCTAssertFalse(plain.writeAtomic(0, from: .init(written)))
  }

  /// Stage exactly the journal state a crash after the commit header leaves
  /// behind: valid data in the journal area, a committed header on top of a
  /// clean image region. Opening the image must finish the write.
  func testOpenReplaysCommittedJournal() throws {
    let path = dir + "/crash.img"
    let unit = 4
    let lba: UInt64 = 8
    // Pre-crash content in the target unit: what a torn write must never
    // leave half-visible. The first device is scoped so its exclusive flock
    // is released before the reopen below.
    let original = unitBuffer(unit, seed: 100)
    defer { original.deallocate() }
    try {
      let device = try HostedBlockDevice.create(path: path, blocks: 64, atomicUnit: UInt32(unit))
      XCTAssertEqual(device.atomicUnit, UInt32(unit))
      XCTAssertTrue(device.write(lba, from: .init(original)))
    }()

    let journalPath = HostedAtomicJournal.path(forImage: path)
    #if os(macOS)
    let openedFd = Darwin.open(journalPath, O_RDWR)
    #else
    let openedFd = Glibc.open(journalPath, O_RDWR)
    #endif
    XCTAssertGreaterThanOrEqual(openedFd, 0)
    let interrupted = unitBuffer(unit, seed: 5)
    defer { interrupted.deallocate() }
    XCTAssertTrue(
      HostedAtomicJournal.writeFully(
        openedFd, .init(interrupted), at: off_t(HostedBlockDevice.blockBytes)))
    let headerBlock = UnsafeMutableRawBufferPointer.allocate(
      byteCount: HostedBlockDevice.blockBytes, alignment: 16)
    defer { headerBlock.deallocate() }
    HostedAtomicJournal.writeHeaderBlock(
      into: headerBlock, unit: UInt32(unit), state: HostedAtomicJournal.committed, lba: lba,
      generation: 1, dataCRC: HostedCRC32.checksum(.init(interrupted)))
    XCTAssertTrue(HostedAtomicJournal.writeFully(openedFd, .init(headerBlock), at: 0))
    close(openedFd)

    // Reopening finishes the interrupted write exactly once: the whole unit
    // is the journaled payload, and the journal is clean afterwards.
    let reopened = try HostedBlockDevice.open(path: path)
    XCTAssertEqual(reopened.atomicUnit, UInt32(unit))
    let readback = UnsafeMutableRawBufferPointer.allocate(
      byteCount: interrupted.count, alignment: 4096)
    defer { readback.deallocate() }
    XCTAssertTrue(reopened.read(lba, into: readback))
    XCTAssertEqual(Array(readback), Array(interrupted))
    let after = UnsafeMutableRawBufferPointer.allocate(
      byteCount: HostedBlockDevice.blockBytes, alignment: 16)
    defer { after.deallocate() }
    #if os(macOS)
    let verifyFd = Darwin.open(journalPath, O_RDONLY)
    #else
    let verifyFd = Glibc.open(journalPath, O_RDONLY)
    #endif
    XCTAssertTrue(HostedAtomicJournal.readFully(verifyFd, after, at: 0))
    close(verifyFd)
    XCTAssertEqual(
      HostedAtomicJournal.readHeaderBlock(.init(after))?.state, HostedAtomicJournal.clean)
  }

  /// A torn commit — valid data area, garbage header — is no transaction at
  /// all: open must leave the image's own bytes exactly as they were.
  func testOpenDiscardsTornCommitHeader() throws {
    let path = dir + "/torn.img"
    let unit = 4
    let lba: UInt64 = 0
    let original = unitBuffer(unit, seed: 40)
    defer { original.deallocate() }
    try {
      let device = try HostedBlockDevice.create(path: path, blocks: 64, atomicUnit: UInt32(unit))
      XCTAssertTrue(device.write(lba, from: .init(original)))
    }()
    let journalPath = HostedAtomicJournal.path(forImage: path)
    #if os(macOS)
    let fd = Darwin.open(journalPath, O_RDWR)
    #else
    let fd = Glibc.open(journalPath, O_RDWR)
    #endif
    XCTAssertGreaterThanOrEqual(fd, 0)
    let garbage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: HostedBlockDevice.blockBytes, alignment: 16)
    defer { garbage.deallocate() }
    for index in 0..<garbage.count { garbage[index] = UInt8(truncatingIfNeeded: index &* 31 &+ 7) }
    XCTAssertTrue(HostedAtomicJournal.writeFully(fd, .init(garbage), at: 0))
    close(fd)

    let reopened = try HostedBlockDevice.open(path: path)
    let readback = UnsafeMutableRawBufferPointer.allocate(
      byteCount: original.count, alignment: 4096)
    defer { readback.deallocate() }
    XCTAssertTrue(reopened.read(lba, into: readback))
    XCTAssertEqual(Array(readback), Array(original))
  }

  /// The driver boundary: the wire's atomic operation is validated for
  /// shape, gathered through real grants and served crash-atomically, while
  /// a misaligned or wrongly sized atomic command is unsupported rather
  /// than partially written.
  func testDriverServesAtomicAndRefusesBadShape() throws {
    let path = dir + "/driver.img"
    let unit = 4
    let device = try HostedBlockDevice.create(path: path, blocks: 64, atomicUnit: UInt32(unit))
    let driver = HostedBlockDriver(device: device)
    let total = unit * HostedBlockDevice.blockBytes

    let memory = LoopbackMemory()
    // Split the unit across two vectors at a non-block boundary: the gather
    // preserves logical byte order regardless.
    let split = 1000
    let first = memory.allocate(bytes: split)
    let second = memory.allocate(bytes: total - split)
    for index in 0..<split { first[index] = UInt8(truncatingIfNeeded: index) }
    for index in 0..<(total - split) { second[index] = UInt8(truncatingIfNeeded: index + split) }
    let vectors: [(address: UInt64, bytes: UInt32)] = [
      (UInt64(UInt(bitPattern: first.baseAddress!)), UInt32(split)),
      (UInt64(UInt(bitPattern: second.baseAddress!)), UInt32(total - split)),
    ]
    let list = memory.vectorList(vectors)
    let payload = BlockPayload(list: list, vectors: 2)
    guard let request = BlockRequest(
      id: 1, epoch: 1, lba: 8, blocks: UInt64(unit), queue: 0, op: .atomic, qos: .standard,
      payload: payload)
    else { return XCTFail("atomic request shape rejected at the wire") }
    let completion = driver.serveRecord(request.record(), epoch: 1, queue: 0, map: memory.map)
    XCTAssertEqual(completion?.status, .ok)

    let readback = UnsafeMutableRawBufferPointer.allocate(byteCount: total, alignment: 4096)
    defer { readback.deallocate() }
    XCTAssertTrue(device.read(8, into: readback))
    for index in 0..<total {
      XCTAssertEqual(readback[index], UInt8(truncatingIfNeeded: index), "byte \(index)")
    }

    // Wrong size (not exactly one unit) and misaligned LBA are unsupported
    // and write nothing.
    guard let badSize = BlockRequest(
      id: 2, epoch: 1, lba: 8, blocks: UInt64(unit) - 1, queue: 0, op: .atomic, qos: .standard,
      payload: payload)
    else { return XCTFail("wire accepted a non-unit atomic request") }
    XCTAssertEqual(
      driver.serveRecord(badSize.record(), epoch: 1, queue: 0, map: memory.map)?.status,
      .unsupported)
    guard let misaligned = BlockRequest(
      id: 3, epoch: 1, lba: 9, blocks: UInt64(unit), queue: 0, op: .atomic, qos: .standard,
      payload: payload)
    else { return XCTFail("wire accepted a misaligned atomic request") }
    XCTAssertEqual(
      driver.serveRecord(misaligned.record(), epoch: 1, queue: 0, map: memory.map)?.status,
      .unsupported)
  }
}
