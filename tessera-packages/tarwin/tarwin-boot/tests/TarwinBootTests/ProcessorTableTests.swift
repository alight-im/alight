import KCore
import TarwinBoot
import Testing

private struct ForbiddenProcessorSource: ByteSource {
  func byteCount() -> UInt64 { preconditionFailure("invalid scratch must not read the source") }
  func byteAt(_ offset: UInt64) -> UInt8 { preconditionFailure("invalid scratch must not read the source") }
}

private func madt(_ records: [UInt8]) -> [UInt8] {
  var table = Array(repeating: UInt8(0), count: 44) + records
  table.replaceSubrange(0..<4, with: "APIC".utf8)
  for i in 0..<4 { table[4 + i] = UInt8(truncatingIfNeeded: table.count >> (8 * i)) }
  table[8] = 5
  table[9] = 0 &- table.reduce(0, &+)
  return table
}

private func x2APIC(_ id: UInt32) -> [UInt8] {
  let bytes = [
    UInt8(truncatingIfNeeded: id), UInt8(truncatingIfNeeded: id >> 8),
    UInt8(truncatingIfNeeded: id >> 16), UInt8(truncatingIfNeeded: id >> 24),
  ]
  return [9, 16, 0, 0] + bytes + [1, 0, 0, 0] + bytes
}

private func x2APICRecords(_ count: Int) -> [UInt8] {
  var records: [UInt8] = []
  for i in 0..<count { records += x2APIC(UInt32(i)) }
  return records
}

private func ids(_ data: [UInt8], _ family: ProcessorFamily, capacity: Int = 4) -> [UInt64]? {
  var ids = Array(repeating: FirmwareProcessor.empty, count: capacity)
  return ids.withUnsafeMutableBufferPointer {
    guard let n = madtProcessors(HostBytes(data), family: family, into: $0) else { return nil }
    return $0.prefix(n).map { $0.hardwareID }
  }
}

private func checkedMADTFailure(
  _ data: [UInt8], _ family: ProcessorFamily, capacity: Int = 4
) -> MADTProcessorInventoryFailure? {
  var output = Array(repeating: FirmwareProcessor.empty, count: capacity)
  return output.withUnsafeMutableBufferPointer {
    if case .failure(let failure) = admitMADTProcessors(
      HostBytes(data), family: family, into: $0)
    {
      return failure
    }
    return nil
  }
}

@Test func apicIDsBoundsAndAliases() {
  let local: [UInt8] = [0, 8, 7, 11, 1, 0, 0, 0]
  let extended: [UInt8] = [9, 16, 0, 0, 2, 1, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0]
  let disabled: [UInt8] = [0, 8, 0, 0, 2, 0, 0, 0]
  let unknown: [UInt8] = [128, 2]
  let records = extended + disabled + unknown + local
  let good = madt(records)
  #expect(ids(good, .x64) == [258, 11])
  #expect(ids(good, .x64, capacity: 1) == nil)
  #expect(ids(good, .arm64) == nil)
  for p in 0..<good.count { #expect(ids(Array(good.prefix(p)), .x64) == nil) }
  for suffix: [UInt8] in [
    local, [0, 8, 7, 12, 1, 0, 0, 0], [0, 8, 2, 11, 1, 0, 0, 0],
    [0, 8, 3, 255, 1, 0, 0, 0], [63], [63, 0], [0, 2],
  ] {
    #expect(ids(madt(records + suffix), .x64) == nil)
  }
  var corrupt = good
  corrupt[9] ^= 1
  #expect(ids(corrupt, .x64) == nil && ids(madt(disabled), .x64) == nil)
}

@Test func checkedMADTReportsAWrongFamilyProcessorRecordExactly() {
  let local: [UInt8] = [0, 8, 7, 11, 1, 0, 0, 0]
  #expect(
    checkedMADTFailure(madt(local), .arm64)
      == .processorRecordFamilyMismatch(recordType: 0, offset: 44))
}

@Test func checkedMADTReportsAMalformedProcessorRecordLengthExactly() {
  let local: [UInt8] = [0, 7, 7, 11, 1, 0, 0]
  #expect(
    checkedMADTFailure(madt(local), .x64)
      == .invalidProcessorRecordLength(recordType: 0, offset: 44, length: 7))
}

