import TarwinBoot
import TarwinSecurity
import TarwinSecurityService
@testable import TarwinAttest
import XCTest

private let tpmSealedTestPrivate: [UInt8] = [0, 4, 0xaa, 0xbb, 0xcc, 0xdd]
private let tpmSealedTestSecret: [UInt8] = (0..<32).map {
  UInt8(truncatingIfNeeded: 0x80 + $0 * 5)
}
private let tpmSealedCallerNonce: [UInt8] = (0..<32).map {
  UInt8(truncatingIfNeeded: 0x31 + $0 * 7)
}
private let tpmSealedSessionNonce: [UInt8] = (0..<32).map {
  UInt8(truncatingIfNeeded: 0x92 + $0 * 3)
}
private let tpmSealedResponseNonce: [UInt8] = (0..<32).map {
  UInt8(truncatingIfNeeded: 0x18 + $0 * 11)
}

private func tpmSealedBE16(_ value: Int, into bytes: inout [UInt8]) {
  bytes.append(UInt8(truncatingIfNeeded: value >> 8))
  bytes.append(UInt8(truncatingIfNeeded: value))
}

private func tpmSealedBE32(_ value: UInt32, into bytes: inout [UInt8]) {
  for shift in stride(from: 24, through: 0, by: -8) {
    bytes.append(UInt8(truncatingIfNeeded: value >> UInt32(shift)))
  }
}

private func tpmSealedSHA256(_ chunks: [[UInt8]]) -> [UInt8] {
  var state = SHA256()
  for chunk in chunks { chunk.withUnsafeBytes { state.update($0) } }
  var output = [UInt8](repeating: 0, count: 32)
  output.withUnsafeMutableBytes { state.finalize(into: $0) }
  return output
}

private func tpmSealedEmptyHMAC(_ chunks: [[UInt8]]) -> [UInt8] {
  let innerPad = [UInt8](repeating: 0x36, count: 64)
  let outerPad = [UInt8](repeating: 0x5c, count: 64)
  let inner = tpmSealedSHA256([innerPad] + chunks)
  return tpmSealedSHA256([outerPad, inner])
}

private func tpmSealedMeasurements() -> BootMeasurements {
  func measurement(_ byte: UInt64) -> Measurement256 {
    Measurement256(w0: byte, w1: byte + 1, w2: byte + 2, w3: byte + 3)
  }
  return BootMeasurements(
    bootSet: measurement(10), bootConfiguration: measurement(20),
    earlyProcesses: measurement(30), systemSnapshot: measurement(40),
    softRebootBootSet: measurement(50))
}

private func tpmSealedPublicBlob() -> [UInt8] {
  var policy = [UInt8](repeating: 0, count: 32)
  policy.withUnsafeMutableBytes {
    XCTAssertTrue(writeTarwinTpmMeasuredBootPolicyDigest(tpmSealedMeasurements(), into: $0))
  }
  var output: [UInt8] = []
  tpmSealedBE16(46, into: &output)
  tpmSealedBE16(0x0008, into: &output)
  tpmSealedBE16(0x000b, into: &output)
  tpmSealedBE32(0x12, into: &output)
  tpmSealedBE16(32, into: &output)
  output.append(contentsOf: policy)
  tpmSealedBE16(0x0010, into: &output)
  tpmSealedBE16(0, into: &output)
  return output
}

private func tpmSealedObjectName() -> [UInt8] {
  let publicBlob = tpmSealedPublicBlob()
  return [0, 0x0b] + tpmSealedSHA256([Array(publicBlob[2...])])
}

private func tpmSealedLoadResponse() -> [UInt8] {
  var parameters: [UInt8] = []
  tpmSealedBE16(34, into: &parameters)
  parameters.append(contentsOf: tpmSealedObjectName())
  var response: [UInt8] = []
  tpmSealedBE16(0x8002, into: &response)
  tpmSealedBE32(UInt32(10 + 4 + 4 + parameters.count + 5), into: &response)
  tpmSealedBE32(0, into: &response)
  tpmSealedBE32(0x8000_0042, into: &response)
  tpmSealedBE32(UInt32(parameters.count), into: &response)
  response.append(contentsOf: parameters)
  response.append(contentsOf: [0, 0, 0, 0, 0])
  return response
}

