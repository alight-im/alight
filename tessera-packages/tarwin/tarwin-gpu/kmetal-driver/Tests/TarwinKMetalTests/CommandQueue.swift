import TarwinKMetal
import XCTest

private struct ScriptedQueueDrain: KMetalCommandQueueDrainEvidence {
  var blocked: [KMetalCommandQueueDrainStep] = []
  var polled: [KMetalCommandQueueDrainStep] = []
  var descriptions: [KMetalCommandQueueDescription] = []

  mutating func complete(
    _ step: KMetalCommandQueueDrainStep,
    queue: KMetalCommandQueueDescription
  ) -> Bool {
    polled.append(step)
    descriptions.append(queue)
    return !blocked.contains(step)
  }
}

private struct CompleteQueueDrain: KMetalCommandQueueDrainEvidence {
  mutating func complete(
    _ step: KMetalCommandQueueDrainStep,
    queue: KMetalCommandQueueDescription
  ) -> Bool {
    true
  }
}

private func commandQueueTable(
  capacity: Int = 8,
  operations: UInt64 = KMetalOperation.render | KMetalOperation.compute
    | KMetalOperation.lowLatencyPresent,
  realtimeCapacity: UInt32 = 8,
  lowLatencyPresentationCapacity: UInt32 = 8,
  thermalOpen: Bool = true,
  _ body: (
    inout KMetalCommandQueueTable, inout KMetalContext
  ) -> Void
) {
  var slots = [KMetalCommandQueueSlot](repeating: KMetalCommandQueueSlot(), count: capacity)
  slots.withUnsafeMutableBufferPointer { slots in
    guard var table = KMetalCommandQueueTable(
      slots: slots, adapter: 31, admissionEpoch: 7001,
      realtimeCapacity: realtimeCapacity,
      lowLatencyPresentationCapacity: lowLatencyPresentationCapacity,
      thermalOpen: thermalOpen),
      var context = KMetalContext(
        process: 5, adapter: 31, id: 44, epoch: 7, operations: operations)
    else { return XCTFail("queue table rejected") }
    body(&table, &context)
  }
}

final class KMetalCommandQueueTests: XCTestCase {
  func testCreationBindsExactOwnershipEngineOperationsPriorityAndWorkInterval() {
    commandQueueTable { table, context in
      guard
        let queue = table.create(
          context: context, engine: 3,
          operations: KMetalOperation.render | KMetalOperation.lowLatencyPresent,
          priority: .userInteractive, realtimeAuthority: false, workInterval: 91),
        let description = table.resolve(queue, context: context)
      else { return XCTFail() }
      XCTAssertEqual(description.process, 5)
      XCTAssertEqual(description.adapter, 31)
      XCTAssertEqual(description.context, 44)
      XCTAssertEqual(description.epoch, 7)
      XCTAssertEqual(description.engine, 3)
      XCTAssertEqual(
        description.operations, KMetalOperation.render | KMetalOperation.lowLatencyPresent)
      XCTAssertEqual(description.priority, .userInteractive)
      XCTAssertEqual(description.workInterval, 91)
      XCTAssertEqual(table.count, 1)

      guard
        let other = KMetalContext(
          process: 5, adapter: 31, id: 45, epoch: 7, operations: KMetalOperation.render),
        let otherAdapter = KMetalContext(
          process: 5, adapter: 32, id: 44, epoch: 7, operations: KMetalOperation.render),
        let otherEpoch = KMetalContext(
          process: 5, adapter: 31, id: 44, epoch: 8, operations: KMetalOperation.render)
      else { return XCTFail() }
      XCTAssertNil(table.resolve(queue, context: other))
      XCTAssertNil(table.resolve(queue, context: otherAdapter))
      XCTAssertNil(table.resolve(queue, context: otherEpoch))

      XCTAssertNil(
        table.create(
          context: context, engine: 0, operations: KMetalOperation.render,
          priority: .default, realtimeAuthority: false))
      XCTAssertNil(
        table.create(
          context: context, engine: 3, operations: 0, priority: .default,
          realtimeAuthority: false))
      XCTAssertNil(
        table.create(
          context: context, engine: 3, operations: 1 << 20, priority: .default,
          realtimeAuthority: false))
      XCTAssertNil(
        table.create(
          context: context, engine: 3, operations: KMetalOperation.videoDecode,
          priority: .default, realtimeAuthority: false),
        "the queue exceeded its context's admitted operation classes")
      XCTAssertNil(
        table.create(
          context: context, engine: 3, operations: KMetalOperation.render,
          priority: .realtime, realtimeAuthority: false),
        "realtime priority did not require current admission authority")
      XCTAssertNotNil(
        table.create(
          context: context, engine: 3, operations: KMetalOperation.render,
          priority: .realtime, realtimeAuthority: true))

      context.indicate(.reset)
      XCTAssertNil(
        table.create(
          context: context, engine: 3, operations: KMetalOperation.render,
          priority: .default, realtimeAuthority: false))
      XCTAssertNil(table.resolve(queue, context: context), "an ended epoch still admitted work")
    }
  }

