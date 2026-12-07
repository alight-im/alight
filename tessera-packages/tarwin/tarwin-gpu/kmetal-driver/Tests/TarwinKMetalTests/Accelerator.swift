import TarwinKMetal
import XCTest

private func acceleratorProgram(
  operation: UInt64 = KMetalOperation.compute,
  engine: UInt64 = 1,
  digest: KMetalProgramDigest = KMetalProgramDigest(1, 2, 3, 4),
  bytes: UInt64 = 512
) -> KMetalProgramDescription {
  KMetalProgramDescription(
    binding: 71, address: 0x40_0000, offset: 0, bytes: bytes,
    operation: operation, engine: engine, digest: digest,
    debugInformation: false)
}

private func acceleratorPublication(
  queue: KMetalCommandQueue,
  serial: UInt64,
  process: UInt64 = 5,
  context: UInt64 = 44,
  epoch: UInt64 = 7,
  adapter: UInt64 = 31,
  engine: UInt64 = 1,
  operations: UInt64 = KMetalOperation.compute,
  ticket: UInt64? = nil
) -> KMetalExecutionPublication {
  KMetalExecutionPublication(
    ticket: ticket ?? (10_000 + serial), queue: queue, queueSerial: serial,
    process: process, context: context, epoch: epoch, adapter: adapter,
    engine: engine, operations: operations, commandCount: 1,
    deadline: 0, workInterval: 0)
}

private func acceleratorEvidence(
  _ work: KMetalAcceleratorWork
) -> KMetalAcceleratorCompletionEvidence {
  let publication = work.publication
  return KMetalAcceleratorCompletionEvidence(
    process: publication.process, context: publication.context,
    queue: publication.queue, queueSerial: publication.queueSerial)
}

private func withAcceleratorScheduler(
  isolation: Bool = true,
  preservation: Bool = false,
  batchCount: Int = 4,
  lanesPerBatch: Int = 4,
  _ body: (
    inout KMetalAcceleratorScheduler, inout KMetalCommandQueueTable,
    borrowing KMetalContext, KMetalCommandQueue, KMetalCommandQueue
  ) -> Void
) {
  var batchSlots = [KMetalAcceleratorBatchSlot](
    repeating: KMetalAcceleratorBatchSlot(), count: batchCount)
  var laneSlots = [KMetalAcceleratorLaneSlot](
    repeating: KMetalAcceleratorLaneSlot(), count: batchCount * lanesPerBatch)
  var acceleratorQueues = [KMetalAcceleratorQueueSlot](
    repeating: KMetalAcceleratorQueueSlot(), count: 8)
  var queueSlots = [KMetalCommandQueueSlot](repeating: KMetalCommandQueueSlot(), count: 8)
  batchSlots.withUnsafeMutableBufferPointer { batches in
    laneSlots.withUnsafeMutableBufferPointer { lanes in
      acceleratorQueues.withUnsafeMutableBufferPointer { ordering in
        queueSlots.withUnsafeMutableBufferPointer { queueSlots in
          guard
            let facts = KMetalAcceleratorFacts(
              adapter: 31, engine: 1, epoch: 7,
              isolatesConcurrentWork: isolation,
              preservesExecutionState: preservation),
            var scheduler = KMetalAcceleratorScheduler(
              batches: batches, lanes: lanes, queues: ordering,
              lanesPerBatch: lanesPerBatch, facts: facts),
            var queues = KMetalCommandQueueTable(
              slots: queueSlots, adapter: 31, admissionEpoch: 7001,
              realtimeCapacity: 8, lowLatencyPresentationCapacity: 8),
            let context = KMetalContext(
              process: 5, adapter: 31, id: 44, epoch: 7,
              operations: KMetalOperation.compute),
            let firstQueue = queues.create(
              context: context, engine: 1, operations: KMetalOperation.compute,
              priority: .default, realtimeAuthority: false),
            let secondQueue = queues.create(
              context: context, engine: 1, operations: KMetalOperation.compute,
              priority: .default, realtimeAuthority: false)
          else { return XCTFail("accelerator scheduler fixture refused") }
          body(&scheduler, &queues, context, firstQueue, secondQueue)
        }
      }
    }
  }
}

/// Firmware batching for NPUs and other accelerators (Tarwin.md section
/// 22.11): exact ownership isolation, serial queue ordering, power lifecycle
/// and scale behavior.
final class KMetalAcceleratorTests: XCTestCase {
  private func entitled(_ process: UInt64, _ operation: UInt64) -> Bool {
    process == 5 && operation == KMetalOperation.compute
  }

