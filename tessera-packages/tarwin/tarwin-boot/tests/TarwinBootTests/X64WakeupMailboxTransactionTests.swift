import KCore
import TarwinBoot
import Testing

private final class TransactionBacking {
  var bytes: [UInt8]

  init(count: Int) {
    bytes = Array(repeating: 0, count: count)
  }
}

private struct TransactionMemory: ByteBuffer {
  let backing: TransactionBacking

  func byteCount() -> UInt64 { UInt64(backing.bytes.count) }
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
}

private let transactionMailboxPage: UInt64 = 0x2000

private func transactionBinding() throws -> X64WakeupMailboxBinding {
  let backing = TransactionBacking(count: 0x8000)
  var memory = TransactionMemory(backing: backing)
  let rsdp: UInt64 = 0x800
  let xsdt: UInt64 = 0x1000
  let madt: UInt64 = 0x1800
  memory.putLE(rsdp, ACPIFirmwareTableLayout.rsdpSignature, bytes: 8)
  memory.putBytes(rsdp + 9, Array("TARWIN".utf8))
  memory.putByte(rsdp + 15, value: 2)
  memory.putLE(rsdp + 20, UInt64(ACPIFirmwareTableLayout.rsdpBytes), bytes: 4)
  memory.putLE(rsdp + 24, xsdt, bytes: 8)
  memory.checksumACPI(start: rsdp, length: 20, checksumOffset: 8)
  memory.checksumACPI(start: rsdp, length: 36, checksumOffset: 32)

  memory.putLE(xsdt, UInt64(ACPIFirmwareTableLayout.xsdtSignature), bytes: 4)
  memory.putLE(xsdt + 4, 44, bytes: 4)
  memory.putByte(xsdt + 8, value: 2)
  memory.putBytes(xsdt + 10, Array("TARWIN".utf8))
  memory.putLE(xsdt + 36, madt, bytes: 8)
  memory.checksumACPI(start: xsdt, length: 44, checksumOffset: 9)

  var record = [UInt8(0x10), 24, 1, 0, 0, 0, 0, 0]
  for shift in stride(from: 0, through: 56, by: 8) {
    record.append(UInt8((transactionMailboxPage >> UInt64(shift)) & 255))
  }
  for _ in 0..<8 { record.append(0) }
  var table = Array(repeating: UInt8(0), count: 44) + record
  table.replaceSubrange(0..<4, with: "APIC".utf8)
  for index in 0..<4 { table[4 + index] = UInt8(truncatingIfNeeded: table.count >> (8 * index)) }
  table[8] = 6
  table[9] = 0 &- table.reduce(0, &+)
  memory.putBytes(madt, table)

  let mailbox = try #require(try admitACPIX64WakeupMailbox(memory, rsdp: rsdp).get())
  let regions = [
    PhysicalRegion(base: 0x400, length: 0x400, kind: 1, attributes: 0),
    PhysicalRegion(base: 0x1800, length: 0x1800, kind: 5, attributes: 0),
    PhysicalRegion(base: 0x4000, length: 0x2000, kind: 0, attributes: 0),
  ]
  var mapBytes: [UInt8] = []
  for region in regions {
    for offset in 0..<32 { mapBytes.append(regionByte(region, offset: UInt64(offset))) }
  }
  return try mapBytes.withUnsafeBytes { map in
    try X64WakeupMailboxBinding.admit(
      mailbox: mailbox, map: map, mapCount: UInt64(regions.count), source: memory).get()
  }
}

private func transactionBuffer() -> UnsafeMutableRawBufferPointer {
  let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  buffer.initializeMemory(as: UInt8.self, repeating: 0)
  return buffer
}

private func transactionStart(
  buffer: UnsafeMutableRawBufferPointer,
  binding: X64WakeupMailboxBinding,
  mappedPhysical: UInt64 = transactionMailboxPage,
  hardwareID: UInt64 = 22,
  trampoline: UInt64 = 0x8000,
  entry: UInt64 = 0x8300,
  now: () -> UInt64
) -> Result<UInt64, X64WakeupMailboxStartFailure> {
  X64WakeupMailboxTransaction.start(
    into: buffer, binding: binding, mappedMailboxPhysical: mappedPhysical,
    request: CPUStartupRequest(inventoryIndex: 1, hardwareID: hardwareID, acpiUID: 22),
    trampolinePhysical: trampoline, entryPhysical: entry, now: now)
}

@Test func aWakeRequestPublishesTheExactMailboxFieldsAndAcknowledges() throws {
  let binding = try transactionBinding()
  let buffer = transactionBuffer()
  defer { buffer.deallocate() }
  buffer[16] = 0xaa
  buffer[2048] = 0xbb
  var clockCalls = 0
  let result = transactionStart(buffer: buffer, binding: binding) {
    clockCalls += 1
    if clockCalls == 2 {
      buffer.storeBytes(of: UInt16(0), toByteOffset: 0, as: UInt16.self)
    }
    return UInt64(clockCalls)
  }
  #expect(result == .success(2))
  #expect(buffer.loadUnaligned(fromByteOffset: 0, as: UInt16.self) == 0)
  #expect(buffer.loadUnaligned(fromByteOffset: 2, as: UInt16.self) == 0)
  #expect(buffer.loadUnaligned(fromByteOffset: 4, as: UInt32.self) == 22)
  #expect(buffer.loadUnaligned(fromByteOffset: 8, as: UInt64.self) == 0x8300)
  #expect(buffer[16] == 0xaa)
  #expect(buffer[2048] == 0xbb)
}

