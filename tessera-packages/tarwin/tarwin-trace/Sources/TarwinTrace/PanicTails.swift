// §28.4: the panic record carries the tail of the kernel log and of the
// kernel trace. Both are read here from the live rings of a stopped machine,
// as bytes whose newest record is last, so a record that has room for only
// part of a tail keeps the newest part. Nothing here allocates or scans: a
// byte of either tail is found by arithmetic.
//
// Log tail: whole 288-byte log records, oldest first (`KernelLog.tailBytes`).
//
// Trace tail: 36-byte items, each the CPU as a little-endian u32 followed by
// one 32-byte trace record. Items come in rows of one item per CPU, in CPU
// order; the last row holds each CPU's newest record, the row before it each
// CPU's second newest, and so on. A CPU with fewer records than there are
// rows has an all-zero record in its older rows, which is not a record.
// Cutting the front of the tail therefore keeps the same number of newest
// records for every CPU rather than the whole history of the last one.

public enum PanicTraceTailLayout {
  public static let cpuBytes: UInt64 = 4
  public static let itemBytes: UInt64 = cpuBytes + KernelTraceWireLayout.recordBytes
}

/// The kernel trace tail of a stopped machine. Made once every other CPU is
/// frozen; the rings must not be written while it is read.
public struct KernelTraceTail: @unchecked Sendable {
  let cpus: UnsafeMutablePointer<KernelTraceCPU>
  let cpuCount: UInt64
  let capacity: UInt64
  /// Rows: the most records any one CPU's ring still holds.
  let rows: UInt64

  public var byteCount: UInt64 { rows * cpuCount * PanicTraceTailLayout.itemBytes }

  /// Byte `offset` of the tail; zero outside it.
  public func byte(_ offset: UInt64) -> UInt8 {
    let item = offset / PanicTraceTailLayout.itemBytes
    let within = offset % PanicTraceTailLayout.itemBytes
    let row = item / cpuCount
    let cpu = item % cpuCount
    guard row < rows else { return 0 }
    if within < PanicTraceTailLayout.cpuBytes {
      return UInt8(truncatingIfNeeded: cpu >> (within * 8))
    }
    let state = cpus + Int(cpu)
    let produced = state.pointee.producer.produced
    let age = rows - 1 - row
    guard age < min(produced, capacity) else { return 0 }
    let slot = (produced - 1 - age) & (capacity - 1)
    return state.pointee.ring.base.load(
      fromByteOffset: Int(
        KernelTraceRingLayout.recordsOffset + slot * KernelTraceWireLayout.recordBytes + within
          - PanicTraceTailLayout.cpuBytes),
      as: UInt8.self)
  }
}

extension KernelTraceRings {
  /// The trace tail as the rings hold it now, whether or not the trace
  /// service took the records. Costs one pass over the CPUs.
  public borrowing func tail() -> KernelTraceTail {
    var rows: UInt64 = 0
    var cpu: UInt64 = 0
    while cpu < cpuCount {
      rows = max(rows, min((cpus + Int(cpu)).pointee.producer.produced, capacity))
      cpu += 1
    }
    return KernelTraceTail(cpus: cpus, cpuCount: cpuCount, capacity: capacity, rows: rows)
  }
}

/// One record of a panic record's trace tail.
public struct PanicTraceTailItem {
  public let cpu: UInt32
  public let record: TraceRecord
}

/// Whole items in a trace tail of `length` bytes. A tail cut to fit loses
/// bytes at its front, so items are counted and read from its end.
public func panicTraceTailItems(length: UInt64) -> UInt64 {
  length / PanicTraceTailLayout.itemBytes
}

/// Item `index` of a trace tail, zero being the newest row's last CPU. Nil
/// for an index outside the tail, for the empty item of a CPU that had no
/// record that old, and for bytes that are not a trace record.
public func panicTraceTailItem(
  length: UInt64, fromNewest index: UInt64, byte: (UInt64) -> UInt8
) -> PanicTraceTailItem? {
  guard index < panicTraceTailItems(length: length) else { return nil }
  let start = length - (index + 1) * PanicTraceTailLayout.itemBytes
  var cpu: UInt32 = 0
  var at: UInt64 = 0
  while at < PanicTraceTailLayout.cpuBytes {
    cpu |= UInt32(byte(start + at)) << UInt32(at * 8)
    at += 1
  }
  guard
    let record = parseKernelTraceRecord({ byte(start + PanicTraceTailLayout.cpuBytes + $0) })
  else { return nil }
  return PanicTraceTailItem(cpu: cpu, record: record)
}

/// Whole entries in a log tail of `length` bytes, counted from its end.
public func panicLogTailEntries(length: UInt64) -> UInt64 {
  length / KernelLogWireLayout.recordBytes
}

