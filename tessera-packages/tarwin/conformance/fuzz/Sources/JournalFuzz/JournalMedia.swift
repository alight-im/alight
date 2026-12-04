import TRFSJournal

/// A synchronous sector machine with a volatile write cache. It is hostile
/// only in ways a real device may be: reads can fail, a durable write can
/// reach stable storage while its answer is lost, and a reboot loses every
/// cached write that was not flushed. Every attempted operation is recorded
/// before validation so the harness can also prove the journal never emits an
/// out-of-range or short write.
final class JournalFuzzMedia: TRFSJournalMedia {
  var stable: [[UInt8]]
  var cache: [UInt64: [UInt8]] = [:]
  var events: [String] = []
  var attempts: [String] = []
  var readFailureOrdinals: Set<Int> = []
  var readOrdinal = 0
  var durableWritesThenFails = false
  var discards: [(UInt64, UInt64)] = []
  var invalidWriteAttempts: [String] = []
  var dataWriteSectors: [UInt64] = []
  var durableWriteSectors: [UInt64] = []

  init(sectors: Int) {
    stable = [[UInt8]](repeating: [UInt8](repeating: 0, count: 4096), count: sectors)
  }

  var sectors: UInt64 { UInt64(stable.count) }

  func readSector(_ sector: UInt64, into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    readOrdinal += 1
    attempts.append("read:\(sector):\(bytes.count)")
    guard !readFailureOrdinals.contains(readOrdinal), sector < sectors, bytes.count == 4096 else {
      return false
    }
    let source = cache[sector] ?? stable[Int(sector)]
    for index in 0..<4096 { bytes[index] = source[index] }
    events.append("read:\(sector)")
    return true
  }

  func writeSector(_ sector: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    attempts.append("write:\(sector):\(bytes.count)")
    guard sector < sectors, bytes.count == 4096 else {
      invalidWriteAttempts.append("write:\(sector):\(bytes.count)")
      return false
    }
    dataWriteSectors.append(sector)
    cache[sector] = Array(bytes)
    events.append("write:\(sector)")
    return true
  }

  func flush() -> Bool {
    attempts.append("flush")
    for (sector, bytes) in cache { stable[Int(sector)] = bytes }
    cache.removeAll()
    events.append("flush")
    return true
  }

  func writeSectorDurable(_ sector: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    attempts.append("durable:\(sector):\(bytes.count)")
    guard sector < sectors, bytes.count == 4096 else {
      invalidWriteAttempts.append("durable:\(sector):\(bytes.count)")
      return false
    }
    durableWriteSectors.append(sector)
    stable[Int(sector)] = Array(bytes)
    cache[sector] = nil
    events.append("durable:\(sector)")
    return !durableWritesThenFails
  }

  @discardableResult
  func discard(_ first: UInt64, count: UInt64) -> Bool {
    attempts.append("discard:\(first):\(count)")
    discards.append((first, count))
    events.append("discard:\(first)+\(count)")
    return true
  }

  /// Power returns; a volatile cache does not.
  func rebootInPlace() {
    cache.removeAll()
    events.append("reboot")
  }
}

func journalPutLE(_ value: UInt64, into bytes: inout [UInt8], at: Int) {
  for index in 0..<8 {
    bytes[at + index] = UInt8(truncatingIfNeeded: value >> UInt64(8 * index))
  }
}

func journalGetLE(_ bytes: [UInt8], at: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 { value |= UInt64(bytes[at + index]) << UInt64(8 * index) }
  return value
}

func journalDigestObject(_ digest: [UInt8]) -> TRFSJournalDigest? {
  guard digest.count == 32 else { return nil }
  return digest.withUnsafeBytes { TRFSJournalDigest($0) }
}

func journalReference(sector: UInt64, digest: [UInt8]) -> TRFSJournalReference? {
  guard let object = journalDigestObject(digest) else { return nil }
  return TRFSJournalReference(sector: sector, digest: object)
}

