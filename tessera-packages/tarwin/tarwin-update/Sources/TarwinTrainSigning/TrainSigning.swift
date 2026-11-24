import KCore
import Tarboot
import TarwinSecurity
import TarwinUpdate
import TarwinUpdateAuthority

// Hosted signing of a train with a platform key (§25.5: a standard
// installation's user signs the boot sets and system images they build).
// It produces exactly what the device verifies: a TSG1 hybrid envelope whose
// chain is a self-signed Ed25519 root and the two leaves it issued, one for
// each signature algorithm.

private func der(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
  var length: [UInt8] = []
  if content.count < 0x80 {
    length = [UInt8(content.count)]
  } else {
    var value = content.count
    while value != 0 {
      length.insert(UInt8(value & 0xff), at: 0)
      value >>= 8
    }
    length.insert(0x80 | UInt8(length.count), at: 0)
  }
  return [tag] + length + content
}

private let ed25519Algorithm = der(0x30, der(0x06, [0x2b, 0x65, 0x70]))
private let mldsa65Algorithm = der(
  0x30, der(0x06, [0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x03, 0x12]))

private func name(_ common: String) -> [UInt8] {
  der(0x30, der(0x31, der(0x30, der(0x06, [0x55, 0x04, 0x03]) + der(0x0c, Array(common.utf8)))))
}

private func integer(_ magnitude: [UInt8]) -> [UInt8] {
  var bytes = Array(magnitude.drop { $0 == 0 })
  if bytes.isEmpty { bytes = [0] }
  if bytes[0] & 0x80 != 0 { bytes.insert(0, at: 0) }
  return der(0x02, bytes)
}

/// X.509 time for `seconds` since the Unix epoch: UTCTime through 2049 and
/// GeneralizedTime after, as DER requires.
private func time(_ seconds: Int64) -> [UInt8] {
  let days = seconds >= 0 ? seconds / 86400 : (seconds - 86399) / 86400
  let rest = seconds - days * 86400
  let z = days + 719468
  let era = (z >= 0 ? z : z - 146096) / 146097
  let doe = z - era * 146097
  let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
  let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
  let mp = (5 * doy + 2) / 153
  let day = doy - (153 * mp + 2) / 5 + 1
  let month = mp < 10 ? mp + 3 : mp - 9
  let year = yoe + era * 400 + (month <= 2 ? 1 : 0)
  func two(_ value: Int64) -> [UInt8] { [UInt8(48 + value / 10 % 10), UInt8(48 + value % 10)] }
  let tail = two(month) + two(day) + two(rest / 3600) + two(rest / 60 % 60) + two(rest % 60) + [90]
  if (1950..<2050).contains(year) { return der(0x17, two(year % 100) + tail) }
  return der(0x18, two(year / 100) + two(year % 100) + tail)
}

private func base64(_ bytes: [UInt8]) -> [UInt8] {
  let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)
  var output: [UInt8] = []
  output.reserveCapacity((bytes.count + 2) / 3 * 4)
  var index = 0
  while index < bytes.count {
    let a = UInt32(bytes[index])
    let b = index + 1 < bytes.count ? UInt32(bytes[index + 1]) : 0
    let c = index + 2 < bytes.count ? UInt32(bytes[index + 2]) : 0
    let word = a << 16 | b << 8 | c
    output.append(alphabet[Int(word >> 18)])
    output.append(alphabet[Int(word >> 12 & 63)])
    output.append(index + 1 < bytes.count ? alphabet[Int(word >> 6 & 63)] : 61)
    output.append(index + 2 < bytes.count ? alphabet[Int(word & 63)] : 61)
    index += 3
  }
  return output
}

private func ed25519Public(seed: [UInt8]) -> [UInt8]? {
  var key = [UInt8](repeating: 0, count: 32)
  let ok = seed.withUnsafeBytes { seed in
    key.withUnsafeMutableBytes { key in
      withEd25519SigningKey(seed: seed) { $0.copyPublicKey(into: key) } ?? false
    }
  }
  return ok ? key : nil
}

private func ed25519Signature(seed: [UInt8], _ message: [UInt8]) -> [UInt8]? {
  var signature = [UInt8](repeating: 0, count: 64)
  let ok = seed.withUnsafeBytes { seed in
    message.withUnsafeBytes { message in
      signature.withUnsafeMutableBytes { signature in
        withEd25519SigningKey(seed: seed) { $0.sign(message, into: signature) } ?? false
      }
    }
  }
  return ok ? signature : nil
}

