import TarwinProbe

// The Probes suite (Tarwin.md section 34.1, section 27) executed on the
// hosted machine. These cases drive tarwin-probe's production cost algebra,
// attachment admission, pin ownership, metered runtime and hook-point state
// machine on a hosted virtual CPU. The compiler's source verifier and signed
// native image loading are separate evidence; here the entry is a closure of
// the case and the instruction meter is the case's counter, exactly as the
// native finite verifier and hook-semantics sequences define the kernel-side
// behavior.

/// One finite observation sequence. `finish` is evidence that the sequence
/// reached its explicit end; an early return after a harness refusal leaves
/// it false even when no expectation failed.
private struct HostedProbeChecks: Sendable {
  var failures: [String] = []
  var rows: [String] = []
  private(set) var completed = false

  mutating func expect(_ holds: Bool, _ observation: String) {
    rows.append("probe-observation\t\(holds ? "pass" : "fail")\t\(observation)")
    if !holds { failures.append(observation) }
  }

  mutating func fail(_ observation: String) {
    expect(false, observation)
  }

  mutating func finish() {
    completed = true
  }
}

private let limit = ProbeLimit.instructions

private func admissible(_ cost: UInt64) -> Bool { cost != 0 && cost <= limit }

private let array = ProbeMapShape(kind: .arrayMap, capacity: 2, elementSize: 8)

/// What one attach attempt left pinned, as counts the closures keep.
private struct Pins {
  var maps = 0
  var mapPins = 0
  var mapUnpins = 0
  var images = 0
  var imageUnpins = 0
  var published = 0
  var drainedBeforeUnpin = true
}

private func request(
  cost: UInt64 = 100, hook: ProbeHook = .packet, declared: ProbeHook? = nil, maps: UInt64 = 0,
  cpus: UInt64 = 1, quota: UInt64 = 4096, module: UInt64 = 1, token: UInt64 = 9
) -> ProbeAttachmentRequest {
  ProbeAttachmentRequest(
    module: module, hookToken: token, hook: hook, declaredHook: declared ?? hook,
    worstCaseCost: cost, mapCount: maps, cpus: cpus, byteQuota: quota)
}

/// Attach with maps the service resolved to objects 30, 31, ... of the
/// declared shape (or of `presented` when the service presents another).
private func attach(
  _ attachment: inout ProbeAttachment, _ request: ProbeAttachmentRequest, pins: inout Pins,
  resource: Bool = true, presented: ProbeMapShape = array, sameObject: Bool = false,
  verifies: Bool = true, publishes: Bool = true
) -> Bool {
  attachment.attach(
    resource, request,
    { _ in array },
    { index in ProbeMapObject(object: sameObject ? 30 : 30 &+ index, shape: presented) },
    { object in
      pins.maps &+= 1
      pins.mapPins &+= 1
      return object &+ 100
    },
    { _ in
      pins.maps &-= 1
      pins.mapUnpins &+= 1
    },
    { module, _ in
      guard verifies else { return 0 }
      pins.images &+= 1
      return module &+ 1000
    },
    { _, _ in
      if publishes { pins.published &+= 1 }
      return publishes
    },
    { _ in
      pins.images &-= 1
      pins.imageUnpins &+= 1
    })
}

private func detach(_ attachment: inout ProbeAttachment, pins: inout Pins, drained: Bool = true)
  -> Bool
{
  attachment.detach(
    { _, _ in
      if drained {
        pins.published &-= 1
        if pins.imageUnpins != 0 || pins.mapUnpins != 0 { pins.drainedBeforeUnpin = false }
      }
      return drained
    },
    { _ in
      pins.images &-= 1
      pins.imageUnpins &+= 1
    },
    { _ in
      pins.maps &-= 1
      pins.mapUnpins &+= 1
    })
}

// MARK: probes.verifier-positive

