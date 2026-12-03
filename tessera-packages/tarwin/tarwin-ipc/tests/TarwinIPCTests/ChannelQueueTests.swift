import TarwinIPC
import TarwinIPCChannels
import TarwinObject
import TarwinSched
import XCTest

/// A transfer owner for messages that are all copied.
private struct NoTransfers: ChannelPageTransfers {
  var pageSize: UInt64 { 4096 }
  mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    .internalFailure
  }
  mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool { false }
  mutating func releaseCopyOnWrite(_ token: UInt64) {}
}

private final class Pair {
  let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 2)
  let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 8, alignment: 8)
  let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: 128)
  let sendCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 8)
  let receiveCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
  let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  var src: HandleTable
  var dst: HandleTable
  var queue: ChannelQueue
  init() {
    lengths.initialize(repeating: ChannelSize())
    src = HandleTable(storage: sendCells, salt: 2)!
    dst = HandleTable(storage: receiveCells, salt: 3)!
    queue = ChannelQueue(lengths: lengths, bytes: payload, grants: grants)!
    header.initialize(
      to: ObjectHeader(source: KoidSource(), ownerJob: 1, kind: TarwinKind.port, maximumRights: 7)!)
  }
  deinit {
    queue.closeReceiver { _ in XCTFail("caller still live") }
    src.drain { _ in XCTFail() }
    dst.drain { _ in XCTFail() }
    XCTAssertEqual(header.pointee.release(), .destroy)
    header.deinitialize(count: 1)
    header.deallocate()
    sendCells.deinitialize()
    sendCells.deallocate()
    receiveCells.deinitialize()
    receiveCells.deallocate()
    grants.deallocate()
    lengths.deinitialize()
    lengths.deallocate()
    payload.deallocate()
  }
  func name(_ rights: UInt64 = 7) -> UInt64 {
    guard case .installed(let n) = src.install(header, rights: rights) else {
      XCTFail()
      return 0
    }
    return n
  }
  func write(_ bytes: [UInt8], _ names: [UInt64] = [], invalidate: (UInt64) -> Void = { _ in })
    -> ChannelStatus
  {
    bytes.withUnsafeBytes { b in
      names.withUnsafeBufferPointer { n in
        queue.write(b, names: n, from: &src, invalidate: invalidate) { _ in XCTFail() }
      }
    }
  }
  func read(_ byteCapacity: Int, _ nameCapacity: Int) -> (ChannelStatus, [UInt8], [UInt64]) {
    var data = [UInt8](repeating: 0xcc, count: byteCapacity)
    var names = [UInt64](repeating: 0, count: nameCapacity)
    var size = ChannelSize()
    let status = data.withUnsafeMutableBytes { b in
      names.withUnsafeMutableBufferPointer { n in
        queue.read(into: b, names: n, to: &dst, size: &size)
      }
    }
    if status != .ok {
      XCTAssertTrue(data.allSatisfy { $0 == 0xcc })
      XCTAssertTrue(names.allSatisfy { $0 == 0 })
    }
    return (status, Array(data.prefix(size.bytes)), Array(names.prefix(size.handles)))
  }
}

final class ChannelQueueTests: XCTestCase {
  func testProductionSchedulerBridgeConformsToDirectSwitchBoundary() {
    func require<CPU: DirectSwitchCPU & ~Copyable>(_: CPU.Type) {}
    require(BootstrapCPU.self)
  }

  func testProductionSchedulerDirectRoundTripDonatesAndSwitchesBack() {
    let pair = Pair()
    withPair { q, _ in
      let serviceHead = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
      serviceHead.initialize(
        to: ObjectHeader(
          source: KoidSource(), ownerJob: 1, kind: TarwinKind.service, maximumRights: 0)!)
      defer {
        XCTAssertEqual(serviceHead.pointee.release(), .destroy)
        serviceHead.deinitialize(count: 1)
        serviceHead.deallocate()
      }
      var cpu = BootstrapCPU(now: 0, identity: 1)
      XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.background))
      XCTAssertTrue(cpu.create(id: 2, qos: SchedClass.interactive))
      XCTAssertTrue(cpu.wake(1, now: 0))
      XCTAssertEqual(cpu.select(now: 0), 1)

