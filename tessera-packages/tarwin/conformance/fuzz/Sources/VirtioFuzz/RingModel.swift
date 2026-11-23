import FuzzCore
import VirtioGuest

/// The device-visible memory of one split ring, as the driver's accessors
/// see it. The harness is the device: it writes the used ring and its index
/// with whatever the script says, and records every driver store in order.
final class RingMemory {
  enum Event: Equatable {
    case descriptor(Int, UInt64, UInt32, UInt16, UInt16)
    case available(Int, UInt16)
    case index(UInt16)
  }

  let size: Int
  var usedIndex: UInt16 = 0
  var used: [(id: UInt32, length: UInt32)]
  var events: [Event] = []
  var usedReadOutside = false

  init(size: Int) {
    self.size = size
    used = Array(repeating: (0, 0), count: max(size, 1))
  }

  func descriptor(_ slot: Int, _ iova: UInt64, _ length: UInt32, _ flags: UInt16, _ next: UInt16) {
    events.append(.descriptor(slot, iova, length, flags, next))
  }
  func available(_ slot: Int, _ head: UInt16) { events.append(.available(slot, head)) }
  func publish(_ value: UInt16) { events.append(.index(value)) }

  func usedId(_ slot: Int) -> UInt32 {
    guard slot >= 0, slot < size else {
      usedReadOutside = true
      return 0
    }
    return used[slot].id
  }
  func usedLength(_ slot: Int) -> UInt32 {
    guard slot >= 0, slot < size else {
      usedReadOutside = true
      return 0
    }
    return used[slot].length
  }

  /// The device returns a buffer: one used entry and the index after it.
  func deviceUse(id: UInt32, length: UInt32) {
    used[Int(usedIndex) % max(size, 1)] = (id, length)
    usedIndex &+= 1
  }

  func take() -> [Event] {
    defer { events = [] }
    return events
  }
}

func fits(_ address: UInt64, _ bytes: UInt64) -> Bool {
  bytes > 0 && bytes - 1 <= UInt64.max - address
}

func disjoint(_ a: UInt64, _ aBytes: UInt64, _ b: UInt64, _ bBytes: UInt64) -> Bool {
  a <= b ? b - a >= aBytes : a - b >= bBytes
}

/// The harness's own account of a split ring, kept from Virtio 1.2 section
/// 2.7: which descriptors belong to a buffer the device still holds, how
/// many bytes of each buffer the device may write, and what a used entry
/// must name to be believed.
struct RingOracle {
  struct Live {
    var cookie: UInt64
    var writable: UInt32
    var slots: [Int]
    var sequence: UInt64
  }

  let size: Int
  var live: [Int: Live] = [:]
  var owned = Set<Int>()
  var published: UInt16 = 0
  var consumed: UInt16 = 0
  var broken = false
  var sequence: UInt64 = 0

  init(size: Int) { self.size = size }

  /// Section 2.7.4.2 and 2.7.5: a buffer has at least one element, no empty
  /// or wrapping element, at most 2^32 - 1 bytes, every device-readable
  /// element before every device-writable one, and a free descriptor each.
  func accepts(_ parts: [Segment]) -> Bool {
    guard !broken, size > 0, !parts.isEmpty, parts.count <= size - owned.count else { return false }
    var total: UInt64 = 0
    var wrote = false
    for part in parts {
      guard fits(part.iova, UInt64(part.length)) else { return false }
      total += UInt64(part.length)
      if part.deviceWrites { wrote = true } else if wrote { return false }
    }
    return total <= 0xffff_ffff
  }

