import XCTest

@testable import WiFiDriver

/// Behavioral tests of the WPA3 personal association path: scan, the
/// dragonfly commit/confirm exchange inside authentication frames, the
/// association carrying the exchange's PMKID, and the four-way handshake
/// under the SAE pairwise master key, against a scripted access point
/// computing its own half of the exchange.
final class MLMESAETests: XCTestCase {
  private let sta: [UInt8] = [0x02, 0x00, 0x00, 0x00, 0x00, 0x01]
  private let ap: [UInt8] = [0x02, 0x00, 0x00, 0x00, 0xaa, 0xbb]
  private let password = "correct horse battery staple"
  private let network = "tessera-sae-test"

  private func entropySource() -> () -> [UInt8]? {
    var counter: UInt8 = 0
    return {
      counter &+= 1
      return [UInt8](repeating: counter, count: 32)
    }
  }

  private func makeMLME() -> WiFiMLME? {
    WiFiMLME(
      station: sta, ssid: Array(network.utf8), saePassword: Array(password.utf8),
      channels: [6], entropy: entropySource())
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
    // The scripted network is WPA3-only: SAE key management, protected
    // management frames required and capable, CCMP everywhere.
    body.append(
      contentsOf: WiFiElements.composeRSN(
        managementProtectionCapable: true, managementProtectionRequired: true,
        keyManagement: .sae))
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

  /// The full connection path. Returns the access point's exchange object
  /// after confirmation so tests can inspect exact key evidence, plus the
  /// actions of the connection step.
  private func connectFully(
    _ mlme: inout WiFiMLME
  ) -> (ap: WiFiSAE, actions: [WiFiMLME.Action])? {
    var actions = mlme.advance(.start(atNs: 0))
    guard actions.count == 2 else { return nil }
    let beacon = managementFrame(
      kind: .beacon, from: ap, to: WiFiFrames.broadcast, bssid: ap, body: beaconBody())
    _ = mlme.advance(.frame(beacon, signal: -40, channel: 6, atNs: 1000))
    actions = mlme.advance(.tick(atNs: WiFiMLME.dwellNs + 1))
    guard actions.count == 1, case .transmit(let authentication) = actions[0],
      let decodedAuth = try? WiFiFrames.decode(authentication),
      let fields = WiFiFrames.decodeAuthentication(decodedAuth.body)
    else { return nil }
    // The station opens the dragonfly exchange: SAE algorithm, sequence
    // one, a commit payload for group 19.
    XCTAssertEqual(3, fields.algorithm)
    XCTAssertEqual(1, fields.sequence)
    XCTAssertEqual(0, fields.status)
    let staCommitPayload = Array(decodedAuth.body[6...])
    XCTAssertEqual(98, staCommitPayload.count)
    XCTAssertEqual([19, 0], Array(staCommitPayload[0..<2]))
    // The access point computes its own half and answers with its commit.
    guard var server = WiFiSAE(password: Array(password.utf8), address1: ap, address2: sta),
      let serverCommit = server.composeCommit(entropy: entropySource())
    else { return nil }
    XCTAssertEqual(.keysDerived, server.acceptPeerCommit(staCommitPayload))
    let commitAnswer = managementFrame(
      kind: .authentication, from: ap, to: sta, bssid: ap,
      body: WiFiFrames.encodeAuthentication(algorithm: 3, sequence: 1, status: 0) + serverCommit)
    actions = mlme.advance(.frame(commitAnswer, signal: -40, channel: 6, atNs: 2000))
    // The station must emit its confirm now.
    guard actions.count == 1, case .transmit(let confirmFrame) = actions[0],
      let decodedConfirm = try? WiFiFrames.decode(confirmFrame),
      let confirmFields = WiFiFrames.decodeAuthentication(decodedConfirm.body)
    else { return nil }
    XCTAssertEqual(3, confirmFields.algorithm)
    XCTAssertEqual(2, confirmFields.sequence)
    let staConfirmPayload = Array(decodedConfirm.body[6...])
    XCTAssertEqual(34, staConfirmPayload.count)
    // The access point verifies the station's confirm, then emits its own.
    XCTAssertTrue(server.acceptPeerConfirm(staConfirmPayload))
    guard let serverConfirm = server.composeConfirm() else { return nil }
    let confirmAnswer = managementFrame(
      kind: .authentication, from: ap, to: sta, bssid: ap,
      body: WiFiFrames.encodeAuthentication(algorithm: 3, sequence: 2, status: 0) + serverConfirm)
    actions = mlme.advance(.frame(confirmAnswer, signal: -40, channel: 6, atNs: 3000))
    // Association must now begin: the request carries the SAE key
    // management selector and the exchange's PMKID.
    guard actions.count == 1, case .transmit(let request) = actions[0],
      let decodedRequest = try? WiFiFrames.decode(request)
    else { return nil }
    XCTAssertEqual(.associationRequest, decodedRequest.kind)
    guard let pmkid = server.pmkid else { return nil }
    let saeSelector: [UInt8] = [0x00, 0x0f, 0xac, 0x08]
    XCTAssertTrue(containsSubsequence(decodedRequest.body, saeSelector))
    XCTAssertTrue(containsSubsequence(decodedRequest.body, pmkid))
    // Association completes as usual.
    var responseBody: [UInt8] = [0x01, 0x00, 0, 0, 7, 0xc0]
    guard let responseRates = WiFiFrames.stationRatesBody() else { fatalError("rate fixture") }
    responseBody.append(contentsOf: responseRates)
    // As in WPA2, an ordinary non-FT association response carries no RSN
    // element; scan evidence is the network policy the handshake must prove.
    let response = managementFrame(
      kind: .associationResponse, from: ap, to: sta, bssid: ap, body: responseBody)
    actions = mlme.advance(.frame(response, signal: -40, channel: 6, atNs: 4000))
    guard case .handshake(0) = mlme.state else { return nil }
    // The four-way handshake runs under the exchange's PMK.
    guard let pmk = server.pmk else { return nil }
    let anonce = [UInt8](repeating: 0x5a, count: 32)
    guard
      let message1 = WiFiKeys.composeKeyFrame(
        pairwise: true, install: false, acknowledge: true, micKCK: nil, secure: false,
        encryptedKeyData: false, keyLength: 16, replayCounter: 10, nonce: anonce, keyData: [])
    else { return nil }
    actions = mlme.advance(.frame(eapolFrame(message1), signal: -40, channel: 6, atNs: 5000))
    guard actions.count == 1, case .transmit(let replyFrame) = actions[0],
      let decodedReply = try? WiFiFrames.decode(replyFrame),
      let payload = WiFiFrames.eapolPayload(of: decodedReply.body),
      let message2 = WiFiKeys.parseKeyFrame(payload)
    else { return nil }
    // Message 2's RSN element must carry the SAE selector: the proof of
    // consistency covers exactly the association's key management.
    XCTAssertTrue(containsSubsequence(message2.keyData, saeSelector))
    guard
      let keys = WiFiKeys.derivePairwise(
        pmk: pmk, authenticator: ap, supplicant: sta, anonce: anonce, snonce: message2.nonce)
    else { return nil }
    XCTAssertTrue(WiFiKeys.verifyMIC(message2, kck: keys.kck))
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
    else { return nil }
    actions = mlme.advance(.frame(eapolFrame(message3), signal: -40, channel: 6, atNs: 6000))
    guard actions.count == 3, case .connected = mlme.state else { return nil }
    return (server, actions)
  }

  private func containsSubsequence(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
    guard needle.count <= haystack.count else { return false }
    for start in 0...(haystack.count - needle.count) {
      if Array(haystack[start..<start + needle.count]) == needle { return true }
    }
    return false
  }

  func testFullSAEConnection() throws {
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    guard let (server, actions) = connectFully(&mlme) else {
      return XCTFail("SAE connection did not complete")
    }
    // Keys installed first, then the final handshake message, then the
    // connection edge, exactly as in the WPA2 path; the pairwise master
    // key of everything is the dragonfly exchange's, never a passphrase
    // expansion.
    guard case .installKeys = actions[0], case .transmit = actions[1],
      case .connected = actions[2]
    else { return XCTFail("bad connection actions: \(actions)") }
    XCTAssertNotNil(server.pmk)
  }

  func testSAENetworkNotCandidateForPSKPolicy() throws {
    // The same beacon evidence under the WPA2 construction must produce
    // no candidate: a WPA2 station cannot join an SAE-only network, and
    // hearing the network by name is a policy mismatch, not absence.
    guard var mlme = WiFiMLME(
      station: sta, ssid: Array(network.utf8), passphrase: Array("0123456789".utf8),
      channels: [6], entropy: entropySource())
    else { return XCTFail("mlme construction failed") }
    _ = mlme.advance(.start(atNs: 0))
    let beacon = managementFrame(
      kind: .beacon, from: ap, to: WiFiFrames.broadcast, bssid: ap, body: beaconBody())
    _ = mlme.advance(.frame(beacon, signal: -40, channel: 6, atNs: 1000))
    let actions = mlme.advance(.tick(atNs: WiFiMLME.dwellNs + 1))
    XCTAssertEqual([.failed(.policyMismatch)], actions)
  }

  func testPSKNetworkNotCandidateForSAEPolicy() throws {
    // Mirror image: a WPA2-PSK network never satisfies the WPA3 station,
    // which must not weaken itself into the legacy policy.
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    _ = mlme.advance(.start(atNs: 0))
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
    body.append(contentsOf: WiFiElements.composeRSN(managementProtectionCapable: true))
    let beacon = managementFrame(
      kind: .beacon, from: ap, to: WiFiFrames.broadcast, bssid: ap, body: body)
    _ = mlme.advance(.frame(beacon, signal: -40, channel: 6, atNs: 1000))
    let actions = mlme.advance(.tick(atNs: WiFiMLME.dwellNs + 1))
    XCTAssertEqual([.failed(.policyMismatch)], actions)
  }

  func testUnprotectedSAENetworkRefused() throws {
    // SAE without management frame protection contradicts the whole
    // purpose of the exchange: the network is heard but never a
    // candidate, and the station never joins it weaker than stated.
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    _ = mlme.advance(.start(atNs: 0))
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
    // SAE key management but no management protection capability.
    body.append(contentsOf: WiFiElements.composeRSN(keyManagement: .sae))
    let beacon = managementFrame(
      kind: .beacon, from: ap, to: WiFiFrames.broadcast, bssid: ap, body: body)
    _ = mlme.advance(.frame(beacon, signal: -40, channel: 6, atNs: 1000))
    let actions = mlme.advance(.tick(atNs: WiFiMLME.dwellNs + 1))
    XCTAssertEqual([.failed(.policyMismatch)], actions)
  }

  func testWrongPasswordNeverAssociates() throws {
    // A scripted access point holding a different password derives an
    // unrelated shared secret; the station's confirm cannot verify there
    // and the peer's cannot verify here, so the attempt dies at its
    // deadline as an authentication rejection. No keys, no association,
    // nothing believed.
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    var actions = mlme.advance(.start(atNs: 0))
    let beacon = managementFrame(
      kind: .beacon, from: ap, to: WiFiFrames.broadcast, bssid: ap, body: beaconBody())
    _ = mlme.advance(.frame(beacon, signal: -40, channel: 6, atNs: 1000))
    actions = mlme.advance(.tick(atNs: WiFiMLME.dwellNs + 1))
    guard actions.count == 1, case .transmit(let authentication) = actions[0],
      let decodedAuth = try? WiFiFrames.decode(authentication)
    else { return XCTFail("no SAE commit transmitted: \(actions)") }
    let staCommitPayload = Array(decodedAuth.body[6...])
    guard var server = WiFiSAE(
      password: Array("a different password".utf8), address1: ap, address2: sta),
      let serverCommit = server.composeCommit(entropy: entropySource())
    else { return XCTFail("server construction failed") }
    XCTAssertEqual(.keysDerived, server.acceptPeerCommit(staCommitPayload))
    let commitAnswer = managementFrame(
      kind: .authentication, from: ap, to: sta, bssid: ap,
      body: WiFiFrames.encodeAuthentication(algorithm: 3, sequence: 1, status: 0) + serverCommit)
    actions = mlme.advance(.frame(commitAnswer, signal: -40, channel: 6, atNs: 2000))
    // The station cannot know yet: it emits its confirm, because the
    // dragonfly exchange only fails at proof time.
    guard actions.count == 1, case .transmit = actions[0] else {
      return XCTFail("no confirm emitted: \(actions)")
    }
    guard let serverConfirm = server.composeConfirm() else {
      return XCTFail("server confirm failed")
    }
    let confirmAnswer = managementFrame(
      kind: .authentication, from: ap, to: sta, bssid: ap,
      body: WiFiFrames.encodeAuthentication(algorithm: 3, sequence: 2, status: 0) + serverConfirm)
    actions = mlme.advance(.frame(confirmAnswer, signal: -40, channel: 6, atNs: 3000))
    // The proof fails: no association request, no failure attribution on
    // noise. The deadline is the failure boundary.
    XCTAssertEqual([], actions)
    guard case .authenticating = mlme.state else {
      return XCTFail("state disturbed by unproven evidence: \(mlme.state)")
    }
    var ticks: [WiFiMLME.Action] = []
    var moment: UInt64 = 3000
    for _ in 0..<4 {
      moment += WiFiMLME.responseTimeoutNs + 1
      ticks = mlme.advance(.tick(atNs: moment))
      if ticks.contains(.failed(.authenticationRejected)) { break }
    }
    XCTAssertTrue(ticks.contains(.failed(.authenticationRejected)))
  }

  func testRefusalStatusFailsAuthentication() throws {
    // A definite refusal status in the commit answer is the network's
    // refusal, exactly as in open system.
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    var actions = mlme.advance(.start(atNs: 0))
    let beacon = managementFrame(
      kind: .beacon, from: ap, to: WiFiFrames.broadcast, bssid: ap, body: beaconBody())
    _ = mlme.advance(.frame(beacon, signal: -40, channel: 6, atNs: 1000))
    actions = mlme.advance(.tick(atNs: WiFiMLME.dwellNs + 1))
    guard actions.count == 1, case .transmit = actions[0] else {
      return XCTFail("no commit transmitted")
    }
    let refusal = managementFrame(
      kind: .authentication, from: ap, to: sta, bssid: ap,
      body: WiFiFrames.encodeAuthentication(algorithm: 3, sequence: 1, status: 17))
    actions = mlme.advance(.frame(refusal, signal: -40, channel: 6, atNs: 2000))
    XCTAssertEqual([.failed(.authenticationRejected)], actions)
  }
}