@Test func anUnacknowledgedRequestTimesOutWithoutChangingTheCommandBack() throws {
  let binding = try transactionBinding()
  let buffer = transactionBuffer()
  defer { buffer.deallocate() }
  var clockCalls = 0
  let result = transactionStart(buffer: buffer, binding: binding) {
    defer { clockCalls += 1 }
    return clockCalls == 0 ? 0 : X64WakeupMailboxTransaction.acknowledgmentTimeoutNanoseconds
  }
  #expect(result == .failure(.acknowledgmentTimeout(polls: 1)))
  #expect(buffer.loadUnaligned(fromByteOffset: 0, as: UInt16.self) == 1)
  #expect(buffer.loadUnaligned(fromByteOffset: 4, as: UInt32.self) == 22)
}

@Test func validationRefusesAWrongMappingBeforeTouchingTheMailbox() throws {
  let binding = try transactionBinding()
  let buffer = transactionBuffer()
  defer { buffer.deallocate() }
  let result = transactionStart(
    buffer: buffer, binding: binding, mappedPhysical: transactionMailboxPage + 4096) { 0 }
  #expect(
    result == .failure(.mailboxMappingMismatch(
      mappedPhysical: transactionMailboxPage + 4096, admittedPhysical: transactionMailboxPage)))
  #expect(buffer.loadUnaligned(fromByteOffset: 0, as: UInt64.self) == 0)
  #expect(buffer.loadUnaligned(fromByteOffset: 8, as: UInt64.self) == 0)
}

@Test func validationRefusesBroadcastAndOutOfRangeTargetIdentities() throws {
  let binding = try transactionBinding()
  let buffer = transactionBuffer()
  defer { buffer.deallocate() }
  #expect(
    transactionStart(buffer: buffer, binding: binding, hardwareID: UInt64(UInt32.max)) { 0 }
      == .failure(.targetHardwareIDNotAPICID(hardwareID: UInt64(UInt32.max))))
  #expect(
    transactionStart(buffer: buffer, binding: binding, hardwareID: UInt64(UInt32.max) + 1) { 0 }
      == .failure(.targetHardwareIDNotAPICID(hardwareID: UInt64(UInt32.max) + 1)))
  #expect(buffer.loadUnaligned(fromByteOffset: 4, as: UInt32.self) == 0)
}

@Test func validationAcceptsAnOffsetEntryOnlyInsideTheLowTransitionPage() throws {
  let binding = try transactionBinding()
  let buffer = transactionBuffer()
  defer { buffer.deallocate() }
  #expect(
    transactionStart(buffer: buffer, binding: binding, trampoline: 0) { 0 }
      == .failure(.malformedTrampolinePage(address: 0)))
  #expect(
    transactionStart(buffer: buffer, binding: binding, trampoline: 0x1800) { 0 }
      == .failure(.malformedTrampolinePage(address: 0x1800)))
  #expect(
    transactionStart(buffer: buffer, binding: binding, trampoline: 1 << 20) { 0 }
      == .failure(.malformedTrampolinePage(address: 1 << 20)))
  #expect(
    transactionStart(buffer: buffer, binding: binding, entry: 0x9000) { 0 }
      == .failure(.wakeupEntryOutsideTrampolinePage(
        entryPhysical: 0x9000, trampolinePhysical: 0x8000)))
  #expect(buffer.loadUnaligned(fromByteOffset: 8, as: UInt64.self) == 0)
}

@Test func aBusyMailboxIsNotRewritten() throws {
  let binding = try transactionBinding()
  let buffer = transactionBuffer()
  defer { buffer.deallocate() }
  buffer.storeBytes(of: UInt16(2), toByteOffset: 0, as: UInt16.self)
  let result = transactionStart(buffer: buffer, binding: binding) { 0 }
  #expect(result == .failure(.mailboxCommandNotNoop(command: 2)))
  #expect(buffer.loadUnaligned(fromByteOffset: 0, as: UInt16.self) == 2)
  #expect(buffer.loadUnaligned(fromByteOffset: 4, as: UInt32.self) == 0)
  #expect(buffer.loadUnaligned(fromByteOffset: 8, as: UInt64.self) == 0)
}

@Test func aPartialMailboxWindowIsNotDereferenced() throws {
  let binding = try transactionBinding()
  let allocation = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { allocation.deallocate() }
  allocation.initializeMemory(as: UInt8.self, repeating: 0)
  let short = UnsafeMutableRawBufferPointer(rebasing: allocation[..<4095])
  #expect(transactionStart(buffer: short, binding: binding) { 0 } == .failure(.invalidMailboxMemory))
  #expect(short[0] == 0)

  let wide = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 4096)
  defer { wide.deallocate() }
  wide.initializeMemory(as: UInt8.self, repeating: 0)
  let shifted = UnsafeMutableRawBufferPointer(
    start: wide.baseAddress?.advanced(by: 8), count: 4096)
  #expect(transactionStart(buffer: shifted, binding: binding) { 0 } == .failure(.invalidMailboxMemory))
  #expect(shifted[0] == 0)
}
