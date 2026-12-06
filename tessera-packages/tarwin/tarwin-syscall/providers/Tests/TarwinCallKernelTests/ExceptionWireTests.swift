import TarwinCallKernel
import TarwinObject
import XCTest

private struct ExceptionWireSnapshot: Equatable {
  var cause: ExceptionCause
  var exchange: UInt64
  var lane: ExceptionDestination
  var threadKoid: UInt64
  var processKoid: UInt64
  var faultingAddress: UInt64
  var registers: [UInt64]
  var backtrace: [UInt64]
}

final class ExceptionWireTests: XCTestCase {
  private func roundTrip(
    cause: ExceptionCause, lane: ExceptionDestination,
    registers: [UInt64], backtrace: [UInt64]
  ) -> ExceptionWireSnapshot? {
    registers.withUnsafeBufferPointer { registerSlice in
      backtrace.withUnsafeBufferPointer { backtraceSlice in
        let message = ExceptionMessage(
          cause: cause, threadKoid: 0x71, processKoid: 0x72,
          faultingAddress: 0x73, registers: registerSlice, backtrace: backtraceSlice)!
        let count = exceptionWireByteCount(registers: registers.count, backtrace: backtrace.count)!
        let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 8)
        defer { storage.deallocate() }
        guard encodeExceptionMessage(
          message, exchange: 0x5150, lane: lane, into: storage) == count
        else { return nil }
        guard let decoded = decodeExceptionMessage(bytes: UnsafeRawBufferPointer(storage)) else { return nil }
        return ExceptionWireSnapshot(
          cause: decoded.cause, exchange: decoded.exchange, lane: decoded.lane,
          threadKoid: decoded.threadKoid, processKoid: decoded.processKoid,
          faultingAddress: decoded.faultingAddress,
          registers: (0..<decoded.registers.count).compactMap { decoded.registers.word(at: $0) },
          backtrace: (0..<decoded.backtrace.count).compactMap { decoded.backtrace.word(at: $0) })
      }
    }
  }

  func testEventRoundTripPreservesEveryPayloadPart() {
    let decoded = roundTrip(
      cause: .tirTrap(code: 33), lane: .job(jobKoid: 0x81),
      registers: [1, 2, 3, 4], backtrace: [0x1000, 0x2000])
    XCTAssertNotNil(decoded)
    XCTAssertEqual(decoded?.cause, .tirTrap(code: 33))
    XCTAssertEqual(decoded?.lane, .job(jobKoid: 0x81))
    XCTAssertEqual(decoded?.exchange, 0x5150)
    XCTAssertEqual(decoded?.threadKoid, 0x71)
    XCTAssertEqual(decoded?.processKoid, 0x72)
    XCTAssertEqual(decoded?.faultingAddress, 0x73)
    XCTAssertEqual(decoded?.registers, [1, 2, 3, 4])
    XCTAssertEqual(decoded?.backtrace, [0x1000, 0x2000])
  }

  func testEveryCauseAndLaneHasExactlyOneWireSpelling() {
    let causes: [ExceptionCause] = [
      .pageNotMapped, .permission, .alignment, .undefinedInstruction, .breakpoint,
      .tirTrap(code: 7), .forwardEdgeIntegrity, .returnAddressIntegrity, .stackProtector,
      .stackOverflowGuard, .tagCheck, .pointerAuthentication, .controlFlow, .shadowStack,
    ]
    let lanes: [ExceptionDestination] = [
      .thread(threadKoid: 0x11), .process(processKoid: 0x22), .job(jobKoid: 0x33),
      .systemCrashHandler,
    ]
    for cause in causes {
      for lane in lanes {
        XCTAssertEqual(roundTrip(cause: cause, lane: lane, registers: [9], backtrace: [])?.cause, cause)
        XCTAssertEqual(roundTrip(cause: cause, lane: lane, registers: [9], backtrace: [])?.lane, lane)
      }
    }
  }

  func testRejectsMalformedAmbiguousOrTruncatedEvents() {
    let registers: [UInt64] = [1]
    let frames: [UInt64] = [2]
    registers.withUnsafeBufferPointer { registerSlice in
      frames.withUnsafeBufferPointer { frameSlice in
        let message = ExceptionMessage(
          cause: .pageNotMapped, threadKoid: 1, processKoid: 2, faultingAddress: 3,
          registers: registerSlice, backtrace: frameSlice)!
        let count = exceptionWireByteCount(registers: 1, backtrace: 1)!
        let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: count + 1, alignment: 8)
        defer { storage.deallocate() }
        XCTAssertEqual(
          encodeExceptionMessage(
            message, exchange: 9, lane: .process(processKoid: 4), into: storage), count)
        let bytes = UnsafeRawBufferPointer(rebasing: storage[..<count])
        XCTAssertNotNil(decodeExceptionMessage(bytes: bytes))

        let truncated = Array(bytes.dropLast())
        XCTAssertNil(truncated.withUnsafeBytes { decodeExceptionMessage(bytes: $0) })

        let spare = Array(bytes) + [0]
        XCTAssertNil(spare.withUnsafeBytes { decodeExceptionMessage(bytes: $0) })

        var wrongOrdinal = Array(bytes)
        wrongOrdinal[8] ^= 1
        XCTAssertNil(wrongOrdinal.withUnsafeBytes { decodeExceptionMessage(bytes: $0) })

        var requestFlag = Array(bytes)
        requestFlag[16] = 0
        XCTAssertNil(requestFlag.withUnsafeBytes { decodeExceptionMessage(bytes: $0) })

        var reserved = Array(bytes)
        reserved[36] = 1
        XCTAssertNil(reserved.withUnsafeBytes { decodeExceptionMessage(bytes: $0) })

        var lyingCount = Array(bytes)
        lyingCount[72] = 2
        XCTAssertNil(lyingCount.withUnsafeBytes { decodeExceptionMessage(bytes: $0) })
      }
    }
  }

  func testEncoderRefusesBadEvidenceAndTooSmallOutput() {
    let registers: [UInt64] = [1]
    registers.withUnsafeBufferPointer { registerSlice in
      let message = ExceptionMessage(
        cause: .pageNotMapped, threadKoid: 1, processKoid: 2, faultingAddress: 3,
        registers: registerSlice, backtrace: UnsafeBufferPointer(start: nil, count: 0))!
      let count = exceptionWireByteCount(registers: 1, backtrace: 0)!
      let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 8)
      defer { storage.deallocate() }
      XCTAssertNil(encodeExceptionMessage(
        message, exchange: 0, lane: .systemCrashHandler, into: storage))
      XCTAssertNil(encodeExceptionMessage(
        message, exchange: 1, lane: .thread(threadKoid: 0), into: storage))
      let short = UnsafeMutableRawBufferPointer(rebasing: storage[..<(count - 1)])
      XCTAssertNil(encodeExceptionMessage(
        message, exchange: 1, lane: .systemCrashHandler, into: short))
    }
    XCTAssertNil(exceptionWireByteCount(registers: Int.max / 8, backtrace: 1))
  }
}