  /// Judge the stores one submission made and take the buffer into the
  /// account. `parts` is the buffer the caller asked for, when the harness
  /// knows it. Returns the chain as the device would read it.
  @discardableResult
  mutating func judgeSubmit(
    accepted: Bool, cookie: UInt64, parts: [Segment]?, events: [RingMemory.Event],
    _ e: inout FuzzEvaluation
  ) -> [Segment] {
    guard accepted else {
      e.require(events.isEmpty, "refused-submit-published")
      return []
    }
    var chain: [(slot: Int, iova: UInt64, length: UInt32, flags: UInt16, next: UInt16)] = []
    var tail: [RingMemory.Event] = []
    for event in events {
      if case .descriptor(let slot, let iova, let length, let flags, let next) = event, tail.isEmpty {
        chain.append((slot, iova, length, flags, next))
      } else {
        tail.append(event)
      }
    }
    let head = chain.first?.slot ?? -1
    e.require(
      !chain.isEmpty
        && tail == [
          .available(Int(published) % size, UInt16(truncatingIfNeeded: head)),
          .index(published &+ 1),
        ], "available-ring-differs")
    var slots: [Int] = []
    var segments: [Segment] = []
    var sound = true
    var writable: UInt32 = 0
    for (index, link) in chain.enumerated() {
      if link.slot < 0 || link.slot >= size || owned.contains(link.slot) || slots.contains(link.slot) {
        e.fail("descriptor-overwrote-live-chain")
      }
      slots.append(link.slot)
      let last = index == chain.count - 1
      if link.flags & ~3 != 0 || (link.flags & 1 != 0) == last
        || (!last && Int(link.next) != chain[index + 1].slot)
      {
        sound = false
      }
      let writes = link.flags & 2 != 0
      if writes { writable &+= link.length }
      segments.append(Segment(iova: link.iova, length: link.length, deviceWrites: writes))
    }
    if let parts, parts != segments { sound = false }
    e.require(sound, "chain-differs-from-segments")
    if head >= 0, head < size {
      live[head] = Live(cookie: cookie, writable: writable, slots: slots, sequence: sequence)
      owned.formUnion(slots)
    }
    published &+= 1
    sequence += 1
    return segments
  }

  /// What reading the used ring must yield: nothing while the index has not
  /// moved; a buffer when the entry names the head of a buffer the device
  /// holds and claims no more bytes than that buffer let it write; a broken
  /// queue for anything else, from then on.
  mutating func expectedConsume(_ memory: RingMemory) -> UsedResult {
    if broken || size == 0 { return .broken }
    let delta = memory.usedIndex &- consumed
    if delta == 0 { return .empty }
    if Int(delta) > live.count {
      broken = true
      return .broken
    }
    let entry = memory.used[Int(consumed) % size]
    guard entry.id < UInt32(size), let request = live[Int(entry.id)],
      entry.length <= request.writable
    else {
      broken = true
      return .broken
    }
    live[Int(entry.id)] = nil
    owned.subtract(request.slots)
    consumed &+= 1
    return .completed(UsedBuffer(cookie: request.cookie, written: entry.length))
  }

  mutating func judgeConsume(_ result: UsedResult, _ memory: RingMemory, _ e: inout FuzzEvaluation)
    -> UsedResult
  {
    if case .completed(let buffer) = result {
      let match = live.values.first { $0.cookie == buffer.cookie }
      e.require(match != nil, "completed-unowned-buffer")
      if let match { e.require(buffer.written <= match.writable, "completed-more-than-writable") }
    }
    let expected = expectedConsume(memory)
    e.require(result == expected, "consume-differs-from-rules")
    e.require(!memory.usedReadOutside, "used-read-outside-ring")
    return expected
  }

  var liveHeads: [Int] { live.keys.sorted() }
  var cookiesInOrder: [UInt64] { live.values.sorted { $0.sequence < $1.sequence }.map(\.cookie) }
}

let addressTable: [UInt64] = [
  0x1000, 0x2000, 0x3000, 0x1010, 0x100f, 0xffff_ffff_ffff_fff0, 0xffff_ffff_ffff_fff8, 0,
]

extension FuzzBytes {
  /// One address: a table entry, or eight raw bytes when bit 7 is set.
  mutating func address() -> UInt64 {
    let selector = u8()
    return selector & 0x80 != 0 ? u64() : addressTable[Int(selector & 7)]
  }
  /// One count: a table entry, or four raw bytes when bit 7 is set.
  mutating func pick(_ table: [UInt32]) -> UInt32 {
    let selector = u8()
    return selector & 0x80 != 0 ? u32() : table[Int(selector) % table.count]
  }
}

extension VirtioGuestFuzz {
  static let ringLengths: [UInt32] = [16, 1, 512, 4096, 0, 0xffff_ffff, 0x8000_0000, 0x1000]

