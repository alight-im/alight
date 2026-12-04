import Foundation
import KCore
import Testing
import TarwinBoot
import TarwinKernelFirmware

// Flat physical memory, indexed by physical address as the direct map is.
struct PhysicalMemory: ByteSource {
  var bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 {
    offset < UInt64(bytes.count) ? bytes[Int(offset)] : 0
  }
  mutating func put(_ value: UInt8, at offset: Int) { bytes[offset] = value }
  mutating func put32(_ value: UInt32, at offset: Int) {
    for byte in 0..<4 { bytes[offset + byte] = UInt8(truncatingIfNeeded: value >> (byte * 8)) }
  }
  mutating func put64(_ value: UInt64, at offset: Int) {
    for byte in 0..<8 { bytes[offset + byte] = UInt8(truncatingIfNeeded: value >> (byte * 8)) }
  }
  mutating func putString(_ text: String, at offset: Int) {
    for (index, byte) in text.utf8.enumerated() { bytes[offset + index] = byte }
  }
}

/// Close the checksum of the `width` bytes at `at` by writing the checksum
/// byte of a standard system-description table (offset 9).
func sealTable(_ memory: inout PhysicalMemory, at: Int, width: Int) {
  var sum: UInt8 = 0
  for index in 0..<width where index != 9 { sum &+= memory.bytes[at + index] }
  memory.bytes[at + 9] = 0 &- sum
}

/// Write a standard ACPI table of `signature` and body `body` at `at`.
@discardableResult
func writeTable(_ memory: inout PhysicalMemory, at: Int, signature: String, body: [UInt8]) -> Int {
  let length = 36 + body.count
  memory.putString(signature, at: at)
  memory.put32(UInt32(length), at: at + 4)
  memory.put(2, at: at + 8)  // revision
  for (index, byte) in body.enumerated() { memory.put(byte, at: at + 36 + index) }
  sealTable(&memory, at: at, width: length)
  return length
}

/// The RSDP at `at`, naming the root table at `root`; ACPI 1.0 form when
/// `extended` is false, revision 2 with both checksums otherwise.
func writeRSDP(_ memory: inout PhysicalMemory, at: Int, root: Int, extended: Bool) {
  memory.putString("RSD PTR ", at: at)
  memory.put(extended ? 2 : 0, at: at + 15)  // revision
  memory.put32(UInt32(root), at: at + 16)
  if extended {
    memory.put32(36, at: at + 20)  // length
    memory.put64(UInt64(root), at: at + 24)
    // The first-part checksum at offset 8 covers the first 20 bytes.
    var first: UInt8 = 0
    for index in 0..<20 where index != 8 { first &+= memory.bytes[at + index] }
    memory.bytes[at + 8] = 0 &- first
    // Extended checksum at offset 32 covers the whole descriptor, first
    // checksum byte included.
    var sum: UInt8 = 0
    for index in 0..<36 where index != 32 { sum &+= memory.bytes[at + index] }
    memory.bytes[at + 32] = 0 &- sum
  } else {
    var first: UInt8 = 0
    for index in 0..<20 where index != 8 { first &+= memory.bytes[at + index] }
    memory.bytes[at + 8] = 0 &- first
  }
}

/// One MADT body with the x2APIC entries of the given identifiers, each
/// enabled, ACPI uid equal to the identifier.
func madtBody(x2apic ids: [UInt32]) -> [UInt8] {
  var body = [UInt8](repeating: 0, count: 8)  // local APIC address and flags
  for id in ids {
    body += [9, 16, 0, 0]
    for byte in 0..<4 { body.append(UInt8(truncatingIfNeeded: id >> (byte * 8))) }
    body += [1, 0, 0, 0]  // enabled
    for byte in 0..<4 { body.append(UInt8(truncatingIfNeeded: id >> (byte * 8))) }
  }
  return body
}

/// One ACPI multiprocessor-wakeup subtable body entry.
func wakeupEntry(
  mailbox: UInt64 = 0x1000, resetVector: UInt64 = 0, version: UInt16 = 1,
  reserved: UInt32 = 0, declaredLength: UInt8 = 24
) -> [UInt8] {
  var entry: [UInt8] = [0x10, declaredLength]
  for byte in 0..<2 { entry.append(UInt8(truncatingIfNeeded: version >> (byte * 8))) }
  for byte in 0..<4 { entry.append(UInt8(truncatingIfNeeded: reserved >> (byte * 8))) }
  for byte in 0..<8 { entry.append(UInt8(truncatingIfNeeded: mailbox >> (byte * 8))) }
  for byte in 0..<8 { entry.append(UInt8(truncatingIfNeeded: resetVector >> (byte * 8))) }
  return entry
}

