import TarwinSecurity
@testable import TarwinSecurityService
import XCTest

private let tpmKeyTestPrivate: [UInt8] = [0, 4, 0xaa, 0xbb, 0xcc, 0xdd]
private let tpmKeyTestCallerNonce: [UInt8] = (0..<32).map { UInt8(truncatingIfNeeded: 0x30 + $0 * 5) }
private let tpmKeyTestSessionNonce: [UInt8] = (0..<32).map { UInt8(truncatingIfNeeded: 0x91 + $0 * 3) }
private let tpmKeyTestResponseNonce: [UInt8] = (0..<32).map { UInt8(truncatingIfNeeded: 0x17 + $0 * 11) }

private func tpmKeyBE16(_ value: Int, into bytes: inout [UInt8]) {
  bytes.append(UInt8(truncatingIfNeeded: value >> 8))
  bytes.append(UInt8(truncatingIfNeeded: value))
}

private func tpmKeyBE32(_ value: UInt32, into bytes: inout [UInt8]) {
  for shift in stride(from: 24, through: 0, by: -8) {
    bytes.append(UInt8(truncatingIfNeeded: value >> UInt32(shift)))
  }
}

private func tpmKeySHA256(_ chunks: [[UInt8]]) -> [UInt8] {
  var state = SHA256()
  var output = [UInt8](repeating: 0, count: 32)
  for chunk in chunks {
    chunk.withUnsafeBytes { state.update($0) }
  }
  output.withUnsafeMutableBytes { state.finalize(into: $0) }
  return output
}

private func tpmKeyEmptyHMAC(_ chunks: [[UInt8]]) -> [UInt8] {
  let innerPad = [UInt8](repeating: 0x36, count: 64)
  let outerPad = [UInt8](repeating: 0x5c, count: 64)
  let inner = tpmKeySHA256([innerPad] + chunks)
  return tpmKeySHA256([outerPad, inner])
}

private func tpmKeyMeasurement(_ seed: UInt64) -> Measurement256 {
  Measurement256(
    w0: seed ^ 0x1111_1111_1111_1111,
    w1: seed &+ 0x2222_2222_2222_2222,
    w2: seed ^ 0x3333_3333_3333_3333,
    w3: seed &+ 0x4444_4444_4444_4444)
}

private func tpmKeyMeasurements() -> BootMeasurements {
  BootMeasurements(
    bootSet: tpmKeyMeasurement(0x10), bootConfiguration: tpmKeyMeasurement(0x20),
    earlyProcesses: tpmKeyMeasurement(0x30), systemSnapshot: tpmKeyMeasurement(0x40),
    softRebootBootSet: tpmKeyMeasurement(0))
}

private func tpmKeyMeasurementBytes(_ measurement: Measurement256) -> [UInt8] {
  var output: [UInt8] = []
  for word in [measurement.w0, measurement.w1, measurement.w2, measurement.w3] {
    for shift in stride(from: 0, through: 56, by: 8) {
      output.append(UInt8(truncatingIfNeeded: word >> UInt64(shift)))
    }
  }
  return output
}

private func tpmKeyPCRDigest(_ measurements: BootMeasurements) -> [UInt8] {
  tpmKeySHA256([
    tpmKeyMeasurementBytes(measurements.bootSet),
    tpmKeyMeasurementBytes(measurements.bootConfiguration),
    tpmKeyMeasurementBytes(measurements.earlyProcesses),
    tpmKeyMeasurementBytes(measurements.systemSnapshot),
    tpmKeyMeasurementBytes(measurements.softRebootBootSet),
  ])
}

private func tpmKeyPolicyDigest(_ measurements: BootMeasurements) -> [UInt8] {
  var command: [UInt8] = []
  tpmKeyBE32(0x17f, into: &command)
  let selection: [UInt8] = [0, 0, 0, 1, 0, 0x0b, 2, 0, 0x1f]
  return tpmKeySHA256([
    [UInt8](repeating: 0, count: 32), command, selection,
    tpmKeyPCRDigest(measurements),
  ])
}

