import LibTesseraTarwin
import NativeDriverKit
import TarwinABI
import XCTest

private struct RecordingGate: NativeGate {
  let isa: CallISA = .x64
  var results: [CallResult]
  var outputWrites: [Int: (register: Int, values: [UInt64])] = [:]
  var calls: [(number: UInt64, words: [UInt64])] = []
  var closed: [[UInt64]] = []
  var firmwareInputs: [[UInt64]] = []

  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    let ordinal = calls.count
    calls.append((number, (0..<8).map { registers[$0] }))
    if let write = outputWrites[ordinal],
      let address = UInt(exactly: registers[write.register]),
      let pointer = UnsafeMutablePointer<UInt64>(bitPattern: address)
    {
      for (index, value) in write.values.enumerated() { pointer[index] = value }
    }
    if number == TarwinCall.deviceSlotFirmwareCall,
      let address = UInt(exactly: registers[2])
    {
      let count = Int(registers[3])
      let pointer = UnsafePointer<UInt64>(bitPattern: address)
      firmwareInputs.append((0..<count).map { pointer![$0] })
    }
    if number == TarwinCall.handleCloseMany,
      let address = UInt(exactly: registers[0])
    {
      let count = Int(registers[1])
      let pointer = UnsafePointer<UInt64>(bitPattern: address)
      closed.append((0..<count).map { pointer![$0] })
    }
    guard !results.isEmpty else { return CallResult() }
    return results.removeFirst()
  }
}

final class NativeDeviceAccessTests: XCTestCase {
  func testDeviceRootCreateSlotCarriesRootNodeAndDriver() throws {
    var gate = RecordingGate(results: [CallResult(first: 77)])
    let root = try XCTUnwrap(NativeDeviceRoot(handle: 9))
    let slot = try root.createSlot(node: 44, driver: 55, gate: &gate)
    XCTAssertEqual(slot.handle, 77)
    XCTAssertEqual(gate.calls.map(\.number), [TarwinCall.deviceRootCreateSlot])
    XCTAssertEqual(Array(gate.calls[0].words.prefix(3)), [9, 44, 55])
    XCTAssertThrowsError(try root.createSlot(node: 0, driver: 55, gate: &gate)) {
      XCTAssertEqual($0 as? NativeDeviceError, .invalidArgument)
    }
  }

  func testMmioRangesAreCountedThenFetchedExactly() throws {
    var gate = RecordingGate(results: [
      CallResult(first: 2),
      CallResult(first: 2, second: 2),
    ])
    gate.outputWrites[1] = (1, [91, 92])
    let slot = try XCTUnwrap(NativeDeviceSlot(handle: 11))

    let ranges = try slot.mmioRanges(gate: &gate)

    XCTAssertEqual(ranges.map(\.handle), [91, 92])
    XCTAssertEqual(gate.calls.map(\.number), [
      TarwinCall.deviceSlotMmioRanges, TarwinCall.deviceSlotMmioRanges,
    ])
    XCTAssertEqual(Array(gate.calls[0].words.prefix(3)), [11, 0, 0])
    XCTAssertEqual(gate.calls[1].words[0], 11)
    XCTAssertNotEqual(gate.calls[1].words[1], 0)
    XCTAssertEqual(gate.calls[1].words[2], 2)
  }

  func testWiredInterruptsAndAllocatedVectorsUseExactCapacities() throws {
    var gate = RecordingGate(results: [
      CallResult(first: 1),
      CallResult(first: 1, second: 1),
      CallResult(first: 2, second: 2),
    ])
    gate.outputWrites[1] = (1, [55])
    gate.outputWrites[2] = (2, [71, 72])
    let slot = try XCTUnwrap(NativeDeviceSlot(handle: 12))

    let wired = try slot.interrupts(gate: &gate)
    let vectors = try slot.allocateVectors(count: 2, gate: &gate)

    XCTAssertEqual(wired.map(\.handle), [55])
    XCTAssertEqual(vectors.map(\.handle), [71, 72])
    XCTAssertEqual(gate.calls.map(\.number), [
      TarwinCall.deviceSlotInterrupts,
      TarwinCall.deviceSlotInterrupts,
      TarwinCall.deviceSlotAllocateVectors,
    ])
    XCTAssertEqual(Array(gate.calls[0].words.prefix(3)), [12, 0, 0])
    XCTAssertEqual(gate.calls[1].words[2], 1)
    XCTAssertEqual(gate.calls[2].words[0], 12)
    XCTAssertEqual(gate.calls[2].words[1], 2)
    XCTAssertNotEqual(gate.calls[2].words[2], 0)
    XCTAssertEqual(gate.calls[2].words[3], 2)
  }

  func testMalformedVectorPublicationIsClosedBeforeThrowing() {
    var gate = RecordingGate(results: [
      CallResult(first: 1, second: 2),
      CallResult(),
    ])
    gate.outputWrites[0] = (2, [77, 78])
    let slot = NativeDeviceSlot(handle: 12)!

    XCTAssertThrowsError(try slot.allocateVectors(count: 2, gate: &gate)) {
      XCTAssertEqual($0 as? NativeDeviceError, .malformedReply)
    }
    XCTAssertEqual(gate.closed, [[77, 78]])
  }

