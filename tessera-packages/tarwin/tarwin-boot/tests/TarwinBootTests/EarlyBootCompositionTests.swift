import KCore
import TarwinBoot
import Testing

private final class CompositionMemoryInventoryScratch {
  var regions: [PhysicalRegion]

  init(count: Int) {
    regions = Array(
      repeating: PhysicalRegion(base: 0, length: 0, kind: 0, attributes: 0), count: count)
  }
}

private struct CompositionFixture {
  var info: BootInfo
  var block: [UInt8]
  var map: [UInt8]
  var log: [UInt8]
  var bootSet: [UInt8]
  var blockAddress: UInt64
  var mapAddress: UInt64
  var usableBytes: UInt64
  let inventoryScratch: CompositionMemoryInventoryScratch
}

/// Writable raw storage for overlap tests. Reusing test-array storage would
/// make a regression write through memory Swift believes is immutable; this
/// storage remains writable while the composition treats its contents as the
/// immutable handoff evidence under test.
private final class CompositionWritableHandoff {
  let block: UnsafeMutableRawBufferPointer
  let map: UnsafeMutableRawBufferPointer

  init(fixture: CompositionFixture) {
    block = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
    map = UnsafeMutableRawBufferPointer.allocate(byteCount: fixture.map.count, alignment: 16)
    for index in 0..<4096 { block[index] = fixture.block[index] }
    for index in fixture.map.indices { map[index] = fixture.map[index] }
  }

  deinit {
    block.deallocate()
    map.deallocate()
  }
}


/// Writable raw storage for a measured boot-set artifact. The composition
/// treats the bytes as immutable once admitted; the test owns the allocation
/// so it can model hostile mutation without writing through memory Swift
/// believes belongs to an immutable array.
private final class CompositionWritableBootSet {
  let bytes: UnsafeMutableRawBufferPointer

  init(fixture: CompositionFixture) {
    bytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: fixture.bootSet.count, alignment: 16)
    for index in fixture.bootSet.indices { bytes[index] = fixture.bootSet[index] }
  }

  deinit { bytes.deallocate() }
}

private func admitWritableComposition(
  _ fixture: CompositionFixture, handoff: CompositionWritableHandoff,
  into composition: inout EarlyBootComposition
) -> EarlyBootCompositionFailure? {
  let trainHistory = [TarwinTrainVersion.current]
  return trainHistory.withUnsafeBufferPointer { history in
    let blockBytes = UnsafeRawBufferPointer(
      start: handoff.block.baseAddress, count: handoff.block.count)
    let mapBytes = UnsafeRawBufferPointer(
      start: handoff.map.baseAddress, count: handoff.map.count)
    if case .failure(let failure) = composition.admitHandoff(
      block: blockBytes, at: fixture.blockAddress,
      map: mapBytes, at: fixture.mapAddress,
      currentTrain: .current, trainHistory: history)
    { return failure }
    return nil
  }
}

private func establishWritableCompositionInventory(
  _ fixture: CompositionFixture, handoff: CompositionWritableHandoff,
  into composition: inout EarlyBootComposition
) -> EarlyBootCompositionFailure? {
  let mapBytes = UnsafeRawBufferPointer(
    start: handoff.map.baseAddress, count: handoff.map.count)
  return fixture.inventoryScratch.regions.withUnsafeMutableBufferPointer { scratch in
    if case .failure(let failure) = composition.establishMemoryInventory(
      map: mapBytes, at: fixture.mapAddress, scratch: scratch)
    { return failure }
    return nil
  }
}

private func admitWritableCompositionACPIInventory(
  fixture: CompositionFixture, handoff: CompositionWritableHandoff,
  into composition: inout EarlyBootComposition,
  scratch: CompositionACPIInventoryScratch, admitHold: Bool = true
) -> EarlyBootCompositionFailure? {
  let mapBytes = UnsafeRawBufferPointer(
    start: handoff.map.baseAddress, count: handoff.map.count)
  var count = 0
  switch composition.admitACPIProcessorInventory(
    compositionACPIMemory(), family: .x64, into: scratch.storage,
    map: mapBytes, at: fixture.mapAddress)
  {
  case .failure(let failure): return failure
  case .success(let admitted): count = admitted
  }
  if admitHold {
    let processors = UnsafeBufferPointer(rebasing: scratch.storage[..<count])
    guard admitCompositionX64SecondaryHold(into: &composition, processors: processors)
    else { return .secondaryProcessorHoldInventoryMismatch }
  }
  admitCompositionTrampoline(&composition)
  return nil
}

private func fixtureBootSet() -> [UInt8] {
  // The pinned boot-set bytes are write evidence in the overlap proofs:
  // hostile-overlap tests alias them with scratch. Direct-construction
  // tests exercise the composition's post-construction refusals, while
  // composition-mediated admission proves the same overlap before any
  // initialization write. The global
  // verification boot set is shared copy-on-write storage, so every
  // fixture pins its own copy: one test's caller-side writes can never
  // destroy the measurement authority a parallel test is still verifying.
  verificationBootSet.map { $0 }
}

private func compositionFixture(
  usableRegions: [PhysicalRegion], extraRegions: [PhysicalRegion] = [],
  firmwareCoverageLength: UInt64 = 0x1000, mapStreamBase: UInt64 = 0x12000
) -> CompositionFixture {
  var regions = [
    PhysicalRegion(base: 0x10000, length: 0x1000, kind: 8, attributes: 0),
    PhysicalRegion(base: mapStreamBase, length: 0x1000, kind: 8, attributes: 0),
    PhysicalRegion(base: 0x20000, length: 0x1800, kind: 7, attributes: 0),
    PhysicalRegion(base: 0x30000, length: 0x800, kind: 1, attributes: 0),
    PhysicalRegion(base: 0x30800, length: 0x800, kind: 5, attributes: 0),
    PhysicalRegion(base: 0x40000, length: 0x1000, kind: 1, attributes: 0),
    PhysicalRegion(base: 0x50000, length: firmwareCoverageLength, kind: 1, attributes: 0),
  ]
  regions.append(contentsOf: usableRegions)
  regions.append(contentsOf: extraRegions)
  // The descriptor stream's own backing must cover every byte the enlarged
  // test machine admits, not merely the small fixture's first page. Keep the
  // reservation page-granular because boot memory ownership is handed out in
  // pages even though the byte protocol itself only requires exact coverage.
  let mapStreamBytes = UInt64(regions.count) * 32
  regions[1] = PhysicalRegion(
    base: mapStreamBase, length: (mapStreamBytes + 0xfff) & ~0xfff, kind: 8, attributes: 0)
  regions.sort { $0.base < $1.base }
  let log = verificationLog()
  var info = emptyBootInfo()
  info.year = 26
  info.month = 11
  info.week = 1
  info.mapAddress = mapStreamBase
  info.deviceTree = 0x50000
  info.rsdp = 0x50800
  info.mapCount = UInt64(regions.count)
  info.bootSet = 0x20000
  info.bootSetSize = UInt64(verificationBootSet.count)
  info.logAddress = 0x30000
  info.logSize = UInt64(log.count)
  info.kernelVirtual = 0xffff_8000_0000_4000
  info.kernelPhysical = 0x40000
  info.slot = 1
  info.security = 1
  info.entropy0 = 0x9e37_79b9_7f4a_7c15
  info.entropy3 = 0x243f_6a88_85a3_08d3
  var map: [UInt8] = []
  for region in regions {
    for offset in 0..<32 { map.append(regionByte(region, offset: UInt64(offset))) }
  }
  let usable = usableRegions.reduce(UInt64(0)) { $0 + $1.length }
  return CompositionFixture(
    info: info, block: (0..<4096).map { bootInfoByte(info, offset: UInt64($0)) },
    map: map, log: log, bootSet: fixtureBootSet(),
    blockAddress: 0x10000, mapAddress: mapStreamBase, usableBytes: usable,
    inventoryScratch: CompositionMemoryInventoryScratch(count: regions.count))
}

/// A handoff whose device-tree header prefix is validly reserved while the
/// remainder of the complete flattened tree is either unbacked or allocator-
/// usable. TBIB's structural proof covers only the 40-byte prefix, so these
/// originally admitted maps exercise complete-tree ownership without the
/// post-admission substitutions BO-160 correctly rejects as fingerprints.
private func partialDeviceTreeOwnershipFixture(usableTail: Bool) -> CompositionFixture {
  let tail = usableTail
    ? [PhysicalRegion(base: 0x50028, length: 0xfd8, kind: 0, attributes: 0)] : []
  var fixture = compositionFixture(
    usableRegions: twoUsableRegions(), extraRegions: tail, firmwareCoverageLength: 0x28)
  fixture.info.rsdp = 0
  fixture.block = (0..<4096).map { bootInfoByte(fixture.info, offset: UInt64($0)) }
  return fixture
}

/// A handoff whose checksum-covered RSDP is validly reserved while the XSDT
/// and MADT chain beyond the structural prefix is unbacked or allocator-
/// usable. This is the ownership hole structural TBIB validation cannot
/// close because revision 1 proves only the fixed RSDP prefix.
private func partialACPIChainOwnershipFixture(usableTail: Bool) -> CompositionFixture {
  let tail = usableTail
    ? [PhysicalRegion(base: 0x50824, length: 0x7dc, kind: 0, attributes: 0)] : []
  var fixture = compositionFixture(
    usableRegions: twoUsableRegions(), extraRegions: tail, firmwareCoverageLength: 0x824)
  fixture.info.deviceTree = 0
  fixture.block = (0..<4096).map { bootInfoByte(fixture.info, offset: UInt64($0)) }
  return fixture
}

private func admitCompositionMeasuredBoot(
  _ fixture: CompositionFixture, into composition: inout EarlyBootComposition
) -> EarlyBootCompositionFailure? {
  fixture.log.withUnsafeBytes { log in
    fixture.bootSet.withUnsafeBytes { bootSet in
      if case .failure(let failure) = composition.admitMeasuredBoot(
        log: log, at: fixture.info.logAddress,
        bootSet: bootSet, at: fixture.info.bootSet,
        readPCR: livePCRReader(for: fixture.log))
      { return failure }
      return nil
    }
  }
}

private func establishCompositionInventory(
  _ fixture: CompositionFixture, into composition: inout EarlyBootComposition,
  at mapAddress: UInt64? = nil
) -> EarlyBootCompositionFailure? {
  fixture.map.withUnsafeBytes { map in
    fixture.inventoryScratch.regions.withUnsafeMutableBufferPointer { scratch in
      if case .failure(let failure) = composition.establishMemoryInventory(
        map: map, at: mapAddress ?? fixture.mapAddress, scratch: scratch)
      { return failure }
      return nil
    }
  }
}

private func admitComposition(
  _ fixture: CompositionFixture, into composition: inout EarlyBootComposition
) -> EarlyBootCompositionFailure? {
  let trainHistory = [TarwinTrainVersion.current]
  return trainHistory.withUnsafeBufferPointer { history in
    fixture.block.withUnsafeBytes { block in
      fixture.map.withUnsafeBytes { map in
        if case .failure(let failure) = composition.admitHandoff(
          block: block, at: fixture.blockAddress, map: map, at: fixture.mapAddress,
          currentTrain: .current, trainHistory: history)
        { return failure }
        return nil
      }
    }
  }
}

/// Admit the fixture kernel's exact measured extent. The fixture reserves
/// precisely the one 4 KiB page at the immutable kernel base, so this is the
/// same ownership proof a production kernel performs with its measured image
/// geometry; direct aarch64/rv64 entry tests then use entries inside it.
private func admitCompositionKernelImage(
  _ fixture: CompositionFixture, into composition: inout EarlyBootComposition
) -> EarlyBootCompositionFailure? {
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitKernelImageExtent(
      physicalBase: fixture.info.kernelPhysical, length: 0x1000,
      map: map, at: fixture.mapAddress)
    { return failure }
    return nil
  }
}

private func twoUsableRegions() -> [PhysicalRegion] {
  // The low region backs the architectural below-1-MiB x64 secondary-entry
  // trampoline window. It begins exactly where the fixture's firmware and
  // handoff placements end, so the sorted descriptor order of those
  // placements is unchanged, and it ends before the wakeup-mailbox page
  // fixtures place at 0x60000.
  [
    PhysicalRegion(base: 0x51000, length: 0xF000, kind: 0, attributes: 0),
    PhysicalRegion(base: 0x100000, length: 0x800000, kind: 0, attributes: 0),
    PhysicalRegion(base: 0x900000, length: 0x800000, kind: 0, attributes: 0),
  ]
}

/// The test machine's x64 trampoline page: inside the low usable region,
/// page-aligned and below the architectural 1 MiB startup window end.
private let compositionTrampolinePage: UInt64 = 0x58000

/// Admit the test machine's trampoline when the composition's memory
/// inventory exists. x64 controller validation requires the artifact, so
/// every realistic x64 boot flow in this file carries it; the exact
/// admission evidence itself is exercised by dedicated tests.
private func admitCompositionTrampoline(_ composition: inout EarlyBootComposition) {
  _ = composition.admitX64TrampolinePage(physical: compositionTrampolinePage)
}

private func putLE(_ bytes: inout [UInt8], at offset: Int, value: UInt64, width: Int) {
  for index in 0..<width {
    bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(8 * index))
  }
}

private func compositionCRC32(_ bytes: [UInt8], count: Int, zeroing checksumOffset: Int) -> UInt32 {
  var crc: UInt32 = 0xffff_ffff
  for index in 0..<count {
    let byte = (checksumOffset..<(checksumOffset + 4)).contains(index) ? UInt8(0) : bytes[index]
    crc ^= UInt32(byte)
    for _ in 0..<8 {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xedb8_8320 : crc >> 1
    }
  }
  return ~crc
}

private let compositionSystemTableBase = 0x50040
private let compositionRuntimeTableBase = 0x50100
private let compositionSystemTableBytes = 120
private let compositionRuntimeTableBytes = 24 + 14 * 8

private func uefiRuntimeMemory(
  requiredAbsent service: UEFIRuntimeService? = nil,
  runtimeTableBase: Int = compositionRuntimeTableBase
) -> HostBytes {
  var bytes = Array(repeating: UInt8(0), count: 0x50200)
  putLE(
    &bytes, at: compositionSystemTableBase, value: UEFITableLayout.systemTableSignature, width: 8)
  putLE(&bytes, at: compositionSystemTableBase + 8, value: UInt64(2 << 16), width: 4)
  putLE(
    &bytes, at: compositionSystemTableBase + 12, value: UInt64(compositionSystemTableBytes), width: 4)
  putLE(
    &bytes, at: compositionSystemTableBase + Int(UEFITableLayout.runtimeServicesPointerOffset),
    value: UInt64(runtimeTableBase), width: 8)
  putLE(
    &bytes, at: runtimeTableBase, value: UEFITableLayout.runtimeServicesSignature, width: 8)
  putLE(&bytes, at: runtimeTableBase + 8, value: UInt64(2 << 16), width: 4)
  putLE(
    &bytes, at: runtimeTableBase + 12, value: UInt64(compositionRuntimeTableBytes), width: 4)
  for raw in UInt8(0)..<UInt8(14) {
    guard let entry = UEFIRuntimeService(rawValue: raw) else { continue }
    putLE(
      &bytes, at: runtimeTableBase + Int(entry.tableOffset),
      value: service == entry ? 0 : 0x6000 + UInt64(raw) * 16, width: 8)
  }
  putLE(&bytes, at: compositionSystemTableBase + 16, value: 0, width: 4)
  putLE(&bytes, at: runtimeTableBase + 16, value: 0, width: 4)
  let systemSlice = Array(
    bytes[compositionSystemTableBase..<(compositionSystemTableBase + compositionSystemTableBytes)])
  putLE(
    &bytes, at: compositionSystemTableBase + 16,
    value: UInt64(compositionCRC32(
      systemSlice, count: compositionSystemTableBytes, zeroing: 16)),
    width: 4)
  let runtimeSlice = Array(
    bytes[runtimeTableBase..<(runtimeTableBase + compositionRuntimeTableBytes)])
  putLE(
    &bytes, at: runtimeTableBase + 16,
    value: UInt64(compositionCRC32(
      runtimeSlice, count: compositionRuntimeTableBytes, zeroing: 16)),
    width: 4)
  return HostBytes(bytes)
}

private func uefiCompositionFixture(extraRegions: [PhysicalRegion] = []) -> CompositionFixture {
  var fixture = compositionFixture(
    usableRegions: twoUsableRegions(),
    extraRegions: [PhysicalRegion(base: 0x6000, length: 0x1000, kind: 2, attributes: 0)] + extraRegions)
  fixture.info.uefiTable = UInt64(compositionSystemTableBase)
  fixture.block = (0..<4096).map { bootInfoByte(fixture.info, offset: UInt64($0)) }
  return fixture
}

private let compositionACPIRSDP = 0x50800
private let compositionACPIXSDT = 0x50840
private let compositionACPIMADT = 0x50880
private let compositionACPIFADT = 0x50A00
private let compositionACPISPCR = 0x50C00
private let compositionACPITPM2 = 0x50E00

private func putHostLE(_ memory: inout HostBytes, at offset: Int, value: UInt64, width: Int) {
  for index in 0..<width {
    memory.putByte(UInt64(offset + index), value: UInt8(truncatingIfNeeded: value >> UInt64(8 * index)))
  }
}

private func checksumHostACPI(
  _ memory: inout HostBytes, start: Int, length: Int, checksumOffset: Int
) {
  memory.putByte(UInt64(start + checksumOffset), value: 0)
  var sum: UInt8 = 0
  for index in 0..<length { sum &+= memory.byteAt(UInt64(start + index)) }
  memory.putByte(UInt64(start + checksumOffset), value: 0 &- sum)
}

private func compositionLocalAPIC(uid: UInt8, id: UInt8) -> [UInt8] {
  [0, 8, uid, id, 1, 0, 0, 0]
}

private func compositionGICC(mpidr: UInt64, uid: UInt32) -> [UInt8] {
  var record = Array(repeating: UInt8(0), count: 80)
  record[0] = 11
  record[1] = 80
  putLE(&record, at: 8, value: UInt64(uid), width: 4)
  putLE(&record, at: 12, value: 1, width: 4)
  putLE(&record, at: 68, value: mpidr, width: 8)
  return record
}

private func compositionSPCRTable(
  interfaceType: UInt8 = 0, addressSpace: UInt8 = 1, baseAddress: UInt64 = 0x3f8,
  flowControl: UInt8 = 0
) -> [UInt8] {
  var table = Array(repeating: UInt8(0), count: 90)
  table.replaceSubrange(0..<4, with: "SPCR".utf8)
  putLE(&table, at: 4, value: 90, width: 4)
  table[8] = 4
  table[36] = interfaceType
  table[40] = addressSpace
  table[41] = 8
  table[43] = 1
  putLE(&table, at: 44, value: baseAddress, width: 8)
  table[58] = 7
  table[60] = 1
  table[61] = flowControl
  table[62] = 2
  putLE(&table, at: 64, value: 0xffff, width: 2)
  putLE(&table, at: 66, value: 0xffff, width: 2)
  putLE(&table, at: 76, value: 1_843_200, width: 4)
  putLE(&table, at: 84, value: 2, width: 2)
  putLE(&table, at: 86, value: 88, width: 2)
  table[88] = 46
  table[89] = 0
  var sum: UInt8 = 0
  for byte in table { sum &+= byte }
  table[9] = 0 &- sum
  return table
}

private func compositionTPM2Table(
  startMethod: UInt32 = 7, controlAddress: UInt64 = 0x70000,
  logMinimumLength: UInt32 = 0, logAddress: UInt64 = 0
) -> [UInt8] {
  var table = Array(repeating: UInt8(0), count: 76)
  table.replaceSubrange(0..<4, with: "TPM2".utf8)
  putLE(&table, at: 4, value: 76, width: 4)
  table[8] = 4
  putLE(&table, at: 40, value: controlAddress, width: 8)
  putLE(&table, at: 48, value: UInt64(startMethod), width: 4)
  putLE(&table, at: 64, value: UInt64(logMinimumLength), width: 4)
  putLE(&table, at: 68, value: logAddress, width: 8)
  var sum: UInt8 = 0
  for byte in table { sum &+= byte }
  table[9] = 0 &- sum
  return table
}

private func compositionACPIMemory(
  records: [UInt8]? = nil, count: Int = 0x51000, includeFADT: Bool = false,
  includeSPCR: Bool = false, spcr: [UInt8]? = nil,
  includeTPM2: Bool = false, tpm2: [UInt8]? = nil
) -> HostBytes {
  var memory = HostBytes(count: count)
  let records = records
    ?? (compositionLocalAPIC(uid: 11, id: 11) + compositionLocalAPIC(uid: 22, id: 22))

  putHostLE(
    &memory, at: compositionACPIRSDP, value: ACPIFirmwareTableLayout.rsdpSignature, width: 8)
  putHostLE(&memory, at: compositionACPIRSDP + 15, value: 2, width: 1)
  putHostLE(
    &memory, at: compositionACPIRSDP + 20, value: ACPIFirmwareTableLayout.rsdpBytes, width: 4)
  putHostLE(&memory, at: compositionACPIRSDP + 24, value: UInt64(compositionACPIXSDT), width: 8)
  checksumHostACPI(&memory, start: compositionACPIRSDP, length: 20, checksumOffset: 8)
  checksumHostACPI(&memory, start: compositionACPIRSDP, length: 36, checksumOffset: 32)

  var entries = [compositionACPIMADT]
  if includeFADT { entries.append(compositionACPIFADT) }
  if includeSPCR { entries.append(compositionACPISPCR) }
  if includeTPM2 { entries.append(compositionACPITPM2) }
  let xsdtBytes = 36 + 8 * entries.count
  putHostLE(
    &memory, at: compositionACPIXSDT, value: UInt64(ACPIFirmwareTableLayout.xsdtSignature),
    width: 4)
  putHostLE(&memory, at: compositionACPIXSDT + 4, value: UInt64(xsdtBytes), width: 4)
  putHostLE(&memory, at: compositionACPIXSDT + 8, value: 2, width: 1)
  for (index, entry) in entries.enumerated() {
    putHostLE(&memory, at: compositionACPIXSDT + 36 + 8 * index, value: UInt64(entry), width: 8)
  }
  checksumHostACPI(&memory, start: compositionACPIXSDT, length: xsdtBytes, checksumOffset: 9)

  if includeFADT {
    let fadtBytes = 116
    putHostLE(&memory, at: compositionACPIFADT, value: 0x5043_4146, width: 4)
    putHostLE(&memory, at: compositionACPIFADT + 4, value: UInt64(fadtBytes), width: 4)
    putHostLE(&memory, at: compositionACPIFADT + 8, value: 6, width: 1)
    putHostLE(&memory, at: compositionACPIFADT + 109, value: 1, width: 2)
    checksumHostACPI(&memory, start: compositionACPIFADT, length: fadtBytes, checksumOffset: 9)
  }

  let madtBytes = 44 + records.count
  putHostLE(
    &memory, at: compositionACPIMADT, value: UInt64(ACPIFirmwareTableLayout.madtSignature),
    width: 4)
  putHostLE(&memory, at: compositionACPIMADT + 4, value: UInt64(madtBytes), width: 4)
  putHostLE(&memory, at: compositionACPIMADT + 8, value: 6, width: 1)
  for (index, byte) in records.enumerated() {
    memory.putByte(UInt64(compositionACPIMADT + 44 + index), value: byte)
  }
  checksumHostACPI(&memory, start: compositionACPIMADT, length: madtBytes, checksumOffset: 9)

  if includeSPCR {
    let table = spcr ?? compositionSPCRTable()
    for (index, byte) in table.enumerated() {
      memory.putByte(UInt64(compositionACPISPCR + index), value: byte)
    }
  }
  if includeTPM2 {
    let table = tpm2 ?? compositionTPM2Table()
    for (index, byte) in table.enumerated() {
      memory.putByte(UInt64(compositionACPITPM2 + index), value: byte)
    }
  }
  return memory
}

private final class CompositionACPIInventoryScratch {
  let storage: UnsafeMutableBufferPointer<FirmwareProcessor>

  init(capacity: Int = 4) {
    storage = UnsafeMutableBufferPointer<FirmwareProcessor>.allocate(capacity: capacity)
    storage.initialize(repeating: .empty)
  }

  deinit {
    storage.deallocate()
  }
}

/// Admit the x64 handoff hold artifact over an already-admitted processor
/// inventory prefix. The closure models the live boot-time evidence required
/// by §6.6: the boot processor is running and every application processor is
/// still unstarted. Composition admission is checked separately so tests can
/// distinguish artifact-construction failure from substitution evidence.
private func admitCompositionX64SecondaryHold(
  into composition: inout EarlyBootComposition,
  processors: UnsafeBufferPointer<FirmwareProcessor>
) -> Bool {
  guard let hold = admitX64ApplicationProcessorHold(
    inventory: processors, bootHardwareID: 11,
    startState: { $0 == 11 ? .running : .notStarted })
  else { return false }
  if case .success = composition.admitSecondaryProcessorHold(.x64(hold)) { return true }
  return false
}

private func admitCompositionACPIInventory(
  fixture: CompositionFixture,
  into composition: inout EarlyBootComposition,
  scratch: CompositionACPIInventoryScratch,
  memory: HostBytes? = nil,
  admitHold: Bool = true
) -> EarlyBootCompositionFailure? {
  let memory = memory ?? compositionACPIMemory()
  var failure: EarlyBootCompositionFailure?
  var count = 0
  fixture.map.withUnsafeBytes { map in
    switch composition.admitACPIProcessorInventory(
      memory, family: .x64, into: scratch.storage, map: map, at: fixture.mapAddress)
    {
    case .failure(let exact): failure = exact
    case .success(let admitted): count = admitted
    }
  }
  if failure == nil && admitHold && count > 0 {
    let processors = UnsafeBufferPointer(rebasing: scratch.storage[..<count])
    if !admitCompositionX64SecondaryHold(into: &composition, processors: processors) {
      failure = .secondaryProcessorHoldInventoryMismatch
    }
  }
  admitCompositionTrampoline(&composition)
  return failure
}


private func successfullyAdmittedController(
  _ result: Result<CPUStartupController, EarlyBootCompositionFailure>
) -> CPUStartupController? {
  guard case .success(let controller) = result else { return nil }
  return controller
}

private func compositionCapabilityReduction(
  _ composition: inout EarlyBootComposition, population: Int,
  states: UnsafeMutableBufferPointer<UInt8>
) -> ProcessorCapabilityReduction<BitsetCapabilityEvidence>? {
  let result: Result<ProcessorCapabilityReduction<BitsetCapabilityEvidence>, EarlyBootCompositionFailure> =
    composition.admitCapabilityReduction(population: population, states: states)
  guard case .success(let reduction) = result else { return nil }
  return reduction
}

private func startupController(
  _ inventory: [FirmwareProcessor], states: inout [UInt8],
  transport: CPUStartupTransport = .x64InitSipiSipi,
  admission: ((UnsafeBufferPointer<FirmwareProcessor>, UnsafeMutableBufferPointer<UInt8>)
    -> CPUStartupController?)? = nil,
  body: (inout CPUStartupController) -> Void
) {
  inventory.withUnsafeBufferPointer { processors in
    states.withUnsafeMutableBufferPointer { state in
      var admitted = admission?(processors, state)
      if admitted == nil {
        admitted = CPUStartupController(
          family: .x64, transport: transport, processors: processors, states: state,
          bootHardwareID: 11)
      }
      guard var controller = admitted else { return }
      body(&controller)
    }
  }
}

private func enteredController(
  _ composition: inout EarlyBootComposition,
  _ inventory: [FirmwareProcessor], states: inout [UInt8],
  publication: inout [PublishedCPU],
  transport: CPUStartupTransport = .x64InitSipiSipi,
  body: (inout EarlyBootComposition, CPUStartupController, UnsafeMutableBufferPointer<PublishedCPU>) -> Void
) {
  inventory.withUnsafeBufferPointer { processors in
    states.withUnsafeMutableBufferPointer { state in
      publication.withUnsafeMutableBufferPointer { output in
        var admitted: CPUStartupController?
        if case .success(let controller) = composition.admitStartupController(
          family: .x64, transport: transport, processors: processors, states: state,
          bootHardwareID: 11)
        { admitted = controller }
        else if let controller = CPUStartupController(
          family: .x64, transport: transport, processors: processors, states: state,
          bootHardwareID: 11)
        { admitted = controller }
        guard var controller = admitted else { return }
        // Publication of a multi-processor population requires the
        // composition's own drive, so the entries are produced by driving
        // rather than written directly. Where the drive itself refuses —
        // an unadmitted inventory, mechanism or trampoline — it consumes
        // nothing and publication surfaces its own exact evidence instead.
        _ = compositionDrive(&composition, controller: &controller)
        body(&composition, controller, output)
      }
    }
  }
}

private func enteredControllerUsingRawPublication(
  _ inventory: [FirmwareProcessor], states: inout [UInt8],
  publication: UnsafeMutableBufferPointer<PublishedCPU>,
  body: (CPUStartupController) -> Void
) {
  inventory.withUnsafeBufferPointer { processors in
    states.withUnsafeMutableBufferPointer { state in
      guard var controller = CPUStartupController(
        family: .x64, transport: .x64InitSipiSipi, processors: processors, states: state,
        bootHardwareID: 11)
      else { return }
      let required = CPUStartupSecurityFeatureSet.required(for: .x64)
      while let request = controller.nextStartup() {
        guard controller.securityFeaturesReady(request, features: required),
          controller.enterKernel(request)
        else { return }
      }
      body(controller)
    }
  }
}

private func compositionInventory() -> [FirmwareProcessor] {
  [
    FirmwareProcessor(hardwareID: 11, acpiUID: 11),
    FirmwareProcessor(hardwareID: 22, acpiUID: 22),
  ]
}

private func blankCompositionPublication(_ count: Int) -> [PublishedCPU] {
  Array(
    repeating: PublishedCPU(inventoryIndex: 0, hardwareID: 0, acpiUID: nil, role: .boot),
    count: count)
}

/// A composition ready for x64 processor publication. The caller keeps
/// `fixture` and `scratch` alive because the composition deliberately records
/// their pinned artifact memory rather than copying it.
private func x64PublicationReadyComposition(
  fixture: CompositionFixture, scratch: CompositionACPIInventoryScratch
) -> EarlyBootComposition? {
  var composition = EarlyBootComposition()
  guard admitComposition(fixture, into: &composition) == nil,
    establishCompositionInventory(fixture, into: &composition) == nil,
    admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: scratch) == nil
  else { return nil }
  return composition
}

/// Drive and publish the test machine through composition-mediated startup
/// evidence. `nil` means publication succeeded; the exact failure otherwise.
private func publishCompositionPopulation(
  _ composition: inout EarlyBootComposition,
  states: inout [UInt8], publication: inout [PublishedCPU]
) -> EarlyBootCompositionFailure? {
  var failure: EarlyBootCompositionFailure?
  enteredController(&composition, compositionInventory(), states: &states, publication: &publication) {
    composition, controller, output in
    if case .failure(let exact) = composition.publishProcessorPopulation(
      controller: controller, into: output)
    { failure = exact }
  }
  return failure
}

@Test func compositionReachesTheEstablishedHeapWithInventoryDerivedSizing() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  #expect(admitComposition(fixture, into: &composition) == nil)
  #expect(admitKernelEntryCompositionX64(&composition, tbibPhysical: fixture.blockAddress) == nil)
  #expect(admitCompositionMeasuredBoot(fixture, into: &composition) == nil)
  #expect(admitCompositionKernelImage(fixture, into: &composition) == nil)
  let usable = establishCompositionInventory(fixture, into: &composition)
  #expect(usable == nil && composition.usableMemoryBytes == fixture.usableBytes)

  let acpiScratch = CompositionACPIInventoryScratch()
  #expect(admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch) == nil)
  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var publication = blankCompositionPublication(compositionInventory().count)
  var published = false
  enteredController(&composition, compositionInventory(), states: &states, publication: &publication) {
    composition, controller, output in
    if case .success = composition.publishProcessorPopulation(
      controller: controller, into: output)
    { published = true }
  }
  #expect(published && composition.publishedProcessorCount == 2)

  var capabilityStates = [UInt8](repeating: 0, count: 2)
  let activated: BitsetCapabilityEvidence? = capabilityStates.withUnsafeMutableBufferPointer {
    state in
    guard var reduction = compositionCapabilityReduction(
      &composition, population: 2, states: state)
    else { return nil }
    var first = MachineFeatureWords()
    first.insert(bit: 3)
    first.insert(bit: 40)
    var second = MachineFeatureWords()
    second.insert(bit: 3)
    _ = reduction.publish(
      inventoryIndex: 0,
      evidence: BitsetCapabilityEvidence(
        features: first, physicalAddressBits: 46, virtualAddressBits: 48))
    _ = reduction.publish(
      inventoryIndex: 1,
      evidence: BitsetCapabilityEvidence(
        features: second, physicalAddressBits: 42, virtualAddressBits: 48))
    if case .success(let evidence) = composition.activateMachineSecurity(reduction: reduction) {
      return evidence
    }
    return nil
  }
  #expect(
    activated
      == BitsetCapabilityEvidence(
        features: {
          var words = MachineFeatureWords()
          words.insert(bit: 3)
          return words
        }(), physicalAddressBits: 42, virtualAddressBits: 48))

  guard case .success = composition.admitBootEntropy() else {
    Issue.record("boot entropy admission refused"); return
  }
  // Kernel randomness consumes the seed before it can draw the allocator
  // range. The later heap transition therefore relies on admission
  // evidence, not on the composition retaining the machine secret.
  guard case .success = composition.takeBootEntropySeed() else {
    Issue.record("boot entropy handout refused"); return
  }
  #expect(composition.bootEntropyAdmitted && !composition.bootEntropySeedHeld)
  var digestScratch = BootSetBlake3Scratch()
  var inventoryAdmitted = false
  withKernelBootInventoryDriver { drivers in
    if case .success = composition.admitKernelBootSetInventory(
      driverNames: drivers, digestScratch: &digestScratch)
    { inventoryAdmitted = true }
  }
  #expect(inventoryAdmitted)
  guard case .success(let layout) = composition.establishHeap(
    allocatorRangeBase: 0xffff_9000_0000_0000, allocatorRangeLength: 64 << 20, pageSize: 4096)
  else { Issue.record("heap establishment refused"); return }
  // 16 MiB of usable memory sizes the extent at the 4 MiB clamp: the sizing
  // is the inventory's evidence, not a caller assertion. The allocator base
  // is deliberately outside the fixture kernel's virtual image extent.
  #expect(
    layout.heapExtent.length == 4 << 20 && composition.heapEstablished
      && layout.heapExtent.base == 0xffff_9000_0000_0000 + 5 * 4096)
}

@Test func heapEstablishmentRequiresTheMeasuredBootSetInventory() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  var composition = EarlyBootComposition()
  try prepareCompositionForHeap(
    fixture, scratch: scratch, into: &composition, admitBootSetInventory: false)

  var failure: EarlyBootCompositionFailure?
  if case .failure(let exact) = composition.establishHeap(
    allocatorRangeBase: 0xffff_9000_0000_0000, allocatorRangeLength: 64 << 20, pageSize: 4096)
  { failure = exact }
  #expect(
    failure == .bootSetInventoryNotAdmitted && composition.heapLayout == nil
      && !composition.heapEstablished)
}

@Test func bootSetInventoryAdmitsTheMeasuredConfigurationDigest() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(admitCompositionMeasuredBoot(fixture, into: &composition) == nil)

  var digestScratch = BootSetBlake3Scratch()
  var admitted = false
  withKernelBootInventoryDriver { drivers in
    if case .success = composition.admitKernelBootSetInventory(
      driverNames: drivers, digestScratch: &digestScratch)
    { admitted = true }
  }
  #expect(admitted && composition.kernelBootSetInventory != nil)
}

@Test func bootSetInventoryRejectsAConfigurationMeasurementOfOtherBytes() throws {
  var fixture = compositionFixture(usableRegions: twoUsableRegions())
  fixture.log = verificationLog(configurationDigest: [UInt8](repeating: 2, count: 32))
  fixture.info.logSize = UInt64(fixture.log.count)
  fixture.block = (0..<4096).map { bootInfoByte(fixture.info, offset: UInt64($0)) }
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(admitCompositionMeasuredBoot(fixture, into: &composition) == nil)

  var digestScratch = BootSetBlake3Scratch()
  var failure: EarlyBootCompositionFailure?
  withKernelBootInventoryDriver { drivers in
    if case .failure(let exact) = composition.admitKernelBootSetInventory(
      driverNames: drivers, digestScratch: &digestScratch)
    { failure = exact }
  }
  #expect(
    failure == .bootConfigurationMeasurementDigestMismatch
      && composition.kernelBootSetInventory == nil)
}

@Test func bootConfigurationAdmissionBindsMeasuredSlotAndOptionsExactlyOnce() throws {
  var fixture = compositionFixture(usableRegions: twoUsableRegions())
  fixture.info.slot = 0
  fixture.block = (0..<4096).map { bootInfoByte(fixture.info, offset: UInt64($0)) }
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(admitCompositionMeasuredBoot(fixture, into: &composition) == nil)
  var digestScratch = BootSetBlake3Scratch()
  withKernelBootInventoryDriver { drivers in
    guard case .success = composition.admitKernelBootSetInventory(
      driverNames: drivers, digestScratch: &digestScratch)
    else { Issue.record("inventory admission refused"); return }
  }

  var admitted: KernelBootConfiguration?
  if case .success(let configuration) = composition.admitBootConfiguration() {
    admitted = configuration
  }
  #expect(
    admitted == KernelBootConfiguration(slot: 0, kernelOptions: 0, securityVersion: 7)
      && composition.bootConfiguration == admitted)
  var repeated: EarlyBootCompositionFailure?
  if case .failure(let exact) = composition.admitBootConfiguration() { repeated = exact }
  #expect(repeated == .bootConfigurationAlreadyAdmitted)
}

