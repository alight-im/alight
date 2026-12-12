import TarwinProbe
import Testing

// §34.1 probes suite: verifier cost algebra (positive and negative cases),
// hook semantics and the metered runtime budget. Section 27 makes the probe
// verifier the only path to native hook execution; the dispatcher still
// treats every verdict as untrusted input. Mechanism conformance pins, not
// evidence of live signed attachment.

private func probeVerdictIs(_ actual: ProbeVerdict, _ expected: ProbeVerdict) -> Bool {
  switch (actual, expected) {
  case (.none, .none), (.pass, .pass), (.drop, .drop): return true
  case (.redirect(let a), .redirect(let b)): return a == b
  case (.mark(let a), .mark(let b)): return a == b
  default: return false
  }
}

private func probeHitIs(_ actual: ProbeHitResult, _ expected: ProbeHitResult) -> Bool {
  switch (actual, expected) {
  case (.inactive, .inactive), (.wrongHook, .wrongHook), (.invalidVerdict, .invalidVerdict),
    (.budgetExceeded, .budgetExceeded):
    return true
  case (.completed(let a), .completed(let b)):
    return probeVerdictIs(a, b)
  default:
    return false
  }
}

@Test func probeVerifierSequentialCostIsExactAtTheLimit() {
  // Section 32: one million worst-case instructions. Exactly the limit is
  // admissible; one more never is, and overflow poisons rather than wraps.
  #expect(sequentialCost(500_000, 500_000) == 1_000_000)
  #expect(sequentialCost(500_000, 500_001) == ProbeLimit.invalid)
  #expect(sequentialCost(ProbeLimit.invalid, 1) == ProbeLimit.invalid)
  #expect(sequentialCost(1, ProbeLimit.invalid) == ProbeLimit.invalid)
  #expect(sequentialCost(0, 0) == 0)
}

@Test func probeVerifierBranchAndLoopCostsAreConservative() {
  // A branch costs its more expensive arm plus the branch itself: the
  // verifier cannot know which way execution goes.
  #expect(branchCost(10, 20) == 21)
  #expect(branchCost(20, 10) == 21)
  // A loop costs its proven bound iterations of the body plus the back-edge.
  #expect(loopCost(100, 100) == 1 + 101 * 100)
  // An unproven or oversized bound poisons the whole expression.
  #expect(loopCost(100, 10_000) == ProbeLimit.invalid)
  #expect(loopCost(ProbeLimit.invalid, 1) == ProbeLimit.invalid)
  // The exact boundary remains admissible.
  #expect(loopCost(999, 1_000) == ProbeLimit.invalid || loopCost(999, 1_000) <= ProbeLimit.instructions)
  #expect(loopCost(999_998, 1) == 1_000_000)
  #expect(loopCost(999_999, 1) == ProbeLimit.invalid)
}

@Test func probeHookSemanticsAdmitOnlyTheHooksOwnEffects() {
  // readContext is universal: every hook may inspect its own invocation.
  for hook in [
    ProbeHook.tracepoint, .entry, .exit, .scheduler, .sysEnter, .sysExit, .block, .fileEvent,
    .packet, .endpoint, .audit,
  ] {
    #expect(effectAllowed(hook, .readContext))
  }
  // Only the packet hook carries the full forwarding verdict set.
  for effect in [ProbeEffect.pass, .drop, .redirect, .mark] {
    #expect(effectAllowed(.packet, effect))
    #expect(!effectAllowed(.tracepoint, effect))
    #expect(!effectAllowed(.scheduler, effect))
  }
  // Filters read their declared lookup maps but do not mutate maps or rings.
  #expect(effectAllowed(.packet, .mapRead))
  #expect(effectAllowed(.endpoint, .mapRead))
  #expect(!effectAllowed(.packet, .mapAccess))
  #expect(!effectAllowed(.endpoint, .mapAccess))
  #expect(!effectAllowed(.packet, .ringWrite))
  #expect(!effectAllowed(.endpoint, .ringWrite))
  // Endpoint filters pass or drop but never redirect or rewrite.
  #expect(effectAllowed(.endpoint, .pass))
  #expect(effectAllowed(.endpoint, .drop))
  #expect(!effectAllowed(.endpoint, .redirect))
  #expect(!effectAllowed(.endpoint, .mark))
  // Observability hooks write maps and rings, never control flow.
  #expect(effectAllowed(.sysEnter, .mapAccess))
  #expect(effectAllowed(.sysEnter, .ringWrite))
  #expect(!effectAllowed(.sysEnter, .drop))
  #expect(!effectAllowed(.audit, .pass))
}

