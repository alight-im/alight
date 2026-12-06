import Synchronization
import TarwinProbe
import TarwinProbeSecurity

// Device-key probe authentication at the kernel composition boundary
// (Tarwin §27.4 rule 2 with §25.3). The cryptographic primitive already
// proves the two signature halves; this verifier supplies what the primitive
// cannot know: where the trusted public key halves come from, whether they
// are this device's probe-role key, whether the key or exact image build is
// revoked, and which fixed verification workspace serializes concurrent
// attaches. No key bytes, image bytes or mutable workspace are copied into
// the verifier.

/// The composition's trust source for probe verification. Implementations
/// are expected to be pinned kernel objects whose answers are stable for one
/// verification; key buffers are immutable trusted device-key material, not
/// bytes taken from the signed artifact. `probeImageRevoked` is the current
/// train revocation list's lookup of the BLAKE3-256 build identifier.
public protocol ProbeVerificationTrust {
  func probeEd25519PublicKey() -> UnsafeRawBufferPointer
  func probeMLDSA65PublicKey() -> UnsafeRawBufferPointer
  func probeDeviceKeyIsLocal() -> Bool
  func probeDeviceKeyRevoked() -> Bool
  func probeImageRevoked(_ identifier: ProbeBuildIdentifier) -> Bool
  /// The exact running train a probe manifest must carry. Train-backed
  /// implementations derive this from the currently validated revocation
  /// member, never from bytes inside the probe. Nil is absence of train
  /// evidence and therefore fail-closed rather than admission of every train.
  func probeAdmissionTrain() -> ProbeTrainVersion?
}

/// A trust source over memory pinned by the caller, useful for hosted
/// compositions and tests. Production kernels normally implement
/// `ProbeVerificationTrust` over their keyring trust record and revocation
/// wire directly so no closure or heap representation is involved.
@safe public struct ProbeMemoryVerificationTrust: ProbeVerificationTrust {
  public let ed25519Key: UnsafeRawBufferPointer
  public let mldsa65Key: UnsafeRawBufferPointer
  public let thisDevice: Bool
  public let keyRevoked: Bool
  public let admissionTrain: ProbeTrainVersion?
  public let imageRevoked: (ProbeBuildIdentifier) -> Bool

  public init(
    ed25519Key: UnsafeRawBufferPointer,
    mldsa65Key: UnsafeRawBufferPointer,
    thisDevice: Bool,
    keyRevoked: Bool,
    admissionTrain: ProbeTrainVersion?,
    imageRevoked: @escaping (ProbeBuildIdentifier) -> Bool
  ) {
    unsafe self.ed25519Key = ed25519Key
    unsafe self.mldsa65Key = mldsa65Key
    self.thisDevice = thisDevice
    self.keyRevoked = keyRevoked
    self.admissionTrain = admissionTrain
    self.imageRevoked = imageRevoked
  }

  public func probeEd25519PublicKey() -> UnsafeRawBufferPointer { unsafe ed25519Key }
  public func probeMLDSA65PublicKey() -> UnsafeRawBufferPointer { unsafe mldsa65Key }
  public func probeDeviceKeyIsLocal() -> Bool { thisDevice }
  public func probeDeviceKeyRevoked() -> Bool { keyRevoked }
  public func probeAdmissionTrain() -> ProbeTrainVersion? { admissionTrain }
  public func probeImageRevoked(_ identifier: ProbeBuildIdentifier) -> Bool {
    imageRevoked(identifier)
  }
}

/// Exact byte-range disjointness for the immutable image and the fixed
/// verification storage. The lower cryptographic composition cannot prove
/// this for the image because it reaches image bytes through an accessor;
/// this boundary has the contiguous resident image and therefore must prove
/// it before the canonical signing input is written. Zero-length or
/// unrepresentable ranges are not valid verification storage.
@unsafe
@inline(__always)
private func probeVerificationStorageDisjoint(
  _ firstBase: UnsafeRawPointer?, _ firstCount: UInt64,
  _ secondBase: UnsafeRawPointer?, _ secondCount: UInt64
) -> Bool {
  guard let firstBase = unsafe firstBase, let secondBase = unsafe secondBase,
    firstCount != 0, secondCount != 0
  else {
    return false
  }
  let firstStart = UInt64(UInt(bitPattern: firstBase))
  let secondStart = UInt64(UInt(bitPattern: secondBase))
  let firstEnd = firstStart.addingReportingOverflow(firstCount)
  let secondEnd = secondStart.addingReportingOverflow(secondCount)
  if firstEnd.overflow || secondEnd.overflow { return false }
  return firstEnd.partialValue <= secondStart || secondEnd.partialValue <= firstStart
}