@Test func bootConfigurationAdmissionNamesSlotAndOptionSubstitutionExactly() throws {
  var optionFixture = compositionFixture(usableRegions: twoUsableRegions())
  optionFixture.info.slot = 0
  optionFixture.info.options = 1
  optionFixture.block = (0..<4096).map { bootInfoByte(optionFixture.info, offset: UInt64($0)) }
  let fixtures = [
    (compositionFixture(usableRegions: twoUsableRegions()), EarlyBootCompositionFailure.bootConfigurationSlotMismatch(configuration: 0, handoff: 1)),
    (optionFixture, EarlyBootCompositionFailure.bootCommandOptionsMismatch(configuration: 0, handoff: 1)),
  ]
  for (fixture, expected) in fixtures {
    var composition = EarlyBootComposition()
    try #require(admitComposition(fixture, into: &composition) == nil)
    try #require(admitCompositionMeasuredBoot(fixture, into: &composition) == nil)
    var digestScratch = BootSetBlake3Scratch()
    withKernelBootInventoryDriver { drivers in
      guard case .success = composition.admitKernelBootSetInventory(
        driverNames: drivers, digestScratch: &digestScratch)
      else { Issue.record("inventory admission refused"); return }
    }
    var failure: EarlyBootCompositionFailure?
    if case .failure(let exact) = composition.admitBootConfiguration() { failure = exact }
    #expect(failure == expected && composition.bootConfiguration == nil)
  }
}

@Test func kernelBootConfigurationParserReadsOnlyTheCanonicalWireForm() throws {
  let canonical = Array(
    "{\"flags\":[\"debug\",\"serial\"],\"kernelOptions\":[0,1,63],\"securityVersion\":7,\"slot\":\"recovery\"}".utf8)
  canonical.withUnsafeBytes { bytes in
    guard case .success(let configuration) = parseKernelBootConfiguration(bytes)
    else { Issue.record("canonical configuration refused"); return }
    #expect(
      configuration
        == KernelBootConfiguration(
          slot: 2, kernelOptions: (UInt64(1) << 63) | 3, securityVersion: 7))
  }
  let unsortedFlags = Array(
    "{\"flags\":[\"serial\",\"debug\"],\"kernelOptions\":[],\"securityVersion\":7,\"slot\":\"A\"}".utf8)
  unsortedFlags.withUnsafeBytes { bytes in
    #expect(parseKernelBootConfiguration(bytes) == .failure(.nonCanonicalFlags))
  }
  let duplicateOptions = Array(
    "{\"flags\":[],\"kernelOptions\":[1,1],\"securityVersion\":7,\"slot\":\"A\"}".utf8)
  duplicateOptions.withUnsafeBytes { bytes in
    #expect(parseKernelBootConfiguration(bytes) == .failure(.invalidKernelOptions))
  }
  let overflowingVersion = Array(
    "{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":99999999999999999999999999999999999999999999999999,\"slot\":\"A\"}".utf8)
  overflowingVersion.withUnsafeBytes { bytes in
    #expect(parseKernelBootConfiguration(bytes) == .failure(.invalidSecurityVersion))
  }
  let maximumVersion = Array(
    "{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":9007199254740991,\"slot\":\"A\"}".utf8)
  maximumVersion.withUnsafeBytes { bytes in
    #expect(
      parseKernelBootConfiguration(bytes)
        == .success(KernelBootConfiguration(
          slot: 0, kernelOptions: 0, securityVersion: 9_007_199_254_740_991)))
  }
}

@Test func heapEstablishmentRequiresTheMeasuredKernelExtent() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  var composition = EarlyBootComposition()
  try prepareCompositionForHeap(
    fixture, scratch: scratch, into: &composition, admitKernelImage: false)

  var failure: EarlyBootCompositionFailure?
  if case .failure(let exact) = composition.establishHeap(
    allocatorRangeBase: 0xffff_9000_0000_0000, allocatorRangeLength: 64 << 20, pageSize: 4096)
  { failure = exact }
  #expect(
    failure == .kernelImageExtentNotAdmitted && composition.heapLayout == nil
      && !composition.heapEstablished)
}

@Test func heapAllocatorRangeCannotOverlapTheKernelVirtualImage() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  var composition = EarlyBootComposition()
  try prepareCompositionForHeap(fixture, scratch: scratch, into: &composition)

  let allocatorBase: UInt64 = 0xffff_8000_0000_0000
  let allocatorLength: UInt64 = 64 << 20
  var failure: EarlyBootCompositionFailure?
  if case .failure(let exact) = composition.establishHeap(
    allocatorRangeBase: allocatorBase, allocatorRangeLength: allocatorLength, pageSize: 4096)
  { failure = exact }
  #expect(
    failure == .allocatorRangeOverlapsKernelImage(
      allocatorBase: allocatorBase, allocatorLength: allocatorLength,
      kernelBase: fixture.info.kernelVirtual, kernelLength: 0x1000)
      && composition.heapLayout == nil && !composition.heapEstablished)
}

@Test func aProducerOutsideTheApprovedTrainWindowCannotEnterTheComposition() {
  var fixture = compositionFixture(usableRegions: twoUsableRegions())
  fixture.info.week = 2
  fixture.block = (0..<4096).map { bootInfoByte(fixture.info, offset: UInt64($0)) }
  var composition = EarlyBootComposition()
  let failure = admitComposition(fixture, into: &composition)
  #expect(failure == .handoffAdmission(.producerTrainOutsideWindow) && composition.bootInfo == nil)
}

@Test func inventoryBeforeTheHandoffIsNamedExactly() {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  let failure = establishCompositionInventory(fixture, into: &composition)
  #expect(failure == .ordering(.handoffNotAdmitted))
}

@Test func inventoryEvidenceMutatedAfterAdmissionNamesTheEntry() throws {
  var fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  // Corrupt one reserved byte of the first descriptor after admission.
  fixture.map[24] = 1
  let failure = establishCompositionInventory(fixture, into: &composition)
  #expect(failure == .inventoryMapMutated(entryIndex: 0))
}

@Test func wellFormedInventoryMutationAfterAdmissionIsSubstitutionEvidence() throws {
  var fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  // Keep the descriptor structurally valid but change its ownership kind.
  // This is the important immutable-evidence case: a later structural walk
  // alone would accept the substituted map as a second valid opinion.
  fixture.map[16] = 7
  let failure = establishCompositionInventory(fixture, into: &composition)
  #expect(failure == .memoryMapFingerprintMismatch)
}

@Test func spareMapPinningCapacityIsNotDescriptorEvidence() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var paddedMap = fixture.map + Array(repeating: UInt8(0), count: 32)
  var composition = EarlyBootComposition()
  let trainHistory = [TarwinTrainVersion.current]
  let admissionFailure: EarlyBootCompositionFailure? = trainHistory.withUnsafeBufferPointer { history in
    fixture.block.withUnsafeBytes { block in
      paddedMap.withUnsafeBytes { map in
        if case .failure(let failure) = composition.admitHandoff(
          block: block, at: fixture.blockAddress, map: map, at: fixture.mapAddress,
          currentTrain: .current, trainHistory: history)
        { return failure }
        return nil
      }
    }
  }
  try #require(admissionFailure == nil)

  // The final byte is inside the caller's pinning capacity but after the
  // admitted descriptor stream. Changing it must not look like map mutation;
  // only the descriptor bytes are immutable boot evidence.
  paddedMap[fixture.map.count] = 1
  let inventoryFailure: EarlyBootCompositionFailure? = paddedMap.withUnsafeBytes { map in
    fixture.inventoryScratch.regions.withUnsafeMutableBufferPointer { scratch in
      if case .failure(let failure) = composition.establishMemoryInventory(
        map: map, at: fixture.mapAddress, scratch: scratch)
      { return failure }
      return nil
    }
  }
  #expect(inventoryFailure == nil && composition.usableMemoryBytes == fixture.usableBytes)
}

@Test func inventoryAtAWrongAddressIsCallerSubstitutionEvidence() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let failure = establishCompositionInventory(fixture, into: &composition, at: fixture.mapAddress + 0x1000)
  #expect(
    failure == .memoryMapAddressMismatch(admitted: fixture.mapAddress, presented: fixture.mapAddress + 0x1000))
}

@Test func anInventoryWithoutUsableMemoryCannotEstablishAnything() throws {
  let fixture = compositionFixture(usableRegions: [])
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let failure = establishCompositionInventory(fixture, into: &composition)
  #expect(failure == .zeroUsableMemory)
}


@Test func largeMemoryMapFingerprintedAdmissionAndInventoryBenchmark() throws {
  // A large but representable ownership map exercises the complete handoff
  // admission fingerprint and inventory revalidation path. Recreating the
  // composition is required because both answers are exact-once; successful
  // completion remains the behavioural assertion while the printed duration
  // is the scale measurement.
  let filler = (0..<4096).map {
    PhysicalRegion(
      base: 0x0200_0000 + UInt64($0) * 0x1000, length: 0x1000, kind: 1, attributes: 0)
  }
  let fixture = compositionFixture(
    usableRegions: twoUsableRegions(), extraRegions: filler, mapStreamBase: 0x80000)
  let clock = ContinuousClock()
  var completed = 0
  let elapsed = clock.measure {
    for _ in 0..<4 {
      var composition = EarlyBootComposition()
      if admitComposition(fixture, into: &composition) == nil,
        establishCompositionInventory(fixture, into: &composition) == nil,
        composition.usableMemoryBytes == fixture.usableBytes
      { completed += 1 }
    }
  }
  #expect(completed == 4)
  print("large memory-map admission and inventory validation, 4 passes: \(elapsed)")
}

@Test func memoryInventoryPreservesExactUsableExtentsAsBootEvidence() throws {
  let usableRegions = [
    PhysicalRegion(base: 0x100000, length: 0x800000, kind: 0, attributes: 0x10),
    PhysicalRegion(base: 0x900000, length: 0x800000, kind: 0, attributes: 0),
  ]
  let fixture = compositionFixture(usableRegions: usableRegions)
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  #expect(
    composition.usableMemoryRegionCount == 2
      && composition.usableMemoryRegion(at: 0) == usableRegions[0]
      && composition.usableMemoryRegion(at: 1) == usableRegions[1]
      && composition.usableMemoryRegion(at: 2) == nil)
}

@Test func inventoryScratchCapacityIsTheImmutableDescriptorWorstCase() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  fixture.inventoryScratch.regions.removeLast()
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let failure = establishCompositionInventory(fixture, into: &composition)
  let descriptorCount = Int(fixture.info.mapCount)
  #expect(
    failure == .memoryInventoryScratchTooSmall(
      required: descriptorCount, provided: descriptorCount - 1)
      && composition.usableMemoryBytes == nil && composition.usableMemoryRegionCount == nil)
}

@Test func anUnenteredSecondaryRefusesTheWholeCompositionPhase() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let admitted = establishCompositionInventory(fixture, into: &composition)
  try #require(admitted == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch) == nil)

  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var publication = blankCompositionPublication(compositionInventory().count)
  var failure: EarlyBootCompositionFailure?
  startupController(compositionInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .x64, transport: .x64InitSipiSipi,
          processors: processors, states: state, bootHardwareID: 11))
    }) { controller in
    // A consumed drive whose issue closure refused leaves the secondary
    // issued but never entered; publication then reaches the controller's
    // own all-or-nothing refusal rather than the missing-drive evidence.
    if case .failure = compositionDrive(&composition, controller: &controller, issueAccepted: false) {
    } else { Issue.record("the failing issue closure unexpectedly drove startup"); return }
    publication.withUnsafeMutableBufferPointer { output in
      if case .failure(let exact) = composition.publishProcessorPopulation(
        controller: controller, into: output)
      { failure = exact }
    }
  }
  #expect(
    failure == .processorPublication(.secondaryNotEntered(inventoryIndex: 1, hardwareID: 22)))
}

@Test func publicationWithoutTheCompositionDriveIsNamedExactly() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let acpiScratch = CompositionACPIInventoryScratch()
  var composition = try establishedComposition(fixture, scratch: acpiScratch)

  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var publication = blankCompositionPublication(compositionInventory().count)
  var failure: EarlyBootCompositionFailure?
  startupController(compositionInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .x64, transport: .x64InitSipiSipi,
          processors: processors, states: state, bootHardwareID: 11))
    }) { controller in
    // Even with every secondary state reading kernel-entered — written here
    // the way a raw drive outside the composition would write them —
    // publication refuses because the composition never drove startup.
    let required = CPUStartupSecurityFeatureSet.required(for: .x64)
    while let request = controller.nextStartup() {
      guard controller.securityFeaturesReady(request, features: required),
        controller.enterKernel(request)
      else { Issue.record("manual entry writes refused"); return }
    }
    publication.withUnsafeMutableBufferPointer { output in
      if case .failure(let exact) = composition.publishProcessorPopulation(
        controller: controller, into: output)
      { failure = exact }
    }
  }
  #expect(failure == .secondaryStartupNotDriven && composition.publishedProcessorCount == nil)
  #expect(publication.allSatisfy { $0.hardwareID == 0 })
}

@Test func publicationOfAReplacementControllerAfterTheDriveIsSubstitutionEvidence() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let acpiScratch = CompositionACPIInventoryScratch()
  var composition = try establishedComposition(fixture, scratch: acpiScratch)

  let drivenInventory = compositionInventory()
  var drivenStates = [UInt8](repeating: 0, count: drivenInventory.count)
  var driveCompleted = false
  startupController(drivenInventory, states: &drivenStates, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .x64, transport: .x64InitSipiSipi,
          processors: processors, states: state, bootHardwareID: 11))
    }) { controller in
    if case .success = compositionDrive(&composition, controller: &controller) {
      driveCompleted = true
    }
  }
  try #require(driveCompleted)

  // The replacement carries the same firmware identities and can be written
  // to the same terminal states outside the composition. Those bytes are not
  // the transitions the composition's one drive admitted, so publication must
  // refuse before the controller's own publication proof can treat them as
  // machine evidence.
  let replacementInventory = compositionInventory()
  var replacementStates = [UInt8](repeating: 0, count: replacementInventory.count)
  var publication = blankCompositionPublication(replacementInventory.count)
  var failure: EarlyBootCompositionFailure?
  startupController(replacementInventory, states: &replacementStates, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .x64, transport: .x64InitSipiSipi,
          processors: processors, states: state, bootHardwareID: 11))
    }) { controller in
    let required = CPUStartupSecurityFeatureSet.required(for: .x64)
    while let request = controller.nextStartup() {
      guard controller.securityFeaturesReady(request, features: required),
        controller.enterKernel(request)
      else { Issue.record("manual replacement entry writes refused"); return }
    }
    publication.withUnsafeMutableBufferPointer { output in
      if case .failure(let exact) = composition.publishProcessorPopulation(
        controller: controller, into: output)
      { failure = exact }
    }
  }
  #expect(
    failure == .secondaryStartupControllerEvidenceMismatch(
      inventoryMemoryMatches: false, stateMemoryMatches: false,
      compositionDriveEvidenceMatches: false)
      && composition.publishedProcessorCount == nil)
  #expect(publication.allSatisfy { $0.hardwareID == 0 })
  #expect(
    drivenInventory.count == replacementInventory.count
      && drivenStates.count == replacementStates.count)
}

@Test func reconstructedControllerOverTheDrivenMemoryIsSubstitutionEvidence() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let acpiScratch = CompositionACPIInventoryScratch()
  var composition = try establishedComposition(fixture, scratch: acpiScratch)

  let inventory = compositionInventory()
  var states = [UInt8](repeating: 0, count: inventory.count)
  var publication = blankCompositionPublication(inventory.count)
  var driveCompleted = false
  var failure: EarlyBootCompositionFailure?
  inventory.withUnsafeBufferPointer { processors in
    states.withUnsafeMutableBufferPointer { state in
      var drivenController: CPUStartupController?
      if case .success(let admitted) = composition.admitStartupController(
        family: .x64, transport: .x64InitSipiSipi,
        processors: processors, states: state, bootHardwareID: 11)
      { drivenController = admitted }
      guard var driven = drivenController
      else { Issue.record("driven controller admission refused"); return }
      if case .success = compositionDrive(&composition, controller: &driven) {
        driveCompleted = true
      }

      // Reusing the same backing memory is not the same evidence. Admission
      // of the replacement clears and rewrites the one-shot states outside
      // the composition, and the replacement never carries the internal proof
      // the composition admitted into the driven controller value.
      guard var replacement = CPUStartupController(
        family: .x64, transport: .x64InitSipiSipi,
        processors: processors, states: state, bootHardwareID: 11)
      else { Issue.record("replacement controller admission refused"); return }
      let required = CPUStartupSecurityFeatureSet.required(for: .x64)
      while let request = replacement.nextStartup() {
        guard replacement.securityFeaturesReady(request, features: required),
          replacement.enterKernel(request)
        else { Issue.record("manual replacement entry writes refused"); return }
      }
      publication.withUnsafeMutableBufferPointer { output in
        if case .failure(let exact) = composition.publishProcessorPopulation(
          controller: replacement, into: output)
        { failure = exact }
      }
    }
  }
  try #require(driveCompleted)
  #expect(
    failure == .secondaryStartupControllerEvidenceMismatch(
      inventoryMemoryMatches: true, stateMemoryMatches: true,
      compositionDriveEvidenceMatches: false)
      && composition.publishedProcessorCount == nil)
  #expect(publication.allSatisfy { $0.hardwareID == 0 })
}

@Test func startupDriveRequiresCompositionMediatedControllerAdmission() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let acpiScratch = CompositionACPIInventoryScratch()
  var composition = try establishedComposition(fixture, scratch: acpiScratch)
  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var doorbells = 0
  var failure: SecondaryStartupCompositionFailure<CompositionDriveIssue>?
  compositionInventory().withUnsafeBufferPointer { processors in
    states.withUnsafeMutableBufferPointer { state in
      guard var controller = CPUStartupController(
        family: .x64, transport: .x64InitSipiSipi,
        processors: processors, states: state, bootHardwareID: 11)
      else { return }
      if case .failure(let exact) = compositionDrive(
        &composition, controller: &controller, issued: { _ in doorbells += 1 })
      { failure = exact }
    }
  }
  #expect(
    failure == .composition(.startupControllerNotAdmitted) && doorbells == 0
      && composition.secondaryStartupReport == nil)
}

@Test func machineSecurityRequiresCompositionMediatedReductionAdmission() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch) == nil)
  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var publication = blankCompositionPublication(compositionInventory().count)
  var published = false
  enteredController(&composition, compositionInventory(), states: &states, publication: &publication) {
    composition, controller, output in
    if case .success = composition.publishProcessorPopulation(
      controller: controller, into: output)
    { published = true }
  }
  try #require(published)

  var directStates = [UInt8](repeating: 0, count: 2)
  var failure: EarlyBootCompositionFailure?
  directStates.withUnsafeMutableBufferPointer { state in
    guard case .success(var reduction) = ProcessorCapabilityReduction<BitsetCapabilityEvidence>
      .admit(population: 2, states: state)
    else { return }
    var features = MachineFeatureWords()
    features.insert(bit: 3)
    for index in 0..<2 {
      guard case .success = reduction.publish(
        inventoryIndex: index,
        evidence: BitsetCapabilityEvidence(
          features: features, physicalAddressBits: 46, virtualAddressBits: 48))
      else { return }
    }
    if case .failure(let exact) = composition.activateMachineSecurity(reduction: reduction) {
      failure = exact
    }
  }
  #expect(failure == .capabilityReductionNotAdmitted)

  var mediatedStates = [UInt8](repeating: 0, count: 2)
  var activated = false
  var postActivationFailure: EarlyBootCompositionFailure?
  mediatedStates.withUnsafeMutableBufferPointer { state in
    guard var reduction = compositionCapabilityReduction(
      &composition, population: 2, states: state)
    else { return }
    var features = MachineFeatureWords()
    features.insert(bit: 3)
    for index in 0..<2 {
      guard case .success = reduction.publish(
        inventoryIndex: index,
        evidence: BitsetCapabilityEvidence(
          features: features, physicalAddressBits: 46, virtualAddressBits: 48))
      else { return }
    }
    if case .success = composition.activateMachineSecurity(reduction: reduction) { activated = true }
    let result: Result<ProcessorCapabilityReduction<BitsetCapabilityEvidence>, EarlyBootCompositionFailure> =
      composition.admitCapabilityReduction(population: 2, states: state)
    if case .failure(let exact) = result { postActivationFailure = exact }
  }
  #expect(activated && postActivationFailure == .capabilityReductionAlreadyAdmitted)
  #expect(mediatedStates == [UInt8](repeating: 1, count: 2))
}

@Test func startupAdmissionCannotBeRenewedAfterTheDrive() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let acpiScratch = CompositionACPIInventoryScratch()
  var composition = try establishedComposition(fixture, scratch: acpiScratch)
  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var driven = false
  var renewalFailure: EarlyBootCompositionFailure?
  compositionInventory().withUnsafeBufferPointer { processors in
    states.withUnsafeMutableBufferPointer { state in
      guard case .success(var controller) = composition.admitStartupController(
        family: .x64, transport: .x64InitSipiSipi,
        processors: processors, states: state, bootHardwareID: 11)
      else { return }
      if case .success = compositionDrive(&composition, controller: &controller) { driven = true }
      if case .failure(let exact) = composition.admitStartupController(
        family: .x64, transport: .x64InitSipiSipi,
        processors: processors, states: state, bootHardwareID: 11)
      { renewalFailure = exact }
    }
  }
  #expect(driven && renewalFailure == .startupControllerAlreadyAdmitted)
  #expect(states == [0, 3])
}

@Test func bootProcessorOnlyPublicationNeedsNoDrive() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  let memory = compositionACPIMemory(records: compositionLocalAPIC(uid: 11, id: 11))
  try #require(
    admitCompositionACPIInventory(
      fixture: fixture, into: &composition, scratch: acpiScratch, memory: memory) == nil)

  let inventory = [FirmwareProcessor(hardwareID: 11, acpiUID: 11)]
  var states = [UInt8](repeating: 0, count: 1)
  var publication = blankCompositionPublication(1)
  var published = false
  startupController(inventory, states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .x64, transport: .x64InitSipiSipi,
          processors: processors, states: state, bootHardwareID: 11))
    }) { controller in
    publication.withUnsafeMutableBufferPointer { output in
      if case .success = composition.publishProcessorPopulation(
        controller: controller, into: output)
      { published = true }
    }
  }
  #expect(published && composition.publishedProcessorCount == 1)
}

@Test func securityActivationOverAWrongPopulationIsNamedExactly() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let admitted = establishCompositionInventory(fixture, into: &composition)
  try #require(admitted == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch) == nil)
  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var publication = blankCompositionPublication(compositionInventory().count)
  var published = false
  enteredController(&composition, compositionInventory(), states: &states, publication: &publication) {
    composition, controller, output in
    if case .success = composition.publishProcessorPopulation(
      controller: controller, into: output)
    { published = true }
  }
  try #require(published)

  var capabilityStates = [UInt8](repeating: 0, count: 3)
  let failure: EarlyBootCompositionFailure? = capabilityStates.withUnsafeMutableBufferPointer {
    state in
    guard case .success(let reduction) = ProcessorCapabilityReduction<BitsetCapabilityEvidence>
      .admit(population: 3, states: state)
    else { return nil }
    if case .failure(let exact) = composition.activateMachineSecurity(reduction: reduction) {
      return exact
    }
    return nil
  }
  #expect(
    failure == .capabilityPopulationMismatch(publishedProcessors: 2, capabilityPopulation: 3))
}

@Test func theHeapCannotPrecedeMachineSecurityActivation() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(admitCompositionMeasuredBoot(fixture, into: &composition) == nil)
  try #require(admitCompositionKernelImage(fixture, into: &composition) == nil)
  let admitted = establishCompositionInventory(fixture, into: &composition)
  try #require(admitted == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch) == nil)
  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var publication = blankCompositionPublication(compositionInventory().count)
  var published = false
  enteredController(&composition, compositionInventory(), states: &states, publication: &publication) {
    composition, controller, output in
    if case .success = composition.publishProcessorPopulation(
      controller: controller, into: output)
    { published = true }
  }
  try #require(published)
  var entropyAdmitted = false
  if case .success = composition.admitBootEntropy() { entropyAdmitted = true }
  try #require(entropyAdmitted)
  var seedTaken = false
  if case .success = composition.takeBootEntropySeed() { seedTaken = true }
  try #require(seedTaken)
  var failure: EarlyBootCompositionFailure?
  if case .failure(let exact) = composition.establishHeap(
    allocatorRangeBase: 0xffff_8000_0000_0000, allocatorRangeLength: 64 << 20, pageSize: 4096)
  { failure = exact }
  #expect(failure == .ordering(.machineSecurityNotActivated))
}

@Test func theHeapCannotPrecedeBootSeedHandout() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch) == nil)
  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var publication = blankCompositionPublication(compositionInventory().count)
  var published = false
  enteredController(&composition, compositionInventory(), states: &states, publication: &publication) {
    composition, controller, output in
    if case .success = composition.publishProcessorPopulation(
      controller: controller, into: output)
    { published = true }
  }
  try #require(published)
  var capabilityStates = [UInt8](repeating: 0, count: 2)
  let activated = capabilityStates.withUnsafeMutableBufferPointer { state in
    guard var reduction = compositionCapabilityReduction(
      &composition, population: 2, states: state)
    else { return false }
    var features = MachineFeatureWords()
    features.insert(bit: 3)
    for index in 0..<2 {
      guard case .success = reduction.publish(
        inventoryIndex: index,
        evidence: BitsetCapabilityEvidence(
          features: features, physicalAddressBits: 46, virtualAddressBits: 48))
      else { return false }
    }
    if case .success = composition.activateMachineSecurity(reduction: reduction) { return true }
    return false
  }
  try #require(activated)
  var entropyAdmitted = false
  if case .success = composition.admitBootEntropy() { entropyAdmitted = true }
  try #require(entropyAdmitted)
  var failure: EarlyBootCompositionFailure?
  if case .failure(let exact) = composition.establishHeap(
    allocatorRangeBase: 0xffff_8000_0000_0000, allocatorRangeLength: 64 << 20, pageSize: 4096)
  { failure = exact }
  #expect(
    failure == .bootSeedNotTaken && composition.heapLayout == nil
      && !composition.heapEstablished)
}

@Test func theHeapCannotPrecedeMeasuredBootAdmission() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch) == nil)
  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var publication = blankCompositionPublication(compositionInventory().count)
  var published = false
  enteredController(&composition, compositionInventory(), states: &states, publication: &publication) {
    composition, controller, output in
    if case .success = composition.publishProcessorPopulation(
      controller: controller, into: output)
    { published = true }
  }
  try #require(published)
  var capabilityStates = [UInt8](repeating: 0, count: 2)
  let activated = capabilityStates.withUnsafeMutableBufferPointer { state in
    guard var reduction = compositionCapabilityReduction(
      &composition, population: 2, states: state)
    else { return false }
    var features = MachineFeatureWords()
    features.insert(bit: 3)
    for index in 0..<2 {
      guard case .success = reduction.publish(
        inventoryIndex: index,
        evidence: BitsetCapabilityEvidence(
          features: features, physicalAddressBits: 46, virtualAddressBits: 48))
      else { return false }
    }
    if case .success = composition.activateMachineSecurity(reduction: reduction) { return true }
    return false
  }
  try #require(activated)
  var entropyAdmitted = false
  if case .success = composition.admitBootEntropy() { entropyAdmitted = true }
  try #require(entropyAdmitted)
  var seedTaken = false
  if case .success = composition.takeBootEntropySeed() { seedTaken = true }
  try #require(seedTaken)
  var failure: EarlyBootCompositionFailure?
  if case .failure(let exact) = composition.establishHeap(
    allocatorRangeBase: 0xffff_8000_0000_0000, allocatorRangeLength: 64 << 20, pageSize: 4096)
  { failure = exact }
  #expect(
    failure == .measuredBootNotAdmitted && composition.heapLayout == nil
      && !composition.heapEstablished)
}

@Test func theHeapCannotPrecedeBootEntropyAdmission() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let admitted = establishCompositionInventory(fixture, into: &composition)
  try #require(admitted == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch) == nil)
  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var publication = blankCompositionPublication(compositionInventory().count)
  var published = false
  enteredController(&composition, compositionInventory(), states: &states, publication: &publication) {
    composition, controller, output in
    if case .success = composition.publishProcessorPopulation(
      controller: controller, into: output)
    { published = true }
  }
  try #require(published)
  var failure: EarlyBootCompositionFailure?
  if case .failure(let exact) = composition.establishHeap(
    allocatorRangeBase: 0xffff_8000_0000_0000, allocatorRangeLength: 64 << 20, pageSize: 4096)
  { failure = exact }
  #expect(failure == .bootEntropyNotAdmitted && composition.heapLayout == nil)
}

@Test func bootEntropyAdmissionIsExactAndOneShot() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  var beforeHandoff: EarlyBootCompositionFailure?
  if case .failure(let exact) = composition.admitBootEntropy() { beforeHandoff = exact }
  #expect(beforeHandoff == .ordering(.handoffNotAdmitted))
  try #require(admitComposition(fixture, into: &composition) == nil)
  var admitted = false
  if case .success = composition.admitBootEntropy() { admitted = true }
  #expect(admitted && composition.bootEntropyAdmitted && composition.bootEntropySeedHeld)
  var repeated: EarlyBootCompositionFailure?
  if case .failure(let exact) = composition.admitBootEntropy() { repeated = exact }
  #expect(repeated == .bootEntropyAlreadyAdmitted)
}

@Test func aZeroSeedIsCorruptionEvidenceRatherThanAnEmptySecret() throws {
  var fixture = compositionFixture(usableRegions: twoUsableRegions())
  // Zero the entropy words of the admitted block: the loader never hands
  // this over, so the composition must refuse it exactly.
  fixture.info.entropy0 = 0
  fixture.info.entropy3 = 0
  fixture.block = (0..<4096).map { bootInfoByte(fixture.info, offset: UInt64($0)) }
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  var failure: EarlyBootCompositionFailure?
  if case .failure(let exact) = composition.admitBootEntropy() { failure = exact }
  #expect(failure == .zeroBootEntropy && !composition.bootEntropyAdmitted)
}

@Test func theSeedHandoutIsExactOnceForOneConsumer() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  var beforeAdmission: EarlyBootCompositionFailure?
  if case .failure(let exact) = composition.takeBootEntropySeed() { beforeAdmission = exact }
  #expect(beforeAdmission == .bootEntropyNotAdmitted)
  try #require(admitComposition(fixture, into: &composition) == nil)
  guard case .success = composition.admitBootEntropy() else {
    Issue.record("boot entropy admission refused"); return
  }
  var taken: BootEntropySeed?
  if case .success(let seed) = composition.takeBootEntropySeed() { taken = seed }
  #expect(
    taken
      == BootEntropySeed(
        entropy0: 0x9e37_79b9_7f4a_7c15, entropy1: 0, entropy2: 0,
        entropy3: 0x243f_6a88_85a3_08d3, entropy4: 0, entropy5: 0, entropy6: 0, entropy7: 0)
      && composition.bootEntropyAdmitted && !composition.bootEntropySeedHeld)
  var second: EarlyBootCompositionFailure?
  if case .failure(let exact) = composition.takeBootEntropySeed() { second = exact }
  var repeatedAdmission: EarlyBootCompositionFailure?
  if case .failure(let exact) = composition.admitBootEntropy() { repeatedAdmission = exact }
  #expect(second == .bootSeedAlreadyTaken && repeatedAdmission == .bootEntropyAlreadyAdmitted)
}

@Test func compositionHandoffAdmissionCarriesFirmwareBackingEvidence() {
  var fixture = compositionFixture(usableRegions: twoUsableRegions())
  // The device-tree backing entry is the seventh sorted descriptor in this
  // fixture. Making it unusable must surface through the composition rather
  // than collapsing into an ordering or generic handoff refusal.
  fixture.map[6 * 32 + 16] = 10
  var composition = EarlyBootComposition()
  #expect(
    admitComposition(fixture, into: &composition)
      == .handoffAdmission(.uncoveredFirmwareTable))
}

@Test func uefiRuntimeServicesGateTheMemoryInventoryAndBecomeBootEvidence() throws {
  let fixture = uefiCompositionFixture()
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)

  let premature = establishCompositionInventory(fixture, into: &composition)
  #expect(premature == .runtimeServicesNotAdmitted)

  let memory = uefiRuntimeMemory()
  var admissionFailed = false
  var invocationCorrect = false
  fixture.map.withUnsafeBytes { map in
    let admission = composition.admitUEFIRuntimeServices(
      memory, map: map, at: fixture.mapAddress)
    guard case .success(let caller) = admission else {
      admissionFailed = true
      return
    }
    var invokedEntry: UInt64 = 0
    let reset = caller.resetSystem(type: .cold, status: .success, dataSize: 0, data: 0) {
      entry, _, _, _, _, _ in
      invokedEntry = entry
      return UEFIStatus.unsupported.rawValue
    }
    invocationCorrect =
      composition.runtimeServices == caller.table
      && invokedEntry == caller.table.entryPoint(.resetSystem)
      && reset == .success(.unsupported)
  }
  #expect(!admissionFailed && invocationCorrect)

  let admitted = establishCompositionInventory(fixture, into: &composition)
  #expect(admitted == nil && composition.usableMemoryBytes == fixture.usableBytes)
}

@Test func uefiRuntimeServiceAdmissionFailureSurfacesExactlyThroughComposition() throws {
  let fixture = uefiCompositionFixture()
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  var failure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { map in
    if case .failure(let exact) = composition.admitUEFIRuntimeServices(
      uefiRuntimeMemory(requiredAbsent: .resetSystem), map: map, at: fixture.mapAddress)
    { failure = exact }
  }
  #expect(failure == .runtimeServicesAdmission(.absentRequiredService(.resetSystem)))
}

@Test func runtimeServiceAdmissionIsOneShot() throws {
  let fixture = uefiCompositionFixture()
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let memory = uefiRuntimeMemory()
  var firstSucceeded = false
  fixture.map.withUnsafeBytes { map in
    if case .success = composition.admitUEFIRuntimeServices(
      memory, map: map, at: fixture.mapAddress)
    { firstSucceeded = true }
  }
  guard firstSucceeded else {
    Issue.record("valid runtime services refused")
    return
  }
  var failure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { map in
    if case .failure(let exact) = composition.admitUEFIRuntimeServices(
      memory, map: map, at: fixture.mapAddress)
    { failure = exact }
  }
  #expect(failure == .runtimeServicesAlreadyAdmitted)
}

@Test func runtimeServiceAdmissionOnARawHandoffIsExactAbsenceEvidence() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  var failure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { map in
    if case .failure(let exact) = composition.admitUEFIRuntimeServices(
      HostBytes(count: 1), map: map, at: fixture.mapAddress)
    { failure = exact }
  }
  #expect(failure == .runtimeServicesAbsentInHandoff)
}

@Test func runtimeServiceTableInUsableMemoryIsExactOwnershipEvidence() throws {
  let fixture = uefiCompositionFixture(extraRegions: [
    PhysicalRegion(base: 0x7000, length: 0x1000, kind: 0, attributes: 0),
  ])
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  var failure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { map in
    if case .failure(let exact) = composition.admitUEFIRuntimeServices(
      uefiRuntimeMemory(runtimeTableBase: 0x7100), map: map, at: fixture.mapAddress)
    { failure = exact }
  }
  #expect(
    failure == .runtimeServicesOwnership(.runtimeServicesTableInUsableMemory)
      && composition.runtimeServices == nil)
}

@Test func runtimeServiceEntryOutsideRuntimeCodeIsExactOwnershipEvidence() throws {
  var fixture = uefiCompositionFixture()
  // The runtime-code descriptor is the first sorted descriptor. Reserved
  // memory is valid table backing but can never become firmware instruction
  // authority merely because a checksum-valid table names it as an entry.
  fixture.map[16] = 1
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  var failure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { map in
    if case .failure(let exact) = composition.admitUEFIRuntimeServices(
      uefiRuntimeMemory(), map: map, at: fixture.mapAddress)
    { failure = exact }
  }
  #expect(
    failure
      == .runtimeServicesOwnership(
        .runtimeServiceEntryOutsideRuntimeCode(service: .getTime, entryPoint: 0x6000))
      && composition.runtimeServices == nil)
}

@Test func runtimeServiceAdmissionRejectsASubstitutedMapAddressBeforeValidation() throws {
  let fixture = uefiCompositionFixture()
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  var failure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { map in
    if case .failure(let exact) = composition.admitUEFIRuntimeServices(
      uefiRuntimeMemory(), map: map, at: fixture.mapAddress + 32)
    { failure = exact }
  }
  #expect(
    failure
      == .memoryMapAddressMismatch(
        admitted: fixture.mapAddress, presented: fixture.mapAddress + 32)
      && composition.runtimeServices == nil)
}


@Test func x64PublicationRequiresTheAdmittedACPIInventory() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let admitted = establishCompositionInventory(fixture, into: &composition)
  try #require(admitted == nil)

  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var publication = blankCompositionPublication(compositionInventory().count)
  var failure: EarlyBootCompositionFailure?
  enteredController(&composition, compositionInventory(), states: &states, publication: &publication) {
    composition, controller, output in
    if case .failure(let exact) = composition.publishProcessorPopulation(
      controller: controller, into: output)
    { failure = exact }
  }
  #expect(failure == .processorInventoryNotAdmitted)
}

