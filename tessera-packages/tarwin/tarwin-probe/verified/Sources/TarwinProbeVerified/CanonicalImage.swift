import TarwinProbe

// Canonical probe-image inspection (Tarwin §27.4). The lower ELF and
// manifest parsers deliberately answer only yes-or-no so attachment stays
// cheap; this boundary keeps the two results separate for the loader's
// refusal path and for diagnostics, without admitting any additional image
// shape. Verification of the detached signature is a separate earlier step:
// nothing here makes unauthenticated bytes trusted.

/// A canonical ELF image and the manifest embedded in it. The values were
/// parsed from one immutable byte extent in one pass; callers must keep that
/// extent pinned for as long as they use the facts.
public struct CanonicalProbeImage: Equatable, Sendable {
  public let length: UInt64
  public let layout: ProbeImageLayout
  public let manifest: ProbeManifest

  public init(length: UInt64, layout: ProbeImageLayout, manifest: ProbeManifest) {
    self.length = length
    self.layout = layout
    self.manifest = manifest
  }
}

public enum CanonicalProbeImageInspection: Equatable, Sendable {
  case valid(CanonicalProbeImage)
  /// The ELF container is not the compile service's exact canonical image:
  /// wrong target, extra or missing sections, writable or zero-filled text,
  /// noncanonical ordering/padding, or an entry without the target landing
  /// pad.
  case malformedImage
  /// The ELF container is canonical, but its `.tarwin.probe` section does
  /// not authenticate the running architecture, train and hardening word or
  /// carries an invalid cost, hook or map declaration.
  case malformedManifest
}

/// Inspect one immutable image for one running kernel. This function does
/// not allocate and performs no signature decision; signature verification
/// must already have covered exactly the same `length` bytes before the
/// result is used for attachment.
public func inspectCanonicalProbeImage(
  length: UInt64, architecture: ProbeArchitecture, hardening: UInt64,
  train: ProbeTrainVersion, read: (UInt64) -> UInt8
) -> CanonicalProbeImageInspection {
  guard let layout = parseProbeELFImage(length: length, architecture: architecture, read: read)
  else { return .malformedImage }
  guard let manifest = parseProbeManifest(
    layout.manifestLength, { read(layout.manifestOffset + $0) },
    architecture: architecture, hardening: hardening, train: train)
  else { return .malformedManifest }
  return .valid(
    CanonicalProbeImage(length: length, layout: layout, manifest: manifest))
}

/// Where the image ends and the detached hybrid signature begins in the
/// `Probe.attach` wire bytes (PR-048): canonical ELF immediately followed by
/// exactly one Ed25519 signature and one ML-DSA-65 signature.
public struct ProbeAttachWireLayout: Equatable, Sendable {
  public let imageBytes: UInt64
  public let signatureBytes: UInt64
  public let totalBytes: UInt64

  public init?(totalBytes: UInt64) {
    guard totalBytes > ProbeDeviceSignatureLayout.bytes else { return nil }
    imageBytes = totalBytes - ProbeDeviceSignatureLayout.bytes
    signatureBytes = ProbeDeviceSignatureLayout.bytes
    self.totalBytes = totalBytes
  }
}

/// Split the immutable resident attach bytes. The result borrows `wire`; it
/// is valid only while that pinned buffer is. Nil means the wire cannot even
/// carry the complete detached signature.
@safe
public func splitProbeAttachWire(
  _ wire: UnsafeRawBufferPointer
) -> (image: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer)? {
  guard ProbeAttachWireLayout(totalBytes: UInt64(wire.count)) != nil else { return nil }
  let imageBytes = wire.count - Int(ProbeDeviceSignatureLayout.bytes)
  return unsafe (
    UnsafeRawBufferPointer(rebasing: wire[0..<imageBytes]),
    UnsafeRawBufferPointer(rebasing: wire[imageBytes..<wire.count]))
}

/// Inspect the image half of resident attach wire bytes. The signature half
/// is deliberately not parsed as image content even when the image is
/// malformed; this keeps the two authenticated objects separate.
@safe
public func inspectCanonicalProbeAttachWire(
  _ wire: UnsafeRawBufferPointer,
  architecture: ProbeArchitecture, hardening: UInt64, train: ProbeTrainVersion
) -> CanonicalProbeImageInspection {
  guard let parts = splitProbeAttachWire(wire) else { return .malformedImage }
  return unsafe inspectCanonicalProbeImage(
    length: UInt64(parts.image.count), architecture: architecture,
    hardening: hardening, train: train,
    read: { unsafe parts.image[Int($0)] })
}

/// Attachment-time map accounting over an authenticated canonical manifest.
/// This is a convenience composition of the lower exact-shape comparison:
/// every declared map must have the same kind, capacity and element size in
/// the same order as the attachment's resolved fixed-capacity objects, and
/// all copies (per-CPU maps once per CPU) must fit the kernel's byte quota.
public func canonicalProbeMapsAccepted(
  _ image: CanonicalProbeImage,
  cpus: UInt64, byteQuota: UInt64,
  imageRead: (UInt64) -> UInt8,
  attachmentMap: (UInt64) -> ProbeMapShape?
) -> Bool {
  probeMapsMatch(
    image.manifest.mapCount,
    { index in
      image.manifest.map(
        index, read: { imageRead(image.layout.manifestOffset + $0) })
    },
    { index in attachmentMap(index) },
    cpus, byteQuota)
}
