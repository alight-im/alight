import TarwinIPC
import XCTest

final class CompletionPortTests: XCTestCase {
  /// Whoever is handed an operation by a cancellation or a rearm can route
  /// it to its owner: the operation carries the object and the completion
  /// kind it was reserved with.
  func testAnOperationNamesItsSourceAndKind() {
    var slab = [PortSlot](repeating: PortSlot(), count: 4)
    slab.withUnsafeMutableBufferPointer {
      var port = CompletionPort(storage: $0)!
      let signal = port.reserve(object: 70, key: 1, kind: 1, repeating: true, attachment: 9)!
      let timer = port.reserve(object: 80, key: 1, kind: 2)!
      XCTAssertEqual([signal.source, timer.source], [70, 80])
      XCTAssertNotEqual(signal.kind, timer.kind)
      XCTAssertNotEqual(signal.completionKey, 0)
      XCTAssertNotEqual(timer.completionKey, 0)
      XCTAssertNotEqual(signal.completionKey, timer.completionKey)
      var scheduled: [PortOperation] = []
      XCTAssertEqual(port.cancelWithSource(key: 1) { _, op in scheduled.append(op) }, 2)
      XCTAssertEqual(Set(scheduled.map(\.source)), [70, 80])
      XCTAssertEqual(scheduled.first { $0.source == 70 }?.kind, signal.kind)
      XCTAssertEqual(scheduled.first { $0.source == 70 }, signal)
    }
  }
  func testRingPulseNeedsRealConsumerAdvanceOnTheBoundMapping() {
    let m = SharedMemory(stride: 64)
    let other = SharedMemory(stride: 64)
    defer { withExtendedLifetime((m, other)) {} }
    var p = RingEndpoint(fresh: m.view, completion: true, producer: true)!
    var c = RingEndpoint(fresh: m.view, completion: true, producer: false)!
    var wrong = RingEndpoint(fresh: other.view, completion: true, producer: true)!
    var slab = [PortSlot](repeating: PortSlot(), count: 2)
    slab.withUnsafeMutableBufferPointer {
      var port = CompletionPort(storage: $0)!
      let op = port.reserve(object: 8, key: 5, kind: 1, repeating: true)!
      XCTAssertEqual(port.more(op, at: 1, PortPacket()), .committed(wake: 1))
      XCTAssertEqual(port.publishNext(to: &p) { _ in XCTFail() }, .transferred(notifyPeer: false))
      XCTAssertNil(port.acknowledgeConsumed(from: &p) { _ in XCTFail() })
      XCTAssertEqual(port.acknowledgeConsumed(from: &wrong) { _ in XCTFail() }, .wrongSide)
      XCTAssertEqual(port.more(op, at: 2, PortPacket()), .inFlight)
      var record = RingRecord()
      XCTAssertEqual(c.pop(into: &record), .transferred(notifyPeer: false))
      var consumed: [PortOperation] = []
      XCTAssertNil(port.acknowledgeConsumed(from: &p) { consumed.append($0) })
      XCTAssertEqual(consumed, [op])
      XCTAssertEqual(port.more(op, at: 3, PortPacket()), .committed(wake: 1))
      XCTAssertEqual(port.publishNext(to: &p), .transferred(notifyPeer: false))
      m.cells[Int(RingFormat.completionConsumer / 4)].store(10, ordering: .releasing)
      XCTAssertEqual(port.acknowledgeConsumed(from: &p) { _ in XCTFail() }, .invalidPeer)
      XCTAssertEqual(port.more(op, at: 4, PortPacket()), .inFlight)
    }
  }
  func testReservedPulseCreditAndCancellationAfterDelivery() {
    var slab = [PortSlot](repeating: PortSlot(), count: 2)
    slab.withUnsafeMutableBufferPointer {
      var port = CompletionPort(storage: $0)!
      let owner = OperationHandle(process: 1, name: 2)!
      let op = port.reserve(object: 7, key: 42, kind: 1, owner: owner, repeating: true)!
      var packet = PortPacket()
      packet.result0 = 8
      XCTAssertFalse(port.post(packet))
      XCTAssertEqual(port.more(op, at: 1, packet), .committed(wake: 1))
      XCTAssertEqual(port.more(op, at: 2, packet), .inFlight)
      var rearmed: [PortOperation] = []
      let first = port.take { rearmed.append($0) }!
      XCTAssertEqual(
        [first.key, UInt64(first.kind), UInt64(first.flags), first.result0, first.timestamp],
        [42, 1, 1, 8, 1])
      XCTAssertEqual(rearmed, [op])
      XCTAssertFalse(port.post(packet))
      XCTAssertEqual(port.more(op, at: 3, packet), .committed(wake: 1))
      XCTAssertEqual(port.cancel(owner: owner) { XCTAssertEqual($0, op) }, 1)
      XCTAssertEqual(port.more(op, at: 4, packet), .inactive)
      XCTAssertEqual(
        port.finish(op, at: 5) {
          XCTFail()
          return packet
        }, 1)
      XCTAssertEqual(port.take { _ in XCTFail() }?.flags, 1)
      let terminal = port.take { _ in XCTFail() }!
      XCTAssertEqual([UInt64(terminal.error), UInt64(terminal.flags), terminal.key], [26, 0, 42])
      XCTAssertEqual(port.more(op, at: 6, packet), .inactive)
      XCTAssertNotNil(port.reserve(object: 3, key: 2, kind: 1, repeating: true))
    }
  }

