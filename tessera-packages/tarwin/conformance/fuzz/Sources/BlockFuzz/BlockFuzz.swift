import FuzzCore
import TarwinBlock
import TarwinBlockWire
import TarwinIPC

/// Hostile-input target for the kernel block scheduler and the train-private
/// block wire records (Tarwin sections 20.1 and 20.2, Appendix A.4). The
/// first 128 input bytes are a request record, the next 128 a completion
/// record, and the rest is a normalized operation script run against a real
/// fixed-slot `BlockQueue`. Every admission, issue, completion, restart and
/// removal decision is compared with `BlockScheduleOracle`'s full rescan of
/// the ordering rule.
public enum BlockFuzz: FuzzTarget {
  public static let name = "block-scheduler"
  public static let surface = "block-queue-and-wire"
  public static let maximumInputBytes = 2 + 256 + 48 * 16
  public static let failureVocabulary = [
    "request-accepted-malformed", "request-valid-refused", "request-not-canonical",
    "completion-accepted-malformed", "completion-valid-refused", "completion-not-canonical",
    "scheduler-construction-refused", "enqueue-acceptance-mismatch", "enqueue-id-mismatch",
    "dispatch-mismatch", "completion-mismatch", "restart-mismatch", "removal-order-mismatch",
    "scheduler-count-mismatch", "scheduler-epoch-mismatch", "scheduler-id-mismatch",
    "bandwidth-mismatch", "drain-mismatch", "drain-stuck", "drain-completion-refused",
  ]

  // MARK: fixed-slot storage

  final class SlotSlab {
    let slots: UnsafeMutableBufferPointer<BlockSlot>
    init(count: Int) {
      slots = UnsafeMutableBufferPointer<BlockSlot>.allocate(capacity: count)
      for index in slots.indices { slots.baseAddress!.advanced(by: index).initialize(to: BlockSlot()) }
    }
    deinit {
      slots.deinitialize()
      slots.deallocate()
    }
  }

  // MARK: input and seed encoding

  static func recordBytes(_ record: borrowing RingRecord) -> [UInt8] {
    var writer = FuzzWriter()
    for index in 0..<32 { writer.u32(record.words[index]) }
    return writer.bytes
  }

  static func record(from bytes: [UInt8], at start: Int) -> RingRecord {
    var record = RingRecord()
    for word in 0..<32 {
      var value: UInt32 = 0
      for byte in 0..<4 {
        let at = start + word * 4 + byte
        if at < bytes.count { value |= UInt32(bytes[at]) << UInt32(8 * byte) }
      }
      record.words[word] = value
    }
    return record
  }

  static func operation(
    _ kind: UInt8, _ a: UInt8 = 0, _ b: UInt8 = 0, _ c: UInt8 = 0,
    _ x: UInt32 = 0, _ y: UInt32 = 0, _ z: UInt32 = 0
  ) -> [UInt8] {
    var writer = FuzzWriter()
    writer.u8(kind)
    writer.u8(a)
    writer.u8(b)
    writer.u8(c)
    writer.u32(x)
    writer.u32(y)
    writer.u32(z)
    return writer.bytes
  }

  static func seed(script: [UInt8], validWire: Bool = true) -> [UInt8] {
    var prefix: [UInt8] = []
    if validWire,
      let request = BlockRequest(
        id: 1, epoch: 1, lba: 0, blocks: 1, queue: 0, op: .write, qos: .interactive,
        payload: BlockPayload(list: 0x1000, vectors: 1))
    {
      prefix = recordBytes(request.record())
      prefix += recordBytes(BlockCompletion(id: 1, epoch: 1, queue: 0, status: .ok).record())
    } else {
      prefix = [UInt8](repeating: 0, count: 256)
    }
    var writer = FuzzWriter()
    writer.append(prefix)
    // One hardware queue, depth two, eleven slots; every feature available.
    writer.u8(0 | (1 << 2) | (3 << 4))
    writer.u8(0x0f | 0x20 | 0x80)
    writer.append(script)
    return writer.bytes
  }

