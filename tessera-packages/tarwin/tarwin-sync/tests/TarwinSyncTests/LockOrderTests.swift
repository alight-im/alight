import Dispatch
import Foundation
import Synchronization
import XCTest

@testable import TarwinSync

private final class Order: @unchecked Sendable {
  let edges: UnsafeMutableBufferPointer<LockOrderEdge>
  let search: UnsafeMutableBufferPointer<UInt16>
  let depths: UnsafeMutableBufferPointer<UInt16>
  let stacks: UnsafeMutableBufferPointer<UInt16>
  let validator: LockOrderValidator
  let refused = Atomic<Int>(0)

  init(classes: Int, contexts: Int, depth: Int) {
    edges = .allocate(capacity: classes * classes)
    for i in edges.indices { (edges.baseAddress! + i).initialize(to: LockOrderEdge()) }
    search = .allocate(capacity: 2 * classes)
    search.initialize(repeating: 0)
    depths = .allocate(capacity: contexts)
    depths.initialize(repeating: 0)
    stacks = .allocate(capacity: contexts * depth)
    stacks.initialize(repeating: 0)
    validator = LockOrderValidator(
      edges: edges, search: search, depths: depths, stacks: stacks,
      classCount: classes, contextCount: contexts, depthLimit: depth)!
  }

  func enter(context: Int, class c: Int) -> LockOrderEntry {
    validator.enter(context: context, class: c)
  }
  func exit(context: Int, class c: Int) -> Bool { validator.exit(context: context, class: c) }
  func hold(context: Int, class c: Int) -> LockOrderEntry { validator.hold(context: context, class: c) }
  func holdUnordered(context: Int, class c: Int) -> Bool {
    validator.holdUnordered(context: context, class: c)
  }
  func leave(context: Int, class c: Int) -> Bool { validator.leave(context: context, class: c) }
  func heldDepth(context: Int) -> Int? { validator.heldDepth(context: context) }
  func hasEdge(outer: Int, nested: Int) -> Bool { validator.hasEdge(outer: outer, nested: nested) }

  deinit {
    edges.deinitialize()
    edges.deallocate()
    search.deallocate()
    depths.deallocate()
    stacks.deallocate()
  }
}

/// Thread-safe ordering evidence for validator interrupt-mask tests. Events
/// are grouped by the exact token a context's mask returned, so concurrent
/// execution cannot turn one context's pause into another's evidence.
private final class InterruptMaskEventLog: @unchecked Sendable {
  private let lock = NSLock()
  private var events: [(token: UInt64, event: String)] = []

  func add(token: UInt64, _ event: String) {
    lock.withLock { events.append((token: token, event: event)) }
  }

  func snapshot() -> [(token: UInt64, event: String)] {
    lock.withLock { events }
  }
}

final class LockOrderTests: XCTestCase {
  func testRecordsEdgesAndRefusesCycles() {
    let order = Order(classes: 2, contexts: 2, depth: 2)
    XCTAssertEqual(order.enter(context: 0, class: 0), .entered)
    XCTAssertEqual(order.enter(context: 0, class: 1), .entered)
    XCTAssertEqual(order.enter(context: 1, class: 1), .entered)
    XCTAssertEqual(order.enter(context: 1, class: 0), .cycle(held: 1, acquiring: 0))
    XCTAssertFalse(order.hasEdge(outer: 1, nested: 0))
    XCTAssertEqual(order.heldDepth(context: 1), 1)
    XCTAssertTrue(order.exit(context: 1, class: 1))
    XCTAssertTrue(order.exit(context: 0, class: 1))
    XCTAssertTrue(order.exit(context: 0, class: 0))
    XCTAssertEqual(order.heldDepth(context: 0), 0)
  }

  func testReleaseMustBeInnermostAndRangesAreChecked() {
    let order = Order(classes: 3, contexts: 1, depth: 2)
    XCTAssertEqual(order.enter(context: 0, class: 0), .entered)
    XCTAssertEqual(order.enter(context: 0, class: 1), .entered)
    XCTAssertEqual(order.enter(context: 0, class: 2), .depthExceeded)
    XCTAssertFalse(order.hasEdge(outer: 1, nested: 2))
    XCTAssertFalse(order.exit(context: 0, class: 0))
    XCTAssertTrue(order.exit(context: 0, class: 1))
    XCTAssertEqual(order.enter(context: 0, class: 0), .cycle(held: 0, acquiring: 0))
    XCTAssertTrue(order.exit(context: 0, class: 0))
    XCTAssertFalse(order.exit(context: 0, class: 0))
    XCTAssertEqual(order.enter(context: 1, class: 0), .invalid)
    XCTAssertEqual(order.enter(context: 0, class: 3), .invalid)
    XCTAssertNil(order.heldDepth(context: -1))
  }

