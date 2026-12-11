import TarwinGPU
import TarwinObject
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func acceleratorWork(
  context: GpuContextProof,
  program: GpuProgramProof,
  allocation: UInt64,
  queue: UInt64,
  sequence: UInt64,
  operation: UInt64 = GpuOperationClass.compute
) -> GpuAcceleratorWorkProof? {
  GpuAcceleratorWorkProof(
    process: context.process, context: context.context, device: context.device,
    slotEpoch: context.slotEpoch, queue: queue, sequence: sequence,
    operation: operation, queueAllocation: allocation, priority: .default,
    program: program)
}

private func acceleratorEvidence(
  context: GpuContextProof, queue: UInt64, sequence: UInt64
) -> GpuAcceleratorCompletionEvidence {
  GpuAcceleratorCompletionEvidence(
    process: context.process, context: context.context, queue: queue, sequence: sequence)
}

private func withAcceleratorScheduler(
  isolation: Bool = true,
  preservation: Bool = true,
  batchCount: Int = 2,
  lanesPerBatch: Int = 4,
  _ body: (
    inout GpuAcceleratorScheduler, inout GpuContextRegistry, inout GpuProgramRegistry,
    inout ProcessExecution, inout JobTree, GpuAdapterFacts, GpuContextProof,
    GpuProgramProof, inout GpuAllocation
  ) -> Void
) {
  guard let render = TarwinEntitlement.kmetal(0), let compute = TarwinEntitlement.kmetal(1)
  else {
    XCTFail("KMetal entitlement bits missing")
    return
  }
  let all = render | compute
  accounting(entitlements: all, executableEntitlements: all) {
    client, driver, tree, _, _, _ in
    guard case .installed(let processHandle) = driver.install(client.header, rights: 0x200),
      var allocation = GpuAllocation(id: 131, bytes: 8192, backing: .system)
    else {
      XCTFail("process handle or allocation rejected")
      return
    }
    var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 1)
    let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
    guard footprint.charge(
      &allocation, client: client, name: processHandle, driver: driver.reader,
      nonGpu: client.member.fixedFootprint, tree: tree, retire: retire)
    else {
      XCTFail("program allocation charge rejected")
      return
    }
    var contextStorage = [GpuContextSlot](repeating: GpuContextSlot(), count: 4)
    var programStorage = [GpuProgramSlot](repeating: GpuProgramSlot(), count: 4)
    var batchStorage = [GpuAcceleratorBatchSlot](
      repeating: GpuAcceleratorBatchSlot(), count: batchCount)
    var workStorage = [GpuAcceleratorWorkSlot](
      repeating: GpuAcceleratorWorkSlot(), count: batchCount * lanesPerBatch)
    var queueStorage = [GpuAcceleratorQueueSlot](
      repeating: GpuAcceleratorQueueSlot(), count: batchCount * lanesPerBatch)
    contextStorage.withUnsafeMutableBufferPointer { contextSlots in
      programStorage.withUnsafeMutableBufferPointer { programSlots in
        batchStorage.withUnsafeMutableBufferPointer { batchSlots in
          workStorage.withUnsafeMutableBufferPointer { workSlots in
            queueStorage.withUnsafeMutableBufferPointer { queueSlots in
              guard var contexts = GpuContextRegistry(slots: contextSlots),
              let adapter = GpuAdapterFacts(
                adapter: 44, device: 55, slotEpoch: 77,
                supportedOperations: GpuOperationClass.render | GpuOperationClass.compute,
                capabilities: 0, replacing: false),
              let context = contexts.create(
                client: client, tree: tree, adapter: adapter,
                operations: GpuOperationClass.render | GpuOperationClass.compute),
              var programs = GpuProgramRegistry(slots: programSlots),
              let family = GpuAdapterFamily(adapter: adapter, family: 6, revision: 2, engines: 1),
              let program = programs.admit(
                context: context, family: family, evidence: programEvidence(),
                allocation: allocation, operation: GpuOperationClass.compute,
                client: client, tree: tree),
              let facts = GpuAcceleratorScheduleFacts(
                family: family, engine: 1,
                isolatesConcurrentWork: isolation,
                preservesExecutionState: preservation),
                var scheduler = GpuAcceleratorScheduler(
                  batches: batchSlots, items: workSlots, queues: queueSlots, facts: facts)
              else {
                XCTFail("accelerator scheduler fixture rejected")
                return
              }
              body(
                &scheduler, &contexts, &programs, &client, &tree, adapter, context,
                program, &allocation)
            }
          }
        }
      }
    }
  }
}

