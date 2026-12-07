import XCTest

@testable import WiFiDriver

/// Behavioral tests of the enhanced-open (OWE) association path: scan,
/// open-system authentication, the Diffie-Hellman exchange inside the
/// association frames themselves and the four-way handshake under the
/// RFC 8110 pairwise master key, against a scripted access point
/// computing its own half of the exchange directly from the RFC's
/// construction — scalar multiplication, the concatenated-key salt
/// ordering and the key generation label are re-derived here rather
/// than borrowed from the driver object, so a transposition cannot
/// agree with both sides by accident.
final class MLMEOWETests: XCTestCase {
  private let sta: [UInt8] = [0x02, 0x00, 0x00, 0x00, 0x00, 0x01]
  private let ap: [UInt8] = [0x02, 0x00, 0x00, 0x00, 0xaa, 0xbb]
  private let network = "tessera-owe-test"
  /// The scripted access point's private scalar.
  private let apScalarBytes = [UInt8](repeating: 0x22, count: 31) + [0x24]

  private func entropySource() -> () -> [UInt8]? {
    var counter: UInt8 = 0
    return {
      counter &+= 1
      return [UInt8](repeating: counter, count: 32)
    }
  }

  private func makeMLME() -> WiFiMLME? {
    WiFiMLME(
      station: sta, ssid: Array(network.utf8), owe: [6], entropy: entropySource())
  }

  private func beaconBody() -> [UInt8] {
    var body: [UInt8] = [UInt8](repeating: 1, count: 8)
    body.append(contentsOf: [100, 0])
    body.append(contentsOf: [0x01, 0x00])
    let ssid = Array(network.utf8)
    body.append(WiFiElements.ID.ssid)
    body.append(UInt8(ssid.count))
    body.append(contentsOf: ssid)
    guard let rates = WiFiFrames.stationRatesBody() else { fatalError("rate fixture") }
    body.append(contentsOf: rates)
    body.append(contentsOf: [WiFiElements.ID.dsParameters, 1, 6])
    // The scripted network is enhanced-open: OWE key management, capable
    // and requiring protected management frames, CCMP everywhere.
    body.append(
      contentsOf: WiFiElements.composeRSN(
        managementProtectionCapable: true, managementProtectionRequired: true,
        keyManagement: .owe))
    return body
  }

  private func managementFrame(
    kind: WiFiFrames.Kind, from: [UInt8], to: [UInt8], bssid: [UInt8], body: [UInt8]
  ) -> [UInt8] {
    guard
      let frame = WiFiFrames.encode(
        kind: kind, receiver: to, transmitter: from, bssid: bssid, sequence: 1, body: body)
    else { fatalError("test frame encode failed") }
    return frame
  }

  private func eapolFrame(_ eapol: [UInt8]) -> [UInt8] {
    guard
      let frame = WiFiFrames.encode(
        kind: .data, receiver: sta, transmitter: ap, bssid: ap, sequence: 2, fromDS: true,
        body: WiFiFrames.dataBody(eapol: eapol))
    else { fatalError("eapol frame encode failed") }
    return frame
  }

  private func padToWrap(_ kde: [UInt8]) -> [UInt8]? {
    var padded = kde
    while padded.count % 8 != 0 || padded.count < 16 { padded.append(0) }
    return padded
  }

