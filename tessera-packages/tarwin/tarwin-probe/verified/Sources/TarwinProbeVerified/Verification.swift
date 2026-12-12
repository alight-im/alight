import Synchronization
import TarwinProbe
import TarwinSecurity
import TarwinProbeSecurity

// Device-key probe authentication at the kernel composition boundary
// (Tarwin §27.4 rule 2 with §25.3). The cryptographic primitive already
// proves the two signature halves; this verifier supplies what the primitive
// cannot know: where the trusted public key halves come from, whether they
// are this device's probe-role key, whether the key or exact image build is
// revoked, and which fixed verification workspace serializes concurrent
// attaches. No key bytes, image bytes or mutable workspace are copied into
// the verifier.

/// One consistent train-admission snapshot. The train, signer revocation and
/// exact image revocation in one value must all come from the same validated
/// revocation publication: otherwise an update racing verification can pair
/// the newer train with the older, smaller revocation list and admit a probe
/// that publication revoked.
public struct ProbeAdmissionFacts: Equatable, Sendable {
  public let train: ProbeTrainVersion
  public let deviceKeyRevoked: Bool
  public let imageRevoked: Bool

  public init(train: ProbeTrainVersion, deviceKeyRevoked: Bool, imageRevoked: Bool) {
    self.train = train
    self.deviceKeyRevoked = deviceKeyRevoked
    self.imageRevoked = imageRevoked
  }
}

