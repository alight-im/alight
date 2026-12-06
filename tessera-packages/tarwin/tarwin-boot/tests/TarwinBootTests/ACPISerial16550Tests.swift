import KCore
import TarwinBoot
import Testing

private final class SerialACPIBacking {
  var bytes: [UInt8]

  init(count: Int) {
    bytes = Array(repeating: 0, count: count)
  }
}

private struct SerialACPIMemory: ByteBuffer {
  let backing: SerialACPIBacking
  let limit: Int

  func byteCount() -> UInt64 { UInt64(limit) }
  func byteAt(_ offset: UInt64) -> UInt8 { backing.bytes[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { backing.bytes[Int(offset)] = value }

  mutating func putLE(_ offset: UInt64, _ value: UInt64, bytes: Int) {
    for index in 0..<bytes {
      putByte(offset + UInt64(index), value: UInt8((value >> UInt64(8 * index)) & 255))
    }
  }

  mutating func putBytes(_ offset: UInt64, _ bytes: [UInt8]) {
    for index in bytes.indices { putByte(offset + UInt64(index), value: bytes[index]) }
  }

  mutating func checksumACPI(start: UInt64, length: Int, checksumOffset: UInt64) {
    putByte(start + checksumOffset, value: 0)
    var sum: UInt8 = 0
    for index in 0..<length { sum &+= byteAt(start + UInt64(index)) }
    putByte(start + checksumOffset, value: 0 &- sum)
  }

  func limited(to count: Int) -> Self {
    Self(backing: backing, limit: count)
  }
}

private func serialSPCRTable(
  revision: UInt8 = 4,
  interfaceType: UInt8 = 0,
  addressSpace: UInt8? = 1,
  baseAddress: UInt64 = 0x3f8,
  bitWidth: UInt8 = 8,
  bitOffset: UInt8 = 0,
  accessSize: UInt8 = 1,
  interruptType: UInt8 = 0,
  irq: UInt8 = 0,
  configuredBaud: UInt8 = 7,
  parity: UInt8 = 0,
  stopBits: UInt8 = 1,
  flowControl: UInt8 = 0,
  terminalType: UInt8 = 2,
  pciVendorID: UInt16 = 0xffff,
  pciDeviceID: UInt16 = 0xffff,
  pciFlags: UInt32 = 0,
  clockFrequency: UInt32 = 1_843_200,
  preciseBaud: UInt32 = 0,
  namespace: [UInt8] = [46, 0],
  namespaceOffset: UInt16? = nil,
  namespaceLength: UInt16? = nil
) -> [UInt8] {
  let fixed = revision == 4 ? 88 : 80
  let tableBytes = revision == 4 ? fixed + namespace.count : fixed
  var table = Array(repeating: UInt8(0), count: tableBytes)
  table.replaceSubrange(0..<4, with: "SPCR".utf8)
  putLEBytes(&table, at: 4, value: UInt64(tableBytes), width: 4)
  table[8] = revision
  table[36] = interfaceType
  if let addressSpace {
    table[40] = addressSpace
    table[41] = bitWidth
    table[42] = bitOffset
    table[43] = accessSize
    putLEBytes(&table, at: 44, value: baseAddress, width: 8)
  }
  table[52] = interruptType
  table[53] = irq
  table[58] = configuredBaud
  table[59] = parity
  table[60] = stopBits
  table[61] = flowControl
  table[62] = terminalType
  putLEBytes(&table, at: 64, value: UInt64(pciDeviceID), width: 2)
  putLEBytes(&table, at: 66, value: UInt64(pciVendorID), width: 2)
  putLEBytes(&table, at: 71, value: UInt64(pciFlags), width: 4)
  putLEBytes(&table, at: 76, value: UInt64(clockFrequency), width: 4)
  if revision == 4 {
    putLEBytes(&table, at: 80, value: UInt64(preciseBaud), width: 4)
    putLEBytes(&table, at: 84, value: UInt64(namespaceLength ?? UInt16(namespace.count)), width: 2)
    putLEBytes(&table, at: 86, value: UInt64(namespaceOffset ?? UInt16(fixed)), width: 2)
    for index in namespace.indices { table[fixed + index] = namespace[index] }
  }
  table[9] = 0
  var sum: UInt8 = 0
  for byte in table { sum &+= byte }
  table[9] = 0 &- sum
  return table
}

private func putLEBytes(_ bytes: inout [UInt8], at offset: Int, value: UInt64, width: Int) {
  for index in 0..<width {
    bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(8 * index))
  }
}

private struct SerialACPIFixture {
  static let rsdp: UInt64 = 0x800
  static let xsdt: UInt64 = 0x1000
  static let spcr: UInt64 = 0x1800

