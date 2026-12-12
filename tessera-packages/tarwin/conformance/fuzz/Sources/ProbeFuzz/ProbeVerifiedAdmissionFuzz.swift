import Foundation
import FuzzCore
import TarwinProbe
import TarwinProbeVerified
import TarwinSecurity

/// Negative-input harness for verified probe admission (Tarwin sections 27.4
/// and 25.3). The compile-service verifier target proves program graphs and
/// emitted bytes; this target proves the kernel boundary that authenticates
/// those bytes before interpreting them. Byte 0 picks the surface:
///
///   0  one resident image/signature wire, truncated, extended or changed
///      after signing, and presented with target/train/hardening facts
///   1  trust-policy facts: device provenance, signer and image revocation,
///      absent or mismatched train evidence, and revocation published during
///      cryptography
///   2  correctly signed image variants whose hook, hook token, train,
///      hardening, target architecture or canonical structure differs, then
///      optionally changed after signing
///   3  verification storage layouts in which image, signature, keys,
///      canonical-input scratch or ML-DSA work are exactly adjacent or overlap
///      by attacker-chosen byte counts
///   4  one verification workspace held by an in-flight verification while a wire or
///      raw verification caller arrives, then reused after release
///
/// Every surface is judged against the outcome the trust and canonical-image
/// contracts fix. In particular, unauthenticated structural damage must be a
/// signature failure rather than ELF or train evidence, while correctly signed
/// hook/token differences may authenticate but must fail attachment matching.
private typealias AdmissionVerifier = ProbeSignatureVerifier<ProbeMemoryVerificationTrust>

private enum ProbeAdmissionOutcomeName {
  static let admitted = "admitted"
  static let malformedWire = "malformedWire"
  static let busy = "busy"
  static let foreignDevice = "foreignDevice"
  static let signerRevoked = "signerRevoked"
  static let imageRevoked = "imageRevoked"
  static let signatureInvalid = "signatureInvalid"
  static let trainUnavailable = "trainUnavailable"
  static let trainMismatch = "trainMismatch"
  static let malformedImage = "malformedImage"
  static let malformedManifest = "malformedManifest"
}

private func probeAdmissionKind(_ admission: ProbeWireAdmission) -> String {
  switch admission {
  case .admitted: return ProbeAdmissionOutcomeName.admitted
  case .malformedWire: return ProbeAdmissionOutcomeName.malformedWire
  case .busy: return ProbeAdmissionOutcomeName.busy
  case .foreignDevice: return ProbeAdmissionOutcomeName.foreignDevice
  case .signerRevoked: return ProbeAdmissionOutcomeName.signerRevoked
  case .imageRevoked: return ProbeAdmissionOutcomeName.imageRevoked
  case .signatureInvalid: return ProbeAdmissionOutcomeName.signatureInvalid
  case .trainUnavailable: return ProbeAdmissionOutcomeName.trainUnavailable
  case .trainMismatch: return ProbeAdmissionOutcomeName.trainMismatch
  case .malformedImage: return ProbeAdmissionOutcomeName.malformedImage
  case .malformedManifest: return ProbeAdmissionOutcomeName.malformedManifest
  }
}

private func probeVerificationKind(_ verification: ProbeImageVerification) -> String {
  switch verification {
  case .authentic: return ProbeAdmissionOutcomeName.admitted
  case .malformedInput: return ProbeAdmissionOutcomeName.malformedWire
  case .busy: return ProbeAdmissionOutcomeName.busy
  case .foreignDevice: return ProbeAdmissionOutcomeName.foreignDevice
  case .signerRevoked: return ProbeAdmissionOutcomeName.signerRevoked
  case .imageRevoked: return ProbeAdmissionOutcomeName.imageRevoked
  case .signatureInvalid: return ProbeAdmissionOutcomeName.signatureInvalid
  case .trainUnavailable: return ProbeAdmissionOutcomeName.trainUnavailable
  case .trainMismatch: return ProbeAdmissionOutcomeName.trainMismatch
  }
}

/// Fixed device-key material for this fuzz target. The seeds are arbitrary
/// deterministic inputs, not test vectors: the properties under test are the
/// composition's treatment of whatever valid or invalid hybrid signature they
/// produce. Keys and valid signed variants are made once per process rather
/// than once per mutation so cryptographic cost does not hide input coverage.
private struct ProbeVerifiedAdmissionKeys {
  let edSeed: [UInt8]
  let mlSeed: [UInt8]
  let random: [UInt8]
  let edPublic: [UInt8]
  let mlPublic: [UInt8]

  init?() {
    let edSeedValue = (0..<32).map { UInt8(truncatingIfNeeded: 0x53 &+ $0 &* 17) }
    let mlSeedValue = (0..<32).map { UInt8(truncatingIfNeeded: 0xa6 ^ ($0 &* 29)) }
    let randomValue = (0..<32).map { UInt8(truncatingIfNeeded: 0x31 &+ $0 &* 11) }

    var ed = [UInt8](repeating: 0, count: 32)
    let edCopied: Bool? = edSeedValue.withUnsafeBytes { seed in
      ed.withUnsafeMutableBytes { output in
        withEd25519SigningKey(seed: seed) { key in
          key.copyPublicKey(into: output)
        }
      }
    }
    guard edCopied == true else { return nil }

    var ml = [UInt8](repeating: 0, count: mldsa65PublicKeyByteCount)
    var keyWork = [Int32](repeating: 0, count: mldsa65SigningWorkCount)
    let mlGenerated = mlSeedValue.withUnsafeBytes { seed in
      ml.withUnsafeMutableBytes { output in
        keyWork.withUnsafeMutableBufferPointer { work in
          mldsa65GenerateKey(seed: seed, publicKey: output, secretKey: nil, work: work)
        }
      }
    }
    guard mlGenerated else { return nil }
    edSeed = edSeedValue
    mlSeed = mlSeedValue
    random = randomValue
    edPublic = ed
    mlPublic = ml
  }

