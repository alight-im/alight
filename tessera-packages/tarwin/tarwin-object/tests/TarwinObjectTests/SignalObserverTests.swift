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

  func testEdgeObserversAccumulateRisingBitsBehindOneCompletionInFlight() {
    withObserverSet(1) { set in
      var posts: [(key: UInt64, signals: UInt32)] = []
      let post: (SignalPosting) -> Void = { posts.append((key: $0.key, signals: $0.signals)) }
      guard case .armed(let ticket, delivered: false) = set.arm(
        signals: 0b11, mode: .edge, port: observerPort(0x7000), key: 30,
        currentSignals: 0b01, post: post)
      else { return XCTFail("edge observer did not arm") }
      XCTAssertTrue(posts.isEmpty)

      // Bit zero was already asserted at arming; only bit one's rising edge is
      // a transition. While that completion is in flight, later falling and
      // rising edges cannot flood the port. They accumulate as event evidence:
      // bit zero's rise remains pending even after it falls again, and bit
      // one's later rise joins the same pending union.
      set.signalChanged(0b11, post: post)
      XCTAssertEqual(posts.map(\.signals), [2])
      set.signalChanged(0b10, post: post)
      set.signalChanged(0b11, post: post)
      set.signalChanged(0b01, post: post)
      set.signalChanged(0b11, post: post)
      XCTAssertEqual(posts.map(\.signals), [2])

      XCTAssertEqual(
        set.completionTaken(ticket, currentSignals: 0b11, post: post),
        .acknowledged(delivered: true))
      XCTAssertEqual(posts.map(\.signals), [2, 3])

      // Taking the second completion when no further edge accumulated posts
      // nothing. The next rise after the signal clears is then a new first
      // completion rather than a duplicate of already reported evidence.
      XCTAssertEqual(
        set.completionTaken(ticket, currentSignals: 0b11, post: post),
        .acknowledged(delivered: false))
      XCTAssertEqual(posts.map(\.signals), [2, 3])
      set.signalChanged(0b01, post: post)
      set.signalChanged(0b11, post: post)
      XCTAssertEqual(posts.map(\.signals), [2, 3, 2])

      let end = set.cancel(ticket)
      XCTAssertEqual(end?.key, 30)
      XCTAssertEqual(end?.completionInFlight, true)
    }
  }

  func testEdgeObserverMatchesTheConsumptionGateReferenceAcrossATransitionTrace() {
    withObserverSet(1) { set in
      var posts: [UInt32] = []
      let post: (SignalPosting) -> Void = { posts.append($0.signals) }
      guard case .armed(let ticket, delivered: false) = set.arm(
        signals: 0b111, mode: .edge, port: observerPort(0x7100), key: 31,
        currentSignals: 0b001, post: post)
      else { return XCTFail("edge observer did not arm") }

      // Independent reference model of the multi-shot edge contract: snapshot
      // the armed level, report first rising bits once, accumulate later rises
      // while that completion is in flight, and publish their union only when
      // userspace reports the completion taken. This oracle deliberately has
      // no access to observer storage or slot state.
      var oracleObserved = UInt32(0b001)
      var oraclePending = UInt32(0)
      var oracleInFlight = false
      var oraclePosts: [UInt32] = []
      func oracleSignal(_ word: UInt32) {
        let asserted = word & 0b111
        let rising = asserted & ~oracleObserved
        oracleObserved = asserted
        guard rising != 0 else { return }
        if oracleInFlight {
          oraclePending |= rising
        } else {
          oracleInFlight = true
          oraclePosts.append(rising)
        }
      }
      func oracleTaken() {
        guard oracleInFlight else { return }
        oracleInFlight = false
        guard oraclePending != 0 else { return }
        oraclePosts.append(oraclePending)
        oraclePending = 0
        oracleInFlight = true
      }

      let trace: [(word: UInt32, take: Bool)] = [
        (0b001, false), (0b011, false), (0b010, false),
        (0b111, false), (0b100, false), (0b110, false),
        (0, true), (0b010, false), (0b011, true),
        (0b111, false), (0b101, true), (0b100, false),
      ]
      for step in trace {
        set.signalChanged(step.word, post: post)
        oracleSignal(step.word)
        if step.take {
          _ = set.completionTaken(ticket, currentSignals: step.word, post: post)
          oracleTaken()
        }
      }
      XCTAssertEqual(posts, oraclePosts)
      XCTAssertNotNil(set.cancel(ticket))
    }
  }

  func testZeroMaskObserversArmButNeverPublishAndStillCancelExactly() {
    withObserverSet(3) { set in
      let port = observerPort(0x7500)
      var posts: [(key: UInt64, signals: UInt32)] = []
      let post: (SignalPosting) -> Void = { posts.append((key: $0.key, signals: $0.signals)) }

      guard case .armed(let once, delivered: false) = set.arm(
        signals: 0, mode: .once, port: port, key: 50,
        currentSignals: .max, post: post)
      else { return XCTFail("zero-mask one-shot observer did not arm") }
      guard case .armed(let repeating, delivered: false) = set.arm(
        signals: 0, mode: .repeating, port: port, key: 51,
        currentSignals: .max, post: post)
      else { return XCTFail("zero-mask repeating observer did not arm") }
      guard case .armed(_, delivered: false) = set.arm(
        signals: 0, mode: .edge, port: port, key: 52,
        currentSignals: .max, post: post)
      else { return XCTFail("zero-mask edge observer did not arm") }
      XCTAssertEqual(set.armedCount(), 3)

      set.signalChanged(.max, post: post)
      XCTAssertTrue(posts.isEmpty)
      XCTAssertEqual(
        set.completionTaken(repeating, currentSignals: .max, post: post), .stale,
        "a zero-mask repeating observer has no completion to take")
      XCTAssertTrue(posts.isEmpty)

      guard let onceEnd = set.cancel(once) else { return XCTFail("zero-mask one-shot was not cancellable") }
      XCTAssertEqual(onceEnd.key, 50)
      XCTAssertFalse(onceEnd.completionInFlight)
      XCTAssertEqual(set.armedCount(), 2)

      var drained: [UInt64] = []
      set.drain { drained.append($0.key) }
      XCTAssertEqual(drained, [51, 52])
      XCTAssertTrue(posts.isEmpty)
      XCTAssertEqual(set.armedCount(), 0)
    }
  }

  func testEdgeCompletionAcknowledgementBenchmarkAtObjectObserverScale() {
    // Edge acknowledgement is a direct generationed-slot operation even when
    // thousands of armed observers surround it. The recycle is deliberately
    // included: cancellation, rearm and the bounded signal-publication scans
    // keep every repetition honest, so a hidden observer-storage scan or
    // generation-table walk in the acknowledgement path remains visible.
    let capacity = 2048
    withObserverSet(capacity) { set in
      let port = observerPort(0x9100)
      var tickets: [SignalObserverTicket] = []
      tickets.reserveCapacity(capacity)
      for key in 0..<capacity {
        guard case .armed(let ticket, delivered: false) = set.arm(
          signals: 1, mode: .edge, port: port, key: UInt64(key),
          currentSignals: 0, post: { _ in })
        else { return XCTFail("edge acknowledgement benchmark population did not arm") }
        tickets.append(ticket)
      }

      // First publication is the in-flight completion; clear plus rise then
      // becomes pending evidence behind that completion. The measured loop
      // therefore exercises the pending-union delivery branch rather than only
      // the no-delivery fast path.
      set.signalChanged(1, post: { _ in })
      set.signalChanged(0, post: { _ in })
      set.signalChanged(1, post: { _ in })

      var delivered: UInt64 = 0
      var recycled: UInt64 = 0
      measureKernelOperations {
        for index in tickets.indices {
          XCTAssertEqual(
            set.completionTaken(tickets[index], currentSignals: 1, post: { posting in
              XCTAssertEqual(posting.signals, 1)
              XCTAssertFalse(posting.terminal)
              delivered &+= 1
            }),
            .acknowledged(delivered: true))
          XCTAssertNotNil(set.cancel(tickets[index]))
          recycled &+= 1
          guard case .armed(let replacement, delivered: false) = set.arm(
            signals: 1, mode: .edge, port: port, key: UInt64(index),
            currentSignals: 0, post: { _ in })
          else {
            XCTFail("edge acknowledgement benchmark recycling failed")
            return
          }
          tickets[index] = replacement
        }
        set.signalChanged(1, post: { _ in })
        set.signalChanged(0, post: { _ in })
        set.signalChanged(1, post: { _ in })
      }
      XCTAssertEqual(delivered % UInt64(capacity), 0)
      XCTAssertEqual(recycled % UInt64(capacity), 0)
      XCTAssertEqual(set.armedCount(), capacity)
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
