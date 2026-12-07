import KCore
import TarwinPanic
import TarwinTrace

// Tarwin §28.4 rule 2 and §30.1: the panic record of a stopped machine. The
// panic package owns the sequence and the per-CPU capture area; the trace
// package owns the record's bytes, the kernel log and the trace rings. This
// module is what joins them, once, for every kernel composition: the two
// `PanicPlatform` steps that touch the log and the record (`publish` and
// `writeRecord`) are the two functions at the end of this file.
//
// Nothing here allocates, takes a lock or scans: every byte of the record is
// found by arithmetic on the capture area and the rings.

/// The §35 diagnostic a panic code names. The two packages share no
/// numbering: the code goes through its spelling (decision PN-031).
public func panicRecordDiagnostic(_ code: PanicCode) -> TarwinDiagnostic? {
  var low: UInt64 = 0
  var high: UInt64 = 0
  code.spell { index, value in
    if index < 8 {
      low |= UInt64(value) << UInt64(index * 8)
    } else {
      high |= UInt64(value) << UInt64((index - 8) * 8)
    }
  }
  return parseTarwinDiagnosticCode(
    length: UInt64(PanicCode.spellingLength),
    byte: { UInt8(truncatingIfNeeded: $0 < 8 ? low >> ($0 * 8) : high >> (($0 - 8) * 8)) })
}

/// The panic's cause as one kernel log record: category `panic`, level
/// `fault`, stamped with the panic's time, its payload the cause's canonical
/// encoding (decision PN-002). It ends the record's log tail.
///
/// It is composed beside the log ring, never written into it, so a ring that
/// is full, or that the panicking CPU was writing when it failed, cannot
/// lose it (decision PN-038).
public struct PanicCauseLogRecord {
  var bytes = InlineArray<288, UInt8>(repeating: 0)

  public static var byteCount: UInt64 { KernelLogWireLayout.recordBytes }

  public init?(_ cause: PanicCause, time: UInt64) {
    guard UInt64(bytes.count) == KernelLogWireLayout.recordBytes else { return nil }
    var encoded = InlineArray<56, UInt8>(repeating: 0)
    guard encoded.count == PanicCauseEncoding.byteCount else { return nil }
    PanicCauseEncoding.encode(cause, time: time) { encoded[$0] = $1 }
    // A producer of its own: one record into slot zero of nothing shared.
    guard var writer = KernelLogProducer(capacity: 64) else { return nil }
    var composed = InlineArray<288, UInt8>(repeating: 0)
    let result = writer.recordBytes(
      .panic, .fault, filter: KernelLogFilter(defaultLevel: .trace),
      monotonic: { time }, length: UInt64(encoded.count),
      readByte: { encoded[Int($0)] }, tail: { 0 },
      writeByte: { slot, index, value in
        if slot == 0, index < 288 { composed[Int(index)] = value }
      },
      publish: { _ in })
    guard case .stored = result else { return nil }
    bytes = composed
  }

  /// Byte `offset` of the record; zero outside it.
  public func byte(_ offset: UInt64) -> UInt8 {
    offset < UInt64(bytes.count) ? bytes[Int(offset)] : 0
  }
}

/// The stopped machine as the record writer reads it: the capture area's
/// per-CPU registers (behind each CPU's stop status) and backtraces, the
/// kernel log's tail followed by the cause's record, and the trace rings'
/// tail.
///
/// A CPU stopped inside a log write or a trace emission (the stop interrupt
/// can arrive there) has begun to overwrite the oldest record of a full ring
/// without publishing the new one. That slot is neither the old record nor
/// the new one, so a tail as long as its ring is taken without its oldest
/// log record, or its oldest trace row (decision PN-038).
///
/// Made once every other CPU is stopped; valid only inside the call that
/// made it.
@safe public struct StoppedMachineSnapshots: PanicSnapshots {
  let area: UnsafePointer<PanicCaptureArea>
  let log: UnsafePointer<KernelLog>
  let trace: KernelTraceTail
  let cause: PanicCauseLogRecord
  let ringLogBytes: UInt64
  let logSkipped: UInt64
  let traceSkipped: UInt64

  // Invariant: both pointers come from borrows that outlive this value (it
  // never leaves `withStoppedMachine`), and nothing writes the rings while
  // it is read because every other CPU is stopped.
  @unsafe init(
    area: UnsafePointer<PanicCaptureArea>, log: UnsafePointer<KernelLog>,
    trace: borrowing KernelTraceRings, cause: PanicCauseLogRecord
  ) {
    unsafe self.area = area
    unsafe self.log = log
    self.cause = cause
    let held = unsafe log.pointee.tailBytes
    let ringBytes = unsafe log.pointee.capacity * KernelLogWireLayout.recordBytes
    logSkipped = held == ringBytes ? KernelLogWireLayout.recordBytes : 0
    ringLogBytes = held - logSkipped
    let tail = trace.tail()
    self.trace = tail
    let row = trace.cpuCount * PanicTraceTailLayout.itemBytes
    traceSkipped = tail.byteCount == trace.capacity * row ? row : 0
  }

