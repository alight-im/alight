import TarwinObject
import XCTest

private func observerPort(_ value: UInt64) -> UnsafeRawPointer {
  UnsafeRawPointer(bitPattern: UInt(value))!
}

private func withObserverSet(
  _ capacity: Int, _ body: (borrowing SignalObserverSet) -> Void
) {
  let storage = UnsafeMutableBufferPointer<SignalObserver>.allocate(capacity: capacity)
  storage.initialize(repeating: SignalObserver())
  let state = UnsafeMutablePointer<SignalObserverState>.allocate(capacity: 1)
  state.initialize(to: SignalObserverState())
  defer {
    storage.deinitialize()
    storage.deallocate()
    state.deinitialize(count: 1)
    state.deallocate()
  }
  let set = SignalObserverSet(observers: storage, state: state)!
  body(set)
}

final class SignalObserverTests: XCTestCase {
  func testLevelObserversPostImmediatelyAndRepeatingWaitsForCompletionConsumption() {
    withObserverSet(2) { set in
      var posts: [(key: UInt64, signals: UInt32)] = []
      let post: (SignalPosting) -> Void = { posts.append((key: $0.key, signals: $0.signals)) }
      let port = observerPort(0x5000)

      let once = set.arm(
        signals: 0b1, mode: .once, port: port, key: 10,
        currentSignals: 0b1, post: post)
      XCTAssertEqual(once, .completed)
      XCTAssertEqual(posts.map(\.key), [10])
      XCTAssertEqual(posts.map(\.signals), [1])
      XCTAssertEqual(set.armedCount(), 0)

      posts.removeAll()
      guard case .armed(let ticket, delivered: true) = set.arm(
        signals: 0b1, mode: .repeating, port: port, key: 11,
        currentSignals: 0b1, post: post)
      else { return XCTFail("repeating observer did not arm") }
      XCTAssertEqual(posts.map(\.key), [11])

      // A still-asserted level cannot recursively flood the port: the armed
      // observer has one completion in flight until userspace takes it.
      set.signalChanged(0b1, post: post)
      XCTAssertEqual(posts.count, 1)
      XCTAssertEqual(
        set.completionTaken(ticket, currentSignals: 0b1, post: post),
        .acknowledged(delivered: true))
      XCTAssertEqual(posts.count, 2)
      XCTAssertEqual(
        set.completionTaken(ticket, currentSignals: 0, post: post),
        .acknowledged(delivered: false))
      XCTAssertEqual(posts.count, 2)
      XCTAssertEqual(set.armedCount(), 1)
      XCTAssertNotNil(set.cancel(ticket))
    }
  }

  func testSignalChangesWakeObserversExactlyInArmingOrder() {
    withObserverSet(4) { set in
      var posts: [(key: UInt64, signals: UInt32)] = []
      let post: (SignalPosting) -> Void = { posts.append((key: $0.key, signals: $0.signals)) }
      let port = observerPort(0x6000)
      for (key, mask) in [(21, UInt32(1)), (22, UInt32(2)), (23, UInt32(3))] {
        guard case .armed(_, delivered: false) = set.arm(
          signals: mask, mode: .once, port: port, key: UInt64(key),
          currentSignals: 0, post: post)
        else { return XCTFail("one-shot observer did not arm") }
      }
      set.signalChanged(3, post: post)
      XCTAssertEqual(posts.map(\.key), [21, 22, 23])
      XCTAssertEqual(posts.map(\.signals), [1, 2, 3])
      XCTAssertEqual(set.armedCount(), 0)
    }
  }

  func testEdgeObserversReportOnlyRisingBitsAndRearmAfterClears() {
    withObserverSet(1) { set in
      var posts: [(key: UInt64, signals: UInt32)] = []
      let post: (SignalPosting) -> Void = { posts.append((key: $0.key, signals: $0.signals)) }
      guard case .armed(_, delivered: false) = set.arm(
        signals: 0b11, mode: .edge, port: observerPort(0x7000), key: 30,
        currentSignals: 0b01, post: post)
      else { return XCTFail("edge observer did not arm") }
      XCTAssertTrue(posts.isEmpty)

      // Bit zero was already asserted at arming; only bit one's rising edge is
      // a transition. Clearing bit zero posts nothing but makes its next rise
      // visible again.
      set.signalChanged(0b11, post: post)
      XCTAssertEqual(posts.map(\.signals), [2])
      set.signalChanged(0b10, post: post)
      XCTAssertEqual(posts.count, 1)
      set.signalChanged(0b11, post: post)
      XCTAssertEqual(posts.map(\.signals), [2, 1])
      set.signalChanged(0b11, post: post)
      XCTAssertEqual(posts.count, 2)
    }
  }

  func testObserverArmCancelBenchmarkAtDefaultHandleScale() {
    // Observer creation and cancellation are hot object operations. At the
    // same 65,536-entry scale as the default handle table they must use the
    // intrusive free list rather than scan unused or unrelated slots.
    withObserverSet(65_536) { set in
      let port = observerPort(0x9000)
      var tickets: [SignalObserverTicket?] = []
      tickets.reserveCapacity(65_536)
      for key in 0..<65_536 {
        guard case .armed(let ticket, delivered: false) = set.arm(
          signals: 8, mode: .once, port: port, key: UInt64(key),
          currentSignals: 0, post: { _ in })
        else { return XCTFail("capacity-scale observer population did not arm") }
        tickets.append(ticket)
      }

      var state: UInt64 = 0x9e37_79b9_7f4a_7c15
      measureKernelOperations {
        for _ in 0..<1024 {
          state ^= state << 13
          state ^= state >> 7
          state ^= state << 17
          let index = Int(state % 65_536)
          guard let old = tickets[index], set.cancel(old) != nil else {
            XCTFail("live observer cancellation failed")
            return
          }
          guard case .armed(let replacement, delivered: false) = set.arm(
            signals: 8, mode: .once, port: port, key: UInt64(index),
            currentSignals: 0, post: { _ in })
          else {
            XCTFail("observer rearm failed")
            return
          }
          tickets[index] = replacement
        }
      }
    }
  }

  func testCancellationGenerationsAndDestructionDrainOrder() {
    withObserverSet(3) { set in
      let port = observerPort(0x8000)
      var tickets: [SignalObserverTicket] = []
      for key in 41...43 {
        guard case .armed(let ticket, delivered: false) = set.arm(
          signals: 4, mode: .once, port: port, key: UInt64(key),
          currentSignals: 0, post: { _ in })
        else { return XCTFail("observer did not arm") }
        tickets.append(ticket)
      }

      let middle = set.cancel(tickets[1])
      XCTAssertEqual(middle?.key, 42)
      XCTAssertNil(set.cancel(tickets[1]))

      var drained: [UInt64] = []
      set.drain { drained.append($0.key) }
      XCTAssertEqual(drained, [41, 43])
      XCTAssertEqual(set.armedCount(), 0)

      // Reused slots advance generations, so a pre-drain ticket cannot cancel
      // or acknowledge an unrelated later observer.
      guard case .armed(let replacement, delivered: false) = set.arm(
        signals: 4, mode: .repeating, port: port, key: 44,
        currentSignals: 0, post: { _ in })
      else { return XCTFail("replacement observer did not arm") }
      XCTAssertNil(set.cancel(tickets[0]))
      XCTAssertEqual(
        set.completionTaken(tickets[0], currentSignals: 4, post: { _ in }), .stale)
      XCTAssertNotNil(set.cancel(replacement))
    }
  }
}
