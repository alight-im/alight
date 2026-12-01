import KCore
import TarwinPanic
import TarwinPanicRecord
import TarwinTrace
import XCTest

/// A stopped machine: a capture area, a kernel log and per-CPU trace rings
/// in page-aligned storage, and a reserved region for the record.
struct Refused: Error {}

/// Restore the outer panic-record checksum after a test deliberately
/// rewrites evidence bytes, isolating evidence validation from the checksum.
private func resealRecord(_ bytes: inout [UInt8]) {
  func step(_ initial: UInt32, _ byte: UInt8) -> UInt32 {
    var value = initial ^ UInt32(byte)
    for _ in 0..<8 { value = value & 1 == 0 ? value >> 1 : (value >> 1) ^ 0xedb8_8320 }
    return value
  }
  let length = Int(bytes[4]) | Int(bytes[5]) << 8 | Int(bytes[6]) << 16 | Int(bytes[7]) << 24
  var crc = step(step(0xffff_ffff, bytes[2]), bytes[3])
  for index in Int(PanicLayout.header)..<length { crc = step(crc, bytes[index]) }
  let digest = crc ^ 0xffff_ffff
  for index in 0..<4 { bytes[8 + index] = UInt8((digest >> (index * 8)) & 255) }
}

final class Machine {
  static let registerBytes: UInt32 = 16
  static let frameLimit: UInt32 = 4
  let cpuCount: UInt32
  let ring: UInt64
  let area: UnsafeMutablePointer<PanicCaptureArea>
  let log: UnsafeMutablePointer<KernelLog>
  let trace: UnsafeMutablePointer<KernelTraceRings>
  var region: [UInt8]
  private var storage: [UnsafeMutableRawBufferPointer] = []

