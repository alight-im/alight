// The probe's signing identity: one Ed25519 root and the two leaves of a
// hybrid chain (TIR section 29.4), made here with the kernel's own signing
// code so no host cryptography library is needed.
//
// The keys come from fixed public labels, so they protect nothing. The root
// exists only as the pin an on-target loader test guest is linked with; no
// installation or production trust store may enroll it.
import TarwinSecurity

func sha256(_ bytes: [UInt8]) -> [UInt8] {
  var digest = [UInt8](repeating: 0, count: 32)
  bytes.withUnsafeBytes { input in
    digest.withUnsafeMutableBytes { sha256(input, into: $0) }
  }
  return digest
}

/// DER definite-length encoding of one element.
func der(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
  var length: [UInt8] = []
  if content.count < 128 {
    length = [UInt8(content.count)]
  } else {
    var value = content.count
    while value > 0 {
      length.insert(UInt8(value & 0xff), at: 0)
      value >>= 8
    }
    length.insert(0x80 | UInt8(length.count), at: 0)
  }
  return [tag] + length + content
}

func sequence(_ items: [UInt8]...) -> [UInt8] { der(0x30, items.flatMap { $0 }) }
func bitString(_ bytes: [UInt8]) -> [UInt8] { der(0x03, [0] + bytes) }
func octets(_ bytes: [UInt8]) -> [UInt8] { der(0x04, bytes) }

private let ed25519Algorithm = sequence(der(0x06, [0x2b, 0x65, 0x70]))
private let mldsa65Algorithm = sequence(
  der(0x06, [0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x03, 0x12]))

private func name(_ common: String) -> [UInt8] {
  sequence(der(0x31, sequence(der(0x06, [0x55, 0x04, 0x03]), der(0x0c, Array(common.utf8)))))
}

private func keyIdentifier(_ publicKey: [UInt8]) -> [UInt8] { Array(sha256(publicKey)[0..<20]) }

private func extensionItem(_ oid: UInt8, critical: Bool, _ value: [UInt8]) -> [UInt8] {
  sequence(der(0x06, [0x55, 0x1d, oid]), critical ? der(0x01, [0xff]) : [], octets(value))
}

enum SubjectKey {
  case ed25519([UInt8])
  case mldsa65([UInt8])

  var bytes: [UInt8] {
    switch self {
    case .ed25519(let key), .mldsa65(let key): return key
    }
  }
  var info: [UInt8] {
    switch self {
    case .ed25519(let key): return sequence(ed25519Algorithm, bitString(key))
    case .mldsa65(let key): return sequence(mldsa65Algorithm, bitString(key))
    }
  }
}

struct Ed25519Identity {
  let seed: [UInt8]
  let publicKey: [UInt8]

  init(label: String) {
    seed = sha256(Array(label.utf8))
    var key = [UInt8](repeating: 0, count: 32)
    let made = seed.withUnsafeBytes { seedBytes in
      withEd25519SigningKey(seed: seedBytes) { signer in
        key.withUnsafeMutableBytes { signer.copyPublicKey(into: $0) }
      }
    }
    precondition(made == true)
    publicKey = key
  }

  func sign(_ message: [UInt8]) -> [UInt8] {
    var signature = [UInt8](repeating: 0, count: 64)
    let signed = seed.withUnsafeBytes { seedBytes in
      withEd25519SigningKey(seed: seedBytes) { signer in
        message.withUnsafeBytes { text in
          signature.withUnsafeMutableBytes { signer.sign(text, into: $0) }
        }
      }
    }
    precondition(signed == true)
    return signature
  }
}

struct MLDSA65Identity {
  let seed: [UInt8]
  let publicKey: [UInt8]

  init(label: String) {
    seed = sha256(Array(label.utf8))
    var key = [UInt8](repeating: 0, count: mldsa65PublicKeyByteCount)
    var work = [Int32](repeating: 0, count: mldsa65SigningWorkCount)
    let made = seed.withUnsafeBytes { seedBytes in
      key.withUnsafeMutableBytes { keyBytes in
        work.withUnsafeMutableBufferPointer {
          mldsa65GenerateKey(seed: seedBytes, publicKey: keyBytes, secretKey: nil, work: $0)
        }
      }
    }
    precondition(made)
    publicKey = key
  }

