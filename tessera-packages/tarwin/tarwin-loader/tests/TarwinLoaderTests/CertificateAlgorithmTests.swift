import Foundation
import TarwinLoader
import XCTest

final class CertificateAlgorithmTests: XCTestCase {
  private let leaf = "MIICujCCAW6gAwIBAgIBAzBBBgkqhkiG9w0BAQowNKAPMA0GCWCGSAFlAwQCAQUAoRwwGgYJKoZIhvcNAQEIMA0GCWCGSAFlAwQCAQUAogMCASAwIDEeMBwGA1UEAwwVS0xGIFRlc3QgSW50ZXJtZWRpYXRlMB4XDTI2MTEyMTA2MTk1MVoXDTQzMDQyNjA2MTk1MVowEzERMA8GA1UEAwwIa2xmLnRlc3QwKjAFBgMrZXADIQD3U4TqhdkM8N/ieC/kU7NdjvQRHRinFjIpdSJ64HWsX6OBnTCBmjAMBgNVHRMBAf8EAjAAMA4GA1UdDwEB/wQEAwIHgDATBgNVHSUEDDAKBggrBgEFBQcDATAlBgNVHREEHjAcgghrbGYudGVzdIIKKi5rbGYudGVzdIcEfwAAATAdBgNVHQ4EFgQUkGumA67QoXP8OAB7owkY3ltQBrYwHwYDVR0jBBgwFoAULZkFb0/kehp/HTOnf3e/JER6XuwwQQYJKoZIhvcNAQEKMDSgDzANBglghkgBZQMEAgEFAKEcMBoGCSqGSIb3DQEBCDANBglghkgBZQMEAgEFAKIDAgEgA4IBAQCIr/mjvxWVQuhrR0VFFks58vHOn8/cMMC+5BZ7alNXuYb77xudzb07m1alWF8qvT1gLWLpTAR+FWGE+2gXUYD/K4vADudu7hkk9W/p/Bfaq6LVhN5YxFfVMoSPVZxXLFvEsKFhuwW0B5gImm1hclHsNOEPj5x8XoiV7e74bkMvLyo2k7xOH4qikqAeYlLkVNrIwMA1jlUTzgkAQ8L0ewRLxaaK8AxioIBAsa0kPtUXEzh+Kj6DbH94Btsvn4dzcfeo71dQcBD4bfx6WD4v6OqwUA8ACAiL/mg6ZUCa+HPTYJ/Hm5s8cIeaQZvRb78dd4KjdG+QKrKiSsFz6ZBv+PQP"
  private let leafPKCS1 = "MIICgTCCAWmgAwIBAgIBBDANBgkqhkiG9w0BAQsFADAgMR4wHAYDVQQDDBVLTEYgVGVzdCBJbnRlcm1lZGlhdGUwHhcNMjYxMTIxMDYxOTUxWhcNNDMwNDI2MDYxOTUxWjATMREwDwYDVQQDDAhrbGYudGVzdDBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABABXKWpQwSOh1AK0JU7Gh3aNOWkZAtAJSsLvjcNYnhl06zOgUuxOxgA3A+7tYnAhnd1883Mc8Rwpd6BrdYeJcSajgZ0wgZowDAYDVR0TAQH/BAIwADAOBgNVHQ8BAf8EBAMCB4AwEwYDVR0lBAwwCgYIKwYBBQUHAwEwJQYDVR0RBB4wHIIIa2xmLnRlc3SCCioua2xmLnRlc3SHBH8AAAEwHQYDVR0OBBYEFEkVUz4TPAzhliAhESAxah5m5n53MB8GA1UdIwQYMBaAFC2ZBW9P5Hoafx0zp393vyREel7sMA0GCSqGSIb3DQEBCwUAA4IBAQChWF0mwqpsHlkWi8LqTtX2VKx9QZoh45yJktCjlwXjp7rLK8qatcUFILGjy9+8KwLkKL6ooAirPfTOiJ8rJp/ipOVvGqJlko11gi/uNSOnmUEzpcA/WDTdzx7SaLQUdvoBYWRAmSh0ESY4nAWhOLzUO0izsCdc2wF/lMzXFJ5cj4H2gWsSehbjKDlTbi89fQ+ds8QwB+OUO2Usg9CWAu8uHprsyySlHY6NWP6XCL1pksZLPTKIHw+ykETFZ4FF0Ns8GD5CnBk35lFjvBVy3akKc5Rp2VNICkdw8hUDkSWXgUNhppDryIWtSX8Y9yVt/df/dC5HOysecpePpbr2azkz"
  private let intermediate = "MIICjDCCAhOgAwIBAgIBAjAKBggqhkjOPQQDAzAYMRYwFAYDVQQDDA1LTEYgVGVzdCBSb290MB4XDTI2MTEyMTA2MTk1MVoXDTQ2MDEyMDA2MTk1MVowIDEeMBwGA1UEAwwVS0xGIFRlc3QgSW50ZXJtZWRpYXRlMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAsMtBOTuYWxje2swkA1jOuTZu0dpHIxvrAzxPldUiu8o1DdpAbZIb7kDbnXyYUziLvjl+KJCG8FDNKlsZTWIluYho7rv9LbWkwQ0XP7UjI4QAW40Uk0OZVJuqP5BXYdZw+j0STp04uuz5ppCLdwM4DZanFv9SnYRaQqHfc6LSjFmxFbQPYSPLvZ/myL2kwhhyuDc75nPsMlTfdf44LVy8s0PUnNcwHvpXbAw0FgSoOpqAems0O782te8A0f/fbDwWlB3/FjE3nYEEsRtLfuk4qjJLKKLYPMVdGzoXl0jpyrNP41rmrohCuYwsYV4+QIxBYRjsdeI7t9MjQ9QwRwnpSQIDAQABo3sweTASBgNVHRMBAf8ECDAGAQH/AgEAMA4GA1UdDwEB/wQEAwICBDATBgNVHSUEDDAKBggrBgEFBQcDATAdBgNVHQ4EFgQULZkFb0/kehp/HTOnf3e/JER6XuwwHwYDVR0jBBgwFoAUAr3SU7wF7f2cg7jI/XYJ0O1Boq8wCgYIKoZIzj0EAwMDZwAwZAIwLbk+lutjcU0xjd8iTOuh9mmWQSI3kiQKZrBwYogfdSOYwGNgYM0E3jtnL3OXgdvWAjADTi5IBvTzvn3FXfE8IfCQg2jWrk/XHOwb1i1zE2qv/4VGyFDQlcr8kFFyrMrI95k="
  private let qemuMLLeaf = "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"
  private let root = "MIIBnjCCASSgAwIBAgIBATAKBggqhkjOPQQDAzAYMRYwFAYDVQQDDA1LTEYgVGVzdCBSb290MB4XDTI2MTEyMTA2MTk1MVoXDTQ2MTExNjA2MTk1MVowGDEWMBQGA1UEAwwNS0xGIFRlc3QgUm9vdDB2MBAGByqGSM49AgEGBSuBBAAiA2IABL3DWIyn33NivBeFFKaniEl5j1ge6hfaRSsPgWeRvp7xjzkBTQ3zBM6opCEnMcGpy47SBHoD05E7FrOxvZw116xUi+m/moH7WIOJ04o3Wj7fazPbbYzQ5dDAHcZKrCBQ6qNCMEAwDwYDVR0TAQH/BAUwAwEB/zAOBgNVHQ8BAf8EBAMCAQYwHQYDVR0OBBYEFAK90lO8Be39nIO4yP12CdDtQaKvMAoGCCqGSM49BAMDA2gAMGUCMBR2zKyDpqIl716zGs808fx9yksFCCV3/VVGHnNK0dLXmjKPahcwMrZsXK3sMjHDFgIxANbTY8lgFOCoIAJvkAMZnFfr+wRovyMHtuARdi81WEk3uE8AtawY2RlqliAdI/otKA=="