  init(cpuCount: UInt32 = 3, ring: UInt64 = 64, regionBytes: Int = 1 << 20) throws {
    self.cpuCount = cpuCount
    self.ring = ring
    region = [UInt8](repeating: 0, count: regionBytes)
    func pages(_ bytes: Int) -> UnsafeMutableRawBufferPointer {
      let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 16384)
      buffer.initializeMemory(as: UInt8.self, repeating: 0)
      return buffer
    }
    let areaBytes = try XCTUnwrap(
      PanicCaptureArea.bytesRequired(
        cpuCount: cpuCount, registerCapacity: Self.registerBytes, frameCapacity: Self.frameLimit))
    let areaStorage = pages(areaBytes)
    let logStorage = pages(Int(try XCTUnwrap(KernelLog.storageBytes(capacity: ring))))
    let traceStorage = pages(
      Int(try XCTUnwrap(KernelTraceRings.storageBytes(cpus: UInt64(cpuCount), capacity: ring))))
    storage = [areaStorage, logStorage, traceStorage]
    area = .allocate(capacity: 1)
    log = .allocate(capacity: 1)
    trace = .allocate(capacity: 1)
    guard
      let captureArea = PanicCaptureArea(
        storage: areaStorage, cpuCount: cpuCount, registerCapacity: Self.registerBytes,
        frameCapacity: Self.frameLimit),
      let kernelLog = KernelLog(
        storage: logStorage, capacity: ring, filter: KernelLogFilter(defaultLevel: .info)),
      let rings = KernelTraceRings(storage: traceStorage, cpus: UInt64(cpuCount), capacity: ring)
    else { throw Refused() }
    area.initialize(to: captureArea)
    log.initialize(to: kernelLog)
    trace.initialize(to: rings)
    XCTAssertTrue(trace.pointee.gate.set(.contextSwitch, enabled: true))
  }

  deinit {
    area.deinitialize(count: 1).deallocate()
    log.deinitialize(count: 1).deallocate()
    trace.deinitialize(count: 1).deallocate()
    storage.forEach { $0.deallocate() }
  }

  /// A CPU stops and saves two register words and two frames.
  func stop(_ cpu: UInt32, _ source: PanicStopSource) {
    XCTAssertTrue(area.pointee.begin(cpu: cpu))
    for offset in 0..<Self.registerBytes {
      XCTAssertTrue(
        area.pointee.putRegisterByte(
          cpu: cpu, offset: offset, UInt8(truncatingIfNeeded: 0x10 * (cpu + 1) + offset)))
    }
    XCTAssertTrue(area.pointee.appendFrame(cpu: cpu, 0x1000 + UInt64(cpu)))
    XCTAssertTrue(area.pointee.appendFrame(cpu: cpu, 0x2000 + UInt64(cpu)))
    XCTAssertTrue(area.pointee.finish(cpu: cpu, source: source))
  }

  func logLine(_ time: UInt64, cpu: UInt64 = 0) -> KernelLogWriteResult {
    log.pointee.log(.boot, .notice, cpu: cpu, at: { time }, "line")
  }

  func switchThread(cpu: UInt64, at time: UInt64) -> KernelTraceEmitResult {
    trace.pointee.emit(
      .contextSwitch, cpu: cpu, at: { time },
      event: { .contextSwitch(previousThread: 0, nextThread: time) })
  }

  func write(_ cause: PanicCause, time: UInt64, mirror: Bool = false) -> PanicRecordOutcome {
    var bytes = region
    let outcome = writePanicRecord(
      cause, time: time, area: area.pointee, log: log.pointee, trace: trace.pointee,
      capacity: UInt64(bytes.count), put: { bytes[Int($0)] = $1 }, persist: {},
      mirrorCommitted: { _ in mirror })
    region = bytes
    return outcome
  }

  /// The payload of the `index`th section of `kind` in the record left.
  func section(_ kind: UInt8, _ index: Int) -> [UInt8]? {
    let length = Int(panicSize(UInt64(region.count)) { self.region[Int($0)] })
    var at = Int(PanicLayout.header)
    var found = 0
    while at + 5 <= length {
      var size = 0
      for i in 0..<4 { size |= Int(region[at + 1 + i]) << (i * 8) }
      guard at + 5 + size <= length else { return nil }
      if region[at] == kind {
        if found == index { return Array(region[(at + 5)..<(at + 5 + size)]) }
        found += 1
      }
      at += 5 + size
    }
    return nil
  }

  func logEntries() -> [KernelLogEntry] {
    guard let tail = section(3, 0) else { return [] }
    let count = panicLogTailEntries(length: UInt64(tail.count))
    return (0..<count).reversed().compactMap {
      panicLogTailEntry(length: UInt64(tail.count), fromNewest: $0) { tail[Int($0)] }
    }
  }

  func traceItems() -> [PanicTraceTailItem] {
    guard let tail = section(4, 0) else { return [] }
    let count = panicTraceTailItems(length: UInt64(tail.count))
    return (0..<count).reversed().compactMap {
      panicTraceTailItem(length: UInt64(tail.count), fromNewest: $0) { tail[Int($0)] }
    }
  }
}

final class PanicRecordTests: XCTestCase {
  let cause = PanicCause.assertion(cpu: 1, pc: 0xffff_8000_0012_3456, site: 77)

  /// Every cause the panic package can raise names a diagnostic the record
  /// writer accepts as a panic.
  func testEveryPanicCodeNamesAPanicDiagnostic() throws {
    var raw: UInt16 = 1
    var seen = 0
    while let code = PanicCode(rawValue: raw) {
      let diagnostic = try XCTUnwrap(panicRecordDiagnostic(code))
      XCTAssertEqual(diagnostic.area, .panic)
      XCTAssertEqual(diagnostic.response, .panicKernel)
      var spelling = [UInt8](repeating: 0, count: PanicCode.spellingLength)
      code.spell { spelling[$0] = $1 }
      XCTAssertEqual(
        parseTarwinDiagnosticCode(length: 12, byte: { spelling[Int($0)] }), diagnostic)
      raw += 1
      seen += 1
    }
    XCTAssertGreaterThan(seen, 0)
  }

