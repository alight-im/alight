import RealTimeClockDriver
import Synchronization
import TarwinDeviceKit
import XCTest

/// A Time and Alarm device as ACPI 6.4 section 9.18 describes one: firmware
/// that keeps local time with a zone, and two wake timers that count down
/// from when they were programmed and wake only on their own power source.
final class TimeAlarmFirmware: ClockFirmware, @unchecked Sendable {
  enum Fault {
    case invalidTime, shortTime, longTime, integerTime, month13, zone3000, badDaylight
    case dirtyPadding, dcTimerFails, setFails
  }

  var capabilities: UInt64 = 0x0f
  /// UTC, in milliseconds.
  var milliseconds: Int64
  /// How far the firmware's local time lags behind UTC; 2047 for none.
  var zone: Int16 = 2047
  var daylight: UInt8 = 0
  var onAC = true
  var fault: Fault?
  /// Seconds left, by timer; nil is disabled.
  var remaining: [Int64?] = [nil, nil]
  var policy: [UInt64] = [0xffff_ffff, 0xffff_ffff]
  var status: [UInt64] = [0, 0]
  /// Seconds spent on a timer's power source since it expired off it.
  var waited: [Int64?] = [nil, nil]
  var notifications: [UInt64] = []
  var evaluations = 0
  var lastSet: [UInt8] = []

  init(seconds: Int64) { milliseconds = seconds * 1000 }

  private func wake(_ timer: Int) {
    status[timer] |= 3
    remaining = [nil, nil]
    policy = [0xffff_ffff, 0xffff_ffff]
    waited = [nil, nil]
    notifications.append(2)
  }

  func advance(seconds: Int64) {
    for _ in 0..<seconds {
      milliseconds += 1000
      for timer in 0..<2 {
        let powered = (timer == 0) == onAC
        if let left = remaining[timer] {
          remaining[timer] = left - 1
          if left - 1 <= 0 {
            status[timer] |= 1
            if powered { wake(timer) } else { remaining[timer] = nil; waited[timer] = 0 }
          }
        } else if let spent = waited[timer], powered, policy[timer] != 0xffff_ffff {
          if UInt64(spent) >= policy[timer] { wake(timer) } else { waited[timer] = spent + 1 }
        }
      }
    }
  }

  private func timeBuffer() -> [UInt8] {
    let local = milliseconds / 1000 - (zone == 2047 ? 0 : Int64(zone) * 60)
    let civil = CivilTime(unixSeconds: local)!
    let fraction = UInt16(milliseconds % 1000)
    let zoneBits = UInt16(bitPattern: fault == .zone3000 ? 3000 : zone)
    return [
      UInt8(civil.year & 0xff), UInt8(civil.year >> 8),
      fault == .month13 ? 13 : UInt8(civil.month), UInt8(civil.day), UInt8(civil.hour),
      UInt8(civil.minute), UInt8(civil.second), fault == .invalidTime ? 0 : 1,
      UInt8(fraction & 0xff), UInt8(fraction >> 8), UInt8(zoneBits & 0xff), UInt8(zoneBits >> 8),
      fault == .badDaylight ? 4 : daylight,
      fault == .dirtyPadding ? 1 : 0, 0, 0,
    ]
  }

