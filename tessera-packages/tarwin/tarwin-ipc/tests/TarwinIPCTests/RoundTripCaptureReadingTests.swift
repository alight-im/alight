import TarwinIPCRoundTrip
import XCTest

final class RoundTripCaptureReadingTests: XCTestCase {
  private func read(_ text: String) -> RoundTripCaptureMeasurement? {
    text.utf8.withContiguousStorageIfAvailable { bytes in
      RoundTripCaptureReading.read(UnsafeRawBufferPointer(bytes))
    } ?? nil
  }

  private let linuxPipe =
    "tarwin-ipc-round-trip\tv1\n"
    + "system\tlinux\n"
    + "workload\tpipe\n"
    + "cpu\t2\n"
    + "bytes\t64\n"
    + "warmup\t10000\n"
    + "rounds\t200000\n"
    + "nanoseconds\t87400000\n"
    + "failures\t0\n"
    + "microseconds\t0.437000\n"

  func testReadsACanonicalLinuxCaptureAndChecksItsExactValue() {
    let measurement = read(linuxPipe)
    XCTAssertEqual(
      measurement,
      RoundTripCaptureMeasurement(
        system: .linux, workload: .pipe, cpu: 2, warmup: 10_000, rounds: 200_000,
        nanoseconds: 87_400_000, picoseconds: 437_000))
  }

  func testReadsEveryWorkloadAndBothSystems() {
    for system in ["tarwin", "linux"] {
      for workload in ["pipe", "unix-socket", "futex"] {
        let text = linuxPipe.replacingOccurrences(of: "system\tlinux", with: "system\t\(system)")
          .replacingOccurrences(of: "workload\tpipe", with: "workload\t\(workload)")
        let measurement = read(text)
        XCTAssertEqual(measurement?.system, system == "tarwin" ? .tarwin : .linux)
        switch workload {
        case "pipe": XCTAssertEqual(measurement?.workload, .pipe)
        case "unix-socket": XCTAssertEqual(measurement?.workload, .unixSocket)
        default: XCTAssertEqual(measurement?.workload, .futex)
        }
      }
    }
  }

  func testRejectsMalformedShapeNoncanonicalNumbersAndInconsistentEvidence() {
    let malformed = [
      String(linuxPipe.dropLast()),
      linuxPipe + "\n",
      linuxPipe.replacingOccurrences(of: "system\tlinux", with: "system\tlinux\nextra\t0"),
      linuxPipe.replacingOccurrences(of: "cpu\t2", with: "cpu\t02"),
      linuxPipe.replacingOccurrences(of: "cpu\t2", with: "cpu\t+2"),
      linuxPipe.replacingOccurrences(of: "cpu\t2", with: "cpu\t2e0"),
      linuxPipe.replacingOccurrences(of: "cpu\t2", with: "cpu\t18446744073709551616"),
      linuxPipe.replacingOccurrences(of: "nanoseconds\t87400000", with: "nanoseconds\t0"),
      linuxPipe
        .replacingOccurrences(of: "rounds\t200000", with: "rounds\t1000000")
        .replacingOccurrences(of: "nanoseconds\t87400000", with: "nanoseconds\t1")
        .replacingOccurrences(of: "microseconds\t0.437000", with: "microseconds\t0.000000"),
      linuxPipe.replacingOccurrences(of: "rounds\t200000", with: "rounds\t0"),
      linuxPipe.replacingOccurrences(of: "bytes\t64", with: "bytes\t63"),
      linuxPipe.replacingOccurrences(of: "failures\t0", with: "failures\t1"),
      linuxPipe.replacingOccurrences(of: "microseconds\t0.437000", with: "microseconds\t00.437000"),
      linuxPipe.replacingOccurrences(of: "microseconds\t0.437000", with: "microseconds\t.437000"),
      linuxPipe.replacingOccurrences(of: "microseconds\t0.437000", with: "microseconds\t18446744073709551615.000000"),
      linuxPipe.replacingOccurrences(of: "microseconds\t0.437000", with: "microseconds\t0.43700"),
      linuxPipe.replacingOccurrences(of: "microseconds\t0.437000", with: "microseconds\t0.437001"),
      linuxPipe.replacingOccurrences(of: "system\tlinux", with: "system\tdarwin"),
      linuxPipe.replacingOccurrences(of: "workload\tpipe", with: "workload\tunix socket"),
      linuxPipe.replacingOccurrences(of: "workload\tpipe", with: "workload\tpipe\r"),
      linuxPipe.replacingOccurrences(of: "rounds\t200000\nnanoseconds", with: "nanoseconds\t87400000\nrounds\t200000"),
    ]
    for text in malformed {
      XCTAssertNil(read(text), text)
    }
  }