  public static func seeds() -> [[UInt8]] {
    var seeds: [[UInt8]] = []
    // Low-class write first, interactive read bypassing it, then completion.
    seeds.append(seed(script:
      operation(0, 1, 0, 1, 0, 4, 0)
      + operation(6, 0)
      + operation(0, 0, 0, 3, 2, 1, 0)
      + operation(6, 0)
      + operation(9, 0, 0, 0, 1)
      + operation(6, 0)
      + operation(9, 0, 0, 0, 2)))
    // Conflicting writes keep acceptance order despite QoS bypass.
    seeds.append(seed(script:
      operation(0, 1, 0, 0, 0, 4, 0)
      + operation(0, 1, 0, 4, 2, 4, 0)
      + operation(6, 0)
      + operation(9, 0, 0, 0, 1)
      + operation(6, 0)))
    // A flush is a device-wide barrier and a restart replays in order.
    seeds.append(seed(script:
      operation(0, 1, 0, 1, 0, 1, 0)
      + operation(0, 2, 0, 4, 0, 0, 0)
      + operation(0, 0, 0, 5, 40, 1, 0)
      + operation(12)
      + operation(6, 0)
      + operation(9, 0, 0, 0, 1)
      + operation(6, 0)))
    // Background and foreground completions under contention measure both
    // sides; a later foreground request bypasses throttled Background work.
    seeds.append(seed(script:
      operation(0, 0, 0, 0, 0, 8, 0)
      + operation(6, 0)
      + operation(0, 0, 0, 4, 16, 8, 0)
      + operation(9, 0, 0, 0, 1)
      + operation(0, 0, 0, 0, 32, 8, 0)
      + operation(6, 0)
      + operation(9, 0, 0, 0, 2)
      + operation(0, 0, 0, 4, 48, 8, 0)
      + operation(6, 0)
      + operation(9, 0, 0, 0, 4)
      + operation(6, 0)
      + operation(9, 0, 0, 0, 3)))
    // Zone and atomic shapes, unsupported feature bits in other seeds, and
    // removal with live work.
    seeds.append(seed(script:
      operation(0, 6, 1, 1, 0, 8, 0)
      + operation(0, 7, 0, 4, 0, 1, 0)
      + operation(13)))
    seeds.append(seed(script: operation(13), validWire: false))
    // Malformed wire prefixes: trailing nonzero request word, bad completion
    // status, and an inconsistent zone payload.
    var trailing = seed(script: [])
    if trailing.count > 15 * 4 { trailing[15 * 4] = 1 }
    seeds.append(trailing)
    var badStatus = seed(script: [])
    if badStatus.count > 128 { badStatus[128 + 2] = 9 }
    seeds.append(badStatus)
    var badZone = seed(script: [])
    // A write carrying a zone action violates the zone/none consistency rule.
    badZone[14 * 4] = UInt8(ZoneAction.open.rawValue)
    seeds.append(badZone)
    return seeds
  }

  // MARK: independent wire oracle

  static func word(_ record: borrowing RingRecord, _ index: Int) -> UInt64 {
    UInt64(record.words[index]) | UInt64(record.words[index + 1]) << 32
  }

  struct WireRequestOracle {
    var id: UInt64
    var lba: UInt64
    var blocks: UInt64
    var op: BlockOp
    var qos: IoQos
    var list: UInt64
    var vectors: UInt32
    var zone: ZoneAction
  }

  static func oracleRequest(
    _ record: borrowing RingRecord, epoch: UInt64, queue: UInt32
  ) -> WireRequestOracle? {
    guard record.words[0] & 0xffff == 1, record.words[1] == 0, word(record, 4) == epoch,
      record.words[13] == queue,
      let op = BlockOp(rawValue: UInt8(truncatingIfNeeded: record.words[0] >> 16)),
      let qos = IoQos(rawValue: UInt8(record.words[0] >> 24)),
      let zone = ZoneAction(rawValue: record.words[14])
    else { return nil }
    for index in 15..<32 where record.words[index] != 0 { return nil }
    let id = word(record, 2), lba = word(record, 6), blocks = word(record, 8)
    let list = word(record, 10), vectors = record.words[12]
    guard id != 0, epoch != 0, (op == .zone) == (zone != .none) else { return nil }
    let data = op == .read || op == .write || op == .fua || op == .atomic
    if data {
      guard vectors > 0, list % 8 == 0,
        UInt64(vectors) * 16 - 1 <= UInt64.max - list
      else { return nil }
    } else if list != 0 || vectors != 0 { return nil }
    if op == .flush {
      guard blocks == 0, lba == 0 else { return nil }
    } else if blocks == 0 || blocks - 1 > UInt64.max - lba { return nil }
    return WireRequestOracle(
      id: id, lba: lba, blocks: blocks, op: op, qos: qos, list: list, vectors: vectors,
      zone: zone)
  }

  static func oracleCompletion(_ record: borrowing RingRecord) -> Bool {
    guard record.words[0] & 0xffff == 1, record.words[0] & 0xff00_0000 == 0,
      word(record, 2) != 0, word(record, 4) != 0,
      BlockStatus(rawValue: UInt8(record.words[0] >> 16)) != nil
    else { return false }
    for index in 6..<32 where record.words[index] != 0 { return false }
    return true
  }