  func evaluate(
    _ method: String, _ arguments: [ClockFirmwareValue]
  ) -> Result<ClockFirmwareValue?, DriverError> {
    evaluations += 1
    func integer(_ index: Int) -> UInt64? {
      if arguments.count > index, case .integer(let value) = arguments[index] { value } else { nil }
    }
    switch method {
    case "_GCP": return .success(.integer(capabilities))
    case "_GRT":
      guard capabilities & 4 != 0 else { return .failure(.unsupported(method)) }
      if fault == .integerTime { return .success(.integer(0)) }
      let buffer = timeBuffer()
      if fault == .shortTime { return .success(.buffer(Array(buffer.prefix(8)))) }
      if fault == .longTime { return .success(.buffer(buffer + [0])) }
      return .success(.buffer(buffer))
    case "_SRT":
      guard case .buffer(let bytes)? = arguments.first, bytes.count == 16,
        let civil = CivilTime(
          year: Int(bytes[0]) | Int(bytes[1]) << 8, month: Int(bytes[2]), day: Int(bytes[3]),
          hour: Int(bytes[4]), minute: Int(bytes[5]), second: Int(bytes[6])),
        fault != .setFails
      else { return .success(.integer(0xffff_ffff)) }
      lastSet = bytes
      zone = Int16(bitPattern: UInt16(bytes[10]) | UInt16(bytes[11]) << 8)
      daylight = bytes[12]
      let lag = zone == 2047 ? 0 : Int64(zone) * 60
      milliseconds =
        (civil.unixSeconds + lag) * 1000 + Int64(bytes[8]) + Int64(bytes[9]) << 8
      return .success(.integer(0))
    case "_STV":
      guard let timer = integer(0), timer < 2, let value = integer(1) else {
        return .success(.integer(1))
      }
      if timer == 1, fault == .dcTimerFails { return .success(.integer(1)) }
      remaining[Int(timer)] = value == 0xffff_ffff ? nil : Int64(value)
      waited[Int(timer)] = nil
      return .success(.integer(0))
    case "_TIV":
      guard let timer = integer(0), timer < 2 else { return .success(nil) }
      return .success(.integer(remaining[Int(timer)].map(UInt64.init) ?? 0xffff_ffff))
    case "_STP":
      guard let timer = integer(0), timer < 2, let value = integer(1) else {
        return .success(.integer(1))
      }
      policy[Int(timer)] = value
      return .success(.integer(0))
    case "_TIP":
      guard let timer = integer(0), timer < 2 else { return .success(nil) }
      return .success(.integer(policy[Int(timer)]))
    case "_GWS":
      guard let timer = integer(0), timer < 2 else { return .success(nil) }
      return .success(.integer(status[Int(timer)]))
    case "_CWS":
      guard let timer = integer(0), timer < 2 else { return .success(.integer(1)) }
      status[Int(timer)] = 0
      waited[Int(timer)] = nil
      return .success(.integer(0))
    default: return .failure(.unsupported(method))
    }
  }
}

final class TimeAlarmTests: XCTestCase {
  // 2030-05-06T07:08:09Z
  private let start: Int64 = 1_904_281_689

  private func time(_ seconds: Int64, _ nanoseconds: UInt32 = 0) -> WallClockTime {
    WallClockTime(seconds: seconds, nanoseconds: nanoseconds)!
  }

  func testLocalTimeWithAZoneIsReadAsUTCAndTimeWithoutOneIsUTC() throws {
    let firmware = TimeAlarmFirmware(seconds: start)
    var clock = try ACPITimeAlarmClock(firmware: firmware)
    XCTAssertEqual(try clock.now().get(), time(start))
    // Pacific time lags UTC by eight hours, India leads it by five and a
    // half; in daylight saving time the zone itself has moved.
    for (zone, daylight) in [(480, 1), (420, 3), (-330, 0), (0, 0), (1440, 0), (-1440, 0)]
      as [(Int16, UInt8)]
    {
      firmware.zone = zone
      firmware.daylight = daylight
      XCTAssertEqual(try clock.now().get(), time(start), "zone \(zone)")
    }
    firmware.milliseconds += 250
    XCTAssertEqual(try clock.now().get(), time(start, 250_000_000))
  }

