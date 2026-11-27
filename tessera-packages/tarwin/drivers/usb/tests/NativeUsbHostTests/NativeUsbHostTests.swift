import HIDInput
import HIDSensors
import LibTesseraTarwin
import NativeDriverKit
import NativeUsbHost
import TarwinABI
import TarwinDeviceKit
import UsbHost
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

private final class Peers: NativeUsbPeers, @unchecked Sendable {
  var inputSignals: [(slot: UInt8, interface: UInt8)] = []
  var sensorSignals: [(slot: UInt8, interface: UInt8)] = []
  var clientSignals: [UInt16] = []

  func inputStream(device: UsbDeviceInfo, interface: UInt8) throws(DriverError)
    -> InputReportWriter
  {
    throw .unsupported("test peers have no input service")
  }
  func signalInput(slot: UInt8, interface: UInt8) { inputSignals.append((slot, interface)) }
  func sensorStream(device: UsbDeviceInfo, interface: UInt8) throws(DriverError)
    -> SensorSampleWriter
  {
    throw .unsupported("test peers have no sensor service")
  }
  func signalSensors(slot: UInt8, interface: UInt8) { sensorSignals.append((slot, interface)) }
  func signalClient(session: UInt16) { clientSignals.append(session) }
}

final class NativeUsbHostTests: XCTestCase {
  private func environment(_ gate: RecordingGate, registerBytes: UInt64 = 0x3000)
    -> NativeUsbHostEnvironment<RecordingGate>
  {
    NativeUsbHostEnvironment(
      gate: gate, pageBytes: 0x1000, registerBytes: registerBytes, peers: Peers())
  }

  func testRegistersUseTheSlotsOnlyRangeAndTheEnumeratedLength() throws {
    let gate = RecordingGate(results: [
      CallResult(first: 1),
      CallResult(first: 1, second: 1),
      CallResult(first: 0x0000_7000_0000_0000),
    ])
    gate.outputWrites[1] = (1, [91])
    let environment = environment(gate)
    let handle = try XCTUnwrap(DeviceSlotHandle(rawValue: 11))

    let registers = environment.registers(handle)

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
    XCTAssertEqual(Array(gate.calls[2].words.prefix(4)), [91, 0, 0x3000, 0])
  }

  func testInterruptComesFromAnAllocatedVectorWhenTheSlotHasNoWiredLines() throws {
    let gate = RecordingGate(results: [
      CallResult(first: 0),
      CallResult(first: 1, second: 1),
      CallResult(),
      CallResult(),
    ])
    gate.outputWrites[1] = (2, [55])
    let environment = environment(gate)
    let handle = try XCTUnwrap(DeviceSlotHandle(rawValue: 12))

    guard case .success(let source) = environment.interrupt(handle) else {
      XCTFail("interrupt failed")
      return
    }
    guard case .success = source.bind(port: 77, key: 88) else {
      XCTFail("interrupt bind failed")
      return
    }
    XCTAssertEqual(source.noteDelivery(), .pending)
    guard case .success = source.complete() else {
      XCTFail("interrupt completion failed")
      return
    }

    XCTAssertEqual(gate.calls.map(\.number), [
      TarwinCall.deviceSlotInterrupts, TarwinCall.deviceSlotAllocateVectors,
      TarwinCall.objectWaitAsync, TarwinCall.interruptComplete,
    ])
    XCTAssertEqual(Array(gate.calls[1].words.prefix(2)), [12, 1])
    XCTAssertEqual(Array(gate.calls[2].words.prefix(5)), [55, 8, 1, 77, 88])
    XCTAssertEqual(gate.calls[3].words[0], 55)
  }

