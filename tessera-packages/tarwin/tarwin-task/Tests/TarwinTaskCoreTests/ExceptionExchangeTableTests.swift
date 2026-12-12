import TarwinTaskCore
import XCTest

final class ExceptionExchangeTableTests: XCTestCase {
  private func withTable<T>(
    capacity: Int,
    threadBuckets: Int = 8,
    handlerBuckets: Int = 8,
    firstSerial: UInt64 = 1,
    _ body: (inout ExceptionExchangeTable) throws -> T
  ) rethrows -> T {
    var exchangeStorage = [ExceptionExchangeSlot](
      repeating: ExceptionExchangeSlot(), count: capacity)
    var threadIndex = [Int](repeating: -1, count: threadBuckets)
    var handlerIndex = [Int](repeating: -1, count: handlerBuckets)
    return try exchangeStorage.withUnsafeMutableBufferPointer { exchanges in
      try threadIndex.withUnsafeMutableBufferPointer { threadBuckets in
        try handlerIndex.withUnsafeMutableBufferPointer { handlerBuckets in
          guard var table = ExceptionExchangeTable(
            exchangeStorage: exchanges,
            threadIndex: threadBuckets,
            handlerIndex: handlerBuckets,
            firstSerial: firstSerial)
          else {
            fatalError("valid exception-exchange table construction refused")
          }
          return try body(&table)
        }
      }
    }
  }

  @discardableResult
  private func open(
    _ table: inout ExceptionExchangeTable,
    thread: UInt64,
    handler: UInt64
  ) -> (token: ExceptionExchangeToken, serial: UInt64) {
    guard case .opened(let token, let serial) = table.open(thread: thread, handler: handler) else {
      fatalError("exchange opening failed")
    }
    return (token, serial)
  }

  func testConstructionRejectsZeroFirstSerialAndEmptyIndexes() {
    var exchanges = [ExceptionExchangeSlot](repeating: ExceptionExchangeSlot(), count: 1)
    var one = [Int](repeating: -1, count: 1)
    var empty = [Int]()
    exchanges.withUnsafeMutableBufferPointer { exchangeBuffer in
      one.withUnsafeMutableBufferPointer { oneBuffer in
        empty.withUnsafeMutableBufferPointer { emptyBuffer in
          var refused = false
          if case .none = ExceptionExchangeTable(
            exchangeStorage: exchangeBuffer,
            threadIndex: oneBuffer,
            handlerIndex: oneBuffer,
            firstSerial: 0)
          { refused = true }
          XCTAssertTrue(refused)
          refused = false
          if case .none = ExceptionExchangeTable(
            exchangeStorage: exchangeBuffer,
            threadIndex: emptyBuffer,
            handlerIndex: oneBuffer)
          { refused = true }
          XCTAssertTrue(refused)
          refused = false
          if case .none = ExceptionExchangeTable(
            exchangeStorage: exchangeBuffer,
            threadIndex: oneBuffer,
            handlerIndex: emptyBuffer)
          { refused = true }
          XCTAssertTrue(refused)
        }
      }
    }
  }

  func testResponseScalarVocabularyIsExact() {
    XCTAssertEqual(ExceptionExchangeResponse(scalar: 0), .unhandled)
    XCTAssertEqual(ExceptionExchangeResponse(scalar: 1), .resumeThread)
    XCTAssertEqual(ExceptionExchangeResponse(scalar: 2), .terminateThread)
    XCTAssertNil(ExceptionExchangeResponse(scalar: 3))
    XCTAssertNil(ExceptionExchangeResponse(scalar: UInt64.max))
    XCTAssertEqual(ExceptionExchangeResponse.unhandled.scalar, 0)
    XCTAssertEqual(ExceptionExchangeResponse.resumeThread.scalar, 1)
    XCTAssertEqual(ExceptionExchangeResponse.terminateThread.scalar, 2)
    XCTAssertEqual(ExceptionExchangeEndState.pending.exceptionHandlerResult, .unavailable)
    XCTAssertEqual(ExceptionExchangeEndState.unhandled.exceptionHandlerResult, .unavailable)
    XCTAssertEqual(ExceptionExchangeEndState.resumeThread.exceptionHandlerResult, .resumeThread)
    XCTAssertEqual(ExceptionExchangeEndState.terminateThread.exceptionHandlerResult, .terminateThread)
    XCTAssertEqual(ExceptionExchangeEndState.stopping.exceptionHandlerResult, .waitStopped)
  }

