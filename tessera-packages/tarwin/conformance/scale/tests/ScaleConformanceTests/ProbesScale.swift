import TarwinProbe
import Testing

// Tarwin §34 massive-scale conformance over §27/§32 probes: thousands of
// attachments at the exact worst-case instruction budget, refusal just beyond
// it, and the maximum 2^24-entry probe hash map sustained full at once. Host
// component evidence; the on-target acceptance keys still require execution
// on Tarwin.

private func attachProbe(
  cost: UInt64, module: UInt64, token: UInt64, attachment: inout ProbeAttachment
) -> Bool {
  let request = ProbeAttachmentRequest(
    module: module, hookToken: token, hook: .tracepoint, declaredHook: .tracepoint,
    worstCaseCost: cost, mapCount: 0, cpus: 1, byteQuota: 0)
  return attachment.attach(
    true, request,
    { _ in nil },
    { _ in nil },
    { _ in 0 },
    { _ in },
    { image, hook in image ^ hook },
    { _, _ in true },
    { _ in })
}

@Test func thousandsOfProbeAttachmentsAdmitExactlyTheInstructionBudget() {
  // The §32 instruction ceiling is an admission boundary, not a tunable test
  // constant: exactly 1,000,000 is admitted over thousands of independent
  // attachments, while the first cost beyond it never publishes a hook.
  let count = 4_096
  var attachFailures = 0
  var detachFailures = 0
  for index in 0..<count {
    var attachment = ProbeAttachment()
    let module = UInt64(0x1000 + index)
    let token = UInt64(0x20_000 + index)
    if !attachProbe(
      cost: ProbeLimit.instructions, module: module, token: token,
      attachment: &attachment)
    {
      attachFailures += 1
      continue
    }
    if attachment.verifiedCost != ProbeLimit.instructions || attachment.image == 0 {
      attachFailures += 1
    }
    if !attachment.detach({ _, _ in true }, { _ in }, { _ in }) {
      detachFailures += 1
    }
    if attachment.image != 0 || attachment.verifiedCost != 0 { detachFailures += 1 }
  }
  #expect(attachFailures == 0)
  #expect(detachFailures == 0)

  var refusalFailures = 0
  for index in 0..<count {
    var attachment = ProbeAttachment()
    if attachProbe(
      cost: ProbeLimit.instructions + 1, module: UInt64(0x30_000 + index),
      token: UInt64(0x40_000 + index), attachment: &attachment)
    {
      refusalFailures += 1
    }
    if attachment.image != 0 || attachment.verifiedCost != 0 { refusalFailures += 1 }
  }
  #expect(refusalFailures == 0)
}

@Test func probeCostAlgebraAtScaleNeverOverflowsTheInstructionBudget() {
  // Compose costs across thousands of independent program shapes. At the
  // boundary the composed worst case remains admissible; one instruction over
  // it is poisoned and therefore refused by attachment.
  var algebraFailures = 0
  for index in 0..<8_192 {
    let first = UInt64(100 + index % 1_000)
    let remaining = ProbeLimit.instructions - first
    if sequentialCost(first, remaining) != ProbeLimit.instructions { algebraFailures += 1 }
    if sequentialCost(first, remaining + 1) != ProbeLimit.invalid { algebraFailures += 1 }

    let body = UInt64(7 + index % 13)
    let iterations = (ProbeLimit.instructions - 1) / (body + 1)
    let exactLoop = loopCost(body, iterations)
    if exactLoop > ProbeLimit.instructions { algebraFailures += 1 }
    if loopCost(body, iterations + 1) != ProbeLimit.invalid { algebraFailures += 1 }
  }
  #expect(algebraFailures == 0)
}

