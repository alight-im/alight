import TarwinPower
import TarwinPowerFirmware
import XCTest

private final class PCCCPPCMemory: PCCSharedMemoryAccess {
  var bytes: [UInt8]
  init(count: Int) { bytes = [UInt8](repeating: 0, count: count) }
  func loadPCCByte(at offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  func storePCCByte(at offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }
  func interlockedLoadPCCStatus(at offset: UInt64) -> UInt16 {
    UInt16(bytes[Int(offset)]) | UInt16(bytes[Int(offset) + 1]) << 8
  }
  func interlockedUpdatePCCStatus(at offset: UInt64, clearBits: UInt16, setBits: UInt16) {
    let old = UInt16(bytes[Int(offset)]) | UInt16(bytes[Int(offset) + 1]) << 8
    let new = old & ~clearBits | setBits
    bytes[Int(offset)] = UInt8(truncatingIfNeeded: new)
    bytes[Int(offset) + 1] = UInt8(truncatingIfNeeded: new >> 8)
  }
  func pccOrderingBarrier() {}
}

private final class PCCCPPCRegisters: PCCRegisterAccess {
  var values: [UInt64: UInt64] = [:]
  var refuseWrites = false
  func readPCCRegister(_ register: FixedAcpiGenericAddress, accessBytes: Int) -> UInt64? {
    values[register.address]
  }
  func writePCCRegister(
    _ register: FixedAcpiGenericAddress, accessBytes: Int, value: UInt64
  ) -> Bool {
    guard !refuseWrites else { return false }
    values[register.address] = value
    return true
  }
}

private func cppcGAS(address: UInt64 = 0x9000) -> FixedAcpiGenericAddress {
  FixedAcpiGenericAddress(space: 0, bitWidth: 32, bitOffset: 0, accessSize: 3, address: address)
}

private func cppcSubspace(
  type: UInt8 = 0, turnaround: UInt32 = 0, rate: UInt32 = 0
) -> FixedAcpiPCCSubspace {
  FixedAcpiPCCSubspace(
    type: type, entryLength: 0, platformInterrupt: 0, interruptFlags: 0,
    baseAddress: 0x8000, byteLength: 0x40, doorbellRegister: cppcGAS(),
    doorbellPreserve: 0xff00, doorbellWrite: 0x5a, nominalLatency: 100,
    maximumAccessRate: rate, minimumTurnaroundTime: turnaround,
    platformAckRegister: nil, ackPreserve: 0, ackWrite: 0,
    commandCompleteRegister: nil, commandCompleteMask: 0,
    commandUpdateRegister: nil, commandUpdatePreserve: 0, commandUpdateSet: 0,
    errorStatusRegister: nil, errorStatusMask: 0, hwregVersion: nil)
}

private func cppcMemory() -> PCCCPPCMemory {
  let memory = PCCCPPCMemory(count: 0x40)
  memory.bytes[0] = 2
  memory.bytes[1] = 0x43
  memory.bytes[2] = 0x43
  memory.bytes[3] = 0x50
  return memory
}

private func cppcRegister(
  address: UInt64, bitWidth: UInt8 = 8, bitOffset: UInt8 = 0, subspace: UInt8 = 2
) -> PerformanceRegister {
  PerformanceRegister(
    space: PerformanceRegister.platformChannel, bitWidth: bitWidth, bitOffset: bitOffset,
    accessSize: subspace, address: address)
}

private func cppcClient(
  type: UInt8 = 0, turnaround: UInt32 = 0, rate: UInt32 = 0
) -> (
  client: PCCCPPCClient<PCCCPPCMemory, PCCCPPCRegisters>, memory: PCCCPPCMemory,
  registers: PCCCPPCRegisters
)? {
  let memory = cppcMemory()
  let registers = PCCCPPCRegisters()
  registers.values[0x9000] = 0
  guard let channel = PCCChannel(
    subspace: cppcSubspace(type: type, turnaround: turnaround, rate: rate), subspaceID: 2,
    platformInterruptCapable: true, memory: memory, registers: registers),
    let client = PCCCPPCClient(channel: channel)
  else { return nil }
  return (client, memory, registers)
}

final class PCCCPPCClientTests: XCTestCase {
  func testRejectsExtendedChannelAndAlreadyInFlightChannel() throws {
    let memory = cppcMemory()
    let registers = PCCCPPCRegisters()
    registers.values[0x9000] = 0
    let extended = try XCTUnwrap(
      PCCChannel(
        subspace: cppcSubspace(type: 3), subspaceID: 2, platformInterruptCapable: true,
        memory: memory, registers: registers))
    XCTAssertNil(PCCCPPCClient(channel: extended))

    var channel = try XCTUnwrap(
      PCCChannel(
        subspace: cppcSubspace(), subspaceID: 2, platformInterruptCapable: true,
        memory: memory, registers: registers))
    memory.bytes[6] = 1
    XCTAssertEqual(
      channel.beginGenericCommand(1, notifyOnCompletion: false, periodic: false, nowMicroseconds: 0),
      .started)
    XCTAssertNil(PCCCPPCClient(channel: channel))
  }

