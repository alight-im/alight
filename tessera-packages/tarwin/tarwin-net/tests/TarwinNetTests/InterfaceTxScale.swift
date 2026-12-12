import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// The interface transmit queue is on the path of every packet sent. Its
/// order is the fair-queue rule stated over all FIFO heads, and its cost
/// must not grow with the slabs or with the number of flows waiting.
final class InterfaceTxScaleTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func withQueue(
    packets: Int, flows: Int, _ body: (inout InterfaceTxQueue) -> Void
  ) {
    let slots = UnsafeMutableBufferPointer<TxSlot>.allocate(capacity: packets)
    let table = UnsafeMutableBufferPointer<TxFlow>.allocate(capacity: flows)
    slots.initialize(repeating: TxSlot())
    table.initialize(repeating: TxFlow())
    defer {
      slots.deinitialize()
      table.deinitialize()
      slots.deallocate()
      table.deallocate()
    }
    var queue = InterfaceTxQueue(packets: slots, flows: table)
    body(&queue)
  }

  /// The rule the queue implements, written as the plain scan over every
  /// flow's FIFO head (Pacing.swift's `nextFlow`).
  private struct Model {
    struct Entry {
      let key: UInt64, notBefore: UInt64, background: Bool, finish: UInt64
    }
    var fifos: [UInt64: [Entry]] = [:]
    var finishes: [UInt64: UInt64] = [:]
    var retained: [UInt64: Int] = [:]
    var owner: [UInt64: UInt64] = [:]
    var virtualTime: UInt64 = 0
    var backlogged = false

    mutating func enqueue(flow: UInt64, key: UInt64, notBefore: UInt64, background: Bool, bytes: UInt32) {
      let finish = flowFinish(finishes[flow] ?? 0, virtualTime, bytes)
      finishes[flow] = finish
      fifos[flow, default: []].append(
        Entry(key: key, notBefore: notBefore, background: background, finish: finish))
      retained[flow, default: 0] += 1
      owner[key] = flow
    }
    /// The key that must leave next, or nil when no head is due.
    mutating func dispatch(now: UInt64, accepted: Bool) -> UInt64? {
      let flows = fifos.keys.filter { !(fifos[$0]?.isEmpty ?? true) }.sorted()
      let heads = flows.map { flow -> FlowHead in
        let head = fifos[flow]![0]
        return FlowHead(
          notBefore: head.notBefore, background: head.background, finish: head.finish,
          ordinal: head.key)
      }
      let chosen = heads.withUnsafeBufferPointer { nextFlow($0, now, backlogged) }
      guard chosen >= 0 else {
        backlogged = false
        return nil
      }
      guard accepted else {
        backlogged = true
        return heads[chosen].ordinal
      }
      virtualTime = max(virtualTime, heads[chosen].finish)
      fifos[flows[chosen]]!.removeFirst()
      return heads[chosen].ordinal
    }
    mutating func complete(_ key: UInt64) {
      guard let flow = owner.removeValue(forKey: key) else { return }
      retained[flow]! -= 1
      if retained[flow] == 0 {
        retained[flow] = nil
        finishes[flow] = nil
        fifos[flow] = nil
      }
    }
    var earliest: UInt64? { fifos.values.compactMap { $0.first?.notBefore }.min() }
  }

  func testOrderMatchesTheFairQueueRuleOverEveryHead() {
    withQueue(packets: 64, flows: 12) { queue in
      var model = Model()
      var random = SystemRandomNumberGenerator()
      var now: UInt64 = 0
      var published: [UInt64] = []
      for step in 0..<20_000 {
        switch Int.random(in: 0..<10, using: &random) {
        case 0..<4:
          let flow = UInt64.random(in: 1...16, using: &random)
          let notBefore = now &+ UInt64.random(in: 0...40, using: &random)
          let background = flow % 3 == 0
          let bytes = UInt32.random(in: 40...1500, using: &random)
          let key = queue.enqueue(
            TxPacket(
              process: 1 + flow % 2, flow: flow, memory: 1, offset: 0, bytes: bytes,
              notBefore: notBefore, background: background),
            allowed: { _, _ in true }, pin: { _, _, _, _ in 7 })
          let flowKey = (1 + flow % 2) << 32 | flow
          let room =
            model.owner.count < 64 && (model.retained[flowKey] != nil || model.retained.count < 12)
          XCTAssertEqual(key != 0, room, "step \(step)")
          if key != 0 {
            model.enqueue(
              flow: flowKey, key: key, notBefore: notBefore, background: background, bytes: bytes)
          }
        case 4..<8:
          // Sometimes the clock steps back: a head no longer due waits again.
          now =
            Int.random(in: 0..<20, using: &random) == 0
            ? now &- min(now, UInt64.random(in: 0...30, using: &random))
            : now &+ UInt64.random(in: 0...15, using: &random)
          let accepted = Int.random(in: 0..<5, using: &random) != 0
          var offered: UInt64?
          let sent = queue.dispatch(now: now, congested: false) { _, key, _, _ in
            offered = key
            return accepted
          }
          let expected = model.dispatch(now: now, accepted: accepted)
          XCTAssertEqual(offered, expected, "step \(step)")
          XCTAssertEqual(sent, expected != nil && accepted, "step \(step)")
          XCTAssertEqual(queue.backlogged, model.backlogged, "step \(step)")
          if sent, let key = offered { published.append(key) }
        default:
          guard !published.isEmpty else { continue }
          let key = published.remove(at: Int.random(in: 0..<published.count, using: &random))
          XCTAssertTrue(queue.complete(epoch: 1, key: key) { _, _, _ in }, "step \(step)")
          XCTAssertFalse(queue.complete(epoch: 1, key: key) { _, _, _ in }, "step \(step)")
          model.complete(key)
        }
        // The wake deadline never lies later than the earliest head, and is
        // exactly it whenever no head is due.
        let earliest = model.earliest
        XCTAssertEqual(queue.nextDeparture() == nil, earliest == nil, "step \(step)")
        if let wake = queue.nextDeparture(), let earliest {
          XCTAssertLessThanOrEqual(wake, earliest, "step \(step)")
          if earliest > now { XCTAssertEqual(wake, earliest, "step \(step)") }
        }
      }
    }
  }

  /// One packet's whole passage (enqueue, dispatch, complete) with `waiting`
  /// other flows each holding a paced packet, in slabs of the given size.
  private func passage(packets: Int, flows: Int, waiting: Int, rounds: Int) -> Double {
    var elapsed: UInt64 = 0
    withQueue(packets: packets, flows: flows) { queue in
      for flow in 0..<waiting {
        _ = queue.enqueue(
          TxPacket(
            process: 9, flow: UInt64(flow + 10), memory: 1, offset: 0, bytes: 1200,
            notBefore: UInt64(1) << 60 | UInt64(flow), background: false),
          allowed: { _, _ in true }, pin: { _, _, _, _ in 7 })
      }
      var failures = 0
      let start = Self.nanoseconds()
      for round in 0..<rounds {
        let key = queue.enqueue(
          TxPacket(
            process: 1, flow: 1 + UInt64(round % 64), memory: 1, offset: 0, bytes: 1200,
            notBefore: 0, background: false),
          allowed: { _, _ in true }, pin: { _, _, _, _ in 7 })
        if key == 0 || !queue.dispatch(now: 1, congested: false, publish: { _, _, _, _ in true })
          || !queue.complete(epoch: 1, key: key, retire: { _, _, _ in })
        {
          failures += 1
        }
      }
      elapsed = Self.nanoseconds() - start
      XCTAssertEqual(failures, 0)
    }
    return Double(elapsed) / Double(rounds)
  }

  func testPacketCostDoesNotGrowWithTheSlabsOrTheFlowsWaiting() {
    _ = passage(packets: 256, flows: 128, waiting: 16, rounds: 20_000)
    let small = passage(packets: 256, flows: 128, waiting: 16, rounds: 200_000)
    let large = passage(packets: 262_144, flows: 131_072, waiting: 100_000, rounds: 200_000)
    print("interface transmit queue: \(small) ns per packet with 16 flows waiting, \(large) ns with 100000")
    XCTAssertLessThanOrEqual(
      large, small * 8 + 1_000,
      "a packet's passage grew from \(small) to \(large) ns as the queue filled")
  }
}