  /// Successful try-lock `hold` events record their nesting edges, so a later
  /// blocking-form acquisition of a class already held below them reaches the
  /// cycle through the recorded chain rather than becoming a special case.
  func testReacquiringClassHeldThroughTryAcquisitionsIsCycle() {
    let order = Order(classes: 3, contexts: 1, depth: 4)
    XCTAssertEqual(order.hold(context: 0, class: 0), .entered)
    XCTAssertEqual(order.hold(context: 0, class: 1), .entered)
    XCTAssertEqual(order.enter(context: 0, class: 0), .cycle(held: 1, acquiring: 0))
    XCTAssertTrue(order.leave(context: 0, class: 1))
    XCTAssertTrue(order.leave(context: 0, class: 0))
  }

  /// Composition-proven instances of one class (the requeue bucket pair) can
  /// occupy two depths without inventing a meaningless same-class matrix edge,
  /// while acquisitions below them still use the class as their outer order.
  func testCompositionProvenSameClassNestingHoldsDepthWithoutASelfEdge() {
    let order = Order(classes: 2, contexts: 1, depth: 4)
    XCTAssertEqual(order.enter(context: 0, class: 0), .entered)
    XCTAssertTrue(order.holdUnordered(context: 0, class: 0))
    XCTAssertEqual(order.heldDepth(context: 0), 2)
    XCTAssertFalse(order.hasEdge(outer: 0, nested: 0))
    XCTAssertEqual(order.enter(context: 0, class: 1), .entered)
    XCTAssertTrue(order.hasEdge(outer: 0, nested: 1))
    XCTAssertTrue(order.leave(context: 0, class: 1))
    XCTAssertTrue(order.leave(context: 0, class: 0))
    XCTAssertTrue(order.leave(context: 0, class: 0))
    XCTAssertEqual(order.heldDepth(context: 0), 0)
  }

  /// Try acquisitions are still real nesting order once they succeed. Their
  /// edges must participate in transitive reachability: otherwise a chain of
  /// successful tries followed by one blocking acquisition can hide the path
  /// that makes the blocking acquisition cyclic.
  func testTryAcquisitionEdgesParticipateInTransitiveCycleValidation() {
    let order = Order(classes: 3, contexts: 2, depth: 4)
    XCTAssertEqual(order.hold(context: 0, class: 0), .entered)
    XCTAssertEqual(order.hold(context: 0, class: 1), .entered)
    XCTAssertEqual(order.enter(context: 1, class: 2), .entered)
    XCTAssertEqual(order.enter(context: 1, class: 0), .entered)
    XCTAssertTrue(order.exit(context: 1, class: 0))
    XCTAssertTrue(order.exit(context: 1, class: 2))
    XCTAssertEqual(order.enter(context: 0, class: 2), .cycle(held: 1, acquiring: 2))
    XCTAssertTrue(order.leave(context: 0, class: 1))
    XCTAssertTrue(order.leave(context: 0, class: 0))
  }

  /// A cycle is found however long the recorded path is and whichever
  /// contexts recorded its pieces, well past the old sixteen-class graph.
  func testCycleThroughALongChainRecordedByManyContexts() {
    let classes = 700
    let order = Order(classes: classes, contexts: classes, depth: 2)
    // Context i records i -> i+1 and nothing else.
    for i in 0..<(classes - 1) {
      XCTAssertEqual(order.enter(context: i, class: i), .entered)
      XCTAssertEqual(order.enter(context: i, class: i + 1), .entered)
      XCTAssertTrue(order.exit(context: i, class: i + 1))
      XCTAssertTrue(order.exit(context: i, class: i))
    }
    let last = classes - 1
    XCTAssertEqual(order.enter(context: last, class: last), .entered)
    XCTAssertEqual(order.enter(context: last, class: 0), .cycle(held: last, acquiring: 0))
    // A forward shortcut is consistent with the chain and is accepted.
    XCTAssertTrue(order.exit(context: last, class: last))
    XCTAssertEqual(order.enter(context: last, class: 3), .entered)
    XCTAssertEqual(order.enter(context: last, class: last), .entered)
    XCTAssertTrue(order.hasEdge(outer: 3, nested: last))
  }