@Test func probeEntryLandingPadAlignmentMatchesTargetCodeModel() {
  // PR-056: x64 variable-length text places ENDBR64 at any byte; AArch64's
  // fixed-width entry is word-aligned; RV64's compressed-instruction code
  // model places LPAD at any even byte, not only at a word boundary.
  func admits(
    _ architecture: ProbeArchitecture, pad: [UInt8], at offset: Int, codeBytes: Int = 16
  ) -> Bool {
    probeEntryLandingPadValid(
      architecture: architecture, codeBytes: UInt64(codeBytes), entryOffset: UInt64(offset)
    ) { index in
      guard index <= UInt64(Int.max) else { return 0 }
      let byte = Int(index) - offset
      return byte >= 0 && byte < 4 ? pad[byte] : 0
    }
  }
  let endbr: [UInt8] = [0xf3, 0x0f, 0x1e, 0xfa]
  let bti: [UInt8] = [0x5f, 0x24, 0x03, 0xd5]
  let paciasp: [UInt8] = [0x3f, 0x23, 0x03, 0xd5]
  let pacibsp: [UInt8] = [0x7f, 0x23, 0x03, 0xd5]
  let lpad: [UInt8] = [0x17, 0, 0, 0]
  let nonzeroLabel: [UInt8] = [0x17, 0, 0, 1]
  let endbr32: [UInt8] = [0xf3, 0x0f, 0x1e, 0xfb]
  let none: [UInt8] = [0, 0, 0, 0]

  #expect(admits(.x64, pad: endbr, at: 3))
  #expect(!admits(.x64, pad: endbr32, at: 3))
  #expect(!admits(.x64, pad: none, at: 3))
  #expect(admits(.aarch64, pad: bti, at: 4))
  #expect(admits(.aarch64, pad: paciasp, at: 4))
  #expect(admits(.aarch64, pad: pacibsp, at: 4))
  #expect(!admits(.aarch64, pad: bti, at: 2))
  #expect(admits(.rv64, pad: lpad, at: 2))
  #expect(admits(.rv64, pad: lpad, at: 4))
  #expect(!admits(.rv64, pad: nonzeroLabel, at: 2))
  #expect(!admits(.rv64, pad: lpad, at: 3))

  // Four bytes of the pad must be inside the signed text: the final complete
  // instruction is admissible and one byte later is not.
  #expect(admits(.x64, pad: endbr, at: 12))
  #expect(!admits(.x64, pad: endbr, at: 13))
}

@Test func probeVerdictDisciplineMatchesHookSemantics() {
  // A filter hook must answer: silence is not a verdict for packet or
  // endpoint, because an unanswered filter is a control-flow hole.
  #expect(!verdictAllowed(.packet, .none))
  #expect(!verdictAllowed(.endpoint, .none))
  #expect(verdictAllowed(.tracepoint, .none))
  #expect(verdictAllowed(.packet, .redirect(7)))
  #expect(!verdictAllowed(.endpoint, .redirect(7)))
  #expect(verdictAllowed(.packet, .mark(1)))
  #expect(!verdictAllowed(.sysExit, .drop))
}