@Test func firmwareProcessorInventoryEnforcesTheTarwinCPULimit() {
  #expect(FirmwareProcessor.maximumCount == 4096)
  #expect(ids(madt(x2APICRecords(4096)), .x64, capacity: 4096)?.count == 4096)
  #expect(ids(madt(x2APICRecords(4097)), .x64, capacity: 4097) == nil)
}

@Test func maximumScaleInventoryPreservesFirmwareOrderAndFindsDistantDuplicates() {
  let reversed = (0..<4096).reversed().map { x2APIC(UInt32($0)) }.flatMap { $0 }
  #expect(ids(madt(reversed), .x64, capacity: 4096) == (0..<4096).reversed().map(UInt64.init))

  let distantDuplicate = x2APICRecords(4095) + x2APIC(0)
  #expect(
    checkedMADTFailure(madt(distantDuplicate), .x64, capacity: 4096)
      == .duplicateProcessorHardwareID(hardwareID: 0))
}

@Test func collidingDuplicateIndexHashesStillRequireExactIdentityEvidence() {
  // With capacity four the boot-only index has sixteen slots. Find real
  // x2APIC identities that collide in it; acceptance of the distinct pair
  // and refusal of the repeated one prove that the hash only chooses the
  // probe chain while equality remains the firmware identity itself.
  var first: UInt32?
  var second: UInt32?
  for candidate in 0..<UInt32(4096) {
    let bucket = kernelMix64(UInt64(candidate)) & 15
    if candidate == 0 { continue }
    if kernelMix64(0) & 15 == bucket {
      first = 0
      second = candidate
      break
    }
  }
  guard let first, let second else {
    Issue.record("no x2APIC hash collision found in the bounded test space")
    return
  }
  let distinct = x2APIC(first) + x2APIC(second)
  #expect(ids(madt(distinct), .x64, capacity: 4) == [UInt64(first), UInt64(second)])
  let repeated = x2APIC(first) + x2APIC(second) + x2APIC(first)
  #expect(
    checkedMADTFailure(madt(repeated), .x64, capacity: 4)
      == .duplicateProcessorHardwareID(hardwareID: UInt64(first)))
}

@Test func maximumScaleMADTInventoryBenchmark() {
  // Re-parse the largest inventory Tarwin admits. The behavioural assertion
  // is exact ordered output; the printed measurement is the boot-scale
  // benchmark for the indexed duplicate proof rather than a wall-clock gate.
  let table = madt(x2APICRecords(4096))
  let source = HostBytes(table)
  var output = Array(repeating: FirmwareProcessor.empty, count: 4096)
  let clock = ContinuousClock()
  var accepted = 0
  let elapsed = clock.measure {
    for _ in 0..<8 {
      output.withUnsafeMutableBufferPointer { storage in
        if case .success(let count) = admitMADTProcessors(source, family: .x64, into: storage),
          count == 4096, storage[0].hardwareID == 0, storage[4095].hardwareID == 4095
        {
          accepted += 1
        }
      }
    }
  }
  #expect(accepted == 8)
  print("maximum-scale MADT inventory validation, 8 passes: \(elapsed)")
}

@Test func processorScratchExtentAndAlignment() {
  let valid = HostBytes(madt([0, 8, 7, 11, 1, 0, 0, 0]))
  let wrapping = UnsafeMutableBufferPointer(
    start: UnsafeMutablePointer<FirmwareProcessor>(bitPattern: UInt.max - 7), count: 1)
  let unaligned = UnsafeMutableBufferPointer(
    start: UnsafeMutablePointer<FirmwareProcessor>(bitPattern: 1), count: 1)
  #expect(madtProcessors(valid, family: .x64, into: wrapping) == nil)
  #expect(madtProcessors(valid, family: .x64, into: unaligned) == nil)
  #expect(treeProcessors(ForbiddenProcessorSource(), family: .arm64, into: wrapping) == nil)
  #expect(treeProcessors(ForbiddenProcessorSource(), family: .arm64, into: unaligned) == nil)
}