  func testDmaMemoryIsCreatedMappedPinnedAndReleasedInTheKernelOrder() throws {
    let backing = UnsafeMutableRawPointer.allocate(byteCount: 0x2000, alignment: 0x1000)
    backing.initializeMemory(as: UInt8.self, repeating: 0, count: 0x2000)
    defer { backing.deallocate() }
    let backingAddress = UInt64(UInt(bitPattern: backing))
    let iova: UInt64 = 0x0000_0004_0000_0000
    let gate = RecordingGate(results: [
      CallResult(first: 77),
      CallResult(first: 101),
      CallResult(first: backingAddress),
      CallResult(first: 201, second: iova),
      CallResult(), CallResult(), CallResult(),
    ])
    let environment = environment(gate)
    let handle = try XCTUnwrap(DeviceSlotHandle(rawValue: 13))

    guard case .success(let memory) = environment.memory(handle) else {
      XCTFail("memory failed")
      return
    }
    guard case .success(let base) = memory.allocate(bytes: 5_000) else {
      XCTFail("allocation failed")
      return
    }
    XCTAssertEqual(base, iova)
    let written: [UInt8] = [1, 2, 3, 4]
    guard case .success = memory.write(iova + 17, written) else {
      XCTFail("write failed")
      return
    }
    XCTAssertEqual(memory.read(iova + 17, count: written.count), .success(written))
    XCTAssertEqual(Array(UnsafeRawBufferPointer(start: backing + 17, count: written.count)), written)
    guard case .failure = memory.read(iova + 0x1fff, count: 2) else {
      XCTFail("out-of-range read unexpectedly succeeded")
      return
    }
    guard case .failure = memory.write(iova + 0x4000, [1]) else {
      XCTFail("unallocated write unexpectedly succeeded")
      return
    }

    memory.release(iova, bytes: 5_000)
    guard case .failure = memory.read(iova, count: 1) else {
      XCTFail("released memory unexpectedly remained live")
      return
    }

    XCTAssertEqual(gate.calls.map(\.number), [
      TarwinCall.deviceSlotIommuDomain, TarwinCall.memoryCreate, TarwinCall.memoryMap,
      TarwinCall.dmaBufferCreate, TarwinCall.handleClose, TarwinCall.memoryUnmap,
      TarwinCall.handleClose,
    ])
    XCTAssertEqual(Array(gate.calls[1].words.prefix(2)), [0x2000, 4])
    XCTAssertEqual(Array(gate.calls[2].words.prefix(4)), [101, 0, 0x2000, 3])
    XCTAssertEqual(Array(gate.calls[3].words.prefix(5)), [77, 101, 0, 0x2000, 3])
    XCTAssertEqual(gate.calls[4].words[0], 201)
    XCTAssertEqual(Array(gate.calls[5].words.prefix(2)), [backingAddress, 0x2000])
    XCTAssertEqual(gate.calls[6].words[0], 101)
  }

  func testDmaMapFailureUnwindsTheCpuMappingAndMemoryObject() throws {
    let backing = UnsafeMutableRawPointer.allocate(byteCount: 0x1000, alignment: 0x1000)
    defer { backing.deallocate() }
    let backingAddress = UInt64(UInt(bitPattern: backing))
    let gate = RecordingGate(results: [
      CallResult(first: 77),
      CallResult(first: 101),
      CallResult(first: backingAddress),
      CallResult(status: 30),
      CallResult(), CallResult(),
    ])
    let environment = environment(gate)
    let handle = try XCTUnwrap(DeviceSlotHandle(rawValue: 13))
    guard case .success(let memory) = environment.memory(handle) else {
      XCTFail("memory failed")
      return
    }

    guard case .failure = memory.allocate(bytes: 1) else {
      XCTFail("allocation unexpectedly succeeded")
      return
    }

    XCTAssertEqual(gate.calls.map(\.number), [
      TarwinCall.deviceSlotIommuDomain, TarwinCall.memoryCreate, TarwinCall.memoryMap,
      TarwinCall.dmaBufferCreate, TarwinCall.memoryUnmap, TarwinCall.handleClose,
    ])
    XCTAssertEqual(Array(gate.calls[4].words.prefix(2)), [backingAddress, 0x1000])
    XCTAssertEqual(gate.calls[5].words[0], 101)
  }