  func testMapCompletePowerAndResetUseTheirWireArguments() throws {
    var gate = RecordingGate(results: [
      CallResult(first: 0x0000_7f00_0000_0000),
      CallResult(),
      CallResult(),
      CallResult(),
    ])
    let range = try XCTUnwrap(NativeMmioRange(handle: 31))
    let interrupt = try XCTUnwrap(NativeInterrupt(handle: 32))
    let slot = try XCTUnwrap(NativeDeviceSlot(handle: 12))

    let address = try range.map(offset: 0x2000, bytes: 0x1000, cache: .writeCombining, gate: &gate)
    try interrupt.complete(gate: &gate)
    try slot.setPowerState(.d3cold, gate: &gate)
    try slot.reset(.function, gate: &gate)

    XCTAssertEqual(address, 0x0000_7f00_0000_0000)
    XCTAssertEqual(gate.calls.map(\.number), [
      TarwinCall.mmioRangeMap,
      TarwinCall.interruptComplete,
      TarwinCall.deviceSlotSetPowerState,
      TarwinCall.deviceSlotReset,
    ])
    XCTAssertEqual(Array(gate.calls[0].words.prefix(4)), [31, 0x2000, 0x1000, 1])
    XCTAssertEqual(gate.calls[1].words[0], 32)
    XCTAssertEqual(Array(gate.calls[2].words.prefix(2)), [12, 4])
    XCTAssertEqual(Array(gate.calls[3].words.prefix(2)), [12, 1])
  }

  func testConfigSpaceValidatesShapeAndUsesFilteredKernelAccess() throws {
    var gate = RecordingGate(results: [CallResult(first: 0x89ab), CallResult()])
    let slot = try XCTUnwrap(NativeDeviceSlot(handle: 12))
    let config = NativeConfigSpace(slot: slot)

    let value = try config.read(offset: 2, width: 2, gate: &gate)
    try config.write(offset: 4, width: 1, value: 0x7f, gate: &gate)

    XCTAssertEqual(value, 0x89ab)
    XCTAssertEqual(gate.calls.map(\.number), [
      TarwinCall.deviceSlotConfigRead, TarwinCall.deviceSlotConfigWrite,
    ])
    XCTAssertEqual(Array(gate.calls[0].words.prefix(3)), [12, 2, 2])
    XCTAssertEqual(Array(gate.calls[1].words.prefix(4)), [12, 4, 1, 0x7f])

    let entered = gate.calls.count
    XCTAssertThrowsError(try config.read(offset: 3, width: 2, gate: &gate)) {
      XCTAssertEqual($0 as? NativeDeviceError, .invalidArgument)
    }
    XCTAssertThrowsError(try config.write(offset: 4, width: 1, value: 0x100, gate: &gate)) {
      XCTAssertEqual($0 as? NativeDeviceError, .invalidArgument)
    }
    XCTAssertEqual(gate.calls.count, entered)
  }

  func testFirmwareCallCarriesExactScalarInputAndOutputContracts() throws {
    var gate = RecordingGate(results: [CallResult(first: 2, second: 0)])
    gate.outputWrites[0] = (4, [0xaa, 0xbb])
    let slot = try XCTUnwrap(NativeDeviceSlot(handle: 12))

    let output = try slot.firmwareCall(
      service: 7, inputs: [1, 2, 3], outputCount: 2, gate: &gate)

    XCTAssertEqual(output, [0xaa, 0xbb])
    XCTAssertEqual(gate.calls.map(\.number), [TarwinCall.deviceSlotFirmwareCall])
    XCTAssertEqual(gate.calls[0].words[0], 12)
    XCTAssertEqual(gate.calls[0].words[1], 7)
    XCTAssertNotEqual(gate.calls[0].words[2], 0)
    XCTAssertEqual(gate.calls[0].words[3], 3)
    XCTAssertNotEqual(gate.calls[0].words[4], 0)
    XCTAssertEqual(gate.calls[0].words[5], 2)
    XCTAssertEqual(gate.firmwareInputs, [[1, 2, 3]])
  }

  func testFirmwareCallRejectsUnrepresentableContractsBeforeEntry() {
    var gate = RecordingGate(results: [])
    let slot = NativeDeviceSlot(handle: 12)!

    XCTAssertThrowsError(
      try slot.firmwareCall(
        service: 256, inputs: [], outputCount: 0, gate: &gate)
    ) {
      XCTAssertEqual($0 as? NativeDeviceError, .invalidArgument)
    }
    XCTAssertThrowsError(
      try slot.firmwareCall(
        service: 1, inputs: [UInt64](repeating: 0, count: 17), outputCount: 0, gate: &gate)
    ) {
      XCTAssertEqual($0 as? NativeDeviceError, .invalidArgument)
    }
    XCTAssertTrue(gate.calls.isEmpty)
  }

  func testKernelErrorsKeepTheirStatusAndDetail() {
    var gate = RecordingGate(results: [CallResult(status: 0x5_0000_0004, detail: 83)])
    let slot = NativeDeviceSlot(handle: 12)!

    XCTAssertThrowsError(try slot.reset(.bus, gate: &gate)) {
      let error = $0 as? NativeDeviceError
      XCTAssertEqual(error?.status, 0x5_0000_0004)
      XCTAssertEqual(error?.detail, 83)
    }
  }
}
