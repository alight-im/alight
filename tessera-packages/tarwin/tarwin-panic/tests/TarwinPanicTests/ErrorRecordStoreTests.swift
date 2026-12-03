import XCTest

@testable import TarwinPanic

/// The persistent store behind either firmware model: what a platform does
/// with the records handed to it (ACPI 18.5.2).
final class FirmwareStore {
  var records: [(id: UInt64, bytes: [UInt8])] = []
  var capacityBytes = 4 << 20
  /// The error log address range.
  var log: [UInt8]
  /// Busy checks answered "busy" after each execute.
  var busyChecks = 0
  var neverReady = false
  var failWritesAfter = Int.max
  var failClearsAfter = Int.max
  var unavailable = false
  var writes = 0
  var reads = 0
  var clears = 0
  var stalledMicroseconds: UInt64 = 0
  var malformed: [String] = []

  init(logBytes: Int) { log = [UInt8](repeating: 0xee, count: logBytes) }

  private func u(_ bytes: [UInt8], _ offset: Int, _ count: Int) -> UInt64 {
    (0..<count).reduce(0) { $0 | UInt64(bytes[offset + $1]) << (8 * UInt64($1)) }
  }

  /// 1 write, 2 read, 3 clear. Returns the command status.
  func execute(operation: Int, identifier: UInt64, offset: UInt64) -> UInt64 {
    if unavailable { return 2 }
    switch operation {
    case 1:
      writes += 1
      let start = Int(offset)
      guard start + 128 <= log.count else { return 3 }
      let length = Int(u(log, start + 20, 4))
      guard Array(log[start..<start + 4]) == Array("CPER".utf8), length >= 128,
        start + length <= log.count
      else {
        malformed.append("record")
        return 3
      }
      if Array(log[start + 108..<start + 110]) != Array("ER".utf8) { malformed.append("signature") }
      let id = u(log, start + 96, 8)
      guard id != 0, id != .max else {
        malformed.append("identifier")
        return 3
      }
      if writes > failWritesAfter { return 3 }
      let bytes = Array(log[start..<start + length])
      let held = records.reduce(0) { $0 + ($1.id == id ? 0 : $1.bytes.count) }
      guard held + length <= capacityBytes else { return 1 }
      if let index = records.firstIndex(where: { $0.id == id }) {
        records[index].bytes = bytes
      } else {
        records.append((id, bytes))
      }
      return 0
    case 2:
      reads += 1
      guard !records.isEmpty else { return 4 }
      guard let record = identifier == 0 ? records.first : records.first(where: { $0.id == identifier })
      else { return 5 }
      guard Int(offset) + record.bytes.count <= log.count else { return 3 }
      log.replaceSubrange(Int(offset)..<Int(offset) + record.bytes.count, with: record.bytes)
      return 0
    case 3:
      clears += 1
      guard identifier != 0 else { return 3 }
      if clears > failClearsAfter { return 3 }
      guard let index = records.firstIndex(where: { $0.id == identifier }) else { return 5 }
      records.remove(at: index)
      return 0
    default:
      return 3
    }
  }

  var chunkNumbers: [UInt64] {
    records.filter { $0.id >> 16 == ErrorStoreLayout.recordIdentifierBase >> 16 }
      .map { $0.id & 0xffff }.sorted()
  }
}

struct TableEntry {
  var action: UInt8
  var instruction: UInt8
  var flags: UInt8 = 0
  var space: UInt8 = 0
  var bits: UInt8 = 64
  var shift: UInt8 = 0
  var access: UInt8 = 4
  var address: UInt64
  var value: UInt64 = 0
  var mask: UInt64 = .max
}

func errorStoreTable(_ entries: [TableEntry], signature: String = "ERST") -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 48)
  func put(_ offset: Int, _ value: UInt64, _ count: Int) {
    for index in 0..<count { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * UInt64(index))) }
  }
  bytes.replaceSubrange(0..<4, with: Array(signature.utf8))
  bytes[8] = 1
  put(36, 0x30, 4)
  put(44, UInt64(entries.count), 4)
  for entry in entries {
    let base = bytes.count
    bytes += [UInt8](repeating: 0, count: 32)
    bytes[base] = entry.action
    bytes[base + 1] = entry.instruction
    bytes[base + 2] = entry.flags
    bytes[base + 4] = entry.space
    bytes[base + 5] = entry.bits
    bytes[base + 6] = entry.shift
    bytes[base + 7] = entry.access
    put(base + 8, entry.address, 8)
    put(base + 16, entry.value, 8)
    put(base + 24, entry.mask, 8)
  }
  put(4, UInt64(bytes.count), 4)
  bytes[9] = 0 &- bytes.reduce(0, &+)
  return bytes
}

/// A device with an action register and a value register, each action one
/// write of its number: the shape of a virtual machine's error store.
final class ActionDevice {
  static let base: UInt64 = 0xfebf_0000
  static let logAddress: UInt64 = 0xfea0_0000
  let store: FirmwareStore
  var value: UInt64 = 0
  var operation = 0
  var offset: UInt64 = 0
  var identifier: UInt64 = 0
  var status: UInt64 = 0
  var busyLeft = 0
  var attributes: UInt64 = 0
  var timings: UInt64 = 0
  var mapped: (UInt64, UInt64)?
  var refuseMap = false

