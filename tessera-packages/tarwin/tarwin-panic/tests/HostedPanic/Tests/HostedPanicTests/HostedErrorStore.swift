import TarwinTrace

/// The firmware's persistent error store of the hosted machine (ACPI
/// 18.5): what it keeps survives a reset that loses the reserved RAM. The
/// kernel reaches it as the Error Record Serialization Table describes: an
/// action register that takes an action's number, a value register, and
/// the error log address range a record is exchanged through.
final class HostedErrorStore: ErstPlatform, @unchecked Sendable {
  static let registers: UInt64 = 0xfebf_0000
  static let rangeBase: UInt64 = 0xfea0_0000

  private(set) var records: [(id: UInt64, bytes: [UInt8])] = []
  /// Bytes of records the store has room for.
  var capacityBytes: Int
  /// The firmware never finishes an operation.
  var neverReady = false
  private(set) var stalledMicroseconds: UInt64 = 0
  private(set) var executed = 0

  private var range: [UInt8]
  private let table: [UInt8]
  private var value: UInt64 = 0
  private var operation = 0
  private var offset: UInt64 = 0
  private var identifier: UInt64 = 0
  private var status: UInt64 = 0
  /// Where GET_RECORD_IDENTIFIER stands among the records.
  private var cursor = 0

  init(rangeBytes: Int, capacityBytes: Int = 4 << 20) {
    range = [UInt8](repeating: 0, count: rangeBytes)
    self.capacityBytes = capacityBytes
    table = Self.makeTable()
  }

  // MARK: The firmware

  private func word(_ at: Int, _ count: Int) -> UInt64 {
    (0..<count).reduce(0) { $0 | UInt64(range[at + $1]) << (8 * UInt64($1)) }
  }

  /// One EXECUTE_OPERATION; the command status it ends with.
  private func execute() -> UInt64 {
    executed += 1
    let start = Int(offset)
    switch operation {
    case 1:
      guard start + 128 <= range.count, Array(range[start..<start + 4]) == Array("CPER".utf8)
      else { return 3 }
      let length = Int(word(start + 20, 4))
      let id = word(start + 96, 8)
      guard length >= 128, start + length <= range.count, id != 0, id != .max else { return 3 }
      let held = records.reduce(0) { $0 + ($1.id == id ? 0 : $1.bytes.count) }
      guard held + length <= capacityBytes else { return 1 }
      let bytes = Array(range[start..<start + length])
      if let index = records.firstIndex(where: { $0.id == id }) {
        records[index].bytes = bytes
      } else {
        records.append((id, bytes))
      }
      return 0
    case 2:
      guard !records.isEmpty else { return 4 }
      guard
        let record = identifier == 0 ? records.first : records.first(where: { $0.id == identifier })
      else { return 5 }
      guard start + record.bytes.count <= range.count else { return 3 }
      range.replaceSubrange(start..<start + record.bytes.count, with: record.bytes)
      return 0
    case 3:
      guard let index = records.firstIndex(where: { $0.id == identifier }) else { return 5 }
      records.remove(at: index)
      cursor = 0
      return 0
    default:
      return 3
    }
  }

  private func act(_ action: UInt64) {
    switch action {
    case 0x0: operation = 1
    case 0x1: operation = 2
    case 0x2: operation = 3
    case 0x3: operation = 0
    case 0x4: offset = value
    case 0x5:
      guard value == 0x9c else { break }
      // Firmware that never answers has not carried the operation out either.
      if neverReady { executed += 1 } else { status = execute() }
    case 0x6: value = neverReady ? 1 : 0
    case 0x7: value = status
    case 0x8:
      if records.isEmpty {
        value = .max
      } else {
        value = records[cursor % records.count].id
        cursor += 1
      }
    case 0x9: identifier = value
    case 0xa: value = UInt64(records.count)
    case 0xd: value = Self.rangeBase
    case 0xe: value = UInt64(range.count)
    case 0xf: value = 0
    default: break
    }
  }