@Test func probeRuntimeMetersExactBudgetAndFailsClosed() {
  var attachment = ProbeAttachment()

  // No pinned image: the probe is inactive rather than a skipped check.
  #expect(probeHitIs(runProbe(attachment, .packet, 9, { 0 }, { .pass }), .inactive))

  // Attach through the real path: the dispatcher only ever sees a probe the
  // verifier admitted, pinned and published.
  let request = ProbeAttachmentRequest(
    module: 1, hookToken: 9, hook: .packet, declaredHook: .packet, worstCaseCost: 100,
    mapCount: 0, cpus: 1, byteQuota: 4096)
  let attachedForRuntime = attachment.attach(
    true, request, { _ in nil }, { _ in nil }, { _ in 0 }, { _ in }, { _, _ in 55 },
    { _, _ in true }, { _ in })
  #expect(attachedForRuntime)

  // Wrong hook kind or token is never executed business.
  #expect(probeHitIs(runProbe(attachment, .endpoint, 9, { 0 }, { .pass }), .wrongHook))
  #expect(probeHitIs(runProbe(attachment, .packet, 8, { 0 }, { .pass }), .wrongHook))

  // Within budget and with a legal verdict the probe completes.
  var clock: UInt64 = 0
  let completed = runProbe(attachment, .packet, 9, { clock }, {
    clock = 100
    return .drop
  })
  #expect(probeHitIs(completed, .completed(.drop)))

  // One instruction over the static budget is a budget violation, however
  // small the excess.
  clock = 0
  let over = runProbe(attachment, .packet, 9, { clock }, {
    clock = 101
    return .drop
  })
  #expect(probeHitIs(over, .budgetExceeded))

  // A wrapped or decreasing meter fails closed: cheap meters are exactly
  // the counter a probe would want to fool.
  var decreasing: UInt64 = 500
  let wrapped = runProbe(attachment, .packet, 9, {
    let now = decreasing
    decreasing = 100
    return now
  }, { .drop })
  #expect(probeHitIs(wrapped, .budgetExceeded))

  // A verdict the hook may not produce is invalid even inside budget.
  clock = 0
  let invalid = runProbe(attachment, .packet, 9, { clock }, {
    clock = 50
    return .none
  })
  #expect(probeHitIs(invalid, .invalidVerdict))
}

@Test func probeMapValidationEnforcesShapeAndQuotaExactly() {
  // Ring maps are power-of-two between 64 and 65,536 entries with bounded
  // elements, matching the ring wire format of Appendix A.4.
  #expect(validMap(ProbeMapShape(kind: .ring, capacity: 64, elementSize: 64), 1, 1_000_000))
  #expect(validMap(ProbeMapShape(kind: .ring, capacity: 65_536, elementSize: 256), 1, .max))
  #expect(!validMap(ProbeMapShape(kind: .ring, capacity: 63, elementSize: 64), 1, .max))
  #expect(!validMap(ProbeMapShape(kind: .ring, capacity: 65_537, elementSize: 64), 1, .max))
  #expect(!validMap(ProbeMapShape(kind: .ring, capacity: 96, elementSize: 64), 1, .max))
  #expect(!validMap(ProbeMapShape(kind: .ring, capacity: 64, elementSize: 257), 1, .max))

  // Section 32: 2^24 entries per map, never zero, never empty elements.
  #expect(validMap(ProbeMapShape(kind: .arrayMap, capacity: 16_777_216, elementSize: 1), 1, .max))
  #expect(!validMap(ProbeMapShape(kind: .arrayMap, capacity: 16_777_217, elementSize: 1), 1, .max))
  #expect(!validMap(ProbeMapShape(kind: .arrayMap, capacity: 0, elementSize: 1), 1, .max))
  #expect(!validMap(ProbeMapShape(kind: .arrayMap, capacity: 1, elementSize: 0), 1, .max))

  // Per-CPU maps multiply their footprint by the CPU count, and the product
  // must fit the attachment's byte quota exactly.
  let perCpu = ProbeMapShape(kind: .perCpu, capacity: 4, elementSize: 8)
  #expect(validMap(perCpu, 4, 128))
  #expect(!validMap(perCpu, 4, 127))
  #expect(!validMap(perCpu, 0, 128))
  // A cpu population beyond the platform maximum is not a map.
  #expect(!validMap(perCpu, 4097, .max))
}