private func tpmKeyCanonicalPublic(measurements: BootMeasurements) -> [UInt8] {
  var output: [UInt8] = []
  tpmKeyBE16(46, into: &output)
  tpmKeyBE16(0x0008, into: &output)
  tpmKeyBE16(0x000b, into: &output)
  tpmKeyBE32(0x12, into: &output)
  tpmKeyBE16(32, into: &output)
  output.append(contentsOf: tpmKeyPolicyDigest(measurements))
  tpmKeyBE16(0x0010, into: &output)
  tpmKeyBE16(0, into: &output)
  return output
}

private func tpmKeyObjectName(_ publicBlob: [UInt8]) -> [UInt8] {
  [0, 0x0b] + tpmKeySHA256([Array(publicBlob[2...])])
}

private func tpmKeyLoadResponse(handle: UInt32, objectName: [UInt8]) -> [UInt8] {
  var parameters: [UInt8] = []
  tpmKeyBE16(34, into: &parameters)
  parameters.append(contentsOf: objectName)
  var response: [UInt8] = []
  tpmKeyBE16(0x8002, into: &response)
  tpmKeyBE32(UInt32(10 + 4 + 4 + parameters.count + 5), into: &response)
  tpmKeyBE32(0, into: &response)
  tpmKeyBE32(handle, into: &response)
  tpmKeyBE32(UInt32(parameters.count), into: &response)
  response.append(contentsOf: parameters)
  response.append(contentsOf: [0, 0, 0, 0, 0])
  return response
}

private func tpmKeyUnsealResponse(payload: [UInt8], callerNonce: [UInt8]) -> [UInt8] {
  var parameters: [UInt8] = []
  tpmKeyBE16(payload.count, into: &parameters)
  parameters.append(contentsOf: payload)
  var rpInput: [UInt8] = []
  tpmKeyBE32(0, into: &rpInput)
  tpmKeyBE32(0x15e, into: &rpInput)
  rpInput.append(contentsOf: parameters)
  let rpHash = tpmKeySHA256([rpInput])
  let hmac = tpmKeyEmptyHMAC([rpHash, tpmKeyTestResponseNonce, callerNonce, [0]])

  var response: [UInt8] = []
  tpmKeyBE16(0x8002, into: &response)
  tpmKeyBE32(UInt32(10 + 4 + parameters.count + 69), into: &response)
  tpmKeyBE32(0, into: &response)
  tpmKeyBE32(UInt32(parameters.count), into: &response)
  response.append(contentsOf: parameters)
  tpmKeyBE16(32, into: &response)
  response.append(contentsOf: tpmKeyTestResponseNonce)
  response.append(0)
  tpmKeyBE16(32, into: &response)
  response.append(contentsOf: hmac)
  return response
}

private func tpmKeyCreateResponse(publicBlob: [UInt8], privateBlob: [UInt8]) -> [UInt8] {
  var parameters: [UInt8] = []
  parameters.append(contentsOf: privateBlob)
  parameters.append(contentsOf: publicBlob)
  var creationData: [UInt8] = []
  tpmKeyBE32(0, into: &creationData)
  tpmKeyBE16(1, into: &creationData)
  creationData.append(0)
  tpmKeyBE16(0x000b, into: &creationData)
  tpmKeyBE16(34, into: &creationData)
  tpmKeyBE16(0x000b, into: &creationData)
  creationData.append(contentsOf: [UInt8](repeating: 0x22, count: 32))
  tpmKeyBE16(0, into: &creationData)
  tpmKeyBE16(creationData.count, into: &parameters)
  parameters.append(contentsOf: creationData)
  tpmKeyBE16(32, into: &parameters)
  parameters.append(contentsOf: [UInt8](repeating: 0x33, count: 32))
  tpmKeyBE16(0x8021, into: &parameters)
  tpmKeyBE32(0x4000_0001, into: &parameters)
  tpmKeyBE16(32, into: &parameters)
  parameters.append(contentsOf: [UInt8](repeating: 0x44, count: 32))
  var response: [UInt8] = []
  tpmKeyBE16(0x8002, into: &response)
  tpmKeyBE32(UInt32(10 + 4 + parameters.count + 5), into: &response)
  tpmKeyBE32(0, into: &response)
  tpmKeyBE32(UInt32(parameters.count), into: &response)
  response.append(contentsOf: parameters)
  response.append(contentsOf: [0, 0, 0, 0, 0])
  return response
}