  static func checkWire(_ input: [UInt8], result: inout FuzzEvaluation) {
    let epoch = UInt64(input.count == 0 ? 1 : input[0] | 1)
    let lane = UInt32(input.count > 1 ? input[1] & 1 : 0)
    let requestRecord = record(from: input, at: 0)
    let request = BlockRequest(record: requestRecord, epoch: epoch, queue: lane)
    let oracle = oracleRequest(requestRecord, epoch: epoch, queue: lane)
    if request == nil && oracle != nil {
      result.fail("request-valid-refused")
    } else if request != nil && oracle == nil {
      result.fail("request-accepted-malformed")
    } else if let request {
      result.edge("wire:request:op:\(request.op.rawValue)")
      result.require(recordBytes(request.record()) == recordBytes(requestRecord), "request-not-canonical")
    } else {
      result.edge("wire:request:refused")
    }

    let completionRecord = record(from: input, at: 128)
    let completion = BlockCompletion(record: completionRecord)
    let completionValid = oracleCompletion(completionRecord)
    if completion == nil && completionValid {
      result.fail("completion-valid-refused")
    } else if completion != nil && !completionValid {
      result.fail("completion-accepted-malformed")
    } else if let completion {
      result.edge("wire:completion:status:\(completion.status.rawValue)")
      result.require(
        recordBytes(completion.record()) == recordBytes(completionRecord),
        "completion-not-canonical")
    } else {
      result.edge("wire:completion:refused")
    }
  }

  // MARK: script decoding and evaluation

  static func shaped(_ raw: UInt32, _ selector: UInt8, capacity: UInt64) -> UInt64 {
    switch selector & 15 {
    case 0: return UInt64(raw) % capacity
    case 1: return 0
    case 2: return 1
    case 3: return capacity - 1
    case 4: return capacity
    case 5: return UInt64.max
    case 6: return UInt64.max - 1
    case 7: return UInt64(raw)
    case 8: return UInt64(raw % 4)
    case 9: return UInt64(raw % 8)
    default: return UInt64(raw % 32)
    }
  }

