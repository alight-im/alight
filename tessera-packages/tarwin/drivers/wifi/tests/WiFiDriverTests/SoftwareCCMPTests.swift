import XCTest

@testable import WiFiDriver

/// Parity and behavioral tests for software CCMP: the RFC 3610 CCM vector,
/// byte-exact 802.11 nonce/AAD/parameter-header constructions, and the
/// raw-radio adapter's proof-before-delivery and replay discipline.
final class SoftwareCCMPTests: XCTestCase {
  private func bytes(_ hex: String) -> [UInt8] {
    var out: [UInt8] = []
    var index = hex.startIndex
    while index < hex.endIndex {
      let next = hex.index(index, offsetBy: 2)
      out.append(UInt8(hex[index..<next], radix: 16)!)
      index = next
    }
    return out
  }

  private let station: [UInt8] = [2, 0, 0, 0, 0, 1]
  private let accessPoint: [UInt8] = [2, 0, 0, 0, 0, 9]
  private let pairwiseKey: [UInt8] = [UInt8](repeating: 0x42, count: 16)
  private let groupKey: [UInt8] = [UInt8](repeating: 0x24, count: 16)

  private func dataFrame(body: [UInt8] = [1, 2, 3, 4, 5], sequence: UInt16 = 0x123) -> [UInt8] {
    WiFiFrames.encode(
      kind: .data, receiver: accessPoint, transmitter: station, bssid: accessPoint,
      sequence: sequence, toDS: true, protected: true, body: body)!
  }

  private func managementFrame(body: [UInt8] = [7, 0], receiver: [UInt8]? = nil) -> [UInt8] {
    WiFiFrames.encode(
      kind: .deauthentication, receiver: receiver ?? accessPoint, transmitter: station,
      bssid: accessPoint, sequence: 7, protected: true, body: body)!
  }

  func testAESCCMRFC3610VectorOne() {
    let key = bytes("c0c1c2c3c4c5c6c7c8c9cacbcccdcecf")
    let nonce = bytes("00000003020100a0a1a2a3a4a5")
    let aad = bytes("0001020304050607")
    let plaintext = bytes("08090a0b0c0d0e0f101112131415161718191a1b1c1d1e")
    let expected = bytes(
      "588c979a61c663d2f066d0c2c0f989806d5f6b61dac38417e8d12cfdf926e0")
    XCTAssertEqual(
      expected,
      WiFiAESCCM.encrypt(key: key, nonce: nonce, authenticatedData: aad, plaintext: plaintext))
    XCTAssertEqual(
      plaintext,
      WiFiAESCCM.decrypt(key: key, nonce: nonce, authenticatedData: aad, ciphertextAndMIC: expected))

    for position in expected.indices {
      var tampered = expected
      tampered[position] ^= 1
      XCTAssertNil(
        WiFiAESCCM.decrypt(
          key: key, nonce: nonce, authenticatedData: aad, ciphertextAndMIC: tampered))
    }
  }

  func testCCMPWireConstructionsAreByteExact() {
    let frame = dataFrame()
    let packetNumber: UInt64 = 0x0102_0304_0506
    XCTAssertEqual(
      bytes("00") + station + bytes("010203040506"),
      WiFiCCMPEncapsulation.nonce(frame: frame, packetNumber: packetNumber))
    XCTAssertEqual(
      bytes("0841") + accessPoint + station + accessPoint + bytes("0000"),
      WiFiCCMPEncapsulation.authenticatedData(frame: frame))
    XCTAssertEqual(
      bytes("0605002004030201"),
      WiFiCCMPEncapsulation.parameterHeader(packetNumber: packetNumber, keyIdentifier: 0))
    XCTAssertEqual(
      WiFiCCMPEncapsulation.Parameters(packetNumber: packetNumber, keyIdentifier: 2),
      WiFiCCMPEncapsulation.parseParameterHeader(bytes("060500a004030201")[...]))

    var qos = WiFiFrames.encode(
      kind: .qosData, receiver: accessPoint, transmitter: station, bssid: accessPoint,
      sequence: 0x123, toDS: true, protected: true, body: [1, 2, 3])!
    qos[24] = 5  // Traffic identifier five in otherwise-zero QoS control.
    XCTAssertEqual(
      bytes("05") + station + bytes("010203040506"),
      WiFiCCMPEncapsulation.nonce(frame: qos, packetNumber: packetNumber))
    XCTAssertEqual(
      bytes("8841") + accessPoint + station + accessPoint + bytes("00000500"),
      WiFiCCMPEncapsulation.authenticatedData(frame: qos))

    let management = managementFrame()
    XCTAssertEqual(
      bytes("10") + station + bytes("010203040506"),
      WiFiCCMPEncapsulation.nonce(frame: management, packetNumber: packetNumber))
  }

