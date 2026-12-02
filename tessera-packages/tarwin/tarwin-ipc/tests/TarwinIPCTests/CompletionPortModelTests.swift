import TarwinIPC
import XCTest

/// §10.5.3–4 and §16.3 as an executable reference model. A deliberately naive
/// model (arrays, linear searches) is driven with the same deterministic
/// operation stream as the fixed-slot `CompletionPort`; every observable
/// outcome has to agree. The model states the contract directly:
///
/// - completions of one object are delivered in that object's submission
///   order, whatever order their backends finish in;
/// - every reserved operation yields exactly one terminal completion and is
///   never lost, also when the completion ring is full;
/// - a repeating operation has at most one unread MORE completion;
/// - the port never holds more than its capacity.
private struct Generator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9e37_79b9_7f4a_7c15
    var z = state
    z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
    z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
    return z ^ (z >> 31)
  }
  mutating func below(_ bound: Int) -> Int { Int(next() % UInt64(bound)) }
}

private struct Delivered: Equatable {
  var key: UInt64
  var more: Bool
  var error: UInt32
  var result: UInt64
  var kind: UInt32
}

private final class Model {
  enum Phase { case pending, cancelling, finished }
  struct Operation {
    let token: PortOperation
    let object: UInt64
    let key: UInt64
    let kind: UInt32
    let repeating: Bool
    var phase = Phase.pending
    /// Position reserved at submission and not yet used by a first packet.
    var reserved: Int?
    /// A MORE packet that the consumer has not acknowledged yet.
    var unreadPulse = false
  }
  struct Position {
    let id: Int
    var packet: Delivered?
    var pulseOf: Int?
  }
  /// A packet that left its object's order and is waiting for the consumer.
  struct Queued {
    let packet: Delivered
    let pulseOf: Int?
    /// Published while its subscription was live: the credit slot stays
    /// held until the consumer acknowledges the record.
    var creditInRing = false
  }

  let capacity: Int
  var operations: [Operation] = []
  var order: [UInt64: [Position]] = [:]
  var queue: [Queued] = []
  /// Published to the completion ring and not yet acknowledged.
  var ring: [Queued] = []
  var nextPosition = 0
  var posts = 0

  init(capacity: Int) { self.capacity = capacity }

  /// Slots in use: the contract's bound on what the port holds.
  var used: Int {
    var total = posts
    for operation in operations {
      switch operation.phase {
      case .pending, .cancelling: total += operation.repeating ? 2 : 1
      case .finished: break
      }
    }
    // Terminal packets not yet handed to the consumer, and pulses of finished
    // operations that are still unread.
    for (_, positions) in order {
      for position in positions where position.packet != nil {
        if let owner = position.pulseOf {
          if operations[owner].phase == .finished { total += 1 }
        } else {
          total += 1
        }
      }
    }
    for item in queue {
      if let owner = item.pulseOf {
        if operations[owner].phase == .finished { total += 1 }
      } else if item.packet.kind != 0 {
        total += 1
      }
    }
    for item in ring {
      if let owner = item.pulseOf, item.creditInRing, operations[owner].phase == .finished {
        total += 1
      }
    }
    return total
  }

  func append(_ object: UInt64) -> Int {
    nextPosition += 1
    order[object, default: []].append(Position(id: nextPosition, packet: nil, pulseOf: nil))
    return nextPosition
  }

  /// Fill one position and release the ready prefix of its object.
  func fill(_ object: UInt64, _ id: Int, _ packet: Delivered, pulseOf: Int?) -> Int {
    var positions = order[object]!
    let at = positions.firstIndex { $0.id == id }!
    positions[at].packet = packet
    positions[at].pulseOf = pulseOf
    var released = 0
    while let first = positions.first, let ready = first.packet {
      queue.append(Queued(packet: ready, pulseOf: first.pulseOf))
      positions.removeFirst()
      released += 1
    }
    order[object] = positions.isEmpty ? nil : positions
    return released
  }
}

