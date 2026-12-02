import Dispatch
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