  func testWorkPairingRequiresOneVerifiedProgramOfTheSameEngineAndOperation() {
    withAcceleratorScheduler { scheduler, queues, context, firstQueue, secondQueue in
      let publication = acceleratorPublication(queue: firstQueue, serial: 1)
      XCTAssertNil(KMetalAcceleratorWork(
        publication: publication,
        program: acceleratorProgram(operation: KMetalOperation.render)))
      XCTAssertNil(KMetalAcceleratorWork(
        publication: publication,
        program: acceleratorProgram(engine: 2)))
      XCTAssertNil(KMetalAcceleratorWork(
        publication: publication,
        program: acceleratorProgram(digest: KMetalProgramDigest(0, 0, 0, 0))))
      XCTAssertNil(KMetalAcceleratorWork(
        publication: acceleratorPublication(
          queue: firstQueue, serial: 1,
          operations: KMetalOperation.compute | KMetalOperation.render),
        program: acceleratorProgram()))
      XCTAssertNotNil(KMetalAcceleratorWork(
        publication: publication, program: acceleratorProgram()))
    }
  }

  func testMixedOwnershipBatchingUsesOnlyTrustedIsolationEvidence() {
    withAcceleratorScheduler(isolation: false) { scheduler, queues, context, firstQueue, secondQueue in
      guard
        let first = KMetalAcceleratorWork(
          publication: acceleratorPublication(queue: firstQueue, serial: 1),
          program: acceleratorProgram()),
        let foreignContext = KMetalAcceleratorWork(
          publication: acceleratorPublication(
            queue: secondQueue, serial: 1, context: 45, ticket: 20_001),
          program: acceleratorProgram(digest: KMetalProgramDigest(5, 6, 7, 8)))
      else { return XCTFail("work fixture refused") }
      [first, foreignContext].withUnsafeBufferPointer { admissions in
        XCTAssertNil(scheduler.form(admissions, entitled: entitled),
          "mixed ownership entered firmware batching without isolation evidence")
      }
      [first].withUnsafeBufferPointer { admissions in
        XCTAssertNotNil(scheduler.form(admissions, entitled: entitled))
      }
    }

    withAcceleratorScheduler(isolation: true) { scheduler, queues, context, firstQueue, secondQueue in
      guard
        let first = KMetalAcceleratorWork(
          publication: acceleratorPublication(queue: firstQueue, serial: 1),
          program: acceleratorProgram()),
        let foreignContext = KMetalAcceleratorWork(
          publication: acceleratorPublication(
            queue: secondQueue, serial: 1, context: 45, ticket: 20_001),
          program: acceleratorProgram(digest: KMetalProgramDigest(5, 6, 7, 8)))
      else { return XCTFail("work fixture refused") }
      [first, foreignContext].withUnsafeBufferPointer { admissions in
        XCTAssertNotNil(scheduler.form(admissions, entitled: { process, operation in
          (process == 5 || process == 5) && operation == KMetalOperation.compute
        }), "hardware-isolated mixed ownership was refused")
      }
    }
  }

  func testQueueOrderingAndDuplicateLanesAreEnforcedAcrossLiveBatches() {
    withAcceleratorScheduler { scheduler, queues, context, firstQueue, secondQueue in
      guard
        let first = KMetalAcceleratorWork(
          publication: acceleratorPublication(queue: firstQueue, serial: 1),
          program: acceleratorProgram()),
        let second = KMetalAcceleratorWork(
          publication: acceleratorPublication(queue: firstQueue, serial: 2, ticket: 10_002),
          program: acceleratorProgram()),
        let independent = KMetalAcceleratorWork(
          publication: acceleratorPublication(queue: secondQueue, serial: 1, ticket: 20_001),
          program: acceleratorProgram(digest: KMetalProgramDigest(5, 6, 7, 8)))
      else { return XCTFail("work fixture refused") }

      [first, first].withUnsafeBufferPointer { admissions in
        XCTAssertNil(scheduler.form(admissions, entitled: entitled),
          "two lanes of one serial queue entered one batch")
      }
      var firstBatch: UInt64?
      [first].withUnsafeBufferPointer { admissions in
        firstBatch = scheduler.form(admissions, entitled: entitled)
      }
      guard let firstBatch else { return XCTFail("first batch refused") }
      var secondBatch: UInt64?
      [second, independent].withUnsafeBufferPointer { admissions in
        secondBatch = scheduler.form(admissions, entitled: entitled)
      }
      guard let secondBatch else { return XCTFail("ordered second batch refused") }
      XCTAssertFalse(scheduler.execute(secondBatch), "a newer batch overtook the oldest formed batch")
      XCTAssertTrue(scheduler.execute(firstBatch))

      guard let regressed = KMetalAcceleratorWork(
        publication: acceleratorPublication(queue: firstQueue, serial: 1, ticket: 10_003),
        program: acceleratorProgram())
      else { return XCTFail("regressed fixture refused") }
      [regressed].withUnsafeBufferPointer { admissions in
        XCTAssertNil(scheduler.form(admissions, entitled: entitled),
          "a serial regression entered while earlier queue work remained live")
      }

      var events: [KMetalAcceleratorEvent] = []
      XCTAssertEqual(
        scheduler.complete(
          batch: firstBatch, evidence: acceleratorEvidence(first), terminal: .finished,
          publish: { events.append($0) }), .published)
      XCTAssertEqual(events.count, 1)
      XCTAssertEqual(events[0].terminal, .finished)
      XCTAssertTrue(scheduler.retire(firstBatch, referencesDrained: { true }))
      XCTAssertTrue(scheduler.execute(secondBatch), "retiring the older batch did not unblock formation order")
    }
  }