  /// The record of a stopped machine validates and carries the code, each
  /// CPU's stop status, registers and backtrace, the log's entries in order
  /// followed by the cause, and each CPU's trace records.
  func testRecordCarriesTheStoppedMachine() throws {
    let machine = try Machine()
    XCTAssertEqual(machine.logLine(100), .stored)
    XCTAssertEqual(machine.logLine(200), .stored)
    XCTAssertEqual(machine.switchThread(cpu: 0, at: 110), .stored)
    XCTAssertEqual(machine.switchThread(cpu: 2, at: 120), .stored)
    XCTAssertEqual(machine.switchThread(cpu: 2, at: 130), .stored)
    XCTAssertEqual(
      reportPanicCause(cause, time: 300, cpu: 1, to: machine.log.pointee), .stored)
    machine.stop(1, .panicking)
    machine.stop(0, .interrupt)
    XCTAssertEqual(machine.area.pointee.seal(cpu: 2, online: true), .unresponsive)

    XCTAssertEqual(machine.write(cause, time: 300), .ramOnly)
    XCTAssertEqual(
      panicRecordCause(UInt64(machine.region.count)) { machine.region[Int($0)] },
      panicRecordDiagnostic(cause.code))

    for (cpu, status) in [(0, PanicStopSource.interrupt.rawValue), (1, PanicStopSource.panicking.rawValue)] {
      let registers = try XCTUnwrap(machine.section(1, cpu))
      XCTAssertEqual(registers[4], status)
      XCTAssertEqual(
        Array(registers.dropFirst(5)),
        (0..<Machine.registerBytes).map { UInt8(truncatingIfNeeded: 0x10 * UInt32(cpu + 1) + $0) })
      let frames = try XCTUnwrap(machine.section(2, cpu))
      XCTAssertEqual(frames.count, 4 + 16)
      XCTAssertEqual(frames[4], UInt8(cpu))
      XCTAssertEqual(frames[5], 0x10)
    }
    // A CPU that never answered is in the record as such, with no registers.
    XCTAssertEqual(try XCTUnwrap(machine.section(1, 2)).dropFirst(4), [0xff])

    let entries = machine.logEntries()
    XCTAssertEqual(entries.map(\.monotonicNanos), [100, 200, 300, 300])
    XCTAssertEqual(entries.map(\.category), [.boot, .boot, .panic, .panic])
    // The last entry is the whole cause; the one before it is the report a
    // reader of the log saw.
    let last = try XCTUnwrap(entries.last)
    XCTAssertEqual(last.level, .fault)
    let decoded = try XCTUnwrap(
      PanicCauseEncoding.decode(byteCount: Int(last.length)) { last.bytes[$0] })
    XCTAssertEqual(decoded.cause, cause)
    XCTAssertEqual(decoded.time, 300)

    let items = machine.traceItems()
    XCTAssertEqual(items.filter { $0.cpu == 0 }.map(\.record.monotonicNanos), [110])
    XCTAssertEqual(items.filter { $0.cpu == 2 }.map(\.record.monotonicNanos), [120, 130])
    XCTAssertTrue(items.filter { $0.cpu == 1 }.isEmpty)
  }

