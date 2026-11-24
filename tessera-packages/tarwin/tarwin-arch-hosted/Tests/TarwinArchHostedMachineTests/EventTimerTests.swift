import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// What a kernel does with firmware's tables to find the event timer
/// (tarwin-time's `findAcpiReferenceTimers`, restated so the port is tested
/// against what the time layer asks without importing it): the root
/// pointer, the XSDT, then the first table signed `HPET`, each checked by
/// its sum, read a byte at a time from physical memory.
private func eventTimerBase(rootPointer: UInt64, _ tables: HostedACPITables) -> UInt64? {
  func word(_ at: UInt64, _ count: UInt64) -> UInt64? {
    var value: UInt64 = 0
    for index in 0..<count {
      guard let byte = tables.byte(at: at + index) else { return nil }
      value |= UInt64(byte) << (index * 8)
    }
    return value
  }
  func sumsToZero(_ at: UInt64, _ count: UInt64) -> Bool {
    var sum: UInt8 = 0
    for index in 0..<count {
      guard let byte = tables.byte(at: at + index) else { return false }
      sum &+= byte
    }
    return sum == 0
  }
  guard word(rootPointer, 8) == 0x2052_5450_2044_5352, sumsToZero(rootPointer, 20),
    let xsdt = word(rootPointer + 24, 8), let length = word(xsdt + 4, 4), length >= 36,
    sumsToZero(xsdt, length)
  else { return nil }
  for entry in stride(from: xsdt + 36, to: xsdt + length, by: 8) {
    guard let table = word(entry, 8), word(table, 4) == 0x5445_5048 else { continue }
    guard let size = word(table + 4, 4), size >= 56, sumsToZero(table, size),
      word(table + 40, 1) == 0, let address = word(table + 44, 8), address != 0
    else { return nil }
    return address
  }
  return nil
}

/// The main counter as a kernel reads a 64-bit one with 32-bit accesses
/// (tarwin-time's `EventTimerBlock.count`): high, low, high, until the high
/// half is the same on both sides of the low one.
private func readWide(_ bus: inout HostedPlatformTimerBus, base: UInt64) -> (UInt64, tries: Int)? {
  guard var high = bus.register32(base + 0xF4) else { return nil }
  for attempt in 1...4 {
    guard let low = bus.register32(base + 0xF0), let again = bus.register32(base + 0xF4) else {
      return nil
    }
    if again == high { return (UInt64(high) << 32 | UInt64(low), attempt) }
    high = again
  }
  return nil
}

final class EventTimerTests: XCTestCase {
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

