import TarwinBlock
import TarwinBlockWire
import TarwinDevice
import TarwinIPC

/// Single-client, depth-one hosted A.4 queue shared by disk model checks.
final class BlockChannel {
  private let memory = UnsafeMutableRawBufferPointer.allocate(
    byteCount: 4096 + 8192, alignment: 4096)
  private let credits = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 1)
  private let bindings = UnsafeMutableBufferPointer<BlockPortSlot>.allocate(capacity: 1)
  private var scheduler: PortBlockQueue, user: TestClient
  var epoch: UInt64 { scheduler.epoch }
  var notifications: Int { user.notifications }
  private var requests: RingEndpoint, service: RingEndpoint, replies: RingEndpoint,
    client: RingEndpoint
  init(limits: BlockLimits) {
    let m = IoRingMapping(initializing: memory, count: 64, stride: 64)!
    requests = m.endpoint(completion: false, producer: true)!
    service = m.endpoint(completion: false, producer: false)!
    replies = m.endpoint(completion: true, producer: true)!
    client = m.endpoint(completion: true, producer: false)!
    credits.initialize(repeating: PortSlot())
    bindings.baseAddress!.initialize(to: BlockPortSlot())
    user = TestClient(port: CompletionPort(storage: credits)!)
    scheduler = PortBlockQueue(limits: limits, queueCount: 1, depth: 1, slots: bindings)!
  }
  func request(
    _ command: BlockCommand, key: UInt64, payload: BlockPayload, record: inout RingRecord
  ) throws -> UInt64 {
    let id = scheduler.submit(command, object: 2, key: key, port: 1, ports: &user)
    guard id != 0,
      case .ring(.transferred) = scheduler.publish(
        queue: 0, payload: { _, _ in payload }, ring: &requests),
      case .transferred = service.pop(into: &record)
    else { throw Failure("Block request did not reach driver ring") }
    return id
  }
  func finish(
    _ done: BlockCompletion, id: UInt64, key: UInt64, bytes: UInt64, retire: (UInt64) -> Bool
  ) throws {
    var record = RingRecord()
    guard case .transferred = replies.push(done.record()),
      case .transferred = client.pop(into: &record),
      scheduler.receive(queue: 0, record: record) == id,
      scheduler.release(id: id, at: 77, ports: &user, retireBuffers: retire),
      let packet = user.port.take(), packet.kind == 3, packet.key == key, packet.error == 0,
      packet.result0 == bytes,
      user.references == 0
    else { throw Failure("Block completion did not reach client port") }
  }
  deinit {
    bindings.deinitialize()
    bindings.deallocate()
    credits.deinitialize()
    credits.deallocate()
    memory.deallocate()
  }
}

/// One hosted A.4 ring pair. Tarwin registers one of these per hardware
/// queue; the class box keeps the move-only endpoints individually owned
/// while allowing the multi-queue fixture to index its lanes.
private final class BlockRingLane {
  private let memory = UnsafeMutableRawBufferPointer.allocate(
    byteCount: 4096 + 8192, alignment: 4096)
  var requests: RingEndpoint, service: RingEndpoint, replies: RingEndpoint,
    client: RingEndpoint

  init() {
    let m = IoRingMapping(initializing: memory, count: 64, stride: 64)!
    requests = m.endpoint(completion: false, producer: true)!
    service = m.endpoint(completion: false, producer: false)!
    replies = m.endpoint(completion: true, producer: true)!
    client = m.endpoint(completion: true, producer: false)!
  }

  deinit { memory.deallocate() }
}

/// Hosted scheduler evidence for independent per-hardware-queue A.4 ring
/// pairs. The scheduler is one serialized device object, but publication and
/// completion travel only on the ring pair of the hardware queue named by
/// the command. Payload resolution is by exact operation ID, never position.
final class BlockMultiChannel {
  private let lanes: [BlockRingLane]
  private let credits: UnsafeMutableBufferPointer<PortSlot>
  private let bindings: UnsafeMutableBufferPointer<BlockPortSlot>
  private var scheduler: PortBlockQueue, user: TestClient
  private var payloads: [UInt64: BlockPayload] = [:]
  private var outstanding = 0
  var epoch: UInt64 { scheduler.epoch }
  var notifications: Int { user.notifications }