  init(store: FirmwareStore) { self.store = store }

  func act(_ action: UInt64) {
    switch action {
    case 0x0: operation = 1
    case 0x1: operation = 2
    case 0x2: operation = 3
    case 0x3: operation = 0
    case 0x4: offset = value
    case 0x5:
      guard value == 0x9c else { return }
      status = store.execute(operation: operation, identifier: identifier, offset: offset)
      busyLeft = store.busyChecks
    case 0x6:
      if store.neverReady {
        value = 1
      } else {
        value = busyLeft > 0 ? 1 : 0
        busyLeft = max(0, busyLeft - 1)
      }
    case 0x7: value = status
    case 0x8: value = store.records.first?.id ?? .max
    case 0x9: identifier = value
    case 0xa: value = UInt64(store.records.count)
    case 0xd: value = ActionDevice.logAddress
    case 0xe: value = UInt64(store.log.count)
    case 0xf: value = attributes
    case 0x10: value = timings
    default: break
    }
  }

  static var table: [UInt8] { errorStoreTable(entries) }
  static var entries: [TableEntry] {
    let action = TableEntry(action: 0, instruction: 0x03, bits: 32, access: 3, address: base, mask: 0xffff_ffff)
    func act(_ number: UInt8) -> TableEntry {
      var entry = action
      entry.action = number
      entry.value = UInt64(number)
      return entry
    }
    func value(_ number: UInt8, _ instruction: UInt8, _ constant: UInt64 = 0, mask: UInt64 = .max)
      -> TableEntry
    {
      TableEntry(action: number, instruction: instruction, address: base + 8, value: constant, mask: mask)
    }
    return [
      act(0x0), act(0x1), act(0x2), act(0x3),
      value(0x4, 0x02, mask: 0xffff_ffff), act(0x4),
      value(0x5, 0x03, 0x9c), act(0x5),
      act(0x6), value(0x6, 0x01, 1),
      act(0x7), value(0x7, 0x00, mask: 0xff),
      act(0x8), value(0x8, 0x00),
      value(0x9, 0x02), act(0x9),
      act(0xa), value(0xa, 0x00, mask: 0xffff_ffff),
      act(0xd), value(0xd, 0x00),
      act(0xe), value(0xe, 0x00),
      act(0xf), value(0xf, 0x00, mask: 0xffff_ffff),
      act(0x10), value(0x10, 0x00),
    ]
  }
}

struct ActionBus: ErrorStoreIO {
  let device: ActionDevice
  mutating func read(space: UInt8, address: UInt64, width: UInt8) -> UInt64 {
    XCTAssertEqual(space, 0)
    XCTAssertEqual(address, ActionDevice.base + 8, "only the value register is read")
    XCTAssertEqual(width, 8)
    return device.value
  }
  mutating func write(space: UInt8, address: UInt64, width: UInt8, _ value: UInt64) {
    XCTAssertEqual(space, 0)
    switch address {
    case ActionDevice.base:
      XCTAssertEqual(width, 4)
      device.act(value)
    case ActionDevice.base + 8: device.value = value
    default: XCTFail("write to an unlisted register")
    }
  }
  mutating func mapLog(physical: UInt64, length: UInt64) -> Bool {
    device.mapped = (physical, length)
    return !device.refuseMap
  }
  mutating func logByte(_ offset: UInt64) -> UInt8 { device.store.log[Int(offset)] }
  mutating func setLogByte(_ offset: UInt64, _ value: UInt8) { device.store.log[Int(offset)] = value }
  mutating func move(source: UInt64, destination: UInt64, count: UInt64) -> Bool { false }
  mutating func stall(microseconds: UInt64) { device.store.stalledMicroseconds += microseconds }
}

/// A chipset-style store: a command register in I/O space whose low bits
/// select the operation and whose bit 4 starts it, a status register whose
/// bits 8:1 hold the command status, and a transfer window the firmware
/// has the kernel copy records through. Its table uses the instructions
/// the action device never needs.
final class ChipsetStore {
  static let command: UInt64 = 0x500
  static let statusPort: UInt64 = 0x504
  static let registers: UInt64 = 0xfe00_1000
  static let logAddress: UInt64 = 0x8000_0000
  static let windowAddress: UInt64 = 0x9000_0000
  let store: FirmwareStore
  var window: [UInt8]
  var commandRegister: UInt64 = 0xa500
  var status: UInt64 = 0
  var identifier: UInt64 = 0
  var offset: UInt64 = 0
  var busyLeft = 0
  var ended: UInt64 = 0
  var difference: UInt64 = 0
  var moves = 0
  var refuseMoves = false

  init(store: FirmwareStore) {
    self.store = store
    window = [UInt8](repeating: 0, count: store.log.count)
  }

  var busy: Bool {
    if store.neverReady { return true }
    if busyLeft > 0 {
      busyLeft -= 1
      return true
    }
    return false
  }

  func go() {
    // The firmware works on its window, not on the log range.
    let log = store.log
    store.log = window
    status = store.execute(
      operation: Int(commandRegister & 0xf), identifier: identifier, offset: offset)
    window = store.log
    store.log = log
    busyLeft = store.busyChecks
  }