  func testPulseOrderBeforeFirstResultAndNoPartialReserve() {
    var slab = [PortSlot](repeating: PortSlot(), count: 4)
    slab.withUnsafeMutableBufferPointer {
      var port = CompletionPort(storage: $0)!
      let a = port.reserve(object: 5, key: 1, kind: 2)!
      let b = port.reserve(object: 5, key: 2, kind: 1, repeating: true)!
      XCTAssertNil(port.reserve(object: 1, key: 4, kind: 1, repeating: true))
      let c = port.reserve(object: 5, key: 3, kind: 3)!
      XCTAssertEqual(port.finish(c, at: 1) { PortPacket() }, 0)
      XCTAssertEqual(port.more(b, at: 2, PortPacket()), .committed(wake: 0))
      XCTAssertEqual(port.finish(a, at: 3) { PortPacket() }, 3)
      XCTAssertEqual((0..<3).map { _ in port.take()?.key }, [1, 2, 3])
      XCTAssertEqual(port.finish(b, at: 4) { PortPacket() }, 1)
      XCTAssertEqual(port.take()?.flags, 0)
      let d = port.reserve(object: 5, key: 4, kind: 1, repeating: true)!
      let e = port.reserve(object: 5, key: 5, kind: 1, repeating: true)!
      XCTAssertEqual(port.cancel(key: 5) { XCTAssertEqual($0, e) }, 1)
      XCTAssertEqual(
        port.finish(e, at: 6) {
          XCTFail()
          return PortPacket()
        }, 0)
      XCTAssertEqual(port.more(d, at: 7, PortPacket()), .committed(wake: 2))
      XCTAssertEqual(port.take()?.key, 4)
      XCTAssertEqual(port.take()?.error, 26)
      port.close()
      XCTAssertEqual(port.more(d, at: 8, PortPacket()), .inactive)
    }
  }
  func testPerObjectOrderAndCollidingBuckets() {
    var slab = [PortSlot](repeating: PortSlot(), count: 4)
    slab.withUnsafeMutableBufferPointer { storage in
      var port = CompletionPort(storage: storage)!
      let a = port.reserve(object: 1, key: 1, kind: 2)!
      let b = port.reserve(object: 5, key: 2, kind: 2)!
      let c = port.reserve(object: 1, key: 3, kind: 1)!
      let d = port.reserve(object: 1, key: 4, kind: 2)!
      XCTAssertFalse(port.post(PortPacket()))
      XCTAssertEqual(port.finish(c, at: 10) { PortPacket() }, 0)
      XCTAssertEqual(port.finish(d, at: 11) { PortPacket() }, 0)
      XCTAssertEqual(port.finish(b, at: 12) { PortPacket() }, 1)
      XCTAssertEqual(port.take()?.key, 2)
      let e = port.reserve(object: 9, key: 5, kind: 1)!
      XCTAssertEqual(
        port.finish(b, at: 13) {
          XCTFail("recycled slot")
          return PortPacket()
        }, 0)
      XCTAssertEqual(port.finish(a, at: 14) { PortPacket() }, 3)
      XCTAssertEqual(port.finish(e, at: 15) { PortPacket() }, 1)
      XCTAssertEqual((0..<4).compactMap { _ in port.take()?.key }, [1, 3, 4, 5])
      XCTAssertNil(port.take())
    }
  }