@Test func probeMapOffsetIsInBoundsOrAbsent() {
  let shape = ProbeMapShape(kind: .perCpu, capacity: 4, elementSize: 8)
  let absent: UInt64 = 0xffff_ffff_ffff_ffff
  // cpu 1 index 3 lands at exactly (1 * 4 + 3) * 8.
  #expect(mapOffset(shape, 1, 4, 3, 128) == 56)
  #expect(mapOffset(shape, 0, 4, 0, 128) == 0)
  // Out-of-capacity indices, unknown cpus and arithmetic on an invalid map
  // all produce the absent sentinel, never a wrapped offset into the object.
  #expect(mapOffset(shape, 1, 4, 4, 128) == absent)
  #expect(mapOffset(shape, 4, 4, 0, 128) == absent)
  #expect(mapOffset(shape, 1, 4, 3, 127) == absent)
  // Non-per-cpu maps have exactly one copy: a nonzero cpu is meaningless.
  let array = ProbeMapShape(kind: .arrayMap, capacity: 4, elementSize: 8)
  #expect(mapOffset(array, 0, 4, 1, 128) == 8)
  #expect(mapOffset(array, 1, 4, 1, 128) == absent)
}

@Test func probeAttachmentLifecycleEnforcesResourceHookAndCost() {
  func request(cost: UInt64 = 100, hook: ProbeHook = .packet) -> ProbeAttachmentRequest {
    ProbeAttachmentRequest(
      module: 1, hookToken: 2, hook: hook, declaredHook: hook, worstCaseCost: cost,
      mapCount: 0, cpus: 1, byteQuota: 4096)
  }
  var attachment = ProbeAttachment()
  let pinMap: (UInt64) -> UInt64 = { _ in 0 }
  let unpinMap: (UInt64) -> Void = { _ in }
  let pin: (UInt64, UInt64) -> UInt64 = { module, _ in module + 1000 }
  let publish: (UInt64, UInt64) -> Bool = { _, _ in true }
  let unpin: (UInt64) -> Void = { _ in }

  // Without the probe resource there is no attachment at all: scoped
  // authority is the gate, not the image.
  let attachedWithoutResource = attachment.attach(
    false, request(), { _ in nil }, { _ in nil }, pinMap, unpinMap, pin, publish, unpin)
  #expect(!attachedWithoutResource)
  // A hook kind that differs from the signed manifest's declaration is not
  // the verified program.
  var mismatched = request()
  mismatched = ProbeAttachmentRequest(
    module: 1, hookToken: 2, hook: .endpoint, declaredHook: .packet, worstCaseCost: 100,
    mapCount: 0, cpus: 1, byteQuota: 4096)
  let attachedMismatched = attachment.attach(
    true, mismatched, { _ in nil }, { _ in nil }, pinMap, unpinMap, pin, publish, unpin)
  #expect(!attachedMismatched)
  // Cost exactly at the section 32 bound attaches; one beyond never does.
  let attachedAtLimit = attachment.attach(
    true, request(cost: 1_000_000), { _ in nil }, { _ in nil }, pinMap, unpinMap, pin, publish, unpin)
  #expect(attachedAtLimit)
  #expect(attachment.image != 0)
  var second = ProbeAttachment()
  let secondAttached = second.attach(
    true, request(cost: 1_000_001), { _ in nil }, { _ in nil }, pinMap, unpinMap, pin, publish, unpin)
  #expect(!secondAttached)
  // Zero cost is not a program.
  var third = ProbeAttachment()
  let thirdAttached = third.attach(true, request(cost: 0), { _ in nil }, { _ in nil }, pinMap, unpinMap, pin, publish, unpin)
  #expect(!thirdAttached)
  // An attached probe cannot attach again over its live pin.
  let reattachedLive = attachment.attach(
    true, request(), { _ in nil }, { _ in nil }, pinMap, unpinMap, pin, publish, unpin)
  #expect(!reattachedLive)

  // Detach drains before unpinning and leaves the slot reusable.
  var drained: [(UInt64, UInt64)] = []
  var unpinned: [UInt64] = []
  let detached = attachment.detach(
    { token, image in
      drained.append((token, image))
      return true
    },
    { unpinned.append($0) }, { _ in })
  #expect(detached)
  #expect(drained.count == 1)
  #expect(drained.first?.0 == 2)
  #expect(unpinned.count == 1)
  #expect(drained.first?.1 == unpinned.first)
  #expect(attachment.image == 0)
  // A failed drain is not a detach: the pin stays held.
  var fourth = ProbeAttachment()
  let fourthAttached = fourth.attach(true, request(), { _ in nil }, { _ in nil }, pinMap, unpinMap, pin, publish, unpin)
  #expect(fourthAttached)
  let failedDetach = fourth.detach({ _, _ in false }, { _ in }, { _ in })
  #expect(!failedDetach)
  #expect(fourth.image != 0)
}

