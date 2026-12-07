import XCTest

@testable import WiFiDriver

/// Behavioral tests of the station MLME: scan, authentication,
/// association and the full WPA2 four-way handshake against a scripted
/// access point that computes its half independently through the same
/// published constructions.
final class MLMEHandshakeTests: XCTestCase {
  private let sta: [UInt8] = [0x02, 0x00, 0x00, 0x00, 0x00, 0x01]
  private let ap: [UInt8] = [0x02, 0x00, 0x00, 0x00, 0xaa, 0xbb]
  private let passphrase = "tessera-test-passphrase"
  private let network = "tessera-test"

  private var nonceCounter: UInt8 = 0
  private func entropySource() -> () -> [UInt8]? {
    // Deterministic test entropy: 32 bytes advanced per draw, so every
    // handshake gets distinct nonce material while tests stay reproducible.
    var counter: UInt8 = 0
    return {
      counter &+= 1
      return [UInt8](repeating: counter, count: 32)
    }
  }

  private func makeMLME() -> WiFiMLME? {
    WiFiMLME(
      station: sta, ssid: Array(network.utf8), passphrase: Array(passphrase.utf8),
      channels: [6], entropy: entropySource())
  }

  /// Compose a beacon body for the scripted network: exact fixed fields,
  /// SSID, DS channel and the WPA2-PSK/CCMP RSN element.
  private func wmmParameterElement() -> [UInt8] {
    var element: [UInt8] = [
      WiFiElements.ID.vendorSpecific, 24, 0x00, 0x50, 0xf2, 2, 1, 1, 0, 0,
    ]
    element.append(contentsOf: [UInt8](repeating: 0, count: 16))
    return element
  }

  private func beaconBody(managementProtectionRequired: Bool = false, wmm: Bool = false) -> [UInt8] {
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
    body.append(
      contentsOf: WiFiElements.composeRSN(
        managementProtectionCapable: managementProtectionRequired,
        managementProtectionRequired: managementProtectionRequired))
    if wmm { body.append(contentsOf: wmmParameterElement()) }
    return body
  }

  private func managementFrame(
    kind: WiFiFrames.Kind, from: [UInt8], to: [UInt8], bssid: [UInt8], body: [UInt8],
    protected: Bool = false
  ) -> [UInt8] {
    guard
      let frame = WiFiFrames.encode(
        kind: kind, receiver: to, transmitter: from, bssid: bssid, sequence: 1,
        protected: protected, body: body)
    else { fatalError("test frame encode failed") }
    return frame
  }

  /// Drive the machine through scan, authentication and association
  /// against the scripted access point, returning the machine mid
/// handshake and the actions of the association response step.
  private func reachHandshake(
    _ mlme: inout WiFiMLME, managementProtectionRequired: Bool = false, wmm: Bool = false
  ) {
    var actions = mlme.advance(.start(atNs: 0))
    XCTAssertEqual(2, actions.count)
    guard case .scanChannel(6, nil, let dwell, _) = actions[0], dwell == WiFiMLME.dwellNs,
      case .transmit = actions[1]
    else { return XCTFail("scan did not open with tune and probe: \(actions)") }
    // A beacon arrives during the dwell.
    let beacon = managementFrame(
      kind: .beacon, from: ap, to: WiFiFrames.broadcast, bssid: ap,
      body: beaconBody(managementProtectionRequired: managementProtectionRequired, wmm: wmm))
    actions = mlme.advance(.frame(beacon, signal: -40, channel: 6, atNs: 1000))
    XCTAssertEqual([], actions)
    // The scan ends at the dwell boundary; authentication begins.
    actions = mlme.advance(.tick(atNs: WiFiMLME.dwellNs + 1))
    guard actions.count == 1, case .transmit(let authentication) = actions[0]
    else { return XCTFail("no authentication transmitted: \(actions)") }
    guard let decodedAuth = try? WiFiFrames.decode(authentication),
      let fields = WiFiFrames.decodeAuthentication(decodedAuth.body)
    else { return XCTFail("authentication frame malformed") }
    XCTAssertEqual(0, fields.algorithm)
    XCTAssertEqual(1, fields.sequence)
    // The access point answers with a successful open-system sequence 2.
    // The exact bytes reported on another channel are stale or hostile
    // cross-channel evidence first: they cannot advance authentication.
    let answer = managementFrame(
      kind: .authentication, from: ap, to: sta, bssid: ap,
      body: WiFiFrames.encodeAuthentication(algorithm: 0, sequence: 2, status: 0))
    XCTAssertEqual([], mlme.advance(.frame(answer, signal: -40, channel: 1, atNs: 1999)))
    actions = mlme.advance(.frame(answer, signal: -40, channel: 6, atNs: 2000))
    guard actions.count == 1, case .transmit(let request) = actions[0]
    else { return XCTFail("no association request transmitted: \(actions)") }
    guard let decodedRequest = try? WiFiFrames.decode(request)
    else { return XCTFail("association request malformed") }
    XCTAssertEqual(.associationRequest, decodedRequest.kind)
    if wmm {
      XCTAssertEqual(WiFiElements.composeWMMInformation(), Array(decodedRequest.body.suffix(9)))
    }
    // The association response carries status zero and an association ID.
    var responseBody: [UInt8] = [0x01, 0x00, 0, 0, 7, 0xc0]
    guard let responseRates = WiFiFrames.stationRatesBody()
    else { return XCTFail("rate fixture") }
    responseBody.append(contentsOf: responseRates)
    if wmm { responseBody.append(contentsOf: wmmParameterElement()) }
    // Ordinary non-FT association responses carry Supported Rates but no
    // RSN element; the scan record remains the network's security evidence.
    let response = managementFrame(
      kind: .associationResponse, from: ap, to: sta, bssid: ap, body: responseBody)
    actions = mlme.advance(.frame(response, signal: -40, channel: 6, atNs: 3000))
    XCTAssertEqual([], actions)
    guard case .handshake(0) = mlme.state else {
      return XCTFail("not awaiting handshake: \(mlme.state)")
    }
  }

  /// Wrap a supplicant-bound EAPOL payload into a data frame from the
  /// access point.
  private func eapolFrame(_ eapol: [UInt8]) -> [UInt8] {
    guard
      let frame = WiFiFrames.encode(
        kind: .data, receiver: sta, transmitter: ap, bssid: ap, sequence: 2, fromDS: true,
        body: WiFiFrames.dataBody(eapol: eapol))
    else { fatalError("eapol frame encode failed") }
    return frame
  }

