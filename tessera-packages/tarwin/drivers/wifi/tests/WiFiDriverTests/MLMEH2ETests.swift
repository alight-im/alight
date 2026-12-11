import XCTest

@testable import WiFiDriver

/// Behavioral tests of the MLME's hash-to-element derivation choice:
/// scan evidence, not negotiation, decides which password element the
/// exchange uses, because the wire never carries the choice and a
/// mismatch fails exactly like a wrong password.
final class MLMEH2ETests: XCTestCase {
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

  /// A beacon body whose supported rates carry the SAE
  /// hash-to-element-only membership selector 123 with the requirement
  /// bit, beside ordinary basic rates.
  private func h2eBeaconBody() -> [UInt8] {
    var body: [UInt8] = [UInt8](repeating: 1, count: 8)
    body.append(contentsOf: [100, 0])
    body.append(contentsOf: [0x01, 0x00])
    let ssid = Array(network.utf8)
    body.append(WiFiElements.ID.ssid)
    body.append(UInt8(ssid.count))
    body.append(contentsOf: ssid)
    // Rates: 1 and 2 Mbit basic, then the membership selector 123 with
    // its requirement bit set (0x80 | 123 = 0xfb).
    let base: [UInt8] = [0x82, 0x84, 0xfb]
    body.append(WiFiElements.ID.supportedRates)
    body.append(UInt8(base.count))
    body.append(contentsOf: base)
    let extended = WiFiElements.stationExtendedRateUnits
    body.append(WiFiElements.ID.extendedSupportedRates)
    body.append(UInt8(extended.count))
    body.append(contentsOf: extended)
    body.append(contentsOf: [WiFiElements.ID.dsParameters, 1, 6])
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

  func testH2ERequiredNetworkConnectsThroughH2E() throws {
    // The scripted network advertises the H2E-only membership selector.
    // The station must derive its password element by hash-to-element —
    // the access point here does the same, so the exchange completes and
    // the four-way handshake runs under the resulting PMK. A station
    // that ignored the selector and hunted-and-pecked would die at
    // confirm time, so completing is exact evidence of the choice.
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    var actions = mlme.advance(.start(atNs: 0))
    let beacon = managementFrame(
      kind: .beacon, from: ap, to: WiFiFrames.broadcast, bssid: ap, body: h2eBeaconBody())
    _ = mlme.advance(.frame(beacon, signal: -40, channel: 6, atNs: 1000))
    actions = mlme.advance(.tick(atNs: WiFiMLME.dwellNs + 1))
    guard actions.count == 1, case .transmit(let authentication) = actions[0],
      let decodedAuth = try? WiFiFrames.decode(authentication),
      let fields = WiFiFrames.decodeAuthentication(decodedAuth.body)
    else { return XCTFail("no SAE commit transmitted: \(actions)") }
    XCTAssertEqual(3, fields.algorithm)
    XCTAssertEqual(1, fields.sequence)
    let staCommitPayload = Array(decodedAuth.body[6...])
    // The access point derives by hash-to-element under the same network
    // name and computes its own half of the exchange.
    guard
      var server = WiFiSAE(
        h2ePassword: Array(password.utf8), ssid: Array(network.utf8)),
      let serverCommit = server.composeCommit(entropy: entropySource())
    else { return XCTFail("server construction failed") }
    XCTAssertEqual(.keysDerived, server.acceptPeerCommit(staCommitPayload))
    let commitAnswer = managementFrame(
      kind: .authentication, from: ap, to: sta, bssid: ap,
      body: WiFiFrames.encodeAuthentication(algorithm: 3, sequence: 1, status: 0) + serverCommit)
    actions = mlme.advance(.frame(commitAnswer, signal: -40, channel: 6, atNs: 2000))
    guard actions.count == 1, case .transmit(let confirmFrame) = actions[0],
      let decodedConfirm = try? WiFiFrames.decode(confirmFrame)
    else { return XCTFail("no confirm emitted: \(actions)") }
    let staConfirmPayload = Array(decodedConfirm.body[6...])
    // The decisive evidence: the H2E server's proof verification of the
    // station's confirm succeeds only when the station's element was the
    // hash-to-element one.
    XCTAssertTrue(server.acceptPeerConfirm(staConfirmPayload))
    guard let serverConfirm = server.composeConfirm() else {
      return XCTFail("server confirm failed")
    }
    let confirmAnswer = managementFrame(
      kind: .authentication, from: ap, to: sta, bssid: ap,
      body: WiFiFrames.encodeAuthentication(algorithm: 3, sequence: 2, status: 0) + serverConfirm)
    actions = mlme.advance(.frame(confirmAnswer, signal: -40, channel: 6, atNs: 3000))
    guard actions.count == 1, case .transmit(let request) = actions[0],
      let decodedRequest = try? WiFiFrames.decode(request)
    else { return XCTFail("no association request: \(actions)") }
    XCTAssertEqual(.associationRequest, decodedRequest.kind)
    // Association completes and the handshake runs under the H2E PMK.
    var responseBody: [UInt8] = [0x01, 0x00, 0, 0, 7, 0xc0]
    guard let responseRates = WiFiFrames.stationRatesBody() else { return XCTFail("rates") }
    responseBody.append(contentsOf: responseRates)
    let response = managementFrame(
      kind: .associationResponse, from: ap, to: sta, bssid: ap, body: responseBody)
    actions = mlme.advance(.frame(response, signal: -40, channel: 6, atNs: 4000))
    guard case .handshake(0) = mlme.state, let pmk = server.pmk else {
      return XCTFail("no handshake stage: \(mlme.state)")
    }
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
        pmk: pmk, authenticator: ap, supplicant: sta, anonce: anonce, snonce: message2.nonce)
    else { return XCTFail("pairwise derivation failed") }
    XCTAssertTrue(WiFiKeys.verifyMIC(message2, kck: keys.kck))
  }

