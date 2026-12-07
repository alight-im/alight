import XCTest

@testable import WiFiDriver

/// Published-vector parity tests for the cryptographic primitives. Every
/// vector is from the primitive's own specification document: FIPS 180-4
/// for SHA-1, RFC 2202 for HMAC-SHA-1, FIPS 197 for AES, RFC 4493 for
/// CMAC, RFC 3394 for the key wrap and the 802.11 literature's canonical
/// passphrase expansion for PBKDF2.
final class CryptoVectorTests: XCTestCase {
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

  func testSHA1EmptyAndAbc() {
    XCTAssertEqual(
      bytes("da39a3ee5e6b4b0d3255bfef95601890afd80709"), WiFiCrypto.sha1([]))
    XCTAssertEqual(
      bytes("a9993e364706816aba3e25717850c26c9cd0d89d"),
      WiFiCrypto.sha1(Array("abc".utf8)))
    // The million-a vector exercises multi-block and tail handling.
    XCTAssertEqual(
      bytes("34aa973cd4c4daa4f61eeb2bdbad27316534016f"),
      WiFiCrypto.sha1([UInt8](repeating: UInt8(ascii: "a"), count: 1_000_000)))
  }

  func testHMACSHA1RFC2202() {
    XCTAssertEqual(
      bytes("b617318655057264e28bc0b6fb378c8ef146be00"),
      WiFiCrypto.hmacSHA1(key: [UInt8](repeating: 0x0b, count: 20), Array("Hi There".utf8)))
    XCTAssertEqual(
      bytes("effcdf6ae5eb2fa2d27416d5f184df9c259a7c79"),
      WiFiCrypto.hmacSHA1(key: Array("Jefe".utf8), Array("what do ya want for nothing?".utf8)))
  }

  func testPBKDF2PairwiseMasterKey() {
    // The canonical WPA2 expansion published with IEEE 802.11i and used by
    // hostap's own test suite: password "password" over SSID "IEEE".
    let pmk = WiFiCrypto.pairwiseMasterKey(
      passphrase: Array("password".utf8), ssid: Array("IEEE".utf8))
    XCTAssertEqual(
      bytes("f42c6fc52df0ebef9ebb4b90b38a5f902e83fe1b135a70e23aed762e9710a12e"), pmk)
  }

  func testPBKDF2SingleIterationIsHMAC() {
    // Behavioral relation: one PBKDF2 iteration is HMAC of salt || 1.
    let password = Array("correct horse".utf8)
    let salt = Array("tessera".utf8)
    let one = WiFiCrypto.pbkdf2SHA1(password: password, salt: salt, iterations: 1, bytes: 20)
    var input = salt
    input.append(contentsOf: [0, 0, 0, 1])
    XCTAssertEqual(WiFiCrypto.hmacSHA1(key: password, input), one)
  }

  func testPassphraseLengthAdmission() {
    XCTAssertNil(
      WiFiCrypto.pairwiseMasterKey(passphrase: Array("short".utf8), ssid: Array("IEEE".utf8)))
    XCTAssertNil(
      WiFiCrypto.pairwiseMasterKey(
        passphrase: [UInt8](repeating: 65, count: 64), ssid: Array("IEEE".utf8)))
    XCTAssertNotNil(
      WiFiCrypto.pairwiseMasterKey(
        passphrase: [UInt8](repeating: 65, count: 63), ssid: Array("IEEE".utf8)))
  }

  func testAES128FIPS197() {
    let key = bytes("000102030405060708090a0b0c0d0e0f")
    let plaintext = bytes("00112233445566778899aabbccddeeff")
    let ciphertext = bytes("69c4e0d86a7b0430d8cdb78070b4c55a")
    XCTAssertEqual(ciphertext, WiFiCrypto.aes128Encrypt(key: key, block: plaintext))
    XCTAssertEqual(plaintext, WiFiCrypto.aes128Decrypt(key: key, block: ciphertext))
  }

  func testAESCMACRFC4493() {
    let key = bytes("2b7e151628aed2a6abf7158809cf4f3c")
    XCTAssertEqual(
      bytes("bb1d6929e95937287fa37d129b756746"), WiFiCrypto.aesCMAC(key: key, []))
    let first = bytes("6bc1bee22e409f96e93d7e117393172a")
    XCTAssertEqual(
      bytes("070a16b46b4d4144f79bdd9dd04a287c"), WiFiCrypto.aesCMAC(key: key, first))
    let forty = first + bytes("ae2d8a571e03ac9c9eb76fac45af8e51")
      + bytes("30c81c46a35ce411")
    XCTAssertEqual(
      bytes("dfa66747de9ae63030ca32611497c827"), WiFiCrypto.aesCMAC(key: key, forty))
  }

  func testAESKeyWrapRFC3394() {
    let kek = bytes("000102030405060708090a0b0c0d0e0f")
    let plaintext = bytes("00112233445566778899aabbccddeeff")
    let wrapped = bytes("1fa68b0a8112b447aef34bd8fb5a7b829d3e862371d2cfe5")
    XCTAssertEqual(wrapped, WiFiCrypto.aesKeyWrap(kek: kek, plaintext: plaintext))
    XCTAssertEqual(plaintext, WiFiCrypto.aesKeyUnwrap(kek: kek, wrapped: wrapped))
  }

  func testAESKeyUnwrapRejectsTampering() {
    let kek = bytes("000102030405060708090a0b0c0d0e0f")
    let plaintext = bytes("00112233445566778899aabbccddeeff0011223344556677")
    guard let wrapped = WiFiCrypto.aesKeyWrap(kek: kek, plaintext: plaintext) else {
      return XCTFail("wrap failed")
    }
    for position in wrapped.indices {
      var tampered = wrapped
      tampered[position] ^= 1
      XCTAssertNil(WiFiCrypto.aesKeyUnwrap(kek: kek, wrapped: tampered))
    }
    XCTAssertNil(WiFiCrypto.aesKeyUnwrap(kek: kek, wrapped: Array(wrapped.dropLast(8))))
    var wrongKey = kek
    wrongKey[0] ^= 1
    XCTAssertNil(WiFiCrypto.aesKeyUnwrap(kek: wrongKey, wrapped: wrapped))
  }

  func testPRFExpansionLengthAndPrefix() {
    // Behavioral: PRF output is exact-length and prefix-stable per the
    // construction's counter concatenation for inputs under one block.
    guard
      let full = WiFiCrypto.prf(
        key: [UInt8](repeating: 7, count: 32), label: Array("Pairwise key expansion".utf8),
        data: [1, 2, 3], bits: 512)
    else { return XCTFail("prf failed") }
    XCTAssertEqual(64, full.count)
    var input = Array("Pairwise key expansion".utf8)
    input.append(0)
    input.append(contentsOf: [1, 2, 3])
    input.append(0)
    XCTAssertEqual(WiFiCrypto.hmacSHA1(key: [UInt8](repeating: 7, count: 32), input), Array(full.prefix(20)))
  }
}
