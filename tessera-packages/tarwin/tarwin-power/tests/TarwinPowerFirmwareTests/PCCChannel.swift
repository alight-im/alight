import TarwinPower
import TarwinPowerFirmware
import XCTest

private final class PCCMemoryHarness: PCCSharedMemoryAccess {
  var bytes: [UInt8]
  var barriers = 0
  var interlockedUpdates = 0

  init(count: Int) {
    bytes = [UInt8](repeating: 0, count: count)
  }

  func loadPCCByte(at offset: UInt64) -> UInt8 {
    bytes[Int(offset)]
  }

  func storePCCByte(at offset: UInt64, value: UInt8) {
    bytes[Int(offset)] = value
  }

  func interlockedLoadPCCStatus(at offset: UInt64) -> UInt16 {
    UInt16(bytes[Int(offset)]) | UInt16(bytes[Int(offset) + 1]) << 8
  }

  func interlockedUpdatePCCStatus(at offset: UInt64, clearBits: UInt16, setBits: UInt16) {
    interlockedUpdates += 1
    let old = UInt16(bytes[Int(offset)]) | UInt16(bytes[Int(offset) + 1]) << 8
    let new = old & ~clearBits | setBits
    bytes[Int(offset)] = UInt8(truncatingIfNeeded: new)
    bytes[Int(offset) + 1] = UInt8(truncatingIfNeeded: new >> 8)
  }

  func pccOrderingBarrier() {
    barriers += 1
  }
}

private final class PCCRegisterHarness: PCCRegisterAccess {
  var values: [UInt64: UInt64] = [:]
  var writes: [(address: UInt64, bytes: Int, value: UInt64)] = []
  var refuseWrites = false

  func readPCCRegister(
    _ register: FixedAcpiGenericAddress, accessBytes: Int
  ) -> UInt64? {
    values[register.address]
  }

  func writePCCRegister(
    _ register: FixedAcpiGenericAddress, accessBytes: Int, value: UInt64
  ) -> Bool {
    guard !refuseWrites else { return false }
    writes.append((register.address, accessBytes, value))
    values[register.address] = value
    return true
  }
}

private func pccTestGAS(
  space: UInt8 = 0, bitWidth: UInt8 = 32, bitOffset: UInt8 = 0,
  accessSize: UInt8 = 3, address: UInt64 = 0x9000
) -> FixedAcpiGenericAddress {
  FixedAcpiGenericAddress(
    space: space, bitWidth: bitWidth, bitOffset: bitOffset,
    accessSize: accessSize, address: address)
}

private func pccTestSubspace(
  type: UInt8, byteLength: UInt64 = 0x100, interruptFlags: UInt8 = 0x2,
  ack: FixedAcpiGenericAddress? = nil,
  complete: FixedAcpiGenericAddress? = nil, completeMask: UInt64 = 0,
  update: FixedAcpiGenericAddress? = nil, updatePreserve: UInt64 = 0,
  updateSet: UInt64 = 0, error: FixedAcpiGenericAddress? = nil,
  errorMask: UInt64 = 0, nominalLatency: UInt32 = 100,
  maximumAccessRate: UInt32 = 0, turnaround: UInt32 = 0
) -> FixedAcpiPCCSubspace {
  FixedAcpiPCCSubspace(
    type: type, entryLength: 0, platformInterrupt: 40, interruptFlags: interruptFlags,
    baseAddress: 0x8000_0000, byteLength: byteLength,
    doorbellRegister: pccTestGAS(address: 0x9000), doorbellPreserve: 0xff00,
    doorbellWrite: 0x5a, nominalLatency: nominalLatency, maximumAccessRate: maximumAccessRate,
    minimumTurnaroundTime: turnaround, platformAckRegister: ack, ackPreserve: 0xf0f0,
    ackWrite: 0x0101, commandCompleteRegister: complete, commandCompleteMask: completeMask,
    commandUpdateRegister: update, commandUpdatePreserve: updatePreserve,
    commandUpdateSet: updateSet,
    errorStatusRegister: error, errorStatusMask: errorMask, hwregVersion: type == 5 ? 1 : nil)
}

