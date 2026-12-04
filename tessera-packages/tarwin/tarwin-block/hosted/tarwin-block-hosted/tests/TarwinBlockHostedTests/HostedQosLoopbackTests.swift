import TarwinBlock
import TarwinBlockQos
import TarwinBlockWire
import TarwinIPC
import TarwinIoCompletion
import XCTest

@testable import TarwinBlockHosted

private final class LoopbackPortSlab {
  let slots: UnsafeMutableBufferPointer<PortSlot>

  init(count: Int) {
    slots = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: count)
    slots.initialize(repeating: PortSlot())
  }

  deinit {
    slots.deinitialize()
    slots.deallocate()
  }
}

private struct LoopbackPorts: IoPorts, ~Copyable {
  var port: CompletionPort
  var retained = 0

  mutating func retainPort(_ number: UInt64) -> Bool {
    guard number == 7 else { return false }
    retained += 1
    return true
  }

  mutating func withLockedPort(_ number: UInt64, _ visit: (inout CompletionPort) -> Void) {
    precondition(number == 7)
    visit(&port)
  }

  mutating func releasePort(_ number: UInt64) {
    precondition(number == 7)
    retained -= 1
  }

  mutating func wakePort(_ number: UInt64, count: Int) {
    precondition(number == 7)
  }
}

private struct LoopbackExecutionContext: BlockQosExecutionContext {
  var report: BlockQosExecutionReport?

  mutating func executionReport() -> BlockQosExecutionReport? { report }
}

private final class LoopbackCeilingStorage {
  let slots: UnsafeMutableBufferPointer<BlockQosCeilingSlot>
  let buckets: UnsafeMutableBufferPointer<Int32>

  init(count: Int) {
    slots = UnsafeMutableBufferPointer<BlockQosCeilingSlot>.allocate(capacity: count)
    for index in slots.indices {
      slots.baseAddress!.advanced(by: index).initialize(to: BlockQosCeilingSlot())
    }
    buckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: count)
    buckets.initialize(repeating: -1)
  }

  deinit {
    slots.deinitialize()
    slots.deallocate()
    buckets.deinitialize()
    buckets.deallocate()
  }
}

private struct LoopbackGrant {
  let list: UInt64
  let vectors: UInt32
  let buffer: UnsafeMutableRawBufferPointer
}

private final class LoopbackPublicationLog {
  var order: [UInt64] = []
}

/// The hosted loopback with the production client boundary in place: process
/// ceilings and the execution snapshot choose the class, exactly that stamped
/// command receives the port reservation, and the hosted service serves the
/// wire record against a real sparse image. This is the composition-shaped
/// proof that enforcement is not a parallel scheduler that can disagree with
/// the bytes a driver sees.
final class HostedQosLoopbackTests: XCTestCase {
  var dir = ""

  override func setUp() {
    var t = Array("/tmp/h4qosloop.XXXXXX".utf8CString)
    dir = String(cString: mkdtemp(&t))
  }

  override func tearDown() { removeTree(dir) }

  private func writeGrant(memory: LoopbackMemory, seed: UInt8) -> LoopbackGrant {
    let buffer = memory.allocate(bytes: HostedBlockDevice.blockBytes)
    for index in buffer.indices {
      buffer[index] = UInt8(truncatingIfNeeded: Int(seed) + index / 128)
    }
    let address = UInt64(UInt(bitPattern: buffer.baseAddress!))
    return LoopbackGrant(
      list: memory.vectorList([(address: address, bytes: UInt32(HostedBlockDevice.blockBytes))]),
      vectors: 1, buffer: buffer)
  }

  private func publishOne(
    _ queue: inout PortBlockQueue, rings: inout LoopbackRings,
    grants: [UInt64: LoopbackGrant], log: LoopbackPublicationLog
  ) -> BlockPublish {
    queue.publish(
      queue: 0,
      payload: { id, _ in
        guard let grant = grants[id] else { return nil }
        log.order.append(id)
        return BlockPayload(list: grant.list, vectors: grant.vectors)
      },
      ring: &rings.requestWriter)
  }