@Test func x64PublicationWithoutAnACPIRootIsExactAbsenceEvidence() throws {
  var fixture = compositionFixture(usableRegions: twoUsableRegions())
  fixture.info.rsdp = 0
  fixture.block = (0..<4096).map { bootInfoByte(fixture.info, offset: UInt64($0)) }
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let admitted = establishCompositionInventory(fixture, into: &composition)
  try #require(admitted == nil)

  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var publication = blankCompositionPublication(compositionInventory().count)
  var failure: EarlyBootCompositionFailure?
  enteredController(&composition, compositionInventory(), states: &states, publication: &publication) {
    composition, controller, output in
    if case .failure(let exact) = composition.publishProcessorPopulation(
      controller: controller, into: output)
    { failure = exact }
  }
  #expect(failure == .processorInventoryAbsentInHandoff)
}

@Test func publicationRejectsAStartupPopulationThatIsNotTheACPIInventory() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let admitted = establishCompositionInventory(fixture, into: &composition)
  try #require(admitted == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch) == nil)

  let wrongInventory = [FirmwareProcessor(hardwareID: 11, acpiUID: 11)]
  var states = [UInt8](repeating: 0, count: wrongInventory.count)
  var publication = blankCompositionPublication(wrongInventory.count)
  var failure: EarlyBootCompositionFailure?
  enteredController(&composition, wrongInventory, states: &states, publication: &publication) {
    composition, controller, output in
    if case .failure(let exact) = composition.publishProcessorPopulation(
      controller: controller, into: output)
    { failure = exact }
  }
  #expect(
    failure
      == .processorInventoryPopulationMismatch(admittedProcessors: 2, startupProcessors: 1))
}

@Test func publicationRejectsAnIdentityThatIsNotTheACPIInventoryEntry() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let admitted = establishCompositionInventory(fixture, into: &composition)
  try #require(admitted == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch) == nil)

  let wrongInventory = [
    FirmwareProcessor(hardwareID: 11, acpiUID: 11),
    FirmwareProcessor(hardwareID: 22, acpiUID: 23),
  ]
  var states = [UInt8](repeating: 0, count: wrongInventory.count)
  var publication = blankCompositionPublication(wrongInventory.count)
  var failure: EarlyBootCompositionFailure?
  enteredController(&composition, wrongInventory, states: &states, publication: &publication) {
    composition, controller, output in
    if case .failure(let exact) = composition.publishProcessorPopulation(
      controller: controller, into: output)
    { failure = exact }
  }
  #expect(failure == .processorInventoryIdentityMismatch(inventoryIndex: 1))
}

@Test func publicationScratchCannotOverwriteTheBootBlock() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let handoff = CompositionWritableHandoff(fixture: fixture)
  var composition = EarlyBootComposition()
  try #require(admitWritableComposition(fixture, handoff: handoff, into: &composition) == nil)
  try #require(establishWritableCompositionInventory(fixture, handoff: handoff, into: &composition) == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(
    admitWritableCompositionACPIInventory(
      fixture: fixture, handoff: handoff, into: &composition, scratch: acpiScratch) == nil)

  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var failure: EarlyBootCompositionFailure?
  guard let blockBase = handoff.block.baseAddress else { return }
  let originalFirstWord = handoff.block[0]
  let overlappingPublication = UnsafeMutableBufferPointer<PublishedCPU>(
    start: blockBase.assumingMemoryBound(to: PublishedCPU.self), count: 2)
  enteredControllerUsingRawPublication(
    compositionInventory(), states: &states, publication: overlappingPublication)
  { controller in
    if case .failure(let exact) = composition.publishProcessorPopulation(
      controller: controller, into: overlappingPublication)
    { failure = exact }
  }
  #expect(
    failure == .processorPublicationScratchOverlapsBootBlock
      && composition.publishedProcessorCount == nil
      && handoff.block[0] == originalFirstWord)
}

@Test func publicationScratchCannotOverwriteTheMemoryMap() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let handoff = CompositionWritableHandoff(fixture: fixture)
  var composition = EarlyBootComposition()
  try #require(admitWritableComposition(fixture, handoff: handoff, into: &composition) == nil)
  try #require(establishWritableCompositionInventory(fixture, handoff: handoff, into: &composition) == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(
    admitWritableCompositionACPIInventory(
      fixture: fixture, handoff: handoff, into: &composition, scratch: acpiScratch) == nil)

  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var failure: EarlyBootCompositionFailure?
  guard let mapBase = handoff.map.baseAddress else { return }
  let originalFirstByte = handoff.map[0]
  let overlappingPublication = UnsafeMutableBufferPointer<PublishedCPU>(
    start: mapBase.assumingMemoryBound(to: PublishedCPU.self), count: 2)
  enteredControllerUsingRawPublication(
    compositionInventory(), states: &states, publication: overlappingPublication)
  { controller in
    if case .failure(let exact) = composition.publishProcessorPopulation(
      controller: controller, into: overlappingPublication)
    { failure = exact }
  }
  #expect(
    failure == .processorPublicationScratchOverlapsMap
      && composition.publishedProcessorCount == nil
      && handoff.map[0] == originalFirstByte)
}

@Test func publicationScratchCannotOverwriteTheMemoryInventoryArtifact() throws {
  let usableRegions = twoUsableRegions()
  let fixture = compositionFixture(usableRegions: usableRegions)
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch) == nil)

  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var failure: EarlyBootCompositionFailure?
  fixture.inventoryScratch.regions.withUnsafeMutableBufferPointer { regions in
    guard let base = regions.baseAddress else { return }
    let overlappingPublication = UnsafeMutableBufferPointer<PublishedCPU>(
      start: UnsafeMutableRawPointer(base).assumingMemoryBound(to: PublishedCPU.self), count: 2)
    enteredControllerUsingRawPublication(
      compositionInventory(), states: &states, publication: overlappingPublication)
    { controller in
      if case .failure(let exact) = composition.publishProcessorPopulation(
        controller: controller, into: overlappingPublication)
      { failure = exact }
    }
  }
  #expect(
    failure == .processorPublicationScratchOverlapsMemoryInventory
      && composition.publishedProcessorCount == nil
      && composition.usableMemoryRegion(at: 0) == usableRegions[0])
}

@Test func publicationScratchCannotOverwriteTheProcessorInventoryArtifact() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch) == nil)

  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var failure: EarlyBootCompositionFailure?
  guard let inventoryBase = acpiScratch.storage.baseAddress else { return }
  let overlappingPublication = UnsafeMutableBufferPointer<PublishedCPU>(
    start: UnsafeMutableRawPointer(inventoryBase).assumingMemoryBound(to: PublishedCPU.self),
    count: 2)
  enteredControllerUsingRawPublication(
    compositionInventory(), states: &states, publication: overlappingPublication)
  { controller in
    if case .failure(let exact) = composition.publishProcessorPopulation(
      controller: controller, into: overlappingPublication)
    { failure = exact }
  }
  #expect(
    failure == .processorPublicationScratchOverlapsProcessorInventory
      && composition.publishedProcessorCount == nil
      && acpiScratch.storage[0].hardwareID == 11)
}

@Test func acpiInventoryScratchCannotOverwriteTheBootBlock() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let handoff = CompositionWritableHandoff(fixture: fixture)
  var composition = EarlyBootComposition()
  try #require(admitWritableComposition(fixture, handoff: handoff, into: &composition) == nil)
  guard let blockBase = handoff.block.baseAddress else { return }
  let before = Array(UnsafeRawBufferPointer(start: blockBase, count: 64))
  let overlapping = UnsafeMutableBufferPointer<FirmwareProcessor>(
    start: blockBase.assumingMemoryBound(to: FirmwareProcessor.self), count: 4)
  var failure: EarlyBootCompositionFailure?
  let mapBytes = UnsafeRawBufferPointer(
    start: handoff.map.baseAddress, count: handoff.map.count)
  if case .failure(let exact) = composition.admitACPIProcessorInventory(
    compositionACPIMemory(), family: .x64, into: overlapping,
    map: mapBytes, at: fixture.mapAddress)
  { failure = exact }
  let after = Array(UnsafeRawBufferPointer(start: blockBase, count: 64))
  #expect(
    failure == .processorInventoryScratchOverlapsBootBlock
      && composition.admittedACPIProcessorCount == nil && before == after)
}

@Test func deviceTreeInventoryScratchCannotOverwriteTheMemoryMap() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let handoff = CompositionWritableHandoff(fixture: fixture)
  var composition = EarlyBootComposition()
  try #require(admitWritableComposition(fixture, handoff: handoff, into: &composition) == nil)
  guard let mapBase = handoff.map.baseAddress else { return }
  let before = Array(UnsafeRawBufferPointer(start: mapBase, count: handoff.map.count))
  let overlapping = UnsafeMutableBufferPointer<FirmwareProcessor>(
    start: mapBase.assumingMemoryBound(to: FirmwareProcessor.self), count: 4)
  var failure: EarlyBootCompositionFailure?
  let mapBytes = UnsafeRawBufferPointer(start: mapBase, count: handoff.map.count)
  if case .failure(let exact) = composition.admitDeviceTreeProcessorInventory(
    compositionDeviceTreeMemory(), family: .arm64, into: overlapping,
    map: mapBytes, at: fixture.mapAddress)
  { failure = exact }
  let after = Array(UnsafeRawBufferPointer(start: mapBase, count: handoff.map.count))
  #expect(
    failure == .processorInventoryScratchOverlapsMap
      && composition.admittedDeviceTreeProcessorCount == nil && before == after)
}

@Test func acpiInventoryScratchCannotOverwriteTheMemoryInventoryArtifact() throws {
  let usableRegions = twoUsableRegions()
  let fixture = compositionFixture(usableRegions: usableRegions)
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)

  var failure: EarlyBootCompositionFailure?
  fixture.inventoryScratch.regions.withUnsafeMutableBufferPointer { regions in
    guard let base = regions.baseAddress else { return }
    let overlapping = UnsafeMutableBufferPointer<FirmwareProcessor>(
      start: UnsafeMutableRawPointer(base).assumingMemoryBound(to: FirmwareProcessor.self),
      count: 4)
    fixture.map.withUnsafeBytes { map in
      if case .failure(let exact) = composition.admitACPIProcessorInventory(
        compositionACPIMemory(), family: .x64, into: overlapping,
        map: map, at: fixture.mapAddress)
      { failure = exact }
    }
  }
  #expect(
    failure == .processorInventoryScratchOverlapsMemoryInventory
      && composition.admittedACPIProcessorCount == nil
      && composition.usableMemoryRegion(at: 0) == usableRegions[0])
}

@Test func deviceTreeInventoryScratchCannotOverwriteTheACPIInventoryArtifact() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch) == nil)
  guard let inventoryBase = acpiScratch.storage.baseAddress else { return }
  let overlapping = UnsafeMutableBufferPointer<FirmwareProcessor>(
    start: inventoryBase, count: 4)
  var failure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { map in
    if case .failure(let exact) = composition.admitDeviceTreeProcessorInventory(
      compositionDeviceTreeMemory(), family: .arm64, into: overlapping,
      map: map, at: fixture.mapAddress)
    { failure = exact }
  }
  #expect(
    failure == .processorInventoryScratchOverlapsProcessorInventory
      && composition.admittedDeviceTreeProcessorCount == nil
      && acpiScratch.storage[0].hardwareID == 11)
}

@Test func memoryInventoryScratchCannotOverwriteTheProcessorInventoryArtifact() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let acpiScratch = CompositionACPIInventoryScratch(capacity: 16)
  try #require(admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch) == nil)
  guard let inventoryBase = acpiScratch.storage.baseAddress else { return }
  let overlapping = UnsafeMutableBufferPointer<PhysicalRegion>(
    start: UnsafeMutableRawPointer(inventoryBase).assumingMemoryBound(to: PhysicalRegion.self),
    count: fixture.inventoryScratch.regions.count)
  var failure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { map in
    if case .failure(let exact) = composition.establishMemoryInventory(
      map: map, at: fixture.mapAddress, scratch: overlapping)
    { failure = exact }
  }
  #expect(
    failure == .memoryInventoryScratchOverlapsProcessorInventory
      && composition.usableMemoryBytes == nil && acpiScratch.storage[0].hardwareID == 11)
}

@Test func acpiInventoryAdmissionFailureSurfacesExactlyThroughComposition() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let scratch = CompositionACPIInventoryScratch(capacity: 1)
  #expect(
    admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: scratch)
      == .processorInventoryAdmission(
        .inventory(.processorScratchTooSmall(processorIndex: 1, provided: 1))))
}

@Test func acpiInventoryAdmissionIsOneShot() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let scratch = CompositionACPIInventoryScratch()
  try #require(admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: scratch) == nil)
  #expect(
    admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: scratch)
      == .processorInventoryAlreadyAdmitted)
}

private func compositionDeviceTree(inventoryOnly: Bool = false) -> [UInt8] {
  var parent = BootInventoryTreeNode(name: "cpus")
  parent.properties = [
    ("#address-cells", bootInventoryTreeWord(1)),
    ("#size-cells", bootInventoryTreeWord(0)),
  ]
  parent.children = [
    bootInventoryCPU(0, enableMethod: "psci"), bootInventoryCPU(1, enableMethod: "psci"),
  ]
  var root = BootInventoryTreeNode(name: "")
  root.children = [parent]
  if !inventoryOnly {
    var psci = BootInventoryTreeNode(name: "psci")
    psci.properties = [
      ("compatible", bootInventoryTreeList(["arm,psci-1.0"])),
      ("method", bootInventoryTreeText("smc")),
    ]
    root.children.append(psci)
  }
  return bootInventoryFlatten(root)
}

private func compositionDeviceTreeMemory(tree: [UInt8]? = nil) -> HostBytes {
  var memory = HostBytes(count: 0x51000)
  let tree = tree ?? compositionDeviceTree()
  for (index, byte) in tree.enumerated() {
    memory.putByte(UInt64(0x50000 + index), value: byte)
  }
  return memory
}

private func compositionDeviceTreeInventory() -> [FirmwareProcessor] {
  [FirmwareProcessor(hardwareID: 0, acpiUID: nil), FirmwareProcessor(hardwareID: 1, acpiUID: nil)]
}

private final class CompositionDeviceTreeInventoryScratch {
  let storage: UnsafeMutableBufferPointer<FirmwareProcessor>

  init(capacity: Int = 4) {
    storage = UnsafeMutableBufferPointer<FirmwareProcessor>.allocate(capacity: capacity)
    storage.initialize(repeating: .empty)
  }

  deinit { storage.deallocate() }
}

private func admitCompositionAArch64SecondaryHold(
  into composition: inout EarlyBootComposition,
  processors: UnsafeBufferPointer<FirmwareProcessor>
) -> Bool {
  guard let hold = admitAArch64SecondaryCPUHold(
    inventory: processors, bootHardwareID: 0, packedPSCIVersion: 0x0001_0001,
    powerState: { $0 == 0 ? .on : .off })
  else { return false }
  if case .success = composition.admitSecondaryProcessorHold(.aarch64(hold)) { return true }
  return false
}

private func admitCompositionDeviceTreeInventory(
  fixture: CompositionFixture,
  into composition: inout EarlyBootComposition,
  scratch: CompositionDeviceTreeInventoryScratch,
  memory: HostBytes? = nil
) -> EarlyBootCompositionFailure? {
  var failure: EarlyBootCompositionFailure?
  var count = 0
  fixture.map.withUnsafeBytes { map in
    switch composition.admitDeviceTreeProcessorInventory(
      memory ?? compositionDeviceTreeMemory(), family: .arm64, into: scratch.storage,
      map: map, at: fixture.mapAddress)
    {
    case .failure(let exact): failure = exact
    case .success(let admitted): count = admitted
    }
  }
  if failure == nil && count > 0 {
    let processors = UnsafeBufferPointer(rebasing: scratch.storage[..<count])
    if !admitCompositionAArch64SecondaryHold(into: &composition, processors: processors) {
      failure = .secondaryProcessorHoldInventoryMismatch
    }
  }
  if failure == nil {
    failure = admitCompositionKernelImage(fixture, into: &composition)
  }
  return failure
}

private func admitCompositionPSCI(
  fixture: CompositionFixture,
  into composition: inout EarlyBootComposition, memory: HostBytes? = nil
) -> EarlyBootCompositionFailure? {
  var failure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { map in
    if case .failure(let exact) = composition.admitAArch64PSCI(
      memory ?? compositionDeviceTreeMemory(), map: map, at: fixture.mapAddress)
    { failure = exact }
  }
  return failure
}

private func publishARMCompositionPopulation(
  inventory: [FirmwareProcessor], composition: inout EarlyBootComposition
) -> EarlyBootCompositionFailure? {
  var states = [UInt8](repeating: 0, count: inventory.count)
  var publication = blankCompositionPublication(inventory.count)
  return inventory.withUnsafeBufferPointer { processors in
    states.withUnsafeMutableBufferPointer { state in
      publication.withUnsafeMutableBufferPointer { output in
        var admittedController: CPUStartupController?
        if case .success(let admitted) = composition.admitStartupController(
          family: .arm64, transport: .psciCPUOn, processors: processors, states: state,
          bootHardwareID: 0)
        { admittedController = admitted }
        else if let direct = CPUStartupController(
          family: .arm64, transport: .psciCPUOn, processors: processors, states: state,
          bootHardwareID: 0)
        { admittedController = direct }
        guard var controller = admittedController
        else { return .processorPublication(.secondaryNotEntered(inventoryIndex: 0, hardwareID: 0)) }
        // Publication of a multi-processor population requires the
        // composition's own drive, so the entries are produced by driving
        // through the PSCI surface rather than written directly. Where the
        // drive itself refuses it consumes nothing, and publication
        // surfaces its own exact evidence instead.
        var clock: UInt64 = 0
        _ = composition.driveAArch64PSCIStartup(
          controller: &controller,
          entryPoint: 0x40800,
          contextID: 0,
          invoke: { _, _, _, _ in 0 },
          securityEvidence: { _ in CPUStartupSecurityFeatureSet.required(for: .arm64) },
          kernelEntryEvidence: { _ in true },
          now: { defer { clock &+= 1 }; return clock })
        if case .failure(let failure) = composition.publishProcessorPopulation(
          controller: controller, into: output)
        { return failure }
        return nil
      }
    }
  }
}

@Test func armPublicationIsBoundToTheHandoffDeviceTreeInventory() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let scratch = CompositionDeviceTreeInventoryScratch()
  try #require(admitCompositionDeviceTreeInventory(fixture: fixture, into: &composition, scratch: scratch) == nil)
  #expect(composition.admittedDeviceTreeProcessorCount == 2)
  try #require(admitCompositionPSCI(fixture: fixture, into: &composition) == nil)
  #expect(composition.aarch64PSCIDiscovery == .deviceTree)

  let failure = publishARMCompositionPopulation(
    inventory: compositionDeviceTreeInventory(), composition: &composition)
  #expect(failure == nil && composition.publishedProcessorCount == 2)
}

@Test func armPublicationWithoutTheDeviceTreeInventoryIsNamedExactly() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  #expect(
    publishARMCompositionPopulation(
      inventory: compositionDeviceTreeInventory(), composition: &composition)
      == .processorInventoryNotAdmitted)
}

@Test func armPublicationFallsBackToACPIWhenNoDeviceTreeRootExists() throws {
  var fixture = compositionFixture(usableRegions: twoUsableRegions())
  fixture.info.deviceTree = 0
  fixture.block = (0..<4096).map { bootInfoByte(fixture.info, offset: UInt64($0)) }
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let acpiMemory = compositionACPIMemory(
    records: compositionGICC(mpidr: 0, uid: 0) + compositionGICC(mpidr: 1, uid: 1),
    includeFADT: true)
  let scratch = CompositionACPIInventoryScratch()
  var acpiAdmissionFailure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitACPIProcessorInventory(
      acpiMemory, family: .arm64, into: scratch.storage, map: map, at: fixture.mapAddress)
    { acpiAdmissionFailure = failure }
  }
  if let acpiAdmissionFailure {
    Issue.record("valid arm64 ACPI inventory refused: \(acpiAdmissionFailure)")
    return
  }
  try #require(admitCompositionKernelImage(fixture, into: &composition) == nil)
  try #require(admitCompositionPSCI(fixture: fixture, into: &composition, memory: acpiMemory) == nil)
  #expect(composition.aarch64PSCIDiscovery == .acpiFixedTable)
  let inventory = [
    FirmwareProcessor(hardwareID: 0, acpiUID: 0),
    FirmwareProcessor(hardwareID: 1, acpiUID: 1),
  ]
  inventory.withUnsafeBufferPointer { processors in
    #expect(admitCompositionAArch64SecondaryHold(into: &composition, processors: processors))
  }
  #expect(publishARMCompositionPopulation(inventory: inventory, composition: &composition) == nil)
}

@Test func deviceTreeInventoryAdmissionFailureSurfacesExactlyThroughComposition() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let duplicateTree = bootInventoryMachine(cpus: [bootInventoryCPU(0), bootInventoryCPU(0)])
  let scratch = CompositionDeviceTreeInventoryScratch()
  #expect(
    admitCompositionDeviceTreeInventory(
      fixture: fixture, into: &composition, scratch: scratch,
      memory: compositionDeviceTreeMemory(tree: duplicateTree))
      == .deviceTreeInventoryAdmission(.duplicateProcessorHardwareID(hardwareID: 0)))
}

@Test func deviceTreeInventoryAdmissionIsOneShot() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let scratch = CompositionDeviceTreeInventoryScratch()
  try #require(admitCompositionDeviceTreeInventory(fixture: fixture, into: &composition, scratch: scratch) == nil)
  #expect(
    admitCompositionDeviceTreeInventory(fixture: fixture, into: &composition, scratch: scratch)
      == .processorInventoryAlreadyAdmitted)
}

@Test func deviceTreeInventoryInUsableMemoryIsRefusedBeforeAdmission() throws {
  let fixture = partialDeviceTreeOwnershipFixture(usableTail: true)
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let scratch = CompositionDeviceTreeInventoryScratch()
  var failure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { bytes in
    if case .failure(let exact) = composition.admitDeviceTreeProcessorInventory(
      compositionDeviceTreeMemory(), family: .arm64, into: scratch.storage,
      map: bytes, at: fixture.mapAddress)
    { failure = exact }
  }
  #expect(failure == .deviceTreeInventoryOwnership(.deviceTreeInUsableMemory))
  #expect(composition.admittedDeviceTreeProcessorCount == nil)
}

@Test func uncoveredDeviceTreeInventoryMemoryIsRefusedBeforeAdmission() throws {
  let fixture = partialDeviceTreeOwnershipFixture(usableTail: false)
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let scratch = CompositionDeviceTreeInventoryScratch()
  var failure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { bytes in
    if case .failure(let exact) = composition.admitDeviceTreeProcessorInventory(
      compositionDeviceTreeMemory(), family: .arm64, into: scratch.storage,
      map: bytes, at: fixture.mapAddress)
    { failure = exact }
  }
  #expect(failure == .deviceTreeInventoryOwnership(.uncoveredDeviceTree))
  #expect(composition.admittedDeviceTreeProcessorCount == nil)
}

@Test func deviceTreeInventoryRejectsASubstitutedMemoryMapBeforeParsing() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let scratch = CompositionDeviceTreeInventoryScratch()
  var failure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { bytes in
    if case .failure(let exact) = composition.admitDeviceTreeProcessorInventory(
      compositionDeviceTreeMemory(), family: .arm64, into: scratch.storage,
      map: bytes, at: fixture.mapAddress + 32)
    { failure = exact }
  }
  #expect(
    failure == .memoryMapAddressMismatch(
      admitted: fixture.mapAddress, presented: fixture.mapAddress + 32))
  #expect(composition.admittedDeviceTreeProcessorCount == nil)
}

@Test func acpiInventoryChainInUsableMemoryIsRefusedBeforeAdmission() throws {
  let fixture = partialACPIChainOwnershipFixture(usableTail: true)
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let scratch = CompositionACPIInventoryScratch()
  var failure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { bytes in
    if case .failure(let exact) = composition.admitACPIProcessorInventory(
      compositionACPIMemory(), family: .x64, into: scratch.storage,
      map: bytes, at: fixture.mapAddress)
    { failure = exact }
  }
  #expect(failure == .acpiInventoryOwnership(.xsdtInUsableMemory))
  #expect(composition.admittedACPIProcessorCount == nil)
}

@Test func uncoveredACPIInventoryChainIsRefusedBeforeAdmission() throws {
  let fixture = partialACPIChainOwnershipFixture(usableTail: false)
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let scratch = CompositionACPIInventoryScratch()
  var failure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { bytes in
    if case .failure(let exact) = composition.admitACPIProcessorInventory(
      compositionACPIMemory(), family: .x64, into: scratch.storage,
      map: bytes, at: fixture.mapAddress)
    { failure = exact }
  }
  #expect(failure == .acpiInventoryOwnership(.uncoveredXSDT))
  #expect(composition.admittedACPIProcessorCount == nil)
}

@Test func acpiInventoryRejectsASubstitutedMemoryMapBeforeParsing() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let scratch = CompositionACPIInventoryScratch()
  var failure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { bytes in
    if case .failure(let exact) = composition.admitACPIProcessorInventory(
      compositionACPIMemory(), family: .x64, into: scratch.storage,
      map: bytes, at: fixture.mapAddress + 32)
    { failure = exact }
  }
  #expect(
    failure == .memoryMapAddressMismatch(
      admitted: fixture.mapAddress, presented: fixture.mapAddress + 32))
  #expect(composition.admittedACPIProcessorCount == nil)
}

private func splitACPIOwnershipFixture() -> CompositionFixture {
  // The RSDP and XSDT end below 0x50880 while the MADT begins exactly there,
  // so a split map can hand only the MADT extent to the allocator.
  var regions = [
    PhysicalRegion(base: 0x10000, length: 0x1000, kind: 8, attributes: 0),
    PhysicalRegion(base: 0x12000, length: 0x1000, kind: 8, attributes: 0),
    PhysicalRegion(base: 0x20000, length: 0x1800, kind: 7, attributes: 0),
    PhysicalRegion(base: 0x30000, length: 0x800, kind: 1, attributes: 0),
    PhysicalRegion(base: 0x40000, length: 0x1000, kind: 1, attributes: 0),
    PhysicalRegion(base: 0x50000, length: 0x880, kind: 1, attributes: 0),
    PhysicalRegion(base: 0x50880, length: 0x780, kind: 0, attributes: 0),
    PhysicalRegion(base: 0x100000, length: 0x800000, kind: 0, attributes: 0),
  ]
  regions.sort { $0.base < $1.base }
  let log = verificationLog()
  var info = emptyBootInfo()
  info.year = 26
  info.month = 11
  info.week = 1
  info.mapAddress = 0x12000
  info.deviceTree = 0
  info.rsdp = 0x50800
  info.mapCount = UInt64(regions.count)
  info.bootSet = 0x20000
  info.bootSetSize = UInt64(verificationBootSet.count)
  info.logAddress = 0x30000
  info.logSize = UInt64(log.count)
  info.kernelVirtual = 0xffff_8000_0000_4000
  info.kernelPhysical = 0x40000
  info.slot = 1
  info.security = 1
  info.entropy0 = 0x9e37_79b9_7f4a_7c15
  info.entropy3 = 0x243f_6a88_85a3_08d3
  var map: [UInt8] = []
  for region in regions {
    for offset in 0..<32 { map.append(regionByte(region, offset: UInt64(offset))) }
  }
  return CompositionFixture(
    info: info, block: (0..<4096).map { bootInfoByte(info, offset: UInt64($0)) },
    map: map, log: log, bootSet: fixtureBootSet(),
    blockAddress: 0x10000, mapAddress: 0x12000, usableBytes: 0x800780,
    inventoryScratch: CompositionMemoryInventoryScratch(count: regions.count))
}

@Test func acpiInventoryMADTAloneInUsableMemoryIsNamedPerTable() throws {
  let fixture = splitACPIOwnershipFixture()
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let scratch = CompositionACPIInventoryScratch()
  var failure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { bytes in
    if case .failure(let exact) = composition.admitACPIProcessorInventory(
      compositionACPIMemory(), family: .x64, into: scratch.storage,
      map: bytes, at: fixture.mapAddress)
    { failure = exact }
  }
  #expect(failure == .acpiInventoryOwnership(.madtInUsableMemory))
  #expect(composition.admittedACPIProcessorCount == nil)
}

@Test func publicationRejectsAnInventoryParsedForAnotherProcessorFamily() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let scratch = CompositionDeviceTreeInventoryScratch()
  var admissionFailure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitDeviceTreeProcessorInventory(
      compositionDeviceTreeMemory(), family: .rv64, into: scratch.storage,
      map: map, at: fixture.mapAddress)
    { admissionFailure = failure }
  }
  if admissionFailure != nil {
    Issue.record("valid rv64 device-tree inventory refused")
    return
  }
  // The PSCI artifact is admitted so the family mismatch, not the missing
  // transport evidence, is the refusal under test.
  try #require(admitCompositionPSCI(fixture: fixture, into: &composition) == nil)
  #expect(
    publishARMCompositionPopulation(
      inventory: compositionDeviceTreeInventory(), composition: &composition)
      == .processorInventoryFamilyMismatch(admitted: .rv64, startup: .arm64))
}

private let compositionMailboxPage: UInt64 = 0x60000

private func compositionWakeupRecord(mailbox: UInt64) -> [UInt8] {
  var record = [UInt8(0x10), 24, 1, 0, 0, 0, 0, 0]
  for shift in stride(from: 0, through: 56, by: 8) {
    record.append(UInt8(truncatingIfNeeded: mailbox >> UInt64(shift)))
  }
  for _ in 0..<8 { record.append(0) }
  return record
}

private func compositionWakeupMemory(
  command: UInt16 = 0, includeRecord: Bool = true
) -> HostBytes {
  var records = compositionLocalAPIC(uid: 11, id: 11) + compositionLocalAPIC(uid: 22, id: 22)
  if includeRecord { records += compositionWakeupRecord(mailbox: compositionMailboxPage) }
  var memory = compositionACPIMemory(records: records, count: 0x62000)
  memory.putByte(compositionMailboxPage, value: UInt8(command & 255))
  memory.putByte(compositionMailboxPage + 1, value: UInt8(command >> 8))
  return memory
}

private func wakeupCompositionFixture(mailboxKind: UInt32 = 5) -> CompositionFixture {
  compositionFixture(
    usableRegions: twoUsableRegions(),
    extraRegions: [
      PhysicalRegion(base: compositionMailboxPage, length: 0x1000, kind: mailboxKind, attributes: 0)
    ])
}

private func shortenCompositionMapEntry(
  _ fixture: inout CompositionFixture, base: UInt64, length: UInt64
) {
  for index in 0..<(fixture.map.count / 32) {
    let offset = index * 32
    var entryBase: UInt64 = 0
    for byte in 0..<8 {
      entryBase |= UInt64(fixture.map[offset + byte]) << UInt64(8 * byte)
    }
    guard entryBase == base else { continue }
    for byte in 0..<8 {
      fixture.map[offset + 8 + byte] = UInt8(truncatingIfNeeded: length >> UInt64(8 * byte))
    }
    return
  }
}

private func admitCompositionWakeupMailbox(
  into composition: inout EarlyBootComposition,
  fixture: CompositionFixture,
  memory: HostBytes,
  mapAddress: UInt64? = nil
) -> EarlyBootCompositionFailure? {
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitX64WakeupMailbox(
      memory, map: map, at: mapAddress ?? fixture.mapAddress)
    { return failure }
    return nil
  }
}

@Test func mailboxTransportPublicationReachesTheEstablishedPopulation() throws {
  let fixture = wakeupCompositionFixture()
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let memory = compositionWakeupMemory()
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(
    admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch, memory: memory) == nil)
  try #require(
    admitCompositionWakeupMailbox(into: &composition, fixture: fixture, memory: memory) == nil)
  #expect(composition.x64WakeupMailbox?.mailbox.mailboxAddress == compositionMailboxPage)

  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var publication = blankCompositionPublication(compositionInventory().count)
  var published = false
  enteredController(
    &composition, compositionInventory(), states: &states, publication: &publication,
    transport: .x64AcpiWakeupMailbox
  ) { composition, controller, output in
    if case .success = composition.publishProcessorPopulation(
      controller: controller, into: output)
    { published = true }
  }
  #expect(published && composition.publishedProcessorCount == 2)
}

@Test func mailboxTransportPublicationWithoutTheBindingIsNamedExactly() throws {
  let fixture = wakeupCompositionFixture()
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let memory = compositionWakeupMemory()
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(
    admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch, memory: memory) == nil)

  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var publication = blankCompositionPublication(compositionInventory().count)
  var failure: EarlyBootCompositionFailure?
  enteredController(
    &composition, compositionInventory(), states: &states, publication: &publication,
    transport: .x64AcpiWakeupMailbox
  ) { composition, controller, output in
    if case .failure(let exact) = composition.publishProcessorPopulation(
      controller: controller, into: output)
    { failure = exact }
  }
  #expect(failure == .wakeupMailboxNotAdmitted && composition.publishedProcessorCount == nil)
}

@Test func mailboxAdmissionOnAHandoffWithoutACPIIsNamedExactly() throws {
  var fixture = wakeupCompositionFixture()
  fixture.info.rsdp = 0
  fixture.block = (0..<4096).map { bootInfoByte(fixture.info, offset: UInt64($0)) }
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  #expect(
    admitCompositionWakeupMailbox(
      into: &composition, fixture: fixture, memory: compositionWakeupMemory())
      == .wakeupMailboxAbsentInHandoff)
}

@Test func mailboxAdmissionIsOneShot() throws {
  let fixture = wakeupCompositionFixture()
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let memory = compositionWakeupMemory()
  try #require(
    admitCompositionWakeupMailbox(into: &composition, fixture: fixture, memory: memory) == nil)
  #expect(
    admitCompositionWakeupMailbox(into: &composition, fixture: fixture, memory: memory)
      == .wakeupMailboxAlreadyAdmitted)
}

@Test func aMADTWithoutTheWakeupRecordIsAbsentMechanismEvidence() throws {
  let fixture = wakeupCompositionFixture()
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  #expect(
    admitCompositionWakeupMailbox(
      into: &composition, fixture: fixture, memory: compositionWakeupMemory(includeRecord: false))
      == .wakeupMailboxAbsentInFirmware)
}

@Test func mailboxAdmissionAtAWrongMapAddressIsSubstitutionEvidence() throws {
  let fixture = wakeupCompositionFixture()
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  #expect(
    admitCompositionWakeupMailbox(
      into: &composition, fixture: fixture, memory: compositionWakeupMemory(),
      mapAddress: fixture.mapAddress + 0x1000)
      == .memoryMapAddressMismatch(
        admitted: fixture.mapAddress, presented: fixture.mapAddress + 0x1000))
}

@Test func mailboxDiscoveryRequiresBackedACPIChainBytes() throws {
  var fixture = wakeupCompositionFixture()
  // The RSDP prefix and XSDT remain non-allocator backed, so structural
  // handoff admission succeeds, but the entry now ends exactly where the
  // MADT begins. Discovery can checksum the table yet cannot make it
  // startup-mechanism authority because the immutable map backs none of it.
  shortenCompositionMapEntry(&fixture, base: 0x50000, length: 0x880)
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  #expect(
    admitCompositionWakeupMailbox(
      into: &composition, fixture: fixture, memory: compositionWakeupMemory())
      == .wakeupMailboxACPIOwnership(.uncoveredMADT))
  #expect(composition.x64WakeupMailbox == nil)
}

@Test func mailboxCoverageOfTheWrongKindIsBindingEvidence() throws {
  let fixture = wakeupCompositionFixture(mailboxKind: 1)
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  #expect(
    admitCompositionWakeupMailbox(
      into: &composition, fixture: fixture, memory: compositionWakeupMemory())
      == .wakeupMailboxBinding(.mailboxCoverageNotNVS(kind: 1)))
}

@Test func aNonNoopMailboxCommandIsFirstUseEvidence() throws {
  let fixture = wakeupCompositionFixture()
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  #expect(
    admitCompositionWakeupMailbox(
      into: &composition, fixture: fixture, memory: compositionWakeupMemory(command: 1))
      == .wakeupMailboxBinding(.mailboxCommandNotNoop(command: 1)))
}

@Test func sipiPublicationNeedsNoMailboxBinding() throws {
  let fixture = wakeupCompositionFixture()
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let memory = compositionWakeupMemory()
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(
    admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch, memory: memory) == nil)

  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var publication = blankCompositionPublication(compositionInventory().count)
  var published = false
  enteredController(&composition, compositionInventory(), states: &states, publication: &publication) {
    composition, controller, output in
    if case .success = composition.publishProcessorPopulation(
      controller: controller, into: output)
    { published = true }
  }
  #expect(published && composition.publishedProcessorCount == 2)
}

private enum CompositionDriveIssue: Error, Equatable {
  case refused
}

private func establishedComposition(
  _ fixture: CompositionFixture, scratch: CompositionACPIInventoryScratch
) throws -> EarlyBootComposition {
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  try #require(admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: scratch) == nil)
  return composition
}