  /// Sign the canonical domain-separated input of exactly `image` with both
  /// halves. The ML-DSA random input is fixed so one image has one stable
  /// signature in every evaluation of a deterministic fuzz run.
  func signature(image: [UInt8]) -> [UInt8]? {
    var input: [UInt8] = []
    input.reserveCapacity(image.count + 30)
    guard writeProbeSigningInput(
      imageLength: UInt64(image.count), imageByte: { image[Int($0)] },
      write: { index, byte in
        guard index == UInt64(input.count) else { return false }
        input.append(byte)
        return true
      }), input.count == image.count + 30
    else { return nil }

    var signature = [UInt8](repeating: 0, count: Int(ProbeDeviceSignatureLayout.bytes))
    var signed = false
    input.withUnsafeBytes { message in
      signature.withUnsafeMutableBytes { signatureBuffer in
        edSeed.withUnsafeBytes { edSeedBuffer in
          mlSeed.withUnsafeBytes { mlSeedBuffer in
            random.withUnsafeBytes { randomBuffer in
              let edOut = UnsafeMutableRawBufferPointer(
                rebasing: signatureBuffer[0..<Int(ProbeDeviceSignatureLayout.ed25519Bytes)])
              let mlOut = UnsafeMutableRawBufferPointer(
                rebasing: signatureBuffer[Int(ProbeDeviceSignatureLayout.ed25519Bytes)..<signatureBuffer.count])
              let edSigned: Bool? = withEd25519SigningKey(seed: edSeedBuffer) { key in
                key.sign(message, into: edOut)
              }
              var work = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
              let mlSigned = work.withUnsafeMutableBufferPointer { workBuffer in
                mldsa65Sign(
                  seed: mlSeedBuffer, message: message,
                  context: UnsafeRawBufferPointer(start: nil, count: 0), random: randomBuffer,
                  into: mlOut, work: workBuffer)
              }
              signed = edSigned == true && mlSigned
            }
          }
        }
      }
    }
    return signed ? signature : nil
  }

  func signedWire(image: [UInt8]) -> [UInt8]? {
    guard let signature = signature(image: image) else { return nil }
    return image + signature
  }
}

private struct ProbeSignedVariant {
  let label: String
  let image: [UInt8]
  let wire: [UInt8]
  let expected: String
  let hook: ProbeHook
  let hookIdentifier: UInt64
}

private struct ProbeVerifiedAdmissionFixture {
  let keys: ProbeVerifiedAdmissionKeys
  let train: ProbeTrainVersion
  let hardening: UInt64
  let image: [UInt8]
  let wire: [UInt8]
  let variants: [ProbeSignedVariant]

  init?() {
    guard let keysValue = ProbeVerifiedAdmissionKeys() else { return nil }
    let trainValue = ProbeFuzz.train
    let hardeningValue = ProbeHardeningPolicy.minimumWord(for: .x64)

    let text: [UInt8] = [0xf3, 0x0f, 0x1e, 0xfa, 0xc3]  // endbr64; ret
    let manifest = ProbeFuzz.soundManifest(.x64, hook: .audit, cost: 1000, identifier: 7)
    let image = ProbeFuzz.canonicalImage(.x64, text: text, entry: 0x1000, manifest: manifest)
    guard let wire = keysValue.signedWire(image: image) else { return nil }

    let manifestOffset = (0x1000 + text.count + 7) & ~7
    func variant(
      _ label: String, expected: String, hook: ProbeHook = .audit, hookIdentifier: UInt64 = 7,
      mutate: (inout [UInt8]) -> Void
    ) -> ProbeSignedVariant? {
      var changed = image
      mutate(&changed)
      guard let signed = keysValue.signedWire(image: changed) else { return nil }
      return ProbeSignedVariant(
        label: label, image: changed, wire: signed, expected: expected,
        hook: hook, hookIdentifier: hookIdentifier)
    }

    var made: [ProbeSignedVariant] = []
    if let valid = variant("valid", expected: ProbeAdmissionOutcomeName.admitted, mutate: { _ in }) {
      made.append(valid)
    }
    if let hookChanged = variant(
      "hook", expected: ProbeAdmissionOutcomeName.admitted, hook: .tracepoint,
      mutate: { image in image[manifestOffset + 5] = ProbeHook.tracepoint.rawValue })
    {
      made.append(hookChanged)
    }
    if let tokenChanged = variant(
      "hook-token", expected: ProbeAdmissionOutcomeName.admitted, hookIdentifier: 6,
      mutate: { image in image[manifestOffset + 28] ^= 1 })
    {
      made.append(tokenChanged)
    }
    if let trainChanged = variant(
      "train", expected: ProbeAdmissionOutcomeName.trainMismatch,
      mutate: { image in image[manifestOffset + 10] = image[manifestOffset + 10] == 1 ? 2 : 1 })
    {
      made.append(trainChanged)
    }
    if let hardeningChanged = variant(
      "hardening", expected: ProbeAdmissionOutcomeName.malformedManifest,
      mutate: { image in
        let word = ProbeHardeningPolicy.minimumWord(for: .x64) | (UInt64(1) << 16)
        for index in 0..<8 {
          image[manifestOffset + 12 + index] = UInt8(truncatingIfNeeded: word >> UInt64(8 * index))
        }
      })
    {
      made.append(hardeningChanged)
    }
    if let machineChanged = variant(
      "machine", expected: ProbeAdmissionOutcomeName.trainMismatch,
      mutate: { image in image[18] = 183 })
    {
      made.append(machineChanged)
    }
    if let entryChanged = variant(
      "entry-pad", expected: ProbeAdmissionOutcomeName.trainMismatch,
      mutate: { image in image[0x1000] ^= 1 })
    {
      made.append(entryChanged)
    }
    if let paddingChanged = variant(
      "padding", expected: ProbeAdmissionOutcomeName.trainMismatch,
      mutate: { image in image[0x1005] = 1 })
    {
      made.append(paddingChanged)
    }

    // A correctly signed canonical image for another Tarwin target is not
    // damaged evidence: authentication and train extraction can both succeed,
    // after which attachment to this x64 composition must classify the exact
    // target mismatch as malformed image structure rather than as a signature
    // or train failure.
    let foreignTexts: [(String, ProbeArchitecture, [UInt8])] = [
      // bti c; ret
      ("foreign-aarch64", .aarch64, [0x5f, 0x24, 0x03, 0xd5, 0xc0, 0x03, 0x5f, 0xd6]),
      // lpad 0; ret (jalr x0, 0(ra))
      ("foreign-rv64", .rv64, [0x17, 0x00, 0x00, 0x00, 0x67, 0x80, 0x00, 0x00]),
    ]
    for (label, architecture, foreignText) in foreignTexts {
      let foreignManifest = ProbeFuzz.soundManifest(
        architecture, hook: .audit, cost: 1000, identifier: 7)
      let foreignImage = ProbeFuzz.canonicalImage(
        architecture, text: foreignText, entry: 0x1000, manifest: foreignManifest)
      guard let foreignWire = keysValue.signedWire(image: foreignImage) else { return nil }
      made.append(
        ProbeSignedVariant(
          label: label, image: foreignImage, wire: foreignWire,
          expected: ProbeAdmissionOutcomeName.malformedImage,
          hook: .audit, hookIdentifier: 7))
    }
    guard made.count == 10 else { return nil }
    keys = keysValue
    train = trainValue
    hardening = hardeningValue
    self.image = image
    self.wire = wire
    variants = made
  }
}