final class TpmKeyCommandTests: XCTestCase {
  func testMeasuredBootPolicyDigestsUseCanonicalPCREncoding() {
    let measurements = tpmKeyMeasurements()
    var pcrDigest = [UInt8](repeating: 0, count: 32)
    var policyDigest = [UInt8](repeating: 0, count: 32)
    pcrDigest.withUnsafeMutableBytes { digest in
      XCTAssertTrue(writeTarwinTpmMeasuredBootPCRDigest(measurements, into: digest))
    }
    policyDigest.withUnsafeMutableBytes { digest in
      XCTAssertTrue(writeTarwinTpmMeasuredBootPolicyDigest(measurements, into: digest))
    }
    XCTAssertEqual(pcrDigest, tpmKeyPCRDigest(measurements))
    XCTAssertEqual(policyDigest, tpmKeyPolicyDigest(measurements))
    var selection = [UInt8](repeating: 0, count: 9)
    selection.withUnsafeMutableBytes { bytes in
      XCTAssertTrue(writeTarwinTpmCanonicalPCRSelection(into: bytes))
    }
    XCTAssertEqual(selection, [0, 0, 0, 1, 0, 0x0b, 2, 0, 0x1f])

    var otherMeasurements = measurements
    otherMeasurements = BootMeasurements(
      bootSet: otherMeasurements.bootSet,
      bootConfiguration: otherMeasurements.bootConfiguration,
      earlyProcesses: otherMeasurements.earlyProcesses,
      systemSnapshot: otherMeasurements.systemSnapshot,
      softRebootBootSet: tpmKeyMeasurement(1))
    var otherPolicy = [UInt8](repeating: 0, count: 32)
    otherPolicy.withUnsafeMutableBytes { digest in
      XCTAssertTrue(writeTarwinTpmMeasuredBootPolicyDigest(otherMeasurements, into: digest))
    }
    XCTAssertNotEqual(policyDigest, otherPolicy)
  }

  func testSealedKeyRecordRoundTripsCanonicalMeasurementPolicyObject() throws {
    let measurements = tpmKeyMeasurements()
    let publicBlob = tpmKeyCanonicalPublic(measurements: measurements)
    let expectedCount = try XCTUnwrap(
      tarwinTpmSealedKeyRecordByteCount(
        publicBlobBytes: publicBlob.count, privateBlobBytes: tpmKeyTestPrivate.count))
    XCTAssertEqual(expectedCount, 74)
    var output = [UInt8](repeating: 0x6d, count: expectedCount)
    let written = publicBlob.withUnsafeBytes { publicBytes in
      tpmKeyTestPrivate.withUnsafeBytes { privateBytes in
        output.withUnsafeMutableBytes { outputBytes in
          writeTarwinTpmSealedKeyRecord(
            keyClass: .sealing, publicBlob: publicBytes, privateBlob: privateBytes,
            into: outputBytes)
        }
      }
    }
    XCTAssertEqual(written, expectedCount)
    XCTAssertEqual(Array(output[0..<4]), [0x54, 0x54, 0x4b, 0x31])
    XCTAssertEqual(output[4], KeyringKeyClass.sealing.rawValue)
    XCTAssertEqual(Array(output[20..<68]), publicBlob)
    XCTAssertEqual(Array(output[68..<74]), tpmKeyTestPrivate)

    let parsed = output.withUnsafeBytes { parseTarwinTpmSealedKeyRecord($0) }
    XCTAssertEqual(parsed?.keyClass, .sealing)
    XCTAssertEqual(parsed?.publicBlob, Optional(20..<68))
    XCTAssertEqual(parsed?.privateBlob, Optional(68..<74))
    XCTAssertTrue(publicBlob.withUnsafeBytes {
      tarwinTpmPublicBlobSealedToMeasurements($0, measurements: measurements)
    })
  }

