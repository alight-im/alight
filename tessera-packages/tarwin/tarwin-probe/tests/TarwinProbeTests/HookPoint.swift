import Foundation
import Synchronization
import TarwinObject
import TarwinSyscall
import Testing

@testable import TarwinProbe

private func word(_ verdict: ProbeVerdict) -> UInt64 { ProbeNativeVerdict.encode(verdict)! }

private func name(_ result: ProbeHitResult) -> String {
  switch result {
  case .inactive: return "inactive"
  case .wrongHook: return "wrongHook"
  case .invalidVerdict: return "invalidVerdict"
  case .budgetExceeded: return "budgetExceeded"
  case .completed(.none): return "none"
  case .completed(.pass): return "pass"
  case .completed(.drop): return "drop"
  case .completed(.redirect(let endpoint)): return "redirect \(endpoint)"
  case .completed(.mark(let mark)): return "mark \(mark)"
  }
}

/// A hook point behind a reference, so expectations can name its state.
private final class Site: Sendable {
  let point: ProbeHookPoint
  init(_ identifier: UInt64, _ hook: ProbeHook) {
    point = ProbeHookPoint(identifier: identifier, hook: hook)!
  }
  var armed: Bool { point.armed }
  var owned: Bool { point.owned }
  var failureCount: UInt64 { point.failureCount }
  func claim(image: UInt64) -> Bool { point.claim(image: image) }
  func arm(image: UInt64, worstCaseCost: UInt64) -> Bool {
    point.arm(image: image, worstCaseCost: worstCaseCost)
  }
  func unpublishAndDrain(image: UInt64) -> Bool { point.unpublishAndDrain(image: image) }
}

private func armedPoint(_ hook: ProbeHook, image: UInt64 = 9, cost: UInt64 = 10) -> Site {
  let point = Site(3, hook)
  #expect(point.claim(image: image))
  #expect(point.arm(image: image, worstCaseCost: cost))
  return point
}

/// A hit whose probe retires `spent` instructions and returns `returned`.
private func hit(
  _ point: Site, _ context: ProbeContext?, spent: UInt64 = 1,
  returned: UInt64, endpoints: Set<UInt64> = []
) -> ProbeHitResult {
  var instructions: UInt64 = 100
  return point.point.hit(
    cpu: 0, context: { context }, meter: { instructions },
    enter: { _, _ in
      instructions += spent
      return returned
    },
    redirectEndpointValid: { endpoints.contains($0) })
}

private let auditContext = ProbeContext.audit(
  .handleCreation, process: 1, object: 2, right: 3, result: 0)
private let packetContext = ProbeContext.packet(
  interface: 1, direction: .ingress, byteCount: 60, transportProtocol: 6, flow: 9)

@Test func unarmedHookPointRunsNothingAndNeverBuildsItsContext() {
  let point = Site(1, .scheduler)
  var built = 0
  var metered = 0
  var entered = 0
  let result = point.point.hit(
    cpu: 0,
    context: {
      built += 1
      return .scheduler(.wakeUp, thread: 1, cpu: 0, sourceCPU: 0, targetCPU: 1)
    },
    meter: {
      metered += 1
      return 0
    },
    enter: { _, _ in
      entered += 1
      return 0
    })
  #expect(name(result) == "inactive")
  #expect(built == 0 && metered == 0 && entered == 0)
  #expect(!point.armed && !point.owned && point.failureCount == 0)
}

@Test func armedHookPointHandsTheProbeItsImageAndExactlyItsFamilyLanes() {
  let point = armedPoint(.sysExit, image: 77)
  var seenImage: UInt64 = 0
  var seen: [UInt64] = []
  var instructions: UInt64 = 0
  let result = point.point.hit(
    cpu: 5,
    context: {
      .systemCallExit(
        number: 40, argument: { 100 + $0 }, status: 7, detail: 8, first: 9, second: 10)
    },
    meter: { instructions },
    enter: { image, context in
      seenImage = image
      seen = context.withLanes { Array($0) }
      #expect(context.lane(context.laneCount) == nil)
      instructions += 3
      return 0
    })
  #expect(name(result) == "none")
  #expect(seenImage == 77)
  #expect(seen == [40, 100, 101, 102, 103, 104, 105, 7, 8, 9, 10])
}