  func testTheTimeIsSetAsUTCAndReadBackByAnyReaderOfTheZone() throws {
    let firmware = TimeAlarmFirmware(seconds: start)
    firmware.zone = 480
    firmware.daylight = 1
    var clock = try ACPITimeAlarmClock(firmware: firmware)
    let leapDay = CivilTime(year: 2032, month: 2, day: 29, hour: 23, minute: 59, second: 58)!
    try clock.set(time(leapDay.unixSeconds, 730_000_000)).get()
    // What firmware holds is what was set, whoever reads it by the zone.
    XCTAssertEqual(firmware.milliseconds, leapDay.unixSeconds * 1000 + 730)
    XCTAssertEqual(try clock.now().get(), time(leapDay.unixSeconds, 730_000_000))
    firmware.advance(seconds: 3)
    XCTAssertEqual(try clock.now().get().seconds, leapDay.unixSeconds + 3)

    // A device that keeps whole seconds is given whole seconds.
    let coarse = TimeAlarmFirmware(seconds: start)
    coarse.capabilities = 0x07
    var whole = try ACPITimeAlarmClock(firmware: coarse)
    XCTAssertGreaterThan(whole.limits.resolutionNanoseconds, clock.limits.resolutionNanoseconds)
    try whole.set(time(start + 40, 999_000_000)).get()
    XCTAssertEqual(coarse.milliseconds, (start + 40) * 1000)
  }

  func testTimesTheDeviceCannotHoldAreRefused() throws {
    let firmware = TimeAlarmFirmware(seconds: start)
    var clock = try ACPITimeAlarmClock(firmware: firmware)
    let before = firmware.milliseconds
    for seconds in [clock.limits.earliestSeconds - 1, clock.limits.latestSeconds + 1, .min, .max] {
      guard case .failure = clock.set(time(seconds)) else { return XCTFail("\(seconds) was set") }
      guard case .failure = clock.setAlarm(atSeconds: seconds) else {
        return XCTFail("\(seconds) was armed")
      }
    }
    XCTAssertEqual(firmware.milliseconds, before)
    try clock.set(time(clock.limits.earliestSeconds)).get()
    XCTAssertEqual(try clock.now().get().seconds, clock.limits.earliestSeconds)
    try clock.set(time(clock.limits.latestSeconds)).get()
    XCTAssertEqual(try clock.now().get().seconds, clock.limits.latestSeconds)
  }

  func testTheAlarmFiresAtItsInstantOnEitherPowerSource() throws {
    for onAC in [true, false] {
      let firmware = TimeAlarmFirmware(seconds: start)
      firmware.onAC = onAC
      var clock = try ACPITimeAlarmClock(firmware: firmware)
      try clock.setAlarm(atSeconds: start + 90).get()
      firmware.advance(seconds: 89)
      XCTAssertEqual(firmware.notifications, [])
      XCTAssertEqual(try clock.serviceInterrupt().get(), false)
      firmware.advance(seconds: 1)
      XCTAssertEqual(firmware.notifications, [2], "on AC \(onAC)")
      XCTAssertEqual(try clock.serviceInterrupt().get(), true)
      // One alarm: nothing is left that would wake a machine going to sleep.
      XCTAssertEqual(try clock.serviceInterrupt().get(), false)
      XCTAssertEqual(firmware.status, [0, 0])
      firmware.onAC.toggle()
      firmware.advance(seconds: 600)
      XCTAssertEqual(firmware.notifications, [2])
    }
  }

  func testAnAlarmThatCameDueOnTheOtherPowerSourceWakesWhenItsOwnReturns() throws {
    // Firmware with an AC timer only on DC power when it expires.
    let firmware = TimeAlarmFirmware(seconds: start)
    firmware.capabilities = 0x05
    firmware.onAC = false
    var clock = try ACPITimeAlarmClock(firmware: firmware)
    try clock.setAlarm(atSeconds: start + 10).get()
    XCTAssertNil(firmware.remaining[1])
    firmware.advance(seconds: 60)
    XCTAssertEqual(firmware.notifications, [])
    firmware.onAC = true
    firmware.advance(seconds: 1)
    XCTAssertEqual(firmware.notifications, [2])
    XCTAssertEqual(try clock.serviceInterrupt().get(), true)
  }