final class GpuAcceleratorTests: XCTestCase {
  private func entitlement(_ member: ProcessKey) -> (ProcessKey, UInt64) -> Bool {
    { process, operation in
      process == member && operation == GpuOperationClass.compute
    }
  }

  func testWorkProofAndBatchFormationValidateOwnershipExactly() {
    withAcceleratorScheduler(isolation: false) {
      scheduler, contexts, programs, client, tree, adapter, context, program, allocation in
      guard let first = acceleratorWork(
        context: context, program: program, allocation: allocation.id, queue: 11, sequence: 1),
        let second = acceleratorWork(
          context: context, program: program, allocation: allocation.id, queue: 12, sequence: 1)
      else { return XCTFail("valid work proofs rejected") }
      XCTAssertNil(
        GpuAcceleratorWorkProof(
          process: context.process, context: 0, device: context.device,
          slotEpoch: context.slotEpoch, queue: 9, sequence: 1,
          operation: GpuOperationClass.compute, queueAllocation: allocation.id,
          priority: .default, program: program),
        "a zero context entered accelerator batching")
      XCTAssertNil(
        GpuAcceleratorWorkProof(
          process: context.process, context: context.context, device: context.device,
          slotEpoch: context.slotEpoch, queue: 9, sequence: 1,
          operation: GpuOperationClass.render, queueAllocation: allocation.id,
          priority: .default, program: program),
        "a compute program was paired with render queue authority")
      XCTAssertNil(
        GpuAcceleratorWorkProof(
          process: context.process, context: context.context, device: context.device,
          slotEpoch: context.slotEpoch + 1, queue: 9, sequence: 1,
          operation: GpuOperationClass.compute, queueAllocation: allocation.id,
          priority: .default, program: program),
        "a stale epoch was paired with a live program proof")

      let duplicate = [first, first]
      duplicate.withUnsafeBufferPointer { admissions in
        XCTAssertNil(
          scheduler.form(admissions, entitled: entitlement(client.member)),
          "two lanes of one serial queue entered one batch")
      }
      let closed = [first]
      closed.withUnsafeBufferPointer { admissions in
        XCTAssertNil(
          scheduler.form(admissions, entitled: { _, _ in false }),
          "batch formation kept creation-time entitlement authority")
      }

      guard let secondContext = contexts.create(
        client: client, tree: tree, adapter: adapter,
        operations: GpuOperationClass.render | GpuOperationClass.compute),
        let secondProgram = programs.admit(
          context: secondContext,
          family: GpuAdapterFamily(adapter: adapter, family: 6, revision: 2, engines: 1)!,
          evidence: programEvidence(), allocation: allocation,
          operation: GpuOperationClass.compute, client: client, tree: tree),
        let otherContextWork = acceleratorWork(
          context: secondContext, program: secondProgram,
          allocation: allocation.id, queue: 13, sequence: 1)
      else { return XCTFail("second context fixture rejected") }
      let mixed = [first, otherContextWork]
      mixed.withUnsafeBufferPointer { admissions in
        XCTAssertNil(
          scheduler.form(admissions, entitled: entitlement(client.member)),
          "mixed ownership batched without concurrent-work isolation")
      }
      let valid = [first, second]
      valid.withUnsafeBufferPointer { admissions in
        XCTAssertNotNil(
          scheduler.form(admissions, entitled: entitlement(client.member)),
          "single-ownership independent queues refused batching")
      }
      XCTAssertEqual(scheduler.liveBatchCount, 1)
    }
  }

  func testMixedOwnershipBatchingUsesTrustedIsolationEvidence() {
    withAcceleratorScheduler(isolation: true) {
      scheduler, contexts, programs, client, tree, adapter, context, program, allocation in
      guard let secondContext = contexts.create(
        client: client, tree: tree, adapter: adapter,
        operations: GpuOperationClass.render | GpuOperationClass.compute),
        let secondProgram = programs.admit(
          context: secondContext,
          family: GpuAdapterFamily(adapter: adapter, family: 6, revision: 2, engines: 1)!,
          evidence: programEvidence(digest: .init(5, 6, 7, 8)),
          allocation: allocation,
          operation: GpuOperationClass.compute, client: client, tree: tree),
        let first = acceleratorWork(
          context: context, program: program, allocation: allocation.id, queue: 21, sequence: 1),
        let second = acceleratorWork(
          context: secondContext, program: secondProgram,
          allocation: allocation.id, queue: 22, sequence: 1)
      else { return XCTFail("mixed ownership fixture rejected") }
      let admissions = [first, second]
      admissions.withUnsafeBufferPointer { buffer in
        XCTAssertNotNil(
          scheduler.form(buffer, entitled: entitlement(client.member)),
          "hardware-isolated mixed ownership refused")
      }
    }
  }

