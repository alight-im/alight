import Darwin
import TarwinArchHostedMachine
import TarwinBoot
import XCTest

@testable import TarwinArchHostedBoot

/// tarwin-boot's production 16550A console running over the hosted UART's
/// real register file, rather than a scripted register mock.
final class HostedSerialConsoleTests: XCTestCase {
  func testTheProductionConsoleStartsAndWritesTheWireExactly() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let port = try XCTUnwrap(HostedSerialPort(machine: machine, divisor: 3))
    switch UART16550.start(registers: port, pollLimit: 128) {
    case .success(var console):
      let report = try console.write("hello\nend\n").get()
      XCTAssertEqual(report.logicalBytes, "hello\nend\n".utf8.count)
      XCTAssertEqual(report.wireBytes, "hello\r\nend\r\n".utf8.count)
      switch console.drain() {
      case .success: break
      case .failure(let failure): XCTFail("the paced wire did not drain: \(failure)")
      }
    case .failure(let failure):
      XCTFail("the hosted UART did not start: \(failure)")
    }
    XCTAssertEqual(port.takeTransmitted(), Array("hello\r\nend\r\n".utf8))
    XCTAssertEqual(port.droppedTransmitCount, 0)
    XCTAssertEqual(port.baudDivisor, 3, "startup preserves firmware's divisor")
    XCTAssertEqual(port.lineControl, 0x03, "startup selects 8N1")
    XCTAssertEqual(port.refusedAccessCount, 0)
  }

  func testBinaryWritesDoNotExpandNewlineAndTransmitterPacingIsReal() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let port = try XCTUnwrap(HostedSerialPort(machine: machine, wireCapacity: 2))
    switch UART16550.start(registers: port, pollLimit: 128) {
    case .success(var console):
      for byte in [UInt8(0x41), 0x0a, 0x42] {
        switch console.writeByte(byte) {
        case .success: break
        case .failure(let failure): XCTFail("binary write failed: \(failure)")
        }
      }
    case .failure(let failure):
      XCTFail("the hosted UART did not start: \(failure)")
    }
    XCTAssertEqual(port.takeTransmitted(max: 2), [0x41, 0x0a])
    XCTAssertEqual(port.takeTransmitted(), [0x42], "the paced wire keeps order as room opens")
  }

  func testStartupEvidenceComesFromDeviceRegistersNotTheAdapter() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let port = try XCTUnwrap(HostedSerialPort(machine: machine))
    // Successful production startup is itself the scratch-round-trip and
    // FIFO-identification evidence: the adapter has no scripted success path.
    switch UART16550.start(registers: port, pollLimit: 128) {
    case .success: break
    case .failure(let failure): XCTFail("the hosted UART did not start: \(failure)")
    }
    XCTAssertEqual(port.transmittedCount, 0, "startup transmits no bytes")
    XCTAssertFalse(port.interruptAsserted, "the early console leaves UART interrupts disabled")
    XCTAssertEqual(port.refusedAccessCount, 0, "every driver access is byte-wide and in window")
  }
}

final class HostedSerialConsoleBenchmarks: XCTestCase {
  private func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) }

  func testByteWriteCostDoesNotGrowWithOutputHistory() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let port = try XCTUnwrap(HostedSerialPort(machine: machine, transmitLogBytes: 32))
    var small: UInt64 = 0
    var large: UInt64 = 0
    switch UART16550.start(registers: port, pollLimit: 128) {
    case .success(var console):
      let beginSmall = now()
      for index in 0..<256 {
        _ = console.writeByte(UInt8(truncatingIfNeeded: index))
      }
      small = (now() - beginSmall) / 256
      let beginLarge = now()
      for index in 0..<4_096 {
        _ = console.writeByte(UInt8(truncatingIfNeeded: index))
      }
      large = (now() - beginLarge) / 4_096
    case .failure(let failure):
      XCTFail("the hosted UART did not start: \(failure)")
    }
    print("benchmark hosted UART writeByte: \(small) ns/byte at 256, \(large) ns/byte at 4096")
    XCTAssertEqual(port.transmittedCount, 4_352)
    XCTAssertLessThan(large, small * 8 + 1_000, "output history must not make each write scan the wire")
  }
}