  func testContradictoryAssociationRateOrSecurityEvidenceNeverAssociates() throws {
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    _ = mlme.advance(.start(atNs: 0))
    let beacon = managementFrame(
      kind: .beacon, from: ap, to: WiFiFrames.broadcast, bssid: ap, body: beaconBody())
    _ = mlme.advance(.frame(beacon, signal: -40, channel: 6, atNs: 1000))
    _ = mlme.advance(.tick(atNs: WiFiMLME.dwellNs + 1))
    let authentication = managementFrame(
      kind: .authentication, from: ap, to: sta, bssid: ap,
      body: WiFiFrames.encodeAuthentication(algorithm: 0, sequence: 2, status: 0))
    _ = mlme.advance(.frame(authentication, signal: -40, channel: 6, atNs: 2000))
    guard case .associating = mlme.state else { return XCTFail("not associating") }

    func responseBody(includeRates: Bool, managementProtection: Bool?) -> [UInt8] {
      var body: [UInt8] = [0x01, 0x00, 0, 0, 7, 0xc0]
      if includeRates, let rates = WiFiFrames.stationRatesBody() { body.append(contentsOf: rates) }
      if let managementProtection {
        body.append(contentsOf: WiFiElements.composeRSN(
          managementProtectionCapable: managementProtection,
          managementProtectionRequired: managementProtection))
      }
      return body
    }
    func answer(includeRates: Bool, managementProtection: Bool?, atNs: UInt64) -> [WiFiMLME.Action] {
      let frame = managementFrame(
        kind: .associationResponse, from: ap, to: sta, bssid: ap,
        body: responseBody(includeRates: includeRates, managementProtection: managementProtection))
      return mlme.advance(.frame(frame, signal: -40, channel: 6, atNs: atNs))
    }

    // The response's own Supported Rates evidence is mandatory. An RSN
    // element is normally absent outside fast transition; when present it
    // may not contradict the semantic policy scan evidence admitted.
    XCTAssertEqual([], answer(includeRates: false, managementProtection: nil, atNs: 3000))
    guard case .associating = mlme.state else { return XCTFail("rateless answer associated") }
    XCTAssertEqual([], answer(includeRates: true, managementProtection: true, atNs: 3001))
    guard case .associating = mlme.state else { return XCTFail("contradictory answer associated") }
    XCTAssertEqual([], answer(includeRates: true, managementProtection: nil, atNs: 3002))
    guard case .handshake(0) = mlme.state else {
      return XCTFail("valid answer did not open the handshake")
    }
  }

  func testWMMAssociationUsesQoSDataForHandshakeEvidence() throws {
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    reachHandshake(&mlme, wmm: true)
    XCTAssertTrue(mlme.associationUsesQoS)
    let anonce = [UInt8](repeating: 0x5a, count: 32)
    guard
      let message1 = WiFiKeys.composeKeyFrame(
        pairwise: true, install: false, acknowledge: true, micKCK: nil, secure: false,
        encryptedKeyData: false, keyLength: 16, replayCounter: 10, nonce: anonce, keyData: [])
    else { return XCTFail("message 1 composition failed") }
    let actions = mlme.advance(.frame(eapolFrame(message1), signal: -40, channel: 6, atNs: 4000))
    guard actions.count == 1, case .transmit(let reply) = actions[0],
      let decoded = try? WiFiFrames.decode(reply)
    else { return XCTFail("no QoS message 2 transmitted: \(actions)") }
    XCTAssertEqual(.qosData, decoded.kind)
    XCTAssertEqual(0, decoded.qosControl)
    XCTAssertNotNil(WiFiFrames.eapolPayload(of: decoded.body))
  }

  func testContradictoryAssociationWMMEvidenceNeverAssociates() throws {
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    _ = mlme.advance(.start(atNs: 0))
    let beacon = managementFrame(
      kind: .beacon, from: ap, to: WiFiFrames.broadcast, bssid: ap, body: beaconBody(wmm: true))
    _ = mlme.advance(.frame(beacon, signal: -40, channel: 6, atNs: 1000))
    _ = mlme.advance(.tick(atNs: WiFiMLME.dwellNs + 1))
    let authentication = managementFrame(
      kind: .authentication, from: ap, to: sta, bssid: ap,
      body: WiFiFrames.encodeAuthentication(algorithm: 0, sequence: 2, status: 0))
    _ = mlme.advance(.frame(authentication, signal: -40, channel: 6, atNs: 2000))
    var responseBody: [UInt8] = [0x01, 0x00, 0, 0, 7, 0xc0]
    guard let rates = WiFiFrames.stationRatesBody() else { return XCTFail("rate fixture") }
    responseBody.append(contentsOf: rates)
    // The scan said WMM but the answer omits it. The frame-form contract
    // is contradictory, so the machine stays associating rather than
    // guessing whether EAPOL and data are QoS or non-QoS.
    let response = managementFrame(
      kind: .associationResponse, from: ap, to: sta, bssid: ap, body: responseBody)
    XCTAssertEqual([], mlme.advance(.frame(response, signal: -40, channel: 6, atNs: 3000)))
    guard case .associating = mlme.state else {
      return XCTFail("contradictory WMM evidence associated")
    }
    XCTAssertFalse(mlme.associationUsesQoS)
  }