  /// Once a class-pair edge is recorded the validator intentionally takes no
  /// gate, so the caller's machine relaxation hint must remain silent on that
  /// hot path rather than becoming a cost of every validated acquisition.
  func testRecordedEdgeFastPathDoesNotInvokePause() {
    let order = Order(classes: 2, contexts: 1, depth: 2)
    XCTAssertEqual(order.enter(context: 0, class: 0), .entered)
    XCTAssertEqual(order.enter(context: 0, class: 1), .entered)
    XCTAssertTrue(order.exit(context: 0, class: 1))
    XCTAssertTrue(order.exit(context: 0, class: 0))

    var pauses = 0
    XCTAssertEqual(
      order.validator.enter(context: 0, class: 0, pause: { pauses += 1 }), .entered)
    XCTAssertEqual(
      order.validator.enter(context: 0, class: 1, pause: { pauses += 1 }), .entered)
    XCTAssertEqual(pauses, 0)
    XCTAssertTrue(order.exit(context: 0, class: 1))
    XCTAssertTrue(order.exit(context: 0, class: 0))
  }

  /// Interrupt-safe validation masks only the cold first-edge insertion
  /// gate. The outermost class needs no edge, a warm class pair needs no
  /// gate, and every cold critical section restores the exact token supplied
  /// by the architecture mask before validation returns.
  func testInterruptEntryMasksOnlyColdFirstEdgeInsertion() {
    let order = Order(classes: 2, contexts: 1, depth: 2)
    var events: [String] = []
    var pauses = 0
    func enter(_ lockClass: Int) -> LockOrderEntry {
      order.validator.enterInterrupts(
        context: 0, class: lockClass,
        pause: { pauses += 1 },
        mask: {
          events.append("mask")
          return 0x51
        },
        restore: { token in events.append("restore:\(token)") })
    }

    XCTAssertEqual(enter(0), .entered)
    XCTAssertEqual(events, [])
    XCTAssertEqual(enter(1), .entered)
    XCTAssertEqual(events, ["mask", "restore:81"])
    XCTAssertEqual(pauses, 0)
    XCTAssertTrue(order.exit(context: 0, class: 1))
    XCTAssertTrue(order.exit(context: 0, class: 0))

    events.removeAll()
    XCTAssertEqual(enter(0), .entered)
    XCTAssertEqual(enter(1), .entered)
    XCTAssertEqual(events, [], "the recorded-edge path must remain unmasked")
    XCTAssertTrue(order.exit(context: 0, class: 1))
    XCTAssertTrue(order.exit(context: 0, class: 0))
  }

  /// A cycle refusal performs the same bounded masked edge as a successful
  /// first insertion: restoration is not skipped merely because validation
  /// refuses the acquisition, and the refused class never joins the context's
  /// held stack.
  func testInterruptEntryRestoresExactTokenAcrossCycleRefusal() {
    let order = Order(classes: 2, contexts: 2, depth: 2)
    XCTAssertEqual(order.enter(context: 0, class: 0), .entered)
    XCTAssertEqual(order.enter(context: 0, class: 1), .entered)
    XCTAssertTrue(order.exit(context: 0, class: 1))
    XCTAssertTrue(order.exit(context: 0, class: 0))
    XCTAssertEqual(order.enter(context: 1, class: 1), .entered)

    var events: [String] = []
    let result = order.validator.enterInterrupts(
      context: 1, class: 0,
      mask: {
        events.append("mask")
        return 0x2a
      },
      restore: { token in events.append("restore:\(token)") })
    XCTAssertEqual(result, .cycle(held: 1, acquiring: 0))
    XCTAssertEqual(events, ["mask", "restore:42"])
    XCTAssertEqual(order.heldDepth(context: 1), 1)
    XCTAssertTrue(order.exit(context: 1, class: 1))
  }