  static var table: [UInt8] { errorStoreTable(entries) }
  static var entries: [TableEntry] {
    func port(_ action: UInt8, _ instruction: UInt8, shift: UInt8 = 0, value: UInt64 = 0, mask: UInt64)
      -> TableEntry
    {
      TableEntry(
        action: action, instruction: instruction, flags: 1, space: 1, bits: 16, shift: shift,
        access: 2, address: command, value: value, mask: mask)
    }
    func memory(_ action: UInt8, _ instruction: UInt8, _ index: UInt64, value: UInt64 = 0)
      -> TableEntry
    {
      TableEntry(action: action, instruction: instruction, address: registers + index * 8, value: value)
    }
    let none = TableEntry(action: 0, instruction: 0, access: 0, address: 0)
    func bare(_ action: UInt8, _ instruction: UInt8, value: UInt64 = 0) -> TableEntry {
      var entry = none
      entry.action = action
      entry.instruction = instruction
      entry.bits = 0
      entry.value = value
      return entry
    }
    let copyOut: [TableEntry] = [
      memory(0x5, 0x10, 2), memory(0x5, 0x11, 3), memory(0x5, 0x06, 4), memory(0x5, 0x12, 1),
    ]
    let copyBack: [TableEntry] = [
      memory(0x5, 0x10, 3), memory(0x5, 0x11, 2), memory(0x5, 0x06, 4), memory(0x5, 0x12, 1),
    ]
    return [
      // Later actions first: a table need not be sorted.
      memory(0xd, 0x00, 2), memory(0xe, 0x00, 4), memory(0x10, 0x00, 5),
      port(0x6, 0x01, shift: 7, value: 1, mask: 1),
      TableEntry(
        action: 0x7, instruction: 0x00, space: 1, bits: 16, shift: 1, access: 2,
        address: statusPort, mask: 0xff),
      memory(0x9, 0x02, 0), memory(0x4, 0x02, 1),
      port(0x0, 0x03, value: 1, mask: 0xf), bare(0x0, 0x0c, value: 5),
      port(0x1, 0x03, value: 2, mask: 0xf),
      // Begin clear also leaves 10 - 3 in a register: SUBTRACT is VAR2 - VAR1.
      port(0x2, 0x03, value: 3, mask: 0xf), memory(0x2, 0x05, 6), memory(0x2, 0x06, 7),
      bare(0x2, 0x09), memory(0x2, 0x07, 8),
      // End: select no operation and count it, once by variables and once
      // in place.
      port(0x3, 0x03, value: 0, mask: 0xf), memory(0x3, 0x05, 9), memory(0x3, 0x06, 10),
      bare(0x3, 0x08), memory(0x3, 0x07, 9), memory(0x3, 0x0a, 11, value: 2),
      memory(0x3, 0x0b, 11, value: 1), bare(0x3, 0x04),
      // Execute: copy the record out for a write, start, wait, copy it back
      // for a read.
      port(0x5, 0x0e, value: 1, mask: 0xf), bare(0x5, 0x0f, value: 6),
    ] + copyOut + [
      port(0x5, 0x03, shift: 4, value: 1, mask: 1), memory(0x5, 0x05, 12),
      port(0x5, 0x0d, shift: 7, value: 1, mask: 1),
      port(0x5, 0x0e, value: 2, mask: 0xf), bare(0x5, 0x0f, value: 15),
    ] + copyBack + [bare(0x5, 0x04)]
  }
}

struct ChipsetBus: ErrorStoreIO {
  let chip: ChipsetStore
  mutating func read(space: UInt8, address: UInt64, width: UInt8) -> UInt64 {
    switch (space, address) {
    case (1, ChipsetStore.command):
      XCTAssertEqual(width, 2)
      return chip.commandRegister & 0xff6f | (chip.busy ? 0x80 : 0)
    case (1, ChipsetStore.statusPort): return chip.status << 1 | 0xfe01
    case (0, ChipsetStore.registers): return chip.identifier
    case (0, ChipsetStore.registers + 8): return chip.offset
    case (0, ChipsetStore.registers + 16): return ChipsetStore.logAddress
    case (0, ChipsetStore.registers + 24): return ChipsetStore.windowAddress
    case (0, ChipsetStore.registers + 32): return UInt64(chip.store.log.count)
    case (0, ChipsetStore.registers + 40): return 2_000 << 32 | 500
    case (0, ChipsetStore.registers + 48): return 3
    case (0, ChipsetStore.registers + 56): return 10
    case (0, ChipsetStore.registers + 64): return chip.difference
    case (0, ChipsetStore.registers + 72): return chip.ended
    case (0, ChipsetStore.registers + 80): return 1
    case (0, ChipsetStore.registers + 88): return chip.ended
    case (0, ChipsetStore.registers + 96): return 20
    default:
      XCTFail("read of an unlisted register")
      return .max
    }
  }
  mutating func write(space: UInt8, address: UInt64, width: UInt8, _ value: UInt64) {
    switch (space, address) {
    case (1, ChipsetStore.command):
      XCTAssertEqual(value & 0xff00, 0xa500, "unrelated bits preserved")
      chip.commandRegister = value & 0xff0f
      if value & 0x10 != 0 { chip.go() }
    case (0, ChipsetStore.registers): chip.identifier = value
    case (0, ChipsetStore.registers + 8): chip.offset = value
    case (0, ChipsetStore.registers + 64): chip.difference = value
    case (0, ChipsetStore.registers + 72), (0, ChipsetStore.registers + 88): chip.ended = value
    default: XCTFail("write to an unlisted register")
    }
  }
  mutating func mapLog(physical: UInt64, length: UInt64) -> Bool {
    physical == ChipsetStore.logAddress
  }
  mutating func logByte(_ offset: UInt64) -> UInt8 { chip.store.log[Int(offset)] }
  mutating func setLogByte(_ offset: UInt64, _ value: UInt8) { chip.store.log[Int(offset)] = value }
  mutating func move(source: UInt64, destination: UInt64, count: UInt64) -> Bool {
    guard !chip.refuseMoves, Int(count) == chip.window.count else { return false }
    chip.moves += 1
    switch (source, destination) {
    case (ChipsetStore.logAddress, ChipsetStore.windowAddress): chip.window = chip.store.log
    case (ChipsetStore.windowAddress, ChipsetStore.logAddress): chip.store.log = chip.window
    default: return false
    }
    return true
  }
  mutating func stall(microseconds: UInt64) { chip.store.stalledMicroseconds += microseconds }
}

