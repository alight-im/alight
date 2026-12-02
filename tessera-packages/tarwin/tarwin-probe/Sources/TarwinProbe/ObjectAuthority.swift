import TarwinObject

/// §27.4 attachment authority at the object-capability boundary. This is the
/// only public native attach entry: it authenticates the exact registered Probe
/// resource object before parsing, verifying or pinning any probe bytes. The
/// boolean fact exists only inside the module's tested after-authority state
/// machine and is not authority evidence across a package boundary.
///
/// The resource object must already be pinned by handle resolution for the
/// duration of the call. `ResourceDirectory` compares its kernel-object identity
/// with the singleton boot registration, so a transferred ordinary resource-type
/// object or a reused integer cannot authorize attachment.
public func attachSignedProbeImage(
  _ call: UInt64, _ attachment: inout ProbeAttachment,
  resource: borrowing ObjectHeader, resources: borrowing ResourceDirectory,
  module: UInt64, hookToken: UInt64, hook: ProbeHook,
  imageLength: UInt64, imageRead: (UInt64) -> UInt8,
  architecture: ProbeArchitecture, hardening: UInt64, train: ProbeTrainVersion,
  cpus: UInt64, byteQuota: UInt64,
  attachmentMap: (UInt64) -> ProbeMapObject?,
  pinMap: (UInt64) -> UInt64, unpinMap: (UInt64) -> Void,
  verifyAndPin: (UInt64, UInt64) -> UInt64,
  publish: (UInt64, UInt64) -> Bool, unpin: (UInt64) -> Void
) -> Bool {
  guard resources.authorizes(resource, kind: .probe) else { return false }
  return attachSignedProbeImageAfterAuthority(
    call, &attachment, true,
    module: module, hookToken: hookToken, hook: hook,
    imageLength: imageLength, imageRead: imageRead,
    architecture: architecture, hardening: hardening, train: train,
    cpus: cpus, byteQuota: byteQuota,
    attachmentMap: attachmentMap,
    pinMap: pinMap, unpinMap: unpinMap,
    verifyAndPin: verifyAndPin,
    publish: publish, unpin: unpin)
}