/// The composition's trust source for probe verification. Implementations
/// are expected to be pinned kernel objects; key buffers are immutable
/// trusted device-key material, not bytes taken from the signed artifact.
/// Live revocation state may change while cryptography runs, which is exactly
/// why the verifier re-reads admission after it. `probeAdmissionFacts` is the
/// authoritative snapshot used by the verifier. The separate train and
/// revocation accessors remain composition conveniences and diagnostics; they
/// must not be reassembled into admission evidence because independent reads
/// can span a train update.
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
  /// Train, signer revocation and image revocation read as one publication.
  /// Nil means there is no authenticated train publication or the live
  /// publication could not be acquired inside its bounded retry window.
  func probeAdmissionFacts(image identifier: ProbeBuildIdentifier) -> ProbeAdmissionFacts?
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

  /// The immutable memory fixture has no separate publication generations,
  /// but the verifier still consumes it through the same one-snapshot
  /// contract as production train trust.
  public func probeAdmissionFacts(image identifier: ProbeBuildIdentifier) -> ProbeAdmissionFacts? {
    guard let admissionTrain else { return nil }
    return ProbeAdmissionFacts(
      train: admissionTrain, deviceKeyRevoked: keyRevoked,
      imageRevoked: imageRevoked(identifier))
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

@unsafe
@inline(__always)
private func probeVerificationBufferDisjointWork(
  _ buffer: UnsafeRawBufferPointer, _ workBase: UnsafeRawPointer?, _ workBytes: UInt64
) -> Bool {
  unsafe probeVerificationStorageDisjoint(
    buffer.baseAddress, UInt64(buffer.count), workBase, workBytes)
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
  public static var workElementCount: Int { mldsa65VerificationWorkCount }

  /// Bytes of scratch needed for images up to `imageBytes`, the exact
  /// canonical domain/length/image signing input.
  public static func scratchBytes(imageBytes: UInt64) -> UInt64? {
    probeSigningInputBytes(imageBytes)
  }

  /// `scratch` and `work` are pinned kernel memory. During verification the
  /// resident image, detached signature, two public-key extents, canonical-input
  /// scratch and work lanes must be pairwise byte-disjoint; the workspace itself
  /// must stay untouched by everything else for the verifier's life. Nil when
  /// they cannot hold one largest image or the trust source's keys are not the
  /// hybrid device key sizes.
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
      unsafe trust.probeMLDSA65PublicKey().count == mldsa65PublicKeyByteCount
    else { return nil }
    self.trust = trust
    self.maximumImageBytes = maximumImageBytes
    unsafe self.scratch = scratch
    unsafe self.work = work
  }

  /// Verify the detached hybrid device-key signature over exactly `image`.
  /// The image bytes are read only from the caller's immutable pinned buffer;
  /// the canonical signing-input copy is built in the fixed scratch and never
  /// escapes. Every pair of image, signature, public-key, scratch and work
  /// extents is proved byte-disjoint before the build identifier is digested,
  /// so a malformed overlap writes nothing and reaches neither cryptographic
  /// primitive. Revocation and train admission are evaluated as one atomic
  /// publication snapshot before the cryptographic precheck and again after
  /// the long hybrid verification, so a train update during cryptography
  /// cannot leave a newly revoked build admitted.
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
      mldsa65KeyCount == mldsa65PublicKeyByteCount,
      !workByteCount.overflow,
      // Verification storage is a pairwise-exclusive system, not merely a
      // rule that the image does not overlap each other object. Canonicalization
      // writes scratch while both cryptographic primitives read their keys and
      // detached signature, and ML-DSA owns its work lanes; an overlap between
      // any pair can therefore rewrite evidence or intermediate state even when
      // the image itself is disjoint from everything.
      unsafe probeVerificationBufferDisjoint(image, signature),
      unsafe probeVerificationBufferDisjoint(image, ed25519Key),
      unsafe probeVerificationBufferDisjoint(image, mldsa65Key),
      unsafe probeVerificationBufferDisjoint(image, UnsafeRawBufferPointer(scratch)),
      unsafe probeVerificationBufferDisjointWork(
        image, workBase, workByteCount.partialValue),
      unsafe probeVerificationBufferDisjoint(signature, ed25519Key),
      unsafe probeVerificationBufferDisjoint(signature, mldsa65Key),
      unsafe probeVerificationBufferDisjoint(signature, UnsafeRawBufferPointer(scratch)),
      unsafe probeVerificationBufferDisjointWork(
        signature, workBase, workByteCount.partialValue),
      unsafe probeVerificationBufferDisjoint(ed25519Key, mldsa65Key),
      unsafe probeVerificationBufferDisjoint(ed25519Key, UnsafeRawBufferPointer(scratch)),
      unsafe probeVerificationBufferDisjointWork(
        ed25519Key, workBase, workByteCount.partialValue),
      unsafe probeVerificationBufferDisjoint(mldsa65Key, UnsafeRawBufferPointer(scratch)),
      unsafe probeVerificationBufferDisjointWork(
        mldsa65Key, workBase, workByteCount.partialValue),
      unsafe probeVerificationBufferDisjointWork(
        UnsafeRawBufferPointer(scratch), workBase, workByteCount.partialValue)
    else { return .malformedInput }

    var digestScratch = ProbeBlake3Scratch()
    guard let identifier = unsafe probeBlake3(image, scratch: &digestScratch)
    else { return .malformedInput }
    // Without an installed train there is no authenticated revocation state
    // either. Report the missing train fact rather than misnaming that absence
    // as a signer revocation; the post-signature read below remains the exact
    // admission train because a live update may publish while cryptography runs.
    guard let preliminary = trust.probeAdmissionFacts(image: identifier)
    else { return .trainUnavailable }
    if preliminary.deviceKeyRevoked { return .signerRevoked }
    if preliminary.imageRevoked { return .imageRevoked(identifier) }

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
      // Cryptography is the long part of admission. Re-read one atomic
      // publication after it rather than pairing the pre-cryptography
      // revocation list with whatever train is current now. A same-train
      // monotone update that adds this build or signer is therefore still
      // fail-closed, and an update completed before this snapshot is the
      // train the admission decision names.
      guard let admission = trust.probeAdmissionFacts(image: identifier)
      else { return .trainUnavailable }
      if admission.deviceKeyRevoked { return .signerRevoked }
      if admission.imageRevoked { return .imageRevoked(identifier) }
      guard signed.train == admission.train else { return .trainMismatch }
      return .authentic(identifier)
    case .invalid: return .malformedInput
    case .policyRejected: return .foreignDevice
    case .signatureInvalid: return .signatureInvalid
    }
  }
}