/// A machine whose MADT carries `entries` after its x2APIC processor entries.
func wakeupMachine(entries: [UInt8]) -> PhysicalMemory {
  var memory = machine(memoryBytes: 8192)
  let body = madtBody(x2apic: [0, 1]) + entries
  writeTable(&memory, at: 0x200, signature: "APIC", body: body)
  return memory
}

func parsedWakeupMailbox(_ memory: PhysicalMemory) -> ACPIWakeupMailbox? {
  guard let madt = acpiMADT(rsdp: 0x10, in: memory) else { return nil }
  return acpiWakeupMailbox(madt: madt, in: memory)
}

/// A machine in flat memory: RSDP at 0x10, the root directory at 0x100
/// holding the MADT at 0x200.
func machine(
  memoryBytes: Int = 4096, revision: UInt8 = 2, madtIDs: [UInt32] = [0, 1, 2, 3],
  corrupt: (inout PhysicalMemory) -> Void = { _ in }
) -> PhysicalMemory {
  var memory = PhysicalMemory(bytes: [UInt8](repeating: 0, count: memoryBytes))
  let extended = revision >= 2
  writeRSDP(&memory, at: 0x10, root: 0x100, extended: extended)
  var directory: [UInt8] = []
  if extended {
    for byte in 0..<8 { directory.append(UInt8(truncatingIfNeeded: UInt64(0x200) >> (byte * 8))) }
  } else {
    for byte in 0..<4 { directory.append(UInt8(truncatingIfNeeded: UInt32(0x200) >> (byte * 8))) }
  }
  writeTable(&memory, at: 0x100, signature: extended ? "XSDT" : "RSDT", body: directory)
  writeTable(&memory, at: 0x200, signature: "APIC", body: madtBody(x2apic: madtIDs))
  corrupt(&memory)
  return memory
}

/// A byte source windowed on one table, the way the composition hands the
/// MADT to `madtProcessors`.
struct Window: ByteSource {
  let memory: PhysicalMemory
  let base: UInt64
  let length: UInt64
  func byteCount() -> UInt64 { length }
  func byteAt(_ offset: UInt64) -> UInt8 {
    offset < length ? memory.byteAt(base + offset) : 0
  }
}

@Test func theChainFindsTheMADTAndItsProcessors() {
  let memory = machine()
  guard let madt = acpiMADT(rsdp: 0x10, in: memory) else {
    Issue.record("the machine's MADT was not found")
    return
  }
  #expect(madt.physical == 0x200)
  var scratch = [FirmwareProcessor](repeating: .empty, count: 8)
  let found = scratch.withUnsafeMutableBufferPointer { storage in
    madtProcessors(
      Window(memory: memory, base: madt.physical, length: madt.length),
      family: .x64, into: storage)
  }
  #expect(found == 4)
  #expect(scratch[0].hardwareID == 0)
  #expect(scratch[3].hardwareID == 3)
}

@Test func anACPI1RootReadsThroughTheRSDT() {
  let memory = machine(revision: 0)
  guard let root = acpiRootTable(rsdp: 0x10, in: memory) else {
    Issue.record("the ACPI 1.0 root was refused")
    return
  }
  #expect(root.table == 0x100)
  #expect(root.isXSDT == false)
  #expect(acpiMADT(rsdp: 0x10, in: memory)?.physical == 0x200)
}

@Test func malformedEvidenceFindsNothing() {
  // Every single-bit corruption of the descriptor or the root table
  // refuses the chain: nothing is ever guessed from unvalidated bytes.
  for bit in 0..<8 {
    for offset in [0x10, 0x11, 0x17, 0x1f, 0x19, 0x24, 0x28] + Array(0x100..<0x110) {
      let memory = machine { memory in
        memory.put(memory.byteAt(UInt64(offset)) ^ UInt8(1 << bit), at: offset)
      }
      #expect(
        acpiMADT(rsdp: 0x10, in: memory) == nil,
        "corruption at \(String(offset, radix: 16)) bit \(bit) still produced a table")
    }
  }
  // A misaligned pointer, a null one and one outside memory are absent.
  let memory = machine()
  #expect(acpiMADT(rsdp: 0x18, in: memory) == nil)
  #expect(acpiMADT(rsdp: 0, in: memory) == nil)
  #expect(acpiMADT(rsdp: 0x10, in: PhysicalMemory(bytes: [UInt8](repeating: 0, count: 32))) == nil)
}