private func tpmSealedCreateResponse(
  publicBlob: [UInt8] = tpmSealedPublicBlob(),
  privateBlob: [UInt8] = tpmSealedTestPrivate
) -> [UInt8] {
  var parameters = privateBlob + publicBlob
  var creationData: [UInt8] = []
  tpmSealedBE32(0, into: &creationData)
  tpmSealedBE16(1, into: &creationData)
  creationData.append(0)
  tpmSealedBE16(0x000b, into: &creationData)
  tpmSealedBE16(34, into: &creationData)
  tpmSealedBE16(0x000b, into: &creationData)
  creationData.append(contentsOf: [UInt8](repeating: 0x22, count: 32))
  tpmSealedBE16(0, into: &creationData)
  tpmSealedBE16(creationData.count, into: &parameters)
  parameters.append(contentsOf: creationData)
  tpmSealedBE16(32, into: &parameters)
  parameters.append(contentsOf: [UInt8](repeating: 0x33, count: 32))
  tpmSealedBE16(0x8021, into: &parameters)
  tpmSealedBE32(0x4000_0001, into: &parameters)
  tpmSealedBE16(32, into: &parameters)
  parameters.append(contentsOf: [UInt8](repeating: 0x44, count: 32))
  var response: [UInt8] = []
  tpmSealedBE16(0x8002, into: &response)
  tpmSealedBE32(UInt32(10 + 4 + parameters.count + 5), into: &response)
  tpmSealedBE32(0, into: &response)
  tpmSealedBE32(UInt32(parameters.count), into: &response)
  response.append(contentsOf: parameters)
  response.append(contentsOf: [0, 0, 0, 0, 0])
  return response
}

private func tpmSealedSessionResponse() -> [UInt8] {
  var response: [UInt8] = []
  tpmSealedBE16(0x8001, into: &response)
  tpmSealedBE32(48, into: &response)
  tpmSealedBE32(0, into: &response)
  tpmSealedBE32(0x0300_0002, into: &response)
  tpmSealedBE16(32, into: &response)
  response.append(contentsOf: tpmSealedSessionNonce)
  return response
}

private func tpmSealedUnsealResponse(payload: [UInt8] = tpmSealedTestSecret) -> [UInt8] {
  var parameters: [UInt8] = []
  tpmSealedBE16(payload.count, into: &parameters)
  parameters.append(contentsOf: payload)
  var rpInput: [UInt8] = []
  tpmSealedBE32(0, into: &rpInput)
  tpmSealedBE32(0x15e, into: &rpInput)
  rpInput.append(contentsOf: parameters)
  let rpHash = tpmSealedSHA256([rpInput])
  let hmac = tpmSealedEmptyHMAC([
    rpHash, tpmSealedResponseNonce, tpmSealedCallerNonce, [0],
  ])
  var response: [UInt8] = []
  tpmSealedBE16(0x8002, into: &response)
  tpmSealedBE32(UInt32(10 + 4 + parameters.count + 69), into: &response)
  tpmSealedBE32(0, into: &response)
  tpmSealedBE32(UInt32(parameters.count), into: &response)
  response.append(contentsOf: parameters)
  tpmSealedBE16(32, into: &response)
  response.append(contentsOf: tpmSealedResponseNonce)
  response.append(0)
  tpmSealedBE16(32, into: &response)
  response.append(contentsOf: hmac)
  return response
}

private let tpmSealedFlushResponse: [UInt8] = [
  0x80, 0x01, 0, 0, 0, 10, 0, 0, 0, 0,
]

private struct TpmSealedTestPort: TpmPort {
  var bytes: [UInt8]
  var createResponse: [UInt8]
  var loadResponse: [UInt8]
  var sessionResponse: [UInt8]
  var unsealResponse: [UInt8]
  var flushResponse: [UInt8]
  var submissions = 0
  var commandCodes: [UInt32] = []

  init(
    createResponse: [UInt8] = tpmSealedCreateResponse(),
    loadResponse: [UInt8] = tpmSealedLoadResponse(),
    sessionResponse: [UInt8] = tpmSealedSessionResponse(),
    unsealResponse: [UInt8] = tpmSealedUnsealResponse(),
    flushResponse: [UInt8] = tpmSealedFlushResponse
  ) {
    bytes = [UInt8](repeating: 0, count: 4096)
    self.createResponse = createResponse
    self.loadResponse = loadResponse
    self.sessionResponse = sessionResponse
    self.unsealResponse = unsealResponse
    self.flushResponse = flushResponse
  }

  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }

  mutating func submit(_ commandSize: UInt64) -> UInt64 {
    submissions += 1
    guard commandSize >= 10, commandSize <= UInt64(bytes.count) else { return 0 }
    let code = UInt32(bytes[6]) << 24 | UInt32(bytes[7]) << 16
      | UInt32(bytes[8]) << 8 | UInt32(bytes[9])
    commandCodes.append(code)
    let response: [UInt8]
    switch code {
    case 0x153: response = createResponse
    case 0x157: response = loadResponse
    case 0x176: response = sessionResponse
    case 0x17f: response = tpmSealedFlushResponse
    case 0x15e: response = unsealResponse
    case 0x165: response = flushResponse
    default: return 0
    }
    guard response.count <= bytes.count else { return 0 }
    bytes.replaceSubrange(0..<response.count, with: response)
    return UInt64(response.count)
  }
}

