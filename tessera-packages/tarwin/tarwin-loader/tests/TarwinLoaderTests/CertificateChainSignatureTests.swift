import TarwinLoader
import XCTest

final class CertificateChainSignatureTests: XCTestCase {
  private let edLeaf = "MIIBjTCCAT+gAwIBAgIUFlLcNP5r1L9PGtzSwL6OYge17M4wBQYDK2VwMCwxKjAoBgNVBAMMIVRhcndpbiBRRU1VIERldmVsb3BtZW50IE9ubHkgUm9vdDAeFw0yNjExMjEwNDQ4MDBaFw0yNjExMjIwNDQ4MDBaMCoxKDAmBgNVBAMMH1RhcndpbiBRRU1VIERldmVsb3BtZW50IE9ubHkgVzAwKjAFBgMrZXADIQDcUWGsBmOikgAhqAzkwMFoxvGSM0prbrDCe8joJlcFWqN1MHMwDAYDVR0TAQH/BAIwADAOBgNVHQ8BAf8EBAMCB4AwEwYDVR0lBAwwCgYIKwYBBQUHAwMwHQYDVR0OBBYEFDyp6Eo3wSx/0j4CDoIDpJG3gzv7MB8GA1UdIwQYMBaAFJ4YkIo6a8z/Ebl+E0BQ6T75RAVoMAUGAytlcANBABzMCwONFmJI+s9qFmQJVshnsfZOx54j+qM/1JWHywFXlljOirYnzIlGRZ1CdiN0hUnOHk5JcI5XP/UI9xQpfQE="
  private let mlLeaf = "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"
  private let root = "MIIBgDCCATKgAwIBAgIUTkUHiQ6zvnBYI6LtuTkoMbprLdcwBQYDK2VwMCwxKjAoBgNVBAMMIVRhcndpbiBRRU1VIERldmVsb3BtZW50IE9ubHkgUm9vdDAeFw0yNjExMjEwNDQ4MDBaFw0yNjExMjMwNDQ4MDBaMCwxKjAoBgNVBAMMIVRhcndpbiBRRU1VIERldmVsb3BtZW50IE9ubHkgUm9vdDAqMAUGAytlcAMhAEAFFRhxhZpRXbAmsRW88Gg1qMn81W57Q2VOo1oFCQswo2YwZDAdBgNVHQ4EFgQUnhiQijprzP8RuX4TQFDpPvlEBWgwHwYDVR0jBBgwFoAUnhiQijprzP8RuX4TQFDpPvlEBWgwEgYDVR0TAQH/BAgwBgEB/wIBADAOBgNVHQ8BAf8EBAMCAQYwBQYDK2VwA0EAuKp6OgCsXQrCzskLyxff5MGLPgu5a/AWvCui6Vh1ahDH4Z5VbTC6nBKxpuadn3sNqnRGyAYUcZSafBCcuolKCw=="

  private func chain() -> String {
    "{\"ed25519\":[\"" + edLeaf + "\",\"" + root
      + "\"],\"mldsa65\":[\"" + mlLeaf + "\",\"" + root + "\"]}"
  }

  private func validate(
    verify: @escaping (CertificateSignatureVerification) -> Bool
  ) -> Bool {
    let bytes = Array(chain().utf8)
    var edLeaf = [UInt8](repeating: 0, count: bytes.count)
    var mlLeaf = [UInt8](repeating: 0, count: bytes.count)
    var workA = [UInt8](repeating: 0, count: bytes.count)
    var workB = [UInt8](repeating: 0, count: bytes.count)
    return bytes.withUnsafeBytes { chain in
      edLeaf.withUnsafeMutableBytes { ed in
        mlLeaf.withUnsafeMutableBytes { ml in
          workA.withUnsafeMutableBytes { a in
            workB.withUnsafeMutableBytes { b in
              validateCertificateChainSignatures(
                chain, ed25519LeafSubject: ed, mldsa65LeafSubject: ml,
                workA: a, workB: b, verify: verify)
            }
          }
        }
      }
    }
  }

  func testPassesEveryCertificateAndRootSelfSignatureToVerifierInChainOrder() {
    var checked = 0
    XCTAssertTrue(validate { obligation in
      defer { checked += 1 }
      guard case .ed25519 = obligation.algorithm,
        case .ed25519(let keyRange) = obligation.issuerKey,
        keyRange.count == 32,
        keyRange.lowerBound >= 0,
        keyRange.upperBound <= obligation.issuerCertificate.count,
        obligation.signature.count == 64,
        obligation.signedBytes.count > 64
      else { return false }
      return true
    })
    XCTAssertEqual(checked, 4)
  }

  func testVerifierRejectionRejectsChain() {
    var checked = 0
    XCTAssertFalse(validate { _ in
      checked += 1
      return checked != 2
    })
    XCTAssertEqual(checked, 2)
  }
}