  /// A log that lost the report (its ring was full) still leaves a record
  /// whose log tail ends with the cause, and the possibly half-written
  /// oldest slot of a full ring is left out of both tails.
  func testFullRingsLoseTheirOldestSlotButNeverTheCause() throws {
    let machine = try Machine(cpuCount: 2)
    var time: UInt64 = 1
    while machine.logLine(time) == .stored { time += 1 }
    let logged = time - 1
    XCTAssertEqual(logged, machine.ring)
    XCTAssertNotEqual(
      reportPanicCause(cause, time: 9000, cpu: 1, to: machine.log.pointee), .stored)
    var at: UInt64 = 1
    while machine.switchThread(cpu: 1, at: at) == .stored { at += 1 }
    XCTAssertEqual(at - 1, machine.ring)
    XCTAssertEqual(machine.switchThread(cpu: 0, at: 5), .stored)
    machine.stop(0, .panicking)
    machine.stop(1, .nonMaskable)

    XCTAssertEqual(machine.write(cause, time: 9000), .ramOnly)
    let entries = machine.logEntries()
    XCTAssertEqual(entries.count, Int(machine.ring))
    XCTAssertEqual(entries.first?.monotonicNanos, 2)
    XCTAssertEqual(entries.dropLast().last?.monotonicNanos, logged)
    let last = try XCTUnwrap(entries.last)
    XCTAssertEqual(last.category, .panic)
    XCTAssertEqual(
      PanicCauseEncoding.decode(byteCount: Int(last.length)) { last.bytes[$0] }?.cause, cause)

    let items = machine.traceItems()
    let full = items.filter { $0.cpu == 1 }.map(\.record.monotonicNanos)
    XCTAssertEqual(full, Array(2...machine.ring))
    XCTAssertEqual(items.filter { $0.cpu == 0 }.map(\.record.monotonicNanos), [5])
  }

  /// A region too small for both tails keeps the cause and the newest of
  /// each, and a region too small for the CPUs leaves no record.
  func testSmallRegions() throws {
    let machine = try Machine(cpuCount: 2, regionBytes: 2048)
    for time in 1...40 as ClosedRange<UInt64> {
      XCTAssertEqual(machine.logLine(time), .stored)
      XCTAssertEqual(machine.switchThread(cpu: 0, at: time), .stored)
    }
    machine.stop(0, .panicking)
    machine.stop(1, .interrupt)
    XCTAssertEqual(machine.write(cause, time: 50), .ramOnly)
    let entries = machine.logEntries()
    XCTAssertFalse(entries.isEmpty)
    XCTAssertLessThan(entries.count, 41)
    XCTAssertEqual(entries.last?.category, .panic)
    let newest = machine.traceItems().filter { $0.cpu == 0 }.map(\.record.monotonicNanos)
    XCTAssertEqual(newest.last, 40)
    XCTAssertEqual(newest, Array((41 - UInt64(newest.count))...40))

    // Cutting the front of either tail does not make the evidence reader
    // lose the end-aligned CPU rows or the newest complete log entries.
    var readCPUs = 0
    var readItems: [PanicTraceTailItem] = []
    let summary = try XCTUnwrap(
      readPanicEvidence(
        UInt64(machine.region.count), byte: { machine.region[Int($0)] },
        cpu: { _ in readCPUs += 1 }, logEntry: { _ in },
        traceItem: { readItems.append($0) }))
    XCTAssertEqual(summary.cpuCount, 2)
    XCTAssertEqual(readCPUs, 2)
    XCTAssertEqual(readItems.last?.cpu, 0)
    XCTAssertEqual(readItems.last?.record.monotonicNanos, 40)

    let tiny = try Machine(cpuCount: 2, regionBytes: 48)
    tiny.stop(0, .panicking)
    tiny.stop(1, .interrupt)
    XCTAssertEqual(tiny.write(cause, time: 50), .unavailable)
    XCTAssertEqual(panicSize(48) { tiny.region[Int($0)] }, 0)
  }

  /// The mirror step decides whether the record also reached firmware.
  func testMirrorOutcome() throws {
    let machine = try Machine(cpuCount: 1)
    machine.stop(0, .panicking)
    XCTAssertEqual(machine.write(cause, time: 1, mirror: true), .ramAndFirmware)
  }

