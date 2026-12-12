import TarwinObject

/// Rights that mean something for an attached Probe object. Close is never a
/// rights-checked operation; duplication and transfer move the lifetime
/// capability exactly as the generic handle rules say, and Inspect exposes
/// object metadata. There are no probe write, execute, map, wait or manage
/// operations for a broader right to authorize.
public enum ProbeObjectRights {
  public static let maximum: UInt64 = TarwinRights.duplicate | TarwinRights.transfer
    | TarwinRights.inspect
}

/// Whether `header` is the exact kernel object half of a Probe attachment.
/// The object allocator uses this before installing the payload; attachment
/// rechecks it so a wrongly typed object can never become the lifetime owner
/// of a published hook.
public func validProbeObjectHeader(_ header: borrowing ObjectHeader) -> Bool {
  header.kind == TarwinKind.probe && header.maximumRights == ProbeObjectRights.maximum
}

/// Whether the hook controls network traffic and therefore carries the
/// Network resource's packet-filter authority in addition to the Probe
/// resource's general probe-attachment authority.
public func probeHookUsesNetworkAuthority(_ hook: ProbeHook) -> Bool {
  hook == .packet || hook == .endpoint
}

private func validProbeAttachmentObject(
  _ probeObject: borrowing ObjectHeader, _ attachment: borrowing ProbeAttachment
) -> Bool {
  validProbeObjectHeader(probeObject) && probeObject.handleReferenceCount == 0
    && attachment.objectKoid == 0
}

private func finishProbeAttachment(
  _ call: UInt64, _ attachment: inout ProbeAttachment,
  probeObject: borrowing ObjectHeader,
  module: UInt64, hookToken: UInt64, hook: ProbeHook,
  imageLength: UInt64, imageRead: (UInt64) -> UInt8,
  architecture: ProbeArchitecture, hardening: UInt64, train: ProbeTrainVersion,
  cpus: UInt64, byteQuota: UInt64,
  attachmentMap: (UInt64) -> ProbeMapObject?,
  pinMap: (UInt64) -> UInt64, unpinMap: (UInt64) -> Void,
  verifyAndPin: (UInt64, UInt64) -> UInt64,
  publish: (UInt64, UInt64) -> Bool, unpin: (UInt64) -> Void
) -> Bool {
  let attached = attachSignedProbeImageAfterAuthority(
    call, &attachment, true,
    module: module, hookToken: hookToken, hook: hook,
    imageLength: imageLength, imageRead: imageRead,
    architecture: architecture, hardening: hardening, train: train,
    cpus: cpus, byteQuota: byteQuota,
    attachmentMap: attachmentMap,
    pinMap: pinMap, unpinMap: unpinMap,
    verifyAndPin: verifyAndPin,
    publish: publish, unpin: unpin)
  if attached { attachment.objectKoid = probeObject.koid }
  return attached
}

/// §27.4 attachment authority for an observing hook at the object-capability
/// boundary. This authenticates the exact registered Probe resource object
/// before parsing, verifying or pinning any probe bytes. The boolean fact
/// exists only inside the module's tested after-authority state machine and
/// is not authority evidence across a package boundary. Packet and endpoint
/// filters are refused here: they are network-traffic hooks and use
/// `attachSignedProbeFilter`, which carries their additional Network
/// authority explicitly.
///
/// The resource object must already be pinned by handle resolution for the
/// duration of the call. `ResourceDirectory` compares its kernel-object identity
/// with the singleton boot registration, so a transferred ordinary resource-type
/// object or a reused integer cannot authorize attachment.
public func attachSignedProbeImage(
  _ call: UInt64, _ attachment: inout ProbeAttachment,
  resource: borrowing ObjectHeader, resources: borrowing ResourceDirectory,
  probeObject: borrowing ObjectHeader,
  module: UInt64, hookToken: UInt64, hook: ProbeHook,
  imageLength: UInt64, imageRead: (UInt64) -> UInt8,
  architecture: ProbeArchitecture, hardening: UInt64, train: ProbeTrainVersion,
  cpus: UInt64, byteQuota: UInt64,
  attachmentMap: (UInt64) -> ProbeMapObject?,
  pinMap: (UInt64) -> UInt64, unpinMap: (UInt64) -> Void,
  verifyAndPin: (UInt64, UInt64) -> UInt64,
  publish: (UInt64, UInt64) -> Bool, unpin: (UInt64) -> Void
) -> Bool {
  guard !probeHookUsesNetworkAuthority(hook),
    resources.authorizes(resource, kind: .probe),
    validProbeAttachmentObject(probeObject, attachment)
  else { return false }
  return finishProbeAttachment(
    call, &attachment, probeObject: probeObject,
    module: module, hookToken: hookToken, hook: hook,
    imageLength: imageLength, imageRead: imageRead,
    architecture: architecture, hardening: hardening, train: train,
    cpus: cpus, byteQuota: byteQuota,
    attachmentMap: attachmentMap,
    pinMap: pinMap, unpinMap: unpinMap,
    verifyAndPin: verifyAndPin,
    publish: publish, unpin: unpin)
}

/// §27.4 attachment authority for a packet or endpoint filter. A filter is a
/// probe, so the exact registered Probe resource is required; because it also
/// decides network traffic, the exact registered Network resource is required
/// in the same pinned attachment transaction. Either authority missing or
/// naming the wrong singleton refuses the attach before one image byte is
/// inspected. Both resource objects must already be pinned by handle
/// resolution for the duration of the call.
public func attachSignedProbeFilter(
  _ call: UInt64, _ attachment: inout ProbeAttachment,
  resource: borrowing ObjectHeader, network: borrowing ObjectHeader,
  resources: borrowing ResourceDirectory,
  probeObject: borrowing ObjectHeader,
  module: UInt64, hookToken: UInt64, hook: ProbeHook,
  imageLength: UInt64, imageRead: (UInt64) -> UInt8,
  architecture: ProbeArchitecture, hardening: UInt64, train: ProbeTrainVersion,
  cpus: UInt64, byteQuota: UInt64,
  attachmentMap: (UInt64) -> ProbeMapObject?,
  pinMap: (UInt64) -> UInt64, unpinMap: (UInt64) -> Void,
  verifyAndPin: (UInt64, UInt64) -> UInt64,
  publish: (UInt64, UInt64) -> Bool, unpin: (UInt64) -> Void
) -> Bool {
  guard probeHookUsesNetworkAuthority(hook),
    resources.authorizes(resource, kind: .probe),
    resources.authorizes(network, kind: .network),
    validProbeAttachmentObject(probeObject, attachment)
  else { return false }
  return finishProbeAttachment(
    call, &attachment, probeObject: probeObject,
    module: module, hookToken: hookToken, hook: hook,
    imageLength: imageLength, imageRead: imageRead,
    architecture: architecture, hardening: hardening, train: train,
    cpus: cpus, byteQuota: byteQuota,
    attachmentMap: attachmentMap,
    pinMap: pinMap, unpinMap: unpinMap,
    verifyAndPin: verifyAndPin,
    publish: publish, unpin: unpin)
}
