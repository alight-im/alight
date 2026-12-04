import XCTest
@testable import TarwinAttest

private func be16(_ value: UInt16) -> [UInt8] {
  [UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]
}

private func be32(_ value: UInt32) -> [UInt8] {
  [
    UInt8(truncatingIfNeeded: value >> 24),
    UInt8(truncatingIfNeeded: value >> 16),
    UInt8(truncatingIfNeeded: value >> 8),
    UInt8(truncatingIfNeeded: value),
  ]
}

private func digest(_ byte: UInt8) -> InlineArray<32, UInt8> {
  InlineArray<32, UInt8>(repeating: byte)
}

private func digestBytes(_ value: InlineArray<32, UInt8>) -> [UInt8] {
  (0..<32).map { value[$0] }
}

private func pcrReadBody(
  digests: [InlineArray<32, UInt8>],
  selectionBytes: [UInt8],
  updateCounter: UInt32,
  declaredDigestCount: Int? = nil
) -> [UInt8] {
  var body = be32(updateCounter) + be32(1) + be16(0x000b)
    + [UInt8(selectionBytes.count)] + selectionBytes
    + be32(UInt32(declaredDigestCount ?? digests.count))
  for value in digests {
    body += be16(32) + digestBytes(value)
  }
  return body
}

private func pcrReadResponse(
  digests: [InlineArray<32, UInt8>],
  selectionBytes: [UInt8] = [0, 0x1f, 0],
  updateCounter: UInt32 = 17,
  responseCode: UInt32 = 0,
  trailing: [UInt8] = [],
  declaredDigestCount: Int? = nil
) -> [UInt8] {
  let body = pcrReadBody(
    digests: digests, selectionBytes: selectionBytes, updateCounter: updateCounter,
    declaredDigestCount: declaredDigestCount)
  let count = UInt32(10 + body.count + trailing.count)
  return be16(0x8001) + be32(count) + be32(responseCode) + body + trailing
}

private let validDigests = [digest(1), digest(2), digest(3), digest(4), digest(5)]

private func validPCRState() -> AttestationPCRState {
  AttestationPCRState(
    bootSet: validDigests[0], bootConfiguration: validDigests[1],
    earlyProcesses: validDigests[2], systemSnapshot: validDigests[3],
    softRebootBootSet: validDigests[4])
}

final class PCRReadValidationTests: XCTestCase {
  func testCompletePCRReadDecodesExactlyAndVerifiesReplayedState() {
    let response = pcrReadResponse(digests: validDigests)
    let decoded = response.withUnsafeBytes { decodeTarwinPCRReadResponse($0) }
    guard case .success(let snapshot) = decoded else {
      XCTFail("valid PCR read rejected: \(decoded)")
      return
    }
    XCTAssertEqual(snapshot.updateCounter, 17)
    XCTAssertEqual(snapshot.pcrs, validPCRState())

    let verified = response.withUnsafeBytes {
      verifyTarwinPCRReadSnapshot($0, replayed: validPCRState())
    }
    guard case .success(let verifiedSnapshot) = verified else {
      XCTFail("matching PCR read rejected: \(verified)")
      return
    }
    XCTAssertEqual(verifiedSnapshot.pcrs, validPCRState())
  }

  func testSelectionPaddingIsRepresentationButSelectedBitsAreExact() {
    let validSelections: [[UInt8]] = [[0, 0x1f], [0, 0x1f, 0], [0, 0x1f, 0, 0]]
    for selection in validSelections {
      let response = pcrReadResponse(digests: validDigests, selectionBytes: selection)
      guard case .success = response.withUnsafeBytes({ decodeTarwinPCRReadResponse($0) }) else {
        XCTFail("valid padded selection \(selection) rejected")
        return
      }
    }

    let invalidSelections: [[UInt8]] = [
      [0, 0x0f],       // missing PCR 12
      [0, 0x1f, 1],    // PCR 16 also selected
      [1, 0x1f],       // PCR 0 also selected
      [0, 0x3f],       // PCR 13 also selected
      [0x80, 0x1f],    // PCR 7 also selected
    ]
    for selection in invalidSelections {
      let response = pcrReadResponse(digests: validDigests, selectionBytes: selection)
      guard case .failure(.invalidPCRReadResponse) = response.withUnsafeBytes({
        decodeTarwinPCRReadResponse($0)
      }) else {
        XCTFail("selection \(selection) was accepted")
        return
      }
    }
  }

  func testMalformedDigestListTrailingBytesAndErrorsNeverProduceASnapshot() {
    for count in [0, 4, 6] {
      let digests = count == 6
        ? validDigests + [digest(9)] : Array(validDigests.prefix(count))
      let response = pcrReadResponse(
        digests: digests, declaredDigestCount: count)
      guard case .failure(.invalidPCRReadResponse) = response.withUnsafeBytes({
        decodeTarwinPCRReadResponse($0)
      }) else {
        XCTFail("digest count \(count) accepted")
        return
      }
    }

    let trailingResponse = pcrReadResponse(digests: validDigests, trailing: [0])
    guard case .failure(.invalidPCRReadResponse) = trailingResponse.withUnsafeBytes({
      decodeTarwinPCRReadResponse($0)
    }) else {
      XCTFail("trailing response byte accepted")
      return
    }

    let errorResponse = pcrReadResponse(digests: validDigests, responseCode: 0x100)
    guard case .failure(.tpmPCRReadError) = errorResponse.withUnsafeBytes({
      decodeTarwinPCRReadResponse($0)
    }) else {
      XCTFail("TPM error response was not reported as an error")
      return
    }
  }

  func testTruncationNeverProducesAPartialSnapshot() {
    let whole = pcrReadResponse(digests: validDigests)
    for length in 0..<whole.count {
      let truncated = Array(whole[..<length])
      if case .success = truncated.withUnsafeBytes({ decodeTarwinPCRReadResponse($0) }) {
        XCTFail("truncated PCR response of \(length) bytes accepted")
      }
    }
  }

  func testOneDifferentLiveRegisterFailsTheWholeComparison() {
    var wrong = validDigests
    wrong[3] = digest(99)
    let response = pcrReadResponse(digests: wrong)
    guard case .failure(.livePCRMismatch) = response.withUnsafeBytes({
      verifyTarwinPCRReadSnapshot($0, replayed: validPCRState())
    }) else {
      XCTFail("one mismatched PCR did not fail the complete snapshot")
      return
    }
  }

  func testPCRReadCommandIsTheTarwinSelectionAndIsWrittenOnlyWhenComplete() {
    var storage = [UInt8](repeating: 0, count: 20)
    let written = storage.withUnsafeMutableBytes { encodeTarwinPCRReadCommand(into: $0) }
    XCTAssertEqual(written, 20)
    XCTAssertEqual(Array(storage[0..<2]), be16(0x8001))
    XCTAssertEqual(Array(storage[2..<6]), be32(20))
    XCTAssertEqual(Array(storage[6..<10]), be32(0x0000_017e))
    XCTAssertEqual(Array(storage[10..<14]), be32(1))
    XCTAssertEqual(Array(storage[14..<20]), be16(0x000b) + [3, 0, 0x1f, 0])

    var small = [UInt8](repeating: 0xaa, count: 19)
    let smallWritten = small.withUnsafeMutableBytes { encodeTarwinPCRReadCommand(into: $0) }
    XCTAssertNil(smallWritten)
    XCTAssertTrue(small.allSatisfy { $0 == 0xaa })
  }
}