final class PCCChannelTests: XCTestCase {
  func testSharedMemoryGeometryUsesTypeHeaderForms() throws {
    let generic = try XCTUnwrap(PCCSharedMemoryGeometry(pccTestSubspace(type: 0, byteLength: 0x40)))
    XCTAssertEqual(generic.communicationStart, 8)
    XCTAssertEqual(generic.communicationBytes, 0x38)
    XCTAssertEqual(generic.communicationOffset(address: 0x37, byteCount: 1), 0x3f)
    XCTAssertNil(generic.communicationOffset(address: 0x38, byteCount: 1))

    let extended = try XCTUnwrap(PCCSharedMemoryGeometry(pccTestSubspace(type: 3, byteLength: 0x20)))
    XCTAssertEqual(extended.communicationStart, 16)
    XCTAssertEqual(extended.communicationBytes, 16)

    let reduced = try XCTUnwrap(PCCSharedMemoryGeometry(pccTestSubspace(type: 5, byteLength: 6)))
    XCTAssertEqual(reduced.communicationStart, 4)
    XCTAssertEqual(reduced.communicationBytes, 2)
    let memoryless = try XCTUnwrap(PCCSharedMemoryGeometry(pccTestSubspace(type: 5, byteLength: 0)))
    XCTAssertEqual(memoryless.communicationBytes, 0)
  }

  func testSignatureAndGenericCommandStatusArithmetic() {
    XCTAssertEqual(pccSharedMemorySignature(subspace: 3), 0x5043_4303)
    XCTAssertNil(pccSharedMemorySignature(subspace: 256))
    XCTAssertEqual(
      pccGenericCommandWord(command: 0x7f, notifyOnCompletion: true, platformInterruptCapable: true),
      0x807f)
    XCTAssertNil(
      pccGenericCommandWord(command: 1, notifyOnCompletion: true, platformInterruptCapable: false))

    let memory = PCCMemoryHarness(count: 16)
    memory.bytes[0] = 0x03
    memory.bytes[1] = 0x43
    memory.bytes[2] = 0x43
    memory.bytes[3] = 0x50
    XCTAssertTrue(pccSharedMemorySignatureValid(memory, subspace: 3))
    memory.bytes[6] = 0x0f
    memory.bytes[7] = 0xa0
    let status = pccReadGenericStatus(memory)
    XCTAssertTrue(status.commandComplete)
    XCTAssertTrue(status.platformInterrupt)
    XCTAssertTrue(status.error)
    XCTAssertTrue(status.platformNotification)
    XCTAssertEqual(status.raw, 0xa00f)

    pccWriteGenericCommand(memory, word: 0x8001)
    XCTAssertEqual(memory.bytes[4], 1)
    XCTAssertEqual(memory.bytes[5], 0x80)
    pccClearGenericCommandComplete(memory)
    XCTAssertEqual(memory.bytes[6], 0x0e)
    pccClearGenericPlatformNotification(memory)
    XCTAssertEqual(memory.bytes[6], 0x04)
    XCTAssertEqual(memory.interlockedUpdates, 2)
  }

  func testExtendedHeaderWireOrderAndValidation() throws {
    let header = try XCTUnwrap(
      PCCExtendedHeader(command: 0x1122_3344, payloadBytes: 12, notifyOnCompletion: true))
    XCTAssertEqual(header.length, 16)
    let memory = PCCMemoryHarness(count: 32)
    pccWriteExtendedHeader(memory, header: header)
    XCTAssertEqual(Array(memory.bytes[4..<8]), [1, 0, 0, 0])
    XCTAssertEqual(Array(memory.bytes[8..<12]), [16, 0, 0, 0])
    XCTAssertEqual(Array(memory.bytes[12..<16]), [0x44, 0x33, 0x22, 0x11])

    let geometry = try XCTUnwrap(PCCSharedMemoryGeometry(pccTestSubspace(type: 3, byteLength: 32)))
    XCTAssertEqual(pccReadExtendedHeader(memory, geometry: geometry), header)
    memory.bytes[4] = 3
    XCTAssertNil(pccReadExtendedHeader(memory, geometry: geometry))
    memory.bytes[4] = 1
    memory.bytes[8] = 3
    XCTAssertNil(pccReadExtendedHeader(memory, geometry: geometry))
    memory.bytes[8] = 32
    XCTAssertNil(pccReadExtendedHeader(memory, geometry: geometry))
  }