  /// The access point's half of the exchange, computed directly from the
  /// RFC text: its public key is scalar times the generator in compact
  /// representation, the shared secret the x coordinate of scalar times
  /// the reconstructed client point, the extract salt the client key,
  /// the access-point key and the little-endian group concatenated in
  /// that order, and the expand info the ASCII label.
  private func accessPointExchange(clientPublic: [UInt8]) -> (publicKey: [UInt8], pmk: [UInt8])? {
    guard let scalar = WiFiP256.Word(bigEndian: apScalarBytes),
      case .affine(let ownX, _) = WiFiP256.multiply(scalar, WiFiP256.generator)
    else { return nil }
    let ownPublic = ownX.bigEndianBytes
    guard let clientX = WiFiP256.Word(bigEndian: clientPublic), clientX < WiFiP256.prime,
      WiFiP256.isQuadraticResidue(WiFiP256.curveRightSide(x: clientX))
    else { return nil }
    var clientY = WiFiP256.squareRoot(WiFiP256.curveRightSide(x: clientX))
    if clientY.isOdd { clientY = WiFiP256.subMod(WiFiP256.prime, clientY, modulus: WiFiP256.prime) }
    guard case .affine(let sharedX, _) = WiFiP256.multiply(
      scalar, .affine(x: clientX, y: clientY))
    else { return nil }
    let groupLE: [UInt8] = [19, 0]
    let prk = WiFiCrypto.hkdfExtractSHA256(
      salt: clientPublic + ownPublic + groupLE, input: sharedX.bigEndianBytes)
    guard
      let pmk = WiFiCrypto.hkdfExpandSHA256(
        prk: prk, info: Array("OWE Key Generation".utf8), bytes: 32)
    else { return nil }
    return (ownPublic, pmk)
  }

  /// Drive scan and open authentication; returns the association request
  /// frame body the station emitted, or fails the test.
  private func reachAssociationRequest(
    _ mlme: inout WiFiMLME
  ) -> [UInt8]? {
    _ = mlme.advance(.start(atNs: 0))
    let beacon = managementFrame(
      kind: .beacon, from: ap, to: WiFiFrames.broadcast, bssid: ap, body: beaconBody())
    _ = mlme.advance(.frame(beacon, signal: -40, channel: 6, atNs: 1000))
    var actions = mlme.advance(.tick(atNs: WiFiMLME.dwellNs + 1))
    // Open system: algorithm zero, sequence one, empty body beyond the
    // fixed fields, nothing like the dragonfly exchange's payload.
    guard actions.count == 1, case .transmit(let authentication) = actions[0],
      let decodedAuth = try? WiFiFrames.decode(authentication),
      let fields = WiFiFrames.decodeAuthentication(decodedAuth.body)
    else { XCTFail("no open authentication transmitted: \(actions)"); return nil }
    XCTAssertEqual(0, fields.algorithm)
    XCTAssertEqual(1, fields.sequence)
    XCTAssertEqual(6, decodedAuth.body.count)
    let answer = managementFrame(
      kind: .authentication, from: ap, to: sta, bssid: ap,
      body: WiFiFrames.encodeAuthentication(algorithm: 0, sequence: 2, status: 0))
    actions = mlme.advance(.frame(answer, signal: -40, channel: 6, atNs: 2000))
    guard actions.count == 1, case .transmit(let request) = actions[0],
      let decodedRequest = try? WiFiFrames.decode(request)
    else { XCTFail("no association request transmitted: \(actions)"); return nil }
    XCTAssertEqual(.associationRequest, decodedRequest.kind)
    return decodedRequest.body
  }

  /// The client public key of one association request body, extracted
  /// from its one Diffie-Hellman Parameter element.
  private func clientKeyShare(of requestBody: [UInt8]) -> [UInt8]? {
    guard let elements = WiFiElements.walk(Array(requestBody[4...])) else { return nil }
    switch WiFiElements.dhParameter(elements) {
    case .some(.some(let parameter)):
      XCTAssertEqual(19, parameter.group)
      return parameter.publicKey
    default:
      return nil
    }
  }

  /// Compose the scripted access point's association response: success
  /// status, a valid association identifier, the rate evidence and one
  /// Diffie-Hellman Parameter element of the access point's key.
  private func associationResponseBody(apPublic: [UInt8]?) -> [UInt8]? {
    var body: [UInt8] = [0x01, 0x00, 0, 0, 7, 0xc0]
    guard let responseRates = WiFiFrames.stationRatesBody() else { return nil }
    body.append(contentsOf: responseRates)
    if let apPublic {
      guard let element = WiFiElements.composeDHParameter(group: 19, publicKey: apPublic)
      else { return nil }
      body.append(contentsOf: element)
    }
    return body
  }