  func testFullHandshakeReachesConnected() throws {
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    reachHandshake(&mlme)
    // The authenticator emits message 1: pairwise, acknowledge, no MIC,
    // ANonce of its own choosing, replay counter 10.
    let anonce = [UInt8](repeating: 0x5a, count: 32)
    guard
      let message1 = WiFiKeys.composeKeyFrame(
        pairwise: true, install: false, acknowledge: true, micKCK: nil, secure: false,
        encryptedKeyData: false, keyLength: 16, replayCounter: 10, nonce: anonce, keyData: [])
    else { return XCTFail("message 1 composition failed") }
    var actions = mlme.advance(.frame(eapolFrame(message1), signal: -40, channel: 6, atNs: 4000))
    guard actions.count == 1, case .transmit(let replyFrame) = actions[0]
    else { return XCTFail("no message 2 transmitted: \(actions)") }
    guard let decodedReply = try? WiFiFrames.decode(replyFrame),
      let payload = WiFiFrames.eapolPayload(of: decodedReply.body),
      let message2 = WiFiKeys.parseKeyFrame(payload)
    else { return XCTFail("message 2 malformed") }
    // Message 2 echoes the replay counter, carries the SNonce, is pairwise
    // with MIC and carries the station's RSN element as plaintext key data.
    XCTAssertEqual(10, message2.replayCounter)
    XCTAssertTrue(message2.pairwise)
    XCTAssertTrue(message2.micPresent)
    XCTAssertFalse(message2.acknowledge)
    XCTAssertFalse(message2.install)
    // Independently recompute the handshake keys and verify the MIC.
    let pmk = WiFiCrypto.pairwiseMasterKey(
      passphrase: Array(passphrase.utf8), ssid: Array(network.utf8))!
    guard
      let keys = WiFiKeys.derivePairwise(
        pmk: pmk, authenticator: ap, supplicant: sta, anonce: anonce, snonce: message2.nonce)
    else { return XCTFail("test-side derivation failed") }
    XCTAssertTrue(WiFiKeys.verifyMIC(message2, kck: keys.kck))
    // Message 3 carries the GTK wrapped under the KEK inside its key data.
    let gtk = [UInt8](repeating: 0x33, count: 16)
    guard let kde = WiFiKeys.composeGTKKDE(key: gtk, identifier: 1),
      // Key wrap input must be a multiple of 8 at least 16 bytes: pad the
      // KDE to that shape exactly as authenticators do.
      let paddedKDE = padToWrap(kde),
      let wrapped = WiFiCrypto.aesKeyWrap(kek: keys.kek, plaintext: paddedKDE)
    else { return XCTFail("group key wrap failed") }
    var message3 = WiFiKeys.composeKeyFrame(
      pairwise: true, install: true, acknowledge: true, micKCK: nil, secure: true,
      encryptedKeyData: true, keyLength: 16, replayCounter: 11,
      nonce: anonce, keyData: wrapped)
    // The authenticator MICs message 3 with the KCK.
    if let withoutMIC = message3 {
      guard
        let micdMessage3 = WiFiKeys.composeKeyFrame(
          pairwise: true, install: true, acknowledge: true, micKCK: keys.kck, secure: true,
          encryptedKeyData: true, keyLength: 16, replayCounter: 11,
          nonce: anonce, keyData: wrapped)
      else { return XCTFail("message 3 composition failed") }
      message3 = micdMessage3
      _ = withoutMIC
    }
    guard let finalMessage3 = message3 else { return XCTFail("message 3 missing") }
    actions = mlme.advance(.frame(eapolFrame(finalMessage3), signal: -40, channel: 6, atNs: 5000))
    // Expect key installation, message 4 transmission and connection, in
    // that order, with the exact keys the test derived independently.
    XCTAssertEqual(3, actions.count)
    guard case .installKeys(let pairwise, let group, let identifier, let integrity) = actions[0]
    else { return XCTFail("keys not installed first: \(actions)") }
    XCTAssertEqual(keys.temporal, pairwise)
    XCTAssertEqual(gtk, group)
    XCTAssertEqual(1, identifier)
    XCTAssertNil(integrity)
    guard case .transmit = actions[1], case .connected(let associationID) = actions[2]
    else { return XCTFail("missing message 4 or connection: \(actions)") }
    XCTAssertEqual(7, associationID)
    guard case .connected = mlme.state else { return XCTFail("not connected") }

    // Link quality begins as the scan evidence the association consumed,
    // rather than pretending a new connection knows nothing about the link.
    var quality = try XCTUnwrap(mlme.linkQuality)
    XCTAssertEqual(-40, quality.latestSignalDbm)
    XCTAssertEqual(1000, quality.latestAtNs)
    XCTAssertEqual(-40, quality.latestBeaconSignalDbm)
    XCTAssertEqual(1, quality.sampleCount)
    // A louder beacon of another BSS is not evidence about this link.
    let foreign: [UInt8] = [0x02, 0x00, 0x00, 0x00, 0xcc, 0xdd]
    let foreignBeacon = managementFrame(
      kind: .beacon, from: foreign, to: WiFiFrames.broadcast, bssid: foreign,
      body: beaconBody())
    _ = mlme.advance(.frame(foreignBeacon, signal: -20, channel: 6, atNs: 5500))
    quality = try XCTUnwrap(mlme.linkQuality)
    XCTAssertEqual(-40, quality.latestSignalDbm)
    XCTAssertEqual(1000, quality.latestAtNs)
    XCTAssertEqual(1, quality.sampleCount)
    // A beacon of the associated BSS refreshes both the latest sample and
    // the beacon baseline at the composition clock's exact time.
    let connectedBeacon = managementFrame(
      kind: .beacon, from: ap, to: WiFiFrames.broadcast, bssid: ap,
      body: beaconBody())
    XCTAssertEqual([], mlme.advance(.frame(connectedBeacon, signal: -52, channel: 6, atNs: 6000)))
    quality = try XCTUnwrap(mlme.linkQuality)
    XCTAssertEqual(-52, quality.latestSignalDbm)
    XCTAssertEqual(6000, quality.latestAtNs)
    XCTAssertEqual(-52, quality.latestBeaconSignalDbm)
    XCTAssertEqual(6000, quality.latestBeaconAtNs)
    XCTAssertEqual(2, quality.sampleCount)
  }

  /// Pad a GTK KDE to the key wrap's input shape with zero padding; the
  /// unwrap path walks element structure, so padding after the element is
  /// tolerated only as zero-length trailing element headers are not.
  private func padToWrap(_ kde: [UInt8]) -> [UInt8]? {
    var padded = kde
    while padded.count % 8 != 0 || padded.count < 16 { padded.append(0) }
    return padded
  }

