import Foundation
import KCore
import Tarboot
import TarwinLoader
@testable import TarwinW0Verify
import XCTest

private struct TestSource: ByteSource {
  let bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

final class CertificateVerificationTests: XCTestCase {
  func testVerifiesRealQEMUCertificateChain() throws {
    let root = try XCTUnwrap(Bundle.module.resourceURL)
    let archiveData = try Data(contentsOf: root.appendingPathComponent("SignedAArch64/BOOT.TIR"))
    let archiveBytes = [UInt8](archiveData)
    let member = findBootMember(
      TestSource(bytes: archiveBytes), name: TestSource(bytes: Array("kernel".utf8)))
    XCTAssertTrue(member.validArchive)
    XCTAssertTrue(member.found)
    XCTAssertEqual(member.compression, 0)
    let kernel = archiveData[Int(member.offset)..<Int(member.offset + member.size)]
    var hashes = [BlakeCv](repeating: .init(w0: 0, w1: 0, w2: 0, w3: 0,
      w4: 0, w5: 0, w6: 0, w7: 0), count: 54)
    var polynomials = [Int32](repeating: 0, count: 2048)
    try kernel.withUnsafeBytes { file in
      let image = try XCTUnwrap(hashes.withUnsafeMutableBufferPointer {
        inspectW0SigningCandidate(
          file, machine: 183, train: (26, 11, 1), tir: (26, 11, 2),
          addressLimit: 1 << 32, scratch: $0)
      })
      let signatureRange = try XCTUnwrap(image.notes.signature)
      let signature = UnsafeRawBufferPointer(rebasing: file[signatureRange])
      let envelope = try XCTUnwrap(HybridEnvelope(signature, descriptor: 0..<signature.count))
      let chain = UnsafeRawBufferPointer(rebasing: signature[envelope.chain])
      var edSubject = [UInt8](repeating: 0, count: chain.count)
      var mlSubject = [UInt8](repeating: 0, count: chain.count)
      var workA = [UInt8](repeating: 0, count: chain.count)
      var workB = [UInt8](repeating: 0, count: chain.count)
      var calls = 0
      let valid = edSubject.withUnsafeMutableBytes { ed in
        mlSubject.withUnsafeMutableBytes { ml in
          workA.withUnsafeMutableBytes { a in
            workB.withUnsafeMutableBytes { b in
              polynomials.withUnsafeMutableBufferPointer { work in
                validateCertificateChainSignatures(
                  chain, ed25519LeafSubject: ed, mldsa65LeafSubject: ml,
                  workA: a, workB: b,
                  limitLeafValidityTo182Days: true
                ) { obligation in
                  calls += 1
                  return verifyCertificateSignature(obligation, work: work)
                }
              }
            }
          }
        }
      }
      XCTAssertTrue(valid)
      XCTAssertEqual(calls, 4)
    }
  }