  init(limits: BlockLimits, queueCount: UInt32, depth: UInt32 = 1) {
    let count = Int(queueCount)
    lanes = (0..<count).map { _ in BlockRingLane() }
    credits = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: count)
    bindings = UnsafeMutableBufferPointer<BlockPortSlot>.allocate(capacity: count)
    credits.initialize(repeating: PortSlot())
    for index in bindings.indices {
      bindings.baseAddress!.advanced(by: index).initialize(to: BlockPortSlot())
    }
    user = TestClient(port: CompletionPort(storage: credits)!)
    scheduler = PortBlockQueue(
      limits: limits, queueCount: queueCount, depth: depth, slots: bindings)!
  }

  /// Reserve and bind one client operation. Publication is a separate step
  /// so the fixture can have independent work live on several hardware lanes.
  func submit(_ command: BlockCommand, key: UInt64, payload: BlockPayload) throws -> UInt64 {
    let id = scheduler.submit(command, object: 2, key: key, port: 1, ports: &user)
    guard id != 0 else { throw Failure("Multi-queue block request was not accepted") }
    payloads[id] = payload
    outstanding += 1
    return id
  }

  /// Publish the scheduler's next operation for exactly `queue` through that
  /// queue's own request ring, then consume the driver-side copy. The wire
  /// validator proves the record's queue field before the caller sees it.
  func publish(queue: UInt32, record: inout RingRecord) throws -> UInt64 {
    guard queue < UInt32(lanes.count) else { throw Failure("Missing block ring lane") }
    let lane = lanes[Int(queue)]
    let currentEpoch = epoch
    guard
      case .ring(.transferred) = scheduler.publish(
        queue: queue, payload: { id, _ in payloads[id] }, ring: &lane.requests),
      case .transferred = lane.service.pop(into: &record),
      let request = BlockRequest(record: record, epoch: currentEpoch, queue: queue)
    else { throw Failure("Block request did not reach its hardware queue ring") }
    return request.id
  }

  func finish(
    _ done: BlockCompletion, id: UInt64, key: UInt64, bytes: UInt64, retire: (UInt64) -> Bool
  ) throws {
    guard done.queue < UInt32(lanes.count) else { throw Failure("Completion names no ring lane") }
    let lane = lanes[Int(done.queue)]
    var record = RingRecord()
    guard case .transferred = lane.replies.push(done.record()) else {
      throw Failure("Completion ring refused queue \(done.queue) operation \(id)")
    }
    guard case .transferred = lane.client.pop(into: &record) else {
      throw Failure("Completion ring consumer missed queue \(done.queue) operation \(id)")
    }
    guard scheduler.receive(queue: done.queue, record: record) == id else {
      throw Failure(
        "Scheduler rejected queue \(done.queue) completion \(id) status \(done.status)")
    }
    guard scheduler.release(id: id, at: 77, ports: &user, retireBuffers: retire) else {
      throw Failure("Scheduler did not release queue \(done.queue) operation \(id)")
    }
    outstanding -= 1
    guard let packet = user.port.take() else {
      throw Failure("Completion port has no packet for queue \(done.queue) operation \(id)")
    }
    guard packet.kind == 3, packet.key == key, packet.error == 0, packet.result0 == bytes else {
      throw Failure(
        "Completion packet mismatch for \(id): kind \(packet.kind) key \(packet.key) error \(packet.error) bytes \(packet.result0)")
    }
    guard user.references == outstanding else {
      throw Failure(
        "Completion port references for operation \(id): \(user.references), expected \(outstanding)")
    }
    payloads.removeValue(forKey: id)
  }

  deinit {
    bindings.deinitialize()
    bindings.deallocate()
    credits.deinitialize()
    credits.deallocate()
  }
}