  static func ringSize(_ byte: UInt8) -> Int { 1 << Int(byte % 6) }

  /// The device's side of one step, shared by every scenario with a ring:
  /// 1 sets the used index, 2 returns an arbitrary entry, 3 returns a
  /// buffer the device does hold.
  static func deviceStep(
    _ op: UInt8, _ bytes: inout FuzzBytes, _ memory: RingMemory, _ oracle: RingOracle
  ) {
    switch op {
    case 1: memory.usedIndex = bytes.u16()
    case 2: memory.deviceUse(id: bytes.u32(), length: bytes.u32())
    default:
      let heads = oracle.liveHeads
      let which = Int(bytes.u8())
      let claim = bytes.u32()
      guard !heads.isEmpty else { return }
      let head = heads[which % heads.count]
      let writable = oracle.live[head]!.writable
      memory.deviceUse(id: UInt32(head), length: which & 0x80 != 0 ? claim : min(claim, writable))
    }
  }

  /// A split ring under a device that writes anything into the used ring.
  static func ring(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var e = FuzzEvaluation(outcome: "ring")
    let sizeByte = bytes.u8()
    var queue = SplitQueue()
    if sizeByte & 0x80 != 0 {
      // Sizes no ring has.
      let count = Int(bytes.u16()) + Int(sizeByte & 1) * 65536 - Int(sizeByte & 2)
      let sound = count >= 1 && count <= 32768 && count & (count - 1) == 0
      let took = queue.initialize(count)
      e.require(took == sound, "ring-size-differs-from-rules")
      e.edge("ring:size:\(took)")
      if !took {
        let memory = RingMemory(size: 1)
        e.require(
          !queue.submit(
            1, [Segment(iova: 0x1000, length: 8, deviceWrites: false)],
            { memory.descriptor($0, $1, $2, $3, $4) }, { memory.available($0, $1) },
            { memory.publish($0) }) && memory.events.isEmpty, "refused-submit-published")
      }
      return e
    }
    let size = ringSize(sizeByte)
    guard queue.initialize(size) else {
      e.fail("ring-size-differs-from-rules")
      return e
    }
    e.require(!queue.initialize(size), "ring-size-differs-from-rules")
    let memory = RingMemory(size: size)
    var oracle = RingOracle(size: size)
    var cookie: UInt64 = 0x1000
    var steps = 0
    while !bytes.exhausted, steps < 64 {
      steps += 1
      let op = bytes.u8() % 6
      switch op {
      case 0:
        var parts: [Segment] = []
        for _ in 0..<Int(bytes.u8() % 6) {
          let selector = bytes.u8()
          if selector & 0x80 != 0 {
            parts.append(
              Segment(iova: bytes.u64(), length: bytes.u32(), deviceWrites: selector & 0x40 != 0))
          } else {
            parts.append(
              Segment(
                iova: addressTable[Int(selector & 7)], length: ringLengths[Int(selector >> 3 & 7)],
                deviceWrites: selector & 0x40 != 0))
          }
        }
        cookie += 1
        let expected = oracle.accepts(parts)
        let accepted = queue.submit(
          cookie, parts, { memory.descriptor($0, $1, $2, $3, $4) }, { memory.available($0, $1) },
          { memory.publish($0) })
        e.require(accepted == expected, "submit-differs-from-rules")
        oracle.judgeSubmit(
          accepted: accepted, cookie: cookie, parts: parts, events: memory.take(), &e)
        e.edge("ring:submit:\(accepted):\(min(parts.count, 3))")
      case 1, 2, 3:
        deviceStep(op, &bytes, memory, oracle)
      case 4:
        let result = queue.consume({ memory.usedIndex }, { memory.usedId($0) }, { memory.usedLength($0) })
        switch oracle.judgeConsume(result, memory, &e) {
        case .empty: e.edge("ring:consume:empty")
        case .broken: e.edge("ring:consume:broken")
        case .completed: e.edge("ring:consume:completed")
        }
      default:
        let order = oracle.cookiesInOrder
        e.require(queue.liveCookiesInPublicationOrder() == order, "restart-order-differs")
        if bytes.u8() & 1 != 0 {
          e.require(queue.retireForRestart() == order, "restart-order-differs")
          e.require(queue.size == 0 && queue.outstanding == 0, "counters-differ")
          e.edge("ring:retired:\(min(order.count, 3))")
          return e
        }
      }
      e.require(
        queue.outstanding == oracle.live.count && queue.published == oracle.published
          && queue.consumed == oracle.consumed && queue.broken == oracle.broken, "counters-differ")
    }
    return e
  }