private let probeVerifiedAdmissionFixture = ProbeVerifiedAdmissionFixture()

private func withAdmissionVerifier<R>(
  _ keys: ProbeVerifiedAdmissionKeys,
  thisDevice: Bool = true,
  keyRevoked: Bool = false,
  admissionTrain: ProbeTrainVersion?,
  imageRevoked: @escaping (ProbeBuildIdentifier) -> Bool = { _ in false },
  maximumImageBytes: UInt64 = 8192,
  _ body: (borrowing AdmissionVerifier) -> R
) -> R? {
  guard let scratchBytes64 = AdmissionVerifier.scratchBytes(imageBytes: maximumImageBytes),
    scratchBytes64 <= UInt64(Int.max)
  else { return nil }
  let scratch = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Int(scratchBytes64), alignment: 16)
  let work = UnsafeMutableBufferPointer<Int32>.allocate(
    capacity: AdmissionVerifier.workElementCount)
  work.initialize(repeating: 0)
  defer {
    scratch.deallocate()
    work.deallocate()
  }

  var answer: R?
  keys.edPublic.withUnsafeBytes { ed in
    keys.mlPublic.withUnsafeBytes { ml in
      let trust = ProbeMemoryVerificationTrust(
        ed25519Key: ed, mldsa65Key: ml, thisDevice: thisDevice,
        keyRevoked: keyRevoked, admissionTrain: admissionTrain, imageRevoked: imageRevoked)
      if let verifier = AdmissionVerifier(
        trust: trust, maximumImageBytes: maximumImageBytes,
        scratch: scratch, work: work)
      {
        answer = body(verifier)
      }
    }
  }
  return answer
}

private func admissionOfWire(
  _ wire: [UInt8], keys: ProbeVerifiedAdmissionKeys,
  thisDevice: Bool = true, keyRevoked: Bool = false,
  admissionTrain: ProbeTrainVersion?,
  architecture: ProbeArchitecture = .x64, hardening: UInt64, train: ProbeTrainVersion,
  imageRevoked: @escaping (ProbeBuildIdentifier) -> Bool = { _ in false }
) -> ProbeWireAdmission? {
  var answer: ProbeWireAdmission?
  wire.withUnsafeBytes { wireBuffer in
    answer = withAdmissionVerifier(
      keys, thisDevice: thisDevice, keyRevoked: keyRevoked,
      admissionTrain: admissionTrain, imageRevoked: imageRevoked
    ) { verifier in
      admitVerifiedProbeAttachWire(
        wireBuffer, verifier: verifier, architecture: architecture,
        hardening: hardening, train: train)
    }
  }
  return answer
}

private func requireAdmission(
  _ evaluation: inout FuzzEvaluation, _ admission: ProbeWireAdmission?, expected: String
) {
  guard let admission else {
    evaluation.fail("verified-admission-fixture-invalid")
    return
  }
  evaluation.require(
    probeAdmissionKind(admission) == expected, "verified-admission-outcome-differs")
  evaluation.edge("verified-admission:\(probeAdmissionKind(admission))")
}

private func checkAdmittedImage(
  _ evaluation: inout FuzzEvaluation, admission: ProbeWireAdmission?,
  fixture: ProbeVerifiedAdmissionFixture, hook: ProbeHook = .audit, hookIdentifier: UInt64 = 7,
  executableBytes: UInt64 = 5
) {
  guard let admission, let admitted = admission.admittedImage else { return }
  evaluation.require(
    admitted.layout.executableBytes == executableBytes
      && admitted.manifest.architecture == .x64
      && admitted.manifest.train == fixture.train
      && admitted.manifest.hardening == fixture.hardening
      && admitted.manifest.worstCaseCost == 1000
      && admitted.manifest.mapCount == 0,
    "verified-admission-image-differs")
  evaluation.require(
    verifiedProbeImageMatchesAttachment(
      admitted, hook: hook, hookIdentifier: hookIdentifier, mapCount: 0),
    "verified-attachment-match-differs")
  evaluation.require(
    !verifiedProbeImageMatchesAttachment(
      admitted, hook: hook == .audit ? .tracepoint : .audit,
      hookIdentifier: hookIdentifier, mapCount: 0)
      && !verifiedProbeImageMatchesAttachment(
        admitted, hook: hook, hookIdentifier: hookIdentifier ^ 1, mapCount: 0)
      && !verifiedProbeImageMatchesAttachment(
        admitted, hook: hook, hookIdentifier: hookIdentifier, mapCount: 1),
    "verified-attachment-match-differs")
}

private final class ProbeAdmissionRevocationCounter {
  var lookups = 0
}

private final class ProbeVerifiedAdmissionBusyHold: @unchecked Sendable {
  private let lock = NSLock()
  private var enabled = false
  private var held = false
  let entered = DispatchSemaphore(value: 0)
  let release = DispatchSemaphore(value: 0)

  func enable() {
    lock.lock()
    enabled = true
    lock.unlock()
  }

  /// Park exactly the first verification-time key lookup. Verifier construction
  /// reads the key extents before the hold is enabled, so construction cannot
  /// consume the rendezvous whose CAS occupancy is under test.
  func holdOnce() {
    lock.lock()
    let shouldHold = enabled && !held
    if shouldHold { held = true }
    lock.unlock()
    guard shouldHold else { return }
    entered.signal()
    _ = release.wait(timeout: .now() + 20)
  }

  func releaseFirst() { release.signal() }
}

private struct ProbeVerifiedAdmissionBusyTrust: ProbeVerificationTrust {
  let ed25519Key: UnsafeRawBufferPointer
  let mldsa65Key: UnsafeRawBufferPointer
  let thisDevice: Bool
  let admissionTrain: ProbeTrainVersion?
  let hold: ProbeVerifiedAdmissionBusyHold

  func probeEd25519PublicKey() -> UnsafeRawBufferPointer {
    hold.holdOnce()
    return ed25519Key
  }