  /// Writing a record costs the same whatever the rings hold beyond what
  /// the region can take: it reads the tails, never the history.
  func testRecordCostDoesNotGrowWithRingSize() throws {
    func reads(ring: UInt64) throws -> Int {
      let machine = try Machine(cpuCount: 2, ring: ring, regionBytes: 8192)
      for time in 1..<ring { _ = machine.logLine(time); _ = machine.switchThread(cpu: 0, at: time) }
      machine.stop(0, .panicking)
      machine.stop(1, .interrupt)
      var puts = 0
      var bytes = machine.region
      let outcome = writePanicRecord(
        cause, time: ring, area: machine.area.pointee, log: machine.log.pointee,
        trace: machine.trace.pointee, capacity: UInt64(bytes.count),
        put: { bytes[Int($0)] = $1; puts += 1 }, persist: {}, mirrorCommitted: { _ in false })
      XCTAssertEqual(outcome, .ramOnly)
      return puts
    }
    XCTAssertEqual(try reads(ring: 256), try reads(ring: 4096))
  }

  /// The record of a 4096-CPU machine with full rings into a 4 MiB region.
  func testRecordBenchmarkAt4096CPUs() throws {
    let machine = try Machine(cpuCount: 4096, ring: 64, regionBytes: 4 << 20)
    for cpu in 0..<machine.cpuCount {
      machine.stop(cpu, cpu == 0 ? .panicking : .interrupt)
      for time in 1...64 as ClosedRange<UInt64> {
        _ = machine.switchThread(cpu: UInt64(cpu), at: time)
      }
    }
    for time in 1...64 as ClosedRange<UInt64> { _ = machine.logLine(time) }
    var bytes = machine.region
    // Timed by hand: a shared machine's variance fails `measure`.
    var best = Duration.seconds(3600)
    for _ in 0..<5 {
      let elapsed = ContinuousClock().measure {
        let outcome = writePanicRecord(
          cause, time: 100, area: machine.area.pointee, log: machine.log.pointee,
          trace: machine.trace.pointee, capacity: UInt64(bytes.count),
          put: { bytes[Int($0)] = $1 }, persist: {}, mirrorCommitted: { _ in false })
        XCTAssertEqual(outcome, .ramOnly)
      }
      best = min(best, elapsed)
    }
    let length = panicSize(UInt64(bytes.count)) { bytes[Int($0)] }
    XCTAssertGreaterThan(length, 0)
    print("panic record, 4096 CPUs: \(length) bytes in \(best)")
  }

  /// The evidence reader decodes one committed record in CPU order, then the
  /// complete log and trace tail entries in the tails' canonical oldest-to-
  /// newest order. Zero rows for CPUs with less trace history are not items.
  func testEvidenceReaderDecodesTheCanonicalRecord() throws {
    let machine = try Machine()
    XCTAssertEqual(machine.logLine(100), .stored)
    XCTAssertEqual(machine.logLine(200), .stored)
    XCTAssertEqual(machine.switchThread(cpu: 0, at: 110), .stored)
    XCTAssertEqual(machine.switchThread(cpu: 2, at: 120), .stored)
    XCTAssertEqual(machine.switchThread(cpu: 2, at: 130), .stored)
    XCTAssertEqual(reportPanicCause(cause, time: 300, cpu: 1, to: machine.log.pointee), .stored)
    machine.stop(1, .panicking)
    machine.stop(0, .interrupt)
    XCTAssertEqual(machine.area.pointee.seal(cpu: 2, online: true), .unresponsive)
    XCTAssertEqual(machine.write(cause, time: 300), .ramOnly)

    var cpus: [PanicRecordCPU] = []
    var entries: [KernelLogEntry] = []
    var items: [PanicTraceTailItem] = []
    let summary = try XCTUnwrap(
      readPanicEvidence(
        UInt64(machine.region.count), byte: { machine.region[Int($0)] },
        cpu: { cpus.append($0) }, logEntry: { entries.append($0) },
        traceItem: { items.append($0) }))

    let validationOnly = try XCTUnwrap(
      validatePanicEvidence(UInt64(machine.region.count)) { machine.region[Int($0)] })
    XCTAssertEqual(validationOnly.length, summary.length)
    XCTAssertEqual(summary.length, panicSize(UInt64(machine.region.count)) { machine.region[Int($0)] })
    XCTAssertEqual(summary.cpuCount, 3)
    XCTAssertEqual(summary.cause, panicRecordDiagnostic(cause.code))
    XCTAssertEqual(cpus.map(\.cpu), [0, 1, 2])
    XCTAssertEqual(
      cpus.map(\.status),
      [.captured(.interrupt), .captured(.panicking), .unresponsive])
    XCTAssertEqual(cpus.map(\.registerByteCount), [16, 16, 0])
    XCTAssertEqual(cpus.map(\.frameCount), [2, 2, 0])
    let readByte: (UInt64) -> UInt8 = { machine.region[Int($0)] }
    XCTAssertEqual(cpus[0].registerByte(0, recordByte: readByte), 0x10)
    XCTAssertEqual(cpus[1].registerByte(15, recordByte: readByte), 0x2f)
    XCTAssertEqual(cpus[2].registerByte(0, recordByte: readByte), 0)
    XCTAssertEqual(cpus[0].frame(0, recordByte: readByte), 0x1000)
    XCTAssertEqual(cpus[1].frame(1, recordByte: readByte), 0x2001)
    XCTAssertEqual(cpus[2].frame(0, recordByte: readByte), 0)

    XCTAssertEqual(entries.map(\.monotonicNanos), [100, 200, 300, 300])
    XCTAssertEqual(items.map(\.cpu), [2, 0, 2])
    XCTAssertEqual(items.map(\.record.monotonicNanos), [120, 110, 130])
  }

