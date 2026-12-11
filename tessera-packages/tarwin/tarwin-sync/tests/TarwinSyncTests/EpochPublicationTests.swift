import Dispatch
import Synchronization
import TarwinSync
import XCTest

/// Fixed retirement-node storage for publication tests. Values are one-based
/// indexes into the node slab, matching how a kernel owner maps a word-sized
/// table capability back to the storage that contains its intrusive link.
private final class PublicationNodes: @unchecked Sendable {
  private let nodes: [UnsafeMutablePointer<EpochRetired>]
  private let values: [UInt: UInt64]

  init(count: Int) {
    var allocated: [UnsafeMutablePointer<EpochRetired>] = []
    var values: [UInt: UInt64] = [:]
    for index in 0..<count {
      let node = UnsafeMutablePointer<EpochRetired>.allocate(capacity: 1)
      node.initialize(to: EpochRetired())
      allocated.append(node)
      values[UInt(bitPattern: node)] = UInt64(index + 1)
    }
    self.nodes = allocated
    self.values = values
  }

  deinit {
    for node in nodes {
      node.deinitialize(count: 1)
      node.deallocate()
    }
  }

  func node(for value: UInt64) -> UnsafeMutablePointer<EpochRetired>? {
    guard value > 0, value <= UInt64(nodes.count) else { return nil }
    return nodes[Int(value - 1)]
  }

  func value(for node: UnsafeMutablePointer<EpochRetired>) -> UInt64? {
    values[UInt(bitPattern: node)]
  }
}

/// Sendable host-test storage for handing a started writer thread back to
/// the test after a scripted in-gate publication edge starts it.
private final class PublicationThreadBox: @unchecked Sendable {
  private let lock = NSLock()
  private var thread: Thread?

  func store(_ value: Thread) {
    lock.lock()
    thread = value
    lock.unlock()
  }

  func load() -> Thread? {
    lock.lock()
    let value = thread
    lock.unlock()
    return value
  }
}

/// Sendable host-test storage for one contending writer result.
private final class PublicationResultBox: @unchecked Sendable {
  private let lock = NSLock()
  private var result: EpochPublicationResult?

  func store(_ value: EpochPublicationResult) {
    lock.lock()
    result = value
    lock.unlock()
  }

  func load() -> EpochPublicationResult? {
    lock.lock()
    let value = result
    lock.unlock()
    return value
  }
}

private final class EpochPublicationFixture: @unchecked Sendable {
  let slots = EpochSlots()
  let reclaimer: EpochReclaimer
  let publication: KernelEpochPublication
  let nodes: PublicationNodes

  init(nodeCount: Int, initial: UInt64 = 0) {
    reclaimer = EpochReclaimer(slots: slots.buffer)!
    publication = KernelEpochPublication(initial: initial)
    nodes = PublicationNodes(count: nodeCount)
  }

  func retirementNode(_ value: UInt64) -> UnsafeMutablePointer<EpochRetired>? {
    nodes.node(for: value)
  }

  func drain() -> [UInt64] {
    var drained: [UInt64] = []
    for _ in 0..<16 {
      _ = reclaimer.advance(limit: 1_024) { node in
        if let value = nodes.value(for: node) { drained.append(value) }
      }
      if reclaimer.outstandingCount == 0 { break }
    }
    return drained
  }
}

final class EpochPublicationTests: XCTestCase {
  func testInitialPublicationIsVisibleInsideEpochAndRetiresNothing() {
    let fixture = EpochPublicationFixture(nodeCount: 4)
    XCTAssertEqual(
      fixture.publication.publish(
        in: fixture.reclaimer, value: 1, retirementNode: fixture.retirementNode),
      .published(previous: 0))
    let observed = fixture.publication.withRead(in: fixture.reclaimer, slot: 2) { $0 }
    XCTAssertEqual(observed, 1)
    XCTAssertEqual(fixture.reclaimer.outstandingCount, 0)
  }