  /// Keys 4 and 5 share a mixed bucket in an eight-slot slab. Finishing one
  /// operation must unlink exactly that node; cancellation then sees only the
  /// surviving exact key or exact owner, including after slot reuse.
  func testCancellationIndexesSurviveFinishCollisionAndReuse() {
    var slab = [PortSlot](repeating: PortSlot(), count: 8)
    slab.withUnsafeMutableBufferPointer { storage in
      var port = CompletionPort(storage: storage)!
      let ownerA = OperationHandle(process: 10, name: 20)!
      let ownerB = OperationHandle(process: 10, name: 21)!
      let a = port.reserve(object: 10, key: 4, kind: 1, owner: ownerA)!
      let b = port.reserve(object: 11, key: 5, kind: 2, owner: ownerB)!
      let c = port.reserve(object: 12, key: 4, kind: 3, owner: ownerA)!
      XCTAssertEqual(port.finish(a, at: 1) { PortPacket() }, 1)
      XCTAssertEqual(port.take()?.key, 4)
      var scheduled: [PortOperation] = []
      XCTAssertEqual(port.cancel(key: 4) { scheduled.append($0) }, 1)
      XCTAssertEqual(scheduled, [c])
      XCTAssertEqual(
        port.finish(c, at: 2) {
          XCTFail("cancelled")
          return PortPacket()
        }, 1)
      XCTAssertEqual(port.take()?.error, 26)
      XCTAssertEqual(port.finish(b, at: 3) { PortPacket() }, 1)
      XCTAssertEqual(port.take()?.key, 5)

      let d = port.reserve(object: 20, key: 7, kind: 1, owner: ownerA)!
      let e = port.reserve(object: 21, key: 7, kind: 2, owner: ownerB)!
      scheduled.removeAll()
      XCTAssertEqual(port.cancel(owner: ownerA) { scheduled.append($0) }, 1)
      XCTAssertEqual(scheduled, [d])
      XCTAssertEqual(
        port.finish(d, at: 4) {
          XCTFail("cancelled")
          return PortPacket()
        }, 1)
      XCTAssertEqual(port.take()?.error, 26)
      XCTAssertEqual(port.finish(e, at: 5) { PortPacket() }, 1)
      XCTAssertEqual(port.take()?.error, 0)

      // A backend destruction acknowledgement can arrive without a preceding
      // Port.cancel. It must leave the cancellation index exactly as if the
      // operation had been explicitly cancelled, even across slot reuse.
      let x = port.reserve(object: 30, key: 6, kind: 1, owner: ownerA)!
      let y = port.reserve(object: 31, key: 6, kind: 1, owner: ownerA)!
      XCTAssertEqual(port.finishCancellation(x, at: 6, destroying: true), 1)
      XCTAssertEqual(port.take()?.error, 26)
      let z = port.reserve(object: 32, key: 6, kind: 1, owner: ownerA)!
      scheduled.removeAll()
      XCTAssertEqual(port.cancel(key: 6) { scheduled.append($0) }, 2)
      XCTAssertEqual(scheduled, [y, z])
    }
  }