private func tpmSealedRecord() -> [UInt8] {
  var output = [UInt8](repeating: 0, count: 74)
  let publicBlob = tpmSealedPublicBlob()
  let written = publicBlob.withUnsafeBytes { publicBytes in
    tpmSealedTestPrivate.withUnsafeBytes { privateBytes in
      output.withUnsafeMutableBytes { outputBytes in
        writeTarwinTpmSealedKeyRecord(
          keyClass: .sealing, publicBlob: publicBytes, privateBlob: privateBytes,
          into: outputBytes)
      }
    }
  }
  precondition(written == output.count)
  return output
}

private func tpmSealedStoragePairRecord() -> [UInt8] {
  var output = [UInt8](repeating: 0, count: 74)
  let publicBlob = tpmSealedPublicBlob()
  let written = publicBlob.withUnsafeBytes { publicBytes in
    tpmSealedTestPrivate.withUnsafeBytes { privateBytes in
      output.withUnsafeMutableBytes { outputBytes in
        writeTarwinTpmSealedKeyRecord(
          keyClass: .storagePair, publicBlob: publicBytes, privateBlob: privateBytes,
          into: outputBytes)
      }
    }
  }
  precondition(written == output.count)
  return output
}

private func runTpmSealedUnseal(
  port: inout TpmSealedTestPort,
  record: inout [UInt8],
  keyring: inout KernelKeyring
) -> (
  result: TpmSealedKeyUnsealResult, command: [UInt8], response: [UInt8], secret: [UInt8]
) {
  var command = [UInt8](repeating: 0x6d, count: 256)
  var response = [UInt8](repeating: 0x6d, count: 256)
  var secret = [UInt8](repeating: 0x6d, count: 64)
  let result = record.withUnsafeBytes { recordBytes in
    tpmSealedCallerNonce.withUnsafeBytes { nonceBytes in
      command.withUnsafeMutableBytes { commandBytes in
        response.withUnsafeMutableBytes { responseBytes in
          secret.withUnsafeMutableBytes { secretBytes in
            unsealTpmSealedKeyIntoKeyring(
              port: &port, parentHandle: 0x8100_0001, record: recordBytes,
              nonceCaller: nonceBytes, sealedTo: tpmSealedMeasurements(),
              keyring: &keyring, commandScratch: commandBytes,
              responseScratch: responseBytes, secretScratch: secretBytes)
          }
        }
      }
    }
  }
  return (result, command, response, secret)
}

private final class TpmSealedObjectTableFixture {
  let keyStorage: UnsafeMutableBufferPointer<KeyringSlot>
  let referenceStorage: UnsafeMutableBufferPointer<SpeculationSafeReferenceSlot>
  let objectStorage: UnsafeMutableBufferPointer<KernelKeyObjectSlot>
  let ownerStorage: UnsafeMutableBufferPointer<KernelKeyObjectBackendOwner>
  var keyring: KernelKeyring
  var table: KernelKeyObjectTable

  init?(objectCapacity: Int, keyringCapacity: Int) {
    guard objectCapacity > 0, keyringCapacity >= objectCapacity else { return nil }
    keyStorage = .allocate(capacity: keyringCapacity + 1)
    referenceStorage = .allocate(capacity: objectCapacity + 1)
    objectStorage = .allocate(capacity: objectCapacity + 1)
    ownerStorage = .allocate(capacity: keyringCapacity + 1)
    guard let keyring = KernelKeyring(storage: keyStorage),
      let table = KernelKeyObjectTable(
        referenceStorage: referenceStorage, objectStorage: objectStorage,
        backendOwnerStorage: ownerStorage, keyringCapacity: keyringCapacity)
    else {
      keyStorage.deallocate()
      referenceStorage.deallocate()
      objectStorage.deallocate()
      ownerStorage.deallocate()
      return nil
    }
    self.keyring = keyring
    self.table = table
  }

  deinit {
    keyStorage.deallocate()
    referenceStorage.deallocate()
    objectStorage.deallocate()
    ownerStorage.deallocate()
  }

  func installAuthenticationKey() -> UInt64? {
    var material = [UInt8](repeating: 0x41, count: KeyringKeyClass.authentication.byteCount)
    return material.withUnsafeMutableBytes {
      keyring.install(material: $0, as: .authentication)
    }
  }

  func installAuthenticationObject() -> UInt64? {
    guard let backend = installAuthenticationKey() else { return nil }
    return table.install(
      kind: .user, backendReference: backend,
      maximumTypeRights: KernelKeyRights.authenticate, keyring: keyring)
  }
}

