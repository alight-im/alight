import Foundation
import TarwinArchHostedMachine
import Tarboot
import TarwinBoot
import XCTest

@testable import TarwinArchHostedBoot

/// Anti-rollback floor validation over the hosted TPM: production command
/// encoding and validation, real NV counter semantics, exact pinned Names,
/// bounded increments and boot-lifetime write locking.
final class HostedTPMSecurityFloorTests: XCTestCase {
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

  private func execute(_ command: [UInt8], through transport: inout Transport) throws {
    for (offset, byte) in command.enumerated() {
      transport.putByte(UInt64(offset), value: byte)
    }
    let replySize = transport.submit(UInt64(command.count))
    XCTAssertGreaterThan(replySize, 10)
    XCTAssertEqual(transport.byteAt(6), 0)
    XCTAssertEqual(transport.byteAt(7), 0)
    XCTAssertEqual(transport.byteAt(8), 0)
    XCTAssertEqual(transport.byteAt(9), 0, "TPM_RC_SUCCESS")
  }

  /// Define and initialize the pinned counter as the factory does. The first
  /// increment is significant beyond its value: TPMA_NV.WRITTEN cannot be set
  /// by NV_DefineSpace, so only this irreversible act creates the initialized
  /// public area whose Name production pins.
  private func provisionCounter(
    writer: TPMCounterWriter, through transport: inout Transport
  ) throws {
    let initializedAttributes: UInt32 = writer == .platformHierarchy
      ? 0x6204_0011 : 0x6204_4014
    try execute(
      TPMTestWire.defineNV(
        index: socSecurityFloorNVIndex,
        attributes: initializedAttributes & ~0x2000_0000,
        dataSize: 8),
      through: &transport)
    let authority: UInt32 = writer == .platformHierarchy
      ? 0x4000_000c : socSecurityFloorNVIndex
    try execute(
      TPMTestWire.incrementNV(authority: authority, index: socSecurityFloorNVIndex),
      through: &transport)
  }

  private func withName<Result>(
    writer: TPMCounterWriter, locked: Bool = false,
    _ body: (UnsafeRawBufferPointer) throws -> Result
  ) throws -> Result {
    let digest: InlineArray<32, UInt8>?
    switch (writer, locked) {
    case (.platformHierarchy, false):
      digest = socSecurityFloorNVName()
    case (.indexUntilLocked, false):
      digest = firmwareSecurityFloorNVName()
    case (.indexUntilLocked, true):
      digest = tpmNVIndexName(
        index: socSecurityFloorNVIndex, attributes: 0x6204_4014 | 0x0800, dataBytes: 8)
    case (.platformHierarchy, true):
      digest = nil
    }
    let name = try XCTUnwrap(digest)
    return try withUnsafeBytes(of: name) { try body($0) }
  }

  func testPlatformHierarchyCounterReadsAndAdvancesOnTheHostedTPM() throws {
    try withTransport { transport in
      try provisionCounter(writer: .platformHierarchy, through: &transport)
      try withName(writer: .platformHierarchy) { name in
        let emptyAuthorization = UnsafeRawBufferPointer(start: nil, count: 0)
        XCTAssertEqual(
          readTPMSecurityFloor(
            &transport, index: socSecurityFloorNVIndex, name: name,
            writer: .platformHierarchy),
          1)

        XCTAssertTrue(
          advanceTPMSecurityFloor(
            &transport, index: socSecurityFloorNVIndex, name: name,
            platformAuthorization: emptyAuthorization, confirmedVersion: 3,
            incrementBudget: 2, writer: .platformHierarchy))
        XCTAssertEqual(
          readTPMSecurityFloor(
            &transport, index: socSecurityFloorNVIndex, name: name,
            writer: .platformHierarchy),
          3)

        // The budget is evaluated before the first irreversible increment:
        // insufficient budget leaves the counter exactly where it was.
        XCTAssertFalse(
          advanceTPMSecurityFloor(
            &transport, index: socSecurityFloorNVIndex, name: name,
            platformAuthorization: emptyAuthorization, confirmedVersion: 6,
            incrementBudget: 2, writer: .platformHierarchy))
        XCTAssertEqual(
          readTPMSecurityFloor(
            &transport, index: socSecurityFloorNVIndex, name: name,
            writer: .platformHierarchy),
          3)
      }
    }
  }