  func testQueueSequenceOrderingIsEnforcedAcrossLiveBatches() {
    withAcceleratorScheduler(batchCount: 2) {
      scheduler, _, _, client, _, _, context, program, allocation in
      func work(_ sequence: UInt64) -> GpuAcceleratorWorkProof? {
        acceleratorWork(
          context: context, program: program, allocation: allocation.id,
          queue: 91, sequence: sequence)
      }
      guard let second = work(2), let first = work(1), let third = work(3)
      else { return XCTFail("ordered work fixture rejected") }
      XCTAssertEqual(scheduler.liveQueueCount, 0)
      let secondAdmissions = [second]
      let secondBatch = secondAdmissions.withUnsafeBufferPointer {
        scheduler.form($0, entitled: entitlement(client.member))
      }
      guard let secondBatch else { return XCTFail("initial queue head rejected") }
      XCTAssertEqual(scheduler.liveQueueCount, 1)
      let regressed = [first]
      regressed.withUnsafeBufferPointer {
        XCTAssertNil(
          scheduler.form($0, entitled: entitlement(client.member)),
          "an older queue sequence entered a younger live batch")
      }
      let duplicate = [second]
      duplicate.withUnsafeBufferPointer {
        XCTAssertNil(
          scheduler.form($0, entitled: entitlement(client.member)),
          "a duplicate queue sequence entered accelerator scheduling")
      }
      let thirdAdmissions = [third]
      let thirdBatch = thirdAdmissions.withUnsafeBufferPointer {
        scheduler.form($0, entitled: entitlement(client.member))
      }
      guard let thirdBatch else { return XCTFail("monotonic queue admission rejected") }
      XCTAssertEqual(scheduler.liveQueueCount, 1)
      XCTAssertTrue(scheduler.execute(secondBatch))
      XCTAssertEqual(
        scheduler.complete(
          batch: secondBatch, evidence: acceleratorEvidence(context: context, queue: 91, sequence: 2), terminal: .finished,
          publish: { _ in }),
        .published)
      XCTAssertTrue(scheduler.retire(secondBatch, referencesDrained: { true }))
      XCTAssertEqual(
        scheduler.liveQueueCount, 1,
        "retiring the older lane dropped ordering state still needed by the younger lane")
      regressed.withUnsafeBufferPointer {
        XCTAssertNil(
          scheduler.form($0, entitled: entitlement(client.member)),
          "ordering state disappeared before every younger lane retired")
      }
      XCTAssertTrue(scheduler.execute(thirdBatch))
      XCTAssertEqual(
        scheduler.complete(
          batch: thirdBatch, evidence: acceleratorEvidence(context: context, queue: 91, sequence: 3), terminal: .finished,
          publish: { _ in }),
        .published)
      XCTAssertTrue(scheduler.retire(thirdBatch, referencesDrained: { true }))
      XCTAssertEqual(scheduler.liveQueueCount, 0)
      XCTAssertEqual(scheduler.liveBatchCount, 0)
    }
  }

  func testEqualQueueNumbersInDifferentContextsRemainDistinctCompletionIdentities() {
    withAcceleratorScheduler(lanesPerBatch: 4) {
      scheduler, contexts, programs, client, tree, adapter, firstContext, program, allocation in
      guard let secondContext = contexts.create(
        client: client, tree: tree, adapter: adapter,
        operations: GpuOperationClass.render | GpuOperationClass.compute),
        let secondFamily = GpuAdapterFamily(
          adapter: adapter, family: 6, revision: 2, engines: 1),
        let secondProgram = programs.admit(
          context: secondContext, family: secondFamily,
          evidence: programEvidence(), allocation: allocation,
          operation: GpuOperationClass.compute, client: client, tree: tree),
        let first = acceleratorWork(
          context: firstContext, program: program, allocation: allocation.id,
          queue: 88, sequence: 1),
        let second = acceleratorWork(
          context: secondContext, program: secondProgram, allocation: allocation.id,
          queue: 88, sequence: 1)
      else { return XCTFail("same-numbered queues in different contexts rejected") }
      let admissions = [first, second]
      guard let batch = admissions.withUnsafeBufferPointer({
        scheduler.form($0, entitled: entitlement(client.member))
      }) else { return XCTFail("distinct contexts were conflated as one queue") }
      XCTAssertTrue(scheduler.execute(batch))
      var events: [GpuAcceleratorWorkEvent] = []
      XCTAssertEqual(
        scheduler.complete(
          batch: batch,
          evidence: acceleratorEvidence(context: firstContext, queue: 88, sequence: 1),
          terminal: .finished, publish: { events.append($0) }),
        .published)
      XCTAssertEqual(events.count, 1)
      XCTAssertEqual(events[0].context, firstContext.context)
      XCTAssertNotEqual(events[0].context, secondContext.context)
      XCTAssertEqual(
        scheduler.complete(
          batch: batch,
          evidence: acceleratorEvidence(context: secondContext, queue: 88, sequence: 1),
          terminal: .finished, publish: { events.append($0) }),
        .published,
        "the same queue number in another context did not retain its own lane")
      XCTAssertEqual(events.count, 2)
      XCTAssertEqual(events[1].context, secondContext.context)
      XCTAssertEqual(
        scheduler.complete(
          batch: batch,
          evidence: acceleratorEvidence(context: firstContext, queue: 88, sequence: 1),
          terminal: .finished, publish: { events.append($0) }),
        .notExecuting,
        "stale completion evidence reached a drained batch as execution evidence")
      XCTAssertEqual(events.count, 2)
    }
  }