  static let inputLengths: [UInt32] = [8, 64, 4096, 65536, 12, 0, 65544, 16]
  static let streamLengths: [UInt32] = [1, 64, 4096, 65536, 0, 65537, 512, 16]

  /// The buffer owners built on a ring: virtio-input's two queues, and the
  /// console and entropy byte queues.
  static func owners(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let kind = bytes.u8() % 5
    let size = ringSize(bytes.u8())
    return kind < 2
      ? inputOwner(&bytes, events: kind == 0, size: size)
      : byteStream(&bytes, [.consoleReceive, .consoleTransmit, .entropy][Int(kind) - 2], size: size)
  }

  static func inputOwner(_ bytes: inout FuzzBytes, events: Bool, size: Int) -> FuzzEvaluation {
    var e = FuzzEvaluation(outcome: events ? "input-events" : "input-status")
    guard var owner = InputQueueOwner(kind: events ? .events : .status, count: size) else {
      e.fail("ring-size-differs-from-rules")
      return e
    }
    let memory = RingMemory(size: size)
    var oracle = RingOracle(size: size)
    var held: [UInt64: (bytes: UInt32, result: UInt32?)] = [:]
    var stopped = false
    var steps = 0
    while !bytes.exhausted, steps < 64 {
      steps += 1
      let op = bytes.u8() % 7
      switch op {
      case 0:
        let cookie = UInt64(bytes.u8() % 8)
        let iova = bytes.address()
        let length = bytes.pick(inputLengths)
        let part = Segment(iova: iova, length: length, deviceWrites: events)
        let accepted = owner.submit(
          cookie: cookie, iova: iova, bytes: length,
          descriptor: { memory.descriptor($0, $1, $2, $3, $4) },
          available: { memory.available($0, $1) }, publish: { memory.publish($0) })
        let wellFormed =
          !stopped && cookie != 0 && held[cookie] == nil && held.count < size && length > 0
          && length % 8 == 0 && oracle.accepts([part])
        if accepted { e.require(wellFormed, "accepted-bad-buffer") }
        if wellFormed && length <= 4096 { e.require(accepted, "sound-buffer-refused") }
        oracle.judgeSubmit(
          accepted: accepted, cookie: cookie, parts: [part], events: memory.take(), &e)
        if accepted { held[cookie] = (length, nil) }
        e.edge("owner:submit:\(accepted)")
      case 1, 2, 3:
        deviceStep(op, &bytes, memory, oracle)
      case 4:
        let result = owner.poll(
          acquire: { memory.usedIndex }, head: { memory.usedId($0) },
          written: { memory.usedLength($0) })
        var expected: InputQueueOwner.Completion?
        if !stopped {
          switch oracle.expectedConsume(memory) {
          case .empty: break
          case .broken:
            stopped = true
            for key in held.keys where held[key]!.result == nil { held[key]!.result = 0 }
          case .completed(let buffer):
            let amount = events ? buffer.written : 0
            held[buffer.cookie]?.result = amount
            expected = InputQueueOwner.Completion(cookie: buffer.cookie, written: amount)
          }
        }
        if let result {
          // Judged against the buffer itself, whatever the account says.
          let buffer = held[result.cookie]
          e.require(buffer != nil, "completed-unowned-buffer")
          if let buffer { e.require(result.written <= buffer.bytes, "completed-more-than-writable") }
        }
        e.require(result == expected, "poll-differs-from-rules")
        e.require(!memory.usedReadOutside, "used-read-outside-ring")
        e.edge("owner:poll:\(result != nil):\(oracle.broken)")
      case 5:
        owner.stop()
        stopped = true
        for key in held.keys where held[key]!.result == nil { held[key]!.result = 0 }
        e.edge("owner:stop")
      default:
        let cookie = UInt64(bytes.u8() % 8)
        let drains = bytes.u8() & 1 != 0
        var drained = 0
        let result = owner.release(cookie: cookie) {
          drained += 1
          return drains
        }
        let ready = held[cookie]?.result
        e.require(result == nil || (drained == 1 && drains), "released-without-drain")
        e.require(ready != nil || drained == 0, "drained-uncompleted-buffer")
        e.require(result == (drains ? ready : nil), "release-differs-from-rules")
        if result != nil { held[cookie] = nil }
        e.edge("owner:release:\(result != nil)")
      }
      e.require(owner.liveBufferCount == held.count, "counters-differ")
      e.require(owner.broken == oracle.broken, "counters-differ")
    }
    return e
  }

