import Testing

@testable import TarwinHV

// §23.4 host-lane physical edge delivery: exact outcome evidence, latch
// behavior and the architectural drop cases. The delivery boundary is
// stateless, so every test drives it against a real virtual ITS and reads
// the consequences through the production pending/acknowledge path.

private func deliveryFixture() -> (VGicv3ITS, GICv4PhysicalDelivery) {
  (VGicv3ITS(cpuCount: 4, lpiLimit: 65536)!, GICv4PhysicalDelivery())
}

@Test func hostLaneEdgeLatchesWithExactTargetEvidence() throws {
  var (table, delivery) = deliveryFixture()
  _ = table.mapDevice(3, eventBits: 2)
  _ = table.mapCollection(1, cpu: 2)
  _ = table.mapInterrupt(device: 3, event: 1, collection: 1, intid: 8600)

  #expect(delivery.deliver(its: &table, device: 3, event: 1) == .posted(cpu: 2))
  // The latch is real virtual state: once enabled, the edge is the exact
  // pending interrupt of the target the outcome named.
  _ = table.setInterruptEnabled(device: 3, event: 1, true)
  let pending = try #require(table.highestPending(cpu: 2, priorityMask: 0xff, runningPriority: 0xff))
  #expect(pending.intid == 8600 && pending.cpu == 2)
  #expect(table.highestPending(cpu: 0, priorityMask: 0xff, runningPriority: 0xff) == nil)
  #expect(table.highestPending(cpu: 1, priorityMask: 0xff, runningPriority: 0xff) == nil)
  #expect(table.highestPending(cpu: 3, priorityMask: 0xff, runningPriority: 0xff) == nil)
}

@Test func hostLaneEdgeOfUnmappedSourceIsConsumedWithoutState() {
  var (table, delivery) = deliveryFixture()
  _ = table.mapDevice(3, eventBits: 2)
  _ = table.mapCollection(1, cpu: 2)
  _ = table.mapInterrupt(device: 3, event: 1, collection: 1, intid: 8600)

  // No device at all, an event outside the device's table and an event
  // never given a translation are all the same architectural fact: no live
  // translation, nothing latches.
  #expect(delivery.deliver(its: &table, device: 4, event: 0) == .unmapped)
  #expect(delivery.deliver(its: &table, device: 3, event: 4) == .unmapped)
  #expect(delivery.deliver(its: &table, device: 3, event: 0) == .unmapped)

  // A discarded translation is unmapped evidence again even though the
  // slot index still exists inside the device's table.
  _ = table.discardInterrupt(device: 3, event: 1)
  #expect(delivery.deliver(its: &table, device: 3, event: 1) == .unmapped)

  // None of the consumed edges became visible anywhere.
  for cpu in 0..<4 {
    #expect(table.highestPending(cpu: cpu, priorityMask: 0xff, runningPriority: 0xff) == nil)
  }
}

@Test func hostLaneEdgeOfTargetlessTranslationIsBlockedNotSpurious() {
  var (table, delivery) = deliveryFixture()
  _ = table.mapDevice(3, eventBits: 2)
  // Collection 1 exists but has no redistributor target until MAPC.
  _ = table.mapInterrupt(device: 3, event: 1, collection: 1, intid: 8600)

  #expect(delivery.deliver(its: &table, device: 3, event: 1) == .targetless)

  // Losing the target later returns the source to the same blocked case,
  // distinct from the unmapped evidence of a source the guest never asked
  // for.
  _ = table.mapCollection(1, cpu: 2)
  #expect(delivery.deliver(its: &table, device: 3, event: 1) == .posted(cpu: 2))
  _ = table.unmapCollection(1)
  #expect(delivery.deliver(its: &table, device: 3, event: 1) == .targetless)

  // The blocked edges never latched: only the one posted edge is pending.
  _ = table.setInterruptEnabled(device: 3, event: 1, true)
  _ = table.mapCollection(1, cpu: 2)
  let pending = table.highestPending(cpu: 2, priorityMask: 0xff, runningPriority: 0xff)
  #expect(pending?.intid == 8600)
  #expect(table.acknowledge(pending!))
  #expect(table.highestPending(cpu: 2, priorityMask: 0xff, runningPriority: 0xff) == nil)
}

@Test func hostLaneEdgeLatchesIndependentOfEnableAndCollapsesArchitecturally() throws {
  var (table, delivery) = deliveryFixture()
  _ = table.mapDevice(3, eventBits: 2)
  _ = table.mapCollection(1, cpu: 2)
  _ = table.mapInterrupt(device: 3, event: 1, collection: 1, intid: 8600)

  // MSIs are edge-triggered messages: pending latching is independent of
  // the configuration byte's enable state, and each received edge is a new
  // exact-once delivery even while one is already latched.
  #expect(delivery.deliver(its: &table, device: 3, event: 1) == .posted(cpu: 2))
  #expect(delivery.deliver(its: &table, device: 3, event: 1) == .posted(cpu: 2))

  // Two edges collapsed into the one architectural pending bit: a single
  // acknowledgement drains them completely.
  _ = table.setInterruptEnabled(device: 3, event: 1, true)
  let pending = try #require(table.highestPending(cpu: 2, priorityMask: 0xff, runningPriority: 0xff))
  #expect(table.acknowledge(pending))
  #expect(table.highestPending(cpu: 2, priorityMask: 0xff, runningPriority: 0xff) == nil)
}

@Test func hostLaneEdgeTargetEvidenceFollowsRetargeting() {
  var (table, delivery) = deliveryFixture()
  _ = table.mapDevice(3, eventBits: 2)
  _ = table.mapCollection(1, cpu: 2)
  _ = table.mapCollection(2, cpu: 3)
  _ = table.mapInterrupt(device: 3, event: 1, collection: 1, intid: 8600)

  #expect(delivery.deliver(its: &table, device: 3, event: 1) == .posted(cpu: 2))
  // A MOVI rewriting the translation moves the wake evidence of later
  // edges exactly with it; the already latched pending edge moves with the
  // translation as the virtual architecture requires.
  _ = table.moveInterrupt(device: 3, event: 1, collection: 2)
  #expect(delivery.deliver(its: &table, device: 3, event: 1) == .posted(cpu: 3))

  _ = table.setInterruptEnabled(device: 3, event: 1, true)
  #expect(table.highestPending(cpu: 2, priorityMask: 0xff, runningPriority: 0xff) == nil)
  #expect(table.highestPending(cpu: 3, priorityMask: 0xff, runningPriority: 0xff)?.intid == 8600)
}