  func testReplacementRetiresExactPredecessorAfterEpochAdvance() {
    let fixture = EpochPublicationFixture(nodeCount: 4)
    _ = fixture.publication.publish(
      in: fixture.reclaimer, value: 1, retirementNode: fixture.retirementNode)
    XCTAssertEqual(
      fixture.publication.publish(
        in: fixture.reclaimer, value: 2, retirementNode: fixture.retirementNode),
      .published(previous: 1))
    XCTAssertEqual(fixture.reclaimer.outstandingCount, 1)
    XCTAssertEqual(fixture.drain(), [1])
    XCTAssertEqual(fixture.reclaimer.outstandingCount, 0)
  }

  /// A reader that entered before replacement may still hold the old word.
  /// The publication may retire the node immediately, but handback must wait
  /// until that exact read scope leaves; this is the §15.1 epoch contract.
  func testReplacedStorageIsNotHandedBackWhilePreReplacementReaderIsInside() {
    let fixture = EpochPublicationFixture(nodeCount: 4)
    _ = fixture.publication.publish(
      in: fixture.reclaimer, value: 1, retirementNode: fixture.retirementNode)
    let entered = DispatchSemaphore(value: 0)
    let leave = DispatchSemaphore(value: 0)
    let left = DispatchSemaphore(value: 0)
    let observed = Atomic<UInt64>(0)
    DispatchQueue.global().async {
      fixture.publication.withRead(in: fixture.reclaimer, slot: 3) { value in
        observed.store(value, ordering: .releasing)
        entered.signal()
        _ = leave.wait(timeout: .now() + 10)
      }
      left.signal()
    }
    XCTAssertEqual(entered.wait(timeout: .now() + 10), .success)
    XCTAssertEqual(observed.load(ordering: .acquiring), 1)
    _ = fixture.publication.publish(
      in: fixture.reclaimer, value: 2, retirementNode: fixture.retirementNode)
    var handedBack: [UInt64] = []
    _ = fixture.reclaimer.advance(limit: 4) { node in
      if let value = fixture.nodes.value(for: node) { handedBack.append(value) }
    }
    XCTAssertEqual(handedBack, [])
    leave.signal()
    XCTAssertEqual(left.wait(timeout: .now() + 10), .success)
    XCTAssertEqual(fixture.drain(), [1])
  }

  func testPublishingSameWordDoesNotRetireLiveStorage() {
    let fixture = EpochPublicationFixture(nodeCount: 4, initial: 1)
    XCTAssertEqual(
      fixture.publication.publish(
        in: fixture.reclaimer, value: 1, retirementNode: fixture.retirementNode),
      .unchanged)
    XCTAssertEqual(fixture.reclaimer.outstandingCount, 0)
    XCTAssertEqual(fixture.publication.diagnosticValue(), 1)
  }

  func testMissingRetirementNodeLeavesPublicationUnchanged() {
    let fixture = EpochPublicationFixture(nodeCount: 4, initial: 1)
    XCTAssertEqual(
      fixture.publication.publish(in: fixture.reclaimer, value: 2) { _ in nil },
      .retirementUnavailable)
    let observed = fixture.publication.withRead(in: fixture.reclaimer, slot: 1) { $0 }
    XCTAssertEqual(observed, 1)
    XCTAssertEqual(fixture.reclaimer.outstandingCount, 0)
  }

  func testConditionalPublicationUsesExactSerializedExpectation() {
    let fixture = EpochPublicationFixture(nodeCount: 4, initial: 1)
    XCTAssertEqual(
      fixture.publication.publishIfCurrent(
        in: fixture.reclaimer, expected: 2, value: 3,
        retirementNode: fixture.retirementNode),
      .notCurrent(current: 1))
    XCTAssertEqual(fixture.publication.diagnosticValue(), 1)
    XCTAssertEqual(
      fixture.publication.publishIfCurrent(
        in: fixture.reclaimer, expected: 1, value: 1,
        retirementNode: fixture.retirementNode),
      .unchanged)
    XCTAssertEqual(
      fixture.publication.publishIfCurrent(
        in: fixture.reclaimer, expected: 1, value: 3,
        retirementNode: fixture.retirementNode),
      .published(previous: 1))
    XCTAssertEqual(fixture.publication.diagnosticValue(), 3)
    XCTAssertEqual(fixture.drain(), [1])
  }