private func verifierAccepts(_ checks: inout HostedProbeChecks) {
  checks.expect(sequentialCost(0, 0) == 0, "an empty sequence costs nothing")
  checks.expect(
    sequentialCost(40, 2) == 42 && sequentialCost(2, 40) == 42,
    "a sequence costs the sum of its parts in either order")
  checks.expect(
    branchCost(10, 20) == branchCost(20, 10) && branchCost(10, 20) > 20
      && branchCost(10, 20) < sequentialCost(10, 20),
    "a branch costs its dearer arm plus the test, not both arms")
  // A loop is charged its body and back-edge for every proven iteration.
  var loopsScale = true
  var bound: UInt64 = 1
  while bound <= 64 {
    let cost = loopCost(7, bound)
    if !admissible(cost) || cost < 7 &* bound || loopCost(7, bound &+ 1) <= cost
      || loopCost(8, bound) <= cost
    {
      loopsScale = false
    }
    bound &*= 2
  }
  checks.expect(
    loopsScale, "a bounded loop is admitted at a cost that grows with its body and its bound")
  checks.expect(
    sequentialCost(limit &- 1, 1) == limit && admissible(sequentialCost(limit, 0)),
    "a sequence reaching exactly the instruction bound is admitted")
  checks.expect(
    admissible(branchCost(limit &- 1, 3)), "a branch reaching exactly the bound is admitted")
  checks.expect(
    loopCost(limit &- 2, 1) == limit, "a loop reaching exactly the bound is admitted")
  // Nested structure composes: a loop of branches inside a sequence.
  let nested = sequentialCost(5, loopCost(branchCost(3, 9), 100))
  checks.expect(
    admissible(nested) && nested > 100 &* 9, "nested bounded control flow is admitted")

  var pins = Pins()
  var atBound = ProbeAttachment()
  checks.expect(
    attach(&atBound, request(cost: limit), pins: &pins) && atBound.image != 0
      && atBound.verifiedCost == limit,
    "a probe whose verified cost is exactly the bound attaches")
  checks.expect(
    pins.images == 1 && pins.published == 1, "attaching pinned the image and published the hook")
  checks.expect(
    detach(&atBound, pins: &pins) && atBound.image == 0 && pins.images == 0
      && pins.published == 0,
    "detaching unpublished the hook and released the image")
  var held = Pins()
  var mapped = ProbeAttachment()
  checks.expect(
    attach(&mapped, request(hook: .audit, maps: 2, quota: 32), pins: &held),
    "a probe whose two declared maps exactly fill its quota attaches")
  checks.expect(
    mapped.mapPinCount == 2 && held.maps == 2 && mapped.pinnedMap(0) != 0
      && mapped.pinnedMap(1) != 0 && mapped.pinnedMap(0) != mapped.pinnedMap(1)
      && mapped.pinnedMap(2) == 0,
    "each declared map is pinned once, before the hook is published")
  checks.expect(
    !detach(&mapped, pins: &held, drained: false) && held.maps == 2 && held.images == 1
      && mapped.image != 0,
    "while hits are still in flight nothing is released")
  checks.expect(
    detach(&mapped, pins: &held) && held.maps == 0 && held.images == 0 && held.drainedBeforeUnpin,
    "the maps and image are released only after the hook has drained")
  var again = Pins()
  checks.expect(
    attach(&mapped, request(hook: .tracepoint), pins: &again) && detach(&mapped, pins: &again),
    "a detached attachment can attach another probe")
  // Every map kind in a shape the profile allows is a valid declaration.
  checks.expect(
    validMap(ProbeMapShape(kind: .arrayMap, capacity: 16, elementSize: 8), 1, 128)
      && validMap(
        ProbeMapShape(kind: .hashTable, capacity: 16, elementSize: ProbeHashMap.entryBytes), 1,
        16 &* ProbeHashMap.entryBytes)
      && validMap(ProbeMapShape(kind: .perCpu, capacity: 4, elementSize: 8), 4, 128)
      && validMap(ProbeMapShape(kind: .ring, capacity: 64, elementSize: 64), 1, 4096),
    "array, hash, per-processor and ring maps that fit the quota exactly are valid")
  checks.finish()
}

// MARK: probes.verifier-negative