  func testExecutionOrderCompletionOwnershipAndRetirementAreExact() {
    withAcceleratorScheduler {
      scheduler, _, _, client, _, _, context, program, allocation in
      guard let first = acceleratorWork(
        context: context, program: program, allocation: allocation.id, queue: 31, sequence: 1),
        let second = acceleratorWork(
          context: context, program: program, allocation: allocation.id, queue: 32, sequence: 1)
      else { return XCTFail("valid work rejected") }
      let firstAdmissions = [first]
      let secondAdmissions = [second]
      let firstBatch = firstAdmissions.withUnsafeBufferPointer {
        scheduler.form($0, entitled: entitlement(client.member))
      }
      let secondBatch = secondAdmissions.withUnsafeBufferPointer {
        scheduler.form($0, entitled: entitlement(client.member))
      }
      guard let firstBatch, let secondBatch else { return XCTFail("valid batches rejected") }
      XCTAssertFalse(scheduler.execute(secondBatch), "a younger batch overtook the oldest formed batch")
      XCTAssertTrue(scheduler.execute(firstBatch))
      XCTAssertFalse(scheduler.execute(secondBatch), "two batches executed on one engine at once")
      var events: [GpuAcceleratorWorkEvent] = []
      XCTAssertEqual(
        scheduler.complete(
          batch: firstBatch, evidence: acceleratorEvidence(context: context, queue: 31, sequence: 1), terminal: .finished,
          publish: { events.append($0) }),
        .published)
      XCTAssertEqual(events.count, 1)
      XCTAssertEqual(events[0].process, context.process)
      XCTAssertEqual(events[0].context, context.context)
      XCTAssertEqual(events[0].queue, 31)
      XCTAssertEqual(events[0].sequence, 1)
      XCTAssertEqual(events[0].program, program.program)
      XCTAssertEqual(events[0].terminal, .finished)
      XCTAssertEqual(scheduler.state(of: firstBatch), .drained)
      XCTAssertTrue(scheduler.execute(secondBatch), "completed execution did not release the engine")
      XCTAssertEqual(
        scheduler.complete(
          batch: secondBatch, evidence: acceleratorEvidence(context: context, queue: 32, sequence: 1), terminal: .finished,
          publish: { events.append($0) }),
        .published)
      XCTAssertEqual(events.count, 2)
      var invalidRetirePolls = 0
      let malformedRetire = scheduler.retire(0) {
        invalidRetirePolls += 1
        return true
      }
      let staleRetire = scheduler.retire(firstBatch &+ (1 << 12)) {
        invalidRetirePolls += 1
        return true
      }
      XCTAssertEqual(
        [invalidRetirePolls, malformedRetire ? 1 : 0, staleRetire ? 1 : 0], [0, 0, 0],
        "drain evidence was polled before a batch was exact drained retirement state")
      XCTAssertFalse(scheduler.retire(firstBatch, referencesDrained: { false }))
      XCTAssertTrue(scheduler.retire(firstBatch, referencesDrained: { true }))
      XCTAssertTrue(scheduler.retire(secondBatch, referencesDrained: { true }))
      XCTAssertEqual(scheduler.liveBatchCount, 0)
      XCTAssertNil(scheduler.state(of: firstBatch), "a retired generation still resolved")
    }
  }