final class ErrorRecordStoreTests: XCTestCase {
  private let storage = UnsafeMutableBufferPointer<ErrorStoreInstruction>.allocate(capacity: 64)
  private let limit: UInt64 = 1_000_000

  private func make(
    _ device: ActionDevice, table: [UInt8]? = nil, capacity: Int = 64
  ) -> Result<ErrorRecordStore<ActionBus>, ErrorStoreTableError> {
    let bytes = table ?? ActionDevice.table
    return ErrorRecordStore.make(
      io: ActionBus(device: device),
      storage: UnsafeMutableBufferPointer(rebasing: storage[0..<capacity]), length: bytes.count,
      operationLimitMicroseconds: limit
    ) { bytes[$0] }
  }

  private func make(_ chip: ChipsetStore) -> Result<ErrorRecordStore<ChipsetBus>, ErrorStoreTableError> {
    let bytes = ChipsetStore.table
    return ErrorRecordStore.make(
      io: ChipsetBus(chip: chip), storage: storage, length: bytes.count,
      operationLimitMicroseconds: limit
    ) { bytes[$0] }
  }

  private func panicRecord(_ count: Int, seed: UInt8 = 7) -> [UInt8] {
    var state = UInt32(seed) &+ 1
    return (0..<count).map { _ in
      state = state &* 1_664_525 &+ 1_013_904_223
      return UInt8(truncatingIfNeeded: state >> 24)
    }
  }

  private func write<IO>(
    _ store: inout ErrorRecordStore<IO>, _ record: [UInt8], time: UInt64 = 42,
    budget: UInt64 = 10_000_000
  ) -> ErrorStoreStatus {
    store.writePanicRecord(
      length: UInt64(record.count), time: time, budgetMicroseconds: budget
    ) { record[Int($0)] }
  }

  private func read<IO>(_ store: inout ErrorRecordStore<IO>, capacity: Int = 1 << 20)
    -> (StoredPanicRecord, [UInt8])
  {
    var out = [UInt8](repeating: 0, count: capacity)
    let outcome = store.readPanicRecord(capacity: UInt64(capacity)) { out[Int($0)] = $1 }
    if case .record(let length) = outcome { out.removeSubrange(Int(length)...) }
    return (outcome, out)
  }

  // MARK: Writing, reading and clearing

  func testAPanicRecordLargerThanTheLogRangeComesBackWholeAfterAReset() throws {
    let firmware = FirmwareStore(logBytes: 8192)
    let record = panicRecord(100_000)
    do {
      var store = try make(ActionDevice(store: firmware)).get()
      XCTAssertEqual(write(&store, record), .success)
    }
    XCTAssertEqual(firmware.malformed, [], "every record handed over is a well-formed error record")
    XCTAssertGreaterThan(firmware.records.count, 1)
    XCTAssertTrue(firmware.records.allSatisfy { $0.bytes.count <= 8192 })
    // A cold reset: the log range is lost, only the store's records remain.
    firmware.log = [UInt8](repeating: 0, count: 8192)
    var store = try make(ActionDevice(store: firmware)).get()
    let (outcome, bytes) = read(&store)
    XCTAssertEqual(outcome, .record(length: 100_000))
    XCTAssertEqual(bytes, record)
    // Reading takes nothing away; clearing does.
    XCTAssertEqual(read(&store).0, .record(length: 100_000))
    XCTAssertEqual(store.clearPanicRecord(), .success)
    XCTAssertTrue(firmware.records.isEmpty)
    XCTAssertEqual(read(&store).0, .none)
  }

