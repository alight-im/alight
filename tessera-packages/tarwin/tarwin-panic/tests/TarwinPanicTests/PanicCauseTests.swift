import XCTest

@testable import TarwinPanic

final class PanicCauseTests: XCTestCase {
  private var samples: [PanicCause] {
    [
      .kernelFault(cpu: 3, pc: 0xffff_8000_0001_0000, address: 0x10, syndrome: 0x9600_0045),
      .kernelTrap(cpu: 0, pc: 0x4000, siteCode: 3),
      .assertion(cpu: 9, pc: 0x5000, site: 77),
      .tagCheck(cpu: 1, pc: 0x6000, address: 0xf0_0000_1000, syndrome: 0x11),
      .allocatorCorruption(cpu: 2, pc: 0x7000, address: 0x8000, type: 12, check: 4),
      .lockOrderCycle(image: .debug, cpu: 4, pc: 0x9000, held: 5, acquiring: 6),
      .lockOrderCycle(image: .release, cpu: 4, pc: 0x9000, held: 5, acquiring: 6),
      .criticalProcessExited(cpu: 5, process: 0x1234, terminationReason: 9),
      .criticalServiceNotRestarted(cpu: 6, service: 42, attempts: 3),
      .criticalProcessJetsam(cpu: 7, process: 0x99, footprint: 1 << 30),
      .lockup(.soft, cpu: 8, detectedBy: 8, stalledNanoseconds: 11_000_000_000),
      .lockup(.hard, cpu: 4095, detectedBy: 0, stalledNanoseconds: 21_000_000_000),
      .uncorrectableMemoryError(cpu: 10, physicalAddress: 0x1_0000_0000, record: 0xabc),
      .stackGuard(cpu: 11),
    ]
  }

  private func bytes(_ cause: PanicCause, time: UInt64) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: PanicCauseEncoding.byteCount)
    PanicCauseEncoding.encode(cause, time: time) { out[$0] = $1 }
    return out
  }

  func testEveryCauseRoundTripsThroughItsEncoding() {
    for (index, cause) in samples.enumerated() {
      let time = UInt64(index) * 1_000_003 + 17
      let encoded = bytes(cause, time: time)
      let decoded = PanicCauseEncoding.decode(byteCount: encoded.count) { encoded[$0] }
      XCTAssertEqual(decoded?.cause, cause)
      XCTAssertEqual(decoded?.time, time)
    }
  }

  func testAnySingleBitOfDamageIsRejected() {
    for cause in samples {
      let encoded = bytes(cause, time: 5)
      for bit in 0..<(encoded.count * 8) {
        var damaged = encoded
        damaged[bit / 8] ^= 1 << UInt8(bit % 8)
        XCTAssertNil(
          PanicCauseEncoding.decode(byteCount: damaged.count) { damaged[$0] },
          "bit \(bit) of \(cause.reason)")
      }
    }
  }

  func testWrongLengthIsRejectedWithoutReading() {
    XCTAssertNil(
      PanicCauseEncoding.decode(byteCount: PanicCauseEncoding.byteCount - 1) { _ in
        XCTFail("read")
        return 0
      })
  }

  func testCodeSpellingIsTheSection35Identifier() {
    for cause in samples {
      var text = [UInt8](repeating: 0, count: PanicCode.spellingLength)
      cause.code.spell { text[$0] = $1 }
      XCTAssertEqual(
        String(decoding: text, as: UTF8.self),
        "TARWIN-P" + String(repeating: "0", count: 4 - "\(cause.code.rawValue)".count)
          + "\(cause.code.rawValue)")
    }
  }

  func testEachInvariantViolationOfSection30MapsToItsCode() {
    XCTAssertEqual(samples[0].code, .unexpectedKernelFault)
    XCTAssertEqual(samples[2].code, .assertionFailed)
    XCTAssertEqual(samples[3].code, .memoryCorruption)
    XCTAssertEqual(samples[4].code, .memoryCorruption)
    XCTAssertEqual(samples[7].code, .systemCriticalProcessLost)
    XCTAssertEqual(samples[8].code, .systemCriticalProcessLost)
    XCTAssertEqual(samples[9].code, .systemCriticalProcessLost)
    XCTAssertEqual(samples[10].code, .lockupDetected)
    XCTAssertEqual(samples[11].code, .lockupDetected)
    XCTAssertEqual(samples[12].code, .uncorrectableMemoryError)
    XCTAssertEqual(samples[13].code, .memoryCorruption)
  }

  func testLockOrderCycleIsItsOwnCodeOnlyOnDebugImages() {
    XCTAssertEqual(samples[5].code, .lockOrderCycle)
    XCTAssertEqual(samples[6].code, .unexpectedKernelFault)
    XCTAssertEqual(samples[6].reason, .lockOrderCycle)
  }

  func testKernelTrapCarriesItsSiteCodeAndRejectsUnknownOnes() {
    for code in 1...7 as ClosedRange<UInt16> {
      XCTAssertEqual(PanicCause.kernelTrap(cpu: 0, pc: 1, siteCode: code).code.rawValue, code)
    }
    let unknown = PanicCause.kernelTrap(cpu: 0, pc: 1, siteCode: 900)
    XCTAssertEqual(unknown.code, .unexpectedKernelFault)
    XCTAssertEqual(unknown.detail, 900)
  }

  func testAReasonCannotBeDecodedUnderAnotherReasonsCode() {
    // A consistent checksum over an inconsistent pair must still be refused.
    let forged = PanicCause(.lockupDetected, .assertion, cpu: 0)
    let encoded = bytes(forged, time: 0)
    XCTAssertNil(PanicCauseEncoding.decode(byteCount: encoded.count) { encoded[$0] })
  }

  func testKernelFaultInACopyRoutineResumesAtItsFixup() {
    let fixups: [UInt64: UInt64] = [0x1000: 0x1800]
    XCTAssertEqual(
      classifyKernelFault(cpu: 0, pc: 0x1000, address: 0x20, syndrome: 1) { fixups[$0] },
      .resume(at: 0x1800))
    XCTAssertEqual(
      classifyKernelFault(cpu: 2, pc: 0x1004, address: 0x20, syndrome: 1) { fixups[$0] },
      .panic(.kernelFault(cpu: 2, pc: 0x1004, address: 0x20, syndrome: 1)))
  }
}