  func testOpenIssuesNonzeroSerialsAndCloseRecyclesCapacity() {
    withTable(capacity: 2, firstSerial: 41) { table in
      let first = open(&table, thread: 100, handler: 900)
      let second = open(&table, thread: 101, handler: 901)
      XCTAssertEqual(first.serial, 41)
      XCTAssertEqual(second.serial, 42)
      XCTAssertNotEqual(first.token, second.token)
      XCTAssertEqual(table.occupiedCount, 2)
      XCTAssertEqual(table.close(first.token), .closed(.pending))
      XCTAssertEqual(table.occupiedCount, 1)
      let third = open(&table, thread: 100, handler: 900)
      XCTAssertEqual(third.serial, 43)
      XCTAssertNotEqual(third.token, first.token)
      XCTAssertEqual(table.close(second.token), .closed(.pending))
      XCTAssertEqual(table.close(third.token), .closed(.pending))
      XCTAssertEqual(table.occupiedCount, 0)
    }
  }

  func testInvalidIdentityDuplicateAndCapacityDoNotConsumeSerials() {
    withTable(capacity: 1, firstSerial: 7) { table in
      XCTAssertEqual(table.open(thread: 0, handler: 10), .refused(.invalidIdentity))
      XCTAssertEqual(table.open(thread: 10, handler: 0), .refused(.invalidIdentity))
      let first = open(&table, thread: 10, handler: 20)
      XCTAssertEqual(first.serial, 7)
      XCTAssertEqual(table.open(thread: 10, handler: 21), .refused(.duplicateThread))
      XCTAssertEqual(table.open(thread: 11, handler: 21), .refused(.capacityExhausted))
      XCTAssertEqual(table.close(first.token), .closed(.pending))
      let second = open(&table, thread: 11, handler: 21)
      XCTAssertEqual(second.serial, 8)
      XCTAssertEqual(table.close(second.token), .closed(.pending))
    }
  }

  func testSerialExhaustionIsTerminalAndDoesNotOccupyStorage() {
    withTable(capacity: 2, firstSerial: UInt64.max - 1) { table in
      let first = open(&table, thread: 1, handler: 50)
      XCTAssertEqual(first.serial, UInt64.max - 1)
      XCTAssertFalse(table.serialExhausted)
      XCTAssertEqual(table.close(first.token), .closed(.pending))
      let final = open(&table, thread: 2, handler: 50)
      XCTAssertEqual(final.serial, UInt64.max)
      XCTAssertTrue(table.serialExhausted)
      XCTAssertEqual(table.close(final.token), .closed(.pending))
      XCTAssertEqual(table.open(thread: 3, handler: 50), .refused(.serialExhausted))
      XCTAssertEqual(table.occupiedCount, 0)
      XCTAssertEqual(table.open(thread: 3, handler: 50), .refused(.serialExhausted))
    }
  }

  func testAnswerRequiresTheExactPendingTripleAndIsOnceOnly() {
    withTable(capacity: 2, firstSerial: 100) { table in
      let exchange = open(&table, thread: 44, handler: 77)
      XCTAssertEqual(
        table.answer(
          thread: 45, exchange: exchange.serial, handler: 77,
          response: .resumeThread),
        .notFound)
      XCTAssertEqual(
        table.answer(
          thread: 44, exchange: exchange.serial + 1, handler: 77,
          response: .resumeThread),
        .notFound)
      XCTAssertEqual(
        table.answer(
          thread: 44, exchange: exchange.serial, handler: 78,
          response: .resumeThread),
        .notFound)
      XCTAssertEqual(table.endState(of: exchange.token), .pending)
      XCTAssertEqual(
        table.answer(
          thread: 44, exchange: exchange.serial, handler: 77,
          response: .resumeThread),
        .settled)
      XCTAssertEqual(table.endState(of: exchange.token), .resumeThread)
      XCTAssertEqual(
        table.answer(
          thread: 44, exchange: exchange.serial, handler: 77,
          response: .terminateThread),
        .notFound)
      XCTAssertEqual(table.endState(of: exchange.token), .resumeThread)
      XCTAssertEqual(table.close(exchange.token), .closed(.resumeThread))
      XCTAssertEqual(
        table.answer(
          thread: 44, exchange: exchange.serial, handler: 77,
          response: .resumeThread),
        .notFound)
    }
  }