final class CompletionPortModelTests: XCTestCase {
  private func delivered(_ packet: PortPacket) -> Delivered {
    Delivered(
      key: packet.key, more: packet.flags == 1, error: packet.error, result: packet.result0,
      kind: packet.kind)
  }

  private func delivered(_ record: RingRecord) -> Delivered {
    Delivered(
      key: UInt64(record.words[0]) | UInt64(record.words[1]) << 32, more: record.words[7] == 1,
      error: record.words[2], result: UInt64(record.words[8]) | UInt64(record.words[9]) << 32,
      kind: record.words[6])
  }

  /// One deterministic run. With `ringCount` the completions travel through
  /// a shared completion ring that the consumer reads lazily, so the ring
  /// fills and the port has to hold completions in the kernel.
  private func run(seed: UInt64, capacity: Int, steps: Int, ringCount: UInt32?) {
    var random = Generator(state: seed)
    let model = Model(capacity: capacity)
    let memory = ringCount.map { SharedMemory(stride: 64, count: $0) }
    defer { withExtendedLifetime(memory) {} }
    var producer = memory.flatMap { RingEndpoint(fresh: $0.view, completion: true, producer: true) }
    var consumer = memory.flatMap { RingEndpoint(fresh: $0.view, completion: true, producer: false) }
    var slab = [PortSlot](repeating: PortSlot(), count: capacity)
    var terminals = 0
    var reserved = 0
    slab.withUnsafeMutableBufferPointer { storage in
      var port = CompletionPort(storage: storage)!
      var clock: UInt64 = 0

      func rearmed(_ expected: [Int], _ seen: [PortOperation], _ step: Int) {
        XCTAssertEqual(
          seen, expected.map { model.operations[$0].token }, "rearm, seed \(seed) step \(step)")
      }

      /// The consumer acknowledged one packet: a pulse credit returns, and
      /// its still-pending subscription is asked to re-evaluate.
      func acknowledge(_ item: Model.Queued) -> [Int] {
        // A posted packet's slot returns when it is dequeued; on a ring port
        // that is when it is published, which `published` accounts for.
        if item.packet.kind == 0 && ringCount == nil { model.posts -= 1 }
        guard let owner = item.pulseOf else { return [] }
        model.operations[owner].unreadPulse = false
        return model.operations[owner].phase == .pending ? [owner] : []
      }

      func published(_ item: Model.Queued) {
        if item.packet.kind == 0 { model.posts -= 1 }
        var item = item
        if let owner = item.pulseOf { item.creditInRing = model.operations[owner].phase != .finished }
        model.ring.append(item)
      }

      for step in 0..<steps {
        clock += 1
        let live = model.operations.indices.filter { model.operations[$0].phase != .finished }
        switch random.below(100) {
        case 0..<24:
          // Submit. Few objects and few keys, so chains and cancellation
          // groups collide constantly.
          let object = UInt64(1 + random.below(4))
          let key = UInt64(1 + random.below(6))
          let kind = UInt32(1 + random.below(11))
          let repeating = random.below(3) == 0
          let fits = model.used + (repeating ? 2 : 1) <= capacity
          let token = port.reserve(object: object, key: key, kind: kind, repeating: repeating)
          XCTAssertEqual(token != nil, fits, "reserve, seed \(seed) step \(step)")
          if let token {
            reserved += 1
            model.operations.append(
              Model.Operation(
                token: token, object: object, key: key, kind: kind, repeating: repeating,
                reserved: model.append(object)))
          }
        case 24..<46:
          // A backend finishes, in any order relative to submission.
          guard !live.isEmpty else { continue }
          let at = live[random.below(live.count)]
          let operation = model.operations[at]
          let cancelled = operation.phase == .cancelling
          let failed = !cancelled && random.below(4) == 0
          let value = random.next() | 1
          var expected = Delivered(
            key: operation.key, more: false, error: 0, result: value, kind: operation.kind)
          if cancelled { expected = Delivered(key: operation.key, more: false, error: 26, result: 0, kind: operation.kind) }
          if failed {
            expected.error = 7
            expected.result = 0
          }
          let position = operation.reserved ?? model.append(operation.object)
          model.operations[at].reserved = nil
          model.operations[at].phase = .finished
          let released = model.fill(operation.object, position, expected, pulseOf: nil)
          let woken = port.finish(operation.token, at: clock) {
            XCTAssertFalse(cancelled, "a cancelled operation committed a result")
            var packet = PortPacket()
            packet.result0 = value
            if failed { packet.error = 7 }
            return packet
          }
          terminals += 1
          XCTAssertEqual(woken, released, "finish, seed \(seed) step \(step)")
          // The token is spent: a second finish changes nothing.
          XCTAssertEqual(port.finish(operation.token, at: clock) { PortPacket() }, 0)
        case 46..<64:
          // A repeating source fires.
          guard !live.isEmpty else { continue }
          let at = live[random.below(live.count)]
          let operation = model.operations[at]
          var packet = PortPacket()
          packet.result0 = random.next() | 1
          let pulse = port.more(operation.token, at: clock, packet)
          guard operation.repeating, operation.phase == .pending else {
            XCTAssertEqual(pulse, .inactive, "more, seed \(seed) step \(step)")
            continue
          }
          guard !operation.unreadPulse else {
            XCTAssertEqual(pulse, .inFlight, "more, seed \(seed) step \(step)")
            continue
          }
          let position = operation.reserved ?? model.append(operation.object)
          model.operations[at].reserved = nil
          model.operations[at].unreadPulse = true
          let released = model.fill(
            operation.object, position,
            Delivered(
              key: operation.key, more: true, error: 0, result: packet.result0,
              kind: operation.kind), pulseOf: at)
          XCTAssertEqual(pulse, .committed(wake: released), "more, seed \(seed) step \(step)")
        case 64..<72:
          // Port.cancel by key: every pending operation with that key, in
          // submission order, and none twice.
          let key = UInt64(1 + random.below(6))
          let expected = model.operations.indices.filter {
            model.operations[$0].phase == .pending && model.operations[$0].key == key
          }
          var scheduled: [PortOperation] = []
          let count = port.cancel(key: key) { scheduled.append($0) }
          XCTAssertEqual(count, expected.count, "cancel, seed \(seed) step \(step)")
          XCTAssertEqual(scheduled, expected.map { model.operations[$0].token })
          for at in expected { model.operations[at].phase = .cancelling }
        case 72..<78:
          var packet = PortPacket()
          packet.key = random.next()
          packet.result0 = random.next()
          packet.kind = 9  // a user post is always kind zero
          let fits = model.used < capacity
          XCTAssertEqual(port.post(packet), fits, "post, seed \(seed) step \(step)")
          if fits {
            model.posts += 1
            model.queue.append(
              Model.Queued(
                packet: Delivered(
                  key: packet.key, more: false, error: 0, result: packet.result0, kind: 0),
                pulseOf: nil))
          }
        default:
          if ringCount == nil {
            // Port.wait: dequeue in delivery order.
            var seen: [PortOperation] = []
            let packet = port.take { seen.append($0) }
            XCTAssertEqual(packet != nil, !model.queue.isEmpty, "take, seed \(seed) step \(step)")
            guard let packet else { continue }
            let item = model.queue.removeFirst()
            XCTAssertEqual(delivered(packet), item.packet, "take, seed \(seed) step \(step)")
            rearmed(acknowledge(item), seen, step)
          } else if random.below(3) != 0 {
            // The kernel publishes what the ring has room for.
            var seen: [PortOperation] = []
            let before = model.ring.count
            let step_ = port.publishNext(to: &producer!) { seen.append($0) }
            XCTAssertTrue(seen.isEmpty, "nothing was consumed, seed \(seed) step \(step)")
            if model.queue.isEmpty {
              XCTAssertNil(step_, "publish, seed \(seed) step \(step)")
            } else if before == Int(ringCount!) {
              XCTAssertEqual(step_, .wait, "full ring, seed \(seed) step \(step)")
            } else {
              guard case .transferred = step_ else {
                XCTFail("publish \(String(describing: step_)), seed \(seed) step \(step)")
                return
              }
              published(model.queue.removeFirst())
            }
          } else {
            // User space reads one record; the kernel sees the cursor move.
            var record = RingRecord()
            let popped = consumer!.pop(into: &record)
            if model.ring.isEmpty {
              XCTAssertEqual(popped, .wait, "pop, seed \(seed) step \(step)")
              continue
            }
            guard case .transferred = popped else {
              XCTFail("pop \(popped), seed \(seed) step \(step)")
              return
            }
            let item = model.ring.removeFirst()
            XCTAssertEqual(delivered(record), item.packet, "pop, seed \(seed) step \(step)")
            var seen: [PortOperation] = []
            XCTAssertNil(port.acknowledgeConsumed(from: &producer!) { seen.append($0) })
            rearmed(acknowledge(item), seen, step)
          }
        }
        XCTAssertEqual(port.available, model.queue.count, "queue, seed \(seed) step \(step)")
        XCTAssertLessThanOrEqual(model.used, capacity)
      }

      // Quiesce: finish everything still live and drain. Every reserved
      // operation must surface exactly one terminal completion.
      for at in model.operations.indices where model.operations[at].phase != .finished {
        clock += 1
        let operation = model.operations[at]
        let cancelled = operation.phase == .cancelling
        let position = operation.reserved ?? model.append(operation.object)
        model.operations[at].phase = .finished
        let released = model.fill(
          operation.object, position,
          Delivered(
            key: operation.key, more: false, error: cancelled ? 26 : 0, result: 0,
            kind: operation.kind), pulseOf: nil)
        XCTAssertEqual(port.finish(operation.token, at: clock) { PortPacket() }, released)
        terminals += 1
      }
      XCTAssertTrue(model.order.isEmpty, "a completion is stuck behind nothing, seed \(seed)")
      var drained = 0
      while !model.queue.isEmpty || !model.ring.isEmpty {
        if ringCount == nil {
          XCTAssertEqual(port.take().map(delivered), model.queue.removeFirst().packet)
        } else {
          while !model.queue.isEmpty, model.ring.count < Int(ringCount!) {
            guard case .transferred = port.publishNext(to: &producer!) else {
              XCTFail("drain publish, seed \(seed)")
              return
            }
            published(model.queue.removeFirst())
          }
          var record = RingRecord()
          guard case .transferred = consumer!.pop(into: &record) else {
            XCTFail("drain pop, seed \(seed)")
            return
          }
          XCTAssertEqual(delivered(record), model.ring.removeFirst().packet)
          XCTAssertNil(port.acknowledgeConsumed(from: &producer!) { _ in })
        }
        drained += 1
      }
      XCTAssertEqual(port.available, 0)
      XCTAssertNil(port.take())
      // Everything was returned: the whole capacity can be reserved again.
      for index in 0..<capacity {
        XCTAssertNotNil(
          port.reserve(object: 99, key: UInt64(index), kind: 1), "leaked slot, seed \(seed)")
      }
      XCTAssertNil(port.reserve(object: 99, key: 0, kind: 1))
    }
    XCTAssertEqual(terminals, reserved, "terminal completions, seed \(seed)")
  }

  func testQueueAgreesWithReferenceModel() {
    for seed in 1...40 {
      run(seed: UInt64(seed), capacity: 4 + seed % 13, steps: 1_500, ringCount: nil)
    }
  }

  func testFullCompletionRingHoldsCompletionsInOrderAndLosesNothing() {
    for seed in 1...12 {
      // Capacity far above the ring: the ring fills long before the port.
      run(seed: 0x51ed_0000 + UInt64(seed), capacity: 200, steps: 3_000, ringCount: 64)
    }
  }
}