  func testInvalidCompletionFaultsAndResetFailureKeepsExactOwnership() {
    withAcceleratorScheduler {
      scheduler, _, _, client, _, _, context, program, allocation in
      guard let first = acceleratorWork(
        context: context, program: program, allocation: allocation.id, queue: 41, sequence: 1),
        let second = acceleratorWork(
          context: context, program: program, allocation: allocation.id, queue: 42, sequence: 1)
      else { return XCTFail("valid work rejected") }
      let admissions = [first, second]
      let batch = admissions.withUnsafeBufferPointer {
        scheduler.form($0, entitled: entitlement(client.member))
      }
      guard let batch, scheduler.execute(batch) else { return XCTFail("batch execution rejected") }
      var events: [GpuAcceleratorWorkEvent] = []
      XCTAssertEqual(
        scheduler.complete(
          batch: batch, evidence: acceleratorEvidence(context: context, queue: 99, sequence: 1), terminal: .finished,
          publish: { events.append($0) }),
        .invalid)
      XCTAssertTrue(events.isEmpty, "unattributed completion became timeline evidence")
      XCTAssertEqual(
        scheduler.complete(
          batch: batch, evidence: acceleratorEvidence(context: context, queue: 41, sequence: 1), terminal: .finished,
          publish: { events.append($0) }),
        .faulted, "a faulted batch accepted later firmware evidence")
      let drained = scheduler.drainForReset(batch) { events.append($0) }
      XCTAssertEqual(drained, 2)
      XCTAssertEqual(events.map { $0.queue }.sorted(), [41, 42])
      XCTAssertTrue(events.allSatisfy { $0.terminal == .failed })
      XCTAssertTrue(events.allSatisfy { $0.process == context.process && $0.context == context.context })
      XCTAssertEqual(scheduler.liveBatchCount, 1, "reset failure bypassed drain-gated retirement")
      XCTAssertTrue(scheduler.retire(batch, referencesDrained: { true }))
      XCTAssertEqual(scheduler.liveBatchCount, 0)
    }
  }

  func testPowerTransitionRequiresDrainOrExactExecutionPreservation() {
    withAcceleratorScheduler(preservation: false) {
      scheduler, _, _, client, _, _, context, program, allocation in
      guard let work = acceleratorWork(
        context: context, program: program, allocation: allocation.id, queue: 51, sequence: 1)
      else { return XCTFail("valid work rejected") }
      let admissions = [work]
      let batch = admissions.withUnsafeBufferPointer {
        scheduler.form($0, entitled: entitlement(client.member))
      }
      guard let batch, scheduler.execute(batch) else { return XCTFail("execution rejected") }
      XCTAssertTrue(scheduler.beginQuiesce())
      XCTAssertFalse(
        scheduler.finishQuiesce(target: .suspended, executionStatePreserved: true),
        "power suspended live execution without exact preservation capability")
      var events = 0
      XCTAssertEqual(
        scheduler.complete(
          batch: batch, evidence: acceleratorEvidence(context: context, queue: 51, sequence: 1), terminal: .finished,
          publish: { _ in events += 1 }),
        .published, "quiescing stopped already executing completion")
      XCTAssertTrue(
        scheduler.finishQuiesce(target: .off, executionStatePreserved: false),
        "drained execution blocked a power transition")
      XCTAssertEqual(scheduler.power, .off)
      XCTAssertTrue(scheduler.resume(slotEpoch: 77))
      XCTAssertEqual(events, 1)
    }
  }

  func testPreservedExecutionSuspendsAndResumesInTheSameEpochOnly() {
    withAcceleratorScheduler(preservation: true) {
      scheduler, _, _, client, _, _, context, program, allocation in
      guard let work = acceleratorWork(
        context: context, program: program, allocation: allocation.id, queue: 61, sequence: 1)
      else { return XCTFail("valid work rejected") }
      let admissions = [work]
      let batch = admissions.withUnsafeBufferPointer {
        scheduler.form($0, entitled: entitlement(client.member))
      }
      guard let batch, scheduler.execute(batch) else { return XCTFail("execution rejected") }
      XCTAssertTrue(scheduler.beginQuiesce())
      XCTAssertFalse(
        scheduler.finishQuiesce(target: .off, executionStatePreserved: true),
        "preserved execution state is never live across power removal")
      XCTAssertTrue(scheduler.finishQuiesce(target: .suspended, executionStatePreserved: true))
      XCTAssertEqual(scheduler.state(of: batch), .suspended)
      var events = 0
      XCTAssertEqual(
        scheduler.complete(
          batch: batch, evidence: acceleratorEvidence(context: context, queue: 61, sequence: 1), terminal: .finished,
          publish: { _ in events += 1 }),
        .notExecuting, "a powered-down lane produced completion evidence")
      XCTAssertFalse(scheduler.resume(slotEpoch: 78), "power resumed across a device epoch")
      XCTAssertTrue(scheduler.resume(slotEpoch: 77))
      XCTAssertEqual(
        scheduler.complete(
          batch: batch, evidence: acceleratorEvidence(context: context, queue: 61, sequence: 1), terminal: .finished,
          publish: { _ in events += 1 }),
        .published)
      XCTAssertEqual(events, 1)
    }
  }