  func testSealedKeyRecordRejectsPasswordBypassOrWrongMeasurementPolicy() {
    let measurements = tpmKeyMeasurements()
    let publicBlob = tpmKeyCanonicalPublic(measurements: measurements)
    var output = [UInt8](repeating: 0, count: 74)
    publicBlob.withUnsafeBytes { publicBytes in
      tpmKeyTestPrivate.withUnsafeBytes { privateBytes in
        output.withUnsafeMutableBytes { outputBytes in
          XCTAssertEqual(
            writeTarwinTpmSealedKeyRecord(
              keyClass: .sealing, publicBlob: publicBytes, privateBlob: privateBytes,
              into: outputBytes), 74)
        }
      }
    }

    var passwordBypass = output
    passwordBypass[29] |= 0x40
    XCTAssertNil(passwordBypass.withUnsafeBytes { parseTarwinTpmSealedKeyRecord($0) })
    var signingObject = output
    signingObject[27] |= 0x04
    XCTAssertNil(signingObject.withUnsafeBytes { parseTarwinTpmSealedKeyRecord($0) })
    var movableObject = output
    movableObject[29] &= ~0x10
    XCTAssertNil(movableObject.withUnsafeBytes { parseTarwinTpmSealedKeyRecord($0) })
    var nonCanonicalAttribute = output
    nonCanonicalAttribute[28] |= 0x04
    XCTAssertNil(nonCanonicalAttribute.withUnsafeBytes { parseTarwinTpmSealedKeyRecord($0) })
    var wrongPolicy = output
    wrongPolicy[33] ^= 1
    XCTAssertFalse(wrongPolicy.withUnsafeBytes { recordBytes in
      tarwinTpmPublicBlobSealedToMeasurements(
        UnsafeRawBufferPointer(start: recordBytes.baseAddress.map { $0 + 20 }, count: 48),
        measurements: measurements)
    })
  }

  func testLoadCommandUsesCanonicalPasswordSessionAndBlobOrder() throws {
    let publicBlob = tpmKeyCanonicalPublic(measurements: tpmKeyMeasurements())
    var output = [UInt8](repeating: 0, count: 128)
    let encoded = publicBlob.withUnsafeBytes { publicBytes in
      tpmKeyTestPrivate.withUnsafeBytes { privateBytes in
        output.withUnsafeMutableBytes { outputBytes in
          encodeTarwinTpmLoadCommand(
            parentHandle: 0x8100_0001, publicBlob: publicBytes,
            privateBlob: privateBytes, into: outputBytes)
        }
      }
    }
    let count = try XCTUnwrap(encoded)
    XCTAssertEqual(count, 81)
    var expected: [UInt8] = []
    tpmKeyBE16(0x8002, into: &expected)
    tpmKeyBE32(81, into: &expected)
    tpmKeyBE32(0x157, into: &expected)
    tpmKeyBE32(0x8100_0001, into: &expected)
    tpmKeyBE32(9, into: &expected)
    tpmKeyBE32(0x4000_0009, into: &expected)
    expected.append(contentsOf: [0, 0, 0, 0, 0])
    expected.append(contentsOf: tpmKeyTestPrivate)
    expected.append(contentsOf: publicBlob)
    XCTAssertEqual(Array(output[0..<count]), expected)
  }

  func testLoadResponseMustNameTheExactPublicBlob() {
    let publicBlob = tpmKeyCanonicalPublic(measurements: tpmKeyMeasurements())
    let objectName = tpmKeyObjectName(publicBlob)
    let response = tpmKeyLoadResponse(handle: 0x8000_0042, objectName: objectName)
    let handle = response.withUnsafeBytes { responseBytes in
      publicBlob.withUnsafeBytes { publicBytes in
        decodeTarwinTpmLoadResponse(responseBytes, expectedPublicBlob: publicBytes)
      }
    }
    XCTAssertEqual(handle, 0x8000_0042)

    var wrongObject = response
    wrongObject[22] ^= 1
    let wrongHandle = wrongObject.withUnsafeBytes { responseBytes in
      publicBlob.withUnsafeBytes { publicBytes in
        decodeTarwinTpmLoadResponse(responseBytes, expectedPublicBlob: publicBytes)
      }
    }
    XCTAssertNil(wrongHandle)
  }

