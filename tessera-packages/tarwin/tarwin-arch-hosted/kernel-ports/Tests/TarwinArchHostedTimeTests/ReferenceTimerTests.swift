import TarwinArchHostedMachine
import TarwinTime
import XCTest

@testable import TarwinArchHostedTime

/// Section 17.1 with tarwin-time's own calibration over the hosted
/// firmware: the tables name the event timer, its registers are read by
/// physical address, and the counter's report is held to it.
final class ReferenceTimerTests: XCTestCase {
  private let tablesAt: UInt64 = 0x8100_0000
  private let blockAt: UInt64 = 0xFED0_0000

  private func board() throws -> HostedFirmwareDescription {
    HostedFirmwareDescription(
      memory: [try XCTUnwrap(HostedFirmwareRange(base: 0x8000_0000, byteCount: 0x1000_0000))],
      reserved: [try XCTUnwrap(HostedFirmwareRange(base: tablesAt, byteCount: 0x1_0000))],
      devices: [
        HostedFirmwareDevice(
          name: "serial", compatible: ["ns16550a"],
          registers: try XCTUnwrap(HostedFirmwareRange(base: 0x900_0000, byteCount: 0x1000)))
      ])
  }

  private struct Booted {
    let machine: HostedMachine
    let timer: HostedEventTimer
    let tables: HostedACPITables
    var bus: HostedPlatformTimerBus
  }