  /// A structurally canonical terminal log record whose encoded cause is not
  /// the fixed cause section's diagnostic is exact-looking but contradictory
  /// evidence. The trace validator accepts its shape; this package refuses it
  /// before delivery because only here are both encodings understood.
  func testEvidenceReaderRejectsATerminalCauseThatDoesNotMatchTheFixedCause() throws {
    let machine = try Machine(cpuCount: 1)
    machine.stop(0, .panicking)
    XCTAssertEqual(machine.write(cause, time: 300), .ramOnly)
    var bytes = machine.region
    let tails = try XCTUnwrap(panicRecordTails(UInt64(bytes.count)) { bytes[Int($0)] })
    let payload = Int(
      tails.logOffset + tails.logBytes - KernelLogWireLayout.recordBytes + 32)
    let wrong = PanicCause.kernelFault(cpu: 1, pc: 0x4444, address: 0x5555, syndrome: 6)
    PanicCauseEncoding.encode(wrong, time: 300) { bytes[payload + $0] = $1 }
    resealRecord(&bytes)

    XCTAssertNotNil(validatePanicRecordEvidence(UInt64(bytes.count)) { bytes[Int($0)] })
    var delivered = 0
    XCTAssertNil(
      readPanicEvidence(
        UInt64(bytes.count), byte: { bytes[Int($0)] },
        cpu: { _ in delivered += 1 }, logEntry: { _ in delivered += 1 },
        traceItem: { _ in delivered += 1 }))
    XCTAssertNil(validatePanicEvidence(UInt64(bytes.count)) { bytes[Int($0)] })
    XCTAssertEqual(delivered, 0)
  }

  /// A malformed complete record inside either tail is invalid evidence. The
  /// reader validates both tails before invoking any consumer callback, so a
  /// diagnostic collector never archives a partial interpretation as fact.
  func testEvidenceReaderRejectsMalformedTailEvidenceBeforeDelivery() throws {
    let machine = try Machine(cpuCount: 1)
    XCTAssertEqual(machine.logLine(100), .stored)
    machine.log.pointee.ringRegion[Int(KernelLogRingLayout.recordsOffset + 6)] = 1
    machine.stop(0, .panicking)
    XCTAssertEqual(machine.write(cause, time: 300), .ramOnly)

    var delivered = 0
    let summary = readPanicEvidence(
      UInt64(machine.region.count), byte: { machine.region[Int($0)] },
      cpu: { _ in delivered += 1 }, logEntry: { _ in delivered += 1 },
      traceItem: { _ in delivered += 1 })
    XCTAssertNil(summary)
    XCTAssertNil(validatePanicEvidence(UInt64(machine.region.count)) { machine.region[Int($0)] })
    XCTAssertEqual(delivered, 0)
  }

