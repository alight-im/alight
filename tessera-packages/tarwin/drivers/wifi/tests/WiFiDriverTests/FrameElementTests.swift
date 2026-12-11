import XCTest

@testable import WiFiDriver

/// Behavioral tests of frame and element encoding and decoding: round
/// trips agree exactly, malformed bytes are refused, and nothing outside
/// the implemented forms is silently interpreted.
final class FrameElementTests: XCTestCase {
  private let sta: [UInt8] = [0x02, 0x00, 0x00, 0x00, 0x00, 0x01]
  private let ap: [UInt8] = [0x02, 0x00, 0x00, 0x00, 0x00, 0x02]

  func testManagementFrameRoundTrip() throws {
    let body = WiFiFrames.encodeAuthentication(algorithm: 0, sequence: 1, status: 0)
    guard
      let bytes = WiFiFrames.encode(
        kind: .authentication, receiver: ap, transmitter: sta, bssid: ap, sequence: 42,
        body: body)
    else { return XCTFail("encode failed") }
    let decoded = try WiFiFrames.decode(bytes)
    XCTAssertEqual(.authentication, decoded.kind)
    XCTAssertEqual(ap, decoded.receiver)
    XCTAssertEqual(sta, decoded.transmitter)
    XCTAssertEqual(ap, decoded.bssid)
    XCTAssertEqual(42, decoded.sequence)
    XCTAssertEqual(body, decoded.body)
    XCTAssertFalse(decoded.toDS)
    XCTAssertFalse(decoded.fromDS)
  }

  func testSequenceControlBitLayout() throws {
    // Sequence numbers occupy bits 4...15 of sequence control: a sequence
    // of 0xabc must survive the encode/decode boundary exactly, including
    // its nibble split across the two bytes.
    guard
      let bytes = WiFiFrames.encode(
        kind: .probeRequest, receiver: WiFiFrames.broadcast, transmitter: sta,
        bssid: WiFiFrames.broadcast, sequence: 0xabc, body: [0, 0])
    else { return XCTFail("encode failed") }
    let decoded = try WiFiFrames.decode(bytes)
    XCTAssertEqual(0xabc, decoded.sequence)
  }

  func testTruncatedAndMalformedFramesRefused() {
    XCTAssertThrowsError(try WiFiFrames.decode([]))
    XCTAssertThrowsError(try WiFiFrames.decode([UInt8](repeating: 0, count: 23)))
    // Nonzero protocol version is malformed.
    var frame = [UInt8](repeating: 0, count: 24)
    frame[0] = 1
    XCTAssertThrowsError(try WiFiFrames.decode(frame))
    // Both distribution-system bits set is malformed.
    frame[0] = 0
    frame[1] = 0x03
    XCTAssertThrowsError(try WiFiFrames.decode(frame))
    // Control frames are unimplemented, never misparsed as management.
    frame[1] = 0
    frame[0] = 0xa4  // Subtype 10 type 1 (control): block ack request.
    XCTAssertThrowsError(try WiFiFrames.decode(frame)) { error in
      XCTAssertEqual(error as? WiFiFrames.FrameError, .unimplemented)
    }
  }

  func testProtectedFrameBitDetected() {
    guard
      var bytes = WiFiFrames.encode(
        kind: .deauthentication, receiver: sta, transmitter: ap, bssid: ap, sequence: 0,
        body: WiFiFrames.encodeReason(7))
    else { return XCTFail("encode failed") }
    XCTAssertFalse(WiFiFrames.isProtected(bytes))
    bytes[1] |= 0x40
    XCTAssertTrue(WiFiFrames.isProtected(bytes))
  }