      let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 8)
      let names = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 8)
      let sizes = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 2)
      bytes.initializeMemory(as: UInt8.self, repeating: 0xcc)
      names.initialize(repeating: 0)
      sizes.initialize(repeating: ChannelSize())
      defer {
        bytes.deallocate()
        names.deinitialize()
        names.deallocate()
        sizes.deinitialize()
        sizes.deallocate()
      }
      func area(_ i: Int, _ table: borrowing HandleTable) -> ServiceArea {
        ServiceArea(
          bytes: .init(rebasing: bytes[i * 128..<(i + 1) * 128]),
          names: .init(rebasing: names[i * 4..<(i + 1) * 4]), size: sizes.baseAddress! + i,
          table: table)
      }
      guard let service = ServiceEnd(object: .init(serviceHead), pair: q, end: .b),
        let wait = q.waitForRequest(service: service, into: area(1, pair.dst), cpu: &cpu, now: 0)
      else { return XCTFail() }
      XCTAssertTrue(cpu.wake(2, now: 0))
      XCTAssertEqual(cpu.select(now: 0), 2)

      var pending: DirectServiceCall<BootstrapCPU>?
      let noNames = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
      pending = q.directCall(
        service: service, from: .a, waiting: wait, transaction: 7, deadline: 20, now: 1, cpu: &cpu,
        message: wireRequestMessage(7, byteCount: 64, fill: 29), replyTo: area(0, pair.src),
        sender: &pair.src, receiver: &pair.dst, invalidate: { _ in XCTFail() })
      guard var call = consume pending else { return XCTFail() }
      XCTAssertEqual(cpu.running, 1)
      XCTAssertEqual(cpu.charging, 2)
      XCTAssertEqual(sizes[1].bytes, 64)
      XCTAssertEqual(bytes[191], 29)
      XCTAssertNil(q.peek(at: .b))

      XCTAssertTrue(
        call.reply(
          transaction: 7, channel: &q, now: 2, cpu: &cpu,
          message: wireReplyMessage(7, byteCount: 64, fill: 29), sender: &pair.dst,
          receiver: &pair.src, invalidate: { _ in XCTFail() }))
      XCTAssertEqual(call.state, .replied)
      XCTAssertEqual(cpu.running, 2)
      XCTAssertEqual(cpu.charging, 2)
      XCTAssertEqual(sizes[0].bytes, 64)
      XCTAssertEqual(bytes[63], 29)
      XCTAssertNil(q.peek(at: .a))
    }
  }

  /// Section 32 makes 1,024 messages the default depth and 65,536 the
  /// optional upper bound. The queue itself is storage-agnostic: composition
  /// chooses the default, while a larger fixed allocation must not be rejected
  /// merely for crossing the default.
  func testExtendedMessageCapacityOptionAcceptsMoreThanDefaultDepth() {
    let count = ChannelQueue.defaultMessages + 1
    let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: count)
    lengths.initialize(repeating: ChannelSize())
    let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 1, alignment: 8)
    payload.initializeMemory(as: UInt8.self, repeating: 0)
    let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: count * 64)
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    var table = HandleTable(storage: cells, salt: 4)!
    guard var queue = ChannelQueue(lengths: lengths, bytes: payload, grants: grants) else {
      return XCTFail("extended channel queue capacity was rejected")
    }
    let emptyBytes = UnsafeRawBufferPointer(start: nil, count: 0)
    let emptyNames = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
    for _ in 0..<count {
      XCTAssertEqual(
        queue.write(emptyBytes, names: emptyNames, from: &table, invalidate: { _ in }, retire: { _ in }),
        .ok)
    }
    XCTAssertEqual(
      queue.write(emptyBytes, names: emptyNames, from: &table, invalidate: { _ in }, retire: { _ in }),
      .shouldWait)
    queue.closeReceiver { _ in XCTFail() }
    table.drain { _ in XCTFail() }
    cells.deinitialize()
    cells.deallocate()
    grants.deallocate()
    payload.deallocate()
    lengths.deinitialize()
    lengths.deallocate()
  }

  func testMoveCancelsOnlyOperationsUsingThatNameInThisProcess() {
    let p = Pair()
    let moved = p.name(6)
    let duplicate = p.name(6)
    let denied = p.name(4)
    var storage = [PortSlot](repeating: PortSlot(), count: 4)
    storage.withUnsafeMutableBufferPointer { slab in
      var port = CompletionPort(storage: slab)!
      let a = OperationHandle(process: 10, name: moved)!
      let b = OperationHandle(process: 10, name: duplicate)!
      let c = OperationHandle(process: 11, name: moved)!
      let ops = [a, b, c, a].map { port.reserve(object: 22, key: 15, kind: 1, owner: $0)! }
      var cancelled: [PortOperation] = []
      func invalidate(_ name: UInt64) {
        _ = port.cancel(owner: OperationHandle(process: 10, name: name)!) { cancelled.append($0) }
      }
      XCTAssertEqual(p.write([], [moved, denied], invalidate: invalidate), .accessDenied)
      XCTAssertTrue(cancelled.isEmpty)
      XCTAssertEqual(p.write([], [moved], invalidate: invalidate), .ok)
      XCTAssertEqual(cancelled, [ops[0], ops[3]])
      XCTAssertNil(port.take())
      for (i, op) in ops.enumerated() {
        var committed = false
        XCTAssertEqual(
          port.finish(op, at: 23) {
            committed = true
            return PortPacket()
          }, 1)
        XCTAssertEqual(committed, i == 1 || i == 2)
        XCTAssertEqual(port.take()?.error, committed ? 0 : 26)
      }
      var invalidated: [UInt64] = []
      p.queue.closeReceiver { _ in XCTFail() }
      XCTAssertEqual(p.write([], [duplicate], invalidate: { invalidated.append($0) }), .peerClosed)
      XCTAssertEqual(invalidated, [duplicate])
    }
  }
  private func withPair(_ body: (inout ChannelPair, UnsafeMutablePointer<ObjectHeader>) -> Void) {
    let heads = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 2)
    let ids = KoidSource()
    for i in 0..<2 {
      (heads + i).initialize(
        to: ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.channel, maximumRights: 7)!)
    }
    let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 2)
    lengths.initialize(repeating: ChannelSize())
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 16, alignment: 8)
    let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: 128)
    defer {
      for i in 0..<2 { XCTAssertEqual((heads + i).pointee.release(), .destroy) }
      heads.deinitialize(count: 2)
      heads.deallocate()
      lengths.deinitialize()
      lengths.deallocate()
      bytes.deallocate()
      grants.deallocate()
    }
    func queue(_ i: Int) -> ChannelQueue {
      ChannelQueue(
        lengths: .init(start: lengths.baseAddress! + i, count: 1),
        bytes: .init(start: bytes.baseAddress! + i * 8, count: 8),
        grants: .init(start: grants.baseAddress! + i * 64, count: 64))!
    }
    var q = ChannelPair(a: heads, b: heads + 1, toA: queue(0), toB: queue(1))!
    body(&q, heads)
    q.close(.a, retire: { _ in XCTFail() }, notify: { _ in })
    q.close(.b, retire: { _ in XCTFail() }, notify: { _ in })
  }
  /// A message can be destroyed unread at the head of an end (a reply to a
  /// call that was cancelled, Tarwin §16.5): the end stops being readable and
  /// the room the message held is free again.
  func testTheHeadMessageCanBeDiscardedUnread() {
    let pair = Pair()
    withPair { q, heads in
      var none = NoTransfers()
      XCTAssertFalse(q.isShut(at: .b))
      XCTAssertFalse(
        q.discardNext(at: .b, transfers: &none, retire: { _ in XCTFail() }, notify: { _ in }))
      func send(_ byte: UInt8) -> ChannelStatus {
        [byte].withUnsafeBytes {
          q.send(
            from: .a, $0, names: UnsafeBufferPointer(start: nil, count: 0), table: &pair.src,
            invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in })
        }
      }
      XCTAssertEqual(send(1), .ok)
      var notified: [UInt64] = []
      XCTAssertTrue(
        q.discardNext(
          at: .b, transfers: &none, retire: { _ in XCTFail() },
          notify: { notified.append($0.pointee.koid) }))
      XCTAssertEqual((heads + 1).pointee.signals & 1, 0)
      XCTAssertTrue(notified.contains((heads + 1).pointee.koid))
      XCTAssertNil(q.peek(at: .b))
      // The room it held is free again.
      XCTAssertEqual(send(2), .ok)
      XCTAssertEqual(q.peek(at: .b)?.bytes, 1)
      XCTAssertTrue(
        q.discardNext(at: .b, transfers: &none, retire: { _ in XCTFail() }, notify: { _ in }))
      // An end is shut once either side of it closed.
      q.close(.a, retire: { _ in XCTFail() }, notify: { _ in })
      XCTAssertTrue(q.isShut(at: .b))
      XCTAssertTrue(q.isShut(at: .a))
    }
  }

  func testPairPublishesReadinessOnTheCorrectEnd() {
    let pair = Pair()
    withPair { q, heads in
      var notified: [UInt64] = []
      XCTAssertEqual(heads.pointee.signals, 2)
      let a = pair.name(6)
      XCTAssertEqual(
        [a].withUnsafeBufferPointer { names in
          [UInt8(21)].withUnsafeBytes {
            q.send(
              from: .a, $0, names: names, table: &pair.src, invalidate: { XCTAssertEqual($0, a) },
              retire: { _ in XCTFail() }, notify: { notified.append($0.pointee.koid) })
          }
        }, .ok)
      XCTAssertEqual(heads.pointee.signals, 0)
      XCTAssertEqual((heads + 1).pointee.signals, 3)
      // The write made end b readable and end a unwritable-in-practice:
      // both transitions are reported through the notify hook exactly once.
      XCTAssertEqual(notified, [heads.pointee.koid, (heads + 1).pointee.koid])
      notified.removeAll()
      XCTAssertEqual(q.peek(at: .b)?.bytes, 1)
      XCTAssertNil(q.peek(at: .a))
      q.close(.a, retire: { _ in XCTFail() }, notify: { _ in })
      XCTAssertEqual((heads + 1).pointee.signals, 5)
      var size = ChannelSize()
      var name: UInt64 = 0
      var result: UInt8 = 0
      let status = withUnsafeMutableBytes(of: &result) { data in
        withUnsafeMutablePointer(to: &name) {
          q.receive(
            at: .b, into: data, names: .init(start: $0, count: 1), table: &pair.dst, size: &size,
            notify: { notified.append($0.pointee.koid) })
        }
      }
      XCTAssertEqual(status, .ok)
      XCTAssertEqual(result, 21)
      XCTAssertEqual((heads + 1).pointee.signals, 4)
      // The receive emptied the queue and cleared readable on end b:
      // exactly one notification, for end b alone.
      XCTAssertEqual(notified, [(heads + 1).pointee.koid])
      notified.removeAll()
      XCTAssertTrue(pair.dst.close(name) { _ in XCTFail() })
      q.close(.b, retire: { _ in XCTFail() }, notify: { _ in })
    }
  }

  func testInlineRoundTripNeverQueuesAndHandsEachGrantToTheRightTable() {
    let pair = Pair()
    withPair { q, _ in
      var cpu = DirectSwitchHarness(now: 0, identity: 1)
      for (i, qos) in [(1, UInt8(1)), (2, UInt8(5))] {
        XCTAssertTrue(cpu.create(id: UInt64(i), qos: qos))
      }
      XCTAssertTrue(cpu.wake(1, now: 0))
      XCTAssertEqual(cpu.select(now: 0), 1)
      let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 8)
      let names = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 8)
      let size = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 2)
      bytes.initializeMemory(as: UInt8.self, repeating: 0xcc)
      names.initialize(repeating: 0)
      size.initialize(repeating: ChannelSize())
      defer {
        bytes.deallocate()
        names.deinitialize()
        names.deallocate()
        size.deinitialize()
        size.deallocate()
      }
      func area(_ i: Int, _ table: borrowing HandleTable) -> ServiceArea {
        ServiceArea(
          bytes: .init(rebasing: bytes[i * 128..<(i + 1) * 128]),
          names: .init(rebasing: names[i * 4..<(i + 1) * 4]), size: size.baseAddress! + i,
          table: table)
      }
      let server = area(1, pair.dst)
      let client = area(0, pair.src)
      guard let wait = q.waitForRequest(at: .b, into: server, cpu: &cpu, now: 0)
      else { return XCTFail() }
      XCTAssertTrue(cpu.wake(2, now: 0))
      XCTAssertEqual(cpu.select(now: 0), 2)
      let source = pair.name()
      let denied = pair.name(4)
      func send(
        _ names: [UInt64], _ count: Int, _ end: ChannelEnd = .a,
        _ dst: ServiceArea? = nil
      ) -> DirectServiceCall<DirectSwitchHarness>? {
        var pending: DirectServiceCall<DirectSwitchHarness>?
        names.withUnsafeBufferPointer { n in
          let wire = wireRequestMessage(9, byteCount: max(count, 24), fill: 17)
          pending = q.directCall(
            from: end, waiting: wait, transaction: 9, deadline: 10, now: 2,
            cpu: &cpu,
            message: .init(bytes: wire.bytes, names: n), replyTo: dst ?? client,
            sender: &pair.src, receiver: &pair.dst, invalidate: { XCTAssertEqual($0, source) })
        }
        return consume pending
      }
      for (n, count, end, area): ([UInt64], Int, ChannelEnd, ServiceArea?) in [
        ([source, denied], 64, .a, nil), ([source, source], 64, .a, nil),
        ([source], 129, .a, nil), ([source], 128, .b, nil), ([source], 64, .a, server),
      ] {
        XCTAssertTrue(send(n, count, end, area) == nil)
        XCTAssertEqual(pair.src.count, 2)
        XCTAssertEqual(pair.dst.count, 0)
        XCTAssertEqual(size[1].bytes, 0)
        XCTAssertEqual(bytes[128], 0xcc)
        XCTAssertEqual(cpu.running, 2)
      }
      guard var call = send([source], 128) else { return XCTFail() }
      XCTAssertEqual(size[1].bytes, 128)
      XCTAssertEqual(size[1].handles, 1)
      XCTAssertTrue(bytes[152...].allSatisfy { $0 == 17 })
      XCTAssertNil(q.peek(at: .b))
      XCTAssertFalse(pair.src.close(source) { _ in XCTFail() })
      XCTAssertNotEqual(names[4], source)
      XCTAssertEqual(cpu.running, 1)
      XCTAssertEqual(cpu.charging, 2)
      let wireReply = wireReplyMessage(9, byteCount: 128, fill: 17)
      let reply = ServiceMessage(
        bytes: wireReply.bytes,
        names: .init(start: names.baseAddress! + 4, count: 1))
      XCTAssertFalse(
        call.reply(
          transaction: 8, channel: &q, now: 6, cpu: &cpu, message: reply,
          sender: &pair.dst, receiver: &pair.src, invalidate: { _ in XCTFail() }))
      XCTAssertEqual(bytes[0], 0xcc)
      XCTAssertTrue(
        call.reply(
          transaction: 9, channel: &q, now: 7, cpu: &cpu, message: reply,
          sender: &pair.dst, receiver: &pair.src, invalidate: { XCTAssertEqual($0, names[4]) }))
      XCTAssertEqual(call.state, .replied)
      XCTAssertEqual(size[0].bytes, 128)
      XCTAssertEqual(size[0].handles, 1)
      XCTAssertEqual(bytes[127], 17)
      XCTAssertTrue(pair.src.close(names[0]) { _ in XCTFail() })
      XCTAssertNil(q.peek(at: .a))
      XCTAssertEqual(cpu.running, 2)
      XCTAssertFalse(call.cancel(peerClosed: true, now: 10, cpu: &cpu))
      let empty = ServiceMessage(
        bytes: .init(start: nil, count: 0), names: .init(start: nil, count: 0))
      for (n, terminal) in [ServiceState.timedOut, .cancelled, .peerClosed].enumerated() {
        let now = UInt64(20 + 4 * n)
        XCTAssertTrue(cpu.sleepRunning(now: now))
        XCTAssertEqual(cpu.select(now: now), 1)
        guard let next = q.waitForRequest(at: .b, into: server, cpu: &cpu, now: now),
          cpu.wake(2, now: now), cpu.select(now: now) == 2,
          var pending = q.directCall(
            from: .a, waiting: next, transaction: 5, deadline: now + 2,
            now: now, cpu: &cpu, message: wireRequestMessage(5), replyTo: client, sender: &pair.src,
            receiver: &pair.dst, invalidate: { _ in XCTFail() })
        else { return XCTFail() }
        if terminal == .timedOut {
          XCTAssertTrue(pending.expire(now + 2, cpu: &cpu))
        }
        if terminal == .peerClosed { q.close(.b, retire: { _ in XCTFail() }, notify: { _ in }) }
        if terminal == .cancelled {
          XCTAssertTrue(pending.cancel(peerClosed: false, now: now + 1, cpu: &cpu))
        }
        XCTAssertFalse(
          pending.reply(
            transaction: 5, channel: &q,
            now: terminal == .timedOut ? now + 2 : now + 1, cpu: &cpu, message: wireReplyMessage(5),
            sender: &pair.dst, receiver: &pair.src, invalidate: { _ in XCTFail() }))
        if terminal == .peerClosed {
          // A late reply observes the closed transport but does not consume
          // the call: the close owner's cancellation is the exactly-once winner.
          XCTAssertEqual(pending.state, .serving)
          XCTAssertTrue(pending.cancel(peerClosed: true, now: now + 1, cpu: &cpu))
        }
        XCTAssertEqual(pending.state, terminal)
        XCTAssertEqual(size[0].bytes, 128, "late reply must not publish to the caller")
        XCTAssertEqual(cpu.running, 2)
      }
    }
  }
  func testServiceObjectIsSchedulerIdentityWhileEndpointOwnsPeerClose() {
    let pair = Pair()
    withPair { q, heads in
      let serviceHead = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
      serviceHead.initialize(
        to: ObjectHeader(
          source: KoidSource(), ownerJob: 1, kind: TarwinKind.service, maximumRights: 0)!)
      defer {
        XCTAssertEqual(serviceHead.pointee.release(), .destroy)
        serviceHead.deinitialize(count: 1)
        serviceHead.deallocate()
      }
      XCTAssertNil(ServiceEnd(object: .init(heads), pair: q, end: .b))
      guard let service = ServiceEnd(object: .init(serviceHead), pair: q, end: .b) else {
        return XCTFail("service binding failed")
      }
      XCTAssertTrue(service.bound(to: q))
      XCTAssertEqual(service.endpoint, q.endpointKoid(.b))
      XCTAssertNotEqual(service.service, q.endpointKoid(.b))

      var cpu = DirectSwitchHarness(now: 0, identity: 1)
      XCTAssertTrue(cpu.create(id: 1, qos: 1))
      XCTAssertTrue(cpu.create(id: 2, qos: 5))
      XCTAssertTrue(cpu.wake(1, now: 0))
      XCTAssertEqual(cpu.select(now: 0), 1)
      let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 8)
      let names = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 8)
      let size = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 2)
      bytes.initializeMemory(as: UInt8.self, repeating: 0)
      names.initialize(repeating: 0)
      size.initialize(repeating: ChannelSize())
      defer {
        bytes.deallocate()
        names.deinitialize()
        names.deallocate()
        size.deinitialize()
        size.deallocate()
      }
      func area(_ i: Int, _ table: borrowing HandleTable) -> ServiceArea {
        ServiceArea(
          bytes: .init(rebasing: bytes[i * 128..<(i + 1) * 128]),
          names: .init(rebasing: names[i * 4..<(i + 1) * 4]), size: size.baseAddress! + i,
          table: table)
      }
      let server = area(1, pair.dst)
      let client = area(0, pair.src)
      guard let wait = q.waitForRequest(service: service, into: server, cpu: &cpu, now: 0) else {
        return XCTFail("service receive did not park")
      }
      XCTAssertEqual(cpu.waitedService, service.service)
      XCTAssertTrue(cpu.wake(2, now: 0))
      XCTAssertEqual(cpu.select(now: 0), 2)
      let emptyBytes = UnsafeRawBufferPointer(start: nil, count: 0)
      let emptyNames = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
      let empty = ServiceMessage(bytes: emptyBytes, names: emptyNames)
      XCTAssertTrue(
        q.directCall(
          service: service, from: .b, waiting: wait, transaction: 1, deadline: .max, now: 1,
          cpu: &cpu, message: wireRequestMessage(1), replyTo: client, sender: &pair.src,
          receiver: &pair.dst,
          invalidate: { _ in XCTFail() }) == nil)
      guard var call = q.directCall(
        service: service, from: .a, waiting: wait, transaction: 1, deadline: .max, now: 1,
        cpu: &cpu, message: wireRequestMessage(1), replyTo: client, sender: &pair.src,
        receiver: &pair.dst,
        invalidate: { _ in XCTFail() })
      else { return XCTFail("direct service call failed") }
      XCTAssertNil(q.peek(at: .b))
      XCTAssertEqual(cpu.running, 1)
      XCTAssertEqual(cpu.charging, 2)
      XCTAssertTrue(
        call.reply(
          transaction: 1, channel: &q, now: 2, cpu: &cpu, message: wireReplyMessage(1),
          sender: &pair.dst, receiver: &pair.src, invalidate: { _ in XCTFail() }))
      XCTAssertEqual(call.state, .replied)
      XCTAssertEqual(cpu.running, 2)

      XCTAssertTrue(cpu.sleepRunning(now: 3))
      XCTAssertEqual(cpu.select(now: 3), 1)
      guard let secondWait = q.waitForRequest(service: service, into: server, cpu: &cpu, now: 3),
        cpu.wake(2, now: 3), cpu.select(now: 3) == 2,
        var second = q.directCall(
          service: service, from: .a, waiting: secondWait, transaction: 2, deadline: .max,
          now: 3, cpu: &cpu, message: wireRequestMessage(2), replyTo: client, sender: &pair.src,
          receiver: &pair.dst, invalidate: { _ in XCTFail() })
      else { return XCTFail("second direct service call failed") }
      q.close(.b, retire: { _ in XCTFail() }, notify: { _ in })
      XCTAssertFalse(
        second.reply(
          transaction: 2, channel: &q, now: 4, cpu: &cpu, message: wireReplyMessage(2),
          sender: &pair.dst, receiver: &pair.src, invalidate: { _ in XCTFail() }))
      XCTAssertEqual(second.state, .serving)
      XCTAssertEqual(cpu.running, 1)
      XCTAssertTrue(second.cancel(peerClosed: true, now: 4, cpu: &cpu))
      XCTAssertEqual(second.state, .peerClosed)
      XCTAssertEqual(cpu.running, 2)
    }
  }

  func testFifoWrapBackpressureAndPeerDeath() {
    let p = Pair()
    XCTAssertEqual(p.read(8, 0).0, .shouldWait)
    XCTAssertEqual(p.write([1, 2, 3, 4, 5, 6]), .ok)
    XCTAssertEqual(p.read(8, 0).1, [1, 2, 3, 4, 5, 6])
    XCTAssertEqual(p.write([7, 8, 9, 10, 11]), .ok)
    XCTAssertEqual(p.write([12, 13, 14]), .ok)
    XCTAssertFalse(p.queue.writable)
    let lost = p.name()
    XCTAssertEqual(p.write([15], [lost]), .shouldWait)
    XCTAssertFalse(p.src.close(lost) { _ in XCTFail() })
    XCTAssertEqual(p.queue.nextSize?.bytes, 5)
    XCTAssertEqual(p.read(4, 0).0, .bufferTooSmall(bytes: 5, handles: 0))
    XCTAssertEqual(p.read(5, 0).1, [7, 8, 9, 10, 11])
    XCTAssertTrue(p.queue.writable)
    p.queue.closeSender()
    XCTAssertFalse(p.queue.writable)
    XCTAssertEqual(p.read(8, 0).1, [12, 13, 14])
    XCTAssertEqual(p.read(8, 0).0, .peerClosed)
    XCTAssertFalse(p.queue.readable)
  }

  func testReceiverQuotaRetainsWholeMessageAndExactGrants() {
    let p = Pair()
    guard case .installed(let occupied) = p.dst.install(p.header, rights: 0) else {
      return XCTFail()
    }
    let a = p.name(2)
    let b = p.name(6)
    XCTAssertEqual(p.write([23], [a, b]), .ok)
    XCTAssertFalse(p.src.close(a) { _ in XCTFail() })
    XCTAssertEqual(p.read(1, 1).0, .bufferTooSmall(bytes: 1, handles: 2))
    XCTAssertEqual(p.read(1, 2).0, .handleLimit)
    XCTAssertEqual(p.queue.nextSize?.handles, 2)
    XCTAssertTrue(p.dst.close(occupied) { _ in XCTFail() })
    let (status, bytes, names) = p.read(1, 2)
    XCTAssertEqual(status, .ok)
    XCTAssertEqual(bytes, [23])
    XCTAssertEqual(names.count, 2)
    for (n, rights) in zip(names, [UInt64(2), 6]) {
      guard case .found(let g) = p.dst.reader.pinWithinEpoch(n, kind: TarwinKind.port, need: rights)
      else { return XCTFail() }
      XCTAssertEqual(g.rights, rights)
      g.drop { _ in XCTFail() }
    }
  }

  func testRightsPreflightPrecedesMoveEvenWhenPeerIsGone() {
    let p = Pair()
    let a = p.name()
    let b = p.name(4)
    XCTAssertEqual(p.write([], [a, a]), .invalidHandle)
    XCTAssertEqual(p.write([], [a, b]), .accessDenied)
    XCTAssertEqual(p.queue.count, 0)
    XCTAssertEqual(p.write([], [a]), .ok)
    XCTAssertTrue(p.queue.readable)
    p.queue.closeReceiver { _ in XCTFail() }
    p.queue.closeReceiver { _ in XCTFail() }
    XCTAssertEqual(p.queue.count, 0)
    let c = p.name()
    XCTAssertEqual(p.write([], [c, b]), .accessDenied)
    XCTAssertEqual(p.write([], [c]), .peerClosed)
    XCTAssertFalse(p.src.close(c) { _ in XCTFail() })
    XCTAssertTrue(p.src.close(b) { _ in XCTFail() })
  }
}
