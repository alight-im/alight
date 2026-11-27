import XCTest

@testable import VirtioGuest

final class MmioTests: XCTestCase {
  func testDeviceRejectingFeaturesNeverGetsDriverOk() {
    var status: UInt32 = 0
    var high: UInt32 = 0
    let read: (UInt32) -> UInt32 = { reg in
      if reg == 0 { return 0x7472_6976 }
      if reg == 4 || reg == 8 { return 2 }
      if reg == 0x70 { return status }
      if reg == 0x10 && high == 1 { return 3 }
      return 0
    }
    let write: (UInt32, UInt32) -> Void = { reg, v in
      if reg == 0x70 { status = v == 11 ? 3 : v }
      if reg == 0x14 { high = v }
    }
    XCTAssertTrue(negotiateMmio(2, 0, read, write, { return false }) == MmioFeatures.unavailable)
    XCTAssertTrue(!driverReady(read, write))
    XCTAssertTrue(status == 0x83)
  }


  func testNetNegotiationRefusesDependentSegmentationWithoutItsRequirement() {
    func negotiate(offeredLow: UInt32, offeredHigh: UInt32 = 3) -> (MmioFeatures, UInt64) {
      var status: UInt32 = 0
      var featureSelect: UInt32 = 0
      var driverSelect: UInt32 = 0
      var acceptedLow: UInt32 = 0
      var acceptedHigh: UInt32 = 0
      let read: (UInt32) -> UInt32 = { reg in
        if reg == 0 { return 0x7472_6976 }
        if reg == 4 || reg == 8 { return reg == 4 ? 2 : 1 }
        if reg == 0x70 { return status }
        if reg == 0x10 { return featureSelect == 0 ? offeredLow : offeredHigh }
        return 0
      }
      let write: (UInt32, UInt32) -> Void = { reg, value in
        if reg == 0x70 { status = value == 11 ? 11 : value }
        if reg == 0x14 { featureSelect = value }
        if reg == 0x24 { driverSelect = value }
        if reg == 0x20 {
          if driverSelect == 0 { acceptedLow = value } else { acceptedHigh = value }
        }
      }
      let result = negotiateMmio(
        1, NetConfiguration.deviceBits, read, write,
        deviceBitsForOffered: { NetConfiguration.deviceBits(offered: $0) }, { false })
      return (result, UInt64(acceptedHigh) << 32 | UInt64(acceptedLow))
    }

    let mandatory: UInt64 = 0x3_0000_0000
    let tso4 = UInt32(virtioNetHostTso4Feature)
    let missingChecksum = negotiate(offeredLow: tso4)
    XCTAssertEqual(missingChecksum.0, .negotiated(mandatory))
    XCTAssertEqual(missingChecksum.1, mandatory)

    let withChecksum = negotiate(offeredLow: tso4 | UInt32(virtioNetChecksumFeature))
    let expected = mandatory | virtioNetChecksumFeature | virtioNetHostTso4Feature
    XCTAssertEqual(withChecksum.0, .negotiated(expected))
    XCTAssertEqual(withChecksum.1, expected)

    let guestTso = UInt32(virtioNetGuestTso4Feature | virtioNetGuestEcnFeature)
    let guestMissingChecksum = negotiate(offeredLow: guestTso)
    XCTAssertEqual(guestMissingChecksum.0, .negotiated(mandatory))
    XCTAssertEqual(guestMissingChecksum.1, mandatory)

    let guestOffer = UInt32(
      virtioNetGuestChecksumFeature | virtioNetGuestTso4Feature | virtioNetGuestTso6Feature
        | virtioNetGuestEcnFeature)
    let withGuestChecksum = negotiate(offeredLow: guestOffer)
    let guestExpected = mandatory | virtioNetGuestChecksumFeature | virtioNetGuestTso4Feature
      | virtioNetGuestTso6Feature | virtioNetGuestEcnFeature
    XCTAssertEqual(withGuestChecksum.0, .negotiated(guestExpected))
    XCTAssertEqual(withGuestChecksum.1, guestExpected)

    let ecnWithoutTso = negotiate(
      offeredLow: UInt32(virtioNetGuestChecksumFeature | virtioNetGuestEcnFeature))
    let checksumOnly = mandatory | virtioNetGuestChecksumFeature
    XCTAssertEqual(ecnWithoutTso.0, .negotiated(checksumOnly))
    XCTAssertEqual(ecnWithoutTso.1, checksumOnly)


    let usoHigh = UInt32(virtioNetHostUsoFeature >> 32)
    let usoMissingChecksum = negotiate(offeredLow: 0, offeredHigh: 3 | usoHigh)
    XCTAssertEqual(usoMissingChecksum.0, .negotiated(mandatory))
    XCTAssertEqual(usoMissingChecksum.1, mandatory)

    let withUso = negotiate(
      offeredLow: UInt32(virtioNetChecksumFeature), offeredHigh: 3 | usoHigh)
    let usoExpected = mandatory | virtioNetChecksumFeature | virtioNetHostUsoFeature
    XCTAssertEqual(withUso.0, .negotiated(usoExpected))
    XCTAssertEqual(withUso.1, usoExpected)


    let guestUso = virtioNetGuestUso4Feature | virtioNetGuestUso6Feature
    let guestUsoHigh = UInt32(guestUso >> 32)
    let guestUsoMissingChecksum = negotiate(offeredLow: 0, offeredHigh: 3 | guestUsoHigh)
    XCTAssertEqual(guestUsoMissingChecksum.0, .negotiated(mandatory))
    XCTAssertEqual(guestUsoMissingChecksum.1, mandatory)

    let withGuestUso = negotiate(
      offeredLow: UInt32(virtioNetGuestChecksumFeature), offeredHigh: 3 | guestUsoHigh)
    let guestUsoExpected = mandatory | virtioNetGuestChecksumFeature | guestUso
    XCTAssertEqual(withGuestUso.0, .negotiated(guestUsoExpected))
    XCTAssertEqual(withGuestUso.1, guestUsoExpected)
  }

  func testReadRequestPublishesHeaderThenDeviceWritableDataAndStatus() {
    var q = SplitQueue()
    XCTAssertTrue(q.initialize(4))
    var packedFlags: UInt16 = 0
    var header: UInt64 = 0
    var pending: UInt8 = 0
    let packet = BlockPacket(
      op: .read, sector: 3, bytes: 512, header: 4096, data: 8192, status: 12288)
    XCTAssertTrue(
      submitBlock(
        &q, 1, packet, 4, 0, { a, k, s in header = s },
        { a, v in pending = v }, { i, a, n, f, l in packedFlags = (packedFlags << 4) | f },
        { i, h in }, { idx in }))
    XCTAssertTrue(blockCompletion(0, .read, 512, 1) == GuestBlockResult.protocolError)
    XCTAssertTrue(blockCompletion(0, .read, 512, 513) == GuestBlockResult.ok)
    XCTAssertTrue(header == 3 && pending == 255 && packedFlags == 0x132)
    XCTAssertTrue(blockCompletion(pending, .read, 512, 513) == GuestBlockResult.protocolError)
  }
}