  func testCCMPRoundTripProtectsBodyAndRejectsTampering() {
    let frame = dataFrame(body: Array(0..<100))
    guard let encrypted = WiFiCCMPEncapsulation.encrypt(
      frame: frame, key: pairwiseKey, keyIdentifier: 0, packetNumber: 1)
    else { return XCTFail("encapsulation failed") }
    XCTAssertEqual(encrypted.count, frame.count + WiFiCCMPEncapsulation.encapsulationOverhead)
    XCTAssertEqual(Array(encrypted[..<24]), Array(frame[..<24]))
    XCTAssertNotEqual(Array(encrypted[32..<60]), Array(frame[24..<52]))

    guard let decrypted = WiFiCCMPEncapsulation.decrypt(frame: encrypted, key: pairwiseKey)
    else { return XCTFail("decapsulation failed") }
    XCTAssertEqual(frame, decrypted.frame)
    XCTAssertEqual(1, decrypted.parameters.packetNumber)
    XCTAssertEqual(0, decrypted.parameters.keyIdentifier)

    for position in 24..<encrypted.count {
      var tampered = encrypted
      tampered[position] ^= 1
      XCTAssertNil(WiFiCCMPEncapsulation.decrypt(frame: tampered, key: pairwiseKey))
    }
    var wrongKey = pairwiseKey
    wrongKey[3] ^= 1
    XCTAssertNil(WiFiCCMPEncapsulation.decrypt(frame: encrypted, key: wrongKey))
  }

  final class RawRadio: WiFiRawRadioHardware {
    var transmitted: [[UInt8]] = []
    var tunes: [WiFiChannel] = []
    func tune(channel: WiFiChannel, maximumTransmitPowerdBm: Int?, scanAddress: [UInt8]?) throws {
      tunes.append(channel)
    }
    func transmit(_ frame: [UInt8]) throws { transmitted.append(frame) }
  }

  private func install(_ radio: WiFiSoftwareCCMPRadio, pmf: Bool = true) throws {
    try radio.installKeys(
      pairwise: pairwiseKey, group: groupKey, groupIdentifier: 1,
      integrity: pmf ? WiFiKeys.IntegrityKey(key: [UInt8](repeating: 0x99, count: 16), identifier: 4, initialPacketNumber: 0) : nil)
  }

  func testSoftwareRadioEncryptsAndDeliversOnlyProvenFrames() throws {
    let raw = RawRadio()
    let radio = WiFiSoftwareCCMPRadio(raw: raw)
    try install(radio)
    let plaintext = dataFrame(body: Array(20..<80))
    try radio.transmit(plaintext)
    XCTAssertEqual(raw.transmitted.count, 1)
    let encrypted = raw.transmitted[0]
    XCTAssertEqual(encrypted.count, plaintext.count + WiFiCCMPEncapsulation.encapsulationOverhead)
    XCTAssertNotEqual(encrypted, plaintext)

    guard let delivered = radio.receive(WiFiRawIndication(frame: encrypted, signal: -41, channel: 6))
    else { return XCTFail("proven frame was dropped") }
    XCTAssertEqual(plaintext, delivered.frame)
    XCTAssertEqual(-41, delivered.signal)
    XCTAssertEqual(6, delivered.channel)

    // The same packet number is replay noise, and a tampered MIC is noise
    // before replay state can be consumed.
    XCTAssertNil(radio.receive(WiFiRawIndication(frame: encrypted, signal: -41, channel: 6)))
    var tampered = encrypted
    tampered[tampered.count - 1] ^= 1
    XCTAssertNil(radio.receive(WiFiRawIndication(frame: tampered, signal: -41, channel: 6)))

    try radio.transmit(plaintext)
    XCTAssertEqual(raw.transmitted.count, 2)
    XCTAssertNotEqual(raw.transmitted[0], raw.transmitted[1])
    XCTAssertNotNil(radio.receive(WiFiRawIndication(frame: raw.transmitted[1], signal: -39, channel: 6)))
  }

