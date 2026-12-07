import XCTest

@testable import TarwinPanic

final class ChipsetWatchdogTests: XCTestCase {
  /// A register file modelling a simple chipset watchdog: a control
  /// register in I/O space (bit 0 run, bit 1 reboot-on-expiry, bit 4
  /// "fired last boot", upper bits unrelated and to be preserved), a
  /// 10-bit countdown field in memory space, and a reload register.
  final class Chip {
    var control: UInt32 = 0xab00
    var countdown: UInt32 = 0xffff_0000
    var highCountdown: UInt32 = 0
    var reloads = 0
    var accesses: [String] = []
    var stuck = false
  }
  struct Bus: WatchdogRegisterIO {
    let chip: Chip
    mutating func read(space: UInt8, address: UInt64, width: UInt8) -> UInt32 {
      chip.accesses.append("r\(space):\(String(address, radix: 16))/\(width)")
      switch (space, address) {
      case (1, 0x460): return chip.control
      case (0, 0xfed0_0010): return chip.countdown
      default: return 0xffff_ffff
      }
    }
    mutating func write(space: UInt8, address: UInt64, width: UInt8, _ value: UInt32) {
      chip.accesses.append("w\(space):\(String(address, radix: 16))/\(width)")
      switch (space, address) {
      case (1, 0x460): if !chip.stuck { chip.control = value }
      case (0, 0xfed0_0010): chip.countdown = value
      case (0, 0xfed0_0014): chip.highCountdown = value
      case (1, 0x464): if value == 1 { chip.reloads += 1 }
      default: XCTFail("write to an unlisted register")
      }
    }
  }

  struct Entry {
    var action: UInt8
    var operation: UInt8
    var space: UInt8
    var bits: UInt8 = 32
    var shift: UInt8 = 0
    var access: UInt8
    var address: UInt64
    var value: UInt32
    var mask: UInt32
  }

  private var standardEntries: [Entry] {
    [
      Entry(action: 0x09, operation: 0x82, space: 1, access: 2, address: 0x460, value: 1, mask: 1),
      Entry(action: 0x01, operation: 0x02, space: 1, access: 1, address: 0x464, value: 1, mask: 0xff),
      Entry(
        action: 0x06, operation: 0x83, space: 0, shift: 4, access: 3, address: 0xfed0_0010,
        value: 0, mask: 0x3ff),
      Entry(action: 0x08, operation: 0x00, space: 1, access: 2, address: 0x460, value: 1, mask: 1),
      Entry(action: 0x0b, operation: 0x82, space: 1, access: 2, address: 0x460, value: 0, mask: 1),
      Entry(action: 0x0a, operation: 0x00, space: 1, access: 2, address: 0x460, value: 0, mask: 1),
      Entry(
        action: 0x11, operation: 0x82, space: 1, shift: 1, access: 2, address: 0x460, value: 1,
        mask: 1),
      Entry(
        action: 0x20, operation: 0x00, space: 1, shift: 4, access: 2, address: 0x460, value: 1,
        mask: 1),
      Entry(
        action: 0x21, operation: 0x82, space: 1, shift: 4, access: 2, address: 0x460, value: 0,
        mask: 1),
    ]
  }

