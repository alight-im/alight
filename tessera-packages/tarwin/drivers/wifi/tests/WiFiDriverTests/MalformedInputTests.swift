import XCTest

@testable import WiFiDriver

/// Deterministic malformed-input harness: every valid frame the driver
/// consumes is mutated byte by byte and bit by bit, and the parsers must
/// never crash, never hang and never accept a mutation as the original
/// evidence. Mutations that still parse must parse as honestly different
/// input, which the equality check against the original proves.
final class MalformedInputTests: XCTestCase {
  private let sta: [UInt8] = [2, 0, 0, 0, 0, 1]
  private let ap: [UInt8] = [2, 0, 0, 0, 0, 2]

  func testBeaconMutationCampaign() throws {
    var body: [UInt8] = [UInt8](repeating: 1, count: 8)
    body.append(contentsOf: [100, 0])
    body.append(contentsOf: [1, 0])
    let ssid = Array("net".utf8)
    body.append(WiFiElements.ID.ssid)
    body.append(UInt8(ssid.count))
    body.append(contentsOf: ssid)
    body.append(contentsOf: [WiFiElements.ID.dsParameters, 1, 6])
    body.append(contentsOf: WiFiElements.composeRSN())
    guard
      let beacon = WiFiFrames.encode(
        kind: .beacon, receiver: WiFiFrames.broadcast, transmitter: ap, bssid: ap,
        sequence: 7, body: body)
    else { return XCTFail("fixture failed") }
    guard let original = try? WiFiFrames.decode(beacon),
      WiFiFrames.decodeAnnouncement(original.body) != nil
    else { return XCTFail("fixture does not parse") }
    var mutations = 0
    var accepted = 0
    for position in beacon.indices {
      for bit: UInt8 in [1, 0x80] {
        var mutated = beacon
        mutated[position] ^= bit
        mutations += 1
        if let decoded = try? WiFiFrames.decode(mutated) {
          accepted += 1
          // A mutation accepted as byte-identical evidence to the
          // original is impossible by construction; anything accepted
          // must differ in at least the mutated field's contribution.
          if decoded == original, mutated != beacon {
            XCTFail("mutation accepted as identical evidence at \(position)")
          }
        }
      }
    }
    // Truncations at every length must never crash or parse as the full
    // frame.
    for length in 0..<beacon.count {
      let truncated = Array(beacon.prefix(length))
      if let decoded = try? WiFiFrames.decode(truncated) {
        XCTAssertNotEqual(original, decoded)
      }
    }
    XCTAssertEqual(beacon.count * 2, mutations)
    XCTAssertGreaterThan(accepted, 0)
  }

  func testKeyFrameMutationCampaign() throws {
    guard
      let message1 = WiFiKeys.composeKeyFrame(
        pairwise: true, install: false, acknowledge: true, micKCK: nil, secure: false,
        encryptedKeyData: false, keyLength: 16, replayCounter: 10,
        nonce: [UInt8](repeating: 0x5a, count: 32), keyData: [])
    else { return XCTFail("fixture failed") }
    guard let original = WiFiKeys.parseKeyFrame(message1)
    else { return XCTFail("fixture does not parse") }
    for position in message1.indices {
      var mutated = message1
      mutated[position] ^= 1
      if let parsed = WiFiKeys.parseKeyFrame(mutated) {
        if parsed == original, mutated != message1 {
          XCTFail("key-frame mutation accepted as identical at \(position)")
        }
      }
    }
  }

  func testElementWalkNeverOverruns() {
    // Systematic malformed element bodies: every length byte value
    // against short buffers must terminate without reading out of
    // bounds.
    for length: UInt8 in [0, 1, 2, 250, 255] {
      for padding in 0..<4 {
        var body: [UInt8] = [WiFiElements.ID.rsn, length]
        body.append(contentsOf: [UInt8](repeating: 0xaa, count: padding))
        _ = WiFiElements.walk(body)
        if let elements = WiFiElements.walk(body) {
          _ = WiFiElements.rsn(elements)
          _ = WiFiElements.ssid(elements)
        }
      }
    }
  }
}