  func testAnEmptyStoreAndAStoreOfOtherRecordsHoldNoPanicRecord() throws {
    let firmware = FirmwareStore(logBytes: 4096)
    var store = try make(ActionDevice(store: firmware)).get()
    XCTAssertEqual(read(&store).0, .none)
    XCTAssertEqual(store.clearPanicRecord(), .success)
    firmware.records.append((0x1234, [UInt8](repeating: 1, count: 300)))
    XCTAssertEqual(read(&store).0, .none)
    XCTAssertEqual(write(&store, panicRecord(9000)), .success)
    XCTAssertEqual(store.clearPanicRecord(), .success)
    XCTAssertEqual(firmware.records.map(\.id), [0x1234], "another system's record is left alone")
  }

  func testARecordOfExactlyOneOrSeveralWholeChunksRoundTrips() throws {
    let firmware = FirmwareStore(logBytes: 2048)
    var store = try make(ActionDevice(store: firmware)).get()
    let payload = Int(store.chunkPayloadBytes)
    for count in [1, payload - 1, payload, payload + 1, 3 * payload] {
      let record = panicRecord(count, seed: UInt8(truncatingIfNeeded: count))
      XCTAssertEqual(write(&store, record), .success)
      let (outcome, bytes) = read(&store)
      XCTAssertEqual(outcome, .record(length: UInt64(count)))
      XCTAssertEqual(bytes, record)
      XCTAssertEqual(store.clearPanicRecord(), .success)
      XCTAssertTrue(firmware.records.isEmpty)
    }
  }

  func testALaterShorterPanicReplacesTheEarlierOneAndClearingRemovesBoth() throws {
    let firmware = FirmwareStore(logBytes: 4096)
    var store = try make(ActionDevice(store: firmware)).get()
    XCTAssertEqual(write(&store, panicRecord(40_000, seed: 1), time: 1), .success)
    let longer = firmware.records.count
    let second = panicRecord(6000, seed: 2)
    XCTAssertEqual(write(&store, second, time: 2), .success)
    XCTAssertEqual(firmware.records.count, longer, "the store did not grow")
    let (outcome, bytes) = read(&store)
    XCTAssertEqual(outcome, .record(length: 6000))
    XCTAssertEqual(bytes, second)
    XCTAssertEqual(store.clearPanicRecord(), .success)
    XCTAssertTrue(firmware.records.isEmpty, "the earlier panic's remaining chunks are cleared too")
  }

  func testALaterLongerPanicCutShortIsNotMistakenForTheEarlierOne() throws {
    let firmware = FirmwareStore(logBytes: 4096)
    var store = try make(ActionDevice(store: firmware)).get()
    XCTAssertEqual(write(&store, panicRecord(20_000, seed: 1), time: 1), .success)
    firmware.failWritesAfter = firmware.writes + 2
    XCTAssertEqual(write(&store, panicRecord(20_000, seed: 2), time: 2), .failed)
    XCTAssertEqual(read(&store).0, .damaged)
    XCTAssertEqual(store.clearPanicRecord(), .success)
    XCTAssertTrue(firmware.records.isEmpty)
  }

  func testAFullStoreReportsItAndLeavesNoWholeRecord() throws {
    let firmware = FirmwareStore(logBytes: 4096)
    firmware.capacityBytes = 10_000
    var store = try make(ActionDevice(store: firmware)).get()
    XCTAssertEqual(write(&store, panicRecord(30_000)), .notEnoughSpace)
    XCTAssertEqual(read(&store).0, .damaged)
    XCTAssertEqual(store.clearPanicRecord(), .success)
    XCTAssertTrue(firmware.records.isEmpty)
    XCTAssertEqual(write(&store, panicRecord(5000)), .success, "the space is usable again")
  }

  func testDamageToAStoredChunkIsFound() throws {
    let record = panicRecord(12_000)
    for (chunk, byte) in [(0, 130), (1, 250), (2, 20), (1, 96), (0, 208), (2, 212), (1, 216)] {
      let firmware = FirmwareStore(logBytes: 4096)
      var store = try make(ActionDevice(store: firmware)).get()
      XCTAssertEqual(write(&store, record), .success)
      firmware.records[chunk].bytes[byte] ^= 0x10
      XCTAssertEqual(read(&store).0, .damaged, "chunk \(chunk) byte \(byte)")
    }
    // A payload byte changes nothing but the checksum.
    let firmware = FirmwareStore(logBytes: 4096)
    var store = try make(ActionDevice(store: firmware)).get()
    XCTAssertEqual(write(&store, record), .success)
    firmware.records[1].bytes[1000] ^= 1
    XCTAssertEqual(read(&store).0, .damaged)
  }

  func testAMissingMiddleChunkIsDamageNotAShorterRecord() throws {
    let firmware = FirmwareStore(logBytes: 4096)
    var store = try make(ActionDevice(store: firmware)).get()
    XCTAssertEqual(write(&store, panicRecord(12_000)), .success)
    firmware.records.remove(at: 1)
    XCTAssertEqual(read(&store).0, .damaged)
  }

  func testARecordLongerThanTheReaderCanTakeIsNotCopied() throws {
    let firmware = FirmwareStore(logBytes: 4096)
    var store = try make(ActionDevice(store: firmware)).get()
    XCTAssertEqual(write(&store, panicRecord(12_000)), .success)
    var touched = false
    let outcome = store.readPanicRecord(capacity: 11_999) { _, _ in touched = true }
    XCTAssertEqual(outcome, .damaged)
    XCTAssertFalse(touched)
  }