  static func checkState(
    _ queue: borrowing BlockQueue, _ oracle: BlockScheduleOracle, result: inout FuzzEvaluation
  ) {
    result.require(queue.count == oracle.entries.count, "scheduler-count-mismatch")
    result.require(queue.epoch == oracle.epoch, "scheduler-epoch-mismatch")
    result.require(queue.lastId == oracle.nextId &- 1, "scheduler-id-mismatch")
    result.require(
      queue.bandwidthForeground == oracle.bandwidthForeground
        && queue.bandwidthBackground == oracle.bandwidthBackground,
      "bandwidth-mismatch")
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var result = FuzzEvaluation(outcome: "script")
    checkWire(input, result: &result)

    var reader = FuzzBytes(input)
    _ = reader.take(256)
    let configuration = reader.u8()
    let features = reader.u8()
    let queueCount = UInt32(1 + (configuration & 3))
    let depth = UInt32(1 + ((configuration >> 2) & 3))
    let pendingLimit = max(Int(queueCount), 8 + Int((configuration >> 4) & 7))
    let capacity: UInt64 = 96
    let atomicChoices: [UInt32] = [0, 1, 2, 4]
    let atomicUnit = atomicChoices[Int((features >> 5) & 3)]
    let zoneBlocks: UInt64 = features & 0x80 == 0 ? 0 : 8
    guard
      let limits = BlockLimits(
        capacity: capacity, blockBytes: configuration & 0x80 == 0 ? 512 : 4096,
        maxVectors: 8, flush: features & 1 != 0, fua: features & 2 != 0,
        discard: features & 4 != 0, zero: features & 8 != 0,
        readOnly: features & 0x10 != 0, atomicUnit: atomicUnit, zoneBlocks: zoneBlocks)
    else {
      result.fail("scheduler-construction-refused")
      return result
    }

    let slab = SlotSlab(count: pendingLimit)
    guard
      var queue = BlockQueue(
        limits: limits, queueCount: queueCount, pendingLimit: pendingLimit, depth: depth,
        slots: slab.slots)
    else {
      result.fail("scheduler-construction-refused")
      return result
    }
    var oracle = BlockScheduleOracle(
      queueCount: queueCount, depth: depth, pendingLimit: pendingLimit,
      blockBytes: limits.blockBytes)

    let operations: [BlockOp] = [.read, .write, .flush, .fua, .discard, .zero, .zone, .atomic]
    let classes: [IoQos] = [.background, .utility, .standard, .initiated, .interactive, .deadline]
    let zoneActions: [ZoneAction] = [.open, .close, .finish, .reset]
    var steps = 0
    while reader.remaining >= 16 && steps < 48 {
      steps += 1
      let kind = reader.u8() & 15
      let a = reader.u8()
      let b = reader.u8()
      let c = reader.u8()
      let x = reader.u32()
      let y = reader.u32()
      let z = reader.u32()
      switch kind {
      case 0...5:
        let op = operations[Int(a) % operations.count]
        let qos = classes[Int(c) % classes.count]
        let lane = UInt32(z & 0xff) % (queueCount + 1)
        var zone = ZoneAction.none
        if op == .zone {
          if b & 8 == 0 { zone = zoneActions[Int(b >> 4) % zoneActions.count] }
        } else if b & 8 != 0 {
          zone = zoneActions[Int(b >> 4) % zoneActions.count]
        }
        let command = BlockCommand(
          op: op, lba: shaped(x, a >> 4, capacity: capacity),
          blocks: shaped(y, b >> 4, capacity: capacity), qos: qos, queue: lane,
          zone: zone)
        result.edge("script:enqueue:\(op.rawValue):\(command.blocks == 0)")
        let accepted = queue.accepts(command)
        let oracleAccepted = oracle.accepts(command, limits: limits)
        guard accepted == oracleAccepted else {
          result.fail("enqueue-acceptance-mismatch")
          return result
        }
        let id = queue.enqueue(command)
        let oracleId = oracle.enqueue(command, limits: limits)
        guard id == oracleId else {
          result.fail("enqueue-id-mismatch")
          return result
        }
      case 6...8:
        let lane = UInt32(a) % (queueCount + 1)
        let expected = oracle.next(lane)
        let issued = queue.dispatch(lane)
        result.edge("script:dispatch:\(issued != 0)")
        guard issued == expected else {
          result.fail("dispatch-mismatch")
          return result
        }
        if issued != 0 { oracle.markIssued(issued) }
      case 9...11:
        let lane = UInt32(a) % (queueCount + 1)
        let issuedEntries = oracle.entries.filter(\.issued)
        let id: UInt64
        if !issuedEntries.isEmpty && b & 3 != 0 {
          id = issuedEntries[Int(z) % issuedEntries.count].id
        } else {
          id = shaped(x, c, capacity: Swift.max(16, oracle.nextId &+ 8))
        }
        let epoch: UInt64
        switch c & 7 {
        case 0...3: epoch = oracle.epoch
        case 4: epoch = oracle.epoch == 1 ? 1 : oracle.epoch - 1
        case 5: epoch = oracle.epoch &+ 1
        default: epoch = UInt64(x)
        }
        let predicted = oracle.canComplete(lane, epoch: epoch, id: id)
        let completed = queue.complete(lane, epoch, id)
        result.edge("script:complete:\(completed)")
        guard completed == predicted else {
          result.fail("completion-mismatch")
          return result
        }
        if completed { oracle.complete(lane, epoch: epoch, id: id) }
      case 12:
        let predicted = !oracle.offline && oracle.epoch != UInt64.max
        let restarted = queue.restart()
        result.edge("script:restart:\(restarted)")
        guard restarted == predicted else {
          result.fail("restart-mismatch")
          return result
        }
        if restarted { _ = oracle.restart() }
      case 13:
        var removed: [UInt64] = []
        queue.removeDevice { removed.append($0) }
        let expected = oracle.removeAll()
        result.edge("script:remove:\(expected.count)")
        guard removed == expected else {
          result.fail("removal-order-mismatch")
          return result
        }
      default:
        result.edge("script:inspect")
      }
      checkState(queue, oracle, result: &result)
      if !result.failures.isEmpty { return result }
    }

    // Drain whatever remains. No new work arrives, so correct dependency,
    // throttle and floor rules must eventually empty the device.
    var drainSteps = 0
    while !oracle.entries.isEmpty && drainSteps < 512 {
      drainSteps += 1
      var moved = false
      // A script may end with operations already in flight. Finish those
      // first; dispatch only publishes pending work and can never complete
      // them, so treating that state as no progress would manufacture a
      // deadlock that the scheduler does not have.
      let inFlight = oracle.entries.filter(\.issued).map { ($0.id, $0.command.queue) }
      for (id, lane) in inFlight {
        guard queue.complete(lane, oracle.epoch, id), oracle.complete(lane, epoch: oracle.epoch, id: id)
        else {
          result.fail("drain-completion-refused")
          return result
        }
        moved = true
        checkState(queue, oracle, result: &result)
        if !result.failures.isEmpty { return result }
      }
      for lane in 0..<queueCount {
        let expected = oracle.next(lane)
        let issued = queue.dispatch(lane)
        guard issued == expected else {
          result.fail("drain-mismatch")
          return result
        }
        if issued != 0 {
          oracle.markIssued(issued)
          guard queue.complete(lane, oracle.epoch, issued), oracle.complete(lane, epoch: oracle.epoch, id: issued)
          else {
            result.fail("drain-completion-refused")
            return result
          }
          moved = true
          checkState(queue, oracle, result: &result)
          if !result.failures.isEmpty { return result }
        }
      }
      if !moved {
        result.fail("drain-stuck")
        return result
      }
    }
    if !oracle.entries.isEmpty { result.fail("drain-stuck") }
    result.edge("script:operations:\(steps)")
    return result
  }
}