  let backing = SerialACPIBacking(count: 0x2400)
  var memory: SerialACPIMemory

  init(spcr: [UInt8]? = nil, xsdtEntries: [UInt64]? = nil) {
    memory = SerialACPIMemory(backing: backing, limit: backing.bytes.count)
    let table = spcr ?? serialSPCRTable()
    let entries = xsdtEntries ?? [Self.spcr]
    if !table.isEmpty { memory.putBytes(Self.spcr, table) }
    writeXSDT(entries: entries)
    writeRSDP()
  }

  private mutating func writeRSDP() {
    memory.putLE(Self.rsdp, ACPIFirmwareTableLayout.rsdpSignature, bytes: 8)
    memory.putBytes(Self.rsdp + 10, Array("TARWIN".utf8))
    memory.putByte(Self.rsdp + 15, value: 2)
    memory.putLE(Self.rsdp + 20, UInt64(ACPIFirmwareTableLayout.rsdpBytes), bytes: 4)
    memory.putLE(Self.rsdp + 24, Self.xsdt, bytes: 8)
    memory.checksumACPI(start: Self.rsdp, length: 20, checksumOffset: 8)
    memory.checksumACPI(start: Self.rsdp, length: 36, checksumOffset: 32)
  }

  private mutating func writeXSDT(entries: [UInt64]) {
    let length = 36 + entries.count * 8
    memory.putLE(Self.xsdt, UInt64(ACPIFirmwareTableLayout.xsdtSignature), bytes: 4)
    memory.putLE(Self.xsdt + 4, UInt64(length), bytes: 4)
    memory.putByte(Self.xsdt + 8, value: 2)
    memory.putBytes(Self.xsdt + 10, Array("TARWIN".utf8))
    for (index, entry) in entries.enumerated() {
      memory.putLE(Self.xsdt + 36 + UInt64(index * 8), entry, bytes: 8)
    }
    memory.checksumACPI(start: Self.xsdt, length: length, checksumOffset: 9)
  }
}

private func serialConsoleResult(
  _ memory: SerialACPIMemory
) -> Result<ACPISerial16550Console?, ACPISerial16550DiscoveryFailure> {
  admitACPISerial16550Console(memory, rsdp: SerialACPIFixture.rsdp)
}

@Test func validSPCRAdmitsTheFirmware16550IOConsole() throws {
  let fixture = SerialACPIFixture()
  let console = try #require(try serialConsoleResult(fixture.memory).get())
  #expect(
    console.accessSpace == .systemIO && console.baseAddress == 0x3f8
      && console.baudRate == 115_200 && console.uartClockFrequency == 1_843_200)
}

@Test func memoryMapped16550EvidenceKeepsItsAddressSpace() throws {
  let table = serialSPCRTable(addressSpace: 0, baseAddress: 0xfe00_0000, accessSize: 1)
  let fixture = SerialACPIFixture(spcr: table)
  let console = try #require(try serialConsoleResult(fixture.memory).get())
  #expect(console.accessSpace == .systemMemory && console.baseAddress == 0xfe00_0000)
}

@Test func revisionFourPreciseBaudIsTheConsoleRateEvidence() throws {
  let table = serialSPCRTable(configuredBaud: 0, preciseBaud: 1_500_000)
  let fixture = SerialACPIFixture(spcr: table)
  let console = try #require(try serialConsoleResult(fixture.memory).get())
  #expect(console.baudRate == 1_500_000)
}

@Test func conflictingBaudEvidenceIsExactTableFailure() {
  let table = serialSPCRTable(configuredBaud: 7, preciseBaud: 1_500_000)
  let fixture = SerialACPIFixture(spcr: table)
  #expect(
    serialConsoleResult(fixture.memory)
      == .failure(.table(.conflictingBaudRates(configured: 7, precise: 1_500_000))))
}