private func runTpmSealedObjectTableUnseal(
  port: inout TpmSealedTestPort,
  fixture: TpmSealedObjectTableFixture,
  record: [UInt8] = tpmSealedRecord(),
  maximumTypeRights: UInt64 = KernelKeyRights.seal | KernelKeyRights.open,
  volumeIdentity: FilesystemVolumeIdentity? = nil,
  overlap: Bool = false
) -> TpmSealedKeyObjectTableUnsealResult {
  var command = [UInt8](repeating: 0x6d, count: 256)
  var response = [UInt8](repeating: 0x6d, count: 256)
  var secret = [UInt8](repeating: 0x6d, count: 64)
  return record.withUnsafeBytes { recordBytes in
    tpmSealedCallerNonce.withUnsafeBytes { nonceBytes in
      command.withUnsafeMutableBytes { commandBytes in
        response.withUnsafeMutableBytes { responseBytes in
          secret.withUnsafeMutableBytes { secretBytes in
            let responseArea = overlap
              ? UnsafeMutableRawBufferPointer(
                start: commandBytes.baseAddress.map { $0 + 64 }, count: 96)
              : responseBytes
            return unsealTpmSealedKeyObject(
              port: &port, parentHandle: 0x8100_0001, record: recordBytes,
              nonceCaller: nonceBytes, keyring: &fixture.keyring,
              objects: &fixture.table, maximumTypeRights: maximumTypeRights,
              sealedTo: tpmSealedMeasurements(), volumeIdentity: volumeIdentity,
              commandScratch: commandBytes,
              responseScratch: responseArea, secretScratch: secretBytes)
          }
        }
      }
    }
  }
}

private func runTpmSealedProvision(
  port: inout TpmSealedTestPort,
  overlap: Bool = false,
  randomSucceeds: Bool = true
) -> (
  result: TpmSealedKeyProvisionResult, command: [UInt8], response: [UInt8], secret: [UInt8],
  output: [UInt8]
) {
  var command = [UInt8](repeating: 0x6d, count: 256)
  var response = [UInt8](repeating: 0x6d, count: 4096)
  var secret = [UInt8](repeating: 0x6d, count: 64)
  var publicScratch = [UInt8](repeating: 0x6d, count: 64)
  var output = [UInt8](repeating: 0x6d, count: tarwinTpmSealedKeyProvisioningOutputCapacity())
  let random: (UnsafeMutableRawBufferPointer) -> Bool = { target in
    guard randomSucceeds else { return false }
    tpmSealedTestSecret.withUnsafeBytes { target.copyMemory(from: $0) }
    return true
  }
  let result = command.withUnsafeMutableBytes { commandBytes in
    response.withUnsafeMutableBytes { responseBytes in
      secret.withUnsafeMutableBytes { secretBytes in
        publicScratch.withUnsafeMutableBytes { publicBytes in
          output.withUnsafeMutableBytes { outputBytes in
            provisionTpmSealedKey(
              port: &port, parentHandle: 0x8100_0001, keyClass: .sealing,
              sealedTo: tpmSealedMeasurements(), random: random,
              commandScratch: commandBytes,
              responseScratch: overlap ? commandBytes : responseBytes,
              secretScratch: secretBytes, publicScratch: publicBytes,
              into: outputBytes)
          }
        }
      }
    }
  }
  return (result, command, response, secret, output)
}

final class TpmSealedKeyTests: XCTestCase {
  func testProvisioningCreatesOneMeasurementSealedRecordAndErasesTransferCopies() {
    var port = TpmSealedTestPort()
    let outcome = runTpmSealedProvision(port: &port)
    guard case .sealed(let byteCount) = outcome.result else {
      XCTFail("expected provisioning, got \(outcome.result)")
      return
    }
    XCTAssertEqual(port.submissions, 1)
    XCTAssertEqual(port.commandCodes, [0x153])
    XCTAssertEqual(byteCount, tpmSealedRecord().count)
    XCTAssertEqual(Array(outcome.output[0..<byteCount]), tpmSealedRecord())
    XCTAssertEqual(Array(outcome.output[byteCount...]), [UInt8](repeating: 0x6d, count: outcome.output.count - byteCount))
    XCTAssertTrue(outcome.secret.allSatisfy { $0 == 0x6d || $0 == 0 })
    XCTAssertTrue(outcome.secret[0..<32].allSatisfy { $0 == 0 })
    XCTAssertTrue(outcome.command[0..<119].allSatisfy { $0 == 0 })
    XCTAssertTrue(port.bytes[0..<256].allSatisfy { $0 == 0 })

    var slots = [KeyringSlot](repeating: KeyringSlot(), count: 4)
    slots.withUnsafeMutableBufferPointer { storage in
      var keyring = KernelKeyring(storage: storage)!
      var unsealPort = TpmSealedTestPort()
      var record = Array(outcome.output[0..<byteCount])
      let unsealed = runTpmSealedUnseal(port: &unsealPort, record: &record, keyring: &keyring)
      guard case .installed = unsealed.result else {
        XCTFail("provisioned record does not unseal: \(unsealed.result)")
        return
      }
    }
  }