  private func der(_ text: String) -> [UInt8] {
    let input = Array(text.utf8)
    var output = [UInt8](repeating: 0, count: input.count)
    var used = 0
    input.withUnsafeBytes { bytes in
      output.withUnsafeMutableBytes { destination in
        used = decodeCanonicalBase64(bytes, range: 0..<bytes.count, into: destination) ?? 0
      }
    }
    return Array(output.prefix(used))
  }


  private func algorithmChainCertificates() -> [[UInt8]]? {
    guard let root = Bundle.module.resourceURL,
      let data = try? Data(contentsOf: root.appendingPathComponent("Fixtures/AlgorithmChain.json")),
      let object = try? JSONSerialization.jsonObject(with: data),
      let dictionary = object as? [String: Any],
      let encoded = dictionary["ed25519"] as? [String]
    else { return nil }
    var certificates = [[UInt8]]()
    for item in encoded {
      guard let der = Data(base64Encoded: item) else { return nil }
      certificates.append(Array(der))
    }
    return certificates
  }

  private func certificate(_ text: String) -> ([UInt8], X509Certificate?) {
    let bytes = der(text)
    return (bytes, bytes.withUnsafeBytes(X509Certificate.init))
  }

  func testRealCertificateAlgorithmsMatchTIRProfile() {
    let (leafBytes, leafCertificate) = certificate(leaf)
    XCTAssertNotNil(leafCertificate)
    leafBytes.withUnsafeBytes { raw in
      guard let certificate = leafCertificate else { return XCTFail() }
      guard case .rsaPSS(.sha256)? = chainSignatureAlgorithm(raw, encoded: certificate.signatureAlgorithm)
      else { return XCTFail("leaf signature algorithm") }
      guard case .ed25519? = chainPublicKey(raw, certificate: certificate)
      else { return XCTFail("leaf public key") }
    }

    let (pkcsBytes, pkcsCertificate) = certificate(leafPKCS1)
    pkcsBytes.withUnsafeBytes { raw in
      guard let certificate = pkcsCertificate else { return XCTFail() }
      guard case .rsaPKCS1(.sha256)? = chainSignatureAlgorithm(raw, encoded: certificate.signatureAlgorithm)
      else { return XCTFail("PKCS1 signature algorithm") }
      guard case .ecdsaP256? = chainPublicKey(raw, certificate: certificate)
      else { return XCTFail("P-256 public key") }
    }

    let (intermediateBytes, intermediateCertificate) = certificate(intermediate)
    intermediateBytes.withUnsafeBytes { raw in
      guard let certificate = intermediateCertificate else { return XCTFail() }
      guard case .ecdsa(.sha384)? = chainSignatureAlgorithm(raw, encoded: certificate.signatureAlgorithm)
      else { return XCTFail("intermediate signature algorithm") }
      guard case .rsa(let bits, _, _)? = chainPublicKey(raw, certificate: certificate), bits == 2048
      else { return XCTFail("RSA public key") }
    }

    let (rootBytes, rootCertificate) = certificate(root)
    rootBytes.withUnsafeBytes { raw in
      guard let certificate = rootCertificate else { return XCTFail() }
      guard case .ecdsa(.sha384)? = chainSignatureAlgorithm(raw, encoded: certificate.signatureAlgorithm)
      else { return XCTFail("root signature algorithm") }
      guard case .ecdsaP384? = chainPublicKey(raw, certificate: certificate)
      else { return XCTFail("P-384 public key") }
    }
  }


