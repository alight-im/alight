import FuzzCore
import Synchronization
import TvGpuGuest

/// Malformed-input harness for the paravirtual GPU user-mode queue transport
/// (Tarwin.md sections 22.5 and 22.8 and the GPU row of 34.1). Ring bytes are
/// hostile shared memory: the oracle tracks positions and payload bytes
/// independently, while each endpoint must retain exact ownership and
/// high-water evidence. Corruption is a terminal transport violation, never a
/// queue position to retry.
public enum GpuQueueFuzz: FuzzTarget {
  public static let name = "gpu-queues"
  public static let surface = "gpu-user-queue-transport"
  public static let maximumInputBytes = 1 + 80 * 8
  public static let failureVocabulary = [
    "write-outcome-differs", "read-outcome-differs", "read-payload-differs",
    "endpoint-construction-failed", "full-write-accepted", "corruption-not-latched",
  ]

  private struct EndpointModel {
    let producer: Bool
    var local: UInt64 = 0
    var peer: UInt64 = 0
    var violated = false
  }

  private struct Model {
    let capacity: UInt64
    var produced: UInt64 = 0
    var consumed: UInt64 = 0
    var slots: [UInt8]
    var producer = EndpointModel(producer: true)
    var consumer = EndpointModel(producer: false)

    init(capacity: Int, slotBytes: Int) {
      self.capacity = UInt64(capacity)
      slots = [UInt8](repeating: 0, count: capacity * slotBytes)
    }

    private static func validate(
      produced: UInt64, consumed: UInt64, capacity: UInt64, end: inout EndpointModel
    ) -> Bool {
      guard !end.violated, produced >= consumed, produced - consumed <= capacity else {
        end.violated = true
        return false
      }
      let local = end.producer ? produced : consumed
      let peer = end.producer ? consumed : produced
      guard local == end.local, peer >= end.peer else {
        end.violated = true
        return false
      }
      end.peer = peer
      return true
    }

    mutating func write(_ bytes: [UInt8], slotBytes: Int) -> TvGpuRingWrite {
      guard Self.validate(produced: produced, consumed: consumed, capacity: capacity, end: &producer) else { return .violation }
      guard produced != .max else { producer.violated = true; return .violation }
      guard produced - consumed < capacity else { return .full }
      let at = Int(produced & (capacity - 1)) * slotBytes
      slots.replaceSubrange(at..<at + slotBytes, with: bytes)
      produced += 1
      producer.local = produced
      return .written
    }

    mutating func read(slotBytes: Int) -> (TvGpuRingRead, [UInt8]) {
      guard Self.validate(produced: produced, consumed: consumed, capacity: capacity, end: &consumer) else { return (.violation, []) }
      guard produced != consumed else { return (.empty, []) }
      let at = Int(consumed & (capacity - 1)) * slotBytes
      let out = Array(slots[at..<at + slotBytes])
      consumed += 1
      consumer.local = consumed
      return (.copied, out)
    }
  }

  private static func seed(_ ops: [UInt8]) -> [UInt8] { [0] + ops }

  public static func seeds() -> [[UInt8]] {
    // op,a,b,c,d,e,f,g: 0 write, 1 read, 2 corrupt positions, 3 corrupt slot,
    // 4 malformed write, 5 malformed read. Zero operands keep valid cases valid.
    var fill: [UInt8] = [0]
    for _ in 0..<65 { fill += [0,0,0,0,0,0,0,0] }
    fill += [1,0,0,0,0,0,0,0]
    return [
      seed([0,0,0,0,0,0,0,0, 1,0,0,0,0,0,0,0]),
      fill,
      seed([0,0,0,0,0,0,0,0, 2,6,0,0,0,0,0,0, 1,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0]),
      seed([4,0,0,0,0,0,0,0, 5,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 1,0,0,0,0,0,0,0]),
      seed([0,0,0,0,0,0,0,0, 3,0,255,0,0,0,0,0, 1,0,0,0,0,0,0,0]),
    ]
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    let shape = bytes.u8()
    var result = FuzzEvaluation(outcome: "ran")
    let capacity = [64, 128, 256, 64][Int(shape & 3)]
    let slotBytes = shape & 4 == 0 ? 64 : 128
    guard let byteCount = TvGpuSpscRing.byteCount(capacity: capacity, slotBytes: slotBytes) else {
      result.fail("endpoint-construction-failed")
      return result
    }
    let memory = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 64)
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
    defer { memory.deallocate() }
    let buffer = UnsafeMutableRawBufferPointer(start: memory, count: byteCount)
    guard var producer = TvGpuSpscRing.initialize(
      memory: buffer, capacity: capacity, slotBytes: slotBytes, role: .producer),
      var consumer = TvGpuSpscRing(opening: buffer, capacity: capacity, slotBytes: slotBytes, role: .consumer)
    else {
      result.fail("endpoint-construction-failed")
      return result
    }
    var model = Model(capacity: capacity, slotBytes: slotBytes)
    var payload = [UInt8](repeating: 0, count: slotBytes)
    var readBack = [UInt8](repeating: 0, count: slotBytes)
    var operations = 0

