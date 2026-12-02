import Foundation
import RealTimeClockDriver
import TarwinDeviceKit
import XCTest

/// The same family contract, run against QEMU's model of each clock.
final class ClockDeviceTests: XCTestCase {
  /// 2030-05-06T07:08:09Z, the instant every machine is started at.
  private let start: Int64 = 1_904_281_689
  private let rtcArguments = ["-rtc", "base=2030-05-06T07:08:09,clock=vm"]

  private func pl031() throws -> (QEMUMachine, PL031Clock) {
    let binary = try QEMUMachine.locate("qemu-system-aarch64", variable: "TARWIN_QEMU_AARCH64")
    let machine = try QEMUMachine(
      binary: binary, arguments: ["-machine", "virt,accel=qtest", "-cpu", "cortex-a57"] + rtcArguments)
    let block = QEMURegisters(machine: machine, base: 0x0901_0000, byteCount: 0x1000)
    return (machine, try XCTUnwrap(PL031Clock(backend: block)))
  }
  private func goldfish() throws -> (QEMUMachine, GoldfishClock) {
    let binary = try QEMUMachine.locate("qemu-system-riscv64", variable: "TARWIN_QEMU_RV64")
    let machine = try QEMUMachine(
      binary: binary, arguments: ["-machine", "virt,accel=qtest", "-bios", "none"] + rtcArguments)
    let block = QEMURegisters(machine: machine, base: 0x10_1000, byteCount: 0x1000)
    return (machine, try XCTUnwrap(GoldfishClock(backend: block)))
  }
  private func cmos(century: UInt8? = 0x32) throws -> (QEMUMachine, MC146818Clock) {
    let binary = try QEMUMachine.locate("qemu-system-x86_64", variable: "TARWIN_QEMU_X64")
    let machine = try QEMUMachine(
      binary: binary, arguments: ["-machine", "pc,accel=qtest"] + rtcArguments)
    let clock = MC146818Clock(
      ports: QEMUPorts(machine: machine), indexPort: 0x70, dataPort: 0x71, centuryRegister: century)
    return (machine, try XCTUnwrap(clock))
  }

  private func contract<Clock: RealTimeClock>(_ machine: QEMUMachine, _ clock: Clock) throws {
    var clock = clock
    defer { machine.stop() }
    // It reports the machine's time and follows it.
    XCTAssertEqual(try clock.now().get().seconds, start)
    try machine.advance(seconds: 5)
    XCTAssertEqual(try clock.now().get().seconds, start + 5)

    // A written time is the time read back, and it keeps running.
    let chosen = start + 86_400 * 400 + 3_723
    try clock.set(XCTUnwrap(WallClockTime(seconds: chosen))).get()
    XCTAssertEqual(try clock.now().get().seconds, chosen)
    try machine.advance(seconds: 61)
    let base = chosen + 61
    XCTAssertEqual(try clock.now().get().seconds, base)

    // Nothing is pending before an alarm is armed.
    XCTAssertFalse(try clock.serviceInterrupt().get())

    // An alarm fires once, at its instant and not before.
    try clock.setAlarm(atSeconds: base + 10).get()
    try machine.advance(seconds: 9)
    XCTAssertFalse(try clock.serviceInterrupt().get())
    try machine.advance(seconds: 2)
    XCTAssertTrue(try clock.serviceInterrupt().get())
    XCTAssertFalse(try clock.serviceInterrupt().get())
    try machine.advance(seconds: 30)
    XCTAssertFalse(try clock.serviceInterrupt().get())

    // A cancelled alarm never fires.
    let later = try clock.now().get().seconds
    try clock.setAlarm(atSeconds: later + 5).get()
    try clock.cancelAlarm().get()
    try machine.advance(seconds: 10)
    XCTAssertFalse(try clock.serviceInterrupt().get())

    // A replaced alarm fires at the replacement only.
    let again = try clock.now().get().seconds
    try clock.setAlarm(atSeconds: again + 5).get()
    try clock.setAlarm(atSeconds: again + 20).get()
    try machine.advance(seconds: 10)
    XCTAssertFalse(try clock.serviceInterrupt().get())
    try machine.advance(seconds: 11)
    XCTAssertTrue(try clock.serviceInterrupt().get())

    // An alarm that is not in the future is refused and stays silent.
    let present = try clock.now().get().seconds
    for late in [present, present - 1, present - 86_400] {
      guard case .failure(.invalidRequest) = clock.setAlarm(atSeconds: late) else {
        return XCTFail("an alarm at \(late - present) s was accepted")
      }
    }
    try machine.advance(seconds: 3)
    XCTAssertFalse(try clock.serviceInterrupt().get())

    // Times the device cannot hold are refused and leave it unchanged.
    let unchanged = try clock.now().get().seconds
    for outside in [clock.limits.earliestSeconds - 1, clock.limits.latestSeconds + 1] {
      guard let time = WallClockTime(seconds: outside),
        case .failure(.invalidRequest) = clock.set(time)
      else { return XCTFail("a time outside the limits was accepted") }
    }
    XCTAssertEqual(try clock.now().get().seconds, unchanged)
  }

  func testPL031() throws {
    let (machine, clock) = try pl031()
    try contract(machine, clock)
  }
  func testGoldfish() throws {
    let (machine, clock) = try goldfish()
    try contract(machine, clock)
  }
  func testMC146818() throws {
    let (machine, clock) = try cmos()
    try contract(machine, clock)
  }