  func testPolicySessionCommandsHaveCanonicalWireShape() throws {
    var start = [UInt8](repeating: 0, count: 59)
    let startWritten = tpmKeyTestCallerNonce.withUnsafeBytes { nonce in
      start.withUnsafeMutableBytes { output in
        encodeTarwinTpmPolicySessionStartCommand(nonceCaller: nonce, into: output)
      }
    }
    XCTAssertEqual(startWritten, 59)
    XCTAssertEqual(Array(start[0..<18]), [
      0x80, 0x01, 0, 0, 0, 59, 0, 0, 1, 0x76,
      0x40, 0, 0, 7, 0x40, 0, 0, 7,
    ])
    XCTAssertEqual(Array(start[18..<20]), [0, 32])
    XCTAssertEqual(Array(start[20..<52]), tpmKeyTestCallerNonce)
    XCTAssertEqual(Array(start[52...]), [0, 0, 1, 0, 0x10, 0, 0x0b])

    var startResponse: [UInt8] = []
    tpmKeyBE16(0x8001, into: &startResponse)
    tpmKeyBE32(48, into: &startResponse)
    tpmKeyBE32(0, into: &startResponse)
    tpmKeyBE32(0x0300_0002, into: &startResponse)
    tpmKeyBE16(32, into: &startResponse)
    startResponse.append(contentsOf: tpmKeyTestSessionNonce)
    let session = startResponse.withUnsafeBytes {
      decodeTarwinTpmPolicySessionStartResponse($0)
    }
    XCTAssertEqual(session?.handle, 0x0300_0002)
    if let session {
      for index in 0..<32 { XCTAssertEqual(session.nonceTPM[index], tpmKeyTestSessionNonce[index]) }
    }

    var policy = [UInt8](repeating: 0, count: 57)
    let policyWritten = policy.withUnsafeMutableBytes {
      encodeTarwinTpmPolicyPCRCommand(
        sessionHandle: 0x0300_0002, measurements: tpmKeyMeasurements(), into: $0)
    }
    XCTAssertEqual(policyWritten, 57)
    XCTAssertEqual(Array(policy[0..<14]), [
      0x80, 0x01, 0, 0, 0, 57, 0, 0, 1, 0x7f, 0x03, 0, 0, 2,
    ])
    XCTAssertEqual(Array(policy[14..<16]), [0, 32])
    XCTAssertEqual(Array(policy[48...]), [0, 0, 0, 1, 0, 0x0b, 2, 0, 0x1f])
    let success: [UInt8] = [0x80, 0x01, 0, 0, 0, 10, 0, 0, 0, 0]
    XCTAssertTrue(success.withUnsafeBytes { tarwinTpmPolicyPCRResponseValid($0) })
  }

  func testPolicyUnsealCommandAndAuthenticatedResponseCarryExactlyPayload() throws {
    let publicBlob = tpmKeyCanonicalPublic(measurements: tpmKeyMeasurements())
    let objectName = tpmKeyObjectName(publicBlob)
    var command = [UInt8](repeating: 0, count: 91)
    let encoded = objectName.withUnsafeBytes { name in
      tpmKeyTestCallerNonce.withUnsafeBytes { caller in
        tpmKeyTestSessionNonce.withUnsafeBytes { sessionNonce in
          command.withUnsafeMutableBytes { output in
            encodeTarwinTpmPolicyUnsealCommand(
              objectHandle: 0x8000_0042, objectName: name,
              sessionHandle: 0x0300_0002, nonceCaller: caller,
              nonceTPM: sessionNonce, into: output)
          }
        }
      }
    }
    XCTAssertEqual(encoded, 91)
    XCTAssertEqual(Array(command[0..<14]), [
      0x80, 0x02, 0, 0, 0, 91, 0, 0, 1, 0x5e, 0x80, 0, 0, 0x42,
    ])
    XCTAssertEqual(Array(command[14..<22]), [0, 0, 0, 73, 0x03, 0, 0, 2])
    XCTAssertEqual(Array(command[22..<24]), [0, 32])
    XCTAssertEqual(Array(command[24..<56]), tpmKeyTestCallerNonce)
    XCTAssertEqual(command[56], 0)
    XCTAssertEqual(Array(command[57..<59]), [0, 32])

    let payload = (0..<32).map { UInt8(truncatingIfNeeded: $0 * 7 + 3) }
    let response = tpmKeyUnsealResponse(payload: payload, callerNonce: tpmKeyTestCallerNonce)
    var output = [UInt8](repeating: 0x6d, count: 40)
    let decoded = response.withUnsafeBytes { responseBytes in
      tpmKeyTestCallerNonce.withUnsafeBytes { caller in
        output.withUnsafeMutableBytes { outputBytes in
          decodeTarwinTpmPolicyUnsealResponse(
            responseBytes, nonceCaller: caller, into: outputBytes)
        }
      }
    }
    XCTAssertEqual(decoded, 32)
    XCTAssertEqual(Array(output[0..<32]), payload)
    XCTAssertTrue(output[32...].allSatisfy { $0 == 0x6d })

    var badHmac = response
    badHmac[badHmac.count - 1] ^= 1
    output = [UInt8](repeating: 0x6d, count: 40)
    XCTAssertNil(badHmac.withUnsafeBytes { responseBytes in
      tpmKeyTestCallerNonce.withUnsafeBytes { caller in
        output.withUnsafeMutableBytes { outputBytes in
          decodeTarwinTpmPolicyUnsealResponse(
            responseBytes, nonceCaller: caller, into: outputBytes)
        }
      }
    })
    XCTAssertTrue(output.allSatisfy { $0 == 0x6d })
  }

