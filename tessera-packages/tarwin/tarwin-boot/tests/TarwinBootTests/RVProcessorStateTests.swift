import TarwinBoot
import Testing

private func rvStateMADT(_ records: [UInt8]) -> [UInt8] {
  var table = Array(repeating: UInt8(0), count: 44) + records
  table.replaceSubrange(0..<4, with: "APIC".utf8)
  for i in 0..<4 { table[4 + i] = UInt8(truncatingIfNeeded: table.count >> (8 * i)) }
  table[8] = 5
  table[9] = 0 &- table.reduce(0, &+)
  return table
}

private func rvLittle32(_ value: UInt32) -> [UInt8] {
  [
    UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8),
    UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 24),
  ]
}

private func rvLittle64(_ value: UInt64) -> [UInt8] {
  [
    UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8),
    UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 24),
    UInt8(truncatingIfNeeded: value >> 32), UInt8(truncatingIfNeeded: value >> 40),
    UInt8(truncatingIfNeeded: value >> 48), UInt8(truncatingIfNeeded: value >> 56),
  ]
}

private func hartInterruptController(_ id: UInt64, uid: UInt32) -> [UInt8] {
  var record = Array(repeating: UInt8(0), count: 36)
  record[0] = 24
  record[1] = 36
  record[2] = 1
  record.replaceSubrange(4..<8, with: rvLittle32(1))
  record.replaceSubrange(8..<16, with: rvLittle64(id))
  record.replaceSubrange(16..<20, with: rvLittle32(uid))
  return record
}

private func rvInventory(_ ids: [UInt64]) -> [FirmwareProcessor]? {
  var output = Array(repeating: FirmwareProcessor.empty, count: ids.count)
  return output.withUnsafeMutableBufferPointer { storage in
    let records = ids.enumerated().flatMap { hartInterruptController($0.element, uid: UInt32($0.offset)) }
    guard let count = madtProcessors(
      HostBytes(rvStateMADT(records)), family: .rv64, into: storage)
    else { return nil }
    return Array(storage.prefix(count))
  }
}

@Test func rvHoldRequiresBootStartedAndEverySecondaryStopped() throws {
  let ids: [UInt64] = [0, 1, 2]
  let inventory = try #require(rvInventory(ids))
  inventory.withUnsafeBufferPointer { processors in
    var queries: [UInt64] = []
    let held = rvSecondaryHartsHeld(inventory: processors, bootHardwareID: ids[0]) { id in
      queries.append(id)
      return id == ids[0] ? .started : .stopped
    }
    #expect(held)
    #expect(queries == ids)

    #expect(!rvSecondaryHartsHeld(inventory: processors, bootHardwareID: ids[0]) { _ in .stopped })
    #expect(!rvSecondaryHartsHeld(inventory: processors, bootHardwareID: ids[0]) { _ in .started })
    #expect(!rvSecondaryHartsHeld(inventory: processors, bootHardwareID: ids[0]) { _ in nil })
    #expect(!rvSecondaryHartsHeld(inventory: processors, bootHardwareID: ids[0]) { _ in nil })
    #expect(!rvSecondaryHartsHeld(inventory: processors, bootHardwareID: 3) { id in
      id == 3 ? .started : .stopped
    })
    #expect(!rvSecondaryHartsHeld(inventory: processors, bootHardwareID: .max) { _ in nil })
  }
}
