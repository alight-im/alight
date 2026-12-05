import TarwinPanic
import TarwinTrace

// Reading a committed panic record as evidence. The format belongs to
// TarwinTrace and the stop statuses to TarwinPanic; this bridge is the one
// place both are needed. Nothing here allocates or trusts the bytes beyond
// the canonical validation: the record is checked, both tails are checked,
// and only then are typed values delivered.

/// One CPU's typed evidence inside a committed panic record.
///
/// Register and frame bytes remain in the record. The accessor methods read
/// them through the same immutable byte accessor supplied by the caller, so
/// no fixed architecture width or copy is invented here. Out-of-range reads
/// are zero, matching the capture area's read behavior.
public struct PanicRecordCPU: Equatable, Sendable {
  public let cpu: UInt32
  public let status: PanicCaptureStatus
  /// Architecture register bytes after the status byte. Zero for an offline
  /// or unresponsive CPU.
  public let registerByteCount: UInt64
  /// Captured return addresses, innermost first.
  public let frameCount: UInt64
  let registerBytesOffset: UInt64
  let framesOffset: UInt64

  /// Byte `index` of the CPU's captured architecture registers, or zero
  /// outside the captured bytes.
  public func registerByte(_ index: UInt64, recordByte: (UInt64) -> UInt8) -> UInt8 {
    guard index < registerByteCount else { return 0 }
    return recordByte(registerBytesOffset + index)
  }

  /// Return address `index` of the CPU's backtrace, or zero outside it.
  public func frame(_ index: UInt64, recordByte: (UInt64) -> UInt8) -> UInt64 {
    guard index < frameCount else { return 0 }
    var value: UInt64 = 0
    var byteIndex: UInt64 = 0
    while byteIndex < 8 {
      value |= UInt64(recordByte(framesOffset + index * 8 + byteIndex)) << (byteIndex * 8)
      byteIndex += 1
    }
    return value
  }
}

/// The fixed facts of a validated panic record.
public struct PanicRecordEvidence: Equatable, Sendable {
  public let length: UInt64
  public let cpuCount: UInt64
  public let cause: TarwinDiagnostic
  public let tails: PanicRecordTails
}

func panicEvidenceLittleEndian32(_ byte: (UInt64) -> UInt8, _ at: UInt64) -> UInt64 {
  var value: UInt64 = 0
  var index: UInt64 = 0
  while index < 4 {
    value |= UInt64(byte(at + index)) << (index * 8)
    index += 1
  }
  return value
}

func panicEvidenceStatus(_ value: UInt8) -> PanicCaptureStatus? {
  if value == PanicLayout.offlineStatus { return .offline }
  if value == PanicLayout.unresponsiveStatus { return .unresponsive }
  guard let source = PanicStopSource(rawValue: value) else { return nil }
  return .captured(source)
}

func panicTraceTailItemCPU(
  length: UInt64, fromNewest index: UInt64, byte: (UInt64) -> UInt8
) -> UInt32 {
  let start = length - (index + 1) * PanicTraceTailLayout.itemBytes
  var cpu: UInt32 = 0
  var at: UInt64 = 0
  while at < PanicTraceTailLayout.cpuBytes {
    cpu |= UInt32(byte(start + at)) << UInt32(at * 8)
    at += 1
  }
  return cpu
}

func panicTraceTailItemHasZeroRecord(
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

/// Validate every complete tail record before any evidence is delivered.
/// Leading partial bytes are not evidence: both tail formats are defined to
/// lose bytes at their front when a small reserved region cuts them. Every
/// complete log record must parse. Every complete trace item must occupy the
/// CPU position the row format assigns from the tail's end; an all-zero
/// record payload is the documented absent-history placeholder, while any
/// other unparsable payload is invalid evidence.
func validPanicEvidenceTails(
  cpuCount: UInt64, tails: PanicRecordTails, byte: (UInt64) -> UInt8
) -> Bool {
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
    let tailByte = { byte(tails.traceOffset + $0) }
    let expectedCPU = cpuCount - 1 - (traceIndex % cpuCount)
    guard UInt64(panicTraceTailItemCPU(
      length: tails.traceBytes, fromNewest: traceIndex, byte: tailByte)) == expectedCPU
    else { return false }
    if panicTraceTailItemHasZeroRecord(
      length: tails.traceBytes, fromNewest: traceIndex, byte: tailByte)
    {
      continue
    }
    guard panicTraceTailItem(
      length: tails.traceBytes, fromNewest: traceIndex, byte: tailByte) != nil
    else { return false }
  }
  return true
}