  func testFlushContextUsesNoSessionAndRequiresExactSuccessResponse() throws {
    var command = [UInt8](repeating: 0, count: 14)
    let encoded = command.withUnsafeMutableBytes {
      encodeTarwinTpmFlushContextCommand(objectHandle: 0x8000_0042, into: $0)
    }
    XCTAssertEqual(encoded, 14)
    XCTAssertEqual(command, [
      0x80, 0x01, 0, 0, 0, 14, 0, 0, 1, 0x65, 0x80, 0, 0, 0x42,
    ])
    let success: [UInt8] = [0x80, 0x01, 0, 0, 0, 10, 0, 0, 0, 0]
    XCTAssertTrue(success.withUnsafeBytes { tarwinTpmFlushContextResponseValid($0) })
  }

  func testTransferStorageRejectsOverlappingScratchAndRecord() {
    var backing = [UInt8](repeating: 0, count: 256)
    backing.withUnsafeMutableBytes { bytes in
      let command = UnsafeMutableRawBufferPointer(start: bytes.baseAddress, count: 64)
      let response = UnsafeMutableRawBufferPointer(
        start: bytes.baseAddress.map { $0 + 64 }, count: 64)
      let secret = UnsafeMutableRawBufferPointer(
        start: bytes.baseAddress.map { $0 + 128 }, count: 64)
      let outsideRecord = UnsafeRawBufferPointer(start: bytes.baseAddress.map { $0 + 192 }, count: 16)
      XCTAssertTrue(tarwinTpmKeyTransferStorageDisjoint(
        record: outsideRecord, commandScratch: command,
        responseScratch: response, secretScratch: secret))
      let overlappingRecord = UnsafeRawBufferPointer(start: bytes.baseAddress, count: 16)
      XCTAssertFalse(tarwinTpmKeyTransferStorageDisjoint(
        record: overlappingRecord, commandScratch: command,
        responseScratch: response, secretScratch: secret))
      let overlappingSecret = UnsafeMutableRawBufferPointer(
        start: bytes.baseAddress.map { $0 + 96 }, count: 64)
      XCTAssertFalse(tarwinTpmKeyTransferStorageDisjoint(
        record: outsideRecord, commandScratch: command,
        responseScratch: response, secretScratch: overlappingSecret))
    }
  }