  func testPowerLossFailureOrderFollowsQueueOwnershipNotSlotRecycling() {
    withAcceleratorScheduler(batchCount: 3) {
      scheduler, _, _, client, _, _, context, program, allocation in
      func work(_ queue: UInt64, _ sequence: UInt64) -> GpuAcceleratorWorkProof? {
        acceleratorWork(
          context: context, program: program, allocation: allocation.id,
          queue: queue, sequence: sequence)
      }
      guard let warmOne = work(90, 1), let warmTwo = work(91, 1)
      else { return XCTFail("warm work rejected") }
      let warmOneAdmissions = [warmOne]
      let warmTwoAdmissions = [warmTwo]
      let warmOneBatch = warmOneAdmissions.withUnsafeBufferPointer {
        scheduler.form($0, entitled: entitlement(client.member))
      }
      let warmTwoBatch = warmTwoAdmissions.withUnsafeBufferPointer {
        scheduler.form($0, entitled: entitlement(client.member))
      }
      guard let warmOneBatch, let warmTwoBatch
      else { return XCTFail("warm batch formation rejected") }
      XCTAssertTrue(scheduler.execute(warmOneBatch))
      XCTAssertEqual(
        scheduler.complete(
          batch: warmOneBatch, evidence: acceleratorEvidence(context: context, queue: 90, sequence: 1), terminal: .finished,
          publish: { _ in }),
        .published)
      XCTAssertTrue(scheduler.execute(warmTwoBatch))
      XCTAssertEqual(
        scheduler.complete(
          batch: warmTwoBatch, evidence: acceleratorEvidence(context: context, queue: 91, sequence: 1), terminal: .finished,
          publish: { _ in }),
        .published)
      XCTAssertTrue(scheduler.retire(warmOneBatch, referencesDrained: { true }))
      XCTAssertTrue(scheduler.retire(warmTwoBatch, referencesDrained: { true }))

      guard let earlier = work(92, 1), let later = work(92, 2)
      else { return XCTFail("owned work rejected") }
      let earlierAdmissions = [earlier]
      let laterAdmissions = [later]
      let earlierBatch = earlierAdmissions.withUnsafeBufferPointer {
        scheduler.form($0, entitled: entitlement(client.member))
      }
      let laterBatch = laterAdmissions.withUnsafeBufferPointer {
        scheduler.form($0, entitled: entitlement(client.member))
      }
      guard let earlierBatch, let laterBatch
      else { return XCTFail("owned batch formation rejected") }
      XCTAssertNotEqual(earlierBatch, laterBatch)
      var events: [GpuAcceleratorWorkEvent] = []
      XCTAssertEqual(scheduler.powerLost { events.append($0) }, 2)
      XCTAssertEqual(events.count, 2)
      XCTAssertEqual(events[0].queue, 92)
      XCTAssertEqual(events[0].sequence, 1)
      XCTAssertEqual(events[1].queue, 92)
      XCTAssertEqual(events[1].sequence, 2)
      XCTAssertTrue(events.allSatisfy { $0.terminal == .failed })
    }
  }

  func testPowerLossFailsEveryUnfinishedLaneExactlyOnce() {
    withAcceleratorScheduler {
      scheduler, _, _, client, _, _, context, program, allocation in
      guard let first = acceleratorWork(
        context: context, program: program, allocation: allocation.id, queue: 71, sequence: 1),
        let second = acceleratorWork(
          context: context, program: program, allocation: allocation.id, queue: 72, sequence: 1),
        let third = acceleratorWork(
          context: context, program: program, allocation: allocation.id, queue: 73, sequence: 1)
      else { return XCTFail("valid work rejected") }
      let firstAdmissions = [first, second]
      let secondAdmissions = [third]
      let firstBatch = firstAdmissions.withUnsafeBufferPointer {
        scheduler.form($0, entitled: entitlement(client.member))
      }
      let secondBatch = secondAdmissions.withUnsafeBufferPointer {
        scheduler.form($0, entitled: entitlement(client.member))
      }
      guard let firstBatch, let secondBatch, scheduler.execute(firstBatch)
      else { return XCTFail("batch fixture rejected") }
      XCTAssertNotEqual(firstBatch, secondBatch)
      var events: [GpuAcceleratorWorkEvent] = []
      XCTAssertEqual(
        scheduler.complete(
          batch: firstBatch, evidence: acceleratorEvidence(context: context, queue: 71, sequence: 1), terminal: .finished,
          publish: { events.append($0) }),
        .published)
      XCTAssertEqual(scheduler.powerLost { events.append($0) }, 2)
      XCTAssertEqual(events.count, 3)
      XCTAssertEqual(events.map { $0.queue }.sorted(), [71, 72, 73])
      XCTAssertEqual(events.filter { $0.terminal == .finished }.map { $0.queue }, [71])
      XCTAssertEqual(events.filter { $0.terminal == .failed }.map { $0.queue }.sorted(), [72, 73])
      XCTAssertTrue(events.allSatisfy { $0.process == context.process })
      XCTAssertEqual(scheduler.liveBatchCount, 0)
      XCTAssertEqual(scheduler.power, .lost)
      XCTAssertEqual(scheduler.powerLost { _ in XCTFail("power loss repeated ownership") }, 0)
      let again = [first]
      again.withUnsafeBufferPointer {
        XCTAssertNil(scheduler.form($0, entitled: entitlement(client.member)))
      }
    }
  }
}