/// Entry `index` of a log tail, zero being the newest. Nil for an index
/// outside the tail and for bytes that are not a log record.
public func panicLogTailEntry(
  length: UInt64, fromNewest index: UInt64, byte: (UInt64) -> UInt8
) -> KernelLogEntry? {
  guard index < panicLogTailEntries(length: length) else { return nil }
  let start = length - (index + 1) * KernelLogWireLayout.recordBytes
  return parseKernelLogRecord { byte(start + $0) }
}

private func panicTraceTailZeroRecord(
  length: UInt64, fromNewest index: UInt64, byte: (UInt64) -> UInt8
) -> Bool {
  let start = length - (index + 1) * PanicTraceTailLayout.itemBytes
  var at = PanicTraceTailLayout.cpuBytes
  while at < PanicTraceTailLayout.itemBytes {
    if byte(start + at) != 0 { return false }
    at += 1
  }
  return true
}

/// Validate the canonical contents of one panic record's log and trace tails.
/// Leading partial bytes are not evidence: both tail formats are defined to
/// lose bytes at their front when a small reserved region cuts them. Every
/// complete log record must parse, and the newest one must be the panic
/// cause record the writer appends after the ring's own entries: category
/// `panic`, level `fault`, and the 56-byte cause payload whose semantic
/// encoding belongs to the panic package. Every complete trace item must
/// occupy the CPU position the row format assigns from the tail's end; an
/// all-zero record payload is the documented absent-history placeholder,
/// while any other unparsable payload is invalid evidence.
func validatePanicTailEvidence(
  cpuCount: UInt64, tails: PanicRecordTails, byte: (UInt64) -> UInt8
) -> Bool {
  guard cpuCount != 0 else { return false }
  guard
    let terminal = panicLogTailEntry(
      length: tails.logBytes, fromNewest: 0,
      byte: { byte(tails.logOffset + $0) }),
    terminal.category == .panic, terminal.level == .fault,
    terminal.length == 56, !terminal.truncated
  else { return false }
  var logIndex = panicLogTailEntries(length: tails.logBytes)
  while logIndex > 0 {
    logIndex -= 1
    guard panicLogTailEntry(
      length: tails.logBytes, fromNewest: logIndex,
      byte: { byte(tails.logOffset + $0) }) != nil
    else { return false }
  }

  var traceIndex = panicTraceTailItems(length: tails.traceBytes)
  while traceIndex > 0 {
    traceIndex -= 1
    let expectedCPU = cpuCount - 1 - (traceIndex % cpuCount)
    var cpu: UInt64 = 0
    let start = tails.traceBytes - (traceIndex + 1) * PanicTraceTailLayout.itemBytes
    var at: UInt64 = 0
    while at < PanicTraceTailLayout.cpuBytes {
      cpu |= UInt64(byte(tails.traceOffset + start + at)) << (at * 8)
      at += 1
    }
    guard cpu == expectedCPU else { return false }
    if panicTraceTailZeroRecord(
      length: tails.traceBytes, fromNewest: traceIndex,
      byte: { byte(tails.traceOffset + $0) })
    {
      continue
    }
    guard panicTraceTailItem(
      length: tails.traceBytes, fromNewest: traceIndex,
      byte: { byte(tails.traceOffset + $0) }) != nil
    else { return false }
  }
  return true
}

/// Validate a committed panic record as exact evidence: the fixed capture
/// structure and every complete log and trace tail record. The result carries
/// the same fixed facts as `validatePanicRecord`; unlike `panicSize`, nil
/// means the bytes must not be archived as a boot-failure record even when
/// their checksum is correct.
public func validatePanicRecordEvidence(
  _ capacity: UInt64, _ byte: (UInt64) -> UInt8
) -> PanicRecordValidation? {
  guard let validation = validatePanicRecord(capacity, byte),
    validatePanicTailEvidence(
      cpuCount: validation.cpuCount, tails: validation.tails, byte: byte)
  else { return nil }
  return validation
}

/// Where a committed panic record keeps its log and trace tails: the offset
/// of each tail's first byte in the record and its length.
public struct PanicRecordTails: Equatable, Sendable {
  public let logOffset: UInt64
  public let logBytes: UInt64
  public let traceOffset: UInt64
  public let traceBytes: UInt64
}

/// The tails of the panic record in `capacity` bytes, for whoever collects
/// it at the next boot. Nil unless the record is complete and committed
/// (`panicSize`): a record that fails its checksum or its structure has no
/// tails to read. The two tails are the record's last two sections, so they
/// are found from the per-CPU sections' stated lengths, one step per CPU.
public func panicRecordTails(_ capacity: UInt64, _ get: (UInt64) -> UInt8) -> PanicRecordTails? {
  validatePanicRecord(capacity, get)?.tails
}
