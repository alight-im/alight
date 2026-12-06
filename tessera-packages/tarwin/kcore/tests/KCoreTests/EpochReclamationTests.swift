import Foundation
import KCore
import Testing

private func withReclamationEpoch<R>(
  _ cpuCount: Int,
  _ body: (borrowing KernelEpochDomain) -> R
) -> R? {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: cpuCount * MemoryLayout<UInt64>.size, alignment: MemoryLayout<UInt64>.alignment)
  defer { storage.deallocate() }
  guard let slots = KernelEpochDomain.initializeSlots(storage, cpuCount: cpuCount) else { return nil }
  defer { KernelEpochDomain.deinitializeSlots(slots) }
  guard let domain = KernelEpochDomain(slots: slots, cpuCount: cpuCount) else { return nil }
  return body(domain)
}

/// Reference-owned host fixture for tests whose concurrent or nested closures
/// must share one epoch domain. Kernel compositions pin the noncopyable domain
/// itself; the host reference is only test scaffolding around the same pinned
/// slot storage and never copies the domain value.
private final class ReclamationDomainFixture: @unchecked Sendable {
  let storage: UnsafeMutableRawBufferPointer
  let slots: UnsafeMutableBufferPointer<KernelAtomicUInt64>
  let domain: KernelEpochDomain

  init?(cpuCount: Int) {
    let storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: cpuCount * MemoryLayout<UInt64>.size,
      alignment: MemoryLayout<UInt64>.alignment)
    guard let slots = KernelEpochDomain.initializeSlots(storage, cpuCount: cpuCount) else {
      storage.deallocate()
      return nil
    }
    guard let domain = KernelEpochDomain(slots: slots, cpuCount: cpuCount) else {
      KernelEpochDomain.deinitializeSlots(slots)
      storage.deallocate()
      return nil
    }
    self.storage = storage
    self.slots = slots
    self.domain = domain
  }

  deinit {
    KernelEpochDomain.deinitializeSlots(slots)
    storage.deallocate()
  }
}

private func allocateRetirementNodes(
  _ count: Int
) -> UnsafeMutablePointer<KernelEpochRetirementNode> {
  let nodes = UnsafeMutablePointer<KernelEpochRetirementNode>.allocate(capacity: count)
  for index in 0..<count { (nodes + index).initialize(to: KernelEpochRetirementNode()) }
  return nodes
}

private func deallocateRetirementNodes(
  _ nodes: UnsafeMutablePointer<KernelEpochRetirementNode>, count: Int
) {
  nodes.deinitialize(count: count)
  nodes.deallocate()
}

@Test func epochReclamationDefersUntilEpochAdvanceAndRetiresNodeExactlyOnce() {
  let outcome = withReclamationEpoch(1) { domain in
    let stub = allocateRetirementNodes(1)
    let nodes = allocateRetirementNodes(2)
    defer {
      deallocateRetirementNodes(stub, count: 1)
      deallocateRetirementNodes(nodes, count: 2)
    }
    let queue = KernelEpochReclamationQueue(stub: stub)
    #expect(queue.outstandingCount() == 0)

    #expect(queue.retire(nodes, domain: domain) == .queued)
    #expect(queue.outstandingCount() == 1)
    #expect(queue.retire(nodes, domain: domain) == .busy)
    #expect(queue.outstandingCount() == 1)

    var premature = 0
    let blocked = queue.reclaimReady(domain: domain, maximumScan: 8) { _, _ in
      premature += 1
      return .retainedForReuse
    }
    #expect(premature == 0)
    #expect(blocked.scanned == 1 && blocked.requeued == 1)
    #expect(queue.outstandingCount() == 1)

    let advancedAfterRetirement = domain.advanceEpoch()
    #expect(advancedAfterRetirement)
    var epochs: [UInt64] = []
    let ready = queue.reclaimReady(domain: domain, maximumScan: 8) { node, epoch in
      if node != nodes { Issue.record("reclaimed the wrong node") }
      epochs.append(epoch)
      return .retainedForReuse
    }
    #expect(epochs == [0])
    #expect(ready.scanned == 1 && ready.reclaimed == 1 && ready.end == .queueEmpty)
    #expect(queue.outstandingCount() == 0)
    let reclaimedNodeIsIdle = nodes.pointee.isIdle()
    #expect(reclaimedNodeIsIdle)

    // A retained node is owned by its object again and can be used for a new,
    // independent retirement after that object is republished and unlinked.
    let advancedBeforeReuse = domain.advanceEpoch()
    #expect(advancedBeforeReuse)
    #expect(queue.retire(nodes, domain: domain) == .queued)
    let advancedAfterReuse = domain.advanceEpoch()
    #expect(advancedAfterReuse)
    var reused = 0
    _ = queue.reclaimReady(domain: domain, maximumScan: 2) { node, epoch in
      if node == nodes, epoch == 2 { reused += 1 }
      return .retainedForReuse
    }
    #expect(reused == 1)

    // Node one is unrelated and remains idle throughout.
    let unrelatedNodeIsIdle = nodes.advanced(by: 1).pointee.isIdle()
    #expect(unrelatedNodeIsIdle)
    return true
  }
  #expect(outcome == true)
}

