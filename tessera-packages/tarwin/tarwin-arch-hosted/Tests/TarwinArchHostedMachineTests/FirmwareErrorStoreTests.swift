import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// A kernel's side of the firmware error store: it knows nothing of the
/// store's registers, only how to run the table's instructions for an
/// action (ACPI 6.5 section 18.5), through the members a kernel's
/// `ErstPlatform` has.
struct ErrorStoreKernel {
  let access: HostedErrorStoreAccess
  /// Where the table says a record is exchanged.
  let rangeBase: UInt64
  let rangeBytes: UInt64
  /// The longest the firmware says an operation takes, in microseconds,
  /// asked once while it is idle: busy firmware answers nothing.
  let longestWait: UInt64

  enum Outcome: UInt64, Equatable {
    case done = 0, notEnoughSpace, hardwareNotAvailable, failed, recordStoreEmpty, recordNotFound
    case timedOut = 100, fault
  }

  init?(_ access: HostedErrorStoreAccess) {
    let probe = ErrorStoreKernel(access: access, rangeBase: 0, rangeBytes: 0, longestWait: 0)
    guard let base = probe.run(0xD), let bytes = probe.run(0xE) else { return nil }
    let wait = probe.offers(0x10) ? (probe.run(0x10) ?? 0) >> 32 : 100_000
    self.init(access: access, rangeBase: base, rangeBytes: bytes, longestWait: wait)
  }

  private init(
    access: HostedErrorStoreAccess, rangeBase: UInt64, rangeBytes: UInt64, longestWait: UInt64
  ) {
    self.access = access
    self.rangeBase = rangeBase
    self.rangeBytes = rangeBytes
    self.longestWait = longestWait
  }

  private func field(_ at: UInt64, _ bytes: UInt64) -> UInt64 {
    (0..<bytes).reduce(0) { $0 | UInt64(access.tableByte(at + $1)) << (8 * $1) }
  }

  var entryCount: UInt64 { field(44, 4) }

  func offers(_ action: UInt8) -> Bool {
    (0..<entryCount).contains { access.tableByte(48 + $0 * 32) == action }
  }

  /// Runs every instruction of `action` in table order; the value the
  /// action leaves, or nil when an instruction could not be run.
  func run(_ action: UInt8, value: UInt64 = 0) -> UInt64? {
    var value = value
    var ran = false
    for entry in 0..<entryCount {
      let at = 48 + entry * 32
      guard access.tableByte(at) == action else { continue }
      ran = true
      let space = access.tableByte(at + 4)
      let shift = UInt64(access.tableByte(at + 6))
      let bytes: UInt8 = [0, 1, 2, 4, 8][Int(access.tableByte(at + 7))]
      let address = field(at + 8, 8)
      let operand = field(at + 16, 8)
      let mask = field(at + 24, 8)
      func read() -> UInt64? {
        access.readRegister(space: space, address: address, bytes: bytes).map { ($0 >> shift) & mask }
      }
      func write(_ value: UInt64) -> Bool {
        access.writeRegister(space: space, address: address, bytes: bytes, value: (value & mask) << shift)
      }
      switch access.tableByte(at + 1) {
      case 0:
        guard let read = read() else { return nil }
        value = read
      case 1:
        guard let read = read() else { return nil }
        value = read == operand ? 1 : 0
      case 2: guard write(value) else { return nil }
      case 3: guard write(operand) else { return nil }
      default: return nil
      }
    }
    return ran ? value : nil
  }

  /// Starts an operation and leaves the firmware busy with it.
  func start(_ begin: UInt8, offset: UInt64? = nil, identifier: UInt64? = nil) -> Bool {
    guard run(begin) != nil else { return false }
    if let offset, run(0x4, value: offset) == nil { return false }
    if let identifier, run(0x9, value: identifier) == nil { return false }
    return run(0x5) != nil
  }

  /// Waits for the firmware, bounded by what it advertises, and ends the
  /// operation.
  func finish() -> Outcome {
    var waited: UInt64 = 0
    while true {
      guard let busy = run(0x6) else { return .fault }
      if busy == 0 { break }
      if waited >= longestWait { return .timedOut }
      access.stall(microseconds: 50)
      waited += 50
    }
    guard let status = run(0x7), run(0x3) != nil else { return .fault }
    return Outcome(rawValue: status) ?? .failed
  }