  func testTamperedMessage3FailsTheHandshake() throws {
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    reachHandshake(&mlme)
    let anonce = [UInt8](repeating: 0x5a, count: 32)
    guard
      let message1 = WiFiKeys.composeKeyFrame(
        pairwise: true, install: false, acknowledge: true, micKCK: nil, secure: false,
        encryptedKeyData: false, keyLength: 16, replayCounter: 10, nonce: anonce, keyData: [])
    else { return XCTFail("message 1 failed") }
    _ = mlme.advance(.frame(eapolFrame(message1), signal: -40, channel: 6, atNs: 4000))
    // Any message 3 shape with a wrong MIC must fail the handshake rather
    // than install keys or connect.
    guard
      var message3 = WiFiKeys.composeKeyFrame(
        pairwise: true, install: true, acknowledge: true, micKCK: nil, secure: true,
        encryptedKeyData: true, keyLength: 16, replayCounter: 11, nonce: anonce,
        keyData: [UInt8](repeating: 0, count: 24))
    else { return XCTFail("message 3 failed") }
    // Flip a bit inside the encrypted key data. The message is discarded
    // as noise; the handshake then fails at its own deadline rather than
    // believing anything or failing on noise alone.
    message3[message3.count - 1] ^= 1
    let actions = mlme.advance(.frame(eapolFrame(message3), signal: -40, channel: 6, atNs: 5000))
    XCTAssertEqual([], actions)
    guard case .handshake = mlme.state else {
      return XCTFail("noise disturbed the handshake state")
    }
    let expiry = mlme.advance(.tick(atNs: 5000 + WiFiMLME.handshakeTimeoutNs + 1))
    XCTAssertTrue(expiry.contains(.failed(.handshakeFailed)))
    XCTAssertTrue(expiry.contains(.clearKeys))
    guard case .failed(.handshakeFailed) = mlme.state else {
      return XCTFail("handshake did not fail at its deadline")
    }
  }

  func testReplayCounterRegressionRefused() throws {
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    reachHandshake(&mlme)
    let anonce = [UInt8](repeating: 0x5a, count: 32)
    guard
      let message1 = WiFiKeys.composeKeyFrame(
        pairwise: true, install: false, acknowledge: true, micKCK: nil, secure: false,
        encryptedKeyData: false, keyLength: 16, replayCounter: 10, nonce: anonce,
        keyData: [])
    else { return XCTFail("composition failed") }
    // The first message 1 is accepted and answered.
    let first = mlme.advance(.frame(eapolFrame(message1), signal: -40, channel: 6, atNs: 4000))
    XCTAssertEqual(1, first.count)
    // A bitwise replay of the same frame at the same counter must produce
    // nothing: not a second message 2 and not a failure.
    let replayed = mlme.advance(.frame(eapolFrame(message1), signal: -40, channel: 6, atNs: 4001))
    XCTAssertEqual([], replayed)
    guard case .handshake(1) = mlme.state else { return XCTFail("state disturbed") }
  }

  func testActiveProbeUsesAFreshRandomizedScanAddress() throws {
    var draws: [[UInt8]?] = [
      [0x10, 0x20, 0x30, 0x40, 0x50, 0x60] + [UInt8](repeating: 0, count: 26),
      [0x71, 0x62, 0x53, 0x44, 0x35, 0x26] + [UInt8](repeating: 0, count: 26),
    ]
    guard
      var mlme = WiFiMLME(
        station: sta, ssid: Array(network.utf8), passphrase: Array(passphrase.utf8),
        channels: [6],
        entropy: {
          guard !draws.isEmpty else { return nil }
          return draws.removeFirst()
        })
    else { return XCTFail("mlme construction failed") }

    struct MissingScanEvidence: Error {}
    func scanEvidence(atNs: UInt64) throws -> (address: [UInt8], probeTransmitter: [UInt8]) {
      let actions = mlme.advance(.start(atNs: atNs))
      guard actions.count == 2,
        case .scanChannel(_, _, _, .some(let address)) = actions[0],
        case .transmit(let probeBytes) = actions[1],
        let probe = try? WiFiFrames.decode(probeBytes)
      else { throw MissingScanEvidence() }
      return (address, probe.transmitter)
    }

    let first = try scanEvidence(atNs: 0)
    XCTAssertEqual(first.address, first.probeTransmitter)
    XCTAssertNotEqual(first.address, sta)
    XCTAssertEqual(0x02, first.address[0] & 0x03)
    let second = try scanEvidence(atNs: 10_000)
    XCTAssertEqual(second.address, second.probeTransmitter)
    XCTAssertNotEqual(second.address, first.address)
    XCTAssertNotEqual(second.address, sta)
    XCTAssertEqual(0x02, second.address[0] & 0x03)
  }

  func testMissingScanEntropyMakesScanningPassiveRatherThanIdentifying() throws {
    guard
      var mlme = WiFiMLME(
        station: sta, ssid: Array(network.utf8), passphrase: Array(passphrase.utf8),
        channels: [6], entropy: { nil })
    else { return XCTFail("mlme construction failed") }
    let actions = mlme.advance(.start(atNs: 0))
    guard actions.count == 1, case .scanChannel(_, _, _, .none) = actions[0]
    else { return XCTFail("scan was not passive-only: \(actions)") }
  }

  func testScanEmptyAndTimeouts() throws {
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    _ = mlme.advance(.start(atNs: 0))
    // No beacon ever arrives; the single configured channel's scan ends
    // with the scan-empty failure.
    let actions = mlme.advance(.tick(atNs: WiFiMLME.dwellNs + 1))
    XCTAssertEqual([.failed(.scanEmpty)], actions)
  }

  func testScanRetiresStaleEvidence() throws {
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    _ = mlme.advance(.start(atNs: 0))
    // A foreign-network beacon must not produce a candidate for our SSID.
    var foreignBody = beaconBody()
    // Rebuild with a different SSID.
    foreignBody = []
    foreignBody.append(contentsOf: [UInt8](repeating: 1, count: 8))
    foreignBody.append(contentsOf: [100, 0])
    foreignBody.append(contentsOf: [0x01, 0x00])
    let otherName = Array("other-network".utf8)
    foreignBody.append(WiFiElements.ID.ssid)
    foreignBody.append(UInt8(otherName.count))
    foreignBody.append(contentsOf: otherName)
    guard let rates = WiFiFrames.stationRatesBody() else { return XCTFail("rate fixture") }
    foreignBody.append(contentsOf: rates)
    foreignBody.append(contentsOf: WiFiElements.composeRSN())
    let beacon = managementFrame(
      kind: .beacon, from: ap, to: WiFiFrames.broadcast, bssid: ap, body: foreignBody)
    _ = mlme.advance(.frame(beacon, signal: -40, channel: 6, atNs: 1000))
    let actions = mlme.advance(.tick(atNs: WiFiMLME.dwellNs + 1))
    XCTAssertEqual([.failed(.scanEmpty)], actions)
  }