private func verifierRefuses(_ checks: inout HostedProbeChecks) {
  checks.expect(
    !admissible(sequentialCost(limit, 1)) && !admissible(sequentialCost(1, limit)),
    "a sequence one instruction past the bound is refused")
  checks.expect(
    !admissible(branchCost(limit, 0)), "a branch whose test passes the bound is refused")
  checks.expect(
    !admissible(loopCost(limit &- 1, 1)), "a loop whose back-edge passes the bound is refused")
  checks.expect(
    !admissible(loopCost(limit / 2, 2)) && !admissible(loopCost(1, limit)),
    "a loop whose iterations together pass the bound is refused")
  checks.expect(
    !admissible(loopCost(1, .max)) && !admissible(loopCost(.max, 1))
      && !admissible(sequentialCost(.max, .max)),
    "a cost that would overflow is refused, never wrapped into a small one")
  // Once refused, no enclosing structure makes the probe admissible again.
  let refused = sequentialCost(limit, 1)
  checks.expect(
    !admissible(sequentialCost(refused, 0)) && !admissible(sequentialCost(0, refused))
      && !admissible(branchCost(refused, 0)) && !admissible(branchCost(0, refused))
      && !admissible(loopCost(refused, 1)) && !admissible(loopCost(refused, 0)),
    "a refused part refuses every sequence, branch and loop around it")

  var pins = Pins()
  var attachment = ProbeAttachment()
  func untouched(_ attachment: borrowing ProbeAttachment, _ pins: Pins) -> Bool {
    attachment.image == 0 && attachment.mapPinCount == 0 && pins.maps == 0 && pins.images == 0
      && pins.published == 0
  }
  checks.expect(
    !attach(&attachment, request(), pins: &pins, resource: false) && untouched(attachment, pins)
      && pins.mapPins == 0,
    "without the Probe resource nothing attaches")
  checks.expect(
    !attach(&attachment, request(cost: limit &+ 1), pins: &pins) && untouched(attachment, pins),
    "a manifest cost one past the bound does not attach")
  checks.expect(
    !attach(&attachment, request(cost: 0), pins: &pins) && untouched(attachment, pins),
    "a manifest with no verified cost does not attach")
  checks.expect(
    !attach(&attachment, request(hook: .endpoint, declared: .packet), pins: &pins)
      && untouched(attachment, pins),
    "a probe verified for one hook does not attach to another")
  checks.expect(
    !attach(&attachment, request(module: 0), pins: &pins)
      && !attach(&attachment, request(token: 0), pins: &pins) && untouched(attachment, pins),
    "a request naming no image or no hook does not attach")
  checks.expect(
    !attach(&attachment, request(maps: 65), pins: &pins) && untouched(attachment, pins),
    "more maps than a probe may declare do not attach")
  checks.expect(
    !attach(&attachment, request(cpus: 0), pins: &pins) && untouched(attachment, pins),
    "a probe for no processor does not attach")
  checks.expect(
    !attach(
      &attachment, request(maps: 1), pins: &pins,
      presented: ProbeMapShape(kind: .arrayMap, capacity: 4, elementSize: 8))
      && untouched(attachment, pins),
    "a map object that differs from the signed declaration does not attach")
  var before = pins.mapPins
  checks.expect(
    !attach(&attachment, request(maps: 2), pins: &pins, sameObject: true)
      && untouched(attachment, pins) && pins.mapPins &- before == 1,
    "one map object presented for two declarations does not attach, and its first pin is returned")
  before = pins.mapPins
  checks.expect(
    !attach(&attachment, request(maps: 2, quota: 31), pins: &pins) && untouched(attachment, pins),
    "maps one byte past the quota do not attach, and the pins taken are returned")
  checks.expect(
    !attach(&attachment, request(maps: 2), pins: &pins, verifies: false)
      && untouched(attachment, pins),
    "an image that fails verification does not attach, and its map pins are returned")
  let unpinsBefore = pins.imageUnpins
  checks.expect(
    !attach(&attachment, request(maps: 2), pins: &pins, publishes: false)
      && untouched(attachment, pins) && pins.imageUnpins == unpinsBefore &+ 1,
    "a hook that cannot be published leaves no image or map pinned")
  checks.expect(
    attach(&attachment, request(), pins: &pins) && !attach(&attachment, request(), pins: &pins)
      && pins.images == 1 && pins.published == 1,
    "a second probe does not attach over a live one")
  checks.expect(detach(&attachment, pins: &pins), "the live probe detaches")
  checks.expect(
    !detach(&attachment, pins: &pins) && pins.images == 0 && pins.published == 0,
    "a detached attachment has nothing to detach")
  // Map declarations outside the profile.
  checks.expect(
    !validMap(ProbeMapShape(kind: .arrayMap, capacity: 0, elementSize: 8), 1, .max)
      && !validMap(ProbeMapShape(kind: .arrayMap, capacity: 8, elementSize: 0), 1, .max),
    "an empty map or empty element is not a map")
  checks.expect(
    !validMap(ProbeMapShape(kind: .ring, capacity: 96, elementSize: 64), 1, .max),
    "a ring whose capacity is not a power of two is not a map")
  checks.expect(
    !validMap(ProbeMapShape(kind: .perCpu, capacity: 4, elementSize: 8), 4, 127)
      && !validMap(ProbeMapShape(kind: .perCpu, capacity: 4, elementSize: 8), 0, .max),
    "a per-processor map past its quota, or for no processor, is not a map")
  let perCpu = ProbeMapShape(kind: .perCpu, capacity: 4, elementSize: 8)
  let absent = mapOffset(perCpu, 0, 4, 4, 128)
  checks.expect(
    mapOffset(perCpu, 1, 4, 3, 128) < 128 && mapOffset(perCpu, 4, 4, 0, 128) == absent
      && mapOffset(perCpu, 1, 4, 3, 127) == absent && mapOffset(array, 1, 4, 1, 128) == absent
      && absent >= 128,
    "an index, processor or map outside the declaration has no offset inside the map")
  checks.finish()
}

