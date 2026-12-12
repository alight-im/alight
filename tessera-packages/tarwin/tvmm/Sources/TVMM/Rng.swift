// Virtio 1.3 §5.4 entropy device: one request queue whose descriptors are
// entirely device-writable. The host entropy service is grant-scoped to this
// VM; empty means not ready, never a reason to synthesize or reuse bytes.
public struct VirtioRNG {
  public let function: VirtioPCIFunction
  public let quota: UInt64
  private let backend: RngBackend

  public init?(queueSize: UInt16, vectors: UInt16, quota: UInt64, host: any EntropyHost) {
    guard quota > 0 else { return nil }
    let backend = RngBackend(host, quota: min(quota, DeviceIoLimit.bytes))
    guard
      let function = VirtioPCIFunction(
        device: 4, classCode: 0xff0000,
        features: (1 << 32) | VirtioPCITransportFeature.standardRingFeatures,
        queues: [queueSize],
        vectors: vectors, configLength: 0, backend: backend)
    else { return nil }
    self.quota = min(quota, DeviceIoLimit.bytes)
    self.backend = backend
    self.function = function
    backend.function = function
  }

  // Called on the serialized VM device loop after entropy becomes ready or a
  // continuation was scheduled. A second guest kick is never required.
  @discardableResult public func resume() -> Bool {
    guard function.common.transport.ready(), function.common.queues.indices.contains(0)
    else { return false }
    return backend.kick(queue: 0, layout: function.common.queues[0])
  }

  static func transfer(segments: [Segment], quota: UInt64, host: any EntropyHost) -> QueueTransfer {
    var size: UInt64 = 0
    for span in segments {
      guard span.writable, span.length <= DeviceIoLimit.bytes - size,
        span.length == 0 || span.length - 1 <= UInt64.max - span.address
      else { return .invalid }
      size += span.length
    }
    guard size != 0 else { return .complete(0) }
    return host.withPinnedPayload(segments) {
      let capacity = min(size, quota)
      let bytes = host.entropy(Int(capacity))
      guard !bytes.isEmpty else { return .waitForHost }
      guard UInt64(bytes.count) <= capacity else { return .invalid }
      guard scatterDeviceReply(segments, bytes, host.writeByte) else { return .invalid }
      return .complete(UInt64(bytes.count))
    }
  }
}

// One VM's pinned RAM and bounded secure-entropy service. reset drains I/O
// and drops ring pins and watchers. schedule enqueues (never reenters); when
// waiting, arm a level-triggered readiness event so existing entropy is not
// missed. entropy returns at most capacity bytes and is nonblocking.
public protocol EntropyHost: AnyObject, PinnedQueueMemory {
  var ram: GuestAperture { get }
  func pin(layout: SplitQueueLayout) -> Bool
  func reset() -> Bool
  func setBusMaster(_ enabled: Bool) -> Bool
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer
  func writeByte(_ address: UInt64, _ value: UInt8)
  func entropy(_ capacity: Int) -> [UInt8]
  func schedule(waitingForEntropy: Bool)
  func inject(message: UInt64, data: UInt32) -> Bool
  func setINTx(asserted: Bool)
}

/// The decoded chain of the entropy buffer retained behind pre-transfer
/// entropy backpressure. It has no byte payload: the device has not produced
/// input yet, but the unfilled and uncompleted buffer remains exactly-once
/// device state.
private struct RngWaitingStoppedState {
  var head: UInt64
  var segments: [Segment]
}

private final class RngBackend: VirtioPCIBackend {
  let host: any EntropyHost
  let quota: UInt64
  weak var function: VirtioPCIFunction?
  var pump: QueuePump?
  var master = false
  var ram: GuestAperture { host.ram }

