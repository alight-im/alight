import TarwinBoot
import Testing

private func stateMADT(_ records: [UInt8]) -> [UInt8] {
  var table = Array(repeating: UInt8(0), count: 44) + records
  table.replaceSubrange(0..<4, with: "APIC".utf8)
  for i in 0..<4 { table[4 + i] = UInt8(truncatingIfNeeded: table.count >> (8 * i)) }
  table[8] = 5
  table[9] = 0 &- table.reduce(0, &+)
  return table
}

private func little32(_ value: UInt32) -> [UInt8] {
  [
    UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8),
    UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 24),
  ]
}

private func little64(_ value: UInt64) -> [UInt8] {
  [
    UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8),
    UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 24),
    UInt8(truncatingIfNeeded: value >> 32), UInt8(truncatingIfNeeded: value >> 40),
    UInt8(truncatingIfNeeded: value >> 48), UInt8(truncatingIfNeeded: value >> 56),
  ]
}

private func gicc(_ id: UInt64, uid: UInt32) -> [UInt8] {
  var record = Array(repeating: UInt8(0), count: 80)
  record[0] = 11
  record[1] = 80
  record.replaceSubrange(8..<12, with: little32(uid))
  record[12] = 1
  record.replaceSubrange(68..<76, with: little64(id))
  return record
}

private func armInventory(_ ids: [UInt64]) -> [FirmwareProcessor]? {
  var output = Array(repeating: FirmwareProcessor.empty, count: ids.count)
  return output.withUnsafeMutableBufferPointer { storage in
    let records = ids.enumerated().flatMap { gicc($0.element, uid: UInt32($0.offset)) }
    guard let count = madtProcessors(
      HostBytes(stateMADT(records)), family: .arm64, into: storage)
    else { return nil }
    return Array(storage.prefix(count))
  }
}

@Test func psciHoldRequiresBootOnAndEverySecondaryOff() throws {
  let ids: [UInt64] = [0, 1, 2]
  let inventory = try #require(armInventory(ids))
  inventory.withUnsafeBufferPointer { processors in
    var queries: [UInt64] = []
    let held = psciSecondaryCPUsHeld(inventory: processors, bootHardwareID: ids[0]) { id in
      queries.append(id)
      return id == ids[0] ? .on : .off
    }
    #expect(held)
    #expect(queries == ids)

    let bootOff = psciSecondaryCPUsHeld(inventory: processors, bootHardwareID: ids[0]) { _ in
      PSCIProcessorPowerState.off
    }
    #expect(!bootOff)
    let secondaryOn = psciSecondaryCPUsHeld(inventory: processors, bootHardwareID: ids[0]) { _ in
      PSCIProcessorPowerState.on
    }
    #expect(!secondaryOn)
    let unknown = psciSecondaryCPUsHeld(inventory: processors, bootHardwareID: ids[0]) { _ in
      nil
    }
    #expect(!unknown)
    let missingBoot = psciSecondaryCPUsHeld(inventory: processors, bootHardwareID: 0xff) { id in
      id == 0xff ? .on : .off
    }
    #expect(!missingBoot)
    let invalidBoot = psciSecondaryCPUsHeld(inventory: processors, bootHardwareID: 1 << 32) { _ in
      nil
    }
    #expect(!invalidBoot)
  }
}

@Test func psciHoldRejectsEmptyInventory() {
  let empty = UnsafeBufferPointer<FirmwareProcessor>(start: nil, count: 0)
  #expect(!psciSecondaryCPUsHeld(inventory: empty, bootHardwareID: 0) { _ in .on })
}
