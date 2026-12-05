import TarwinBlock
import TarwinBlockWire
import TarwinDevice
import TarwinIPC
import TarwinIoCompletion
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private struct Ports: IoPorts, ~Copyable {
  var a: CompletionPort, b: CompletionPort, retained = 0, woken = 0
  mutating func retainPort(_ k: UInt64) -> Bool {
    guard k == 7 || k == 8 else { return false }
    retained += 1
    return true
  }
  mutating func withLockedPort(_ k: UInt64, _ visit: (inout CompletionPort) -> Void) {
    if k == 7 {
      visit(&a)
    } else {
      precondition(k == 8)
      visit(&b)
    }
  }
  mutating func releasePort(_ k: UInt64) { retained -= 1 }
  mutating func wakePort(_ k: UInt64, count: Int) { woken += count }
}
final class PortBlockTests: XCTestCase {
  func limits(_ capacity: UInt64) -> BlockLimits {
    BlockLimits(
      capacity: capacity, blockBytes: 512, maxVectors: 4, flush: true, fua: false,
      discard: false, zero: false, readOnly: false)!
  }
  func testCancellationUnderLoadWaitsForDrainAndPreservesOrderAcrossRestart() {
    let a = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 2)
    let b = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 1)
    a.initialize(repeating: PortSlot())
    b.initialize(repeating: PortSlot())
    let slots = UnsafeMutableBufferPointer<BlockPortSlot>.allocate(capacity: 4)
    for i in slots.indices { slots.baseAddress!.advanced(by: i).initialize(to: BlockPortSlot()) }
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096 + 8192, alignment: 4096)
    defer {
      a.deinitialize()
      a.deallocate()
      b.deinitialize()
      b.deallocate()
      slots.deinitialize()
      slots.deallocate()
      memory.deallocate()
    }
    var ports = Ports(a: CompletionPort(storage: a)!, b: CompletionPort(storage: b)!)
    var q = PortBlockQueue(limits: limits(64), queueCount: 1, depth: 4, slots: slots)!
    var ring = IoRingMapping(initializing: memory, count: 64, stride: 64)!.endpoint(
      completion: false, producer: true)!
    func cmd(_ lba: UInt64) -> BlockCommand {
      BlockCommand(op: .read, lba: lba, blocks: 1, qos: .interactive, queue: 0)
    }
    let first = q.submit(cmd(0), object: 9, key: 101, port: 7, ports: &ports)
    let second = q.submit(cmd(1), object: 9, key: 102, port: 7, ports: &ports)
    XCTAssertNotEqual(first, 0)
    XCTAssertNotEqual(second, 0)
    XCTAssertEqual(q.submit(cmd(2), object: 9, key: 103, port: 7, ports: &ports), 0)
    let third = q.submit(cmd(2), object: 4, key: 101, port: 8, ports: &ports)
    XCTAssertNotEqual(third, 0)
    XCTAssertEqual(ports.retained, 3)
    for _ in 0..<3 {
      XCTAssertEqual(
        q.publish(
          queue: 0, payload: { _, _ in BlockPayload(list: 0x1000, vectors: 1) }, ring: &ring),
        .ring(.transferred(notifyPeer: false)))
    }
    func reply(_ id: UInt64, _ epoch: UInt64) -> RingRecord {
      BlockCompletion(id: id, epoch: epoch, queue: 0, status: .ok).record()
    }
    XCTAssertEqual(q.receive(queue: 0, record: reply(second, 1)), second)
    XCTAssertEqual(
      q.releaseTerminal(at: 10, ports: &ports, retireBuffers: { _ in true }), .released(second))
    XCTAssertNil(ports.a.take())
    var cancel: PortOperation?
    XCTAssertEqual(ports.a.cancel(key: 101) { cancel = $0 }, 1)
    XCTAssertEqual(q.cancel(port: 7, operation: cancel!), first)
    XCTAssertFalse(
      q.release(
        id: first, at: 11, ports: &ports,
        retireBuffers: { _ in
          XCTFail()
          return true
        }))
    q.stop()
    XCTAssertFalse(q.recover(removed: false, drainOldBackend: { false }))
    XCTAssertNil(ports.a.take())
    XCTAssertTrue(q.recover(removed: false, drainOldBackend: { true }))
    XCTAssertEqual(q.epoch, 2)
    XCTAssertFalse(q.release(id: first, at: 12, ports: &ports, retireBuffers: { _ in false }))
    XCTAssertNil(ports.a.take())
    XCTAssertEqual(ports.retained, 2)
    XCTAssertTrue(q.release(id: first, at: 13, ports: &ports, retireBuffers: { _ in true }))
    let cancelled = ports.a.take()!
    let ok = ports.a.take()!
    XCTAssertEqual(cancelled.key, 101)
    XCTAssertEqual(cancelled.error, 26)
    XCTAssertEqual(ok.key, 102)
    XCTAssertEqual(ok.result0, 512)
    XCTAssertNil(q.receive(queue: 0, record: reply(third, 1)))
    XCTAssertNil(ports.b.take())
    XCTAssertEqual(
      q.publish(
        queue: 0,
        payload: { id, epoch in
          XCTAssertEqual(id, third)
          XCTAssertEqual(epoch, 2)
          return BlockPayload(list: 0x2000, vectors: 1)
        }, ring: &ring), .ring(.transferred(notifyPeer: false)))
    q.stop()
    XCTAssertTrue(q.recover(removed: true, drainOldBackend: { true }))
    XCTAssertTrue(q.release(id: third, at: 15, ports: &ports, retireBuffers: { _ in true }))
    let lost = ports.b.take()!
    XCTAssertEqual(lost.error, 70)
    XCTAssertEqual(lost.kind, 3)
    XCTAssertEqual(lost.key, 101)
    XCTAssertEqual(ports.retained, 0)
    XCTAssertEqual(ports.woken, 3)
  }

  func testRemovalDrainReleasesTerminalWorkWithoutCallerIds() {
    let a = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 4)
    let b = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 1)
    a.initialize(repeating: PortSlot())
    b.initialize(repeating: PortSlot())
    let slots = UnsafeMutableBufferPointer<BlockPortSlot>.allocate(capacity: 4)
    for i in slots.indices { slots.baseAddress!.advanced(by: i).initialize(to: BlockPortSlot()) }
    defer {
      a.deinitialize()
      a.deallocate()
      b.deinitialize()
      b.deallocate()
      slots.deinitialize()
      slots.deallocate()
    }
    var ports = Ports(a: CompletionPort(storage: a)!, b: CompletionPort(storage: b)!)
    var q = PortBlockQueue(limits: limits(64), queueCount: 1, depth: 4, slots: slots)!
    func read(_ lba: UInt64) -> BlockCommand {
      BlockCommand(op: .read, lba: lba, blocks: 1, qos: .interactive, queue: 0)
    }
    let first = q.submit(read(0), object: 9, key: 1, port: 7, ports: &ports)
    let second = q.submit(read(1), object: 9, key: 2, port: 7, ports: &ports)
    XCTAssertNotEqual(first, 0)
    XCTAssertNotEqual(second, 0)

    q.stop()
    XCTAssertTrue(q.recover(removed: true, drainOldBackend: { true }))
    XCTAssertEqual(
      q.releaseTerminal(at: 20, ports: &ports, retireBuffers: { _ in false }), .retry(first))
    XCTAssertEqual(ports.retained, 2)
    XCTAssertEqual(
      q.releaseTerminal(at: 21, ports: &ports, retireBuffers: { _ in true }), .released(first))
    let firstLost = ports.a.take()!
    XCTAssertEqual(firstLost.key, 1)
    XCTAssertEqual(firstLost.error, 70)
    XCTAssertEqual(
      q.releaseTerminal(at: 22, ports: &ports, retireBuffers: { _ in true }), .released(second))
    let secondLost = ports.a.take()!
    XCTAssertEqual(secondLost.key, 2)
    XCTAssertEqual(secondLost.error, 70)
    XCTAssertEqual(
      q.releaseTerminal(at: 23, ports: &ports, retireBuffers: { _ in true }), .empty)
    XCTAssertEqual(ports.retained, 0)
  }

  func testOutOfOrderReleaseKeepsTerminalDrainOrderExact() {
    let a = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 4)
    let b = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 1)
    a.initialize(repeating: PortSlot())
    b.initialize(repeating: PortSlot())
    let slots = UnsafeMutableBufferPointer<BlockPortSlot>.allocate(capacity: 4)
    for i in slots.indices { slots.baseAddress!.advanced(by: i).initialize(to: BlockPortSlot()) }
    defer {
      a.deinitialize()
      a.deallocate()
      b.deinitialize()
      b.deallocate()
      slots.deinitialize()
      slots.deallocate()
    }
    var ports = Ports(a: CompletionPort(storage: a)!, b: CompletionPort(storage: b)!)
    var q = PortBlockQueue(limits: limits(64), queueCount: 1, depth: 4, slots: slots)!
    func read(_ lba: UInt64) -> BlockCommand {
      BlockCommand(op: .read, lba: lba, blocks: 1, qos: .interactive, queue: 0)
    }
    let first = q.submit(read(0), object: 9, key: 1, port: 7, ports: &ports)
    let middle = q.submit(read(1), object: 10, key: 2, port: 7, ports: &ports)
    let last = q.submit(read(2), object: 9, key: 3, port: 7, ports: &ports)
    XCTAssertNotEqual(first, 0)
    XCTAssertNotEqual(middle, 0)
    XCTAssertNotEqual(last, 0)

    q.stop()
    XCTAssertTrue(q.recover(removed: true, drainOldBackend: { true }))
    XCTAssertTrue(q.release(id: middle, at: 30, ports: &ports, retireBuffers: { _ in true }))
    XCTAssertEqual(
      q.releaseTerminal(at: 31, ports: &ports, retireBuffers: { _ in true }), .released(first))
    XCTAssertEqual(
      q.releaseTerminal(at: 32, ports: &ports, retireBuffers: { _ in true }), .released(last))
    XCTAssertEqual(
      q.releaseTerminal(at: 33, ports: &ports, retireBuffers: { _ in true }), .empty)
    XCTAssertEqual(ports.a.take()?.key, 2)
    XCTAssertEqual(ports.a.take()?.key, 1)
    XCTAssertEqual(ports.a.take()?.key, 3)
    XCTAssertEqual(ports.retained, 0)
  }

  func testCompletedPortWorkLeavesSchedulingBeforeBufferRetirement() {
    let a = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 4)
    let b = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 1)
    a.initialize(repeating: PortSlot())
    b.initialize(repeating: PortSlot())
    let slots = UnsafeMutableBufferPointer<BlockPortSlot>.allocate(capacity: 4)
    for i in slots.indices { slots.baseAddress!.advanced(by: i).initialize(to: BlockPortSlot()) }
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096 + 8192, alignment: 4096)
    defer {
      a.deinitialize()
      a.deallocate()
      b.deinitialize()
      b.deallocate()
      slots.deinitialize()
      slots.deallocate()
      memory.deallocate()
    }
    var ports = Ports(a: CompletionPort(storage: a)!, b: CompletionPort(storage: b)!)
    var q = PortBlockQueue(limits: limits(64), queueCount: 1, depth: 1, slots: slots)!
    var ring = IoRingMapping(initializing: memory, count: 64, stride: 64)!.endpoint(
      completion: false, producer: true)!
    func write() -> BlockCommand {
      BlockCommand(op: .write, lba: 8, blocks: 1, qos: .interactive, queue: 0)
    }
    let first = q.submit(write(), object: 9, key: 1, port: 7, ports: &ports)
    XCTAssertNotEqual(first, 0)
    XCTAssertEqual(
      q.publish(
        queue: 0, payload: { _, _ in BlockPayload(list: 0x1000, vectors: 1) }, ring: &ring),
      .ring(.transferred(notifyPeer: false)))
    let firstReply = BlockCompletion(id: first, epoch: 1, queue: 0, status: .ok).record()
    XCTAssertEqual(q.receive(queue: 0, record: firstReply), first)

    // The first write is terminal but its buffers are not retired yet. It
    // nevertheless no longer occupies the depth-one hardware lane and no
    // longer orders this overlapping write behind it.
    let second = q.submit(write(), object: 9, key: 2, port: 7, ports: &ports)
    XCTAssertNotEqual(second, 0)
    XCTAssertEqual(
      q.publish(
        queue: 0, payload: { _, _ in BlockPayload(list: 0x1000, vectors: 1) }, ring: &ring),
      .ring(.transferred(notifyPeer: false)))

    // A restart replays only the still-live second write. The terminal first
    // write keeps its slot for buffer retirement and port completion without
    // re-entering the driver.
    q.stop()
    XCTAssertTrue(q.recover(removed: false, drainOldBackend: { true }))
    var replayed: UInt64 = 0
    XCTAssertEqual(
      q.publish(
        queue: 0,
        payload: { id, epoch in
          replayed = id
          XCTAssertEqual(epoch, 2)
          return BlockPayload(list: 0x1000, vectors: 1)
        }, ring: &ring), .ring(.transferred(notifyPeer: false)))
    XCTAssertEqual(replayed, second)

    XCTAssertTrue(q.release(id: first, at: 30, ports: &ports, retireBuffers: { _ in true }))
    let packet = ports.a.take()!
    XCTAssertEqual(packet.key, 1)
    XCTAssertEqual(packet.result0, 512)
    XCTAssertEqual(ports.retained, 1)
  }

  func testPortCompletionsFeedAdaptiveBackgroundThrottle() {
    let portSlots = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 32)
    let otherSlots = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 1)
    portSlots.initialize(repeating: PortSlot())
    otherSlots.initialize(repeating: PortSlot())
    let slots = UnsafeMutableBufferPointer<BlockPortSlot>.allocate(capacity: 16)
    for i in slots.indices { slots.baseAddress!.advanced(by: i).initialize(to: BlockPortSlot()) }
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096 + 8192, alignment: 4096)
    defer {
      portSlots.deinitialize()
      portSlots.deallocate()
      otherSlots.deinitialize()
      otherSlots.deallocate()
      slots.deinitialize()
      slots.deallocate()
      memory.deallocate()
    }
    var ports = Ports(a: CompletionPort(storage: portSlots)!, b: CompletionPort(storage: otherSlots)!)
    var q = PortBlockQueue(limits: limits(512), queueCount: 1, depth: 4, slots: slots)!
    var ring = IoRingMapping(initializing: memory, count: 64, stride: 64)!.endpoint(
      completion: false, producer: true)!
    func command(_ op: BlockOp, _ lba: UInt64, _ qos: IoQos) -> BlockCommand {
      BlockCommand(op: op, lba: lba, blocks: 1, qos: qos, queue: 0)
    }
    // A foreground block and a Background block complete side by side,
    // which puts Background over the one-eighth share of section 20.2.
    // The completions must arrive through the port path, not only through
    // BlockQueue.complete.
    let firstRead = q.submit(command(.read, 0, .interactive), object: 9, key: 0, port: 7,
      ports: &ports)
    let firstWrite = q.submit(command(.write, 100, .background), object: 9, key: 100, port: 7,
      ports: &ports)
    for _ in 0..<2 {
      XCTAssertEqual(
        q.publish(
          queue: 0, payload: { _, _ in BlockPayload(list: 0x1000, vectors: 1) }, ring: &ring),
        .ring(.transferred(notifyPeer: false)))
    }
    for id in [firstWrite, firstRead] {
      XCTAssertNotEqual(id, 0)
      let reply = BlockCompletion(id: id, epoch: 1, queue: 0, status: .ok).record()
      XCTAssertEqual(q.receive(queue: 0, record: reply), id)
      XCTAssertTrue(q.release(id: id, at: 20, ports: &ports, retireBuffers: { _ in true }))
    }

    let foreground = q.submit(command(.read, 40, .interactive), object: 9, key: 401, port: 7,
      ports: &ports)
    let background = q.submit(command(.write, 200, .background), object: 9, key: 402, port: 7,
      ports: &ports)
    XCTAssertNotEqual(foreground, 0)
    XCTAssertNotEqual(background, 0)
    XCTAssertEqual(
      q.publish(
        queue: 0, payload: { _, _ in BlockPayload(list: 0x1000, vectors: 1) }, ring: &ring),
      .ring(.transferred(notifyPeer: false)))
    XCTAssertEqual(
      q.publish(
        queue: 0, payload: { _, _ in BlockPayload(list: 0x1000, vectors: 1) }, ring: &ring),
      .idle)
    let reply = BlockCompletion(id: foreground, epoch: 1, queue: 0, status: .ok).record()
    XCTAssertEqual(q.receive(queue: 0, record: reply), foreground)
    XCTAssertTrue(q.release(id: foreground, at: 21, ports: &ports, retireBuffers: { _ in true }))
    XCTAssertEqual(
      q.publish(
        queue: 0, payload: { _, _ in BlockPayload(list: 0x1000, vectors: 1) }, ring: &ring),
      .ring(.transferred(notifyPeer: false)))
    let backgroundReply = BlockCompletion(id: background, epoch: 1, queue: 0, status: .ok).record()
    XCTAssertEqual(q.receive(queue: 0, record: backgroundReply), background)
    XCTAssertTrue(q.release(id: background, at: 22, ports: &ports, retireBuffers: { _ in true }))
    XCTAssertEqual(ports.retained, 0)
  }


  /// One pending operation is stopped and recovered repeatedly. The slab
  /// around it is empty capacity, not scheduled work, so recovery must not
  /// become slower as that capacity grows.
  private func recoverCost(capacity: Int, cycles: Int) -> UInt64 {
    let a = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 1)
    let b = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 1)
    a.initialize(repeating: PortSlot())
    b.initialize(repeating: PortSlot())
    let slots = UnsafeMutableBufferPointer<BlockPortSlot>.allocate(capacity: capacity)
    for i in slots.indices { slots.baseAddress!.advanced(by: i).initialize(to: BlockPortSlot()) }
    defer {
      a.deinitialize()
      a.deallocate()
      b.deinitialize()
      b.deallocate()
      slots.deinitialize()
      slots.deallocate()
    }
    var ports = Ports(a: CompletionPort(storage: a)!, b: CompletionPort(storage: b)!)
    var q = PortBlockQueue(limits: limits(1 << 40), queueCount: 1, depth: 4, slots: slots)!
    let id = q.submit(
      BlockCommand(op: .read, lba: 0, blocks: 1, qos: .utility, queue: 0),
      object: 9, key: 1, port: 7, ports: &ports)
    XCTAssertNotEqual(id, 0)
    var failures = 0
    var best = UInt64.max
    for _ in 0..<5 {
      var time = timespec()
      clock_gettime(CLOCK_MONOTONIC, &time)
      let start = UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
      for _ in 0..<cycles {
        q.stop()
        if !q.recover(removed: false, drainOldBackend: { true }) { failures += 1 }
      }
      clock_gettime(CLOCK_MONOTONIC, &time)
      best = min(best, UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec) - start)
    }
    XCTAssertEqual(failures, 0)
    q.stop()
    XCTAssertTrue(q.recover(removed: true, drainOldBackend: { true }))
    XCTAssertTrue(q.release(id: id, at: 1, ports: &ports, retireBuffers: { _ in true }))
    XCTAssertEqual(ports.retained, 0)
    return best
  }

  func testRecoveryCostDoesNotGrowWithEmptySlabCapacity() {
    let cycles = 500
    let small = recoverCost(capacity: 64, cycles: cycles)
    let large = recoverCost(capacity: 32_768, cycles: cycles)
    print(
      "block recovery: \(Double(small) / Double(cycles)) ns in a 64-slot slab, "
        + "\(Double(large) / Double(cycles)) ns in a 32,768-slot slab")
    XCTAssertLessThanOrEqual(large, small * 6)
  }

  /// One port and one queue with `standing` operations left pending, then
  /// `cycles` rounds of submit, cancel and release of one more.
  private func cancelCost(standing: Int, cycles: Int) -> UInt64 {
    let a = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: standing + 2)
    let b = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 1)
    a.initialize(repeating: PortSlot())
    b.initialize(repeating: PortSlot())
    let slots = UnsafeMutableBufferPointer<BlockPortSlot>.allocate(capacity: standing + 2)
    for i in slots.indices { slots.baseAddress!.advanced(by: i).initialize(to: BlockPortSlot()) }
    defer {
      a.deinitialize()
      a.deallocate()
      b.deinitialize()
      b.deallocate()
      slots.deinitialize()
      slots.deallocate()
    }
    var ports = Ports(a: CompletionPort(storage: a)!, b: CompletionPort(storage: b)!)
    var q = PortBlockQueue(limits: limits(1 << 40), queueCount: 1, depth: 4, slots: slots)!
    func read(_ lba: UInt64) -> BlockCommand {
      BlockCommand(op: .read, lba: lba, blocks: 1, qos: .utility, queue: 0)
    }
    for index in 0..<standing {
      XCTAssertNotEqual(
        q.submit(read(UInt64(index)), object: 9, key: UInt64(index) + 1, port: 7, ports: &ports), 0)
    }
    var failures = 0
    var best = UInt64.max
    var key = UInt64(standing) + 1
    for _ in 0..<5 {
      var time = timespec()
      clock_gettime(CLOCK_MONOTONIC, &time)
      let start = UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
      for _ in 0..<cycles {
        key += 1
        // Another object than the standing operations: a port delivers one
        // object's completions in submission order.
        let id = q.submit(read(key), object: 10, key: key, port: 7, ports: &ports)
        var token: PortOperation?
        let found = ports.a.cancel(key: key) { token = $0 }
        if id == 0 || found != 1 { failures += 1 }
        if let token, q.cancel(port: 7, operation: token) == id,
          q.releaseTerminal(at: key, ports: &ports, retireBuffers: { _ in true }) == .released(id),
          let packet = ports.a.take(), packet.key == key
        {
          continue
        }
        failures += 1
      }
      clock_gettime(CLOCK_MONOTONIC, &time)
      best = min(best, UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec) - start)
    }
    XCTAssertEqual(failures, 0)
    return best
  }

  func testCancelCostDoesNotGrowWithTheStandingOperations() {
    let cycles = 5_000
    let small = cancelCost(standing: 64, cycles: cycles)
    let large = cancelCost(standing: 32_768, cycles: cycles)
    print(
      "block cancel: \(Double(small) / Double(cycles)) ns beside 64 operations, "
        + "\(Double(large) / Double(cycles)) ns beside 32,768")
    // 512 times the operations; a cancel that reads the slab costs hundreds
    // of times more.
    XCTAssertLessThanOrEqual(large, small * 6)
  }

  func testCancelTakesOnlyTheTokenOfTheLiveOperationOnItsPort() {
    let a = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 4)
    let b = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 4)
    a.initialize(repeating: PortSlot())
    b.initialize(repeating: PortSlot())
    let slots = UnsafeMutableBufferPointer<BlockPortSlot>.allocate(capacity: 4)
    for i in slots.indices { slots.baseAddress!.advanced(by: i).initialize(to: BlockPortSlot()) }
    defer {
      a.deinitialize()
      a.deallocate()
      b.deinitialize()
      b.deallocate()
      slots.deinitialize()
      slots.deallocate()
    }
    var ports = Ports(a: CompletionPort(storage: a)!, b: CompletionPort(storage: b)!)
    var q = PortBlockQueue(limits: limits(64), queueCount: 1, depth: 4, slots: slots)!
    func read(_ lba: UInt64) -> BlockCommand {
      BlockCommand(op: .read, lba: lba, blocks: 1, qos: .interactive, queue: 0)
    }
    let first = q.submit(read(0), object: 9, key: 1, port: 7, ports: &ports)
    let other = q.submit(read(1), object: 9, key: 1, port: 8, ports: &ports)
    XCTAssertNotEqual(first, 0)
    XCTAssertNotEqual(other, 0)
    var token: PortOperation?
    XCTAssertEqual(ports.a.cancel(key: 1) { token = $0 }, 1)
    // The token belongs to port 7; port 8 holds another operation under the same key.
    XCTAssertNil(q.cancel(port: 8, operation: token!))
    XCTAssertEqual(q.cancel(port: 7, operation: token!), first)
    XCTAssertTrue(q.release(id: first, at: 1, ports: &ports, retireBuffers: { _ in true }))
    // The operation is gone; its token cancels nothing, whatever took its slot.
    let next = q.submit(read(2), object: 9, key: 2, port: 7, ports: &ports)
    XCTAssertNotEqual(next, 0)
    XCTAssertNil(q.cancel(port: 7, operation: token!))
    var otherToken: PortOperation?
    XCTAssertEqual(ports.b.cancel(key: 1) { otherToken = $0 }, 1)
    XCTAssertEqual(q.cancel(port: 8, operation: otherToken!), other)
  }

  func testSubmissionOwnerReachesPortCancellation() {
    let a = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 4)
    let b = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 1)
    a.initialize(repeating: PortSlot())
    b.initialize(repeating: PortSlot())
    let slots = UnsafeMutableBufferPointer<BlockPortSlot>.allocate(capacity: 2)
    for i in slots.indices { slots.baseAddress!.advanced(by: i).initialize(to: BlockPortSlot()) }
    defer {
      a.deinitialize()
      a.deallocate()
      b.deinitialize()
      b.deallocate()
      slots.deinitialize()
      slots.deallocate()
    }
    var ports = Ports(a: CompletionPort(storage: a)!, b: CompletionPort(storage: b)!)
    var q = PortBlockQueue(limits: limits(64), queueCount: 1, depth: 4, slots: slots)!
    func read(_ lba: UInt64) -> BlockCommand {
      BlockCommand(op: .read, lba: lba, blocks: 1, qos: .interactive, queue: 0)
    }
    let firstOwner = OperationHandle(process: 44, name: 91)!
    let secondOwner = OperationHandle(process: 44, name: 92)!
    let first = q.submit(read(0), object: 9, key: 1, owner: firstOwner, port: 7, ports: &ports)
    let second = q.submit(read(1), object: 10, key: 2, owner: secondOwner, port: 7, ports: &ports)
    XCTAssertNotEqual(first, 0)
    XCTAssertNotEqual(second, 0)

    var token: PortOperation?
    XCTAssertEqual(ports.a.cancel(owner: secondOwner) { token = $0 }, 1)
    XCTAssertEqual(q.cancel(port: 7, operation: token!), second)
    XCTAssertTrue(q.release(id: second, at: 20, ports: &ports, retireBuffers: { _ in true }))
    XCTAssertEqual(ports.a.take()?.error, 26)

    XCTAssertEqual(ports.a.cancel(owner: firstOwner) { token = $0 }, 1)
    XCTAssertEqual(q.cancel(port: 7, operation: token!), first)
    XCTAssertTrue(q.release(id: first, at: 21, ports: &ports, retireBuffers: { _ in true }))
    XCTAssertEqual(ports.a.take()?.error, 26)
    XCTAssertEqual(ports.retained, 0)
  }
}