  init(_ host: any EntropyHost, quota: UInt64) {
    self.host = host
    self.quota = quota
  }
  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard queue == 0, pump == nil, host.pin(layout: layout) else { return false }
    pump = QueuePump(slots: Int(layout.size))
    return true
  }
  func resetQueue(queue: Int) -> Bool {
    guard queue == 0 else { return false }
    // Entropy backpressure is pre-ownership: the pump's retained chain is
    // cancelled with the queue and no random bytes are consumed or reused.
    pump = nil
    return true
  }

  func reset() -> Bool {
    guard host.reset() else { return false }
    pump = nil
    return true
  }
  func setBusMaster(_ enabled: Bool) -> Bool {
    guard host.setBusMaster(enabled) else { return false }
    master = enabled
    if enabled && pump != nil { host.schedule(waitingForEntropy: false) }
    return true
  }
  func kick(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard queue == 0, master, let function, var pump else { return false }
    var delivered = true
    let result = pump.notify(
      layout, in: ram,
      eventIndex: (function.common.transport.accepted
        & VirtioPCITransportFeature.eventIndex) != 0,
      indirectDescriptors: (function.common.transport.accepted
        & VirtioPCITransportFeature.indirectDescriptors) != 0,
      memory: host,
      attempt: { VirtioRNG.transfer(segments: $0, quota: quota, host: host) },
      interrupt: { delivered = function.queueInterrupt(0) })
    self.pump = pump
    if result == .waiting || result == .reschedule {
      host.schedule(waitingForEntropy: result == .waiting)
    }
    return result != .broken && delivered
  }
  func inject(message: UInt64, data: UInt32) -> Bool {
    host.inject(message: message, data: data)
  }
  func setINTx(asserted: Bool) { host.setINTx(asserted: asserted) }
  func readConfig(offset: Int, width: Int) -> UInt64? { nil }
  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool { false }

  private func waitingShape(_ segments: [Segment], layout: SplitQueueLayout) -> Bool {
    guard !segments.isEmpty, segments.count <= Int(layout.size) else { return false }
    var size: UInt64 = 0
    for segment in segments {
      guard segment.writable, containsSpan(ram, segment.address, segment.length),
        segment.length <= DeviceIoLimit.bytes - size,
        segment.length == 0 || segment.length - 1 <= UInt64.max - segment.address
      else { return false }
      size += segment.length
    }
    return size != 0
  }

  // The device holds no entropy of its own between requests: its state is
  // where its queue stands plus the decoded chain of a buffer retained behind
  // pre-transfer entropy backpressure.
  func stoppedState() -> [UInt8]? {
    guard stoppedMasterMatches(master, function: function) else { return nil }
    var waiting: RngWaitingStoppedState?
    if let pump {
      let head = pump.stoppedWaitingHead
      let segments = pump.stoppedWaitingSegments
      guard (head == nil) == (segments == nil) else { return nil }
      if let head, let segments {
        guard let function, function.common.queues.indices.contains(0),
          waitingShape(segments, layout: function.common.queues[0])
        else { return nil }
        waiting = RngWaitingStoppedState(head: head, segments: segments)
      }
    }

    var out = StateWriter()
    out.put(counted: encodeQueues([pump], master: master))
    out.put(waiting != nil)
    if let waiting {
      out.put(waiting.head, 2)
      out.put(UInt64(waiting.segments.count), 2)
      for segment in waiting.segments {
        out.put(segment.address, 8)
        out.put(segment.length, 8)
        out.put(segment.writable)
      }
    }
    return out.bytes
  }

  func restoreStoppedState(_ bytes: [UInt8], queues: [SplitQueueLayout]) -> Bool {
    // The first entropy stopped-state format was exactly the fixed queue
    // record and existed only without a retained pre-transfer wait. Keep
    // accepting that whole record; the extended format carries the queue
    // record as a counted field because variable-length chain state follows it.
    var decoded: (master: Bool, queues: [QueueState?])?
    var waiting: RngWaitingStoppedState?
    if bytes.count == 3 + 6, queues.count >= 1,
      let legacy = decodeQueues(bytes, count: 1, layouts: queues)
    {
      decoded = legacy
    } else {
      var input = StateReader(bytes)
      let positions = input.counted()
      if let state = decodeQueues(positions, count: 1, layouts: queues), queues.count >= 1 {
        if input.flag() {
          guard state.queues[0] != nil, state.queues[0]?.broken == false else { return false }
          let head = input.take(2)
          let count = Int(input.take(2))
          guard count != 0, head < UInt64(queues[0].size) else { return false }
          var segments: [Segment] = []
          for _ in 0..<count {
            segments.append(
              Segment(address: input.take(8), length: input.take(8), writable: input.flag()))
          }
          guard input.failed == false, waitingShape(segments, layout: queues[0])
          else { return false }
          waiting = RngWaitingStoppedState(head: head, segments: segments)
        }
        if input.finished { decoded = state }
      }
    }
    guard pump == nil, let state = decoded,
      stoppedMasterMatches(state.master, function: function)
    else { return false }
    if let position = state.queues[0] {
      guard pin(queue: 0, layout: queues[0]) else { return false }
      pump?.nextAvail = position.nextAvail
      pump?.nextUsed = position.nextUsed
      pump?.broken = position.broken
    }
    if let waiting {
      guard pump != nil,
        pump?.restoreStoppedWaiting(head: waiting.head, segments: waiting.segments) == true
      else {
        _ = reset()
        return false
      }
    }
    // A buffer the guest posted before the state was taken is filled now.
    guard setBusMaster(state.master) else {
      _ = reset()
      return false
    }
    return true
  }
}