// MARK: probes.hooks

private func same(_ result: ProbeHitResult, _ verdict: ProbeVerdict) -> Bool {
  guard case .completed(let got) = result else { return false }
  switch (got, verdict) {
  case (.none, .none), (.pass, .pass), (.drop, .drop): return true
  case (.redirect(let a), .redirect(let b)): return a == b
  case (.mark(let a), .mark(let b)): return a == b
  default: return false
  }
}

private func hooks(_ checks: inout HostedProbeChecks) {
  let all: InlineArray<11, ProbeHook> = [
    .tracepoint, .entry, .exit, .scheduler, .sysEnter, .sysExit, .block, .fileEvent, .packet,
    .endpoint, .audit,
  ]
  var readsContext = true
  var observersOnlyObserve = true
  var index = 0
  while index < 11 {
    let hook = all[index]
    if !effectAllowed(hook, .readContext) { readsContext = false }
    if hook != .packet && hook != .endpoint {
      if !effectAllowed(hook, .mapAccess) || !effectAllowed(hook, .ringWrite)
        || effectAllowed(hook, .pass) || effectAllowed(hook, .drop)
        || effectAllowed(hook, .redirect) || effectAllowed(hook, .mark)
        || !verdictAllowed(hook, .none) || verdictAllowed(hook, .drop)
        || verdictAllowed(hook, .pass)
      {
        observersOnlyObserve = false
      }
    }
    index &+= 1
  }
  checks.expect(readsContext, "every hook may read its own context")
  checks.expect(
    observersOnlyObserve, "an observing hook writes maps and rings and returns no verdict")
  checks.expect(
    verdictAllowed(.packet, .pass) && verdictAllowed(.packet, .drop)
      && verdictAllowed(.packet, .redirect(7)) && verdictAllowed(.packet, .mark(1))
      && !verdictAllowed(.packet, .none),
    "a packet filter must answer pass, drop, redirect or mark")
  checks.expect(
    verdictAllowed(.endpoint, .pass) && verdictAllowed(.endpoint, .drop)
      && !verdictAllowed(.endpoint, .redirect(7)) && !verdictAllowed(.endpoint, .mark(1))
      && !verdictAllowed(.endpoint, .none),
    "an endpoint filter must answer pass or drop and nothing else")
  checks.expect(
    verdictAccepted(.packet, .redirect(7), redirectEndpointValid: { $0 == 7 })
      && !verdictAccepted(.packet, .redirect(8), redirectEndpointValid: { $0 == 7 })
      && !verdictAccepted(.packet, .redirect(0), redirectEndpointValid: { _ in true }),
    "a redirect is accepted only to an endpoint the kernel resolves")

  // The metered runtime over an attachment.
  var pins = Pins()
  var attachment = ProbeAttachment()
  var entered = 0
  checks.expect(
    !same(
      runProbe(
        attachment, .packet, 9, { 0 },
        {
          entered &+= 1
          return .pass
        }), .pass) && entered == 0,
    "with no probe attached the entry is never run")
  guard attach(&attachment, request(cost: 100), pins: &pins) else {
    checks.fail("a packet probe attaches")
    return
  }
  var wrongHook = false
  if case .wrongHook = runProbe(attachment, .endpoint, 9, { 0 }, { .pass }),
    case .wrongHook = runProbe(attachment, .packet, 8, { 0 }, { .pass })
  {
    wrongHook = true
  }
  checks.expect(wrongHook, "a hit on another hook kind or another hook is not this probe's")
  var clock: UInt64 = 0
  func run(_ spent: UInt64, _ verdict: ProbeVerdict) -> ProbeHitResult {
    clock = 1000
    return runProbe(
      attachment, .packet, 9, { clock },
      {
        clock &+= spent
        return verdict
      }, redirectEndpointValid: { $0 == 7 })
  }
  checks.expect(
    same(run(100, .drop), .drop), "a probe that spends exactly its verified cost completes")
  var over = false
  if case .budgetExceeded = run(101, .drop) { over = true }
  checks.expect(over, "one instruction past its verified cost is a budget violation")
  var backwards = false
  var reading: UInt64 = 500
  if case .budgetExceeded = runProbe(
    attachment, .packet, 9,
    {
      let now = reading
      reading = 100
      return now
    }, { .drop })
  {
    backwards = true
  }
  checks.expect(backwards, "a meter that runs backwards is a budget violation")
  var silent = false
  if case .invalidVerdict = run(10, .none) { silent = true }
  checks.expect(silent, "a packet probe that returns no verdict is rejected")
  var stray = false
  if case .invalidVerdict = run(10, .redirect(8)) { stray = true }
  checks.expect(
    stray && same(run(10, .redirect(7)), .redirect(7)) && same(run(10, .mark(3)), .mark(3)),
    "redirect to a resolved endpoint and mark complete; redirect elsewhere is rejected")
  checks.expect(detach(&attachment, pins: &pins), "the packet probe detaches")

  // A hook point: claim, arm, hit, drain.
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: 3 &* MemoryLayout<ProbeHookPoint>.stride,
    alignment: MemoryLayout<ProbeHookPoint>.alignment)
  defer { storage.deallocate() }
  guard var directory = ProbeHookDirectory(storage: storage),
    let packetPoint = directory.register(.packet), let endpointPoint = directory.register(.endpoint),
    let tracePoint = directory.register(.tracepoint), let packet = directory.point(packetPoint),
    let endpoint = directory.point(endpointPoint), let trace = directory.point(tracePoint)
  else {
    checks.fail("three hook points are registered")
    return
  }
  checks.expect(
    directory.register(.audit) == nil && directory.point(0) == nil
      && directory.point(tracePoint &+ 1) == nil && directory.hook(endpointPoint) == .endpoint,
    "the directory names exactly the points registered at startup")
  let packetContext: () -> ProbeContext? = {
    .packet(interface: 4, direction: .ingress, byteCount: 60, transportProtocol: 6, flow: 21)
  }
  var built = 0
  let unarmed = packet.pointee.filterPacket(
    cpu: 0,
    context: {
      built &+= 1
      return packetContext()
    }, meter: { 0 }, enter: { _, _ in 2 }, redirectEndpointValid: { _ in true })
  checks.expect(
    unarmed == .pass && built == 0 && !packet.pointee.armed,
    "with no probe armed a packet passes and no context is built")
  checks.expect(
    !packet.pointee.arm(image: 77, worstCaseCost: 50), "an unclaimed point cannot be armed")
  checks.expect(
    packet.pointee.claim(image: 77) && !packet.pointee.claim(image: 78),
    "a point is claimed by one image at a time")
  checks.expect(
    !packet.pointee.arm(image: 78, worstCaseCost: 50)
      && !packet.pointee.arm(image: 77, worstCaseCost: limit &+ 1)
      && packet.pointee.arm(image: 77, worstCaseCost: 50) && packet.pointee.armed,
    "only the claiming image arms the point, and only within the instruction bound")
  var meter: UInt64 = 0
  var seenImage: UInt64 = 0
  var seenFlow: UInt64 = 0
  func filter(_ spent: UInt64, _ word: UInt64) -> ProbePacketDecision {
    meter = 0
    return packet.pointee.filterPacket(
      cpu: 3, context: packetContext, meter: { meter },
      enter: { image, context in
        seenImage = image
        seenFlow = context.lane(4) ?? 0
        meter = spent
        return word
      }, redirectEndpointValid: { $0 == 7 })
  }
  func word(_ verdict: ProbeVerdict) -> UInt64 { ProbeNativeVerdict.encode(verdict) ?? .max }
  checks.expect(
    filter(50, word(.drop)) == .drop && seenImage == 77 && seenFlow == 21,
    "an armed packet probe is entered with its image and the packet's context, and drops")
  checks.expect(
    filter(1, word(.pass)) == .pass && filter(1, word(.redirect(7))) == .redirect(7)
      && filter(1, word(.mark(5))) == .mark(5),
    "pass, redirect and mark verdicts reach the packet path")
  let failuresBefore = packet.pointee.failureCount
  checks.expect(
    filter(51, word(.pass)) == .drop && filter(1, word(.none)) == .drop
      && filter(1, word(.redirect(8))) == .drop && filter(1, 0xff) == .drop
      && filter(1, word(.pass) | 0x100) == .drop,
    "over budget, silent, misdirected or malformed, the packet is dropped")
  checks.expect(
    packet.pointee.failureCount == failuresBefore &+ 5, "every rejected hit is counted")
  // A hit still inside the probe holds off drainage.
  var drainedDuringHit = true
  _ = packet.pointee.filterPacket(
    cpu: 1, context: packetContext, meter: { 0 },
    enter: { image, _ in
      drainedDuringHit = packet.pointee.unpublishAndDrain(image: image)
      return 1
    }, redirectEndpointValid: { _ in false })
  checks.expect(
    !drainedDuringHit && packet.pointee.owned && !packet.pointee.armed,
    "unpublishing while a hit is inside stops new hits but does not release the point")
  checks.expect(
    !packet.pointee.claim(image: 78), "a draining point cannot be claimed by another image")
  checks.expect(
    !packet.pointee.unpublishAndDrain(image: 78) && packet.pointee.unpublishAndDrain(image: 77)
      && !packet.pointee.owned && !packet.pointee.unpublishAndDrain(image: 77),
    "once the hit has left, the owner drains the point exactly once")
  checks.expect(
    filter(1, word(.drop)) == .pass && packet.pointee.claim(image: 78)
      && packet.pointee.unpublishAndDrain(image: 78),
    "a drained point passes packets and can be claimed again")

  // Endpoint filter and an observing hook.
  let endpointContext: () -> ProbeContext? = {
    .endpoint(endpoint: 12, byteCount: 60, transportProtocol: 17, flow: 5)
  }
  func deliver(_ word: UInt64, context: () -> ProbeContext? = endpointContext) -> Bool {
    endpoint.pointee.filterEndpoint(
      cpu: 0, context: context, meter: { 0 }, enter: { _, _ in word })
  }
  checks.expect(deliver(word(.drop)), "with no probe armed an endpoint receives its packet")
  checks.expect(
    endpoint.pointee.claim(image: 5) && endpoint.pointee.arm(image: 5, worstCaseCost: 10),
    "an endpoint probe is armed")
  checks.expect(
    deliver(word(.pass)) && !deliver(word(.drop)) && !deliver(word(.none))
      && !deliver(word(.redirect(7))) && !deliver(word(.mark(1))),
    "an endpoint probe delivers on pass and on nothing else")
  checks.expect(
    !deliver(word(.pass), context: packetContext),
    "a context of another hook family never enters the probe as this hook's")
  checks.expect(endpoint.pointee.unpublishAndDrain(image: 5), "the endpoint probe is drained")
  checks.expect(
    ProbeContext.tracepoint(wordCount: 5, word: { $0 }) == nil,
    "a tracepoint record too long for its context is refused, not truncated")
  checks.expect(
    trace.pointee.claim(image: 6) && trace.pointee.arm(image: 6, worstCaseCost: 10),
    "a tracepoint probe is armed")
  var traced: UInt64 = 0
  let failuresBeforeTrace = trace.pointee.failureCount
  trace.pointee.observe(
    cpu: 2, context: { .tracepoint(wordCount: 2, word: { $0 &+ 40 }) }, meter: { 0 },
    enter: { _, context in
      traced = (context.lane(0) ?? 0) &* 1000 &+ (context.lane(2) ?? 0)
      return 0
    })
  checks.expect(
    traced == 2041 && trace.pointee.failureCount == failuresBeforeTrace,
    "a tracepoint probe sees the record's word count and words")
  trace.pointee.observe(
    cpu: 2, context: { .tracepoint(wordCount: 0, word: { $0 }) }, meter: { 0 },
    enter: { _, _ in 2 })
  checks.expect(
    trace.pointee.failureCount == failuresBeforeTrace &+ 1,
    "a verdict from an observing probe is rejected and counted")
  checks.expect(trace.pointee.unpublishAndDrain(image: 6), "the tracepoint probe is drained")
  checks.finish()
}