  func testRecordsOutsideTheSizeAPanicRecordMayHaveAreRefused() throws {
    let firmware = FirmwareStore(logBytes: 4096)
    var store = try make(ActionDevice(store: firmware)).get()
    XCTAssertEqual(
      store.writePanicRecord(length: 0, time: 1, budgetMicroseconds: 1000) { _ in 0 }, .failed)
    XCTAssertEqual(
      store.writePanicRecord(
        length: ErrorStoreLayout.maximumRecordBytes + 1, time: 1, budgetMicroseconds: 1000
      ) { _ in 0 }, .failed)
    XCTAssertEqual(firmware.writes, 0)
  }

  func testTheLargestPanicRecordFitsTheSmallestRangeTheStoreAccepts() throws {
    let smallest = Int(ErrorStoreLayout.overheadBytes + ErrorStoreLayout.minimumPayloadBytes)
    let firmware = FirmwareStore(logBytes: smallest)
    var store = try make(ActionDevice(store: firmware)).get()
    let record = panicRecord(Int(ErrorStoreLayout.maximumRecordBytes))
    XCTAssertEqual(write(&store, record), .success)
    let (outcome, bytes) = read(&store)
    XCTAssertEqual(outcome, .record(length: ErrorStoreLayout.maximumRecordBytes))
    XCTAssertTrue(bytes == record)
    XCTAssertEqual(store.clearPanicRecord(), .success)
    XCTAssertTrue(firmware.records.isEmpty)

    XCTAssertEqual(make(ActionDevice(store: FirmwareStore(logBytes: smallest - 1))).failure, .unusableRange)
  }

  // MARK: Bounds

  func testASlowFirmwareIsWaitedForWithinItsLimit() throws {
    let firmware = FirmwareStore(logBytes: 4096)
    firmware.busyChecks = 40
    var store = try make(ActionDevice(store: firmware)).get()
    let record = panicRecord(9000)
    XCTAssertEqual(write(&store, record), .success)
    XCTAssertGreaterThan(firmware.stalledMicroseconds, 0)
    XCTAssertEqual(read(&store).1, record)
  }

  func testAStoreThatNeverAnswersCostsNoMoreThanTheBudget() throws {
    let firmware = FirmwareStore(logBytes: 4096)
    var store = try make(ActionDevice(store: firmware)).get()
    firmware.neverReady = true
    XCTAssertEqual(write(&store, panicRecord(50_000), budget: 30_000), .timedOut)
    XCTAssertLessThanOrEqual(firmware.stalledMicroseconds, 30_000)
    XCTAssertEqual(firmware.writes, 1, "nothing more is asked of a store that timed out")

    firmware.stalledMicroseconds = 0
    XCTAssertEqual(read(&store).0, .unavailable(.timedOut))
    XCTAssertLessThanOrEqual(firmware.stalledMicroseconds, limit)
    firmware.stalledMicroseconds = 0
    XCTAssertEqual(store.clearPanicRecord(), .timedOut)
    XCTAssertLessThanOrEqual(firmware.stalledMicroseconds, limit)
  }

  func testTheWriteBudgetCoversAllChunksTogether() throws {
    let firmware = FirmwareStore(logBytes: 4096)
    firmware.busyChecks = 10
    var store = try make(ActionDevice(store: firmware)).get()
    // Each chunk needs ten waits; the budget pays for about three chunks.
    firmware.stalledMicroseconds = 0
    XCTAssertEqual(write(&store, panicRecord(4000), budget: 1_000_000), .success)
    let perChunk = firmware.stalledMicroseconds
    firmware.stalledMicroseconds = 0
    XCTAssertEqual(write(&store, panicRecord(60_000), budget: perChunk * 3 + perChunk / 2), .timedOut)
    XCTAssertLessThanOrEqual(firmware.stalledMicroseconds, perChunk * 3 + perChunk / 2)
    firmware.busyChecks = 0
    XCTAssertEqual(read(&store).0, .damaged)
    XCTAssertEqual(store.clearPanicRecord(), .success)
    XCTAssertTrue(firmware.records.isEmpty)
  }

  func testTheFirmwaresOwnLimitShortensTheWaitButNeverLengthensIt() throws {
    for (claimed, expected) in [(UInt64(2_000), UInt64(2_000)), (5_000_000, limit), (0, limit)] {
      let firmware = FirmwareStore(logBytes: 4096)
      let device = ActionDevice(store: firmware)
      device.timings = claimed << 32 | 100
      var store = try make(device).get()
      XCTAssertEqual(store.operationLimitMicroseconds, expected)
      firmware.neverReady = true
      XCTAssertEqual(read(&store).0, .unavailable(.timedOut))
      XCTAssertLessThanOrEqual(firmware.stalledMicroseconds, expected)
      XCTAssertGreaterThan(firmware.stalledMicroseconds, expected / 2)
    }
  }