  /// Observe every request currently waiting for the service, then put the
  /// exact records back in order. The service remains a real consumer of the
  /// same ring; this is only the composition's wire evidence.
  private func observeRequests(
    _ rings: inout LoopbackRings, epoch: UInt64, count: Int
  ) -> [(id: UInt64, qos: IoQos, op: BlockOp, lba: UInt64, blocks: UInt64)]? {
    var observed: [(id: UInt64, qos: IoQos, op: BlockOp, lba: UInt64, blocks: UInt64)] = []
    var records: [RingRecord] = []
    for _ in 0..<count {
      var record = RingRecord()
      guard case .transferred = rings.requestReader.pop(into: &record),
        let request = BlockRequest(record: record, epoch: epoch, queue: 0)
      else { return nil }
      observed.append(
        (id: request.id, qos: request.qos, op: request.op, lba: request.lba,
         blocks: request.blocks))
      records.append(record)
    }
    for record in records {
      guard case .transferred = rings.requestWriter.push(record) else { return nil }
    }
    return observed
  }

  private func serveOne(
    _ queue: inout PortBlockQueue, service: HostedBlockService, rings: inout LoopbackRings,
    memory: LoopbackMemory
  ) -> (id: UInt64, status: BlockStatus)? {
    for _ in 0..<64 {
      _ = service.pump(
        epoch: queue.epoch, queue: 0, requests: &rings.requestReader,
        replies: &rings.replyWriter, map: memory.map)
      var record = RingRecord()
      guard case .transferred = rings.replyReader.pop(into: &record) else { continue }
      guard let completion = BlockCompletion(record: record),
        let accepted = queue.receive(queue: 0, record: record)
      else { return (0, .media) }
      return (accepted, completion.status)
    }
    return nil
  }

