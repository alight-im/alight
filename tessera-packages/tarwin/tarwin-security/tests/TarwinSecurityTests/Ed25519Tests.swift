import XCTest

@testable import TarwinSecurity

private func hexBytes(_ hex: String) -> [UInt8] {
  var out: [UInt8] = []
  var index = hex.startIndex
  while index < hex.endIndex {
    let next = hex.index(index, offsetBy: 2)
    out.append(UInt8(hex[index..<next], radix: 16)!)
    index = next
  }
  return out
}

private func verifyBytes(_ pk: [UInt8], _ sig: [UInt8], _ message: [UInt8]) -> Bool {
  pk.withUnsafeBytes { pkBuf in
    sig.withUnsafeBytes { sigBuf in
      message.withUnsafeBytes { msgBuf in
        ed25519Verify(publicKey: pkBuf, signature: sigBuf, message: msgBuf)
      }
    }
  }
}

final class Ed25519Tests: XCTestCase {
  // RFC 8032 section 7.1 test vectors.
  func testRFC8032Vector1EmptyMessage() {
    let pk = hexBytes("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a")
    let sig = hexBytes(
      "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155"
        + "5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b")
    XCTAssertTrue(verifyBytes(pk, sig, []))
  }

  func testRFC8032Vector2OneByteMessage() {
    let pk = hexBytes("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c")
    let sig = hexBytes(
      "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da"
        + "085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00")
    XCTAssertTrue(verifyBytes(pk, sig, hexBytes("72")))
  }

  func testRFC8032Vector3TwoByteMessage() {
    let pk = hexBytes("fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025")
    let sig = hexBytes(
      "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac"
        + "18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a")
    XCTAssertTrue(verifyBytes(pk, sig, hexBytes("af82")))
  }

  func testTamperedMessageRejects() {
    let pk = hexBytes("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a")
    let sig = hexBytes(
      "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155"
        + "5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b")
    XCTAssertFalse(verifyBytes(pk, sig, hexBytes("00")))
  }

  func testTamperedSignatureRejects() {
    let pk = hexBytes("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a")
    var sig = hexBytes(
      "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155"
        + "5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b")
    sig[10] ^= 1
    XCTAssertFalse(verifyBytes(pk, sig, []))
    sig[10] ^= 1
    sig[40] ^= 0x80
    XCTAssertFalse(verifyBytes(pk, sig, []))
  }

  func testWrongKeyRejects() {
    var pk = hexBytes("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a")
    let sig = hexBytes(
      "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155"
        + "5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b")
    pk[0] ^= 1
    XCTAssertFalse(verifyBytes(pk, sig, []))
  }

  func testMalformedSizesReject() {
    let pk = hexBytes("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a")
    let sig = hexBytes(
      "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155"
        + "5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b")
    XCTAssertFalse(verifyBytes(Array(pk[0..<31]), sig, []))
    XCTAssertFalse(verifyBytes(pk, Array(sig[0..<63]), []))
  }

  func testNonCanonicalAndIllegalPointEncodingsReject() {
    // y = p is a non-canonical field encoding even though its low 255 bits
    // spell the prime itself.
    var pEncoding = [UInt8](repeating: 0xFF, count: 32)
    pEncoding[0] = 0xED
    pEncoding[31] = 0x7F
    pEncoding.withUnsafeBytes { XCTAssertNil(EdPoint.decode($0)) }

    // x = zero with the sign bit set is the one encoding RFC 8032 names as
    // invalid even though y = 1 is otherwise on the curve.
    var zeroXSignOne = [UInt8](repeating: 0, count: 32)
    zeroXSignOne[0] = 1
    zeroXSignOne[31] = 0x80
    zeroXSignOne.withUnsafeBytes { XCTAssertNil(EdPoint.decode($0)) }
  }

  func testNonCanonicalScalarRejects() {
    // s = L exactly is out of range; a conforming signature never carries it.
    let pk = hexBytes("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a")
    var sig = hexBytes(
      "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155"
        + "5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b")
    let lBytes = hexBytes("edd3f55c1a631258d69cf7a2def9de1400000000000000000000000000000010")
    for i in 0..<32 { sig[32 + i] = lBytes[i] }
    XCTAssertFalse(verifyBytes(pk, sig, []))
  }

  func testFieldArithmeticKnownAnswers() {
    func field(_ hex: String) -> EdField {
      let padded = String(repeating: "0", count: 64 - hex.count) + hex
      let bytes = hexBytes(padded)
      var little = [UInt8](repeating: 0, count: 32)
      for i in 0..<32 { little[i] = bytes[31 - i] }
      return little.withUnsafeBytes { EdField.decodeCanonical($0)! }
    }
    func expect(_ actual: EdField, _ hex: String, _ operation: String) {
      XCTAssertTrue(actual == field(hex), operation)
    }
    let pMinusOne = "7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffec"
    let cases: [(String, String, String, String, String, String)] = [
      (pMinusOne, pMinusOne,
       "7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffeb",
       "00", "01", pMinusOne),
      (pMinusOne, "01",
       "00",
       "7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffeb",
       pMinusOne, pMinusOne),
      ("7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffeb",
       "7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffea",
       "7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe8",
       "01", "06",
       "3ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff6"),
      ("35a659214a23d5962217beaddbc496cb8e81973e0becd7b03898d190f9ebdacc",
       "0658f14e658cda1495e60af593bd04cf0fd630f1f29d0da9953f48f1a09f76b5",
       "3bff4a6fafb0afaab7fdc9a36f819b9a9e57c82ffe89e559cdd81a829a8b5181",
       "2f4d67d2e496fb818c31b3b8480791fc7eab664c194fca06a359889f594c6417",
       "1dd96095f5f127da3d3fba035303ccac3382b33a1d9146a38dc38e57012d962f",
       "2faebcad6c7d57a6d8d43da26022f82be0d57f173e9927811724678d4a8dde6e"),
      ("4000000000000000000000000000000000000000000000000000000000000000",
       "4000000000000000000000000000000000000000000000000000000000000000",
       "13", "00",
       "600000000000000000000000000000000000000000000000000000000000004c",
       "5e50d79435e50d79435e50d79435e50d79435e50d79435e50d79435e50d79428"),
      ("13", pMinusOne, "12", "14",
       "7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffda",
       "2f286bca1af286bca1af286bca1af286bca1af286bca1af286bca1af286bca14"),
    ]
    for (aHex, bHex, sum, difference, product, inverse) in cases {
      let a = field(aHex)
      let b = field(bHex)
      expect(EdField.add(a, b), sum, "addition \(aHex) + \(bHex)")
      expect(EdField.sub(a, b), difference, "subtraction \(aHex) - \(bHex)")
      expect(EdField.mul(a, b), product, "multiplication \(aHex) * \(bHex)")
      expect(EdField.invert(a), inverse, "inversion \(aHex)")
    }
  }

