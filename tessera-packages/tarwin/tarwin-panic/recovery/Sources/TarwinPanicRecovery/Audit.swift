import TarwinPanic

// Tarwin §30.3 and decision PN-024: the recovery kernel's own log is one of
// the diagnostics it exports. This is that log, rather than a byte range each
// composition invents for itself. It is append-only, bounded, allocation-free
// and chronological: every privileged request the program accepts, its
// outcome, every refusal and a restart decision is one fixed-size event. A
// credential byte is never part of an event; a request records its kind and
// byte count only.
//
// The exported artifact is the 32-byte header followed by the complete
// entries oldest first. All integers are little-endian.
//
// Header:
//   0   bytes "TRLG"
//   4   u16 revision, 1
//   6   u16 header bytes, 32
//   8   u16 entry bytes, 32
//   10  u16 zero
//   12  u32 entries present
//   16  u64 sequence of the first entry present
//   24  u64 sequence the next append will use
//
// Entry:
//   0   bytes "TLGE"
//   4   u16 kind (`RecoveryAuditKind`)
//   6   u8 outcome (`RecoveryAuditOutcome`)
//   7   u8 zero
//   8   u64 sequence
//   16  u64 subject, as the event kind documents
//   24  u64 detail, as the event kind documents

/// What a recovery-audit event is about. The raw values are part of the
/// recovery-log artifact format.
public enum RecoveryAuditKind: UInt16, Sendable, Equatable {
  /// The recovery kernel started. Subject: boot slot; detail: image kind.
  case boot = 1
  /// A status request. A start event's subject is the wire kind and detail
  /// its payload length; an answered event carries no further fields.
  case status = 2
  /// Recovery of both slots. Completion subjects are 0 finished, 1
  /// interrupted and 2 refused. For an interruption the detail is the train
  /// offset reached; for a refusal it is the log's recovery-refusal code.
  case recover = 3
  /// An erase or erase continuation. Completion subjects are 0 erased,
  /// 1 credential not confirmed, 2 session refusal and 3 stopped at a step.
  /// Detail is the verdict, refusal code or step respectively.
  case erase = 4
  /// Diagnostics export. Subject packs the exported and absent artifact
  /// bitsets in its low two bytes; detail packs withheld and failed.
  case export = 5
  /// A restart request. Subject is 1 when an unfinished erase refused it
  /// and zero when the machine may reset after the answer drains.
  case restart = 6
  /// A frame was rejected. Subject is `RecoveryRejection`'s wire value.
  case rejected = 7
}

/// How far the event's operation got. The raw values are part of the
/// recovery-log artifact format.
public enum RecoveryAuditOutcome: UInt8, Sendable, Equatable {
  /// A well-formed request was accepted; it has not completed yet.
  case started = 1
  /// The request completed and its answer was prepared.
  case answered = 2
  /// The session or operation refused it before its effect.
  case refused = 3
  /// It stopped at a resumable point.
  case interrupted = 4
  /// A device step or transfer failed.
  case failed = 5
  /// Every step finished.
  case finished = 6
}

/// One fixed-width recovery-audit event.
public struct RecoveryAuditEvent: Sendable, Equatable {
  public let kind: RecoveryAuditKind
  public let outcome: RecoveryAuditOutcome
  public let subject: UInt64
  public let detail: UInt64

  public init(
    kind: RecoveryAuditKind, outcome: RecoveryAuditOutcome, subject: UInt64 = 0,
    detail: UInt64 = 0
  ) {
    self.kind = kind
    self.outcome = outcome
    self.subject = subject
    self.detail = detail
  }
}

/// The destination of recovery-audit events. Implementations must not
/// allocate, block or retain caller memory; the recovery program calls them
/// on the same single-threaded path that performs the operation.
public protocol RecoveryAudit {
  /// Append `event`, or drop the oldest complete event when the bounded log
  /// is full. The newest events are the ones a failing recovery most needs.
  mutating func note(_ event: RecoveryAuditEvent)
}