  func testIndexAuthorizedCounterLocksForTheRestOfTheBoot() throws {
    try withTransport { transport in
      try provisionCounter(writer: .indexUntilLocked, through: &transport)
      try withName(writer: .indexUntilLocked) { unlockedName in
        let emptyAuthorization = UnsafeRawBufferPointer(start: nil, count: 0)
        XCTAssertTrue(
          advanceTPMSecurityFloor(
            &transport, index: socSecurityFloorNVIndex, name: unlockedName,
            platformAuthorization: emptyAuthorization, confirmedVersion: 2,
            incrementBudget: 1, writer: .indexUntilLocked))
        XCTAssertTrue(
          lockTPMSecurityFloor(
            &transport, index: socSecurityFloorNVIndex, name: unlockedName))

        // Locking changes the NV public area and therefore its Name. A caller
        // still pinning the unlocked object must not accept the locked one.
        XCTAssertNil(
          readTPMSecurityFloor(
            &transport, index: socSecurityFloorNVIndex, name: unlockedName,
            writer: .indexUntilLocked))
      }

      try withName(writer: .indexUntilLocked, locked: true) { lockedName in
        let emptyAuthorization = UnsafeRawBufferPointer(start: nil, count: 0)
        XCTAssertEqual(
          readTPMSecurityFloor(
            &transport, index: socSecurityFloorNVIndex, name: lockedName,
            writer: .indexUntilLocked),
          2)
        XCTAssertFalse(
          advanceTPMSecurityFloor(
            &transport, index: socSecurityFloorNVIndex, name: lockedName,
            platformAuthorization: emptyAuthorization, confirmedVersion: 3,
            incrementBudget: 1, writer: .indexUntilLocked))
        XCTAssertEqual(
          readTPMSecurityFloor(
            &transport, index: socSecurityFloorNVIndex, name: lockedName,
            writer: .indexUntilLocked),
          2)
      }
    }
  }

  func testAPlatformHierarchyAuthorizationIsRequiredWhenItIsNotEmpty() throws {
    try withTransport { transport in
      try provisionCounter(writer: .platformHierarchy, through: &transport)

      // The hosted TPM models firmware closing the platform hierarchy by
      // changing its authorization. Do that over the wire, then prove that the
      // production advance refuses the old empty authorization and succeeds
      // only with the new one. The test itself discards the secret afterwards.
      var secret = [UInt8](repeating: 0, count: 32)
      for index in secret.indices { secret[index] = UInt8(truncatingIfNeeded: 0x40 + index) }
      let authorizationArea = TPMTestWire.passwordArea()
      let parameters = TPMTestWire.sized(secret)
      let command = TPMTestWire.command(
        tag: 0x8002, code: 0x129, handles: [0x4000_000c],
        authorizationArea: authorizationArea, parameters: parameters)
      try execute(command, through: &transport)

      try withName(writer: .platformHierarchy) { name in
        let emptyAuthorization = UnsafeRawBufferPointer(start: nil, count: 0)
        XCTAssertFalse(
          advanceTPMSecurityFloor(
            &transport, index: socSecurityFloorNVIndex, name: name,
            platformAuthorization: emptyAuthorization, confirmedVersion: 2,
            incrementBudget: 1, writer: .platformHierarchy))
        let advanced = secret.withUnsafeBytes { authorization in
          advanceTPMSecurityFloor(
            &transport, index: socSecurityFloorNVIndex, name: name,
            platformAuthorization: authorization, confirmedVersion: 2,
            incrementBudget: 1, writer: .platformHierarchy)
        }
        XCTAssertTrue(advanced)
        XCTAssertEqual(
          readTPMSecurityFloor(
            &transport, index: socSecurityFloorNVIndex, name: name,
            writer: .platformHierarchy),
          2)
      }
    }
  }

  /// Scale evidence for the NV boundary: the pinned lookup is by handle, so
  /// unrelated provisioned indexes are not scanned by the production reader.
  /// The printed numbers are machine evidence; the test asserts only that the
  /// real object remains readable at both populations.
  func testSecurityFloorReadCostBesideUnrelatedNVIndexes() throws {
    try withTransport { transport in
      try provisionCounter(writer: .platformHierarchy, through: &transport)
      try withName(writer: .platformHierarchy) { name in
        func measure() -> Double {
          var best = Double.infinity
          for _ in 0..<32 {
            let start = Date()
            for _ in 0..<16 {
              guard readTPMSecurityFloor(
                &transport, index: socSecurityFloorNVIndex, name: name,
                writer: .platformHierarchy) != nil
              else { return .infinity }
            }
            best = min(best, Date().timeIntervalSince(start))
          }
          return best
        }

        let sparse = measure()
        for index in 0..<48 {
          try execute(
            TPMTestWire.defineNV(
              index: 0x0151_0000 + UInt32(index), attributes: 0x4204_0004, dataSize: 16),
            through: &transport)
        }
        let populated = measure()
        print(
          "hosted TPM security-floor read: sparse \(sparse * 1_000_000)us, "
            + "48 unrelated indexes \(populated * 1_000_000)us")
        XCTAssertFalse(sparse.isInfinite)
        XCTAssertFalse(populated.isInfinite)
      }
    }
  }
}