  func testRSADigestsMatchKnownVectors() {
    for kind in [ChainDigest.sha256, .sha384, .sha512] {
      var stream = RSADigestStream(kind)
      for byte in Array("abc".utf8) { stream.put(byte) }
      let digest = stream.finish()
      var hex = ""
      for i in 0..<digest.count { hex += String(format: "%02x", digest.bytes[i]) }
      switch kind {
      case .sha256:
        XCTAssertEqual(hex, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
      case .sha384:
        XCTAssertEqual(hex, "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7")
      case .sha512:
        XCTAssertEqual(hex, "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f")
      }
    }
  }


  func testRSAPublicValueExponentAndInputValidation() {
    func value(_ modulus: [UInt8], _ exponent: [UInt8], _ signature: [UInt8]) -> UInt8? {
      modulus.withUnsafeBytes { n in
        exponent.withUnsafeBytes { e in
          signature.withUnsafeBytes { s in
            rsaPublicValue(modulusBytes: n, exponentBytes: e, signature: s)?[0]
          }
        }
      }
    }
    XCTAssertEqual(value([33], [3], [2]), 8)
    XCTAssertEqual(value([33], [1, 0, 0, 0, 1], [2]), 29)
    XCTAssertNil(value([33], [1, 0, 0, 0, 0, 1], [2]))
    XCTAssertNil(value([33], [1], [2]))
    XCTAssertNil(value([33], [4], [2]))
    XCTAssertNil(value([34], [3], [2]))
    XCTAssertNil(value([33], [3], [33]))
    XCTAssertNil(value([33], [3], [2, 0]))
  }


  func testVerifiesRSAIssuerCertificateChain() throws {
    let root = try XCTUnwrap(Bundle.module.resourceURL)
    let chainData = try Data(contentsOf: root.appendingPathComponent("RSAChain.json"))
    let bytes = [UInt8](chainData)
    var edSubject = [UInt8](repeating: 0, count: bytes.count)
    var mlSubject = [UInt8](repeating: 0, count: bytes.count)
    var workA = [UInt8](repeating: 0, count: bytes.count)
    var workB = [UInt8](repeating: 0, count: bytes.count)
    var polynomials = [Int32](repeating: 0, count: 2048)
    var calls = 0
    let valid = bytes.withUnsafeBytes { chain in
      edSubject.withUnsafeMutableBytes { ed in
        mlSubject.withUnsafeMutableBytes { ml in
          workA.withUnsafeMutableBytes { a in
            workB.withUnsafeMutableBytes { b in
              polynomials.withUnsafeMutableBufferPointer { work in
                validateCertificateChainSignatures(
                  chain, ed25519LeafSubject: ed, mldsa65LeafSubject: ml,
                  workA: a, workB: b, at: 1_796_034_354,
                  limitLeafValidityTo182Days: false
                ) { obligation in
                  calls += 1
                  return verifyCertificateSignature(obligation, work: work)
                }
              }
            }
          }
        }
      }
    }
    XCTAssertTrue(valid)
    XCTAssertEqual(calls, 4)
  }


  func testVerifiesAllAcceptedRSAVariants() throws {
    let root = try XCTUnwrap(Bundle.module.resourceURL)
    let matrixData = try Data(contentsOf: root.appendingPathComponent("RSAMatrix.json"))
    let matrix = try XCTUnwrap(JSONSerialization.jsonObject(with: matrixData) as? [String: Any])
    for name in [
      "pkcs1-sha256", "pkcs1-sha384", "pkcs1-sha512",
      "pss-sha256", "pss-sha384", "pss-sha512",
    ] {
      let object = try XCTUnwrap(matrix[name], name)
      let chainData = try JSONSerialization.data(
        withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
      let bytes = [UInt8](chainData)
      var edSubject = [UInt8](repeating: 0, count: bytes.count)
      var mlSubject = [UInt8](repeating: 0, count: bytes.count)
      var workA = [UInt8](repeating: 0, count: bytes.count)
      var workB = [UInt8](repeating: 0, count: bytes.count)
      var polynomials = [Int32](repeating: 0, count: 2048)
      var calls = 0
      let valid = bytes.withUnsafeBytes { chain in
        edSubject.withUnsafeMutableBytes { ed in
          mlSubject.withUnsafeMutableBytes { ml in
            workA.withUnsafeMutableBytes { a in
              workB.withUnsafeMutableBytes { b in
                polynomials.withUnsafeMutableBufferPointer { work in
                  validateCertificateChainSignatures(
                    chain, ed25519LeafSubject: ed, mldsa65LeafSubject: ml,
                    workA: a, workB: b, at: 1_796_034_610,
                    limitLeafValidityTo182Days: false
                  ) { obligation in
                    calls += 1
                    return verifyCertificateSignature(obligation, work: work)
                  }
                }
              }
            }
          }
        }
      }
      XCTAssertTrue(valid, name)
      XCTAssertEqual(calls, 4, name)
    }
  }


  func testRSAPKCS1PaddingRejectsMalformedEncodings() throws {
    func hexBytes(_ text: String) -> [UInt8] {
      var result: [UInt8] = []
      var index = text.startIndex
      while index < text.endIndex {
        let next = text.index(index, offsetBy: 2)
        result.append(UInt8(text[index..<next], radix: 16)!)
        index = next
      }
      return result
    }
    let digest = hexBytes("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    let prefix = hexBytes("3031300d060960864801650304020105000420")
    var plain = [UInt8](repeating: 0xff, count: 256)
    plain[0] = 0
    plain[1] = 1
    let start = 256 - prefix.count - digest.count
    plain[start - 1] = 0
    for i in 0..<prefix.count { plain[start + i] = prefix[i] }
    for i in 0..<digest.count { plain[start + prefix.count + i] = digest[i] }
    func encoded(_ bytes: [UInt8]) -> InlineArray<1024, UInt8> {
      var result = InlineArray<1024, UInt8>(repeating: 0)
      for i in 0..<bytes.count { result[i] = bytes[i] }
      return result
    }
    func check(_ bytes: [UInt8]) -> Bool {
      Array("abc".utf8).withUnsafeBytes { message in
        verifyRSAPKCS1(.sha256, encoded: encoded(bytes), byteCount: bytes.count, message: message)
      }
    }
    XCTAssertTrue(check(plain))
    for (index, value) in [(0, 1), (1, 2), (2, 0), (start - 1, 1), (start, 0), (start + prefix.count, 0)] {
      var mutated = plain
      mutated[index] = UInt8(value)
      XCTAssertFalse(check(mutated), "mutation at \(index)")
    }
    var short = plain
    short.removeLast()
    XCTAssertFalse(check(short))
  }

  func testRSAPSSAcceptsVectorAndRejectsMalformedEncodings() throws {
    func hexBytes(_ text: String) -> [UInt8] {
      var result: [UInt8] = []
      var index = text.startIndex
      while index < text.endIndex {
        let next = text.index(index, offsetBy: 2)
        result.append(UInt8(text[index..<next], radix: 16)!)
        index = next
      }
      return result
    }
    let root = try XCTUnwrap(Bundle.module.resourceURL)
    let data = try Data(contentsOf: root.appendingPathComponent("RSAPSSVector.json"))
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let message = hexBytes(object["message"] as! String)
    let signature = hexBytes(object["signature"] as! String)
    let modulus = hexBytes(object["modulus"] as! String)
    let exponent = hexBytes(object["exponent"] as! String)
    let expected = hexBytes(object["encoded"] as! String)
    let modulusBits = object["modulusBits"] as! Int
    let decrypted = modulus.withUnsafeBytes { n in
      exponent.withUnsafeBytes { e in
        signature.withUnsafeBytes { s in
          rsaPublicValue(modulusBytes: n, exponentBytes: e, signature: s)
        }
      }
    }
    let unwrapped = try XCTUnwrap(decrypted)
    for i in 0..<expected.count { XCTAssertEqual(unwrapped[i], expected[i], "byte \(i)") }
    func encoded(_ bytes: [UInt8]) -> InlineArray<1024, UInt8> {
      var result = InlineArray<1024, UInt8>(repeating: 0)
      for i in 0..<bytes.count { result[i] = bytes[i] }
      return result
    }
    func check(_ bytes: [UInt8], messageBytes: [UInt8]? = nil) -> Bool {
      (messageBytes ?? message).withUnsafeBytes { message in
        verifyRSAPSS(
          .sha256, encoded: encoded(bytes), byteCount: bytes.count,
          modulusBits: modulusBits, message: message)
      }
    }
    XCTAssertTrue(check(expected))
    XCTAssertFalse(check(expected, messageBytes: Array("wrong".utf8)))
    for (index, name) in [(0, "masked-zero-padding"), (191, "salt"), (223, "hash"), (255, "trailer")] {
      var mutated = expected
      mutated[index] ^= 1
      XCTAssertFalse(check(mutated), name)
    }
    var trailer = expected
    trailer[255] = 0xbb
    XCTAssertFalse(check(trailer))
  }


  func testRejectsRSAChainWithAlteredCertificateSignature() throws {
    let root = try XCTUnwrap(Bundle.module.resourceURL)
    let chainData = try Data(contentsOf: root.appendingPathComponent("RSAChain.json"))
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: chainData) as? [String: [String]])
    var alteredObject = object
    for member in ["ed25519", "mldsa65"] {
      var chain = try XCTUnwrap(object[member])
      var der = Data(base64Encoded: chain[0])!
      der[der.count - 1] ^= 1
      chain[0] = der.base64EncodedString()
      alteredObject[member] = chain
    }
    let alteredData = try JSONSerialization.data(
      withJSONObject: alteredObject, options: [.sortedKeys, .withoutEscapingSlashes])
    let bytes = [UInt8](alteredData)
    var edSubject = [UInt8](repeating: 0, count: bytes.count)
    var mlSubject = [UInt8](repeating: 0, count: bytes.count)
    var workA = [UInt8](repeating: 0, count: bytes.count)
    var workB = [UInt8](repeating: 0, count: bytes.count)
    var polynomials = [Int32](repeating: 0, count: 2048)
    var calls = 0
    let valid = bytes.withUnsafeBytes { chain in
      edSubject.withUnsafeMutableBytes { ed in
        mlSubject.withUnsafeMutableBytes { ml in
          workA.withUnsafeMutableBytes { a in
            workB.withUnsafeMutableBytes { b in
              polynomials.withUnsafeMutableBufferPointer { work in
                validateCertificateChainSignatures(
                  chain, ed25519LeafSubject: ed, mldsa65LeafSubject: ml,
                  workA: a, workB: b, at: 1_796_034_354,
                  limitLeafValidityTo182Days: false
                ) { obligation in
                  calls += 1
                  return verifyCertificateSignature(obligation, work: work)
                }
              }
            }
          }
        }
      }
    }
    XCTAssertFalse(valid)
    XCTAssertEqual(calls, 1)
  }


  func testVerifiesRSA8192Exponent3CertificateChain() throws {
    let root = try XCTUnwrap(Bundle.module.resourceURL)
    let chainData = try Data(contentsOf: root.appendingPathComponent("RSA8192Chain.json"))
    let bytes = [UInt8](chainData)
    var edSubject = [UInt8](repeating: 0, count: bytes.count)
    var mlSubject = [UInt8](repeating: 0, count: bytes.count)
    var workA = [UInt8](repeating: 0, count: bytes.count)
    var workB = [UInt8](repeating: 0, count: bytes.count)
    var polynomials = [Int32](repeating: 0, count: 2048)
    var calls = 0
    let valid = bytes.withUnsafeBytes { chain in
      edSubject.withUnsafeMutableBytes { ed in
        mlSubject.withUnsafeMutableBytes { ml in
          workA.withUnsafeMutableBytes { a in
            workB.withUnsafeMutableBytes { b in
              polynomials.withUnsafeMutableBufferPointer { work in
                validateCertificateChainSignatures(
                  chain, ed25519LeafSubject: ed, mldsa65LeafSubject: ml,
                  workA: a, workB: b, at: 1_796_034_963,
                    limitLeafValidityTo182Days: false
                ) { obligation in
                  calls += 1
                  return verifyCertificateSignature(obligation, work: work)
                }
              }
            }
          }
        }
      }
    }
    XCTAssertTrue(valid)
    XCTAssertEqual(calls, 4)
  }


  func testVerifiesAllAcceptedECDSACurveAndDigestCombinations() throws {
    let root = try XCTUnwrap(Bundle.module.resourceURL)
    let matrixData = try Data(contentsOf: root.appendingPathComponent("ECDSAMatrix.json"))
    let matrix = try XCTUnwrap(JSONSerialization.jsonObject(with: matrixData) as? [String: Any])
    for name in ["p256-sha256", "p256-sha384", "p384-sha256", "p384-sha384"] {
      let object = try XCTUnwrap(matrix[name], name)
      let chainData = try JSONSerialization.data(
        withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
      let bytes = [UInt8](chainData)
      var edSubject = [UInt8](repeating: 0, count: bytes.count)
      var mlSubject = [UInt8](repeating: 0, count: bytes.count)
      var workA = [UInt8](repeating: 0, count: bytes.count)
      var workB = [UInt8](repeating: 0, count: bytes.count)
      var polynomials = [Int32](repeating: 0, count: 2048)
      var calls = 0
      let valid = bytes.withUnsafeBytes { chain in
        edSubject.withUnsafeMutableBytes { ed in
          mlSubject.withUnsafeMutableBytes { ml in
            workA.withUnsafeMutableBytes { a in
              workB.withUnsafeMutableBytes { b in
                polynomials.withUnsafeMutableBufferPointer { work in
                  validateCertificateChainSignatures(
                    chain, ed25519LeafSubject: ed, mldsa65LeafSubject: ml,
                    workA: a, workB: b, at: 1_796_035_244,
                    limitLeafValidityTo182Days: false
                  ) { obligation in
                    calls += 1
                    return verifyCertificateSignature(obligation, work: work)
                  }
                }
              }
            }
          }
        }
      }
      XCTAssertTrue(valid, name)
      XCTAssertEqual(calls, 4, name)
    }
  }


  func testECDSARejectsWrongDigestBadScalarEncodingsAndOffCurveKeys() throws {
    let root = try XCTUnwrap(Bundle.module.resourceURL)
    let matrixData = try Data(contentsOf: root.appendingPathComponent("ECDSAMatrix.json"))
    let matrix = try XCTUnwrap(JSONSerialization.jsonObject(with: matrixData) as? [String: [String: [String]]])
    let rootText = try XCTUnwrap(matrix["p256-sha256"]?["ed25519"]?.last)
    let certificateBytes = [UInt8](try XCTUnwrap(Data(base64Encoded: rootText)))
    try certificateBytes.withUnsafeBytes { certificate in
      let parsed = try XCTUnwrap(X509Certificate(certificate))
      guard case .ecdsaP256(let publicKeyRange) = chainPublicKey(certificate, certificate: parsed) else {
        XCTFail("not a P-256 root")
        return
      }
      let message = UnsafeRawBufferPointer(rebasing: certificate[parsed.tbs])
      let signature = UnsafeRawBufferPointer(rebasing: certificate[parsed.signature])
      XCTAssertTrue(verifyECDSACertificateSignature(
        kind: .sha256, p384: false, issuerCertificate: certificate,
        publicKeyRange: publicKeyRange, message: message, signature: signature))
      Array("wrong".utf8).withUnsafeBytes { wrong in
        XCTAssertFalse(verifyECDSACertificateSignature(
          kind: .sha256, p384: false, issuerCertificate: certificate,
          publicKeyRange: publicKeyRange, message: wrong, signature: signature))
      }
      let badSignatures: [[UInt8]] = [
        [0x30, 0x06, 0x02, 0x01, 0x01, 0x02, 0x01, 0x01],
        [0x30, 0x06, 0x02, 0x01, 0x00, 0x02, 0x01, 0x01],
        [0x30, 0x06, 0x02, 0x01, 0x81, 0x02, 0x01, 0x01],
        [0x30, 0x06, 0x02, 0x01, 0x01, 0x02, 0x01, 0x01, 0],
      ]
      for bad in badSignatures {
        bad.withUnsafeBytes { encoded in
          XCTAssertFalse(verifyECDSACertificateSignature(
            kind: .sha256, p384: false, issuerCertificate: certificate,
            publicKeyRange: publicKeyRange, message: message, signature: encoded))
        }
      }
      var altered = certificateBytes
      for i in publicKeyRange.lowerBound + 33..<publicKeyRange.upperBound { altered[i] = 0 }
      altered.withUnsafeBytes { alteredCertificate in
        XCTAssertFalse(verifyECDSACertificateSignature(
          kind: .sha256, p384: false, issuerCertificate: alteredCertificate,
          publicKeyRange: publicKeyRange, message: message, signature: signature))
      }
    }
  }


  func testVerifiesMixedDepthRSAECDSACertificateChain() throws {
    let root = try XCTUnwrap(Bundle.module.resourceURL)
    let chainData = try Data(contentsOf: root.appendingPathComponent("MixedChain.json"))
    let bytes = [UInt8](chainData)
    var edSubject = [UInt8](repeating: 0, count: bytes.count)
    var mlSubject = [UInt8](repeating: 0, count: bytes.count)
    var workA = [UInt8](repeating: 0, count: bytes.count)
    var workB = [UInt8](repeating: 0, count: bytes.count)
    var polynomials = [Int32](repeating: 0, count: 2048)
    var calls = 0
    let valid = bytes.withUnsafeBytes { chain in
      edSubject.withUnsafeMutableBytes { ed in
        mlSubject.withUnsafeMutableBytes { ml in
          workA.withUnsafeMutableBytes { a in
            workB.withUnsafeMutableBytes { b in
              polynomials.withUnsafeMutableBufferPointer { work in
                validateCertificateChainSignatures(
                  chain, ed25519LeafSubject: ed, mldsa65LeafSubject: ml,
                  workA: a, workB: b, at: 1_796_035_771,
                    limitLeafValidityTo182Days: false
                ) { obligation in
                  calls += 1
                  return verifyCertificateSignature(obligation, work: work)
                }
              }
            }
          }
        }
      }
    }
    XCTAssertTrue(valid)
    XCTAssertEqual(calls, 6)
  }

  func testRejectsViolatedCAPathLengthConstraint() throws {
    let rootURL = try XCTUnwrap(Bundle.module.resourceURL)
    let chainData = try Data(contentsOf: rootURL.appendingPathComponent("MixedChain.json"))
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: chainData) as? [String: [String]])
    let edChain = try XCTUnwrap(object["ed25519"])
    let rootText = try XCTUnwrap(edChain.last)
    var rootDER = try XCTUnwrap(Data(base64Encoded: rootText))
    let needle: [UInt8] = [0x30, 0x06, 0x01, 0x01, 0xff, 0x02, 0x01, 0x01]
    var found: Int?
    for i in 0...(rootDER.count - needle.count)
    where Array(rootDER[i..<(i + needle.count)]) == needle {
      found = i
      break
    }
    rootDER[try XCTUnwrap(found) + 7] = 0
    let original = String(decoding: chainData, as: UTF8.self)
    let altered = original.replacingOccurrences(of: rootText, with: rootDER.base64EncodedString())
    let bytes = Array(altered.utf8)
    var edSubject = [UInt8](repeating: 0, count: bytes.count)
    var mlSubject = [UInt8](repeating: 0, count: bytes.count)
    var workA = [UInt8](repeating: 0, count: bytes.count)
    var workB = [UInt8](repeating: 0, count: bytes.count)
    let valid = bytes.withUnsafeBytes { chain in
      edSubject.withUnsafeMutableBytes { ed in
        mlSubject.withUnsafeMutableBytes { ml in
          workA.withUnsafeMutableBytes { a in
            workB.withUnsafeMutableBytes { b in
              validateCertificateChainSignatures(
                chain, ed25519LeafSubject: ed, mldsa65LeafSubject: ml,
                workA: a, workB: b, at: 1_796_035_771,
                    limitLeafValidityTo182Days: false
              ) { _ in true }
            }
          }
        }
      }
    }
    XCTAssertFalse(valid)
  }


}