@Test func everyHookFamilyContextFillsItsDeclaredLanesAndNothingElse() {
  let contexts: [(ProbeContext, [UInt64])] = [
    (.tracepoint(wordCount: 2, word: { 50 + $0 })!, [2, 50, 51, 0, 0]),
    (.functionEntry(argumentCount: 3, argument: { 60 + $0 })!, [3, 60, 61, 62, 0, 0, 0]),
    (
      .functionExit(argumentCount: 1, argument: { 70 + $0 }, result: 99)!,
      [1, 70, 0, 0, 0, 0, 0, 99]
    ),
    (
      .scheduler(.migration, thread: 4, cpu: 1, sourceCPU: 1, targetCPU: 2),
      [ProbeSchedulerEvent.migration.rawValue, 4, 1, 1, 2]
    ),
    (.systemCallEntry(number: 12, argument: { $0 }), [12, 0, 1, 2, 3, 4, 5]),
    (
      .block(
        .completion, device: 1, request: 2, firstBlock: 3, blockCount: 4, quality: 5, status: 6),
      [ProbeIOEvent.completion.rawValue, 1, 2, 3, 4, 5, 6]
    ),
    (
      .file(.request, volume: 1, node: 2, request: 3, operation: 4, status: 0),
      [ProbeIOEvent.request.rawValue, 1, 2, 3, 4, 0]
    ),
    (packetContext, [1, ProbePacketDirection.ingress.rawValue, 60, 6, 9]),
    (.endpoint(endpoint: 8, byteCount: 60, transportProtocol: 17, flow: 2), [8, 60, 17, 2]),
    (
      .audit(.entitlementCheck, process: 1, object: 2, right: 3, result: 4),
      [ProbeAuditEvent.entitlementCheck.rawValue, 1, 2, 3, 4]
    ),
  ]
  for (context, lanes) in contexts {
    #expect(context.withLanes { Array($0) } == lanes)
    #expect(UInt64(lanes.count) == ProbeContextLayout.lanes(for: context.hook))
  }
  // A record that does not fit the context is refused, never truncated.
  #expect(ProbeContext.tracepoint(wordCount: 5, word: { $0 }) == nil)
  #expect(ProbeContext.functionEntry(argumentCount: 7, argument: { $0 }) == nil)
  #expect(ProbeContext.functionExit(argumentCount: 7, argument: { $0 }, result: 0) == nil)
}

@Test func nativeVerdictWordsRoundTripAndMalformedWordsAreNotVerdicts() {
  let verdicts: [ProbeVerdict] = [.none, .pass, .drop, .redirect(5), .mark(0), .mark(1 << 55)]
  for verdict in verdicts {
    let decoded = ProbeNativeVerdict.decode(word(verdict))
    #expect(decoded.map { name(.completed($0)) } == name(.completed(verdict)))
  }
  #expect(ProbeNativeVerdict.encode(.redirect(ProbeNativeVerdict.operandLimit)) == nil)
  #expect(ProbeNativeVerdict.encode(.mark(ProbeNativeVerdict.operandLimit)) == nil)
  // An operand on an operand-less verdict, and an unknown kind.
  for malformed: UInt64 in [word(.pass) | 1 << 8, word(.drop) | 1 << 63, 1 << 8, 5, 0xff] {
    #expect(ProbeNativeVerdict.decode(malformed) == nil)
  }
}

@Test func observingHookAcceptsNoVerdictAndCountsEveryRejectedHit() {
  let point = armedPoint(.audit, cost: 10)
  #expect(name(hit(point, auditContext, returned: word(.none))) == "none")
  #expect(point.failureCount == 0)
  #expect(name(hit(point, auditContext, returned: word(.drop))) == "invalidVerdict")
  #expect(name(hit(point, auditContext, returned: 0xff)) == "invalidVerdict")
  #expect(name(hit(point, auditContext, spent: 11, returned: word(.none))) == "budgetExceeded")
  #expect(name(hit(point, packetContext, returned: word(.none))) == "wrongHook")
  #expect(name(hit(point, nil, returned: word(.none))) == "wrongHook")
  #expect(point.failureCount == 5)

  // A meter that runs backwards is a failed hit, not a free one.
  var instructions: UInt64 = 50
  let backwards = point.point.hit(
    cpu: 0, context: { auditContext }, meter: { instructions },
    enter: { _, _ in
      instructions = 10
      return 0
    })
  #expect(name(backwards) == "budgetExceeded")
  #expect(point.failureCount == 6)

  // A hit rejected by composition before image entry uses the same counter;
  // it is not a dispatcher-entered failure and therefore needs the explicit
  // pre-entry accounting operation.
  point.point.recordFailedHit()
  #expect(point.failureCount == 7)
}