  func testSettingTheTimeKeepsTheAlarmAtItsInstant() throws {
    let firmware = TimeAlarmFirmware(seconds: start)
    var clock = try ACPITimeAlarmClock(firmware: firmware)
    try clock.setAlarm(atSeconds: start + 1000).get()
    // The clock was 400 seconds slow.
    try clock.set(time(start + 400)).get()
    firmware.advance(seconds: 599)
    XCTAssertEqual(firmware.notifications, [])
    firmware.advance(seconds: 1)
    XCTAssertEqual(firmware.notifications, [2])
    XCTAssertEqual(try clock.serviceInterrupt().get(), true)

    // An alarm the corrected time has already passed is due, not lost.
    try clock.setAlarm(atSeconds: start + 2000).get()
    try clock.set(time(start + 5000)).get()
    firmware.advance(seconds: 1)
    XCTAssertEqual(firmware.notifications, [2, 2])
    XCTAssertEqual(try clock.serviceInterrupt().get(), true)

    // With nothing armed, setting the time arms nothing.
    try clock.set(time(start)).get()
    XCTAssertEqual(firmware.remaining, [nil, nil])
  }

  func testAlarmsThatAreNotAheadOrTooFarAheadAreRefusedAndLeaveTheArmedOneAlone() throws {
    let firmware = TimeAlarmFirmware(seconds: start)
    var clock = try ACPITimeAlarmClock(firmware: firmware)
    try clock.setAlarm(atSeconds: start + 50).get()
    let horizon = try XCTUnwrap(clock.limits.alarmHorizonSeconds)
    for seconds in [start, start - 1, start + horizon, start + horizon + 77] {
      guard case .failure = clock.setAlarm(atSeconds: seconds) else {
        return XCTFail("\(seconds) was armed")
      }
    }
    try clock.setAlarm(atSeconds: start + horizon - 1).get()
    try clock.setAlarm(atSeconds: start + 50).get()
    firmware.advance(seconds: 50)
    XCTAssertEqual(try clock.serviceInterrupt().get(), true)
  }

  func testCancellingAndRestartingLeaveNothingArmed() throws {
    let firmware = TimeAlarmFirmware(seconds: start)
    var clock = try ACPITimeAlarmClock(firmware: firmware)
    try clock.setAlarm(atSeconds: start + 5).get()
    try clock.cancelAlarm().get()
    firmware.advance(seconds: 10)
    XCTAssertEqual(firmware.notifications, [])
    XCTAssertEqual(try clock.serviceInterrupt().get(), false)

    try clock.setAlarm(atSeconds: start + 20).get()
    var successor = try ACPITimeAlarmClock(firmware: firmware)
    firmware.advance(seconds: 30)
    XCTAssertEqual(firmware.notifications, [])
    XCTAssertEqual(try successor.serviceInterrupt().get(), false)

    // A timer another system left expired is cleared, and is nobody's alarm.
    firmware.status = [3, 1]
    var later = try ACPITimeAlarmClock(firmware: firmware)
    XCTAssertEqual(firmware.status, [0, 0])
    firmware.status = [1, 0]
    XCTAssertEqual(try later.serviceInterrupt().get(), false)
    XCTAssertEqual(firmware.status, [0, 0])
  }

  func testADeviceWithoutTimeIsNoClockAndOneWithoutTimersOffersNoAlarm() throws {
    let timersOnly = TimeAlarmFirmware(seconds: start)
    timersOnly.capabilities = 0x03
    XCTAssertThrowsError(try ACPITimeAlarmClock(firmware: timersOnly))

    let timeOnly = TimeAlarmFirmware(seconds: start)
    timeOnly.capabilities = 0x04
    var clock = try ACPITimeAlarmClock(firmware: timeOnly)
    XCTAssertFalse(clock.hasAlarm)
    XCTAssertEqual(try clock.now().get(), time(start))
    guard case .failure = clock.setAlarm(atSeconds: start + 5) else {
      return XCTFail("armed a timer firmware does not have")
    }
    XCTAssertEqual(try clock.serviceInterrupt().get(), false)
    try clock.cancelAlarm().get()
    XCTAssertEqual(timeOnly.remaining, [nil, nil])
  }