  /// Concurrent writers cannot lose a predecessor: every value except the
  /// final current value must have been retired exactly once. This is stronger
  /// than counting publications because a release-store race that republished
  /// or skipped a predecessor would corrupt the set relation.
  func testConcurrentWritersRetireEveryReplacedWordExactlyOnce() {
    let writers = 4
    let perWriter = 128
    let operations = writers * perWriter
    let fixture = EpochPublicationFixture(nodeCount: operations)
    let published = Atomic<Int>(0)

    DispatchQueue.concurrentPerform(iterations: writers) { writer in
      for local in 0..<perWriter {
        let value = UInt64(writer * perWriter + local + 1)
        if case .published = fixture.publication.publish(
          in: fixture.reclaimer, value: value, retirementNode: fixture.retirementNode)
        {
          published.wrappingAdd(1, ordering: .relaxed)
        }
      }
    }

    XCTAssertEqual(published.load(ordering: .relaxed), operations)
    let final = fixture.publication.diagnosticValue()
    let retired = fixture.drain()
    XCTAssertEqual(retired.count, operations - 1)
    XCTAssertEqual(Set(retired).count, operations - 1)
    XCTAssertFalse(retired.contains(final))
    XCTAssertEqual(
      Set(retired).union([final]),
      Set(UInt64(1)...UInt64(operations)))
  }

  /// Interrupt-safe publication masks the writer edge and the subsequent
  /// retirement edge independently. Neither edge drops or reuses the caller's
  /// architecture token, and the exact predecessor still reaches reclaimer
  /// ownership once.
  func testInterruptPublicationMasksWriterAndRetirementEdgesExactly() {
    let fixture = EpochPublicationFixture(nodeCount: 4, initial: 1)
    var events: [String] = []
    var token: UInt64 = 40
    let mask: () -> UInt64 = {
      token += 1
      events.append("mask:\(token)")
      return token
    }
    let restore: (UInt64) -> Void = { events.append("restore:\($0)") }

    XCTAssertEqual(
      fixture.publication.publishInterrupts(
        in: fixture.reclaimer,
        value: 2,
        mask: mask,
        restore: restore,
        retirementNode: fixture.retirementNode),
      .published(previous: 1))
    XCTAssertEqual(events, ["mask:41", "restore:41", "mask:42", "restore:42"])
    XCTAssertEqual(fixture.drain(), [1])

    events.removeAll()
    XCTAssertEqual(
      fixture.publication.publishIfCurrentInterrupts(
        in: fixture.reclaimer,
        expected: 1,
        value: 3,
        mask: mask,
        restore: restore,
        retirementNode: fixture.retirementNode),
      .notCurrent(current: 2))
    XCTAssertEqual(events, ["mask:43", "restore:43"])
    XCTAssertEqual(fixture.publication.diagnosticValue(), 2)
  }

  /// Deterministic hostile sequencing parity: conditional outcomes must
  /// agree with an independent single-word model, including atomic refusal
  /// when predecessor retirement evidence is unavailable. Every successful
  /// replacement uses a fresh nonzero storage identity, because a retired
  /// identity can never become live storage again without new backing.
  func testHostilePublicationSequenceMatchesIndependentModel() {
    let fixture = EpochPublicationFixture(nodeCount: 128, initial: 1)
    var model: UInt64 = 1
    var nextValue: UInt64 = 2
    var modelRetired: [UInt64] = []
    var actualRetired: [UInt64] = []

    for step in UInt64(0)..<UInt64(96) {
      let expected = step % 3 == 0 ? model : (model == 1 ? 2 : 1)
      let value = nextValue
      let supplyNode = step % 11 != 0
      let result = fixture.publication.publishIfCurrent(
        in: fixture.reclaimer,
        expected: expected,
        value: value,
        retirementNode: { old in
          supplyNode ? fixture.retirementNode(old) : nil
        })

      if model != expected {
        XCTAssertEqual(result, .notCurrent(current: model))
      } else if !supplyNode {
        XCTAssertEqual(result, .retirementUnavailable)
      } else {
        XCTAssertEqual(result, .published(previous: model))
        modelRetired.append(model)
        model = value
        nextValue += 1
      }
      XCTAssertEqual(fixture.publication.diagnosticValue(), model)
    }

    for value in fixture.drain() { actualRetired.append(value) }
    XCTAssertEqual(Set(actualRetired), Set(modelRetired))
    XCTAssertEqual(actualRetired.count, modelRetired.count)
  }

