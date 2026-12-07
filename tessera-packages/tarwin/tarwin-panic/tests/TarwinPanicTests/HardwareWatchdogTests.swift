import XCTest

@testable import TarwinPanic

/// The Arm generic watchdog and the SoC watchdog, each against a model of
/// the hardware that counts on a clock the test advances. What is asserted
/// is when the modelled machine resets, not which registers were written.
final class HardwareWatchdogTests: XCTestCase {
  // MARK: Arm generic watchdog model

  final class GenericChip {
    let hertz: UInt64
    let revision: UInt32
    var ticks: UInt64 = 0
    var enabled = false
    var firstExpiry = false
    var secondExpiry = false
    var offset: UInt64 = 0
    var compare: UInt64 = 0
    var resetAtNanoseconds: UInt64?
    /// Something else holds the enable bit low.
    var enableStuckLow = false
    var enableStuckHigh = false
    /// A broken register leaves the corresponding offset half unchanged.
    var offsetLowWriteBroken = false
    var offsetHighWriteBroken = false

    init(hertz: UInt64, revision: UInt32 = 1) {
      self.hertz = hertz
      self.revision = revision
    }
    func reload() {
      compare = ticks + offset
      firstExpiry = false
      secondExpiry = false
    }
    func advance(toNanoseconds time: UInt64) {
      let target = time / 1_000_000_000 * hertz + time % 1_000_000_000 * hertz / 1_000_000_000
      while enabled, resetAtNanoseconds == nil, compare <= target {
        ticks = compare
        if firstExpiry {
          secondExpiry = true
          resetAtNanoseconds = ticks / hertz * 1_000_000_000 + ticks % hertz * 1_000_000_000 / hertz
        } else {
          firstExpiry = true
          compare = ticks + offset
        }
      }
      ticks = max(ticks, target)
    }
  }
  static let controlFrame: UInt64 = 0x2a44_0000
  static let refreshFrame: UInt64 = 0x2a45_0000

  struct GenericBus: WatchdogRegisterIO {
    let chip: GenericChip
    mutating func read(space: UInt8, address: UInt64, width: UInt8) -> UInt32 {
      XCTAssertEqual(space, 0)
      XCTAssertEqual(width, 4)
      switch address {
      case HardwareWatchdogTests.controlFrame:
        return (chip.enabled ? 1 : 0) | (chip.firstExpiry ? 2 : 0) | (chip.secondExpiry ? 4 : 0)
      case HardwareWatchdogTests.controlFrame + 0x8: return UInt32(truncatingIfNeeded: chip.offset)
      case HardwareWatchdogTests.controlFrame + 0xc:
        return chip.revision >= 1 ? UInt32(truncatingIfNeeded: chip.offset >> 32) : 0
      case HardwareWatchdogTests.controlFrame + 0xfcc: return chip.revision << 16 | 0x43b
      default: return 0
      }
    }
    mutating func write(space: UInt8, address: UInt64, width: UInt8, _ value: UInt32) {
      XCTAssertEqual(space, 0)
      XCTAssertEqual(width, 4)
      switch address {
      case HardwareWatchdogTests.refreshFrame: chip.reload()
      case HardwareWatchdogTests.controlFrame:
        chip.enabled = (value & 1 != 0 && !chip.enableStuckLow) || chip.enableStuckHigh
        chip.reload()
      case HardwareWatchdogTests.controlFrame + 0x8:
        if !chip.offsetLowWriteBroken {
          chip.offset = chip.offset & ~0xffff_ffff | UInt64(value)
          chip.reload()
        }
      case HardwareWatchdogTests.controlFrame + 0xc:
        guard chip.revision >= 1 else { return }
        if !chip.offsetHighWriteBroken {
          chip.offset = chip.offset & 0xffff_ffff | UInt64(value & 0xffff) << 32
          chip.reload()
        }
      default: XCTFail("write outside the watchdog's registers")
      }
    }
  }

  private func generic(_ chip: GenericChip) -> GenericWatchdog<GenericBus>? {
    GenericWatchdog(
      io: GenericBus(chip: chip), controlFrame: Self.controlFrame, refreshFrame: Self.refreshFrame,
      counterHertz: UInt32(chip.hertz))
  }

  private let second: UInt64 = 1_000_000_000

