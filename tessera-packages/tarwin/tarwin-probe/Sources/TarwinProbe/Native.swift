import TarwinSyscall

// User arguments have been copied, and resource/hook tokens resolved by kernel
// authority. Authentication must inspect exactly the immutable object it pins.
func attachProbe(
  _ call: UInt64, _ attachment: inout ProbeAttachment, _ resource: Bool,
  _ request: ProbeAttachmentRequest,
  _ declaredMap: (UInt64) -> ProbeMapShape?,
  _ attachmentMap: (UInt64) -> ProbeMapObject?,
  _ pinMap: (UInt64) -> UInt64, _ unpinMap: (UInt64) -> Void,
  _ verifyAndPin: (UInt64, UInt64) -> UInt64,
  _ publish: (UInt64, UInt64) -> Bool, _ unpin: (UInt64) -> Void
) -> Bool {
  if call != TarwinCall.probeAttach { return false }
  return attachment.attach(
    resource, request, declaredMap, attachmentMap, pinMap, unpinMap, verifyAndPin, publish,
    unpin)
}

/// Native attach entry using the signed `.tarwin.probe` manifest rather than
/// user-supplied hook, cost or map scalars. `manifestRead` must address the
/// immutable manifest bytes inside the same pinned native image identified by
/// `module`. `verifyAndPin` is the composition boundary that authenticates the
/// complete image: hybrid device-key/probe-role signature, this-device
/// provenance, revocation, immutable ELF layout, native entry,
/// relocation/hardening and that exact manifest section. This function
/// performs every manifest fact comparison before asking for that pin.
func attachSignedProbe(
  _ call: UInt64, _ attachment: inout ProbeAttachment, _ resource: Bool,
  module: UInt64, hookToken: UInt64, hook: ProbeHook,
  manifestLength: UInt64, manifestRead: (UInt64) -> UInt8,
  architecture: ProbeArchitecture, hardening: UInt64, train: ProbeTrainVersion,
  cpus: UInt64, byteQuota: UInt64,
  attachmentMap: (UInt64) -> ProbeMapObject?,
  pinMap: (UInt64) -> UInt64, unpinMap: (UInt64) -> Void,
  verifyAndPin: (UInt64, UInt64) -> UInt64,
  publish: (UInt64, UInt64) -> Bool, unpin: (UInt64) -> Void
) -> Bool {
  guard call == TarwinCall.probeAttach,
    let manifest = parseProbeManifest(
      manifestLength, manifestRead, architecture: architecture, hardening: hardening,
      train: train),
    manifest.hookIdentifier == hookToken
  else { return false }
  let request = ProbeAttachmentRequest(
    module: module, hookToken: hookToken, hook: hook, declaredHook: manifest.hook,
    worstCaseCost: manifest.worstCaseCost, mapCount: manifest.mapCount, cpus: cpus,
    byteQuota: byteQuota)
  return attachment.attach(
    resource, request,
    { manifest.map($0, read: manifestRead) }, attachmentMap, pinMap, unpinMap, verifyAndPin,
    publish, unpin)
}

/// Native attach entry for the complete pinned ELF image. This is the kernel
/// Internal attach implementation after resource authority has been resolved.
/// The image parser itself proves that the target machine, dynamic-linker exclusions, W^X
/// memory flags, executable entry and exactly one immutable `.tarwin.probe`
/// section hold in the same bytes whose manifest is then compared. No mutable
/// section offset, length or byte copy is accepted from the caller.
/// `verifyAndPin` remains responsible for the cryptographic device-key probe
/// role, this-device provenance, revocation, relocation and the final native pin.
func attachSignedProbeImageAfterAuthority(
  _ call: UInt64, _ attachment: inout ProbeAttachment, _ resource: Bool,
  module: UInt64, hookToken: UInt64, hook: ProbeHook,
  imageLength: UInt64, imageRead: (UInt64) -> UInt8,
  architecture: ProbeArchitecture, hardening: UInt64, train: ProbeTrainVersion,
  cpus: UInt64, byteQuota: UInt64,
  attachmentMap: (UInt64) -> ProbeMapObject?,
  pinMap: (UInt64) -> UInt64, unpinMap: (UInt64) -> Void,
  verifyAndPin: (UInt64, UInt64) -> UInt64,
  publish: (UInt64, UInt64) -> Bool, unpin: (UInt64) -> Void
) -> Bool {
  guard call == TarwinCall.probeAttach,
    let image = parseProbeELFImage(
      length: imageLength, architecture: architecture, read: imageRead),
    let manifest = parseProbeManifest(
      image.manifestLength,
      { imageRead(image.manifestOffset + $0) },
      architecture: architecture, hardening: hardening, train: train),
    manifest.hookIdentifier == hookToken
  else { return false }
  let request = ProbeAttachmentRequest(
    module: module, hookToken: hookToken, hook: hook, declaredHook: manifest.hook,
    worstCaseCost: manifest.worstCaseCost, mapCount: manifest.mapCount, cpus: cpus,
    byteQuota: byteQuota)
  return attachment.attach(
    resource, request,
    { index in
      manifest.map(index, read: { byteIndex in imageRead(image.manifestOffset + byteIndex) })
    },
    attachmentMap, pinMap, unpinMap, verifyAndPin, publish, unpin)
}