@Test func packetFilterSiteAppliesTheVerdictAndDropsWhenTheProbeFails() {
  func decide(
    _ point: Site, spent: UInt64 = 1, returned: UInt64
  ) -> ProbePacketDecision {
    var instructions: UInt64 = 0
    return point.point.filterPacket(
      cpu: 2, context: { packetContext }, meter: { instructions },
      enter: { _, _ in
        instructions += spent
        return returned
      },
      redirectEndpointValid: { $0 == 21 })
  }
  let idle = Site(4, .packet)
  #expect(decide(idle, returned: word(.drop)) == .pass)

  let point = armedPoint(.packet)
  #expect(decide(point, returned: word(.pass)) == .pass)
  #expect(decide(point, returned: word(.drop)) == .drop)
  #expect(decide(point, returned: word(.mark(6))) == .mark(6))
  #expect(decide(point, returned: word(.redirect(21))) == .redirect(21))
  // Redirect to something that is not an endpoint, no verdict, a malformed
  // word and an overrun all leave the packet undelivered.
  #expect(decide(point, returned: word(.redirect(22))) == .drop)
  #expect(decide(point, returned: word(.none)) == .drop)
  #expect(decide(point, returned: 0x77) == .drop)
  #expect(decide(point, spent: 11, returned: word(.pass)) == .drop)
}

@Test func endpointFilterSiteDeliversOnlyOnPass() {
  let context = ProbeContext.endpoint(endpoint: 8, byteCount: 60, transportProtocol: 17, flow: 2)
  func deliver(_ point: Site, returned: UInt64) -> Bool {
    var instructions: UInt64 = 0
    return point.point.filterEndpoint(
      cpu: 0, context: { context }, meter: { instructions },
      enter: { _, _ in
        instructions += 1
        return returned
      })
  }
  let idle = Site(4, .endpoint)
  #expect(deliver(idle, returned: word(.drop)))
  let point = armedPoint(.endpoint)
  #expect(deliver(point, returned: word(.pass)))
  #expect(!deliver(point, returned: word(.drop)))
  #expect(!deliver(point, returned: word(.mark(1))))
  #expect(!deliver(point, returned: word(.redirect(1))))
  #expect(!deliver(point, returned: word(.none)))
}

@Test func hitResultFilterConversionsAreCanonicalAndFailClosed() {
  #expect(probePacketDecision(forHit: .inactive) == .pass)
  #expect(probePacketDecision(forHit: .completed(.pass)) == .pass)
  #expect(probePacketDecision(forHit: .completed(.drop)) == .drop)
  #expect(probePacketDecision(forHit: .completed(.redirect(9))) == .redirect(9))
  #expect(probePacketDecision(forHit: .completed(.mark(4))) == .mark(4))
  for failed: ProbeHitResult in [
    .wrongHook, .invalidVerdict, .budgetExceeded, .completed(.none),
  ] {
    #expect(probePacketDecision(forHit: failed) == .drop)
    #expect(!probeEndpointDelivery(forHit: failed))
  }
  #expect(probeEndpointDelivery(forHit: .inactive))
  #expect(probeEndpointDelivery(forHit: .completed(.pass)))
}