  /// Successful interrupt-context try ownership uses the same cold-edge
  /// masking discipline as waiting-form entry, while retaining the exact
  /// held-class validation outcome.
  func testInterruptHoldMasksColdEdgeAndRecordsOwnership() {
    let order = Order(classes: 2, contexts: 1, depth: 2)
    var masks = 0
    var restores: [UInt64] = []
    XCTAssertEqual(
      order.validator.holdInterrupts(
        context: 0, class: 0,
        mask: {
          masks += 1
          return 7
        },
        restore: { restores.append($0) }),
      .entered)
    XCTAssertEqual(masks, 0)
    XCTAssertEqual(
      order.validator.holdInterrupts(
        context: 0, class: 1,
        mask: {
          masks += 1
          return 7
        },
        restore: { restores.append($0) }),
      .entered)
    XCTAssertEqual(masks, 1)
    XCTAssertEqual(restores, [7])
    XCTAssertEqual(order.heldDepth(context: 0), 2)
    XCTAssertTrue(order.hasEdge(outer: 0, nested: 1))
    XCTAssertTrue(order.leave(context: 0, class: 1))
    XCTAssertTrue(order.leave(context: 0, class: 0))
  }

  /// Cold insertion contention is inside the exact masked section: a pause
  /// emitted by a waiter occurs after that same waiter's mask token appears
  /// and before that token is restored. The long chain makes overlap of the
  /// two gate-critical sections deterministic enough to produce contention
  /// while the event check itself validates ordering rather than assuming it.
  func testInterruptInsertionContentionPausesInsideExactMask() {
    let classes = 2048
    let order = Order(classes: classes, contexts: 2, depth: 2)
    for index in 0..<(classes - 1) {
      XCTAssertEqual(order.enter(context: 0, class: index), .entered)
      XCTAssertEqual(order.enter(context: 0, class: index + 1), .entered)
      XCTAssertTrue(order.exit(context: 0, class: index + 1))
      XCTAssertTrue(order.exit(context: 0, class: index))
    }
    XCTAssertEqual(order.enter(context: 0, class: classes - 1), .entered)
    XCTAssertEqual(order.enter(context: 1, class: classes - 1), .entered)

    let log = InterruptMaskEventLog()
    DispatchQueue.concurrentPerform(iterations: 2) { context in
      let token = UInt64(context + 1)
      _ = order.validator.enterInterrupts(
        context: context, class: 0,
        pause: { log.add(token: token, "pause") },
        mask: {
          log.add(token: token, "mask")
          return token
        },
        restore: { token in log.add(token: token, "restore") })
    }

    let events = log.snapshot()
    var pauseCount = 0
    for token in [UInt64(1), UInt64(2)] {
      var masked = false
      var restored = false
      for event in events where event.token == token {
        switch event.event {
        case "mask":
          XCTAssertFalse(masked)
          masked = true
        case "pause":
          XCTAssertTrue(masked, "pause before the same token's mask")
          XCTAssertFalse(restored, "pause after the same token's restore")
          pauseCount += 1
        case "restore":
          XCTAssertTrue(masked)
          restored = true
        default:
          XCTFail("unknown event")
        }
      }
      XCTAssertEqual(masked, restored, "mask without exactly one restore for token \(token)")
    }
    XCTAssertGreaterThan(pauseCount, 0)
    XCTAssertTrue(order.exit(context: 0, class: classes - 1))
    XCTAssertTrue(order.exit(context: 1, class: classes - 1))
  }

  /// A first class-pair insertion is the one validation path serialized by
  /// the validator gate. Two contexts closing the same long recorded chain
  /// overlap in that search; the loser must receive the caller's bounded
  /// machine hint rather than tight-spinning at the gate.
  func testFirstEdgeGateContentionInvokesPause() {
    let classes = 2048
    let order = Order(classes: classes, contexts: 2, depth: 2)
    for index in 0..<(classes - 1) {
      XCTAssertEqual(order.enter(context: 0, class: index), .entered)
      XCTAssertEqual(order.enter(context: 0, class: index + 1), .entered)
      XCTAssertTrue(order.exit(context: 0, class: index + 1))
      XCTAssertTrue(order.exit(context: 0, class: index))
    }
    XCTAssertEqual(order.enter(context: 0, class: classes - 1), .entered)
    XCTAssertEqual(order.enter(context: 1, class: classes - 1), .entered)

    let pauses = Atomic<Int>(0)
    let cycles = Atomic<Int>(0)
    DispatchQueue.concurrentPerform(iterations: 2) { context in
      let result = order.validator.enter(context: context, class: 0, pause: {
        pauses.wrappingAdd(1, ordering: .relaxed)
      })
      if result == .cycle(held: classes - 1, acquiring: 0) {
        cycles.wrappingAdd(1, ordering: .relaxed)
      }
    }
    XCTAssertEqual(cycles.load(ordering: .relaxed), 2)
    XCTAssertGreaterThan(pauses.load(ordering: .relaxed), 0)
    XCTAssertTrue(order.exit(context: 0, class: classes - 1))
    XCTAssertTrue(order.exit(context: 1, class: classes - 1))
  }