/// What signing a train manifest came to.
public enum TrainManifestSigning: Equatable {
  /// The detached signature that publishes the train.
  case signed([UInt8])
  /// The bytes are not a train manifest.
  case malformedManifest
  /// The change log does not record the manifest's train as §33.6 requires.
  case changeLog(ChangeLogFinding)
  /// The trains the manifest lists are not the trains the change log
  /// records ending at the manifest's train (§33.4).
  case trainWindow
  case signingFailed

  /// The signature, when there is one.
  public var signature: [UInt8]? {
    if case .signed(let bytes) = self { return bytes }
    return nil
  }
}

/// A signing identity: the root an installation enrolls and the leaf keys
/// that sign with it.
public struct TrainSigningIdentity: Sendable {
  /// DER of the self-signed root: what the installation enrolls.
  public let root: [UInt8]
  let chain: [UInt8]
  let ed25519Seed: [UInt8]
  let mldsa65Seed: [UInt8]

  /// Derive an identity from three 32-byte seeds. Certificates are valid
  /// from `notBefore` through `notAfter` (seconds since the Unix epoch).
  /// `serial` is the Ed25519 leaf's serial number, 1 to 19 bytes with a
  /// nonzero first byte; the ML-DSA-65 leaf's is the same followed by a byte
  /// of 1, and the root's is the single byte 1. Nil when a seed or serial has the
  /// wrong shape or the interval is empty.
  public init?(
    rootSeed: [UInt8], ed25519Seed: [UInt8], mldsa65Seed: [UInt8], rootName: String,
    signerName: String, serial: [UInt8], notBefore: Int64, notAfter: Int64
  ) {
    guard notBefore < notAfter, (1...19).contains(serial.count), serial[0] != 0,
      let rootKey = ed25519Public(seed: rootSeed), let leafKey = ed25519Public(seed: ed25519Seed),
      mldsa65Seed.count == mldsa65SeedByteCount
    else { return nil }
    var mldsaKey = [UInt8](repeating: 0, count: mldsa65PublicKeyByteCount)
    var work = [Int32](repeating: 0, count: mldsa65SigningWorkCount)
    let generated = mldsa65Seed.withUnsafeBytes { seed in
      mldsaKey.withUnsafeMutableBytes { key in
        work.withUnsafeMutableBufferPointer {
          mldsa65GenerateKey(seed: seed, publicKey: key, secretKey: nil, work: $0)
        }
      }
    }
    guard generated else { return nil }

    func certificate(
      serial: [UInt8], subject: String, keyAlgorithm: [UInt8], key: [UInt8], authority: Bool
    ) -> [UInt8]? {
      var tbs = der(0xa0, integer([2])) + integer(serial) + ed25519Algorithm + name(rootName)
      tbs += der(0x30, time(notBefore) + time(notAfter)) + name(subject)
      tbs += der(0x30, keyAlgorithm + der(0x03, [0] + key))
      if authority {
        // basicConstraints, critical, CA.
        let constraints = der(0x06, [0x55, 0x1d, 0x13]) + der(0x01, [0xff])
          + der(0x04, der(0x30, der(0x01, [0xff])))
        tbs += der(0xa3, der(0x30, der(0x30, constraints)))
      }
      let body = der(0x30, tbs)
      guard let signature = ed25519Signature(seed: rootSeed, body) else { return nil }
      return der(0x30, body + ed25519Algorithm + der(0x03, [0] + signature))
    }
    guard
      let root = certificate(
        serial: [1], subject: rootName, keyAlgorithm: ed25519Algorithm, key: rootKey,
        authority: true),
      let edLeaf = certificate(
        serial: serial, subject: signerName, keyAlgorithm: ed25519Algorithm, key: leafKey,
        authority: false),
      let mlLeaf = certificate(
        serial: serial + [1], subject: signerName, keyAlgorithm: mldsa65Algorithm, key: mldsaKey,
        authority: false)
    else { return nil }
    let quote: [UInt8] = [34]
    let rootText = quote + base64(root) + quote
    var chain = Array("{\"ed25519\":[".utf8) + quote + base64(edLeaf) + quote + [44] + rootText
    chain += Array("],\"mldsa65\":[".utf8) + quote + base64(mlLeaf) + quote + [44] + rootText
    chain += Array("]}".utf8)
    self.root = root
    self.chain = chain
    self.ed25519Seed = ed25519Seed
    self.mldsa65Seed = mldsa65Seed
  }