@Test func epochReclamationHonorsReadersAndRequeuesBehindYoungerObjects() {
  let outcome = withReclamationEpoch(2) { domain in
    let stub = allocateRetirementNodes(1)
    let nodes = allocateRetirementNodes(2)
    defer {
      deallocateRetirementNodes(stub, count: 1)
      deallocateRetirementNodes(nodes, count: 2)
    }
    let queue = KernelEpochReclamationQueue(stub: stub)

    // Both retire in epoch zero; publication order is not what makes them
    // safe. The live reader in that epoch is.
    #expect(queue.retire(nodes, domain: domain) == .queued)
    let advancedBetweenRetirements = domain.advanceEpoch()
    #expect(advancedBetweenRetirements)
    #expect(queue.retire(nodes + 1, domain: domain) == .queued)

    let reader = domain.enter(cpu: 0)
    #expect(reader == 1)
    let advancedWithReader = domain.advanceEpoch()
    #expect(advancedWithReader)

    var reclaimedBeforeExit = 0
    let first = queue.reclaimReady(domain: domain, maximumScan: 8) { _, _ in
      reclaimedBeforeExit += 1
      return .retainedForReuse
    }
    // The first node (epoch zero) is safe, but the second (epoch one) is
    // still protected by the reader. Scanning both in one bounded quantum
    // shows that order is instrumentation, not the safety proof.
    #expect(reclaimedBeforeExit == 1)
    #expect(first.scanned == 2 && first.reclaimed == 1 && first.requeued == 1)
    #expect(queue.outstandingCount() == 1)

    let readerExited = domain.exit(cpu: 0, epoch: 1)
    #expect(readerExited)
    var epochs: [UInt64] = []
    let second = queue.reclaimReady(domain: domain, maximumScan: 8) { _, epoch in
      epochs.append(epoch)
      return .retainedForReuse
    }
    #expect(epochs == [1])
    #expect(second.reclaimed == 1 && second.end == .queueEmpty)
    return true
  }
  #expect(outcome == true)
}

@Test func epochReclamationConsumedNodeIsNeverTouchedAfterItsCallback() {
  let outcome = withReclamationEpoch(1) { domain in
    let stub = allocateRetirementNodes(1)
    defer { deallocateRetirementNodes(stub, count: 1) }
    let queue = KernelEpochReclamationQueue(stub: stub)
    let node = UnsafeMutablePointer<KernelEpochRetirementNode>.allocate(capacity: 1)
    node.initialize(to: KernelEpochRetirementNode())

    #expect(queue.retire(node, domain: domain) == .queued)
    let advancedBeforeConsumption = domain.advanceEpoch()
    #expect(advancedBeforeConsumption)
    var destroyed = 0
    let report = queue.reclaimReady(domain: domain, maximumScan: 2) { callbackNode, _ in
      if callbackNode == node { destroyed += 1 }
      // Ownership transfer is real here: the object allocation is ended inside
      // the callback. The queue must already have unlinked the node completely.
      callbackNode.deinitialize(count: 1)
      callbackNode.deallocate()
      return .consumed
    }
    #expect(destroyed == 1)
    #expect(report.reclaimed == 1 && report.end == .queueEmpty)
    #expect(queue.outstandingCount() == 0)
    return true
  }
  #expect(outcome == true)
}

@Test func epochReclamationQuantumIsExactUnderProducerPressure() {
  let outcome = withReclamationEpoch(1) { domain in
    let stub = allocateRetirementNodes(1)
    let nodes = allocateRetirementNodes(16)
    defer {
      deallocateRetirementNodes(stub, count: 1)
      deallocateRetirementNodes(nodes, count: 16)
    }
    let queue = KernelEpochReclamationQueue(stub: stub)
    for index in 0..<16 {
      #expect(queue.retire(nodes + index, domain: domain) == .queued)
    }
    var scannedEpochs = 0
    let report = queue.reclaimReady(domain: domain, maximumScan: 5) { _, _ in
      scannedEpochs += 1
      return .retainedForReuse
    }
    #expect(scannedEpochs == 0)
    #expect(report.scanned == 5 && report.requeued == 5 && report.end == .quantum)
    #expect(queue.outstandingCount() == 16)

    // A quantum larger than the queue must not recirculate unready nodes into
    // the same scan. Exactly the sixteen distinct nodes are examined once;
    // the scan then reaches the temporary end of the shared chain.
    let widerThanQueue = queue.reclaimReady(domain: domain, maximumScan: 64) { _, _ in
      Issue.record("unadvanced epoch became reclaimable")
      return .retainedForReuse
    }
    #expect(widerThanQueue.scanned == 16 && widerThanQueue.requeued == 16)
    #expect(widerThanQueue.end == .queueEmpty)
    #expect(queue.outstandingCount() == 16)

    let emptyQuantum = queue.reclaimReady(domain: domain, maximumScan: 0) { _, _ in
      Issue.record("zero quantum scanned a node")
      return .retainedForReuse
    }
    #expect(emptyQuantum.scanned == 0 && emptyQuantum.end == .quantum)
    return true
  }
  #expect(outcome == true)
}