  func testCompletionEvidenceRequiresExactOwnershipAndFaultsRatherThanRetrying() {
    withAcceleratorScheduler { scheduler, queues, context, firstQueue, secondQueue in
      guard
        let first = KMetalAcceleratorWork(
          publication: acceleratorPublication(queue: firstQueue, serial: 1),
          program: acceleratorProgram()),
        let second = KMetalAcceleratorWork(
          publication: acceleratorPublication(queue: secondQueue, serial: 1, ticket: 20_001),
          program: acceleratorProgram(digest: KMetalProgramDigest(5, 6, 7, 8)))
      else { return XCTFail("work fixture refused") }
      var batch: UInt64?
      [first, second].withUnsafeBufferPointer { admissions in
        batch = scheduler.form(admissions, entitled: entitled)
      }
      guard let batch else { return XCTFail("batch refused") }
      XCTAssertEqual(
        scheduler.complete(
          batch: batch, evidence: acceleratorEvidence(first), terminal: .finished,
          publish: { _ in XCTFail("unexecuted work completed") }), .notExecuting)
      XCTAssertTrue(scheduler.execute(batch))

      var wrong = acceleratorEvidence(first)
      wrong = KMetalAcceleratorCompletionEvidence(
        process: wrong.process, context: wrong.context + 1,
        queue: wrong.queue, queueSerial: wrong.queueSerial)
      var events: [KMetalAcceleratorEvent] = []
      XCTAssertEqual(
        scheduler.complete(
          batch: batch, evidence: wrong, terminal: .finished,
          publish: { events.append($0) }), .invalid)
      XCTAssertEqual(
        scheduler.complete(
          batch: batch, evidence: acceleratorEvidence(first), terminal: .finished,
          publish: { events.append($0) }), .faulted)
      XCTAssertTrue(events.isEmpty, "foreign evidence was retried as completion")

      XCTAssertEqual(scheduler.drainForReset(batch, publish: { events.append($0) }), 2)
      XCTAssertEqual(Set(events.map(\.terminal)), [.faulted])
      XCTAssertEqual(events.map(\.publication.queueSerial).sorted(), [1, 1])
      var invalidRetirePolls = 0
      let malformedRetire = scheduler.retire(0) {
        invalidRetirePolls += 1
        return true
      }
      XCTAssertEqual(
        [invalidRetirePolls, malformedRetire ? 1 : 0], [0, 0],
        "drain evidence was polled for a malformed accelerator batch ticket")
      XCTAssertTrue(scheduler.retire(batch, referencesDrained: { false }) == false)
      XCTAssertTrue(scheduler.retire(batch, referencesDrained: { true }))
      XCTAssertNil(scheduler.state(of: batch))
    }
  }

