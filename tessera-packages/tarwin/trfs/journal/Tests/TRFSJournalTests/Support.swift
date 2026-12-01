import XCTest
@testable import TRFSJournal

/// A write+flush model of a medium without a forced-unit-access primitive.
/// Unlike `MemoryMedia`'s direct durable write, its durable operation is the
/// protocol's write followed by flush, so tests can cut power between the two
/// stable-storage boundaries of the publication anchor itself.
final class WriteFlushMemoryMedia: TRFSJournalMedia {
  var stable: [[UInt8]]
  var cache: [UInt64: [UInt8]] = [:]
  var powerIsCut = false
  var cutAfterWriteSector: UInt64?
  var cutAfterFlushIncludingSector: UInt64?

  init(sectors: Int) {
    stable = Array(repeating: Array(repeating: 0, count: 4096), count: sectors)
  }

  init(stable: [[UInt8]]) {
    self.stable = stable
  }

  var sectors: UInt64 { UInt64(stable.count) }

  // Invariant: `bytes` addresses writable memory for its whole count.
  @unsafe func readSector(_ sector: UInt64, into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    guard !powerIsCut, sector < sectors, bytes.count == 4096 else { return false }
    let source = cache[sector] ?? stable[Int(sector)]
    for i in 0..<4096 { unsafe bytes[i] = source[i] }
    return true
  }

  // Invariant: `bytes` addresses readable memory for its whole count.
  @unsafe func writeSector(_ sector: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    guard !powerIsCut, sector < sectors, bytes.count == 4096 else { return false }
    cache[sector] = unsafe Array(bytes)
    if sector == cutAfterWriteSector { powerIsCut = true }
    return true
  }

  func flush() -> Bool {
    guard !powerIsCut else { return false }
    let cutAfterThisFlush = cutAfterFlushIncludingSector.map { cache[$0] != nil } ?? false
    for (sector, bytes) in cache { stable[Int(sector)] = bytes }
    cache.removeAll()
    if cutAfterThisFlush { powerIsCut = true }
    return true
  }

  // Invariant: as `writeSector`.
  @unsafe func writeSectorDurable(_ sector: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    unsafe writeSector(sector, from: bytes) && flush()
  }

  func reboot() -> WriteFlushMemoryMedia {
    WriteFlushMemoryMedia(stable: stable)
  }
}

/// A sparse large-volume model for scale tests: sector count is geometry,
/// not an allocation of the whole device.
final class SparseMedia: TRFSJournalMedia {
  let sectors: UInt64
  var stored: [UInt64: [UInt8]] = [:]

  init(sectors: UInt64) {
    self.sectors = sectors
  }

  // Invariant: `bytes` addresses writable memory for its whole count.
  @unsafe func readSector(_ sector: UInt64, into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    guard sector < sectors, bytes.count == 4096 else { return false }
    if let source = stored[sector] {
      for i in 0..<4096 { unsafe bytes[i] = source[i] }
    } else {
      for i in 0..<4096 { unsafe bytes[i] = 0 }
    }
    return true
  }

  // Invariant: `bytes` addresses readable memory for its whole count.
  @unsafe func writeSector(_ sector: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    guard sector < sectors, bytes.count == 4096 else { return false }
    stored[sector] = unsafe Array(bytes)
    return true
  }

  func flush() -> Bool { true }

  @discardableResult
  func discard(_ first: UInt64, count: UInt64) -> Bool {
    guard first < sectors, count <= sectors - first else { return false }
    return true
  }
}

final class MemoryMedia: TRFSJournalMedia {
  var stable: [[UInt8]]
  var cache: [UInt64: [UInt8]] = [:]
  var events: [String] = []
  var failReads = false
  var failWrites = false
  var failFlushes = false
  var durableWritesThenFails = false
  var discards: [(UInt64, UInt64)] = []
  var readCount = 0

  init(sectors: Int) {
    stable = Array(repeating: Array(repeating: 0, count: 4096), count: sectors)
  }

  init(stable: [[UInt8]]) {
    self.stable = stable
  }

  var sectors: UInt64 { UInt64(stable.count) }

  // Invariant: `bytes` addresses writable memory for its whole count.
  @unsafe func readSector(_ sector: UInt64, into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    readCount += 1
    guard !failReads, sector < sectors, bytes.count == 4096 else { return false }
    let source = cache[sector] ?? stable[Int(sector)]
    for i in 0..<4096 { unsafe bytes[i] = source[i] }
    return true
  }

  // Invariant: `bytes` addresses readable memory for its whole count.
  @unsafe func writeSector(_ sector: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    guard !failWrites, sector < sectors, bytes.count == 4096 else { return false }
    cache[sector] = unsafe Array(bytes)
    events.append("write:\(sector)")
    return true
  }

  func flush() -> Bool {
    guard !failFlushes else { return false }
    for (sector, bytes) in cache { stable[Int(sector)] = bytes }
    cache.removeAll()
    events.append("flush")
    return true
  }

  // Invariant: as `writeSector`.
  @unsafe func writeSectorDurable(_ sector: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    guard sector < sectors, bytes.count == 4096 else { return false }
    stable[Int(sector)] = unsafe Array(bytes)
    cache[sector] = nil
    events.append("durable:\(sector)")
    return !durableWritesThenFails
  }

  @discardableResult
  func discard(_ first: UInt64, count: UInt64) -> Bool {
    discards.append((first, count))
    events.append("discard:\(first)+\(count)")
    return true
  }

  func reboot() -> MemoryMedia {
    MemoryMedia(stable: stable)
  }
}

func withScratch<Result>(_ body: (UnsafeMutableRawBufferPointer) throws -> Result) rethrows -> Result {
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { scratch.deallocate() }
  return try body(scratch)
}

func sectorBytes(_ value: UInt8) -> [UInt8] {
  Array(repeating: value, count: 4096)
}

func reference(to bytes: [UInt8], sector: UInt64) -> TRFSJournalReference {
  bytes.withUnsafeBytes { input in
    TRFSJournalReference(sector: sector, digest: unsafe TRFSJournalSHA256.hash(input))
  }
}

func rehash(_ bytes: inout [UInt8]) {
  let digest = bytes.withUnsafeBytes { input in
    unsafe TRFSJournalSHA256.hash(UnsafeRawBufferPointer(rebasing: input[..<4064]))
  }
  bytes.withUnsafeMutableBytes { output in
    unsafe digest.encode(into: output, at: 4064)
  }
}

func putJournalWord(_ value: UInt64, into bytes: inout [UInt8], at: Int) {
  bytes.withUnsafeMutableBytes { output in
    unsafe output.journalPut(at, value)
  }
}

func encodedAnchor(_ anchor: TRFSJournalAnchor) -> [UInt8] {
  var bytes = Array(repeating: UInt8(0), count: 4096)
  bytes.withUnsafeMutableBytes { output in
    XCTAssertTrue(unsafe TRFSJournalAnchors.encode(anchor, into: output))
  }
  return bytes
}

func decoded(_ bytes: [UInt8], slot: UInt64, volumeSectors: UInt64) -> TRFSJournalAnchorDecode {
  bytes.withUnsafeBytes { input in
    unsafe TRFSJournalAnchors.decode(input, slot: slot, volumeSectors: volumeSectors)
  }
}