  /// A machine on a manual counter whose firmware reports `advertised` for
  /// it, with an event timer the tables name. A read of the timer takes
  /// 500 ns, which is all the time that passes.
  private func boot(
    advertised: UInt64? = 1_000_000_000, errorPartsPerBillion: Int64 = 0, wide: Bool = true,
    running: Bool = false, named: Bool = true
  ) throws -> Booted {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, counter: .manual(start: 1_000)))
    XCTAssertTrue(
      machine.installTimeHardware(HostedTimeHardware(advertisedCounterFrequency: advertised)))
    let hardware = try XCTUnwrap(
      HostedEventTimerHardware(
        periodFemtoseconds: 100_000_000, wide: wide, errorPartsPerBillion: errorPartsPerBillion,
        readTicks: 500, runningAtBoot: running))
    let timer = HostedEventTimer(machine: machine, hardware: hardware)
    let placed = try XCTUnwrap(HostedACPIEventTimer(timer: timer, base: blockAt))
    let tables = try XCTUnwrap(
      machine.acpiTables(try board(), at: tablesAt, eventTimer: named ? placed : nil))
    let bus = try XCTUnwrap(HostedPlatformTimerBus(machine: machine, eventTimer: placed))
    return Booted(machine: machine, timer: timer, tables: tables, bus: bus)
  }

  private func calibrate(
    _ booted: inout Booted, policy: CalibrationPolicy = CalibrationPolicy(minimumNS: 2_000_000)
  ) throws -> Result<PlatformCalibration, CalibrationFailure> {
    var bus = booted.bus
    let tables = booted.tables
    let machine = booted.machine
    let result = machine.run(cpu: 0) {
      machine.calibrateBootCounter(tables: tables, bus: &bus, policy: policy)
    }
    booted.bus = bus
    return try XCTUnwrap(result)
  }

  func testTheTimeLayerFindsTheBlockInTheHostedTables() throws {
    let booted = try boot()
    var memory = booted.tables
    let found = try findAcpiReferenceTimers(rootPointer: memory.rootPointer, memory: &memory).get()
    XCTAssertEqual(found.eventTimer, blockAt)
    // The hosted machine has no I/O ports, so no power-management timer.
    XCTAssertNil(found.powerTimer)

    var without = try boot(named: false).tables
    let none = try findAcpiReferenceTimers(rootPointer: without.rootPointer, memory: &without).get()
    XCTAssertNil(none.eventTimer)
    // A root pointer that is not where the tables are names nothing.
    XCTAssertThrowsError(
      try findAcpiReferenceTimers(rootPointer: memory.rootPointer + 0x10_0000, memory: &memory).get())
  }

  func testARightReportIsCorroboratedByTheEventTimer() throws {
    for running in [false, true] {
      var booted = try boot(running: running)
      let calibration = try calibrate(&booted).get()
      XCTAssertEqual(calibration.reference, .eventTimer)
      XCTAssertEqual(calibration.counter.frequency, 1_000_000_000)
      XCTAssertEqual(calibration.counter.evidence, .corroborated)
      // Firmware may leave the main counter halted; the calibration started it.
      XCTAssertTrue(booted.timer.isRunning, "running at boot: \(running)")
    }
  }

  func testAWrongReportIsRefused() throws {
    // The counter counts nanoseconds; firmware says a part in a hundred more.
    var booted = try boot(advertised: 1_010_000_000)
    XCTAssertEqual(try calibrate(&booted), .failure(.notCorroborated))
    // The same disagreement from the other side: a reference whose
    // oscillator is a part in a hundred fast.
    var fast = try boot(errorPartsPerBillion: 10_000_000)
    XCTAssertEqual(try calibrate(&fast), .failure(.notCorroborated))
  }

  func testACounterNothingReportsIsMeasuredAgainstTheEventTimer() throws {
    var booted = try boot(advertised: nil)
    let calibration = try calibrate(&booted).get()
    XCTAssertEqual(calibration.reference, .eventTimer)
    guard case .measured(let uncertainty) = calibration.counter.evidence else {
      return XCTFail("\(calibration.counter.evidence)")
    }
    let frequency = calibration.counter.frequency
    let off = frequency > 1_000_000_000 ? frequency - 1_000_000_000 : 1_000_000_000 - frequency
    XCTAssertLessThanOrEqual(off, uncertainty, "the truth is inside what it claims")
    XCTAssertLessThanOrEqual(uncertainty, 1_000_000_000 / 1_000_000 * 500, "within the policy's tolerance")
  }

  func testANarrowCounterIsFollowedPastItsWidth() throws {
    var booted = try boot(wide: false, running: true)
    // Close to the wrap of a 32-bit count of 100 ns periods.
    booted.machine.advanceCounter(by: (UInt64(UInt32.max) - 5_000) * 100)
    let calibration = try calibrate(&booted).get()
    XCTAssertEqual(calibration.counter.evidence, .corroborated)
    XCTAssertLessThan(booted.timer.count, 1 << 31, "the count wrapped under the calibration")
  }

  func testAMachineWhoseTablesNameNoTimerStandsOnAnExactReportAlone() throws {
    var unnamed = try boot(named: false)
    let calibration = try calibrate(&unnamed).get()
    XCTAssertNil(calibration.reference)
    XCTAssertEqual(calibration.counter, CalibratedCounter(frequency: 1_000_000_000, evidence: .reported))
    XCTAssertFalse(unnamed.timer.isRunning, "a block firmware does not name is not touched")

    var silent = try boot(advertised: nil, named: false)
    XCTAssertEqual(try calibrate(&silent), .failure(.noFrequency))

    // No tables at all: a machine without ACPI.
    let machine = silent.machine
    var bus = silent.bus
    XCTAssertEqual(
      machine.run(cpu: 0) { machine.calibrateBootCounter(tables: nil, bus: &bus) },
      .failure(.noFrequency))
  }

  func testABlockThatCannotBeReachedIsNoReference() throws {
    // The tables name the block and nothing answers at its address: the
    // result says no reference checked the report, and never claims one.
    var booted = try boot()
    XCTAssertTrue(booted.bus.unmap())
    let calibration = try calibrate(&booted).get()
    XCTAssertNil(calibration.reference)
    XCTAssertEqual(calibration.counter.evidence, .reported)
    XCTAssertFalse(booted.timer.isRunning)

    // The same with nothing reported: there is no frequency to stand on.
    var silent = try boot(advertised: nil)
    XCTAssertTrue(silent.bus.unmap())
    XCTAssertEqual(try calibrate(&silent), .failure(.noFrequency))

    // Registers are a CPU's to read: off one the block is as unreachable.
    let other = try boot(advertised: nil)
    var bus = other.bus
    var memory = other.tables
    XCTAssertEqual(
      calibrateCounter(
        report: other.machine.counterFrequencyReport, acpiRootPointer: memory.rootPointer,
        memory: &memory, policy: CalibrationPolicy(minimumNS: 2_000_000), bus: &bus),
      .failure(.noFrequency))
    XCTAssertFalse(other.timer.isRunning)
  }

  /// The boot calibration reads the reference a number of times set by the
  /// policy's window, not by anything the machine holds.
  func testBenchmarkBootCalibration() throws {
    let rounds = 20
    let clock = ContinuousClock()
    var total = Duration.zero
    for _ in 0..<rounds {
      var booted = try boot()
      total += try clock.measure {
        XCTAssertEqual(try calibrate(&booted).get().counter.evidence, .corroborated)
      }
    }
    let nanoseconds =
      Double(total.components.seconds) * 1e9 + Double(total.components.attoseconds) / 1e9
    print("boot-calibration: \(Int(nanoseconds) / rounds) ns for a 2 ms window over an event timer")
  }
}