  // Invariant (every member below): see `init`; the capture area checks the
  // CPU and the offset it is given.
  public var cpuCount: UInt32 { unsafe area.pointee.cpuCount }
  public func registerByteCount(cpu: UInt32) -> UInt32 {
    unsafe area.pointee.recordRegisterByteCount(cpu: cpu)
  }
  public func registerByte(cpu: UInt32, offset: UInt32) -> UInt8 {
    unsafe area.pointee.recordRegisterByte(cpu: cpu, offset: offset)
  }
  public func frameCount(cpu: UInt32) -> UInt16 {
    UInt16(truncatingIfNeeded: min(unsafe area.pointee.frameCount(cpu: cpu), 0xffff))
  }
  public func frame(cpu: UInt32, index: UInt16) -> UInt64 {
    unsafe area.pointee.frame(cpu: cpu, index: UInt32(index))
  }
  public var logBytes: UInt64 { ringLogBytes + PanicCauseLogRecord.byteCount }
  public var traceBytes: UInt64 { trace.byteCount - traceSkipped }
  public func logByte(_ offset: UInt64) -> UInt8 {
    if offset < ringLogBytes { return unsafe log.pointee.tailByte(logSkipped + offset) }
    return cause.byte(offset - ringLogBytes)
  }
  public func traceByte(_ offset: UInt64) -> UInt8 { trace.byte(traceSkipped + offset) }
}

/// Runs `body` with the stopped machine's snapshots. Nil when the cause's
/// log record cannot be composed.
public func withStoppedMachine<Result>(
  _ cause: PanicCause, time: UInt64, area: borrowing PanicCaptureArea,
  log: borrowing KernelLog, trace: borrowing KernelTraceRings,
  _ body: (StoppedMachineSnapshots) -> Result
) -> Result? {
  guard let record = PanicCauseLogRecord(cause, time: time) else { return nil }
  // Invariant: the two pointers are used only inside these closures, while
  // the borrows they were made from are held.
  return unsafe withUnsafePointer(to: area) { area in
    unsafe withUnsafePointer(to: log) { log in
      body(unsafe StoppedMachineSnapshots(area: area, log: log, trace: trace, cause: record))
    }
  }
}

/// `PanicPlatform.publish`: report the cause to the kernel log as a §35
/// diagnostic report (code, program counter, address), before the other
/// CPUs are asked to stop. It is what a reader of the log sees; a ring that
/// is full, or that this CPU was writing when it failed, loses it, which is
/// why the record's own copy of the cause is composed in `writePanicRecord`.
@discardableResult
public func reportPanicCause(
  _ cause: PanicCause, time: UInt64, cpu: UInt32, to log: borrowing KernelLog
) -> KernelLogWriteResult {
  guard let code = panicRecordDiagnostic(cause.code),
    let report = TarwinDiagnosticReport(code, subject: cause.pc, detail: cause.address)
  else { return .filtered }
  return log.report(report, cpu: UInt64(cpu), at: { time })
}

/// `PanicPlatform.writeRecord`: write the §28.4 record of the stopped
/// machine. `put` stores one byte of the reserved RAM region (`capacity`
/// bytes of it), `persist` makes the region's bytes durable across the warm
/// reset, and `mirrorCommitted` copies a committed record of the given size
/// to the firmware's persistent error store, false where there is none
/// (decision PN-037).
public func writePanicRecord(
  _ cause: PanicCause, time: UInt64, area: borrowing PanicCaptureArea,
  log: borrowing KernelLog, trace: borrowing KernelTraceRings, capacity: UInt64,
  put: (UInt64, UInt8) -> Void, persist: () -> Void, mirrorCommitted: (UInt64) -> Bool
) -> PanicRecordOutcome {
  guard let diagnostic = panicRecordDiagnostic(cause.code) else { return .unavailable }
  let result = withStoppedMachine(cause, time: time, area: area, log: log, trace: trace) {
    capturePanic(
      diagnostic, $0, capacity: capacity, put: put, persist: persist,
      mirrorCommitted: mirrorCommitted)
  }
  switch result {
  case .ramOnly: return .ramOnly
  case .ramAndFirmware: return .ramAndFirmware
  case .unavailable, nil: return .unavailable
  }
}