  func testFullOWEConnection() throws {
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    guard let requestBody = reachAssociationRequest(&mlme) else { return }
    // The request carries the OWE key management selector and exactly
    // one key share; no PMKID exists because nothing is cached yet.
    let oweSelector: [UInt8] = [0x00, 0x0f, 0xac, 0x12]
    XCTAssertTrue(containsSubsequence(requestBody, oweSelector))
    guard let clientPublic = clientKeyShare(of: requestBody) else {
      return XCTFail("association request carries no key share")
    }
    XCTAssertEqual(32, clientPublic.count)
    guard let server = accessPointExchange(clientPublic: clientPublic),
      let responseBody = associationResponseBody(apPublic: server.publicKey)
    else { return XCTFail("access point exchange failed") }
    let response = managementFrame(
      kind: .associationResponse, from: ap, to: sta, bssid: ap, body: responseBody)
    var actions = mlme.advance(.frame(response, signal: -40, channel: 6, atNs: 4000))
    guard case .handshake(0) = mlme.state else {
      return XCTFail("association did not reach the handshake: \(mlme.state)")
    }
    // The four-way handshake runs under the exchange's PMK exactly as in
    // the password-carrying forms; group 19's hash is SHA-256, so the
    // KCK and KEK widths are the implemented CCMP hierarchy unchanged.
    let anonce = [UInt8](repeating: 0x5a, count: 32)
    guard
      let message1 = WiFiKeys.composeKeyFrame(
        pairwise: true, install: false, acknowledge: true, micKCK: nil, secure: false,
        encryptedKeyData: false, keyLength: 16, replayCounter: 10, nonce: anonce, keyData: [])
    else { return XCTFail("message 1 composition failed") }
    actions = mlme.advance(.frame(eapolFrame(message1), signal: -40, channel: 6, atNs: 5000))
    guard actions.count == 1, case .transmit(let replyFrame) = actions[0],
      let decodedReply = try? WiFiFrames.decode(replyFrame),
      let payload = WiFiFrames.eapolPayload(of: decodedReply.body),
      let message2 = WiFiKeys.parseKeyFrame(payload)
    else { return XCTFail("no handshake reply: \(actions)") }
    guard
      let keys = WiFiKeys.derivePairwise(
        pmk: server.pmk, authenticator: ap, supplicant: sta, anonce: anonce, snonce: message2.nonce)
    else { return XCTFail("pairwise derivation failed") }
    // The station's message 2 proves it holds the RFC-derived PMK: the
    // access point's independent derivation verifies its MIC.
    XCTAssertTrue(WiFiKeys.verifyMIC(message2, kck: keys.kck))
    XCTAssertTrue(containsSubsequence(message2.keyData, oweSelector))
    let gtk = [UInt8](repeating: 0x33, count: 16)
    guard let gtkKDE = WiFiKeys.composeGTKKDE(key: gtk, identifier: 1),
      let igtkKDE = WiFiKeys.composeIGTKKDE(
        key: [UInt8](repeating: 0x77, count: 16), identifier: 4, packetNumber: 0),
      let padded = padToWrap(gtkKDE + igtkKDE),
      let wrapped = WiFiCrypto.aesKeyWrap(kek: keys.kek, plaintext: padded),
      let message3 = WiFiKeys.composeKeyFrame(
        pairwise: true, install: true, acknowledge: true, micKCK: keys.kck, secure: true,
        encryptedKeyData: true, keyLength: 16, replayCounter: 11,
        nonce: anonce, keyData: wrapped)
    else { return XCTFail("message 3 composition failed") }
    actions = mlme.advance(.frame(eapolFrame(message3), signal: -40, channel: 6, atNs: 6000))
    guard actions.count == 3, case .connected = mlme.state else {
      return XCTFail("no connection: \(mlme.state) \(actions)")
    }
    guard case .installKeys = actions[0], case .transmit = actions[1],
      case .connected = actions[2]
    else { return XCTFail("bad connection actions: \(actions)") }
  }

