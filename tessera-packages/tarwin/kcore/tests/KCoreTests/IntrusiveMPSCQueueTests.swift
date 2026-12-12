import Foundation
import KCore
import Testing

private func allocateMPSCNodes(_ count: Int) -> UnsafeMutablePointer<KernelIntrusiveMPSCNode> {
  let nodes = UnsafeMutablePointer<KernelIntrusiveMPSCNode>.allocate(capacity: count)
  for index in 0..<count { (nodes + index).initialize(to: KernelIntrusiveMPSCNode()) }
  return nodes
}

private func deallocateMPSCNodes(
  _ nodes: UnsafeMutablePointer<KernelIntrusiveMPSCNode>, count: Int
) {
  nodes.deinitialize(count: count)
  nodes.deallocate()
}

@Test func intrusiveMPSCQueuePopsInFIFOOrderWithPayloads() {
  let stub = allocateMPSCNodes(1)
  let nodes = allocateMPSCNodes(5)
  defer {
    deallocateMPSCNodes(stub, count: 1)
    deallocateMPSCNodes(nodes, count: 5)
  }
  let queue = KernelIntrusiveMPSCQueue(stub: stub)
  if case .empty = queue.pop() {} else { Issue.record("new queue was not empty") }

  for index in 0..<5 {
    queue.push(nodes + index, payload: UInt64(100 + index))
  }

  var order: [UInt64] = []
  for _ in 0..<5 {
    switch queue.pop() {
    case .node(let node, let payload):
      let offset = node - nodes
      if payload != UInt64(100 + offset) { Issue.record("payload did not stay with its node") }
      order.append(UInt64(offset))
    case .empty, .busy:
      Issue.record("linked node was not popped")
    }
  }
  #expect(order == [0, 1, 2, 3, 4])
  if case .empty = queue.pop() {} else { Issue.record("drained queue was not empty") }

  // Nodes returned by the consumer are reusable. Reuse is not order-restoring
  // magic; it is ownership returning to the caller for a new publication.
  queue.push(nodes + 4, payload: 7)
  queue.push(nodes + 1, payload: 8)
  var reused: [UInt64] = []
  for _ in 0..<2 {
    if case .node(_, let payload) = queue.pop() { reused.append(payload) }
  }
  #expect(reused == [7, 8])
}

@Test func intrusiveMPSCQueueDrainHonorsExactQuantumAndFIFOOrder() {
  let stub = allocateMPSCNodes(1)
  let nodes = allocateMPSCNodes(5)
  defer {
    deallocateMPSCNodes(stub, count: 1)
    deallocateMPSCNodes(nodes, count: 5)
  }
  let queue = KernelIntrusiveMPSCQueue(stub: stub)

  let zero = queue.drain(maximum: 0) { _, _ in
    Issue.record("zero-quantum drain consumed a node")
  }
  #expect(zero.popped == 0 && zero.end == .quantum)

  for index in 0..<5 {
    queue.push(nodes + index, payload: UInt64(200 + index))
  }

  var order: [Int] = []
  var payloads: [UInt64] = []
  let first = queue.drain(maximum: 2) { node, payload in
    order.append(node - nodes)
    payloads.append(payload)
  }
  #expect(first.popped == 2 && first.end == .quantum)
  #expect(order == [0, 1] && payloads == [200, 201])

  let second = queue.drain(maximum: 2) { node, payload in
    order.append(node - nodes)
    payloads.append(payload)
  }
  #expect(second.popped == 2 && second.end == .quantum)
  #expect(order == [0, 1, 2, 3] && payloads == [200, 201, 202, 203])

  // One node remains, so the larger quantum proves emptiness after consuming
  // it rather than stopping only because the quantum closed.
  let third = queue.drain(maximum: 3) { node, payload in
    order.append(node - nodes)
    payloads.append(payload)
  }
  #expect(third.popped == 1 && third.end == .queueEmpty)
  #expect(order == [0, 1, 2, 3, 4] && payloads == [200, 201, 202, 203, 204])

  let empty = queue.drain(maximum: 3) { _, _ in
    Issue.record("empty drain consumed a node")
  }
  #expect(empty.popped == 0 && empty.end == .queueEmpty)
}