/// Drive the fixture machine through every heap prerequisite. The kernel
/// extent is optional only so the missing-artifact test can leave that one
/// input absent while every ordering, measurement, entropy, processor and
/// security requirement is already satisfied.
private func prepareCompositionForHeap(
  _ fixture: CompositionFixture, scratch: CompositionACPIInventoryScratch,
  into composition: inout EarlyBootComposition, admitKernelImage: Bool = true,
  admitKernelEntry: Bool = true, admitBootSetInventory: Bool = true,
  measuredBootSet: UnsafeRawBufferPointer? = nil,
  measuredAdmission: ((inout EarlyBootComposition) -> Bool)? = nil
) throws {
  try #require(admitComposition(fixture, into: &composition) == nil)
  if admitKernelEntry {
    try #require(admitKernelEntryCompositionX64(&composition, tbibPhysical: fixture.blockAddress) == nil)
  }
  if let measuredAdmission {
    try #require(measuredAdmission(&composition))
  } else if let measuredBootSet {
    var bootSetAdmitted = false
    fixture.log.withUnsafeBytes { log in
      if case .success = composition.admitMeasuredBoot(
        log: log, at: fixture.info.logAddress,
        bootSet: measuredBootSet, at: fixture.info.bootSet,
        readPCR: livePCRReader(for: fixture.log))
      { bootSetAdmitted = true }
    }
    try #require(bootSetAdmitted)
  } else {
    try #require(admitCompositionMeasuredBoot(fixture, into: &composition) == nil)
  }
  if admitBootSetInventory {
    var bootSetDigestScratch = BootSetBlake3Scratch()
    var bootSetInventoryAdmitted = false
    withKernelBootInventoryDriver { drivers in
      if case .success = composition.admitKernelBootSetInventory(
        driverNames: drivers, digestScratch: &bootSetDigestScratch)
      { bootSetInventoryAdmitted = true }
    }
    try #require(bootSetInventoryAdmitted)
  }
  if admitKernelImage {
    try #require(admitCompositionKernelImage(fixture, into: &composition) == nil)
  }
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  try #require(admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: scratch) == nil)

  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var publication = blankCompositionPublication(compositionInventory().count)
  var published = false
  enteredController(&composition, compositionInventory(), states: &states, publication: &publication) {
    composition, controller, output in
    if case .success = composition.publishProcessorPopulation(
      controller: controller, into: output)
    { published = true }
  }
  try #require(published)

  var capabilityStates = [UInt8](repeating: 0, count: 2)
  var activated = false
  capabilityStates.withUnsafeMutableBufferPointer { state in
    guard var reduction = compositionCapabilityReduction(
      &composition, population: 2, states: state)
    else { return }
    var features = MachineFeatureWords()
    features.insert(bit: 3)
    for index in 0..<2 {
      guard case .success = reduction.publish(
        inventoryIndex: index,
        evidence: BitsetCapabilityEvidence(
          features: features, physicalAddressBits: 46, virtualAddressBits: 48))
      else { return }
    }
    if case .success = composition.activateMachineSecurity(reduction: reduction) {
      activated = true
    }
  }
  try #require(activated)

  var entropyAdmitted = false
  if case .success = composition.admitBootEntropy() { entropyAdmitted = true }
  try #require(entropyAdmitted)
  var seedTaken = false
  if case .success = composition.takeBootEntropySeed() { seedTaken = true }
  try #require(seedTaken)
}

private func compositionDrive(
  _ composition: inout EarlyBootComposition,
  controller: inout CPUStartupController,
  securityEvidence: CPUStartupSecurityFeatureSet?? = nil,
  entryEvidence: Bool = true,
  issueAccepted: Bool = true,
  issued: ((UInt64) -> Void)? = nil,
  tickNanos: UInt64 = 1_000_000_000
) -> Result<SecondaryCPUStartupDriveReport, SecondaryStartupCompositionFailure<CompositionDriveIssue>> {
  var tick: UInt64 = 0
  return composition.driveSecondaryStartup(
    controller: &controller,
    issue: { request -> Result<Void, CompositionDriveIssue> in
      issued?(request.hardwareID)
      return issueAccepted ? .success(()) : .failure(.refused)
    },
    securityEvidence: { _ in securityEvidence ?? CPUStartupSecurityFeatureSet.required(for: .x64) },
    kernelEntryEvidence: { _ in entryEvidence },
    now: { defer { tick &+= tickNanos }; return tick })
}

@Test func compositionDriveStartsTheSecondaryAndPublishesTheMachine() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  var composition = try establishedComposition(fixture, scratch: scratch)

  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var publication = blankCompositionPublication(compositionInventory().count)
  var issuedOrder: [UInt64] = []
  var report: SecondaryCPUStartupDriveReport?
  var published = false
  startupController(compositionInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .x64, transport: .x64InitSipiSipi,
          processors: processors, states: state, bootHardwareID: 11))
    }) { controller in
    if case .success(let completed) = compositionDrive(
      &composition, controller: &controller, issued: { issuedOrder.append($0) })
    { report = completed }
    publication.withUnsafeMutableBufferPointer { output in
      if case .success = composition.publishProcessorPopulation(
        controller: controller, into: output)
      { published = true }
    }
  }
  try #require(report != nil)
  #expect(
    report?.enteredSecondaryCount == 1 && report?.probeCount == 1
      && issuedOrder == [22] && composition.secondaryStartupReport == report
      && published && composition.publishedProcessorCount == 2)
}

@Test func compositionDriveBeforeTheHandoffIsNamedExactly() throws {
  var composition = EarlyBootComposition()
  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var failure: SecondaryStartupCompositionFailure<CompositionDriveIssue>?
  startupController(compositionInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .x64, transport: .x64InitSipiSipi,
          processors: processors, states: state, bootHardwareID: 11))
    }) { controller in
    if case .failure(let exact) = compositionDrive(&composition, controller: &controller) {
      failure = exact
    }
  }
  #expect(failure == .composition(.ordering(.handoffNotAdmitted)))
}

@Test func compositionDriveBeforeTheInventoryIsNamedExactly() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var failure: SecondaryStartupCompositionFailure<CompositionDriveIssue>?
  startupController(compositionInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .x64, transport: .x64InitSipiSipi,
          processors: processors, states: state, bootHardwareID: 11))
    }) { controller in
    if case .failure(let exact) = compositionDrive(&composition, controller: &controller) {
      failure = exact
    }
  }
  #expect(failure == .composition(.ordering(.memoryInventoryNotEstablished)))
}

@Test func compositionDriveWithoutTheAdmittedInventoryIsNamedExactly() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var doorbells = 0
  var failure: SecondaryStartupCompositionFailure<CompositionDriveIssue>?
  startupController(compositionInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .x64, transport: .x64InitSipiSipi,
          processors: processors, states: state, bootHardwareID: 11))
    }) { controller in
    if case .failure(let exact) = compositionDrive(
      &composition, controller: &controller, issued: { _ in doorbells += 1 })
    { failure = exact }
  }
  #expect(failure == .composition(.processorInventoryNotAdmitted) && doorbells == 0)
}

@Test func aSubstitutedControllerNeverReachesTheMachine() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  var composition = try establishedComposition(fixture, scratch: scratch)

  let wrongInventory = [
    FirmwareProcessor(hardwareID: 11, acpiUID: 11),
    FirmwareProcessor(hardwareID: 22, acpiUID: 23),
  ]
  var states = [UInt8](repeating: 0, count: wrongInventory.count)
  var doorbells = 0
  var failure: SecondaryStartupCompositionFailure<CompositionDriveIssue>?
  startupController(wrongInventory, states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .x64, transport: .x64InitSipiSipi,
          processors: processors, states: state, bootHardwareID: 11))
    }) { controller in
    if case .failure(let exact) = compositionDrive(
      &composition, controller: &controller, issued: { _ in doorbells += 1 })
    { failure = exact }
  }
  #expect(
    failure == .composition(.processorInventoryIdentityMismatch(inventoryIndex: 1))
      && doorbells == 0 && composition.secondaryStartupReport == nil)
}

@Test func theMailboxTransportCannotDriveWithoutTheBinding() throws {
  let fixture = wakeupCompositionFixture()
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let memory = compositionWakeupMemory()
  let scratch = CompositionACPIInventoryScratch()
  try #require(
    admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: scratch, memory: memory) == nil)

  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var doorbells = 0
  var failure: SecondaryStartupCompositionFailure<CompositionDriveIssue>?
  compositionInventory().withUnsafeBufferPointer { processors in
    states.withUnsafeMutableBufferPointer { state in
      guard var controller = CPUStartupController(
        family: .x64, transport: .x64AcpiWakeupMailbox, processors: processors,
        states: state, bootHardwareID: 11)
      else { return }
      if case .failure(let exact) = compositionDrive(
        &composition, controller: &controller, issued: { _ in doorbells += 1 })
      { failure = exact }
    }
  }
  #expect(failure == .composition(.wakeupMailboxNotAdmitted) && doorbells == 0)
}

@Test func aTerminalDriveFailureConsumesTheOneAttempt() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  var composition = try establishedComposition(fixture, scratch: scratch)

  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var failure: SecondaryStartupCompositionFailure<CompositionDriveIssue>?
  var second: SecondaryStartupCompositionFailure<CompositionDriveIssue>?
  startupController(compositionInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .x64, transport: .x64InitSipiSipi,
          processors: processors, states: state, bootHardwareID: 11))
    }) { controller in
    if case .failure(let exact) = compositionDrive(
      &composition, controller: &controller, issueAccepted: false)
    { failure = exact }
    if case .failure(let exact) = compositionDrive(&composition, controller: &controller) {
      second = exact
    }
  }
  #expect(
    failure == .drive(.startupIssueFailure(inventoryIndex: 1, hardwareID: 22, failure: .refused))
      && second == .composition(.secondaryStartupAlreadyDriven)
      && composition.secondaryStartupReport == nil)
}

@Test func aSecondaryThatNeverAnswersIsExactTimeoutEvidence() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  var composition = try establishedComposition(fixture, scratch: scratch)

  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var failure: SecondaryStartupCompositionFailure<CompositionDriveIssue>?
  startupController(compositionInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .x64, transport: .x64InitSipiSipi,
          processors: processors, states: state, bootHardwareID: 11))
    }) { controller in
    if case .failure(let exact) = compositionDrive(
      &composition, controller: &controller, securityEvidence: .some(nil), entryEvidence: false)
    { failure = exact }
  }
  #expect(
    failure == .drive(.securityEvidenceTimeout(inventoryIndex: 1, hardwareID: 22, polls: 10)))
}

@Test func psciAdmissionRequiresTheHandoffAndIsOneShot() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  #expect(admitCompositionPSCI(fixture: fixture, into: &composition) == .ordering(.handoffNotAdmitted))

  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(admitCompositionPSCI(fixture: fixture, into: &composition) == nil)
  #expect(admitCompositionPSCI(fixture: fixture, into: &composition) == .psciAlreadyAdmitted)
}

@Test func psciTreeAdmissionFailureSurfacesExactlyThroughComposition() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let hvcTree = bootInventoryMachine(cpus: [bootInventoryCPU(0), bootInventoryCPU(1)])
  #expect(
    admitCompositionPSCI(fixture: fixture, into: &composition, memory: compositionDeviceTreeMemory(tree: hvcTree))
      == .psciTreeAdmission(.absentPSCINode))
}

@Test func psciAdmissionRejectsASubstitutedMemoryMapBeforeParsing() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  var failure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { map in
    if case .failure(let exact) = composition.admitAArch64PSCI(
      compositionDeviceTreeMemory(), map: map, at: fixture.mapAddress + 32)
    { failure = exact }
  }
  #expect(
    failure == .memoryMapAddressMismatch(
      admitted: fixture.mapAddress, presented: fixture.mapAddress + 32))
  #expect(composition.aarch64PSCIDiscovery == nil)
}

@Test func psciTreeInUsableMemoryIsExactOwnershipEvidence() throws {
  let fixture = partialDeviceTreeOwnershipFixture(usableTail: true)
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  var failure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { bytes in
    if case .failure(let exact) = composition.admitAArch64PSCI(
      compositionDeviceTreeMemory(), map: bytes, at: fixture.mapAddress)
    { failure = exact }
  }
  #expect(failure == .psciTreeOwnership(.deviceTreeInUsableMemory))
  #expect(composition.aarch64PSCIDiscovery == nil)
}

@Test func uncoveredPSCITreeMemoryIsExactOwnershipEvidence() throws {
  let fixture = partialDeviceTreeOwnershipFixture(usableTail: false)
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  var failure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { bytes in
    if case .failure(let exact) = composition.admitAArch64PSCI(
      compositionDeviceTreeMemory(), map: bytes, at: fixture.mapAddress)
    { failure = exact }
  }
  #expect(failure == .psciTreeOwnership(.uncoveredDeviceTree))
  #expect(composition.aarch64PSCIDiscovery == nil)
}

@Test func psciACPIChainInUsableMemoryIsExactOwnershipEvidence() throws {
  let fixture = partialACPIChainOwnershipFixture(usableTail: true)
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let acpiMemory = compositionACPIMemory(
    records: compositionGICC(mpidr: 0, uid: 0) + compositionGICC(mpidr: 1, uid: 1),
    includeFADT: true)
  var failure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { bytes in
    if case .failure(let exact) = composition.admitAArch64PSCI(
      acpiMemory, map: bytes, at: fixture.mapAddress)
    { failure = exact }
  }
  #expect(failure == .psciACPIOwnership(.xsdtInUsableMemory))
  #expect(composition.aarch64PSCIDiscovery == nil)
}

@Test func psciFADTAloneInUsableMemoryIsNamedPerTable() throws {
  // The split fixture backs the RSDP and XSDT below 0x50880 while the kind-0
  // extent above it covers the fixed table: the MADT chain the inventory
  // binding names is not part of PSCI evidence, so the refusal is the fixed
  // table's own exact ownership evidence.
  let fixture = splitACPIOwnershipFixture()
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let acpiMemory = compositionACPIMemory(
    records: compositionGICC(mpidr: 0, uid: 0) + compositionGICC(mpidr: 1, uid: 1),
    includeFADT: true)
  var failure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { bytes in
    if case .failure(let exact) = composition.admitAArch64PSCI(
      acpiMemory, map: bytes, at: fixture.mapAddress)
    { failure = exact }
  }
  #expect(failure == .psciACPIOwnership(.fadtInUsableMemory))
  #expect(composition.aarch64PSCIDiscovery == nil)
}

@Test func armPublicationWithoutThePSCIArtifactIsNamedExactly() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let scratch = CompositionDeviceTreeInventoryScratch()
  try #require(admitCompositionDeviceTreeInventory(fixture: fixture, into: &composition, scratch: scratch) == nil)
  #expect(
    publishARMCompositionPopulation(
      inventory: compositionDeviceTreeInventory(), composition: &composition)
      == .psciNotAdmitted)
}

@Test func armDriveWithoutThePSCIArtifactNeverReachesTheMachine() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let scratch = CompositionDeviceTreeInventoryScratch()
  try #require(admitCompositionDeviceTreeInventory(fixture: fixture, into: &composition, scratch: scratch) == nil)

  var states = [UInt8](repeating: 0, count: compositionDeviceTreeInventory().count)
  var doorbells = 0
  var failure: SecondaryStartupCompositionFailure<CompositionDriveIssue>?
  compositionDeviceTreeInventory().withUnsafeBufferPointer { processors in
    states.withUnsafeMutableBufferPointer { state in
      guard var controller = CPUStartupController(
        family: .arm64, transport: .psciCPUOn, processors: processors, states: state,
        bootHardwareID: 0)
      else { return }
      if case .failure(let exact) = compositionDrive(
        &composition, controller: &controller,
        securityEvidence: CPUStartupSecurityFeatureSet.required(for: .arm64),
        issued: { _ in doorbells += 1 })
      { failure = exact }
    }
  }
  #expect(failure == .composition(.psciNotAdmitted) && doorbells == 0)
}

private func admitCompositionHSM(
  into composition: inout EarlyBootComposition,
  probeError: UInt64 = 0, probeValue: UInt64 = 1
) -> EarlyBootCompositionFailure? {
  if case .failure(let failure) = composition.admitRV64SBIHSM(invoke: { _, _, _ in
    (error: probeError, value: probeValue)
  }) { return failure }
  return nil
}

private func admitCompositionRV64SecondaryHold(
  into composition: inout EarlyBootComposition,
  processors: UnsafeBufferPointer<FirmwareProcessor>
) -> Bool {
  guard let hold = admitRV64SecondaryHartHold(
    inventory: processors, bootHardwareID: 0,
    hartStatus: { $0 == 0 ? .started : .stopped })
  else { return false }
  if case .success = composition.admitSecondaryProcessorHold(.rv64(hold)) { return true }
  return false
}

private func admitCompositionRV64TreeInventory(
  fixture: CompositionFixture,
  into composition: inout EarlyBootComposition,
  scratch: CompositionDeviceTreeInventoryScratch,
  memory: HostBytes? = nil
) -> EarlyBootCompositionFailure? {
  var failure: EarlyBootCompositionFailure?
  var count = 0
  fixture.map.withUnsafeBytes { map in
    switch composition.admitDeviceTreeProcessorInventory(
      memory ?? compositionDeviceTreeMemory(), family: .rv64, into: scratch.storage,
      map: map, at: fixture.mapAddress)
    {
    case .failure(let exact): failure = exact
    case .success(let admitted): count = admitted
    }
  }
  if failure == nil && count > 0 {
    let processors = UnsafeBufferPointer(rebasing: scratch.storage[..<count])
    if !admitCompositionRV64SecondaryHold(into: &composition, processors: processors) {
      failure = .secondaryProcessorHoldInventoryMismatch
    }
  }
  if failure == nil {
    failure = admitCompositionKernelImage(fixture, into: &composition)
  }
  return failure
}

private func publishRV64CompositionPopulation(
  inventory: [FirmwareProcessor], composition: inout EarlyBootComposition
) -> EarlyBootCompositionFailure? {
  var states = [UInt8](repeating: 0, count: inventory.count)
  var publication = blankCompositionPublication(inventory.count)
  return inventory.withUnsafeBufferPointer { processors in
    states.withUnsafeMutableBufferPointer { state in
      publication.withUnsafeMutableBufferPointer { output in
        var admittedController: CPUStartupController?
        if case .success(let admitted) = composition.admitStartupController(
          family: .rv64, transport: .sbiHartStart, processors: processors, states: state,
          bootHardwareID: 0)
        { admittedController = admitted }
        else if let direct = CPUStartupController(
          family: .rv64, transport: .sbiHartStart, processors: processors, states: state,
          bootHardwareID: 0)
        { admittedController = direct }
        guard var controller = admittedController
        else {
          return .processorPublication(.secondaryNotEntered(inventoryIndex: 0, hardwareID: 0))
        }
        // As on aarch64, the entries are produced by the composition's
        // own hart-start drive rather than written directly.
        var clock: UInt64 = 0
        _ = composition.driveRV64SBIHartStartup(
          controller: &controller,
          entryPoint: 0x40800,
          contextID: 0,
          invoke: { _, _, _, _, _ in 0 },
          securityEvidence: { _ in CPUStartupSecurityFeatureSet.required(for: .rv64) },
          kernelEntryEvidence: { _ in true },
          now: { defer { clock &+= 1 }; return clock })
        if case .failure(let failure) = composition.publishProcessorPopulation(
          controller: controller, into: output)
        { return failure }
        return nil
      }
    }
  }
}

@Test func hsmAdmissionRequiresTheHandoffAndIsOneShot() throws {
  var composition = EarlyBootComposition()
  #expect(admitCompositionHSM(into: &composition) == .ordering(.handoffNotAdmitted))

  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  try #require(admitComposition(fixture, into: &composition) == nil)
  #expect(composition.rv64SBIHSMAdmitted == false)
  try #require(admitCompositionHSM(into: &composition) == nil)
  #expect(composition.rv64SBIHSMAdmitted)
  #expect(admitCompositionHSM(into: &composition) == .sbiHSMAlreadyAdmitted)
}

@Test func hsmProbeAbsenceSurfacesExactlyAndConsumesNothing() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  #expect(
    admitCompositionHSM(into: &composition, probeValue: 0)
      == .sbiHSMProbe(.hsmExtensionAbsent))
  #expect(composition.rv64SBIHSMAdmitted == false)
  // The probe is read-only, so a machine-visible absence consumes no
  // admission: a later probe answer can still be admitted.
  try #require(admitCompositionHSM(into: &composition) == nil)
  #expect(composition.rv64SBIHSMAdmitted)
}

@Test func hsmProbeRefusalSurfacesExactlyAndConsumesNothing() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  #expect(
    admitCompositionHSM(into: &composition, probeError: UInt64(bitPattern: -2))
      == .sbiHSMProbe(.probeRefusal(.notSupported)))
  #expect(composition.rv64SBIHSMAdmitted == false)
  try #require(admitCompositionHSM(into: &composition) == nil)
}

@Test func rv64PublicationWithoutTheHSMProbeIsNamedExactly() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let scratch = CompositionDeviceTreeInventoryScratch()
  try #require(admitCompositionRV64TreeInventory(fixture: fixture, into: &composition, scratch: scratch) == nil)
  #expect(
    publishRV64CompositionPopulation(
      inventory: compositionDeviceTreeInventory(), composition: &composition)
      == .sbiHSMNotAdmitted)
}

@Test func rv64PublicationReachesTheEstablishedPopulation() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let scratch = CompositionDeviceTreeInventoryScratch()
  try #require(admitCompositionRV64TreeInventory(fixture: fixture, into: &composition, scratch: scratch) == nil)
  try #require(admitCompositionHSM(into: &composition) == nil)
  let failure = publishRV64CompositionPopulation(
    inventory: compositionDeviceTreeInventory(), composition: &composition)
  #expect(failure == nil && composition.publishedProcessorCount == 2)
}

@Test func rv64DriveWithoutTheHSMProbeNeverReachesTheMachine() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let scratch = CompositionDeviceTreeInventoryScratch()
  try #require(admitCompositionRV64TreeInventory(fixture: fixture, into: &composition, scratch: scratch) == nil)

  var states = [UInt8](repeating: 0, count: compositionDeviceTreeInventory().count)
  var doorbells = 0
  var failure: SecondaryStartupCompositionFailure<CompositionDriveIssue>?
  compositionDeviceTreeInventory().withUnsafeBufferPointer { processors in
    states.withUnsafeMutableBufferPointer { state in
      guard var controller = CPUStartupController(
        family: .rv64, transport: .sbiHartStart, processors: processors, states: state,
        bootHardwareID: 0)
      else { return }
      if case .failure(let exact) = compositionDrive(
        &composition, controller: &controller,
        securityEvidence: CPUStartupSecurityFeatureSet.required(for: .rv64),
        issued: { _ in doorbells += 1 })
      { failure = exact }
    }
  }
  #expect(failure == .composition(.sbiHSMNotAdmitted) && doorbells == 0)
}

@Test func rv64DriveReachesTheMachineOnceTheProbeIsAdmitted() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let scratch = CompositionDeviceTreeInventoryScratch()
  try #require(admitCompositionRV64TreeInventory(fixture: fixture, into: &composition, scratch: scratch) == nil)
  try #require(admitCompositionHSM(into: &composition) == nil)

  var states = [UInt8](repeating: 0, count: compositionDeviceTreeInventory().count)
  var doorbells: [UInt64] = []
  var report: SecondaryCPUStartupDriveReport?
  compositionDeviceTreeInventory().withUnsafeBufferPointer { processors in
    states.withUnsafeMutableBufferPointer { state in
      var admittedController: CPUStartupController?
      if case .success(let admitted) = composition.admitStartupController(
        family: .rv64, transport: .sbiHartStart, processors: processors, states: state,
        bootHardwareID: 0)
      { admittedController = admitted }
      guard var controller = admittedController else { return }
      if case .success(let exact) = compositionDrive(
        &composition, controller: &controller,
        securityEvidence: CPUStartupSecurityFeatureSet.required(for: .rv64),
        issued: { doorbells.append($0) })
      { report = exact }
    }
  }
  #expect(doorbells == [1] && report?.enteredSecondaryCount == 1)
}

private func rawStatesController(
  _ inventory: [FirmwareProcessor], states: UnsafeMutableBufferPointer<UInt8>,
  body: (inout CPUStartupController) -> Void
) {
  inventory.withUnsafeBufferPointer { processors in
    guard var controller = CPUStartupController(
      family: .x64, transport: .x64InitSipiSipi, processors: processors, states: states,
      bootHardwareID: 11)
    else { return }
    body(&controller)
  }
}

@Test func startupStateCannotOverwriteTheBootBlock() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let handoff = CompositionWritableHandoff(fixture: fixture)
  var composition = EarlyBootComposition()
  try #require(admitWritableComposition(fixture, handoff: handoff, into: &composition) == nil)
  try #require(establishWritableCompositionInventory(fixture, handoff: handoff, into: &composition) == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(
    admitWritableCompositionACPIInventory(
      fixture: fixture, handoff: handoff, into: &composition, scratch: acpiScratch) == nil)

  guard let blockBase = handoff.block.baseAddress else { return }
  let overlappingStates = UnsafeMutableBufferPointer<UInt8>(
    start: blockBase.assumingMemoryBound(to: UInt8.self), count: compositionInventory().count)
  var publication = blankCompositionPublication(compositionInventory().count)
  var failure: EarlyBootCompositionFailure?
  publication.withUnsafeMutableBufferPointer { output in
    rawStatesController(compositionInventory(), states: overlappingStates) { controller in
      if case .failure(let exact) = composition.publishProcessorPopulation(
        controller: controller, into: output)
      { failure = exact }
    }
  }
  #expect(failure == .startupStateOverlapsBootBlock && composition.publishedProcessorCount == nil)
}

@Test func compositionStartupAdmissionProvesBootBlockOverlapBeforeWriting() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let handoff = CompositionWritableHandoff(fixture: fixture)
  var composition = EarlyBootComposition()
  try #require(admitWritableComposition(fixture, handoff: handoff, into: &composition) == nil)
  try #require(establishWritableCompositionInventory(fixture, handoff: handoff, into: &composition) == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(
    admitWritableCompositionACPIInventory(
      fixture: fixture, handoff: handoff, into: &composition, scratch: acpiScratch,
      admitHold: false) == nil)

  guard let blockBase = handoff.block.baseAddress else { return }
  let before = (0..<64).map { handoff.block[$0] }
  let overlappingStates = UnsafeMutableBufferPointer<UInt8>(
    start: blockBase.assumingMemoryBound(to: UInt8.self), count: compositionInventory().count)
  var failure: EarlyBootCompositionFailure?
  compositionInventory().withUnsafeBufferPointer { processors in
    if case .failure(let exact) = composition.admitStartupController(
      family: .x64, transport: .x64InitSipiSipi,
      processors: processors, states: overlappingStates, bootHardwareID: 11)
    { failure = exact }
  }
  #expect(failure == .startupStateOverlapsBootBlock)
  #expect((0..<64).map { handoff.block[$0] } == before)
}

@Test func compositionCapabilityAdmissionProvesBootBlockOverlapBeforeWriting() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let handoff = CompositionWritableHandoff(fixture: fixture)
  var composition = EarlyBootComposition()
  try #require(admitWritableComposition(fixture, handoff: handoff, into: &composition) == nil)
  try #require(establishWritableCompositionInventory(fixture, handoff: handoff, into: &composition) == nil)

  guard let blockBase = handoff.block.baseAddress else { return }
  let before = (0..<64).map { handoff.block[$0] }
  let overlappingStates = UnsafeMutableBufferPointer<UInt8>(
    start: blockBase.assumingMemoryBound(to: UInt8.self), count: 2)
  var failure: EarlyBootCompositionFailure?
  let result: Result<ProcessorCapabilityReduction<BitsetCapabilityEvidence>, EarlyBootCompositionFailure> =
    composition.admitCapabilityReduction(population: 2, states: overlappingStates)
  if case .failure(let exact) = result { failure = exact }
  #expect(failure == .capabilityStateOverlapsBootBlock)
  #expect((0..<64).map { handoff.block[$0] } == before)
}

@Test func compositionStartupAdmissionAcceptsOnlyOneDistinctStateArtifact() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let acpiScratch = CompositionACPIInventoryScratch()
  var composition = try establishedComposition(fixture, scratch: acpiScratch)
  var firstStates = [UInt8](repeating: 7, count: compositionInventory().count)
  var distinctStates = [UInt8](repeating: 7, count: compositionInventory().count)
  var firstAdmitted = false
  var sameMemoryReadmitted = false
  var distinctFailure: EarlyBootCompositionFailure?

  compositionInventory().withUnsafeBufferPointer { processors in
    firstStates.withUnsafeMutableBufferPointer { state in
      if case .success = composition.admitStartupController(
        family: .x64, transport: .x64InitSipiSipi,
        processors: processors, states: state, bootHardwareID: 11)
      { firstAdmitted = true }
      if case .success = composition.admitStartupController(
        family: .x64, transport: .x64InitSipiSipi,
        processors: processors, states: state, bootHardwareID: 11)
      { sameMemoryReadmitted = true }
    }
    distinctStates.withUnsafeMutableBufferPointer { state in
      if case .failure(let exact) = composition.admitStartupController(
        family: .x64, transport: .x64InitSipiSipi,
        processors: processors, states: state, bootHardwareID: 11)
      { distinctFailure = exact }
    }
  }
  #expect(firstAdmitted && sameMemoryReadmitted)
  #expect(distinctFailure == .startupControllerAlreadyAdmitted)
  #expect(distinctStates == [UInt8](repeating: 7, count: compositionInventory().count))
}

@Test func startupAndCapabilityAdmissionRejectEachOthersStateBeforeWriting() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let acpiScratch = CompositionACPIInventoryScratch()
  var composition = try establishedComposition(fixture, scratch: acpiScratch)
  var startupStates = [UInt8](repeating: 0, count: compositionInventory().count)
  var failure: EarlyBootCompositionFailure?

  compositionInventory().withUnsafeBufferPointer { processors in
    startupStates.withUnsafeMutableBufferPointer { state in
      guard case .success = composition.admitStartupController(
        family: .x64, transport: .x64InitSipiSipi,
        processors: processors, states: state, bootHardwareID: 11)
      else { return }
      guard let base = state.baseAddress else { return }
      for index in state.indices { state[index] = 7 }
      let overlapping = UnsafeMutableBufferPointer<UInt8>(start: base, count: 2)
      let result: Result<ProcessorCapabilityReduction<BitsetCapabilityEvidence>, EarlyBootCompositionFailure> =
        composition.admitCapabilityReduction(population: 2, states: overlapping)
      if case .failure(let exact) = result { failure = exact }
    }
  }
  #expect(failure == .capabilityStateOverlapsStartupState)
  #expect(startupStates == [UInt8](repeating: 7, count: compositionInventory().count))
}

@Test func startupAdmissionRejectsAdmittedCapabilityStateBeforeWriting() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let acpiScratch = CompositionACPIInventoryScratch()
  var composition = try establishedComposition(fixture, scratch: acpiScratch)
  var capabilityStates = [UInt8](repeating: 0, count: 2)
  var startupFailure: EarlyBootCompositionFailure?

  capabilityStates.withUnsafeMutableBufferPointer { capabilityState in
    let admitted: Result<ProcessorCapabilityReduction<BitsetCapabilityEvidence>, EarlyBootCompositionFailure> =
      composition.admitCapabilityReduction(population: 2, states: capabilityState)
    guard case .success = admitted, let base = capabilityState.baseAddress else { return }
    for index in capabilityState.indices { capabilityState[index] = 7 }
    let overlapping = UnsafeMutableBufferPointer<UInt8>(
      start: base, count: compositionInventory().count)
    compositionInventory().withUnsafeBufferPointer { processors in
      if case .failure(let exact) = composition.admitStartupController(
        family: .x64, transport: .x64InitSipiSipi,
        processors: processors, states: overlapping, bootHardwareID: 11)
      { startupFailure = exact }
    }
  }
  #expect(startupFailure == .startupStateOverlapsCapabilityState)
  #expect(capabilityStates == [UInt8](repeating: 7, count: 2))
}

@Test func startupStateCannotOverwriteTheMemoryMap() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let handoff = CompositionWritableHandoff(fixture: fixture)
  var composition = EarlyBootComposition()
  try #require(admitWritableComposition(fixture, handoff: handoff, into: &composition) == nil)
  try #require(establishWritableCompositionInventory(fixture, handoff: handoff, into: &composition) == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(
    admitWritableCompositionACPIInventory(
      fixture: fixture, handoff: handoff, into: &composition, scratch: acpiScratch) == nil)

  guard let mapBase = handoff.map.baseAddress else { return }
  let overlappingStates = UnsafeMutableBufferPointer<UInt8>(
    start: mapBase.assumingMemoryBound(to: UInt8.self), count: compositionInventory().count)
  var publication = blankCompositionPublication(compositionInventory().count)
  var failure: EarlyBootCompositionFailure?
  publication.withUnsafeMutableBufferPointer { output in
    rawStatesController(compositionInventory(), states: overlappingStates) { controller in
      if case .failure(let exact) = composition.publishProcessorPopulation(
        controller: controller, into: output)
      { failure = exact }
    }
  }
  #expect(failure == .startupStateOverlapsMap && composition.publishedProcessorCount == nil)
}

@Test func startupStateCannotOverwriteTheMemoryInventoryArtifact() throws {
  let usableRegions = twoUsableRegions()
  let fixture = compositionFixture(usableRegions: usableRegions)
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch) == nil)

  var failure: SecondaryStartupCompositionFailure<CompositionDriveIssue>?
  var doorbells = 0
  fixture.inventoryScratch.regions.withUnsafeMutableBufferPointer { regions in
    guard let base = regions.baseAddress else { return }
    let overlappingStates = UnsafeMutableBufferPointer<UInt8>(
      start: UnsafeMutableRawPointer(base).assumingMemoryBound(to: UInt8.self),
      count: compositionInventory().count)
    rawStatesController(compositionInventory(), states: overlappingStates) { controller in
      if case .failure(let exact) = compositionDrive(
        &composition, controller: &controller, issued: { _ in doorbells += 1 })
      { failure = exact }
    }
  }
  #expect(
    failure == .composition(.startupStateOverlapsMemoryInventory)
      && doorbells == 0 && composition.secondaryStartupReport == nil)
}

@Test func startupStateCannotOverwriteTheProcessorInventoryArtifact() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch) == nil)

  guard let inventoryBase = acpiScratch.storage.baseAddress else { return }
  let overlappingStates = UnsafeMutableBufferPointer<UInt8>(
    start: UnsafeMutableRawPointer(inventoryBase).assumingMemoryBound(to: UInt8.self),
    count: compositionInventory().count)
  var publication = blankCompositionPublication(compositionInventory().count)
  var failure: EarlyBootCompositionFailure?
  publication.withUnsafeMutableBufferPointer { output in
    rawStatesController(compositionInventory(), states: overlappingStates) { controller in
      if case .failure(let exact) = composition.publishProcessorPopulation(
        controller: controller, into: output)
      { failure = exact }
    }
  }
  #expect(
    failure == .startupStateOverlapsProcessorInventory
      && composition.publishedProcessorCount == nil)
}

@Test func memoryInventoryScratchCannotOverwriteTheEventLog() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(admitCompositionMeasuredBoot(fixture, into: &composition) == nil)

  var failure: EarlyBootCompositionFailure?
  fixture.log.withUnsafeBytes { log in
    guard let logBase = log.baseAddress else { return }
    let overlapping = UnsafeMutableBufferPointer<PhysicalRegion>(
      start: UnsafeMutableRawPointer(mutating: logBase).assumingMemoryBound(to: PhysicalRegion.self),
      count: fixture.inventoryScratch.regions.count)
    fixture.map.withUnsafeBytes { map in
      if case .failure(let exact) = composition.establishMemoryInventory(
        map: map, at: fixture.mapAddress, scratch: overlapping)
      { failure = exact }
    }
  }
  #expect(
    failure == .memoryInventoryScratchOverlapsEventLog
      && composition.usableMemoryBytes == nil && composition.measuredBootEvidence != nil)
}

@Test func memoryInventoryScratchCannotOverwriteTheBootSet() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(admitCompositionMeasuredBoot(fixture, into: &composition) == nil)

  var failure: EarlyBootCompositionFailure?
  fixture.bootSet.withUnsafeBytes { bootSet in
    guard let bootSetBase = bootSet.baseAddress else { return }
    let overlapping = UnsafeMutableBufferPointer<PhysicalRegion>(
      start: UnsafeMutableRawPointer(mutating: bootSetBase).assumingMemoryBound(to: PhysicalRegion.self),
      count: fixture.inventoryScratch.regions.count)
    fixture.map.withUnsafeBytes { map in
      if case .failure(let exact) = composition.establishMemoryInventory(
        map: map, at: fixture.mapAddress, scratch: overlapping)
      { failure = exact }
    }
  }
  #expect(
    failure == .memoryInventoryScratchOverlapsBootSet
      && composition.usableMemoryBytes == nil && composition.measuredBootEvidence != nil)
}

@Test func acpiInventoryScratchCannotOverwriteTheEventLog() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(admitCompositionMeasuredBoot(fixture, into: &composition) == nil)

  var failure: EarlyBootCompositionFailure?
  fixture.log.withUnsafeBytes { log in
    guard let logBase = log.baseAddress else { return }
    let overlapping = UnsafeMutableBufferPointer<FirmwareProcessor>(
      start: UnsafeMutableRawPointer(mutating: logBase).assumingMemoryBound(to: FirmwareProcessor.self),
      count: 4)
    fixture.map.withUnsafeBytes { map in
      if case .failure(let exact) = composition.admitACPIProcessorInventory(
        compositionACPIMemory(), family: .x64, into: overlapping,
        map: map, at: fixture.mapAddress)
      { failure = exact }
    }
  }
  #expect(
    failure == .processorInventoryScratchOverlapsEventLog
      && composition.admittedACPIProcessorCount == nil
      && composition.measuredBootEvidence != nil)
}

@Test func deviceTreeInventoryScratchCannotOverwriteTheBootSet() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(admitCompositionMeasuredBoot(fixture, into: &composition) == nil)

  var failure: EarlyBootCompositionFailure?
  fixture.bootSet.withUnsafeBytes { bootSet in
    guard let bootSetBase = bootSet.baseAddress else { return }
    let overlapping = UnsafeMutableBufferPointer<FirmwareProcessor>(
      start: UnsafeMutableRawPointer(mutating: bootSetBase).assumingMemoryBound(to: FirmwareProcessor.self),
      count: 4)
    fixture.map.withUnsafeBytes { map in
      if case .failure(let exact) = composition.admitDeviceTreeProcessorInventory(
        compositionDeviceTreeMemory(), family: .arm64, into: overlapping,
        map: map, at: fixture.mapAddress)
      { failure = exact }
    }
  }
  #expect(
    failure == .processorInventoryScratchOverlapsBootSet
      && composition.admittedDeviceTreeProcessorCount == nil
      && composition.measuredBootEvidence != nil)
}

