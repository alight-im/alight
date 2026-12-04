import LibTesseraTarwin
import NativeDriverKit
import NativeRealTimeClock
import TarwinABI
import TarwinDeviceKit
import XCTest

private final class RecordingGate: NativeGate, @unchecked Sendable {
  let isa: CallISA = .x64
  var results: [CallResult]
  var outputWrites: [Int: (register: Int, values: [UInt64])] = [:]
  var calls: [(number: UInt64, words: [UInt64])] = []

  init(results: [CallResult]) { self.results = results }

  func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    let ordinal = calls.count
    calls.append((number, (0..<8).map { registers[$0] }))
    if let write = outputWrites[ordinal],
      let address = UInt(exactly: registers[write.register]),
      let pointer = UnsafeMutablePointer<UInt64>(bitPattern: address)
    {
      for (index, value) in write.values.enumerated() { pointer[index] = value }
    }
    guard !results.isEmpty else { return CallResult() }
    return results.removeFirst()
  }
}

final class NativeClockSlotTests: XCTestCase {
  func testRegistersComeFromTheSlotsOnlyRangeMappedAsDeviceMemory() throws {
    let gate = RecordingGate(results: [
      CallResult(first: 1),
      CallResult(first: 1, second: 1),
      CallResult(first: 0x0000_7000_0000_0000),
    ])
    gate.outputWrites[1] = (1, [91])
    let slot = NativeClockSlot(gate: gate, mappingBytes: 0x1000)
    let handle = try XCTUnwrap(DeviceSlotHandle(rawValue: 11))

    let registers = slot.registers(handle)

    guard case .success(let backend) = registers else {
      XCTFail("registers failed: \(registers)")
      return
    }
    XCTAssertTrue(backend is VolatileMmioRegisterBackend)
    XCTAssertEqual(gate.calls.map(\.number), [
      TarwinCall.deviceSlotMmioRanges, TarwinCall.deviceSlotMmioRanges, TarwinCall.mmioRangeMap,
    ])
    XCTAssertEqual(Array(gate.calls[0].words.prefix(3)), [11, 0, 0])
    XCTAssertEqual(gate.calls[1].words[2], 1)
    XCTAssertEqual(Array(gate.calls[2].words.prefix(4)), [91, 0, 0x1000, 0])
  }

  func testWiredInterruptBindsAsALevelWaitAndCompletesTheSameObject() throws {
    let gate = RecordingGate(results: [
      CallResult(first: 1),
      CallResult(first: 1, second: 1),
      CallResult(),
      CallResult(),
    ])
    gate.outputWrites[1] = (1, [55])
    let slot = NativeClockSlot(gate: gate, mappingBytes: 0x1000)
    let handle = try XCTUnwrap(DeviceSlotHandle(rawValue: 12))

    guard case .success(let found) = slot.interrupt(handle), let interrupt = found else {
      XCTFail("interrupt failed: \(slot.interrupt(handle))")
      return
    }
    guard case .success = interrupt.bind(port: 77, key: 88) else {
      XCTFail("interrupt bind failed")
      return
    }
    XCTAssertEqual(interrupt.noteDelivery(), .pending)
    guard case .success = interrupt.complete() else {
      XCTFail("interrupt completion failed")
      return
    }

    XCTAssertEqual(gate.calls.map(\.number), [
      TarwinCall.deviceSlotInterrupts, TarwinCall.deviceSlotInterrupts,
      TarwinCall.objectWaitAsync, TarwinCall.interruptComplete,
    ])
    XCTAssertEqual(Array(gate.calls[2].words.prefix(5)), [55, 8, 1, 77, 88])
    XCTAssertEqual(gate.calls[3].words[0], 55)
  }

  func testNoWiredInterruptMeansNoWakeCapableClock() throws {
    let gate = RecordingGate(results: [CallResult(first: 0)])
    let slot = NativeClockSlot(gate: gate, mappingBytes: 0x1000)
    let handle = try XCTUnwrap(DeviceSlotHandle(rawValue: 12))

    switch slot.interrupt(handle) {
    case .success(nil): break
    default: XCTFail("unexpected interrupt answer")
    }
    XCTAssertEqual(gate.calls.count, 1)
  }

  func testPortAndFirmwarePathsFailClosedUntilTheirWireContractsExist() throws {
    let gate = RecordingGate(results: [])
    let slot = NativeClockSlot(gate: gate, mappingBytes: 0x1000)
    let handle = try XCTUnwrap(DeviceSlotHandle(rawValue: 12))

    guard case .failure = slot.ports(handle) else {
      XCTFail("ports unexpectedly succeeded")
      return
    }
    guard case .failure = slot.firmware(handle) else {
      XCTFail("firmware unexpectedly succeeded")
      return
    }
    XCTAssertTrue(gate.calls.isEmpty)
  }
}