  func testProvisioningRefusesOverlapAndRandomFailureBeforeTPM() {
    var port = TpmSealedTestPort()
    var outcome = runTpmSealedProvision(port: &port, overlap: true)
    XCTAssertEqual(outcome.result, .invalidRequest)
    XCTAssertEqual(port.submissions, 0)
    XCTAssertTrue(outcome.output.allSatisfy { $0 == 0x6d })

    port = TpmSealedTestPort()
    outcome = runTpmSealedProvision(port: &port, randomSucceeds: false)
    XCTAssertEqual(outcome.result, .randomUnavailable)
    XCTAssertEqual(port.submissions, 0)
    XCTAssertTrue(outcome.secret[0..<32].allSatisfy { $0 == 0 })
    XCTAssertTrue(outcome.output.allSatisfy { $0 == 0x6d })
  }

  func testRepeatedProvisioningKeepsOneCreateTransactionPerRecord() {
    var port = TpmSealedTestPort()
    for _ in 0..<64 {
      let outcome = runTpmSealedProvision(port: &port)
      guard case .sealed = outcome.result else {
        XCTFail("repeated provisioning failed with \(outcome.result)")
        return
      }
    }
    XCTAssertEqual(port.submissions, 64)
    XCTAssertEqual(Set(port.commandCodes), [0x153])
  }

  func testSuccessfulUnsealUsesPolicySessionInstallsKeyAndErasesTransferCopies() throws {
    var slots = [KeyringSlot](repeating: KeyringSlot(), count: 4)
    try slots.withUnsafeMutableBufferPointer { storage in
      var keyring = KernelKeyring(storage: storage)!
      var port = TpmSealedTestPort()
      var record = tpmSealedRecord()
      let outcome = runTpmSealedUnseal(port: &port, record: &record, keyring: &keyring)
      guard case .installed(let reference) = outcome.result else {
        XCTFail("expected installation, got \(outcome.result)")
        return
      }
      XCTAssertEqual(keyring.liveCount, 1)
      XCTAssertEqual(port.submissions, 5)
      XCTAssertEqual(port.commandCodes, [0x157, 0x176, 0x17f, 0x15e, 0x165])
      XCTAssertTrue(outcome.secret[0..<32].allSatisfy { $0 == 0 })
      XCTAssertTrue(port.bytes[0..<100].allSatisfy { $0 == 0 })

      let plaintext: [UInt8] = [1, 2, 3, 4]
      let nonce = [UInt8](repeating: 7, count: 16)
      var sealed = [UInt8](repeating: 0, count: plaintext.count + 32)
      let didSeal = plaintext.withUnsafeBytes { plaintextBytes in
        nonce.withUnsafeBytes { nonceBytes in
          sealed.withUnsafeMutableBytes { sealedBytes in
            keyring.seal(
              plaintextBytes, with: reference, nonce: nonceBytes,
              context: UnsafeRawBufferPointer(start: nil, count: 0), into: sealedBytes)
          }
        }
      }
      XCTAssertTrue(didSeal)
    }
  }

  func testMalformedOrWrongMeasurementRecordNeverReachesTPM() throws {
    var slots = [KeyringSlot](repeating: KeyringSlot(), count: 4)
    try slots.withUnsafeMutableBufferPointer { storage in
      var keyring = KernelKeyring(storage: storage)!
      var port = TpmSealedTestPort()
      var record = tpmSealedRecord()
      record[8] ^= 1
      var outcome = runTpmSealedUnseal(port: &port, record: &record, keyring: &keyring)
      XCTAssertEqual(outcome.result, .malformedRecord)
      XCTAssertEqual(port.submissions, 0)

      record = tpmSealedRecord()
      record[33] ^= 1
      outcome = runTpmSealedUnseal(port: &port, record: &record, keyring: &keyring)
      XCTAssertEqual(outcome.result, .malformedRecord)
      XCTAssertEqual(port.submissions, 0)
      XCTAssertEqual(keyring.liveCount, 0)
    }
  }

  func testOverlappingTransferStorageIsInvalidBeforeAnyTPMTransaction() throws {
    var slots = [KeyringSlot](repeating: KeyringSlot(), count: 4)
    try slots.withUnsafeMutableBufferPointer { storage in
      var keyring = KernelKeyring(storage: storage)!
      var port = TpmSealedTestPort()
      var record = tpmSealedRecord()
      var transfer = [UInt8](repeating: 0x6d, count: 256)
      let result = record.withUnsafeBytes { recordBytes in
        tpmSealedCallerNonce.withUnsafeBytes { nonceBytes in
          transfer.withUnsafeMutableBytes { bytes in
            unsealTpmSealedKeyIntoKeyring(
              port: &port, parentHandle: 0x8100_0001, record: recordBytes,
              nonceCaller: nonceBytes, sealedTo: tpmSealedMeasurements(),
              keyring: &keyring,
              commandScratch: UnsafeMutableRawBufferPointer(start: bytes.baseAddress, count: 96),
              responseScratch: UnsafeMutableRawBufferPointer(
                start: bytes.baseAddress.map { $0 + 64 }, count: 96),
              secretScratch: UnsafeMutableRawBufferPointer(
                start: bytes.baseAddress.map { $0 + 160 }, count: 64))
          }
        }
      }
      XCTAssertEqual(result, .invalidRequest)
      XCTAssertEqual(port.submissions, 0)
      XCTAssertTrue(transfer.allSatisfy { $0 == 0x6d })
    }
  }