@Test func armAffinitiesAndRiscvHartIDs() {
  var gic = Array(repeating: UInt8(0), count: 80)
  gic[0] = 11
  gic[1] = 80
  gic[12] = 1
  gic[68] = 5
  gic[72] = 3
  #expect(ids(madt(gic), .arm64) == [0x03_00000005])
  gic[71] = 1
  #expect(ids(madt(gic), .arm64) == nil)
  var rintc = Array(repeating: UInt8(0), count: 36)
  rintc[0] = 24
  rintc[1] = 36
  rintc[2] = 1
  rintc[4] = 1
  rintc[14] = 3
  #expect(ids(madt(rintc), .rv64) == [3 << 48])
  rintc[2] = 2
  #expect(ids(madt(rintc), .rv64) == nil)
}

private func checkedTreeFailure(
  _ tree: [UInt8], _ family: ProcessorFamily, capacity: Int = 4
) -> DeviceTreeProcessorInventoryFailure? {
  var output = Array(repeating: FirmwareProcessor.empty, count: capacity)
  return output.withUnsafeMutableBufferPointer {
    if case .failure(let failure) = admitTreeProcessors(HostBytes(tree), family: family, into: $0) {
      return failure
    }
    return nil
  }
}

@Test func checkedDeviceTreeInventoryCarriesArchitectureEvidence() {
  let armTree = bootInventoryMachine(cpus: [
    bootInventoryCPU(0, enableMethod: "psci"), bootInventoryCPU(1, enableMethod: "psci"),
  ])
  var arm = Array(repeating: FirmwareProcessor.empty, count: 2)
  let armCount = arm.withUnsafeMutableBufferPointer {
    admitTreeProcessors(HostBytes(armTree), family: .arm64, into: $0)
  }
  guard case .success(let armTotal) = armCount else {
    Issue.record("valid arm64 device-tree inventory refused")
    return
  }
  #expect(
    armTotal.processorCount == 2 && armTotal.treeBytes == UInt64(armTree.count)
      && arm.allSatisfy(\.usesPSCI))

  let rvTree = bootInventoryMachine(cpus: [
    bootInventoryCPU(0, extensions: ["i", "sstc", "zicntr", "ssaia"]),
    bootInventoryCPU(1, extensions: ["i", "sstc", "zicntr"]),
  ], timebaseFrequency: 10_000_000)
  var rv = Array(repeating: FirmwareProcessor.empty, count: 2)
  let rvCount = rv.withUnsafeMutableBufferPointer {
    admitTreeProcessors(HostBytes(rvTree), family: .rv64, into: $0)
  }
  guard case .success(let rvTotal) = rvCount else {
    Issue.record("valid rv64 device-tree inventory refused")
    return
  }
  #expect(
    rvTotal.processorCount == 2 && rvTotal.treeBytes == UInt64(rvTree.count)
      && rv[0].sstcFrequency == 10_000_000 && rv[0].supervisorAIA
      && !rv[1].supervisorAIA)
}

@Test func checkedDeviceTreeInventoryNamesDuplicateAndMalformedEvidence() {
  let duplicate = bootInventoryMachine(cpus: [bootInventoryCPU(1), bootInventoryCPU(1)])
  #expect(
    checkedTreeFailure(duplicate, .arm64) == .duplicateProcessorHardwareID(hardwareID: 1))
  let badReg = bootInventoryMachine(cpus: [
    bootInventoryCPU(0, regBytes: bootInventoryTreeWord(0) + bootInventoryTreeWord(0))
  ])
  #expect(checkedTreeFailure(badReg, .rv64) == .malformedCPUReg)
}

@Test func checkedDeviceTreeInventoryDistinguishesAbsentAndEmptyCPUInventory() {
  let rootOnly = bootInventoryFlatten(BootInventoryTreeNode(name: ""))
  #expect(checkedTreeFailure(rootOnly, .arm64) == .missingCPUsNode)
  #expect(checkedTreeFailure(bootInventoryMachine(cpus: []), .rv64) == .emptyInventory)
}
