import TarwinSyscallExact

/// Independent wire oracle for the revision-1 bootstrap Startup payload. The
/// payload is a little-endian byte protocol whose handle names arrive out of
/// band: a 48-byte fixed header followed by exactly one eight-byte {tag,
/// received-index} record for every received handle. This validator freezes
/// the malformed/valid boundary without importing the ABI implementation as
/// its own oracle.

// Invariant: `bytes` has at least `width` bytes at `offset`; the exact-size
// validation of the caller establishes that before decoding.
private func startupWireInteger(
  _ bytes: UnsafeRawBufferPointer, at offset: Int, width: Int
) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<width {
    unsafe value |= UInt64(bytes[offset + index]) << UInt64(index * 8)
  }
  return value
}

private func startupWireUInt32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
  unsafe UInt32(startupWireInteger(bytes, at: offset, width: 4))
}

private func startupWireUInt64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
  unsafe startupWireInteger(bytes, at: offset, width: 8)
}

/// Scalar facts of a valid revision-1 Startup identity. `entryCount` equals
/// both the number of eight-byte wire records and the number of out-of-band
/// received handle names.
public struct StartupIdentityWireFacts: Equatable, Sendable {
  public var flags: UInt32
  public var app: UInt64
  public var process: UInt64
  public var job: UInt64
  public var entryCount: UInt32

  public init(flags: UInt32, app: UInt64, process: UInt64, job: UInt64, entryCount: UInt32) {
    self.flags = flags
    self.app = app
    self.process = process
    self.job = job
    self.entryCount = entryCount
  }
}

public enum StartupIdentityWireIssue: Equatable, Sendable {
  case tooManyReceived(Int)
  case byteCountMismatch(expected: Int, actual: Int)
  case decodeOutputTooSmall(required: Int, available: Int)
  case badMagic(UInt32)
  case unsupportedVersion(UInt32)
  case countMismatch(encoded: UInt32, received: Int)
  case unknownFlags(UInt32)
  case zeroProcess
  case zeroJob
  case nonzeroReserved(UInt64)
  case invalidTag(entry: Int, tag: UInt32)
  case indexOutOfRange(entry: Int, index: UInt32)
  case zeroReceivedName(entry: Int, index: Int)
  case duplicateSlotUse(entry: Int, index: Int)
  case duplicateTag(entry: Int, tag: UInt32)
  case duplicateReceivedName(entry: Int, name: UInt64)
}

public enum StartupIdentityWireAssessment: Equatable, Sendable {
  case valid(StartupIdentityWireFacts)
  case refused(StartupIdentityWireIssue)
}

/// A tag defined for the Startup table: the small reserved range 1...16 or
/// the user-assigned range at 4096 and above. Zero and 17...4095 are not
/// startup roles.
public func startupIdentityTagValid(_ tag: UInt32) -> Bool {
  (tag >= 1 && tag <= 16) || tag >= 4096
}

/// Validate one complete Startup payload against the out-of-band names that
/// arrived with it. No output prefix is valid while any later record is
/// malformed: validation is whole-message before publication.
///
/// Because the payload has exactly one record per received handle and every
/// record index must be distinct and below that same count, the indices of a
/// valid payload are a permutation of all received slots. Consequently every
/// received name is used exactly once, and the nonzero/unique-name rules are
/// rules of the whole out-of-band vector rather than only of a subset.
public func assessStartupIdentityWire(
  _ bytes: UnsafeRawBufferPointer, received: UnsafeBufferPointer<UInt64>
) -> StartupIdentityWireAssessment {
  let count = received.count
  guard count <= 64 else { return .refused(.tooManyReceived(count)) }
  let expected = 48 + count * 8
  guard bytes.count == expected else {
    return .refused(.byteCountMismatch(expected: expected, actual: bytes.count))
  }
  let magic = unsafe startupWireUInt32(bytes, at: 0)
  guard magic == 0x5453_5254 else { return .refused(.badMagic(magic)) }
  let version = unsafe startupWireUInt32(bytes, at: 4)
  guard version == 1 else { return .refused(.unsupportedVersion(version)) }
  let encodedCount = unsafe startupWireUInt32(bytes, at: 8)
  guard encodedCount == UInt32(count) else {
    return .refused(.countMismatch(encoded: encodedCount, received: count))
  }
  let flags = unsafe startupWireUInt32(bytes, at: 12)
  let unknownFlags = flags & ~UInt32(7)
  guard unknownFlags == 0 else { return .refused(.unknownFlags(unknownFlags)) }
  let process = unsafe startupWireUInt64(bytes, at: 24)
  guard process != 0 else { return .refused(.zeroProcess) }
  let job = unsafe startupWireUInt64(bytes, at: 32)
  guard job != 0 else { return .refused(.zeroJob) }
  let reserved = unsafe startupWireUInt64(bytes, at: 40)
  guard reserved == 0 else { return .refused(.nonzeroReserved(reserved)) }

  var usedSlots: UInt64 = 0
  for entry in 0..<count {
    let at = 48 + entry * 8
    let tag = unsafe startupWireUInt32(bytes, at: at)
    guard startupIdentityTagValid(tag) else {
      return .refused(.invalidTag(entry: entry, tag: tag))
    }
    let indexWord = unsafe startupWireUInt32(bytes, at: at + 4)
    guard UInt64(indexWord) < UInt64(count) else {
      return .refused(.indexOutOfRange(entry: entry, index: indexWord))
    }
    let index = Int(indexWord)
    guard unsafe received[index] != 0 else {
      return .refused(.zeroReceivedName(entry: entry, index: index))
    }
    let bit = UInt64(1) << UInt64(index)
    guard usedSlots & bit == 0 else {
      return .refused(.duplicateSlotUse(entry: entry, index: index))
    }
    usedSlots |= bit
    for previous in 0..<entry {
      let previousTag = unsafe startupWireUInt32(bytes, at: 48 + previous * 8)
      guard previousTag != tag else {
        return .refused(.duplicateTag(entry: entry, tag: tag))
      }
      guard unsafe received[previous] != received[entry] else {
        return .refused(.duplicateReceivedName(entry: entry, name: unsafe received[entry]))
      }
    }
  }
  return .valid(
    StartupIdentityWireFacts(
      flags: flags,
      app: unsafe startupWireUInt64(bytes, at: 16),
      process: process,
      job: job,
      entryCount: UInt32(count)))
}