  func testUnhandledAndTerminateAnswersPreserveDistinctEndStates() {
    withTable(capacity: 2) { table in
      let unhandled = open(&table, thread: 10, handler: 70)
      let terminate = open(&table, thread: 11, handler: 71)
      XCTAssertEqual(
        table.answer(
          thread: 10, exchange: unhandled.serial, handler: 70,
          response: .unhandled),
        .settled)
      XCTAssertEqual(
        table.answer(
          thread: 11, exchange: terminate.serial, handler: 71,
          response: .terminateThread),
        .settled)
      XCTAssertEqual(table.endState(of: unhandled.token), .unhandled)
      XCTAssertEqual(table.endState(of: terminate.token), .terminateThread)
      XCTAssertEqual(table.close(unhandled.token), .closed(.unhandled))
      XCTAssertEqual(table.close(terminate.token), .closed(.terminateThread))
    }
  }

  func testHandlerClosureSettlesOnlyPendingExchangesForThatHandler() {
    withTable(capacity: 5, threadBuckets: 1, handlerBuckets: 1) { table in
      let first = open(&table, thread: 1, handler: 90)
      let second = open(&table, thread: 2, handler: 90)
      let other = open(&table, thread: 3, handler: 91)
      XCTAssertEqual(
        table.answer(
          thread: 1, exchange: first.serial, handler: 90,
          response: .resumeThread),
        .settled)
      XCTAssertEqual(table.handlerClosed(90), 1)
      XCTAssertEqual(table.endState(of: first.token), .resumeThread)
      XCTAssertEqual(table.endState(of: second.token), .unhandled)
      XCTAssertEqual(table.endState(of: other.token), .pending)
      XCTAssertEqual(table.handlerClosed(90), 0)
      XCTAssertEqual(table.handlerClosed(0), 0)
      XCTAssertEqual(table.close(first.token), .closed(.resumeThread))
      XCTAssertEqual(table.close(second.token), .closed(.unhandled))
      XCTAssertEqual(table.close(other.token), .closed(.pending))
    }
  }

  func testInterruptedExchangeCannotBeAnsweredAndClosesAsStopping() {
    withTable(capacity: 1) { table in
      let exchange = open(&table, thread: 8, handler: 80)
      XCTAssertEqual(table.interrupt(exchange.token), .stopping)
      XCTAssertEqual(table.endState(of: exchange.token), .stopping)
      XCTAssertEqual(
        table.answer(
          thread: 8, exchange: exchange.serial, handler: 80,
          response: .resumeThread),
        .notFound)
      XCTAssertEqual(table.interrupt(exchange.token), .notPending)
      XCTAssertEqual(table.close(exchange.token), .closed(.stopping))
      XCTAssertEqual(table.interrupt(exchange.token), .invalidToken)
      XCTAssertNil(table.endState(of: exchange.token))
    }
  }

  func testCollisionChainRemovalKeepsIndependentExchangesAnswerable() {
    withTable(capacity: 4, threadBuckets: 1, handlerBuckets: 1) { table in
      let first = open(&table, thread: 21, handler: 61)
      let middle = open(&table, thread: 22, handler: 61)
      let last = open(&table, thread: 23, handler: 62)
      XCTAssertEqual(table.close(middle.token), .closed(.pending))
      XCTAssertEqual(
        table.answer(
          thread: 21, exchange: first.serial, handler: 61,
          response: .resumeThread),
        .settled)
      XCTAssertEqual(
        table.answer(
          thread: 23, exchange: last.serial, handler: 62,
          response: .terminateThread),
        .settled)
      XCTAssertEqual(table.close(first.token), .closed(.resumeThread))
      XCTAssertEqual(table.close(last.token), .closed(.terminateThread))
      XCTAssertEqual(table.occupiedCount, 0)
    }
  }

  func testClosedTokenCannotNameTheNextGenerationOfTheSameSlot() {
    withTable(capacity: 1, threadBuckets: 1, handlerBuckets: 1) { table in
      let first = open(&table, thread: 31, handler: 71)
      XCTAssertEqual(table.close(first.token), .closed(.pending))
      XCTAssertEqual(table.close(first.token), .invalidToken)
      let second = open(&table, thread: 31, handler: 71)
      XCTAssertNotEqual(first.token, second.token)
      XCTAssertEqual(table.close(first.token), .invalidToken)
      XCTAssertEqual(
        table.answer(
          thread: 31, exchange: first.serial, handler: 71,
          response: .resumeThread),
        .notFound)
      XCTAssertEqual(
        table.answer(
          thread: 31, exchange: second.serial, handler: 71,
          response: .resumeThread),
        .settled)
      XCTAssertEqual(table.close(second.token), .closed(.resumeThread))
    }
  }