  func testWhatFirmwareGetsWrongIsAnErrorNeverATime() throws {
    for fault in [
      .invalidTime, .shortTime, .longTime, .integerTime, .month13, .zone3000, .badDaylight,
      .dirtyPadding,
    ] as [TimeAlarmFirmware.Fault]
    {
      let firmware = TimeAlarmFirmware(seconds: start)
      var clock = try ACPITimeAlarmClock(firmware: firmware)
      firmware.fault = fault
      guard case .failure = clock.now() else { return XCTFail("\(fault) gave a time") }
      // An alarm cannot be placed against a time nobody knows.
      guard case .failure = clock.setAlarm(atSeconds: start + 5) else {
        return XCTFail("\(fault) armed an alarm")
      }
      XCTAssertEqual(firmware.remaining, [nil, nil])
    }

    let firmware = TimeAlarmFirmware(seconds: start)
    var clock = try ACPITimeAlarmClock(firmware: firmware)
    firmware.fault = .setFails
    guard case .failure = clock.set(time(start + 9)) else { return XCTFail("set succeeded") }
    XCTAssertEqual(firmware.milliseconds, start * 1000)
  }

  func testAnAlarmOnlyOneTimerTookIsNotLeftArmed() throws {
    let firmware = TimeAlarmFirmware(seconds: start)
    var clock = try ACPITimeAlarmClock(firmware: firmware)
    firmware.fault = .dcTimerFails
    guard case .failure = clock.setAlarm(atSeconds: start + 5) else {
      return XCTFail("armed half an alarm")
    }
    XCTAssertNil(firmware.remaining[0])
    firmware.fault = nil
    firmware.advance(seconds: 10)
    XCTAssertEqual(firmware.notifications, [])

    // The same when the time is set under an armed alarm.
    try clock.setAlarm(atSeconds: start + 100).get()
    firmware.fault = .dcTimerFails
    guard case .failure = clock.set(time(start + 50)) else { return XCTFail("set succeeded") }
    firmware.fault = nil
    XCTAssertNil(firmware.remaining[0])
    XCTAssertEqual(try clock.serviceInterrupt().get(), false)
  }

  // MARK: The driver

  struct Slot: ClockSlot {
    var firmware: TimeAlarmFirmware?
    func registers(_ slot: DeviceSlotHandle) -> Result<any MmioRegisterBackend, DriverError> {
      .failure(.invalidRequest("slot has no register range"))
    }
    func ports(_ slot: DeviceSlotHandle) -> Result<ClockPortBlock, DriverError> {
      .failure(.invalidRequest("slot has no port block"))
    }
    func interrupt(_ slot: DeviceSlotHandle) -> Result<InterruptSource?, DriverError> {
      .failure(.invalidRequest("slot has no interrupt"))
    }
    func firmware(_ slot: DeviceSlotHandle) -> Result<any ClockFirmware, DriverError> {
      firmware.map { .success($0) } ?? .failure(.invalidRequest("slot grants no firmware"))
    }
  }

  private struct Bench {
    let firmware: TimeAlarmFirmware
    let manager = DriverTests.Manager(properties: ["acpi.hid": .string("ACPI000E")])
    let driver: RealTimeClockDeviceDriver
    init(firmware: TimeAlarmFirmware) {
      self.firmware = firmware
      driver = RealTimeClockDeviceDriver(slot: Slot(firmware: firmware), port: 70, key: 71)
    }
    func start() async throws -> RealTimeClockEndpoint {
      guard case .accept = await driver.probe(node: manager.info) else {
        throw DriverError.unsupported("the driver declined its own node")
      }
      try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
      return try XCTUnwrap(manager.endpoint)
    }
    /// What the platform does with firmware's notifications.
    func deliver() {
      let pending = firmware.notifications
      firmware.notifications = []
      for value in pending { driver.firmwareNotified(value) }
    }
  }