  func testClosingEndsAdmissionBeforeDeviceOwnershipDrains() {
    commandQueueTable { table, context in
      guard
        let queue = table.create(
          context: context, engine: 3, operations: KMetalOperation.render,
          priority: .default, realtimeAuthority: false)
      else { return XCTFail() }
      XCTAssertTrue(
        table.beginUse(
          queue, context: context, operation: KMetalOperation.render,
          realtimeAuthority: false))
      XCTAssertTrue(table.inUse(queue))
      XCTAssertEqual(table.close(queue), .draining)
      XCTAssertNil(table.resolve(queue, context: context), "a closing queue admitted new work")
      XCTAssertFalse(
        table.beginUse(
          queue, context: context, operation: KMetalOperation.render,
          realtimeAuthority: false))
      XCTAssertEqual(table.close(queue), .refused, "closing twice was a fresh close")
      XCTAssertTrue(table.inUse(queue), "closing discarded ownership of work in flight")
      table.endUse(queue)
      XCTAssertFalse(table.inUse(queue))
    }
  }

  func testDrainWalksEverySection22TeardownStepInOrderOnce() {
    commandQueueTable { table, context in
      guard
        let queue = table.create(
          context: context, engine: 3, operations: KMetalOperation.render,
          priority: .default, realtimeAuthority: false, workInterval: 91)
      else { return XCTFail() }
      var evidence = ScriptedQueueDrain()
      XCTAssertEqual(table.close(queue), .draining)
      XCTAssertEqual(table.advanceDrain(queue, evidence: &evidence), .released)
      XCTAssertEqual(
        evidence.polled,
        [
          .stopNotifications, .stopInterrupts, .stopDeviceConsumption, .drainGpu, .drainCpu,
          .invalidateMappings,
        ])
      XCTAssertEqual(evidence.polled.count, 6, "a step was missing or repolled")
      XCTAssertEqual(table.count, 0)
      XCTAssertNil(table.drainDescription(queue))
      for description in evidence.descriptions {
        XCTAssertEqual(description.engine, 3)
        XCTAssertEqual(description.workInterval, 91)
        XCTAssertEqual(description.context, 44)
      }
    }
  }

