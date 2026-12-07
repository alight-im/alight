import XCTest

@testable import TarwinSecurity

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

private func keyAndSignature(seed: [UInt8], message: [UInt8]) -> (key: [UInt8], signature: [UInt8])? {
  var key = [UInt8](repeating: 0, count: 32)
  var signature = [UInt8](repeating: 0, count: 64)
  let done = seed.withUnsafeBytes { seed in
    withEd25519SigningKey(seed: seed) { signer in
      key.withUnsafeMutableBytes { signer.copyPublicKey(into: $0) }
        && message.withUnsafeBytes { message in
          signature.withUnsafeMutableBytes { signer.sign(message, into: $0) }
        }
    }
  }
  return done == true ? (key, signature) : nil
}

private func verifies(key: [UInt8], signature: [UInt8], message: [UInt8]) -> Bool {
  key.withUnsafeBytes { key in
    signature.withUnsafeBytes { signature in
      message.withUnsafeBytes { message in
        ed25519Verify(publicKey: key, signature: signature, message: message)
      }
    }
  }
}

final class Ed25519SigningTests: XCTestCase {
  // RFC 8032 section 7.1 test vectors: parity with the standard.
  func testMatchesRFC8032Vectors() throws {
    let vectors: [(seed: String, key: String, message: String, signature: String)] = [
      (
        "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60",
        "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a",
        "",
        "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155"
          + "5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"
      ),
      (
        "4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb",
        "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c",
        "72",
        "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da"
          + "085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00"
      ),
      (
        "c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7",
        "fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025",
        "af82",
        "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac"
          + "18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a"
      ),
    ]
    for vector in vectors {
      let made = try XCTUnwrap(
        keyAndSignature(seed: bytes(vector.seed), message: bytes(vector.message)))
      XCTAssertEqual(made.key, bytes(vector.key))
      XCTAssertEqual(made.signature, bytes(vector.signature))
    }
  }

  // Parity between the two independent implementations in this package: the
  // constant-time signer and the strict verifier.
  func testSignaturesVerifyAndBindKeyAndMessage() throws {
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    func next() -> UInt8 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return UInt8(truncatingIfNeeded: state >> 56)
    }
    for round in 0..<24 {
      let seed = (0..<32).map { _ in next() }
      // Lengths straddle the SHA-512 block boundaries.
      let message = (0..<(round * 13)).map { _ in next() }
      let made = try XCTUnwrap(keyAndSignature(seed: seed, message: message))
      XCTAssertTrue(verifies(key: made.key, signature: made.signature, message: message))

      var otherMessage = message + [0]
      XCTAssertFalse(verifies(key: made.key, signature: made.signature, message: otherMessage))
      otherMessage = message
      if !otherMessage.isEmpty {
        otherMessage[otherMessage.count / 2] ^= 0x10
        XCTAssertFalse(verifies(key: made.key, signature: made.signature, message: otherMessage))
      }
      var otherSignature = made.signature
      otherSignature[round % 64] ^= 1
      XCTAssertFalse(verifies(key: made.key, signature: otherSignature, message: message))
      let other = try XCTUnwrap(keyAndSignature(seed: seed.reversed(), message: message))
      XCTAssertFalse(verifies(key: other.key, signature: made.signature, message: message))
    }
  }

  func testExtremeSeedsSignCorrectly() throws {
    for seed in [[UInt8](repeating: 0, count: 32), [UInt8](repeating: 0xFF, count: 32)] {
      let made = try XCTUnwrap(keyAndSignature(seed: seed, message: [1, 2, 3]))
      XCTAssertTrue(verifies(key: made.key, signature: made.signature, message: [1, 2, 3]))
    }
  }

  func testWrongSizedSeedOrOutputProducesNothing() {
    XCTAssertNil(keyAndSignature(seed: [UInt8](repeating: 1, count: 31), message: []))
    XCTAssertNil(keyAndSignature(seed: [UInt8](repeating: 1, count: 33), message: []))
    let seed = [UInt8](repeating: 1, count: 32)
    var short = [UInt8](repeating: 0xAA, count: 63)
    let signed = seed.withUnsafeBytes { seed in
      withEd25519SigningKey(seed: seed) { signer in
        short.withUnsafeMutableBytes { signer.sign(.init(start: nil, count: 0), into: $0) }
      }
    }
    XCTAssertEqual(signed, false)
    XCTAssertEqual(short, [UInt8](repeating: 0xAA, count: 63))
  }

  func testSigningRefusesSignatureOverlappingMessageBeforeWriting() throws {
    let seed = [UInt8](repeating: 4, count: 32)
    let message = [UInt8](repeating: 8, count: 32)
    let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 16)
    defer { backing.deallocate() }
    backing.initializeMemory(as: UInt8.self, repeating: 0xAA)
    message.withUnsafeBytes { backing.copyMemory(from: $0) }
    let overlappingMessage = UnsafeRawBufferPointer(start: backing.baseAddress, count: message.count)
    let overlappingSignature = UnsafeMutableRawBufferPointer(start: backing.baseAddress, count: 64)
    let signed = seed.withUnsafeBytes { seedBytes in
      withEd25519SigningKey(seed: seedBytes) { signer in
        signer.sign(overlappingMessage, into: overlappingSignature)
      }
    }
    XCTAssertEqual(signed, false)
    XCTAssertEqual(Array(UnsafeRawBufferPointer(start: backing.baseAddress, count: message.count)), message)
  }

  func testSigningCostIsIndependentOfTheKeyAndLinearInTheMessage() throws {
    // Performance rule and section 25.8: a signature costs the same for any
    // key (the all-zero-bit and all-one-bit scalars bound the range a
    // data-dependent implementation would show), and message length adds
    // only hashing.
    func best(seed: [UInt8], messageBytes: Int) -> UInt64 {
      let message = [UInt8](repeating: 0x5A, count: messageBytes)
      var best = UInt64.max
      for _ in 0..<5 {
        let start = DispatchTime.now().uptimeNanoseconds
        XCTAssertNotNil(keyAndSignature(seed: seed, message: message))
        best = min(best, DispatchTime.now().uptimeNanoseconds - start)
      }
      return best
    }
    let sparse = best(seed: [UInt8](repeating: 0, count: 32), messageBytes: 64)
    let dense = best(seed: [UInt8](repeating: 0xFF, count: 32), messageBytes: 64)
    let large = best(seed: [UInt8](repeating: 0x33, count: 32), messageBytes: 256 << 10)
    let larger = best(seed: [UInt8](repeating: 0x33, count: 32), messageBytes: 512 << 10)
    print(
      "ed25519 key expansion + sign: \(sparse) ns, \(dense) ns; 256 KiB message \(large) ns, 512 KiB \(larger) ns")
    XCTAssertLessThan(Double(max(sparse, dense)), Double(min(sparse, dense)) * 1.5)
    XCTAssertLessThan(Double(larger), Double(large) * 2.5)
  }
}