  func testTheDriverServesTheTimeServiceAndCarriesTheWakeNotificationToIt() async throws {
    let bench = Bench(firmware: TimeAlarmFirmware(seconds: start))
    let clock = try await bench.start()
    XCTAssertEqual(bench.manager.registered?.family, "RealTimeClock")
    XCTAssertEqual(bench.manager.properties["power.wakeCapable"], .bool(true))
    XCTAssertEqual(try clock.now().get().seconds, start)

    let calls = Mutex(0)
    clock.setAlarmHandler { calls.withLock { $0 += 1 } }
    try clock.setAlarm(atSeconds: start + 10).get()
    // Nothing but the wake notification is an alarm, and it is one only
    // when a timer has expired.
    for value in [0, 1, 2, 0x80, 0x81] as [UInt64] { bench.driver.firmwareNotified(value) }
    XCTAssertEqual(calls.withLock { $0 }, 0)
    bench.firmware.advance(seconds: 10)
    bench.deliver()
    bench.driver.firmwareNotified(2)
    // The interrupt path is not this clock's.
    bench.driver.interruptDelivered()
    XCTAssertEqual(calls.withLock { $0 }, 1)
    XCTAssertEqual(clock.alarmsFired, 1)
  }

  func testTheDriverPublishesTheTimerSleepReachFirmwareDeclared() async throws {
    let firmware = TimeAlarmFirmware(seconds: start)
    // Both timers and the clock, expiration status in S4/S5, AC wake from
    // S5 and DC wake from S4. Bits beyond what ACPI defines are noise, not
    // facts a client may act on.
    firmware.capabilities = 0x07 | (1 << 4) | (1 << 6) | (1 << 7) | (1 << 9)
    let bench = Bench(firmware: firmware)
    _ = try await bench.start()
    XCTAssertEqual(bench.manager.properties["acpi.timeAlarmCapabilities"], .u64(0xd7))
    let published = ACPITimeAlarmClock.Capabilities(rawValue: 0xd7)
    XCTAssertTrue(published.contains(.expiredStatusValidInS4OrS5))
    XCTAssertTrue(published.contains(.acWakeFromS5))
    XCTAssertTrue(published.contains(.dcWakeFromS4))
    XCTAssertFalse(published.contains(.acWakeFromS4))
    XCTAssertFalse(published.contains(.dcWakeFromS5))
  }

  func testAnAlarmThatWokeTheMachineIsSeenOnResumeEvenWithoutItsNotification() async throws {
    let bench = Bench(firmware: TimeAlarmFirmware(seconds: start))
    let clock = try await bench.start()
    let calls = Mutex(0)
    clock.setAlarmHandler { calls.withLock { $0 += 1 } }
    try clock.setAlarm(atSeconds: start + 30).get()
    try await bench.driver.suspend(target: .off).get()
    guard case .failure = clock.now() else { return XCTFail("served while suspended") }
    bench.firmware.advance(seconds: 45)
    bench.firmware.notifications = []
    try await bench.driver.resume().get()
    XCTAssertEqual(calls.withLock { $0 }, 1)
    XCTAssertEqual(try clock.now().get().seconds, start + 45)
    // The notification arriving late does not make a second alarm.
    bench.driver.firmwareNotified(2)
    XCTAssertEqual(calls.withLock { $0 }, 1)

    // A resume with no alarm due reports none.
    try await bench.driver.suspend(target: .off).get()
    try await bench.driver.resume().get()
    XCTAssertEqual(calls.withLock { $0 }, 1)
  }

