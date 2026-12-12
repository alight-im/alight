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

private func object(
  _ source: borrowing KoidSource, kind: UInt32, rights: UInt64
) -> UnsafeMutablePointer<ObjectHeader> {
  let pointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  pointer.initialize(
    to: ObjectHeader(source: source, ownerJob: 1, kind: kind, maximumRights: rights)!)
  return pointer
}

private func destroy(_ object: UnsafeMutablePointer<ObjectHeader>) {
  object.deinitialize(count: 1)
  object.deallocate()
}

@Test func probeAttachAuthorityIsTheExactRegisteredProbeResourceObject() {
  let ids = KoidSource()
  let probe = probeAuthorityObject(ids)
  let debug = probeAuthorityObject(ids)
  let lifetime = object(ids, kind: TarwinKind.probe, rights: ProbeObjectRights.maximum)
  let wrongType = object(ids, kind: TarwinKind.performanceSession, rights: ProbeObjectRights.maximum)
  let prehandled = object(ids, kind: TarwinKind.probe, rights: ProbeObjectRights.maximum)
  let prehandledRetained = prehandled.pointee.retainHandle()
  #expect(prehandledRetained)
  defer {
    for object in [probe, debug, lifetime, wrongType, prehandled] {
      #expect(object.pointee.release() == .destroy)
      destroy(object)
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
    probeObject: lifetime.pointee,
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
    probeObject: lifetime.pointee,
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
  #expect(attachment.objectKoid == lifetime.pointee.koid)
  let validLifetime = validProbeObjectHeader(lifetime.pointee)
  let validWrongType = validProbeObjectHeader(wrongType.pointee)
  #expect(validLifetime)
  #expect(!validWrongType)

  let readsBeforePrehandled = imageReads
  var prehandledAttachment = ProbeAttachment()
  let prehandledAttached = attachSignedProbeImage(
    TarwinCall.probeAttach, &prehandledAttachment,
    resource: probe.pointee, resources: directory,
    probeObject: prehandled.pointee,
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
  #expect(!prehandledAttached)
  #expect(imageReads == readsBeforePrehandled && prehandledAttachment.image == 0)
  let prehandledReleased = prehandled.pointee.releaseHandle()
  #expect(prehandledReleased)
}

@Test func networkAuthorityIsExactlyTheTwoTrafficFilterHooks() {
  for hook in [
    ProbeHook.tracepoint, .entry, .exit, .scheduler, .sysEnter, .sysExit, .block, .fileEvent,
    .audit,
  ] {
    #expect(!probeHookUsesNetworkAuthority(hook))
  }
  #expect(probeHookUsesNetworkAuthority(.packet))
  #expect(probeHookUsesNetworkAuthority(.endpoint))
}

@Test func filterAttachAuthorityIsTheRegisteredProbeAndNetworkObjects() {
  let ids = KoidSource()
  let probe = probeAuthorityObject(ids)
  let network = probeAuthorityObject(ids)
  let debug = probeAuthorityObject(ids)
  let counterfeit = probeAuthorityObject(ids)
  let lifetime = object(ids, kind: TarwinKind.probe, rights: ProbeObjectRights.maximum)
  defer {
    for object in [probe, network, debug, counterfeit, lifetime] {
      #expect(object.pointee.release() == .destroy)
      destroy(object)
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
  #expect(directory.register(network.pointee, kind: .network) == .created)
  #expect(directory.register(debug.pointee, kind: .debug) == .created)

  var verifies = 0
  var imageReads = 0
  var publishes = 0
  func reset() {
    verifies = 0
    imageReads = 0
    publishes = 0
  }
  func attempt(
    _ bytes: [UInt8], resource: borrowing ObjectHeader, network networkResource: borrowing ObjectHeader,
    hook: ProbeHook, attachment: inout ProbeAttachment
  ) -> Bool {
    attachSignedProbeFilter(
      TarwinCall.probeAttach, &attachment,
      resource: resource, network: networkResource, resources: directory,
      probeObject: lifetime.pointee,
      module: 8, hookToken: 44, hook: hook,
      imageLength: UInt64(bytes.count), imageRead: { index in
        imageReads += 1
        return bytes[Int(index)]
      },
      architecture: .aarch64, hardening: probeHardening(for: .aarch64),
      train: ProbeTrainVersion(year: 26, month: 11, week: 1),
      cpus: 1, byteQuota: 0,
      attachmentMap: { _ in nil }, pinMap: { _ in 1 }, unpinMap: { _ in },
      verifyAndPin: { module, hookToken in
        verifies += 1
        return module == 8 && hookToken == 44 ? 55 : 0
      },
      publish: { _, _ in
        publishes += 1
        return true
      }, unpin: { _ in })
  }

  for hook in [ProbeHook.packet, .endpoint] {
    let bytes = makeProbeELF(hook: hook)

    reset()
    var valid = ProbeAttachment()
    #expect(
      attempt(
        bytes, resource: probe.pointee, network: network.pointee, hook: hook, attachment: &valid))
    #expect(valid.image == 55 && verifies == 1 && imageReads != 0 && publishes == 1)
    #expect(valid.objectKoid == lifetime.pointee.koid)

    reset()
    var wrongProbe = ProbeAttachment()
    #expect(
      !attempt(
        bytes, resource: debug.pointee, network: network.pointee, hook: hook,
        attachment: &wrongProbe))
    #expect(imageReads == 0 && verifies == 0 && publishes == 0 && wrongProbe.image == 0)

    for wrongNetwork in [probe, debug, counterfeit] {
      reset()
      var refused = ProbeAttachment()
      #expect(
        !attempt(
          bytes, resource: probe.pointee, network: wrongNetwork.pointee, hook: hook,
          attachment: &refused))
      #expect(imageReads == 0 && verifies == 0 && publishes == 0 && refused.image == 0)
    }

    // The observing-hook boundary is fail-closed for filter hooks even when
    // both singleton resources are held; filter authority has one entry.
    reset()
    var observingBoundary = ProbeAttachment()
    #expect(
      !attachSignedProbeImage(
        TarwinCall.probeAttach, &observingBoundary,
        resource: probe.pointee, resources: directory,
        probeObject: lifetime.pointee,
        module: 8, hookToken: 44, hook: hook,
        imageLength: UInt64(bytes.count), imageRead: { index in
          imageReads += 1
          return bytes[Int(index)]
        },
        architecture: .aarch64, hardening: probeHardening(for: .aarch64),
        train: ProbeTrainVersion(year: 26, month: 11, week: 1),
        cpus: 1, byteQuota: 0,
        attachmentMap: { _ in nil }, pinMap: { _ in 1 }, unpinMap: { _ in },
        verifyAndPin: { _, _ in 55 }, publish: { _, _ in true }, unpin: { _ in }))
    #expect(imageReads == 0 && verifies == 0 && publishes == 0 && observingBoundary.image == 0)
  }
}

@Test func probeLastHandleCloseDetachesOnlyTheExactProbeObject() {
  var attachment = ProbeAttachment()
  attachment.image = 91
  attachment.hookToken = 17
  attachment.hook = .audit
  attachment.verifiedCost = 4
  attachment.objectKoid = 77

  var drained: [(UInt64, UInt64)] = []
  var unpinned: [UInt64] = []
  let unpublish = { (hook: UInt64, image: UInt64) in
    drained.append((hook, image))
    return true
  }
  let unpin = { (pin: UInt64) in unpinned.append(pin) }

  let notClosed = attachment.detachForLastHandleClose(
    HandleCloseOutcome(closed: false, lastHandle: true, koid: 77, kind: TarwinKind.probe),
    unpublish, unpin, { _ in })
  let notLast = attachment.detachForLastHandleClose(
    HandleCloseOutcome(closed: true, lastHandle: false, koid: 77, kind: TarwinKind.probe),
    unpublish, unpin, { _ in })
  let wrongKoid = attachment.detachForLastHandleClose(
    HandleCloseOutcome(closed: true, lastHandle: true, koid: 78, kind: TarwinKind.probe),
    unpublish, unpin, { _ in })
  let wrongKind = attachment.detachForLastHandleClose(
    HandleCloseOutcome(closed: true, lastHandle: true, koid: 77, kind: TarwinKind.performanceSession),
    unpublish, unpin, { _ in })
  #expect(!notClosed && !notLast && !wrongKoid && !wrongKind)
  #expect(drained.isEmpty && unpinned.isEmpty && attachment.image == 91)

  let detached = attachment.detachForLastHandleClose(
    HandleCloseOutcome(closed: true, lastHandle: true, koid: 77, kind: TarwinKind.probe),
    unpublish, unpin, { _ in })
  #expect(detached)
  #expect(drained.count == 1 && drained[0].0 == 17 && drained[0].1 == 91)
  #expect(unpinned == [91] && attachment.image == 0 && attachment.objectKoid == 0)
}
