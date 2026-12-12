import TarwinObject

/// §27.4 attachment to a registered hook point, up to the point claim. The
/// point supplies the hook identifier and family the signed manifest must
/// match, so the caller cannot name one hook and claim another. A true result
/// means the image, maps and Probe object survived every attach check and the
/// point is owned by this attachment, but the image is deliberately not yet
/// visible to hits. The system-call composition must complete the rest of its
/// transaction (notably installing the Probe handle) and then call
/// `armSignedProbeImage`; if that later transaction step fails it must detach
/// before reporting failure. This split is what prevents a probe from
/// executing for an attachment whose syscall did not succeed.
public func attachSignedProbeImage(
  _ call: UInt64, _ attachment: inout ProbeAttachment,
  at point: borrowing ProbeHookPoint,
  resource: borrowing ObjectHeader, resources: borrowing ResourceDirectory,
  probeObject: borrowing ObjectHeader,
  module: UInt64,
  imageLength: UInt64, imageRead: (UInt64) -> UInt8,
  architecture: ProbeArchitecture, hardening: UInt64, train: ProbeTrainVersion,
  cpus: UInt64, byteQuota: UInt64,
  attachmentMap: (UInt64) -> ProbeMapObject?,
  pinMap: (UInt64) -> UInt64, unpinMap: (UInt64) -> Void,
  verifyAndPin: (UInt64, UInt64) -> UInt64, unpin: (UInt64) -> Void
) -> Bool {
  let identifier = point.identifier
  let attached = attachSignedProbeImage(
    call, &attachment,
    resource: resource, resources: resources, probeObject: probeObject,
    module: module, hookToken: identifier, hook: point.hook,
    imageLength: imageLength, imageRead: imageRead,
    architecture: architecture, hardening: hardening, train: train,
    cpus: cpus, byteQuota: byteQuota,
    attachmentMap: attachmentMap, pinMap: pinMap, unpinMap: unpinMap,
    verifyAndPin: verifyAndPin,
    publish: { token, image in token == identifier && point.claim(image: image) },
    unpin: unpin)
  return attached
}

/// §27.4 attachment of a packet or endpoint filter to a registered hook
/// point, up to the point claim. In addition to the Probe resource checked by
/// every probe attachment, the exact registered Network resource must be
/// pinned for the same transaction because the hook decides network traffic:
/// a packet filter can pass, drop, redirect or mark it, and an endpoint
/// filter can pass or drop endpoint delivery. The transaction shape is the
/// same as an observing hook's: claim first, then visibility only through
/// `armSignedProbeImage` after the system call's handle installation commits.
public func attachSignedProbeFilter(
  _ call: UInt64, _ attachment: inout ProbeAttachment,
  at point: borrowing ProbeHookPoint,
  resource: borrowing ObjectHeader, network: borrowing ObjectHeader,
  resources: borrowing ResourceDirectory,
  probeObject: borrowing ObjectHeader,
  module: UInt64,
  imageLength: UInt64, imageRead: (UInt64) -> UInt8,
  architecture: ProbeArchitecture, hardening: UInt64, train: ProbeTrainVersion,
  cpus: UInt64, byteQuota: UInt64,
  attachmentMap: (UInt64) -> ProbeMapObject?,
  pinMap: (UInt64) -> UInt64, unpinMap: (UInt64) -> Void,
  verifyAndPin: (UInt64, UInt64) -> UInt64, unpin: (UInt64) -> Void
) -> Bool {
  let identifier = point.identifier
  return attachSignedProbeFilter(
    call, &attachment,
    resource: resource, network: network, resources: resources,
    probeObject: probeObject,
    module: module, hookToken: identifier, hook: point.hook,
    imageLength: imageLength, imageRead: imageRead,
    architecture: architecture, hardening: hardening, train: train,
    cpus: cpus, byteQuota: byteQuota,
    attachmentMap: attachmentMap, pinMap: pinMap, unpinMap: unpinMap,
    verifyAndPin: verifyAndPin,
    publish: { token, image in token == identifier && point.claim(image: image) },
    unpin: unpin)
}

/// Complete one claimed attachment's transaction by arming its hook point.
/// This is the first point at which hits can enter the image. The owning
/// system-call composition invokes it exactly once, only after the rest of
/// the attaching system call has succeeded and while no detach can be in
/// flight. False leaves the never-visible claim in the attachment; the
/// caller must fail the transaction and detach or destroy that claim rather
/// than reporting success.
@discardableResult
public func armSignedProbeImage(
  _ attachment: borrowing ProbeAttachment, at point: borrowing ProbeHookPoint
) -> Bool {
  let identifier = point.identifier
  guard attachment.image != 0, attachment.hookToken == identifier else { return false }
  return point.arm(image: attachment.image, worstCaseCost: attachment.verifiedCost)
}

/// Detach from the point the attachment was published into. False with the
/// attachment still holding its image means hits are in flight: the probe is
/// already unpublished, nothing has been released, and the caller calls again.
public func detachProbe(
  _ attachment: inout ProbeAttachment, from point: borrowing ProbeHookPoint,
  unpin: (UInt64) -> Void, unpinMap: (UInt64) -> Void
) -> Bool {
  let identifier = point.identifier
  return attachment.detach(
    { token, image in token == identifier && point.unpublishAndDrain(image: image) },
    unpin, unpinMap)
}

/// §9 last-handle close of the Probe object, against its hook point.
public func detachProbeForLastHandleClose(
  _ attachment: inout ProbeAttachment, from point: borrowing ProbeHookPoint,
  _ outcome: HandleCloseOutcome,
  unpin: (UInt64) -> Void, unpinMap: (UInt64) -> Void
) -> Bool {
  let identifier = point.identifier
  return attachment.detachForLastHandleClose(
    outcome,
    { token, image in token == identifier && point.unpublishAndDrain(image: image) },
    unpin, unpinMap)
}