  func testWrongLoadedObjectNameIsRefusedAfterOneTransaction() throws {
    var wrongLoad = tpmSealedLoadResponse()
    wrongLoad[22] ^= 1
    var slots = [KeyringSlot](repeating: KeyringSlot(), count: 4)
    try slots.withUnsafeMutableBufferPointer { storage in
      var keyring = KernelKeyring(storage: storage)!
      var port = TpmSealedTestPort(loadResponse: wrongLoad)
      var record = tpmSealedRecord()
      let outcome = runTpmSealedUnseal(port: &port, record: &record, keyring: &keyring)
      XCTAssertEqual(outcome.result, .loadFailed)
      XCTAssertEqual(port.submissions, 1)
      XCTAssertEqual(keyring.liveCount, 0)
    }
  }

  func testWrongSecretLengthOrResponseMACIsRefusedAndObjectIsFlushed() throws {
    var slots = [KeyringSlot](repeating: KeyringSlot(), count: 4)
    try slots.withUnsafeMutableBufferPointer { storage in
      var keyring = KernelKeyring(storage: storage)!
      var wrongLength = tpmSealedUnsealResponse(payload: [1, 2, 3])
      var port = TpmSealedTestPort(unsealResponse: wrongLength)
      var record = tpmSealedRecord()
      var outcome = runTpmSealedUnseal(port: &port, record: &record, keyring: &keyring)
      XCTAssertEqual(outcome.result, .unsealFailed)
      XCTAssertEqual(port.commandCodes, [0x157, 0x176, 0x17f, 0x15e, 0x165])
      XCTAssertEqual(keyring.liveCount, 0)

      wrongLength[wrongLength.count - 1] ^= 1
      port = TpmSealedTestPort(unsealResponse: wrongLength)
      outcome = runTpmSealedUnseal(port: &port, record: &record, keyring: &keyring)
      XCTAssertEqual(outcome.result, .unsealFailed)
      XCTAssertEqual(keyring.liveCount, 0)
    }
  }

  func testFlushFailureBlocksInstallationAndErasesSecretCopies() throws {
    var badFlush = tpmSealedFlushResponse
    badFlush[9] = 1
    var slots = [KeyringSlot](repeating: KeyringSlot(), count: 4)
    try slots.withUnsafeMutableBufferPointer { storage in
      var keyring = KernelKeyring(storage: storage)!
      var port = TpmSealedTestPort(flushResponse: badFlush)
      var record = tpmSealedRecord()
      let outcome = runTpmSealedUnseal(port: &port, record: &record, keyring: &keyring)
      XCTAssertEqual(outcome.result, .flushFailed)
      XCTAssertEqual(keyring.liveCount, 0)
      XCTAssertTrue(outcome.secret[0..<32].allSatisfy { $0 == 0 })
    }
  }