  static func byteStream(_ bytes: inout FuzzBytes, _ channel: ByteChannel, size: Int)
    -> FuzzEvaluation
  {
    var e = FuzzEvaluation(outcome: "stream-\(channel)")
    guard var stream = ByteStreamQueue(channel: channel, count: size) else {
      e.fail("ring-size-differs-from-rules")
      return e
    }
    let memory = RingMemory(size: size)
    var oracle = RingOracle(size: size)
    var capacity: UInt32?
    var pending: ByteDelivery?
    var stopped = false
    var next: UInt64 = 0
    var steps = 0
    while !bytes.exhausted, steps < 64 {
      steps += 1
      let op = bytes.u8() % 7
      switch op {
      case 0:
        let iova = bytes.address()
        let length = bytes.pick(streamLengths)
        let part = Segment(iova: iova, length: length, deviceWrites: channel.deviceWrites)
        let accepted = stream.submit(
          iova: iova, length: length, descriptor: { memory.descriptor($0, $1, $2, $3, $4) },
          available: { memory.available($0, $1) }, publish: { memory.publish($0) })
        let wellFormed = !stopped && capacity == nil && oracle.accepts([part])
        if accepted { e.require(wellFormed, "accepted-bad-buffer") }
        if wellFormed && length <= 4096 { e.require(accepted, "sound-buffer-refused") }
        if accepted { next += 1 }
        oracle.judgeSubmit(
          accepted: accepted, cookie: next, parts: [part], events: memory.take(), &e)
        if accepted { capacity = length }
        e.edge("stream:submit:\(accepted)")
      case 1, 2, 3:
        deviceStep(op, &bytes, memory, oracle)
      case 4:
        stream.poll(
          acquire: { memory.usedIndex }, head: { memory.usedId($0) },
          written: { memory.usedLength($0) })
        guard !stopped, let capacity, pending == nil else { break }
        switch oracle.expectedConsume(memory) {
        case .empty: break
        case .broken:
          stopped = true
          pending = .dropped
        case .completed(let buffer):
          switch channel {
          case .consoleReceive: pending = .consoleInput(buffer.written)
          case .consoleTransmit: pending = .consoleSent(capacity)
          case .entropy:
            if buffer.written == 0 {
              stopped = true
              pending = .dropped
            } else {
              pending = .uncreditedRandom(buffer.written)
            }
          }
        }
        e.require(!memory.usedReadOutside, "used-read-outside-ring")
      case 5:
        stream.stop()
        stopped = true
        // A reset gives up whatever the device had written, read or not.
        if capacity != nil { pending = .dropped }
        e.edge("stream:stop")
      default:
        let drains = bytes.u8() & 1 != 0
        var drained = 0
        let result = stream.release {
          drained += 1
          return drains
        }
        e.require(result == nil || (drained == 1 && drains), "released-without-drain")
        e.require(pending != nil || drained == 0, "drained-uncompleted-buffer")
        switch result {
        case .consoleInput(let count), .uncreditedRandom(let count):
          e.require(count <= capacity ?? 0, "completed-more-than-writable")
        default: break
        }
        e.require(result == (drains ? pending : nil), "release-differs-from-rules")
        if let result {
          capacity = nil
          pending = nil
          e.edge("stream:release:\(result)".prefix { $0 != "(" }.description)
        }
      }
    }
    return e
  }
}