final class GpuAcceleratorScaleBenchmarkTests: XCTestCase {
  private func queueOrderLifecycleTimes(width: Int, chunks: Int = 8, iterationsPerChunk: Int = 50)
    -> [UInt64]
  {
    var times: [UInt64] = []
    withAcceleratorScheduler(batchCount: 2, lanesPerBatch: width) {
      scheduler, _, _, client, _, _, context, program, allocation in
      var held: [GpuAcceleratorWorkProof] = []
      held.reserveCapacity(width)
      for queue in 1...UInt64(width) {
        guard let work = acceleratorWork(
          context: context, program: program, allocation: allocation.id,
          queue: queue, sequence: 1)
        else { return XCTFail("scale held work rejected") }
        held.append(work)
      }
      let heldBatch = held.withUnsafeBufferPointer {
        scheduler.form($0, entitled: { process, operation in
          process == client.member && operation == GpuOperationClass.compute
        })
      }
      guard let heldBatch, scheduler.execute(heldBatch)
      else { return XCTFail("scale held batch rejected") }
      for queue in 1...UInt64(width) {
        XCTAssertEqual(
          scheduler.complete(
            batch: heldBatch, evidence: acceleratorEvidence(context: context, queue: queue, sequence: 1), terminal: .finished,
            publish: { _ in }),
          .published)
      }
      XCTAssertEqual(scheduler.liveQueueCount, width)
      var sequence: UInt64 = 1
      for _ in 0..<chunks {
        let start = GpuAcceleratorScaleBenchmarkTests.nanoseconds()
        for _ in 0..<iterationsPerChunk {
          sequence += 1
          guard let work = acceleratorWork(
            context: context, program: program, allocation: allocation.id,
            queue: UInt64(width) + 1000, sequence: sequence)
          else { return XCTFail("scale probe work rejected") }
          let admissions = [work]
          guard let ticket = admissions.withUnsafeBufferPointer({
            scheduler.form($0, entitled: { process, operation in
              process == client.member && operation == GpuOperationClass.compute
            })
          }), scheduler.execute(ticket),
            scheduler.complete(
              batch: ticket,
              evidence: acceleratorEvidence(
                context: context, queue: UInt64(width) + 1000, sequence: sequence),
              terminal: .finished, publish: { _ in }) == .published,
            scheduler.retire(ticket, referencesDrained: { true })
          else { return XCTFail("scale probe lifecycle rejected") }
        }
        times.append(GpuAcceleratorScaleBenchmarkTests.nanoseconds() - start)
      }
      XCTAssertTrue(scheduler.retire(heldBatch, referencesDrained: { true }))
    }
    return times
  }