  func testSoftwareRadioReplayWindowAdmitsReorderedFramesOnce() throws {
    let raw = RawRadio()
    let radio = WiFiSoftwareCCMPRadio(raw: raw)
    try install(radio)
    let plaintext = dataFrame(body: [9, 8, 7, 6])
    for _ in 0..<4 { try radio.transmit(plaintext) }
    XCTAssertEqual(raw.transmitted.count, 4)
    let first = raw.transmitted[0]
    let second = raw.transmitted[1]
    let fourth = raw.transmitted[3]

    XCTAssertNotNil(radio.receive(WiFiRawIndication(frame: fourth, signal: -40, channel: 6)))
    XCTAssertNotNil(radio.receive(WiFiRawIndication(frame: second, signal: -40, channel: 6)))
    XCTAssertNotNil(radio.receive(WiFiRawIndication(frame: first, signal: -40, channel: 6)))
    XCTAssertNil(radio.receive(WiFiRawIndication(frame: first, signal: -40, channel: 6)))
  }

  func testManagementProtectionAndUnprotectedProtocolBoundaries() throws {
    let raw = RawRadio()
    let radio = WiFiSoftwareCCMPRadio(raw: raw)
    let channel: WiFiChannel = 6
    let clearScan = WiFiFrames.encode(
      kind: .probeResponse, receiver: WiFiFrames.broadcast, transmitter: accessPoint,
      bssid: accessPoint, sequence: 3, protected: false, body: [UInt8](repeating: 0, count: 12))!
    XCTAssertNotNil(radio.receive(WiFiRawIndication(frame: clearScan, signal: -50, channel: channel)))

    // Before keys, a protected frame is not capability evidence and cannot
    // be delivered.
    XCTAssertNil(
      radio.receive(WiFiRawIndication(frame: managementFrame(), signal: -40, channel: channel)))

    try install(radio, pmf: true)
    let plaintextDeauthentication = WiFiFrames.encode(
      kind: .deauthentication, receiver: station, transmitter: accessPoint,
      bssid: accessPoint, sequence: 4, protected: false, body: [7, 0])!
    XCTAssertNil(
      radio.receive(WiFiRawIndication(frame: plaintextDeauthentication, signal: -40, channel: channel)))
    let plaintextData = WiFiFrames.encode(
      kind: .data, receiver: station, transmitter: accessPoint, bssid: accessPoint,
      sequence: 8, fromDS: true, protected: false, body: [1, 2, 3])!
    XCTAssertNil(radio.receive(WiFiRawIndication(frame: plaintextData, signal: -40, channel: channel)))

    // Group-addressed teardown is not CCMP-encrypted. It is admitted only
    // after BIP proof here, while the MLME repeats that proof as defence in
    // depth; a missing proof, a tampered proof and a replay are all noise.
    let groupDeauthentication = WiFiFrames.encode(
      kind: .deauthentication, receiver: WiFiFrames.broadcast, transmitter: accessPoint,
      bssid: accessPoint, sequence: 5, protected: false, body: [7, 0])!
    XCTAssertNil(
      radio.receive(WiFiRawIndication(frame: groupDeauthentication, signal: -40, channel: channel)))
    let integrity = WiFiKeys.IntegrityKey(
      key: [UInt8](repeating: 0x99, count: 16), identifier: 4, initialPacketNumber: 0)
    guard let bipFrame = WiFiManagementProtection.appendMMIE(
      frame: groupDeauthentication, integrityKey: integrity, packetNumber: 1)
    else { return XCTFail("test MMIE construction failed") }
    XCTAssertNotNil(radio.receive(WiFiRawIndication(frame: bipFrame, signal: -40, channel: channel)))
    XCTAssertNil(radio.receive(WiFiRawIndication(frame: bipFrame, signal: -40, channel: channel)))
    var tamperedBIP = bipFrame
    tamperedBIP[tamperedBIP.count - 1] ^= 1
    XCTAssertNil(radio.receive(WiFiRawIndication(frame: tamperedBIP, signal: -40, channel: channel)))
  }

