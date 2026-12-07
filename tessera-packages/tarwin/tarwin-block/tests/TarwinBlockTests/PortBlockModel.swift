import TarwinBlock
import TarwinBlockWire
import TarwinDevice
import TarwinIPC
import TarwinIoCompletion
import XCTest

// The port-backed lifecycle written the obvious way: every operation is in
// exactly one of live, terminal or released, terminal operations drain in
// the order they became terminal, a cancellation the port accepted is what
// the completion packet reports, and every submitted operation produces
// exactly one packet however the driver is restarted or removed beneath it.
// PortBlockQueue must behave exactly as this model behaves, whatever fixed
// storage it keeps to avoid rereading its state.

private struct PortModelPorts: IoPorts, ~Copyable {
  var a: CompletionPort, b: CompletionPort, retained = 0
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
  mutating func wakePort(_ k: UInt64, count: Int) {}
}

final class PortBlockModelTests: XCTestCase {
  private struct Random {
    var state: UInt64
    mutating func next(_ bound: Int) -> Int {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((state >> 33) % UInt64(bound))
    }
  }

  private struct ModelOperation {
    var id: UInt64, key: UInt64, port: UInt64, bytes: UInt64
    var queue: UInt32
    var issued = false, cancelling = false, released = false
    var terminal: BlockStatus?
    var packets = 0
    var taken = false
  }

  /// Read the packets one port is holding into the model, matching each by
  /// its unique key. A packet may only ever arrive for an operation whose
  /// release succeeded, and only once.
  private func drain(
    _ port: inout CompletionPort, into operations: inout [UInt64: ModelOperation],
    packetsSeen: inout Int, seed: UInt64, step: Int
  ) {
    while let packet = port.take() {
      guard let index = operations.firstIndex(where: { $0.value.key == packet.key }) else {
        XCTFail("seed \(seed) step \(step): packet for an unknown key \(packet.key)")
        continue
      }
      var operation = operations[index].value
      XCTAssertTrue(
        operation.released,
        "seed \(seed) step \(step): packet for unreleased operation \(operation.id)")
      operation.packets += 1
      XCTAssertEqual(
        operation.packets, 1,
        "seed \(seed) step \(step): operation \(operation.id) produced a second packet")
      XCTAssertEqual(packet.kind, 3, "seed \(seed) step \(step)")
      if operation.cancelling {
        XCTAssertEqual(packet.error, 26, "seed \(seed) step \(step)")
        XCTAssertEqual(packet.subsystem, 1, "seed \(seed) step \(step)")
      } else {
        switch operation.terminal {
        case .ok, .none:
          XCTAssertEqual(packet.error, 0, "seed \(seed) step \(step)")
          XCTAssertEqual(packet.result0, operation.bytes, "seed \(seed) step \(step)")
        case .media:
          XCTAssertEqual(packet.error, 90, "seed \(seed) step \(step)")
          XCTAssertEqual(packet.subsystem, 5, "seed \(seed) step \(step)")
        case .unsupported:
          XCTAssertEqual(packet.error, 10, "seed \(seed) step \(step)")
          XCTAssertEqual(packet.subsystem, 5, "seed \(seed) step \(step)")
        case .removed:
          XCTAssertEqual(packet.error, 70, "seed \(seed) step \(step)")
          XCTAssertEqual(packet.subsystem, 5, "seed \(seed) step \(step)")
        }
      }
      operation.taken = true
      operations[operations[index].key] = operation
      packetsSeen += 1
    }
  }