@Test func hookPointHoldsOneImageUntilItsInFlightHitsHaveDrained() {
  let point = Site(2, .audit)
  #expect(!point.claim(image: 0))
  #expect(!point.arm(image: 5, worstCaseCost: 4))  // not claimed
  #expect(point.claim(image: 5))
  #expect(!point.claim(image: 6))
  #expect(!point.armed)  // claimed is not yet visible to hits
  #expect(!point.arm(image: 6, worstCaseCost: 4))
  #expect(!point.arm(image: 5, worstCaseCost: 0))
  #expect(!point.arm(image: 5, worstCaseCost: ProbeLimit.instructions + 1))
  #expect(point.arm(image: 5, worstCaseCost: 4))
  #expect(!point.arm(image: 5, worstCaseCost: 4))
  #expect(!point.unpublishAndDrain(image: 6))
  #expect(point.armed)

  // Detach arrives while a hit is inside the probe: the probe is unpublished
  // at once but the point is not released until that hit has left.
  var drainedWhileInFlight = true
  var claimedWhileDraining = true
  var instructions: UInt64 = 0
  let inFlight = point.point.hit(
    cpu: 3, context: { auditContext }, meter: { instructions },
    enter: { _, _ in
      drainedWhileInFlight = point.unpublishAndDrain(image: 5)
      claimedWhileDraining = point.claim(image: 6)
      instructions += 1
      return 0
    })
  #expect(name(inFlight) == "none")
  #expect(!drainedWhileInFlight && !claimedWhileDraining)
  #expect(!point.armed && point.owned)
  #expect(name(hit(point, auditContext, returned: 0)) == "inactive")
  #expect(point.unpublishAndDrain(image: 5))
  #expect(!point.unpublishAndDrain(image: 5))
  #expect(!point.owned)
  #expect(point.claim(image: 6) && point.arm(image: 6, worstCaseCost: 4))
}

private final class HookRace: Sendable {
  let point = Site(1, .scheduler)
  /// The image whose pins are currently held; zero once detach released them.
  let pinned = Atomic<UInt64>(0)
  let enteredUnpinned = Atomic<UInt64>(0)
  let entered = Atomic<UInt64>(0)
  let stop = Atomic<Bool>(false)
}

@Test func noHitEntersAnImageAfterItsDetachHasDrained() {
  let race = HookRace()
  let group = DispatchGroup()
  for cpu in 0..<3 {
    let thread = Thread {
      while !race.stop.load(ordering: .relaxed) {
        race.point.point.observe(
          cpu: UInt64(cpu),
          context: { .scheduler(.contextSwitch, thread: 1, cpu: 0, sourceCPU: 0, targetCPU: 0) },
          meter: { 0 },
          enter: { image, _ in
            if race.pinned.load(ordering: .sequentiallyConsistent) != image {
              race.enteredUnpinned.wrappingAdd(1, ordering: .relaxed)
            }
            race.entered.wrappingAdd(1, ordering: .relaxed)
            return 0
          })
      }
      group.leave()
    }
    group.enter()
    thread.start()
  }
  var cycles: UInt64 = 0
  let deadline = Date().addingTimeInterval(20)
  // Each cycle publishes a different image, lets hits run, then detaches and
  // releases the pin only once the point reports the drain complete.
  while (cycles < 2_000 || race.entered.load(ordering: .relaxed) < 2_000) && Date() < deadline {
    let image = cycles + 1
    race.pinned.store(image, ordering: .sequentiallyConsistent)
    #expect(race.point.claim(image: image))
    #expect(race.point.arm(image: image, worstCaseCost: 8))
    while !race.point.unpublishAndDrain(image: image) {}
    race.pinned.store(0, ordering: .sequentiallyConsistent)
    cycles += 1
  }
  race.stop.store(true, ordering: .relaxed)
  group.wait()
  #expect(race.entered.load(ordering: .relaxed) != 0)
  #expect(race.enteredUnpinned.load(ordering: .relaxed) == 0)
  #expect(!race.point.owned)
}

private func hookObject(
  _ source: borrowing KoidSource, kind: UInt32, rights: UInt64
) -> UnsafeMutablePointer<ObjectHeader> {
  let pointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  pointer.initialize(
    to: ObjectHeader(source: source, ownerJob: 1, kind: kind, maximumRights: rights)!)
  return pointer
}

private func withDirectory<R>(capacity: UInt64, _ body: (inout ProbeHookDirectory) -> R) -> R {
  let bytes = Int(ProbeHookDirectory.storageBytes(capacity: capacity)!)
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: bytes, alignment: MemoryLayout<ProbeHookPoint>.alignment)
  defer { storage.deallocate() }
  var directory = ProbeHookDirectory(storage: storage)!
  return body(&directory)
}