  func testCreateCommandAndResponseRoundTripCanonicalMeasuredObject() throws {
    let measurements = tpmKeyMeasurements()
    let expectedPublic = tpmKeyCanonicalPublic(measurements: measurements)
    var publicBlob = [UInt8](repeating: 0, count: 48)
    publicBlob.withUnsafeMutableBytes {
      XCTAssertTrue(writeTarwinTpmMeasuredSealedPublicBlob(measurements: measurements, into: $0))
    }
    XCTAssertEqual(publicBlob, expectedPublic)

    let secret = (0..<32).map { UInt8(truncatingIfNeeded: 0x40 + $0) }
    var command = [UInt8](repeating: 0, count: 160)
    let encoded = secret.withUnsafeBytes { secretBytes in
      publicBlob.withUnsafeBytes { publicBytes in
        command.withUnsafeMutableBytes { output in
          encodeTarwinTpmCreateCommand(
            parentHandle: 0x8100_0001, secret: secretBytes,
            publicBlob: publicBytes, into: output)
        }
      }
    }
    XCTAssertEqual(encoded, 119)
    XCTAssertEqual(Array(command[0..<14]), [
      0x80, 0x02, 0, 0, 0, 119, 0, 0, 1, 0x53, 0x81, 0, 0, 1,
    ])
    XCTAssertEqual(Array(command[27..<35]), [0, 36, 0, 0, 0, 32, 0x40, 0x41])
    XCTAssertEqual(Array(command[27 + 6 + 32..<27 + 6 + 32 + 48]), publicBlob)
    XCTAssertEqual(Array(command[113..<119]), [0, 0, 0, 0, 0, 0])

    let privateBlob = tpmKeyTestPrivate
    let response = tpmKeyCreateResponse(publicBlob: publicBlob, privateBlob: privateBlob)
    let decoded = response.withUnsafeBytes { responseBytes in
      publicBlob.withUnsafeBytes { publicBytes in
        decodeTarwinTpmCreateResponse(responseBytes, expectedPublicBlob: publicBytes)
      }
    }
    let blobs = try XCTUnwrap(decoded)
    XCTAssertEqual(Array(response[blobs.privateBlob]), privateBlob)
    XCTAssertEqual(Array(response[blobs.publicBlob]), publicBlob)

    var substituted = response
    substituted[blobs.publicBlob.lowerBound + 20] ^= 1
    XCTAssertNil(substituted.withUnsafeBytes { responseBytes in
      publicBlob.withUnsafeBytes { publicBytes in
        decodeTarwinTpmCreateResponse(responseBytes, expectedPublicBlob: publicBytes)
      }
    })
    var trailing = response
    trailing[trailing.count - 1] = 1
    XCTAssertNil(trailing.withUnsafeBytes { responseBytes in
      publicBlob.withUnsafeBytes { publicBytes in
        decodeTarwinTpmCreateResponse(responseBytes, expectedPublicBlob: publicBytes)
      }
    })
  }

  func testCreateCommandRefusesOverlapBeforeWriting() throws {
    let measurements = tpmKeyMeasurements()
    let publicBlob = tpmKeyCanonicalPublic(measurements: measurements)
    var backing = [UInt8](repeating: 0x6d, count: 160)
    let encoded = backing.withUnsafeMutableBytes { output in
      publicBlob.withUnsafeBytes { publicBytes in
        encodeTarwinTpmCreateCommand(
          parentHandle: 0x8100_0001,
          secret: UnsafeRawBufferPointer(start: output.baseAddress, count: 32),
          publicBlob: publicBytes, into: output)
      }
    }
    XCTAssertNil(encoded)
    XCTAssertTrue(backing.allSatisfy { $0 == 0x6d })

    var output = [UInt8](repeating: 0, count: 512)
    output.withUnsafeMutableBytes { outputBytes in
      let publicScratch = UnsafeMutableRawBufferPointer(start: outputBytes.baseAddress, count: 48)
      let secretScratch = UnsafeMutableRawBufferPointer(
        start: outputBytes.baseAddress.map { $0 + 48 }, count: 64)
      let command = UnsafeMutableRawBufferPointer(
        start: outputBytes.baseAddress.map { $0 + 112 }, count: 128)
      let response = UnsafeMutableRawBufferPointer(
        start: outputBytes.baseAddress.map { $0 + 240 }, count: 128)
      let record = UnsafeMutableRawBufferPointer(
        start: outputBytes.baseAddress.map { $0 + 368 }, count: 128)
      XCTAssertTrue(tarwinTpmKeyProvisioningStorageDisjoint(
        publicScratch: publicScratch, secretScratch: secretScratch,
        commandScratch: command, responseScratch: response, output: record))
      let overlapping = UnsafeMutableRawBufferPointer(
        start: outputBytes.baseAddress.map { $0 + 96 }, count: 64)
      XCTAssertFalse(tarwinTpmKeyProvisioningStorageDisjoint(
        publicScratch: publicScratch, secretScratch: secretScratch,
        commandScratch: overlapping, responseScratch: response, output: record))
    }
  }
}