  func probeMLDSA65PublicKey() -> UnsafeRawBufferPointer { mldsa65Key }
  func probeDeviceKeyIsLocal() -> Bool { thisDevice }
  func probeDeviceKeyRevoked() -> Bool { false }
  func probeImageRevoked(_ identifier: ProbeBuildIdentifier) -> Bool { false }
  func probeAdmissionTrain() -> ProbeTrainVersion? { admissionTrain }
  func probeAdmissionFacts(image identifier: ProbeBuildIdentifier) -> ProbeAdmissionFacts? {
    guard let admissionTrain else { return nil }
    return ProbeAdmissionFacts(train: admissionTrain, deviceKeyRevoked: false, imageRevoked: false)
  }
}

private final class ProbeVerifiedAdmissionThread<T>: @unchecked Sendable {
  private struct Body: @unchecked Sendable { let run: () -> T }
  private let done = DispatchSemaphore(value: 0)
  private var value: T?

  init(_ body: @escaping () -> T) {
    let job = Body(run: body)
    Thread.detachNewThread {
      self.value = job.run()
      self.done.signal()
    }
  }

  func result() -> T? {
    guard done.wait(timeout: .now() + 20) == .success else { return nil }
    return value
  }
}

public enum ProbeVerifiedAdmissionFuzz: FuzzTarget {
  public static let name = "probe-verified-admission"
  public static let surface = "probe-verified-attach-wire"
  public static let maximumInputBytes = 128
  public static let failureVocabulary = [
    "verified-admission-fixture-invalid", "verified-admission-outcome-differs",
    "verified-admission-image-differs", "verified-attachment-match-differs",
    "verified-admission-unsigned-structure-trusted",
    "verified-admission-overlap-admitted", "verified-admission-overlap-rewrote",
    "verified-admission-overlap-evidence-read",
    "verified-admission-revocation-race-missed", "verified-admission-busy-differs",
    "verified-admission-workspace-not-released",
  ]

  static func wireSurface(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "wire")
    guard let fixture = probeVerifiedAdmissionFixture else {
      evaluation.fail("verified-admission-fixture-invalid")
      return evaluation
    }

    let mode = bytes.u8() % 6
    var wire = fixture.wire
    var expected = ProbeAdmissionOutcomeName.admitted
    var architecture: ProbeArchitecture = .x64
    var hardening = fixture.hardening
    var train = fixture.train
    var structuralTamper = false

    switch mode {
    case 0:
      // Correctly signed bytes are still only evidence for the exact running
      // target, hardening word and train named by the caller.
      switch bytes.u8() % 4 {
      case 1:
        architecture = bytes.u8() & 1 == 0 ? .aarch64 : .rv64
        expected = ProbeAdmissionOutcomeName.malformedImage
      case 2:
        hardening ^= UInt64(1) << UInt64(bytes.u8() % 64)
        if hardening == fixture.hardening { hardening ^= 1 }
        expected = hardening == fixture.hardening
          ? ProbeAdmissionOutcomeName.admitted : ProbeAdmissionOutcomeName.malformedManifest
      case 3:
        train = ProbeTrainVersion(
          year: fixture.train.year, month: fixture.train.month,
          week: fixture.train.week == 1 ? 2 : 1)
        expected = ProbeAdmissionOutcomeName.malformedManifest
      default:
        break
      }
    case 1:
      // Any post-signing image change is a signature failure. This surface
      // deliberately damages executable and ELF-structure bytes: if the loader
      // interpreted them first it would answer train/image structure instead.
      let at = Int(bytes.u16()) % max(fixture.image.count, 1)
      let change = bytes.u8()
      wire[at] ^= change
      structuralTamper = change != 0
      expected = change == 0
        ? ProbeAdmissionOutcomeName.admitted : ProbeAdmissionOutcomeName.signatureInvalid
    case 2:
      let imageBytes = fixture.image.count
      let at = imageBytes + Int(bytes.u16()) % Int(ProbeDeviceSignatureLayout.bytes)
      let change = bytes.u8()
      wire[at] ^= change
      expected = change == 0
        ? ProbeAdmissionOutcomeName.admitted : ProbeAdmissionOutcomeName.signatureInvalid
    case 3:
      let length = min(wire.count, Int(bytes.u16()) % (wire.count + 1))
      wire = Array(wire.prefix(length))
      if length == fixture.wire.count {
        expected = ProbeAdmissionOutcomeName.admitted
      } else if length <= Int(ProbeDeviceSignatureLayout.bytes) {
        expected = ProbeAdmissionOutcomeName.malformedWire
      } else {
        // A shorter resident wire still has a signature-sized suffix unless it
        // is shorter than that suffix itself. The suffix is shifted image or
        // signature bytes, so authentication must fail before structure.
        expected = ProbeAdmissionOutcomeName.signatureInvalid
      }
    case 4:
      // The wire length itself is the image/signature delimiter. Extra bytes
      // therefore move the signature window rather than forming a trailing
      // byte error; authentication of the shifted pair must fail.
      wire += [UInt8](repeating: bytes.u8(), count: 1 + Int(bytes.u8() % 16))
      expected = ProbeAdmissionOutcomeName.signatureInvalid
    default:
      // Exchanging bytes across the Ed25519/ML-DSA boundary is not a new
      // encoding: each fixed half authenticates exactly its own bytes.
      let first = fixture.image.count + Int(bytes.u8() % 64)
      let second = fixture.image.count + Int(ProbeDeviceSignatureLayout.ed25519Bytes)
        + Int(bytes.u16() % UInt16(ProbeDeviceSignatureLayout.mldsa65Bytes))
      if first != second {
        let unchanged = wire[first] == wire[second]
        wire.swapAt(first, second)
        expected = unchanged
          ? ProbeAdmissionOutcomeName.admitted : ProbeAdmissionOutcomeName.signatureInvalid
      }
    }