  func testProcessCeilingEnforcementReachesHostedWireAndPortCompletion() throws {
    let ringMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    defer { ringMemory.deallocate() }
    guard var rings = LoopbackRings(memory: ringMemory) else {
      return XCTFail("ring mapping rejected")
    }
    let memory = LoopbackMemory()
    let device = try HostedBlockDevice.create(path: dir + "/qos-loop.img", blocks: 24)
    let driver = HostedBlockDriver(device: device)
    let service = HostedBlockService(driver: driver)
    let queueSlots = makeSlots(8)
    defer {
      queueSlots.deinitialize()
      queueSlots.deallocate()
    }
    var queue = makeRegisteredPortQueue(
      driver: driver, queueCount: 1, depth: 4, slots: queueSlots)!
    let portSlab = LoopbackPortSlab(count: 8)
    var ports = LoopbackPorts(port: CompletionPort(storage: portSlab.slots)!)
    let ceilingStorage = LoopbackCeilingStorage(count: 4)
    guard let ceilings = BlockQosProcessCeilings(
      slots: ceilingStorage.slots, buckets: ceilingStorage.buckets)
    else { return XCTFail("ceiling storage rejected") }
    var threading = BlockQosProcessThreading(
      context: LoopbackExecutionContext(
        report: BlockQosExecutionReport(
          effectiveClass: BlockThreadClass.interactive, process: 42)),
      ceilings: ceilings)
    XCTAssertTrue(threading.apply(ioCeiling: BlockThreadClass.utility, process: 42))

    func write(_ lba: UInt64, _ qos: IoQos) -> BlockCommand {
      BlockCommand(op: .write, lba: lba, blocks: 1, qos: qos, queue: 0)
    }
    var grants: [UInt64: LoopbackGrant] = [:]
    let log = LoopbackPublicationLog()

    // A tenant write explicitly lowered to Background occupies the one
    // low-class lane. It is accepted first and therefore reaches the wire first.
    let backgroundGrant = writeGrant(memory: memory, seed: 31)
    guard let background = BlockQosSubmission.stamped(
      &queue, write(0, .background), object: 101, key: 1, port: 7,
      ports: &ports, threading: &threading), background != 0
    else { return XCTFail("background submission refused") }
    grants[background] = backgroundGrant
    XCTAssertEqual(
      publishOne(&queue, rings: &rings, grants: grants, log: log),
      .ring(.transferred(notifyPeer: false)))

    // The same thread asks for interactive work while its process ceiling is
    // utility. The request is authenticated, but its stamped class is low, so
    // it cannot become a second low-class operation in flight.
    let cappedGrant = writeGrant(memory: memory, seed: 67)
    guard let capped = BlockQosSubmission.stamped(
      &queue, write(8, .interactive), object: 102, key: 2, port: 7,
      ports: &ports, threading: &threading), capped != 0
    else { return XCTFail("ceiling-capped submission refused") }
    grants[capped] = cappedGrant
    XCTAssertEqual(publishOne(&queue, rings: &rings, grants: grants, log: log), .idle)
    XCTAssertEqual(log.order, [background])

    // Lifecycle narrows or loosens policy in place. After the projection is
    // raised, a new interactive request is foreground on the wire and passes
    // the still-queued capped operation without changing either command's
    // media shape.
    XCTAssertTrue(threading.apply(ioCeiling: BlockThreadClass.deadline, process: 42))
    let urgentGrant = writeGrant(memory: memory, seed: 103)
    guard let urgent = BlockQosSubmission.stamped(
      &queue, write(4, .interactive), object: 103, key: 3, port: 7,
      ports: &ports, threading: &threading), urgent != 0
    else { return XCTFail("foreground submission refused") }
    grants[urgent] = urgentGrant
    XCTAssertEqual(
      publishOne(&queue, rings: &rings, grants: grants, log: log),
      .ring(.transferred(notifyPeer: false)))
    XCTAssertEqual(log.order, [background, urgent])

    guard let firstWire = observeRequests(&rings, epoch: queue.epoch, count: 2) else {
      return XCTFail("the first wire records did not decode")
    }
    XCTAssertEqual(firstWire.map { $0.id }, [background, urgent])
    XCTAssertEqual(firstWire.map { $0.qos }, [.background, .interactive])

    // Finish the background write through the real image and completion ring.
    // Only then does the low-class admission lane open for the capped write.
    guard let backgroundResult = serveOne(
      &queue, service: service, rings: &rings, memory: memory)
    else { return XCTFail("background completion never returned") }
    XCTAssertEqual(backgroundResult.id, background)
    XCTAssertEqual(backgroundResult.status, .ok)
    XCTAssertTrue(queue.release(
      id: background, at: 10, ports: &ports, retireBuffers: { _ in true }))
    let backgroundPacket = ports.port.take()
    XCTAssertEqual(backgroundPacket?.key, 1)
    XCTAssertEqual(backgroundPacket?.result0, UInt64(HostedBlockDevice.blockBytes))

    XCTAssertEqual(
      publishOne(&queue, rings: &rings, grants: grants, log: log),
      .ring(.transferred(notifyPeer: false)))
    XCTAssertEqual(log.order, [background, urgent, capped])
    guard let remainingWire = observeRequests(&rings, epoch: queue.epoch, count: 2) else {
      return XCTFail("the remaining wire records did not decode")
    }
    XCTAssertEqual(remainingWire.map { $0.id }, [urgent, capped])
    XCTAssertEqual(remainingWire.map { $0.qos }, [.interactive, .utility])

    guard let urgentResult = serveOne(
      &queue, service: service, rings: &rings, memory: memory)
    else { return XCTFail("foreground completion never returned") }
    XCTAssertEqual(urgentResult.id, urgent)
    XCTAssertEqual(urgentResult.status, .ok)
    XCTAssertTrue(queue.release(
      id: urgent, at: 11, ports: &ports, retireBuffers: { _ in true }))
    let urgentPacket = ports.port.take()
    XCTAssertEqual(urgentPacket?.key, 3)
    XCTAssertEqual(urgentPacket?.result0, UInt64(HostedBlockDevice.blockBytes))

    guard let cappedResult = serveOne(
      &queue, service: service, rings: &rings, memory: memory)
    else { return XCTFail("capped completion never returned") }
    XCTAssertEqual(cappedResult.id, capped)
    XCTAssertEqual(cappedResult.status, .ok)
    XCTAssertTrue(queue.release(
      id: capped, at: 12, ports: &ports, retireBuffers: { _ in true }))
    let cappedPacket = ports.port.take()
    XCTAssertEqual(cappedPacket?.key, 2)
    XCTAssertEqual(cappedPacket?.result0, UInt64(HostedBlockDevice.blockBytes))
    XCTAssertEqual(ports.retained, 0)

    // The hosted image, not merely the scheduler or port, carries the bytes
    // of all three differently-classed writes.
    let check = UnsafeMutableRawBufferPointer.allocate(
      byteCount: HostedBlockDevice.blockBytes, alignment: 4096)
    defer { check.deallocate() }
    for (lba, grant) in [
      (UInt64(0), backgroundGrant), (UInt64(4), urgentGrant), (UInt64(8), cappedGrant),
    ] {
      XCTAssertTrue(device.read(lba, into: check))
      XCTAssertEqual(Array(check), Array(grant.buffer))
    }

    // Removing the process projection removes authentication itself. A later
    // wire-shaped interactive request reserves no port credit and never joins
    // the scheduler, rather than inheriting the last ceiling this process had.
    XCTAssertTrue(threading.remove(process: 42))
    let stale = BlockQosSubmission.stamped(
      &queue, write(12, .interactive), object: 104, key: 4, port: 7,
      ports: &ports, threading: &threading)
    XCTAssertNil(stale)
    XCTAssertEqual(ports.retained, 0)
    XCTAssertEqual(publishOne(&queue, rings: &rings, grants: grants, log: log), .idle)
    XCTAssertEqual(log.order, [background, urgent, capped])
  }