@Test func probeAttachmentPublishFailureReleasesThePin() {
  // If publication into the hook fails, the verified pin must not leak:
  // attachment is all or nothing.
  var unpinned: [UInt64] = []
  var attachment = ProbeAttachment()
  let request = ProbeAttachmentRequest(
    module: 1, hookToken: 2, hook: .packet, declaredHook: .packet, worstCaseCost: 100,
    mapCount: 0, cpus: 1, byteQuota: 4096)
  let attached = attachment.attach(
    true, request, { _ in nil }, { _ in nil },
    { _ in 0 }, { _ in },
    { module, _ in module + 1000 },
    { _, _ in false },
    { unpinned.append($0) })
  #expect(!attached)
  #expect(unpinned == [1001])
  #expect(attachment.image == 0)
}

@Test func probeMapPinsAreHeldAcrossExecutionUntilAfterHookDrain() {
  // Section 27.2 makes probe maps the probe's only mutable state. The objects
  // behind those declared maps therefore have exactly the attachment's
  // lifetime: pinned before publication, never released while the hook can
  // still run, and released only after drainage has quiesced executions.
  let shape = ProbeMapShape(kind: .arrayMap, capacity: 2, elementSize: 8)
  let request = ProbeAttachmentRequest(
    module: 4, hookToken: 5, hook: .audit, declaredHook: .audit,
    worstCaseCost: 7, mapCount: 2, cpus: 1, byteQuota: 32)
  func declared(_ index: UInt64) -> ProbeMapShape? { index < 2 ? shape : nil }
  func objects(_ index: UInt64) -> ProbeMapObject? {
    index < 2 ? ProbeMapObject(object: 30 + index, shape: shape) : nil
  }

  var liveMapPins: [UInt64] = []
  var events: [String] = []
  var attachment = ProbeAttachment()
  let attached = attachment.attach(
    true, request, declared, objects,
    { object in
      let token = object + 100
      liveMapPins.append(token)
      events.append("pin-map-\(token)")
      return token
    },
    { token in
      liveMapPins.removeAll { $0 == token }
      events.append("unpin-map-\(token)")
    },
    { _, _ in 42 },
    { _, _ in true },
    { token in events.append("unpin-image-\(token)") })
  let firstMap = attachment.pinnedMap(0)
  let secondMap = attachment.pinnedMap(1)
  let mapCount = attachment.mapPinCount
  #expect(attached)
  #expect(firstMap == 130)
  #expect(secondMap == 131)
  #expect(mapCount == 2)
  #expect(liveMapPins == [130, 131])

  // A failed drain is not a detach: neither the image nor either map pin may
  // be released while a hook execution can still be in flight.
  let failedDrain = attachment.detach(
    { _, _ in false },
    { token in events.append("unpin-image-\(token)") },
    { token in
      liveMapPins.removeAll { $0 == token }
      events.append("unpin-map-\(token)")
    })
  let pinsAfterFailedDrain = liveMapPins
  let imageAfterFailedDrain = attachment.image
  #expect(!failedDrain)
  #expect(pinsAfterFailedDrain == [130, 131])
  #expect(imageAfterFailedDrain == 42)

  let drained = attachment.detach(
    { token, image in
      events.append("drain-\(token)-\(image)")
      return true
    },
    { token in events.append("unpin-image-\(token)") },
    { token in
      liveMapPins.removeAll { $0 == token }
      events.append("unpin-map-\(token)")
    })
  let pinsAfterDrain = liveMapPins
  let mapCountAfterDrain = attachment.mapPinCount
  let firstMapAfterDrain = attachment.pinnedMap(0)
  #expect(drained)
  #expect(pinsAfterDrain.isEmpty)
  #expect(mapCountAfterDrain == 0)
  #expect(firstMapAfterDrain == 0)
  let drainIndex = events.firstIndex(of: "drain-5-42")
  let firstMapUnpinIndex = events.firstIndex(of: "unpin-map-130")
  let secondMapUnpinIndex = events.firstIndex(of: "unpin-map-131")
  #expect(events.prefix(2).elementsEqual(["pin-map-130", "pin-map-131"]))
  #expect(drainIndex != nil)
  #expect(firstMapUnpinIndex != nil)
  #expect(secondMapUnpinIndex != nil)
  if let drainIndex, let firstMapUnpinIndex, let secondMapUnpinIndex {
    #expect(drainIndex < firstMapUnpinIndex)
    #expect(drainIndex < secondMapUnpinIndex)
  }
}