  func testBatchedWriteUsesOneCommandAndCompletionReleasesMemory() throws {
    var parts = try XCTUnwrap(cppcClient())
    let desired = cppcRegister(address: 0)
    let maximum = cppcRegister(address: 4, bitWidth: 16)
    XCTAssertEqual(parts.client.stageWrite(register: desired, value: 0x55), .staged)
    XCTAssertEqual(parts.client.stageWrite(register: maximum, value: 0x1234), .staged)
    XCTAssertTrue(parts.client.writeStaged)
    XCTAssertEqual(Array(parts.memory.bytes[8..<16]), [0x55, 0, 0, 0, 0x34, 0x12, 0, 0])
    XCTAssertEqual(
      parts.client.beginRead(notifyOnCompletion: false, periodic: false, nowMicroseconds: 10),
      .stagedWritePending)

    XCTAssertEqual(
      parts.client.submitWrite(notifyOnCompletion: false, periodic: false, nowMicroseconds: 10),
      .started(.writeRegisters))
    XCTAssertFalse(parts.client.writeStaged)
    XCTAssertEqual(parts.client.active, .writeRegisters)
    XCTAssertEqual(parts.memory.bytes[4], 1)
    XCTAssertEqual(parts.memory.bytes[6] & 1, 0)
    XCTAssertEqual(parts.registers.values[0x9000], 0x5a)
    XCTAssertNil(parts.client.readRegister(desired))

    XCTAssertEqual(
      parts.client.pollCommand(nowMicroseconds: 20), .pending(.writeRegisters, overdue: false))
    parts.memory.bytes[6] |= 1
    XCTAssertEqual(parts.client.pollCommand(nowMicroseconds: 30), .complete(.writeRegisters))
    XCTAssertEqual(parts.client.active, nil)
    XCTAssertEqual(parts.client.readRegister(desired), 0x55)
    XCTAssertEqual(parts.client.pollCommand(nowMicroseconds: 31), .idle)
  }

  func testInitialTypeOneOwnershipMustBeWithOperatingSystem() throws {
    var parts = try XCTUnwrap(cppcClient(type: 1))
    let register = cppcRegister(address: 0)
    XCTAssertEqual(parts.client.stageWrite(register: register, value: 7), .platformBusy)
    XCTAssertEqual(parts.memory.bytes[8], 0)
    parts.memory.bytes[6] = 1
    XCTAssertEqual(parts.client.stageWrite(register: register, value: 7), .staged)
    XCTAssertEqual(parts.memory.bytes[8], 7)
  }

  func testWriteValidationIsExactBeforeMemoryChanges() throws {
    var parts = try XCTUnwrap(cppcClient())
    let before = parts.memory.bytes
    XCTAssertEqual(
      parts.client.stageWrite(register: cppcRegister(address: 0, subspace: 3), value: 1),
      .foreignRegister)
    XCTAssertEqual(
      parts.client.stageWrite(register: cppcRegister(address: 0x38), value: 1),
      .malformedGeometry)
    XCTAssertEqual(
      parts.client.stageWrite(register: cppcRegister(address: 0, bitWidth: 0), value: 1),
      .malformedGeometry)
    XCTAssertEqual(
      parts.client.stageWrite(register: cppcRegister(address: 0), value: 0x100),
      .valueOverflow)
    XCTAssertFalse(parts.client.writeStaged)
    XCTAssertEqual(parts.memory.bytes, before)

    parts.memory.bytes[0] = 1
    XCTAssertEqual(
      parts.client.stageWrite(register: cppcRegister(address: 0), value: 1), .signatureMismatch)
    XCTAssertNil(parts.client.readRegister(cppcRegister(address: 0)))
  }