  func testGpuDrainCannotCompleteBeforeExecutionUsesAndInvalidationGatesMemoryReuse() {
    commandQueueTable(capacity: 1) { table, context in
      guard
        let queue = table.create(
          context: context, engine: 3, operations: KMetalOperation.render,
          priority: .default, realtimeAuthority: false)
      else { return XCTFail() }
      var evidence = ScriptedQueueDrain()
      XCTAssertTrue(
        table.beginUse(
          queue, context: context, operation: KMetalOperation.render,
          realtimeAuthority: false))
      XCTAssertEqual(table.close(queue), .draining)
      XCTAssertEqual(table.advanceDrain(queue, evidence: &evidence), .pending(.drainGpu))
      XCTAssertEqual(
        evidence.polled, [.stopNotifications, .stopInterrupts, .stopDeviceConsumption],
        "GPU drain evidence was trusted while execution still owned the queue")
      XCTAssertNil(
        table.create(
          context: context, engine: 4, operations: KMetalOperation.render,
          priority: .default, realtimeAuthority: false),
        "queue storage was reused before invalidation")

      table.endUse(queue)
      evidence.blocked = [.invalidateMappings]
      XCTAssertEqual(table.advanceDrain(queue, evidence: &evidence), .pending(.invalidateMappings))
      let beforeInvalidation = evidence.polled.count
      XCTAssertEqual(table.advanceDrain(queue, evidence: &evidence), .pending(.invalidateMappings))
      XCTAssertEqual(evidence.polled.count, beforeInvalidation + 1)
      evidence.blocked = []
      XCTAssertEqual(table.advanceDrain(queue, evidence: &evidence), .released)
      XCTAssertEqual(evidence.polled.last, .invalidateMappings)
      XCTAssertEqual(table.count, 0)
      guard
        let replacement = table.create(
          context: context, engine: 4, operations: KMetalOperation.render,
          priority: .default, realtimeAuthority: false)
      else { return XCTFail("a fully drained queue generation was not reusable") }
      XCTAssertNotEqual(replacement, queue)
      XCTAssertNil(table.resolve(queue, context: context), "a stale generation resolved")
    }
  }

  func testEveryUseNeedsAnExactOperationClassAndContinuingRealtimeAuthority() {
    commandQueueTable { table, context in
      guard
        let render = table.create(
          context: context, engine: 3, operations: KMetalOperation.render,
          priority: .default, realtimeAuthority: false),
        let realtime = table.create(
          context: context, engine: 4, operations: KMetalOperation.compute,
          priority: .realtime, realtimeAuthority: true)
      else { return XCTFail() }
      XCTAssertFalse(
        table.beginUse(
          render, context: context, operation: 0, realtimeAuthority: false))
      XCTAssertFalse(
        table.beginUse(
          render, context: context,
          operation: KMetalOperation.render | KMetalOperation.compute,
          realtimeAuthority: false),
        "a combined command operation was accepted as one engine class")
      XCTAssertFalse(
        table.beginUse(
          render, context: context, operation: KMetalOperation.compute,
          realtimeAuthority: false),
        "the queue carried an operation class it was not admitted for")
      XCTAssertTrue(
        table.beginUse(
          render, context: context, operation: KMetalOperation.render,
          realtimeAuthority: false))
      guard
        let narrower = KMetalContext(
          process: 5, adapter: 31, id: 44, epoch: 7, operations: KMetalOperation.render),
        let compute = table.create(
          context: context, engine: 5, operations: KMetalOperation.compute,
          priority: .default, realtimeAuthority: false)
      else { return XCTFail() }
      XCTAssertFalse(
        table.beginUse(
          compute, context: narrower, operation: KMetalOperation.compute,
          realtimeAuthority: false),
        "a copied context identity supplied authority its operation bits do not carry")
      XCTAssertFalse(
        table.beginUse(
          realtime, context: context, operation: KMetalOperation.compute,
          realtimeAuthority: false),
        "creation-time realtime authority was treated as continuing authority")
      XCTAssertTrue(
        table.beginUse(
          realtime, context: context, operation: KMetalOperation.compute,
          realtimeAuthority: true))
    }
  }

