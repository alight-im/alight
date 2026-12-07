import TarwinTime
import XCTest

private final class Aarch64CalibrationEvents: @unchecked Sendable {
  var events: [String] = []
}

/// A virtual-femtosecond machine whose counter runs at one gigahertz and
/// whose wrapping reference runs at ten megahertz. Reads cost machine time,
/// so corroboration exercises the real calibration comparisons rather than a
/// constant table.
private struct Aarch64ReferenceHardware: CalibrationHardware {
  var femtoseconds: UInt64 = 7_000_000_000_000
  let counterHz: UInt64 = 1_000_000_000
  let referenceHz: UInt64 = 10_000_000
  let readCostFS: UInt64 = 200_000_000
  let events: Aarch64CalibrationEvents

  private func count(_ hz: UInt64) -> UInt64 {
    let (q, r) = femtoseconds.quotientAndRemainder(dividingBy: 1_000_000_000_000_000)
    let whole = hz.multipliedFullWidth(by: r)
    return q * hz + (1_000_000_000_000_000 as UInt64).dividingFullWidth(whole).quotient
  }

  mutating func readCounter() -> UInt64? {
    events.events.append("counter")
    femtoseconds += readCostFS
    return count(counterHz)
  }

  mutating func readReference() -> UInt64? {
    events.events.append("reference")
    femtoseconds += readCostFS
    return count(referenceHz) & 0xffff_ffff
  }

  mutating func wait(nanoseconds: UInt64) {
    femtoseconds += nanoseconds * 1_000_000
  }
}

private struct Aarch64EpochHardware: CalibrationHardware {
  var counter: UInt64 = 42
  private(set) var counterReads = 0
  let events: Aarch64CalibrationEvents

  mutating func readCounter() -> UInt64? {
    events.events.append("counter")
    counterReads += 1
    return counter
  }

  mutating func readReference() -> UInt64? { nil }
  mutating func wait(nanoseconds: UInt64) {}
}

final class Aarch64BootCalibrationTests: XCTestCase {
  func testExactFrequencyAndZeroOffsetProofBecomeOneCalibration() throws {
    let events = Aarch64CalibrationEvents()
    var hardware = Aarch64EpochHardware(events: events)
    var offset = UInt64(0)
    var writes = 0
    let result = calibrateAarch64Counter(
      cpu: 3, currentCPU: { 3 },
      readFrequency: {
        events.events.append("frequency")
        return 1_000_000_000
      },
      readOffset: {
        events.events.append("readOffset")
        return offset
      },
      writeZeroOffset: {
        events.events.append("writeOffset")
        writes += 1
        offset = 0
        return true
      },
      reference: nil,
      hardware: &hardware)

    switch result {
    case .success(let calibration):
      XCTAssertEqual(calibration.counter.frequency, 1_000_000_000)
      XCTAssertEqual(calibration.counter.evidence, .reported)
      XCTAssertEqual(calibration.virtualCounter.cpu, 3)
    case .failure(let failure): XCTFail("valid aarch64 calibration refused: \(failure)")
    }
    XCTAssertEqual(writes, 0, "an already zero offset is proof without mutation")
    XCTAssertEqual(hardware.counterReads, 0)
    XCTAssertEqual(events.events, ["frequency", "readOffset"])
  }