  func testAStoreWhoseHardwareIsAwayIsReported() throws {
    let firmware = FirmwareStore(logBytes: 4096)
    var store = try make(ActionDevice(store: firmware)).get()
    firmware.unavailable = true
    XCTAssertEqual(write(&store, panicRecord(100)), .hardwareNotAvailable)
    XCTAssertEqual(read(&store).0, .unavailable(.hardwareNotAvailable))
    XCTAssertEqual(store.clearPanicRecord(), .hardwareNotAvailable)
  }

  func testAnInterruptedClearLeavesWhatTheNextClearFinds() throws {
    let firmware = FirmwareStore(logBytes: 4096)
    var store = try make(ActionDevice(store: firmware)).get()
    XCTAssertEqual(write(&store, panicRecord(40_000)), .success)
    let stored = firmware.chunkNumbers.count
    firmware.failClearsAfter = 4
    XCTAssertEqual(store.clearPanicRecord(), .failed)
    XCTAssertEqual(firmware.chunkNumbers, Array(0..<UInt64(stored - 4)), "what is left is a prefix")
    XCTAssertEqual(read(&store).0, .damaged)
    firmware.failClearsAfter = .max
    XCTAssertEqual(store.clearPanicRecord(), .success)
    XCTAssertTrue(firmware.records.isEmpty)
  }

  func testClearingCostsTheStoredChunksNotTheLargestRecord() throws {
    let firmware = FirmwareStore(logBytes: 2048)
    var store = try make(ActionDevice(store: firmware)).get()
    let largest = store.chunkCount(length: ErrorStoreLayout.maximumRecordBytes)
    XCTAssertEqual(write(&store, panicRecord(5000)), .success)
    let stored = firmware.records.count
    firmware.reads = 0
    XCTAssertEqual(store.clearPanicRecord(), .success)
    XCTAssertEqual(firmware.clears, stored)
    XCTAssertLessThanOrEqual(firmware.reads, Int(largest).bitWidth - Int(largest).leadingZeroBitCount)
    XCTAssertLessThan(firmware.reads + firmware.clears, Int(largest) / 8)
  }

  // MARK: A firmware of the other kind

  func testAChipsetStoreIsDrivenThroughItsOwnInstructions() throws {
    let firmware = FirmwareStore(logBytes: 4096)
    firmware.busyChecks = 3
    let chip = ChipsetStore(store: firmware)
    var store = try make(chip).get()
    XCTAssertEqual(store.operationLimitMicroseconds, 2_000, "the firmware's own limit")
    let record = panicRecord(15_000)
    XCTAssertEqual(write(&store, record), .success)
    XCTAssertEqual(firmware.malformed, [])
    let chunks = firmware.records.count
    XCTAssertEqual(chip.moves, chunks, "each chunk was copied to the firmware's window once")
    firmware.log = [UInt8](repeating: 0, count: 4096)
    let (outcome, bytes) = read(&store)
    XCTAssertEqual(outcome, .record(length: 15_000))
    XCTAssertEqual(bytes, record)
    XCTAssertEqual(chip.moves, 2 * chunks, "and copied back once when read")
    let ended = chip.ended
    XCTAssertEqual(store.clearPanicRecord(), .success)
    XCTAssertTrue(firmware.records.isEmpty)
    XCTAssertEqual(chip.difference, 7, "VAR2 - VAR1")
    XCTAssertGreaterThan(chip.ended, ended)
    XCTAssertEqual(chip.commandRegister & 0xff0f, 0xa500, "no operation selected, other bits kept")
  }

  func testEveryOperationOfAChipsetStoreIsEndedAndCountedTwice() throws {
    let firmware = FirmwareStore(logBytes: 4096)
    let chip = ChipsetStore(store: firmware)
    var store = try make(chip).get()
    XCTAssertEqual(write(&store, panicRecord(100)), .success)
    // End adds one through the variables, then two and minus one in place.
    XCTAssertEqual(chip.ended, 2)
  }

  func testAMoveTheCompositionRefusesFailsTheOperation() throws {
    let firmware = FirmwareStore(logBytes: 4096)
    let chip = ChipsetStore(store: firmware)
    var store = try make(chip).get()
    chip.refuseMoves = true
    XCTAssertEqual(write(&store, panicRecord(100)), .failed)
    XCTAssertEqual(firmware.writes, 0, "the operation was never started")
    XCTAssertEqual(chip.commandRegister & 0xf, 0, "but it was ended")
  }

  // MARK: The table

  func testParsingTouchesOnlyWhatDescribesTheLogRange() throws {
    let firmware = FirmwareStore(logBytes: 4096)
    let device = ActionDevice(store: firmware)
    let store = try make(device).get()
    XCTAssertEqual(device.mapped?.0, ActionDevice.logAddress)
    XCTAssertEqual(device.mapped?.1, 4096)
    XCTAssertEqual(store.logBytes, 4096)
    XCTAssertEqual(firmware.writes + firmware.reads + firmware.clears, 0)
    XCTAssertEqual(device.operation, 0, "no operation was begun")
  }