  func testConstrainedQueuesConsumeAdmissionCapacityUntilDrainRelease() {
    commandQueueTable(
      capacity: 3, realtimeCapacity: 1, lowLatencyPresentationCapacity: 1
    ) { table, context in
      guard
        let lowLatency = table.create(
          context: context, engine: 3, operations: KMetalOperation.lowLatencyPresent,
          priority: .default, realtimeAuthority: false),
        let realtime = table.create(
          context: context, engine: 4, operations: KMetalOperation.compute,
          priority: .realtime, realtimeAuthority: true)
      else { return XCTFail() }
      XCTAssertEqual(table.admission.lowLatencyPresentationActive, 1)
      XCTAssertEqual(table.admission.realtimeActive, 1)
      XCTAssertNil(
        table.create(
          context: context, engine: 5, operations: KMetalOperation.lowLatencyPresent,
          priority: .default, realtimeAuthority: false),
        "a second low-latency presentation queue exceeded the live admission capacity")
      XCTAssertNil(
        table.create(
          context: context, engine: 6, operations: KMetalOperation.compute,
          priority: .realtime, realtimeAuthority: true),
        "a second realtime queue exceeded the live admission capacity")

      XCTAssertEqual(table.close(lowLatency), .draining)
      XCTAssertNil(
        table.create(
          context: context, engine: 5, operations: KMetalOperation.lowLatencyPresent,
          priority: .default, realtimeAuthority: false),
        "client close returned admission capacity before device drain and invalidation")
      var evidence = CompleteQueueDrain()
      XCTAssertEqual(table.advanceDrain(lowLatency, evidence: &evidence), .released)
      XCTAssertEqual(table.admission.lowLatencyPresentationActive, 0)
      XCTAssertNotNil(
        table.create(
          context: context, engine: 5, operations: KMetalOperation.lowLatencyPresent,
          priority: .default, realtimeAuthority: false),
        "ordered generation release did not return the exact admission capacity")
      XCTAssertEqual(table.admission.realtimeActive, 1, "one class release consumed another class")
      XCTAssertNotNil(
        table.resolve(realtime, context: context),
        "releasing low-latency admission disturbed the independent realtime class")
    }
  }

  func testRealtimeLowLatencyQueueConsumesBothAdmissionClassesExactlyOnce() {
    commandQueueTable(
      capacity: 2, realtimeCapacity: 1, lowLatencyPresentationCapacity: 1
    ) { table, context in
      guard
        let constrained = table.create(
          context: context, engine: 3,
          operations: KMetalOperation.compute | KMetalOperation.lowLatencyPresent,
          priority: .realtime, realtimeAuthority: true)
      else { return XCTFail() }
      XCTAssertEqual(table.admission.realtimeActive, 1)
      XCTAssertEqual(table.admission.lowLatencyPresentationActive, 1)
      XCTAssertNil(
        table.create(
          context: context, engine: 4, operations: KMetalOperation.compute,
          priority: .realtime, realtimeAuthority: true),
        "the shared realtime admission was consumed twice")
      XCTAssertNil(
        table.create(
          context: context, engine: 5, operations: KMetalOperation.lowLatencyPresent,
          priority: .default, realtimeAuthority: false),
        "the shared low-latency presentation admission was consumed twice")
      var evidence = CompleteQueueDrain()
      XCTAssertEqual(table.close(constrained), .draining)
      XCTAssertEqual(table.advanceDrain(constrained, evidence: &evidence), .released)
      XCTAssertEqual(table.admission.realtimeActive, 0)
      XCTAssertEqual(table.admission.lowLatencyPresentationActive, 0)
    }
  }