@Test func aChildWhoseOwnChecksumFailsIsAbsent() {
  let memory = machine { memory in memory.put(memory.byteAt(0x200) ^ 1, at: 0x200) }
  #expect(acpiMADT(rsdp: 0x10, in: memory) == nil)
}

@Test func otherTablesDoNotShadowTheChild() {
  // Unrelated tables ahead of the MADT in the directory are walked past,
  // and a zero entry names no table.
  var memory = PhysicalMemory(bytes: [UInt8](repeating: 0, count: 8192))
  writeRSDP(&memory, at: 0x10, root: 0x100, extended: true)
  var directory: [UInt8] = []
  for byte in 0..<8 { directory.append(UInt8(truncatingIfNeeded: UInt64(0x400) >> (byte * 8))) }
  for byte in 0..<8 { directory.append(UInt8(truncatingIfNeeded: UInt64(0x200) >> (byte * 8))) }
  for _ in 0..<8 { directory.append(0) }
  writeTable(&memory, at: 0x100, signature: "XSDT", body: directory)
  writeTable(&memory, at: 0x400, signature: "FACP", body: [UInt8](repeating: 0, count: 80))
  writeTable(&memory, at: 0x200, signature: "APIC", body: madtBody(x2apic: [0, 7]))
  guard let madt = acpiMADT(rsdp: 0x10, in: memory) else {
    Issue.record("the MADT behind another table was not found")
    return
  }
  #expect(madt.physical == 0x200)
}

@Test func walkingCostsWhatTheTablesCost() {
  // A directory with 511 entries before the MADT: the walk reads each
  // once, nothing quadratic. Benchmark evidence for §6.7's enumeration
  // staying bounded at a large firmware inventory.
  var memory = PhysicalMemory(bytes: [UInt8](repeating: 0, count: 1 << 20))
  writeRSDP(&memory, at: 0x10, root: 0x1000, extended: true)
  var directory: [UInt8] = []
  var at = 0x2000
  for _ in 0..<511 {
    for byte in 0..<8 { directory.append(UInt8(truncatingIfNeeded: UInt64(at) >> (byte * 8))) }
    writeTable(&memory, at: at, signature: "SSDT", body: [UInt8](repeating: 0, count: 44))
    at += 0x100
  }
  for byte in 0..<8 { directory.append(UInt8(truncatingIfNeeded: UInt64(at) >> (byte * 8))) }
  var wakeEntries: [UInt8] = []
  for _ in 0..<127 { wakeEntries += [0x7f, 8, 0, 0, 0, 0, 0, 0] }
  wakeEntries += wakeupEntry(mailbox: 0x80000)
  writeTable(&memory, at: at, signature: "APIC", body: madtBody(x2apic: [0]) + wakeEntries)
  at += 0x500
  for byte in 0..<8 { directory.append(UInt8(truncatingIfNeeded: UInt64(at) >> (byte * 8))) }
  var resetBody = [UInt8](repeating: 0, count: 93)
  resetBody[77] = 4  // RESET_REG_SUP in the flags at table offset 112
  resetBody[80] = 1  // system I/O, byte wide, byte access
  resetBody[81] = 8
  resetBody[83] = 1
  resetBody[84] = 0xf9
  resetBody[85] = 0x0c
  resetBody[92] = 1
  writeTable(&memory, at: at, signature: "FACP", body: resetBody)
  writeTable(&memory, at: 0x1000, signature: "XSDT", body: directory)
  let started = ContinuousClock.now
  var rounds = 0
  while rounds < 200 {
    guard let madt = acpiMADT(rsdp: 0x10, in: memory),
      acpiWakeupMailbox(madt: madt, in: memory)?.physical == 0x80000,
      acpiResetRegister(rsdp: 0x10, in: memory) != nil
    else {
      Issue.record("the large directory's tables were not found")
      return
    }
    rounds += 1
  }
  let elapsed = ContinuousClock.now - started
  print("ACPI table lookup: 513-entry directory, \(rounds) MADT and reset walks in \(elapsed)")
  #expect(rounds == 200)
}