  func testOpenNetworkNeverACandidate() throws {
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    _ = mlme.advance(.start(atNs: 0))
    // The right network name without any RSN element is an open network:
    // never a candidate for a WPA2 configuration.
    var body: [UInt8] = [UInt8](repeating: 1, count: 8)
    body.append(contentsOf: [100, 0])
    body.append(contentsOf: [0x01, 0x00])
    let ssid = Array(network.utf8)
    body.append(WiFiElements.ID.ssid)
    body.append(UInt8(ssid.count))
    body.append(contentsOf: ssid)
    guard let rates = WiFiFrames.stationRatesBody() else { return XCTFail("rate fixture") }
    body.append(contentsOf: rates)
    let beacon = managementFrame(
      kind: .beacon, from: ap, to: WiFiFrames.broadcast, bssid: ap, body: body)
    _ = mlme.advance(.frame(beacon, signal: -20, channel: 6, atNs: 1000))
    let actions = mlme.advance(.tick(atNs: WiFiMLME.dwellNs + 1))
    // The network was heard by name but contradicts the configured WPA2
    // policy: the failure evidence is the mismatch, not absence.
    XCTAssertEqual([.failed(.policyMismatch)], actions)
  }

  func testDeauthenticationEndsConnection() throws {
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    reachHandshake(&mlme)
    // Drive through a complete handshake quickly by reusing the full test
    // is redundant here; instead check the connected-state teardown rule
    // through the authentication phase: a deauthentication from the peer
    // during the attempt ends it with the exact reason.
    guard case .handshake = mlme.state else { return XCTFail("not in handshake") }
    let deauth = managementFrame(
      kind: .deauthentication, from: ap, to: sta, bssid: ap, body: WiFiFrames.encodeReason(3))
    let actions = mlme.advance(.frame(deauth, signal: -40, channel: 6, atNs: 9000))
    XCTAssertTrue(actions.contains(.failed(.tornDown(3))))
    XCTAssertTrue(actions.contains(.clearKeys))
  }

  func testForeignFramesIgnored() throws {
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    reachHandshake(&mlme)
    // An authentication frame from a different BSSID is noise.
    let stranger: [UInt8] = [0xaa, 0xbb, 0xcc, 0, 0, 9]
    let noise = managementFrame(
      kind: .authentication, from: stranger, to: sta, bssid: stranger,
      body: WiFiFrames.encodeAuthentication(algorithm: 0, sequence: 2, status: 0))
    let actions = mlme.advance(.frame(noise, signal: -40, channel: 6, atNs: 9000))
    XCTAssertEqual([], actions)
    guard case .handshake = mlme.state else { return XCTFail("state disturbed") }
  }

  /// Drive the machine through a complete handshake, returning the
  /// derived keys and the GTK the scripted access point installed.
  private func connectFully(
    _ mlme: inout WiFiMLME, managementProtectionRequired: Bool = false,
    includeIntegrityKey: Bool = true, wmm: Bool = false
  ) -> (
    keys: WiFiKeys.PairwiseKeys, gtk: [UInt8], anonce: [UInt8],
    integrity: WiFiKeys.IntegrityKey?, actions: [WiFiMLME.Action]
  )? {
    reachHandshake(&mlme, managementProtectionRequired: managementProtectionRequired, wmm: wmm)
    let anonce = [UInt8](repeating: 0x5a, count: 32)
    guard
      let message1 = WiFiKeys.composeKeyFrame(
        pairwise: true, install: false, acknowledge: true, micKCK: nil, secure: false,
        encryptedKeyData: false, keyLength: 16, replayCounter: 10, nonce: anonce, keyData: [])
    else { return nil }
    let actions = mlme.advance(.frame(eapolFrame(message1), signal: -40, channel: 6, atNs: 4000))
    guard actions.count == 1, case .transmit(let replyFrame) = actions[0],
      let decodedReply = try? WiFiFrames.decode(replyFrame),
      let payload = WiFiFrames.eapolPayload(of: decodedReply.body),
      let message2 = WiFiKeys.parseKeyFrame(payload)
    else { return nil }
    let pmk = WiFiCrypto.pairwiseMasterKey(
      passphrase: Array(passphrase.utf8), ssid: Array(network.utf8))!
    guard
      let keys = WiFiKeys.derivePairwise(
        pmk: pmk, authenticator: ap, supplicant: sta, anonce: anonce, snonce: message2.nonce)
    else { return nil }
    let gtk = [UInt8](repeating: 0x33, count: 16)
    let integrity = managementProtectionRequired
      ? WiFiKeys.IntegrityKey(
        key: [UInt8](repeating: 0x77, count: 16), identifier: 4, initialPacketNumber: 0)
      : nil
    guard let gtkKDE = WiFiKeys.composeGTKKDE(key: gtk, identifier: 1)
    else { return nil }
    var keyDataPlaintext = gtkKDE
    if managementProtectionRequired && includeIntegrityKey, let integrity,
      let igtkKDE = WiFiKeys.composeIGTKKDE(
        key: integrity.key, identifier: integrity.identifier,
        packetNumber: integrity.initialPacketNumber)
    {
      keyDataPlaintext += igtkKDE
    }
    guard let paddedKDE = padToWrap(keyDataPlaintext),
      let wrapped = WiFiCrypto.aesKeyWrap(kek: keys.kek, plaintext: paddedKDE),
      let message3 = WiFiKeys.composeKeyFrame(
        pairwise: true, install: true, acknowledge: true, micKCK: keys.kck, secure: true,
        encryptedKeyData: true, keyLength: 16, replayCounter: 11,
        nonce: anonce, keyData: wrapped)
    else { return nil }
    let final = mlme.advance(.frame(eapolFrame(message3), signal: -40, channel: 6, atNs: 5000))
    guard final.count == 3, case .connected = mlme.state else { return nil }
    return (keys, gtk, anonce, integrity, final)
  }