@Test func intrusiveMPSCQueueDrainAllowsImmediateReuseOfTransferredNodes() {
  let stub = allocateMPSCNodes(1)
  let nodes = allocateMPSCNodes(1)
  defer {
    deallocateMPSCNodes(stub, count: 1)
    deallocateMPSCNodes(nodes, count: 1)
  }
  let queue = KernelIntrusiveMPSCQueue(stub: stub)
  queue.push(nodes, payload: 1)

  var payloads: [UInt64] = []
  let report = queue.drain(maximum: 3) { node, payload in
    payloads.append(payload)
    if payload == 1 {
      // The queue advanced beyond this node before the callback, so the
      // callback owns it and may publish it as a new message immediately.
      queue.push(node, payload: 2)
    }
  }

  #expect(report.popped == 2 && report.end == .queueEmpty)
  #expect(payloads == [1, 2])
  let emptyAfterReuse = queue.appearsEmpty()
  #expect(emptyAfterReuse)
}

@Test func intrusiveMPSCQueueDrainExcludesReentrantConsumers() {
  let stub = allocateMPSCNodes(1)
  let nodes = allocateMPSCNodes(2)
  defer {
    deallocateMPSCNodes(stub, count: 1)
    deallocateMPSCNodes(nodes, count: 2)
  }
  let queue = KernelIntrusiveMPSCQueue(stub: stub)
  queue.push(nodes, payload: 100)
  queue.push(nodes + 1, payload: 101)

  var nestedPopWasBusy = false
  var nestedDrainReport: KernelIntrusiveMPSCDrainReport?
  var order: [UInt64] = []
  let report = queue.drain(maximum: 2) { _, payload in
    order.append(payload)
    if payload == 100 {
      if case .busy = queue.pop() {
        nestedPopWasBusy = true
      }
      nestedDrainReport = queue.drain(maximum: 1) { _, _ in
        Issue.record("nested drain consumed a node")
      }
    }
  }

  #expect(nestedPopWasBusy)
  #expect(nestedDrainReport?.popped == 0 && nestedDrainReport?.end == .consumerBusy)
  #expect(report.popped == 2 && report.end == .quantum)
  #expect(order == [100, 101])
}

@Test func intrusiveMPSCQueueDrainLosesNoNodeUnderConcurrentProducers() {
  let producers = 4
  let perProducer = 1_000
  let total = producers * perProducer
  let stub = allocateMPSCNodes(1)
  let nodes = allocateMPSCNodes(total)
  defer {
    deallocateMPSCNodes(stub, count: 1)
    deallocateMPSCNodes(nodes, count: total)
  }
  let shared = SharedMPSC(stub: stub)
  nonisolated(unsafe) let pinned = nodes

  var threads: [Thread] = []
  for producer in 0..<producers {
    let thread = Thread {
      for sequence in 0..<perProducer {
        let index = producer * perProducer + sequence
        shared.queue.push(pinned + index, payload: UInt64(index + 1))
      }
      _ = shared.finished.wrappingAddSeqCst(1)
    }
    thread.start()
    threads.append(thread)
  }

  var seen = [UInt8](repeating: 0, count: total)
  var popped = 0
  let deadline = Date().addingTimeInterval(30)
  while popped < total, Date() < deadline {
    let report = shared.queue.drain(maximum: 37) { node, payload in
      let index = node - pinned
      if index < 0 || index >= total || payload != UInt64(index + 1) {
        Issue.record("batch drain returned a foreign node or payload")
      } else {
        seen[index] += 1
      }
      popped += 1
    }
    if report.popped == 0 { sched_yield() }
  }
  for thread in threads { thread.cancel() }

  var exact = popped == total
  for index in 0..<total where seen[index] != 1 { exact = false }
  #expect(exact)
}

private final class SharedMPSC: @unchecked Sendable {
  let queue: KernelIntrusiveMPSCQueue
  let finished = KernelAtomicUInt64(0)

  init(stub: UnsafeMutablePointer<KernelIntrusiveMPSCNode>) {
    queue = KernelIntrusiveMPSCQueue(stub: stub)
  }
}