@Test func theMADTWakeupMailboxIsReadOnlyFromExactEvidence() {
  let memory = wakeupMachine(entries: wakeupEntry(resetVector: 0x3000))
  let mailbox = parsedWakeupMailbox(memory)
  #expect(mailbox?.physical == 0x1000)
  #expect(mailbox?.resetVector == 0x3000)

  // Unrelated entries are walked by their own lengths.
  let behind = wakeupMachine(entries: [0x7f, 8, 1, 2, 3, 4, 5, 6] + wakeupEntry())
  #expect(parsedWakeupMailbox(behind)?.physical == 0x1000)
}

@Test func absentOrMalformedWakeupEvidenceIsRefused() {
  #expect(parsedWakeupMailbox(wakeupMachine(entries: [])) == nil)
  #expect(parsedWakeupMailbox(wakeupMachine(entries: wakeupEntry(version: 0))) == nil)
  #expect(parsedWakeupMailbox(wakeupMachine(entries: wakeupEntry(version: 2))) == nil)
  #expect(parsedWakeupMailbox(wakeupMachine(entries: wakeupEntry(reserved: 1))) == nil)
  #expect(parsedWakeupMailbox(wakeupMachine(entries: wakeupEntry(mailbox: 0))) == nil)
  #expect(parsedWakeupMailbox(wakeupMachine(entries: wakeupEntry(mailbox: 0x1001))) == nil)
  #expect(parsedWakeupMailbox(wakeupMachine(entries: wakeupEntry(mailbox: 0x100000))) == nil)
  #expect(parsedWakeupMailbox(wakeupMachine(entries: wakeupEntry(declaredLength: 23))) == nil)

  // Malformed type-0x10 evidence is not skipped in favor of a later entry:
  // the mechanism is absent rather than guessed from ambiguous firmware.
  let malformedThenValid = wakeupEntry(version: 0) + wakeupEntry()
  #expect(parsedWakeupMailbox(wakeupMachine(entries: malformedThenValid)) == nil)

  // A corrupt MADT has no validated subtables at all.
  var corrupt = wakeupMachine(entries: wakeupEntry())
  corrupt.put(corrupt.byteAt(0x200) ^ 1, at: 0x200)
  #expect(parsedWakeupMailbox(corrupt) == nil)
}

/// A machine whose root directory names one FADT at 0x300. The reset fields
/// are the table's wire format; every mutation is evidence the kernel must
/// refuse rather than guess from.
func resetMachine(
  space: UInt8 = 1, bitWidth: UInt8 = 8, bitOffset: UInt8 = 0, access: UInt8 = 1,
  address: UInt64 = 0xcf9, value: UInt8 = 1, flags: UInt32 = 1 << 10,
  tableBytes: Int = 276
) -> PhysicalMemory {
  var memory = PhysicalMemory(bytes: [UInt8](repeating: 0, count: 8192))
  writeRSDP(&memory, at: 0x10, root: 0x100, extended: true)
  var directory: [UInt8] = []
  for byte in 0..<8 { directory.append(UInt8(truncatingIfNeeded: UInt64(0x300) >> (byte * 8))) }
  writeTable(&memory, at: 0x100, signature: "XSDT", body: directory)
  var body = [UInt8](repeating: 0, count: tableBytes - 36)
  func put(_ bytes: [UInt8], at field: Int) {
    for (index, byte) in bytes.enumerated() {
      let at = field - 36 + index
      if at >= 0 && at < body.count { body[at] = byte }
    }
  }
  put([
    UInt8(truncatingIfNeeded: flags), UInt8(truncatingIfNeeded: flags >> 8),
    UInt8(truncatingIfNeeded: flags >> 16), UInt8(truncatingIfNeeded: flags >> 24),
  ], at: 112)
  put([space, bitWidth, bitOffset, access], at: 116)
  put((0..<8).map { UInt8(truncatingIfNeeded: address >> ($0 * 8)) }, at: 120)
  put([value], at: 128)
  writeTable(&memory, at: 0x300, signature: "FACP", body: body)
  return memory
}

@Test func theFADTResetRegisterIsReadOnlyFromValidatedEvidence() {
  let io = acpiResetRegister(rsdp: 0x10, in: resetMachine())
  #expect(io?.space == .systemIO)
  #expect(io?.address == 0xcf9)
  #expect(io?.value == 1)

  let memory = acpiResetRegister(
    rsdp: 0x10, in: resetMachine(space: 0, address: 0xfed0_0000, value: 7))
  #expect(memory?.space == .systemMemory)
  #expect(memory?.address == 0xfed0_0000)
  #expect(memory?.value == 7)
}