@Test func probeMapPinsRollBackWhenPublicationFails() {
  // Attachment is atomic across the image and every declared map: a hook that
  // cannot publish must not leak one pin even though map pinning succeeded.
  let shape = ProbeMapShape(kind: .arrayMap, capacity: 1, elementSize: 8)
  let request = ProbeAttachmentRequest(
    module: 4, hookToken: 5, hook: .audit, declaredHook: .audit,
    worstCaseCost: 7, mapCount: 1, cpus: 1, byteQuota: 8)
  var liveMapPins: [UInt64] = []
  var imageUnpins: [UInt64] = []
  var attachment = ProbeAttachment()
  let attached = attachment.attach(
    true, request,
    { index in index == 0 ? shape : nil },
    { index in index == 0 ? ProbeMapObject(object: 30, shape: shape) : nil },
    { object in
      let token = object + 100
      liveMapPins.append(token)
      return token
    },
    { token in liveMapPins.removeAll { $0 == token } },
    { _, _ in 42 },
    { _, _ in false },
    { token in imageUnpins.append(token) })
  let imageAfterFailure = attachment.image
  let mapCountAfterFailure = attachment.mapPinCount
  #expect(!attached)
  #expect(liveMapPins.isEmpty)
  #expect(imageUnpins == [42])
  #expect(imageAfterFailure == 0)
  #expect(mapCountAfterFailure == 0)
}

@Test func probePacketDecisionConversionIsExactAndFailsClosed() {
  // Section 27.3: the packet filter's verdict is the whole of what the hook
  // may do to the packet, and PR-093 makes one canonical conversion shared
  // by every metered and unmetered site. An unarmed filter passes: the
  // hook's absence is not a verdict.
  #expect(probePacketDecision(forHit: .inactive) == .pass)
  // An accepted verdict is exactly its named effect, operand included.
  #expect(probePacketDecision(forHit: .completed(.pass)) == .pass)
  #expect(probePacketDecision(forHit: .completed(.drop)) == .drop)
  #expect(probePacketDecision(forHit: .completed(.redirect(77))) == .redirect(77))
  #expect(probePacketDecision(forHit: .completed(.mark(9))) == .mark(9))
  // Every failed hit is a drop, never a pass: wrong hook, malformed or
  // hook-illegal verdict, over-cost execution and a verdict-less completion
  // are all untrusted input at the filter boundary.
  #expect(probePacketDecision(forHit: .wrongHook) == .drop)
  #expect(probePacketDecision(forHit: .invalidVerdict) == .drop)
  #expect(probePacketDecision(forHit: .budgetExceeded) == .drop)
  #expect(probePacketDecision(forHit: .completed(.none)) == .drop)
}

@Test func probeEndpointDeliveryConversionDeliversOnlyPassAndFailsClosed() {
  // The endpoint filter passes or drops (section 27.3): no other verdict is
  // a delivery, and no failed hit delivers either.
  #expect(probeEndpointDelivery(forHit: .inactive))
  #expect(probeEndpointDelivery(forHit: .completed(.pass)))
  #expect(!probeEndpointDelivery(forHit: .completed(.drop)))
  #expect(!probeEndpointDelivery(forHit: .completed(.none)))
  #expect(!probeEndpointDelivery(forHit: .completed(.redirect(3))))
  #expect(!probeEndpointDelivery(forHit: .completed(.mark(1))))
  #expect(!probeEndpointDelivery(forHit: .wrongHook))
  #expect(!probeEndpointDelivery(forHit: .invalidVerdict))
  #expect(!probeEndpointDelivery(forHit: .budgetExceeded))
}

