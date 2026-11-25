import RTCSimulation
import RealTimeClockDriver
import TarwinDeviceKit
import XCTest

/// The family contract run without an emulator, against this package's
/// register-level models (DeviceKit.md section 20.3).
final class SimulationTests: XCTestCase {
  /// 2030-05-06T07:08:09Z, the same instant the qemu-machine tests use.
  private let start: Int64 = 1_904_281_689

  private func contract<Clock: RealTimeClock>(
    _ clock: inout Clock, advance: (UInt64) -> Void
  ) throws {
    XCTAssertEqual(try clock.now().get().seconds, start)
    advance(5)
    XCTAssertEqual(try clock.now().get().seconds, start + 5)

    let chosen = start + 86_400 * 400 + 3_723
    try clock.set(XCTUnwrap(WallClockTime(seconds: chosen))).get()
    XCTAssertEqual(try clock.now().get().seconds, chosen)
    advance(61)
    let base = chosen + 61
    XCTAssertEqual(try clock.now().get().seconds, base)

    XCTAssertFalse(try clock.serviceInterrupt().get())
    try clock.setAlarm(atSeconds: base + 10).get()
    advance(9)
    XCTAssertFalse(try clock.serviceInterrupt().get())
    advance(2)
    XCTAssertTrue(try clock.serviceInterrupt().get())
    XCTAssertFalse(try clock.serviceInterrupt().get())
    advance(30)
    XCTAssertFalse(try clock.serviceInterrupt().get())

    let later = try clock.now().get().seconds
    try clock.setAlarm(atSeconds: later + 5).get()
    try clock.cancelAlarm().get()
    advance(10)
    XCTAssertFalse(try clock.serviceInterrupt().get())

    let again = try clock.now().get().seconds
    try clock.setAlarm(atSeconds: again + 5).get()
    try clock.setAlarm(atSeconds: again + 20).get()
    advance(10)
    XCTAssertFalse(try clock.serviceInterrupt().get())
    advance(11)
    XCTAssertTrue(try clock.serviceInterrupt().get())

    let present = try clock.now().get().seconds
    for late in [present, present - 1, present - 86_400] {
      guard case .failure(.invalidRequest) = clock.setAlarm(atSeconds: late) else {
        return XCTFail("an alarm at \(late - present) s was accepted")
      }
    }
    advance(3)
    XCTAssertFalse(try clock.serviceInterrupt().get())

    let unchanged = try clock.now().get().seconds
    for outside in [clock.limits.earliestSeconds - 1, clock.limits.latestSeconds + 1] {
      guard let time = WallClockTime(seconds: outside),
        case .failure(.invalidRequest) = clock.set(time)
      else { return XCTFail("a time outside the limits was accepted") }
    }
    XCTAssertEqual(try clock.now().get().seconds, unchanged)
  }

  func testPL031ContractInSimulation() throws {
    let machine = SimulatedPL031(startSeconds: UInt32(start))
    var clock = try XCTUnwrap(PL031Clock(backend: machine))
    try contract(&clock) { machine.advance(seconds: $0) }
    XCTAssertEqual(machine.findings, [])
  }

  func testGoldfishContractInSimulation() throws {
    let machine = SimulatedGoldfishRTC(startNanoseconds: UInt64(start) * 1_000_000_000)
    var clock = try XCTUnwrap(GoldfishClock(backend: machine))
    try contract(&clock) { machine.advance(seconds: $0) }
    XCTAssertEqual(machine.findings, [])
  }

  func testMC146818ContractInSimulation() throws {
    let machine = SimulatedMC146818(startSeconds: start)
    var clock = try XCTUnwrap(
      MC146818Clock(ports: machine, indexPort: 0x70, dataPort: 0x71, centuryRegister: 0x32))
    try contract(&clock) { machine.advance(seconds: $0) }
    XCTAssertEqual(machine.findings, [])
  }