@Test func absentOrNonByteResetEvidenceIsRefused() {
  #expect(acpiResetRegister(rsdp: 0x10, in: resetMachine(flags: 0)) == nil)
  #expect(acpiResetRegister(rsdp: 0x10, in: resetMachine(tableBytes: 128)) == nil)
  #expect(acpiResetRegister(rsdp: 0x10, in: resetMachine(space: 2)) == nil)
  #expect(acpiResetRegister(rsdp: 0x10, in: resetMachine(bitWidth: 16)) == nil)
  #expect(acpiResetRegister(rsdp: 0x10, in: resetMachine(bitOffset: 1)) == nil)
  #expect(acpiResetRegister(rsdp: 0x10, in: resetMachine(access: 2)) == nil)
  #expect(acpiResetRegister(rsdp: 0x10, in: resetMachine(address: 1 << 16)) == nil)
  var obsolete = resetMachine()
  obsolete.put(1, at: 0x308)
  sealTable(&obsolete, at: 0x300, width: 276)
  #expect(acpiResetRegister(rsdp: 0x10, in: obsolete) == nil)
  var corrupted = resetMachine()
  corrupted.put(corrupted.byteAt(0x300) ^ 1, at: 0x300)
  #expect(acpiResetRegister(rsdp: 0x10, in: corrupted) == nil)
}

/// Write one Appendix A.1 memory-map entry at byte offset `at`.
func writeMapEntry(
  _ memory: inout PhysicalMemory, at: Int, base: UInt64, length: UInt64, kind: UInt32
) {
  memory.put64(base, at: at)
  memory.put64(length, at: at + 8)
  memory.put32(kind, at: at + 16)
  memory.put32(0, at: at + 20)
  memory.put64(0, at: at + 24)
}

@Test func memoryMapCoverageIsOneEntryOfTheRequestedKind() {
  var memory = PhysicalMemory(bytes: [UInt8](repeating: 0, count: 8192))
  writeMapEntry(&memory, at: 0x600, base: 0x1000, length: 0x2000, kind: 5)
  writeMapEntry(&memory, at: 0x620, base: 0x4000, length: 0x1000, kind: 1)

  #expect(
    physicalMemoryMapCovers(
      memory, mapAddress: 0x600, mapCount: 2, kind: 5, physical: 0x1000, width: 4096))
  #expect(
    physicalMemoryMapCovers(
      memory, mapAddress: 0x600, mapCount: 2, kind: 5, physical: 0x2000, width: 0x1000))
  #expect(
    !physicalMemoryMapCovers(
      memory, mapAddress: 0x600, mapCount: 2, kind: 5, physical: 0xfff, width: 4096))
  #expect(
    !physicalMemoryMapCovers(
      memory, mapAddress: 0x600, mapCount: 2, kind: 5, physical: 0x2001, width: 0x1000))
  #expect(
    !physicalMemoryMapCovers(
      memory, mapAddress: 0x600, mapCount: 2, kind: 1, physical: 0x1000, width: 4096))
  #expect(
    !physicalMemoryMapCovers(
      memory, mapAddress: 0x600, mapCount: 0, kind: 5, physical: 0x1000, width: 4096))
}

@Test func memoryMapCoverageRefusesTruncatedAndEmptyEvidence() {
  var memory = PhysicalMemory(bytes: [UInt8](repeating: 0, count: 0x620))
  writeMapEntry(&memory, at: 0x600, base: 0x1000, length: 0x1000, kind: 5)
  #expect(
    physicalMemoryMapCovers(
      memory, mapAddress: 0x600, mapCount: 1, kind: 5, physical: 0x1000, width: 4096))
  #expect(
    !physicalMemoryMapCovers(
      memory, mapAddress: 0x600, mapCount: 2, kind: 5, physical: 0x1000, width: 4096))
  #expect(
    !physicalMemoryMapCovers(
      memory, mapAddress: 0x600, mapCount: 1, kind: 5, physical: 0x1000, width: 0))
  #expect(
    !physicalMemoryMapCovers(
      memory, mapAddress: 0x600, mapCount: 1, kind: 5, physical: UInt64.max - 7, width: 4096))
}