  func testRejectsExplicitDefaultRSAPSSTrailerField() {
    let (bytes, certificate) = certificate(leaf)
    bytes.withUnsafeBytes { raw in
      guard let certificate else { return XCTFail() }
      var algorithm = Array(bytes[certificate.signatureAlgorithm])
      algorithm.withUnsafeBytes {
        guard case .rsaPSS(.sha256)? = chainSignatureAlgorithm($0, encoded: 0..<$0.count)
        else { return XCTFail("unmutated RSA-PSS algorithm") }
      }
      algorithm[1] += 5
      algorithm[14] += 5
      algorithm += [0xa3, 0x03, 0x02, 0x01, 0x01]
      algorithm.withUnsafeBytes {
        XCTAssertNil(chainSignatureAlgorithm($0, encoded: 0..<$0.count))
      }
    }
  }

  func testMLDSAPublicKeyAndIssuerCompatibility() {
    let (bytes, certificate) = certificate(qemuMLLeaf)
    bytes.withUnsafeBytes { raw in
      guard let certificate else { return XCTFail() }
      guard case .mldsa65? = chainPublicKey(raw, certificate: certificate)
      else { return XCTFail("ML-DSA public key") }
      XCTAssertTrue(chainLeafKeyMatches(.mldsa65, key: .mldsa65(0..<1952)))
      XCTAssertFalse(chainLeafKeyMatches(.mldsa65, key: .ed25519(0..<32)))
      XCTAssertTrue(chainProfileAllows(signature: .mldsa65, issuerKey: .mldsa65(0..<1952)))
      XCTAssertFalse(chainProfileAllows(signature: .mldsa65, issuerKey: .ed25519(0..<32)))
      XCTAssertTrue(chainProfileAllows(signature: .ecdsa(.sha256), issuerKey: .ecdsaP384(0..<97)))
      XCTAssertFalse(chainProfileAllows(signature: .rsaPSS(.sha256), issuerKey: .ecdsaP256(0..<65)))
      for bits in [2048, 8192] {
        XCTAssertTrue(chainProfileAllows(
          signature: .rsaPKCS1(.sha256), issuerKey: .rsa(modulusBits: bits, exponent: 0..<1, modulus: 0..<1)))
        XCTAssertTrue(chainProfileAllows(
          signature: .rsaPSS(.sha256), issuerKey: .rsa(modulusBits: bits, exponent: 0..<1, modulus: 0..<1)))
      }
      for bits in [2047, 8193] {
        XCTAssertFalse(chainProfileAllows(
          signature: .rsaPKCS1(.sha256), issuerKey: .rsa(modulusBits: bits, exponent: 0..<1, modulus: 0..<1)))
        XCTAssertFalse(chainProfileAllows(
          signature: .rsaPSS(.sha256), issuerKey: .rsa(modulusBits: bits, exponent: 0..<1, modulus: 0..<1)))
      }
    }
  }