/// Construct one anchor sector directly from the storage format. `rehash`
/// controls whether bytes 4064..<4096 are the oracle SHA-256 of the first
/// 4064 bytes; checksum-valid malformed anchors are as important as torn ones.
func makeJournalAnchorBytes(
  magic: UInt64,
  generation: UInt64,
  firstUnused: UInt64,
  volumeSectors: UInt64,
  headSector: UInt64,
  headDigest: [UInt8],
  reserved: [(offset: Int, value: UInt8)] = [],
  rehash: Bool = true
) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 4096)
  journalPutLE(magic, into: &bytes, at: 0)
  journalPutLE(generation, into: &bytes, at: 8)
  journalPutLE(firstUnused, into: &bytes, at: 16)
  journalPutLE(volumeSectors, into: &bytes, at: 24)
  journalPutLE(headSector, into: &bytes, at: 32)
  if headDigest.count == 32 {
    bytes.replaceSubrange(40..<72, with: headDigest)
  }
  for patch in reserved where patch.offset >= 72 && patch.offset < 4064 {
    bytes[patch.offset] = patch.value
  }
  let digest = JournalFuzzSHA256.hash(Array(bytes[..<4064]))
  if rehash { bytes.replaceSubrange(4064..<4096, with: digest) }
  return bytes
}

func rehashJournalAnchor(_ bytes: inout [UInt8]) {
  guard bytes.count == 4096 else { return }
  let digest = JournalFuzzSHA256.hash(Array(bytes[..<4064]))
  bytes.replaceSubrange(4064..<4096, with: digest)
}

func withJournalScratch<Result>(_ body: (UnsafeMutableRawBufferPointer) throws -> Result) rethrows -> Result {
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { scratch.deallocate() }
  return try body(scratch)
}

/// The independent anchor oracle. It is written from the TRFS publication
/// format, not by asking the implementation to reparse its own answer.
func oracleDecodeJournalAnchor(
  _ bytes: [UInt8], slot: UInt64, volumeSectors: UInt64
) -> TRFSJournalAnchorDecode {
  guard bytes.count == 4096, slot <= 1, volumeSectors >= 4 else { return .malformed }
  if bytes.allSatisfy({ $0 == 0 }) { return .blank }
  let checksum = JournalFuzzSHA256.hash(Array(bytes[..<4064]))
  guard checksum.elementsEqual(bytes[4064..<4096]) else { return .torn }
  let magic = journalGetLE(bytes, at: 0)
  let generation = journalGetLE(bytes, at: 8)
  let firstUnused = journalGetLE(bytes, at: 16)
  let encodedVolume = journalGetLE(bytes, at: 24)
  let headSector = journalGetLE(bytes, at: 32)
  let headDigest = Array(bytes[40..<72])
  let reservedClear = bytes[72..<4064].allSatisfy { $0 == 0 }
  let digestZero = headDigest.allSatisfy { $0 == 0 }
  let headEmpty = headSector == 0 && digestZero
  let headValid = headEmpty || (headSector >= 2 && headSector < firstUnused && !digestZero)
  guard magic == 0x0001_0000_5346_5254,
    encodedVolume == volumeSectors,
    reservedClear,
    generation != 0,
    generation & 1 == slot,
    firstUnused >= 2,
    firstUnused <= volumeSectors,
    headValid
  else { return .malformed }
  guard let digest = journalDigestObject(headDigest) else { return .malformed }
  return .valid(TRFSJournalAnchor(
    generation: generation, firstUnused: firstUnused, volumeSectors: encodedVolume,
    head: TRFSJournalReference(sector: headSector, digest: digest)))
}

/// Independent two-anchor recovery over bytes already read from stable
/// storage. Read ordering and media failures remain in the caller because
/// they are part of the recovery protocol rather than the anchor format.
func oracleRecoverJournalAnchors(
  slot0: [UInt8], slot1: [UInt8], volumeSectors: UInt64,
  verifyHead: (TRFSJournalReference) -> Bool = { _ in true }
) -> TRFSJournalRecovery {
  var selected: TRFSJournalAnchor?
  for (slot, bytes) in [(UInt64(0), slot0), (UInt64(1), slot1)] {
    switch oracleDecodeJournalAnchor(bytes, slot: slot, volumeSectors: volumeSectors) {
    case .blank, .torn:
      continue
    case .malformed:
      return .malformed
    case .valid(let anchor):
      if let older = selected {
        if anchor.generation == older.generation { return .malformed }
        let higher = anchor.generation > older.generation ? anchor : older
        let lower = anchor.generation > older.generation ? older : anchor
        if higher.firstUnused < lower.firstUnused { return .malformed }
      }
      if anchor.generation > (selected?.generation ?? 0) { selected = anchor }
    }
  }
  guard let anchor = selected else { return .blank }
  guard anchor.head.isEmpty || verifyHead(anchor.head) else { return .headInvalid(anchor) }
  return .selected(anchor)
}