  func testThermalClosureBlocksOnlyConstrainedAdmissionAndContinuingUse() {
    commandQueueTable(thermalOpen: false) { table, context in
      XCTAssertNotNil(
        table.create(
          context: context, engine: 3, operations: KMetalOperation.render,
          priority: .default, realtimeAuthority: false),
        "thermal queue admission closure stopped ordinary work")
      XCTAssertNil(
        table.create(
          context: context, engine: 4, operations: KMetalOperation.lowLatencyPresent,
          priority: .default, realtimeAuthority: false),
        "a low-latency presentation queue was created while thermally closed")
      XCTAssertNil(
        table.create(
          context: context, engine: 5, operations: KMetalOperation.compute,
          priority: .realtime, realtimeAuthority: true),
        "a realtime queue was created while thermally closed")
      XCTAssertTrue(
        table.updateAdmission(
          epoch: 7001, thermalOpen: true, realtimeCapacity: 8,
          lowLatencyPresentationCapacity: 8))
      guard
        let ordinary = table.create(
          context: context, engine: 3, operations: KMetalOperation.render,
          priority: .default, realtimeAuthority: false),
        let lowLatency = table.create(
          context: context, engine: 4, operations: KMetalOperation.lowLatencyPresent,
          priority: .default, realtimeAuthority: false)
      else { return XCTFail() }
      XCTAssertTrue(
        table.updateAdmission(
          epoch: 7001, thermalOpen: false, realtimeCapacity: 8,
          lowLatencyPresentationCapacity: 8))
      XCTAssertFalse(
        table.beginUse(
          lowLatency, context: context, operation: KMetalOperation.lowLatencyPresent,
          realtimeAuthority: false),
        "thermal closure did not apply to work begun after queue creation")
      XCTAssertNil(
        table.resolve(lowLatency, context: context),
        "thermal closure still resolved a constrained queue for new work")
      XCTAssertTrue(
        table.beginUse(
          ordinary, context: context, operation: KMetalOperation.render,
          realtimeAuthority: false),
        "thermal queue admission closure stopped an unconstrained queue")
      XCTAssertNotNil(table.resolve(ordinary, context: context))
      XCTAssertTrue(
        table.updateAdmission(
          epoch: 7001, thermalOpen: true, realtimeCapacity: 8,
          lowLatencyPresentationCapacity: 8))
      XCTAssertTrue(
        table.beginUse(
          lowLatency, context: context, operation: KMetalOperation.lowLatencyPresent,
          realtimeAuthority: false),
        "reopening the same authority generation did not restore the surviving queue")
    }
  }

  func testAdmissionEpochReplacementRetiresConstrainedQueuesEvenIfNumberIsReused() {
    commandQueueTable { table, context in
      guard
        let lowLatency = table.create(
          context: context, engine: 3, operations: KMetalOperation.lowLatencyPresent,
          priority: .default, realtimeAuthority: false)
      else { return XCTFail() }
      XCTAssertTrue(
        table.updateAdmission(
          epoch: 7002, thermalOpen: true, realtimeCapacity: 8,
          lowLatencyPresentationCapacity: 8))
      XCTAssertFalse(
        table.beginUse(
          lowLatency, context: context, operation: KMetalOperation.lowLatencyPresent,
          realtimeAuthority: false),
        "a queue admitted under the old authority epoch still admitted work")
      XCTAssertTrue(
        table.updateAdmission(
          epoch: 7001, thermalOpen: true, realtimeCapacity: 8,
          lowLatencyPresentationCapacity: 8))
      XCTAssertFalse(
        table.beginUse(
          lowLatency, context: context, operation: KMetalOperation.lowLatencyPresent,
          realtimeAuthority: false),
        "reusing an old epoch number revived a stale admission")
      var evidence = CompleteQueueDrain()
      XCTAssertEqual(table.close(lowLatency), .draining)
      XCTAssertEqual(table.advanceDrain(lowLatency, evidence: &evidence), .released)
      XCTAssertNotNil(
        table.create(
          context: context, engine: 4, operations: KMetalOperation.lowLatencyPresent,
          priority: .default, realtimeAuthority: false),
        "the current authority generation could not admit a replacement queue")
    }
  }