  func testElementWalkExactness() {
    // Two well-formed elements back to back.
    let body: [UInt8] = [0, 3, 1, 2, 3, 1, 2, 0x82, 0x84]
    let elements = WiFiElements.walk(body)
    XCTAssertEqual(2, elements?.count)
    XCTAssertEqual(0, elements?[0].id)
    XCTAssertEqual([1, 2, 3], elements?[0].bytes)
    // A truncated header or overrun fails the whole walk.
    XCTAssertNil(WiFiElements.walk([0]))
    XCTAssertNil(WiFiElements.walk([0, 5, 1, 2]))
    XCTAssertNil(WiFiElements.walk([0, 0, 1]))
  }

  func testRSNElementRoundTripAndAdmission() {
    let composed = WiFiElements.composeRSN()
    guard let elements = WiFiElements.walk(composed) else { return XCTFail("walk failed") }
    guard case .some(.some(let evidence)) = WiFiElements.rsn(elements)
    else { return XCTFail("rsn parse failed") }
    XCTAssertTrue(evidence.groupCipherIsCCMP)
    XCTAssertTrue(evidence.pairwiseHasCCMP)
    XCTAssertTrue(evidence.hasPSK)
    XCTAssertFalse(evidence.managementProtectionCapable)
    XCTAssertFalse(evidence.managementProtectionRequired)
    // Parity with the specification's selector byte order: suites are
    // transmitted as OUI 00-0f-ac followed by their type byte, not as
    // little-endian integers.
    XCTAssertEqual(
      [
        48, 20, 1, 0, 0x00, 0x0f, 0xac, 0x04, 1, 0, 0x00, 0x0f, 0xac, 0x04,
        1, 0, 0x00, 0x0f, 0xac, 0x02, 0, 0,
      ], composed)
  }

  func testRSNXElementExactness() {
    let composed = WiFiElements.composeRSNX()
    XCTAssertEqual([244, 1, 0x20], composed)
    guard let elements = WiFiElements.walk(composed),
      case .some(.some(true)) = WiFiElements.rsnxSAEHashToElementCapable(elements)
    else { return XCTFail("RSNX H2E capability refused") }

    // A wider capability field is extension space: the length nibble is
    // the field length minus one and unknown later bits do not affect the
    // exact H2E bit.
    guard let wideElements = WiFiElements.walk([244, 2, 0x21, 0x80]),
      case .some(.some(true)) = WiFiElements.rsnxSAEHashToElementCapable(wideElements)
    else { return XCTFail("wide RSNX refused") }
    // Bytes after the encoded capability field are forward-extension
    // space. They are not part of the capability bitfield and cannot
    // contradict the H2E bit that is inside it.
    guard let trailingElements = WiFiElements.walk([244, 3, 0x20, 0, 0x80]),
      case .some(.some(true)) = WiFiElements.rsnxSAEHashToElementCapable(trailingElements)
    else { return XCTFail("forward-extended RSNX refused") }
    guard let unmarkedElements = WiFiElements.walk([244, 1, 0]),
      case .some(.some(false)) = WiFiElements.rsnxSAEHashToElementCapable(unmarkedElements)
    else { return XCTFail("unmarked RSNX misread") }

    // The length bits are structural security evidence, not padding: a
    // length that runs beyond the element or a duplicate makes the
    // capability ambiguous.
    for malformed in [[244, 1, 0x21], [244, 0]] as [[UInt8]] {
      guard let broken = WiFiElements.walk(malformed),
        case .some(.none) = WiFiElements.rsnxSAEHashToElementCapable(broken)
      else { return XCTFail("malformed RSNX accepted") }
    }
    guard let duplicate = WiFiElements.walk(composed + composed),
      case .some(.none) = WiFiElements.rsnxSAEHashToElementCapable(duplicate)
    else { return XCTFail("duplicate RSNX accepted") }
    if WiFiElements.rsnxSAEHashToElementCapable([]) != nil {
      XCTFail("absent RSNX became evidence")
    }
  }