  /// FIPS 204 pure mode, empty context, deterministic.
  func sign(_ message: [UInt8]) -> [UInt8] {
    var signature = [UInt8](repeating: 0, count: mldsa65SignatureByteCount)
    var work = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
    let random = [UInt8](repeating: 0, count: 32)
    let signed = seed.withUnsafeBytes { seedBytes in
      message.withUnsafeBytes { text in
        random.withUnsafeBytes { randomBytes in
          signature.withUnsafeMutableBytes { output in
            work.withUnsafeMutableBufferPointer {
              mldsa65Sign(
                seed: seedBytes, message: text, context: .init(start: nil, count: 0),
                random: randomBytes, into: output, work: $0)
            }
          }
        }
      }
    }
    precondition(signed)
    return signature
  }
}

/// The identity one probe image is signed with.
struct ProbeIdentity {
  static let rootName = "Tarwin Loader Probe Only Root"
  static let leafName = "Tarwin Loader Probe Only Leaf"
  /// Validity as UTCTime: the root from the first to the third instant, a
  /// leaf from the first to the second. The probe judges inside the leaf's
  /// day and again years after it.
  static let notBefore = "261121052731Z"
  static let leafNotAfter = "261122052731Z"
  static let rootNotAfter = "261123052731Z"

  let root = Ed25519Identity(label: "Tarwin loader probe only: root key")
  let ed25519 = Ed25519Identity(label: "Tarwin loader probe only: Ed25519 leaf key")
  let mldsa65 = MLDSA65Identity(label: "Tarwin loader probe only: ML-DSA-65 leaf key")

  private func certificate(
    subject: String, key: SubjectKey, notAfter: String, extensions: [UInt8]
  ) -> [UInt8] {
    // A positive 20-byte serial number, distinct per subject key.
    var serial = Array(sha256(Array("serial".utf8) + key.bytes)[0..<20])
    serial[0] = serial[0] & 0x7f | 0x40
    let body = sequence(
      der(0xa0, der(0x02, [2])), der(0x02, serial), ed25519Algorithm,
      name(Self.rootName),
      sequence(der(0x17, Array(Self.notBefore.utf8)), der(0x17, Array(notAfter.utf8))),
      name(subject), key.info, der(0xa3, der(0x30, extensions)))
    return sequence(body, ed25519Algorithm, bitString(root.sign(body)))
  }

  private var authority: [UInt8] {
    extensionItem(0x23, critical: false, sequence(der(0x80, keyIdentifier(root.publicKey))))
  }

  var rootCertificate: [UInt8] {
    certificate(
      subject: Self.rootName, key: .ed25519(root.publicKey), notAfter: Self.rootNotAfter,
      extensions: extensionItem(0x0e, critical: false, octets(keyIdentifier(root.publicKey)))
        + authority
        // A certificate authority with no intermediate below it, that signs
        // certificates and revocation lists.
        + extensionItem(0x13, critical: true, sequence(der(0x01, [0xff]), der(0x02, [0])))
        + extensionItem(0x0f, critical: true, der(0x03, [1, 0x06])))
  }

  private func leaf(_ key: SubjectKey) -> [UInt8] {
    certificate(
      subject: Self.leafName, key: key, notAfter: Self.leafNotAfter,
      // An end entity whose key signs code and nothing else.
      extensions: extensionItem(0x13, critical: true, sequence())
        + extensionItem(0x0f, critical: true, der(0x03, [7, 0x80]))
        + extensionItem(
          0x25, critical: false,
          sequence(der(0x06, [0x2b, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x03])))
        + extensionItem(0x0e, critical: false, octets(keyIdentifier(key.bytes)))
        + authority)
  }

  /// The canonical chain text of the TSG1 envelope.
  var chain: [UInt8] {
    let rootText = base64(rootCertificate)
    return Array(
      ("{\"ed25519\":[\"" + base64(leaf(.ed25519(ed25519.publicKey))) + "\",\"" + rootText
        + "\"],\"mldsa65\":[\"" + base64(leaf(.mldsa65(mldsa65.publicKey))) + "\",\"" + rootText
        + "\"]}").utf8)
  }
}

func base64(_ bytes: [UInt8]) -> String {
  let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)
  var text: [UInt8] = []
  var at = 0
  while at < bytes.count {
    let left = bytes.count - at
    let group = UInt32(bytes[at]) << 16 | (left > 1 ? UInt32(bytes[at + 1]) << 8 : 0)
      | (left > 2 ? UInt32(bytes[at + 2]) : 0)
    text.append(alphabet[Int(group >> 18)])
    text.append(alphabet[Int(group >> 12 & 63)])
    text.append(left > 1 ? alphabet[Int(group >> 6 & 63)] : UInt8(ascii: "="))
    text.append(left > 2 ? alphabet[Int(group & 63)] : UInt8(ascii: "="))
    at += 3
  }
  return String(decoding: text, as: UTF8.self)
}
