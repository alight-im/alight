import Foundation
import XCTest
@testable import TarwinLoader

private func hexadecimalBytes(_ text: String) -> [UInt8] {
  let digits = Array(text.utf8.filter { $0 != 10 && $0 != 13 && $0 != 32 })
  guard digits.count % 2 == 0 else { return [] }
  func value(_ digit: UInt8) -> UInt8? {
    switch digit {
    case 48...57: return digit - 48
    case 97...102: return digit - 87
    case 65...70: return digit - 55
    default: return nil
    }
  }
  var output = [UInt8]()
  output.reserveCapacity(digits.count / 2)
  for index in stride(from: 0, to: digits.count, by: 2) {
    guard let high = value(digits[index]), let low = value(digits[index + 1]) else { return [] }
    output.append(high << 4 | low)
  }
  return output
}

private func digestBytes(_ kind: ChainDigest, _ input: [UInt8]) -> [UInt8] {
  var stream = RSADigestStream(kind)
  input.withUnsafeBytes { bytes in
    stream.put(UnsafeRawBufferPointer(bytes))
  }
  let digest = stream.finish()
  var output = [UInt8]()
  output.reserveCapacity(digest.count)
  for index in 0..<digest.count { output.append(digest.bytes[index]) }
  return output
}

private func inlineBytes(_ inline: InlineArray<1024, UInt8>, count: Int) -> [UInt8] {
  var output = [UInt8]()
  output.reserveCapacity(count)
  for index in 0..<count { output.append(inline[index]) }
  return output
}

private struct RSAVectorCase {
  let digest: ChainDigest
  let pss: Bool
  let signatureHex: String
  let encodedHex: String
}

final class CertificatePrimitiveParityTests: XCTestCase {
  private let rsaMessage = hexadecimalBytes("54617277696e20525341206365727469666963617465207072696d69746976652070617269747900ff016d657373616765206163726f73732070616464696e67206d6f6465730a")
  private let rsaModulus = hexadecimalBytes("ddb1d2d42be0149b6091fdb6a876d93161c7b9bf9c6cd057c810454046db99a4ac64b2db65b6a30f498c5fdb444daa422bc79aef6d91f83ac4ebaa733958dd9daa9539fc9bce2978c18797c957ba2af0fa8153b018fdf666fb62dc9a5eb95fc706ef422ee10a08428083c9f43273ceee46809147bf8c87a33233ff1a709fb94bb2161d016dd32836019021a25200dd81bb82f6e84368e034b098ad3e337551c2309d1a167ef19dac4a33f15d84530083fd0bcaa5d6a25861dc4a6bc416231863a3e9275f619c648070dee8e7719b9c3812e1e81350f8f9c7ab81948419f65eb74afb2bac3819cb5650045219db03dcdfc91e8f8893e806d546c7ba05d7874947")
  private let rsaExponent = hexadecimalBytes("010001")


  private func algorithmChainCertificates() -> [[UInt8]]? {
    guard let root = Bundle.module.resourceURL,
      let data = try? Data(contentsOf: root.appendingPathComponent("Fixtures/AlgorithmChain.json")),
      let object = try? JSONSerialization.jsonObject(with: data),
      let dictionary = object as? [String: Any],
      let encoded = dictionary["ed25519"] as? [String]
    else { return nil }
    var certificates = [[UInt8]]()
    certificates.reserveCapacity(encoded.count)
    for item in encoded {
      guard let der = Data(base64Encoded: item) else { return nil }
      certificates.append(Array(der))
    }
    return certificates
  }