@Test func publicationScratchCannotOverwriteTheEventLog() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch) == nil)
  try #require(admitCompositionMeasuredBoot(fixture, into: &composition) == nil)

  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var failure: EarlyBootCompositionFailure?
  fixture.log.withUnsafeBytes { log in
    guard let logBase = log.baseAddress else { return }
    let overlappingPublication = UnsafeMutableBufferPointer<PublishedCPU>(
      start: UnsafeMutableRawPointer(mutating: logBase).assumingMemoryBound(to: PublishedCPU.self),
      count: 2)
    enteredControllerUsingRawPublication(
      compositionInventory(), states: &states, publication: overlappingPublication)
    { controller in
      if case .failure(let exact) = composition.publishProcessorPopulation(
        controller: controller, into: overlappingPublication)
      { failure = exact }
    }
  }
  #expect(
    failure == .processorPublicationScratchOverlapsEventLog
      && composition.publishedProcessorCount == nil
      && composition.measuredBootEvidence != nil)
}

@Test func publicationScratchCannotOverwriteTheBootSet() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch) == nil)
  try #require(admitCompositionMeasuredBoot(fixture, into: &composition) == nil)

  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var failure: EarlyBootCompositionFailure?
  fixture.bootSet.withUnsafeBytes { bootSet in
    guard let bootSetBase = bootSet.baseAddress else { return }
    let overlappingPublication = UnsafeMutableBufferPointer<PublishedCPU>(
      start: UnsafeMutableRawPointer(mutating: bootSetBase).assumingMemoryBound(to: PublishedCPU.self),
      count: 2)
    enteredControllerUsingRawPublication(
      compositionInventory(), states: &states, publication: overlappingPublication)
    { controller in
      if case .failure(let exact) = composition.publishProcessorPopulation(
        controller: controller, into: overlappingPublication)
      { failure = exact }
    }
  }
  #expect(
    failure == .processorPublicationScratchOverlapsBootSet
      && composition.publishedProcessorCount == nil
      && composition.measuredBootEvidence != nil)
}

@Test func startupStateCannotOverwriteTheEventLog() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch) == nil)
  try #require(admitCompositionMeasuredBoot(fixture, into: &composition) == nil)

  var publication = blankCompositionPublication(compositionInventory().count)
  var failure: EarlyBootCompositionFailure?
  fixture.log.withUnsafeBytes { log in
    guard let logBase = log.baseAddress else { return }
    let overlappingStates = UnsafeMutableBufferPointer<UInt8>(
      start: UnsafeMutableRawPointer(mutating: logBase).assumingMemoryBound(to: UInt8.self),
      count: compositionInventory().count)
    publication.withUnsafeMutableBufferPointer { output in
      rawStatesController(compositionInventory(), states: overlappingStates) { controller in
        if case .failure(let exact) = composition.publishProcessorPopulation(
          controller: controller, into: output)
        { failure = exact }
      }
    }
  }
  #expect(
    failure == .startupStateOverlapsEventLog
      && composition.publishedProcessorCount == nil
      && composition.measuredBootEvidence != nil)
}

@Test func startupStateCannotOverwriteTheBootSet() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch) == nil)
  try #require(admitCompositionMeasuredBoot(fixture, into: &composition) == nil)

  var publication = blankCompositionPublication(compositionInventory().count)
  var failure: EarlyBootCompositionFailure?
  fixture.bootSet.withUnsafeBytes { bootSet in
    guard let bootSetBase = bootSet.baseAddress else { return }
    let overlappingStates = UnsafeMutableBufferPointer<UInt8>(
      start: UnsafeMutableRawPointer(mutating: bootSetBase).assumingMemoryBound(to: UInt8.self),
      count: compositionInventory().count)
    publication.withUnsafeMutableBufferPointer { output in
      rawStatesController(compositionInventory(), states: overlappingStates) { controller in
        if case .failure(let exact) = composition.publishProcessorPopulation(
          controller: controller, into: output)
        { failure = exact }
      }
    }
  }
  #expect(
    failure == .startupStateOverlapsBootSet
      && composition.publishedProcessorCount == nil
      && composition.measuredBootEvidence != nil)
}

/// Admit the ACPI inventory without the realistic-flow trampoline
/// admission the shared helper performs, for tests of the trampoline
/// evidence itself.
private func admitCompositionACPIInventoryOnly(
  fixture: CompositionFixture,
  into composition: inout EarlyBootComposition,
  scratch: CompositionACPIInventoryScratch
) -> EarlyBootCompositionFailure? {
  var failure: EarlyBootCompositionFailure?
  var count = 0
  fixture.map.withUnsafeBytes { map in
    switch composition.admitACPIProcessorInventory(
      compositionACPIMemory(), family: .x64, into: scratch.storage,
      map: map, at: fixture.mapAddress)
    {
    case .failure(let exact): failure = exact
    case .success(let admitted): count = admitted
    }
  }
  if failure == nil && count > 0 {
    let processors = UnsafeBufferPointer(rebasing: scratch.storage[..<count])
    if !admitCompositionX64SecondaryHold(into: &composition, processors: processors) {
      failure = .secondaryProcessorHoldInventoryMismatch
    }
  }
  return failure
}

@Test func trampolineAdmissionCarriesTheProvenPage() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  #expect(composition.x64TrampolinePage == nil)
  var admitted = false
  if case .success = composition.admitX64TrampolinePage(physical: compositionTrampolinePage) {
    admitted = true
  }
  #expect(admitted && composition.x64TrampolinePage == compositionTrampolinePage)
}

@Test func trampolineAdmissionBeforeTheHandoffIsNamedExactly() {
  var composition = EarlyBootComposition()
  var failure: EarlyBootCompositionFailure?
  if case .failure(let exact) = composition.admitX64TrampolinePage(
    physical: compositionTrampolinePage)
  { failure = exact }
  #expect(failure == .ordering(.handoffNotAdmitted))
}

@Test func trampolineAdmissionBeforeTheInventoryIsNamedExactly() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  var failure: EarlyBootCompositionFailure?
  if case .failure(let exact) = composition.admitX64TrampolinePage(
    physical: compositionTrampolinePage)
  { failure = exact }
  #expect(failure == .ordering(.memoryInventoryNotEstablished))
}

@Test func trampolineAdmissionIsOneShot() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  guard case .success = composition.admitX64TrampolinePage(physical: compositionTrampolinePage)
  else { Issue.record("trampoline admission refused on the realistic machine"); return }
  var failure: EarlyBootCompositionFailure?
  if case .failure(let exact) = composition.admitX64TrampolinePage(physical: 0x9000) {
    failure = exact
  }
  #expect(failure == .x64TrampolineAlreadyAdmitted && composition.x64TrampolinePage == compositionTrampolinePage)
}

@Test func malformedTrampolinePagesAreNamedExactly() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  for page in [UInt64(0), 0x8100, 0x100000, 0xfffff000] {
    var composition = EarlyBootComposition()
    try #require(admitComposition(fixture, into: &composition) == nil)
    try #require(establishCompositionInventory(fixture, into: &composition) == nil)
    var failure: EarlyBootCompositionFailure?
    if case .failure(let exact) = composition.admitX64TrampolinePage(physical: page) {
      failure = exact
    }
    #expect(failure == .malformedX64Trampoline(address: page) && composition.x64TrampolinePage == nil)
  }
}

@Test func trampolineOutsideUsableMemoryIsNamedExactly() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  // 0x40000 is fixture kind-1 memory backing the kernel image, 0x50000
  // is fixture kind-1 memory backing the firmware tables and 0x61000 is
  // a hole below 1 MiB no region covers. Each is memory the boot
  // allocator never owned. A page at or above 1 MiB never reaches this
  // evidence because the architectural shape proof refuses it first.
  for page in [UInt64(0x40000), 0x50000, 0x61000] {
    var composition = EarlyBootComposition()
    try #require(admitComposition(fixture, into: &composition) == nil)
    try #require(establishCompositionInventory(fixture, into: &composition) == nil)
    var failure: EarlyBootCompositionFailure?
    if case .failure(let exact) = composition.admitX64TrampolinePage(physical: page) {
      failure = exact
    }
    if failure != .x64TrampolineOutsideUsableMemory(address: page) {
      Issue.record("page \(String(page, radix: 16)): \(String(describing: failure))")
    }
    #expect(
      failure == .x64TrampolineOutsideUsableMemory(address: page)
        && composition.x64TrampolinePage == nil)
  }
}

@Test func trampolinePartiallyInsideARegionIsNamedExactly() throws {
  // A page-aligned trampoline can straddle a usable region whose end is
  // not page-aligned: 0x8000 is inside the region base but its end crosses
  // the region end at 0x8800, and no single region backs the whole page.
  let fixture = compositionFixture(usableRegions: [
    PhysicalRegion(base: 0x7000, length: 0x1800, kind: 0, attributes: 0),
    PhysicalRegion(base: 0x100000, length: 0x800000, kind: 0, attributes: 0),
  ])
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  var failure: EarlyBootCompositionFailure?
  if case .failure(let exact) = composition.admitX64TrampolinePage(physical: 0x8000) {
    failure = exact
  }
  #expect(
    failure == .x64TrampolineOutsideUsableMemory(address: 0x8000)
      && composition.x64TrampolinePage == nil)
}

@Test func x64PublicationWithoutTheTrampolineIsNamedExactly() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(
    admitCompositionACPIInventoryOnly(fixture: fixture, into: &composition, scratch: acpiScratch)
      == nil)

  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var publication = blankCompositionPublication(compositionInventory().count)
  var failure: EarlyBootCompositionFailure?
  enteredController(&composition, compositionInventory(), states: &states, publication: &publication) {
    composition, controller, output in
    if case .failure(let exact) = composition.publishProcessorPopulation(
      controller: controller, into: output)
    { failure = exact }
  }
  #expect(failure == .x64TrampolineNotAdmitted && composition.publishedProcessorCount == nil)
}

@Test func x64DriveWithoutTheTrampolineNeverReachesTheMachine() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(
    admitCompositionACPIInventoryOnly(fixture: fixture, into: &composition, scratch: acpiScratch)
      == nil)

  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var failure: SecondaryStartupCompositionFailure<CompositionDriveIssue>?
  var doorbells = 0
  startupController(compositionInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .x64, transport: .x64InitSipiSipi,
          processors: processors, states: state, bootHardwareID: 11))
    }) { controller in
    if case .failure(let exact) = compositionDrive(
      &composition, controller: &controller, issued: { _ in doorbells += 1 })
    { failure = exact }
  }
  #expect(
    failure == .composition(.x64TrampolineNotAdmitted)
      && doorbells == 0 && composition.secondaryStartupReport == nil)

  // The refusal is pre-machine and consumes nothing: admitting the page
  // afterwards still reaches the one drive attempt.
  guard case .success = composition.admitX64TrampolinePage(physical: compositionTrampolinePage)
  else { Issue.record("trampoline admission refused after the pre-machine refusal"); return }
  var report: SecondaryCPUStartupDriveReport?
  startupController(compositionInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .x64, transport: .x64InitSipiSipi,
          processors: processors, states: state, bootHardwareID: 11))
    }) { controller in
    if case .success(let completed) = compositionDrive(&composition, controller: &controller) {
      report = completed
    }
  }
  #expect(report?.enteredSecondaryCount == 1)
}

@Test func initSipiDriveUsesTheAdmittedTrampolinePage() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  var composition = try establishedComposition(fixture, scratch: scratch)
  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var sends: [UInt64] = []
  var waits: [UInt64] = []
  var clock: UInt64 = 0
  var report: SecondaryCPUStartupDriveReport?
  startupController(compositionInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .x64, transport: .x64InitSipiSipi,
          processors: processors, states: state, bootHardwareID: 11))
    }) { controller in
    if case .success(let completed) = composition.driveX64InitSipiSipiStartup(
      controller: &controller,
      send: { sends.append($0) },
      wait: { waits.append($0) },
      securityEvidence: { _ in CPUStartupSecurityFeatureSet.required(for: .x64) },
      kernelEntryEvidence: { _ in true },
      now: { defer { clock &+= 1 }; return clock })
    { report = completed }
  }

  let startupVector = compositionTrampolinePage >> 12
  #expect(report?.enteredSecondaryCount == 1 && composition.secondaryStartupReport == report)
  #expect(sends.count == 3 && waits == [
    X64InitSipiSipiTransaction.initWaitNanoseconds,
    X64InitSipiSipiTransaction.startupWaitNanoseconds,
  ])
  #expect(sends.count == 3 && sends[1] & 0xff == startupVector && sends[2] == sends[1])
}

@Test func initSipiDriveRefusesTheMailboxTransportBeforeAnyDoorbell() throws {
  let fixture = wakeupCompositionFixture()
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let memory = compositionWakeupMemory()
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(
    admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch, memory: memory) == nil)
  try #require(
    admitCompositionWakeupMailbox(into: &composition, fixture: fixture, memory: memory) == nil)

  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var sends = 0
  var failure: SecondaryStartupCompositionFailure<X64InitSipiSipiStartFailure>?
  startupController(
    compositionInventory(), states: &states, transport: .x64AcpiWakeupMailbox,
    admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .x64, transport: .x64AcpiWakeupMailbox,
          processors: processors, states: state, bootHardwareID: 11))
    }
  ) { controller in
    if case .failure(let exact) = composition.driveX64InitSipiSipiStartup(
      controller: &controller,
      send: { _ in sends += 1 },
      wait: { _ in },
      securityEvidence: { _ in nil },
      kernelEntryEvidence: { _ in false },
      now: { 0 })
    { failure = exact }
  }
  #expect(
    failure == .composition(
      .startupTransportMismatch(
        required: .x64InitSipiSipi, presented: .x64AcpiWakeupMailbox))
      && sends == 0 && composition.secondaryStartupReport == nil)
}

@Test func wakeupMailboxDriveUsesTheAdmittedBindingAndTrampoline() throws {
  let fixture = wakeupCompositionFixture()
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let memory = compositionWakeupMemory()
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(
    admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch, memory: memory) == nil)
  try #require(
    admitCompositionWakeupMailbox(into: &composition, fixture: fixture, memory: memory) == nil)

  let mailbox = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { mailbox.deallocate() }
  mailbox.initializeMemory(as: UInt8.self, repeating: 0)
  let entry = compositionTrampolinePage + 0x300
  var clock: UInt64 = 0
  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var report: SecondaryCPUStartupDriveReport?
  startupController(
    compositionInventory(), states: &states, transport: .x64AcpiWakeupMailbox,
    admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .x64, transport: .x64AcpiWakeupMailbox,
          processors: processors, states: state, bootHardwareID: 11))
    }
  ) { controller in
    if case .success(let completed) = composition.driveX64WakeupMailboxStartup(
      controller: &controller,
      into: mailbox,
      mappedMailboxPhysical: compositionMailboxPage,
      entryPhysical: entry,
      securityEvidence: { _ in CPUStartupSecurityFeatureSet.required(for: .x64) },
      kernelEntryEvidence: { _ in true },
      now: {
        clock &+= 1
        mailbox.storeBytes(of: UInt16(0), toByteOffset: 0, as: UInt16.self)
        return clock
      })
    { report = completed }
  }

  #expect(report?.enteredSecondaryCount == 1 && composition.secondaryStartupReport == report)
  #expect(mailbox.loadUnaligned(fromByteOffset: 4, as: UInt32.self) == 22)
  #expect(mailbox.loadUnaligned(fromByteOffset: 8, as: UInt64.self) == entry)
  #expect(mailbox.loadUnaligned(fromByteOffset: 0, as: UInt16.self) == 0)
}

@Test func wakeupMailboxDriveRefusesTheSipiTransportBeforeTouchingTheMailbox() throws {
  let fixture = wakeupCompositionFixture()
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let memory = compositionWakeupMemory()
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(
    admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch, memory: memory) == nil)
  try #require(
    admitCompositionWakeupMailbox(into: &composition, fixture: fixture, memory: memory) == nil)

  let mailbox = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { mailbox.deallocate() }
  mailbox.initializeMemory(as: UInt8.self, repeating: 0)
  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var failure: SecondaryStartupCompositionFailure<X64WakeupMailboxStartFailure>?
  startupController(compositionInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .x64, transport: .x64InitSipiSipi,
          processors: processors, states: state, bootHardwareID: 11))
    }) { controller in
    if case .failure(let exact) = composition.driveX64WakeupMailboxStartup(
      controller: &controller,
      into: mailbox,
      mappedMailboxPhysical: compositionMailboxPage,
      entryPhysical: compositionTrampolinePage,
      securityEvidence: { _ in nil },
      kernelEntryEvidence: { _ in false },
      now: { 0 })
    { failure = exact }
  }
  #expect(
    failure == .composition(
      .startupTransportMismatch(
        required: .x64AcpiWakeupMailbox, presented: .x64InitSipiSipi))
      && composition.secondaryStartupReport == nil)
  #expect(mailbox.loadUnaligned(fromByteOffset: 0, as: UInt64.self) == 0)
}


private func armStartupController(
  _ inventory: [FirmwareProcessor], states: inout [UInt8],
  admission: ((UnsafeBufferPointer<FirmwareProcessor>, UnsafeMutableBufferPointer<UInt8>)
    -> CPUStartupController?)? = nil,
  body: (inout CPUStartupController) -> Void
) {
  inventory.withUnsafeBufferPointer { processors in
    states.withUnsafeMutableBufferPointer { state in
      var admitted = admission?(processors, state)
      if admitted == nil {
        admitted = CPUStartupController(
          family: .arm64, transport: .psciCPUOn, processors: processors, states: state,
          bootHardwareID: 0)
      }
      guard var controller = admitted else { return }
      body(&controller)
    }
  }
}

private func rvStartupController(
  _ inventory: [FirmwareProcessor], states: inout [UInt8],
  admission: ((UnsafeBufferPointer<FirmwareProcessor>, UnsafeMutableBufferPointer<UInt8>)
    -> CPUStartupController?)? = nil,
  body: (inout CPUStartupController) -> Void
) {
  inventory.withUnsafeBufferPointer { processors in
    states.withUnsafeMutableBufferPointer { state in
      var admitted = admission?(processors, state)
      if admitted == nil {
        admitted = CPUStartupController(
          family: .rv64, transport: .sbiHartStart, processors: processors, states: state,
          bootHardwareID: 0)
      }
      guard var controller = admitted else { return }
      body(&controller)
    }
  }
}

private func admitCompositionDeviceTreeInventoryFamily(
  _ family: ProcessorFamily,
  fixture: CompositionFixture,
  into composition: inout EarlyBootComposition,
  scratch: CompositionDeviceTreeInventoryScratch
) -> EarlyBootCompositionFailure? {
  var failure: EarlyBootCompositionFailure?
  var count = 0
  fixture.map.withUnsafeBytes { map in
    switch composition.admitDeviceTreeProcessorInventory(
      compositionDeviceTreeMemory(), family: family, into: scratch.storage,
      map: map, at: fixture.mapAddress)
    {
    case .failure(let exact): failure = exact
    case .success(let admitted): count = admitted
    }
  }
  if failure == nil && count > 0 {
    let processors = UnsafeBufferPointer(rebasing: scratch.storage[..<count])
    let admittedHold: Bool
    switch family {
    case .arm64:
      admittedHold = admitCompositionAArch64SecondaryHold(into: &composition, processors: processors)
    case .rv64:
      admittedHold = admitCompositionRV64SecondaryHold(into: &composition, processors: processors)
    case .x64:
      admittedHold = false
    }
    if !admittedHold { failure = .secondaryProcessorHoldInventoryMismatch }
  }
  if failure == nil {
    failure = admitCompositionKernelImage(fixture, into: &composition)
  }
  return failure
}

@Test func psciDriveStartsSecondariesThroughExactlyOneMonitorCallEach() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let scratch = CompositionDeviceTreeInventoryScratch()
  try #require(
    admitCompositionDeviceTreeInventoryFamily(
      .arm64, fixture: fixture, into: &composition, scratch: scratch) == nil)
  try #require(admitCompositionPSCI(fixture: fixture, into: &composition) == nil)

  var states = [UInt8](repeating: 0, count: compositionDeviceTreeInventory().count)
  var calls: [[UInt64]] = []
  var clock: UInt64 = 0
  var report: SecondaryCPUStartupDriveReport?
  armStartupController(compositionDeviceTreeInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .arm64, transport: .psciCPUOn,
          processors: processors, states: state, bootHardwareID: 0))
    }) { controller in
    if case .success(let completed) = composition.driveAArch64PSCIStartup(
      controller: &controller,
      entryPoint: 0x40800,
      contextID: 0x2a,
      invoke: { x0, x1, x2, x3 in
        calls.append([x0, x1, x2, x3])
        return 0
      },
      securityEvidence: { _ in CPUStartupSecurityFeatureSet.required(for: .arm64) },
      kernelEntryEvidence: { _ in true },
      now: { defer { clock &+= 1 }; return clock })
    { report = completed }
  }

  // The one secondary carries hardware identity 1 in immutable inventory
  // order; the boot processor 0 is never doorbelled.
  #expect(report?.enteredSecondaryCount == 1 && composition.secondaryStartupReport == report)
  #expect(calls == [[AArch64PSCIStartTransaction.cpuOnSMC64FunctionID, 1, 0x40800, 0x2a]])
}

@Test func psciDriveRefusesAnX64ControllerBeforeAnyMonitorCall() throws {
  // The x64 machine's controller validates against its own machine
  // completely; reaching for the aarch64 drive surface is still exact
  // pre-machine evidence rather than a doorbell through the wrong
  // architecture's mechanism.
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(
    admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch)
      == nil)

  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var calls = 0
  var failure: SecondaryStartupCompositionFailure<AArch64PSCIStartFailure>?
  startupController(compositionInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .x64, transport: .x64InitSipiSipi,
          processors: processors, states: state, bootHardwareID: 11))
    }) { controller in
    if case .failure(let exact) = composition.driveAArch64PSCIStartup(
      controller: &controller,
      entryPoint: 0x40800,
      contextID: 0,
      invoke: { _, _, _, _ in calls += 1; return 0 },
      securityEvidence: { _ in nil },
      kernelEntryEvidence: { _ in false },
      now: { 0 })
    { failure = exact }
  }
  #expect(
    failure == .composition(
      .startupTransportMismatch(required: .psciCPUOn, presented: .x64InitSipiSipi))
      && calls == 0 && composition.secondaryStartupReport == nil)
}

@Test func psciDriveWithoutTheMechanismNeverReachesTheMachine() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let scratch = CompositionDeviceTreeInventoryScratch()
  try #require(
    admitCompositionDeviceTreeInventoryFamily(
      .arm64, fixture: fixture, into: &composition, scratch: scratch) == nil)

  var states = [UInt8](repeating: 0, count: compositionDeviceTreeInventory().count)
  var calls = 0
  var failure: SecondaryStartupCompositionFailure<AArch64PSCIStartFailure>?
  armStartupController(compositionDeviceTreeInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .arm64, transport: .psciCPUOn,
          processors: processors, states: state, bootHardwareID: 0))
    }) { controller in
    if case .failure(let exact) = composition.driveAArch64PSCIStartup(
      controller: &controller,
      entryPoint: 0x40800,
      contextID: 0,
      invoke: { _, _, _, _ in calls += 1; return 0 },
      securityEvidence: { _ in nil },
      kernelEntryEvidence: { _ in false },
      now: { 0 })
    { failure = exact }
  }
  #expect(
    failure == .composition(.psciNotAdmitted)
      && calls == 0 && composition.secondaryStartupReport == nil)

  // The refusal is pre-machine and consumes nothing: admitting the
  // mechanism afterwards still reaches the one drive attempt.
  try #require(admitCompositionPSCI(fixture: fixture, into: &composition) == nil)
  var clock: UInt64 = 0
  var report: SecondaryCPUStartupDriveReport?
  armStartupController(compositionDeviceTreeInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .arm64, transport: .psciCPUOn,
          processors: processors, states: state, bootHardwareID: 0))
    }) { controller in
    if case .success(let completed) = composition.driveAArch64PSCIStartup(
      controller: &controller,
      entryPoint: 0x40800,
      contextID: 0,
      invoke: { _, _, _, _ in 0 },
      securityEvidence: { _ in CPUStartupSecurityFeatureSet.required(for: .arm64) },
      kernelEntryEvidence: { _ in true },
      now: { defer { clock &+= 1 }; return clock })
    { report = completed }
  }
  #expect(report?.enteredSecondaryCount == 1)
}

@Test func sbiHartDriveStartsHartsThroughExactlyOneECALLEach() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let scratch = CompositionDeviceTreeInventoryScratch()
  try #require(
    admitCompositionDeviceTreeInventoryFamily(
      .rv64, fixture: fixture, into: &composition, scratch: scratch) == nil)
  guard case .success = composition.admitRV64SBIHSM(invoke: { _, _, _ in
    (error: 0, value: 1)
  }) else {
    Issue.record("HSM probe admission refused on a present machine")
    return
  }

  var states = [UInt8](repeating: 0, count: compositionDeviceTreeInventory().count)
  var calls: [[UInt64]] = []
  var clock: UInt64 = 0
  var report: SecondaryCPUStartupDriveReport?
  rvStartupController(compositionDeviceTreeInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .rv64, transport: .sbiHartStart,
          processors: processors, states: state, bootHardwareID: 0))
    }) { controller in
    if case .success(let completed) = composition.driveRV64SBIHartStartup(
      controller: &controller,
      entryPoint: 0x40800,
      contextID: 0x2a,
      invoke: { a0, a1, a2, a6, a7 in
        calls.append([a0, a1, a2, a6, a7])
        return 0
      },
      securityEvidence: { _ in CPUStartupSecurityFeatureSet.required(for: .rv64) },
      kernelEntryEvidence: { _ in true },
      now: { defer { clock &+= 1 }; return clock })
    { report = completed }
  }

  // The one secondary carries hart identity 1 in immutable inventory
  // order; the boot hart 0 is never doorbelled.
  #expect(report?.enteredSecondaryCount == 1 && composition.secondaryStartupReport == report)
  #expect(
    calls == [[
      1, 0x40800, 0x2a,
      RV64SBIHartStartTransaction.hartStartFunctionID,
      RV64SBIHartStartTransaction.hsmExtensionID,
    ]])
}

@Test func sbiHartDriveRefusesAnX64ControllerBeforeAnyECALL() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let acpiScratch = CompositionACPIInventoryScratch()
  try #require(
    admitCompositionACPIInventory(fixture: fixture, into: &composition, scratch: acpiScratch)
      == nil)

  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  var calls = 0
  var failure: SecondaryStartupCompositionFailure<RV64SBIHartStartFailure>?
  startupController(compositionInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .x64, transport: .x64InitSipiSipi,
          processors: processors, states: state, bootHardwareID: 11))
    }) { controller in
    if case .failure(let exact) = composition.driveRV64SBIHartStartup(
      controller: &controller,
      entryPoint: 0x40800,
      contextID: 0,
      invoke: { _, _, _, _, _ in calls += 1; return 0 },
      securityEvidence: { _ in nil },
      kernelEntryEvidence: { _ in false },
      now: { 0 })
    { failure = exact }
  }
  #expect(
    failure == .composition(
      .startupTransportMismatch(required: .sbiHartStart, presented: .x64InitSipiSipi))
      && calls == 0 && composition.secondaryStartupReport == nil)
}

@Test func sbiHartDriveWithoutTheProbeNeverReachesTheMachine() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let scratch = CompositionDeviceTreeInventoryScratch()
  try #require(
    admitCompositionDeviceTreeInventoryFamily(
      .rv64, fixture: fixture, into: &composition, scratch: scratch) == nil)

  var states = [UInt8](repeating: 0, count: compositionDeviceTreeInventory().count)
  var calls = 0
  var failure: SecondaryStartupCompositionFailure<RV64SBIHartStartFailure>?
  rvStartupController(compositionDeviceTreeInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .rv64, transport: .sbiHartStart,
          processors: processors, states: state, bootHardwareID: 0))
    }) { controller in
    if case .failure(let exact) = composition.driveRV64SBIHartStartup(
      controller: &controller,
      entryPoint: 0x40800,
      contextID: 0,
      invoke: { _, _, _, _, _ in calls += 1; return 0 },
      securityEvidence: { _ in nil },
      kernelEntryEvidence: { _ in false },
      now: { 0 })
    { failure = exact }
  }
  #expect(
    failure == .composition(.sbiHSMNotAdmitted)
      && calls == 0 && composition.secondaryStartupReport == nil)

  // The refusal is pre-machine and consumes nothing: probing the
  // mechanism present afterwards still reaches the one drive attempt.
  guard case .success = composition.admitRV64SBIHSM(invoke: { _, _, _ in
    (error: 0, value: 1)
  }) else {
    Issue.record("HSM probe admission refused after the pre-machine refusal")
    return
  }
  var clock: UInt64 = 0
  var report: SecondaryCPUStartupDriveReport?
  rvStartupController(compositionDeviceTreeInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .rv64, transport: .sbiHartStart,
          processors: processors, states: state, bootHardwareID: 0))
    }) { controller in
    if case .success(let completed) = composition.driveRV64SBIHartStartup(
      controller: &controller,
      entryPoint: 0x40800,
      contextID: 0,
      invoke: { _, _, _, _, _ in 0 },
      securityEvidence: { _ in CPUStartupSecurityFeatureSet.required(for: .rv64) },
      kernelEntryEvidence: { _ in true },
      now: { defer { clock &+= 1 }; return clock })
    { report = completed }
  }
  #expect(report?.enteredSecondaryCount == 1)
}

@Test func psciDriveRefusesAnEntryInsideUsableMemoryBeforeAnyMonitorCall() throws {
  // Kernel memory is never allocator-usable: 0x58000 is inside the low
  // usable region, so it cannot be the kernel entry CPU_ON releases the
  // processor at, however instruction-aligned it is.
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let scratch = CompositionDeviceTreeInventoryScratch()
  try #require(
    admitCompositionDeviceTreeInventoryFamily(
      .arm64, fixture: fixture, into: &composition, scratch: scratch) == nil)
  try #require(admitCompositionPSCI(fixture: fixture, into: &composition) == nil)

  var states = [UInt8](repeating: 0, count: compositionDeviceTreeInventory().count)
  var calls = 0
  var failure: SecondaryStartupCompositionFailure<AArch64PSCIStartFailure>?
  armStartupController(compositionDeviceTreeInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .arm64, transport: .psciCPUOn,
          processors: processors, states: state, bootHardwareID: 0))
    }) { controller in
    if case .failure(let exact) = composition.driveAArch64PSCIStartup(
      controller: &controller,
      entryPoint: 0x58000,
      contextID: 0,
      invoke: { _, _, _, _ in calls += 1; return 0 },
      securityEvidence: { _ in nil },
      kernelEntryEvidence: { _ in false },
      now: { 0 })
    { failure = exact }
  }
  #expect(
    failure == .composition(.startupEntryInUsableMemory(entryPoint: 0x58000, regionIndex: 0))
      && calls == 0 && composition.secondaryStartupReport == nil)

  // The refusal is pre-machine and consumes nothing: the corrected
  // non-usable kernel entry still reaches the one drive attempt.
  var clock: UInt64 = 0
  var report: SecondaryCPUStartupDriveReport?
  armStartupController(compositionDeviceTreeInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .arm64, transport: .psciCPUOn,
          processors: processors, states: state, bootHardwareID: 0))
    }) { controller in
    if case .success(let completed) = composition.driveAArch64PSCIStartup(
      controller: &controller,
      entryPoint: 0x40800,
      contextID: 0,
      invoke: { _, _, _, _ in 0 },
      securityEvidence: { _ in CPUStartupSecurityFeatureSet.required(for: .arm64) },
      kernelEntryEvidence: { _ in true },
      now: { defer { clock &+= 1 }; return clock })
    { report = completed }
  }
  #expect(report?.enteredSecondaryCount == 1)
}

@Test func psciDriveNamesAnEntryOutsideTheKernelExtentAtTheEndOfUsableMemory() throws {
  // 0x60000 is the exact end of the low usable region: the negative proof
  // no longer suffices there because it is not kernel-image memory either.
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let scratch = CompositionDeviceTreeInventoryScratch()
  try #require(
    admitCompositionDeviceTreeInventoryFamily(
      .arm64, fixture: fixture, into: &composition, scratch: scratch) == nil)
  try #require(admitCompositionPSCI(fixture: fixture, into: &composition) == nil)

  var states = [UInt8](repeating: 0, count: compositionDeviceTreeInventory().count)
  var calls = 0
  var failure: SecondaryStartupCompositionFailure<AArch64PSCIStartFailure>?
  armStartupController(compositionDeviceTreeInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .arm64, transport: .psciCPUOn,
          processors: processors, states: state, bootHardwareID: 0))
    }) { controller in
    if case .failure(let exact) = composition.driveAArch64PSCIStartup(
      controller: &controller,
      entryPoint: 0x60000,
      contextID: 0,
      invoke: { _, _, _, _ in calls += 1; return 0 },
      securityEvidence: { _ in CPUStartupSecurityFeatureSet.required(for: .arm64) },
      kernelEntryEvidence: { _ in true },
      now: { 0 })
    { failure = exact }
  }
  #expect(
    failure == .composition(.startupEntryOutsideKernelImage(entryPoint: 0x60000))
      && calls == 0 && composition.secondaryStartupReport == nil)
}

@Test func sbiHartDriveRefusesAnEntryInsideUsableMemoryBeforeAnyECALL() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let scratch = CompositionDeviceTreeInventoryScratch()
  try #require(
    admitCompositionDeviceTreeInventoryFamily(
      .rv64, fixture: fixture, into: &composition, scratch: scratch) == nil)
  guard case .success = composition.admitRV64SBIHSM(invoke: { _, _, _ in
    (error: 0, value: 1)
  }) else {
    Issue.record("HSM probe admission refused on a present machine")
    return
  }

  var states = [UInt8](repeating: 0, count: compositionDeviceTreeInventory().count)
  var calls = 0
  var failure: SecondaryStartupCompositionFailure<RV64SBIHartStartFailure>?
  rvStartupController(compositionDeviceTreeInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .rv64, transport: .sbiHartStart,
          processors: processors, states: state, bootHardwareID: 0))
    }) { controller in
    if case .failure(let exact) = composition.driveRV64SBIHartStartup(
      controller: &controller,
      entryPoint: 0x100000,
      contextID: 0,
      invoke: { _, _, _, _, _ in calls += 1; return 0 },
      securityEvidence: { _ in nil },
      kernelEntryEvidence: { _ in false },
      now: { 0 })
    { failure = exact }
  }
  #expect(
    failure == .composition(.startupEntryInUsableMemory(entryPoint: 0x100000, regionIndex: 1))
      && calls == 0 && composition.secondaryStartupReport == nil)

  // The refusal is pre-machine and consumes nothing: the corrected
  // non-usable kernel entry still reaches the one drive attempt.
  var clock: UInt64 = 0
  var report: SecondaryCPUStartupDriveReport?
  rvStartupController(compositionDeviceTreeInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .rv64, transport: .sbiHartStart,
          processors: processors, states: state, bootHardwareID: 0))
    }) { controller in
    if case .success(let completed) = composition.driveRV64SBIHartStartup(
      controller: &controller,
      entryPoint: 0x40800,
      contextID: 0,
      invoke: { _, _, _, _, _ in 0 },
      securityEvidence: { _ in CPUStartupSecurityFeatureSet.required(for: .rv64) },
      kernelEntryEvidence: { _ in true },
      now: { defer { clock &+= 1 }; return clock })
    { report = completed }
  }
  #expect(report?.enteredSecondaryCount == 1)
}

@Test func kernelImageExtentAdmissionIsExactAndOneShot() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  #expect(
    admitCompositionKernelImage(fixture, into: &composition)
      == .ordering(.handoffNotAdmitted))
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(admitCompositionKernelImage(fixture, into: &composition) == nil)
  #expect(composition.kernelImageExtent == KernelImageExtent(base: 0x40000, length: 0x1000))
  #expect(
    admitCompositionKernelImage(fixture, into: &composition) == .kernelImageExtentAlreadyAdmitted)

  var malformed: EarlyBootCompositionFailure?
  var substituted: EarlyBootCompositionFailure?
  var wrongMap: EarlyBootCompositionFailure?
  var fresh = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &fresh) == nil)
  fixture.map.withUnsafeBytes { map in
    if case .failure(let exact) = fresh.admitKernelImageExtent(
      physicalBase: 0x40000, length: 0x800, map: map, at: fixture.mapAddress)
    { malformed = exact }
    if case .failure(let exact) = fresh.admitKernelImageExtent(
      physicalBase: 0x41000, length: 0x1000, map: map, at: fixture.mapAddress)
    { substituted = exact }
    if case .failure(let exact) = fresh.admitKernelImageExtent(
      physicalBase: 0x40000, length: 0x1000, map: map, at: fixture.mapAddress + 32)
    { wrongMap = exact }
  }
  #expect(malformed == .malformedKernelImageExtent(base: 0x40000, length: 0x800))
  #expect(substituted == .kernelImageExtentBaseMismatch(admitted: 0x40000, presented: 0x41000))
  #expect(
    wrongMap == .memoryMapAddressMismatch(
      admitted: fixture.mapAddress, presented: fixture.mapAddress + 32))
}