  func testPCCRegisterFieldsPreserveEdgeBits() throws {
    let geometry = try XCTUnwrap(PCCSharedMemoryGeometry(pccTestSubspace(type: 0, byteLength: 0x40)))
    let memory = PCCMemoryHarness(count: 0x40)
    let register = PerformanceRegister(
      space: PerformanceRegister.platformChannel, bitWidth: 12, bitOffset: 4,
      accessSize: 2, address: 3)
    memory.bytes[8 + 3] = 0xab
    memory.bytes[8 + 4] = 0xcd

    XCTAssertTrue(
      pccWriteSharedRegister(
        memory, geometry: geometry, subspace: 2, register: register, value: 0xabc))
    XCTAssertEqual(memory.bytes[11], 0xcb)
    XCTAssertEqual(memory.bytes[12], 0xab)
    XCTAssertEqual(
      pccReadSharedRegister(memory, geometry: geometry, subspace: 2, register: register), 0xabc)
  }

  func testPCCRegisterFieldRejectsForeignOutOfRangeAndWideValues() throws {
    let geometry = try XCTUnwrap(PCCSharedMemoryGeometry(pccTestSubspace(type: 0, byteLength: 0x20)))
    let memory = PCCMemoryHarness(count: 0x20)
    var register = PerformanceRegister(
      space: PerformanceRegister.platformChannel, bitWidth: 8, bitOffset: 0,
      accessSize: 2, address: 0x17)
    XCTAssertTrue(
      pccWriteSharedRegister(
        memory, geometry: geometry, subspace: 2, register: register, value: 0xaa))
    let before = memory.bytes
    XCTAssertFalse(
      pccWriteSharedRegister(
        memory, geometry: geometry, subspace: 3, register: register, value: 1))
    register = PerformanceRegister(
      space: PerformanceRegister.platformChannel, bitWidth: 8, bitOffset: 0,
      accessSize: 2, address: 0x18)
    XCTAssertFalse(
      pccWriteSharedRegister(
        memory, geometry: geometry, subspace: 2, register: register, value: 1))
    register = PerformanceRegister(
      space: PerformanceRegister.platformChannel, bitWidth: 8, bitOffset: 0,
      accessSize: 2, address: 0x10)
    XCTAssertFalse(
      pccWriteSharedRegister(
        memory, geometry: geometry, subspace: 2, register: register, value: 0x100))
    XCTAssertEqual(memory.bytes[8], before[8])
  }

  func testSubspaceScanAndCPPCCommandWords() {
    let first = PerformanceRegister(
      space: PerformanceRegister.platformChannel, bitWidth: 32, bitOffset: 0,
      accessSize: 2, address: 0x20)
    let second = PerformanceRegister(
      space: PerformanceRegister.platformChannel, bitWidth: 8, bitOffset: 0,
      accessSize: 2, address: 0x30)
    let mixed = PerformanceRegister(
      space: PerformanceRegister.platformChannel, bitWidth: 8, bitOffset: 0,
      accessSize: 3, address: 0x30)
    let foreign = PerformanceRegister(
      space: PerformanceRegister.systemMemory, bitWidth: 8, bitOffset: 0,
      accessSize: 1, address: 0x30)
    [first, second].withUnsafeBufferPointer {
      XCTAssertEqual(pccRegisterSubspaceScan($0), .one(2))
    }
    [first, mixed].withUnsafeBufferPointer {
      XCTAssertEqual(pccRegisterSubspaceScan($0), .mixed)
    }
    [first, foreign].withUnsafeBufferPointer {
      XCTAssertEqual(pccRegisterSubspaceScan($0), .foreign)
    }
    [PerformanceRegister]().withUnsafeBufferPointer {
      XCTAssertEqual(pccRegisterSubspaceScan($0), .empty)
    }
    XCTAssertEqual(
      pccCPPCCommandWord(.writeRegisters, notifyOnCompletion: false, platformInterruptCapable: false),
      1)
    XCTAssertNil(
      pccCPPCCommandWord(.readRegisters, notifyOnCompletion: true, platformInterruptCapable: false))
  }

  func testRegisterReadModifyWriteAndDoorbellUseExactAccessUnits() {
    let port = PCCRegisterHarness()
    let gas = pccTestGAS(bitWidth: 16, accessSize: 2, address: 0x9000)
    port.values[0x9000] = 0xbeaf
    XCTAssertTrue(pccReadModifyWriteRegister(port, register: gas, preserve: 0xff00, set: 0x5a))
    XCTAssertEqual(port.values[0x9000], 0xbe5a)
    XCTAssertEqual(port.writes.map(\.bytes), [2])

    port.refuseWrites = true
    XCTAssertFalse(pccReadModifyWriteRegister(port, register: gas, preserve: 0xff00, set: 0x1))
    XCTAssertFalse(pccRegisterMasksFit(gas, preserve: 0, set: 0x1_0000))

    port.refuseWrites = false
    let subspace = pccTestSubspace(type: 0)
    XCTAssertTrue(pccRingDoorbell(port, subspace: subspace))
    XCTAssertEqual(port.writes.last?.value, 0xbe5a)
  }