  func testManagedPowerPreservesOrDrainsExecutionExactly() {
    withAcceleratorScheduler(preservation: false) { scheduler, queues, context, firstQueue, secondQueue in
      guard let work = KMetalAcceleratorWork(
        publication: acceleratorPublication(queue: firstQueue, serial: 1),
        program: acceleratorProgram())
      else { return XCTFail("work fixture refused") }
      var batch: UInt64?
      [work].withUnsafeBufferPointer { batch = scheduler.form($0, entitled: entitled) }
      guard let batch else { return XCTFail("batch refused") }
      XCTAssertTrue(scheduler.execute(batch))
      XCTAssertTrue(scheduler.beginQuiesce())
      XCTAssertFalse(scheduler.finishQuiesce(target: .suspended, executionStatePreserved: true),
        "firmware evidence cannot manufacture a hardware preservation capability")

      var events: [KMetalAcceleratorEvent] = []
      XCTAssertEqual(
        scheduler.complete(
          batch: batch, evidence: acceleratorEvidence(work), terminal: .finished,
          publish: { events.append($0) }), .published)
      XCTAssertTrue(scheduler.finishQuiesce(target: .off, executionStatePreserved: false),
        "fully drained execution blocked managed power removal")
      XCTAssertEqual(scheduler.power, .off)
      XCTAssertFalse(scheduler.resume(epoch: 8), "an epoch change was treated as power resumption")
      XCTAssertTrue(scheduler.resume(epoch: 7))
      XCTAssertTrue(scheduler.retire(batch, referencesDrained: { true }))
    }

    withAcceleratorScheduler(preservation: true) { scheduler, queues, context, firstQueue, secondQueue in
      guard let work = KMetalAcceleratorWork(
        publication: acceleratorPublication(queue: firstQueue, serial: 1),
        program: acceleratorProgram())
      else { return XCTFail("work fixture refused") }
      var batch: UInt64?
      [work].withUnsafeBufferPointer { batch = scheduler.form($0, entitled: entitled) }
      guard let batch else { return XCTFail("batch refused") }
      XCTAssertTrue(scheduler.execute(batch))
      XCTAssertTrue(scheduler.beginQuiesce())
      XCTAssertFalse(scheduler.finishQuiesce(target: .suspended, executionStatePreserved: false))
      XCTAssertFalse(scheduler.finishQuiesce(target: .off, executionStatePreserved: true),
        "preserved execution state is never live across power removal")
      XCTAssertTrue(scheduler.finishQuiesce(target: .suspended, executionStatePreserved: true))
      XCTAssertEqual(scheduler.state(of: batch), .suspended)
      XCTAssertEqual(
        scheduler.complete(
          batch: batch, evidence: acceleratorEvidence(work), terminal: .finished,
          publish: { _ in XCTFail("suspended execution completed") }), .notExecuting)
      XCTAssertTrue(scheduler.resume(epoch: 7))
      XCTAssertEqual(scheduler.state(of: batch), .executing)
    }
  }

  func testPowerLossFailsEveryLaneExactlyOnceInFormationOrder() {
    withAcceleratorScheduler(batchCount: 2, lanesPerBatch: 2) {
      scheduler, queues, context, firstQueue, secondQueue in
      guard
        let first = KMetalAcceleratorWork(
          publication: acceleratorPublication(queue: firstQueue, serial: 1),
          program: acceleratorProgram()),
        let second = KMetalAcceleratorWork(
          publication: acceleratorPublication(queue: secondQueue, serial: 1, ticket: 20_001),
          program: acceleratorProgram(digest: KMetalProgramDigest(5, 6, 7, 8)))
      else { return XCTFail("work fixture refused") }
      var active: UInt64?
      var formed: UInt64?
      [first].withUnsafeBufferPointer { active = scheduler.form($0, entitled: entitled) }
      [second].withUnsafeBufferPointer { formed = scheduler.form($0, entitled: entitled) }
      guard let active, let formed else { return XCTFail("batches refused") }
      XCTAssertTrue(scheduler.execute(active))
      var events: [KMetalAcceleratorEvent] = []
      XCTAssertEqual(scheduler.powerLost { events.append($0) }, 2)
      XCTAssertEqual(events.count, 2)
      XCTAssertEqual(events.map(\.batch), [active, formed])
      XCTAssertEqual(Set(events.map(\.terminal)), [.powerLost])
      XCTAssertEqual(scheduler.liveBatchCount, 0)
      XCTAssertEqual(scheduler.powerLost { _ in XCTFail("power loss repeated") }, 0)
      [first].withUnsafeBufferPointer { admissions in
        XCTAssertNil(scheduler.form(admissions, entitled: entitled),
          "the lost device epoch admitted replacement work")
      }
    }
  }
}

final class KMetalAcceleratorScaleBenchmarkTests: XCTestCase {
  func testBatchLifecycleCostDoesNotGrowWithRetiredHistory() {
    withAcceleratorScheduler(batchCount: 8, lanesPerBatch: 8) {
      scheduler, queues, context, firstQueue, secondQueue in
      var completed = 0
      flat(
        "kmetal accelerator form+execute+complete+retire",
        iterations: 40_000, batch: 4_000
      ) { iteration in
        let serial = UInt64(iteration + 1)
        guard let work = KMetalAcceleratorWork(
          publication: acceleratorPublication(
            queue: iteration % 2 == 0 ? firstQueue : secondQueue,
            serial: serial, ticket: 100_000 + UInt64(iteration)),
          program: acceleratorProgram())
        else { return false }
        var batch: UInt64?
        [work].withUnsafeBufferPointer { batch = scheduler.form($0, entitled: { _, _ in true }) }
        guard let batch, scheduler.execute(batch),
          scheduler.complete(
            batch: batch, evidence: acceleratorEvidence(work), terminal: .finished,
            publish: { _ in completed += 1 }) == .published,
          scheduler.retire(batch, referencesDrained: { true })
        else { return false }
        return true
      }
      XCTAssertEqual(completed, 40_000)
      XCTAssertEqual(scheduler.liveBatchCount, 0)
    }
  }
}