  /// Each reservation made through a handle name is reported once, with the
  /// slot it took; one that ended before it was reported, or was made
  /// through no name, reports no owner, and a slot used again is reported
  /// again.
  func testReservationsThroughANameAreReportedOnce() {
    var storage = [PortSlot](repeating: PortSlot(), count: 2)
    storage.withUnsafeMutableBufferPointer { slab in
      var port = CompletionPort(storage: slab)!
      let a = OperationHandle(process: 1, name: 5)!
      let b = OperationHandle(process: 1, name: 6)!
      XCTAssertNil(port.takeNewOwner())
      let first = port.reserve(object: 10, key: 1, kind: 1, owner: a)!
      XCTAssertNotNil(port.reserve(object: 11, key: 2, kind: 1))
      var reported = port.takeNewOwner()
      XCTAssertEqual(reported?.owner, a)
      XCTAssertNil(port.takeNewOwner())
      guard let slot = reported?.slot else { return XCTFail() }

      // Ended before anyone asked: the slot is reported, its owner is not.
      XCTAssertEqual(port.finish(first, at: 1) { PortPacket() }, 1)
      XCTAssertNotNil(port.take())
      let second = port.reserve(object: 10, key: 3, kind: 1, owner: b)!
      XCTAssertEqual(port.finish(second, at: 2) { PortPacket() }, 1)
      reported = port.takeNewOwner()
      XCTAssertEqual(reported?.slot, slot)
      XCTAssertNil(reported?.owner)
      XCTAssertNil(port.takeNewOwner())

      // The slot's next reservation is reported with its own owner.
      XCTAssertNotNil(port.take())
      XCTAssertNotNil(port.reserve(object: 10, key: 4, kind: 1, owner: b))
      reported = port.takeNewOwner()
      XCTAssertEqual(reported?.slot, slot)
      XCTAssertEqual(reported?.owner, b)
      XCTAssertNil(port.takeNewOwner())
    }
  }

  func testCancelWaitsForProviderAndDoesNotInstallResults() {
    var slab = [PortSlot](repeating: PortSlot(), count: 3)
    slab.withUnsafeMutableBufferPointer { storage in
      var port = CompletionPort(storage: storage)!
      let a = port.reserve(object: 1, key: 99, kind: 1)!
      let b = port.reserve(object: 2, key: 99, kind: 3)!
      let c = port.reserve(object: 3, key: 98, kind: 4)!
      var scheduled: [PortOperation] = []
      XCTAssertEqual(port.cancel(key: 99) { scheduled.append($0) }, 2)
      XCTAssertEqual(scheduled, [a, b])
      XCTAssertEqual(port.cancel(key: 99) { _ in XCTFail("duplicate cancel") }, 0)
      XCTAssertNil(port.take())
      for (op, kind) in [(b, UInt32(3)), (a, UInt32(1))] {
        XCTAssertEqual(
          port.finish(op, at: 77) {
            XCTFail("cancelled")
            return PortPacket()
          }, 1)
        let p = port.take()!
        XCTAssertEqual(p.key, 99)
        XCTAssertEqual(p.error, 26)
        XCTAssertEqual(p.subsystem, 1)
        XCTAssertEqual(p.kind, kind)
        XCTAssertEqual(p.result0, 0)
        XCTAssertEqual(p.timestamp, 77)
      }
      port.close()
      XCTAssertEqual(
        port.finish(c, at: 78) {
          XCTFail("closed")
          return PortPacket()
        }, 0)
      XCTAssertNil(port.reserve(object: 1, key: 1, kind: 4))
      XCTAssertFalse(port.post(PortPacket()))
    }
  }

  func testRingPressureKeepsPacketAndWireFields() {
    let memory = SharedMemory(stride: 64)
    defer { withExtendedLifetime(memory) {} }
    var p = RingEndpoint(fresh: memory.view, completion: true, producer: true)!
    var c = RingEndpoint(fresh: memory.view, completion: true, producer: false)!
    var submission = RingEndpoint(fresh: memory.view, completion: false, producer: true)!
    var slab = [PortSlot()]
    slab.withUnsafeMutableBufferPointer { storage in
      var port = CompletionPort(storage: storage)!
      var user = PortPacket()
      user.kind = 9
      for i in 0..<64 {
        user.key = UInt64(i)
        XCTAssertTrue(port.post(user))
        XCTAssertEqual(port.publishNext(to: &p), .transferred(notifyPeer: false))
      }
      let op = port.reserve(object: 1, key: 0x1234_5678_0000_0000, kind: 11)!
      user.error = 4
      user.subsystem = 10
      user.errorFlags = 1
      user.detail = 0x1122_3344_5566_7788
      user.result0 = 99
      user.result1 = 73
      user.aux = 88
      XCTAssertEqual(port.finish(op, at: 999) { user }, 1)
      XCTAssertEqual(port.publishNext(to: &submission), .wrongSide)
      XCTAssertEqual(port.publishNext(to: &p), .wait)
      XCTAssertEqual(port.available, 1)
      var r = RingRecord()
      for i in 0..<64 {
        XCTAssertEqual(c.pop(into: &r), .transferred(notifyPeer: true))
        XCTAssertEqual(r.words[0], UInt32(i))
        XCTAssertEqual(r.words[6], 0)
      }
      XCTAssertEqual(port.publishNext(to: &p), .transferred(notifyPeer: false))
      XCTAssertEqual(port.available, 0)
      XCTAssertEqual(c.pop(into: &r), .transferred(notifyPeer: false))
      XCTAssertEqual(
        (0..<16).map { r.words[$0] },
        [
          0, 0x1234_5678, 4, 0x1000a, 0x5566_7788, 0x1122_3344, 11, 0, 0, 0, 73, 0, 88, 0, 999, 0,
        ])
      XCTAssertNil(port.publishNext(to: &p))
    }
  }

