import XCTest

@testable import WiFiDriver

/// Behavioral and parity tests of legacy power-save wire evidence. TIM
/// indexing is checked against the independent Linux mac80211 arithmetic
/// (`bitmapControl & 0xfe` is the first represented bitmap octet), while
/// PS-Poll bytes are checked against the control-frame contract itself.
final class PowerSaveTests: XCTestCase {

  func testAssociationResponseDecodesSemanticAIDOnlyWhenWireMarkersArePresent() {
    // Capability, successful status, then association identifier seven with
    // the two association marker bits that the wire field must carry.
    let valid: [UInt8] = [1, 0, 0, 0, 7, 0xc0]
    XCTAssertEqual(7, WiFiFrames.decodeAssociationResponse(valid)?.associationID)
    var missingMarkers = valid
    missingMarkers[5] = 0
    XCTAssertNil(WiFiFrames.decodeAssociationResponse(missingMarkers))
  }

  private let sta: [UInt8] = [0x02, 0, 0, 0, 0, 1]
  private let ap: [UInt8] = [0x02, 0, 0, 0xaa, 0xbb, 0xcc]

  func testTIMBitmapOffsetAndAssociationBitsMatchMac80211Arithmetic() {
    // DTIM count zero, period three, bitmap control 0x0c. Bit zero is
    // clear and the remaining bits make the first represented octet 0x0c,
    // exactly as Linux computes `indexn1 = bitmap_ctrl & 0xfe`. One bitmap
    // octet therefore covers AIDs 96...103.
    guard let tim = WiFiPowerSave.TrafficIndicationMap(bytes: [0, 3, 0x0c, 0x81])
    else { return XCTFail("valid TIM refused") }
    XCTAssertEqual(12, tim.bitmapOffset)
    XCTAssertFalse(tim.buffersUnicast(associationID: 95))
    XCTAssertTrue(tim.buffersUnicast(associationID: 96))
    XCTAssertTrue(tim.buffersUnicast(associationID: 103))
    XCTAssertFalse(tim.buffersUnicast(associationID: 104))
    // A zero DTIM count is the only shape whose bit zero is group traffic
    // evidence. Here the bit is clear, so there is none.
    XCTAssertFalse(tim.groupTrafficBuffered)
  }

  func testTIMGroupEvidenceExistsOnlyAtDTIMBoundary() {
    guard let boundary = WiFiPowerSave.TrafficIndicationMap(bytes: [0, 3, 1, 0]),
      let beforeBoundary = WiFiPowerSave.TrafficIndicationMap(bytes: [1, 3, 1, 0])
    else { return XCTFail("valid TIMs refused") }
    XCTAssertTrue(boundary.groupTrafficBuffered)
    XCTAssertFalse(beforeBoundary.groupTrafficBuffered)
    XCTAssertNil(WiFiPowerSave.TrafficIndicationMap(bytes: [3, 3, 1, 0]))
    XCTAssertNil(WiFiPowerSave.TrafficIndicationMap(bytes: [0, 0, 1, 0]))
    XCTAssertNil(WiFiPowerSave.TrafficIndicationMap(bytes: [0, 3, 1]))
  }

  func testBeaconTIMExtractionRequiresExactSingleElement() {
    var fixed: [UInt8] = [UInt8](repeating: 0, count: 12)
    fixed.append(contentsOf: [WiFiElements.ID.tim, 4, 0, 3, 1, 0x80])
    guard let tim = WiFiPowerSave.trafficIndicationMap(beaconBody: fixed)
    else { return XCTFail("beacon TIM refused") }
    XCTAssertTrue(tim.groupTrafficBuffered)
    XCTAssertTrue(tim.buffersUnicast(associationID: 7))
    var duplicated = fixed
    duplicated.append(contentsOf: [WiFiElements.ID.tim, 4, 0, 3, 1, 0x80])
    XCTAssertNil(WiFiPowerSave.trafficIndicationMap(beaconBody: duplicated))
    var overrun = fixed
    overrun[13] = 5
    XCTAssertNil(WiFiPowerSave.trafficIndicationMap(beaconBody: overrun))
  }

  func testPSPollWireBytesAreExactControlEvidence() {
    guard let poll = WiFiPowerSave.composePSPoll(associationID: 7, bssid: ap, station: sta)
    else { return XCTFail("PS-Poll composition refused") }
    XCTAssertEqual(
      [0xa4, 0x00, 0x07, 0xc0] + ap + sta,
      poll)
    XCTAssertNil(WiFiPowerSave.composePSPoll(associationID: 0, bssid: ap, station: sta))
    XCTAssertNil(WiFiPowerSave.composePSPoll(associationID: 2008, bssid: ap, station: sta))
  }

  func testNullPowerTransitionRoundTripAndPayloadRefusal() throws {
    guard let legacy = WiFiPowerSave.composePowerModeTransition(
      enteringPowerSave: true, usesQoS: false, associationID: 7,
      bssid: ap, station: sta, sequence: 33)
    else { return XCTFail("legacy null transition refused") }
    let decodedLegacy = try WiFiFrames.decode(legacy)
    XCTAssertEqual(.nullData, decodedLegacy.kind)
    XCTAssertTrue(decodedLegacy.powerManagement)
    XCTAssertFalse(decodedLegacy.protectedFrame)
    XCTAssertTrue(decodedLegacy.toDS)
    XCTAssertTrue(decodedLegacy.body.isEmpty)

    guard let qos = WiFiPowerSave.composePowerModeTransition(
      enteringPowerSave: false, usesQoS: true, associationID: 7,
      bssid: ap, station: sta, sequence: 34)
    else { return XCTFail("QoS null transition refused") }
    let decodedQoS = try WiFiFrames.decode(qos)
    XCTAssertEqual(.qosNullData, decodedQoS.kind)
    XCTAssertEqual(0, decodedQoS.qosControl)
    XCTAssertFalse(decodedQoS.powerManagement)
    XCTAssertTrue(decodedQoS.body.isEmpty)

    XCTAssertNil(
      WiFiFrames.encode(
        kind: .nullData, receiver: ap, transmitter: sta, bssid: ap,
        sequence: 1, toDS: true, body: [1]))
    XCTAssertThrowsError(try WiFiFrames.decode(qos + [0])) { error in
      XCTAssertEqual(error as? WiFiFrames.FrameError, .malformed)
    }
  }
}
