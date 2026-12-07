import TarwinCallKernel
import TarwinChannelCalls
import TarwinIPCChannels
import TarwinObject
import XCTest


extension OfferMachine: MemoryErrorMachine {
  func recordMemoryErrorCrash(
    _ evidence: borrowing MemoryErrorCrashEvidence,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) {}
}

final class CrashReportTransportTests: XCTestCase {
  func testMachineCompositionReceivesTheDefaultCrashReportTransport() throws {
    let fixture = ExceptionPairFixture()
    let machine = OfferMachine(fixture: fixture)
    let registerStorage: [UInt64] = [9]
    try registerStorage.withUnsafeBufferPointer { registers in
      let empty = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
      let message = try XCTUnwrap(fixture.makeMessage(registers: registers, backtrace: empty))
      XCTAssertTrue(machine.sendCrashReport(message, to: fixture.endA))
      XCTAssertNotNil(fixture.pair.peek(at: .a))
      XCTAssertNil(fixture.pair.peek(at: .b))
      XCTAssertEqual(fixture.receive(at: .a), .ok)
      XCTAssertTrue(machine.sendCrashReport(message, to: fixture.endB))
      XCTAssertNotNil(fixture.pair.peek(at: .b))
      XCTAssertFalse(machine.sendCrashReport(message, to: fixture.foreign))
    }
  }

  func testReportIsCanonicalWireEventOnTheRegisteredChannel() throws {
    let fixture = ExceptionPairFixture()
    let registerStorage: [UInt64] = [0x100, 0x200, 0x300, 0x400]
    let backtraceStorage: [UInt64] = [0x5000, 0x6000]
    try registerStorage.withUnsafeBufferPointer { registers in
      try backtraceStorage.withUnsafeBufferPointer { backtrace in
        let message = try XCTUnwrap(fixture.makeMessage(registers: registers, backtrace: backtrace))
        XCTAssertTrue(writeCrashReport(
          message, to: fixture.endA, pair: &fixture.pair, table: &fixture.table,
          scratch: fixture.scratch, notify: fixture.notify))

        let size = try XCTUnwrap(fixture.pair.peek(at: .a))
        XCTAssertEqual(size.handles, 0)
        XCTAssertEqual(size.bytes, try XCTUnwrap(crashReportWireByteCount(registers: 4, backtrace: 2)))
        XCTAssertEqual(fixture.receive(at: .a), .ok)
        let bytes = UnsafeRawBufferPointer(start: fixture.output.baseAddress, count: size.bytes)
        let decoded = try XCTUnwrap(decodeCrashReport(bytes: bytes))
        XCTAssertEqual(decoded.cause, .exception(.tagCheck))
        XCTAssertEqual(decoded.threadKoid, 33)
        XCTAssertEqual(decoded.faultingAddress, 0x5140)
        XCTAssertEqual(decoded.registers.count, 4)
        XCTAssertEqual(decoded.registers.word(at: 0), 0x100)
        XCTAssertEqual(decoded.registers.word(at: 3), 0x400)
        XCTAssertEqual(decoded.backtrace.count, 2)
        XCTAssertEqual(decoded.backtrace.word(at: 0), 0x5000)
        XCTAssertEqual(decoded.backtrace.word(at: 1), 0x6000)
      }
    }
    XCTAssertEqual(fixture.notified, [fixture.endA.pointee.koid, fixture.endA.pointee.koid])
  }


  func testMemoryErrorReportUsesTheProductionTransportAndNamesTheRetiredPage() throws {
    let fixture = ExceptionPairFixture()
    let machine = OfferMachine(fixture: fixture)
    let registerStorage: [UInt64] = [0x700, 0x701, 0x702]
    let backtraceStorage: [UInt64] = [0x9000]
    try registerStorage.withUnsafeBufferPointer { registers in
      try backtraceStorage.withUnsafeBufferPointer { backtrace in
        let evidence = try XCTUnwrap(MemoryErrorCrashEvidence(
          threadKoid: 44, processKoid: 45, retiredPage: 0x23_4000,
          registers: registers, backtrace: backtrace))
        XCTAssertTrue(machine.sendMemoryErrorReport(evidence, to: fixture.endA))
        let size = try XCTUnwrap(fixture.pair.peek(at: .a))
        XCTAssertEqual(size.handles, 0)
        XCTAssertEqual(fixture.receive(at: .a), .ok)
        let bytes = UnsafeRawBufferPointer(start: fixture.output.baseAddress, count: size.bytes)
        let decoded = try XCTUnwrap(decodeCrashReport(bytes: bytes))
        XCTAssertEqual(decoded.cause, .memoryError)
        XCTAssertEqual(decoded.threadKoid, 44)
        XCTAssertEqual(decoded.faultingAddress, 0x23_4000)
        XCTAssertEqual(decoded.registers.count, 3)
        XCTAssertEqual(decoded.registers.word(at: 2), 0x702)
        XCTAssertEqual(decoded.backtrace.count, 1)
        XCTAssertEqual(decoded.backtrace.word(at: 0), 0x9000)
      }
    }
  }