  private func run(seed: UInt64, steps: Int, depth: UInt32 = 2) {
    let slabCount = 8
    let queueCount: UInt32 = 2
    let portACapacity = 5
    let portBCapacity = 5
    let a = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: portACapacity)
    let b = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: portBCapacity)
    a.initialize(repeating: PortSlot())
    b.initialize(repeating: PortSlot())
    let slots = UnsafeMutableBufferPointer<BlockPortSlot>.allocate(capacity: slabCount)
    for i in slots.indices { slots.baseAddress!.advanced(by: i).initialize(to: BlockPortSlot()) }
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer {
      a.deinitialize()
      a.deallocate()
      b.deinitialize()
      b.deallocate()
      slots.deinitialize()
      slots.deallocate()
      memory.deallocate()
    }
    var ports = PortModelPorts(a: CompletionPort(storage: a)!, b: CompletionPort(storage: b)!)
    let limits = BlockLimits(
      capacity: 4096, blockBytes: 512, maxVectors: 4, flush: true, fua: true, discard: true,
      zero: true, readOnly: false)!
    var queue = PortBlockQueue(limits: limits, queueCount: queueCount, depth: depth, slots: slots)!
    var ring = IoRingMapping(initializing: memory, count: 64, stride: 64)!.endpoint(
      completion: false, producer: true)!

    var random = Random(state: seed)
    var operations: [UInt64: ModelOperation] = [:]
    var terminalOrder: [UInt64] = []
    var keyCounter: UInt64 = 1000
    var offline = false
    var packetsSeen = 0

    func live() -> [ModelOperation] {
      operations.values.filter { $0.terminal == nil && !$0.released }.sorted { $0.id < $1.id }
    }
    func terminal(_ operation: UInt64, _ status: BlockStatus) {
      operations[operation]!.terminal = status
      terminalOrder.append(operation)
    }
    func portFree(_ port: UInt64) -> Int {
      // A reservation occupies its port slot until the completion packet is
      // consumed, not only until the release that produces it: cancellation
      // must never wait for space, so the credit is the packet's own slot.
      let outstanding = operations.values.filter {
        $0.port == port && !$0.taken
      }.count
      return (port == 7 ? portACapacity : portBCapacity) - outstanding
    }
    func drainPorts(step: Int) {
      drain(&ports.a, into: &operations, packetsSeen: &packetsSeen, seed: seed, step: step)
      drain(&ports.b, into: &operations, packetsSeen: &packetsSeen, seed: seed, step: step)
    }

    for step in 0..<steps {
      let choice = random.next(100)
      if choice < 28 {
        // Submit one read or write of valid shape on a random queue.
        let command = BlockCommand(
          op: random.next(2) == 0 ? .read : .write,
          lba: UInt64(random.next(2048)), blocks: UInt64(1 + random.next(3)),
          qos: [.background, .utility, .standard, .initiated, .interactive, .deadline][
            random.next(6)], queue: UInt32(random.next(Int(queueCount))))
        let port: UInt64 = random.next(2) == 0 ? 7 : 8
        keyCounter += 1
        let key = keyCounter
        let occupied = operations.values.count(where: { !$0.released })
        let admitted = !offline && occupied < slabCount && portFree(port) > 0
        let id = queue.submit(
          command, object: 9, key: key, port: port, ports: &ports)
        XCTAssertEqual(
          id != 0, admitted, "seed \(seed) step \(step): submit admission disagrees")
        if id != 0 {
          operations[id] = ModelOperation(
            id: id, key: key, port: port, bytes: command.blocks * 512, queue: command.queue)
        }
      } else if choice < 48 {
        // Publish into the driver ring; the wire events say which operation
        // the scheduler chose, and only a record that reached the ring may
        // ever complete.
        let lane = UInt32(random.next(Int(queueCount)))
        var published: UInt64 = 0
        _ = queue.publish(
          queue: lane,
          payload: { _, _ in BlockPayload(list: 0x1000, vectors: 1) }, ring: &ring
        ) { event in
          if case .request(let ticket, queue: _, epoch: _) = event { published = ticket.id }
        }
        if published != 0 {
          XCTAssertNotNil(operations[published], "seed \(seed) step \(step): unknown publication")
          XCTAssertNil(
            operations[published]!.terminal,
            "seed \(seed) step \(step): terminal operation republished")
          operations[published]!.issued = true
        }
      } else if choice < 66 {
        // Complete a random issued operation, or offer a forged reply.
        let issued = live().filter { $0.issued }
        if random.next(10) < 7, !issued.isEmpty {
          let operation = issued[random.next(issued.count)]
          let status: BlockStatus =
            random.next(8) == 0 ? .media : (random.next(8) == 0 ? .unsupported : .ok)
          let record = BlockCompletion(
            id: operation.id, epoch: queue.epoch, queue: operation.queue, status: status
          ).record()
          let accepted = queue.receive(queue: operation.queue, record: record)
          XCTAssertEqual(
            accepted, operation.id,
            "seed \(seed) step \(step): a valid completion was refused")
          if accepted != nil { terminal(operation.id, status) }
        } else {
          // A forged epoch can never complete anything.
          let lane = UInt32(random.next(Int(queueCount)))
          let record = BlockCompletion(
            id: UInt64(1 + random.next(64)), epoch: queue.epoch &+ 1, queue: lane, status: .ok
          ).record()
          XCTAssertNil(
            queue.receive(queue: lane, record: record),
            "seed \(seed) step \(step): a stale-epoch completion was accepted")
        }
      } else if choice < 78 {
        // Cancel one operation through its port, or wave a token that
        // belongs to nothing.
        let candidates = operations.values.filter { !$0.released && !$0.cancelling }.sorted {
          $0.id < $1.id
        }
        if !candidates.isEmpty, random.next(4) != 0 {
          let operation = candidates[random.next(candidates.count)]
          var token: PortOperation?
          let count =
            operation.port == 7
            ? ports.a.cancel(key: operation.key) { token = $0 }
            : ports.b.cancel(key: operation.key) { token = $0 }
          XCTAssertEqual(count, 1, "seed \(seed) step \(step): port lost the reservation")
          if let token {
            let cancelled = queue.cancel(port: operation.port, operation: token)
            XCTAssertEqual(
              cancelled, operation.id,
              "seed \(seed) step \(step): cancel did not find the reserved operation")
            operations[operation.id]!.cancelling = true
            if operations[operation.id]!.terminal == nil, !operations[operation.id]!.issued {
              terminal(operation.id, .ok)
            }
          }
        }
      } else if choice < 90 {
        // Drain one terminal operation, sometimes with the retirement the
        // backend cannot finish yet.
        let retire = random.next(3) != 0
        let outcome = queue.releaseTerminal(at: 10, ports: &ports) { _ in retire }
        switch (terminalOrder.first, retire) {
        case (.none, _):
          XCTAssertEqual(outcome, .empty, "seed \(seed) step \(step)")
        case (.some(let id), false):
          XCTAssertEqual(outcome, .retry(id), "seed \(seed) step \(step)")
        case (.some(let id), true):
          XCTAssertEqual(outcome, .released(id), "seed \(seed) step \(step)")
          operations[id]!.released = true
          terminalOrder.removeFirst()
        }
      } else if choice < 94, !offline {
        // Restart the driver: outstanding live work replays under a new
        // epoch, cancelled work is drained, and old-epoch replies die.
        queue.stop()
        let recovered = queue.recover(removed: false) { true }
        XCTAssertTrue(recovered, "seed \(seed) step \(step): restart recovery refused")
        for operation in live() where operations[operation.id]!.cancelling {
          terminal(operation.id, .ok)
        }
        for operation in live() { operations[operation.id]!.issued = false }
      } else if choice < 97, !offline {
        // Release one terminal operation out of order by its id, or prove
        // that live and released work cannot be released again.
        let pick = random.next(3)
        if pick == 0, terminalOrder.count > 1 {
          let id = terminalOrder[random.next(terminalOrder.count)]
          XCTAssertTrue(
            queue.release(id: id, at: 11, ports: &ports, retireBuffers: { _ in true }),
            "seed \(seed) step \(step): terminal release by id refused")
          operations[id]!.released = true
          terminalOrder.removeAll { $0 == id }
        } else if pick == 1, let operation = live().first {
          XCTAssertFalse(
            queue.release(id: operation.id, at: 11, ports: &ports, retireBuffers: { _ in true }),
            "seed \(seed) step \(step): live work was released")
        } else if let operation = operations.values.first(where: { $0.released }) {
          XCTAssertFalse(
            queue.release(id: operation.id, at: 11, ports: &ports, retireBuffers: { _ in true }),
            "seed \(seed) step \(step): released work was released again")
        }
      } else if !offline {
        // Removal: every live operation becomes terminal removed in
        // acceptance order, and nothing new is admitted afterwards.
        queue.stop()
        let recovered = queue.recover(removed: true) { true }
        XCTAssertTrue(recovered, "seed \(seed) step \(step): removal recovery refused")
        offline = true
        for operation in live() {
          terminal(operation.id, .removed)
        }
      }
      drainPorts(step: step)
      XCTAssertEqual(
        queue.hasUnresolvedOperations, operations.values.contains { !$0.released },
        "seed \(seed) step \(step): unresolved-operation evidence disagrees with the model")
      XCTAssertEqual(
        queue.hasTerminalOperations, !terminalOrder.isEmpty,
        "seed \(seed) step \(step): terminal-operation evidence disagrees with the model")
    }

    // Endgame: remove the device if it still lives, then drain every
    // terminal operation. Whatever the sequence did, every operation must
    // release exactly once, in terminal order through the public drain.
    if !offline {
      queue.stop()
      XCTAssertTrue(queue.recover(removed: true) { true }, "seed \(seed): final removal refused")
      offline = true
      for operation in live() {
        terminal(operation.id, .removed)
      }
    }
    var releasedCount = 0
    while !terminalOrder.isEmpty {
      let outcome = queue.releaseTerminal(at: 20, ports: &ports) { _ in true }
      guard case .released(let id) = outcome else {
        XCTFail("seed \(seed): final drain stalled at \(outcome)")
        break
      }
      XCTAssertEqual(id, terminalOrder.first, "seed \(seed): terminal drain order violated")
      operations[id]!.released = true
      terminalOrder.removeFirst()
      releasedCount += 1
      drain(&ports.a, into: &operations, packetsSeen: &packetsSeen, seed: seed, step: steps)
      drain(&ports.b, into: &operations, packetsSeen: &packetsSeen, seed: seed, step: steps)
    }
    XCTAssertEqual(
      queue.releaseTerminal(at: 21, ports: &ports) { _ in true }, .empty,
      "seed \(seed): drain past the end is not empty")
    drain(&ports.a, into: &operations, packetsSeen: &packetsSeen, seed: seed, step: steps)
    drain(&ports.b, into: &operations, packetsSeen: &packetsSeen, seed: seed, step: steps)
    XCTAssertEqual(
      packetsSeen, operations.count,
      "seed \(seed): \(operations.count) operations produced \(packetsSeen) packets")
    XCTAssertEqual(ports.retained, 0, "seed \(seed): port credits leaked")
    XCTAssertFalse(queue.hasUnresolvedOperations, "seed \(seed): scheduler still reports unresolved work")
    XCTAssertFalse(queue.hasTerminalOperations, "seed \(seed): scheduler still reports terminal work")
    XCTAssertEqual(
      operations.values.count(where: { $0.released }), operations.count,
      "seed \(seed): unreleased operations remain")
  }

  func testPortLifecycleMatchesTheModelOnRandomWorkloads() {
    for seed: UInt64 in [11, 223, 3337, 44449, 555551, 6666667] {
      run(seed: seed, steps: 300)
    }
  }

  func testPortLifecycleMatchesTheModelOnAOneDeepDevice() {
    for seed: UInt64 in [77, 8888, 999999] {
      run(seed: seed, steps: 300, depth: 1)
    }
  }
}