  func testH2EOnlyNetworkDiesAgainstHuntingAndPeckingServer() throws {
    // Mirror negative: when the access point derives by
    // hunting-and-pecking but the station correctly uses H2E on the
    // selector's evidence, the exchange dies at confirm. This is the
    // exact failure shape of real H2E-only networks against legacy
    // stations, and it pins that the selector — not chance — drove the
    // station's choice in the positive test.
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    _ = mlme.advance(.start(atNs: 0))
    let beacon = managementFrame(
      kind: .beacon, from: ap, to: WiFiFrames.broadcast, bssid: ap, body: h2eBeaconBody())
    _ = mlme.advance(.frame(beacon, signal: -40, channel: 6, atNs: 1000))
    var actions = mlme.advance(.tick(atNs: WiFiMLME.dwellNs + 1))
    guard actions.count == 1, case .transmit(let authentication) = actions[0],
      let decodedAuth = try? WiFiFrames.decode(authentication)
    else { return XCTFail("no commit transmitted: \(actions)") }
    let staCommitPayload = Array(decodedAuth.body[6...])
    guard
      var server = WiFiSAE(password: Array(password.utf8), address1: ap, address2: sta),
      let serverCommit = server.composeCommit(entropy: entropySource())
    else { return XCTFail("server construction failed") }
    XCTAssertEqual(.keysDerived, server.acceptPeerCommit(staCommitPayload))
    let commitAnswer = managementFrame(
      kind: .authentication, from: ap, to: sta, bssid: ap,
      body: WiFiFrames.encodeAuthentication(algorithm: 3, sequence: 1, status: 0) + serverCommit)
    actions = mlme.advance(.frame(commitAnswer, signal: -40, channel: 6, atNs: 2000))
    guard actions.count == 1, case .transmit(let confirmFrame) = actions[0],
      let decodedConfirm = try? WiFiFrames.decode(confirmFrame)
    else { return XCTFail("no confirm emitted: \(actions)") }
    XCTAssertFalse(server.acceptPeerConfirm(Array(decodedConfirm.body[6...])))
  }