/// An audit sink that keeps nothing. This exists for measurements whose
/// subject is link or storage cost rather than logging; a production recovery
/// composition must use a bounded log it exports.
public struct DiscardingRecoveryAudit: RecoveryAudit {
  public init() {}
  public mutating func note(_ event: RecoveryAuditEvent) {}
}

/// Bytes of the recovery-log header and of one entry.
public var recoveryLogHeaderBytes: Int { 32 }
public var recoveryLogEntryBytes: Int { 32 }

// Invariant: the buffer is valid for its count and every offset written is first checked against that count.
private func auditPut16(_ bytes: UnsafeMutableRawBufferPointer, _ offset: Int, _ value: UInt16) {
  unsafe bytes[offset] = UInt8(truncatingIfNeeded: value)
  unsafe bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
}

// Invariant: the buffer is valid for its count and every offset read is first checked against that count.
private func auditGet16(_ bytes: UnsafeRawBufferPointer, _ offset: Int) -> UInt16 {
  unsafe UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
}

// Invariant: the buffer is valid for its count and every offset read is first checked against that count.
private func auditGet64(_ bytes: UnsafeRawBufferPointer, _ offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 {
    let byte = unsafe bytes[offset + index]
    value |= UInt64(byte) << (UInt64(index) * 8)
  }
  return value
}

/// A bounded recovery log in caller-pinned memory. The memory is both the
/// audit sink and the bytes exported as the recovery-log artifact. It is
/// initialized empty: a reset starts a new recovery session and must not
/// present entries written by a session whose credential confirmation no
/// longer exists. When memory fills, the oldest complete entries are dropped
/// in order; appending remains constant-cost however long recovery runs.
@safe public struct MemoryRecoveryLog: RecoveryAudit, DiagnosticBytes {
  private let memory: UnsafeMutableRawBufferPointer
  private let capacity: UInt32

  /// Initialize `memory` as an empty recovery log. At least two entries
  /// must fit; in practice a composition should provide a page or more.
  // Invariant: the caller hands the memory over for the log's lifetime; it is valid, pinned, non-overlapping and only read through this type or exported after validation.
  public init?(memory: UnsafeMutableRawBufferPointer) {
    guard memory.count >= recoveryLogHeaderBytes + 2 * recoveryLogEntryBytes,
      unsafe memory.baseAddress != nil
    else { return nil }
    let entries = (memory.count - recoveryLogHeaderBytes) / recoveryLogEntryBytes
    guard entries <= Int(UInt32.max) else { return nil }
    unsafe self.memory = unsafe memory
    capacity = UInt32(entries)
    writeHeader(count: 0, first: 0, next: 0)
  }

  // Invariant: the log memory is valid and the header lies inside it.
  private func writeHeader(count: UInt32, first: UInt64, next: UInt64) {
    unsafe memory[0] = 0x54  // T
    unsafe memory[1] = 0x52  // R
    unsafe memory[2] = 0x4c  // L
    unsafe memory[3] = 0x47  // G
    unsafe auditPut16(memory, 4, 1)
    unsafe auditPut16(memory, 6, UInt16(recoveryLogHeaderBytes))
    unsafe auditPut16(memory, 8, UInt16(recoveryLogEntryBytes))
    unsafe auditPut16(memory, 10, 0)
    unsafe put32(memory, 12, count)
    unsafe put64(memory, 16, first)
    unsafe put64(memory, 24, next)
  }

  // Invariant: the log memory is valid and the header lies inside it.
  private func header() -> (count: UInt32, first: UInt64, next: UInt64)? {
    let bytes = unsafe UnsafeRawBufferPointer(memory)
    guard unsafe bytes[0] == 0x54, unsafe bytes[1] == 0x52, unsafe bytes[2] == 0x4c,
      unsafe bytes[3] == 0x47, unsafe auditGet16(bytes, 4) == 1,
      unsafe auditGet16(bytes, 6) == UInt16(recoveryLogHeaderBytes),
      unsafe auditGet16(bytes, 8) == UInt16(recoveryLogEntryBytes),
      unsafe auditGet16(bytes, 10) == 0
    else { return nil }
    let count = unsafe get32(bytes, 12)
    let first = unsafe auditGet64(bytes, 16)
    let next = unsafe auditGet64(bytes, 24)
    guard count <= capacity else { return nil }
    if count == 0 {
      guard first == 0, next == 0 else { return nil }
    } else {
      guard next >= first, next - first == UInt64(count) else { return nil }
    }
    return (count, first, next)
  }