  func testGroupKeyIdentifierAndRotationBoundaries() throws {
    let raw = RawRadio()
    let radio = WiFiSoftwareCCMPRadio(raw: raw)
    try install(radio)
    let plaintext = WiFiFrames.encode(
      kind: .data, receiver: WiFiFrames.broadcast, transmitter: accessPoint, bssid: accessPoint,
      sequence: 9, fromDS: true, protected: true, body: [5, 4, 3, 2])!
    guard let wrongIdentifier = WiFiCCMPEncapsulation.encrypt(
      frame: plaintext, key: groupKey, keyIdentifier: 2, packetNumber: 1),
      let correct = WiFiCCMPEncapsulation.encrypt(
        frame: plaintext, key: groupKey, keyIdentifier: 1, packetNumber: 1)
    else { return XCTFail("group encapsulation failed") }
    XCTAssertNil(radio.receive(WiFiRawIndication(frame: wrongIdentifier, signal: -40, channel: 6)))
    XCTAssertNotNil(radio.receive(WiFiRawIndication(frame: correct, signal: -40, channel: 6)))
    XCTAssertNil(radio.receive(WiFiRawIndication(frame: correct, signal: -40, channel: 6)))

    let rotated = [UInt8](repeating: 0x25, count: 16)
    try radio.installGroupKey(key: rotated, identifier: 2, integrity: nil)
    XCTAssertNil(radio.receive(WiFiRawIndication(frame: correct, signal: -40, channel: 6)))
    guard let rotatedFrame = WiFiCCMPEncapsulation.encrypt(
      frame: plaintext, key: rotated, keyIdentifier: 2, packetNumber: 1)
    else { return XCTFail("rotated encapsulation failed") }
    XCTAssertNotNil(radio.receive(WiFiRawIndication(frame: rotatedFrame, signal: -40, channel: 6)))
  }

  func testKeyRotationAndClearingRetireReplayAndDecryptionEvidence() throws {
    let raw = RawRadio()
    let radio = WiFiSoftwareCCMPRadio(raw: raw)
    try install(radio)
    let frame = managementFrame()
    try radio.transmit(frame)
    let encrypted = raw.transmitted[0]
    try radio.clearKeys()
    XCTAssertNil(radio.receive(WiFiRawIndication(frame: encrypted, signal: -40, channel: 6)))
    XCTAssertThrowsError(try radio.transmit(frame))

    try radio.installKeys(
      pairwise: [UInt8](repeating: 0x43, count: 16), group: groupKey, groupIdentifier: 1,
      integrity: WiFiKeys.IntegrityKey(
        key: [UInt8](repeating: 0x99, count: 16), identifier: 4, initialPacketNumber: 0))
    // Replacing key material retires every frame protected under the old
    // association keys even when its packet number is again inside a fresh
    // replay window.
    XCTAssertNil(radio.receive(WiFiRawIndication(frame: encrypted, signal: -40, channel: 6)))
    try radio.transmit(frame)
    XCTAssertEqual(raw.transmitted.count, 2)
    XCTAssertNotNil(radio.receive(WiFiRawIndication(frame: raw.transmitted[1], signal: -40, channel: 6)))
  }

  func testReplayWindowBoundaryBehaviorAtScale() {
    var window = WiFiCCMPReplayWindow()
    XCTAssertTrue(window.accept(1))
    XCTAssertTrue(window.accept(65))
    XCTAssertFalse(window.accept(1))
    XCTAssertTrue(window.accept(64))
    XCTAssertFalse(window.accept(64))
    XCTAssertTrue(window.accept(100))
    XCTAssertFalse(window.accept(35))
    XCTAssertTrue(window.accept(36))
    XCTAssertFalse(window.accept(36))

    // Thousands of monotonically increasing packet numbers remain one fixed
    // bitmap and a constant sequence of shifts, never history growth.
    for packetNumber in UInt64(101)...UInt64(2_000) { XCTAssertTrue(window.accept(packetNumber)) }
    XCTAssertTrue(window.accept(2_064))
    XCTAssertFalse(window.accept(2_000))
    XCTAssertTrue(window.accept(2_063))
    XCTAssertFalse(window.accept(2_063))
  }
}