  func testGroupKeyRotationWhileConnected() throws {
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    guard let session = connectFully(&mlme) else { return XCTFail("connection failed") }
    // The authenticator rotates the GTK: message 1 of the group key
    // handshake is group-typed, acknowledged, MIC-proven and carries the
    // new GTK wrapped under the same KEK.
    let newGTK = [UInt8](repeating: 0x77, count: 16)
    guard let kde = WiFiKeys.composeGTKKDE(key: newGTK, identifier: 1),
      let paddedKDE = padToWrap(kde),
      let wrapped = WiFiCrypto.aesKeyWrap(kek: session.keys.kek, plaintext: paddedKDE),
      let groupMessage1 = WiFiKeys.composeKeyFrame(
        pairwise: false, install: false, acknowledge: true, micKCK: session.keys.kck,
        secure: true, encryptedKeyData: true, keyLength: 16, replayCounter: 12,
        nonce: session.anonce, keyData: wrapped)
    else { return XCTFail("group message composition failed") }
    let actions = mlme.advance(
      .frame(eapolFrame(groupMessage1), signal: -40, channel: 6, atNs: 60_000))
    XCTAssertEqual(2, actions.count)
    guard case .installGroupKey(let key, let identifier, let integrity) = actions[0]
    else { return XCTFail("group key not installed first: \(actions)") }
    XCTAssertEqual(newGTK, key)
    XCTAssertEqual(1, identifier)
    XCTAssertNil(integrity)
    guard case .transmit(let replyFrame) = actions[1],
      let decodedReply = try? WiFiFrames.decode(replyFrame),
      let payload = WiFiFrames.eapolPayload(of: decodedReply.body),
      let acknowledgement = WiFiKeys.parseKeyFrame(payload)
    else { return XCTFail("group acknowledgement malformed") }
    XCTAssertEqual(12, acknowledgement.replayCounter)
    XCTAssertFalse(acknowledgement.pairwise)
    XCTAssertTrue(WiFiKeys.verifyMIC(acknowledgement, kck: session.keys.kck))
    guard case .connected = mlme.state else { return XCTFail("connection lost") }
  }

  func testTamperedGroupRotationIgnored() throws {
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    guard let session = connectFully(&mlme) else { return XCTFail("connection failed") }
    guard let kde = WiFiKeys.composeGTKKDE(key: [UInt8](repeating: 0x77, count: 16), identifier: 1),
      let paddedKDE = padToWrap(kde),
      let wrapped = WiFiCrypto.aesKeyWrap(kek: session.keys.kek, plaintext: paddedKDE),
      var groupMessage1 = WiFiKeys.composeKeyFrame(
        pairwise: false, install: false, acknowledge: true, micKCK: session.keys.kck,
        secure: true, encryptedKeyData: true, keyLength: 16, replayCounter: 12,
        nonce: session.anonce, keyData: wrapped)
    else { return XCTFail("composition failed") }
    groupMessage1[groupMessage1.count - 1] ^= 1
    let actions = mlme.advance(
      .frame(eapolFrame(groupMessage1), signal: -40, channel: 6, atNs: 60_000))
    XCTAssertEqual([], actions)
    guard case .connected = mlme.state else {
      return XCTFail("unauthenticated noise disturbed the connection")
    }
    // A replayed valid rotation at the same counter is likewise ignored.
    guard let kde2 = WiFiKeys.composeGTKKDE(key: [UInt8](repeating: 0x77, count: 16), identifier: 1),
      let padded2 = padToWrap(kde2),
      let wrapped2 = WiFiCrypto.aesKeyWrap(kek: session.keys.kek, plaintext: padded2),
      let validRotation = WiFiKeys.composeKeyFrame(
        pairwise: false, install: false, acknowledge: true, micKCK: session.keys.kck,
        secure: true, encryptedKeyData: true, keyLength: 16, replayCounter: 12,
        nonce: session.anonce, keyData: wrapped2)
    else { return XCTFail("composition failed") }
    let first = mlme.advance(.frame(eapolFrame(validRotation), signal: -40, channel: 6, atNs: 60_001))
    XCTAssertEqual(2, first.count)
    let replay = mlme.advance(.frame(eapolFrame(validRotation), signal: -40, channel: 6, atNs: 60_002))
    XCTAssertEqual([], replay)
  }
  func testPMFHandshakeInstallsIntegrityKeyAndHonorsBroadcastDeauthentication() throws {
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    guard let session = connectFully(&mlme, managementProtectionRequired: true)
    else { return XCTFail("pmf connection failed") }
    guard let integrity = session.integrity else { return XCTFail("integrity key missing") }
    guard case .installKeys(_, _, _, let installedIntegrity) = session.actions[0]
    else { return XCTFail("keys not installed first") }
    XCTAssertEqual(integrity, installedIntegrity)
    // A broadcast deauthentication cannot use the pairwise CCMP key. Its
    // MMIE must validate under the IGTK and strictly advance the initial
    // packet number before the reason byte is believed.
    guard
      let plain = WiFiFrames.encode(
        kind: .deauthentication, receiver: WiFiFrames.broadcast, transmitter: ap,
        bssid: ap, sequence: 3, body: WiFiFrames.encodeReason(8)),
      let protected = WiFiManagementProtection.appendMMIE(
        frame: plain, integrityKey: integrity, packetNumber: 1)
    else { return XCTFail("protected deauthentication fixture failed") }
    // A stale packet number is noise and leaves the connection intact.
    guard
      let stale = WiFiManagementProtection.appendMMIE(
        frame: plain, integrityKey: integrity, packetNumber: 0)
    else { return XCTFail("stale fixture failed") }
    XCTAssertEqual([], mlme.advance(.frame(stale, signal: -40, channel: 6, atNs: 70_000)))
    guard case .connected = mlme.state else { return XCTFail("stale frame disturbed connection") }
    // So is a bit-flipped MIC.
    var tampered = protected
    tampered[tampered.count - 1] ^= 1
    XCTAssertEqual([], mlme.advance(.frame(tampered, signal: -40, channel: 6, atNs: 70_001)))
    guard case .connected = mlme.state else { return XCTFail("tampered frame disturbed connection") }
    // The valid frame ends the connection with its exact reason and key
    // clearing action.
    let actions = mlme.advance(.frame(protected, signal: -40, channel: 6, atNs: 70_002))
    XCTAssertEqual([.clearKeys, .failed(.tornDown(8))], actions)
    guard case .failed(.tornDown(8)) = mlme.state else {
      return XCTFail("valid protected teardown not honored")
    }
    XCTAssertNil(mlme.linkQuality)
  }