  func testRSNManagementProtectionAdmission() {
    let pmf = WiFiElements.composeRSN(
      managementProtectionCapable: true, managementProtectionRequired: true)
    guard let elements = WiFiElements.walk(pmf),
      case .some(.some(let evidence)) = WiFiElements.rsn(elements)
    else { return XCTFail("pmf RSN parse failed") }
    XCTAssertTrue(evidence.managementProtectionCapable)
    XCTAssertTrue(evidence.managementProtectionRequired)
    XCTAssertTrue(evidence.managementCipherIsBIPCMAC)
    // The zero-length PMKID count is structural and admitted; actual
    // cached PMKIDs remain outside the driver's contract.
    var withZeroPMKID = pmf
    withZeroPMKID[1] += 2
    withZeroPMKID.append(contentsOf: [0, 0])
    guard let zeroElements = WiFiElements.walk(withZeroPMKID),
      case .some(.some(let zeroEvidence)) = WiFiElements.rsn(zeroElements)
    else { return XCTFail("zero pmkid count refused") }
    XCTAssertTrue(zeroEvidence.managementProtectionRequired)
    var withCachedPMKID = pmf
    withCachedPMKID[1] += 18
    withCachedPMKID.append(contentsOf: [1, 0] + [UInt8](repeating: 0, count: 16))
    guard let cachedElements = WiFiElements.walk(withCachedPMKID),
      case .some(.none) = WiFiElements.rsn(cachedElements)
    else { return XCTFail("cached pmkid accepted") }
    // An explicit non-CMAC management cipher is parsed as evidence and
    // makes the network inadmissible to this implementation.
    var gmac = pmf
    gmac[1] += 6
    gmac.append(contentsOf: [0, 0, 0x00, 0x0f, 0xac, 0x0b])
    guard let gmacElements = WiFiElements.walk(gmac),
      case .some(.some(let gmacEvidence)) = WiFiElements.rsn(gmacElements)
    else { return XCTFail("explicit management cipher parse failed") }
    XCTAssertFalse(gmacEvidence.managementCipherIsBIPCMAC)
  }

  func testMalformedRSNRefused() {
    // Truncated RSN element content.
    let truncated: [UInt8] = [48, 4, 1, 0, 0, 0]
    guard let elements = WiFiElements.walk(truncated) else { return XCTFail("walk failed") }
    guard case .some(.none) = WiFiElements.rsn(elements)
    else { return XCTFail("malformed RSN accepted") }
    // Zero pairwise count is contradictory.
    var body: [UInt8] = [1, 0, 0, 0, 0xac, 4]
    body.append(contentsOf: [0, 0])
    let packed: [UInt8] = [48, UInt8(body.count)] + body
    guard let packedElements = WiFiElements.walk(packed) else { return XCTFail("walk failed") }
    guard case .some(.none) = WiFiElements.rsn(packedElements)
    else { return XCTFail("zero-count RSN accepted") }
    // Trailing extension bytes beyond the optional PMKID/management
    // cipher structure are not admitted.
    var extended = WiFiElements.composeRSN()
    // composeRSN ends after capabilities; append trailing garbage inside
    // the element by rebuilding the length.
    extended[1] += 1
    extended.append(0)
    guard let extendedElements = WiFiElements.walk(extended) else {
      return XCTFail("walk failed")
    }
    guard case .some(.none) = WiFiElements.rsn(extendedElements)
    else { return XCTFail("extended RSN accepted") }
  }