  func place(_ record: [UInt8], at offset: UInt64 = 0) {
    for (index, byte) in record.enumerated() {
      XCTAssertTrue(access.storeByte(physical: rangeBase + offset + UInt64(index), byte))
    }
  }

  func taken(_ count: Int, at offset: UInt64 = 0) -> [UInt8] {
    (0..<count).map { access.loadByte(physical: rangeBase + offset + UInt64($0)) ?? 0 }
  }

  func write(_ record: [UInt8], at offset: UInt64 = 0) -> Outcome {
    place(record, at: offset)
    return start(0x0, offset: offset) ? finish() : .fault
  }

  func read(_ identifier: UInt64, at offset: UInt64 = 0) -> Outcome {
    start(0x1, offset: offset, identifier: identifier) ? finish() : .fault
  }

  func clear(_ identifier: UInt64) -> Outcome {
    start(0x2, identifier: identifier) ? finish() : .fault
  }

  var nextIdentifier: UInt64? { run(0x8) }
  var recordCount: UInt64? { run(0xA) }
}

/// A common platform error record of `bytes` bytes under `identifier`.
func errorRecord(_ identifier: UInt64, bytes: Int = 256, fill: UInt8 = 0xA5) -> [UInt8] {
  var record = [UInt8](repeating: fill, count: bytes)
  record.replaceSubrange(0..<4, with: Array("CPER".utf8))
  for index in 0..<4 { record[20 + index] = UInt8(truncatingIfNeeded: bytes >> (8 * index)) }
  for index in 0..<8 { record[96 + index] = UInt8(truncatingIfNeeded: identifier >> UInt64(8 * index)) }
  return record
}

