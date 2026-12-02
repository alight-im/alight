import TarwinObject

/// §27.4 attachment to a registered hook point. The point supplies the hook
/// identifier and family the signed manifest must match, so the caller cannot
/// name one hook and publish into another. The image becomes visible to hits
/// only after every attach check has passed and the attachment is bound to
/// its Probe object.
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
  guard attached else { return false }
  if point.arm(image: attachment.image, worstCaseCost: attachment.verifiedCost) { return true }
  // The verified cost is not one a hook point can enforce. The image was
  // claimed but never visible to a hit, so releasing it drains at once.
  _ = attachment.detach(
    { token, image in token == identifier && point.unpublishAndDrain(image: image) },
    unpin, unpinMap)
  return false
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