  func testPL031RaisesItsInterruptLineOnlyWhileTheAlarmIsUnserviced() throws {
    let machine = SimulatedPL031(startSeconds: UInt32(start))
    var clock = try XCTUnwrap(PL031Clock(backend: machine))
    try clock.setAlarm(atSeconds: start + 3).get()
    XCTAssertFalse(machine.interruptAsserted)
    machine.advance(seconds: 4)
    XCTAssertTrue(machine.interruptAsserted)
    XCTAssertTrue(try clock.serviceInterrupt().get())
    XCTAssertFalse(machine.interruptAsserted)

    // The match is a programmed transition, not a level that reasserts while
    // the equal second lasts: servicing it exactly at the boundary is final.
    try clock.setAlarm(atSeconds: start + 8).get()
    machine.advance(nanoseconds: 4_000_000_000)
    XCTAssertTrue(try clock.serviceInterrupt().get())
    machine.advance(nanoseconds: 999_999_999)
    XCTAssertFalse(try clock.serviceInterrupt().get())
    machine.advance(nanoseconds: 1)
    XCTAssertFalse(try clock.serviceInterrupt().get())
  }

  func testGoldfishKeepsSubsecondTimeAndARestartInheritsNoAlarm() throws {
    let machine = SimulatedGoldfishRTC(startNanoseconds: UInt64(start) * 1_000_000_000)
    var clock = try XCTUnwrap(GoldfishClock(backend: machine))
    machine.advance(nanoseconds: 1_250_000_321)
    XCTAssertEqual(
      try clock.now().get(), WallClockTime(seconds: start + 1, nanoseconds: 250_000_321))
    try clock.set(XCTUnwrap(WallClockTime(seconds: 4_102_444_800, nanoseconds: 999_999_999))).get()
    machine.advance(nanoseconds: 2)
    XCTAssertEqual(try clock.now().get(), WallClockTime(seconds: 4_102_444_801, nanoseconds: 1))

    try clock.setAlarm(atSeconds: 4_102_444_802).get()
    var successor = try XCTUnwrap(GoldfishClock(backend: machine))
    machine.advance(seconds: 3)
    XCTAssertFalse(try successor.serviceInterrupt().get())
    XCTAssertFalse(machine.interruptAsserted)
  }

  private func writeCMOS(_ machine: SimulatedMC146818, _ index: UInt8, _ value: UInt8) throws {
    try machine.store8(port: 0x70, value: index).get()
    try machine.store8(port: 0x71, value: value).get()
  }
  private func readCMOS(_ machine: SimulatedMC146818, _ index: UInt8) throws -> UInt8 {
    try machine.store8(port: 0x70, value: index).get()
    return try machine.load8(port: 0x71).get()
  }

  /// In every register-B encoding the chip keeps time in that encoding, and
  /// the model's alarm uses the alarm register's own AM/PM bit (the correct
  /// 12-hour behavior, which QEMU 8 does not implement).
  func testMC146818FollowsEveryFirmwareEncoding() throws {
    for mode in [0x00, 0x02, 0x04, 0x06] as [UInt8] {
      let machine = SimulatedMC146818(startSeconds: start)
      try writeCMOS(machine, 0x0b, mode)
      var clock = try XCTUnwrap(
        MC146818Clock(ports: machine, indexPort: 0x70, dataPort: 0x71, centuryRegister: 0x32))
      for hour in [0, 1, 11, 12, 13, 23] {
        let instant = try XCTUnwrap(
          CivilTime(year: 2031, month: 12, day: 31, hour: hour, minute: 59, second: 58))
        try clock.set(XCTUnwrap(WallClockTime(seconds: instant.unixSeconds))).get()
        machine.advance(seconds: 3)
        XCTAssertEqual(
          try clock.now().get().seconds, instant.unixSeconds + 3, "mode \(mode) hour \(hour)")
        let target = instant.unixSeconds + 3 + 3600 * 13
        try clock.setAlarm(atSeconds: target).get()
        machine.advance(seconds: 3600 * 13 - 1)
        XCTAssertFalse(try clock.serviceInterrupt().get(), "mode \(mode) hour \(hour)")
        machine.advance(seconds: 1)
        for (time, alarm) in [(0x00, 0x01), (0x02, 0x03), (0x04, 0x05)] as [(UInt8, UInt8)] {
          XCTAssertEqual(
            try readCMOS(machine, alarm), try readCMOS(machine, time),
            "mode \(mode) hour \(hour)")
        }
        machine.advance(seconds: 1)
        XCTAssertTrue(try clock.serviceInterrupt().get(), "mode \(mode) hour \(hour)")
      }
    }
  }