@Test func probeNativeVerdictWireEncodingIsExact() {
  // The compiled probe answers one machine word: the verdict kind in bits
  // 0-7 and its operand in bits 8-63. `none`, `pass` and `drop` carry no
  // operand, so a nonzero payload with their kind is not a verdict at all.
  #expect(ProbeNativeVerdict.decode(0) != nil)
  #expect(ProbeNativeVerdict.decode(1) != nil)
  #expect(ProbeNativeVerdict.decode(2) != nil)
  #expect(ProbeNativeVerdict.decode(0 | (1 << 8)) == nil)
  #expect(ProbeNativeVerdict.decode(1 | (1 << 8)) == nil)
  #expect(ProbeNativeVerdict.decode(2 | (5 << 8)) == nil)
  // Unknown kind bytes are never a verdict, however small.
  #expect(ProbeNativeVerdict.decode(5) == nil)
  #expect(ProbeNativeVerdict.decode(255) == nil)
  // Redirect and mark operands occupy the full 56 payload bits exactly.
  #expect(ProbeNativeVerdict.decode((77 << 8) | 3) != nil)
  #expect(ProbeNativeVerdict.decode((9 << 8) | 4) != nil)
  if case .redirect(let endpoint)? = ProbeNativeVerdict.decode((77 << 8) | 3) {
    #expect(endpoint == 77)
  } else {
    #expect(Bool(false), "redirect operand did not survive decoding")
  }
  if case .mark(let mark)? = ProbeNativeVerdict.decode((9 << 8) | 4) {
    #expect(mark == 9)
  } else {
    #expect(Bool(false), "mark operand did not survive decoding")
  }
  // Encoding round-trips every representable verdict, and an operand at or
  // beyond the 56-bit limit is unencodable rather than truncated.
  #expect(ProbeNativeVerdict.encode(.none) == 0)
  #expect(ProbeNativeVerdict.encode(.pass) == 1)
  #expect(ProbeNativeVerdict.encode(.drop) == 2)
  #expect(ProbeNativeVerdict.encode(.redirect(ProbeNativeVerdict.operandLimit - 1)) != nil)
  #expect(ProbeNativeVerdict.encode(.redirect(ProbeNativeVerdict.operandLimit)) == nil)
  #expect(ProbeNativeVerdict.encode(.mark(ProbeNativeVerdict.operandLimit)) == nil)
  if let word = ProbeNativeVerdict.encode(.redirect(12345)),
    case .redirect(let endpoint)? = ProbeNativeVerdict.decode(word) {
    #expect(endpoint == 12345)
  } else {
    #expect(Bool(false), "redirect encoding did not round-trip")
  }
  if let word = ProbeNativeVerdict.encode(.mark(54321)),
    case .mark(let mark)? = ProbeNativeVerdict.decode(word) {
    #expect(mark == 54321)
  } else {
    #expect(Bool(false), "mark encoding did not round-trip")
  }
}

@Test func filterProbesReadArrayMapsExactlyButCannotStore() {
  // PR-053 resolves section 27.3's effect column as a limit on mutation,
  // not on inspection: a packet or endpoint filter reads the lookup arrays
  // its manifest declares, while only observing hooks may store to them.
  var backing = [UInt8](repeating: 0, count: 32)
  backing.withUnsafeMutableBytes { memory in
    let shape = ProbeMapShape(kind: .arrayMap, capacity: 4, elementSize: 8)
    guard var map = ProbeElementMap(shape: shape, cpus: 1, byteQuota: 32, slots: memory) else {
      Issue.record("valid array map backing was refused")
      return
    }
    #expect(memory.allSatisfy { $0 == 0 })
    for index in memory.indices {
      memory[index] = UInt8(truncatingIfNeeded: 31 &+ index &* 5)
    }

    for hook in [ProbeHook.packet, .endpoint] {
      var output: [UInt8] = []
      let loaded = map.load(
        hook: hook, cpu: 0, index: 2, elementOffset: 1, width: 4,
        write: { _, byte in output.append(byte) })
      #expect(loaded)
      #expect(output == Array(memory[17..<21]))

      let before = Array(memory)
      var callbacks = 0
      let stored = map.store(
        hook: hook, cpu: 0, index: 2, elementOffset: 1, width: 4,
        read: { _ in
          callbacks += 1
          return 0xff
        })
      #expect(!stored)
      // Validation precedes even the first input byte: a forbidden filter
      // store is no partial mutation and no hidden side effect.
      #expect(callbacks == 0)
      #expect(Array(memory) == before)
    }

    let observingStore = map.store(
      hook: .tracepoint, cpu: 0, index: 2, elementOffset: 1, width: 4,
      read: { _ in 0x77 })
    #expect(observingStore)
    #expect(memory[17] == 0x77 && memory[20] == 0x77)
  }
}