  func testCapacityTighteningBlocksNewUsesWithoutFabricatingDrain() {
    commandQueueTable(realtimeCapacity: 1) { table, context in
      guard
        let realtime = table.create(
          context: context, engine: 3, operations: KMetalOperation.compute,
          priority: .realtime, realtimeAuthority: true)
      else { return XCTFail() }
      XCTAssertTrue(
        table.beginUse(
          realtime, context: context, operation: KMetalOperation.compute,
          realtimeAuthority: true))
      XCTAssertTrue(
        table.updateAdmission(
          epoch: 7001, thermalOpen: true, realtimeCapacity: 0,
          lowLatencyPresentationCapacity: 8))
      XCTAssertFalse(
        table.beginUse(
          realtime, context: context, operation: KMetalOperation.compute,
          realtimeAuthority: true),
        "the tightened admission capacity still admitted another use")
      XCTAssertNil(
        table.create(
          context: context, engine: 4, operations: KMetalOperation.compute,
          priority: .realtime, realtimeAuthority: true),
        "the tightened capacity admitted another realtime queue")
      table.endUse(realtime)
      var evidence = CompleteQueueDrain()
      XCTAssertEqual(table.close(realtime), .draining)
      XCTAssertEqual(table.advanceDrain(realtime, evidence: &evidence), .released)
      XCTAssertEqual(
        table.admission.realtimeActive, 0,
        "blocking new uses rewrote ownership of the use already in flight")
      guard
        let wrongAdapter = KMetalContext(
          process: 5, adapter: 32, id: 44, epoch: 7, operations: KMetalOperation.render)
      else { return XCTFail() }
      XCTAssertNil(
        table.create(
          context: wrongAdapter, engine: 5, operations: KMetalOperation.render,
          priority: .default, realtimeAuthority: false),
        "a queue crossed the table's adapter admission boundary")
    }
  }
}

final class KMetalCommandQueueScaleBenchmarkTests: XCTestCase {
  func testQueueLifecycleCostDoesNotGrowWithHistoryOrOtherQueues() {
    commandQueueTable(capacity: 512) { table, context in
      var others: [KMetalCommandQueue] = []
      for _ in 0..<510 {
        guard
          let queue = table.create(
            context: context, engine: 3, operations: KMetalOperation.render,
            priority: .default, realtimeAuthority: false)
        else { return XCTFail() }
        others.append(queue)
      }
      var evidence = CompleteQueueDrain()
      flat(
        "kmetal command queue create+resolve+use+close+drain", iterations: 40_000,
        batch: 4000
      ) { iteration in
        guard
          let queue = table.create(
            context: context, engine: 3,
            operations: KMetalOperation.render | KMetalOperation.lowLatencyPresent,
            priority: .default, realtimeAuthority: false),
          table.resolve(queue, context: context) != nil,
          table.beginUse(
            queue, context: context, operation: KMetalOperation.render,
            realtimeAuthority: false)
        else { return false }
        table.endUse(queue)
        guard table.close(queue) == .draining,
          table.advanceDrain(queue, evidence: &evidence) == .released
        else { return false }
        let victim = iteration % others.count
        guard table.close(others[victim]) == .draining,
          table.advanceDrain(others[victim], evidence: &evidence) == .released,
          let replacement = table.create(
            context: context, engine: 4, operations: KMetalOperation.render,
            priority: .default, realtimeAuthority: false)
        else { return false }
        others[victim] = replacement
        return table.count == 510 && table.admission.lowLatencyPresentationActive == 0
      }
    }
  }

  func testPluralOperationUseCoversOnlyTheAdmittedMask() {
    commandQueueTable { table, context in
      guard
        let queue = table.create(
          context: context, engine: 3,
          operations: KMetalOperation.render | KMetalOperation.compute,
          priority: .default, realtimeAuthority: false)
      else { return XCTFail() }
      XCTAssertTrue(table.beginUse(
        queue, context: context,
        operations: KMetalOperation.render | KMetalOperation.compute,
        realtimeAuthority: false))
      XCTAssertTrue(table.inUse(queue))
      table.endUse(queue)
      XCTAssertFalse(table.inUse(queue))
      XCTAssertFalse(table.beginUse(
        queue, context: context,
        operations: KMetalOperation.render | KMetalOperation.lowLatencyPresent,
        realtimeAuthority: false))
      XCTAssertFalse(table.beginUse(
        queue, context: context, operations: 0, realtimeAuthority: false))
    }
  }
}