  func testGenericWatchdogResetsAnUnservicedMachineAtTheTimeoutAndNotBefore() throws {
    for hertz in [62_500_000, 24_000_000, 1_000_000_007] as [UInt64] {
      let chip = GenericChip(hertz: hertz)
      var watchdog = generic(chip)!
      XCTAssertTrue(watchdog.start(timeoutNanoseconds: 30 * second))
      chip.advance(toNanoseconds: 30 * second - 1_000)
      XCTAssertNil(chip.resetAtNanoseconds, "reset before the timeout at \(hertz) Hz")
      chip.advance(toNanoseconds: 31 * second)
      let reset = try XCTUnwrap(chip.resetAtNanoseconds)
      XCTAssertGreaterThanOrEqual(reset, 30 * second - 1_000)
      XCTAssertLessThan(reset, 30 * second + 1_000_000)
    }
  }

  func testGenericWatchdogServicedInTimeNeverResets() throws {
    let chip = GenericChip(hertz: 62_500_000)
    var watchdog = generic(chip)!
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: 30 * second))
    var now: UInt64 = 0
    for _ in 0..<40 {
      now += 29 * second
      chip.advance(toNanoseconds: now)
      XCTAssertTrue(watchdog.service())
    }
    XCTAssertNil(chip.resetAtNanoseconds)
    // And the countdown restarts from the last service, not from the start.
    chip.advance(toNanoseconds: now + 30 * second - 1_000)
    XCTAssertNil(chip.resetAtNanoseconds)
    chip.advance(toNanoseconds: now + 31 * second)
    XCTAssertNotNil(chip.resetAtNanoseconds)
  }

  func testGenericWatchdogStoppedForSuspendDoesNotCountAndRestartsInFull() throws {
    let chip = GenericChip(hertz: 62_500_000)
    var watchdog = generic(chip)!
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: 30 * second))
    chip.advance(toNanoseconds: 20 * second)
    XCTAssertTrue(watchdog.stop())
    chip.advance(toNanoseconds: 10_000 * second)
    XCTAssertNil(chip.resetAtNanoseconds)
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: 30 * second))
    chip.advance(toNanoseconds: 10_029 * second)
    XCTAssertNil(chip.resetAtNanoseconds)
    chip.advance(toNanoseconds: 10_031 * second)
    XCTAssertNotNil(chip.resetAtNanoseconds)
  }

  func testGenericWatchdogRefusesWhatTheHardwareCannotCount() throws {
    // The first architecture revision holds a 32-bit offset: at 1 GHz that
    // is a little over four seconds per expiry.
    let narrow = GenericChip(hertz: 1_000_000_000, revision: 0)
    var watchdog = generic(narrow)!
    XCTAssertLessThan(watchdog.maximumTimeoutNanoseconds, 30 * second)
    XCTAssertFalse(watchdog.start(timeoutNanoseconds: 30 * second))
    XCTAssertFalse(narrow.enabled)
    let unusable = WatchdogServicer(hardware: watchdog) == nil
    XCTAssertTrue(unusable)
    // The second revision counts the same timeout on the same clock.
    let wide = GenericChip(hertz: 1_000_000_000, revision: 1)
    var wider = generic(wide)!
    XCTAssertTrue(wider.start(timeoutNanoseconds: 30 * second))
    wide.advance(toNanoseconds: 30 * second - 1)
    XCTAssertNil(wide.resetAtNanoseconds)
    // Whatever it accepts it can count; whatever exceeds the maximum it refuses.
    let most = wider.maximumTimeoutNanoseconds
    XCTAssertTrue(wider.start(timeoutNanoseconds: most))
    if most < .max { XCTAssertFalse(wider.start(timeoutNanoseconds: most + 2)) }
    XCTAssertFalse(wider.start(timeoutNanoseconds: 0))
  }

  func testGenericWatchdogRefusesAnUnknownRevisionOrClock() {
    XCTAssertTrue(generic(GenericChip(hertz: 62_500_000, revision: 2)) == nil)
    XCTAssertTrue(
      GenericWatchdog(
        io: GenericBus(chip: GenericChip(hertz: 1)), controlFrame: Self.controlFrame,
        refreshFrame: Self.refreshFrame, counterHertz: 0) == nil)
  }

  func testGenericWatchdogBelievesTheOffsetItReadsBack() throws {
    // A low half that ignores writes is caught before the watchdog is armed.
    let low = GenericChip(hertz: 1_000_000_000, revision: 1)
    low.offsetLowWriteBroken = true
    var lowWatchdog = generic(low)!
    XCTAssertFalse(lowWatchdog.start(timeoutNanoseconds: 30 * second))
    XCTAssertFalse(low.enabled)
    // The 48-bit revision must prove its high half too; a zero that stayed
    // behind would otherwise make a long timeout a much shorter one.
    let high = GenericChip(hertz: 1_000_000_000, revision: 1)
    high.offsetHighWriteBroken = true
    var highWatchdog = generic(high)!
    XCTAssertFalse(highWatchdog.start(timeoutNanoseconds: 30 * second))
    XCTAssertFalse(high.enabled)
    // Same hardware with working registers: the proof does not keep a valid
    // timeout from arming.
    let working = GenericChip(hertz: 1_000_000_000, revision: 1)
    var workingWatchdog = generic(working)!
    XCTAssertTrue(workingWatchdog.start(timeoutNanoseconds: 30 * second))
    XCTAssertTrue(working.enabled)
    working.advance(toNanoseconds: 31 * second)
    XCTAssertNotNil(working.resetAtNanoseconds)
  }

  func testGenericWatchdogBelievesTheEnableBitItReadsBack() throws {
    let chip = GenericChip(hertz: 62_500_000)
    chip.enableStuckLow = true
    var watchdog = generic(chip)!
    XCTAssertFalse(watchdog.start(timeoutNanoseconds: 30 * second))
    chip.enableStuckLow = false
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: 30 * second))
    // Disabled behind the kernel's back: a service must not report success.
    chip.enabled = false
    XCTAssertFalse(watchdog.service())
    chip.enabled = true
    chip.enableStuckHigh = true
    XCTAssertFalse(watchdog.stop())
  }

  func testGenericWatchdogDoesNotProgramTheOffsetWhileStillRunning() throws {
    let chip = GenericChip(hertz: 62_500_000)
    chip.enabled = true
    chip.enableStuckHigh = true
    chip.reload()
    var watchdog = generic(chip)!
    XCTAssertFalse(watchdog.start(timeoutNanoseconds: 30 * second))
    XCTAssertEqual(chip.offset, 0, "a live watchdog accepted new timeout evidence")
    // Once the hardware can really be stopped the same driver may arm it.
    chip.enableStuckHigh = false
    chip.enabled = false
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: 30 * second))
    XCTAssertNotEqual(chip.offset, 0)
  }

  func testGenericWatchdogReportsAResetOfThePreviousBootOnce() throws {
    let chip = GenericChip(hertz: 62_500_000)
    var first = generic(chip)!
    XCTAssertFalse(first.takeWatchdogResetIndication())
    XCTAssertTrue(first.start(timeoutNanoseconds: 30 * second))
    chip.advance(toNanoseconds: 40 * second)
    XCTAssertNotNil(chip.resetAtNanoseconds)
    // The next boot finds the second expiry still signalled.
    chip.resetAtNanoseconds = nil
    var next = generic(chip)!
    XCTAssertTrue(next.start(timeoutNanoseconds: 30 * second))
    XCTAssertTrue(next.takeWatchdogResetIndication())
    XCTAssertFalse(next.takeWatchdogResetIndication())
    // Taking the watchdog over cleared it for the boot after.
    var later = generic(chip)!
    XCTAssertFalse(later.takeWatchdogResetIndication())
  }

  // MARK: SoC watchdog model

  final class SoCChip {
    let hertz: UInt64
    var parameters: UInt32
    var periods: [UInt64]
    var type: UInt32 = 0x4457_0120
    var counterReset: UInt32 = 0xffff_ffff
    var userTimeoutMaximum: UInt32 = 0xffff_ffff
    var initialUserTimeoutMaximum: UInt32 = 0xffff_ffff
    var canDisable = false
    var fixedSelection: UInt32?
    /// The timeout register's high nibble does not take writes even though
    /// the parameter register promises a dual-timeout instance.
    var initialSelectionBroken = false
    var control: UInt32 = 0
    /// The exact timeout-range register evidence. Bits outside the fields
    /// the instance implements are reserved and read zero.
    var selection: UInt32 = 0
    /// The period in force: latched at each restart.
    var active: UInt32 = 0
    var remaining: UInt64
    var interruptPending = false
    var nowNanoseconds: UInt64 = 0
    var resetAtNanoseconds: UInt64?
    var writesBeforeIdentification = 0
    var identified = false

    init(hertz: UInt64, parameters: UInt32 = 1 << 6, periods: [UInt64]? = nil) {
      self.hertz = hertz
      self.parameters = parameters
      self.periods = periods ?? (0..<16).map { 1 << UInt64(16 + $0) }
      remaining = self.periods[0]
    }
    var dualTimeout: Bool { parameters & (1 << 2) != 0 }
    var interruptFirst: Bool { control & 2 != 0 }
    func restart() {
      active = selection & 0xf
      let count = periods[Int(active)]
      let modulus = UInt64(counterReset) + 1
      remaining = count % modulus
      interruptPending = false
    }
    func advance(toNanoseconds time: UInt64) {
      var ticks = (time - nowNanoseconds) / 1_000_000_000 * hertz
        + (time - nowNanoseconds) % 1_000_000_000 * hertz / 1_000_000_000
      nowNanoseconds = time
      guard control & 1 != 0, resetAtNanoseconds == nil else { return }
      if remaining == 0 {
        resetAtNanoseconds = time
        return
      }
      while ticks >= remaining {
        ticks -= remaining
        if interruptFirst && !interruptPending {
          interruptPending = true
          remaining = periods[Int(active)] % (UInt64(counterReset) + 1)
        } else {
          resetAtNanoseconds = time - ticks * 1_000_000_000 / hertz
          return
        }
      }
      remaining -= ticks
    }
  }
  static let socBase: UInt64 = 0x1307_0000

  struct SoCBus: WatchdogRegisterIO {
    let chip: SoCChip
    mutating func read(space: UInt8, address: UInt64, width: UInt8) -> UInt32 {
      XCTAssertEqual(space, 0)
      XCTAssertEqual(width, 4)
      switch address - HardwareWatchdogTests.socBase {
      case 0x00: return chip.control
      case 0x04: return chip.selection
      case 0xe4: return chip.userTimeoutMaximum
      case 0xe8: return chip.initialUserTimeoutMaximum
      case 0xf0: return chip.counterReset
      case 0xf4: return chip.parameters
      case 0xfc:
        chip.identified = true
        return chip.type
      default: return 0
      }
    }
    mutating func write(space: UInt8, address: UInt64, width: UInt8, _ value: UInt32) {
      XCTAssertEqual(space, 0)
      XCTAssertEqual(width, 4)
      if !chip.identified { chip.writesBeforeIdentification += 1 }
      switch address - HardwareWatchdogTests.socBase {
      case 0x00:
        var next = value
        if chip.control & 1 != 0 && !chip.canDisable { next |= 1 }
        // A response fixed when the SoC was built ignores the write.
        if chip.parameters & (1 << 3) != 0 {
          next = next & ~2 | (chip.parameters & 2)
        }
        chip.control = next
      case 0x04:
        if let fixed = chip.fixedSelection {
          chip.selection = fixed
        } else if chip.dualTimeout {
          let initial = chip.initialSelectionBroken ? chip.selection & 0xf0 : value & 0xf0
          chip.selection = (value & 0xf) | initial
        } else {
          chip.selection = value & 0xf
        }
      case 0x0c: if value == 0x76 { chip.restart() }
      default: XCTFail("write outside the watchdog's registers")
      }
    }
  }

  private func soc(
    _ chip: SoCChip, periods: SoCWatchdogPeriods? = nil,
    initialPeriods: SoCWatchdogPeriods? = nil
  ) -> SoCWatchdog<SoCBus>? {
    SoCWatchdog(
      io: SoCBus(chip: chip), base: Self.socBase, clockHertz: UInt32(chip.hertz), periods: periods,
      initialPeriods: initialPeriods)
  }

  /// The shortest time the modelled chip can count that is at least `timeout`.
  private func nextPeriod(_ chip: SoCChip, atLeast timeout: UInt64, doubled: Bool = false) -> UInt64 {
    chip.periods.map { $0 * (doubled ? 2 : 1) * 1_000_000_000 / chip.hertz }
      .filter { $0 >= timeout }.min()!
  }

  func testSoCWatchdogResetsAnUnservicedMachineAfterTheTimeoutAtTheNextPeriod() throws {
    for hertz in [24_000_000, 50_000_000, 1_000_000, 32_768] as [UInt64] {
      let chip = SoCChip(hertz: hertz)
      var watchdog = soc(chip)!
      guard watchdog.maximumTimeoutNanoseconds >= 30 * second else {
        XCTAssertFalse(watchdog.start(timeoutNanoseconds: 30 * second))
        continue
      }
      XCTAssertTrue(watchdog.start(timeoutNanoseconds: 30 * second))
      chip.advance(toNanoseconds: 30 * second - 1)
      XCTAssertNil(chip.resetAtNanoseconds, "reset before the timeout at \(hertz) Hz")
      let expected = nextPeriod(chip, atLeast: 30 * second)
      chip.advance(toNanoseconds: expected + second)
      let reset = try XCTUnwrap(chip.resetAtNanoseconds)
      // To within one tick of the watchdog's clock.
      let tick = second / hertz + 1
      XCTAssertGreaterThanOrEqual(reset + tick, expected)
      XCTAssertLessThanOrEqual(reset, expected + tick)
    }
  }

  func testSoCWatchdogServicedInTimeNeverResets() throws {
    let chip = SoCChip(hertz: 24_000_000)
    var watchdog = soc(chip)!
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: 30 * second))
    var now: UInt64 = 0
    for _ in 0..<40 {
      now += 29 * second
      chip.advance(toNanoseconds: now)
      XCTAssertTrue(watchdog.service())
    }
    XCTAssertNil(chip.resetAtNanoseconds)
    chip.advance(toNanoseconds: now + nextPeriod(chip, atLeast: 30 * second) + second)
    XCTAssertNotNil(chip.resetAtNanoseconds)
  }

  func testSoCWatchdogThatAlwaysInterruptsFirstStillResetsNoEarlierThanAsked() throws {
    // Response fixed at build time to "interrupt, then reset".
    let chip = SoCChip(hertz: 24_000_000, parameters: 1 << 6 | 1 << 3 | 1 << 1)
    chip.control = 2
    var watchdog = soc(chip)!
    XCTAssertTrue(watchdog.resetsOnSecondExpiry)
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: 30 * second))
    chip.advance(toNanoseconds: 30 * second - 1)
    XCTAssertNil(chip.resetAtNanoseconds)
    let expected = nextPeriod(chip, atLeast: 30 * second, doubled: true)
    chip.advance(toNanoseconds: expected + second)
    let reset = try XCTUnwrap(chip.resetAtNanoseconds)
    XCTAssertLessThanOrEqual(reset, expected + 1_000)
    // It uses the doubling: a clock whose longest single period is short
    // of the timeout is still accepted when two periods cover it.
    let fast = SoCChip(hertz: 100_000_000, parameters: 1 << 6 | 1 << 3 | 1 << 1)
    fast.control = 2
    var doubled = soc(fast)!
    XCTAssertTrue(doubled.start(timeoutNanoseconds: 30 * second))
    fast.advance(toNanoseconds: 30 * second - 1)
    XCTAssertNil(fast.resetAtNanoseconds)
    let single = SoCChip(hertz: 100_000_000)
    var direct = soc(single)!
    XCTAssertFalse(direct.start(timeoutNanoseconds: 30 * second))
  }

  func testSoCWatchdogWhoseDirectResetResponseIsFixedDoesNotDoubleThePeriod() {
    // Response fixed at build time to reset directly even though firmware
    // left the interrupt-first bit set in the control register.
    let chip = SoCChip(hertz: 24_000_000, parameters: 1 << 6 | 1 << 3)
    chip.control = 2
    var watchdog = soc(chip)!
    XCTAssertFalse(watchdog.resetsOnSecondExpiry)
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: 30 * second))
    let expected = nextPeriod(chip, atLeast: 30 * second)
    chip.advance(toNanoseconds: expected + 1_000)
    XCTAssertNotNil(chip.resetAtNanoseconds, "a fixed direct response reset a whole period late")
  }

  func testSoCWatchdogLeftInInterruptFirstModeByFirmwareIsPutInResetMode() throws {
    let chip = SoCChip(hertz: 24_000_000)
    chip.control = 2 | 0x1c  // interrupt first, and a reset pulse length to keep
    var watchdog = soc(chip)!
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: 30 * second))
    XCTAssertEqual(chip.control & 0x1c, 0x1c, "unrelated control bits were lost")
    let expected = nextPeriod(chip, atLeast: 30 * second)
    chip.advance(toNanoseconds: expected + 1_000)
    XCTAssertNotNil(chip.resetAtNanoseconds, "the reset would have come a whole period late")
  }

  func testSoCWatchdogUsesTheFirmwareDescribedPeriodsOfACustomInstance() throws {
    // Not the fixed table, and not in increasing order.
    let ticks: [UInt64] = [
      900_000_000, 1_000, 2_000_000_000, 650_000_000, 3_000, 4_000, 5_000, 6_000, 7_000, 8_000,
      9_000, 10_000, 11_000, 12_000, 13_000, 740_000_000,
    ]
    let chip = SoCChip(hertz: 24_000_000, parameters: 0, periods: ticks)
    XCTAssertTrue(soc(chip) == nil, "a custom instance without its table must be refused")
    XCTAssertTrue(SoCWatchdogPeriods({ $0 == 7 ? 0 : 1 }) == nil)
    let table = try XCTUnwrap(SoCWatchdogPeriods { UInt32(ticks[$0]) })
    var watchdog = soc(chip, periods: table)!
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: 30 * second))
    chip.advance(toNanoseconds: 30 * second - 1)
    XCTAssertNil(chip.resetAtNanoseconds)
    // 740,000,000 ticks at 24 MHz is the shortest period of at least 30 s.
    let expected = nextPeriod(chip, atLeast: 30 * second)
    chip.advance(toNanoseconds: expected + 1_000)
    XCTAssertNotNil(chip.resetAtNanoseconds)
  }

  func testSoCWatchdogRequiresExactCustomPeriodEvidence() throws {
    // A custom dual-timeout instance has separate initial and restart
    // tables. The fields are independent, so the shortest covering initial
    // index need not be the shortest covering restart index.
    let restartTicks: [UInt64] = [
      900_000_000, 1_000, 2_000_000_000, 650_000_000, 3_000, 4_000, 5_000, 6_000, 7_000, 8_000,
      9_000, 10_000, 11_000, 12_000, 13_000, 740_000_000,
    ]
    var initialTicks = restartTicks
    initialTicks[0] = 750_000_000
    initialTicks[15] = 800_000_000
    let restart = try XCTUnwrap(SoCWatchdogPeriods { UInt32(restartTicks[$0]) })
    let initial = try XCTUnwrap(SoCWatchdogPeriods { UInt32(initialTicks[$0]) })
    let chip = SoCChip(hertz: 24_000_000, parameters: 1 << 2, periods: restartTicks)
    XCTAssertTrue(soc(chip, periods: restart) == nil, "custom dual-timeout initial evidence was optional")
    var watchdog = soc(chip, periods: restart, initialPeriods: initial)!
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: 30 * second))
    XCTAssertEqual(chip.selection, 0x0f, "initial selection 0 and restart selection 15 were not independent")

    let shortInitialTicks = restartTicks.map { _ in UInt64(1_000) }
    let shortInitial = try XCTUnwrap(SoCWatchdogPeriods { UInt32(shortInitialTicks[$0]) })
    let shortChip = SoCChip(hertz: 24_000_000, parameters: 1 << 2, periods: restartTicks)
    var refused = soc(shortChip, periods: restart, initialPeriods: shortInitial)!
    XCTAssertLessThan(refused.maximumTimeoutNanoseconds, 30 * second)
    XCTAssertFalse(refused.start(timeoutNanoseconds: 30 * second))
    XCTAssertEqual(shortChip.control & 1, 0, "enabled behind an initial count shorter than the policy")

    // Without upper-limit evidence a custom table is unproven; with a
    // contradictory limit it is integration damage rather than a long count.
    let noEvidence = SoCChip(hertz: 24_000_000, parameters: 0, periods: restartTicks)
    noEvidence.userTimeoutMaximum = 0
    XCTAssertTrue(soc(noEvidence, periods: restart) == nil)
    let noInitialEvidence = SoCChip(hertz: 24_000_000, parameters: 1 << 2, periods: restartTicks)
    noInitialEvidence.initialUserTimeoutMaximum = 0
    XCTAssertTrue(soc(noInitialEvidence, periods: restart, initialPeriods: initial) == nil)
    let lying = SoCChip(hertz: 24_000_000, parameters: 0, periods: restartTicks)
    lying.userTimeoutMaximum = 739_999_999
    XCTAssertTrue(soc(lying, periods: restart) == nil)
    let lyingInitial = SoCChip(hertz: 24_000_000, parameters: 1 << 2, periods: restartTicks)
    lyingInitial.initialUserTimeoutMaximum = 799_999_999
    XCTAssertTrue(soc(lyingInitial, periods: restart, initialPeriods: initial) == nil)
  }

  func testSoCWatchdogBuiltWithOnePeriodIsUsedOnlyIfThatPeriodIsLongEnough() throws {
    let short = SoCChip(hertz: 24_000_000)
    short.fixedSelection = 3
    var refused = soc(short)!
    XCTAssertFalse(refused.start(timeoutNanoseconds: 30 * second))
    XCTAssertEqual(short.control & 1, 0, "enabled with a period that resets too early")

    let long = SoCChip(hertz: 24_000_000)
    long.fixedSelection = 15
    var accepted = soc(long)!
    XCTAssertTrue(accepted.start(timeoutNanoseconds: 30 * second))
    long.advance(toNanoseconds: 30 * second)
    XCTAssertNil(long.resetAtNanoseconds)
  }

  func testSoCWatchdogProgramsTheInitialPeriodOfADualTimeoutInstance() throws {
    // WDT_DUAL_TOP adds TOPINIT at bits 7:4. Firmware left a different
    // initial selection behind; the driver may not preserve it because the
    // first count would then use a timeout other than the one being armed.
    let chip = SoCChip(hertz: 24_000_000, parameters: 1 << 6 | 1 << 2)
    chip.selection = 0x20
    var watchdog = soc(chip)!
    XCTAssertTrue(watchdog.hasInitialTimeoutPeriod)
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: 30 * second))
    let selected = chip.selection & 0xf
    XCTAssertEqual((chip.selection >> 4) & 0xf, selected)
    XCTAssertEqual(chip.selection & ~0xff, 0, "reserved timeout-register bits became nonzero")
    XCTAssertEqual(chip.active, selected, "the first restart did not take the programmed period")
    chip.advance(toNanoseconds: 30 * second - 1)
    XCTAssertNil(chip.resetAtNanoseconds)
  }

  func testSoCWatchdogChoosesTOPINITIndependentlyWhenOnlyOneInitialCountIsProven() {
    // Interrupt-first doubles the restart period but is not credited as
    // doubling the pre-kick initial period. At 24 MHz the restart can use
    // index 13 (about 44.7 s over two expiries) while the initial period
    // needs index 14 (about 44.7 s once).
    let chip = SoCChip(hertz: 24_000_000, parameters: 1 << 6 | 1 << 2 | 1 << 3 | 1 << 1)
    chip.control = 2
    var watchdog = soc(chip)!
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: 30 * second))
    XCTAssertEqual(chip.selection, 0xed, "TOPINIT and TOP were not independent conservative selections")
    XCTAssertEqual(chip.selection & ~0xff, 0, "reserved timeout-register bits became nonzero")
  }

  func testSoCWatchdogRefusesADualTimeoutInstanceWhoseInitialSelectionDoesNotTake() {
    let chip = SoCChip(hertz: 24_000_000, parameters: 1 << 6 | 1 << 2)
    chip.selection = 0x20
    chip.initialSelectionBroken = true
    var watchdog = soc(chip)!
    XCTAssertFalse(watchdog.start(timeoutNanoseconds: 30 * second))
    XCTAssertEqual(chip.control & 1, 0, "enabled without the initial-count proof")
  }

  func testSoCWatchdogAcceptsHardWiredInitialAndRestartSelectionsOnlyWhenBothCoverThePolicy() {
    // WDT_HC_TOP can hard-wire different TOPINIT and TOP selections. That
    // shape is valid when the initial count, although shorter than the
    // restart count, still covers the timeout being armed. At 24 MHz index
    // 14 is about 44.7 s and index 15 about 89.4 s.
    let chip = SoCChip(hertz: 24_000_000, parameters: 1 << 6 | 1 << 5 | 1 << 2)
    chip.fixedSelection = 0xef
    var watchdog = soc(chip)!
    XCTAssertTrue(watchdog.hasFixedTimeoutSelection)
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: 30 * second))
    chip.advance(toNanoseconds: 30 * second - 1)
    XCTAssertNil(chip.resetAtNanoseconds)

    // A hard-wired short initial count is not made safe by a long restart
    // count: it is the count in force before the first restart.
    let shortInitial = SoCChip(hertz: 24_000_000, parameters: 1 << 6 | 1 << 5 | 1 << 2)
    shortInitial.fixedSelection = 0x0e
    var refused = soc(shortInitial)!
    XCTAssertFalse(refused.start(timeoutNanoseconds: 30 * second))
    XCTAssertEqual(shortInitial.control & 1, 0, "enabled behind a short hard-wired initial count")
  }

  func testSoCWatchdogDoesNotUseAPeriodTheCounterCannotRepresent() {
    // A 24-bit counter cannot hold the upper fixed periods. Treating their
    // nominal 32-bit values as available would arm a countdown the hardware
    // truncates, potentially to a much shorter time.
    let chip = SoCChip(hertz: 50_000_000)
    chip.counterReset = 0xff_ffff
    var watchdog = soc(chip)!
    XCTAssertLessThan(watchdog.maximumTimeoutNanoseconds, 30 * second)
    XCTAssertFalse(watchdog.start(timeoutNanoseconds: 30 * second))
    XCTAssertEqual(chip.control & 1, 0, "enabled on timeout evidence the counter cannot hold")

    // The longest representable period remains usable when it does cover
    // the request.
    XCTAssertTrue(watchdog.start(timeoutNanoseconds: 100_000_000))
    chip.advance(toNanoseconds: 100_000_000)
    XCTAssertNil(chip.resetAtNanoseconds)
  }

  func testSoCWatchdogRefusesAbsentCounterEvidenceAndReservedPeriodEvidence() {
    let noCounter = SoCChip(hertz: 24_000_000)
    noCounter.counterReset = 0
    XCTAssertTrue(soc(noCounter) == nil)

    let reserved = SoCChip(hertz: 24_000_000)
    reserved.fixedSelection = 0x100 | 15
    var watchdog = soc(reserved)!
    XCTAssertFalse(watchdog.start(timeoutNanoseconds: 30 * second))
    XCTAssertEqual(reserved.control & 1, 0, "enabled through a register shape outside the architecture")

    let unknownFormat = SoCChip(hertz: 24_000_000)
    unknownFormat.parameters |= 1 << 13
    XCTAssertTrue(soc(unknownFormat) == nil)
    let unknownAPBWidth = SoCChip(hertz: 24_000_000)
    unknownAPBWidth.parameters |= 3 << 8
    XCTAssertTrue(soc(unknownAPBWidth) == nil)
  }

  func testSoCWatchdogTouchesNothingThatDoesNotIdentifyAsTheWatchdog() {
    let chip = SoCChip(hertz: 24_000_000)
    chip.type = 0x4457_0110
    XCTAssertTrue(soc(chip) == nil)
    XCTAssertEqual(chip.writesBeforeIdentification, 0)
    XCTAssertEqual(chip.control, 0)
    XCTAssertTrue(
      SoCWatchdog(io: SoCBus(chip: SoCChip(hertz: 1)), base: Self.socBase, clockHertz: 0) == nil)
  }

  func testSoCWatchdogThatCannotBeDisabledRefusesSuspendAndKeepsGuarding() throws {
    let chip = SoCChip(hertz: 24_000_000)
    let watchdog = soc(chip)!
    var servicer = WatchdogServicer(hardware: watchdog)!
    XCTAssertTrue(servicer.arm(now: 0, dispatches: 1))
    XCTAssertFalse(servicer.suspend(), "suspending would let the watchdog reset a sleeping machine")
    XCTAssertTrue(servicer.isArmed)
    // An instance that can be disabled stops counting across suspend.
    let other = SoCChip(hertz: 24_000_000)
    other.canDisable = true
    var stoppable = WatchdogServicer(hardware: soc(other)!)!
    XCTAssertTrue(stoppable.arm(now: 0, dispatches: 1))
    XCTAssertTrue(stoppable.suspend())
    other.advance(toNanoseconds: 100_000 * second)
    XCTAssertNil(other.resetAtNanoseconds)
    XCTAssertTrue(stoppable.resume(now: 100_000 * second, dispatches: 2))
    other.advance(toNanoseconds: 100_029 * second)
    XCTAssertNil(other.resetAtNanoseconds)
  }

  // MARK: Through the servicer

  /// §30.2.1 end to end on both drivers: while the scheduler makes
  /// decisions the machine stays up; once it stops, timer interrupts that
  /// keep calling the servicer do not save it; and a panic stops servicing.
  func testAKernelThatStopsSchedulingIsResetOnEitherWatchdog() throws {
    let state = PanicState()
    func run(
      advance: (UInt64) -> Void, reset: () -> UInt64?,
      service: (UInt64, UInt64) -> WatchdogServiceResult
    ) {
      var now: UInt64 = 0
      var dispatches: UInt64 = 1
      for _ in 0..<200 {
        now += second
        dispatches += 17
        advance(now)
        _ = service(now, dispatches)
      }
      XCTAssertNil(reset(), "a scheduling kernel was reset")
      let stopped = now
      for _ in 0..<600 where reset() == nil {
        now += second
        advance(now)
        XCTAssertNotEqual(service(now, dispatches), .serviced)
      }
      let at = try? XCTUnwrap(reset())
      XCTAssertGreaterThan(at ?? 0, stopped + LockupThresholds.specified.hardNanoseconds)
    }

    let arm = GenericChip(hertz: 62_500_000)
    var armServicer = WatchdogServicer(hardware: generic(arm)!)!
    XCTAssertTrue(armServicer.arm(now: 0, dispatches: 1))
    run(
      advance: { arm.advance(toNanoseconds: $0) }, reset: { arm.resetAtNanoseconds },
      service: { armServicer.service(now: $0, dispatches: $1, panic: state) })

    let chip = SoCChip(hertz: 24_000_000)
    var socServicer = WatchdogServicer(hardware: soc(chip)!)!
    XCTAssertTrue(socServicer.arm(now: 0, dispatches: 1))
    run(
      advance: { chip.advance(toNanoseconds: $0) }, reset: { chip.resetAtNanoseconds },
      service: { socServicer.service(now: $0, dispatches: $1, panic: state) })
  }

  // MARK: Scale

  /// Servicing is a constant handful of register accesses on either driver.
  func testServiceBenchmark() throws {
    let arm = GenericChip(hertz: 62_500_000)
    var generic = generic(arm)!
    XCTAssertTrue(generic.start(timeoutNanoseconds: 30 * second))
    let chip = SoCChip(hertz: 24_000_000)
    var soc = soc(chip)!
    XCTAssertTrue(soc.start(timeoutNanoseconds: 30 * second))
    var refused = 0
    measure {
      for _ in 0..<20_000 {
        if !generic.service() { refused += 1 }
        if !soc.service() { refused += 1 }
      }
    }
    // Checked once, outside the measured loop, so the assertion machinery
    // does not dominate what is measured.
    XCTAssertEqual(refused, 0)
  }
}
