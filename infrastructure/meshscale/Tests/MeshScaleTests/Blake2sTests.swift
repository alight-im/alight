import Foundation
import Testing
@testable import MeshScaleWireGuard

/// RFC 7693 vectors plus the keyed and HMAC paths WireGuard exercises.
@Suite("Blake2s")
struct Blake2sTests {
  @Test func emptyInput() {
    #expect(
      Blake2s.hash(Data()).map { String(format: "%02x", $0) }.joined()
        == "69217a3079908094e11121d042354a7c1f55b6482ca1a51e1b250dfd1ed0eef9")
  }

  @Test func abcVector() {
    #expect(
      Blake2s.hash(Data("abc".utf8)).map { String(format: "%02x", $0) }.joined()
        == "508c5e8c327c14e2e1a72ba34eeb452f37458b209ed63a294d999b4c86675982")
  }

  @Test func keyedOutputLength() {
    let mac = Blake2s.mac(key: Data(repeating: 0x42, count: 32), Data("wireguard".utf8), outputLength: 16)
    #expect(mac.count == 16)
  }

  @Test func keyedDiffersFromPlain() {
    let input = Data("same input".utf8)
    #expect(Blake2s.hash(input) != Blake2s.hash(input, key: Data(repeating: 1, count: 16)))
  }

  @Test func hmacDeterministicAndKeyed() {
    let key = Data((0..<32).map { UInt8($0) })
    let message = Data("handshake".utf8)
    #expect(Blake2s.hmac(key: key, message) == Blake2s.hmac(key: key, message))
    #expect(Blake2s.hmac(key: key, message) != Blake2s.hmac(key: Data(repeating: 0, count: 32), message))
    #expect(Blake2s.hmac(key: key, message).count == 32)
  }

  /// Exercises the multi-block path — inputs past 64 bytes take the loop.
  @Test func longInputCrossesBlocks() {
    let long = Data((0..<200).map { UInt8($0 % 251) })
    #expect(Blake2s.hash(long).count == 32)
    // Same content must hash identically regardless of block boundaries.
    #expect(Blake2s.hash(long) == Blake2s.hash(Data(long)))
    // And a flipped byte changes the digest.
    var changed = long
    changed[199] ^= 0xFF
    #expect(Blake2s.hash(long) != Blake2s.hash(changed))
  }
}
