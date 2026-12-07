import TarwinCallKernel
import TarwinObject
import XCTest

private struct CrashReportSnapshot: Equatable {
  var cause: CrashReportCause
  var threadKoid: UInt64
  var faultingAddress: UInt64
  var registers: [UInt64]
  var backtrace: [UInt64]
}

final class CrashReportWireTests: XCTestCase {
  private func roundTrip(
    cause: CrashReportCause, registers: [UInt64], backtrace: [UInt64]
  ) -> CrashReportSnapshot? {
    registers.withUnsafeBufferPointer { registerSlice in
      backtrace.withUnsafeBufferPointer { backtraceSlice in
        let message = ExceptionMessage(
          cause: .pageNotMapped, threadKoid: 0x71, processKoid: 0x72,
          faultingAddress: 0x73, registers: registerSlice, backtrace: backtraceSlice)!
        let count = crashReportWireByteCount(registers: registers.count, backtrace: backtrace.count)!
        let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 8)
        defer { storage.deallocate() }
        guard encodeCrashReport(message, cause: cause, into: storage) == count else { return nil }
        guard let decoded = decodeCrashReport(bytes: UnsafeRawBufferPointer(storage)) else { return nil }
        return CrashReportSnapshot(
          cause: decoded.cause, threadKoid: decoded.threadKoid,
          faultingAddress: decoded.faultingAddress,
          registers: (0..<decoded.registers.count).compactMap { decoded.registers.word(at: $0) },
          backtrace: (0..<decoded.backtrace.count).compactMap { decoded.backtrace.word(at: $0) })
      }
    }
  }

  func testReportRoundTripPreservesEveryPayloadPart() {
    let decoded = roundTrip(
      cause: .exception(.tirTrap(code: 33)), registers: [1, 2, 3, 4],
      backtrace: [0x1000, 0x2000])
    XCTAssertEqual(
      decoded,
      CrashReportSnapshot(
        cause: .exception(.tirTrap(code: 33)), threadKoid: 0x71, faultingAddress: 0x73,
        registers: [1, 2, 3, 4], backtrace: [0x1000, 0x2000]))
  }

  func testEveryExceptionCauseAndMemoryErrorHasOneReportSpelling() {
    let causes: [CrashReportCause] = [
      .exception(.pageNotMapped), .exception(.permission), .exception(.alignment),
      .exception(.undefinedInstruction), .exception(.breakpoint), .exception(.tirTrap(code: 7)),
      .exception(.forwardEdgeIntegrity), .exception(.returnAddressIntegrity),
      .exception(.stackProtector), .exception(.stackOverflowGuard), .exception(.tagCheck),
      .exception(.pointerAuthentication), .exception(.controlFlow), .exception(.shadowStack),
      .memoryError,
    ]
    for cause in causes {
      XCTAssertEqual(roundTrip(cause: cause, registers: [9], backtrace: [])?.cause, cause)
    }
  }


  func testMemoryErrorEncodingNamesTheRetiredPageAsFaultingAddress() {
    let registers: [UInt64] = [8, 9]
    let frames: [UInt64] = [0x3000]
    registers.withUnsafeBufferPointer { registerSlice in
      frames.withUnsafeBufferPointer { frameSlice in
        let evidence = MemoryErrorCrashEvidence(
          threadKoid: 21, processKoid: 22, retiredPage: 0x44_5000,
          registers: registerSlice, backtrace: frameSlice)!
        let count = crashReportWireByteCount(registers: 2, backtrace: 1)!
        let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 8)
        defer { storage.deallocate() }
        XCTAssertEqual(encodeMemoryErrorCrashReport(evidence, into: storage), count)
        let decoded = decodeCrashReport(bytes: UnsafeRawBufferPointer(storage))
        XCTAssertEqual(decoded?.cause, .memoryError)
        XCTAssertEqual(decoded?.threadKoid, 21)
        XCTAssertEqual(decoded?.faultingAddress, 0x44_5000)
        XCTAssertEqual(decoded?.registers.count, 2)
        XCTAssertEqual(decoded?.backtrace.count, 1)
      }
    }
  }

  func testRejectsMalformedAmbiguousOrTruncatedReports() {
    let registers: [UInt64] = [1]
    let frames: [UInt64] = [2]
    registers.withUnsafeBufferPointer { registerSlice in
      frames.withUnsafeBufferPointer { frameSlice in
        let message = ExceptionMessage(
          cause: .pageNotMapped, threadKoid: 1, processKoid: 2, faultingAddress: 3,
          registers: registerSlice, backtrace: frameSlice)!
        let count = crashReportWireByteCount(registers: 1, backtrace: 1)!
        let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: count + 1, alignment: 8)
        defer { storage.deallocate() }
        XCTAssertEqual(encodeCrashReport(message, into: storage), count)
        let bytes = UnsafeRawBufferPointer(rebasing: storage[..<count])
        XCTAssertNotNil(decodeCrashReport(bytes: bytes))

        let truncated = Array(bytes.dropLast())
        XCTAssertNil(truncated.withUnsafeBytes { decodeCrashReport(bytes: $0) })

        let spare = Array(bytes) + [0]
        XCTAssertNil(spare.withUnsafeBytes { decodeCrashReport(bytes: $0) })

        var transaction = Array(bytes)
        transaction[0] = 1
        XCTAssertNil(transaction.withUnsafeBytes { decodeCrashReport(bytes: $0) })

        var wrongOrdinal = Array(bytes)
        wrongOrdinal[8] ^= 1
        XCTAssertNil(wrongOrdinal.withUnsafeBytes { decodeCrashReport(bytes: $0) })

        var requestFlag = Array(bytes)
        requestFlag[16] = 0
        XCTAssertNil(requestFlag.withUnsafeBytes { decodeCrashReport(bytes: $0) })

        var padding = Array(bytes)
        padding[36] = 1
        XCTAssertNil(padding.withUnsafeBytes { decodeCrashReport(bytes: $0) })

        var impossibleReason = Array(bytes)
        // Cause page-not-mapped (1) may not carry TIR runtime code 12.
        impossibleReason[34] = 12
        XCTAssertNil(impossibleReason.withUnsafeBytes { decodeCrashReport(bytes: $0) })

        var oddRegisterBytes = Array(bytes)
        oddRegisterBytes[48] = 7
        XCTAssertNil(oddRegisterBytes.withUnsafeBytes { decodeCrashReport(bytes: $0) })

        var lyingBacktraceCount = Array(bytes)
        lyingBacktraceCount[64] = 2
        XCTAssertNil(lyingBacktraceCount.withUnsafeBytes { decodeCrashReport(bytes: $0) })
      }
    }
  }

  func testEncoderRefusesBadEvidenceAndTooSmallOutput() {
    let registers: [UInt64] = [1]
    registers.withUnsafeBufferPointer { registerSlice in
      let message = ExceptionMessage(
        cause: .pageNotMapped, threadKoid: 1, processKoid: 2, faultingAddress: 3,
        registers: registerSlice, backtrace: UnsafeBufferPointer(start: nil, count: 0))!
      let count = crashReportWireByteCount(registers: 1, backtrace: 0)!
      let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 8)
      defer { storage.deallocate() }
      XCTAssertNil(encodeCrashReport(message, cause: .exception(.tirTrap(code: 0)), into: storage))
      let short = UnsafeMutableRawBufferPointer(rebasing: storage[..<(count - 1)])
      XCTAssertNil(encodeCrashReport(message, into: short))
    }
    XCTAssertNil(crashReportWireByteCount(registers: Int.max / 8, backtrace: 1))
    XCTAssertNil(crashReportWireByteCount(registers: 0, backtrace: 1))
    XCTAssertNil(crashReportWireByteCount(registers: -1, backtrace: 1))
    XCTAssertNil(crashReportWireByteCount(registers: 1, backtrace: -1))
  }
}