  func testMLDSAAndParameterRules() {
    var mldsa: [UInt8] = [0x30, 0x0b, 0x06, 0x09,
      0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x03, 0x12]
    mldsa.withUnsafeBytes {
      guard case .mldsa65? = chainSignatureAlgorithm($0, encoded: 0..<$0.count)
      else { return XCTFail("ML-DSA-65 algorithm") }
    }
    mldsa[1] += 2
    mldsa += [0x05, 0x00]
    mldsa.withUnsafeBytes {
      XCTAssertNil(chainSignatureAlgorithm($0, encoded: 0..<$0.count))
    }
  }

  func testDeepAlgorithmChainParsesRSAPSSSHA512PKCS1SHA256AndP256ECDSA() throws {
    let certificates = try XCTUnwrap(algorithmChainCertificates())
    XCTAssertEqual(certificates.count, 4)
    try certificates.enumerated().forEach { index, bytes in
      let certificate = try XCTUnwrap(bytes.withUnsafeBytes { X509Certificate($0) })
      bytes.withUnsafeBytes { raw in
        let signature = chainSignatureAlgorithm(raw, encoded: certificate.signatureAlgorithm)
        let key = chainPublicKey(raw, certificate: certificate)
        switch index {
        case 0:
          guard case .rsaPKCS1(.sha256)? = signature else { return XCTFail("leaf signature algorithm") }
          guard case .ed25519? = key else { return XCTFail("leaf public key") }
        case 1:
          guard case .rsaPSS(.sha512)? = signature else { return XCTFail("rsa2 signature algorithm") }
          guard case .rsa? = key else { return XCTFail("rsa2 public key") }
        case 2:
          guard case .ecdsa(.sha384)? = signature else { return XCTFail("rsa1 signature algorithm") }
          guard case .rsa? = key else { return XCTFail("rsa1 public key") }
        case 3:
          guard case .ecdsa(.sha384)? = signature else { return XCTFail("root signature algorithm") }
          guard case .ecdsaP256? = key else { return XCTFail("root public key") }
        default:
          XCTFail("unexpected certificate")
        }
      }
    }
  }
}
