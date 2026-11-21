import TarwinObject
import TarwinSyscall
import Testing

@testable import TarwinProbe

private func probeAuthorityObject(
  _ source: borrowing KoidSource
) -> UnsafeMutablePointer<ObjectHeader> {
  let pointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  pointer.initialize(
    to: ObjectHeader(
      source: source, ownerJob: 1, kind: TarwinKind.resource,
      maximumRights: ResourceDirectory.maximumRights)!)
  return pointer
}

@Test func probeAttachAuthorityIsTheExactRegisteredProbeResourceObject() {
  let ids = KoidSource()
  let probe = probeAuthorityObject(ids)
  let debug = probeAuthorityObject(ids)
  defer {
    for object in [probe, debug] {
      #expect(object.pointee.release() == .destroy)
      object.deinitialize(count: 1)
      object.deallocate()
    }
  }
  let storage = UnsafeMutableBufferPointer<ResourceSlot>.allocate(
    capacity: TarwinResourceKind.kindCount)
  storage.initialize(repeating: ResourceSlot())
  defer {
    storage.deinitialize()
    storage.deallocate()
  }
  guard var directory = ResourceDirectory(slots: storage) else {
    Issue.record("resource directory rejected empty storage")
    return
  }
  #expect(directory.register(probe.pointee, kind: .probe) == .created)
  #expect(directory.register(debug.pointee, kind: .debug) == .created)

  let bytes = makeProbeELF()
  var verifies = 0
  var imageReads = 0
  let verify: (UInt64, UInt64) -> UInt64 = { module, hook in
    verifies += 1
    return module == 8 && hook == 44 ? 55 : 0
  }
  var rejected = ProbeAttachment()
  let debugAttached = attachSignedProbeImage(
    TarwinCall.probeAttach, &rejected,
    resource: debug.pointee, resources: directory,
    module: 8, hookToken: 44, hook: .tracepoint,
    imageLength: UInt64(bytes.count), imageRead: { index in
      imageReads += 1
      return bytes[Int(index)]
    },
    architecture: .aarch64, hardening: probeHardening(for: .aarch64),
    train: ProbeTrainVersion(year: 26, month: 11, week: 1),
    cpus: 1, byteQuota: 0,
    attachmentMap: { _ in nil },
    pinMap: { _ in 1 }, unpinMap: { _ in },
    verifyAndPin: verify,
    publish: { _, _ in true }, unpin: { _ in })
  #expect(!debugAttached)
  #expect(verifies == 0 && imageReads == 0 && rejected.image == 0)

  var attachment = ProbeAttachment()
  let attached = attachSignedProbeImage(
    TarwinCall.probeAttach, &attachment,
    resource: probe.pointee, resources: directory,
    module: 8, hookToken: 44, hook: .tracepoint,
    imageLength: UInt64(bytes.count), imageRead: { index in
      imageReads += 1
      return bytes[Int(index)]
    },
    architecture: .aarch64, hardening: probeHardening(for: .aarch64),
    train: ProbeTrainVersion(year: 26, month: 11, week: 1),
    cpus: 1, byteQuota: 0,
    attachmentMap: { _ in nil },
    pinMap: { _ in 1 }, unpinMap: { _ in },
    verifyAndPin: verify,
    publish: { _, _ in true }, unpin: { _ in })
  #expect(attached)
  #expect(verifies == 1 && imageReads != 0 && attachment.image == 55)
}