  func testPMFConnectionRejectsPlaintextUnicastTeardownAndHonorsProtectedEvidence() throws {
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    guard connectFully(&mlme, managementProtectionRequired: true) != nil
    else { return XCTFail("pmf connection failed") }
    // The MLME cannot itself decrypt CCMP, but the hardware contract
    // preserves the Protected Frame bit only after decrypting and
    // authenticating a protected frame. The plaintext byte pattern below
    // is therefore exactly what a spoofing peer can emit, while the
    // protected version represents the hardware's post-decryption delivery.
    let plaintext = managementFrame(
      kind: .deauthentication, from: ap, to: sta, bssid: ap,
      body: WiFiFrames.encodeReason(8))
    XCTAssertEqual([], mlme.advance(.frame(plaintext, signal: -40, channel: 6, atNs: 70_000)))
    guard case .connected = mlme.state else {
      return XCTFail("plaintext robust teardown disturbed a PMF connection")
    }
    let protected = managementFrame(
      kind: .deauthentication, from: ap, to: sta, bssid: ap,
      body: WiFiFrames.encodeReason(8), protected: true)
    XCTAssertEqual(
      [.clearKeys, .failed(.tornDown(8))],
      mlme.advance(.frame(protected, signal: -40, channel: 6, atNs: 70_001)))
  }

  func testPMFRequiredNetworkWithoutIGTKNeverConnects() throws {
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    XCTAssertNil(
      connectFully(
        &mlme, managementProtectionRequired: true, includeIntegrityKey: false))
    // The authenticated but incomplete key data is not a connection and
    // is not a standalone failure either: the handshake deadline remains
    // the failure boundary.
    guard case .handshake = mlme.state else {
      return XCTFail("missing IGTK did not leave handshake open")
    }
    let expiry = mlme.advance(.tick(atNs: 5000 + WiFiMLME.handshakeTimeoutNs + 1))
    XCTAssertTrue(expiry.contains(.failed(.handshakeFailed)))
  }

  func testPMFGroupRotationReplacesIntegrityKeyAndReplayEvidence() throws {
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    guard let session = connectFully(&mlme, managementProtectionRequired: true)
    else { return XCTFail("pmf connection failed") }
    let newGTK = [UInt8](repeating: 0x44, count: 16)
    let newIntegrity = WiFiKeys.IntegrityKey(
      key: [UInt8](repeating: 0x88, count: 16), identifier: 5, initialPacketNumber: 9)
    guard let gtkKDE = WiFiKeys.composeGTKKDE(key: newGTK, identifier: 1),
      let igtkKDE = WiFiKeys.composeIGTKKDE(
        key: newIntegrity.key, identifier: newIntegrity.identifier,
        packetNumber: newIntegrity.initialPacketNumber),
      let padded = padToWrap(gtkKDE + igtkKDE),
      let wrapped = WiFiCrypto.aesKeyWrap(kek: session.keys.kek, plaintext: padded),
      let rotation = WiFiKeys.composeKeyFrame(
        pairwise: false, install: false, acknowledge: true, micKCK: session.keys.kck,
        secure: true, encryptedKeyData: true, keyLength: 16, replayCounter: 12,
        nonce: session.anonce, keyData: wrapped)
    else { return XCTFail("rotation fixture failed") }
    let actions = mlme.advance(.frame(eapolFrame(rotation), signal: -40, channel: 6, atNs: 60_000))
    guard actions.count == 2,
      case .installGroupKey(_, _, let rotatedIntegrity) = actions[0]
    else { return XCTFail("rotation not applied: \(actions)") }
    XCTAssertEqual(newIntegrity, rotatedIntegrity)
    // The replacement resets BIP replay evidence to its own initial
    // packet number: ten advances it and is honored, even though ten
    // would have been a replay relative to arbitrary prior traffic.
    guard
      let plain = WiFiFrames.encode(
        kind: .disassociation, receiver: WiFiFrames.broadcast, transmitter: ap,
        bssid: ap, sequence: 4, body: WiFiFrames.encodeReason(9)),
      let protected = WiFiManagementProtection.appendMMIE(
        frame: plain, integrityKey: newIntegrity, packetNumber: 10)
    else { return XCTFail("teardown fixture failed") }
    XCTAssertEqual(
      [.clearKeys, .failed(.tornDown(9))],
      mlme.advance(.frame(protected, signal: -40, channel: 6, atNs: 60_001)))
  }


  /// Beacon bytes for the associated network with one appended TIM element.
  private func beaconWithTIM(dtimCount: UInt8, bitmapControl: UInt8, bitmap: [UInt8]) -> [UInt8] {
    var body = beaconBody()
    body.append(WiFiElements.ID.tim)
    body.append(UInt8(3 + bitmap.count))
    body.append(contentsOf: [dtimCount, 3, bitmapControl])
    body.append(contentsOf: bitmap)
    guard
      let frame = WiFiFrames.encode(
        kind: .beacon, receiver: WiFiFrames.broadcast, transmitter: ap, bssid: ap,
        sequence: 5, body: body)
    else { fatalError("TIM beacon fixture failed") }
    return frame
  }

  private func bufferedDataFrame(moreData: Bool) -> [UInt8] {
    guard
      var frame = WiFiFrames.encode(
        kind: .data, receiver: sta, transmitter: ap, bssid: ap, sequence: 9,
        fromDS: true, protected: true, body: [1, 2, 3])
    else { fatalError("buffered data fixture failed") }
    if moreData { frame[1] |= 0x20 }
    return frame
  }

  func testPowerSaveTransitionUsesExactUnprotectedNullFrameOnceConnected() throws {
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    // The command is meaningless before an association exists: there is no
    // access point whose station power state could change.
    XCTAssertEqual([], mlme.advance(.powerSave(true, atNs: 1)))
    guard connectFully(&mlme) != nil else { return XCTFail("connection failed") }
    let actions = mlme.advance(.powerSave(true, atNs: 10_000))
    XCTAssertEqual(2, actions.count)
    guard case .transmit(let frame) = actions[0], let decoded = try? WiFiFrames.decode(frame)
    else { return XCTFail("no null transition emitted: \(actions)") }
    XCTAssertEqual(.nullData, decoded.kind)
    XCTAssertTrue(decoded.powerManagement)
    XCTAssertFalse(decoded.protectedFrame)
    XCTAssertTrue(decoded.toDS)
    XCTAssertTrue(decoded.body.isEmpty)
    XCTAssertTrue(mlme.powerSaveActive)
    XCTAssertEqual(.powerSave(true), actions[1])
    // Repeating the command is not a duplicate network-visible transition.
    XCTAssertEqual([], mlme.advance(.powerSave(true, atNs: 10_001)))
  }