  func testUnbindingDisarmsTheTimersAndShutdownKeepsThem() async throws {
    let unbound = Bench(firmware: TimeAlarmFirmware(seconds: start))
    try await unbound.start().setAlarm(atSeconds: start + 30).get()
    try await unbound.driver.stop(reason: .unbind).get()
    XCTAssertEqual(unbound.firmware.remaining, [nil, nil])

    let down = Bench(firmware: TimeAlarmFirmware(seconds: start))
    try await down.start().setAlarm(atSeconds: start + 30).get()
    try await down.driver.stop(reason: .shutdown).get()
    down.firmware.advance(seconds: 30)
    XCTAssertEqual(down.firmware.notifications, [2])
    // Nobody is listening any more.
    down.driver.firmwareNotified(2)
  }

  func testStartFailsClosedOnFirmwareThatIsNoClock() async throws {
    let noSlot = RealTimeClockDeviceDriver(slot: Slot(firmware: nil), port: 70, key: 71)
    let manager = DriverTests.Manager(properties: ["acpi.hid": .string("ACPI000E")])
    guard case .failure = await noSlot.start(context: DriverContext(backend: manager), restart: nil)
    else { return XCTFail("started without firmware") }
    XCTAssertNil(manager.registered)

    let timersOnly = TimeAlarmFirmware(seconds: start)
    timersOnly.capabilities = 0x03
    let bench = Bench(firmware: timersOnly)
    guard
      case .failure = await bench.driver.start(
        context: DriverContext(backend: bench.manager), restart: nil)
    else { return XCTFail("started a device that keeps no time") }
    XCTAssertNil(bench.manager.registered)

    // Time without timers: a clock that cannot wake.
    let timeOnly = TimeAlarmFirmware(seconds: start)
    timeOnly.capabilities = 0x04
    let plain = Bench(firmware: timeOnly)
    let clock = try await plain.start()
    XCTAssertEqual(plain.manager.properties["power.wakeCapable"], .bool(false))
    guard case .failure = clock.setAlarm(atSeconds: start + 5) else {
      return XCTFail("armed without timers")
    }
  }

  func testACompatibleIdentityIsAlsoThisClockAndTheManifestNamesIt() async throws {
    let driver = RealTimeClockDeviceDriver(slot: Slot(firmware: nil), port: 1, key: 2)
    for properties in [
      ["acpi.hid": .string("ACPI000E")],
      ["acpi.hid": .string("VEND0001"), "acpi.cid": .string("ACPI000E")],
    ] as [[String: PropertyValue]] {
      let manager = DriverTests.Manager(properties: properties)
      guard case .accept = await driver.probe(node: manager.info) else {
        return XCTFail("declined \(properties)")
      }
      XCTAssertTrue(
        RealTimeClockDeviceDriver.manifestEntry.matchDictionaries.contains {
          $0.matches(properties)
        }, "\(properties)")
    }
  }

  /// The benchmark: what an operation asks of firmware does not grow with
  /// how many alarms and time settings came before it.
  func testFirmwareWorkPerOperationStaysFlat() throws {
    let firmware = TimeAlarmFirmware(seconds: start)
    var clock = try ACPITimeAlarmClock(firmware: firmware)
    func cost(_ round: Int64) throws -> [Int] {
      var costs: [Int] = []
      var mark = firmware.evaluations
      func lap() {
        costs.append(firmware.evaluations - mark)
        mark = firmware.evaluations
      }
      let now = try clock.now().get().seconds
      lap()
      try clock.setAlarm(atSeconds: now + 5 + round % 7).get()
      lap()
      try clock.set(time(now + 1)).get()
      lap()
      firmware.advance(seconds: 20)
      XCTAssertEqual(try clock.serviceInterrupt().get(), true)
      lap()
      _ = try clock.serviceInterrupt().get()
      lap()
      return costs
    }
    let first = try cost(0)
    for round in 1..<20_000 { _ = try cost(Int64(round)) }
    XCTAssertEqual(try cost(20_000), first)
    XCTAssertEqual(firmware.notifications.count, 20_001)
  }
}