    while bytes.remaining >= 8, operations < 80 {
      operations += 1
      let op = bytes.u8(); let a = bytes.u8(); let b = bytes.u8(); let c = bytes.u8()
      let d = bytes.u8(); let e = bytes.u8(); let f = bytes.u8(); let g = bytes.u8()
      switch op % 6 {
      case 0:
        for i in payload.indices {
          payload[i] = UInt8(truncatingIfNeeded: Int(a) &+ Int(b) &* i &+ Int(c) &+ i / 7)
        }
        let expected = model.write(payload, slotBytes: slotBytes)
        let actual = payload.withUnsafeBytes { producer.write($0) }
        result.require(actual == expected, "write-outcome-differs")
        if expected == .full { result.edge("write:full") }
        if expected == .written { result.edge("write:written") }
        if expected == .violation { result.edge("write:violation") }
      case 1:
        let (expected, expectedBytes) = model.read(slotBytes: slotBytes)
        let actual = readBack.withUnsafeMutableBytes { consumer.read(into: $0) }
        result.require(actual == expected, "read-outcome-differs")
        if actual == .copied {
          result.require(readBack == expectedBytes, "read-payload-differs")
          result.edge("read:copied")
        } else if actual == .empty { result.edge("read:empty") } else { result.edge("read:violation") }
      case 2:
        var produced = model.produced
        var consumed = model.consumed
        switch a % 8 {
        case 1: produced = consumed
        case 2: produced = consumed &- 1
        case 3: produced = consumed &+ UInt64(capacity) &+ 1
        case 4: consumed = produced &+ 1
        case 5: produced &+= 1
        case 6: consumed &-= 1
        case 7:
          produced = UInt64(b) | UInt64(c) << 8 | UInt64(d) << 16 | UInt64(e) << 24
          consumed = UInt64(f) | UInt64(g) << 8
        default: break
        }
        model.produced = produced; model.consumed = consumed
        let head = memory.assumingMemoryBound(to: Atomic<UInt64>.self)
        let tail = memory.advanced(by: 64).assumingMemoryBound(to: Atomic<UInt64>.self)
        head.pointee.store(produced, ordering: .releasing)
        tail.pointee.store(consumed, ordering: .releasing)
        result.edge("positions:corrupt-\(a % 8)")
      case 3:
        let slot = Int(b) % capacity
        let at = 128 + slot * slotBytes + Int(c) % slotBytes
        memory.storeBytes(of: d, toByteOffset: at, as: UInt8.self)
        let modelAt = slot * slotBytes + Int(c) % slotBytes
        model.slots[modelAt] = d
        result.edge("slot:corrupted")
      case 4:
        let wrong = a & 1 == 0 ? slotBytes - 1 : slotBytes / 2
        let outcome: TvGpuRingWrite
        if a & 4 == 0 {
          outcome = payload[..<wrong].withUnsafeBytes { producer.write($0) }
        } else {
          outcome = producer.write(UnsafeRawBufferPointer(start: memory, count: slotBytes))
        }
        result.require(outcome == .malformed, "write-outcome-differs")
        result.edge("write:malformed")
      default:
        let wrong = a & 1 == 0 ? slotBytes - 1 : slotBytes / 2
        let outcome: TvGpuRingRead
        if a & 4 == 0 {
          outcome = readBack[..<wrong].withUnsafeMutableBytes { consumer.read(into: $0) }
        } else {
          outcome = consumer.read(into: UnsafeMutableRawBufferPointer(start: memory, count: slotBytes))
        }
        result.require(outcome == .malformed, "read-outcome-differs")
        result.edge("read:malformed")
      }
    }
    // Once either endpoint reports corruption, its next same-side operation
    // must still report corruption: shared memory cannot heal the lost order.
    let writeAgain = payload.withUnsafeBytes { producer.write($0) }
    if model.producer.violated {
      result.require(writeAgain == .violation, "corruption-not-latched")
      result.edge("producer:latched")
    }
    let readAgain = readBack.withUnsafeMutableBytes { consumer.read(into: $0) }
    if model.consumer.violated {
      result.require(readAgain == .violation, "corruption-not-latched")
      result.edge("consumer:latched")
    }
    return result
  }
}
