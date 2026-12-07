import TarwinArchHostedDebug
import TarwinArchHostedMachine
import TarwinDebugImage
import XCTest

/// The debug-image port tests. These are not scripted device models: the
/// serial bytes pass through the hosted UART's divisor latch, FIFOs and wire,
/// and the storage bytes pass through the hosted NVMe controller's reset,
/// admin-queue, I/O-queue, DMA and medium behavior.
final class DebugPortsTests: XCTestCase {
  private func makeMachine() throws -> HostedMachine {
    try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 10_000)))
  }

  func testPolledSerialTransmitsAndReceivesThroughTheHostedUART() throws {
    let machine = try makeMachine()
    let port = try XCTUnwrap(HostedSerialPort(machine: machine, divisor: 3))
    let serial = try XCTUnwrap(PolledSerial16550(registers: port, divisor: 1))

    for byte in Array("db".utf8) {
      XCTAssertTrue(serial.send(byte, wait: { true }))
    }
    XCTAssertEqual(port.takeTransmitted(), Array("db".utf8))
    XCTAssertEqual(port.receive([0x6b, 0x0a]), 2)
    XCTAssertEqual(serial.receive(), 0x6b)
    XCTAssertEqual(serial.receive(), 0x0a)
    XCTAssertNil(serial.receive())
    XCTAssertEqual(port.baudDivisor, 1)
    XCTAssertEqual(port.refusedAccessCount, 0)
  }

  private func makeNVMeComposition(
    machine: HostedMachine, blocks: UInt64, windowPages: Int = 20
  ) throws -> HostedDebugNVMeComposition {
    let namespace = try XCTUnwrap(HostedNVMeNamespaceDescription(blocks: blocks))
    return try XCTUnwrap(
      HostedDebugNVMeComposition(
        machine: machine, namespaces: [namespace], nvmePageCount: windowPages,
        executionTicks: 100, readyTicks: 50))
  }

  private func writeOneBlock(
    _ composition: HostedDebugNVMeComposition, firstBlock: UInt64, seed: UInt8
  ) throws -> UInt64? {
    guard var writer = composition.makeWriter(
      partition: DumpPartition(firstBlock: firstBlock, blockCount: 2))
    else { return nil }
    let blockBytes = Int(writer.blockBytes)
    for index in 0..<blockBytes {
      writer.transfer[index] = seed &+ UInt8(truncatingIfNeeded: index)
    }
    let before = composition.nvme.machine.counter()
    let wrote = writer.write(block: 0, blocks: 1)
    let flushed = writer.flush()
    guard wrote, flushed else { return nil }
    return composition.nvme.machine.counter() - before
  }

  func testPolledNVMeWriterStoresBytesThroughTheHostedControllerAndMedium() throws {
    let machine = try makeMachine()
    let composition = try makeNVMeComposition(machine: machine, blocks: 64)
    guard var writer = composition.makeWriter(
      partition: DumpPartition(firstBlock: 4, blockCount: 4))
    else {
      XCTFail("the hosted controller refused the production polled writer")
      return
    }

    XCTAssertEqual(writer.blockBytes, UInt64(HostedNVMeController.blockBytes))
    for index in 0..<Int(writer.blockBytes) {
      writer.transfer[index] = UInt8(truncatingIfNeeded: 11 &+ index * 37)
    }
    XCTAssertTrue(writer.write(block: 0, blocks: 1))
    XCTAssertTrue(writer.flush())
    XCTAssertEqual(
      composition.nvme.controller.mediumByte(nsid: 1, block: 4, byte: 0), 11)
    XCTAssertEqual(
      composition.nvme.controller.mediumByte(nsid: 1, block: 4, byte: 1), 48)
    XCTAssertEqual(
      composition.nvme.controller.mediumByte(nsid: 1, block: 4, byte: 4095),
      UInt8(truncatingIfNeeded: 11 + 4095 * 37))
    XCTAssertEqual(composition.nvme.controller.mediumByte(nsid: 1, block: 3, byte: 0), 0)
    XCTAssertFalse(writer.write(block: 4, blocks: 1))
    XCTAssertTrue(composition.teardown())
  }

  func testPolledNVMeWriteCostDoesNotScanTheNamespace() throws {
    let smallMachine = try makeMachine()
    let small = try makeNVMeComposition(machine: smallMachine, blocks: 64)
    let largeMachine = try makeMachine()
    let large = try makeNVMeComposition(machine: largeMachine, blocks: 4096)

    let smallCost = try XCTUnwrap(writeOneBlock(small, firstBlock: 4, seed: 3))
    let largeCost = try XCTUnwrap(writeOneBlock(large, firstBlock: 4000, seed: 3))
    XCTAssertEqual(largeCost, smallCost)
    XCTAssertEqual(large.nvme.controller.mediumByte(nsid: 1, block: 4000, byte: 0), 3)
    XCTAssertTrue(small.teardown())
    XCTAssertTrue(large.teardown())
  }
}