@Test func maximumProbeHashMapSustainsItsFullEntryPopulation() {
  // §32's maximum probe-map capacity: 2^24 entries live in one hash map at
  // once. Keys are assigned hash values equal to their intended slots, so the
  // fill exercises the production helper without artificially turning the
  // full-population proof into a worst-case collision-chain benchmark.
  let capacity = ProbeLimit.entries
  let entryBytes = Int(ProbeHashMap.entryBytes)
  let byteCount = Int(capacity) * entryBytes
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: byteCount, alignment: 8)
  defer { backing.deallocate() }
  guard var map = ProbeHashMap(capacity: capacity, byteQuota: UInt64(byteCount), slots: backing)
  else {
    Issue.record("maximum-capacity probe hash map was refused")
    return
  }

  var insertFailures = 0
  var key: UInt64 = 0
  while key < capacity {
    // Key zero is not special to the helper, but using key+1 keeps every key
    // nonzero while the externally keyed hash remains the unique slot index.
    let reply = map.operate(
      hook: .tracepoint, key: key + 1, value: key * 2, hash: key, operation: .insert)
    if reply.status != .inserted { insertFailures += 1 }
    key += 1
  }
  #expect(insertFailures == 0)

  // Every strided member of the full population resolves to exactly the value
  // inserted with it. No entry may be lost because millions of unrelated
  // entries surround it.
  var lookupFailures = 0
  var sample: UInt64 = 0
  while sample < capacity {
    let reply = map.operate(
      hook: .tracepoint, key: sample + 1, value: 0, hash: sample, operation: .lookup)
    if reply.status != .found || reply.value != sample * 2 { lookupFailures += 1 }
    sample += 32_767
  }
  #expect(lookupFailures == 0)

  // At exactly full population another distinct key is a bounded .full
  // refusal, never an overwrite of a live entry.
  let refused = map.operate(
    hook: .tracepoint, key: capacity + 1, value: 99, hash: capacity, operation: .insert)
  #expect(refused.status == .full)
  let stillPresent = map.operate(
    hook: .tracepoint, key: 1, value: 0, hash: 0, operation: .lookup)
  #expect(stillPresent.status == .found)
  #expect(stillPresent.value == 0)

  // Erase and reinsert a strided population while the map otherwise remains
  // full. Removed slots must accept exactly their replacement keys and lookup
  // must remain exact for both replacements and untouched neighbors.
  var mutationFailures = 0
  var cursor: UInt64 = 0
  while cursor < capacity {
    let erased = map.operate(
      hook: .tracepoint, key: cursor + 1, value: 0, hash: cursor, operation: .erase)
    if erased.status != .removed || erased.value != cursor * 2 { mutationFailures += 1 }
    let replacement = map.operate(
      hook: .tracepoint, key: cursor + capacity + 1, value: cursor * 4, hash: cursor,
      operation: .insert)
    if replacement.status != .inserted { mutationFailures += 1 }
    let reread = map.operate(
      hook: .tracepoint, key: cursor + capacity + 1, value: 0, hash: cursor,
      operation: .lookup)
    if reread.status != .found || reread.value != cursor * 4 { mutationFailures += 1 }
    cursor += 131_071
  }
  #expect(mutationFailures == 0)
  let canonical = map.canonicallyEncoded()
  #expect(canonical)
}

@Test func probeMapCapacityBoundaryIsEnforcedBeforeBackingAdmission() {
  // One entry beyond 2^24 is not a valid probe-map shape even with unlimited
  // quota; the exact boundary remains valid with exact byte quota.
  let boundary = ProbeMapShape(kind: .arrayMap, capacity: ProbeLimit.entries, elementSize: 1)
  #expect(validMap(boundary, 1, ProbeLimit.entries))
  let beyond = ProbeMapShape(kind: .arrayMap, capacity: ProbeLimit.entries + 1, elementSize: 1)
  #expect(!validMap(beyond, 1, UInt64.max))

  // Per-CPU copies multiply the exact same entry population across the CPU
  // ceiling without admitting one extra copy.
  let perCpu = ProbeMapShape(kind: .perCpu, capacity: 64, elementSize: 8)
  #expect(validMap(perCpu, 4_096, 64 * 8 * 4_096))
  #expect(!validMap(perCpu, 4_097, UInt64.max))
}