    let admission = admissionOfWire(
      wire, keys: fixture.keys, admissionTrain: fixture.train,
      architecture: architecture, hardening: hardening, train: train)
    requireAdmission(&evaluation, admission, expected: expected)
    evaluation.edge("wire:mode:\(mode)")
    if expected == ProbeAdmissionOutcomeName.admitted {
      checkAdmittedImage(&evaluation, admission: admission, fixture: fixture)
    }
    if structuralTamper {
      evaluation.require(
        probeAdmissionKind(admission ?? .malformedWire) == ProbeAdmissionOutcomeName.signatureInvalid,
        "verified-admission-unsigned-structure-trusted")
    }
    evaluation.outcome = "wire:\(probeAdmissionKind(admission ?? .malformedWire))"
    evaluation.edge("outcome:\(evaluation.outcome)")
    return evaluation
  }

  static func trustSurface(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "trust")
    guard let fixture = probeVerifiedAdmissionFixture else {
      evaluation.fail("verified-admission-fixture-invalid")
      return evaluation
    }

    let selector = bytes.u8()
    let thisDevice = selector & 1 == 0
    let keyRevoked = selector & 2 != 0
    let initiallyRevoked = selector & 4 != 0
    let postRevoked = selector & 8 != 0
    let trainMode = (selector >> 4) % 3
    let trustTrain: ProbeTrainVersion?
    switch trainMode {
    case 1:
      trustTrain = nil
    case 2:
      trustTrain = ProbeTrainVersion(
        year: fixture.train.year, month: fixture.train.month,
        week: fixture.train.week == 1 ? 2 : 1)
    default:
      trustTrain = fixture.train
    }

    let counter = ProbeAdmissionRevocationCounter()
    let imageRevoked: (ProbeBuildIdentifier) -> Bool = { _ in
      counter.lookups += 1
      return initiallyRevoked || (postRevoked && counter.lookups > 1)
    }

    // The oracle is the priority order fixed by the implementation contract:
    // absent train evidence first, then the one pre-cryptography revocation
    // snapshot, device provenance inside the primitive, the post-cryptography
    // snapshot, and exact train equality.
    let expected: String
    if trustTrain == nil {
      expected = ProbeAdmissionOutcomeName.trainUnavailable
    } else if keyRevoked {
      expected = ProbeAdmissionOutcomeName.signerRevoked
    } else if initiallyRevoked {
      expected = ProbeAdmissionOutcomeName.imageRevoked
    } else if !thisDevice {
      expected = ProbeAdmissionOutcomeName.foreignDevice
    } else if postRevoked {
      expected = ProbeAdmissionOutcomeName.imageRevoked
    } else if trustTrain != fixture.train {
      expected = ProbeAdmissionOutcomeName.trainMismatch
    } else {
      expected = ProbeAdmissionOutcomeName.admitted
    }

    let admission = admissionOfWire(
      fixture.wire, keys: fixture.keys, thisDevice: thisDevice, keyRevoked: keyRevoked,
      admissionTrain: trustTrain, hardening: fixture.hardening, train: fixture.train,
      imageRevoked: imageRevoked)
    requireAdmission(&evaluation, admission, expected: expected)
    evaluation.edge(
      "trust:\(thisDevice ? "local" : "foreign"):\(keyRevoked ? "key-revoked" : "key-live"):\(trainMode)")

    if postRevoked && !initiallyRevoked && !keyRevoked && trustTrain == fixture.train && thisDevice {
      evaluation.require(counter.lookups == 2, "verified-admission-revocation-race-missed")
    }
    if expected == ProbeAdmissionOutcomeName.admitted {
      checkAdmittedImage(&evaluation, admission: admission, fixture: fixture)
    }
    evaluation.outcome = "trust:\(probeAdmissionKind(admission ?? .malformedWire))"
    evaluation.edge("outcome:\(evaluation.outcome)")
    return evaluation
  }

  static func signedVariantSurface(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "signed")
    guard let fixture = probeVerifiedAdmissionFixture else {
      evaluation.fail("verified-admission-fixture-invalid")
      return evaluation
    }

    let variant = fixture.variants[Int(bytes.u8()) % fixture.variants.count]
    var wire = variant.wire
    var expected = variant.expected
    let tamper = bytes.u8()
    if tamper != 0 {
      let at = Int(bytes.u16()) % wire.count
      let change = tamper == 1 ? bytes.u8() : tamper
      wire[at] ^= change
      expected = change == 0 ? variant.expected : ProbeAdmissionOutcomeName.signatureInvalid
    }

    let admission = admissionOfWire(
      wire, keys: fixture.keys, admissionTrain: fixture.train,
      hardening: fixture.hardening, train: fixture.train)
    requireAdmission(&evaluation, admission, expected: expected)
    evaluation.edge("signed:variant:\(variant.label)")

    if tamper != 0 && expected == ProbeAdmissionOutcomeName.signatureInvalid {
      evaluation.require(
        probeAdmissionKind(admission ?? .malformedWire) == ProbeAdmissionOutcomeName.signatureInvalid,
        "verified-admission-unsigned-structure-trusted")
    }
    if expected == ProbeAdmissionOutcomeName.admitted {
      checkAdmittedImage(
        &evaluation, admission: admission, fixture: fixture,
        hook: variant.hook, hookIdentifier: variant.hookIdentifier)
    }
    evaluation.outcome = "signed:\(probeAdmissionKind(admission ?? .malformedWire))"
    evaluation.edge("outcome:\(evaluation.outcome)")
    return evaluation
  }

  /// Exercise the fixed workspace's non-sleeping occupancy rule. A first
  /// verification is parked after its compare-and-swap succeeds; a second
  /// wire or raw verification must answer busy immediately, and a third after
  /// the first completes must find the workspace released. The input chooses
  /// the second surface and whether first/late trust evidence is local.
  static func busySurface(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "busy")
    guard let fixture = probeVerifiedAdmissionFixture else {
      evaluation.fail("verified-admission-fixture-invalid")
      return evaluation
    }

    let selector = bytes.u8()
    let secondUsesWire = selector & 1 == 0
    let thisDevice = selector & 2 == 0
    let maximumImageBytes: UInt64 = 8192
    typealias BusyVerifier = ProbeSignatureVerifier<ProbeVerifiedAdmissionBusyTrust>
    guard let scratchCount64 = BusyVerifier.scratchBytes(imageBytes: maximumImageBytes),
      scratchCount64 <= UInt64(Int.max)
    else {
      evaluation.fail("verified-admission-fixture-invalid")
      return evaluation
    }

    fixture.keys.edPublic.withUnsafeBytes { ed in
      fixture.keys.mlPublic.withUnsafeBytes { ml in
        let hold = ProbeVerifiedAdmissionBusyHold()
        let trust = ProbeVerifiedAdmissionBusyTrust(
          ed25519Key: ed, mldsa65Key: ml, thisDevice: thisDevice,
          admissionTrain: fixture.train, hold: hold)
        let scratch = UnsafeMutableRawBufferPointer.allocate(
          byteCount: Int(scratchCount64), alignment: 16)
        scratch.initializeMemory(as: UInt8.self, repeating: 0)
        let work = UnsafeMutableBufferPointer<Int32>.allocate(
          capacity: BusyVerifier.workElementCount)
        work.initialize(repeating: 0)
        defer {
          scratch.deallocate()
          work.deallocate()
        }
        guard let verifier = BusyVerifier(
          trust: trust, maximumImageBytes: maximumImageBytes, scratch: scratch, work: work)
        else {
          evaluation.fail("verified-admission-fixture-invalid")
          return
        }

        let verifierStorage = UnsafeMutablePointer<BusyVerifier>.allocate(capacity: 1)
        verifierStorage.initialize(to: verifier)
        defer {
          verifierStorage.deinitialize(count: 1)
          verifierStorage.deallocate()
        }
        hold.enable()

        let signature = Array(fixture.wire[fixture.image.count...])
        let image = fixture.image
        let first = ProbeVerifiedAdmissionThread {
          image.withUnsafeBytes { imageBuffer in
            signature.withUnsafeBytes { signatureBuffer in
              unsafe verifierStorage.pointee.verify(
                image: imageBuffer, signature: signatureBuffer)
            }
          }
        }
        guard hold.entered.wait(timeout: .now() + 20) == .success else {
          hold.releaseFirst()
          evaluation.fail("verified-admission-busy-differs")
          return
        }

        let secondKind: String
        if secondUsesWire {
          let second = fixture.wire.withUnsafeBytes {
            admitVerifiedProbeAttachWire(
              $0, verifier: verifierStorage.pointee, architecture: .x64,
              hardening: fixture.hardening, train: fixture.train)
          }
          secondKind = probeAdmissionKind(second)
        } else {
          let second = image.withUnsafeBytes { imageBuffer in
            signature.withUnsafeBytes { signatureBuffer in
              unsafe verifierStorage.pointee.verify(
                image: imageBuffer, signature: signatureBuffer)
            }
          }
          secondKind = probeVerificationKind(second)
        }
        evaluation.require(
          secondKind == ProbeAdmissionOutcomeName.busy, "verified-admission-busy-differs")
        evaluation.edge("busy:second:\(secondUsesWire ? "wire" : "verification")")
        hold.releaseFirst()

        guard let firstResult = first.result() else {
          evaluation.fail("verified-admission-busy-differs")
          return
        }
        let firstExpected = thisDevice
          ? ProbeAdmissionOutcomeName.admitted : ProbeAdmissionOutcomeName.foreignDevice
        evaluation.require(
          probeVerificationKind(firstResult) == firstExpected,
          "verified-admission-busy-differs")
        evaluation.edge("busy:first:\(probeVerificationKind(firstResult))")

        // Busy is occupancy evidence, not a sticky failure of the workspace.
        // Once the held verification leaves, the same verifier admits the same
        // correctly signed wire under the same trust facts.
        let released = fixture.wire.withUnsafeBytes {
          admitVerifiedProbeAttachWire(
            $0, verifier: verifierStorage.pointee, architecture: .x64,
            hardening: fixture.hardening, train: fixture.train)
        }
        evaluation.require(
          probeAdmissionKind(released) == firstExpected,
          "verified-admission-workspace-not-released")
        evaluation.edge("busy:released:\(probeAdmissionKind(released))")
        evaluation.outcome = "busy:\(secondKind)"
        evaluation.edge("outcome:\(evaluation.outcome)")
      }
    }
    return evaluation
  }

  /// Build one deliberate verification-memory layout. Positive layouts are
  /// byte-disjoint, either with wide separation or with extents exactly adjacent
  /// at their end/start boundaries; negative layouts overlap one of the fifteen
  /// pairs of image, signature, public-key, canonical-input scratch or ML-DSA
  /// work extents by a controlled nonzero byte count. The verifier must classify
  /// every overlap before digesting or cryptography rather than rewriting or
  /// trusting the evidence, while exact adjacency remains valid storage.
  static func storageSurface(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "storage")
    guard let fixture = probeVerifiedAdmissionFixture else {
      evaluation.fail("verified-admission-fixture-invalid")
      return evaluation
    }

    let mode = Int(bytes.u8() % 17)
    // Multiples of four keep an overlapped ML-DSA work allocation correctly
    // aligned for Int32 while still giving the input control of the nonzero
    // overlap width (4 through 28 bytes).
    let overlap = 4 * (1 + Int(bytes.u8() % 7))
    let maximumImageBytes: UInt64 = 8192
    guard let scratchCount64 = AdmissionVerifier.scratchBytes(imageBytes: maximumImageBytes),
      scratchCount64 <= UInt64(Int.max)
    else {
      evaluation.fail("verified-admission-fixture-invalid")
      return evaluation
    }
    let scratchCount = Int(scratchCount64)
    let imageCount = fixture.image.count
    let signatureCount = Int(ProbeDeviceSignatureLayout.bytes)
    let signature = Array(fixture.wire[imageCount...])
    let labels = ["scratch", "signature", "ed25519-key", "mldsa65-key", "work", "image"]
    let spacing = 0x4000
    var positions = (0..<labels.count).map { $0 * spacing }
    var overlapName = "disjoint"

    if mode == 16 {
      // Exact adjacency is not overlap: the half-open end of one extent is the
      // start of the next. Put the aligned Int32 work lanes first, then pack
      // every byte extent directly behind them. This layout leaves no slack in
      // which an implementation can hide an off-by-one end comparison.
      let workBytes = AdmissionVerifier.workElementCount * MemoryLayout<Int32>.stride
      positions = [Int](repeating: 0, count: labels.count)
      positions[4] = 0
      positions[0] = positions[4] + workBytes
      positions[1] = positions[0] + scratchCount
      positions[2] = positions[1] + signatureCount
      positions[3] = positions[2] + fixture.keys.edPublic.count
      positions[5] = positions[3] + fixture.keys.mlPublic.count
      overlapName = "adjacent"
    } else if mode != 0 {
      var pairs: [(Int, Int)] = []
      for first in 0..<labels.count {
        for second in (first + 1)..<labels.count {
          pairs.append((first, second))
        }
      }
      let (first, second) = pairs[(mode - 1) % pairs.count]
      positions[second] = positions[first] + overlap
      overlapName = "\(labels[first])-\(labels[second])"
    }
    let positiveLayout = mode == 0 || mode == 16

    let storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: labels.count * spacing + spacing, alignment: 16)
    defer { storage.deallocate() }
    let base = storage.baseAddress!
    base.initializeMemory(as: UInt8.self, repeating: 0, count: storage.count)

    func copy(_ bytes: [UInt8], at position: Int) {
      bytes.withUnsafeBytes { source in
        UnsafeMutableRawBufferPointer(start: base + position, count: bytes.count)
          .copyMemory(from: source)
      }
    }
    copy(fixture.image, at: positions[5])
    copy(signature, at: positions[1])
    copy(fixture.keys.edPublic, at: positions[2])
    copy(fixture.keys.mlPublic, at: positions[3])

    let scratch = UnsafeMutableRawBufferPointer(
      start: base + positions[0], count: scratchCount)
    let signatureBuffer = UnsafeRawBufferPointer(
      start: base + positions[1], count: signatureCount)
    let edKey = UnsafeRawBufferPointer(
      start: base + positions[2], count: fixture.keys.edPublic.count)
    let mlKey = UnsafeRawBufferPointer(
      start: base + positions[3], count: fixture.keys.mlPublic.count)
    let work = UnsafeMutableBufferPointer<Int32>(
      start: (base + positions[4]).assumingMemoryBound(to: Int32.self),
      count: AdmissionVerifier.workElementCount)
    let imageBuffer = UnsafeRawBufferPointer(
      start: base + positions[5], count: imageCount)

    let evidenceLookups = ProbeAdmissionRevocationCounter()
    let trust = ProbeMemoryVerificationTrust(
      ed25519Key: edKey, mldsa65Key: mlKey, thisDevice: true,
      keyRevoked: false, admissionTrain: fixture.train,
      imageRevoked: { _ in
        evidenceLookups.lookups += 1
        return false
      })
    let storageBefore = Array(UnsafeRawBufferPointer(start: base, count: storage.count))
    var verification: ProbeImageVerification?
    if let verifier = AdmissionVerifier(
      trust: trust, maximumImageBytes: maximumImageBytes,
      scratch: scratch, work: work)
    {
      verification = unsafe verifier.verify(image: imageBuffer, signature: signatureBuffer)
    }
    guard let verification else {
      evaluation.fail("verified-admission-fixture-invalid")
      return evaluation
    }

    let expected = positiveLayout
      ? ProbeAdmissionOutcomeName.admitted : ProbeAdmissionOutcomeName.malformedWire
    evaluation.require(
      probeVerificationKind(verification) == expected,
      positiveLayout ? "verified-admission-outcome-differs" : "verified-admission-overlap-admitted")
    if positiveLayout {
      // A valid disjoint layout still reaches the pre- and post-cryptography
      // admission snapshots exactly once each.
      evaluation.require(evidenceLookups.lookups == 2, "verified-admission-outcome-differs")
    } else {
      // Overlap is malformed storage, not merely bad cryptographic evidence:
      // the verifier must classify it before digesting the image and therefore
      // before either revocation publication lookup.
      evaluation.require(
        evidenceLookups.lookups == 0, "verified-admission-overlap-evidence-read")
      let storageAfter = Array(UnsafeRawBufferPointer(start: base, count: storage.count))
      evaluation.require(storageAfter == storageBefore, "verified-admission-overlap-rewrote")
    }
    let layoutKind = positiveLayout ? (mode == 16 ? "adjacent" : "disjoint") : "overlap"
    evaluation.edge(
      "storage:\(layoutKind):\(positiveLayout ? probeVerificationKind(verification) : overlapName)")
    evaluation.outcome = "storage:\(probeVerificationKind(verification))"
    evaluation.edge("outcome:\(evaluation.outcome)")
    return evaluation
  }

  /// Exercise the detached-pair admission form the production kernel attach
  /// path uses (PR-100): `KernelProbeContext` copies the wire into one pinned
  /// slot but hands admission two independent extents, the image half and the
  /// signature half, through `admitVerifiedProbeImage`. Unlike the wire form,
  /// the two extents do not share one delimiter, so their lengths are
  /// independent attacker-influenced facts: the signature may be short, long
  /// or exactly sized while the image is empty, oversized, truncated, extended
  /// or one of the correctly signed variants, and either half may be exchanged
  /// for the matching half of another signed image. Every combination is
  /// judged against the verifier and canonical-image contracts: length shape
  /// failures are malformed input before cryptography, authentic bytes of one
  /// image paired with the signature of another are a signature failure, and
  /// only the exact signed pair admits.
  static func pairSurface(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "pair")
    guard let fixture = probeVerifiedAdmissionFixture else {
      evaluation.fail("verified-admission-fixture-invalid")
      return evaluation
    }

    let signatureCount = Int(ProbeDeviceSignatureLayout.bytes)
    let exactSignature = Array(fixture.wire[fixture.image.count...])
    var image = fixture.image
    var signature = exactSignature
    var expected = ProbeAdmissionOutcomeName.admitted

    let mode = bytes.u8() % 8
    // The workspace exactness boundary is part of admission: an image whose
    // length is exactly the verifier's maximum remains admissible, because
    // residency is a byte comparison rather than a padded allocation class.
    let tightWorkspace = bytes.u8() & 1 == 1
    switch mode {
    case 0:
      // The exact detached pair admits, as the resident kernel copy does.
      break
    case 1:
      // A detached signature shorter than the hybrid layout is malformed
      // input, never a truncated wire artifact.
      let drop = 1 + Int(bytes.u8()) % signatureCount
      signature = Array(signature.prefix(signatureCount - drop))
      expected = ProbeAdmissionOutcomeName.malformedWire
    case 2:
      // So is one extended beyond it: length exactness is part of the
      // detachedSignature contract rather than a trailing-byte tolerance.
      signature += [UInt8](repeating: bytes.u8(), count: 1 + Int(bytes.u8() % 16))
      expected = ProbeAdmissionOutcomeName.malformedWire
    case 3:
      // An empty image half is malformed input before the signature is
      // consulted; a nonempty truncated image no longer matches the input the
      // signature covers because the canonical signing input embeds the exact
      // image length.
      let length = Int(bytes.u16()) % (fixture.image.count + 1)
      image = Array(image.prefix(length))
      expected = length == 0
        ? ProbeAdmissionOutcomeName.malformedWire
        : length == fixture.image.count
          ? ProbeAdmissionOutcomeName.admitted : ProbeAdmissionOutcomeName.signatureInvalid
    case 4:
      // Extra bytes inside the image extent are part of the authenticated
      // input, so the exact signature of the unextended image must fail even
      // when the extension is zero-valued.
      image += [UInt8](repeating: 0, count: 1 + Int(bytes.u8() % 16))
      expected = ProbeAdmissionOutcomeName.signatureInvalid
    case 5:
      // Pairing the valid image with another signed variant's exact signature,
      // or a variant image with the valid signature, mixes two authentic
      // artifacts. Authentication is over one byte string, so every mixture
      // fails as a signature rather than admitting either half's evidence.
      // Variants are distinct images, and the valid image is index zero.
      let other = 1 + Int(bytes.u8()) % (fixture.variants.count - 1)
      if bytes.u8() & 1 == 0 {
        signature = Array(fixture.variants[other].wire[fixture.variants[other].image.count...])
      } else {
        image = fixture.variants[other].image
      }
      expected = ProbeAdmissionOutcomeName.signatureInvalid
    case 6:
      // An image half larger than the verifier's fixed workspace is malformed
      // input however its bytes are signed; padding with zeroes keeps the
      // original signature authentic for a smaller image yet irrelevant here.
      let maximumImageBytes: UInt64 = 8192
      if image.count <= Int(maximumImageBytes) {
        image += [UInt8](
          repeating: 0, count: Int(maximumImageBytes) + 1 - image.count)
      }
      expected = ProbeAdmissionOutcomeName.malformedWire
    default:
      // Any post-signing change inside the signature half, including one in
      // the ML-DSA part, fails authentication; a zero XOR is no change.
      let at = Int(bytes.u16()) % signatureCount
      let change = bytes.u8()
      signature[at] ^= change
      expected = change == 0
        ? ProbeAdmissionOutcomeName.admitted : ProbeAdmissionOutcomeName.signatureInvalid
    }

    // Tight sizing is an exact-fit admission probe, so it applies only where
    // the exact pair is presented; sizing the workspace to a mutated or
    // oversized image would measure the mutation rather than the boundary.
    let maximumImageBytes: UInt64 = tightWorkspace && mode == 0 ? UInt64(image.count) : 8192
    var admission: ProbeWireAdmission?
    image.withUnsafeBytes { imageBuffer in
      signature.withUnsafeBytes { signatureBuffer in
        admission = withAdmissionVerifier(
          fixture.keys, admissionTrain: fixture.train,
          maximumImageBytes: maximumImageBytes
        ) { verifier in
          admitVerifiedProbeImage(
            image: imageBuffer, signature: signatureBuffer, verifier: verifier,
            architecture: .x64, hardening: fixture.hardening, train: fixture.train)
        }
      }
    }
    requireAdmission(&evaluation, admission, expected: expected)
    evaluation.edge("pair:mode:\(mode)")
    if expected == ProbeAdmissionOutcomeName.admitted {
      checkAdmittedImage(&evaluation, admission: admission, fixture: fixture)
    }
    evaluation.outcome = "pair:\(probeAdmissionKind(admission ?? .malformedWire))"
    evaluation.edge("outcome:\(evaluation.outcome)")
    return evaluation
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    switch bytes.u8() % 6 {
    case 0: return wireSurface(&bytes)
    case 1: return trustSurface(&bytes)
    case 2: return signedVariantSurface(&bytes)
    case 3: return storageSurface(&bytes)
    case 4: return busySurface(&bytes)
    default: return pairSurface(&bytes)
    }
  }

  public static func seeds() -> [[UInt8]] {
    var out: [[UInt8]] = []
    // Wire facts: exact facts, wrong target, wrong hardening, wrong train.
    out.append([0, 0, 0])
    out.append([0, 0, 1, 0])
    out.append([0, 0, 2, 0, 0])
    out.append([0, 0, 3])
    // Post-signing image and signature damage; truncation and extension.
    out.append([0, 1, 0, 0, 1])
    out.append([0, 1, 0x10, 0, 0x80])
    out.append([0, 2, 0, 0, 1])
    out.append([0, 3, 0, 0])
    out.append([0, 3, 0xff, 0xff])
    out.append([0, 3, 0xa0, 0x0f])
    out.append([0, 4, 0xaa, 0])
    out.append([0, 5, 0, 1, 0])
    // Trust: positive, foreign key, revoked key, revoked image, absent train,
    // wrong train, and revocation first visible only after cryptography.
    out.append([1, 0])
    out.append([1, 1])
    out.append([1, 2])
    out.append([1, 4])
    out.append([1, 0x10])
    out.append([1, 0x20])
    out.append([1, 8])
    // Correctly signed variants: valid, hook, token, train, hardening,
    // machine, entry landing pad, canonical padding and the two foreign-target
    // images. The final byte in the first pair post-signing-damages the valid
    // image.
    for variant in 0..<10 as Range<UInt8> { out.append([2, variant, 0]) }
    out.append([2, 0, 1, 0x10, 0, 1])
    out.append([2, 6, 1, 0, 0, 1])
    // Storage: widely separated disjoint extents, exact end/start adjacency,
    // and every one of the fifteen pairwise overlaps of scratch, signature,
    // keys, work and image.
    for mode in 0..<17 as Range<UInt8> { out.append([3, mode, 0]) }
    // Busy workspace occupancy: raw and attach-wire second surfaces, each
    // with local and foreign device-key evidence, then released reuse.
    for selector in 0..<4 as Range<UInt8> { out.append([4, selector]) }
    // Detached pair: the exact pair, short and long signature halves, empty
    // and truncated images, zero-extended images, both mixture directions,
    // an oversized image half and one-bit signature damage.
    out.append([5, 0])
    out.append([5, 0, 1])
    out.append([5, 1, 0, 0])
    out.append([5, 1, 0, 0xff])
    out.append([5, 2, 0, 0xaa, 0])
    out.append([5, 3, 0, 0, 0])
    out.append([5, 3, 0, 0x10, 0])
    out.append([5, 3, 0, 0xff, 0xff])
    out.append([5, 4, 0, 0])
    out.append([5, 5, 0, 0, 0])
    out.append([5, 5, 0, 0, 1])
    out.append([5, 5, 0, 4, 0])
    out.append([5, 6])
    out.append([5, 7, 0, 0, 0, 1])
    out.append([5, 7, 0, 0xff, 0xff, 0x80])
    return out
  }
}