  /// A driver restart replays exactly the command enforcement stamped at
  /// submission. Re-authenticating on replay would be wrong twice over: the
  /// ceiling or even the whole process projection can change or vanish while
  /// the operation is outstanding, and the class a command already carries is
  /// the truth the scheduler ordered other work around. This loopback stops
  /// the queue with a stamped write in flight and one still pending, removes
  /// the process projection entirely and then recovers: the replayed wire
  /// records carry the original stamped classes and byte-exact media shape
  /// under the new epoch, the payload grant is resolved again, and the old
  /// driver's late epoch-1 completion is refused.
  func testStampedReplayKeepsTheAuthenticatedClassAcrossRestart() throws {
    let ringMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    defer { ringMemory.deallocate() }
    guard var rings = LoopbackRings(memory: ringMemory) else {
      return XCTFail("ring mapping rejected")
    }
    let memory = LoopbackMemory()
    let device = try HostedBlockDevice.create(path: dir + "/qos-replay.img", blocks: 24)
    let driver = HostedBlockDriver(device: device)
    let service = HostedBlockService(driver: driver)
    let queueSlots = makeSlots(8)
    defer {
      queueSlots.deinitialize()
      queueSlots.deallocate()
    }
    var queue = makeRegisteredPortQueue(
      driver: driver, queueCount: 1, depth: 4, slots: queueSlots)!
    let portSlab = LoopbackPortSlab(count: 8)
    var ports = LoopbackPorts(port: CompletionPort(storage: portSlab.slots)!)
    let ceilingStorage = LoopbackCeilingStorage(count: 4)
    guard let ceilings = BlockQosProcessCeilings(
      slots: ceilingStorage.slots, buckets: ceilingStorage.buckets)
    else { return XCTFail("ceiling storage rejected") }
    var threading = BlockQosProcessThreading(
      context: LoopbackExecutionContext(
        report: BlockQosExecutionReport(
          effectiveClass: BlockThreadClass.interactive, process: 42)),
      ceilings: ceilings)
    XCTAssertTrue(threading.apply(ioCeiling: BlockThreadClass.utility, process: 42))

    func write(_ lba: UInt64, _ qos: IoQos) -> BlockCommand {
      BlockCommand(op: .write, lba: lba, blocks: 1, qos: qos, queue: 0)
    }
    var grants: [UInt64: LoopbackGrant] = [:]
    let log = LoopbackPublicationLog()

    let backgroundGrant = writeGrant(memory: memory, seed: 41)
    guard let background = BlockQosSubmission.stamped(
      &queue, write(0, .background), object: 101, key: 1, port: 7,
      ports: &ports, threading: &threading), background != 0
    else { return XCTFail("background submission refused") }
    grants[background] = backgroundGrant

    // The background write reaches the wire first and occupies the one
    // low-class lane, so the capped write submitted after it stays pending.
    XCTAssertEqual(
      publishOne(&queue, rings: &rings, grants: grants, log: log),
      .ring(.transferred(notifyPeer: false)))
    XCTAssertEqual(log.order, [background])

    let cappedGrant = writeGrant(memory: memory, seed: 83)
    guard let capped = BlockQosSubmission.stamped(
      &queue, write(8, .interactive), object: 102, key: 2, port: 7,
      ports: &ports, threading: &threading), capped != 0
    else { return XCTFail("ceiling-capped submission refused") }
    grants[capped] = cappedGrant
    XCTAssertEqual(publishOne(&queue, rings: &rings, grants: grants, log: log), .idle)
    XCTAssertEqual(log.order, [background])

    // The restart happens with the background write in flight. Draining the
    // old backend consumes its unconsumed request and produces the late
    // epoch-1 completion a dying driver could still publish.
    queue.stop()
    XCTAssertTrue(threading.remove(process: 42))
    var drained = false
    XCTAssertTrue(queue.recover(removed: false) {
      var record = RingRecord()
      guard case .transferred = rings.requestReader.pop(into: &record),
        let dying = BlockRequest(record: record, epoch: 1, queue: 0)
      else { return false }
      guard case .transferred = rings.replyWriter.push(
        BlockCompletion(id: dying.id, epoch: 1, queue: 0, status: .ok).record())
      else { return false }
      drained = true
      return true
    })
    XCTAssertTrue(drained)
    XCTAssertEqual(queue.epoch, 2)

    // The late completion names the old epoch: it completes nothing, and the
    // operation it tries to steal is still live for replay.
    var staleRecord = RingRecord()
    guard case .transferred = rings.replyReader.pop(into: &staleRecord) else {
      return XCTFail("the drained backend produced no stale completion")
    }
    XCTAssertNil(queue.receive(queue: 0, record: staleRecord))

    // Replay publishes both operations in acceptance order under epoch 2 —
    // in-flight and merely pending alike — and resolves each payload grant
    // again, because a restarted driver never inherits old IOVAs.
    XCTAssertEqual(
      publishOne(&queue, rings: &rings, grants: grants, log: log),
      .ring(.transferred(notifyPeer: false)))
    XCTAssertEqual(
      publishOne(&queue, rings: &rings, grants: grants, log: log),
      .ring(.transferred(notifyPeer: false)))
    XCTAssertEqual(log.order, [background, background, capped])

    guard let replayedWire = observeRequests(&rings, epoch: queue.epoch, count: 2) else {
      return XCTFail("the replayed wire records did not decode")
    }
    XCTAssertEqual(replayedWire.map { $0.id }, [background, capped])
    // The classes are the ones stamped at submission: background by the
    // tenant's own lowering, utility by the ceiling of a projection that no
    // longer exists. Nothing re-authenticated them, and the media shape is
    // byte-exact.
    XCTAssertEqual(replayedWire.map { $0.qos }, [.background, .utility])
    XCTAssertEqual(replayedWire.map { $0.op }, [.write, .write])
    XCTAssertEqual(replayedWire.map { $0.lba }, [0, 8])
    XCTAssertEqual(replayedWire.map { $0.blocks }, [1, 1])

    // Both operations complete against the real image through the new epoch
    // and retire through the completion port in order.
    for (expected, key) in [(background, UInt64(1)), (capped, UInt64(2))] {
      guard let result = serveOne(&queue, service: service, rings: &rings, memory: memory)
      else { return XCTFail("replayed completion never returned") }
      XCTAssertEqual(result.id, expected)
      XCTAssertEqual(result.status, .ok)
      XCTAssertTrue(queue.release(
        id: expected, at: 20, ports: &ports, retireBuffers: { _ in true }))
      let packet = ports.port.take()
      XCTAssertEqual(packet?.key, key)
      XCTAssertEqual(packet?.result0, UInt64(HostedBlockDevice.blockBytes))
    }
    XCTAssertEqual(ports.retained, 0)

    let check = UnsafeMutableRawBufferPointer.allocate(
      byteCount: HostedBlockDevice.blockBytes, alignment: 4096)
    defer { check.deallocate() }
    for (lba, grant) in [(UInt64(0), backgroundGrant), (UInt64(8), cappedGrant)] {
      XCTAssertTrue(device.read(lba, into: check))
      XCTAssertEqual(Array(check), Array(grant.buffer))
    }
  }
}