  /// The detached TSG1 envelope over `message`: both signatures, with the
  /// chain that proves the keys.
  func envelope(over message: [UInt8]) -> [UInt8]? {
    guard let ed = ed25519Signature(seed: ed25519Seed, message) else { return nil }
    var ml = [UInt8](repeating: 0, count: mldsa65SignatureByteCount)
    var work = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
    let zeros = [UInt8](repeating: 0, count: 32)
    let signed = mldsa65Seed.withUnsafeBytes { seed in
      message.withUnsafeBytes { message in
        zeros.withUnsafeBytes { random in
          ml.withUnsafeMutableBytes { signature in
            work.withUnsafeMutableBufferPointer {
              mldsa65Sign(
                seed: seed, message: message, context: .init(start: nil, count: 0),
                random: random, into: signature, work: $0)
            }
          }
        }
      }
    }
    guard signed else { return nil }
    var output: [UInt8] = [0x54, 0x53, 0x47, 0x31]
    for shift in 0..<4 { output.append(UInt8(truncatingIfNeeded: chain.count >> (shift * 8))) }
    return output + chain + ed + ml
  }

  /// The certificate chain document that proves this identity's leaf keys,
  /// as a signature note or envelope carries it.
  public var certificateChain: [UInt8] { chain }

  /// The Ed25519 and ML-DSA-65 signatures of `message`: the two values a
  /// native image's signature note holds (§7.1 note 2) over the message
  /// `TarwinImageLink.prepareImageSignature` states for the image.
  public func signatures(over message: [UInt8]) -> (ed25519: [UInt8], mldsa65: [UInt8])? {
    guard let signed = envelope(over: message) else { return nil }
    let values = signed.dropFirst(8 + chain.count)
    guard values.count == 64 + mldsa65SignatureByteCount else { return nil }
    return (Array(values.prefix(64)), Array(values.dropFirst(64)))
  }

  /// The detached signature of a train manifest: what publishes the train.
  /// Tarwin §33.6: a train is signed only with a change log that records it,
  /// so `changes` (the bytes of `TARWIN-CHANGES.md`) must conform and hold
  /// the entry of the train the manifest names (UP-038).
  ///
  /// §33.4: the trains the manifest lists before its own are the ones the
  /// same log records, so the window a device learns from a train is the
  /// window that train's kernel was built with (UP-039).
  public func sign(manifest: [UInt8], changes: [UInt8]) -> TrainManifestSigning {
    guard let decoded = manifest.withUnsafeBytes({ TrainManifest(decoding: $0) }) else {
      return .malformedManifest
    }
    let train = decoded.train
    let finding = changes.withUnsafeBytes { checkChangeLog($0, required: train) }
    guard case .conforming = finding else { return .changeLog(finding) }
    guard changes.withUnsafeBytes({ changeLogTrainWindow($0, endingAt: train) }) == decoded.window
    else { return .trainWindow }
    var message = [UInt8](repeating: 0, count: trainManifestSigningTranscriptBytes)
    let written = manifest.withUnsafeBytes { manifest in
      message.withUnsafeMutableBytes {
        writeTrainManifestSigningTranscript(manifest: manifest, into: $0)
      }
    }
    guard written == message.count, let signature = envelope(over: message) else {
      return .signingFailed
    }
    return .signed(signature)
  }

  /// The detached signature of a boot set archive (`BOOT-A.SIG`,
  /// `BOOT-B.SIG`).
  public func sign(bootSet archive: [UInt8]) -> [UInt8]? {
    var scratch = BootBlake3Scratch()
    let digest = archive.withUnsafeBytes {
      bootBlake3(Whole(bytes: $0), offset: 0, length: UInt64($0.count), scratch: &scratch)
    }
    guard let digest else { return nil }
    var message = Array("Tarwin boot set v1".utf8) + [0]
    for index in 0..<32 { message.append(digest[index]) }
    return envelope(over: message)
  }
}

private struct Whole: ByteSource {
  let bytes: UnsafeRawBufferPointer
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}
