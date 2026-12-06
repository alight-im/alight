import TarwinArchHostedMachine
import Tarboot
import TarwinBoot
import XCTest

/// tarboot's production SoC measurement path over the hosted TPM, with the
/// resulting event log verified against the TPM's live PCR registers rather
/// than against a replay alone.
final class HostedTPMMeasuredBootTests: XCTestCase {
  private typealias Transport = TPMFIFO<HostedTPMWindow>

  private func withTransport<Result>(
    _ body: (inout Transport) throws -> Result
  ) throws -> Result {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    var scratch = [UInt8](repeating: 0, count: 4096)
    return try scratch.withUnsafeMutableBytes { bytes in
      var transport = try XCTUnwrap(
        TPMFIFO(registers: HostedTPMWindow(machine.resetDomain.rootOfTrust), scratch: bytes, pollLimit: 64))
      return try body(&transport)
    }
  }

  @discardableResult
  private func execute(_ command: [UInt8], through transport: inout Transport) throws -> UInt64 {
    for (offset, byte) in command.enumerated() {
      transport.putByte(UInt64(offset), value: byte)
    }
    let replySize = transport.submit(UInt64(command.count))
    XCTAssertGreaterThan(replySize, 10)
    XCTAssertEqual(transport.byteAt(6), 0)
    XCTAssertEqual(transport.byteAt(7), 0)
    XCTAssertEqual(transport.byteAt(8), 0)
    XCTAssertEqual(transport.byteAt(9), 0, "TPM_RC_SUCCESS")
    return replySize
  }

  /// TPM2_PCR_Read of one SHA-256 PCR. The digest answer is a TPMT_HA:
  /// algorithm selector followed by the register bytes.
  private func livePCR(_ pcr: UInt8, transport: inout Transport) throws -> InlineArray<32, UInt8> {
    try execute(TPMTestWire.readPCR(pcr), through: &transport)
    XCTAssertEqual(transport.byteAt(28), 0x00)
    XCTAssertEqual(transport.byteAt(29), 0x0b, "TPM_ALG_SHA256")
    var digest = InlineArray<32, UInt8>(repeating: 0)
    for index in 0..<32 { digest[index] = transport.byteAt(UInt64(30 + index)) }
    return digest
  }

  func testTarbootMeasurementBindsItsLogToLiveHostedPCRs() throws {
    try withTransport { transport in
      XCTAssertTrue(startSoCTPM(&transport), "an already started hosted TPM is accepted")
      var bootSet = [UInt8](repeating: 0, count: 733)
      for index in bootSet.indices { bootSet[index] = UInt8(truncatingIfNeeded: index &* 11 + 7) }
      let configuration = Array("hosted-measured-boot".utf8)
      var logStorage = [UInt8](repeating: 0, count: Int(socBootSetEventLogBytes))

      try bootSet.withUnsafeBytes { bootSetBytes in
        try configuration.withUnsafeBytes { configurationBytes in
          try logStorage.withUnsafeMutableBytes { logBytes in
            var measurement = try XCTUnwrap(beginSoCEventLog(logBytes))
            XCTAssertTrue(
              measureSoCBootSet(
                &transport, state: &measurement, log: logBytes,
                bootSet: bootSetBytes, configuration: configurationBytes))
            XCTAssertEqual(measurement.used, socBootSetEventLogBytes)

            let verified = verifyMeasuredBootLog(
              UnsafeRawBufferPointer(logBytes), bootSet: bootSetBytes
            ) { pcr in
              try? livePCR(pcr, transport: &transport)
            }
            guard case .success(let evidence) = verified else {
              XCTFail("the production measurement did not verify against live PCRs: \(verified)")
              return
            }
            XCTAssertFalse(evidence.developerMode)
            XCTAssertTrue((0..<32).contains { evidence.pcr8[$0] != 0 })
            XCTAssertTrue((0..<32).contains { evidence.pcr9[$0] != 0 })

            var substituted = bootSet
            substituted[0] ^= 1
            let substitution = substituted.withUnsafeBytes { altered in
              verifyMeasuredBootLog(
                UnsafeRawBufferPointer(logBytes), bootSet: altered
              ) { pcr in
                try? livePCR(pcr, transport: &transport)
              }
            }
            guard case .failure(.bootSetDigestMismatch) = substitution else {
              XCTFail("a different boot set must not be admitted by the pinned log")
              return
            }
          }
        }
      }
    }
  }
}