/// The firmware's persistent error store (section 28.4 rule 2).
final class FirmwareErrorStoreTests: XCTestCase {
  private func boot(
    _ domain: HostedResetDomain, at start: UInt64 = 1_000
  ) throws -> (HostedMachine, ErrorStoreKernel) {
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 2, counter: .manual(start: start), resetDomain: domain))
    let access = try XCTUnwrap(HostedErrorStoreAccess(machine: machine))
    return (machine, try XCTUnwrap(ErrorStoreKernel(access)))
  }

  private func platform(
    _ configuration: HostedErrorStoreConfiguration = HostedErrorStoreConfiguration()
  ) throws -> (HostedResetDomain, HostedFirmwareErrorStore) {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
    return (domain, try XCTUnwrap(domain.installErrorStore(configuration)))
  }

  func testAPlatformNeverGivenAStoreHasNone() throws {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: domain))
    XCTAssertNil(domain.errorStore)
    XCTAssertNil(HostedErrorStoreAccess(machine: machine))
    XCTAssertNotNil(domain.installErrorStore())
    XCTAssertNil(domain.installErrorStore(), "one store a platform")
    XCTAssertNotNil(HostedErrorStoreAccess(machine: machine))
    XCTAssertNil(
      try XCTUnwrap(HostedResetDomain(reservedBytes: 0)).installErrorStore(
        HostedErrorStoreConfiguration(rangeBytes: 16)), "a range no record fits")
  }

  func testThePublishedTableIsOneAKernelAccepts() throws {
    let (domain, store) = try platform()
    let (_, kernel) = try boot(domain)
    let table = store.table
    XCTAssertEqual(Array(table[0..<4]), Array("ERST".utf8))
    XCTAssertEqual(table.reduce(0, &+), 0, "the bytes sum to zero")
    XCTAssertEqual(kernel.access.tableBytes, UInt64(table.count))
    XCTAssertEqual((0..<4).reduce(0) { $0 | Int(table[4 + $1]) << (8 * $1) }, table.count)
    XCTAssertEqual(table.count, 48 + 32 * Int(kernel.entryCount))
    for action: UInt8 in [0x0, 0x1, 0x2, 0x3, 0x4, 0x5, 0x6, 0x7, 0x8, 0x9, 0xA, 0xD, 0xE, 0xF] {
      XCTAssertTrue(kernel.offers(action), "action \(action)")
    }
    // The range it names is memory the kernel reaches, all of it and no more.
    XCTAssertGreaterThanOrEqual(kernel.rangeBytes, UInt64(HostedFirmwareErrorStore.recordHeaderBytes))
    XCTAssertNotNil(kernel.access.loadByte(physical: kernel.rangeBase + kernel.rangeBytes - 1))
    XCTAssertNil(kernel.access.loadByte(physical: kernel.rangeBase + kernel.rangeBytes))
    XCTAssertFalse(kernel.access.storeByte(physical: kernel.rangeBase - 1, 0))
    XCTAssertEqual(kernel.run(0xF), 0, "the range is not itself the non-volatile store")
    // There is no port I/O, and nothing beside the registers.
    XCTAssertNil(kernel.access.readRegister(space: 1, address: 0x70, bytes: 1))
    XCTAssertNil(
      kernel.access.readRegister(
        space: 0, address: HostedFirmwareErrorStore.registerBase + 64, bytes: 4))
  }

  func testARecordWrittenIsReadBackAndCleared() throws {
    let (domain, store) = try platform()
    let (_, kernel) = try boot(domain)
    XCTAssertEqual(kernel.recordCount, 0)
    XCTAssertEqual(kernel.nextIdentifier, .max, "no record")
    XCTAssertEqual(kernel.read(7), .recordStoreEmpty)
    XCTAssertEqual(kernel.clear(7), .recordStoreEmpty)

    let record = errorRecord(7, bytes: 300)
    XCTAssertEqual(kernel.write(record), .done)
    XCTAssertEqual(kernel.recordCount, 1)
    XCTAssertEqual(kernel.nextIdentifier, 7)
    XCTAssertEqual(store.record(identifier: 7), record)

    kernel.place([UInt8](repeating: 0, count: 300))
    XCTAssertEqual(kernel.read(7), .done)
    XCTAssertEqual(kernel.taken(300), record)
    XCTAssertEqual(kernel.read(8), .recordNotFound)
    XCTAssertEqual(kernel.clear(8), .recordNotFound)

    // At an offset inside the range, both ways.
    XCTAssertEqual(kernel.write(errorRecord(9, bytes: 200, fill: 0x11), at: 4_096), .done)
    XCTAssertEqual(kernel.read(9, at: 512), .done)
    XCTAssertEqual(kernel.taken(200, at: 512), errorRecord(9, bytes: 200, fill: 0x11))

    XCTAssertEqual(kernel.clear(7), .done)
    XCTAssertEqual(kernel.recordCount, 1)
    XCTAssertNil(store.record(identifier: 7))
    XCTAssertEqual(kernel.read(7), .recordNotFound)
    XCTAssertEqual(store.storedBytes, 200)
  }

  func testWritingUnderAHeldIdentifierReplacesTheRecord() throws {
    let (domain, store) = try platform()
    let (_, kernel) = try boot(domain)
    XCTAssertEqual(kernel.write(errorRecord(5, bytes: 400, fill: 1)), .done)
    XCTAssertEqual(kernel.write(errorRecord(6, bytes: 128, fill: 2)), .done)
    XCTAssertEqual(kernel.write(errorRecord(5, bytes: 160, fill: 3)), .done)
    XCTAssertEqual(kernel.recordCount, 2)
    XCTAssertEqual(store.record(identifier: 5), errorRecord(5, bytes: 160, fill: 3))
    XCTAssertEqual(store.storedBytes, 288)
  }

  func testWhatIsNotARecordIsRefusedAndNothingIsStored() throws {
    let (domain, store) = try platform()
    let (_, kernel) = try boot(domain)
    var unsigned = errorRecord(3)
    unsigned[0] = 0
    XCTAssertEqual(kernel.write(unsigned), .failed)
    XCTAssertEqual(kernel.write(errorRecord(0)), .failed, "the first-record identifier")
    XCTAssertEqual(kernel.write(errorRecord(.max)), .failed, "the no-record identifier")
    var short = errorRecord(3)
    short[20] = 64
    short[21] = 0
    XCTAssertEqual(kernel.write(short), .failed, "shorter than its own header")
    // A length that runs past the end of the range.
    let last = kernel.rangeBytes - 256
    XCTAssertEqual(kernel.write(errorRecord(3, bytes: 256), at: last), .done)
    var long = errorRecord(4, bytes: 256)
    long[21] = 0x40
    kernel.place(long, at: last)
    XCTAssertTrue(kernel.start(0x0, offset: last))
    XCTAssertEqual(kernel.finish(), .failed)
    XCTAssertTrue(kernel.start(0x0, offset: kernel.rangeBytes))
    XCTAssertEqual(kernel.finish(), .failed, "an offset outside the range")
    // Executing with no operation begun does nothing.
    XCTAssertNotNil(kernel.run(0x5))
    XCTAssertEqual(kernel.finish(), .failed)
    XCTAssertEqual(store.recordCount, 1)
    // A record that would not fit where the kernel asked for it.
    XCTAssertEqual(kernel.read(3, at: kernel.rangeBytes - 100), .failed)
  }

  func testAFullStoreSaysSoAndKeepsWhatItHolds() throws {
    let (domain, store) = try platform(HostedErrorStoreConfiguration(capacityBytes: 1_000))
    let (_, kernel) = try boot(domain)
    XCTAssertEqual(kernel.write(errorRecord(1, bytes: 600)), .done)
    XCTAssertEqual(kernel.write(errorRecord(2, bytes: 500)), .notEnoughSpace)
    XCTAssertEqual(kernel.write(errorRecord(1, bytes: 1_001)), .notEnoughSpace)
    XCTAssertEqual(store.record(identifier: 1), errorRecord(1, bytes: 600))
    XCTAssertEqual(kernel.write(errorRecord(1, bytes: 1_000, fill: 9)), .done, "its own room counts")
    XCTAssertEqual(kernel.clear(1), .done)
    XCTAssertEqual(kernel.write(errorRecord(2, bytes: 500)), .done)
  }

  func testADummyWriteChecksTheRecordAndStoresNothing() throws {
    let (domain, store) = try platform()
    let (_, kernel) = try boot(domain)
    XCTAssertTrue(kernel.offers(0xB))
    kernel.place(errorRecord(4))
    XCTAssertTrue(kernel.start(0xB, offset: 0))
    XCTAssertEqual(kernel.finish(), .done)
    XCTAssertEqual(store.recordCount, 0)
    XCTAssertEqual(store.executedOperationCount, 1)
  }

  func testAnOperationTakesTheFirmwareTime() throws {
    let (domain, store) = try platform(
      HostedErrorStoreConfiguration(operationMicroseconds: 300, advertisedMaximumMicroseconds: 2_000))
    let (machine, kernel) = try boot(domain)
    XCTAssertTrue(kernel.offers(0x10))
    XCTAssertGreaterThanOrEqual(kernel.longestWait, 300, "it advertises no less than it takes")

    kernel.place(errorRecord(11))
    XCTAssertTrue(kernel.start(0x0, offset: 0))
    XCTAssertEqual(kernel.run(0x6), 1, "busy")
    XCTAssertTrue(store.isBusy)
    XCTAssertEqual(store.recordCount, 0, "not stored before the firmware is done")
    machine.advanceCounter(by: 299_000)
    XCTAssertEqual(kernel.run(0x6), 1)
    machine.advanceCounter(by: 1_000)
    XCTAssertEqual(kernel.run(0x6), 0)
    XCTAssertEqual(kernel.run(0x7), 0)
    XCTAssertEqual(store.recordCount, 1)

    // A kernel that waits as the table tells it to sees it done.
    let before = machine.counter()
    XCTAssertEqual(kernel.write(errorRecord(12)), .done)
    XCTAssertGreaterThanOrEqual(machine.counter() - before, 300_000)
    XCTAssertEqual(store.ignoredWriteCount, 0)
  }

  func testAKernelThatDoesNotWaitLosesWhatItAsksMeanwhile() throws {
    let (domain, store) = try platform()
    let (machine, kernel) = try boot(domain)
    XCTAssertEqual(kernel.write(errorRecord(20)), .done)
    kernel.place(errorRecord(21))
    XCTAssertTrue(kernel.start(0x0, offset: 0))
    // Without waiting: a clear of the first record, which the firmware,
    // busy, never hears of.
    XCTAssertTrue(kernel.start(0x2, identifier: 20))
    XCTAssertGreaterThan(store.ignoredWriteCount, 0)
    machine.advanceCounter(by: 10_000_000)
    XCTAssertEqual(kernel.finish(), .done, "the write, the only operation there was")
    XCTAssertEqual(store.executedOperationCount, 2)
    XCTAssertNotNil(store.record(identifier: 20))
    XCTAssertNotNil(store.record(identifier: 21))
  }

  func testFirmwareWithoutTimingsAndFirmwareThatIsLate() throws {
    let (domain, store) = try platform(
      HostedErrorStoreConfiguration(operationMicroseconds: 100, advertisedMaximumMicroseconds: nil))
    let (_, kernel) = try boot(domain)
    XCTAssertFalse(kernel.offers(0x10))
    XCTAssertNil(kernel.run(0x10))
    XCTAssertEqual(kernel.write(errorRecord(1)), .done)
    // Slower than a kernel will wait: the kernel gives up, and the record
    // is in the store once the firmware gets there.
    store.setOperationTime(microseconds: 10_000_000)
    XCTAssertEqual(kernel.write(errorRecord(2)), .timedOut)
    XCTAssertNil(store.record(identifier: 2))
    kernel.access.stall(microseconds: 10_000_000)
    XCTAssertNotNil(store.record(identifier: 2))
    XCTAssertEqual(kernel.finish(), .done)
  }

  func testRecordsOutliveWarmAndColdResets() throws {
    let (domain, store) = try platform()
    var (machine, kernel) = try boot(domain)
    let record = errorRecord(0x3143_494E_4150_5754, bytes: 1_024, fill: 0x42)
    XCTAssertEqual(kernel.write(record), .done)
    XCTAssertTrue(machine.reset(.warm))
    machine.powerOff()
    XCTAssertEqual(kernel.taken(8), Array(record[0..<8]), "a warm reset keeps memory")

    (machine, kernel) = try boot(domain, at: 5)
    XCTAssertEqual(kernel.recordCount, 1)
    XCTAssertEqual(kernel.nextIdentifier, 0x3143_494E_4150_5754)
    XCTAssertTrue(machine.reset(.cold))
    machine.powerOff()

    (machine, kernel) = try boot(domain, at: 77)
    XCTAssertEqual(kernel.taken(8), [UInt8](repeating: 0, count: 8), "a cold reset does not")
    XCTAssertEqual(kernel.read(0x3143_494E_4150_5754), .done)
    XCTAssertEqual(kernel.taken(1_024), record)
    XCTAssertEqual(store.interruptedOperationCount, 0)
    XCTAssertEqual(kernel.clear(0x3143_494E_4150_5754), .done)
    XCTAssertTrue(machine.reset(.warm))
    machine.powerOff()
    (machine, kernel) = try boot(domain)
    XCTAssertEqual(kernel.recordCount, 0, "a cleared record stays cleared")
  }

  func testAResetUnderAWriteLosesTheWholeRecord() throws {
    let (domain, store) = try platform(HostedErrorStoreConfiguration(operationMicroseconds: 500))
    var (machine, kernel) = try boot(domain)
    XCTAssertEqual(kernel.write(errorRecord(30, fill: 1)), .done)

    // A panic that resets without waiting for the firmware.
    kernel.place(errorRecord(30, fill: 2))
    XCTAssertTrue(kernel.start(0x0, offset: 0))
    machine.advanceCounter(by: 100_000)
    XCTAssertTrue(machine.reset(.warm))
    machine.powerOff()
    XCTAssertEqual(store.interruptedOperationCount, 1)
    (machine, kernel) = try boot(domain)
    XCTAssertEqual(kernel.run(0x6), 0, "firmware starts over idle")
    XCTAssertEqual(store.record(identifier: 30), errorRecord(30, fill: 1), "the old record, whole")

    // One that waits for it first.
    kernel.place(errorRecord(30, fill: 3))
    XCTAssertTrue(kernel.start(0x0, offset: 0))
    machine.advanceCounter(by: 500_000)
    XCTAssertTrue(machine.reset(.warm))
    machine.powerOff()
    XCTAssertEqual(store.interruptedOperationCount, 1)
    XCTAssertEqual(store.record(identifier: 30), errorRecord(30, fill: 3))
  }

  func testAKernelVisitsEveryRecordOnceOnEitherKindOfFirmware() throws {
    for advancesOnQuery in [false, true] {
      let (domain, store) = try platform(HostedErrorStoreConfiguration(advancesOnQuery: advancesOnQuery))
      let (_, kernel) = try boot(domain)
      for identifier in 1...5 as ClosedRange<UInt64> {
        XCTAssertTrue(store.deposit(errorRecord(identifier * 100, fill: UInt8(identifier))))
      }
      // The collection loop of a boot: ask, read, and clear every other one.
      var seen: [UInt64] = []
      for _ in 0..<(try XCTUnwrap(kernel.recordCount)) {
        let identifier = try XCTUnwrap(kernel.nextIdentifier)
        XCTAssertEqual(kernel.read(identifier), .done)
        XCTAssertEqual(kernel.taken(256), errorRecord(identifier, fill: UInt8(identifier / 100)))
        seen.append(identifier)
        if identifier % 200 == 0 { XCTAssertEqual(kernel.clear(identifier), .done) }
      }
      XCTAssertEqual(seen.sorted(), [100, 200, 300, 400, 500], "advancesOnQuery \(advancesOnQuery)")
      XCTAssertEqual(kernel.recordCount, 3)
      // What is left is still named, and the first record is read when
      // the kernel names none.
      var left: Set<UInt64> = []
      for _ in 0..<3 {
        let identifier = try XCTUnwrap(kernel.nextIdentifier)
        left.insert(identifier)
        XCTAssertEqual(kernel.read(identifier), .done)
      }
      XCTAssertEqual(left, [100, 300, 500])
      XCTAssertEqual(kernel.read(0), .done)
      XCTAssertEqual(kernel.taken(4), Array("CPER".utf8))
    }
  }

  func testWhatAnotherSystemLeftIsThereAndMalformedDepositsAreNot() throws {
    let (domain, store) = try platform(HostedErrorStoreConfiguration(capacityBytes: 2_000))
    XCTAssertTrue(store.deposit(errorRecord(0xF00D, bytes: 1_500)))
    XCTAssertFalse(store.deposit(errorRecord(0xBEEF, bytes: 600)), "no room")
    XCTAssertFalse(store.deposit(errorRecord(0)))
    XCTAssertFalse(store.deposit([UInt8](repeating: 0, count: 200)))
    XCTAssertFalse(store.deposit(Array(errorRecord(1, bytes: 256).dropLast())), "a length that lies")
    let (_, kernel) = try boot(domain)
    XCTAssertEqual(kernel.recordCount, 1)
    XCTAssertEqual(kernel.read(0xF00D), .done)
    XCTAssertEqual(kernel.taken(1_500), errorRecord(0xF00D, bytes: 1_500))
  }

  func testHardwareThatDoesNotAnswerAndFirmwareThatNeverFinishes() throws {
    let (domain, store) = try platform()
    var (machine, kernel) = try boot(domain)
    store.setAvailable(false)
    XCTAssertEqual(kernel.write(errorRecord(1)), .hardwareNotAvailable)
    XCTAssertEqual(kernel.read(1), .hardwareNotAvailable)
    XCTAssertEqual(store.recordCount, 0)
    store.setAvailable(true)
    XCTAssertEqual(kernel.write(errorRecord(1)), .done)

    store.setHung(true)
    XCTAssertEqual(kernel.write(errorRecord(2)), .timedOut, "bounded by what the firmware advertises")
    machine.advanceCounter(by: 3_600_000_000_000)
    XCTAssertTrue(store.isBusy)
    XCTAssertNil(store.record(identifier: 2))
    store.setHung(false)
    XCTAssertTrue(store.isBusy, "what hung stays hung")
    XCTAssertTrue(machine.reset(.warm))
    machine.powerOff()
    (machine, kernel) = try boot(domain)
    XCTAssertEqual(kernel.write(errorRecord(2)), .done)
    XCTAssertEqual(kernel.recordCount, 2)
  }

  func testTheRegistersAreGoneWithTheMapping() throws {
    let (domain, store) = try platform()
    let (_, kernel) = try boot(domain)
    XCTAssertEqual(kernel.write(errorRecord(1)), .done)
    XCTAssertTrue(kernel.access.unmap())
    XCTAssertFalse(kernel.access.unmap())
    XCTAssertNil(kernel.recordCount)
    XCTAssertEqual(kernel.write(errorRecord(2)), .fault)
    XCTAssertEqual(store.recordCount, 1)
  }

  func testTheStoreIsReachedFromEveryCPUAndOnTheHostCounter() throws {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
    let store = try XCTUnwrap(
      domain.installErrorStore(HostedErrorStoreConfiguration(operationMicroseconds: 20)))
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, resetDomain: domain))
    let kernel = try XCTUnwrap(ErrorStoreKernel(try XCTUnwrap(HostedErrorStoreAccess(machine: machine))))
    for cpu in 0..<2 {
      machine.run(cpu: cpu) {
        XCTAssertEqual(kernel.write(errorRecord(UInt64(cpu) + 1)), .done)
      }
    }
    XCTAssertEqual(store.recordCount, 2)
    XCTAssertEqual(store.ignoredWriteCount, 0)
  }
}