@Test func hookDirectoryRegistersPointsUpToItsStorageAndResolvesOnlyThose() {
  #expect(ProbeHookDirectory.storageBytes(capacity: 0) == nil)
  let empty = ProbeHookDirectory(storage: UnsafeMutableRawBufferPointer(start: nil, count: 0))
  let refused = empty == nil
  #expect(refused)
  withDirectory(capacity: 3) { directory in
    let capacity = directory.capacity
    let packet = directory.register(.packet)
    let audit = directory.register(.audit)
    let block = directory.register(.block)
    let overflow = directory.register(.tracepoint)
    #expect(capacity == 3 && overflow == nil)
    #expect(packet != nil && audit != nil && block != nil)
    #expect(Set([packet, audit, block]).count == 3)
    let families = [directory.hook(packet!), directory.hook(audit!), directory.hook(block!)]
    #expect(families == [.packet, .audit, .block])
    let auditIdentifier = directory.point(audit!)!.pointee.identifier
    #expect(auditIdentifier == audit!)
    let unregistered = [
      directory.point(0) == nil, directory.point(block! + 1) == nil,
      directory.hook(UInt64.max) == nil,
    ]
    #expect(unregistered == [true, true, true])
  }
}

@Test func signedProbeAttachesOnlyToTheHookPointItsManifestNames() {
  let ids = KoidSource()
  let resource = hookObject(
    ids, kind: TarwinKind.resource, rights: ResourceDirectory.maximumRights)
  let first = hookObject(ids, kind: TarwinKind.probe, rights: ProbeObjectRights.maximum)
  let second = hookObject(ids, kind: TarwinKind.probe, rights: ProbeObjectRights.maximum)
  defer {
    for object in [resource, first, second] {
      #expect(object.pointee.release() == .destroy)
      object.deinitialize(count: 1)
      object.deallocate()
    }
  }
  let slots = UnsafeMutableBufferPointer<ResourceSlot>.allocate(
    capacity: TarwinResourceKind.kindCount)
  slots.initialize(repeating: ResourceSlot())
  defer {
    slots.deinitialize()
    slots.deallocate()
  }
  var resources = ResourceDirectory(slots: slots)!
  #expect(resources.register(resource.pointee, kind: .probe) == .created)

  // The fixture image is signed for tracepoint hook 44.
  let bytes = makeProbeELF()
  withDirectory(capacity: 64) { directory in
    var named: UInt64 = 0
    var otherTracepoint: UInt64 = 0
    var otherFamily: UInt64 = 0
    for index in 1...46 {
      let identifier = directory.register(index == 45 ? .audit : .tracepoint)!
      if index == 44 { named = identifier }
      if index == 45 { otherFamily = identifier }
      if index == 46 { otherTracepoint = identifier }
    }
    var unpinned: [UInt64] = []
    func attach(
      _ attachment: inout ProbeAttachment, _ identifier: UInt64,
      _ object: UnsafeMutablePointer<ObjectHeader>
    ) -> Bool {
      attachSignedProbeImage(
        TarwinCall.probeAttach, &attachment, at: directory.point(identifier)!.pointee,
        resource: resource.pointee, resources: resources, probeObject: object.pointee,
        module: 8, imageLength: UInt64(bytes.count), imageRead: { bytes[Int($0)] },
        architecture: .aarch64, hardening: probeHardening(for: .aarch64),
        train: ProbeTrainVersion(year: 26, month: 11, week: 1),
        cpus: 1, byteQuota: 0,
        attachmentMap: { _ in nil }, pinMap: { _ in 1 }, unpinMap: { _ in },
        verifyAndPin: { _, _ in 55 }, unpin: { unpinned.append($0) })
    }
    func runs(_ identifier: UInt64) -> Bool {
      var entered = false
      var instructions: UInt64 = 0
      directory.point(identifier)!.pointee.observe(
        cpu: 0, context: { .tracepoint(wordCount: 0, word: { $0 }) },
        meter: { instructions },
        enter: { image, _ in
          entered = image == 55
          instructions += 1
          return 0
        })
      return entered
    }

    var wrong = ProbeAttachment()
    let wrongPoint = attach(&wrong, otherTracepoint, first)
    let wrongFamily = attach(&wrong, otherFamily, first)
    let wrongImage = wrong.image
    #expect(!wrongPoint && !wrongFamily)
    #expect(wrongImage == 0 && !runs(otherTracepoint) && !runs(named))

    var attachment = ProbeAttachment()
    let attached = attach(&attachment, named, first)
    // The attach transaction is intentionally two-stage: claiming the point
    // proves exclusive ownership but cannot make the image visible before
    // the system call's final handle installation succeeds.
    #expect(attached && !runs(named) && !runs(otherTracepoint))
    // Rolling the claim back before commit cannot wait for hits: none can
    // have entered while the point remained unarmed.
    let abandoned = detachProbe(
      &attachment, from: directory.point(named)!.pointee,
      unpin: { unpinned.append($0) }, unpinMap: { _ in })
    #expect(abandoned && attachment.image == 0 && unpinned == [55] && !runs(named))
    attachment = ProbeAttachment()
    let reclaimed = attach(&attachment, named, first)
    #expect(reclaimed && !runs(named))
    let armed = armSignedProbeImage(
      attachment, at: directory.point(named)!.pointee)
    #expect(armed && runs(named) && !runs(otherTracepoint))
    // The point is taken: a second attachment is refused and its pin undone.
    var rival = ProbeAttachment()
    let rivalAttached = attach(&rival, named, second)
    let rivalImage = rival.image
    #expect(!rivalAttached && rivalImage == 0 && unpinned == [55, 55])

    // Detaching from another point changes nothing.
    let point = directory.point(named)!
    let detachedElsewhere = detachProbe(
      &attachment, from: directory.point(otherTracepoint)!.pointee,
      unpin: { unpinned.append($0) }, unpinMap: { _ in })
    #expect(!detachedElsewhere && runs(named))
    let detached = detachProbe(
      &attachment, from: point.pointee, unpin: { unpinned.append($0) }, unpinMap: { _ in })
    let detachedImage = attachment.image
    #expect(detached && detachedImage == 0 && unpinned == [55, 55, 55] && !runs(named))
    let reattached = attach(&rival, named, second)
    #expect(reattached && !runs(named))
    let rearmed = armSignedProbeImage(rival, at: point.pointee)
    #expect(rearmed && runs(named))
    let closed = detachProbeForLastHandleClose(
      &rival, from: point.pointee,
      HandleCloseOutcome(
        closed: true, lastHandle: true, koid: second.pointee.koid, kind: TarwinKind.probe),
      unpin: { unpinned.append($0) }, unpinMap: { _ in })
    #expect(closed && !runs(named))
  }
}