  func testPlatformInterruptAcknowledgementOnlyUsesLevelAckRegister() {
    let port = PCCRegisterHarness()
    let ack = pccTestGAS(bitWidth: 16, accessSize: 2, address: 0x9100)
    port.values[0x9100] = 0xabcd
    var subspace = pccTestSubspace(type: 3, interruptFlags: 0x2, ack: ack)
    XCTAssertTrue(pccAcknowledgePlatformInterrupt(port, subspace: subspace))
    XCTAssertTrue(port.writes.isEmpty)
    subspace = pccTestSubspace(type: 3, interruptFlags: 0, ack: ack)
    XCTAssertTrue(pccAcknowledgePlatformInterrupt(port, subspace: subspace))
    XCTAssertEqual(port.writes.last?.value, 0xa1c1)
  }

  func testCompletionAndErrorPolarityIsExactBySubspaceForm() {
    XCTAssertTrue(pccExtendedCommandComplete(registerValue: 0x4, mask: 0x4))
    XCTAssertFalse(pccExtendedCommandComplete(registerValue: 0, mask: 0x4))
    XCTAssertFalse(pccExtendedCommandComplete(registerValue: .max, mask: 0))
    XCTAssertTrue(pccResponderNotificationPending(registerValue: 0, mask: 0x4))
    XCTAssertFalse(pccResponderNotificationPending(registerValue: 0x4, mask: 0x4))
    XCTAssertEqual(pccType5CommandComplete(registerValue: 0, mask: 0x4), true)
    XCTAssertEqual(pccType5CommandComplete(registerValue: 0x4, mask: 0x4), false)
    XCTAssertNil(pccType5CommandComplete(registerValue: 0, mask: 0))
    XCTAssertTrue(pccType5Error(registerValue: 0x8, mask: 0x8))
    XCTAssertFalse(pccType5Error(registerValue: 0x8, mask: 0))
  }

  func testCommandPacerEnforcesTurnaroundAndPeriodicMinuteBudget() {
    var pacer = PCCCommandPacer()
    pacer.complete(at: 1_000)
    XCTAssertEqual(
      pacer.admit(
        at: 1_100, minimumTurnaroundMicroseconds: 250, maximumPeriodicAccessRate: 0,
        periodic: false),
      .turnaround(retryAt: 1_250))
    XCTAssertEqual(
      pacer.admit(
        at: 1_250, minimumTurnaroundMicroseconds: 250, maximumPeriodicAccessRate: 0,
        periodic: false),
      .admitted)

    var rated = PCCCommandPacer()
    XCTAssertEqual(
      rated.admit(
        at: 10_000, minimumTurnaroundMicroseconds: 0, maximumPeriodicAccessRate: 2,
        periodic: true), .admitted)
    XCTAssertEqual(
      rated.admit(
        at: 10_001, minimumTurnaroundMicroseconds: 0, maximumPeriodicAccessRate: 2,
        periodic: true), .admitted)
    XCTAssertEqual(
      rated.admit(
        at: 10_002, minimumTurnaroundMicroseconds: 0, maximumPeriodicAccessRate: 2,
        periodic: true), .periodicRate(retryAt: 60_010_000))
    XCTAssertEqual(
      rated.admit(
        at: 10_003, minimumTurnaroundMicroseconds: 0, maximumPeriodicAccessRate: 2,
        periodic: false), .admitted)
    XCTAssertEqual(
      rated.admit(
        at: 60_010_000, minimumTurnaroundMicroseconds: 0, maximumPeriodicAccessRate: 2,
        periodic: true), .admitted)
  }

  private func signaturedMemory(_ memory: PCCMemoryHarness, subspace: Int) {
    memory.bytes[0] = UInt8(truncatingIfNeeded: subspace)
    memory.bytes[1] = 0x43
    memory.bytes[2] = 0x43
    memory.bytes[3] = 0x50
  }