  func testResponseWithoutKeyShareIsDiscarded() throws {
    // Without PMK caching the RFC requires the client to discard an OWE
    // association response carrying no Diffie-Hellman Parameter element:
    // it is noise, the machine stays associating and the stage deadline
    // is the failure boundary.
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    guard reachAssociationRequest(&mlme) != nil else { return }
    guard let responseBody = associationResponseBody(apPublic: nil) else {
      return XCTFail("response fixture failed")
    }
    let response = managementFrame(
      kind: .associationResponse, from: ap, to: sta, bssid: ap, body: responseBody)
    let actions = mlme.advance(.frame(response, signal: -40, channel: 6, atNs: 4000))
    XCTAssertEqual([], actions)
    guard case .associating = mlme.state else {
      return XCTFail("shareless response disturbed the machine: \(mlme.state)")
    }
  }

  func testInvalidKeyShareFailsAssociation() throws {
    // A present key that is no curve point at all (x = 2 is a
    // non-residue coordinate) is the RFC's invalid Diffie-Hellman key:
    // failure of the association, exactly and immediately.
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    guard reachAssociationRequest(&mlme) != nil else { return }
    let badKey = [UInt8](repeating: 0, count: 31) + [0x02]
    guard let responseBody = associationResponseBody(apPublic: badKey) else {
      return XCTFail("response fixture failed")
    }
    let response = managementFrame(
      kind: .associationResponse, from: ap, to: sta, bssid: ap, body: responseBody)
    let actions = mlme.advance(.frame(response, signal: -40, channel: 6, atNs: 4000))
    XCTAssertEqual([.failed(.associationRejected)], actions)
  }

  func testWrongGroupKeyShareFailsAssociation() throws {
    // The answer must be in the one offered group; anything else cannot
    // be a key the client asked for, so it is invalid evidence rather
    // than a negotiation.
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    guard let requestBody = reachAssociationRequest(&mlme),
      let clientPublic = clientKeyShare(of: requestBody),
      let server = accessPointExchange(clientPublic: clientPublic)
    else { return XCTFail("exchange fixture failed") }
    var body: [UInt8] = [0x01, 0x00, 0, 0, 7, 0xc0]
    guard let responseRates = WiFiFrames.stationRatesBody() else {
      return XCTFail("rate fixture failed")
    }
    body.append(contentsOf: responseRates)
    guard let element = WiFiElements.composeDHParameter(group: 20, publicKey: server.publicKey)
    else { return XCTFail("element fixture failed") }
    body.append(contentsOf: element)
    let response = managementFrame(
      kind: .associationResponse, from: ap, to: sta, bssid: ap, body: body)
    let actions = mlme.advance(.frame(response, signal: -40, channel: 6, atNs: 4000))
    XCTAssertEqual([.failed(.associationRejected)], actions)
  }

  func testUnsupportedGroupStatusFailsAssociation() throws {
    // Status 77 is the RFC's unsupported-group refusal. The driver
    // offers only the mandatory group, so there is nothing to retry
    // with: refusal is failure, exactly as any definite nonzero status.
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    guard reachAssociationRequest(&mlme) != nil else { return }
    var body: [UInt8] = [0x01, 0x00, 77, 0, 7, 0xc0]
    guard let responseRates = WiFiFrames.stationRatesBody() else {
      return XCTFail("rate fixture failed")
    }
    body.append(contentsOf: responseRates)
    let response = managementFrame(
      kind: .associationResponse, from: ap, to: sta, bssid: ap, body: body)
    let actions = mlme.advance(.frame(response, signal: -40, channel: 6, atNs: 4000))
    XCTAssertEqual([.failed(.associationRejected)], actions)
  }

