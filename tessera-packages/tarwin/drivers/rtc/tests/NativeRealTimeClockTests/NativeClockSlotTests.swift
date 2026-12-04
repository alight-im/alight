import LibTesseraTarwin
import NativeDriverKit
import NativeRealTimeClock
import RealTimeClockDriver
import TarwinABI
import TarwinDeviceKit
import XCTest

private final class RecordingGate: NativeGate, @unchecked Sendable {
  let isa: CallISA = .x64
  var results: [CallResult]
  var outputWrites: [Int: (register: Int, values: [UInt64])] = [:]
  var inputReads: [Int: (register: Int, count: Int)] = [:]
  var inputs: [[UInt64]] = []
  var calls: [(number: UInt64, words: [UInt64])] = []

  init(results: [CallResult]) { self.results = results }

  func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    let ordinal = calls.count
    calls.append((number, (0..<8).map { registers[$0] }))
    if let read = inputReads[ordinal],
      let address = UInt(exactly: registers[read.register]),
      let pointer = UnsafePointer<UInt64>(bitPattern: address)
    {
      inputs.append((0..<read.count).map { pointer[$0] })
    } else { inputs.append([]) }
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

  func testPortPathFailsClosedUntilItsWireContractExists() throws {
    let gate = RecordingGate(results: [])
    let slot = NativeClockSlot(gate: gate, mappingBytes: 0x1000)
    let handle = try XCTUnwrap(DeviceSlotHandle(rawValue: 12))

    guard case .failure = slot.ports(handle) else {
      XCTFail("ports unexpectedly succeeded")
      return
    }
    XCTAssertTrue(gate.calls.isEmpty)
  }

  func testTimeAlarmFirmwareTravelsTheScalarServiceContract() throws {
    let gate = RecordingGate(results: [
      CallResult(first: 1), CallResult(first: 2), CallResult(first: 1),
      CallResult(first: 1), CallResult(first: 1), CallResult(first: 1),
      CallResult(first: 1),
    ])
    // The second call is _GRT: its two output words are the packed time buffer.
    gate.outputWrites[1] = (4, [
      0x0005_0403_0201_07e8, 0x0000_0000_0000_012c,
    ])
    gate.inputReads[2] = (2, 2)
    let slot = NativeClockSlot(gate: gate, mappingBytes: 0x1000)
    let handle = try XCTUnwrap(DeviceSlotHandle(rawValue: 12))
    guard case .success(let firmware) = slot.firmware(handle) else {
      XCTFail("firmware adapter was not made")
      return
    }

    guard case .success(.integer(let capabilities)) = firmware.evaluate("_GCP", []) else {
      XCTFail("_GCP failed")
      return
    }
    XCTAssertEqual(capabilities, 0)
    guard case .success(.buffer(let time)) = firmware.evaluate("_GRT", []) else {
      XCTFail("_GRT failed")
      return
    }
    XCTAssertEqual(time, [0xe8, 0x07, 1, 2, 3, 4, 5, 0, 0x2c, 1, 0, 0, 0, 0, 0, 0])
    let setTime: [UInt8] = [0xe9, 0x07, 6, 7, 8, 9, 10, 0, 0x2d, 1, 0, 0, 0, 0, 0, 0]
    guard case .success(.integer(0)) = firmware.evaluate("_SRT", [.buffer(setTime)]) else {
      XCTFail("_SRT failed")
      return
    }
    for (method, arguments) in [
      ("_GWS", [ClockFirmwareValue.integer(1)]),
      ("_CWS", [ClockFirmwareValue.integer(1)]),
      ("_STP", [ClockFirmwareValue.integer(1), ClockFirmwareValue.integer(0)]),
      ("_STV", [ClockFirmwareValue.integer(1), ClockFirmwareValue.integer(60)]),
    ] {
      guard case .success(.integer(0)) = firmware.evaluate(method, arguments) else {
        XCTFail("\(method) failed")
        return
      }
    }

    XCTAssertEqual(gate.calls.map(\.number), Array(repeating: TarwinCall.deviceSlotFirmwareCall, count: 7))
    XCTAssertEqual(gate.calls.map { $0.words[1] }, [0, 1, 2, 3, 4, 5, 6])
    XCTAssertEqual(gate.calls.map { $0.words[3] }, [0, 0, 2, 1, 1, 2, 2])
    XCTAssertEqual(gate.calls.map { $0.words[5] }, [1, 2, 1, 1, 1, 1, 1])
    XCTAssertEqual(gate.inputs[2], [
      0x000a_0908_0706_07e9, 0x0000_0000_0000_012d,
    ])
  }

  func testMalformedTimeAlarmMethodRequestsNeverEnterTheKernel() throws {
    let gate = RecordingGate(results: [])
    let slot = NativeClockSlot(gate: gate, mappingBytes: 0x1000)
    let handle = try XCTUnwrap(DeviceSlotHandle(rawValue: 12))
    guard case .success(let firmware) = slot.firmware(handle) else {
      XCTFail("firmware adapter was not made")
      return
    }

    guard case .failure = firmware.evaluate("_XXX", []) else {
      XCTFail("unknown method unexpectedly succeeded")
      return
    }
    guard case .failure = firmware.evaluate("_GWS", []) else {
      XCTFail("short _GWS unexpectedly succeeded")
      return
    }
    guard case .failure = firmware.evaluate("_SRT", [.buffer([1, 2, 3])]) else {
      XCTFail("short _SRT buffer unexpectedly succeeded")
      return
    }
    XCTAssertTrue(gate.calls.isEmpty)
  }
}