  func testMC146818CenturyUpdateInProgressAndDailyAlarmBoundary() throws {
    let nextCentury = try XCTUnwrap(
      CivilTime(year: 2101, month: 2, day: 28, hour: 23, minute: 59, second: 59)
    ).unixSeconds
    let machine = SimulatedMC146818(startSeconds: start)
    var clock = try XCTUnwrap(
      MC146818Clock(ports: machine, indexPort: 0x70, dataPort: 0x71, centuryRegister: 0x32))
    try clock.set(XCTUnwrap(WallClockTime(seconds: nextCentury))).get()
    machine.advance(seconds: 2)
    XCTAssertEqual(try clock.now().get().seconds, nextCentury + 2)

    guard case .failure(.unsupported) = clock.setAlarm(atSeconds: nextCentury + 2 + 86_400)
    else { return XCTFail("an alarm a day ahead was accepted") }
    try clock.setAlarm(atSeconds: nextCentury + 2 + 86_399).get()
    machine.advance(seconds: 86_398)
    XCTAssertFalse(try clock.serviceInterrupt().get())
    machine.advance(seconds: 2)
    XCTAssertTrue(try clock.serviceInterrupt().get())

    // UIP is a narrow window just before the one-second update, not a level
    // that would make a reader wait forever.
    machine.advance(nanoseconds: 1_000_000_000 - 100_000)
    XCTAssertNotEqual(try readCMOS(machine, 0x0a) & 0x80, 0)
    machine.advance(nanoseconds: 100_000)
    XCTAssertEqual(try readCMOS(machine, 0x0a) & 0x80, 0)
  }

  func testMC146818Year9999DoesNotOverflowTheModel() throws {
    let machine = SimulatedMC146818(startSeconds: start)
    var clock = try XCTUnwrap(
      MC146818Clock(ports: machine, indexPort: 0x70, dataPort: 0x71, centuryRegister: 0x32))
    let lastYear = try XCTUnwrap(
      CivilTime(year: 9999, month: 12, day: 31, hour: 23, minute: 59, second: 58))
    try clock.set(XCTUnwrap(WallClockTime(seconds: lastYear.unixSeconds))).get()
    machine.advance(seconds: 1)
    XCTAssertEqual(try clock.now().get().seconds, lastYear.unixSeconds + 1)
  }

  func testMC146818AlarmDontCareFieldsFireAtTheirNextInstant() throws {
    let machine = SimulatedMC146818(startSeconds: start)
    // 07:08:09 plus an alarm of any hour, any minute, second 15 fires at
    // 07:08:15. The high two bits are the chip's don't-care encoding.
    try writeCMOS(machine, 0x01, 0x15)  // seconds, BCD in the default mode
    try writeCMOS(machine, 0x03, 0xc0)  // any minute
    try writeCMOS(machine, 0x05, 0xc0)  // any hour
    try writeCMOS(machine, 0x0b, 0x22)  // 24-hour BCD, alarm interrupt enabled
    machine.advance(seconds: 5)
    XCTAssertEqual(try readCMOS(machine, 0x0c) & 0x20, 0)
    machine.advance(seconds: 1)
    XCTAssertTrue(machine.interruptAsserted)
    XCTAssertEqual(try readCMOS(machine, 0x0c) & 0x20, 0x20)
  }

  /// A small fuzz side of the device contract: arbitrary indexed CMOS bytes
  /// must never make the model or driver trap, loop forever, or invent a
  /// successful answer outside the driver's typed error result.
  func testMC146818HostileContentsNeverTrapTheDriver() throws {
    var state: UInt64 = 0x853c_49e6_748d_2c9b
    func byte() -> UInt8 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return UInt8(truncatingIfNeeded: state >> 32)
    }
    for round in 0..<200 {
      let machine = SimulatedMC146818(startSeconds: start)
      for _ in 0..<32 {
        try writeCMOS(machine, byte() & 0x7f, byte())
      }
      guard var clock = MC146818Clock(
        ports: machine, indexPort: 0x70, dataPort: 0x71, centuryRegister: 0x32)
      else { continue }
      _ = clock.now()
      _ = clock.setAlarm(atSeconds: start + 60)
      _ = clock.serviceInterrupt()
      machine.advance(seconds: UInt64(round % 3))
      _ = clock.now()
    }
  }
}