  func testMalformedForeignOrOversizedReportsConsumeNothing() throws {
    let fixture = ExceptionPairFixture()
    let registerStorage: [UInt64] = [1]
    try registerStorage.withUnsafeBufferPointer { registers in
      let empty = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
      let message = try XCTUnwrap(fixture.makeMessage(registers: registers, backtrace: empty))
      XCTAssertFalse(writeCrashReport(
        message, to: fixture.foreign, pair: &fixture.pair, table: &fixture.table,
        scratch: fixture.scratch, notify: fixture.notify))
      XCTAssertNil(fixture.pair.peek(at: .a))
      XCTAssertNil(fixture.pair.peek(at: .b))

      let tiny = UnsafeMutableRawBufferPointer.allocate(byteCount: 8, alignment: 8)
      defer { tiny.deallocate() }
      XCTAssertFalse(writeCrashReport(
        message, to: fixture.endA, pair: &fixture.pair, table: &fixture.table,
        scratch: tiny, notify: fixture.notify))
      XCTAssertNil(fixture.pair.peek(at: .a))
      XCTAssertNil(fixture.pair.peek(at: .b))
    }
  }

  func testBackpressureAndPeerCloseDoNotHoldTermination() throws {
    let fixture = ExceptionPairFixture(slots: 2, payloadBytesPerDirection: 1024)
    let registerStorage: [UInt64] = [1]
    try registerStorage.withUnsafeBufferPointer { registers in
      let empty = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
      let message = try XCTUnwrap(fixture.makeMessage(registers: registers, backtrace: empty))
      for _ in 0..<2 {
        XCTAssertTrue(writeCrashReport(
          message, to: fixture.endA, pair: &fixture.pair, table: &fixture.table,
          scratch: fixture.scratch, notify: fixture.notify))
      }
      XCTAssertFalse(writeCrashReport(
        message, to: fixture.endA, pair: &fixture.pair, table: &fixture.table,
        scratch: fixture.scratch, notify: fixture.notify))
      XCTAssertEqual(fixture.pair.peek(at: .a)?.bytes, try XCTUnwrap(crashReportWireByteCount(registers: 1, backtrace: 0)))
      XCTAssertEqual(fixture.receive(at: .a), .ok)
      XCTAssertEqual(fixture.receive(at: .a), .ok)
    }

    fixture.pair.close(.b, retire: { _ in XCTFail("fixture owns a reference") }, notify: { _ in })
    try registerStorage.withUnsafeBufferPointer { registers in
      let empty = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
      let message = try XCTUnwrap(fixture.makeMessage(registers: registers, backtrace: empty))
      XCTAssertFalse(writeCrashReport(
        message, to: fixture.endA, pair: &fixture.pair, table: &fixture.table,
        scratch: fixture.scratch, notify: fixture.notify))
    }
  }
}

/// Population scaling for the production crash-report write. The measured
/// round trip always drains one FIFO message, so occupancy is constant: what
/// changes is only the amount of unrelated history already in the bounded
/// queue.
final class CrashReportTransportBenchmarks: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func measure(population: Int) throws -> Double {
    let fixture = ExceptionPairFixture(slots: 2048, payloadBytesPerDirection: 256 * 1024)
    let filler = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
    defer { filler.deallocate() }
    let emptyNames = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
    for _ in 0..<population {
      let written = fixture.pair.send(
        from: .b, UnsafeRawBufferPointer(filler), names: emptyNames, table: &fixture.table,
        invalidate: { _ in }, retire: { _ in }, notify: { _ in })
      guard written == .ok else {
        XCTFail("population fill hit backpressure")
        return .infinity
      }
    }

    let registerStorage: [UInt64] = [1, 2, 3, 4]
    let backtraceStorage: [UInt64] = [5, 6]
    return try registerStorage.withUnsafeBufferPointer { registers in
      try backtraceStorage.withUnsafeBufferPointer { backtrace in
        let message = try XCTUnwrap(fixture.makeMessage(registers: registers, backtrace: backtrace))
        let batches = 16
        let rounds = 400
        var best = UInt64.max
        for _ in 0..<batches {
          let start = Self.nanoseconds()
          for _ in 0..<rounds {
            guard writeCrashReport(
              message, to: fixture.endA, pair: &fixture.pair, table: &fixture.table,
              scratch: fixture.scratch, notify: fixture.notify)
            else {
              XCTFail("measured report hit backpressure")
              return .infinity
            }
            guard fixture.receive(at: .a) == .ok else {
              XCTFail("measured drain failed")
              return .infinity
            }
          }
          best = min(best, Self.nanoseconds() - start)
        }
        return Double(best) / Double(rounds)
      }
    }
  }

  func testReportCostDoesNotGrowWithUnreadChannelHistory() throws {
    let small = try measure(population: 1)
    let large = try measure(population: 1000)
    print("crash report round trip: \(small) ns at 1 queued, \(large) ns at 1000")
    XCTAssertLessThan(large, small * 4)
  }
}