private final class SharedEpochReclamation: @unchecked Sendable {
  let queue: KernelEpochReclamationQueue
  let finished = KernelAtomicUInt64(0)

  init(stub: UnsafeMutablePointer<KernelEpochRetirementNode>) {
    queue = KernelEpochReclamationQueue(stub: stub)
  }
}

@Test func epochReclamationConcurrentProducersRetireEveryObjectExactlyOnce() {
  guard let fixture = ReclamationDomainFixture(cpuCount: 1) else {
    Issue.record("could not initialize epoch fixture")
    return
  }
  let producers = 4
  let perProducer = 1_000
  let total = producers * perProducer
  let stub = allocateRetirementNodes(1)
  let nodes = allocateRetirementNodes(total)
  defer {
    deallocateRetirementNodes(stub, count: 1)
    deallocateRetirementNodes(nodes, count: total)
  }
  let shared = SharedEpochReclamation(stub: stub)
  nonisolated(unsafe) let pinned = nodes

  var threads: [Thread] = []
  for producer in 0..<producers {
    let thread = Thread {
      for sequence in 0..<perProducer {
        let index = producer * perProducer + sequence
        if shared.queue.retire(pinned + index, domain: fixture.domain) != .queued {
          Issue.record("first retirement was not accepted")
        }
      }
      _ = shared.finished.wrappingAddSeqCst(1)
    }
    thread.start()
    threads.append(thread)
  }
  // Join on the exact completion count rather than `Thread.isExecuting`: a
  // thread that has been started but not yet scheduled is not executing, so
  // the property check could otherwise reach the epoch advance before any
  // producer has run, stamp retirements after it and make them permanently
  // unreclaimable for a reason the queue contract never promised to cover.
  while shared.finished.loadSeqCst() != UInt64(producers) { sched_yield() }

  let advancedBeforeConcurrentScan = fixture.domain.advanceEpoch()
  #expect(advancedBeforeConcurrentScan)
  var seen = [UInt8](repeating: 0, count: total)
  var reclaimed = 0
  let deadline = Date().addingTimeInterval(30)
  while reclaimed < total, Date() < deadline {
    let report = shared.queue.reclaimReady(domain: fixture.domain, maximumScan: 257) { node, _ in
      let index = node - pinned
      if index >= 0 && index < total { seen[index] += 1 }
      return .retainedForReuse
    }
    reclaimed += report.reclaimed
    if report.end == .consumerBusy { Issue.record("single consumer was reported busy") }
    if report.reclaimed == 0, report.end != .queueEmpty { sched_yield() }
    // Queue-empty is terminal only when the scan requeued nothing: deferred
    // nodes return to the shared chain after the scan, so an empty-chain end
    // with requeues is a continuation point, not drainage.
    if report.end == .queueEmpty, report.requeued == 0 { break }
  }

  var exact = reclaimed == total && shared.queue.outstandingCount() == 0
  for index in 0..<total where seen[index] != 1 { exact = false }
  #expect(exact)
}

/// Benchmark: a bounded scan examines its quantum rather than walking the
/// queue. If scanning followed queue depth, the deep case would cost far more
/// for the same number of examined nodes.
@Test func epochReclamationScanCostFollowsQuantumNotQueueDepth() {
  guard let fixture = ReclamationDomainFixture(cpuCount: 1) else {
    Issue.record("could not initialize epoch fixture")
    return
  }
  let clock = ContinuousClock()
  let stub = allocateRetirementNodes(1)
  defer { deallocateRetirementNodes(stub, count: 1) }

  func nanosecondsPerScan(nodeCount: Int) -> Double {
    let nodes = allocateRetirementNodes(nodeCount)
    defer { deallocateRetirementNodes(nodes, count: nodeCount) }
    let queue = KernelEpochReclamationQueue(stub: stub)
    for index in 0..<nodeCount {
      if queue.retire(nodes + index, domain: fixture.domain) != .queued { return .infinity }
    }
    var best = Double.infinity
    for _ in 0..<9 {
      let elapsed = clock.measure {
        _ = queue.reclaimReady(domain: fixture.domain, maximumScan: 32) { _, _ in
          Issue.record("unadvanced epoch became reclaimable")
          return .retainedForReuse
        }
      }
      let nanoseconds =
        Double(elapsed.components.seconds) * 1e9 + Double(elapsed.components.attoseconds) / 1e9
      best = min(best, nanoseconds)
    }
    return best
  }

  let shallow = nanosecondsPerScan(nodeCount: 64)
  let deep = nanosecondsPerScan(nodeCount: 16_384)
  print("epoch scan of 32: \(shallow) ns at depth 64, \(deep) ns at depth 16384")
  // Requeueing thirty-two nodes is the same fixed work in both cases; cache
  // pressure from the deep chain is allowed for, queue-length scanning is not.
  #expect(deep < shallow * 20 + 2_000)
}
