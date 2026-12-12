import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class InterfaceTxTests: XCTestCase {
  func testRestartKeepsPinsAndPacingButNeverReplaysPublishedDatagrams() {
    withUnsafeTemporaryAllocation(of: TxSlot.self, capacity: 4) { slots in
      withUnsafeTemporaryAllocation(of: TxFlow.self, capacity: 3) { flows in
        slots.initialize(repeating: TxSlot())
        flows.initialize(repeating: TxFlow())
        defer {
          slots.deinitialize()
          flows.deinitialize()
        }
        var q = InterfaceTxQueue(packets: slots, flows: flows)
        let allow: (UInt64, UInt64) -> Bool = { $0 == 1 && $1 != 0 }
        var pins = Set<UInt64>()
        var done = [UInt64: TxDisposition]()
        let pin: (UInt64, UInt64, UInt64, UInt32) -> UInt64 = { _, m, _, _ in
          pins.insert(m)
          return m
        }
        let finish: (UInt64, UInt64, TxDisposition) -> Void = { id, m, result in
          XCTAssertNotNil(pins.remove(m))
          done[id] = result
        }
        func p(_ f: UInt64, _ m: UInt64, _ time: UInt64, _ bg: Bool) -> TxPacket {
          TxPacket(
            process: 1, flow: f, memory: m, offset: 0, bytes: 100, notBefore: time, background: bg)
        }
        let background = q.enqueue(p(2, 51, 0, true), allowed: allow, pin: pin)
        let first = q.enqueue(p(1, 52, 10, false), allowed: allow, pin: pin)
        let next = q.enqueue(p(1, 53, 0, false), allowed: allow, pin: pin)
        XCTAssertTrue(q.dispatch(now: 9, congested: true) { _, id, _, _ in id == background })
        XCTAssertFalse(q.dispatch(now: 10, congested: true) { _, _, _, _ in false })
        XCTAssertTrue(q.dispatch(now: 10, congested: true) { _, id, _, _ in id == first })
        q.stop()
        XCTAssertFalse(q.recover(removed: false, drainOldDomain: { false }, retire: finish))
        XCTAssertEqual(pins.count, 3)
        XCTAssertTrue(q.recover(removed: false, drainOldDomain: { true }, retire: finish))
        XCTAssertEqual(done[first], .inFlightLost)
        XCTAssertEqual(done[background], .inFlightLost)
        XCTAssertFalse(q.complete(epoch: 1, key: next, retire: finish))
        XCTAssertTrue(
          q.dispatch(now: 10, congested: false) { epoch, id, m, _ in
            epoch == 2 && id == next && m == 53
          })
        XCTAssertTrue(q.complete(epoch: 2, key: next, retire: finish))
        XCTAssertTrue(pins.isEmpty)
        let removed = q.enqueue(p(1, 54, 0, false), allowed: allow, pin: pin)
        q.stop()
        XCTAssertTrue(q.recover(removed: true, drainOldDomain: { true }, retire: finish))
        XCTAssertEqual(done[removed], .deviceRemoved)
        XCTAssertTrue(pins.isEmpty)
        XCTAssertEqual(q.enqueue(p(1, 55, 0, false), allowed: allow, pin: pin), 0)
      }
    }
  }

  /// §21.5: the queue learns congestion from the wire refusing a due packet,
  /// and Background packets then wait for every other due packet.
  func testBackgroundYieldsOnceTheWireRefusesADuePacket() {
    withUnsafeTemporaryAllocation(of: TxSlot.self, capacity: 8) { slots in
      withUnsafeTemporaryAllocation(of: TxFlow.self, capacity: 4) { flows in
        slots.initialize(repeating: TxSlot())
        flows.initialize(repeating: TxFlow())
        defer {
          slots.deinitialize()
          flows.deinitialize()
        }
        var q = InterfaceTxQueue(packets: slots, flows: flows)
        let pin: (UInt64, UInt64, UInt64, UInt32) -> UInt64 = { _, m, _, _ in m }
        func packet(_ flow: UInt64, _ memory: UInt64, _ background: Bool) -> TxPacket {
          TxPacket(
            process: 1, flow: flow, memory: memory, offset: 0, bytes: 100, notBefore: 0,
            background: background)
        }
        // The Background flow queued first, so fair queueing alone serves it first.
        let quietOne = q.enqueue(packet(1, 11, true), allowed: { _, _ in true }, pin: pin)
        let quietTwo = q.enqueue(packet(1, 12, true), allowed: { _, _ in true }, pin: pin)
        var sent = [UInt64]()
        XCTAssertTrue(q.dispatch(now: 0, congested: false) { _, key, _, _ in sent.append(key); return true })
        XCTAssertEqual(sent, [quietOne])
        XCTAssertFalse(q.backlogged)
        let other = q.enqueue(packet(2, 13, false), allowed: { _, _ in true }, pin: pin)
        let later = q.enqueue(packet(3, 14, false), allowed: { _, _ in true }, pin: pin)
        // The ring is full: nothing leaves, and the link is now congested.
        XCTAssertFalse(q.dispatch(now: 0, congested: false) { _, _, _, _ in false })
        XCTAssertTrue(q.backlogged)
        while q.dispatch(now: 0, congested: false, publish: { _, key, _, _ in sent.append(key); return true }) {}
        XCTAssertEqual(sent, [quietOne, other, later, quietTwo])
        // Everything due has left: the congestion is over.
        XCTAssertFalse(q.backlogged)
      }
    }
  }

  func testNextDepartureTracksFifoHeadsWithoutAnExtraScan() {
    withUnsafeTemporaryAllocation(of: TxSlot.self, capacity: 4) { slots in
      withUnsafeTemporaryAllocation(of: TxFlow.self, capacity: 3) { flows in
        slots.initialize(repeating: TxSlot())
        flows.initialize(repeating: TxFlow())
        defer {
          slots.deinitialize()
          flows.deinitialize()
        }
        var q = InterfaceTxQueue(packets: slots, flows: flows)
        let pin: (UInt64, UInt64, UInt64, UInt32) -> UInt64 = { _, m, _, _ in m }
        func packet(_ flow: UInt64, _ memory: UInt64, _ notBefore: UInt64) -> TxPacket {
          TxPacket(
            process: 1, flow: flow, memory: memory, offset: 0, bytes: 100,
            notBefore: notBefore, background: false)
        }
        XCTAssertNil(q.nextDeparture())
        XCTAssertNotEqual(q.enqueue(packet(2, 11, 50), allowed: { _, _ in true }, pin: pin), 0)
        XCTAssertEqual(q.nextDeparture(), 50)
        XCTAssertNotEqual(q.enqueue(packet(1, 12, 100), allowed: { _, _ in true }, pin: pin), 0)
        XCTAssertEqual(q.nextDeparture(), 50)
        // A later packet in the same FIFO is not a head yet, even when its
        // caller supplied an earlier time. It becomes visible exactly when
        // the preceding head publishes.
        XCTAssertNotEqual(q.enqueue(packet(2, 13, 75), allowed: { _, _ in true }, pin: pin), 0)
        XCTAssertEqual(q.nextDeparture(), 50)
        XCTAssertTrue(q.dispatch(now: 50, congested: false) { _, _, _, _ in true })
        XCTAssertEqual(q.nextDeparture(), 75)
      }
    }
  }
}