@Test func absentSPCRMeansTheMechanismIsAbsent() throws {
  let fixture = SerialACPIFixture(xsdtEntries: [])
  let console = try serialConsoleResult(fixture.memory).get()
  #expect(console == nil)
}

@Test func disabledRedirectionIsNegativeEvidenceNotTableMalformation() throws {
  let table = serialSPCRTable(addressSpace: nil)
  let fixture = SerialACPIFixture(spcr: table)
  let console = try serialConsoleResult(fixture.memory).get()
  #expect(console == nil)
}

@Test func anotherUARTInterfaceIsNot16550Evidence() throws {
  let table = serialSPCRTable(interfaceType: 2)
  let fixture = SerialACPIFixture(spcr: table)
  let console = try serialConsoleResult(fixture.memory).get()
  #expect(console == nil)
}

@Test func duplicateSPCRIsAmbiguousFirmwareEvidence() {
  let fixture = SerialACPIFixture(xsdtEntries: [SerialACPIFixture.spcr, SerialACPIFixture.spcr])
  #expect(serialConsoleResult(fixture.memory) == .failure(.duplicateSPCR(entryIndex: 1)))
}

@Test func checksumMismatchIsExactTableEvidence() {
  var fixture = SerialACPIFixture()
  fixture.memory.putByte(SerialACPIFixture.spcr + 36, value: 3)
  #expect(serialConsoleResult(fixture.memory) == .failure(.table(.checksumMismatch)))
}

@Test func flowControlRequirementsAreNotSilentlyAccepted() {
  let table = serialSPCRTable(flowControl: 2)
  let fixture = SerialACPIFixture(spcr: table)
  #expect(
    serialConsoleResult(fixture.memory)
      == .failure(.table(.unsupportedFlowControl(bits: 2))))
}

@Test func malformedRevisionFourNamespaceStringIsExactEvidence() {
  let table = serialSPCRTable(namespaceLength: 0)
  let fixture = SerialACPIFixture(spcr: table)
  #expect(serialConsoleResult(fixture.memory) == .failure(.table(.malformedNamespaceString)))
}

@Test func invalidRegisterAccessEncodingIsExactEvidence() {
  let wide = serialSPCRTable(bitWidth: 32)
  let wideFixture = SerialACPIFixture(spcr: wide)
  #expect(serialConsoleResult(wideFixture.memory) == .failure(.table(.invalidRegisterBitWidth(32))))

  let offset = serialSPCRTable(bitOffset: 1)
  let offsetFixture = SerialACPIFixture(spcr: offset)
  #expect(serialConsoleResult(offsetFixture.memory) == .failure(.table(.invalidRegisterBitOffset(1))))
}

@Test func revisionTwoClockFrequencyMustBeZero() {
  let table = serialSPCRTable(revision: 2, clockFrequency: 1_843_200)
  let fixture = SerialACPIFixture(spcr: table)
  #expect(
    serialConsoleResult(fixture.memory)
      == .failure(.table(.nonzeroRevision2ClockFrequency(1_843_200))))
}

@Test func revisionTwoTableCanPublish16550Evidence() throws {
  let table = serialSPCRTable(revision: 2, clockFrequency: 0)
  let fixture = SerialACPIFixture(spcr: table)
  let console = try #require(try serialConsoleResult(fixture.memory).get())
  #expect(console.baseAddress == 0x3f8 && console.baudRate == 115_200)
}

@Test func anXSDTEntryOutsideThePinnedWindowCannotBeProvenNotToBeAnSPCR() {
  let fixture = SerialACPIFixture()
  let limited = fixture.memory.limited(to: Int(SerialACPIFixture.xsdt + 44))
  #expect(
    serialConsoleResult(limited)
      == .failure(.firmware(.xsdtEntryOutsideWindow(
        index: 0, pointer: SerialACPIFixture.spcr, windowBytes: SerialACPIFixture.xsdt + 44))))
}

@Test func inconsistentPCIIdentityIsExactTableEvidence() {
  let table = serialSPCRTable(pciVendorID: 0xffff, pciDeviceID: 0x1234)
  let fixture = SerialACPIFixture(spcr: table)
  #expect(
    serialConsoleResult(fixture.memory)
      == .failure(.table(.inconsistentPCIIdentity(vendorID: 0xffff, deviceID: 0x1234))))
}