@Test func kernelImageAdmissionRefusesAWrappedVirtualExtent() throws {
  var fixture = compositionFixture(usableRegions: twoUsableRegions())
  fixture.info.kernelVirtual = 0xffff_ffff_ffff_f000
  fixture.block = (0..<4096).map { bootInfoByte(fixture.info, offset: UInt64($0)) }
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)

  var failure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { map in
    if case .failure(let exact) = composition.admitKernelImageExtent(
      physicalBase: fixture.info.kernelPhysical, length: 0x1000,
      map: map, at: fixture.mapAddress)
    { failure = exact }
  }
  #expect(
    failure == .malformedKernelVirtualExtent(base: 0xffff_ffff_ffff_f000, length: 0x1000)
      && composition.kernelImageExtent == nil)
}

@Test func kernelImageOwnershipNamesUsableNonReservedAndIncompleteCoverage() throws {
  let cases: [(PhysicalRegion?, KernelImageOwnershipFailure)] = [
    (
      PhysicalRegion(base: 0x41000, length: 0x1000, kind: 0, attributes: 0),
      .kernelImageInUsableMemory
    ),
    (
      PhysicalRegion(base: 0x41000, length: 0x1000, kind: 7, attributes: 0),
      .kernelImageOverlapsNonReservedMemory(kind: 7)
    ),
    (
      nil,
      .uncoveredKernelImageExtent(coveredBytes: 0x1000, requiredBytes: 0x2000)
    ),
  ]
  for (followingRegion, expected) in cases {
    let fixture = compositionFixture(
      usableRegions: twoUsableRegions(), extraRegions: followingRegion.map { [$0] } ?? [])
    var composition = EarlyBootComposition()
    // Structural handoff admission proves only the first 4 KiB because TBIB
    // carries no length. The exact 8 KiB measured extent therefore reaches
    // the ownership binder with these originally admitted maps rather than
    // through impossible post-admission map mutation.
    try #require(admitComposition(fixture, into: &composition) == nil)
    var failure: EarlyBootCompositionFailure?
    fixture.map.withUnsafeBytes { bytes in
      if case .failure(let exact) = composition.admitKernelImageExtent(
        physicalBase: 0x40000, length: 0x2000, map: bytes, at: fixture.mapAddress)
      { failure = exact }
    }
    #expect(failure == .kernelImageOwnership(expected))
    #expect(composition.kernelImageExtent == nil)
  }

  let coveredFixture = compositionFixture(
    usableRegions: twoUsableRegions(),
    extraRegions: [PhysicalRegion(base: 0x41000, length: 0x1000, kind: 1, attributes: 0)])
  var coveredComposition = EarlyBootComposition()
  try #require(admitComposition(coveredFixture, into: &coveredComposition) == nil)
  var admitted = false
  coveredFixture.map.withUnsafeBytes { bytes in
    if case .success = coveredComposition.admitKernelImageExtent(
      physicalBase: 0x40000, length: 0x2000, map: bytes, at: coveredFixture.mapAddress)
    { admitted = true }
  }
  #expect(
    admitted && coveredComposition.kernelImageExtent
      == KernelImageExtent(base: 0x40000, length: 0x2000))
}

@Test func kernelImageCoverageDoesNotSumAcrossAHole() throws {
  let fixture = compositionFixture(
    usableRegions: [PhysicalRegion(base: 0x41800, length: 0x800, kind: 1, attributes: 0)]
      + twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  var failure: EarlyBootCompositionFailure?
  fixture.map.withUnsafeBytes { map in
    if case .failure(let exact) = composition.admitKernelImageExtent(
      physicalBase: 0x40000, length: 0x2000, map: map, at: fixture.mapAddress)
    { failure = exact }
  }
  // The first page and the disjoint fragment cover only 0x1800 bytes: the
  // hole at 0x41000...0x417ff is exact uncovered kernel image memory.
  #expect(
    failure == .kernelImageOwnership(
      .uncoveredKernelImageExtent(coveredBytes: 0x1800, requiredBytes: 0x2000)))
}

@Test func psciDriveRequiresTheKernelExtentAndBoundsTheEntryInsideIt() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let scratch = CompositionDeviceTreeInventoryScratch()
  // Use the inventory API rather than the test helper so the kernel extent
  // artifact remains absent for the first pre-machine refusal.
  var inventoryFailure: EarlyBootCompositionFailure?
  var inventoryCount = 0
  fixture.map.withUnsafeBytes { map in
    switch composition.admitDeviceTreeProcessorInventory(
      compositionDeviceTreeMemory(), family: .arm64, into: scratch.storage,
      map: map, at: fixture.mapAddress)
    {
    case .failure(let exact): inventoryFailure = exact
    case .success(let admitted): inventoryCount = admitted
    }
  }
  try #require(inventoryFailure == nil)
  let admittedProcessors = UnsafeBufferPointer(rebasing: scratch.storage[..<inventoryCount])
  try #require(admitCompositionAArch64SecondaryHold(into: &composition, processors: admittedProcessors))
  try #require(admitCompositionPSCI(fixture: fixture, into: &composition) == nil)

  var states = [UInt8](repeating: 0, count: compositionDeviceTreeInventory().count)
  var calls = 0
  var missing: SecondaryStartupCompositionFailure<AArch64PSCIStartFailure>?
  armStartupController(compositionDeviceTreeInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .arm64, transport: .psciCPUOn,
          processors: processors, states: state, bootHardwareID: 0))
    }) { controller in
    if case .failure(let exact) = composition.driveAArch64PSCIStartup(
      controller: &controller, entryPoint: 0x40800, contextID: 0,
      invoke: { _, _, _, _ in calls += 1; return 0 },
      securityEvidence: { _ in nil }, kernelEntryEvidence: { _ in false }, now: { 0 })
    { missing = exact }
  }
  #expect(missing == .composition(.kernelImageExtentNotAdmitted) && calls == 0)

  try #require(admitCompositionKernelImage(fixture, into: &composition) == nil)
  var outside: SecondaryStartupCompositionFailure<AArch64PSCIStartFailure>?
  armStartupController(compositionDeviceTreeInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .arm64, transport: .psciCPUOn,
          processors: processors, states: state, bootHardwareID: 0))
    }) { controller in
    if case .failure(let exact) = composition.driveAArch64PSCIStartup(
      controller: &controller, entryPoint: 0x41000, contextID: 0,
      invoke: { _, _, _, _ in calls += 1; return 0 },
      securityEvidence: { _ in nil }, kernelEntryEvidence: { _ in false }, now: { 0 })
    { outside = exact }
  }
  #expect(
    outside == .composition(.startupEntryOutsideKernelImage(entryPoint: 0x41000))
      && calls == 0 && composition.secondaryStartupReport == nil)

  // Both refusals are pre-machine and consume nothing: the in-extent entry
  // still reaches the composition's one drive attempt.
  var clock: UInt64 = 0
  var report: SecondaryCPUStartupDriveReport?
  armStartupController(compositionDeviceTreeInventory(), states: &states, admission: { processors, state in
      successfullyAdmittedController(
        composition.admitStartupController(
          family: .arm64, transport: .psciCPUOn,
          processors: processors, states: state, bootHardwareID: 0))
    }) { controller in
    if case .success(let completed) = composition.driveAArch64PSCIStartup(
      controller: &controller, entryPoint: 0x40800, contextID: 0,
      invoke: { _, _, _, _ in 0 },
      securityEvidence: { _ in CPUStartupSecurityFeatureSet.required(for: .arm64) },
      kernelEntryEvidence: { _ in true },
      now: { defer { clock &+= 1 }; return clock })
    { report = completed }
  }
  #expect(report?.enteredSecondaryCount == 1)
}

private func debugConsoleFixture(security: UInt8, framebuffer: Bool, small: Bool = false) -> CompositionFixture {
  var fixture = compositionFixture(usableRegions: [])
  fixture.info.security = security
  if framebuffer {
    fixture.info.framebuffer = 0x80000
    fixture.info.width = small ? 5 : 640
    fixture.info.height = small ? 7 : 480
    fixture.info.stride = small ? 5 : 640
    fixture.info.format = 1
  }
  fixture.block = (0..<4096).map { bootInfoByte(fixture.info, offset: UInt64($0)) }
  return fixture
}

@Test func debugConsoleAdmissionRequiresTheAdmittedHandoff() {
  var composition = EarlyBootComposition()
  if case .failure(let failure) = composition.admitDebugConsole() {
    #expect(failure == .ordering(.handoffNotAdmitted))
  } else {
    Issue.record("debug-console admission preceded the handoff")
  }
  #expect(!composition.debugConsoleAdmissionConsumed)
}

@Test func nonDebugAndDisplaylessBootsHaveOneNegativeConsoleAnswer() throws {
  for fixture in [
    debugConsoleFixture(security: 1, framebuffer: true),
    debugConsoleFixture(security: 3, framebuffer: false),
    debugConsoleFixture(security: 3, framebuffer: true, small: true),
  ] {
    var composition = EarlyBootComposition()
    try #require(admitComposition(fixture, into: &composition) == nil)
    switch composition.admitDebugConsole() {
    case .success(nil): break
    case .success(.some):
      Issue.record("a machine without debug console authority received one")
    case .failure(let failure):
      Issue.record("debug-console admission failed: \(failure)")
    }
    #expect(composition.debugConsoleAdmissionConsumed)
    if case .failure(let failure) = composition.admitDebugConsole() {
      #expect(failure == .debugConsoleAlreadyAdmitted)
    } else {
      Issue.record("the machine's negative console answer was issued twice")
    }
  }
}

@Test func debugConsoleAdmissionCarriesTheHandoffModeExactlyOnce() throws {
  let fixture = debugConsoleFixture(security: 3, framebuffer: true)
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  switch composition.admitDebugConsole() {
  case .success(.some(let admission)):
    let physicalBase = admission.physicalBase
    let width = admission.mode.width
    let height = admission.mode.height
    let stride = admission.mode.stride
    let format = admission.mode.format
    let apertureBytes = admission.mode.byteCount
    #expect(physicalBase == 0x80000)
    #expect(width == 640 && height == 480)
    #expect(stride == 640 && format == 1)

    let allocation = UnsafeMutableRawBufferPointer.allocate(
      byteCount: apertureBytes + 8, alignment: 4)
    defer { allocation.deallocate() }
    for index in 0..<allocation.count { allocation[index] = 0xa5 }
    let mapped = UnsafeMutableRawBufferPointer(
      rebasing: allocation[4..<(4 + apertureBytes)])
    guard var console = DebugConsole(mapped: mapped, admission: admission) else {
      Issue.record("composition admission did not create a console")
      return
    }
    let written = console.write("BOOT")
    #expect(written)
    #expect(allocation[0] == 0xa5 && allocation[1] == 0xa5)
    #expect(allocation[2] == 0xa5 && allocation[3] == 0xa5)
    let guardEnd = 4 + apertureBytes
    #expect(allocation[guardEnd] == 0xa5 && allocation[guardEnd + 3] == 0xa5)
  case .success(nil):
    Issue.record("a debug image's linear aperture produced no admission")
  case .failure(let failure):
    Issue.record("debug-console admission failed: \(failure)")
  }
  #expect(composition.debugConsoleAdmissionConsumed)
  if case .failure(let failure) = composition.admitDebugConsole() {
    #expect(failure == .debugConsoleAlreadyAdmitted)
  } else {
    Issue.record("the machine's console admission was issued twice")
  }
}

private final class CompositionUARTMock: UART16550Registers {
  var scratch: UInt8 = 0
  var fifoEnabled = false
  var written: [UInt8] = []

  @_semantics("tarwin.context.any")
  func readUART16550(_ register: UART16550Register) -> UInt8 {
    switch register {
    case .interruptIdentificationFIFOControl: return fifoEnabled ? 0xc7 : 0x01
    case .lineStatus: return 0x60
    case .scratch: return scratch
    default: return 0
    }
  }

  @_semantics("tarwin.context.any")
  func writeUART16550(_ register: UART16550Register, value: UInt8) {
    switch register {
    case .data: written.append(value)
    case .interruptIdentificationFIFOControl: fifoEnabled = (value & 1) != 0
    case .scratch: scratch = value
    default: break
    }
  }
}

@Test func uartConsoleAdmissionIsDebugOnlyExactOnceAndStartsTheTransport() throws {
  for security in [UInt8(1), UInt8(3)] {
    let fixture = debugConsoleFixture(security: security, framebuffer: false)
    var composition = EarlyBootComposition()
    try #require(admitComposition(fixture, into: &composition) == nil)
    switch composition.admitUART16550Console() {
    case .success(nil):
      #expect(security == 1)
    case .success(.some(let admission)):
      #expect(security == 3)
      let mock = CompositionUARTMock()
      switch UART16550.start(registers: mock, pollLimit: 4, admission: admission) {
      case .success(var console):
        switch console.write("UART") {
        case .success(let report): #expect(report.wireBytes == 4)
        case .failure(let failure): Issue.record("admitted UART write failed: \(failure)")
        }
        #expect(mock.written == Array("UART".utf8))
      case .failure(let failure):
        Issue.record("admitted UART did not start: \(failure)")
      }
    case .failure(let failure):
      Issue.record("UART-console admission failed: \(failure)")
    }
    #expect(composition.uartConsoleAdmissionConsumed)
    #expect(!composition.debugConsoleAdmissionConsumed)
    if case .failure(let failure) = composition.admitUART16550Console() {
      #expect(failure == .uartConsoleAlreadyAdmitted)
    } else {
      Issue.record("the machine's UART-console answer was issued twice")
    }
  }
}

@Test func uartConsoleAdmissionRequiresTheAdmittedHandoff() {
  var composition = EarlyBootComposition()
  if case .failure(let failure) = composition.admitUART16550Console() {
    #expect(failure == .ordering(.handoffNotAdmitted))
  } else {
    Issue.record("UART-console admission preceded the handoff")
  }
  #expect(!composition.uartConsoleAdmissionConsumed)
}

@Test func acpiSerialConsoleEvidenceAdmitsFirmwareSelectionExactlyOnce() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let memory = compositionACPIMemory(includeSPCR: true)
  fixture.map.withUnsafeBytes { map in
    switch composition.admitACPISerial16550Console(
      memory, map: map, at: fixture.mapAddress)
    {
    case .success(.some(let console)):
      #expect(
        console.accessSpace == .systemIO && console.baseAddress == 0x3f8
          && console.baudRate == 115_200)
    case .success(nil):
      Issue.record("valid SPCR evidence produced no console artifact")
    case .failure(let failure):
      Issue.record("valid SPCR evidence was refused: \(failure)")
    }
    #expect(composition.acpiSerialConsoleEvidenceAdmitted)
    #expect(composition.acpiSerialConsole != nil)
    if case .failure(let failure) = composition.admitACPISerial16550Console(
      memory, map: map, at: fixture.mapAddress)
    {
      #expect(failure == .acpiSerialConsoleAlreadyAdmitted)
    } else {
      Issue.record("ACPI serial-console evidence was admitted twice")
    }
  }
}

@Test func acpiSerialConsoleEvidenceCanBeANegativeMachineAnswer() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let memory = compositionACPIMemory()
  fixture.map.withUnsafeBytes { map in
    switch composition.admitACPISerial16550Console(
      memory, map: map, at: fixture.mapAddress)
    {
    case .success(let console):
      #expect(console == nil)
    case .failure(let failure):
      Issue.record("an XSDT without SPCR was not negative evidence: \(failure)")
    }
  }
  #expect(composition.acpiSerialConsoleEvidenceAdmitted)
  #expect(composition.acpiSerialConsole == nil)
}

@Test func acpiTPM2EvidenceAdmitsFirmwareSelectionExactlyOnce() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let memory = compositionACPIMemory(includeTPM2: true)
  fixture.map.withUnsafeBytes { map in
    switch composition.admitACPITPM2Interface(memory, map: map, at: fixture.mapAddress) {
    case .success(.some(let interface)):
      #expect(
        interface.startMethod == .commandBuffer && interface.controlAddress == 0x70000
          && interface.logAddress == 0)
    case .success(nil):
      Issue.record("valid TPM2 evidence produced no interface artifact")
    case .failure(let failure):
      Issue.record("valid TPM2 evidence was refused: \(failure)")
    }
    #expect(composition.acpiTPM2EvidenceAdmitted && composition.acpiTPM2Interface != nil)
    if case .failure(let failure) = composition.admitACPITPM2Interface(
      memory, map: map, at: fixture.mapAddress)
    {
      #expect(failure == .acpiTPM2AlreadyAdmitted)
    } else {
      Issue.record("ACPI TPM2 evidence was admitted twice")
    }
  }
}

@Test func acpiTPM2EvidenceCanBeANegativeMachineAnswer() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let memory = compositionACPIMemory()
  fixture.map.withUnsafeBytes { map in
    switch composition.admitACPITPM2Interface(memory, map: map, at: fixture.mapAddress) {
    case .success(let interface): #expect(interface == nil)
    case .failure(let failure):
      Issue.record("an XSDT without TPM2 was not negative evidence: \(failure)")
    }
  }
  #expect(composition.acpiTPM2EvidenceAdmitted && composition.acpiTPM2Interface == nil)
}

@Test func acpiTPM2EventLogTailMustAgreeWithTheImmutableHandoff() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let memory = compositionACPIMemory(
    includeTPM2: true,
    tpm2: compositionTPM2Table(
      logMinimumLength: UInt32(fixture.info.logSize), logAddress: fixture.info.logAddress + 0x1000))
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitACPITPM2Interface(
      memory, map: map, at: fixture.mapAddress)
    {
      #expect(
        failure == .acpiTPM2EventLogAddressMismatch(
          table: fixture.info.logAddress + 0x1000, handoff: fixture.info.logAddress))
    } else {
      Issue.record("a contradictory TPM2 event-log address was admitted")
    }
  }
  #expect(!composition.acpiTPM2EvidenceAdmitted && composition.acpiTPM2Interface == nil)
}

@Test func acpiTPM2EventLogCapacityMustCoverTheHandedLog() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let tableBytes = UInt32(fixture.info.logSize) - 1
  let memory = compositionACPIMemory(
    includeTPM2: true,
    tpm2: compositionTPM2Table(
      logMinimumLength: tableBytes, logAddress: fixture.info.logAddress))
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitACPITPM2Interface(
      memory, map: map, at: fixture.mapAddress)
    {
      #expect(
        failure == .acpiTPM2EventLogCapacityTooSmall(
          tableBytes: tableBytes, handoffBytes: fixture.info.logSize))
    } else {
      Issue.record("a TPM2 log area too small for the handed log was admitted")
    }
  }
  #expect(!composition.acpiTPM2EvidenceAdmitted && composition.acpiTPM2Interface == nil)
}

@Test func duplicateACPITPM2TablesAreExactAmbiguityEvidence() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  var memory = compositionACPIMemory(includeTPM2: true)
  putHostLE(
    &memory, at: compositionACPIXSDT + 36, value: UInt64(compositionACPITPM2), width: 8)
  checksumHostACPI(
    &memory, start: compositionACPIXSDT, length: 36 + 16, checksumOffset: 9)
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitACPITPM2Interface(
      memory, map: map, at: fixture.mapAddress)
    {
      #expect(failure == .acpiTPM2Discovery(.duplicateTPM2(entryIndex: 1)))
    } else {
      Issue.record("duplicate TPM2 firmware evidence was admitted")
    }
  }
  #expect(!composition.acpiTPM2EvidenceAdmitted && composition.acpiTPM2Interface == nil)

  let corrected = compositionACPIMemory(includeTPM2: true)
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitACPITPM2Interface(
      corrected, map: map, at: fixture.mapAddress)
    {
      Issue.record("corrected TPM2 evidence remained refused: \(failure)")
    }
  }
  #expect(composition.acpiTPM2EvidenceAdmitted && composition.acpiTPM2Interface != nil)
}

@Test func acpiTPM2EvidenceRequiresTheHandoffAndItsPinnedMap() throws {
  var composition = EarlyBootComposition()
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let memory = compositionACPIMemory(includeTPM2: true)
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitACPITPM2Interface(
      memory, map: map, at: fixture.mapAddress)
    {
      #expect(failure == .ordering(.handoffNotAdmitted))
    } else {
      Issue.record("TPM2 discovery preceded the immutable handoff")
    }
  }
  try #require(admitComposition(fixture, into: &composition) == nil)
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitACPITPM2Interface(
      memory, map: map, at: fixture.mapAddress + 32)
    {
      #expect(
        failure == .memoryMapAddressMismatch(
          admitted: fixture.mapAddress, presented: fixture.mapAddress + 32))
    } else {
      Issue.record("TPM2 discovery accepted a substituted memory-map extent")
    }
    #expect(!composition.acpiTPM2EvidenceAdmitted)
  }
}

@Test func acpiTPM2OwnershipNamesTheTableItself() throws {
  let fixture = splitACPIOwnershipFixture()
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let memory = compositionACPIMemory(includeTPM2: true)
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitACPITPM2Interface(
      memory, map: map, at: fixture.mapAddress)
    {
      #expect(failure == .acpiTPM2Ownership(.tpm2InUsableMemory))
    } else {
      Issue.record("an allocator-owned TPM2 table became measurement-interface evidence")
    }
  }
  #expect(!composition.acpiTPM2EvidenceAdmitted && composition.acpiTPM2Interface == nil)
}

@Test func acpiTPM2ControlAreaCannotOverlapAllocatorMemory() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let memory = compositionACPIMemory(
    includeTPM2: true,
    tpm2: compositionTPM2Table(controlAddress: 0x100000))
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitACPITPM2Interface(
      memory, map: map, at: fixture.mapAddress)
    {
      #expect(failure == .acpiTPM2Ownership(.controlAreaInUsableMemory))
    } else {
      Issue.record("an allocator-owned TPM control area became interface evidence")
    }
  }
  #expect(!composition.acpiTPM2EvidenceAdmitted && composition.acpiTPM2Interface == nil)
}

@Test func malformedSerialConsoleEvidenceDoesNotConsumeCompositionAdmission() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let malformed = compositionACPIMemory(
    includeSPCR: true, spcr: compositionSPCRTable(flowControl: 2))
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitACPISerial16550Console(
      malformed, map: map, at: fixture.mapAddress)
    {
      #expect(failure == .acpiSerialConsoleDiscovery(.table(.unsupportedFlowControl(bits: 2))))
    } else {
      Issue.record("flow-control serial evidence was admitted by the bounded transport")
    }
    #expect(!composition.acpiSerialConsoleEvidenceAdmitted)

    let corrected = compositionACPIMemory(includeSPCR: true)
    if case .failure(let failure) = composition.admitACPISerial16550Console(
      corrected, map: map, at: fixture.mapAddress)
    {
      Issue.record("corrected serial evidence remained refused: \(failure)")
    }
    #expect(composition.acpiSerialConsoleEvidenceAdmitted)
  }
}

@Test func acpiSerialConsoleEvidenceRequiresTheHandoffAndItsMap() throws {
  var composition = EarlyBootComposition()
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let memory = compositionACPIMemory(includeSPCR: true)
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitACPISerial16550Console(
      memory, map: map, at: fixture.mapAddress)
    {
      #expect(failure == .ordering(.handoffNotAdmitted))
    } else {
      Issue.record("serial-console discovery preceded the handoff")
    }
  }
  try #require(admitComposition(fixture, into: &composition) == nil)
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitACPISerial16550Console(
      memory, map: map, at: fixture.mapAddress + 32)
    {
      #expect(
        failure == .memoryMapAddressMismatch(
          admitted: fixture.mapAddress, presented: fixture.mapAddress + 32))
    } else {
      Issue.record("serial-console discovery accepted substituted map bytes")
    }
    #expect(!composition.acpiSerialConsoleEvidenceAdmitted)
  }
}

@Test func acpiSerialConsoleOwnershipNamesTheSPCRTableItself() throws {
  let fixture = splitACPIOwnershipFixture()
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let memory = compositionACPIMemory(includeSPCR: true)
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitACPISerial16550Console(
      memory, map: map, at: fixture.mapAddress)
    {
      #expect(failure == .acpiSerialConsoleOwnership(.spcrInUsableMemory))
    } else {
      Issue.record("an allocator-owned SPCR became serial-console evidence")
    }
  }
  #expect(!composition.acpiSerialConsoleEvidenceAdmitted)
}

@Test func acpiSerialConsoleOwnershipRequiresReadableTableBacking() throws {
  var fixture = splitACPIOwnershipFixture()
  // Make the upper firmware-table span unbacked before the handoff itself is
  // admitted. TBIB does not know the SPCR, so this is valid boot evidence
  // rather than the post-admission mutation BO-160 fingerprints.
  fixture.map[6 * 32 + 16] = 2
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let memory = compositionACPIMemory(includeSPCR: true)
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitACPISerial16550Console(
      memory, map: map, at: fixture.mapAddress)
    {
      #expect(failure == .acpiSerialConsoleOwnership(.uncoveredSPCR))
    } else {
      Issue.record("an unbacked SPCR became serial-console evidence")
    }
  }
  #expect(!composition.acpiSerialConsoleEvidenceAdmitted)
}

@Test func acpiSerialConsoleOwnershipKeepsMemoryMappedRegistersOutOfTheAllocator() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let memory = compositionACPIMemory(
    includeSPCR: true,
    spcr: compositionSPCRTable(addressSpace: 0, baseAddress: 0x51000))
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitACPISerial16550Console(
      memory, map: map, at: fixture.mapAddress)
    {
      #expect(failure == .acpiSerialConsoleOwnership(.registerWindowInUsableMemory))
    } else {
      Issue.record("allocator-owned UART registers became serial-console evidence")
    }
  }
  #expect(!composition.acpiSerialConsoleEvidenceAdmitted)
}

private func compositionX64Hold(
  _ inventory: [FirmwareProcessor], bootHardwareID: UInt64 = 11
) -> X64ApplicationProcessorHold? {
  inventory.withUnsafeBufferPointer { processors in
    admitX64ApplicationProcessorHold(
      inventory: processors, bootHardwareID: bootHardwareID,
      startState: { $0 == bootHardwareID ? .running : .notStarted })
  }
}

@Test func secondaryProcessorHoldRequiresTheImmutableHandoffFirst() throws {
  var composition = EarlyBootComposition()
  let hold = try #require(compositionX64Hold(compositionInventory()))
  if case .failure(let failure) = composition.admitSecondaryProcessorHold(.x64(hold)) {
    #expect(failure == .ordering(.handoffNotAdmitted))
  } else {
    Issue.record("a hold artifact was admitted before the immutable handoff")
  }
  #expect(composition.secondaryProcessorHoldEvidence == nil)
}

@Test func startupControllerAdmissionRequiresSecondaryHoldBeforeAnyWrite() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let scratch = CompositionACPIInventoryScratch()
  try #require(
    admitCompositionACPIInventory(
      fixture: fixture, into: &composition, scratch: scratch, admitHold: false) == nil)
  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  compositionInventory().withUnsafeBufferPointer { processors in
    states.withUnsafeMutableBufferPointer { state in
      if case .failure(let failure) = composition.admitStartupController(
        family: .x64, transport: .x64InitSipiSipi, processors: processors, states: state,
        bootHardwareID: 11)
      {
        #expect(failure == .secondaryProcessorHoldNotAdmitted)
      } else {
        Issue.record("startup control was admitted without entry hold evidence")
      }
    }
  }
  #expect(states.allSatisfy { $0 == 0 })
}

@Test func secondaryProcessorHoldBindsTheAdmittedInventoryExactlyOnce() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let scratch = CompositionACPIInventoryScratch()
  try #require(
    admitCompositionACPIInventory(
      fixture: fixture, into: &composition, scratch: scratch, admitHold: false) == nil)
  let hold = try #require(compositionX64Hold(compositionInventory()))
  if case .failure(let failure) = composition.admitSecondaryProcessorHold(.x64(hold)) {
    Issue.record("the matching hold artifact was refused: \(failure)")
  }
  #expect(composition.secondaryProcessorHoldEvidence == .x64(hold))
  if case .failure(let failure) = composition.admitSecondaryProcessorHold(.x64(hold)) {
    #expect(failure == .secondaryProcessorHoldAlreadyAdmitted)
  } else {
    Issue.record("a second hold artifact replaced immutable entry evidence")
  }
}

@Test func secondaryProcessorHoldRejectsPopulationAndIdentitySubstitution() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let scratch = CompositionACPIInventoryScratch()
  try #require(
    admitCompositionACPIInventory(
      fixture: fixture, into: &composition, scratch: scratch, admitHold: false) == nil)

  let oneProcessorHold = try #require(
    compositionX64Hold([FirmwareProcessor(hardwareID: 11, acpiUID: 11)]))
  if case .failure(let failure) = composition.admitSecondaryProcessorHold(.x64(oneProcessorHold)) {
    #expect(
      failure == .secondaryProcessorHoldPopulationMismatch(
        holdProcessors: 1, admittedProcessors: compositionInventory().count))
  } else {
    Issue.record("a one-processor hold covered a two-processor machine")
  }

  let substituted = [
    FirmwareProcessor(hardwareID: 11, acpiUID: 11),
    FirmwareProcessor(hardwareID: 33, acpiUID: 33),
  ]
  let substitutedHold = try #require(compositionX64Hold(substituted))
  if case .failure(let failure) = composition.admitSecondaryProcessorHold(.x64(substitutedHold)) {
    #expect(failure == .secondaryProcessorHoldInventoryMismatch)
  } else {
    Issue.record("a substituted inventory became the machine's hold evidence")
  }
  #expect(composition.secondaryProcessorHoldEvidence == nil)
}

@Test func startupControllerRejectsADifferentBootProcessorWithoutWriting() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let scratch = CompositionACPIInventoryScratch()
  try #require(
    admitCompositionACPIInventory(
      fixture: fixture, into: &composition, scratch: scratch) == nil)
  var states = [UInt8](repeating: 0, count: compositionInventory().count)
  compositionInventory().withUnsafeBufferPointer { processors in
    states.withUnsafeMutableBufferPointer { state in
      if case .failure(let failure) = composition.admitStartupController(
        family: .x64, transport: .x64InitSipiSipi, processors: processors, states: state,
        bootHardwareID: 22)
      {
        #expect(
          failure == .secondaryProcessorHoldBootMismatch(
            holdBootHardwareID: 11, startupBootHardwareID: 22))
      } else {
        Issue.record("startup control replaced the entry evidence's boot processor")
      }
    }
  }
  #expect(states.allSatisfy { $0 == 0 })
}

@Test func measuredBootRejectsAHandoffDeveloperBitTheLogDidNotMeasure() throws {
  var fixture = compositionFixture(usableRegions: twoUsableRegions())
  fixture.info.security |= 4
  fixture.block = (0..<4096).map { bootInfoByte(fixture.info, offset: UInt64($0)) }
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)

  let failure = admitCompositionMeasuredBoot(fixture, into: &composition)
  #expect(
    failure == .measuredBootSecurityStateMismatch(
      handoffDeveloperMode: true, measuredDeveloperMode: false))
  #expect(composition.measuredBootEvidence == nil)
}

@Test func measuredBootRejectsAMeasuredDeveloperModeMissingFromTheHandoff() throws {
  var fixture = compositionFixture(usableRegions: twoUsableRegions())
  fixture.log = verificationLog(developerMode: true)
  fixture.info.logSize = UInt64(fixture.log.count)
  fixture.block = (0..<4096).map { bootInfoByte(fixture.info, offset: UInt64($0)) }
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)

  let failure = admitCompositionMeasuredBoot(fixture, into: &composition)
  #expect(
    failure == .measuredBootSecurityStateMismatch(
      handoffDeveloperMode: false, measuredDeveloperMode: true))
  #expect(composition.measuredBootEvidence == nil)
}

@Test func measuredBootAcceptsTheSameDeveloperModeInHandoffAndMeasurement() throws {
  var fixture = compositionFixture(usableRegions: twoUsableRegions())
  fixture.log = verificationLog(developerMode: true)
  fixture.info.logSize = UInt64(fixture.log.count)
  fixture.info.security |= 4
  fixture.block = (0..<4096).map { bootInfoByte(fixture.info, offset: UInt64($0)) }
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)

  var admitted: MeasuredBootEvidence?
  fixture.log.withUnsafeBytes { log in
    fixture.bootSet.withUnsafeBytes { bootSet in
      if case .success(let evidence) = composition.admitMeasuredBoot(
        log: log, at: fixture.info.logAddress,
        bootSet: bootSet, at: fixture.info.bootSet,
        readPCR: livePCRReader(for: fixture.log))
      { admitted = evidence }
    }
  }
  #expect(admitted?.developerMode == true && composition.measuredBootEvidence?.developerMode == true)
}

@Test func kernelEntryAdmissionBindsTheIndependentlyAdmittedHandoffExactlyOnce() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()

  let memory = kernelEntryCompositionIdentityMemory()
  let extents = [UInt64(0x40000)..<UInt64(0x41000)]
  extents.withUnsafeBufferPointer { ranges in
    var beforeHandoff: EarlyBootCompositionFailure?
    if case .failure(let exact) = composition.admitX64KernelEntry(
      evidence: kernelEntryCompositionX64Evidence(tbibPhysical: fixture.blockAddress),
      loadedImageExtents: ranges, physicalMemory: memory)
    { beforeHandoff = exact }
    #expect(beforeHandoff == .ordering(.handoffNotAdmitted))
  }
  try #require(admitComposition(fixture, into: &composition) == nil)

  extents.withUnsafeBufferPointer { ranges in
    var wrongHandoff: EarlyBootCompositionFailure?
    if case .failure(let exact) = composition.admitX64KernelEntry(
      evidence: kernelEntryCompositionX64Evidence(tbibPhysical: fixture.blockAddress + 0x1000),
      loadedImageExtents: ranges, physicalMemory: memory)
    { wrongHandoff = exact }
    #expect(
      wrongHandoff
        == .kernelEntryHandoffAddressMismatch(
          admitted: fixture.blockAddress, evidence: fixture.blockAddress + 0x1000))
    #expect(composition.kernelEntryAdmission == nil)

    var admitted = false
    if case .success = composition.admitX64KernelEntry(
      evidence: kernelEntryCompositionX64Evidence(tbibPhysical: fixture.blockAddress, cr4: 1 << 12),
      loadedImageExtents: ranges, physicalMemory: memory)
    { admitted = true }
    #expect(admitted)
    #expect(composition.kernelEntryAdmission?.family == .x64)
    #expect(composition.kernelEntryAdmission?.bootInformationPhysical == fixture.blockAddress)
    #expect(composition.kernelEntryAdmission?.bootHardwareID == nil)

    var repeated: EarlyBootCompositionFailure?
    if case .failure(let exact) = composition.admitX64KernelEntry(
      evidence: kernelEntryCompositionX64Evidence(tbibPhysical: fixture.blockAddress),
      loadedImageExtents: ranges, physicalMemory: memory)
    { repeated = exact }
    #expect(repeated == .kernelEntryAlreadyAdmitted)
  }
}

@Test func invalidKernelEntryEvidenceConsumesNoAdmissionAuthority() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let memory = kernelEntryCompositionIdentityMemory()
  let extents = [UInt64(0x40000)..<UInt64(0x41000)]

  extents.withUnsafeBufferPointer { ranges in
    var invalid: EarlyBootCompositionFailure?
    if case .failure(let exact) = composition.admitX64KernelEntry(
      evidence: X64KernelEntryEvidence(
        cr0: 1 | (UInt64(1) << 31), cr3: 0x1000, cr4: 0,
        efer: (UInt64(1) << 8) | (UInt64(1) << 10), rflags: 2 | (UInt64(1) << 9),
        rdi: fixture.blockAddress, tbibPhysical: fixture.blockAddress, codeSegmentIs64Bit: true),
      loadedImageExtents: ranges, physicalMemory: memory)
    { invalid = exact }
    #expect(
      invalid
        == .x64KernelEntryState(.interruptsEnabled(rflags: 2 | (UInt64(1) << 9))))
    #expect(composition.kernelEntryAdmission == nil)

    var corrected = false
    if case .success = composition.admitX64KernelEntry(
      evidence: kernelEntryCompositionX64Evidence(tbibPhysical: fixture.blockAddress),
      loadedImageExtents: ranges, physicalMemory: memory)
    { corrected = true }
    #expect(corrected && composition.kernelEntryAdmission != nil)
  }
}

@Test func heapCannotCompleteWithoutKernelEntryEvidence() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  var composition = EarlyBootComposition()
  try prepareCompositionForHeap(
    fixture, scratch: scratch, into: &composition, admitKernelEntry: false)

  var failure: EarlyBootCompositionFailure?
  if case .failure(let exact) = composition.establishHeap(
    allocatorRangeBase: 0xffff_9000_0000_0000, allocatorRangeLength: 64 << 20, pageSize: 4096)
  { failure = exact }
  #expect(
    failure == .kernelEntryNotAdmitted && composition.heapLayout == nil
      && !composition.heapEstablished)
}

@Test func heapRejectsEntryEvidenceForAnotherProcessorFamily() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  var composition = EarlyBootComposition()
  try prepareCompositionForHeap(
    fixture, scratch: scratch, into: &composition, admitKernelEntry: false)
  var admitted = false
  if case .success = composition.admitRV64KernelEntry(
    evidence: RV64KernelEntryEvidence(
      privilege: .supervisor, satp: 0, sstatus: 0, a0: 11, a1: fixture.blockAddress,
      bootHartID: 11, tbibPhysical: fixture.blockAddress))
  { admitted = true }
  try #require(admitted)

  var failure: EarlyBootCompositionFailure?
  if case .failure(let exact) = composition.establishHeap(
    allocatorRangeBase: 0xffff_9000_0000_0000, allocatorRangeLength: 64 << 20, pageSize: 4096)
  { failure = exact }
  #expect(
    failure == .kernelEntryFamilyMismatch(entry: .rv64, published: .x64)
      && composition.heapLayout == nil && !composition.heapEstablished)
}

private struct CompositionBootSuccessStore: ProtectedSlotStore {
  var state: ProtectedSlotConfiguration?
  var writes = 0

  mutating func read() -> ProtectedSlotConfiguration? { state }

  mutating func write(_ configuration: ProtectedSlotConfiguration) -> Bool {
    writes += 1
    state = configuration
    return true
  }
}

