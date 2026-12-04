import TarwinArchHostedMachine
import TarwinBoot
import XCTest

@testable import TarwinArchHostedBoot

/// Tarwin-boot's FIFO transport running against the hosted TPM rather than
/// a scripted register file: a real command travels the locality, burst,
/// GO and response sequence of the PC Client FIFO interface.
final class HostedTPMFIFOTests: XCTestCase {
  private func put32(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
    for index in 0..<4 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt32(24 - 8 * index)) }
  }

  /// TPM2_PCR_Read of PCR 0 in the SHA-256 bank, with no authorization
  /// session (TPM 2.0 library specification, part 3).
  private func readPCRCommand() -> [UInt8] {
    var command = [UInt8](repeating: 0, count: 20)
    command[0] = 0x80
    command[1] = 0x01
    put32(UInt32(command.count), into: &command, at: 2)
    put32(0x0000_017e, into: &command, at: 6)  // TPM_CC_PCR_Read
    put32(1, into: &command, at: 10)  // one selection
    command[14] = 0x00
    command[15] = 0x0b  // TPM_ALG_SHA256
    command[16] = 3  // three bytes select PCRs 0...23
    command[17] = 1  // PCR 0
    return command
  }

  func testTarwinBootTransportReadsAPCRFromTheHostedTPM() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let window = HostedTPMWindow(machine.resetDomain.rootOfTrust)
    let command = readPCRCommand()
    var scratch = [UInt8](repeating: 0, count: 4096)
    scratch.replaceSubrange(0..<command.count, with: command)

    try scratch.withUnsafeMutableBytes { bytes in
      var transport = try XCTUnwrap(
        TPMFIFO(registers: window, scratch: bytes, pollLimit: 64))
      let replyBytes = transport.submit(UInt64(command.count))
      XCTAssertGreaterThan(replyBytes, 10)
      XCTAssertEqual(transport.byteAt(0), 0x80)
      XCTAssertEqual(transport.byteAt(1), 0x01)
      XCTAssertEqual(transport.byteAt(6), 0)
      XCTAssertEqual(transport.byteAt(7), 0)
      XCTAssertEqual(transport.byteAt(8), 0)
      XCTAssertEqual(transport.byteAt(9), 0, "TPM_RC_SUCCESS")
      XCTAssertFalse(transport.stopped)

      // A successful command releases the locality, so the same transport
      // can run another command after its scratch is filled again.
      for (offset, byte) in command.enumerated() { transport.putByte(UInt64(offset), value: byte) }
      XCTAssertGreaterThan(transport.submit(UInt64(command.count)), 10)
      XCTAssertEqual(transport.byteAt(9), 0)
    }
  }

  func testATransportFailureIsReportedByTarwinBootsOwnRules() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let window = HostedTPMWindow(machine.resetDomain.rootOfTrust)
    var scratch = [UInt8](repeating: 0, count: 4096)
    // The declared command size in the header is not the submitted size;
    // tarwin-boot refuses it before the device is asked to execute.
    scratch[0] = 0x80
    scratch[1] = 0x01
    scratch[5] = 11
    scratch[9] = 0x7e

    try scratch.withUnsafeMutableBytes { bytes in
      var transport = try XCTUnwrap(
        TPMFIFO(registers: window, scratch: bytes, pollLimit: 64))
      XCTAssertEqual(transport.submit(10), 0)
      XCTAssertFalse(transport.stopped, "the refusal happens before the irreversible execution path")
    }
  }
}