  /// A record a different operating system left in the store.
  func leaveForeignRecord(identifier: UInt64, bytes: Int) {
    var record = [UInt8](repeating: 0x5a, count: bytes)
    record.replaceSubrange(0..<4, with: Array("CPER".utf8))
    records.append((identifier, record))
  }

  // MARK: The table

  private static func makeTable() -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 48)
    func put(_ at: Int, _ value: UInt64, _ count: Int) {
      for index in 0..<count { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (8 * UInt64(index))) }
    }
    /// One instruction entry: `register` 0 is the action register (32 bits),
    /// 1 the value register (64 bits).
    func entry(_ action: UInt8, _ instruction: UInt8, register: UInt64, value: UInt64 = 0) {
      let base = bytes.count
      bytes += [UInt8](repeating: 0, count: 32)
      bytes[base] = action
      bytes[base + 1] = instruction
      bytes[base + 5] = register == 0 ? 32 : 64
      bytes[base + 7] = register == 0 ? 3 : 4
      put(base + 8, registers + register * 8, 8)
      put(base + 16, value, 8)
      put(base + 24, register == 0 ? 0xffff_ffff : .max, 8)
    }
    let readRegister: UInt8 = 0, readRegisterValue: UInt8 = 1
    let writeRegister: UInt8 = 2, writeRegisterValue: UInt8 = 3
    func act(_ action: UInt8) { entry(action, writeRegisterValue, register: 0, value: UInt64(action)) }
    var entries: UInt64 = 0
    // Begin write, read, clear; end.
    for action: UInt8 in 0x0...0x3 {
      act(action)
      entries += 1
    }
    // Parameters: the value, then the action that takes it.
    for action: UInt8 in [0x4, 0x9] {
      entry(action, writeRegister, register: 1)
      act(action)
      entries += 2
    }
    entry(0x5, writeRegisterValue, register: 1, value: 0x9c)
    act(0x5)
    act(0x6)
    entry(0x6, readRegisterValue, register: 1, value: 1)
    entries += 4
    // Queries: the action, then its answer.
    for action: UInt8 in [0x7, 0x8, 0xa, 0xd, 0xe, 0xf] {
      act(action)
      entry(action, readRegister, register: 1)
      entries += 2
    }
    bytes.replaceSubrange(0..<4, with: Array("ERST".utf8))
    put(4, UInt64(bytes.count), 4)
    bytes[8] = 1
    put(36, ErstLayout.serializationHeaderBytes, 4)
    put(44, entries, 4)
    bytes[9] = 0 &- bytes.reduce(0, &+)
    return bytes
  }

  // MARK: ErstPlatform

  var tableBytes: UInt64 { UInt64(table.count) }
  func tableByte(_ offset: UInt64) -> UInt8 { table[Int(offset)] }

  func readRegister(space: UInt8, address: UInt64, bytes: UInt8) -> UInt64? {
    guard space == 0, address == Self.registers + 8, bytes == 8 else { return nil }
    return value
  }

  func writeRegister(space: UInt8, address: UInt64, bytes: UInt8, value: UInt64) -> Bool {
    guard space == 0 else { return false }
    switch (address, bytes) {
    case (Self.registers, 4): act(value)
    case (Self.registers + 8, 8): self.value = value
    default: return false
    }
    return true
  }

  func loadByte(physical: UInt64) -> UInt8? {
    guard physical >= Self.rangeBase, physical - Self.rangeBase < UInt64(range.count) else {
      return nil
    }
    return range[Int(physical - Self.rangeBase)]
  }

  func storeByte(physical: UInt64, _ value: UInt8) -> Bool {
    guard physical >= Self.rangeBase, physical - Self.rangeBase < UInt64(range.count) else {
      return false
    }
    range[Int(physical - Self.rangeBase)] = value
    return true
  }

  func stall(microseconds: UInt64) { stalledMicroseconds += microseconds }
}