  func testGenericChannelTransfersOwnershipRingsAndCompletes() throws {
    let memory = PCCMemoryHarness(count: 0x40)
    signaturedMemory(memory, subspace: 2)
    memory.bytes[6] = 1
    let port = PCCRegisterHarness()
    port.values[0x9000] = 0xaaaa_0000
    let subspace = pccTestSubspace(type: 0, byteLength: 0x40)
    var channel = try XCTUnwrap(
      PCCChannel(
        subspace: subspace, subspaceID: 2, platformInterruptCapable: true,
        memory: memory, registers: port))

    XCTAssertEqual(
      channel.beginGenericCommand(
        1, notifyOnCompletion: false, periodic: false, nowMicroseconds: 100), .started)
    XCTAssertTrue(channel.commandInFlight)
    XCTAssertEqual(memory.bytes[4], 1)
    XCTAssertEqual(memory.bytes[6] & 1, 0)
    XCTAssertEqual(port.values[0x9000], 0x5a)
    XCTAssertEqual(channel.pollCommand(nowMicroseconds: 150), .pending(overdue: false))
    XCTAssertEqual(channel.pollCommand(nowMicroseconds: 201), .pending(overdue: true))
    memory.bytes[6] |= 1
    XCTAssertEqual(channel.pollCommand(nowMicroseconds: 202), .complete)
    XCTAssertFalse(channel.commandInFlight)
  }

  func testGenericChannelRetainsCommandForDoorbellRetry() throws {
    let memory = PCCMemoryHarness(count: 0x40)
    signaturedMemory(memory, subspace: 2)
    memory.bytes[6] = 1
    let port = PCCRegisterHarness()
    port.values[0x9000] = 0
    port.refuseWrites = true
    var channel = try XCTUnwrap(
      PCCChannel(
        subspace: pccTestSubspace(type: 0, byteLength: 0x40), subspaceID: 2,
        platformInterruptCapable: true, memory: memory, registers: port))

    XCTAssertEqual(
      channel.beginGenericCommand(
        1, notifyOnCompletion: false, periodic: false, nowMicroseconds: 10), .doorbellRefused)
    XCTAssertTrue(channel.commandInFlight)
    XCTAssertEqual(channel.pollCommand(nowMicroseconds: 11), .awaitingDoorbell)
    XCTAssertFalse(channel.ringPendingDoorbell(nowMicroseconds: 12))
    port.refuseWrites = false
    XCTAssertTrue(channel.ringPendingDoorbell(nowMicroseconds: 13))
    XCTAssertEqual(channel.pollCommand(nowMicroseconds: 14), .pending(overdue: false))
  }

  func testExtendedChannelWritesHeaderUpdatesCompletionAndReportsError() throws {
    let memory = PCCMemoryHarness(count: 0x40)
    signaturedMemory(memory, subspace: 2)
    let complete = pccTestGAS(bitWidth: 32, accessSize: 3, address: 0x9200)
    let update = pccTestGAS(bitWidth: 32, accessSize: 3, address: 0x9300)
    let error = pccTestGAS(bitWidth: 32, accessSize: 3, address: 0x9400)
    let port = PCCRegisterHarness()
    port.values[0x9000] = 0
    port.values[0x9200] = 1
    port.values[0x9300] = 0xffff_ffff
    port.values[0x9400] = 0x8
    let subspace = pccTestSubspace(
      type: 3, byteLength: 0x40, complete: complete, completeMask: 1,
      update: update, updatePreserve: 0xffff_ff00, updateSet: 0,
      error: error, errorMask: 0x8)
    var channel = try XCTUnwrap(
      PCCChannel(
        subspace: subspace, subspaceID: 2, platformInterruptCapable: true,
        memory: memory, registers: port))

    XCTAssertEqual(
      channel.beginExtendedCommand(
        command: 0x1122_3344, payloadBytes: 4, notifyOnCompletion: true, periodic: false,
        nowMicroseconds: 100), .started)
    XCTAssertEqual(Array(memory.bytes[4..<8]), [1, 0, 0, 0])
    XCTAssertEqual(Array(memory.bytes[8..<12]), [8, 0, 0, 0])
    XCTAssertEqual(Array(memory.bytes[12..<16]), [0x44, 0x33, 0x22, 0x11])
    XCTAssertEqual(port.values[0x9300], 0xffff_ff00)

    port.values[0x9200] = 0
    XCTAssertEqual(channel.pollCommand(nowMicroseconds: 120), .pending(overdue: false))
    port.values[0x9200] = 1
    XCTAssertEqual(channel.pollCommand(nowMicroseconds: 130), .platformError)
    XCTAssertEqual(port.values[0x9400], 0)
    XCTAssertFalse(channel.commandInFlight)
  }