  func testPopulationScaleAnswerAndHandlerClosureRemainExact() {
    withTable(capacity: 1_024, threadBuckets: 64, handlerBuckets: 64, firstSerial: 1_000) { table in
      var tokens: [ExceptionExchangeToken] = []
      var serials: [UInt64] = []
      for index in 0..<1_024 {
        let opened = open(
          &table,
          thread: UInt64(10_000 + index),
          handler: UInt64(20_000 + index % 16))
        tokens.append(opened.token)
        serials.append(opened.serial)
      }
      XCTAssertEqual(table.occupiedCount, 1_024)
      for index in stride(from: 0, to: 1_024, by: 2) {
        XCTAssertEqual(
          table.answer(
            thread: UInt64(10_000 + index), exchange: serials[index],
            handler: UInt64(20_000 + index % 16), response: .resumeThread),
          .settled)
      }
      var released = 0
      for handler in 0..<16 {
        released += table.handlerClosed(UInt64(20_000 + handler))
      }
      XCTAssertEqual(released, 512)
      for index in 0..<1_024 {
        let expected: ExceptionExchangeEndState = index.isMultiple(of: 2) ? .resumeThread : .unhandled
        XCTAssertEqual(table.endState(of: tokens[index]), expected)
        XCTAssertEqual(table.close(tokens[index]), .closed(expected))
      }
      XCTAssertEqual(table.occupiedCount, 0)
    }
  }
}

private func withExchangePublicationMessage<T>(
  isa: TaskISA = .aarch64,
  kind: SynchronousFaultKind = .tagCheck,
  backtrace: [UInt64] = [0x100, 0x200],
  _ body: (ExceptionMessage) throws -> T
) rethrows -> T? {
  var registers = [UInt64](
    repeating: 0,
    count: ExceptionRegisterSnapshotShape.wordCount(for: isa))
  for index in registers.indices { registers[index] = UInt64(0x5000 + index) }
  return try registers.withUnsafeBufferPointer { registerBuffer -> T? in
    try backtrace.withUnsafeBufferPointer { backtraceBuffer -> T? in
      guard let message = ExceptionMessage(
        kind: kind,
        faultingAddress: 0xdead_beef,
        registers: registerBuffer,
        backtrace: backtraceBuffer)
      else { return nil }
      return try body(message)
    }
  }
}

extension ExceptionExchangeTableTests {
  func testExchangeOfferPublicationWritesTheIssuedSerialAndKeepsTheExchangeOpen() {
    withTable(capacity: 1, firstSerial: 55) { table in
      let outcome = withExchangePublicationMessage { message in
        var bytes = [UInt8](repeating: 0, count: 512)
        let publication = bytes.withUnsafeMutableBytes { output in
          ExceptionExchangeOfferPublication.openAndWriteProjectingDiagnostic(
            table: &table,
            thread: 0x1111,
            handler: 0x2222,
            lane: .process(processKoid: 0x3333),
            message: message,
            isa: .aarch64,
            threadKoid: 0x1111,
            processKoid: 0x3333,
            into: output)
        }
        return (publication, bytes)
      }
      guard let outcome else {
        XCTFail("message construction failed")
        return
      }
      guard case .published(let token, let serial, let byteCount) = outcome.0 else {
        XCTFail("exchange offer publication refused: \(outcome.0)")
        return
      }
      XCTAssertEqual(serial, 55)
      XCTAssertEqual(byteCount, 88 + 34 * 8 + 2 * 8)
      XCTAssertEqual(table.occupiedCount, 1)
      let parsed = outcome.1[0..<byteCount].withUnsafeBytes { ExceptionOfferWire.parse($0) }
      guard case .valid(let offer) = parsed else {
        XCTFail("published offer did not parse: \(parsed)")
        return
      }
      XCTAssertEqual(offer.exchange, serial)
      XCTAssertEqual(offer.threadKoid, 0x1111)
      XCTAssertEqual(offer.processKoid, 0x3333)
      XCTAssertEqual(
        table.answer(
          thread: 0x1111, exchange: serial, handler: 0x2222,
          response: .resumeThread),
        .settled)
      XCTAssertEqual(table.close(token), .closed(.resumeThread))
      XCTAssertEqual(table.occupiedCount, 0)
    }
  }