  /// Contexts racing to record opposite orders can never both succeed, and
  /// contexts that agree on an order are never refused.
  func testConcurrentOppositeOrdersNeverBothRecord() {
    let pairs = 64
    let order = Order(classes: 2 * pairs + 2, contexts: 8, depth: 2)
    let agreedOuter = 2 * pairs
    let agreedNested = 2 * pairs + 1
    DispatchQueue.concurrentPerform(iterations: 8) { context in
      let v = order
      for pair in 0..<pairs {
        let (a, b) = context & 1 == 0 ? (2 * pair, 2 * pair + 1) : (2 * pair + 1, 2 * pair)
        if v.enter(context: context, class: a) == .entered {
          if v.enter(context: context, class: b) == .entered {
            _ = v.exit(context: context, class: b)
          } else {
            order.refused.wrappingAdd(1, ordering: .relaxed)
          }
          _ = v.exit(context: context, class: a)
        }
        guard v.enter(context: context, class: agreedOuter) == .entered,
          v.enter(context: context, class: agreedNested) == .entered,
          v.exit(context: context, class: agreedNested),
          v.exit(context: context, class: agreedOuter)
        else {
          order.refused.wrappingAdd(1 << 32, ordering: .relaxed)
          continue
        }
      }
    }
    let refused = order.refused.load(ordering: .relaxed)
    XCTAssertEqual(refused >> 32, 0, "an agreed order was refused")
    XCTAssertGreaterThan(refused, 0)
    for pair in 0..<pairs {
      let forward = order.hasEdge(outer: 2 * pair, nested: 2 * pair + 1)
      let backward = order.hasEdge(outer: 2 * pair + 1, nested: 2 * pair)
      XCTAssertNotEqual(forward, backward, "pair \(pair)")
    }
    XCTAssertTrue(order.hasEdge(outer: agreedOuter, nested: agreedNested))
  }

  /// Steady-state validation with thousands of contexts and a full class
  /// table: every acquisition is one cell read and a private stack write.
  func testRecordedOrderBenchmarkAcrossThousandsOfContexts() {
    let classes = 1024
    let contexts = 4096
    let depth = 8
    let order = Order(classes: classes, contexts: contexts, depth: depth)
    var ok = true
    measure {
      for round in 0..<32 {
        for context in 0..<contexts {
          let start = (context &+ round) % (classes - depth)
          for level in 0..<depth {
            ok = ok && order.enter(context: context, class: start + level) == .entered
          }
          for level in (0..<depth).reversed() {
            ok = ok && order.exit(context: context, class: start + level)
          }
        }
      }
    }
    XCTAssertTrue(ok)
  }

  /// Successful try acquisitions use the same fixed-depth held-stack and
  /// recorded-edge hot path as waited acquisitions once ownership has
  /// succeeded. Rotate enough contexts, classes and rounds that the matrix is
  /// warm while the private stacks still turn over completely.
  func testRecordedTryHoldBenchmarkAcrossThousandsOfContexts() {
    let classes = 1024
    let contexts = 4096
    let depth = 8
    let order = Order(classes: classes, contexts: contexts, depth: depth)
    var ok = true
    measure {
      for round in 0..<32 {
        for context in 0..<contexts {
          let start = (context &+ round) % (classes - depth)
          for level in 0..<depth {
            ok = ok && order.hold(context: context, class: start + level) == .entered
          }
          for level in (0..<depth).reversed() {
            ok = ok && order.exit(context: context, class: start + level)
          }
        }
      }
    }
    XCTAssertTrue(ok)
  }

  /// The first nesting of a pair searches the graph. Building the longest
  /// possible chain and then closing it is the worst case for that search.
  func testFirstNestingBenchmarkOnTheLongestChain() {
    let classes = 1024
    var cycles = 0
    measure {
      let order = Order(classes: classes, contexts: 1, depth: 2)
      for i in 0..<(classes - 1) {
        _ = order.enter(context: 0, class: i)
        _ = order.enter(context: 0, class: i + 1)
        _ = order.exit(context: 0, class: i + 1)
        _ = order.exit(context: 0, class: i)
      }
      _ = order.enter(context: 0, class: classes - 1)
      if case .cycle = order.enter(context: 0, class: 0) { cycles += 1 }
    }
    XCTAssertGreaterThan(cycles, 0)
  }
}