  /// A machine on a manual counter with an event timer, and the bus a boot
  /// calibration reads it through.
  private func make(
    _ hardware: HostedEventTimerHardware?
  ) throws -> (HostedMachine, HostedEventTimer, HostedPlatformTimerBus) {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, counter: .manual(start: 1_000)))
    let timer = HostedEventTimer(machine: machine, hardware: try XCTUnwrap(hardware))
    let placed = try XCTUnwrap(HostedACPIEventTimer(timer: timer, base: blockAt))
    let bus = try XCTUnwrap(HostedPlatformTimerBus(machine: machine, eventTimer: placed))
    return (machine, timer, bus)
  }

  /// Section 17.1's second reference on a UEFI machine: the tables name the
  /// block, and the block at that address states the period and width the
  /// hardware has.
  func testTheTablesNameTheBlockAndTheBlockStatesItsPeriod() throws {
    let hardware = try XCTUnwrap(
      HostedEventTimerHardware(periodFemtoseconds: 41_666_667, wide: false, comparators: 5))
    var (machine, timer, bus) = try make(hardware)
    let placed = try XCTUnwrap(HostedACPIEventTimer(timer: timer, base: blockAt))
    let tables = try XCTUnwrap(machine.acpiTables(try board(), at: tablesAt, eventTimer: placed))
    let base = try XCTUnwrap(eventTimerBase(rootPointer: tables.rootPointer, tables))
    XCTAssertEqual(base, blockAt)
    // The independent reader accepts the tables too, the new one included.
    let read = try XCTUnwrap(ReadACPI(tables))
    let low = try machine.run(cpu: 0) { try XCTUnwrap(bus.register32(base)) }!
    let high = try machine.run(cpu: 0) { try XCTUnwrap(bus.register32(base + 4)) }!
    // The table's block identity is the low half of the capabilities.
    XCTAssertEqual(read.field("HPET", 36, 4), UInt64(low))
    XCTAssertNotEqual(low & 0xFF, 0, "a block states a revision")
    XCTAssertEqual(Int(low >> 8 & 0x1F) + 1, hardware.comparators)
    XCTAssertEqual(low & (1 << 13) != 0, hardware.wide)
    XCTAssertEqual(high, hardware.periodFemtoseconds)

    // A board without one has no such table, and nothing outside the
    // tables is read as part of them.
    let without = try XCTUnwrap(machine.acpiTables(try board(), at: tablesAt))
    XCTAssertNil(eventTimerBase(rootPointer: without.rootPointer, without))
    XCTAssertNil(tables.byte(at: tablesAt - 1))
    XCTAssertNil(tables.byte(at: tablesAt + UInt64(tables.bytes.count)))
  }

  func testABlockThatCannotBeStatedHasNoTables() throws {
    let (machine, timer, _) = try make(HostedEventTimerHardware())
    // The block has a page to itself.
    XCTAssertNil(HostedACPIEventTimer(timer: timer, base: blockAt + 0x400))
    let onMemory = try XCTUnwrap(HostedACPIEventTimer(timer: timer, base: 0x8000_0000))
    XCTAssertNil(machine.acpiTables(try board(), at: tablesAt, eventTimer: onMemory))
    let onDevice = try XCTUnwrap(HostedACPIEventTimer(timer: timer, base: 0x900_0000))
    XCTAssertNil(machine.acpiTables(try board(), at: tablesAt, eventTimer: onDevice))
    let space = try XCTUnwrap(HostedACPIConfigurationSpace(firstBus: 0, lastBus: 0, base: 0xFED0_0000))
    let placed = try XCTUnwrap(HostedACPIEventTimer(timer: timer, base: blockAt))
    XCTAssertNil(
      machine.acpiTables(try board(), at: tablesAt, configurationSpaces: [space], eventTimer: placed))
    // Another machine's timer is not this board's.
    let other = try XCTUnwrap(HostedMachine(cpuCount: 2))
    XCTAssertNil(other.acpiTables(try board(), at: tablesAt, eventTimer: placed))

    XCTAssertNil(HostedEventTimerHardware(periodFemtoseconds: 0))
    XCTAssertNil(HostedEventTimerHardware(periodFemtoseconds: 100_000_001))
    XCTAssertNil(HostedEventTimerHardware(comparators: 0))
    XCTAssertNil(HostedEventTimerHardware(comparators: 25))
    XCTAssertNil(HostedEventTimerHardware(errorPartsPerBillion: 1_000_000_000))
  }

  /// Firmware may leave the main counter halted: it stands until the kernel
  /// sets the enable bit, then counts one for every period, and stands
  /// again where it was halted.
  func testAHaltedCounterStandsUntilEnabledAndCountsItsPeriod() throws {
    var (machine, timer, bus) = try make(HostedEventTimerHardware(periodFemtoseconds: 100_000_000))
    let base = blockAt
    try machine.run(cpu: 0) {
      XCTAssertEqual(bus.register32(base + 0x10), 0)
      machine.advanceCounter(by: 5_000_000)
      XCTAssertEqual(try XCTUnwrap(readWide(&bus, base: base)).0, 0)

      XCTAssertTrue(bus.setRegister32(base + 0x10, 1))
      XCTAssertEqual(bus.register32(base + 0x10), 1)
      // A second of the machine's time is ten million periods of 100 ns.
      machine.advanceCounter(by: 1_000_000_000)
      XCTAssertEqual(try XCTUnwrap(readWide(&bus, base: base)).0, 10_000_000)
      machine.advanceCounter(by: 99)
      XCTAssertEqual(try XCTUnwrap(readWide(&bus, base: base)).0, 10_000_000)
      machine.advanceCounter(by: 1)
      XCTAssertEqual(try XCTUnwrap(readWide(&bus, base: base)).0, 10_000_001)

      XCTAssertTrue(bus.setRegister32(base + 0x10, 0))
      machine.advanceCounter(by: 1_000_000_000)
      XCTAssertEqual(try XCTUnwrap(readWide(&bus, base: base)).0, 10_000_001)
      XCTAssertTrue(bus.setRegister32(base + 0x10, 1))
      machine.advanceCounter(by: 1_000)
      XCTAssertEqual(try XCTUnwrap(readWide(&bus, base: base)).0, 10_000_011)
    }
    XCTAssertTrue(timer.isRunning)
    XCTAssertEqual(timer.count, 10_000_011)

    // One that firmware left running counts from the start.
    var (other, _, running) = try make(
      HostedEventTimerHardware(periodFemtoseconds: 100_000_000, runningAtBoot: true))
    try other.run(cpu: 0) {
      XCTAssertEqual(running.register32(base + 0x10), 1)
      other.advanceCounter(by: 1_000)
      XCTAssertEqual(try XCTUnwrap(readWide(&running, base: base)).0, 10)
    }
  }

  /// The corroboration of section 17.1 through the registers: the counter
  /// read on both sides of a read of the reference, twice, an interval
  /// apart. A report that is right agrees with the block; one that is off
  /// by a part in a thousand does not; an oscillator that is off shows in
  /// the count.
  func testAReportedFrequencyIsCheckedAgainstTheBlock() throws {
    var (machine, _, bus) = try make(
      HostedEventTimerHardware(readTicks: 700, runningAtBoot: true))
    let base = blockAt
    struct Stamp { let before, count, after: UInt64 }
    func stamp(_ bus: inout HostedPlatformTimerBus) throws -> Stamp {
      let before = try XCTUnwrap(bus.readCounter())
      let count = try XCTUnwrap(readWide(&bus, base: base)).0
      return Stamp(before: before, count: count, after: try XCTUnwrap(bus.readCounter()))
    }
    func agrees(_ reported: UInt64, _ first: Stamp, _ last: Stamp, period: UInt64) -> Bool {
      // The reference's time, to the nanosecond, and a count at each end.
      let interval = UInt64(UInt128(last.count - first.count) * UInt128(period) / 1_000_000)
      let slack = interval / 2_000 + 2 * period / 1_000_000 + 2
      func nanos(_ ticks: UInt64) -> UInt64 { UInt64(UInt128(ticks) * 1_000_000_000 / UInt128(reported)) }
      // The counter covered at least the inside interval and at most the
      // outside one.
      return nanos(last.before - first.after) <= interval + slack
        && nanos(last.after - first.before) + slack >= interval
    }
    try machine.run(cpu: 0) {
      let period = UInt64(try XCTUnwrap(bus.register32(base + 4)))
      let first = try stamp(&bus)
      // A read takes its time, and the counter read around it shows it.
      XCTAssertGreaterThanOrEqual(first.after - first.before, 3 * 700)
      machine.advanceCounter(by: 50_000_000)
      let last = try stamp(&bus)
      XCTAssertTrue(agrees(machine.counterFrequency, first, last, period: period))
      XCTAssertFalse(agrees(machine.counterFrequency + machine.counterFrequency / 1_000, first, last, period: period))
      XCTAssertFalse(agrees(machine.counterFrequency - machine.counterFrequency / 1_000, first, last, period: period))
    }

    // An oscillator a thousand parts per million fast counts that much more.
    var (fast, _, fastBus) = try make(
      HostedEventTimerHardware(
        periodFemtoseconds: 100_000_000, errorPartsPerBillion: 1_000_000, runningAtBoot: true))
    try fast.run(cpu: 0) {
      fast.advanceCounter(by: 1_000_000_000)
      XCTAssertEqual(try XCTUnwrap(readWide(&fastBus, base: base)).0, 10_010_000)
    }
  }

  /// A 64-bit count read in halves tears when the low half wraps between
  /// them; reading the high half on both sides finds it.
  func testAWideCountTearsBetweenItsHalves() throws {
    var (machine, timer, bus) = try make(
      HostedEventTimerHardware(periodFemtoseconds: 100_000_000, readTicks: 1_000))
    let base = blockAt
    try machine.run(cpu: 0) {
      // Ten counts a read: fifteen short of the wrap, the second read is
      // past it.
      XCTAssertTrue(bus.setRegister32(base + 0xF0, 0xFFFF_FFFF - 15))
      XCTAssertTrue(bus.setRegister32(base + 0xF4, 7))
      XCTAssertTrue(bus.setRegister32(base + 0x10, 1))
      let high = try XCTUnwrap(bus.register32(base + 0xF4))
      let low = try XCTUnwrap(bus.register32(base + 0xF0))
      XCTAssertEqual(high, 7)
      XCTAssertLessThan(low, 16, "the low half wrapped after the high half was read")
      XCTAssertEqual(bus.register32(base + 0xF4), 8)

      XCTAssertTrue(bus.setRegister32(base + 0x10, 0))
      XCTAssertTrue(bus.setRegister32(base + 0xF0, 0xFFFF_FFFF - 15))
      XCTAssertTrue(bus.setRegister32(base + 0xF4, 7))
      XCTAssertTrue(bus.setRegister32(base + 0x10, 1))
      let (count, tries) = try XCTUnwrap(readWide(&bus, base: base))
      XCTAssertEqual(tries, 2)
      XCTAssertEqual(count >> 32, 8)
      XCTAssertLessThan(count & 0xFFFF_FFFF, 64)
    }
    // An eight-byte load reads it whole.
    let mapping = try XCTUnwrap(machine.mapDeviceMemory(timer, byteCount: HostedEventTimer.registerBytes))
    machine.run(cpu: 0) {
      let before = timer.count
      let whole = machine.mmioLoad(mapping.base + 0xF0, width: 8) ?? 0
      XCTAssertEqual(whole, before + 10)
    }
  }

  func testANarrowCounterWrapsAndItsHighHalfIsEmpty() throws {
    var (machine, timer, bus) = try make(
      HostedEventTimerHardware(periodFemtoseconds: 100_000_000, wide: false))
    let base = blockAt
    machine.run(cpu: 0) {
      XCTAssertTrue(bus.setRegister32(base + 0xF0, 0xFFFF_FFFF - 4))
      // Nothing is kept above the counter's width.
      XCTAssertTrue(bus.setRegister32(base + 0xF4, 0x1234))
      XCTAssertEqual(bus.register32(base + 0xF4), 0)
      XCTAssertTrue(bus.setRegister32(base + 0x10, 1))
      machine.advanceCounter(by: 1_000)
      XCTAssertEqual(bus.register32(base + 0xF0), 5)
      XCTAssertEqual(bus.register32(base + 0xF4), 0)
    }
    XCTAssertEqual(timer.count, 5)
  }

  /// The main counter is written only while halted, and the block's
  /// comparators hold what they are given but can interrupt nothing.
  func testWhatTheBlockKeepsOfWhatItIsWritten() throws {
    var (machine, timer, bus) = try make(
      HostedEventTimerHardware(periodFemtoseconds: 100_000_000, comparators: 2, runningAtBoot: true))
    let base = blockAt
    machine.run(cpu: 0) {
      machine.advanceCounter(by: 1_000)
      XCTAssertTrue(bus.setRegister32(base + 0xF0, 0x5555))
      XCTAssertEqual(bus.register32(base + 0xF0), 10)
      XCTAssertEqual(timer.ignoredStoreCount, 1)

      // No legacy replacement route: the bit does not stick.
      XCTAssertTrue(bus.setRegister32(base + 0x10, 3))
      XCTAssertEqual(bus.register32(base + 0x10), 1)

      // The second comparator: every bit written, and what reads back is
      // what the block has. No controller input is offered and the route
      // asked for is not kept, which is how a driver learns it has none.
      let configuration = base + 0x120
      XCTAssertEqual(bus.register32(configuration + 4), 0)
      XCTAssertTrue(bus.setRegister32(configuration, 0xFFFF_FFFF))
      let kept = bus.register32(configuration) ?? 0
      XCTAssertEqual(kept >> 9 & 0x1F, 0, "no route")
      XCTAssertEqual(kept & (1 << 4), 0, "not periodic")
      XCTAssertEqual(kept & (1 << 15), 0, "no message delivery")
      XCTAssertNotEqual(kept & (1 << 2), 0, "the enable bit is the driver's")
      XCTAssertNotEqual(kept & (1 << 5), 0, "as wide as the counter")
      // In its 32-bit mode a comparator keeps 32 bits.
      XCTAssertNotEqual(kept & (1 << 8), 0)
      XCTAssertTrue(bus.setRegister32(base + 0x128, 0xAAAA_0001))
      XCTAssertTrue(bus.setRegister32(base + 0x12C, 0xBBBB_0002))
      XCTAssertEqual(timer.comparator(1), 0xAAAA_0001)
      // The first is still wide.
      XCTAssertTrue(bus.setRegister32(base + 0x108, 0xAAAA_0001))
      XCTAssertTrue(bus.setRegister32(base + 0x10C, 0xBBBB_0002))
      XCTAssertEqual(timer.comparator(0), 0xBBBB_0002_AAAA_0001)
      XCTAssertEqual(bus.register32(base + 0x10C), 0xBBBB_0002)
      XCTAssertNil(timer.comparator(2))

      // The counter passes both values with the comparators enabled, and
      // nothing is raised: the status stays clear.
      XCTAssertTrue(bus.setRegister32(base + 0x108, 20))
      XCTAssertTrue(bus.setRegister32(base + 0x10C, 0))
      XCTAssertTrue(bus.setRegister32(base + 0x100, 1 << 2))
      machine.advanceCounter(by: 1_000_000)
      XCTAssertEqual(bus.register32(base + 0x20), 0)
      // Past the comparators the block has there are no registers.
      XCTAssertTrue(bus.setRegister32(base + 0x148, 9))
      XCTAssertEqual(bus.register32(base + 0x148), 0)
    }
  }

  /// The bus reaches the block's registers by their physical addresses,
  /// from a CPU, in whole words, and nothing else; a machine that is over
  /// has no block.
  func testTheBusReachesOnlyTheBlock() throws {
    var (machine, timer, bus) = try make(HostedEventTimerHardware(runningAtBoot: true))
    let base = blockAt
    XCTAssertNil(bus.register32(base), "no CPU reads")
    XCTAssertFalse(bus.setRegister32(base + 0x10, 0))
    XCTAssertNil(bus.readCounter())
    let mapping = try XCTUnwrap(machine.mapDeviceMemory(timer, byteCount: HostedEventTimer.registerBytes))
    machine.run(cpu: 1) {
      XCTAssertNotNil(bus.readCounter())
      XCTAssertNil(bus.port32(0x408), "the machine has no ports")
      XCTAssertNotNil(bus.register32(base + 0x3FC))
      XCTAssertNil(bus.register32(base + 0x400))
      XCTAssertNil(bus.register32(base - 4))
      XCTAssertNil(bus.register32(base + 2))
      XCTAssertFalse(bus.setRegister32(base + 0x400, 1))
      bus.relax()

      // The block takes four and eight bytes at a time.
      XCTAssertEqual(machine.mmioLoad(mapping.base, width: 2), 0)
      XCTAssertEqual(machine.mmioLoad(mapping.base + 0x10, width: 1), 0)
      XCTAssertTrue(machine.mmioStore(0, to: mapping.base + 0x10, width: 1))
      XCTAssertEqual(timer.invalidAccessCount, 3)
      XCTAssertEqual(machine.mmioLoad(mapping.base + 0x10, width: 8), 1)
      XCTAssertEqual(
        machine.mmioLoad(mapping.base, width: 8), timer.hardware.capabilities)
    }

    // A bus given no timer reads no register.
    var bare = try XCTUnwrap(HostedPlatformTimerBus(machine: machine))
    machine.run(cpu: 0) {
      XCTAssertNil(bare.register32(base))
      XCTAssertNotNil(bare.readCounter())
    }
    XCTAssertTrue(bare.unmap())

    machine.run(cpu: 0) { XCTAssertTrue(machine.reset(.warm)) }
    XCTAssertEqual(timer.load(offset: 0, width: 4), 0xFFFF_FFFF)
    XCTAssertEqual(timer.load(offset: 0xF0, width: 8), .max)
    timer.store(offset: 0x10, width: 4, value: 0)
    XCTAssertTrue(timer.isRunning)
    XCTAssertTrue(bus.unmap())
    XCTAssertFalse(bus.unmap())
  }

  /// On the host's clock the count follows the host's time.
  func testOnTheHostCounterTheBlockCountsHostTime() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let hardware = try XCTUnwrap(
      HostedEventTimerHardware(periodFemtoseconds: 100_000_000, readTicks: 2_000, runningAtBoot: true))
    let timer = HostedEventTimer(machine: machine, hardware: hardware)
    let placed = try XCTUnwrap(HostedACPIEventTimer(timer: timer, base: blockAt))
    var bus = try XCTUnwrap(HostedPlatformTimerBus(machine: machine, eventTimer: placed))
    let base = blockAt
    try machine.run(cpu: 0) {
      let before = machine.counter()
      let first = try XCTUnwrap(readWide(&bus, base: base)).0
      let second = try XCTUnwrap(readWide(&bus, base: base)).0
      let after = machine.counter()
      // Each read of a half took its time, and the count kept pace with
      // the counter around it.
      XCTAssertGreaterThanOrEqual(after - before, 6 * 2_000)
      XCTAssertGreaterThanOrEqual(second - first, 3 * 2_000 / 100)
      XCTAssertLessThanOrEqual(second, (after - before) / 100 + first)
    }
  }
}