  /// Append one event in constant time. Entries are written complete before
  /// the header's count and sequence window moves over them.
  // Invariant: the entry offset is derived modulo the validated capacity and therefore always lies inside the caller-provided log memory.
  public mutating func note(_ event: RecoveryAuditEvent) {
    guard let state = header() else { return }
    let sequence = state.next
    let slot = sequence % UInt64(capacity)
    let at = recoveryLogHeaderBytes + Int(slot) * recoveryLogEntryBytes
    unsafe memory[at] = 0x54  // T
    unsafe memory[at + 1] = 0x4c  // L
    unsafe memory[at + 2] = 0x47  // G
    unsafe memory[at + 3] = 0x45  // E
    unsafe auditPut16(memory, at + 4, event.kind.rawValue)
    unsafe memory[at + 6] = event.outcome.rawValue
    unsafe memory[at + 7] = 0
    unsafe put64(memory, at + 8, sequence)
    unsafe put64(memory, at + 16, event.subject)
    unsafe put64(memory, at + 24, event.detail)

    var count = state.count
    var first = state.first
    if count == capacity {
      first &+= 1
    } else {
      count += 1
    }
    writeHeader(count: count, first: first, next: sequence &+ 1)
  }

  /// Bytes of the exportable artifact: the header plus the complete entries
  /// currently retained, oldest first. Nil when the memory no longer holds a
  /// well-formed log header.
  public mutating func byteCount() -> UInt64? {
    guard let state = header() else { return nil }
    return UInt64(recoveryLogHeaderBytes) + UInt64(state.count) * UInt64(recoveryLogEntryBytes)
  }

  /// Read the exportable artifact. Entry bytes are presented chronologically
  /// even though the bounded memory holds them as a ring.
  // Invariant: offset and output length are checked against the validated artifact length before any byte is copied; each entry index is reduced modulo capacity.
  public mutating func read(at offset: UInt64, into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    guard let state = header(), let whole = byteCount(), offset <= whole,
      UInt64(bytes.count) <= whole - offset
    else { return false }
    for index in 0..<bytes.count {
      let logical = offset + UInt64(index)
      let value: UInt8
      if logical < UInt64(recoveryLogHeaderBytes) {
        value = unsafe memory[Int(logical)]
      } else {
        let entry = (logical - UInt64(recoveryLogHeaderBytes)) / UInt64(recoveryLogEntryBytes)
        let inside = Int((logical - UInt64(recoveryLogHeaderBytes)) % UInt64(recoveryLogEntryBytes))
        let ring = (state.first + entry) % UInt64(capacity)
        let at = recoveryLogHeaderBytes + Int(ring) * recoveryLogEntryBytes + inside
        value = unsafe memory[at]
      }
      unsafe bytes[index] = value
    }
    return true
  }
}

/// One parsed entry of a recovery-log artifact.
public struct RecoveryLogEntry: Equatable, Sendable {
  public let kind: RecoveryAuditKind
  public let outcome: RecoveryAuditOutcome
  public let sequence: UInt64
  public let subject: UInt64
  public let detail: UInt64
}