@unsafe
@inline(__always)
private func probeVerificationBufferDisjoint(
  _ first: UnsafeRawBufferPointer, _ second: UnsafeRawBufferPointer
) -> Bool {
  unsafe probeVerificationStorageDisjoint(
    first.baseAddress, UInt64(first.count), second.baseAddress, UInt64(second.count))
}

public enum ProbeImageVerification: Equatable, Sendable {
  case authentic(ProbeBuildIdentifier)
  /// The image or detached signature extent is malformed or larger than the
  /// fixed verification workspace, or key material has a malformed length.
  case malformedInput
  /// Another attach holds the fixed signature workspace; nothing was
  /// decided about this image.
  case busy
  /// The trusted key is not evidence of this device's probe-role key.
  case foreignDevice
  /// The device key itself is revoked in the installed trust state.
  case signerRevoked
  /// The exact BLAKE3-256 probe build is revoked by the current train's
  /// revocation list.
  case imageRevoked(ProbeBuildIdentifier)
  /// Either half of the hybrid detached signature does not verify over the
  /// canonical domain-separated input.
  case signatureInvalid
  /// The trust source has no current authenticated train fact, so exact
  /// train equality cannot be proved.
  case trainUnavailable
  /// The authenticated image does not carry the trust source's exact current
  /// train, including when its canonical train fact cannot be validated.
  case trainMismatch

  public var authentic: Bool {
    if case .authentic = self { return true }
    return false
  }
}

/// One kernel's fixed probe-signature verification workspace. The verifier
/// is noncopyable because copying it would copy the appearance of ownership
/// of that workspace; kernel composition pins one beside the probe space at
/// boot and passes its address to per-call machine values.
///
/// The workspace is deliberately held with compare-and-swap rather than a
/// sleeping lock: verification is bounded, attach failure is allowed to
/// report `busy`, and the system-call hot path never sleeps behind another
/// CPU's cryptographic work.
@safe
public struct ProbeSignatureVerifier<Trust: ProbeVerificationTrust>: ~Copyable {
  public let maximumImageBytes: UInt64
  public let trust: Trust
  let scratch: UnsafeMutableRawBufferPointer
  let work: UnsafeMutableBufferPointer<Int32>
  let state = Atomic<UInt64>(0)

  /// The fixed number of `Int32` lanes consumed by the ML-DSA-65 half of one
  /// probe verification. It is exposed as composition evidence so boot memory
  /// does not duplicate this private algorithm constant by hand.
  public static var workElementCount: Int { 2048 }

  /// Bytes of scratch needed for images up to `imageBytes`, the exact
  /// canonical domain/length/image signing input.
  public static func scratchBytes(imageBytes: UInt64) -> UInt64? {
    probeSigningInputBytes(imageBytes)
  }

  /// `scratch` and `work` are pinned kernel memory disjoint from every image,
  /// signature and key buffer. They must stay untouched by everything else
  /// for the verifier's life. Nil when they cannot hold one largest image or
  /// the trust source's keys are not the hybrid device key sizes.
  public init?(
    trust: Trust, maximumImageBytes: UInt64,
    scratch: UnsafeMutableRawBufferPointer,
    work: UnsafeMutableBufferPointer<Int32>
  ) {
    guard maximumImageBytes != 0, maximumImageBytes <= UInt64(Int.max),
      let scratchBytes = Self.scratchBytes(imageBytes: maximumImageBytes),
      scratchBytes <= UInt64(Int.max),
      UInt64(scratch.count) >= scratchBytes,
      work.count >= Self.workElementCount,
      unsafe trust.probeEd25519PublicKey().count == 32,
      unsafe trust.probeMLDSA65PublicKey().count == 1952
    else { return nil }
    self.trust = trust
    self.maximumImageBytes = maximumImageBytes
    unsafe self.scratch = scratch
    unsafe self.work = work
  }