  /// Closing a port disarms exactly the signal operations their backends
  /// still own: pending and cancelling ones, not operations that already
  /// finished and not other completion kinds. Completed packets are simply
  /// discarded; the close itself never becomes backend cancellation.
  func testCloseDisarmsExactlyTheLiveSignalOperations() {
    var slab = [PortSlot](repeating: PortSlot(), count: 16)
    slab.withUnsafeMutableBufferPointer { storage in
      var port = CompletionPort(storage: storage)!
      let finished = port.reserve(object: 10, key: 1, kind: 1)!
      XCTAssertEqual(port.finish(finished, at: 1) { PortPacket() }, 1)
      XCTAssertNotNil(port.take())

      let pendingSignal = port.reserve(object: 11, key: 2, kind: 1, attachment: 21)!
      let pendingTimer = port.reserve(object: 12, key: 3, kind: 2)!
      let cancellingSignal = port.reserve(object: 13, key: 4, kind: 1, attachment: 23)!
      var scheduled: [PortOperation] = []
      XCTAssertEqual(port.cancel(key: 4) { scheduled.append($0) }, 1)
      XCTAssertEqual(scheduled, [cancellingSignal])

      var disarmed: [PortOperation] = []
      var objects: [UInt64] = []
      port.close { object, operation in
        objects.append(object)
        disarmed.append(operation)
      }
      XCTAssertEqual(Set(objects), [11, 13])
      XCTAssertEqual(disarmed.count, 2)
      XCTAssertTrue(disarmed.contains(pendingSignal))
      XCTAssertTrue(disarmed.contains(cancellingSignal))
      XCTAssertFalse(disarmed.contains(pendingTimer))
      XCTAssertFalse(disarmed.contains(finished))
      XCTAssertEqual(port.available, 0)
      XCTAssertNil(port.take())
    }
  }

  /// A completion popped from a ring is decoded through the same canonical
  /// packet spelling the kernel encodes. This keeps every userspace consumer
  /// from depending on private word positions.
  func testCompletionPacketRoundTripsThroughRingRecord() {
    var packet = PortPacket()
    packet.key = 0x1122_3344_5566_7788
    packet.error = 4
    packet.subsystem = 10
    packet.errorFlags = 1
    packet.detail = 0xaabb_ccdd_eeff_0011
    packet.kind = 11
    packet.flags = 3
    packet.result0 = 73
    packet.result1 = 74
    packet.aux = 88
    packet.timestamp = 999
    let decoded = PortPacket(record: packet.record())
    XCTAssertEqual(decoded.key, packet.key)
    XCTAssertEqual(decoded.error, packet.error)
    XCTAssertEqual(decoded.subsystem, packet.subsystem)
    XCTAssertEqual(decoded.errorFlags, packet.errorFlags)
    XCTAssertEqual(decoded.detail, packet.detail)
    XCTAssertEqual(decoded.kind, packet.kind)
    XCTAssertEqual(decoded.flags, packet.flags)
    XCTAssertEqual(decoded.result0, packet.result0)
    XCTAssertEqual(decoded.result1, packet.result1)
    XCTAssertEqual(decoded.aux, packet.aux)
    XCTAssertEqual(decoded.timestamp, packet.timestamp)
  }

}
