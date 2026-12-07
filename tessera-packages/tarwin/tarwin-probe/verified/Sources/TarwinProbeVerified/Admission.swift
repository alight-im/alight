import TarwinProbe

// Verified probe-wire admission (Tarwin §27.4 with §25.3). The kernel copies
// image and detached signature into one pinned extent precisely so the bytes
// that are authenticated and the bytes that are later interpreted cannot
// diverge (PR-048). This composition keeps that invariant in one operation:
// authenticate first, then parse the same immutable image half. Callers still
// owe the pin lifetime itself; the returned value carries facts, not borrowed
// bytes.

/// A canonical probe image whose exact bytes passed this device's hybrid
/// probe-role signature verification. Values of this type are made only by
/// `admitVerifiedProbeAttachWire`; the canonical image inside it was parsed
/// from the same immutable extent the signature covered.
public struct VerifiedProbeImage: Equatable, Sendable {
  public let buildIdentifier: ProbeBuildIdentifier
  public let canonical: CanonicalProbeImage

  init(buildIdentifier: ProbeBuildIdentifier, canonical: CanonicalProbeImage) {
    self.buildIdentifier = buildIdentifier
    self.canonical = canonical
  }

  public var layout: ProbeImageLayout { canonical.layout }
  public var manifest: ProbeManifest { canonical.manifest }
}

public enum ProbeWireAdmission: Equatable, Sendable {
  case admitted(VerifiedProbeImage)
  /// The wire cannot even hold the complete detached signature, or the image
  /// is larger than the verifier's fixed workspace.
  case malformedWire
  /// Another attach holds the fixed signature workspace; nothing was decided.
  case busy
  /// The trusted key is not evidence of this device's probe-role key.
  case foreignDevice
  /// The device key itself is revoked in the installed trust state.
  case signerRevoked
  /// The exact probe build is revoked by the current train's revocation list.
  case imageRevoked(ProbeBuildIdentifier)
  /// Either half of the hybrid signature does not verify over the exact bytes.
  case signatureInvalid
  /// The trust source has no installed train fact to compare the signed
  /// manifest against.
  case trainUnavailable
  /// The signed manifest's train is not exactly the trust source's current
  /// train, or no canonical train fact can be extracted from the image.
  case trainMismatch
  /// The bytes are authentic, but the ELF half is not the compile service's
  /// canonical probe image for this architecture.
  case malformedImage
  /// The bytes are authentic and canonical ELF, but the manifest does not
  /// authenticate this train and hardening word or is otherwise invalid.
  case malformedManifest

  public var admittedImage: VerifiedProbeImage? {
    if case .admitted(let image) = self { return image }
    return nil
  }
}

/// Authenticate one detached image/signature pair and inspect exactly the
/// immutable image bytes that were authenticated. This is the attach-wire
/// operation without requiring callers to concatenate the two halves first;
/// kernel attach already carries them as adjacent copied ranges and uses this
/// form directly. The same ordering rule applies: unauthenticated bytes are
/// never interpreted as ELF or manifest structure.
@safe
public func admitVerifiedProbeImage<Trust: ProbeVerificationTrust>(
  image: UnsafeRawBufferPointer,
  signature: UnsafeRawBufferPointer,
  verifier: borrowing ProbeSignatureVerifier<Trust>,
  architecture: ProbeArchitecture,
  hardening: UInt64,
  train: ProbeTrainVersion
) -> ProbeWireAdmission {
  let standing = unsafe verifier.verify(image: image, signature: signature)
  let identifier: ProbeBuildIdentifier
  switch standing {
  case .authentic(let found): identifier = found
  case .malformedInput: return .malformedWire
  case .busy: return .busy
  case .foreignDevice: return .foreignDevice
  case .signerRevoked: return .signerRevoked
  case .imageRevoked(let revoked): return .imageRevoked(revoked)
  case .signatureInvalid: return .signatureInvalid
  case .trainUnavailable: return .trainUnavailable
  case .trainMismatch: return .trainMismatch
  }

  switch inspectCanonicalProbeImage(
    length: UInt64(image.count), architecture: architecture,
    hardening: hardening, train: train,
    read: { unsafe image[Int($0)] })
  {
  case .valid(let canonical):
    return .admitted(VerifiedProbeImage(buildIdentifier: identifier, canonical: canonical))
  case .malformedImage: return .malformedImage
  case .malformedManifest: return .malformedManifest
  }
}

/// Admit one immutable resident attach wire. Authentication is deliberately
/// before ELF interpretation: unauthenticated bytes are never even structure.
/// On success the layout and manifest were parsed from the same `wire` image
/// half whose BLAKE3 build identifier is returned. On failure no probe pin,
/// page-protection change or hook publication has been attempted here.
@safe
public func admitVerifiedProbeAttachWire<Trust: ProbeVerificationTrust>(
  _ wire: UnsafeRawBufferPointer,
  verifier: borrowing ProbeSignatureVerifier<Trust>,
  architecture: ProbeArchitecture,
  hardening: UInt64,
  train: ProbeTrainVersion
) -> ProbeWireAdmission {
  guard let parts = splitProbeAttachWire(wire) else { return .malformedWire }
  return admitVerifiedProbeImage(
    image: unsafe parts.image, signature: unsafe parts.signature, verifier: verifier,
    architecture: architecture, hardening: hardening, train: train)
}

/// The attachment-local facts signed into an admitted image. The hook family,
/// exact hook-point token and caller's map count must all match; a probe
/// signed for another point of the same family is not interchangeable.
public func verifiedProbeImageMatchesAttachment(
  _ image: VerifiedProbeImage,
  hook: ProbeHook,
  hookIdentifier: UInt64,
  mapCount: UInt64
) -> Bool {
  image.manifest.hook == hook
    && image.manifest.hookIdentifier == hookIdentifier
    && image.manifest.mapCount == mapCount
}

/// Complete attachment-local validation of an admitted image over the same
/// immutable image bytes. `imageRead` is indexed from the start of the pinned
/// image half (not the whole wire) and `attachmentMap` answers the resolved
/// fixed-capacity map object at each manifest position. False means the probe
/// must not be pinned or published.
public func verifiedProbeImageAcceptedForAttachment(
  _ image: VerifiedProbeImage,
  hook: ProbeHook,
  hookIdentifier: UInt64,
  mapCount: UInt64,
  cpus: UInt64,
  byteQuota: UInt64,
  imageRead: (UInt64) -> UInt8,
  attachmentMap: (UInt64) -> ProbeMapShape?
) -> Bool {
  guard verifiedProbeImageMatchesAttachment(
    image, hook: hook, hookIdentifier: hookIdentifier, mapCount: mapCount)
  else { return false }
  return canonicalProbeMapsAccepted(
    image.canonical, cpus: cpus, byteQuota: byteQuota,
    imageRead: imageRead, attachmentMap: attachmentMap)
}
