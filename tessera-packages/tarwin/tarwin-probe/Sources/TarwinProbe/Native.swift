import TarwinSyscall

// User arguments have been copied, and resource/hook tokens resolved by kernel
// authority. Authentication must inspect exactly the immutable object it pins.
public func attachProbe(
  _ call: UInt64, _ attachment: inout ProbeAttachment, _ resource: Bool,
  _ request: ProbeAttachmentRequest,
  _ declaredMap: (UInt64) -> ProbeMapShape?,
  _ attachmentMap: (UInt64) -> ProbeMapShape?,
  _ verifyAndPin: (UInt64, UInt64) -> UInt64,
  _ publish: (UInt64, UInt64) -> Bool, _ unpin: (UInt64) -> Void
) -> Bool {
  if call != TarwinCall.probeAttach { return false }
  return attachment.attach(
    resource, request, declaredMap, attachmentMap, verifyAndPin, publish, unpin)
}