  func testHardwareRegisterChannelUsesInverseCompletionAndTurnaroundFallback() throws {
    let complete = pccTestGAS(bitWidth: 32, accessSize: 3, address: 0x9200)
    let error = pccTestGAS(bitWidth: 32, accessSize: 3, address: 0x9400)
    let port = PCCRegisterHarness()
    port.values[0x9000] = 0
    port.values[0x9200] = 1
    port.values[0x9400] = 0
    let memory = PCCMemoryHarness(count: 4)
    let subspace = pccTestSubspace(
      type: 5, byteLength: 0, complete: complete, completeMask: 1,
      error: error, errorMask: 0x8)
    var channel = try XCTUnwrap(
      PCCChannel(
        subspace: subspace, subspaceID: 2, platformInterruptCapable: false,
        memory: memory, registers: port))
    XCTAssertEqual(
      channel.beginHardwareRegisterCommand(periodic: false, nowMicroseconds: 100), .busy)
    port.values[0x9200] = 0
    XCTAssertEqual(
      channel.beginHardwareRegisterCommand(periodic: false, nowMicroseconds: 100), .started)
    port.values[0x9200] = 1
    XCTAssertEqual(channel.pollCommand(nowMicroseconds: 110), .pending(overdue: false))
    port.values[0x9200] = 0
    XCTAssertEqual(channel.pollCommand(nowMicroseconds: 120), .complete)

    let fallback = pccTestSubspace(
      type: 5, byteLength: 0, complete: complete, completeMask: 0,
      error: error, errorMask: 0, turnaround: 50)
    var fallbackChannel = try XCTUnwrap(
      PCCChannel(
        subspace: fallback, subspaceID: 2, platformInterruptCapable: false,
        memory: memory, registers: port))
    XCTAssertEqual(
      fallbackChannel.beginHardwareRegisterCommand(periodic: false, nowMicroseconds: 1_000),
      .started)
    XCTAssertEqual(fallbackChannel.pollCommand(nowMicroseconds: 1_049), .pending(overdue: false))
    XCTAssertEqual(fallbackChannel.pollCommand(nowMicroseconds: 1_050), .complete)
    XCTAssertEqual(
      fallbackChannel.beginHardwareRegisterCommand(periodic: false, nowMicroseconds: 1_050),
      .started)
  }

  func testResponderPollAndCompletionFollowInvertedOwnership() throws {
    let memory = PCCMemoryHarness(count: 0x20)
    signaturedMemory(memory, subspace: 2)
    memory.bytes[4] = 1
    memory.bytes[8] = 8
    memory.bytes[12] = 0x55
    let complete = pccTestGAS(bitWidth: 32, accessSize: 3, address: 0x9200)
    let update = pccTestGAS(bitWidth: 32, accessSize: 3, address: 0x9300)
    let port = PCCRegisterHarness()
    port.values[0x9000] = 0
    port.values[0x9200] = 0
    port.values[0x9300] = 0
    let subspace = pccTestSubspace(
      type: 4, byteLength: 0x20, complete: complete, completeMask: 1,
      update: update, updatePreserve: 0, updateSet: 1)
    let geometry = try XCTUnwrap(PCCSharedMemoryGeometry(subspace))
    XCTAssertTrue(pccArmResponderNotificationChannel(port, subspace: subspace))
    XCTAssertEqual(port.values[0x9300], 1)

    guard case .notification(let header) = pccPollResponderNotification(
      memory: memory, registers: port, subspace: subspace, geometry: geometry)
    else {
      XCTFail("expected responder notification")
      return
    }
    XCTAssertEqual(header.command, 0x55)
    XCTAssertEqual(header.payloadBytes, 4)
    XCTAssertTrue(header.notifyOnCompletion)
    XCTAssertEqual(
      pccCompleteResponderNotification(
        memory: memory, registers: port, subspace: subspace, header: header), .completed)
    XCTAssertEqual(port.values[0x9300], 1)
    XCTAssertEqual(port.values[0x9000], 0x5a)
    port.values[0x9200] = 1
    XCTAssertEqual(
      pccPollResponderNotification(
        memory: memory, registers: port, subspace: subspace, geometry: geometry), .none)
  }

}