// MARK: - Hosted case wiring

/// The finite kernel-side probe behaviors hosted execution knows. The raw
/// value is the exact behavior token the acceptance health row names.
private enum HostedProbeBehavior: String, Sendable {
  case verifierPositive = "verifier-positive-cases"
  case verifierNegative = "verifier-negative-cases"
  case hookSemantics = "hook-semantics"
}

private func runHostedProbeBehavior(
  _ behavior: HostedProbeBehavior, checks: inout HostedProbeChecks
) {
  switch behavior {
  case .verifierPositive: verifierAccepts(&checks)
  case .verifierNegative: verifierRefuses(&checks)
  case .hookSemantics: hooks(&checks)
  }
}

/// Executes one finite probe behavior on hosted CPU zero and renders its
/// strict behavior row. The machine entry is deliberate: the attachment and
/// hook-point implementations use kernel locking and execution state, which
/// only behave as kernel state inside the hosted machine rather than as a
/// bare host test.
private func hostedProbeCase(
  key: String, title: String, behavior: HostedProbeBehavior, cpuCount: Int = 1
) -> HostedCase {
  HostedCase(key: key, suite: HostedSuiteName.probes, title: title, cpuCount: cpuCount) { context in
    guard let checks = context.onCPU(0, {
      var checks = HostedProbeChecks()
      runHostedProbeBehavior(behavior, checks: &checks)
      return checks
    })
    else { return .notVerified("the machine refused the cpu entry") }

    let machineClean = context.machine.frameFaultCount == 0
    let passed = checks.completed && checks.failures.isEmpty && machineClean
    let outcome: String
    if passed {
      outcome = "completed-passed"
    } else if checks.completed {
      outcome = "completed-failed"
    } else {
      outcome = "failed-incomplete"
    }
    var rows = ["probe-behavior\t\(behavior.rawValue)\t\(outcome)"]
    rows.append("probe-observations\t\(checks.rows.count)")
    rows.append("probe-failures\t\(checks.failures.count)")
    if !machineClean { rows.append("machine-frame-faults\t\(context.machine.frameFaultCount)") }
    rows.append(contentsOf: checks.rows)
    if passed {
      return .passed(
        "probe behavior \(behavior.rawValue) completed on the hosted machine", rows: rows)
    }
    let summary = checks.failures.first
      ?? (checks.completed ? "machine frame state faulted" : "the finite probe sequence did not complete")
    return .failed(summary, rows: rows)
  }
}

/// The three kernel-side finite Probes behaviors of section 34.1 whose
/// native definitions do not require a compiled signed image.
func probeConformanceCases() -> [HostedCase] {
  [
    hostedProbeCase(
      key: "probes.verifier-positive",
      title: "probe cost admission and exact attach ownership",
      behavior: .verifierPositive),
    hostedProbeCase(
      key: "probes.verifier-negative",
      title: "probe cost and manifest refusals leave nothing pinned",
      behavior: .verifierNegative),
    hostedProbeCase(
      key: "probes.hooks",
      title: "probe hook verdicts budgets and drain ownership",
      behavior: .hookSemantics, cpuCount: 4),
  ]
}