  func testQoSDataRoundTripAndWMMEvidence() throws {
    guard
      let bytes = WiFiFrames.encode(
        kind: .qosData, receiver: ap, transmitter: sta, bssid: ap, sequence: 42,
        toDS: true, protected: true, body: [0xaa, 0xaa, 3, 0, 0, 0, 8, 0, 1])
    else { return XCTFail("QoS encode failed") }
    let decoded = try WiFiFrames.decode(bytes)
    XCTAssertEqual(.qosData, decoded.kind)
    XCTAssertEqual(0, decoded.qosControl)
    XCTAssertEqual([0xaa, 0xaa, 3, 0, 0, 0, 8, 0, 1], decoded.body)
    // The QoS control field is header structure, never payload. Setting
    // Order implies an HT-control field this legacy path cannot align, so
    // that form is unimplemented rather than shifted into body bytes.
    var ordered = bytes
    ordered[1] |= 0x80
    XCTAssertThrowsError(try WiFiFrames.decode(ordered)) { error in
      XCTAssertEqual(error as? WiFiFrames.FrameError, .unimplemented)
    }

    var wmmParameter: [UInt8] = [
      WiFiElements.ID.vendorSpecific, 24, 0x00, 0x50, 0xf2, 2, 1, 1, 0, 0,
    ]
    wmmParameter.append(contentsOf: [UInt8](repeating: 0, count: 16))
    guard let elements = WiFiElements.walk(wmmParameter),
      case .some(.some(true)) = WiFiElements.wmmParameter(elements)
    else { return XCTFail("WMM parameter refused") }
    let duplicated = wmmParameter + wmmParameter
    guard let duplicateElements = WiFiElements.walk(duplicated),
      case .some(.none) = WiFiElements.wmmParameter(duplicateElements)
    else { return XCTFail("duplicate WMM accepted") }

    guard let plain = WiFiFrames.associationRequestBody(ssid: Array("net".utf8)),
      let qos = WiFiFrames.associationRequestBody(ssid: Array("net".utf8), wmm: true)
    else { return XCTFail("association fixture") }
    XCTAssertFalse(plain.count == qos.count)
    XCTAssertEqual(WiFiElements.composeWMMInformation(), Array(qos.suffix(9)))
  }

  func testSAEAssociationAdvertisesHashToElementCapability() {
    guard let psk = WiFiFrames.associationRequestBody(
      ssid: Array("net".utf8), keyManagement: .psk),
      let sae = WiFiFrames.associationRequestBody(
        ssid: Array("net".utf8), keyManagement: .sae),
      let pskElements = WiFiElements.walk(Array(psk[4...])),
      let saeElements = WiFiElements.walk(Array(sae[4...]))
    else { return XCTFail("association fixture") }
    XCTAssertFalse(pskElements.contains { $0.id == WiFiElements.ID.rsnx })
    let matches = saeElements.filter { $0.id == WiFiElements.ID.rsnx }
    XCTAssertEqual(1, matches.count)
    XCTAssertEqual([0x20], matches.first?.bytes)
  }

  func testEAPOLDemultiplexing() {
    let payload: [UInt8] = [1, 3, 0, 95]
    let body = WiFiFrames.dataBody(eapol: payload)
    XCTAssertEqual(payload, WiFiFrames.eapolPayload(of: body))
    // A foreign ethertype is not EAPOL.
    var foreign = body
    foreign[7] = 0x00
    foreign[6] = 0x08
    XCTAssertNil(WiFiFrames.eapolPayload(of: foreign))
    XCTAssertNil(WiFiFrames.eapolPayload(of: []))
  }

  func testAnnouncementDecoding() {
    // A minimal beacon body: timestamp, interval, capability, then SSID
    // and DS parameter elements.
    var body: [UInt8] = [UInt8](repeating: 0, count: 8)
    body.append(contentsOf: [100, 0])
    body.append(contentsOf: [0x01, 0x00])
    let ssid = Array("tessera-test".utf8)
    body.append(WiFiElements.ID.ssid)
    body.append(UInt8(ssid.count))
    body.append(contentsOf: ssid)
    body.append(contentsOf: [WiFiElements.ID.dsParameters, 1, 6])
    guard let announcement = WiFiFrames.decodeAnnouncement(body)
    else { return XCTFail("decode failed") }
    XCTAssertEqual(100, announcement.beaconInterval)
    XCTAssertEqual(ssid, WiFiElements.ssid(announcement.elements))
    guard case .some(.some(6)) = WiFiElements.dsChannel(announcement.elements)
    else { return XCTFail("channel missing") }
    // A body shorter than the fixed fields is malformed.
    XCTAssertNil(WiFiFrames.decodeAnnouncement([1, 2, 3]))
  }
}