/// The complete decode-side input edge, including the caller's output-table
/// capacity. The ABI refuses to decode when fewer than one output entry per
/// received name exists; capacity is shape of the decode operation, not of
/// the message bytes alone.
public func assessStartupIdentityDecodeWire(
  _ bytes: UnsafeRawBufferPointer,
  received: UnsafeBufferPointer<UInt64>,
  outputCapacity: Int
) -> StartupIdentityWireAssessment {
  guard received.count <= 64 else { return .refused(.tooManyReceived(received.count)) }
  guard outputCapacity >= received.count else {
    return .refused(
      .decodeOutputTooSmall(required: received.count, available: outputCapacity))
  }
  return unsafe assessStartupIdentityWire(bytes, received: received)
}

public enum StartupIdentityEncodeWireIssue: Equatable, Sendable {
  case tooManyTags(Int)
  case outputTooSmall(required: Int, available: Int)
  case invalidTag(index: Int, tag: UInt32)
  case duplicateTag(index: Int, tag: UInt32)
}

public enum StartupIdentityEncodeWireAssessment: Equatable, Sendable {
  case valid(byteCount: Int)
  case refused(StartupIdentityEncodeWireIssue)
}

/// Validate the encode-side Startup tag table and output capacity in the
/// ABI's exact order. Capacity is proved before any tag is inspected, and no
/// byte is published unless the whole table is valid. Scalar identity
/// validity is `assessStartupIdentityWire`'s header half; the encoder's
/// already-formed identity value cannot represent an invalid scalar triple.
public func assessStartupIdentityEncodeWire(
  _ tags: UnsafeBufferPointer<UInt32>, outputCapacity: Int
) -> StartupIdentityEncodeWireAssessment {
  guard tags.count <= 64 else { return .refused(.tooManyTags(tags.count)) }
  let byteCount = 48 + tags.count * 8
  guard outputCapacity >= byteCount else {
    return .refused(.outputTooSmall(required: byteCount, available: outputCapacity))
  }
  for index in tags.indices {
    let tag = unsafe tags[index]
    guard startupIdentityTagValid(tag) else {
      return .refused(.invalidTag(index: index, tag: tag))
    }
    for previous in 0..<index {
      if unsafe tags[previous] == tag {
        return .refused(.duplicateTag(index: index, tag: tag))
      }
    }
  }
  return .valid(byteCount: byteCount)
}

public struct StartupIdentityEntryWireFacts: Equatable, Sendable {
  public var tag: UInt32
  public var receivedIndex: UInt32
  public var name: UInt64

  public init(tag: UInt32, receivedIndex: UInt32, name: UInt64) {
    self.tag = tag
    self.receivedIndex = receivedIndex
    self.name = name
  }
}

/// Decode one validated Startup table entry in wire order. Nil means the
/// message is not whole-valid or the requested output index is outside its
/// count. The decoded handle name is the received name selected by the
/// entry's out-of-band index; the table itself never carries a handle value.
public func startupIdentityEntryWire(
  _ bytes: UnsafeRawBufferPointer,
  received: UnsafeBufferPointer<UInt64>,
  index: UInt32
) -> StartupIdentityEntryWireFacts? {
  guard case .valid(let facts) = unsafe assessStartupIdentityWire(bytes, received: received),
    index < facts.entryCount
  else { return nil }
  let entry = Int(index)
  let at = 48 + entry * 8
  let tag = unsafe startupWireUInt32(bytes, at: at)
  let receivedIndex = unsafe startupWireUInt32(bytes, at: at + 4)
  return StartupIdentityEntryWireFacts(
    tag: tag,
    receivedIndex: receivedIndex,
    name: unsafe received[Int(receivedIndex)])
}