  func testObjectCompositionPrevalidatesIDAndReturnsMeasurementBoundReadyKey() throws {
    var slots = [KeyringSlot](repeating: KeyringSlot(), count: 4)
    try slots.withUnsafeMutableBufferPointer { storage in
      var keyring = KernelKeyring(storage: storage)!
      var port = TpmSealedTestPort()
      let recordArray = tpmSealedRecord()
      let recordStorage = UnsafeMutableRawBufferPointer.allocate(
        byteCount: recordArray.count, alignment: 8)
      let nonceStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: 32, alignment: 8)
      let commandScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 8)
      let responseScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 8)
      let secretScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
      for index in 0..<recordArray.count { recordStorage[index] = recordArray[index] }
      for index in 0..<32 { nonceStorage[index] = tpmSealedCallerNonce[index] }
      defer {
        for index in 0..<recordArray.count { recordStorage[index] = 0 }
        for index in 0..<32 { nonceStorage[index] = 0 }
        recordStorage.deallocate()
        nonceStorage.deallocate()
        commandScratch.deallocate()
        responseScratch.deallocate()
        secretScratch.deallocate()
      }
      let measurements = tpmSealedMeasurements()
      let record = UnsafeRawBufferPointer(recordStorage)
      let nonce = UnsafeRawBufferPointer(nonceStorage)

      XCTAssertTrue(
        unsealTpmSealedKeyObject(
          port: &port, parentHandle: 0x8100_0001, record: record,
          nonceCaller: nonce, keyring: &keyring, objectID: 0, sealedTo: measurements,
          commandScratch: commandScratch, responseScratch: responseScratch,
          secretScratch: secretScratch) == nil)
      XCTAssertEqual(port.submissions, 0)

      guard
        let key = unsealTpmSealedKeyObject(
          port: &port, parentHandle: 0x8100_0001, record: record,
          nonceCaller: nonce, keyring: &keyring, objectID: 991, sealedTo: measurements,
          commandScratch: commandScratch, responseScratch: responseScratch,
          secretScratch: secretScratch)
      else {
        XCTFail("TPM key object composition rejected a successful unseal")
        return
      }
      XCTAssertEqual(key.id, 991)
      XCTAssertEqual(key.state, .ready)
      var backend: UInt64 = 0
      XCTAssertNotNil(key.operate { reference in
        backend = reference
        return reference
      })
      XCTAssertTrue(keyring.usable(backend))
    }
  }

  func testObjectTableCompositionInstallsExactlyOneSealedBootObject() throws {
    let fixture = try XCTUnwrap(
      TpmSealedObjectTableFixture(objectCapacity: 2, keyringCapacity: 3))
    var port = TpmSealedTestPort()
    let result = runTpmSealedObjectTableUnseal(port: &port, fixture: fixture)
    guard case .installed(let objectReference) = result else {
      XCTFail("expected fixed-object installation, got \(result)")
      return
    }

    XCTAssertEqual(port.submissions, 5)
    XCTAssertEqual(port.commandCodes, [0x157, 0x176, 0x17f, 0x15e, 0x165])
    XCTAssertEqual(fixture.keyring.liveCount, 1)
    XCTAssertEqual(fixture.table.liveCount, 1)
    let snapshot = try XCTUnwrap(fixture.table.snapshot(
      of: objectReference, keyring: fixture.keyring))
    XCTAssertEqual(snapshot.kind, .sealedBoot)
    XCTAssertEqual(snapshot.keyClass, .sealing)
    XCTAssertEqual(
      snapshot.maximumTypeRights, KernelKeyRights.seal | KernelKeyRights.open)
    XCTAssertEqual(snapshot.bootMeasurements, tpmSealedMeasurements())
    XCTAssertEqual(snapshot.backendState, .ready)
    XCTAssertEqual(
      fixture.table.admission(
        objectReference: objectReference,
        rights: KernelKeyRights.seal, use: .seal, keyring: fixture.keyring),
      .admitted)
  }


  func testObjectTableCompositionStoragePairRequiresAndStoresVolumeIdentity() throws {
    let fixture = try XCTUnwrap(
      TpmSealedObjectTableFixture(objectCapacity: 1, keyringCapacity: 2))
    let identity = try XCTUnwrap(FilesystemVolumeIdentity(
      partitionLow: 101, partitionHigh: 202, firstSector: 16,
      sectorCount: 256, keyEpoch: 5))
    var port = TpmSealedTestPort()
    let missingIdentity = runTpmSealedObjectTableUnseal(
      port: &port, fixture: fixture, record: tpmSealedStoragePairRecord(),
      maximumTypeRights: KernelKeyRights.storage)
    XCTAssertEqual(missingIdentity, .malformedCustodyRequest)
    XCTAssertEqual(port.submissions, 0)
    XCTAssertEqual(fixture.keyring.liveCount, 0)
    XCTAssertEqual(fixture.table.liveCount, 0)

    let secret = (0..<64).map { UInt8(truncatingIfNeeded: 1 + $0) }
    port = TpmSealedTestPort(
      unsealResponse: tpmSealedUnsealResponse(payload: secret))
    let installed = runTpmSealedObjectTableUnseal(
      port: &port, fixture: fixture, record: tpmSealedStoragePairRecord(),
      maximumTypeRights: KernelKeyRights.storage, volumeIdentity: identity)
    guard case .installed(let objectReference) = installed else {
      XCTFail("TPM volume key did not enter fixed object custody: \(installed)")
      return
    }
    XCTAssertEqual(port.submissions, 5)
    let snapshot = try XCTUnwrap(fixture.table.snapshot(
      of: objectReference, keyring: fixture.keyring))
    XCTAssertEqual(snapshot.kind, .sealedBoot)
    XCTAssertEqual(snapshot.keyClass, .storagePair)
    XCTAssertEqual(snapshot.maximumTypeRights, KernelKeyRights.storage)
    XCTAssertEqual(snapshot.volumeIdentity, identity)
    XCTAssertEqual(snapshot.backendState, .ready)
    XCTAssertEqual(
      fixture.table.admission(
        objectReference: objectReference, rights: KernelKeyRights.storage,
        use: .storageXTS, keyring: fixture.keyring), .admitted)
  }

  func testObjectTableCompositionPreflightsCustodyShapeAndCapacityBeforeTPM() throws {
    let malformedFixture = try XCTUnwrap(
      TpmSealedObjectTableFixture(objectCapacity: 2, keyringCapacity: 3))
    var port = TpmSealedTestPort()
    let malformedRights = runTpmSealedObjectTableUnseal(
      port: &port, fixture: malformedFixture,
      maximumTypeRights: KernelKeyRights.authenticate)
    XCTAssertEqual(malformedRights, .malformedCustodyRequest)
    XCTAssertEqual(port.submissions, 0)
    XCTAssertEqual(malformedFixture.keyring.liveCount, 0)
    XCTAssertEqual(malformedFixture.table.liveCount, 0)

    let fullObjects = try XCTUnwrap(
      TpmSealedObjectTableFixture(objectCapacity: 1, keyringCapacity: 3))
    XCTAssertNotNil(fullObjects.installAuthenticationObject())
    port = TpmSealedTestPort()
    let objectFull = runTpmSealedObjectTableUnseal(port: &port, fixture: fullObjects)
    XCTAssertEqual(objectFull, .objectTableFull)
    XCTAssertEqual(port.submissions, 0)
    XCTAssertEqual(fullObjects.keyring.liveCount, 1)
    XCTAssertEqual(fullObjects.table.liveCount, 1)

    let fullKeyring = try XCTUnwrap(
      TpmSealedObjectTableFixture(objectCapacity: 1, keyringCapacity: 1))
    XCTAssertNotNil(fullKeyring.installAuthenticationKey())
    port = TpmSealedTestPort()
    let keyringFull = runTpmSealedObjectTableUnseal(port: &port, fixture: fullKeyring)
    XCTAssertEqual(keyringFull, .keyringFull)
    XCTAssertEqual(port.submissions, 0)
    XCTAssertEqual(fullKeyring.keyring.liveCount, 1)
    XCTAssertEqual(fullKeyring.table.liveCount, 0)
  }

  func testObjectTableCompositionPutsMalformedEvidenceAndMemoryBeforeCapacity() throws {
    let fixture = try XCTUnwrap(
      TpmSealedObjectTableFixture(objectCapacity: 1, keyringCapacity: 3))
    XCTAssertNotNil(fixture.installAuthenticationObject())
    var malformedRecord = tpmSealedRecord()
    malformedRecord[8] ^= 1
    var port = TpmSealedTestPort()
    let malformed = runTpmSealedObjectTableUnseal(
      port: &port, fixture: fixture, record: malformedRecord)
    XCTAssertEqual(malformed, .unsealIncomplete(.malformedRecord))
    XCTAssertEqual(port.submissions, 0)

    port = TpmSealedTestPort()
    let overlapping = runTpmSealedObjectTableUnseal(
      port: &port, fixture: fixture, overlap: true)
    XCTAssertEqual(overlapping, .unsealIncomplete(.invalidRequest))
    XCTAssertEqual(port.submissions, 0)
    XCTAssertEqual(fixture.keyring.liveCount, 1)
    XCTAssertEqual(fixture.table.liveCount, 1)
  }

  /// The hardware transfer is fixed-shape plus indexed keyring installation.
  /// Occupancy elsewhere in the keyring must not turn either operation into a
  /// scan over unrelated keys.
  func testTpmUnsealCostDoesNotGrowWithKeyringOccupancy() throws {
    func measure(liveKeys: Int) throws -> UInt64 {
      var slots = [KeyringSlot](repeating: KeyringSlot(), count: liveKeys + 8)
      return try slots.withUnsafeMutableBufferPointer { storage in
        var keyring = KernelKeyring(storage: storage)!
        for index in 0..<liveKeys {
          var material = [UInt8](repeating: UInt8(truncatingIfNeeded: index), count: 32)
          XCTAssertNotNil(
            material.withUnsafeMutableBytes {
              keyring.install(material: $0, as: .authentication)
            })
        }
        var samples: [UInt64] = []
        for _ in 0..<4 {
          var port = TpmSealedTestPort()
          var record = tpmSealedRecord()
          let start = DispatchTime.now().uptimeNanoseconds
          let outcome = runTpmSealedUnseal(port: &port, record: &record, keyring: &keyring)
          let cost = DispatchTime.now().uptimeNanoseconds - start
          guard case .installed(let reference) = outcome.result else {
            XCTFail("benchmark unseal failed with \(outcome.result)")
            return .max
          }
          XCTAssertTrue(keyring.destroy(reference))
          samples.append(cost)
        }
        return samples.min() ?? .max
      }
    }

    let emptyCost = try measure(liveKeys: 8)
    let occupiedCost = try measure(liveKeys: 512)
    XCTAssertLessThan(
      occupiedCost, max(emptyCost * 8, 2_000_000),
      "512 live keys must not slow one indexed TPM key transfer")
  }
}
