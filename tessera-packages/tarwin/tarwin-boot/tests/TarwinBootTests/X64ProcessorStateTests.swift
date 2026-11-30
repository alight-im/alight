import TarwinBoot
import Testing

private func x64StateMADT(_ records: [UInt8]) -> [UInt8] {
  var table = Array(repeating: UInt8(0), count: 44) + records
  table.replaceSubrange(0..<4, with: "APIC".utf8)
  for i in 0..<4 { table[4 + i] = UInt8(truncatingIfNeeded: table.count >> (8 * i)) }
  table[8] = 5
  table[9] = 0 &- table.reduce(0, &+)
  return table
}

private func x64Little32(_ value: UInt32) -> [UInt8] {
  [
    UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8),
    UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 24),
  ]
}

private func x2apic(_ id: UInt32, uid: UInt32) -> [UInt8] {
  var record = Array(repeating: UInt8(0), count: 16)
  record[0] = 9
  record[1] = 16
  record.replaceSubrange(4..<8, with: x64Little32(id))
  record.replaceSubrange(8..<12, with: x64Little32(1))
  record.replaceSubrange(12..<16, with: x64Little32(uid))
  return record
}

private func x64Inventory(_ ids: [UInt32]) -> [FirmwareProcessor]? {
  var output = Array(repeating: FirmwareProcessor.empty, count: ids.count)
  return output.withUnsafeMutableBufferPointer { storage in
    let records = ids.enumerated().flatMap { x2apic($0.element, uid: UInt32($0.offset)) }
    guard let count = madtProcessors(
      HostBytes(x64StateMADT(records)), family: .x64, into: storage)
    else { return nil }
    return Array(storage.prefix(count))
  }
}

@Test func x64HoldRequiresBootRunningAndEveryApplicationProcessorNotStarted() throws {
  let ids: [UInt32] = [0, 1, 2]
  let inventory = try #require(x64Inventory(ids))
  inventory.withUnsafeBufferPointer { processors in
    var queries: [UInt64] = []
    let held = x64ApplicationProcessorsHeld(inventory: processors, bootHardwareID: 0) { id in
      queries.append(id)
      return id == 0 ? .running : .notStarted
    }
    #expect(held)
    #expect(queries == ids.map(UInt64.init))

    #expect(!x64ApplicationProcessorsHeld(inventory: processors, bootHardwareID: 0) { _ in
      .notStarted
    })
    #expect(!x64ApplicationProcessorsHeld(inventory: processors, bootHardwareID: 0) { _ in
      .running
    })
    #expect(!x64ApplicationProcessorsHeld(inventory: processors, bootHardwareID: 0) { _ in nil })
    #expect(!x64ApplicationProcessorsHeld(inventory: processors, bootHardwareID: 3) { id in
      id == 3 ? .running : .notStarted
    })
    #expect(!x64ApplicationProcessorsHeld(inventory: processors, bootHardwareID: UInt64(UInt32.max)) {
      _ in nil
    })
  }
}

@Test func x64HoldRejectsEmptyInventory() {
  let empty = UnsafeBufferPointer<FirmwareProcessor>(start: nil, count: 0)
  #expect(!x64ApplicationProcessorsHeld(inventory: empty, bootHardwareID: 0) { _ in .running })
}