  /// The caller-shaped pause belongs to the short writer gate, not to the
  /// epoch read or to retirement ownership. Starting the contender only after
  /// predecessor lookup is already inside that gate makes the race exact: its
  /// publication can make progress only through the shaped spinlock retry.
  func testWriterGatePauseShapesContentionOnly() throws {
    let fixture = EpochPublicationFixture(nodeCount: 4, initial: 1)
    var fastPauses = 0
    XCTAssertEqual(
      fixture.publication.publish(
        pause: { fastPauses += 1 },
        in: fixture.reclaimer,
        value: 1,
        retirementNode: fixture.retirementNode),
      .unchanged)
    XCTAssertEqual(fastPauses, 0)

    let pauses = Atomic<Int>(0)
    let resultBox = PublicationResultBox()
    let threadBox = PublicationThreadBox()
    var observedPauseInsideGate = false
    XCTAssertEqual(
      fixture.publication.publish(
        in: fixture.reclaimer,
        value: 2,
        retirementNode: { old in
          let contender = Thread {
            resultBox.store(
              fixture.publication.publish(
                pause: { pauses.wrappingAdd(1, ordering: .relaxed) },
                in: fixture.reclaimer,
                value: 3,
                retirementNode: fixture.retirementNode))
          }
          threadBox.store(contender)
          contender.start()
          var spins = 0
          while pauses.load(ordering: .relaxed) == 0, spins < 200_000_000 {
            spins += 1
          }
          observedPauseInsideGate = pauses.load(ordering: .relaxed) != 0
          return fixture.retirementNode(old)
        }),
      .published(previous: 1))
    let contender = try XCTUnwrap(threadBox.load())
    while !contender.isFinished { Thread.sleep(forTimeInterval: 0.001) }

    XCTAssertTrue(observedPauseInsideGate)
    XCTAssertGreaterThan(pauses.load(ordering: .relaxed), 0)
    XCTAssertEqual(try XCTUnwrap(resultBox.load()), .published(previous: 2))
    XCTAssertEqual(fixture.publication.diagnosticValue(), 3)
    XCTAssertEqual(Set(fixture.drain()), Set([1, 2]))
  }

  /// Interrupt forms carry the same shaped hint inside both independent
  /// masked writer and retirement edges while preserving exact token pairing.
  func testInterruptPublicationAcceptsPauseWithoutChangingTokenEdges() {
    let fixture = EpochPublicationFixture(nodeCount: 4, initial: 1)
    var events: [String] = []
    var token: UInt64 = 60
    var pauses = 0
    let mask: () -> UInt64 = {
      token += 1
      events.append("mask:\(token)")
      return token
    }
    let restore: (UInt64) -> Void = { events.append("restore:\($0)") }

    XCTAssertEqual(
      fixture.publication.publishInterrupts(
        pause: { pauses += 1 },
        in: fixture.reclaimer,
        value: 2,
        mask: mask,
        restore: restore,
        retirementNode: fixture.retirementNode),
      .published(previous: 1))
    XCTAssertEqual(events, ["mask:61", "restore:61", "mask:62", "restore:62"])
    XCTAssertEqual(pauses, 0)
    XCTAssertEqual(fixture.drain(), [1])
  }

  /// Writer replacement is one serialized gate edge plus constant-time
  /// intrusive retirement. This benchmark catches accidental scans of the
  /// retirement backlog or node population entering publication.
  func testPublicationTurnoverBenchmark() {
    measure {
      let operations = 2_048
      let fixture = EpochPublicationFixture(nodeCount: operations)
      for value in UInt64(1)...UInt64(operations) {
        _ = fixture.publication.publish(
          in: fixture.reclaimer, value: value, retirementNode: fixture.retirementNode)
      }
      _ = fixture.drain()
    }
  }
}