  func testTransitionModeNetworkUsesH2EWhenRSNXAdvertisesSupport() throws {
    // A legacy-band WPA3 transition network need not carry the H2E-only
    // membership selector. Its extended RSN capabilities bit is the exact
    // wire evidence that hash-to-element is available, so the station
    // uses it rather than remaining on hunting-and-pecking.
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    _ = mlme.advance(.start(atNs: 0))
    var body: [UInt8] = [UInt8](repeating: 1, count: 8)
    body.append(contentsOf: [100, 0])
    body.append(contentsOf: [0x01, 0x00])
    let ssid = Array(network.utf8)
    body.append(WiFiElements.ID.ssid)
    body.append(UInt8(ssid.count))
    body.append(contentsOf: ssid)
    guard let rates = WiFiFrames.stationRatesBody() else { return XCTFail("rates") }
    body.append(contentsOf: rates)
    body.append(contentsOf: [WiFiElements.ID.dsParameters, 1, 6])
    body.append(
      contentsOf: WiFiElements.composeRSN(
        managementProtectionCapable: true, managementProtectionRequired: true,
        keyManagement: .sae))
    body.append(contentsOf: WiFiElements.composeRSNX())
    let beacon = managementFrame(
      kind: .beacon, from: ap, to: WiFiFrames.broadcast, bssid: ap, body: body)
    _ = mlme.advance(.frame(beacon, signal: -40, channel: 6, atNs: 1000))
    var actions = mlme.advance(.tick(atNs: WiFiMLME.dwellNs + 1))
    guard actions.count == 1, case .transmit(let authentication) = actions[0],
      let decodedAuth = try? WiFiFrames.decode(authentication)
    else { return XCTFail("no commit transmitted: \(actions)") }
    let staCommitPayload = Array(decodedAuth.body[6...])
    guard
      var server = WiFiSAE(h2ePassword: Array(password.utf8), ssid: Array(network.utf8)),
      let serverCommit = server.composeCommit(entropy: entropySource())
    else { return XCTFail("server construction failed") }
    XCTAssertEqual(.keysDerived, server.acceptPeerCommit(staCommitPayload))
    let commitAnswer = managementFrame(
      kind: .authentication, from: ap, to: sta, bssid: ap,
      body: WiFiFrames.encodeAuthentication(algorithm: 3, sequence: 1, status: 0) + serverCommit)
    actions = mlme.advance(.frame(commitAnswer, signal: -40, channel: 6, atNs: 2000))
    guard actions.count == 1, case .transmit(let confirmFrame) = actions[0],
      let decodedConfirm = try? WiFiFrames.decode(confirmFrame)
    else { return XCTFail("no confirm emitted: \(actions)") }
    // As with the required-selector test, proof verification is the exact
    // evidence of which invisible password-element derivation was used.
    XCTAssertTrue(server.acceptPeerConfirm(Array(decodedConfirm.body[6...])))
  }

  func testUnmarkedNetworkKeepsHuntingAndPecking() throws {
    // Without the selector or transition-mode RSNX capability, and
    // outside 6 GHz, the interoperable baseline is hunting-and-pecking:
    // an ordinary WPA3 network of legacy deployment must still connect,
    // so the driver chooses exactly the derivation the evidence demands
    // and no more.
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    _ = mlme.advance(.start(atNs: 0))
    var body: [UInt8] = [UInt8](repeating: 1, count: 8)
    body.append(contentsOf: [100, 0])
    body.append(contentsOf: [0x01, 0x00])
    let ssid = Array(network.utf8)
    body.append(WiFiElements.ID.ssid)
    body.append(UInt8(ssid.count))
    body.append(contentsOf: ssid)
    guard let rates = WiFiFrames.stationRatesBody() else { return XCTFail("rates") }
    body.append(contentsOf: rates)
    body.append(contentsOf: [WiFiElements.ID.dsParameters, 1, 6])
    body.append(
      contentsOf: WiFiElements.composeRSN(
        managementProtectionCapable: true, managementProtectionRequired: true,
        keyManagement: .sae))
    let beacon = managementFrame(
      kind: .beacon, from: ap, to: WiFiFrames.broadcast, bssid: ap, body: body)
    _ = mlme.advance(.frame(beacon, signal: -40, channel: 6, atNs: 1000))
    var actions = mlme.advance(.tick(atNs: WiFiMLME.dwellNs + 1))
    guard actions.count == 1, case .transmit(let authentication) = actions[0],
      let decodedAuth = try? WiFiFrames.decode(authentication)
    else { return XCTFail("no commit transmitted: \(actions)") }
    guard
      var server = WiFiSAE(password: Array(password.utf8), address1: ap, address2: sta),
      let serverCommit = server.composeCommit(entropy: entropySource())
    else { return XCTFail("server construction failed") }
    XCTAssertEqual(.keysDerived, server.acceptPeerCommit(Array(decodedAuth.body[6...])))
    let commitAnswer = managementFrame(
      kind: .authentication, from: ap, to: sta, bssid: ap,
      body: WiFiFrames.encodeAuthentication(algorithm: 3, sequence: 1, status: 0) + serverCommit)
    actions = mlme.advance(.frame(commitAnswer, signal: -40, channel: 6, atNs: 2000))
    guard actions.count == 1, case .transmit(let confirmFrame) = actions[0],
      let decodedConfirm = try? WiFiFrames.decode(confirmFrame)
    else { return XCTFail("no confirm emitted: \(actions)") }
    // Hunting-and-pecking on both sides agrees: the confirm verifies.
    XCTAssertTrue(server.acceptPeerConfirm(Array(decodedConfirm.body[6...])))
  }
}