private func compositionBootSuccessStore(active: UInt8 = 1) -> CompositionBootSuccessStore {
  CompositionBootSuccessStore(
    state: ProtectedSlotConfiguration(
      active: active,
      a: SlotState(tries: 3, confirmed: true),
      b: SlotState(tries: 2, confirmed: false)))
}

@Test func bootSuccessCannotBeConfirmedBeforeTheHeapExists() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  var store = compositionBootSuccessStore()

  var failure: EarlyBootCompositionFailure?
  if case .failure(let exact) = composition.confirmBootSuccess(store: &store) { failure = exact }
  #expect(failure == .bootSuccessBeforeHeapEstablished)
  #expect(store.writes == 0 && store.state?.b.confirmed == false)
}

@Test func bootSuccessCannotBeConfirmedBeforeTheMeasuredConfiguration() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  var composition = EarlyBootComposition()
  try prepareCompositionForHeap(fixture, scratch: scratch, into: &composition)
  guard case .success = composition.establishHeap(
    allocatorRangeBase: 0xffff_9000_0000_0000, allocatorRangeLength: 64 << 20, pageSize: 4096)
  else { Issue.record("heap establishment refused"); return }
  var store = compositionBootSuccessStore()

  var failure: EarlyBootCompositionFailure?
  if case .failure(let exact) = composition.confirmBootSuccess(store: &store) { failure = exact }
  #expect(failure == .bootConfigurationNotAdmitted)
  #expect(store.writes == 0 && store.state?.b.confirmed == false)
}

@Test func bootSuccessConfirmationUsesOnlyTheAdmittedHandoffSlot() throws {
  var fixture = compositionFixture(usableRegions: twoUsableRegions())
  fixture.info.slot = 0
  fixture.block = (0..<4096).map { bootInfoByte(fixture.info, offset: UInt64($0)) }
  let scratch = CompositionACPIInventoryScratch()
  var composition = EarlyBootComposition()
  try prepareCompositionForHeap(fixture, scratch: scratch, into: &composition)
  guard case .success = composition.admitBootConfiguration()
  else { Issue.record("boot-configuration admission refused"); return }
  guard case .success = composition.establishHeap(
    allocatorRangeBase: 0xffff_9000_0000_0000, allocatorRangeLength: 64 << 20, pageSize: 4096)
  else { Issue.record("heap establishment refused"); return }
  var store = CompositionBootSuccessStore(
    state: ProtectedSlotConfiguration(
      active: 0,
      a: SlotState(tries: 2, confirmed: false),
      b: SlotState(tries: 3, confirmed: true)))

  var outcome: ProtectedBootConfirmation?
  if case .success(let exact) = composition.confirmBootSuccess(store: &store) { outcome = exact }
  #expect(outcome == .confirmed)
  #expect(store.writes == 1 && store.state?.active == 0)
  #expect(store.state?.a.confirmed == true && store.state?.b.confirmed == true)
}

@Test func recoveryBootHasNoNormalSlotSuccessToConfirm() throws {
  var fixture = compositionFixture(usableRegions: twoUsableRegions())
  fixture.info.slot = 2
  fixture.block = (0..<4096).map { bootInfoByte(fixture.info, offset: UInt64($0)) }
  let scratch = CompositionACPIInventoryScratch()
  var composition = EarlyBootComposition()
  try prepareCompositionForHeap(fixture, scratch: scratch, into: &composition)
  guard case .success = composition.establishHeap(
    allocatorRangeBase: 0xffff_9000_0000_0000, allocatorRangeLength: 64 << 20, pageSize: 4096)
  else { Issue.record("heap establishment refused"); return }
  var store = compositionBootSuccessStore()

  var outcome: ProtectedBootConfirmation?
  if case .success(let exact) = composition.confirmBootSuccess(store: &store) { outcome = exact }
  #expect(outcome == .rejected)
  #expect(store.writes == 0 && store.state?.b.confirmed == false)
}

@available(macOS 26, *)
private struct CompositionProcessMeasurementPort: TpmPort {
  var bytes = [UInt8](repeating: 0, count: 300)
  var pcr10 = InlineArray<32, UInt8>(repeating: 0)
  var consumed: [UInt8] = []
  var codes: [Int] = []

  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }

  mutating func submit(_ size: UInt64) -> UInt64 {
    func be(_ at: Int, _ count: Int) -> Int {
      bytes[at..<at + count].reduce(0) { $0 << 8 | Int($1) }
    }
    guard size == be(2, 4), size >= 10 else { return 0 }
    let code = be(6, 4)
    codes.append(code)
    var result: [UInt8]
    switch code {
    case 0x17e:
      guard size == 20, be(0, 2) == 0x8001, bytes[18] == 4 else { return 0 }
      result = [0x80, 1, 0, 0, 0, 62, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 1, 0, 11,
        3, 0, 4, 0, 0, 0, 0, 1, 0, 32]
      for index in 0..<32 { result.append(pcr10[index]) }
    case 0x186:
      guard size == 14, be(0, 2) == 0x8001, be(10, 4) == 0x10 else { return 0 }
      consumed = []
      result = [0x80, 1, 0, 0, 0, 14, 0, 0, 0, 0, 0x80, 0, 0, 2]
    case 0x15c:
      guard be(0, 2) == 0x8002 else { return 0 }
      consumed += bytes[29..<Int(size)]
      result = [0x80, 2, 0, 0, 0, 19, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0]
    case 0x185:
      guard be(0, 2) == 0x8002 else { return 0 }
      consumed += bytes[42..<Int(size)]
      var digest = InlineArray<32, UInt8>(repeating: 0)
      consumed.withUnsafeBytes { input in
        if let hashed = bootMeasurementSHA256(input) { digest = hashed }
      }
      pcr10 = extendSHA256PCR(previous: pcr10, event: digest)
      result = [0x80, 2, 0, 0, 0, 62, 0, 0, 0, 0, 0, 0, 0, 38, 0, 0, 0, 1, 0, 11]
      for index in 0..<32 { result.append(digest[index]) }
      result += [0, 0, 1, 0, 0, 0, 0, 1, 0, 0]
    default:
      return 0
    }
    bytes.replaceSubrange(..<result.count, with: result)
    return UInt64(result.count)
  }
}

@available(macOS 26, *)
private struct CompositionRootMeasurementPort: TpmPort {
  var bytes = [UInt8](repeating: 0, count: 256)
  var pcrs: [UInt32: InlineArray<32, UInt8>] = [:]
  var commands: [UInt32] = []
  var extendedDigests: [[UInt8]] = []
  var failExtend = false

  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }

  mutating func submit(_ size: UInt64) -> UInt64 {
    func be(_ at: Int, _ count: Int) -> Int {
      bytes[at..<at + count].reduce(0) { $0 << 8 | Int($1) }
    }
    guard size == be(2, 4), size >= 10 else { return 0 }
    let code = be(6, 4)
    commands.append(UInt32(code))
    if code == 0x182 && failExtend { return 0 }
    var result: [UInt8]
    switch code {
    case 0x17e:
      guard size == 20, be(0, 2) == 0x8001, be(10, 4) == 1, be(14, 2) == 11 else { return 0 }
      let mask = bytes[18]
      var index: UInt32 = 8
      while index < 12, mask != UInt8(1) << UInt8(index - 8) { index += 1 }
      let digest = pcrs[index] ?? InlineArray<32, UInt8>(repeating: 0)
      result = [0x80, 1, 0, 0, 0, 62, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 1, 0, 11,
        3, 0, mask, 0, 0, 0, 0, 1, 0, 32]
      for i in 0..<32 { result.append(digest[i]) }
    case 0x182:
      guard size >= 65, be(0, 2) == 0x8002 else { return 0 }
      let index = UInt32(be(10, 4))
      var digest = InlineArray<32, UInt8>(repeating: 0)
      var digestBytes: [UInt8] = []
      for i in 0..<32 {
        digest[i] = bytes[33 + i]
        digestBytes.append(bytes[33 + i])
      }
      extendedDigests.append(digestBytes)
      pcrs[index] = extendSHA256PCR(
        previous: pcrs[index] ?? InlineArray<32, UInt8>(repeating: 0), event: digest)
      result = [0x80, 2, 0, 0, 0, 19, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0]
    default:
      return 0
    }
    bytes.replaceSubrange(..<result.count, with: result)
    return UInt64(result.count)
  }
}

private struct CompositionMeasurementTestFailure: Error {}

/// Reference storage for a secure-element mailbox while boot composition is
/// assembled through a nonescaping test admission closure.
@available(macOS 26, *)
private final class SecureElementMailboxBox<R: SecureElementRegisters> {
  var mailbox: SecureElementMailbox<R>
  init(_ mailbox: SecureElementMailbox<R>) { self.mailbox = mailbox }
}

@available(macOS 26, *)
private func establishedDiceHeapAndContinuation<R: SecureElementRegisters>(
  _ fixture: CompositionFixture, _ composition: inout EarlyBootComposition,
  scratch: CompositionACPIInventoryScratch, continuationMemory: UnsafeMutableRawBufferPointer,
  secureElement: SecureElementMailboxBox<R>, measuredBootSet: UnsafeRawBufferPointer? = nil
) throws -> BootMeasurementLog {
  try prepareCompositionForHeap(
    fixture, scratch: scratch, into: &composition, measuredBootSet: measuredBootSet
  ) { composition in
    var admitted = false
    fixture.log.withUnsafeBytes { log in
      if let measuredBootSet {
        if case .success = composition.admitDiceMeasuredBoot(
          log: log, at: fixture.info.logAddress,
          bootSet: measuredBootSet, at: fixture.info.bootSet,
          secureElement: &secureElement.mailbox)
        { admitted = true }
      } else {
        fixture.bootSet.withUnsafeBytes { bootSet in
          if case .success = composition.admitDiceMeasuredBoot(
            log: log, at: fixture.info.logAddress,
            bootSet: bootSet, at: fixture.info.bootSet,
            secureElement: &secureElement.mailbox)
          { admitted = true }
        }
      }
    }
    return admitted
  }
  guard case .success = composition.establishHeap(
    allocatorRangeBase: 0xffff_9000_0000_0000, allocatorRangeLength: 64 << 20, pageSize: 4096)
  else {
    Issue.record("heap establishment refused")
    throw CompositionMeasurementTestFailure()
  }
  switch composition.admitMeasuredBootLogContinuation(into: continuationMemory) {
  case .success(let continuation): return continuation
  case .failure(let failure):
    Issue.record("DICE continuation admission refused: \(failure)")
    throw CompositionMeasurementTestFailure()
  }
}

@available(macOS 26, *)
private func establishedHeapAndContinuation(
  _ fixture: CompositionFixture, _ composition: inout EarlyBootComposition,
  scratch: CompositionACPIInventoryScratch, continuationMemory: UnsafeMutableRawBufferPointer,
  measuredBootSet: UnsafeRawBufferPointer? = nil
) throws -> BootMeasurementLog {
  try prepareCompositionForHeap(
    fixture, scratch: scratch, into: &composition, measuredBootSet: measuredBootSet)
  guard case .success = composition.establishHeap(
    allocatorRangeBase: 0xffff_9000_0000_0000, allocatorRangeLength: 64 << 20, pageSize: 4096)
  else {
    Issue.record("heap establishment refused")
    throw CompositionMeasurementTestFailure()
  }
  switch composition.admitMeasuredBootLogContinuation(into: continuationMemory) {
  case .success(let continuation): return continuation
  case .failure(let failure):
    Issue.record("continuation admission refused: \(failure)")
    throw CompositionMeasurementTestFailure()
  }
}

@available(macOS 26, *)
@Test func bootSetProcessMeasurementUsesTheInventoryMemberAndCanonicalPath() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  var composition = EarlyBootComposition()
  var memory = [UInt8](repeating: 0, count: fixture.log.count + 8192)
  try memory.withUnsafeMutableBytes { buffer in
    var continuation = try establishedHeapAndContinuation(
      fixture, &composition, scratch: scratch, continuationMemory: buffer)
    var port = CompositionProcessMeasurementPort()

    guard case .success = composition.measureBootSetProcess(
      .initProcess, continuation: &continuation, port: &port)
    else {
      Issue.record("init measurement refused")
      return
    }
    #expect(composition.bootSetProcessMeasured(.initProcess))
    #expect(port.consumed == [5, 6, 7])
    let used = continuation.usedBytes
    let label = (0..<12).map { continuation.byteAt(used - 12 + UInt64($0)) }
    #expect(label == Array("tessera.init".utf8).map { Optional.some($0) })

    let commandCount = port.codes.count
    if case .failure(let failure) = composition.measureBootSetProcess(
      .initProcess, continuation: &continuation, port: &port)
    {
      #expect(failure == .bootSetProcessAlreadyMeasured)
    } else {
      Issue.record("an initial process measurement was duplicated")
    }
    #expect(port.codes.count == commandCount && !continuation.stopped)

    guard case .success = composition.measureBootSetProcess(
      .deviceKitManager, continuation: &continuation, port: &port)
    else {
      Issue.record("DeviceKit manager measurement refused")
      return
    }
    #expect(composition.bootSetProcessMeasured(.deviceKitManager))
    #expect(port.consumed == [8, 9])
    let managerUsed = continuation.usedBytes
    let managerLabel = (0..<17).map { continuation.byteAt(managerUsed - 17 + UInt64($0)) }
    #expect(managerLabel == Array("devicekit.manager".utf8).map { Optional.some($0) })

    guard case .success = composition.measureBootSetProcess(
      .bootDriver(0), continuation: &continuation, port: &port)
    else {
      Issue.record("driver measurement refused")
      return
    }
    #expect(composition.bootSetProcessMeasured(.bootDriver(0)))
    #expect(Array(port.consumed.suffix(2)) == [21, 22])
    let driverUsed = continuation.usedBytes
    let driverLabel = (0..<12).map { continuation.byteAt(driverUsed - 12 + UInt64($0)) }
    #expect(driverLabel == Array("drivers/nvme".utf8).map { Optional.some($0) })

    let beforeAbsentDriver = port.codes.count
    if case .failure(let failure) = composition.measureBootSetProcess(
      .bootDriver(1), continuation: &continuation, port: &port)
    {
      #expect(failure == .bootSetProcessMemberAbsent)
    } else {
      Issue.record("a driver outside installation policy became measurable")
    }
    #expect(port.codes.count == beforeAbsentDriver && !continuation.stopped)
  }
}


@available(macOS 26, *)
@Test func bootSetProcessMeasurementRefusesMutatedPayloadOrCanonicalPathBeforeTheMachine() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  var composition = EarlyBootComposition()
  var memory = [UInt8](repeating: 0, count: fixture.log.count + 8192)
  let bootSet = CompositionWritableBootSet(fixture: fixture)
  try memory.withUnsafeMutableBytes { buffer in
    var continuation = try establishedHeapAndContinuation(
      fixture, &composition, scratch: scratch, continuationMemory: buffer,
      measuredBootSet: UnsafeRawBufferPointer(bootSet.bytes))
    var port = CompositionProcessMeasurementPort()
    let inventory = try #require(composition.kernelBootSetInventory)
    let initMember = inventory.initProcess
    let payloadOffset = Int(initMember.offset)
    let pathOffset = Int(initMember.pathOffset)

    bootSet.bytes[payloadOffset] ^= 1
    if case .failure(let failure) = composition.measureBootSetProcess(
      .initProcess, continuation: &continuation, port: &port)
    {
      #expect(failure == .bootSetProcessPayloadMutated(.initProcess))
    } else {
      Issue.record("a mutated process payload reached measurement")
    }
    #expect(
      port.codes.isEmpty && !continuation.stopped
        && !composition.bootSetProcessMeasured(.initProcess))

    bootSet.bytes[payloadOffset] ^= 1
    bootSet.bytes[pathOffset] ^= 1
    if case .failure(let failure) = composition.measureBootSetProcess(
      .initProcess, continuation: &continuation, port: &port)
    {
      #expect(failure == .bootSetProcessPathMutated(.initProcess))
    } else {
      Issue.record("a mutated canonical measurement path reached measurement")
    }
    #expect(
      port.codes.isEmpty && !continuation.stopped
        && !composition.bootSetProcessMeasured(.initProcess))

    bootSet.bytes[pathOffset] ^= 1
    guard case .success = composition.measureBootSetProcess(
      .initProcess, continuation: &continuation, port: &port)
    else {
      Issue.record("the restored measured process was refused")
      return
    }
    #expect(composition.bootSetProcessMeasured(.initProcess) && port.consumed == [5, 6, 7])

    let registers = DiceRuntimeRegisters()
    let secureScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 4)
    defer { secureScratch.deallocate() }
    guard var mailbox = SecureElementMailbox(
      registers: registers, scratch: secureScratch, pollLimit: 8)
    else {
      Issue.record("secure-element model absent")
      return
    }
    let manager = inventory.deviceKitManager
    let managerPayload = Int(manager.offset)
    let managerPath = Int(manager.pathOffset)
    bootSet.bytes[managerPayload] ^= 1
    if case .failure(let failure) = composition.measureBootSetProcess(
      .deviceKitManager, continuation: &continuation, secureElement: &mailbox)
    {
      #expect(failure == .bootSetProcessPayloadMutated(.deviceKitManager))
    } else {
      Issue.record("a mutated DeviceKit payload reached DICE measurement")
    }
    #expect(
      registers.commands.isEmpty && !continuation.stopped
        && !composition.bootSetProcessMeasured(.deviceKitManager))

    bootSet.bytes[managerPayload] ^= 1
    bootSet.bytes[managerPath] ^= 1
    if case .failure(let failure) = composition.measureBootSetProcess(
      .deviceKitManager, continuation: &continuation, secureElement: &mailbox)
    {
      #expect(failure == .bootSetProcessPathMutated(.deviceKitManager))
    } else {
      Issue.record("a mutated DeviceKit path reached DICE measurement")
    }
    #expect(
      registers.commands.isEmpty && !continuation.stopped
        && !composition.bootSetProcessMeasured(.deviceKitManager))

    bootSet.bytes[managerPath] ^= 1
    if case .failure(let failure) = composition.measureBootSetProcess(
      .deviceKitManager, continuation: &continuation, secureElement: &mailbox)
    {
      #expect(failure == .diceMeasurementAuthorityAbsent)
    } else {
      Issue.record("DICE measurement proceeded on a TPM-admitted composition")
    }
    #expect(
      registers.commands.isEmpty && !continuation.stopped
        && !composition.bootSetProcessMeasured(.deviceKitManager))
  }
}

@available(macOS 26, *)
@Test func diceRuntimeMeasurementTracksCompositionChainExactly() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  var composition = EarlyBootComposition()
  var memory = [UInt8](repeating: 0, count: fixture.log.count + 8192)
  let bootSet = CompositionWritableBootSet(fixture: fixture)
  let registers = DiceRuntimeRegisters()
  let secureScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 4)
  defer { secureScratch.deallocate() }
  guard let initialMailbox = SecureElementMailbox(
    registers: registers, scratch: secureScratch, pollLimit: 8)
  else {
    Issue.record("secure-element model absent")
    return
  }
  let mailbox = SecureElementMailboxBox(initialMailbox)
  var initial = [UInt8](repeating: 3, count: 81)
  let initialDerived = initial.withUnsafeMutableBytes {
    mailbox.mailbox.derive(UnsafeRawBufferPointer($0))
  }
  try #require(initialDerived)

  try memory.withUnsafeMutableBytes { buffer in
    var continuation = try establishedDiceHeapAndContinuation(
      fixture, &composition, scratch: scratch, continuationMemory: buffer,
      secureElement: mailbox, measuredBootSet: UnsafeRawBufferPointer(bootSet.bytes))

    guard case .success = composition.measureBootSetProcess(
      .initProcess, continuation: &continuation, secureElement: &mailbox.mailbox)
    else {
      Issue.record("DICE-admitted init measurement refused")
      return
    }
    #expect(
      composition.bootSetProcessMeasured(.initProcess)
        && registers.derivations == 2 && registers.commands == [2, 4, 4, 4, 2, 4])

    var port = CompositionProcessMeasurementPort()
    if case .failure(let failure) = composition.measureBootSetProcess(
      .deviceKitManager, continuation: &continuation, port: &port)
    {
      #expect(failure == .tpmMeasurementOnDiceMachine)
    } else {
      Issue.record("a TPM measurement proceeded on a DICE-admitted composition")
    }
    #expect(port.codes.isEmpty && !composition.bootSetProcessMeasured(.deviceKitManager))

    var foreign = [UInt8](repeating: 9, count: 65)
    let foreignDerived = foreign.withUnsafeMutableBytes {
      mailbox.mailbox.derive(UnsafeRawBufferPointer($0))
    }
    try #require(foreignDerived)
    if case .failure(let failure) = composition.measureBootSetProcess(
      .deviceKitManager, continuation: &continuation, secureElement: &mailbox.mailbox)
    {
      #expect(failure == .diceMeasurementChainDiverged)
    } else {
      Issue.record("an unrecorded secure-element derivation was adopted by composition")
    }
    #expect(
      registers.derivations == 3 && registers.commands == [2, 4, 4, 4, 2, 4, 2, 4]
        && !continuation.stopped && !composition.bootSetProcessMeasured(.deviceKitManager))
  }
}

@available(macOS 26, *)
@Test func bootSetSystemRootMeasurementUsesInventoryRootAndCanonicalLabelExactlyOnce() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  var composition = EarlyBootComposition()
  var memory = [UInt8](repeating: 0, count: fixture.log.count + 8192)
  try memory.withUnsafeMutableBytes { buffer in
    var continuation = try establishedHeapAndContinuation(
      fixture, &composition, scratch: scratch, continuationMemory: buffer)
    var port = CompositionRootMeasurementPort()
    var observed = InlineArray<32, UInt8>(repeating: 0)
    observed[0] = 1

    guard case .success = composition.measureBootSetSystemSnapshotRoot(
      observed: observed, continuation: &continuation, port: &port)
    else {
      Issue.record("boot-set system-root measurement refused")
      return
    }
    let labelText = Array("Tarwin system snapshot".utf8)
    let used = continuation.usedBytes
    let label = (0..<labelText.count).map {
      continuation.byteAt(used - UInt64(labelText.count) + UInt64($0))
    }
    let commandCount = port.commands.count
    var secondFailure: EarlyBootCompositionFailure?
    if case .failure(let exact) = composition.measureBootSetSystemSnapshotRoot(
      observed: observed, continuation: &continuation, port: &port)
    { secondFailure = exact }
    #expect(
      composition.bootSetSystemRootMeasured && port.extendedDigests.first == [UInt8(1)] + [UInt8](repeating: 0, count: 31)
        && label == labelText.map { Optional.some($0) }
        && secondFailure == .bootSetSystemRootAlreadyMeasured
        && port.commands.count == commandCount && !continuation.stopped)
  }
}

@available(macOS 26, *)
@Test func bootSetSystemRootMismatchAndCapacityFailureArePreflighted() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  var composition = EarlyBootComposition()
  var memory = [UInt8](repeating: 0, count: fixture.log.count + 8192)
  try memory.withUnsafeMutableBytes { buffer in
    var continuation = try establishedHeapAndContinuation(
      fixture, &composition, scratch: scratch, continuationMemory: buffer)
    var port = CompositionRootMeasurementPort()
    var wrong = InlineArray<32, UInt8>(repeating: 0)
    wrong[0] = 2
    var mismatch: EarlyBootCompositionFailure?
    if case .failure(let exact) = composition.measureBootSetSystemSnapshotRoot(
      observed: wrong, continuation: &continuation, port: &port)
    { mismatch = exact }
    #expect(
      mismatch == .bootSetSystemRootMismatch(firstDifference: 0)
        && port.commands.isEmpty && !continuation.stopped
        && !composition.bootSetSystemRootMeasured)
  }

  let smallScratch = CompositionACPIInventoryScratch()
  var smallComposition = EarlyBootComposition()
  var smallMemory = [UInt8](repeating: 0, count: fixture.log.count + 71)
  try smallMemory.withUnsafeMutableBytes { buffer in
    var continuation = try establishedHeapAndContinuation(
      fixture, &smallComposition, scratch: smallScratch, continuationMemory: buffer)
    var port = CompositionRootMeasurementPort()
    var observed = InlineArray<32, UInt8>(repeating: 0)
    observed[0] = 1
    var insufficientCapacity = false
    if case .failure(let exact) = smallComposition.measureBootSetSystemSnapshotRoot(
      observed: observed, continuation: &continuation, port: &port),
      case .bootSetSystemRootMeasurementGeometry(
        .insufficientLogCapacity(required: _, available: _)) = exact
    { insufficientCapacity = true }
    #expect(
      insufficientCapacity && port.commands.isEmpty && !continuation.stopped
        && !smallComposition.bootSetSystemRootMeasured)
  }
}

@available(macOS 26, *)
@Test func softRebootMeasurementUsesCanonicalLabelAndExactBootSetDigestExactlyOnce() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  var composition = EarlyBootComposition()
  var memory = [UInt8](repeating: 0, count: fixture.log.count + 8192)
  try memory.withUnsafeMutableBytes { buffer in
    var continuation = try establishedHeapAndContinuation(
      fixture, &composition, scratch: scratch, continuationMemory: buffer)
    var port = CompositionRootMeasurementPort()
    var archive = (0..<513).map { UInt8(truncatingIfNeeded: $0 * 37 + 11) }
    try archive.withUnsafeBytes { bytes in
      guard case .success = composition.measureSoftRebootBootSet(
        archive: bytes, continuation: &continuation, port: &port)
      else {
        Issue.record("soft-reboot boot-set measurement refused")
        return
      }
      let expectedDigest = try #require(bootMeasurementSHA256(bytes))
      #expect(
        composition.softRebootBootSetMeasured
          && port.extendedDigests.first == (0..<32).map { expectedDigest[$0] })

      let labelText = Array("Tarwin soft reboot boot set".utf8)
      let used = continuation.usedBytes
      let label = (0..<labelText.count).map {
        continuation.byteAt(used - UInt64(labelText.count) + UInt64($0))
      }
      // Runtime root events use the continuation's single-SHA-256-bank form:
      // PCR/type/count header, the 2+32-byte SHA-256 digest entry and a
      // four-byte payload length before the label.
      let eventBytes = 12 + 34 + 4 + labelText.count
      let eventStart = used - UInt64(eventBytes)
      let pcrBytes = (0..<4).map { continuation.byteAt(eventStart + UInt64($0)) }
      #expect(label == labelText.map { Optional.some($0) })
      #expect(pcrBytes == [Optional.some(12), Optional.some(0), Optional.some(0), Optional.some(0)])
      let commandCount = port.commands.count
      var secondFailure: EarlyBootCompositionFailure?
      if case .failure(let exact) = composition.measureSoftRebootBootSet(
        archive: bytes, continuation: &continuation, port: &port)
      { secondFailure = exact }
      #expect(
        secondFailure == .softRebootBootSetAlreadyMeasured
          && port.commands.count == commandCount && !continuation.stopped)
    }
  }
}

@available(macOS 26, *)
@Test func softRebootMeasurementGeometryIsPreflightedWithoutTouchingTheMachine() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  var composition = EarlyBootComposition()
  var memory = [UInt8](repeating: 0, count: fixture.log.count + 8192)
  try memory.withUnsafeMutableBytes { buffer in
    var continuation = try establishedHeapAndContinuation(
      fixture, &composition, scratch: scratch, continuationMemory: buffer)
    var port = CompositionRootMeasurementPort()

    var empty: [UInt8] = []
    empty.withUnsafeBytes { bytes in
      var failure: EarlyBootCompositionFailure?
      if case .failure(let exact) = composition.measureSoftRebootBootSet(
        archive: bytes, continuation: &continuation, port: &port)
      { failure = exact }
      #expect(failure == .softRebootMeasurementGeometry(.invalidArchive))
    }

    let overlapping = UnsafeRawBufferPointer(
      start: try #require(buffer.baseAddress), count: 128)
    var overlapFailure: EarlyBootCompositionFailure?
    if case .failure(let exact) = composition.measureSoftRebootBootSet(
      archive: overlapping, continuation: &continuation, port: &port)
    { overlapFailure = exact }
    #expect(overlapFailure == .softRebootMeasurementGeometry(.archiveOverlapsLog))
    #expect(
      port.commands.isEmpty && !continuation.stopped
        && !composition.softRebootBootSetMeasured)
  }

  let smallScratch = CompositionACPIInventoryScratch()
  var smallComposition = EarlyBootComposition()
  var smallMemory = [UInt8](repeating: 0, count: fixture.log.count + 72)
  try smallMemory.withUnsafeMutableBytes { buffer in
    var continuation = try establishedHeapAndContinuation(
      fixture, &smallComposition, scratch: smallScratch, continuationMemory: buffer)
    var port = CompositionRootMeasurementPort()
    var archive = [UInt8](repeating: 7, count: 256)
    archive.withUnsafeBytes { bytes in
      var insufficientCapacity = false
      if case .failure(let exact) = smallComposition.measureSoftRebootBootSet(
        archive: bytes, continuation: &continuation, port: &port),
        case .softRebootMeasurementGeometry(
          .insufficientLogCapacity(required: _, available: _)) = exact
      { insufficientCapacity = true }
      #expect(
        insufficientCapacity && port.commands.isEmpty && !continuation.stopped
          && !smallComposition.softRebootBootSetMeasured)
    }
  }
}

@available(macOS 26, *)
@Test func softRebootMeasurementMachineFailureIsTerminalUncertainty() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  var composition = EarlyBootComposition()
  var memory = [UInt8](repeating: 0, count: fixture.log.count + 8192)
  try memory.withUnsafeMutableBytes { buffer in
    var continuation = try establishedHeapAndContinuation(
      fixture, &composition, scratch: scratch, continuationMemory: buffer)
    var port = CompositionRootMeasurementPort()
    port.failExtend = true
    let archive = [UInt8](repeating: 3, count: 128)
    archive.withUnsafeBytes { bytes in
      var failure: EarlyBootCompositionFailure?
      if case .failure(let exact) = composition.measureSoftRebootBootSet(
        archive: bytes, continuation: &continuation, port: &port)
      { failure = exact }
      #expect(
        failure == .softRebootMeasurementFailed && continuation.stopped
          && !composition.softRebootBootSetMeasured)
    }
  }
}

@available(macOS 26, *)
@Test func bootSetProcessMeasurementCapacityFailureIsPreflightedWithoutStoppingTheLog() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  var composition = EarlyBootComposition()
  var memory = [UInt8](repeating: 0, count: fixture.log.count + 51)
  try memory.withUnsafeMutableBytes { buffer in
    var continuation = try establishedHeapAndContinuation(
      fixture, &composition, scratch: scratch, continuationMemory: buffer)
    var port = CompositionProcessMeasurementPort()
    if case .failure(let failure) = composition.measureBootSetProcess(
      .initProcess, continuation: &continuation, port: &port)
    {
      guard case .bootSetProcessMeasurementGeometry(
        .insufficientLogCapacity(required: _, available: _)) = failure
      else {
        Issue.record("capacity refusal was not exact preflight evidence: \(failure)")
        return
      }
    } else {
      Issue.record("an event without continuation capacity reached the machine")
    }
    #expect(port.codes.isEmpty && !continuation.stopped)
  }
}

@available(macOS 26, *)
@Test func bootSetProcessMeasurementRefusesPreheapAndBadDriverGeometryWithoutTouchingTheMachine() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(admitCompositionMeasuredBoot(fixture, into: &composition) == nil)
  var memory = [UInt8](repeating: 0, count: fixture.log.count + 256)
  try memory.withUnsafeMutableBytes { buffer in
    var continuation = try composition.admitMeasuredBootLogContinuation(into: buffer).get()
    var port = CompositionProcessMeasurementPort()
    if case .failure(let failure) = composition.measureBootSetProcess(
      .initProcess, continuation: &continuation, port: &port)
    {
      #expect(failure == .bootSetProcessMeasurementBeforeHeapEstablished)
    } else {
      Issue.record("a pre-heap process measurement reached the machine")
    }
    #expect(port.codes.isEmpty && !continuation.stopped)
  }
}

@Test func processorInventoryScratchCannotOverwriteAdmittedStartupState() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  guard var composition = x64PublicationReadyComposition(fixture: fixture, scratch: scratch) else {
    Issue.record("x64 publication composition did not prepare")
    return
  }
  var startupStates = [UInt8](repeating: 0, count: 128)
  var startupAdmitted = false
  compositionInventory().withUnsafeBufferPointer { processors in
    startupStates.withUnsafeMutableBufferPointer { states in
      if case .success = composition.admitStartupController(
        family: .x64, transport: .x64InitSipiSipi, processors: processors, states: states,
        bootHardwareID: 11)
      { startupAdmitted = true }
    }
  }
  try #require(startupAdmitted)

  var failure: EarlyBootCompositionFailure?
  startupStates.withUnsafeMutableBufferPointer { states in
    guard let base = states.baseAddress else { return }
    let overlapping = UnsafeMutableBufferPointer<FirmwareProcessor>(
      start: UnsafeMutableRawPointer(base).assumingMemoryBound(to: FirmwareProcessor.self),
      count: 4)
    fixture.map.withUnsafeBytes { map in
      if case .failure(let exact) = composition.admitDeviceTreeProcessorInventory(
        compositionDeviceTreeMemory(), family: .arm64, into: overlapping,
        map: map, at: fixture.mapAddress)
      { failure = exact }
    }
  }
  #expect(
    failure == .processorInventoryScratchOverlapsStartupState
      && composition.admittedDeviceTreeProcessorCount == nil && startupStates[0] == 0)
}

@Test func processorInventoryScratchCannotOverwriteAdmittedCapabilityState() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  guard var composition = x64PublicationReadyComposition(fixture: fixture, scratch: scratch) else {
    Issue.record("x64 publication composition did not prepare")
    return
  }
  var capabilityStates = [UInt8](repeating: 0, count: 128)
  var capabilityAdmitted = false
  capabilityStates.withUnsafeMutableBufferPointer { states in
    capabilityAdmitted = compositionCapabilityReduction(&composition, population: 2, states: states) != nil
  }
  try #require(capabilityAdmitted)

  var failure: EarlyBootCompositionFailure?
  capabilityStates.withUnsafeMutableBufferPointer { states in
    guard let base = states.baseAddress else { return }
    let overlapping = UnsafeMutableBufferPointer<FirmwareProcessor>(
      start: UnsafeMutableRawPointer(base).assumingMemoryBound(to: FirmwareProcessor.self),
      count: 4)
    fixture.map.withUnsafeBytes { map in
      if case .failure(let exact) = composition.admitDeviceTreeProcessorInventory(
        compositionDeviceTreeMemory(), family: .arm64, into: overlapping,
        map: map, at: fixture.mapAddress)
      { failure = exact }
    }
  }
  #expect(
    failure == .processorInventoryScratchOverlapsCapabilityState
      && composition.admittedDeviceTreeProcessorCount == nil && capabilityStates[0] == 0)
}

@Test func processorInventoryScratchCannotOverwritePublishedProcessors() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  guard var composition = x64PublicationReadyComposition(fixture: fixture, scratch: scratch) else {
    Issue.record("x64 publication composition did not prepare")
    return
  }
  var startupStates = [UInt8](repeating: 0, count: 128)
  var publication = blankCompositionPublication(16)
  try #require(
    publishCompositionPopulation(&composition, states: &startupStates, publication: &publication) == nil)
  try #require(composition.publishedProcessorCount == 2)

  var failure: EarlyBootCompositionFailure?
  publication.withUnsafeMutableBufferPointer { output in
    guard let base = output.baseAddress else { return }
    let overlapping = UnsafeMutableBufferPointer<FirmwareProcessor>(
      start: UnsafeMutableRawPointer(base).assumingMemoryBound(to: FirmwareProcessor.self),
      count: 4)
    fixture.map.withUnsafeBytes { map in
      if case .failure(let exact) = composition.admitDeviceTreeProcessorInventory(
        compositionDeviceTreeMemory(), family: .arm64, into: overlapping,
        map: map, at: fixture.mapAddress)
      { failure = exact }
    }
  }
  #expect(
    failure == .processorInventoryScratchOverlapsProcessorPublication
      && composition.admittedDeviceTreeProcessorCount == nil && publication[0].hardwareID == 11
      && publication[1].hardwareID == 22)
}

@Test func processorPublicationCannotOverwriteAdmittedCapabilityState() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  guard var composition = x64PublicationReadyComposition(fixture: fixture, scratch: scratch) else {
    Issue.record("x64 publication composition did not prepare")
    return
  }
  var capabilityStates = [UInt8](repeating: 0, count: 128)
  var capabilityAdmitted = false
  capabilityStates.withUnsafeMutableBufferPointer { states in
    capabilityAdmitted = compositionCapabilityReduction(&composition, population: 2, states: states) != nil
  }
  try #require(capabilityAdmitted)
  capabilityStates[0] = 0x5a

  var startupStates = [UInt8](repeating: 0, count: 128)
  var failure: EarlyBootCompositionFailure?
  capabilityStates.withUnsafeMutableBufferPointer { states in
    guard let base = states.baseAddress else { return }
    let overlapping = UnsafeMutableBufferPointer<PublishedCPU>(
      start: UnsafeMutableRawPointer(base).assumingMemoryBound(to: PublishedCPU.self),
      count: 2)
    enteredControllerUsingRawPublication(
      compositionInventory(), states: &startupStates, publication: overlapping)
    { controller in
      if case .failure(let exact) = composition.publishProcessorPopulation(
        controller: controller, into: overlapping)
      { failure = exact }
    }
  }
  #expect(
    failure == .processorPublicationScratchOverlapsCapabilityState
      && composition.publishedProcessorCount == nil && capabilityStates[0] == 0x5a)
}