@Test func intrusiveMPSCQueueLosesNoNodeUnderConcurrentProducers() {
  let producers = 4
  let perProducer = 2_000
  let total = producers * perProducer
  let stub = allocateMPSCNodes(1)
  let nodes = allocateMPSCNodes(total)
  defer {
    deallocateMPSCNodes(stub, count: 1)
    deallocateMPSCNodes(nodes, count: total)
  }
  let shared = SharedMPSC(stub: stub)
  nonisolated(unsafe) let pinned = nodes

  var threads: [Thread] = []
  for producer in 0..<producers {
    let thread = Thread {
      for sequence in 0..<perProducer {
        let index = producer * perProducer + sequence
        shared.queue.push(pinned + index, payload: UInt64(index + 1))
      }
      _ = shared.finished.wrappingAddSeqCst(1)
    }
    thread.start()
    threads.append(thread)
  }

  var seen = [UInt8](repeating: 0, count: total)
  var popped = 0
  let deadline = Date().addingTimeInterval(30)
  while popped < total, Date() < deadline {
    switch shared.queue.pop() {
    case .node(let node, let payload):
      let index = node - pinned
      if index < 0 || index >= total || payload != UInt64(index + 1) {
        Issue.record("queue returned a foreign node or payload")
      } else {
        seen[index] += 1
      }
      popped += 1
    case .empty:
      if shared.finished.loadSeqCst() == UInt64(producers) { continue }
      sched_yield()
    case .busy:
      sched_yield()
    }
  }
  for thread in threads { thread.cancel() }

  var exact = popped == total
  for index in 0..<total where seen[index] != 1 { exact = false }
  #expect(exact)
}

/// Benchmark: a fixed-size drain quantum costs the nodes it transfers, not
/// the number of nodes already waiting behind them. The batch size is the
/// same in both populations so a linear scan of queue history would show up
/// immediately in the per-node ratio.
@Test func intrusiveMPSCQueueDrainCostDoesNotFollowQueueLength() {
  let clock = ContinuousClock()
  let stub = allocateMPSCNodes(1)
  defer { deallocateMPSCNodes(stub, count: 1) }

  func nanosecondsPerNode(nodeCount: Int, rounds: Int) -> Double {
    let nodes = allocateMPSCNodes(nodeCount)
    defer { deallocateMPSCNodes(nodes, count: nodeCount) }
    let queue = KernelIntrusiveMPSCQueue(stub: stub)
    var best = Double.infinity
    for _ in 0..<5 {
      let elapsed = clock.measure {
        for _ in 0..<rounds {
          for index in 0..<nodeCount { queue.push(nodes + index, payload: UInt64(index)) }
          var popped = 0
          while popped < nodeCount {
            let report = queue.drain(maximum: 16) { _, _ in
              popped += 1
            }
            if report.popped == 0 {
              Issue.record("batch drain stopped before its linked nodes")
              return
            }
          }
        }
      }
      let nanoseconds =
        Double(elapsed.components.seconds) * 1e9 + Double(elapsed.components.attoseconds) / 1e9
      best = min(best, nanoseconds / Double(nodeCount * rounds))
    }
    return best
  }

  let small = nanosecondsPerNode(nodeCount: 64, rounds: 300)
  let large = nanosecondsPerNode(nodeCount: 8_192, rounds: 3)
  print("intrusive MPSC drain: \(small) ns/node at depth 64, \(large) ns/node at depth 8192")
  #expect(large < small * 20 + 200)
}

/// Benchmark: push plus pop cost is constant in the number of nodes waiting
/// behind the operation. The large case touches more distinct cache lines, so
/// a small constant cache factor is allowed; linear scanning would be orders
/// of magnitude larger.
@Test func intrusiveMPSCQueueCostDoesNotFollowQueueLength() {
  let clock = ContinuousClock()
  let stub = allocateMPSCNodes(1)
  defer { deallocateMPSCNodes(stub, count: 1) }

  func nanosecondsPerOperation(nodeCount: Int, rounds: Int) -> Double {
    let nodes = allocateMPSCNodes(nodeCount)
    defer { deallocateMPSCNodes(nodes, count: nodeCount) }
    let queue = KernelIntrusiveMPSCQueue(stub: stub)
    var best = Double.infinity
    for _ in 0..<5 {
      let elapsed = clock.measure {
        for _ in 0..<rounds {
          for index in 0..<nodeCount { queue.push(nodes + index, payload: UInt64(index)) }
          var popped = 0
          while popped < nodeCount {
            if case .node = queue.pop() { popped += 1 }
          }
        }
      }
      let nanoseconds =
        Double(elapsed.components.seconds) * 1e9 + Double(elapsed.components.attoseconds) / 1e9
      best = min(best, nanoseconds / Double(nodeCount * rounds))
      // The same nodes are reusable only because every one was popped before
      // the next round.
    }
    return best
  }

  let small = nanosecondsPerOperation(nodeCount: 8, rounds: 2_000)
  let large = nanosecondsPerOperation(nodeCount: 8_192, rounds: 8)
  print("intrusive MPSC: \(small) ns/op at depth 8, \(large) ns/op at depth 8192")
  #expect(large < small * 20 + 200)
}
