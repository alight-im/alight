import TarwinArchHostedMachine
import Tarboot
import TarwinBoot
import XCTest

@testable import TarwinArchHostedBoot

/// TPM 2.0 wire commands used only to provision the factory state. The
/// validation itself must go through tarwin-boot's production readers and
/// writers; provisioning is the factory act no production boot path repeats.
enum TPMTestWire {
  static func append16(_ value: UInt32, to bytes: inout [UInt8]) {
    bytes.append(UInt8(truncatingIfNeeded: value >> 8))
    bytes.append(UInt8(truncatingIfNeeded: value))
  }

  static func append32(_ value: UInt32, to bytes: inout [UInt8]) {
    for shift in stride(from: 24, through: 0, by: -8) {
      bytes.append(UInt8(truncatingIfNeeded: value >> UInt32(shift)))
    }
  }

  static func sized(_ bytes: [UInt8]) -> [UInt8] {
    var result: [UInt8] = []
    append16(UInt32(bytes.count), to: &result)
    result.append(contentsOf: bytes)
    return result
  }

  static func passwordArea(secret: [UInt8] = []) -> [UInt8] {
    var area: [UInt8] = []
    append32(UInt32(9 + secret.count), to: &area)
    append32(0x4000_0009, to: &area)  // TPM_RS_PW
    append16(0, to: &area)  // empty nonce
    area.append(0)  // session attributes
    append16(UInt32(secret.count), to: &area)
    area.append(contentsOf: secret)
    return area
  }

  static func command(
    tag: UInt16, code: UInt32, handles: [UInt32], authorizationArea: [UInt8] = [],
    parameters: [UInt8] = []
  ) -> [UInt8] {
    var command: [UInt8] = []
    append16(UInt32(tag), to: &command)
    append32(0, to: &command)
    append32(code, to: &command)
    for handle in handles { append32(handle, to: &command) }
    command.append(contentsOf: authorizationArea)
    command.append(contentsOf: parameters)
    let size = UInt32(command.count)
    for index in 0..<4 {
      command[2 + index] = UInt8(truncatingIfNeeded: size >> UInt32(24 - 8 * index))
    }
    return command
  }

  static func defineNV(index: UInt32, attributes: UInt32, dataSize: UInt16) -> [UInt8] {
    var publicArea: [UInt8] = []
    append32(index, to: &publicArea)
    append16(0x000b, to: &publicArea)  // TPM_ALG_SHA256
    append32(attributes, to: &publicArea)
    append16(0, to: &publicArea)  // empty policy
    append16(UInt32(dataSize), to: &publicArea)
    let parameters = sized([]) + sized(publicArea)
    return command(
      tag: 0x8002, code: 0x12a, handles: [0x4000_000c],
      authorizationArea: passwordArea(), parameters: parameters)
  }

  static func writeNV(index: UInt32, bytes: [UInt8], offset: UInt16 = 0) -> [UInt8] {
    var parameters = sized(bytes)
    append16(UInt32(offset), to: &parameters)
    return command(
      tag: 0x8002, code: 0x137, handles: [index, index],
      authorizationArea: passwordArea(), parameters: parameters)
  }

  static func incrementNV(authority: UInt32, index: UInt32) -> [UInt8] {
    command(
      tag: 0x8002, code: 0x134, handles: [authority, index],
      authorizationArea: passwordArea())
  }

  static func readPCR(_ pcr: UInt8) -> [UInt8] {
    var selection: [UInt8] = []
    append32(1, to: &selection)
    append16(0x000b, to: &selection)
    selection.append(3)
    selection.append(contentsOf: [0, 0, 0])
    selection[7 + Int(pcr / 8)] = UInt8(1 << (pcr % 8))
    return command(tag: 0x8001, code: 0x17e, handles: [], parameters: selection)
  }
}

/// Protected slot state provisioned into the hosted TPM and then selected,
/// armed and confirmed exclusively through tarwin-boot's production state
/// machine and TPM command path.
final class HostedTPMProtectedSlotTests: XCTestCase {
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