  func testADamagedTableIsRefusedBeforeAnyRegisterIsTouched() {
    var table = ActionDevice.table
    table[60] ^= 1
    let device = ActionDevice(store: FirmwareStore(logBytes: 4096))
    XCTAssertEqual(make(device, table: table).failure, .damaged)
    XCTAssertEqual(make(device, table: errorStoreTable(ActionDevice.entries, signature: "EINJ")).failure, .damaged)
    XCTAssertEqual(make(device, table: Array(ActionDevice.table.dropLast())).failure, .damaged)
    var counted = ActionDevice.table
    counted[44] &+= 1
    counted[9] &-= 1
    XCTAssertEqual(make(device, table: counted).failure, .damaged)
    XCTAssertNil(device.mapped)
    XCTAssertEqual(device.value, 0)
  }

  func testATableLackingANeededActionIsRefused() {
    for action in [0x0, 0x1, 0x2, 0x3, 0x4, 0x5, 0x6, 0x7, 0x9, 0xd, 0xe] as [UInt8] {
      let entries = ActionDevice.entries.filter { $0.action != action }
      let device = ActionDevice(store: FirmwareStore(logBytes: 4096))
      XCTAssertEqual(make(device, table: errorStoreTable(entries)).failure, .incomplete, "\(action)")
      XCTAssertNil(device.mapped)
    }
    // The record count, the next identifier, the attributes and the
    // timings are not needed.
    let entries = ActionDevice.entries.filter { ![0x8, 0xa, 0xf, 0x10].contains($0.action) }
    XCTAssertNil(make(ActionDevice(store: FirmwareStore(logBytes: 4096)), table: errorStoreTable(entries)).failure)
  }

  func testInstructionsTheDriverCannotCarryOutAreRefused() {
    func refused(_ change: (inout TableEntry) -> Void) -> ErrorStoreTableError? {
      var entries = ActionDevice.entries
      change(&entries[5])
      return make(ActionDevice(store: FirmwareStore(logBytes: 4096)), table: errorStoreTable(entries)).failure
    }
    XCTAssertEqual(refused { $0.instruction = 0x13 }, .unsupportedInstruction)
    XCTAssertEqual(refused { $0.space = 2 }, .unsupportedInstruction)
    XCTAssertEqual(refused { $0.access = 5 }, .unsupportedInstruction)
    XCTAssertEqual(refused { $0.access = 0; $0.bits = 24 }, .unsupportedInstruction)
    XCTAssertEqual(refused { $0.address = 0 }, .unsupportedInstruction)
    XCTAssertEqual(refused { $0.shift = 32 }, .unsupportedInstruction)
    XCTAssertEqual(refused { $0.space = 1 }, .unsupportedInstruction, "no I/O port that high")
    XCTAssertEqual(refused { $0.space = 1; $0.address = 0x400; $0.access = 4 }, .unsupportedInstruction)
    XCTAssertNil(refused { $0.access = 0; $0.bits = 32 }, "the register width decides")
    XCTAssertEqual(make(ActionDevice(store: FirmwareStore(logBytes: 4096)), capacity: 10).failure, .tooManyInstructions)
  }

  func testALogRangeTheKernelCannotUseIsRefused() {
    let nonVolatile = ActionDevice(store: FirmwareStore(logBytes: 4096))
    nonVolatile.attributes = 2
    XCTAssertEqual(make(nonVolatile).failure, .unusableRange)
    XCTAssertNil(nonVolatile.mapped)
    let slow = ActionDevice(store: FirmwareStore(logBytes: 4096))
    slow.attributes = 4
    XCTAssertNil(make(slow).failure, "slow memory is still usable")
    let unmapped = ActionDevice(store: FirmwareStore(logBytes: 4096))
    unmapped.refuseMap = true
    XCTAssertEqual(make(unmapped).failure, .unusableRange)
  }

  func testAnActionThatJumpsForeverOrOutsideItselfFails() throws {
    // Check-busy that loops on itself, and one that jumps past its end.
    for target in [0, 2] as [UInt64] {
      var entries = ActionDevice.entries.filter { $0.action != 0x6 }
      entries.append(TableEntry(action: 0x6, instruction: 0x04, access: 0, address: 0))
      entries.append(TableEntry(action: 0x6, instruction: 0x0f, access: 0, address: 0, value: target))
      let firmware = FirmwareStore(logBytes: 4096)
      var store = try make(ActionDevice(store: firmware), table: errorStoreTable(entries)).get()
      XCTAssertEqual(write(&store, panicRecord(100)), .failed, "target \(target)")
    }
  }

  func testAWaitTheFirmwareAsksForIsChargedToTheBudget() throws {
    var entries = ActionDevice.entries
    entries.append(TableEntry(action: 0x0, instruction: 0x0c, access: 0, address: 0, value: 400))
    let firmware = FirmwareStore(logBytes: 4096)
    var store = try make(ActionDevice(store: firmware), table: errorStoreTable(entries)).get()
    XCTAssertEqual(write(&store, panicRecord(9000), budget: 1_000), .failed)
    XCTAssertLessThanOrEqual(firmware.stalledMicroseconds, 1_000)
    XCTAssertEqual(firmware.writes, 2, "the third chunk's wait did not fit")
  }
}

extension Result where Success: ~Copyable {
  fileprivate var failure: Failure? {
    switch self {
    case .failure(let error): return error
    case .success: return nil
    }
  }
}