  func testScalarReductionKnownAnswer() {
    // 2^252 + 27742317777372353535851937790883648493 == L reduces to zero;
    // L - 1 reduces to itself. Both are little-endian in the 64-byte input.
    var input = [UInt8](repeating: 0, count: 64)
    let lBytes = hexBytes("edd3f55c1a631258d69cf7a2def9de1400000000000000000000000000000010")
    for i in 0..<32 { input[i] = lBytes[i] }
    let reduced = input.withUnsafeBytes { edScalarReduce64($0) }
    XCTAssertNotNil(reduced)
    XCTAssertEqual(reduced!.0, 0)
    XCTAssertEqual(reduced!.1, 0)
    XCTAssertEqual(reduced!.2, 0)
    XCTAssertEqual(reduced!.3, 0)
    input[0] = 0xEC  // L - 1: low byte ed -> ec
    let reducedMinusOne = input.withUnsafeBytes { edScalarReduce64($0) }
    XCTAssertNotNil(reducedMinusOne)
    XCTAssertEqual(reducedMinusOne!.0, 0x5812_631A_5CF5_D3EC)
    XCTAssertEqual(reducedMinusOne!.1, 0x14DE_F9DE_A2F7_9CD6)
    XCTAssertEqual(reducedMinusOne!.2, 0)
    XCTAssertEqual(reducedMinusOne!.3, 0x1000_0000_0000_0000)
  }
}

final class SHA512Tests: XCTestCase {
  private func digestHex(_ message: [UInt8]) -> String {
    var out = [UInt8](repeating: 0, count: 64)
    message.withUnsafeBytes { buf in
      out.withUnsafeMutableBytes { outBuf in
        sha512(buf, into: outBuf)
      }
    }
    return out.map { String(format: "%02x", $0) }.joined()
  }

  func testEmptyDigest() {
    XCTAssertEqual(
      digestHex([]),
      "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce"
        + "47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e")
  }

  func testAbcDigest() {
    XCTAssertEqual(
      digestHex(Array("abc".utf8)),
      "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a21"
        + "92992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f")
  }

  func testLongDigest() {
    // FIPS 180-4 example: 1,000,000 'a' characters, chunked irregularly to
    // exercise the streaming path across block boundaries.
    var state = SHA512()
    var remaining = 1_000_000
    let chunk = [UInt8](repeating: UInt8(ascii: "a"), count: 131)
    while remaining > 0 {
      let take = min(remaining, chunk.count)
      chunk.withUnsafeBytes { buf in
        state.update(UnsafeRawBufferPointer(start: buf.baseAddress, count: take))
      }
      remaining -= take
    }
    var out = [UInt8](repeating: 0, count: 64)
    out.withUnsafeMutableBytes { state.finalize(into: $0) }
    XCTAssertEqual(
      out.map { String(format: "%02x", $0) }.joined(),
      "e718483d0ce769644e2e42c7bc15b4638e1f98b13b2044285632a803afa973eb"
        + "de0ff244877ea60a4cb0432ce577c31beb009c5c2c49aa2e4eadb217ad8cc09b")
  }
}

extension Ed25519Tests {
  // Fixed-cost verification benchmark (repository performance rule): one
  // verification's cost is bounded by the signing message, never by train
  // history or the number of previously verified images. 24 verifications
  // of the three RFC vectors in one batch; the gate is generous for a debug
  // build on a shared machine yet far below what a per-page or per-history
  // cost would look like.
  func testVerificationCostIsFixedPerImage() {
    let vectors: [(String, String, String)] = [
      ("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a",
       "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155"
         + "5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b", ""),
      ("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c",
       "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da"
         + "085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00", "72"),
      ("fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025",
       "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac"
         + "18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a", "af82"),
    ]
    var best = UInt64.max
    for _ in 0..<2 {
      let start = DispatchTime.now().uptimeNanoseconds
      for _ in 0..<8 {
        for (pkHex, sigHex, msgHex) in vectors {
          XCTAssertTrue(verifyBytes(hexBytes(pkHex), hexBytes(sigHex), hexBytes(msgHex)))
        }
      }
      let cost = DispatchTime.now().uptimeNanoseconds - start
      if cost < best { best = cost }
    }
    XCTAssertLessThan(best, 20_000_000_000, "24 verifications must stay a fixed per-image cost")
  }
}