/// Read one 32-byte entry. Nil when the bytes are not a complete well-formed
/// entry of this revision.
// Invariant: the caller passes a buffer whose count is checked before indexing.
public func readRecoveryLogEntry(_ bytes: UnsafeRawBufferPointer) -> RecoveryLogEntry? {
  guard bytes.count == recoveryLogEntryBytes, unsafe bytes[0] == 0x54, unsafe bytes[1] == 0x4c,
    unsafe bytes[2] == 0x47, unsafe bytes[3] == 0x45, unsafe bytes[7] == 0,
    let kind = RecoveryAuditKind(rawValue: unsafe auditGet16(bytes, 4)),
    let outcome = RecoveryAuditOutcome(rawValue: unsafe bytes[6])
  else { return nil }
  return RecoveryLogEntry(
    kind: kind, outcome: outcome, sequence: unsafe auditGet64(bytes, 8),
    subject: unsafe auditGet64(bytes, 16), detail: unsafe auditGet64(bytes, 24))
}

// Invariant: every header index is checked against the artifact count before use.
private func recoveryLogArtifactHeader(
  _ artifact: UnsafeRawBufferPointer
) -> (count: UInt32, first: UInt64, next: UInt64)? {
  guard artifact.count >= recoveryLogHeaderBytes, unsafe artifact[0] == 0x54,
    unsafe artifact[1] == 0x52, unsafe artifact[2] == 0x4c, unsafe artifact[3] == 0x47,
    unsafe auditGet16(artifact, 4) == 1,
    unsafe auditGet16(artifact, 6) == UInt16(recoveryLogHeaderBytes),
    unsafe auditGet16(artifact, 8) == UInt16(recoveryLogEntryBytes),
    unsafe auditGet16(artifact, 10) == 0
  else { return nil }
  let count = unsafe get32(artifact, 12)
  guard UInt64(artifact.count) == UInt64(recoveryLogHeaderBytes)
    + UInt64(count) * UInt64(recoveryLogEntryBytes)
  else { return nil }
  let first = unsafe auditGet64(artifact, 16)
  let next = unsafe auditGet64(artifact, 24)
  if count == 0 {
    guard first == 0, next == 0 else { return nil }
  } else {
    guard next >= first, next - first == UInt64(count) else { return nil }
  }
  return (count, first, next)
}

/// The number of entries a well-formed artifact holds, or nil when it is not
/// one. The artifact must have no trailing bytes and its retained sequences
/// must be contiguous. Validation is linear in the entries once, not repeated
/// for each entry a consumer reads.
// Invariant: every index is checked against the artifact count before use.
public func recoveryLogArtifactEntryCount(_ artifact: UnsafeRawBufferPointer) -> UInt32? {
  guard let header = unsafe recoveryLogArtifactHeader(artifact) else { return nil }
  for index in 0..<Int(header.count) {
    let at = recoveryLogHeaderBytes + index * recoveryLogEntryBytes
    guard let entry = unsafe readRecoveryLogEntry(
      unsafe UnsafeRawBufferPointer(rebasing: artifact[at..<(at + recoveryLogEntryBytes)])),
      entry.sequence == header.first + UInt64(index)
    else { return nil }
  }
  return header.count
}

/// Read entry `index` of an artifact whose header is well formed, in
/// chronological order. This is constant-time after whole-artifact validation;
/// the entry's own tag, fields and sequence are still checked.
// Invariant: the count proof bounds the slice before indexing.
public func readRecoveryLogArtifactEntry(
  _ artifact: UnsafeRawBufferPointer, index: UInt32
) -> RecoveryLogEntry? {
  guard let header = unsafe recoveryLogArtifactHeader(artifact), index < header.count else { return nil }
  let at = recoveryLogHeaderBytes + Int(index) * recoveryLogEntryBytes
  guard let entry = unsafe readRecoveryLogEntry(
    unsafe UnsafeRawBufferPointer(rebasing: artifact[at..<(at + recoveryLogEntryBytes)])),
    entry.sequence == header.first + UInt64(index)
  else { return nil }
  return entry
}

/// Whether the bytes are a complete well-formed recovery-log artifact.
// Invariant: validation only reads through the bounded artifact buffer.
public func validateRecoveryLogArtifact(_ artifact: UnsafeRawBufferPointer) -> Bool {
  unsafe recoveryLogArtifactEntryCount(artifact) != nil
}