  func testWMMPowerSaveTransitionUsesQoSNull() throws {
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    guard connectFully(&mlme, wmm: true) != nil else { return XCTFail("WMM connection failed") }
    XCTAssertTrue(mlme.associationUsesQoS)
    let actions = mlme.advance(.powerSave(true, atNs: 10_000))
    guard actions.count == 2, case .transmit(let frame) = actions[0],
      let decoded = try? WiFiFrames.decode(frame)
    else { return XCTFail("no WMM null transition: \(actions)") }
    XCTAssertEqual(.qosNullData, decoded.kind)
    XCTAssertEqual(0, decoded.qosControl)
    XCTAssertTrue(decoded.powerManagement)
    XCTAssertTrue(decoded.body.isEmpty)
  }

  func testPowerSaveTIMDrivesSerialPSPollRetrievalUntilMoreDataClears() throws {
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    guard connectFully(&mlme) != nil else { return XCTFail("connection failed") }
    _ = mlme.advance(.powerSave(true, atNs: 10_000))
    // DTIM count zero, group bit set, offset zero, AID 7 present. The
    // association fixture's AID is the low fourteen bits of 0xc007, seven.
    let beacon = beaconWithTIM(dtimCount: 0, bitmapControl: 1, bitmap: [0x80])
    let actions = mlme.advance(.frame(beacon, signal: -42, channel: 6, atNs: 11_000))
    XCTAssertEqual(1, actions.count)
    guard case .transmit(let poll) = actions[0]
    else { return XCTFail("TIM did not retrieve buffered traffic: \(actions)") }
    XCTAssertEqual([0xa4, 0x00, 0x07, 0xc0] + ap + sta, poll)
    XCTAssertTrue(mlme.powerSaveRetrievalOutstanding)
    XCTAssertTrue(mlme.powerSaveGroupBuffered)
    // A repeated beacon while the first retrieval is outstanding cannot
    // duplicate the poll or reorder retrieval.
    XCTAssertEqual([], mlme.advance(.frame(beacon, signal: -42, channel: 6, atNs: 11_100)))
    // A plaintext data-shaped frame is not connected data-plane evidence
    // and cannot either continue or end the retrieval state.
    guard
      let plaintext = WiFiFrames.encode(
        kind: .data, receiver: sta, transmitter: ap, bssid: ap, sequence: 8,
        fromDS: true, protected: false, body: [1, 2, 3])
    else { return XCTFail("plaintext fixture") }
    XCTAssertEqual([], mlme.advance(.frame(plaintext, signal: -42, channel: 6, atNs: 11_150)))
    XCTAssertTrue(mlme.powerSaveRetrievalOutstanding)
    // More Data set means exactly one more buffered frame may be retrieved;
    // the answer is one further PS-Poll, not a burst.
    let more = mlme.advance(
      .frame(bufferedDataFrame(moreData: true), signal: -42, channel: 6, atNs: 11_200))
    XCTAssertEqual(1, more.count)
    guard case .transmit(let nextPoll) = more[0] else { return XCTFail("no continuation poll") }
    XCTAssertEqual(poll, nextPoll)
    XCTAssertTrue(mlme.powerSaveRetrievalOutstanding)
    // More Data clear is the access point's end-of-buffered-traffic edge.
    XCTAssertEqual(
      [], mlme.advance(
        .frame(bufferedDataFrame(moreData: false), signal: -42, channel: 6, atNs: 11_300)))
    XCTAssertFalse(mlme.powerSaveRetrievalOutstanding)
  }

  func testPowerSaveBeaconWithoutAssociationBitDoesNotPollAndWrongChannelIsNoise() throws {
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    guard connectFully(&mlme) != nil else { return XCTFail("connection failed") }
    _ = mlme.advance(.powerSave(true, atNs: 10_000))
    let withoutAID = beaconWithTIM(dtimCount: 0, bitmapControl: 0, bitmap: [0])
    XCTAssertEqual([], mlme.advance(.frame(withoutAID, signal: -42, channel: 1, atNs: 11_000)))
    XCTAssertEqual([], mlme.advance(.frame(withoutAID, signal: -42, channel: 6, atNs: 11_001)))
    XCTAssertFalse(mlme.powerSaveRetrievalOutstanding)
    // The group bit outside the DTIM boundary is not group-buffered evidence.
    let beforeDTIM = beaconWithTIM(dtimCount: 1, bitmapControl: 1, bitmap: [0])
    XCTAssertEqual([], mlme.advance(.frame(beforeDTIM, signal: -42, channel: 6, atNs: 11_002)))
    XCTAssertFalse(mlme.powerSaveGroupBuffered)
  }

  func testLeavingPowerSaveEmitsPowerBitClearAndEndsRetrieval() throws {
    guard var mlme = makeMLME() else { return XCTFail("mlme construction failed") }
    guard connectFully(&mlme) != nil else { return XCTFail("connection failed") }
    _ = mlme.advance(.powerSave(true, atNs: 10_000))
    let beacon = beaconWithTIM(dtimCount: 0, bitmapControl: 0, bitmap: [0x80])
    _ = mlme.advance(.frame(beacon, signal: -42, channel: 6, atNs: 11_000))
    XCTAssertTrue(mlme.powerSaveRetrievalOutstanding)
    let actions = mlme.advance(.powerSave(false, atNs: 12_000))
    XCTAssertEqual(2, actions.count)
    guard case .transmit(let frame) = actions[0], let decoded = try? WiFiFrames.decode(frame)
    else { return XCTFail("no wake transition emitted") }
    XCTAssertEqual(.nullData, decoded.kind)
    XCTAssertFalse(decoded.powerManagement)
    XCTAssertFalse(decoded.protectedFrame)
    XCTAssertEqual(.powerSave(false), actions[1])
    XCTAssertFalse(mlme.powerSaveActive)
    XCTAssertFalse(mlme.powerSaveRetrievalOutstanding)
    XCTAssertFalse(mlme.powerSaveGroupBuffered)
  }


}