@Test func canonicalKernelHooksRegisterBeforeAdditionalPointsAndCanBeAdopted() {
  withDirectory(capacity: 7) { directory in
    let hooks = ProbeCanonicalHookSet.register(into: &directory)
    #expect(hooks != nil)
    guard let hooks else { return }
    #expect(directory.hook(hooks.scheduler) == .scheduler)
    #expect(directory.hook(hooks.systemCallEntry) == .sysEnter)
    #expect(directory.hook(hooks.systemCallExit) == .sysExit)
    #expect(directory.hook(hooks.block) == .block)
    #expect(directory.hook(hooks.file) == .fileEvent)
    #expect(directory.hook(hooks.audit) == .audit)

    let additional = directory.register(.tracepoint)
    #expect(additional != nil)
    #expect(ProbeCanonicalHookSet.adopt(from: directory) == hooks)
    #expect(directory.count == ProbeCanonicalHookSet.count + 1)
  }
}

@Test func canonicalKernelHooksRefuseShortOrPrepopulatedDirectories() {
  withDirectory(capacity: ProbeCanonicalHookSet.count - 1) { directory in
    #expect(ProbeCanonicalHookSet.register(into: &directory) == nil)
    #expect(directory.count == 0)
  }
  withDirectory(capacity: ProbeCanonicalHookSet.count) { directory in
    #expect(directory.register(.tracepoint) != nil)
    #expect(ProbeCanonicalHookSet.register(into: &directory) == nil)
    #expect(ProbeCanonicalHookSet.adopt(from: directory) == nil)
  }
  withDirectory(capacity: ProbeCanonicalHookSet.count) { directory in
    #expect(directory.register(.scheduler) != nil)
    #expect(directory.register(.tracepoint) != nil)
    while directory.count < ProbeCanonicalHookSet.count {
      #expect(directory.register(.audit) != nil)
    }
    #expect(ProbeCanonicalHookSet.adopt(from: directory) == nil)
  }
}