  func testExchangeOfferPublicationUsesCollectorVectorEvidence() {
    withTable(capacity: 1, firstSerial: 90) { table in
      let outcome = withExchangePublicationMessage { message -> (ExceptionExchangeOfferPublicationOutcome, [UInt8])? in
        guard let vector = message.copyPublicCrashRegisters(isa: .aarch64) else { return nil }
        var bytes = [UInt8](repeating: 0, count: 512)
        let publication = bytes.withUnsafeMutableBytes { output in
          ExceptionExchangeOfferPublication.openAndWrite(
            table: &table,
            thread: 0x1111,
            handler: 0x2222,
            lane: .thread(threadKoid: 0x1111),
            message: message,
            registers: vector,
            isa: .aarch64,
            threadKoid: 0x1111,
            processKoid: 0x3333,
            into: output)
        }
        return (publication, bytes)
      }
      guard let outcome, let published = outcome else {
        XCTFail("message or vector construction failed")
        return
      }
      guard case .published(let token, let serial, let byteCount) = published.0 else {
        XCTFail("collector-vector publication refused: \(published.0)")
        return
      }
      XCTAssertEqual(serial, 90)
      let parsed = published.1[0..<byteCount].withUnsafeBytes { ExceptionOfferWire.parse($0) }
      guard case .valid(let offer) = parsed else {
        XCTFail("collector-vector offer did not parse")
        return
      }
      XCTAssertEqual(offer.lane, .thread(threadKoid: 0x1111))
      XCTAssertEqual(table.close(token), .closed(.pending))
    }
  }

  func testShortExchangeOfferOutputClosesPublicationWithoutReusingTheSerial() {
    withTable(capacity: 1, firstSerial: 90) { table in
      let outcome = withExchangePublicationMessage { message in
        var bytes = [UInt8](repeating: 0xA5, count: 16)
        let publication = bytes.withUnsafeMutableBytes { output in
          ExceptionExchangeOfferPublication.openAndWriteProjectingDiagnostic(
            table: &table,
            thread: 0x1111,
            handler: 0x2222,
            lane: .process(processKoid: 0x3333),
            message: message,
            isa: .aarch64,
            threadKoid: 0x1111,
            processKoid: 0x3333,
            into: output)
        }
        return (publication, bytes)
      }
      guard let outcome else {
        XCTFail("message construction failed")
        return
      }
      guard case .wireRefused(.outputTooSmall) = outcome.0 else {
        XCTFail("short output was not the publication refusal: \(outcome.0)")
        return
      }
      XCTAssertTrue(outcome.1.allSatisfy { $0 == 0xA5 })
      XCTAssertEqual(table.occupiedCount, 0)
      let reopened = open(&table, thread: 0x1111, handler: 0x2222)
      XCTAssertEqual(reopened.serial, 91)
      XCTAssertEqual(table.close(reopened.token), .closed(.pending))
    }
  }

  func testUnprojectableDiagnosticEvidenceClosesTheOpenedExchange() {
    withTable(capacity: 1) { table in
      let outcome = withExchangePublicationMessage(isa: .x64) { message in
        var bytes = [UInt8](repeating: 0xA5, count: 512)
        let publication = bytes.withUnsafeMutableBytes { output in
          ExceptionExchangeOfferPublication.openAndWriteProjectingDiagnostic(
            table: &table,
            thread: 0x1111,
            handler: 0x2222,
            lane: .process(processKoid: 0x3333),
            message: message,
            isa: .x64,
            threadKoid: 0x1111,
            processKoid: 0x3333,
            into: output)
        }
        return (publication, bytes)
      }
      guard let outcome else {
        XCTFail("message construction failed")
        return
      }
      XCTAssertEqual(outcome.0, .diagnosticNotProjectable)
      XCTAssertTrue(outcome.1.allSatisfy { $0 == 0xA5 })
      XCTAssertEqual(table.occupiedCount, 0)
    }
  }

  func testExchangeOfferPublicationReportsOpenFailureWithoutTouchingOutput() {
    withTable(capacity: 1) { table in
      let existing = open(&table, thread: 0x1111, handler: 0x2222)
      let outcome = withExchangePublicationMessage { message in
        var bytes = [UInt8](repeating: 0xA5, count: 512)
        let publication = bytes.withUnsafeMutableBytes { output in
          ExceptionExchangeOfferPublication.openAndWriteProjectingDiagnostic(
            table: &table,
            thread: 0x1111,
            handler: 0x2222,
            lane: .process(processKoid: 0x3333),
            message: message,
            isa: .aarch64,
            threadKoid: 0x1111,
            processKoid: 0x3333,
            into: output)
        }
        return (publication, bytes)
      }
      guard let outcome else {
        XCTFail("message construction failed")
        return
      }
      XCTAssertEqual(outcome.0, .duplicateThread)
      XCTAssertTrue(outcome.1.allSatisfy { $0 == 0xA5 })
      XCTAssertEqual(table.close(existing.token), .closed(.pending))
    }
  }
}