  /// Verify the detached hybrid device-key signature over exactly `image`.
  /// The image bytes are read only from the caller's immutable pinned buffer;
  /// the canonical signing-input copy is built in the fixed scratch and never
  /// escapes. Revocation is evaluated against the image's BLAKE3-256 build
  /// identifier before either cryptographic primitive runs.
  @unsafe public func verify(
    image: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
  ) -> ProbeImageVerification {
    guard state.compareExchange(expected: 0, desired: 1, ordering: .sequentiallyConsistent)
      .exchanged
    else { return .busy }
    defer { state.store(0, ordering: .sequentiallyConsistent) }

    let ed25519Key = unsafe trust.probeEd25519PublicKey()
    let mldsa65Key = unsafe trust.probeMLDSA65PublicKey()
    let workElementCount = unsafe work.count
    let workByteCount = UInt64(workElementCount).multipliedReportingOverflow(
      by: UInt64(MemoryLayout<Int32>.stride))
    var workBase: UnsafeRawPointer?
    if let base = unsafe work.baseAddress {
      unsafe workBase = UnsafeRawPointer(base)
    }
    let imageCount = image.count
    let signatureCount = signature.count
    let ed25519KeyCount = ed25519Key.count
    let mldsa65KeyCount = mldsa65Key.count
    guard imageCount != 0,
      UInt64(imageCount) <= maximumImageBytes,
      UInt64(signatureCount) == ProbeDeviceSignatureLayout.bytes,
      ed25519KeyCount == 32,
      mldsa65KeyCount == 1952,
      !workByteCount.overflow,
      unsafe probeVerificationBufferDisjoint(image, signature),
      unsafe probeVerificationBufferDisjoint(image, ed25519Key),
      unsafe probeVerificationBufferDisjoint(image, mldsa65Key),
      unsafe probeVerificationBufferDisjoint(image, UnsafeRawBufferPointer(scratch)),
      unsafe probeVerificationStorageDisjoint(
        image.baseAddress, UInt64(imageCount), workBase, workByteCount.partialValue)
    else { return .malformedInput }

    var digestScratch = ProbeBlake3Scratch()
    guard let identifier = unsafe probeBlake3(image, scratch: &digestScratch)
    else { return .malformedInput }
    // Without an installed train there is no authenticated revocation state
    // either. Report the missing train fact rather than misnaming that absence
    // as a signer revocation; the post-signature read below remains the exact
    // admission train because a live update may publish while cryptography runs.
    guard trust.probeAdmissionTrain() != nil else { return .trainUnavailable }
    if trust.probeDeviceKeyRevoked() { return .signerRevoked }
    if trust.probeImageRevoked(identifier) { return .imageRevoked(identifier) }

    // Revocation has already been evaluated with finer granularity here, so
    // the primitive's revocation input is false. Its policy input remains the
    // independent secure-element/TPM provenance answer of the trust source.
    let result = unsafe verifyProbeDeviceImageSignature(
      imageLength: UInt64(image.count),
      imageByte: { unsafe image[Int($0)] },
      signature: signature,
      ed25519Key: ed25519Key,
      mldsa65Key: mldsa65Key,
      thisDevice: trust.probeDeviceKeyIsLocal(),
      revoked: false,
      scratch: scratch,
      work: work)
    switch result {
    case .valid:
      guard let signed = probeSignedImageTrain(
        length: UInt64(imageCount), read: { unsafe image[Int($0)] })
      else { return .trainMismatch }
      guard let admissionTrain = trust.probeAdmissionTrain()
      else { return .trainUnavailable }
      guard signed.train == admissionTrain else { return .trainMismatch }
      return .authentic(identifier)
    case .invalid: return .malformedInput
    case .policyRejected: return .foreignDevice
    case .signatureInvalid: return .signatureInvalid
    }
  }
}