  private let rsaVectors = [
    RSAVectorCase(
      digest: .sha256, pss: false,
      signatureHex: "4ffb25ddfe4a0c2988d607ca2a33597041ccf30e25638ace2e64d82fa78e171a620e733acd8d1d42298e9c4a94df41ddd598d747cf53d1b9156bb302ad595530ddf9c056d5f9fe7b9a4634bb1e065d5145efd19b1e3342e9f54c3bc7d3b8afa461f42009fb272559d25b2e9434faaf5bcdcfebcb254ebbdebee0b4786918458d3c892b54bbdd359578af548b0e5fa6834a228911285b649e6e9d66deae91361dbdefd7e8dca5bee667be87f83c03925590f4f6042cf7c235e82034f2d14ca34bc277dccb930a6c5f058057e3d8b7d9c9b162bcb8c4e94ab959b5ad9c42a5237199bf74ab675c62bafdc5a6741ba4ac86eede2172439eee28478daa6c5122d5ab",
      encodedHex: "0001ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff003031300d060960864801650304020105000420ee562c85a2c2e4e10c409cf972454b8de66943e45a1495d30fbdb7a535caeaaa"),
    RSAVectorCase(
      digest: .sha256, pss: true,
      signatureHex: "36855aaae116ef4969201cdea8168744ab90466060a42c9e60a38fe40f719298c306ca3dd0d8edc63979bf78aeb8a378ec039429c76df0444d38426936485e6b30958d2751e6099ecc29ce058d9b1a61c92e758d148e016ee54cbbc4ad35bbb29aa25f8ca94e1f9e0241437bd39440fc7b4f326ffd6c047151956924b37099a1eadbfccfa6e7887e480c2ae47bce99f8031c920b9e5bf84a93163f81c5b2bf7f42c5849d196f005d94a4f9d978c6e9b799ae1a6c8de5f046d02af42944cad778dafff6db4445c50fd7c56fc3a4905d4211d57c3943ae18b1166877273313b7854bda0af60e2ddc35faba9b4d907fdc2651408c5490c4521c59c848569e182b67",
      encodedHex: "00199c3a9c8a14a971ebe0b18b6fe7eb1febf85a8749b1a3125f46e6a0a5dfe53ea065cfb60793a459464a0c823ecbd712cf6c4b331164537b76888273e08940276808f7fea39c19ec26e987fda507c5370c8a295d291ffa1125f6fc9c791f3b534c9fecec8771f39ae709a234195affad4acc7b82396ab09a37604e28db24b42df00f35d9789b85fe36a2168b78fbfa611fa7dd79f939c3442fbced3833e7dcb75ad7a86f18208806942ad465efcd9de9c803b8a6aa84de30cb003a9634ca769d83858e7ec308123000dad897d12e502e3288daea4fef0e1805e5d45d0167c36a12435cf2f121ad43d683ed12c6817f811dc1c0e095d09fad440c27a1fe34bc"),
    RSAVectorCase(
      digest: .sha384, pss: false,
      signatureHex: "5a9cbc15d578d8d4cbf16ca84b2551049ccb2ff4bbbddea1145d90cb344a189211431ab3337d665a551e816d4a4a7e7f240f5b0501c5cf1569661b52166c0bf33f5f72a6a94c171bc9745aefd99ec928b39172f9643f5340479c917f5b92c0c820adeb9b0aa8c560c92bfb7eb9cd11b612421c8b44b7a404008d1144d45b4b02913b0563a72492bdb5fc8b016d1b7dbbfaf34131f6afa3bc71b5aaff9fd53f5b9aa5220325da710019274b368fad21943bfb6f8f960d4ec0bc4bb8b750ab9430b33b76cebd25ada2e9ef2126de3c63079be6bc32faeba76d02628929322a47076bee49c921924a211033f8706e066ca367838929f9f678abdf7d33d83b4fe3a5",
      encodedHex: "0001ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff003041300d060960864801650304020205000430e641568020e8ca111daf5b42ef4555bd2ae601edf5c4208afbc0fa239366b15e3bbf86e6ff552d36c4eb9a268a8bcf88"),
    RSAVectorCase(
      digest: .sha384, pss: true,
      signatureHex: "58298512203a64c7a3bdcb1ba594b56009ede312c9859e2268dcc8cafc68b19fd341180fd7f50dda30fbcff7ae3168a6c706ef2bf46d1f65c064612c44cb9debb1d83b3b0b8c046075c1639a6402cf006acd831d05021f1728028d0ee0ecc8f78eb58ff81a063bb53b9574ce3b5b7dd7b6948b4dd39114db0a46146855ac68af9d757b7b07cb2d82d13d0c03ce1ec25cb39bafdcb996c5c828b606290958d43d75727bb8570eb38cdbca03d20e5604ba876425d10fd920d939279a7ff10ff4b6acf48202468c77f8c5338a4c6cf6b5d946a900381f06b911b2736149d908e9a03dbf8c256db5e6f061cd388710178921cf0a01db04672507ea6f5cc1b07e9f48",
      encodedHex: "6ea8ce3efaf9bc4fb7711dce9d548502c112acc22a584a5aa310482501417b553bfcbe615c3eb900ec9ff912ad2b1eb4272e0e1f362e7dca0182192b573a59e6dca8aafacf2df8e0afce12aec37d64934c4007e8a11de5413aa23facb520372b838ff84fc5082e8bd1e29af628e20a12c66f5abd06602a9c72af396e7cb364d59b8f91f368c28d717c391a222248239d95407dccd3744f6e390d97489a8a622ce68545ddc67040b559118a8d808144b04101a348fd3630f07978f6096fcf684914eafba4dbddf7610a50c40c67b95a2f53550da7247db6f8c6a18ba8ba23235b0fed028c0b23dc77798b76f85145d7f92a5591739f66f32cb77f47af2add66bc"),
    RSAVectorCase(
      digest: .sha512, pss: false,
      signatureHex: "4bbe7dc1fc93cf8d66d8d3dd862e49fddda6aad9b54da1c6ee93c540f95eb5bb8981fea13a569cbc50db181a52a0a1adc9d64c048d812f514873a0413a7857c0c8fc86091fedbffd12317aee604287ad0f83a440bfdef5eafade95db6ed9b48e4e2f14d8e3da1daa64573fdc16fb508c77695c0c629bd07ea0a7168941ea733e5198386524d9ea00c0997e320b9757ea32e9b92dab247f3c89695d85c8872b5df9c456216a90472af3e6fe2fa40434c2ac0a545ac80329a576cf7eec1c87094923aeee02b4ee8b394765385c5bfa3698d3d7c66b6a46be13b3740c0225ac77704ebd1c99047550376aa6674d2933262413e7a3b0ab899e3d75f39abb7d550b52",
      encodedHex: "0001ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff003051300d060960864801650304020305000440dfcd59fbf08930b661039c4f01d5aed3d8bc1e3058ffeb99ed144c28c03049cc5c559872737793c8cd0f0c12b8afe0dca0a1c0927bf3f9f6b7879f2c3a51f8e8"),
    RSAVectorCase(
      digest: .sha512, pss: true,
      signatureHex: "03939aa8bfd8c7bc97b874aebfd4155a60a8ff29427f07ea55df66105c3e07a04c7000cc25828595f664fc149c92a189594bf109fba21b882df558a84eae2f359d9eb83848fff1177ea45ceffb7cfaa802e06dade9d382b9c8047533735bc273384bac7895c2f366591b76b8248dc0121d5d4e060c7f10550eeeb9555c93aa98b6514a4033165140cdd38cec32d6a2721c0e71d27378bd5d8726e06a45f78420fa90269b7a8b7e3cd95538aea696e6fc81bdb70ed504bf1475667ccef591ad679216f9f334ed7996f79bfa826a6c327607dcff295c4eba223c967dbd2cedaf25239838a784775bebd7bb57ac718cf1105636ac1c6cee4fbf45e9a5b0c968f152",
      encodedHex: "2c09f9eb193c053d3b5c5275564fcb078e695dfb53ca8aa7e7c20a411aaf9f53b6983877a2d97f4ff122b9e5a2524579d9e58733361d7a216fb4bc3d355099108c21bfd392d56f805b9e61e7857906ab8a6e8f31108c66b91f470844ab882ca781a08b9e26e41cd3b8b2193024e62722d7e48fb04cc12c1a608106ebe1536bd4b083cdf00127e1252d7a2c8067bb93dbc87700fc20721fdacc83ba41ce702c1dbfcedc86978d6e105cd17567b5fb6f4616ec671c609310ea71e664caf360e7513f291767c320101e20dd6f96208cebaabf24a52f4dd806b5d59f21ecf41ea700572098a8c971fa7f54ca042f07356da2d7b4efe3a5aaab9840dd4a97e8853ebc"),
  ]