  func testAMisalignedKernelIovaIsRejectedAndUnwound() throws {
    let backing = UnsafeMutableRawPointer.allocate(byteCount: 0x1000, alignment: 0x1000)
    defer { backing.deallocate() }
    let backingAddress = UInt64(UInt(bitPattern: backing))
    let gate = RecordingGate(results: [
      CallResult(first: 77),
      CallResult(first: 101),
      CallResult(first: backingAddress),
      CallResult(first: 201, second: 0x1001),
      CallResult(), CallResult(), CallResult(),
    ])
    let environment = environment(gate)
    let handle = try XCTUnwrap(DeviceSlotHandle(rawValue: 13))
    guard case .success(let memory) = environment.memory(handle) else {
      XCTFail("memory failed")
      return
    }

    guard case .failure = memory.allocate(bytes: 1) else {
      XCTFail("misaligned kernel mapping unexpectedly succeeded")
      return
    }

    XCTAssertEqual(gate.calls.map(\.number), [
      TarwinCall.deviceSlotIommuDomain, TarwinCall.memoryCreate, TarwinCall.memoryMap,
      TarwinCall.dmaBufferCreate, TarwinCall.handleClose, TarwinCall.memoryUnmap,
      TarwinCall.handleClose,
    ])
    XCTAssertEqual(gate.calls[4].words[0], 201)
    XCTAssertEqual(Array(gate.calls[5].words.prefix(2)), [backingAddress, 0x1000])
    XCTAssertEqual(gate.calls[6].words[0], 101)
  }

  func testDelaySleepsUntilTheMonotonicDeadline() {
    let gate = RecordingGate(results: [
      CallResult(first: 1_000), CallResult(), CallResult(first: 3_000),
    ])
    let environment = environment(gate)

    environment.delay().wait(microseconds: 2)

    XCTAssertEqual(gate.calls.map(\.number), [
      TarwinCall.timeRead, TarwinCall.threadSleep, TarwinCall.timeRead,
    ])
    XCTAssertEqual(gate.calls[1].words[0], 3_000)
  }

  /// Benchmark: an interior DMA access does not scan the live allocations.
  /// The first allocation is measured before and after 63 unrelated ones.
  func testDmaInteriorAccessCostStaysFlatWithLiveAllocations() throws {
    let count = 64
    let bytes = count * 0x1000
    let backing = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 0x1000)
    backing.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
    defer { backing.deallocate() }
    let backingAddress = UInt64(UInt(bitPattern: backing))
    let firstIova: UInt64 = 0x0000_0005_0000_0000
    var results = [CallResult(first: 77)]
    for index in 0..<count {
      results.append(CallResult(first: UInt64(1_000 + index)))
      results.append(CallResult(first: backingAddress + UInt64(index * 0x1000)))
      results.append(CallResult(
        first: UInt64(2_000 + index), second: firstIova + UInt64(index * 0x1000)))
    }
    let gate = RecordingGate(results: results)
    let environment = environment(gate)
    let handle = try XCTUnwrap(DeviceSlotHandle(rawValue: 13))
    guard case .success(let memory) = environment.memory(handle) else {
      XCTFail("memory failed")
      return
    }
    func allocate(_ index: Int) throws -> UInt64 {
      var address: UInt64?
      if case .success(let allocated) = memory.allocate(bytes: 1) { address = allocated }
      return try XCTUnwrap(address)
    }
    let first = try allocate(0)
    let clock = ContinuousClock()
    func batch() -> Duration {
      clock.measure {
        for iteration in 0..<20_000 {
          guard case .success = memory.read(
            first + UInt64(iteration % 64), count: 1)
          else { XCTFail("interior read failed"); return }
        }
      }
    }
    _ = batch()
    let early = batch()
    for index in 1..<count { _ = try allocate(index) }
    let late = batch()
    print(
      "native USB DMA interior access: \(late / 20_000) with \(count) live allocations",
      "(\(early / 20_000) with one)")
    XCTAssertLessThan(late, early * 4 + .milliseconds(5))
  }

  func testPeerSignalsStayWithThePeerTransport() {
    let peers = Peers()
    let gate = RecordingGate(results: [])
    let environment = NativeUsbHostEnvironment(
      gate: gate, pageBytes: 0x1000, registerBytes: 0x3000, peers: peers)

    environment.signalInput(slot: 2, interface: 3)
    environment.signalSensors(slot: 4, interface: 5)
    environment.signalClient(session: 6)

    XCTAssertEqual(peers.inputSignals.map { [$0.slot, $0.interface] }, [[2, 3]])
    XCTAssertEqual(peers.sensorSignals.map { [$0.slot, $0.interface] }, [[4, 5]])
    XCTAssertEqual(peers.clientSignals, [6])
    XCTAssertTrue(gate.calls.isEmpty)
  }
}