  func testOWENetworkNotCandidateForPasswordPolicies() throws {
    // An enhanced-open network never satisfies either password-carrying
    // configuration, and hearing it by name is a policy mismatch rather
    // than absence.
    guard let pskMLME = WiFiMLME(
      station: sta, ssid: Array(network.utf8), passphrase: Array("0123456789".utf8),
      channels: [6], entropy: entropySource()),
      let saeMLME = WiFiMLME(
        station: sta, ssid: Array(network.utf8), saePassword: Array("password".utf8),
        channels: [6], entropy: entropySource())
    else { return XCTFail("mlme construction failed") }
    for variant in [pskMLME, saeMLME] {
      var machine = variant
      _ = machine.advance(.start(atNs: 0))
      let beacon = managementFrame(
        kind: .beacon, from: ap, to: WiFiFrames.broadcast, bssid: ap, body: beaconBody())
      _ = machine.advance(.frame(beacon, signal: -40, channel: 6, atNs: 1000))
      let actions = machine.advance(.tick(atNs: WiFiMLME.dwellNs + 1))
      XCTAssertEqual([.failed(.policyMismatch)], actions)
    }
  }

  func testPasswordNetworksNotCandidateForOWE() throws {
    // Mirror image: the enhanced-open station never joins a network that
    // offers only PSK or only SAE. OWE is not a downgrade path; it is a
    // distinct policy the operator chose.
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    for keyManagement in [WiFiElements.KeyManagement.psk, .sae] {
      _ = mlme.advance(.start(atNs: 0))
      var body: [UInt8] = [UInt8](repeating: 1, count: 8)
      body.append(contentsOf: [100, 0])
      body.append(contentsOf: [0x01, 0x00])
      let ssid = Array(network.utf8)
      body.append(WiFiElements.ID.ssid)
      body.append(UInt8(ssid.count))
      body.append(contentsOf: ssid)
      guard let rates = WiFiFrames.stationRatesBody() else { return XCTFail("rate fixture") }
      body.append(contentsOf: rates)
      body.append(contentsOf: [WiFiElements.ID.dsParameters, 1, 6])
      body.append(
        contentsOf: WiFiElements.composeRSN(
          managementProtectionCapable: true, keyManagement: keyManagement))
      let beacon = managementFrame(
        kind: .beacon, from: ap, to: WiFiFrames.broadcast, bssid: ap, body: body)
      _ = mlme.advance(.frame(beacon, signal: -40, channel: 6, atNs: 1000))
      let actions = mlme.advance(.tick(atNs: WiFiMLME.dwellNs + 1))
      XCTAssertEqual([.failed(.policyMismatch)], actions)
    }
  }

  func testUnprotectedOWENetworkRefused() throws {
    // OWE without management-frame protection contradicts the
    // confidentiality the exchange just established: the network is
    // heard but never a candidate.
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    _ = mlme.advance(.start(atNs: 0))
    var body: [UInt8] = [UInt8](repeating: 1, count: 8)
    body.append(contentsOf: [100, 0])
    body.append(contentsOf: [0x01, 0x00])
    let ssid = Array(network.utf8)
    body.append(WiFiElements.ID.ssid)
    body.append(UInt8(ssid.count))
    body.append(contentsOf: ssid)
    guard let rates = WiFiFrames.stationRatesBody() else { return XCTFail("rate fixture") }
    body.append(contentsOf: rates)
    body.append(contentsOf: [WiFiElements.ID.dsParameters, 1, 6])
    body.append(contentsOf: WiFiElements.composeRSN(keyManagement: .owe))
    let beacon = managementFrame(
      kind: .beacon, from: ap, to: WiFiFrames.broadcast, bssid: ap, body: body)
    _ = mlme.advance(.frame(beacon, signal: -40, channel: 6, atNs: 1000))
    let actions = mlme.advance(.tick(atNs: WiFiMLME.dwellNs + 1))
    XCTAssertEqual([.failed(.policyMismatch)], actions)
  }

  private func containsSubsequence(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
    guard needle.count <= haystack.count else { return false }
    for start in 0...(haystack.count - needle.count) {
      if Array(haystack[start..<start + needle.count]) == needle { return true }
    }
    return false
  }
}