  private func powerLossNanoseconds(
    maximumLanes: Int, iterations: Int
  ) -> UInt64 {
    var total: UInt64 = 0
    var failures = 0
    withAcceleratorScheduler {
      _, _, _, client, _, adapter, context, program, allocation in
      guard let family = GpuAdapterFamily(
        adapter: adapter, family: 6, revision: 2, engines: 1),
        let facts = GpuAcceleratorScheduleFacts(
          family: family, engine: 1, isolatesConcurrentWork: true,
          preservesExecutionState: true),
        let work = acceleratorWork(
          context: context, program: program, allocation: allocation.id,
          queue: 301, sequence: 1)
      else { return XCTFail("power-loss scale work rejected") }
      for _ in 0..<iterations {
        var batchStorage = [GpuAcceleratorBatchSlot](
          repeating: GpuAcceleratorBatchSlot(), count: 1)
        var workStorage = [GpuAcceleratorWorkSlot](
          repeating: GpuAcceleratorWorkSlot(), count: maximumLanes)
        var queueStorage = [GpuAcceleratorQueueSlot](
          repeating: GpuAcceleratorQueueSlot(), count: maximumLanes)
        batchStorage.withUnsafeMutableBufferPointer { batchSlots in
          workStorage.withUnsafeMutableBufferPointer { workSlots in
            queueStorage.withUnsafeMutableBufferPointer { queueSlots in
              guard var isolated = GpuAcceleratorScheduler(
                batches: batchSlots, items: workSlots, queues: queueSlots,
                facts: facts)
              else {
                failures &+= 1
                return
              }
              let admissions = [work]
              guard admissions.withUnsafeBufferPointer({
                isolated.form($0, entitled: { process, operation in
                  process == client.member && operation == GpuOperationClass.compute
                })
              }) != nil
              else {
                failures &+= 1
                return
              }
              let start = Self.nanoseconds()
              let published = isolated.powerLost { _ in }
              total &+= Self.nanoseconds() - start
              if published != 1 { failures &+= 1 }
            }
          }
        }
      }
    }
    XCTAssertEqual(failures, 0)
    return total
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  func testBatchLifecycleCostDoesNotGrowWithRetiredHistory() {
    withAcceleratorScheduler(batchCount: 4, lanesPerBatch: 4) {
      scheduler, _, _, client, _, _, context, program, allocation in
      let member = client.member
      let iterations = 10000
      let batch = 500
      var times: [UInt64] = []
      var failures = 0
      var sequence: UInt64 = 0
      var start = GpuAcceleratorScaleBenchmarkTests.nanoseconds()
      for iteration in 0..<iterations {
        sequence += 1
        guard let work = acceleratorWork(
          context: context, program: program, allocation: allocation.id,
          queue: 81, sequence: sequence)
        else {
          failures &+= 1
          continue
        }
        let admissions = [work]
        guard let ticket = admissions.withUnsafeBufferPointer({
          scheduler.form($0, entitled: { process, operation in
            process == member && operation == GpuOperationClass.compute
          })
        }), scheduler.execute(ticket),
          scheduler.complete(
            batch: ticket, evidence: acceleratorEvidence(context: context, queue: 81, sequence: sequence), terminal: .finished,
            publish: { _ in }) == .published,
          scheduler.retire(ticket, referencesDrained: { true })
        else {
          failures &+= 1
          continue
        }
        if (iteration + 1) % batch == 0 {
          let end = GpuAcceleratorScaleBenchmarkTests.nanoseconds()
          times.append(end - start)
          start = end
        }
      }
      XCTAssertEqual(failures, 0)
      XCTAssertEqual(times.count, iterations / batch)
      let half = times.count / 2
      guard let first = times[1..<half].min(), let second = times[half...].min() else {
        return XCTFail("benchmark batches missing")
      }
      print("gpu accelerator batch lifecycle: \(Double(second) / Double(batch)) ns per operation")
      print("gpu accelerator batch lifecycle times (ns per \(batch)): \(times)")
      XCTAssertLessThanOrEqual(
        second, first * 3,
        "accelerator batch minimum cost grew from \(first) to \(second) over \(iterations) retired batches")
      XCTAssertLessThan(Double(second) / Double(batch), 200_000)
    }
  }

  func testQueueOrderingCostDoesNotGrowLinearlyWithLiveQueues() {
    let small = queueOrderLifecycleTimes(width: 64)
    let large = queueOrderLifecycleTimes(width: 1024)
    XCTAssertEqual(small.count, 8)
    XCTAssertEqual(large.count, 8)
    guard let smallMinimum = small.min(), let largeMinimum = large.min()
    else { return XCTFail("queue-ordering benchmark batches missing") }
    print(
      "gpu accelerator queue ordering: 64 live queues \(smallMinimum) ns/chunk, "
        + "1024 live queues \(largeMinimum) ns/chunk")
    print("gpu accelerator queue ordering times: small \(small), large \(large)")
    XCTAssertLessThanOrEqual(
      largeMinimum, smallMinimum * 5,
      "queue ordering cost grew from \(smallMinimum) at 64 live queues "
        + "to \(largeMinimum) at 1024")
  }

  func testPowerLossCostDoesNotGrowWithMaximumBatchWidth() {
    let iterations = 200
    let small = powerLossNanoseconds(maximumLanes: 64, iterations: iterations)
    let large = powerLossNanoseconds(maximumLanes: 1024, iterations: iterations)
    print(
      "gpu accelerator power loss: 64 lanes \(small) ns total, "
        + "1024 lanes \(large) ns total over \(iterations) one-lane losses")
    XCTAssertLessThanOrEqual(
      large, small * 5,
      "power-loss cost grew from \(small) to \(large) when only fixed batch width changed")
  }
}