  private func writtenCapture(_ result: RoundTripResult) -> String {
    let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 512, alignment: 1)
    defer { output.deallocate() }
    let count = "tarwin".utf8.withContiguousStorageIfAvailable { system in
      "pipe".utf8.withContiguousStorageIfAvailable { workload in
        RoundTripCapture.write(
          result: result, system: UnsafeRawBufferPointer(system),
          workload: UnsafeRawBufferPointer(workload), cpu: 3, warmup: 17, into: output)
      } ?? 0
    } ?? 0
    return String(decoding: UnsafeRawBufferPointer(rebasing: output[..<count]), as: UTF8.self)
  }

  func testReadsTheWriterExactlyIncludingAWideFullWidthDivision() {
    let result = RoundTripResult(rounds: 1 << 12, nanoseconds: 1 << 60, failures: 0)
    let measurement = read(writtenCapture(result))
    XCTAssertEqual(measurement?.system, .tarwin)
    XCTAssertEqual(measurement?.cpu, 3)
    XCTAssertEqual(measurement?.warmup, 17)
    XCTAssertEqual(measurement?.rounds, result.rounds)
    XCTAssertEqual(measurement?.nanoseconds, result.nanoseconds)
    XCTAssertEqual(measurement?.picoseconds, result.picosecondsEach)
  }

  private func typedCapture(
    _ result: RoundTripResult, system: RoundTripCaptureSystem,
    workload: RoundTripCaptureWorkload
  ) -> String {
    let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 512, alignment: 1)
    defer { output.deallocate() }
    let count = RoundTripCapture.write(
      result: result, system: system, workload: workload, cpu: 3, warmup: 17, into: output)
    return String(decoding: UnsafeRawBufferPointer(rebasing: output[..<count]), as: UTF8.self)
  }

  func testTypedWriterProducesExactlyTheCanonicalRawTokenCaptures() {
    let result = RoundTripResult(rounds: 200_000, nanoseconds: 87_400_000, failures: 0)
    for (system, systemToken) in [(RoundTripCaptureSystem.tarwin, "tarwin"), (.linux, "linux")] {
      for (workload, workloadToken) in [
        (RoundTripCaptureWorkload.pipe, "pipe"), (.unixSocket, "unix-socket"), (.futex, "futex"),
      ] {
        let raw = linuxPipe
          .replacingOccurrences(of: "system\tlinux", with: "system\t\(systemToken)")
          .replacingOccurrences(of: "workload\tpipe", with: "workload\t\(workloadToken)")
          .replacingOccurrences(of: "cpu\t2", with: "cpu\t3")
          .replacingOccurrences(of: "warmup\t10000", with: "warmup\t17")
        XCTAssertEqual(typedCapture(result, system: system, workload: workload), raw)
      }
    }
  }

  func testCaptureByteCountIsExactForEveryIdentityAndAbsentForAFailedTrial() {
    let result = RoundTripResult(rounds: 200_000, nanoseconds: 87_400_000, failures: 0)
    for system in [RoundTripCaptureSystem.tarwin, .linux] {
      for workload in [RoundTripCaptureWorkload.pipe, .unixSocket, .futex] {
        let written = typedCapture(result, system: system, workload: workload)
        XCTAssertEqual(
          RoundTripCapture.byteCount(
            result: result, system: system, workload: workload, cpu: 3, warmup: 17),
          written.utf8.count)
      }
    }
    XCTAssertNil(
      RoundTripCapture.byteCount(
        result: RoundTripResult(rounds: 200_000, nanoseconds: 0, failures: 1),
        system: .tarwin, workload: .pipe, cpu: 3, warmup: 17))
  }

  private func measurement(
    _ picoseconds: UInt64, system: RoundTripCaptureSystem = .tarwin,
    workload: RoundTripCaptureWorkload = .pipe, warmup: UInt64 = 10, rounds: UInt64 = 1_000
  ) -> RoundTripCaptureMeasurement {
    RoundTripCaptureMeasurement(
      system: system, workload: workload, cpu: 0, warmup: warmup, rounds: rounds,
      nanoseconds: rounds == 1_000 ? picoseconds : picoseconds * rounds / 1_000,
      picoseconds: picoseconds)
  }

  private func compare(
    tarwin: [RoundTripCaptureMeasurement], linux: [RoundTripCaptureMeasurement]
  ) -> RoundTripProductOrdering? {
    tarwin.withUnsafeBufferPointer { measured in
      linux.withUnsafeBufferPointer { baseline in
        RoundTripSeriesGate.compare(tarwin: measured, linux: baseline)
      }
    }
  }

  func testComparesTenthPowersRatherThanAveragesOrFloatingPoint() {
    let baseline = Array(repeating: measurement(2, system: .linux), count: 10)

    // Nine fast trials and one slow trial pass exactly as a geometric mean
    // even though their arithmetic mean is worse than Linux's.
    var measured = Array(repeating: measurement(1), count: 9)
    measured.append(measurement(100))
    XCTAssertEqual(compare(tarwin: measured, linux: baseline), .less)

    measured = Array(repeating: measurement(2), count: 9)
    measured.append(measurement(100))
    XCTAssertEqual(compare(tarwin: measured, linux: baseline), .greater)

    XCTAssertEqual(compare(tarwin: baseline.map { measurement($0.picoseconds) }, linux: baseline), .equal)
  }

  func testProductsRemainExactAtTheUInt64Boundary() {
    let tarwin = Array(repeating: measurement(.max), count: 10)
    let equalLinux = Array(repeating: measurement(.max, system: .linux), count: 10)
    let fasterLinux = Array(repeating: measurement(.max - 1, system: .linux), count: 10)
    XCTAssertEqual(compare(tarwin: tarwin, linux: equalLinux), .equal)
    XCTAssertEqual(compare(tarwin: tarwin, linux: fasterLinux), .greater)
  }

  func testProductOrderingMatchesAnIndependentWideProduct() {
    func product(_ values: [UInt64]) -> UInt128 {
      var answer: UInt128 = 1
      for value in values { answer *= UInt128(value) }
      return answer
    }

    // Ten values near 2^12 make a product near 2^120: wide enough to need
    // many carry propagations while still fitting the test's independent
    // UInt128 product exactly.
    var measured = Array(repeating: UInt64(4_095), count: 10)
    let baseline = Array(repeating: UInt64(4_095), count: 10)
    measured[0] = 4_094
    let tarwin = measured.map { measurement($0) }
    let linux = baseline.map { measurement($0, system: .linux) }
    let expected = product(measured) == product(baseline)
      ? RoundTripProductOrdering.equal
      : product(measured) < product(baseline) ? .less : .greater
    XCTAssertEqual(compare(tarwin: tarwin, linux: linux), expected)
    XCTAssertEqual(expected, .less)
  }

  func testRejectsEvidenceThatIsNotTenHomogeneousTrialsOnTheRightSides() {
    let tarwin = Array(repeating: measurement(2), count: 10)
    let linux = Array(repeating: measurement(3, system: .linux), count: 10)
    XCTAssertNil(compare(tarwin: Array(tarwin.dropLast()), linux: linux))
    XCTAssertNil(compare(tarwin: linux, linux: linux))

    var mixedWorkload = tarwin
    mixedWorkload[3] = measurement(2, workload: .futex)
    XCTAssertNil(compare(tarwin: mixedWorkload, linux: linux))

    var mixedCPU = tarwin
    mixedCPU[4] = RoundTripCaptureMeasurement(
      system: .tarwin, workload: .pipe, cpu: 1, warmup: 10, rounds: 1_000,
      nanoseconds: 2, picoseconds: 2)
    XCTAssertNil(compare(tarwin: mixedCPU, linux: linux))

    var mixedWarmup = tarwin
    mixedWarmup[0] = measurement(2, warmup: 11)
    XCTAssertNil(compare(tarwin: mixedWarmup, linux: linux))

    var mixedRounds = linux
    mixedRounds[9] = measurement(3, system: .linux, rounds: 2_000)
    XCTAssertNil(compare(tarwin: tarwin, linux: mixedRounds))

    var zero = tarwin
    zero[0] = measurement(0)
    XCTAssertNil(compare(tarwin: zero, linux: linux))
  }

  func testPassesIsTrueAtEqualityBecauseTheBudgetLimitIsOne() {
    let tarwin = Array(repeating: measurement(2), count: 10)
    let linux = Array(repeating: measurement(2, system: .linux), count: 10)
    let answer = tarwin.withUnsafeBufferPointer { measured in
      linux.withUnsafeBufferPointer { baseline in
        RoundTripSeriesGate.passes(tarwin: measured, linux: baseline)
      }
    }
    XCTAssertEqual(answer, true)
  }
}