/// Validate one committed panic record through the canonical interpretation,
/// optionally delivering its typed evidence after the whole record has
/// validated. No closure is invoked for invalid evidence.
func panicEvidence(
  _ capacity: UInt64,
  byte: (UInt64) -> UInt8,
  deliver: Bool,
  cpu: (PanicRecordCPU) -> Void,
  logEntry: (KernelLogEntry) -> Void,
  traceItem: (PanicTraceTailItem) -> Void
) -> PanicRecordEvidence? {
  guard let validation = validatePanicRecord(capacity, byte) else { return nil }
  let length = validation.length
  let cause = validation.cause
  let tails = validation.tails
  let cpuCount = validation.cpuCount
  guard validPanicEvidenceTails(cpuCount: cpuCount, tails: tails, byte: byte) else { return nil }

  var at = PanicLayout.header + PanicLayout.causeRecordBytes
  var cpuIndex: UInt64 = 0
  while cpuIndex < cpuCount {
    guard byte(at) == 1 else { return nil }
    let registerLength = panicEvidenceLittleEndian32(byte, at + 1)
    let registerPayload = at + 5
    guard registerLength >= 5,
      panicEvidenceLittleEndian32(byte, registerPayload) == cpuIndex,
      let status = panicEvidenceStatus(byte(registerPayload + 4))
    else { return nil }
    let registerBytes: UInt64
    switch status {
    case .captured:
      guard registerLength > 5 else { return nil }
      registerBytes = registerLength - 5
    case .offline, .unresponsive:
      guard registerLength == 5 else { return nil }
      registerBytes = 0
    }

    let backtrace = registerPayload + registerLength
    guard byte(backtrace) == 2 else { return nil }
    let backtraceLength = panicEvidenceLittleEndian32(byte, backtrace + 1)
    let backtracePayload = backtrace + 5
    guard backtraceLength >= 4,
      (backtraceLength - 4) % 8 == 0,
      panicEvidenceLittleEndian32(byte, backtracePayload) == cpuIndex
    else { return nil }

    if deliver {
      cpu(
        PanicRecordCPU(
          cpu: UInt32(cpuIndex), status: status, registerByteCount: registerBytes,
          frameCount: (backtraceLength - 4) / 8,
          registerBytesOffset: registerPayload + 5,
          framesOffset: backtracePayload + 4))
    }
    at = backtracePayload + backtraceLength
    cpuIndex += 1
  }

  if deliver {
    var logIndex = panicLogTailEntries(length: tails.logBytes)
    while logIndex > 0 {
      logIndex -= 1
      guard let entry = panicLogTailEntry(
        length: tails.logBytes, fromNewest: logIndex,
        byte: { byte(tails.logOffset + $0) })
      else { return nil }
      logEntry(entry)
    }

    var traceIndex = panicTraceTailItems(length: tails.traceBytes)
    while traceIndex > 0 {
      traceIndex -= 1
      if let item = panicTraceTailItem(
        length: tails.traceBytes, fromNewest: traceIndex,
        byte: { byte(tails.traceOffset + $0) })
      {
        traceItem(item)
      }
    }
  }

  return PanicRecordEvidence(length: length, cpuCount: cpuCount, cause: cause, tails: tails)
}

/// Validate one committed panic record as exact evidence without delivering
/// its CPU, log or trace items. This is the same canonical interpretation as
/// `readPanicEvidence`; sources that only gate preservation of the bytes use
/// it so validation is one pass over the tails rather than validation plus a
/// delivery pass no consumer needs.
public func validatePanicEvidence(
  _ capacity: UInt64,
  byte: (UInt64) -> UInt8
) -> PanicRecordEvidence? {
  panicEvidence(
    capacity, byte: byte, deliver: false, cpu: { _ in }, logEntry: { _ in }, traceItem: { _ in })
}

/// Read one committed panic record as typed evidence.
///
/// The CPU closure receives exactly one value per CPU in CPU order. Complete
/// log entries and non-placeholder trace items are then delivered oldest to
/// newest as each tail defines that order. The result is nil unless the
/// committed record, its CPU sections and every complete tail record are
/// canonical; no closure is invoked for invalid evidence.
public func readPanicEvidence(
  _ capacity: UInt64,
  byte: (UInt64) -> UInt8,
  cpu: (PanicRecordCPU) -> Void,
  logEntry: (KernelLogEntry) -> Void,
  traceItem: (PanicTraceTailItem) -> Void
) -> PanicRecordEvidence? {
  panicEvidence(
    capacity, byte: byte, deliver: true, cpu: cpu, logEntry: logEntry, traceItem: traceItem)
}