  func testPL031RaisesItsInterruptLineOnlyWhileTheAlarmIsUnserviced() throws {
    let (machine, clock) = try pl031()
    defer { machine.stop() }
    var armed = clock
    let masked: () throws -> UInt64 = { try machine.number("readl \(0x0901_0018)") }
    try armed.setAlarm(atSeconds: start + 3).get()
    XCTAssertEqual(try masked(), 0)
    try machine.advance(seconds: 4)
    XCTAssertEqual(try masked(), 1)
    XCTAssertTrue(try armed.serviceInterrupt().get())
    XCTAssertEqual(try masked(), 0)
  }

  func testGoldfishKeepsSubsecondTime() throws {
    let (machine, clock) = try goldfish()
    defer { machine.stop() }
    var running = clock
    try machine.advance(nanoseconds: 1_250_000_321)
    XCTAssertEqual(try running.now().get(), WallClockTime(seconds: start + 1, nanoseconds: 250_000_321))
    try running.set(XCTUnwrap(WallClockTime(seconds: 4_102_444_800, nanoseconds: 999_999_999))).get()
    try machine.advance(nanoseconds: 2)
    XCTAssertEqual(try running.now().get(), WallClockTime(seconds: 4_102_444_801, nanoseconds: 1))
  }

  func testARestartedDriverInheritsNoAlarm() throws {
    let (machine, first) = try goldfish()
    defer { machine.stop() }
    var previous = first
    try previous.setAlarm(atSeconds: start + 5).get()
    var successor = try XCTUnwrap(
      GoldfishClock(backend: QEMURegisters(machine: machine, base: 0x10_1000, byteCount: 0x1000)))
    try machine.advance(seconds: 10)
    XCTAssertFalse(try successor.serviceInterrupt().get())
    XCTAssertEqual(try machine.number("readl \(0x10_1018)"), 0)
  }

  /// The chip keeps whatever encoding firmware chose; the emulator re-encodes
  /// the time in that encoding on every tick, so agreeing with it after a
  /// tick is agreeing on the encoding.
  func testMC146818FollowsFirmwareEncoding() throws {
    for mode in [0x00, 0x02, 0x04, 0x06] as [UInt8] {
      let (machine, clock) = try cmos()
      defer { machine.stop() }
      var running = clock
      try machine.command("outb \(0x70) \(0x0b)")
      try machine.command("outb \(0x71) \(mode)")
      // Midnight, noon and the hours around them are where 12-hour forms differ.
      for hour in [0, 1, 11, 12, 13, 23] {
        let instant = try XCTUnwrap(
          CivilTime(year: 2031, month: 12, day: 31, hour: hour, minute: 59, second: 58))
        try running.set(XCTUnwrap(WallClockTime(seconds: instant.unixSeconds))).get()
        try machine.advance(seconds: 3)
        XCTAssertEqual(
          try running.now().get().seconds, instant.unixSeconds + 3, "mode \(mode) hour \(hour)")
        let target = instant.unixSeconds + 3 + 3600 * 13
        try running.setAlarm(atSeconds: target).get()
        try machine.advance(seconds: 3600 * 13 - 1)
        if mode & 0x02 != 0 {
          XCTAssertFalse(try running.serviceInterrupt().get(), "mode \(mode) hour \(hour)")
        }
        try machine.advance(seconds: 1)
        // At the target instant the chip's own time registers, in its own
        // encoding, must read exactly what the driver programmed as the
        // alarm: that is the comparison the hardware performs.
        for (time, alarm) in [(0x00, 0x01), (0x02, 0x03), (0x04, 0x05)] {
          try machine.command("outb \(0x70) \(time)")
          let now = try machine.number("inb \(0x71)")
          try machine.command("outb \(0x70) \(alarm)")
          XCTAssertEqual(try machine.number("inb \(0x71)"), now, "mode \(mode) hour \(hour)")
        }
        try machine.advance(seconds: 1)
        // The emulator's alarm comparison takes AM/PM from the current hour
        // rather than the alarm register, so its interrupt is only
        // meaningful in 24-hour modes.
        if mode & 0x02 != 0 {
          XCTAssertTrue(try running.serviceInterrupt().get(), "mode \(mode) hour \(hour)")
        } else {
          try running.cancelAlarm().get()
        }
      }
    }
  }

  func testMC146818CenturyDecidesTheRepresentableYears() throws {
    let nextCentury = try XCTUnwrap(
      CivilTime(year: 2101, month: 2, day: 28, hour: 23, minute: 59, second: 59)
    ).unixSeconds
    do {
      let (machine, clock) = try cmos(century: 0x32)
      defer { machine.stop() }
      var running = clock
      try running.set(XCTUnwrap(WallClockTime(seconds: nextCentury))).get()
      try machine.advance(seconds: 2)
      // 2100 is not a leap year, but 2101-02-28 is followed by March either way.
      XCTAssertEqual(try running.now().get().seconds, nextCentury + 2)
    }
    do {
      let (machine, clock) = try cmos(century: nil)
      defer { machine.stop() }
      var running = clock
      XCTAssertEqual(try running.now().get().seconds, start)
      let beyond = try XCTUnwrap(WallClockTime(seconds: nextCentury))
      guard case .failure(.invalidRequest) = running.set(beyond)
      else { return XCTFail("a year the chip cannot hold was accepted") }
      XCTAssertEqual(try running.now().get().seconds, start)
    }
  }

  func testMC146818RefusesAnAlarmItsDailyComparisonWouldFireEarly() throws {
    let (machine, clock) = try cmos()
    defer { machine.stop() }
    var running = clock
    guard case .failure(.unsupported) = running.setAlarm(atSeconds: start + 86_400) else {
      return XCTFail("an alarm a day ahead was accepted")
    }
    try running.setAlarm(atSeconds: start + 86_399).get()
    try machine.advance(seconds: 86_398)
    XCTAssertFalse(try running.serviceInterrupt().get())
    try machine.advance(seconds: 2)
    XCTAssertTrue(try running.serviceInterrupt().get())
  }
}