  private func table(
    _ entries: [Entry], period: UInt32 = 600, maximum: UInt32 = 1023, minimum: UInt32 = 2,
    flags: UInt8 = 0x01
  ) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 68)
    func put32(_ offset: Int, _ value: UInt32) {
      for index in 0..<4 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * index)) }
    }
    bytes.replaceSubrange(0..<4, with: Array("WDAT".utf8))
    bytes[8] = 1
    put32(36, 32)
    put32(48, period)
    put32(52, maximum)
    put32(56, minimum)
    bytes[60] = flags
    put32(64, UInt32(entries.count))
    for entry in entries {
      let base = bytes.count
      bytes += [UInt8](repeating: 0, count: 24)
      bytes[base] = entry.action
      bytes[base + 1] = entry.operation
      bytes[base + 4] = entry.space
      bytes[base + 5] = entry.bits
      bytes[base + 6] = entry.shift
      bytes[base + 7] = entry.access
      put32(base + 8, UInt32(truncatingIfNeeded: entry.address))
      put32(base + 12, UInt32(truncatingIfNeeded: entry.address >> 32))
      put32(base + 16, entry.value)
      put32(base + 20, entry.mask)
    }
    put32(4, UInt32(bytes.count))
    bytes[9] = 0 &- bytes.reduce(0, &+)
    return bytes
  }

  private func repairedChecksum(_ bytes: inout [UInt8]) {
    bytes[9] = 0
    bytes[9] = 0 &- bytes.reduce(0, &+)
  }

  private let storage = UnsafeMutableBufferPointer<WatchdogInstruction>.allocate(capacity: 32)

  private func make(_ bytes: [UInt8], chip: Chip = Chip(), capacity: Int = 32)
    -> Result<ChipsetWatchdog<Bus>, WatchdogTableError>
  {
    ChipsetWatchdog.make(
      io: Bus(chip: chip), storage: UnsafeMutableBufferPointer(rebasing: storage[0..<capacity]),
      length: bytes.count) { bytes[$0] }
  }

  private func tableError(_ bytes: [UInt8], capacity: Int = 32) -> WatchdogTableError? {
    if case .failure(let error) = make(bytes, capacity: capacity) { return error }
    return nil
  }

  func testStartProgramsTheCountdownAndRunsTheWatchdog() throws {
    let chip = Chip()
    var dog = try make(table(standardEntries), chip: chip).get()
    XCTAssertTrue(chip.accesses.isEmpty, "parsing touches no register")
    XCTAssertTrue(dog.start(timeoutNanoseconds: 30_000_000_000))
    // 30 s in 600 ms counts, in the field at bit 4, with the rest preserved.
    XCTAssertEqual((chip.countdown >> 4) & 0x3ff, 50)
    XCTAssertEqual(chip.countdown & 0xffff_c00f, 0xffff_0000)
    XCTAssertEqual(chip.control & 1, 1, "running")
    XCTAssertEqual(chip.control & 2, 2, "expiry reboots")
    XCTAssertEqual(chip.control & 0xff00, 0xab00, "unrelated bits preserved")
    XCTAssertEqual(chip.reloads, 1)
  }

  func testTheTimeoutIsRoundedUpNeverDown() throws {
    let chip = Chip()
    var dog = try make(table(standardEntries), chip: chip).get()
    XCTAssertTrue(dog.start(timeoutNanoseconds: 30_000_000_001))
    XCTAssertEqual((chip.countdown >> 4) & 0x3ff, 51)
    XCTAssertTrue(dog.start(timeoutNanoseconds: 1))
    XCTAssertEqual((chip.countdown >> 4) & 0x3ff, 2, "the hardware's minimum count")
  }

  func testATimeoutTheHardwareCannotCountIsRefusedWithoutTouchingIt() throws {
    let chip = Chip()
    var dog = try make(table(standardEntries), chip: chip).get()
    XCTAssertEqual(dog.maximumTimeoutNanoseconds, 1023 * 600 * 1_000_000)
    XCTAssertFalse(dog.start(timeoutNanoseconds: dog.maximumTimeoutNanoseconds + 1))
    XCTAssertFalse(dog.start(timeoutNanoseconds: 0))
    XCTAssertTrue(chip.accesses.isEmpty)
    XCTAssertTrue(dog.start(timeoutNanoseconds: dog.maximumTimeoutNanoseconds))
  }

  func testServiceReloadsTheCounter() throws {
    let chip = Chip()
    var dog = try make(table(standardEntries), chip: chip).get()
    XCTAssertTrue(dog.start(timeoutNanoseconds: 30_000_000_000))
    chip.accesses = []
    XCTAssertTrue(dog.service())
    XCTAssertTrue(dog.service())
    XCTAssertEqual(chip.reloads, 3)
    XCTAssertEqual(
      chip.accesses, ["w1:464/1", "r1:460/2", "w1:464/1", "r1:460/2"],
      "each reload is proved against the running state the table offers")
  }

  func testServiceFailsWhenTheWatchdogIsNoLongerRunning() throws {
    let chip = Chip()
    // Split the running query across two independent bits. The watchdog
    // starts with both set; clearing only the run bit must fail even though
    // the later reboot evidence still passes.
    var entries = standardEntries.filter { $0.action != 0x08 }
    entries.append(Entry(action: 0x08, operation: 0x00, space: 1, access: 2, address: 0x460, value: 1, mask: 1))
    entries.append(
      Entry(
        action: 0x08, operation: 0x00, space: 1, shift: 1, access: 2, address: 0x460, value: 1,
        mask: 1))
    var dog = try make(table(entries), chip: chip).get()
    XCTAssertTrue(dog.start(timeoutNanoseconds: 30_000_000_000))
    chip.control &= ~1
    XCTAssertFalse(dog.service())
    XCTAssertEqual(chip.reloads, 2, "the reload was attempted before the state was read")
    chip.control |= 1
    XCTAssertTrue(dog.service())
  }

  func testAWatchdogThatDoesNotStartIsReported() throws {
    let chip = Chip()
    chip.stuck = true
    var dog = try make(table(standardEntries), chip: chip).get()
    XCTAssertFalse(dog.start(timeoutNanoseconds: 30_000_000_000))
  }

  func testStopHaltsTheCountdownOrSaysItCannot() throws {
    let chip = Chip()
    var dog = try make(table(standardEntries), chip: chip).get()
    XCTAssertTrue(dog.start(timeoutNanoseconds: 30_000_000_000))
    XCTAssertTrue(dog.stop())
    XCTAssertEqual(chip.control & 1, 0)
    // No stop action: only hardware that stops itself in sleep may suspend.
    let unstoppable = standardEntries.filter { $0.action != 0x0b && $0.action != 0x0a }
    var fixed = try make(table(unstoppable)).get()
    XCTAssertFalse(fixed.stop())
    var sleeper = try make(table(unstoppable, flags: 0x81)).get()
    XCTAssertTrue(sleeper.stop())
  }

  func testThePreviousBootsWatchdogResetIsReportedOnce() throws {
    let chip = Chip()
    chip.control |= 0x10
    var dog = try make(table(standardEntries), chip: chip).get()
    XCTAssertEqual(dog.takeWatchdogResetIndication(), true)
    XCTAssertEqual(dog.takeWatchdogResetIndication(), false)
    XCTAssertEqual(chip.control & 0xff00, 0xab00)
    var silent = try make(table(standardEntries.filter { $0.action < 0x20 })).get()
    XCTAssertNil(silent.takeWatchdogResetIndication())
  }

  func testItDrivesTheServicer() throws {
    let chip = Chip()
    let dog = try make(table(standardEntries), chip: chip).get()
    var servicer = WatchdogServicer(hardware: dog)!
    let state = UnsafeMutablePointer<PanicState>.allocate(capacity: 1)
    state.initialize(to: PanicState())
    defer { state.deallocate() }
    XCTAssertTrue(servicer.arm(now: 0, dispatches: 0))
    XCTAssertEqual(
      servicer.service(
        now: servicer.policy.serviceIntervalNanoseconds, dispatches: 1, panic: state.pointee),
      .serviced)
    XCTAssertEqual(chip.reloads, 2)
  }

  /// Firmware chooses the period and the largest count. A range that 64
  /// bits of nanoseconds cannot hold is refused when the table is read,
  /// and every accepted table can state its range and be started at it.
  func testATableWhoseRangeCannotBeStatedIsRefused() {
    // This test varies the count range itself, so give its countdown field
    // a mask able to carry even the largest count; the coverage rule is
    // exercised separately rather than accidentally here.
    var wide = standardEntries
    wide[2].shift = 0
    wide[2].mask = .max
    for (period, maximum) in [(UInt32.max, UInt32.max), (UInt32.max, 1 << 13), (1 << 20, UInt32.max)] {
      guard case .failure(let error) = make(table(wide, period: period, maximum: maximum))
      else { return XCTFail("accepted \(period) ms x \(maximum)") }
      XCTAssertEqual(error, .unrepresentableRange)
    }
    for (period, maximum) in [(UInt32.max, UInt32(1 << 12)), (1, UInt32.max), (4096, UInt32.max)] {
      guard case .success(var dog) = make(table(wide, period: period, maximum: maximum))
      else { return XCTFail("refused \(period) ms x \(maximum)") }
      let range = dog.maximumTimeoutNanoseconds
      XCTAssertEqual(range / 1_000_000 / UInt64(period), UInt64(maximum))
      XCTAssertTrue(dog.start(timeoutNanoseconds: range))
      XCTAssertFalse(dog.start(timeoutNanoseconds: .max))
    }
  }

  func testDamagedOrUnusableTablesAreRefused() {
    func error(_ bytes: [UInt8], capacity: Int = 32) -> WatchdogTableError? {
      if case .failure(let error) = make(bytes, capacity: capacity) { return error }
      return nil
    }
    let good = table(standardEntries)
    XCTAssertNil(error(good))
    var bad = good
    bad[70] ^= 0x40
    XCTAssertEqual(error(bad), .damaged, "checksum")
    bad = good
    bad[0] = 0x58
    XCTAssertEqual(error(bad), .damaged, "signature")
    XCTAssertEqual(error(Array(good.dropLast())), .damaged, "truncated")
    XCTAssertEqual(error(Array(good.prefix(40))), .damaged)
    bad = good
    bad[8] = 0
    bad[9] &+= 1
    XCTAssertEqual(error(bad), .unsupportedRevision, "format revision zero")
    XCTAssertEqual(error(table(standardEntries, flags: 0)), .disabled)
    XCTAssertEqual(error(table(standardEntries, period: 0)), .incomplete)
    XCTAssertEqual(error(table(standardEntries, maximum: 1, minimum: 2)), .incomplete)
    XCTAssertEqual(error(good, capacity: 4), .tooManyInstructions)
    for missing in [0x01, 0x06, 0x09] as [UInt8] {
      XCTAssertEqual(error(table(standardEntries.filter { $0.action != missing })), .incomplete)
    }
    var odd = standardEntries
    odd[0].operation = 0x07
    XCTAssertEqual(error(table(odd)), .unsupportedInstruction)
    odd = standardEntries
    odd[1].space = 3
    XCTAssertEqual(error(table(odd)), .unsupportedInstruction)
    odd = standardEntries
    odd[1].access = 4
    XCTAssertEqual(error(table(odd)), .unsupportedInstruction)
    odd = standardEntries
    odd[1].address = 0x1_0000
    XCTAssertEqual(error(table(odd)), .unsupportedInstruction, "an I/O port above 16 bits")
    odd = standardEntries
    odd[2].shift = 32
    XCTAssertEqual(error(table(odd)), .unsupportedInstruction)
    odd = standardEntries
    odd[1].action = 0x14
    XCTAssertEqual(error(table(odd)), .unsupportedInstruction, "a reserved action")
    // An entry count that overruns the table.
    bad = good
    bad[64] = 200
    bad[9] = bad[9] &- (200 &- good[64])
    XCTAssertEqual(error(bad), .damaged)
  }

  /// A count is written exactly as the parameter's masked bits. If no
  /// instruction can carry a bit, a large timeout becomes a smaller one;
  /// such firmware is refused before a register is touched. Split masks
  /// are valid when their union carries the whole programmable range.
  func testCountdownCoverageIsProvedAcrossTheWholeAction() throws {
    var narrow = standardEntries
    narrow[2].mask = 0xff
    guard case .failure(let error) = make(table(narrow, maximum: 0x100))
    else { return XCTFail("a table that truncates bit 8 was accepted") }
    XCTAssertEqual(error, .incomplete)

    var split = standardEntries
    split.remove(at: 2)
    split.insert(
      Entry(action: 0x06, operation: 0x03, space: 0, access: 3, address: 0xfed0_0010,
        value: 0, mask: 0xffff),
      at: 2)
    split.insert(
      Entry(action: 0x06, operation: 0x03, space: 0, access: 3, address: 0xfed0_0014,
        value: 0, mask: 0xf0000),
      at: 3)
    let chip = Chip()
    var dog = try make(table(split, maximum: 0xf_ffff), chip: chip).get()
    XCTAssertTrue(dog.start(timeoutNanoseconds: UInt64(0xf_ffff) * 600 * 1_000_000))
    XCTAssertEqual(chip.countdown, 0xffff)
    XCTAssertEqual(chip.highCountdown, 0xf0000)
  }

  /// Presence of an action byte is not evidence of the action. Firmware
  /// whose required sequence never writes hardware, or whose countdown is
  /// only a fixed value, is incomplete.
  func testRequiredActionsMustChangeHardware() throws {
    var entries = standardEntries
    entries[0].operation = 0x00  // set-running only reads
    XCTAssertEqual(tableError(table(entries)), .incomplete)
    entries = standardEntries
    entries[1].operation = 0x00  // reset only reads
    XCTAssertEqual(tableError(table(entries)), .incomplete)
    entries = standardEntries
    entries[2].operation = 0x82  // set-countdown writes only a fixed value
    entries[2].value = 17
    XCTAssertEqual(tableError(table(entries)), .incomplete)
  }

  /// The watchdog-specific header length tells an old driver where a newer
  /// table's entries begin. Reserved bytes in the known header remain zero;
  /// extension bytes are skipped, never interpreted.
  func testTheHeaderLengthSelectsWhereEntriesBegin() throws {
    var extended = table(standardEntries)
    extended.insert(contentsOf: [UInt8](repeating: 0xa5, count: 8), at: 68)
    extended[36] = 40
    for byte in 0..<4 { extended[4 + byte] = UInt8(truncatingIfNeeded: UInt32(extended.count) >> (8 * byte)) }
    repairedChecksum(&extended)
    let chip = Chip()
    var dog = try make(extended, chip: chip).get()
    XCTAssertTrue(dog.start(timeoutNanoseconds: 30_000_000_000))
    XCTAssertEqual((chip.countdown >> 4) & 0x3ff, 50)

    var trailing = table(standardEntries)
    trailing.append(0)
    for byte in 0..<4 { trailing[4 + byte] = UInt8(truncatingIfNeeded: UInt32(trailing.count) >> (8 * byte)) }
    repairedChecksum(&trailing)
    XCTAssertEqual(tableError(trailing), .damaged)

    var shortHeader = table(standardEntries)
    shortHeader[36] = 31
    repairedChecksum(&shortHeader)
    XCTAssertEqual(tableError(shortHeader), .damaged)

    var reserved = table(standardEntries)
    reserved[61] = 1
    repairedChecksum(&reserved)
    XCTAssertEqual(tableError(reserved), .damaged)
    var entryReserved = table(standardEntries)
    entryReserved[68 + 2] = 1
    repairedChecksum(&entryReserved)
    XCTAssertEqual(tableError(entryReserved), .unsupportedInstruction)
  }

  func testAnActionsInstructionsRunInTableOrder() throws {
    // Two-step reset: unlock, then reload; interleaved with another action.
    var entries = standardEntries.filter { $0.action != 0x01 }
    entries.insert(
      Entry(action: 0x01, operation: 0x02, space: 1, access: 1, address: 0x464, value: 0x80, mask: 0xff),
      at: 0)
    entries.insert(
      Entry(action: 0x01, operation: 0x02, space: 1, access: 2, address: 0x464, value: 1, mask: 0xff),
      at: 3)
    let chip = Chip()
    var dog = try make(table(entries), chip: chip).get()
    chip.control |= 1
    XCTAssertTrue(dog.service())
    XCTAssertEqual(chip.accesses, ["w1:464/1", "w1:464/2", "r1:460/2"])
  }

  /// Servicing with the largest table the storage takes: the action is
  /// found by binary search, so the cost is the action's own instructions.
  func testServiceBenchmarkWithAFullTable() throws {
    var entries = standardEntries
    let unusedActions: [UInt8] = [0x04, 0x05, 0x10, 0x12, 0x13]
    for filler in 0..<23 {
      entries.append(
        Entry(
          action: unusedActions[filler % unusedActions.count], operation: 0x00, space: 1,
          access: 1, address: 0x470, value: 0, mask: 1))
    }
    let chip = Chip()
    var dog = try make(table(entries), chip: chip).get()
    chip.control |= 1
    measure {
      chip.accesses.removeAll(keepingCapacity: true)
      for _ in 0..<20_000 { XCTAssertTrue(dog.service()) }
    }
  }
}