  func testSHA256SHA384AndSHA512MatchFIPSKnownAnswersAcrossBlockBoundaries() {
    let short = Array("abc".utf8)
    XCTAssertEqual(
      digestBytes(.sha256, short),
      hexadecimalBytes("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
    XCTAssertEqual(
      digestBytes(.sha384, short),
      hexadecimalBytes(
        "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed"
          + "8086072ba1e7cc2358baeca134c825a7"))
    XCTAssertEqual(
      digestBytes(.sha512, short),
      hexadecimalBytes(
        "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a"
          + "2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"))

    let long = Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)
    XCTAssertEqual(
      digestBytes(.sha256, long),
      hexadecimalBytes("248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"))
    XCTAssertEqual(
      digestBytes(.sha384, long),
      hexadecimalBytes(
        "3391fdddfc8dc7393707a65b1b4709397cf8b1d162af05abfe8f450de5f36bc6"
          + "b0455a8520bc4e6f5fe95b1fe3c8452b"))
    XCTAssertEqual(
      digestBytes(.sha512, long),
      hexadecimalBytes(
        "204a8fc6dda82f0a0ced7beb8e08a41657c16ef468b228a8279be331a703c335"
          + "96fd15c13b1b07f9aa1d3bea57789ca031ad85c7a71dd70354ec631238ca3445"))
  }

  private func rsaPaddingValid(
    _ vector: RSAVectorCase, digest: ChainDigest? = nil, signature: [UInt8]? = nil,
    encodedOverride: InlineArray<1024, UInt8>? = nil
  ) -> Bool {
    let signatureBytes = signature ?? hexadecimalBytes(vector.signatureHex)
    return rsaModulus.withUnsafeBytes { modulus in
      rsaExponent.withUnsafeBytes { exponent in
        rsaMessage.withUnsafeBytes { message in
          signatureBytes.withUnsafeBytes { signatureRaw in
            let recovered: InlineArray<1024, UInt8>?
            if let encodedOverride {
              recovered = encodedOverride
            } else {
              recovered = rsaPublicValue(
                modulusBytes: modulus, exponentBytes: exponent, signature: signatureRaw)
            }
            guard let encoded = recovered else { return false }
            let kind = digest ?? vector.digest
            if vector.pss {
              return verifyRSAPSS(
                kind, encoded: encoded, byteCount: signatureRaw.count,
                modulusBits: 2048, message: message)
            }
            return verifyRSAPKCS1(
              kind, encoded: encoded, byteCount: signatureRaw.count,
              message: message)
          }
        }
      }
    }
  }

  func testRSAPublicRecoveryAndPaddingMatchOpenSSLForEveryAdmittedCombination() {
    XCTAssertEqual(rsaModulus.count, 256)
    for vector in rsaVectors {
      let signature = hexadecimalBytes(vector.signatureHex)
      let expectedEncoded = hexadecimalBytes(vector.encodedHex)
      rsaModulus.withUnsafeBytes { modulus in
        rsaExponent.withUnsafeBytes { exponent in
          signature.withUnsafeBytes { signatureRaw in
            guard let recovered = rsaPublicValue(
              modulusBytes: modulus,
              exponentBytes: exponent,
              signature: signatureRaw)
            else {
              XCTFail("OpenSSL-generated RSA signature was not accepted as public-key input")
              return
            }
            XCTAssertEqual(inlineBytes(recovered, count: signature.count), expectedEncoded)
          }
        }
      }
      XCTAssertTrue(rsaPaddingValid(vector))

      var wrongDigest: ChainDigest
      switch vector.digest {
      case .sha256: wrongDigest = .sha384
      case .sha384: wrongDigest = .sha512
      case .sha512: wrongDigest = .sha256
      }
      XCTAssertFalse(rsaPaddingValid(vector, digest: wrongDigest))

      var corrupted = signature
      corrupted[corrupted.count - 1] ^= 1
      XCTAssertFalse(rsaPaddingValid(vector, signature: corrupted))
      XCTAssertFalse(rsaPaddingValid(vector, signature: Array(signature.dropLast())))
    }
  }

  func testMalformedRSAPaddingBytesAreRefusedAfterPublicRecovery() {
    for vector in rsaVectors {
      let signature = hexadecimalBytes(vector.signatureHex)
      rsaModulus.withUnsafeBytes { modulus in
        rsaExponent.withUnsafeBytes { exponent in
          signature.withUnsafeBytes { signatureRaw in
            guard let encoded = rsaPublicValue(
              modulusBytes: modulus,
              exponentBytes: exponent,
              signature: signatureRaw)
            else {
              XCTFail("vector recovery failed")
              return
            }
            var damaged = encoded
            if vector.pss {
              damaged[vector.digest.byteCount] ^= 1
              damaged[signature.count - 1] = 0
            } else {
              damaged[2] = 0
              damaged[signature.count - vector.digest.byteCount - 1] ^= 1
            }
            XCTAssertFalse(rsaPaddingValid(vector, encodedOverride: damaged))
          }
        }
      }
    }
  }
  func testECDSAP256VerificationRejectsWrongDigestOffCurveKeysAndMalformedScalars() throws {
    let certificates = try XCTUnwrap(algorithmChainCertificates())
    let root = try XCTUnwrap(certificates.last)
    let certificate = try XCTUnwrap(root.withUnsafeBytes { X509Certificate($0) })

    func verify(_ certificateBytes: [UInt8], kind: ChainDigest) -> Bool {
      certificateBytes.withUnsafeBytes { der in
        verifyECDSACertificateSignature(
          kind: kind, p384: false, issuerCertificate: der,
          publicKeyRange: certificate.publicKey,
          message: UnsafeRawBufferPointer(rebasing: der[certificate.tbs]),
          signature: UnsafeRawBufferPointer(rebasing: der[certificate.signature]))
      }
    }

    XCTAssertTrue(verify(root, kind: .sha384))
    XCTAssertFalse(verify(root, kind: .sha256))
    XCTAssertFalse(verify(root, kind: .sha512))

    var offCurve = root
    offCurve[certificate.publicKey.upperBound - 1] ^= 1
    XCTAssertFalse(verify(offCurve, kind: .sha384))

    let malformedScalar = [UInt8](arrayLiteral: 0x30, 0x06, 0x02, 0x01, 0x00, 0x02, 0x01, 0x01)
    XCTAssertFalse(malformedScalar.withUnsafeBytes { signature in
      root.withUnsafeBytes { der in
        verifyECDSACertificateSignature(
          kind: .sha384, p384: false, issuerCertificate: der,
          publicKeyRange: certificate.publicKey,
          message: UnsafeRawBufferPointer(rebasing: der[certificate.tbs]),
          signature: signature)
      }
    })
  }

}
