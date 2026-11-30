#if os(macOS)
import Darwin
#else
import Glibc
#endif
import Dispatch
import Synchronization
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
    XCTAssertEqual(st.st_size, off_t((unit + 2) * HostedBlockDevice.blockBytes))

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

  /// Atomic units of disjoint media ranges still share the one sidecar
  /// journal. Concurrent hosted workers must serialize that transaction
  /// state; every write here targets a different unit, so a byte mixture can
  /// come only from the journal protocol itself, never media-range overlap.
  func testConcurrentAtomicUnitsShareOneJournalSafely() throws {
    let count = 8
    let blockBytes = HostedBlockDevice.blockBytes
    let device = try HostedBlockDevice.create(
      path: dir + "/concurrent.img", blocks: UInt64(count), atomicUnit: 1)
    let written = UnsafeMutableRawBufferPointer.allocate(
      byteCount: count * blockBytes, alignment: 4096)
    defer { written.deallocate() }
    for index in 0..<written.count {
      let unit = index / blockBytes
      written[index] = UInt8(truncatingIfNeeded: unit * 37 + index / 131)
    }
    let failures = Mutex(0)
    let writtenBase = UInt(bitPattern: written.baseAddress!)
    DispatchQueue.concurrentPerform(iterations: count) { unit in
      guard let base = UnsafeMutableRawPointer(bitPattern: writtenBase) else {
        failures.withLock { $0 += 1 }
        return
      }
      let slice = UnsafeRawBufferPointer(start: base + unit * blockBytes, count: blockBytes)
      if !device.writeAtomic(UInt64(unit), from: slice) {
        failures.withLock { $0 += 1 }
      }
    }
    XCTAssertEqual(failures.withLock { $0 }, 0)

    let readback = UnsafeMutableRawBufferPointer.allocate(byteCount: blockBytes, alignment: 4096)
    defer { readback.deallocate() }
    for unit in 0..<count {
      XCTAssertTrue(device.read(UInt64(unit), into: readback))
      let expected = UnsafeRawBufferPointer(
        start: written.baseAddress! + unit * blockBytes, count: blockBytes)
      XCTAssertEqual(Array(readback), Array(expected), "unit \(unit)")
    }
  }

  /// A foreign sidecar is not an absent journal: opening must fail rather
  /// than silently downgrade an atomic image to an ordinary one. A symlink
  /// loop is one malicious or corrupted sidecar whose lookup fails even
  /// though the image itself opens cleanly.
  func testOpenRefusesForeignJournalInsteadOfDowngradingAtomicity() throws {
    let path = dir + "/foreign.img"
    try {
      _ = try HostedBlockDevice.create(path: path, blocks: 16)
    }()
    let journalPath = HostedAtomicJournal.path(forImage: path)
    XCTAssertEqual(symlink(journalPath, journalPath), 0)
    XCTAssertThrowsError(try HostedBlockDevice.open(path: path)) { error in
      XCTAssertEqual(error as? HostedDiskError, .io(ELOOP))
    }
  }

  /// A regular foreign file of a plausible journal size is foreign data too.
  /// Before the identity trailer existed its garbage first block was
  /// indistinguishable from a torn transaction header, so the image opened
  /// with an atomic unit backed by the foreign file. Authentication now
  /// fails closed instead.
  func testOpenRefusesARegularForeignJournalFile() throws {
    let path = dir + "/foreign-regular.img"
    try {
      _ = try HostedBlockDevice.create(path: path, blocks: 16)
    }()
    let journalPath = HostedAtomicJournal.path(forImage: path)
    #if os(macOS)
    let fd = Darwin.open(journalPath, O_RDWR | O_CREAT | O_EXCL, 0o600)
    #else
    let fd = Glibc.open(journalPath, O_RDWR | O_CREAT | O_EXCL, 0o600)
    #endif
    XCTAssertGreaterThanOrEqual(fd, 0)
    let garbage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: 3 * HostedBlockDevice.blockBytes, alignment: 16)
    defer { garbage.deallocate() }
    for index in garbage.indices { garbage[index] = UInt8(truncatingIfNeeded: index &* 17 &+ 3) }
    XCTAssertTrue(HostedAtomicJournal.writeFully(fd, .init(garbage), at: 0))
    close(fd)

    XCTAssertThrowsError(try HostedBlockDevice.open(path: path)) { error in
      XCTAssertEqual(error as? HostedDiskError, .badGeometry)
    }
  }

  /// Version-1 sidecars had no identity trailer. One with an intact header
  /// whose unit exactly matches its file size remains readable: recovery is
  /// performed first, then the file is extended in place with the immutable
  /// identity block and behaves as the current format.
  func testLegacyJournalIsRecoveredAndMigrated() throws {
    let path = dir + "/legacy.img"
    let unit = 4
    let lba: UInt64 = 8
    try {
      _ = try HostedBlockDevice.create(path: path, blocks: 64)
    }()
    let journalPath = HostedAtomicJournal.path(forImage: path)
    #if os(macOS)
    let fd = Darwin.open(journalPath, O_RDWR | O_CREAT | O_EXCL, 0o600)
    #else
    let fd = Glibc.open(journalPath, O_RDWR | O_CREAT | O_EXCL, 0o600)
    #endif
    XCTAssertGreaterThanOrEqual(fd, 0)
    let journalBytes = HostedAtomicJournal.legacyJournalBlocks(UInt32(unit))
      * UInt64(HostedBlockDevice.blockBytes)
    XCTAssertEqual(ftruncate(fd, off_t(journalBytes)), 0)
    let interrupted = unitBuffer(unit, seed: 73)
    defer { interrupted.deallocate() }
    XCTAssertTrue(
      HostedAtomicJournal.writeFully(
        fd, .init(interrupted), at: off_t(HostedBlockDevice.blockBytes)))
    let header = UnsafeMutableRawBufferPointer.allocate(
      byteCount: HostedBlockDevice.blockBytes, alignment: 16)
    defer { header.deallocate() }
    HostedAtomicJournal.writeHeaderBlock(
      into: header, unit: UInt32(unit), state: HostedAtomicJournal.committed, lba: lba,
      generation: 9, dataCRC: HostedCRC32.checksum(.init(interrupted)))
    XCTAssertTrue(HostedAtomicJournal.writeFully(fd, .init(header), at: 0))
    close(fd)

    let device = try HostedBlockDevice.open(path: path)
    XCTAssertEqual(device.atomicUnit, UInt32(unit))
    var st = stat()
    XCTAssertEqual(stat(journalPath, &st), 0)
    XCTAssertEqual(st.st_size, off_t((unit + 2) * HostedBlockDevice.blockBytes))
    let readback = UnsafeMutableRawBufferPointer.allocate(
      byteCount: interrupted.count, alignment: 4096)
    defer { readback.deallocate() }
    XCTAssertTrue(device.read(lba, into: readback))
    XCTAssertEqual(Array(readback), Array(interrupted))

    let replacement = unitBuffer(unit, seed: 101)
    defer { replacement.deallocate() }
    XCTAssertTrue(device.writeAtomic(0, from: .init(replacement)))
    XCTAssertTrue(device.read(0, into: readback))
    XCTAssertEqual(Array(readback), Array(replacement))
  }

  /// Migration extends the legacy file before rewriting the identity block,
  /// so a crash can leave a partially written trailer behind. The intact
  /// legacy header is still the authentication for retrying that migration;
  /// the partial trailer is never trusted or mistaken for transaction data.
  func testInterruptedLegacyMigrationIsRetried() throws {
    let path = dir + "/legacy-interrupted.img"
    let unit = 2
    try {
      _ = try HostedBlockDevice.create(path: path, blocks: 32)
    }()
    let journalPath = HostedAtomicJournal.path(forImage: path)
    #if os(macOS)
    let fd = Darwin.open(journalPath, O_RDWR | O_CREAT | O_EXCL, 0o600)
    #else
    let fd = Glibc.open(journalPath, O_RDWR | O_CREAT | O_EXCL, 0o600)
    #endif
    XCTAssertGreaterThanOrEqual(fd, 0)
    let blockBytes = HostedBlockDevice.blockBytes
    let legacyBytes = HostedAtomicJournal.legacyJournalBlocks(UInt32(unit)) * UInt64(blockBytes)
    XCTAssertEqual(ftruncate(fd, off_t(legacyBytes)), 0)
    let header = UnsafeMutableRawBufferPointer.allocate(byteCount: blockBytes, alignment: 16)
    defer { header.deallocate() }
    HostedAtomicJournal.writeHeaderBlock(
      into: header, unit: UInt32(unit), state: HostedAtomicJournal.clean, lba: 0,
      generation: 4, dataCRC: 0)
    XCTAssertTrue(HostedAtomicJournal.writeFully(fd, .init(header), at: 0))
    // The crash shape: the file has already grown into the identity block,
    // but only part of that block was written before the interruption.
    let partialBytes = 137
    XCTAssertEqual(ftruncate(fd, off_t(legacyBytes + UInt64(partialBytes))), 0)
    let partial = UnsafeMutableRawBufferPointer.allocate(byteCount: partialBytes, alignment: 16)
    defer { partial.deallocate() }
    for index in partial.indices { partial[index] = UInt8(truncatingIfNeeded: index &* 13 &+ 5) }
    XCTAssertTrue(HostedAtomicJournal.writeFully(fd, .init(partial), at: off_t(legacyBytes)))
    close(fd)

    let device = try HostedBlockDevice.open(path: path)
    XCTAssertEqual(device.atomicUnit, UInt32(unit))
    var st = stat()
    XCTAssertEqual(stat(journalPath, &st), 0)
    XCTAssertEqual(
      st.st_size,
      off_t(HostedAtomicJournal.journalBlocks(UInt32(unit)) * UInt64(blockBytes)))
    let written = unitBuffer(unit, seed: 29)
    defer { written.deallocate() }
    XCTAssertTrue(device.writeAtomic(0, from: .init(written)))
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
