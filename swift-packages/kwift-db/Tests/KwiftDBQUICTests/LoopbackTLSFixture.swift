import Crypto
import Foundation
import KwiftDBQUIC
import SwiftASN1
import X509

/// The certificate and trust every loopback QUIC test uses.
///
/// SwiftNIO QUIC's TLS configuration is file-based, while a committed test
/// certificate inevitably expires. The tests therefore make a fresh P-256
/// root and leaf once per test process, write them under the temporary
/// directory and keep them for the process's lifetime. The leaf names
/// localhost and both loopback addresses, so the end-to-end checks exercise
/// the same certificate shape a deployment uses without checking private key
/// material or time-bomb certificates into the repository.
struct LoopbackTLSMaterial: Sendable {
  var certificate: SyncHostCertificate
  var trust: SyncTrust
}

enum LoopbackTLSFixture {
  private static let generated: Result<LoopbackTLSMaterial, any Error> = Result {
    try generate()
  }

  /// The process-wide certificate and trust, generating them on first use.
  static func credentials() throws -> (certificate: SyncHostCertificate, trust: SyncTrust) {
    let material = try generated.get()
    return (material.certificate, material.trust)
  }

  private static func generate() throws -> LoopbackTLSMaterial {
    let now = Date()
    let rootCryptoKey = P256.Signing.PrivateKey()
    let rootKey = Certificate.PrivateKey(rootCryptoKey)
    let rootName = try DistinguishedName {
      CommonName("KwiftDB Loopback Root")
    }
    let root = try Certificate(
      version: .v3,
      serialNumber: Certificate.SerialNumber(),
      publicKey: rootKey.publicKey,
      notValidBefore: now.addingTimeInterval(-3600),
      notValidAfter: now.addingTimeInterval(60 * 60 * 24 * 3650),
      issuer: rootName,
      subject: rootName,
      signatureAlgorithm: .ecdsaWithSHA256,
      extensions: try Certificate.Extensions {
        Critical(BasicConstraints.isCertificateAuthority(maxPathLength: nil))
        Critical(KeyUsage(keyCertSign: true, cRLSign: true))
      },
      issuerPrivateKey: rootKey
    )

    let leafCryptoKey = P256.Signing.PrivateKey()
    let leafKey = Certificate.PrivateKey(leafCryptoKey)
    let leafName = try DistinguishedName {
      CommonName("localhost")
    }
    let ipv4Loopback: [UInt8] = [127, 0, 0, 1]
    let ipv6Loopback = Array(repeating: UInt8(0), count: 15) + [1]
    let leaf = try Certificate(
      version: .v3,
      serialNumber: Certificate.SerialNumber(),
      publicKey: leafKey.publicKey,
      notValidBefore: now.addingTimeInterval(-3600),
      notValidAfter: now.addingTimeInterval(60 * 60 * 24 * 30),
      issuer: root.subject,
      subject: leafName,
      signatureAlgorithm: .ecdsaWithSHA256,
      extensions: try Certificate.Extensions {
        Critical(BasicConstraints.notCertificateAuthority)
        Critical(KeyUsage(digitalSignature: true))
        try ExtendedKeyUsage([.serverAuth])
        SubjectAlternativeNames([
          .dnsName("localhost"),
          .ipAddress(ASN1OctetString(contentBytes: ipv4Loopback[...])),
          .ipAddress(ASN1OctetString(contentBytes: ipv6Loopback[...])),
        ])
      },
      issuerPrivateKey: rootKey
    )

    let directory = FileManager.default.temporaryDirectory.appending(
      path: "kwiftdb-quic-loopback-\(ProcessInfo.processInfo.processIdentifier)",
      directoryHint: .isDirectory
    )
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

    let rootPath = directory.appending(path: "loopback-root.pem")
    let chainPath = directory.appending(path: "loopback-chain.pem")
    let keyPath = directory.appending(path: "loopback-key.pem")
    let rootPEM = try root.serializeAsPEM().pemString
    let leafPEM = try leaf.serializeAsPEM().pemString
    let keyPEM = try leafKey.serializeAsPEM().pemString
    try write(rootPEM + "\n", to: rootPath)
    try write(leafPEM + "\n" + rootPEM + "\n", to: chainPath)
    try write(keyPEM + "\n", to: keyPath, privateKey: true)

    return LoopbackTLSMaterial(
      certificate: SyncHostCertificate(
        serverName: "localhost",
        chainPath: chainPath.path,
        privateKeyPath: keyPath.path
      ),
      trust: .roots(path: rootPath.path)
    )
  }

  private static func write(_ text: String, to url: URL, privateKey: Bool = false) throws {
    try Data(text.utf8).write(to: url, options: .atomic)
    if privateKey {
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
  }
}