  func testNonzeroOffsetIsZeroedAndReadBackBeforeAnyCounterUse() throws {
    let events = Aarch64CalibrationEvents()
    var hardware = Aarch64ReferenceHardware(events: events)
    var offset = UInt64(44)
    var writes = 0
    let result = calibrateAarch64Counter(
      cpu: 0, currentCPU: { 0 },
      readFrequency: {
        events.events.append("frequency")
        return 1_000_000_000
      },
      readOffset: {
        events.events.append("readOffset")
        return offset
      },
      writeZeroOffset: {
        events.events.append("writeOffset")
        writes += 1
        offset = 0
        return true
      },
      reference: ReferenceTimerDescription(frequency: 10_000_000, bits: 32),
      hardware: &hardware)

    switch result {
    case .success(let calibration):
      XCTAssertEqual(calibration.counter.evidence, .corroborated)
      XCTAssertEqual(calibration.virtualCounter.cpu, 0)
    case .failure(let failure): XCTFail("reference corroboration refused: \(failure)")
    }
    XCTAssertEqual(writes, 1)
    let writeIndex = try XCTUnwrap(events.events.firstIndex(of: "writeOffset"))
    let firstCounter = try XCTUnwrap(events.events.firstIndex(of: "counter"))
    XCTAssertLessThan(writeIndex, firstCounter)
    let secondReadback = try XCTUnwrap(events.events.lastIndex(of: "readOffset"))
    XCTAssertLessThan(writeIndex, secondReadback)
  }

  func testFrequencyAbsenceAndWrongCPUAreExactPreCalibrationRefusals() throws {
    let events = Aarch64CalibrationEvents()
    var hardware = Aarch64EpochHardware(events: events)
    var writes = 0

    switch calibrateAarch64Counter(
      cpu: 0, currentCPU: { 0 },
      readFrequency: { nil }, readOffset: { 0 },
      writeZeroOffset: {
        writes += 1
        return true
      },
      reference: nil, hardware: &hardware)
    {
    case .failure(.frequencyUnavailable): break
    case .failure(let failure): XCTFail("wrong missing-frequency failure: \(failure)")
    case .success: XCTFail("missing frequency calibrated")
    }
    XCTAssertEqual(writes, 0)
    XCTAssertEqual(hardware.counterReads, 0)

    switch calibrateAarch64Counter(
      cpu: 1, currentCPU: { 2 },
      readFrequency: { 1_000_000_000 }, readOffset: { 0 },
      writeZeroOffset: {
        writes += 1
        return true
      },
      reference: nil, hardware: &hardware)
    {
    case .failure(.virtualCounter(.wrongCPU(let expected, let actual))):
      XCTAssertEqual(expected, 1)
      XCTAssertEqual(actual, 2)
    case .failure(let failure): XCTFail("wrong wrong-CPU failure: \(failure)")
    case .success: XCTFail("proof on another CPU calibrated")
    }
    XCTAssertEqual(writes, 0)
    XCTAssertEqual(hardware.counterReads, 0)
  }

  func testUnprovenZeroingNeverReachesCounterCalibration() throws {
    var hardware = Aarch64EpochHardware(events: Aarch64CalibrationEvents())
    let offset = UInt64(7)
    switch calibrateAarch64Counter(
      cpu: 0, currentCPU: { 0 },
      readFrequency: { 1_000_000_000 }, readOffset: { offset },
      writeZeroOffset: {
        // The write claims success but the architectural readback still does
        // not prove zero because this test double deliberately does not move.
        true
      },
      reference: nil, hardware: &hardware)
    {
    case .failure(.virtualCounter(.zeroingUnproven(let actual))): XCTAssertEqual(actual, 7)
    case .failure(let failure): XCTFail("wrong unproven-zero failure: \(failure)")
    case .success: XCTFail("unproven virtual offset calibrated")
    }
    XCTAssertEqual(hardware.counterReads, 0)
  }

  /// The architecture evidence join is fixed boot-once work. Repeating
  /// independent admissions at machine scale measures the package composition,
  /// not scheduler or later clock-update cost.
  func testAarch64CalibrationBenchmarkAtMachineScale() {
    measure {
      var calibrated = 0
      for _ in 0..<4_096 {
        var hardware = Aarch64EpochHardware(events: Aarch64CalibrationEvents())
        if case .success = calibrateAarch64Counter(
          cpu: 0, currentCPU: { 0 },
          readFrequency: { 1_000_000_000 }, readOffset: { 0 },
          writeZeroOffset: { true }, reference: nil, hardware: &hardware)
        {
          calibrated += 1
        }
      }
      XCTAssertEqual(calibrated, 4_096)
    }
  }
}