  func testDoorbellRefusalRetainsCommandUntilRetry() throws {
    var parts = try XCTUnwrap(cppcClient())
    parts.registers.refuseWrites = true
    XCTAssertEqual(parts.client.stageWrite(register: cppcRegister(address: 0), value: 9), .staged)
    XCTAssertEqual(
      parts.client.submitWrite(notifyOnCompletion: false, periodic: false, nowMicroseconds: 1),
      .doorbellRefused(.writeRegisters))
    XCTAssertEqual(parts.client.active, .writeRegisters)
    XCTAssertEqual(parts.client.pollCommand(nowMicroseconds: 2), .awaitingDoorbell(.writeRegisters))
    XCTAssertFalse(parts.client.ringPendingDoorbell(nowMicroseconds: 3))
    parts.registers.refuseWrites = false
    XCTAssertTrue(parts.client.ringPendingDoorbell(nowMicroseconds: 4))
    XCTAssertEqual(
      parts.client.pollCommand(nowMicroseconds: 5), .pending(.writeRegisters, overdue: false))
  }

  func testReadCommandRefreshesMemoryOnlyAfterWriteCompletion() throws {
    var parts = try XCTUnwrap(cppcClient())
    XCTAssertEqual(parts.client.stageWrite(register: cppcRegister(address: 0), value: 3), .staged)
    XCTAssertEqual(
      parts.client.submitWrite(notifyOnCompletion: false, periodic: false, nowMicroseconds: 1),
      .started(.writeRegisters))
    XCTAssertEqual(
      parts.client.beginRead(notifyOnCompletion: false, periodic: false, nowMicroseconds: 2),
      .commandInFlight(.writeRegisters))
    parts.memory.bytes[6] |= 1
    XCTAssertEqual(parts.client.pollCommand(nowMicroseconds: 3), .complete(.writeRegisters))

    XCTAssertEqual(
      parts.client.beginRead(notifyOnCompletion: false, periodic: false, nowMicroseconds: 4),
      .started(.readRegisters))
    XCTAssertEqual(parts.memory.bytes[4], 0)
    XCTAssertNil(parts.client.readRegister(cppcRegister(address: 0)))
    parts.memory.bytes[8] = 0x66
    parts.memory.bytes[6] |= 1
    XCTAssertEqual(parts.client.pollCommand(nowMicroseconds: 5), .complete(.readRegisters))
    XCTAssertEqual(parts.client.readRegister(cppcRegister(address: 0)), 0x66)
  }

  func testPlatformErrorConsumesCompletionAndPacingAppliesToCommands() throws {
    var parts = try XCTUnwrap(cppcClient(turnaround: 20))
    XCTAssertEqual(parts.client.stageWrite(register: cppcRegister(address: 0), value: 1), .staged)
    XCTAssertEqual(
      parts.client.submitWrite(notifyOnCompletion: false, periodic: false, nowMicroseconds: 100),
      .started(.writeRegisters))
    parts.memory.bytes[6] = 1 | 4
    XCTAssertEqual(parts.client.pollCommand(nowMicroseconds: 110), .platformError(.writeRegisters))
    XCTAssertEqual(parts.client.active, nil)

    XCTAssertEqual(parts.client.stageWrite(register: cppcRegister(address: 0), value: 2), .staged)
    XCTAssertEqual(
      parts.client.submitWrite(notifyOnCompletion: false, periodic: false, nowMicroseconds: 119),
      .turnaround(retryAt: 130))
    XCTAssertTrue(parts.client.writeStaged)
    XCTAssertEqual(
      parts.client.submitWrite(notifyOnCompletion: false, periodic: false, nowMicroseconds: 130),
      .started(.writeRegisters))
  }
}