  private func provisionProtectedSlot(
    through transport: inout Transport, initial: ProtectedSlotConfiguration
  ) throws {
    try execute(
      TPMTestWire.defineNV(
        index: socProtectedSlotNVIndex,
        attributes: 0x4204_1004,
        dataSize: 16),
      through: &transport)

    var encoded = [UInt8](repeating: 0, count: 16)
    XCTAssertTrue(encoded.withUnsafeMutableBytes {
      encodeProtectedSlotConfiguration(initial, into: $0)
    })
    // Factory initialization is deliberately not `TPMProtectedSlotByteStore`:
    // the pinned public area contains WRITTEN, so the production store accepts
    // the object only after this first complete write has committed.
    try execute(
      TPMTestWire.writeNV(index: socProtectedSlotNVIndex, bytes: encoded),
      through: &transport)
  }

  private func pinnedStore(
    transport: Transport, authorization: UnsafeRawBufferPointer
  ) throws -> TPMProtectedSlotByteStore<Transport> {
    let digest = try XCTUnwrap(socProtectedSlotNVName())
    return try XCTUnwrap(withUnsafeBytes(of: digest) { name in
      TPMProtectedSlotByteStore(
        port: transport, index: socProtectedSlotNVIndex,
        name: name, authorization: authorization)
    })
  }

  func testProductionSlotSelectionRunsOverTheHostedTPM() throws {
    try withTransport { transport in
      let initial = ProtectedSlotConfiguration(
        active: BootSlot.a.rawValue,
        a: SlotState(tries: 0, confirmed: true),
        b: SlotState(tries: 0, confirmed: true))
      try provisionProtectedSlot(through: &transport, initial: initial)

      let emptyAuthorization = UnsafeRawBufferPointer(start: nil, count: 0)
      let byteStore = try pinnedStore(
        transport: transport, authorization: emptyAuthorization)
      var store = EncodedProtectedSlotStore(backend: byteStore)
      XCTAssertEqual(store.read(), initial)

      let update = try XCTUnwrap(
        VerifiedInactiveSlotUpdate(slot: .b, bootSetAndSystemSnapshotVerified: true))
      XCTAssertEqual(armProtectedSlotUpdate(&store, update: update), .armed)
      XCTAssertEqual(selectProtectedBootSlot(&store, recoveryRequested: false), .slot(.b))

      let selected = try XCTUnwrap(store.read())
      XCTAssertEqual(selected.active, BootSlot.b.rawValue)
      XCTAssertEqual(selected.a, initial.a)
      XCTAssertEqual(selected.b, SlotState(tries: 2, confirmed: false))

      XCTAssertEqual(confirmProtectedBootSuccess(&store, slot: .b), .confirmed)
      XCTAssertEqual(store.read()?.b, SlotState(tries: 2, confirmed: true))
    }
  }

  func testASubstitutedPublicAreaOrWrongAuthorizationFailsClosed() throws {
    try withTransport { transport in
      let initial = ProtectedSlotConfiguration(
        active: BootSlot.a.rawValue,
        a: SlotState(tries: 1, confirmed: false),
        b: SlotState(tries: 3, confirmed: true))
      try provisionProtectedSlot(through: &transport, initial: initial)
      let emptyAuthorization = UnsafeRawBufferPointer(start: nil, count: 0)

      var wrongName = try XCTUnwrap(socProtectedSlotNVName())
      wrongName[0] ^= 1
      var substituted = try XCTUnwrap(withUnsafeBytes(of: wrongName) { name in
        TPMProtectedSlotByteStore(
          port: transport, index: socProtectedSlotNVIndex,
          name: name, authorization: emptyAuthorization)
      })
      var bytes = InlineArray<16, UInt8>(repeating: 0xaa)
      XCTAssertFalse(substituted.read(into: &bytes))

      let correctName = try XCTUnwrap(socProtectedSlotNVName())
      var wrongSecret = [UInt8](repeating: 0, count: 1)
      wrongSecret[0] = 0x5a
      var unauthorized = try XCTUnwrap(wrongSecret.withUnsafeBytes { secret in
        withUnsafeBytes(of: correctName) { name in
          TPMProtectedSlotByteStore(
            port: transport, index: socProtectedSlotNVIndex,
            name: name, authorization: secret)
        }
      })
      XCTAssertFalse(unauthorized.read(into: &bytes))

      var correct = try pinnedStore(
        transport: transport, authorization: emptyAuthorization)
      XCTAssertTrue(correct.read(into: &bytes))
      let roundTrip = withUnsafeBytes(of: bytes) { raw in
        decodeProtectedSlotConfiguration(raw)
      }
      XCTAssertEqual(roundTrip, initial)
    }
  }
}