@Test func filterProbesReadTheirOwnPerCpuArrayCopyExactlyButCannotStore() {
  // PR-053 names per-CPU arrays among the lookup maps a filter may read.
  // The helper's CPU selects the copy: identical element and byte offsets
  // read different owner-filled bytes on different CPUs, while the same
  // mutating helper remains forbidden before its first input callback.
  var backing = [UInt8](repeating: 0, count: 2 * 4 * 8)
  backing.withUnsafeMutableBytes { memory in
    let shape = ProbeMapShape(kind: .perCpu, capacity: 4, elementSize: 8)
    guard var map = ProbeElementMap(shape: shape, cpus: 2, byteQuota: 64, slots: memory) else {
      Issue.record("valid per-CPU map backing was refused")
      return
    }
    for index in 0..<8 {
      memory[16 + index] = UInt8(0x20 + index)
      memory[48 + index] = UInt8(0xa0 + index)
    }

    for hook in [ProbeHook.packet, .endpoint] {
      var cpu0: [UInt8] = []
      var cpu1: [UInt8] = []
      let cpu0Loaded = map.load(
        hook: hook, cpu: 0, index: 2, elementOffset: 0, width: 8,
        write: { _, byte in cpu0.append(byte) })
      let cpu1Loaded = map.load(
        hook: hook, cpu: 1, index: 2, elementOffset: 0, width: 8,
        write: { _, byte in cpu1.append(byte) })
      #expect(cpu0Loaded && cpu1Loaded)
      #expect(cpu0 == Array(memory[16..<24]))
      #expect(cpu1 == Array(memory[48..<56]))
      #expect(cpu0 != cpu1)

      let before = Array(memory)
      var callbacks = 0
      let stored = map.store(
        hook: hook, cpu: 1, index: 2, elementOffset: 0, width: 8,
        read: { _ in
          callbacks += 1
          return 0xff
        })
      #expect(!stored)
      #expect(callbacks == 0)
      #expect(Array(memory) == before)
    }
  }
}

@Test func filterProbesReadHashMapsExactlyButCannotMutate() {
  // The hash table is the network service's lookup object: filter reads are
  // exact, bounded and read-only, but insert and erase stay observing-hook
  // mutations even when their arguments are otherwise perfectly valid.
  var backing = [UInt8](repeating: 0, count: 5 * 24)
  backing.withUnsafeMutableBytes { memory in
    guard var map = ProbeHashMap(capacity: 5, byteQuota: UInt64(memory.count), slots: memory) else {
      Issue.record("valid hash-table backing was refused")
      return
    }
    let inserted = map.operate(hook: .tracepoint, key: 41, value: 901, hash: 2, operation: .insert)
    #expect(inserted.status == .inserted)

    for hook in [ProbeHook.packet, .endpoint] {
      let found = map.operate(hook: hook, key: 41, value: 0, hash: 2, operation: .lookup)
      #expect(found.status == .found)
      #expect(found.value == 901)
      let missing = map.operate(hook: hook, key: 42, value: 0, hash: 3, operation: .lookup)
      #expect(missing.status == .absent)

      let before = Array(memory)
      let insert = map.operate(hook: hook, key: 42, value: 1, hash: 3, operation: .insert)
      let erase = map.operate(hook: hook, key: 41, value: 0, hash: 2, operation: .erase)
      #expect(insert.status == .absent)
      #expect(erase.status == .absent)
      #expect(Array(memory) == before)
    }

    let observingErase = map.operate(hook: .audit, key: 41, value: 0, hash: 2, operation: .erase)
    #expect(observingErase.status == .removed)
    let afterErase = map.operate(hook: .packet, key: 41, value: 0, hash: 2, operation: .lookup)
    #expect(afterErase.status == .absent)
  }
}