@Test func capabilityStateCannotOverwritePublishedProcessors() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  guard var composition = x64PublicationReadyComposition(fixture: fixture, scratch: scratch) else {
    Issue.record("x64 publication composition did not prepare")
    return
  }
  var startupStates = [UInt8](repeating: 0, count: 128)
  var publication = blankCompositionPublication(16)
  try #require(
    publishCompositionPopulation(&composition, states: &startupStates, publication: &publication) == nil)
  try #require(composition.publishedProcessorCount == 2)

  var failure: EarlyBootCompositionFailure?
  publication.withUnsafeMutableBufferPointer { output in
    guard let base = output.baseAddress else { return }
    let overlapping = UnsafeMutableBufferPointer<UInt8>(
      start: UnsafeMutableRawPointer(base).assumingMemoryBound(to: UInt8.self), count: 2)
    let result: Result<ProcessorCapabilityReduction<BitsetCapabilityEvidence>, EarlyBootCompositionFailure> =
      composition.admitCapabilityReduction(population: 2, states: overlapping)
    if case .failure(let exact) = result { failure = exact }
  }
  #expect(
    failure == .capabilityStateOverlapsProcessorPublication
      && publication[0].hardwareID == 11 && publication[1].hardwareID == 22)
}

@Test func measuredBootContinuationCannotOverwritePublishedProcessors() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  guard var composition = x64PublicationReadyComposition(fixture: fixture, scratch: scratch) else {
    Issue.record("x64 publication composition did not prepare")
    return
  }
  try #require(admitCompositionMeasuredBoot(fixture, into: &composition) == nil)
  var startupStates = [UInt8](repeating: 0, count: 128)
  var publication = blankCompositionPublication(64)
  try #require(
    publishCompositionPopulation(&composition, states: &startupStates, publication: &publication) == nil)
  try #require(composition.publishedProcessorCount == 2)

  var failure: EarlyBootCompositionFailure?
  publication.withUnsafeMutableBufferPointer { output in
    guard let base = output.baseAddress else { return }
    let bytes = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(base),
      count: output.count * MemoryLayout<PublishedCPU>.stride)
    if case .failure(let exact) = composition.admitMeasuredBootLogContinuation(into: bytes) {
      failure = exact
    }
  }
  #expect(
    failure == .measuredBootLogContinuationOverlapsProcessorPublication
      && !composition.measuredBootLogContinuationAdmitted && publication[0].hardwareID == 11
      && publication[1].hardwareID == 22)
}

@Test func processorPublicationCannotOverwriteAdmittedStartupState() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  guard var composition = x64PublicationReadyComposition(fixture: fixture, scratch: scratch) else {
    Issue.record("x64 publication composition did not prepare")
    return
  }
  var admittedStates = [UInt8](repeating: 0, count: 128)
  var startupAdmitted = false
  compositionInventory().withUnsafeBufferPointer { processors in
    admittedStates.withUnsafeMutableBufferPointer { states in
      if case .success = composition.admitStartupController(
        family: .x64, transport: .x64InitSipiSipi, processors: processors, states: states,
        bootHardwareID: 11)
      { startupAdmitted = true }
    }
  }
  try #require(startupAdmitted)
  admittedStates[0] = 0x33

  var directStates = [UInt8](repeating: 0, count: 128)
  var failure: EarlyBootCompositionFailure?
  admittedStates.withUnsafeMutableBufferPointer { states in
    guard let base = states.baseAddress else { return }
    let overlapping = UnsafeMutableBufferPointer<PublishedCPU>(
      start: UnsafeMutableRawPointer(base).assumingMemoryBound(to: PublishedCPU.self),
      count: 2)
    enteredControllerUsingRawPublication(
      compositionInventory(), states: &directStates, publication: overlapping)
    { controller in
      if case .failure(let exact) = composition.publishProcessorPopulation(
        controller: controller, into: overlapping)
      { failure = exact }
    }
  }
  #expect(
    failure == .processorPublicationScratchOverlapsStartupState
      && composition.publishedProcessorCount == nil && admittedStates[0] == 0x33)
}

@Test func processorPublicationSpareCapacityRemainsCallerScratch() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionACPIInventoryScratch()
  guard var composition = x64PublicationReadyComposition(fixture: fixture, scratch: scratch) else {
    Issue.record("x64 publication composition did not prepare")
    return
  }
  var startupStates = [UInt8](repeating: 0, count: 128)
  var publication = blankCompositionPublication(16)
  try #require(
    publishCompositionPopulation(&composition, states: &startupStates, publication: &publication) == nil)
  try #require(composition.publishedProcessorCount == 2)

  var admitted = false
  publication.withUnsafeMutableBufferPointer { output in
    guard let base = output.baseAddress else { return }
    let spare = UnsafeMutableBufferPointer<FirmwareProcessor>(
      start: UnsafeMutableRawPointer(base.advanced(by: 2))
        .assumingMemoryBound(to: FirmwareProcessor.self),
      count: 4)
    fixture.map.withUnsafeBytes { map in
      if case .success = composition.admitDeviceTreeProcessorInventory(
        compositionDeviceTreeMemory(), family: .arm64, into: spare,
        map: map, at: fixture.mapAddress)
      { admitted = true }
    }
  }
  #expect(
    admitted && composition.admittedDeviceTreeProcessorCount == 2
      && publication[0].hardwareID == 11 && publication[1].hardwareID == 22)
}

private final class CompositionCRBOrdering: TPMCRBMemoryOrdering {
  var commandOrders = 0
  var responseOrders = 0

  func orderCommandWrites() { commandOrders += 1 }
  func orderResponseReads() { responseOrders += 1 }
}

private func admitCompositionCRBInterface(
  fixture: CompositionFixture, memory: HostBytes,
  into composition: inout EarlyBootComposition
) -> EarlyBootCompositionFailure? {
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitACPITPM2Interface(
      memory, map: map, at: fixture.mapAddress)
    { return failure }
    return nil
  }
}

@Test func tpmCRBControlAdmissionBindsTheExactContiguousApertureOnce() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let memory = compositionACPIMemory(includeTPM2: true)
  try #require(admitCompositionCRBInterface(fixture: fixture, memory: memory, into: &composition) == nil)
  fixture.map.withUnsafeBytes { map in
    switch composition.admitTPMCRBControlSurface(map: map, at: fixture.mapAddress) {
    case .success(let admission):
      #expect(admission.controlAreaAddress == 0x70000)
      #expect(admission.localityWindowAddress == 0x6ffc0)
      #expect(admission.registerWindowBytes == TPMCRBControlSurfaceShape.registerWindowBytes)
    case .failure(let failure):
      Issue.record("valid CRB control evidence was refused: \(failure)")
    }
    #expect(composition.tpmCRBControlAdmissionConsumed)
    if case .failure(let failure) = composition.admitTPMCRBControlSurface(
      map: map, at: fixture.mapAddress)
    {
      #expect(failure == .tpmCRBControlAlreadyAdmitted)
    } else {
      Issue.record("the machine's CRB control authority was issued twice")
    }
  }
}

@Test func tpmCRBControlAdmissionRequiresTheCompleteTPM2EvidenceFirst() throws {
  var unordered = EarlyBootComposition()
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = unordered.admitTPMCRBControlSurface(
      map: map, at: fixture.mapAddress)
    {
      #expect(failure == .ordering(.handoffNotAdmitted))
    } else {
      Issue.record("CRB admission preceded the immutable handoff")
    }
  }

  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitTPMCRBControlSurface(
      map: map, at: fixture.mapAddress)
    {
      #expect(failure == .tpmCRBBeforeACPITPM2)
    } else {
      Issue.record("CRB admission invented transport authority without TPM2 evidence")
    }
  }
  #expect(!composition.tpmCRBControlAdmissionConsumed)
}

@Test func tpmCRBControlAdmissionPreservesValidAbsenceAsNoTransport() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let memory = compositionACPIMemory()
  try #require(admitCompositionCRBInterface(fixture: fixture, memory: memory, into: &composition) == nil)
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitTPMCRBControlSurface(
      map: map, at: fixture.mapAddress)
    {
      #expect(failure == .tpmCRBInterfaceAbsent)
    } else {
      Issue.record("a machine with no TPM2 table received CRB authority")
    }
  }
  #expect(!composition.tpmCRBControlAdmissionConsumed)
}

@Test func tpmCRBControlAdmissionRefusesSeparateDoorbellMethodsAndParameters() throws {
  for startMethod in [
    ACPITPM2StartMethod.commandBufferWithStartMethod, .commandBufferWithArmSMC,
    .commandBufferWithPluton, .commandBufferWithArmFFA,
  ] {
    let fixture = compositionFixture(usableRegions: twoUsableRegions())
    var composition = EarlyBootComposition()
    try #require(admitComposition(fixture, into: &composition) == nil)
    let memory = compositionACPIMemory(
      includeTPM2: true, tpm2: compositionTPM2Table(startMethod: startMethod.rawValue))
    try #require(admitCompositionCRBInterface(fixture: fixture, memory: memory, into: &composition) == nil)
    fixture.map.withUnsafeBytes { map in
      if case .failure(let failure) = composition.admitTPMCRBControlSurface(
        map: map, at: fixture.mapAddress)
      {
        #expect(
          failure == .tpmCRBUnsupportedStartMethod(startMethod))
      } else {
        Issue.record("a non-direct CRB start method became register authority")
      }
    }
    #expect(!composition.tpmCRBControlAdmissionConsumed)
  }

  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  var memory = compositionACPIMemory(includeTPM2: true)
  memory.putByte(UInt64(compositionACPITPM2 + 52), value: 1)
  checksumHostACPI(&memory, start: compositionACPITPM2, length: 76, checksumOffset: 9)
  try #require(admitCompositionCRBInterface(fixture: fixture, memory: memory, into: &composition) == nil)
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitTPMCRBControlSurface(
      map: map, at: fixture.mapAddress)
    {
      #expect(failure == .tpmCRBNonzeroMethodParameters)
    } else {
      Issue.record("method parameters were silently ignored by direct CRB admission")
    }
  }
}

@Test func tpmCRBControlApertureMustBeACompleteMemoryMapHole() throws {
  let overlapping = PhysicalRegion(base: 0x6f000, length: 0x2000, kind: 1, attributes: 0)
  let fixture = compositionFixture(usableRegions: twoUsableRegions(), extraRegions: [overlapping])
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let memory = compositionACPIMemory(includeTPM2: true)
  try #require(admitCompositionCRBInterface(fixture: fixture, memory: memory, into: &composition) == nil)
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitTPMCRBControlSurface(
      map: map, at: fixture.mapAddress)
    {
      if case .tpmCRBControlOwnership(.registerApertureOverlapsMemoryMap(entryIndex: _)) = failure {
        // The exact ownership case is the behavioral assertion.
      } else {
        Issue.record("CRB aperture overlap named the wrong evidence: \(failure)")
      }
    } else {
      Issue.record("a CRB register aperture overlapping memory became device authority")
    }
  }
  #expect(!composition.tpmCRBControlAdmissionConsumed)
}

@Test func tpmCRBControlAdmissionRejectsAMisalignedControlArea() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let memory = compositionACPIMemory(
    includeTPM2: true, tpm2: compositionTPM2Table(controlAddress: 0x70004))
  try #require(admitCompositionCRBInterface(fixture: fixture, memory: memory, into: &composition) == nil)
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitTPMCRBControlSurface(
      map: map, at: fixture.mapAddress)
    {
      #expect(failure == .malformedTPMCRBControlArea(address: 0x70004))
    } else {
      Issue.record("a misaligned CRB control area became register authority")
    }
  }
}

@Test func tpmCRBMemoryMappedRegistersUseTheAdmittedApertureAndOrderingHooks() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let memory = compositionACPIMemory(includeTPM2: true)
  try #require(admitCompositionCRBInterface(fixture: fixture, memory: memory, into: &composition) == nil)
  fixture.map.withUnsafeBytes { map in
    switch composition.admitTPMCRBControlSurface(map: map, at: fixture.mapAddress) {
    case .success(let admission):
      let aperture = UnsafeMutableRawBufferPointer.allocate(byteCount: 0x100, alignment: 16)
      defer { aperture.deallocate() }
      for index in 0..<aperture.count { aperture[index] = 0 }
      guard let localityBase = aperture.baseAddress else {
        Issue.record("test register allocation had no base")
        return
      }
      let controlBase = localityBase + 0x40
      let ordering = CompositionCRBOrdering()
      guard var registers = TPMCRBMemoryMappedRegisters(
        localityBaseAddress: UInt(bitPattern: localityBase),
        controlBaseAddress: UInt(bitPattern: controlBase),
        admission: admission,
        ordering: ordering)
      else {
        Issue.record("admitted CRB token did not create register access")
        return
      }

      aperture[0] = 0x82
      #expect(registers.localityState() == 0x82)
      registers.setControlStart(TPMCRBBits.controlStartInvoke)
      #expect(aperture[0x40 + Int(TPMCRBLayout.controlStart)] == 1)
      aperture[0x40 + Int(TPMCRBLayout.controlCommandAddressLow)] = 0x78
      aperture[0x40 + Int(TPMCRBLayout.controlCommandAddressLow) + 1] = 0x56
      aperture[0x40 + Int(TPMCRBLayout.controlCommandAddressHigh)] = 0x12
      #expect(registers.commandAddress() == 0x120000_5678)
      aperture[0x40 + Int(TPMCRBLayout.controlResponseAddress)] = 0xbc
      aperture[0x40 + Int(TPMCRBLayout.controlResponseAddress) + 1] = 0x9a
      aperture[0x40 + Int(TPMCRBLayout.controlResponseAddress) + 4] = 0x34
      #expect(registers.responseAddress() == 0x340000_9abc)
      registers.orderCommandWrites()
      registers.orderResponseReads()
      #expect(ordering.commandOrders == 1 && ordering.responseOrders == 1)
    case .failure(let failure):
      Issue.record("valid CRB control evidence was refused: \(failure)")
    }
  }
}

@Test func largeMemoryMapTPMCRBControlAdmissionBenchmark() throws {
  // The aperture proof is one linear ownership pass over the immutable map.
  // Exact-once admission requires a fresh composition per pass; success is
  // the behavioral assertion and the printed duration is the scale evidence.
  let filler = (0..<4096).map {
    PhysicalRegion(
      base: 0x0200_0000 + UInt64($0) * 0x1000, length: 0x1000, kind: 1, attributes: 0)
  }
  let fixture = compositionFixture(
    usableRegions: twoUsableRegions(), extraRegions: filler, mapStreamBase: 0x80000)
  let memory = compositionACPIMemory(
    includeTPM2: true, tpm2: compositionTPM2Table(controlAddress: 0x4000_0000))
  let clock = ContinuousClock()
  var completed = 0
  let elapsed = clock.measure {
    for _ in 0..<4 {
      var composition = EarlyBootComposition()
      guard admitComposition(fixture, into: &composition) == nil,
        admitCompositionCRBInterface(fixture: fixture, memory: memory, into: &composition) == nil
      else { continue }
      fixture.map.withUnsafeBytes { map in
        if case .success = composition.admitTPMCRBControlSurface(
          map: map, at: fixture.mapAddress)
        { completed += 1 }
      }
    }
  }
  #expect(completed == 4)
  print("large memory-map CRB control admission, 4 passes: \(elapsed)")
}

// MARK: - TIS/FIFO control-surface composition

private func compositionMemoryMappedTPM2Table(platformClass: UInt16 = 0) -> [UInt8] {
  var table = compositionTPM2Table(startMethod: 6, controlAddress: 0)
  putLE(&table, at: 36, value: UInt64(platformClass), width: 2)
  table[9] = 0
  var sum: UInt8 = 0
  for byte in table { sum &+= byte }
  table[9] = 0 &- sum
  return table
}

private func admitCompositionFIFOInterface(
  fixture: CompositionFixture, memory: HostBytes,
  into composition: inout EarlyBootComposition
) -> EarlyBootCompositionFailure? {
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitACPITPM2Interface(
      memory, map: map, at: fixture.mapAddress)
    { return failure }
    return nil
  }
}

@Test func tpmFIFOControlAdmissionBindsTheFixedPCApertureOnce() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let memory = compositionACPIMemory(
    includeTPM2: true, tpm2: compositionMemoryMappedTPM2Table())
  try #require(admitCompositionFIFOInterface(fixture: fixture, memory: memory, into: &composition) == nil)
  fixture.map.withUnsafeBytes { map in
    switch composition.admitTPMFIFOControlSurface(map: map, at: fixture.mapAddress) {
    case .success(let admission):
      #expect(admission.localityWindowAddress == TPMFIFOControlSurfaceShape.pcClientApertureAddress)
      #expect(admission.registerWindowBytes == TPMFIFOControlSurfaceShape.localityWindowBytes)
    case .failure(let failure):
      Issue.record("valid memory-mapped FIFO evidence was refused: \(failure)")
    }
    #expect(composition.tpmFIFOControlAdmissionConsumed)
    if case .failure(let failure) = composition.admitTPMFIFOControlSurface(
      map: map, at: fixture.mapAddress)
    {
      #expect(failure == .tpmFIFOControlAlreadyAdmitted)
    } else {
      Issue.record("the machine's FIFO control authority was issued twice")
    }
  }
}

@Test func tpmFIFOControlAdmissionRequiresTheCompleteTPM2EvidenceFirst() throws {
  var unordered = EarlyBootComposition()
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = unordered.admitTPMFIFOControlSurface(
      map: map, at: fixture.mapAddress)
    {
      #expect(failure == .ordering(.handoffNotAdmitted))
    } else {
      Issue.record("FIFO admission preceded the immutable handoff")
    }
  }

  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitTPMFIFOControlSurface(
      map: map, at: fixture.mapAddress)
    {
      #expect(failure == .tpmFIFOBeforeACPITPM2)
    } else {
      Issue.record("FIFO admission invented transport authority without TPM2 evidence")
    }
  }
  #expect(!composition.tpmFIFOControlAdmissionConsumed)
}

@Test func tpmFIFOControlAdmissionPreservesValidAbsenceAsNoTransport() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let memory = compositionACPIMemory()
  try #require(admitCompositionFIFOInterface(fixture: fixture, memory: memory, into: &composition) == nil)
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitTPMFIFOControlSurface(
      map: map, at: fixture.mapAddress)
    {
      #expect(failure == .tpmFIFOInterfaceAbsent)
    } else {
      Issue.record("a machine with no TPM2 table received FIFO authority")
    }
  }
  #expect(!composition.tpmFIFOControlAdmissionConsumed)
}

@Test func tpmFIFOControlAdmissionRefusesOtherTransportsAndServerPlatformEvidence() throws {
  for startMethod in [
    ACPITPM2StartMethod.commandBuffer, .commandBufferWithStartMethod,
    .commandBufferWithArmSMC, .commandBufferWithPluton, .commandBufferWithArmFFA,
  ] {
    let fixture = compositionFixture(usableRegions: twoUsableRegions())
    var composition = EarlyBootComposition()
    try #require(admitComposition(fixture, into: &composition) == nil)
    let memory = compositionACPIMemory(
      includeTPM2: true, tpm2: compositionTPM2Table(startMethod: startMethod.rawValue))
    try #require(admitCompositionFIFOInterface(fixture: fixture, memory: memory, into: &composition) == nil)
    fixture.map.withUnsafeBytes { map in
      if case .failure(let failure) = composition.admitTPMFIFOControlSurface(
        map: map, at: fixture.mapAddress)
      {
        #expect(failure == .tpmFIFOUnsupportedStartMethod(startMethod))
      } else {
        Issue.record("a non-FIFO start method became fixed register authority")
      }
    }
    #expect(!composition.tpmFIFOControlAdmissionConsumed)
  }

  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let memory = compositionACPIMemory(
    includeTPM2: true, tpm2: compositionMemoryMappedTPM2Table(platformClass: 1))
  try #require(admitCompositionFIFOInterface(fixture: fixture, memory: memory, into: &composition) == nil)
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitTPMFIFOControlSurface(
      map: map, at: fixture.mapAddress)
    {
      #expect(failure == .tpmFIFOUnsupportedPlatformClass(1))
    } else {
      Issue.record("server-platform resource evidence became the fixed client window")
    }
  }
  #expect(!composition.tpmFIFOControlAdmissionConsumed)
}

@Test func tpmFIFOControlApertureMustBeACompleteMemoryMapHole() throws {
  // This region starts at the fifth PC Client locality, outside the locality
  // zero window the transport maps. Ownership still refuses it because the
  // architectural aperture is the complete five-locality device population.
  let overlapping = PhysicalRegion(base: 0xfed4_4000, length: 0x1000, kind: 1, attributes: 0)
  let fixture = compositionFixture(usableRegions: twoUsableRegions(), extraRegions: [overlapping])
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let memory = compositionACPIMemory(
    includeTPM2: true, tpm2: compositionMemoryMappedTPM2Table())
  try #require(admitCompositionFIFOInterface(fixture: fixture, memory: memory, into: &composition) == nil)
  fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitTPMFIFOControlSurface(
      map: map, at: fixture.mapAddress)
    {
      if case .tpmFIFOControlOwnership(.registerApertureOverlapsMemoryMap(entryIndex: _)) = failure {
        // The exact ownership case is the behavioral assertion.
      } else {
        Issue.record("FIFO aperture overlap named the wrong evidence: \(failure)")
      }
    } else {
      Issue.record("a FIFO register aperture overlapping memory became device authority")
    }
  }
  #expect(!composition.tpmFIFOControlAdmissionConsumed)
}

@Test func tpmFIFOMemoryMappedRegistersUseTheAdmittedWindow() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  let memory = compositionACPIMemory(
    includeTPM2: true, tpm2: compositionMemoryMappedTPM2Table())
  try #require(admitCompositionFIFOInterface(fixture: fixture, memory: memory, into: &composition) == nil)
  fixture.map.withUnsafeBytes { map in
    switch composition.admitTPMFIFOControlSurface(map: map, at: fixture.mapAddress) {
    case .success(let admission):
      let window = UnsafeMutableRawBufferPointer.allocate(byteCount: 0x1000, alignment: 16)
      defer { window.deallocate() }
      for index in 0..<window.count { window[index] = 0 }
      guard let base = window.baseAddress else {
        Issue.record("test register allocation had no base")
        return
      }
      guard var registers = TPMFIFOMemoryMappedRegisters(
        baseAddress: UInt(bitPattern: base), admission: admission)
      else {
        Issue.record("admitted FIFO token did not create register access")
        return
      }

      window[Int(TPMFIFOLayout.access)] = 0xa2
      #expect(registers.access() == 0xa2)
      window[Int(TPMFIFOLayout.status)] = 0x41
      window[Int(TPMFIFOLayout.status) + 1] = 0x20
      window[Int(TPMFIFOLayout.status) + 2] = 0x00
      window[Int(TPMFIFOLayout.status) + 3] = 0x80
      #expect(registers.status() == 0x8000_2041)
      registers.setAccess(2)
      #expect(window[Int(TPMFIFOLayout.access)] == 2)
      registers.setStatus(0x40)
      #expect(window[Int(TPMFIFOLayout.status)] == 0x40)
      registers.send(0x5a)
      #expect(window[Int(TPMFIFOLayout.data)] == 0x5a)
      window[Int(TPMFIFOLayout.data)] = 0xc3
      #expect(registers.receive() == 0xc3)
    case .failure(let failure):
      Issue.record("valid memory-mapped FIFO evidence was refused: \(failure)")
    }
  }
}

@Test func largeMemoryMapTPMFIFOControlAdmissionBenchmark() throws {
  // The aperture proof is one linear ownership pass over the immutable map.
  // Exact-once admission requires a fresh composition per pass; success is
  // the behavioral assertion and the printed duration is the scale evidence.
  let filler = (0..<4096).map {
    PhysicalRegion(
      base: 0x0200_0000 + UInt64($0) * 0x1000, length: 0x1000, kind: 1, attributes: 0)
  }
  let fixture = compositionFixture(
    usableRegions: twoUsableRegions(), extraRegions: filler, mapStreamBase: 0x80000)
  let memory = compositionACPIMemory(
    includeTPM2: true, tpm2: compositionMemoryMappedTPM2Table())
  let clock = ContinuousClock()
  var completed = 0
  let elapsed = clock.measure {
    for _ in 0..<4 {
      var composition = EarlyBootComposition()
      guard admitComposition(fixture, into: &composition) == nil,
        admitCompositionFIFOInterface(fixture: fixture, memory: memory, into: &composition) == nil
      else { continue }
      fixture.map.withUnsafeBytes { map in
        if case .success = composition.admitTPMFIFOControlSurface(
          map: map, at: fixture.mapAddress)
        { completed += 1 }
      }
    }
  }
  #expect(completed == 4)
  print("large memory-map FIFO control admission, 4 passes: \(elapsed)")
}

// MARK: - RV64 boot interrupt-file composition

private func compositionRV64CPU(_ id: UInt32) -> BootInventoryTreeNode {
  var node = bootInventoryCPU(id)
  var local = BootInventoryTreeNode(name: "interrupt-controller")
  local.properties = [
    ("compatible", bootInventoryTreeText("riscv,cpu-intc")),
    ("#interrupt-cells", bootInventoryTreeWord(1)),
    ("phandle", bootInventoryTreeWord(100 + id)),
  ]
  node.children.append(local)
  return node
}

private func compositionRV64InterruptTree(
  numIdentities: UInt32? = 255, wiredDomain: Bool = true
) -> [UInt8] {
  var cpus = BootInventoryTreeNode(name: "cpus")
  cpus.properties = [
    ("#address-cells", bootInventoryTreeWord(1)),
    ("#size-cells", bootInventoryTreeWord(0)),
    ("timebase-frequency", bootInventoryTreeWord(10_000_000)),
  ]
  cpus.children = [compositionRV64CPU(0), compositionRV64CPU(1)]

  var file = BootInventoryTreeNode(name: "interrupt-controller@28000000")
  var fileProperties: [(String, [UInt8])] = [
    ("compatible", bootInventoryTreeList(["qemu,imsics", "riscv,imsics"])),
    (
      "interrupts-extended",
      bootInventoryTreeWord(100) + bootInventoryTreeWord(9)
        + bootInventoryTreeWord(101) + bootInventoryTreeWord(9)
    ),
    ("phandle", bootInventoryTreeWord(41)),
  ]
  if let numIdentities {
    fileProperties.append(("riscv,num-ids", bootInventoryTreeWord(numIdentities)))
  }
  file.properties = fileProperties

  var soc = BootInventoryTreeNode(name: "soc")
  soc.children = [file]
  if wiredDomain {
    var domain = BootInventoryTreeNode(name: "interrupt-controller@c000000")
    domain.properties = [
      ("compatible", bootInventoryTreeList(["qemu,aplic", "riscv,aplic"])),
      ("phandle", bootInventoryTreeWord(60)),
      ("msi-parent", bootInventoryTreeWord(41)),
    ]
    soc.children.append(domain)
  }

  var root = BootInventoryTreeNode(name: "")
  root.children = [cpus, soc]
  return bootInventoryFlatten(root)
}

private func admitCompositionRV64KernelEntry(
  _ fixture: CompositionFixture, into composition: inout EarlyBootComposition
) -> EarlyBootCompositionFailure? {
  if case .failure(let failure) = composition.admitRV64KernelEntry(
    evidence: RV64KernelEntryEvidence(
      privilege: .supervisor, satp: 0, sstatus: 0, a0: 0, a1: fixture.blockAddress,
      bootHartID: 0, tbibPhysical: fixture.blockAddress))
  { return failure }
  return nil
}

private func admitCompositionRV64InterruptFile(
  fixture: CompositionFixture, memory: HostBytes,
  into composition: inout EarlyBootComposition
) -> EarlyBootCompositionFailure? {
  return fixture.map.withUnsafeBytes { map in
    if case .failure(let failure) = composition.admitRV64BootInterruptFile(
      memory, map: map, at: fixture.mapAddress)
    { return failure }
    return nil
  }
}

private func compositionRV64ACPIOnlyFixture() -> CompositionFixture {
  var fixture = compositionFixture(usableRegions: twoUsableRegions())
  fixture.info.deviceTree = 0
  fixture.block = (0..<4096).map { bootInfoByte(fixture.info, offset: UInt64($0)) }
  return fixture
}

private func compositionRV64LE(_ value: UInt64, _ count: Int) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: value >> UInt64(8 * $0)) }
}

private func compositionRV64RINTC(_ hart: UInt64) -> [UInt8] {
  [0x18, 36, 1, 0] + compositionRV64LE(1, 4) + compositionRV64LE(hart, 8)
    + compositionRV64LE(hart, 4) + compositionRV64LE(0, 4)
    + compositionRV64LE(0x2800_0000, 8) + compositionRV64LE(0x1000, 4)
}

private func compositionRV64IMSICEntry(identities: UInt16 = 255) -> [UInt8] {
  [0x19, 16, 1, 0] + compositionRV64LE(0, 4) + compositionRV64LE(UInt64(identities), 2)
    + compositionRV64LE(255, 2) + [0, 2, 0, 24]
}

private func compositionRV64APLICEntry(sources: UInt16 = 96) -> [UInt8] {
  [0x1a, 36, 1, 0] + compositionRV64LE(0, 4) + compositionRV64LE(0, 8)
    + compositionRV64LE(0, 2) + compositionRV64LE(UInt64(sources), 2)
    + compositionRV64LE(0, 4) + compositionRV64LE(0xd00_0000, 8)
    + compositionRV64LE(0x8000, 4)
}

@Test func rv64BootInterruptFileAdmissionBindsTheExactTreeWidthExactlyOnce() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  #expect(
    admitCompositionRV64InterruptFile(
      fixture: fixture,
      memory: compositionDeviceTreeMemory(tree: compositionRV64InterruptTree()),
      into: &composition)
      == .rv64BootInterruptFileKernelEntryNotAdmitted)
  try #require(admitCompositionRV64KernelEntry(fixture, into: &composition) == nil)
  let memory = compositionDeviceTreeMemory(tree: compositionRV64InterruptTree())

  try #require(admitCompositionRV64InterruptFile(fixture: fixture, memory: memory, into: &composition) == nil)
  #expect(composition.rv64BootInterruptFile?.bootHardwareID == 0)
  #expect(composition.rv64BootInterruptFile?.interruptLastIdentity == 255)
  #expect(
    admitCompositionRV64InterruptFile(fixture: fixture, memory: memory, into: &composition)
      == .rv64BootInterruptFileAlreadyAdmitted)
}

@Test func rv64BootInterruptFileAdmissionUsesACPIWhenTheTreeIsAbsent() throws {
  let fixture = compositionRV64ACPIOnlyFixture()
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(admitCompositionRV64KernelEntry(fixture, into: &composition) == nil)
  let records = compositionRV64RINTC(0) + compositionRV64IMSICEntry(identities: 2047)
    + compositionRV64APLICEntry()
  let memory = compositionACPIMemory(records: records)

  try #require(admitCompositionRV64InterruptFile(fixture: fixture, memory: memory, into: &composition) == nil)
  #expect(composition.rv64BootInterruptFile?.interruptLastIdentity == 2047)
}

@Test func rv64BootInterruptFileRefusesMissingWidthAndMissingWiredDomain() throws {
  for tree in [
    compositionRV64InterruptTree(numIdentities: nil),
    compositionRV64InterruptTree(numIdentities: 64),
  ] {
    let fixture = compositionFixture(usableRegions: twoUsableRegions())
    var composition = EarlyBootComposition()
    try #require(admitComposition(fixture, into: &composition) == nil)
    try #require(admitCompositionRV64KernelEntry(fixture, into: &composition) == nil)
    #expect(
      admitCompositionRV64InterruptFile(
        fixture: fixture, memory: compositionDeviceTreeMemory(tree: tree), into: &composition)
        == .rv64BootInterruptFileAbsent(bootHardwareID: 0))
    #expect(composition.rv64BootInterruptFile == nil)
  }

  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  var composition = EarlyBootComposition()
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(admitCompositionRV64KernelEntry(fixture, into: &composition) == nil)
  #expect(
    admitCompositionRV64InterruptFile(
      fixture: fixture,
      memory: compositionDeviceTreeMemory(tree: compositionRV64InterruptTree(wiredDomain: false)),
      into: &composition)
      == .rv64BootInterruptWiredDomainAbsent(bootHardwareID: 0))
  #expect(composition.rv64BootInterruptFile == nil)
}

/// Drive an rv64 device-tree machine through every heap prerequisite. The
/// caller keeps `scratch` alive because processor publication deliberately
/// remains bound to the pinned inventory artifact rather than copying it.
private func prepareRV64CompositionForHeap(
  _ fixture: CompositionFixture, scratch: CompositionDeviceTreeInventoryScratch,
  into composition: inout EarlyBootComposition, admitInterruptFile: Bool
) throws {
  try #require(admitComposition(fixture, into: &composition) == nil)
  try #require(admitCompositionRV64KernelEntry(fixture, into: &composition) == nil)
  try #require(admitCompositionMeasuredBoot(fixture, into: &composition) == nil)
  var digestScratch = BootSetBlake3Scratch()
  var bootSetAdmitted = false
  withKernelBootInventoryDriver { drivers in
    if case .success = composition.admitKernelBootSetInventory(
      driverNames: drivers, digestScratch: &digestScratch)
    { bootSetAdmitted = true }
  }
  try #require(bootSetAdmitted)
  try #require(establishCompositionInventory(fixture, into: &composition) == nil)
  let memory = compositionDeviceTreeMemory(tree: compositionRV64InterruptTree())
  try #require(
    admitCompositionRV64TreeInventory(
      fixture: fixture, into: &composition, scratch: scratch, memory: memory) == nil)
  try #require(admitCompositionHSM(into: &composition) == nil)
  try #require(
    publishRV64CompositionPopulation(
      inventory: compositionDeviceTreeInventory(), composition: &composition) == nil)

  var capabilityStates = [UInt8](repeating: 0, count: 2)
  var activated = false
  capabilityStates.withUnsafeMutableBufferPointer { state in
    guard var reduction = compositionCapabilityReduction(
      &composition, population: 2, states: state)
    else { return }
    var features = MachineFeatureWords()
    features.insert(bit: 3)
    for index in 0..<2 {
      guard case .success = reduction.publish(
        inventoryIndex: index,
        evidence: BitsetCapabilityEvidence(
          features: features, physicalAddressBits: 46, virtualAddressBits: 48))
      else { return }
    }
    if case .success = composition.activateMachineSecurity(reduction: reduction) { activated = true }
  }
  try #require(activated)
  var entropyAdmitted = false
  if case .success = composition.admitBootEntropy() { entropyAdmitted = true }
  try #require(entropyAdmitted)
  var seedTaken = false
  if case .success = composition.takeBootEntropySeed() { seedTaken = true }
  try #require(seedTaken)
  if admitInterruptFile {
    try #require(
      admitCompositionRV64InterruptFile(fixture: fixture, memory: memory, into: &composition) == nil)
  }
}

@Test func rv64HeapCannotCompleteWithoutTheBootInterruptFileWidth() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionDeviceTreeInventoryScratch()
  var composition = EarlyBootComposition()
  try prepareRV64CompositionForHeap(
    fixture, scratch: scratch, into: &composition, admitInterruptFile: false)

  var failure: EarlyBootCompositionFailure?
  if case .failure(let exact) = composition.establishHeap(
    allocatorRangeBase: 0xffff_9000_0000_0000, allocatorRangeLength: 64 << 20, pageSize: 4096)
  { failure = exact }
  #expect(
    failure == .rv64BootInterruptFileNotAdmitted && composition.heapLayout == nil
      && !composition.heapEstablished)
}

@Test func rv64HeapCompletesWithTheOwnedBootInterruptFileWidth() throws {
  let fixture = compositionFixture(usableRegions: twoUsableRegions())
  let scratch = CompositionDeviceTreeInventoryScratch()
  var composition = EarlyBootComposition()
  try prepareRV64CompositionForHeap(
    fixture, scratch: scratch, into: &composition, admitInterruptFile: true)

  guard case .success(let layout) = composition.establishHeap(
    allocatorRangeBase: 0xffff_9000_0000_0000, allocatorRangeLength: 64 << 20, pageSize: 4096)
  else { Issue.record("rv64 heap establishment refused"); return }
  #expect(composition.heapEstablished && layout.heapExtent.length == 4 << 20)
  #expect(composition.rv64BootInterruptFile?.interruptLastIdentity == 255)
}

@Test func rv64BootInterruptFileRequiresCompleteFirmwareRootOwnership() throws {
  for usableTail in [false, true] {
    let fixture = partialDeviceTreeOwnershipFixture(usableTail: usableTail)
    var composition = EarlyBootComposition()
    try #require(admitComposition(fixture, into: &composition) == nil)
    try #require(admitCompositionRV64KernelEntry(fixture, into: &composition) == nil)
    let expected: DeviceTreeOwnershipFailure = usableTail ? .deviceTreeInUsableMemory : .uncoveredDeviceTree
    #expect(
      admitCompositionRV64InterruptFile(
        fixture: fixture,
        memory: compositionDeviceTreeMemory(tree: compositionRV64InterruptTree()),
        into: &composition)
        == .rv64BootInterruptDeviceTreeOwnership(expected))
    #expect(composition.rv64BootInterruptFile == nil)
  }

  for usableTail in [false, true] {
    let fixture = partialACPIChainOwnershipFixture(usableTail: usableTail)
    var composition = EarlyBootComposition()
    try #require(admitComposition(fixture, into: &composition) == nil)
    try #require(admitCompositionRV64KernelEntry(fixture, into: &composition) == nil)
    let records = compositionRV64RINTC(0) + compositionRV64IMSICEntry()
      + compositionRV64APLICEntry()
    let expected: ACPIInventoryOwnershipFailure = usableTail ? .xsdtInUsableMemory : .uncoveredXSDT
    #expect(
      admitCompositionRV64InterruptFile(
        fixture: fixture, memory: compositionACPIMemory(records: records), into: &composition)
        == .rv64BootInterruptACPIOwnership(expected))
    #expect(composition.rv64BootInterruptFile == nil)
  }
}