  /// Reading evidence costs bounded linear passes over the record being read.
  /// The per-CPU cost at the format's 4,096-CPU limit must not grow faster than
  /// the number of CPUs the record contains.
  func testEvidenceReaderCostIsLinearInRecordCPUs() throws {
    func syntheticRecord(cpuCount: UInt64) -> [UInt8] {
      var bytes = [UInt8](repeating: 0, count: 1 << 20)
      var writer = PanicWriter(capacity: UInt64(bytes.count))
      var ok = writer.begin(cpuCount: cpuCount, { bytes[Int($0)] = $1 }, {})
      ok = writer.section(
        PanicLayout.causeKind, PanicLayout.causeBytes,
        { TarwinDiagnostic.kernelAssertionFailed.codeByte($0) }, { bytes[Int($0)] = $1 }) && ok
      for cpu: UInt64 in 0..<cpuCount {
        ok = writer.section(
          1, 6,
          { index in
            if index < 4 { return UInt8(truncatingIfNeeded: cpu >> (index * 8)) }
            return index == 4 ? 1 : 0x52
          }, { bytes[Int($0)] = $1 }) && ok
        ok = writer.section(
          2, 4,
          { UInt8(truncatingIfNeeded: cpu >> ($0 * 8)) }, { bytes[Int($0)] = $1 }) && ok
      }
      var payload = [UInt8](repeating: 0, count: PanicCauseEncoding.byteCount)
      PanicCauseEncoding.encode(cause, time: 300) { payload[$0] = $1 }
      let terminal = KernelLogEntry(
        monotonicNanos: 300, category: .panic, level: .fault,
        length: UInt16(payload.count), truncated: false)
      var terminalRecord = [UInt8](repeating: 0, count: Int(KernelLogWireLayout.recordBytes))
      encodeKernelLogRecord(terminal) { terminalRecord[Int($0)] = $1 }
      for index in 0..<payload.count { terminalRecord[32 + index] = payload[index] }
      ok = writer.section(
        3, UInt64(terminalRecord.count), { terminalRecord[Int($0)] },
        { bytes[Int($0)] = $1 }) && ok
      ok = writer.section(4, 0, { _ in 0 }, { bytes[Int($0)] = $1 }) && ok
      ok = writer.commit({ bytes[Int($0)] = $1 }, {}) && ok
      XCTAssertTrue(ok)
      return bytes
    }
    func cost(cpuCount: UInt64) -> Double {
      let bytes = syntheticRecord(cpuCount: cpuCount)
      var best = Duration.seconds(3600)
      for _ in 0..<5 {
        var seen: UInt64 = 0
        let elapsed = ContinuousClock().measure {
          let summary = readPanicEvidence(
            UInt64(bytes.count), byte: { bytes[Int($0)] },
            cpu: { _ in seen += 1 }, logEntry: { _ in seen += 1 },
            traceItem: { _ in seen += 1 })
          XCTAssertNotNil(summary)
        }
        XCTAssertEqual(seen, cpuCount + 1)
        best = min(best, elapsed)
      }
      return Double(best.components.attoseconds) / 1_000_000_000 / Double(cpuCount)
    }
    let small = cost(cpuCount: 64)
    let large = cost(cpuCount: 4096)
    print("panic evidence read: 64 CPUs \(small) ns/CPU; 4,096 CPUs \(large) ns/CPU")
    XCTAssertLessThanOrEqual(large, small * 4 + 2_000)
  }
}
